use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use rem_sync::{
    open_system_browser, parse_poke_message, run_loopback_oauth, spawn_poke_listener,
    spawn_poke_listener_with_retry, verify_dev_token, AuthClient, HttpAuthClient, HttpTransport,
    LoopbackOAuthServer, OAuthProvider, PokeAuth, PokeEvent, PokeListenerConfig, StoredCredentials,
    SyncError, SyncRequest, SyncTransport, POKE_CLOSE_ACCOUNT_DELETED,
};
use sha2::{Digest, Sha256};
use tungstenite::handshake::server::{ErrorResponse, Request as WsRequest, Response as WsResponse};
use tungstenite::http::StatusCode;
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::CloseFrame;
use tungstenite::{accept, accept_hdr, Message};

#[derive(Debug, Clone)]
struct CapturedRequest {
    method: String,
    path: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

impl CapturedRequest {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers.get(name).map(String::as_str)
    }

    fn json(&self) -> serde_json::Value {
        serde_json::from_slice(&self.body).expect("captured request body must be valid JSON")
    }
}

struct MockHttpResponse {
    status: u16,
    reason: &'static str,
    content_type: Option<&'static str>,
    body: Vec<u8>,
}

impl MockHttpResponse {
    fn json(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self::bytes(
            status,
            reason,
            Some("application/json"),
            body.into().into_bytes(),
        )
    }

    fn text(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self::bytes(status, reason, Some("text/plain"), body.into().into_bytes())
    }

    fn bytes(
        status: u16,
        reason: &'static str,
        content_type: Option<&'static str>,
        body: Vec<u8>,
    ) -> Self {
        Self {
            status,
            reason,
            content_type,
            body,
        }
    }
}

struct MockHttpServer {
    base_url: String,
    requests: Arc<Mutex<Vec<CapturedRequest>>>,
    stop: Arc<AtomicBool>,
    handle: Option<thread::JoinHandle<()>>,
}

impl MockHttpServer {
    fn start<F>(handler: F) -> Self
    where
        F: Fn(&CapturedRequest) -> MockHttpResponse + Send + Sync + 'static,
    {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        listener.set_nonblocking(true).unwrap();

        let requests = Arc::new(Mutex::new(Vec::new()));
        let requests_bg = Arc::clone(&requests);
        let stop = Arc::new(AtomicBool::new(false));
        let stop_bg = Arc::clone(&stop);
        let handler = Arc::new(handler);

        let handle = thread::spawn(move || {
            while !stop_bg.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        let _ = stream.set_nonblocking(false);
                        let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                        if let Some(req) = read_http_request(&mut stream) {
                            let resp = handler(&req);
                            requests_bg.lock().unwrap().push(req);
                            let mut header =
                                format!("HTTP/1.1 {} {}\r\n", resp.status, resp.reason);
                            if let Some(ct) = resp.content_type {
                                header.push_str(&format!("Content-Type: {ct}\r\n"));
                            }
                            header.push_str(&format!(
                                "Content-Length: {}\r\nConnection: close\r\n\r\n",
                                resp.body.len()
                            ));
                            let _ = stream.write_all(header.as_bytes());
                            let _ = stream.write_all(&resp.body);
                            let _ = stream.flush();
                        }
                    }
                    Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(_) => break,
                }
            }
        });

        Self {
            base_url: format!("http://127.0.0.1:{}", addr.port()),
            requests,
            stop,
            handle: Some(handle),
        }
    }

    fn captured(&self) -> Vec<CapturedRequest> {
        self.requests.lock().unwrap().clone()
    }

    fn shutdown(&mut self) -> Result<(), String> {
        self.stop.store(true, Ordering::Release);
        if let Some(handle) = self.handle.take() {
            if let Err(payload) = handle.join() {
                let msg = payload
                    .downcast_ref::<&str>()
                    .copied()
                    .or_else(|| payload.downcast_ref::<String>().map(String::as_str))
                    .unwrap_or("non-string panic");
                return Err(format!("MockHttpServer handler panicked: {msg}"));
            }
        }
        Ok(())
    }

    fn finish(mut self) {
        if let Err(err) = self.shutdown() {
            panic!("{err}");
        }
    }
}

impl Drop for MockHttpServer {
    fn drop(&mut self) {
        if let Err(err) = self.shutdown() {
            if !thread::panicking() {
                panic!("{err}");
            }
        }
    }
}

fn read_http_request(stream: &mut TcpStream) -> Option<CapturedRequest> {
    let mut reader = BufReader::new(stream);
    let mut request_line = String::new();
    if reader.read_line(&mut request_line).ok()? == 0 {
        return None;
    }
    let mut parts = request_line.split_whitespace();
    let method = parts.next()?.to_owned();
    let path = parts.next()?.to_owned();

    let mut headers = HashMap::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).ok()? == 0 {
            break;
        }
        let trimmed = line.trim_end_matches(&['\r', '\n'][..]);
        if trimmed.is_empty() {
            break;
        }
        if let Some((k, v)) = trimmed.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_owned());
        }
    }

    let content_len = headers
        .get("content-length")
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(0);
    let mut body = vec![0u8; content_len];
    if content_len > 0 {
        reader.read_exact(&mut body).ok()?;
    }
    Some(CapturedRequest {
        method,
        path,
        headers,
        body,
    })
}

fn send_raw_http(addr: &str, raw_request: &str) -> String {
    let mut stream = TcpStream::connect(addr).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    stream.write_all(raw_request.as_bytes()).unwrap();
    let mut response = String::new();
    let _ = stream.read_to_string(&mut response);
    response
}

fn loopback_addr(redirect_uri: &str) -> String {
    redirect_uri
        .trim_start_matches("http://")
        .trim_end_matches("/auth/callback")
        .to_owned()
}

fn sample_account_json(id: &str) -> String {
    serde_json::json!({
        "id": id,
        "email": "alice@example.com",
        "providers": ["google"],
        "authMethod": "jwt",
        "syncEnabled": true,
        "subscriptionRequired": false,
        "entitlement": {
            "state": "active",
            "syncEnabled": true,
            "provider": "polar",
            "plan": "annual",
            "expiresAt": 9999999999i64
        }
    })
    .to_string()
}

fn sample_token_json(account_id: &str, access: &str, refresh: &str) -> String {
    serde_json::json!({
        "accessToken": access,
        "expiresIn": 900,
        "refreshToken": refresh,
        "account": { "id": account_id, "email": "alice@example.com", "provider": "google" }
    })
    .to_string()
}

#[test]
fn http_auth_client_verifies_all_11_endpoints_wire_contracts_and_errors() {
    let server = MockHttpServer::start(|req| match (req.method.as_str(), req.path.as_str()) {
        ("GET", "/v1/auth/providers") => MockHttpResponse::json(
            200,
            "OK",
            r#"{"google":true,"apple":true,"devToken":false,"subscriptionRequired":true,"upgradeUrl":"https://rem.app/upgrade"}"#,
        ),
        ("POST", "/v1/auth/exchange") => {
            MockHttpResponse::json(200, "OK", sample_token_json("usr_1", "jwt-exch", "rt-exch"))
        }
        ("POST", "/v1/auth/apple/native") => MockHttpResponse::json(
            200,
            "OK",
            sample_token_json("usr_apple", "jwt-app", "rt-app"),
        ),
        ("POST", "/v1/auth/refresh") => {
            MockHttpResponse::json(200, "OK", sample_token_json("usr_1", "jwt-ref", "rt-ref"))
        }
        ("POST", "/v1/auth/logout") => MockHttpResponse::json(200, "OK", r#"{"ok":true}"#),
        ("GET", "/v1/account") => match req.header("authorization") {
            Some("Bearer good-jwt") => {
                MockHttpResponse::json(200, "OK", sample_account_json("usr_1"))
            }
            Some("Bearer bad-json") => MockHttpResponse::json(200, "OK", "{not-json"),
            Some("Bearer err-msg") => {
                MockHttpResponse::json(400, "Bad Request", r#"{"message":"custom message"}"#)
            }
            Some("Bearer err-code") => {
                MockHttpResponse::json(403, "Forbidden", r#"{"error":"forbidden_code"}"#)
            }
            Some("Bearer err-plain") => MockHttpResponse::text(503, "Service Unavailable", "down"),
            _ => MockHttpResponse::json(401, "Unauthorized", r#"{"error":"expired"}"#),
        },
        ("POST", "/v1/trial/start") => {
            MockHttpResponse::json(200, "OK", sample_account_json("usr_1"))
        }
        ("POST", "/v1/billing/polar/checkout") => {
            MockHttpResponse::json(200, "OK", r#"{"checkoutUrl":"https://polar.sh/c/1"}"#)
        }
        ("POST", "/v1/billing/polar/portal") => {
            MockHttpResponse::json(200, "OK", r#"{"portalUrl":"https://polar.sh/p/1"}"#)
        }
        ("POST", "/v1/billing/apple/verify") => {
            MockHttpResponse::json(200, "OK", sample_account_json("usr_apple"))
        }
        ("POST", "/v1/billing/google/verify") => match req.header("authorization") {
            Some("Bearer good-jwt") => {
                MockHttpResponse::json(200, "OK", sample_account_json("usr_google"))
            }
            Some("Bearer err-revoked") => MockHttpResponse::json(
                403,
                "Forbidden",
                r#"{"error":"purchase_revoked","message":"This Google Play purchase was refunded or revoked."}"#,
            ),
            Some("Bearer err-linked") => MockHttpResponse::json(
                409,
                "Conflict",
                r#"{"error":"google_purchase_already_linked","message":"Purchase already linked to another account."}"#,
            ),
            Some("Bearer err-expired") => MockHttpResponse::json(
                400,
                "Bad Request",
                r#"{"error":"subscription_expired","message":"This subscription has expired."}"#,
            ),
            _ => MockHttpResponse::json(401, "Unauthorized", r#"{"error":"expired"}"#),
        },
        ("DELETE", "/v1/account") => MockHttpResponse::json(200, "OK", r#"{"deleted":true}"#),
        _ => MockHttpResponse::text(404, "Not Found", "missing"),
    });

    let client = HttpAuthClient::new(&server.base_url).unwrap();

    // Exercise all 12 AuthClient endpoints
    let providers = client.fetch_providers().unwrap();
    assert!(
        providers.google
            && providers.apple
            && !providers.dev_token
            && providers.subscription_required
    );
    assert_eq!(
        providers.upgrade_url.as_deref(),
        Some("https://rem.app/upgrade")
    );

    assert_eq!(
        client
            .exchange_code(
                "code-1",
                "verifier-1",
                "http://127.0.0.1:9999/auth/callback",
                "dev00001"
            )
            .unwrap()
            .access_token,
        "jwt-exch"
    );
    assert_eq!(
        client
            .exchange_apple_native(
                "id-tok",
                Some("auth-code"),
                "nonce-1",
                Some("a@b.com"),
                "dev00001"
            )
            .unwrap()
            .account
            .id,
        "usr_apple"
    );
    assert_eq!(
        client
            .refresh_token("rt-exch", "dev00001")
            .unwrap()
            .refresh_token,
        "rt-ref"
    );
    client.logout("rt-ref").unwrap();

    assert_eq!(client.get_account("  good-jwt  ").unwrap().id, "usr_1");
    assert_eq!(client.start_trial(" good-jwt ").unwrap().id, "usr_1");
    assert_eq!(
        client.create_polar_checkout(" good-jwt ").unwrap(),
        "https://polar.sh/c/1"
    );
    assert_eq!(
        client.create_polar_portal(" good-jwt ").unwrap(),
        "https://polar.sh/p/1"
    );
    assert_eq!(
        client
            .verify_apple_transaction(" good-jwt ", "jws.payload.sig")
            .unwrap()
            .id,
        "usr_apple"
    );
    assert_eq!(
        client
            .verify_google_purchase(" good-jwt ", "gp-tok-123", "rem_premium_yearly")
            .unwrap()
            .id,
        "usr_google"
    );
    client.delete_account(" good-jwt ").unwrap();

    // Assert exact wire methods, paths, trimmed Authorization headers, and camelCase JSON bodies
    let captured = server.captured();
    assert_eq!(captured.len(), 12);
    assert_eq!(
        (captured[0].method.as_str(), captured[0].path.as_str()),
        ("GET", "/v1/auth/providers")
    );
    assert_eq!(captured[0].header("authorization"), None);
    assert_eq!(
        (captured[1].method.as_str(), captured[1].path.as_str()),
        ("POST", "/v1/auth/exchange")
    );
    assert_eq!(
        captured[1].json(),
        serde_json::json!({
            "code": "code-1",
            "codeVerifier": "verifier-1",
            "redirectUri": "http://127.0.0.1:9999/auth/callback",
            "deviceId": "dev00001",
        })
    );
    assert_eq!(
        (captured[2].method.as_str(), captured[2].path.as_str()),
        ("POST", "/v1/auth/apple/native")
    );
    assert_eq!(
        captured[2].json(),
        serde_json::json!({
            "identityToken": "id-tok",
            "authorizationCode": "auth-code",
            "nonce": "nonce-1",
            "email": "a@b.com",
            "deviceId": "dev00001",
        })
    );
    assert_eq!(
        (captured[3].method.as_str(), captured[3].path.as_str()),
        ("POST", "/v1/auth/refresh")
    );
    assert_eq!(
        captured[3].json(),
        serde_json::json!({ "refreshToken": "rt-exch", "deviceId": "dev00001" })
    );
    assert_eq!(
        (captured[4].method.as_str(), captured[4].path.as_str()),
        ("POST", "/v1/auth/logout")
    );
    assert_eq!(
        captured[4].json(),
        serde_json::json!({ "refreshToken": "rt-ref" })
    );

    let authed_routes = [
        ("GET", "/v1/account"),
        ("POST", "/v1/trial/start"),
        ("POST", "/v1/billing/polar/checkout"),
        ("POST", "/v1/billing/polar/portal"),
        ("POST", "/v1/billing/apple/verify"),
        ("POST", "/v1/billing/google/verify"),
        ("DELETE", "/v1/account"),
    ];
    for (idx, (method, path)) in authed_routes.iter().enumerate() {
        let req = &captured[5 + idx];
        assert_eq!((req.method.as_str(), req.path.as_str()), (*method, *path));
        assert_eq!(req.header("authorization"), Some("Bearer good-jwt"));
    }
    assert_eq!(
        captured[9].json(),
        serde_json::json!({ "signedTransactionInfo": "jws.payload.sig" })
    );
    assert_eq!(
        captured[10].json(),
        serde_json::json!({
            "purchaseToken": "gp-tok-123",
            "productId": "rem_premium_yearly",
        })
    );

    // verify_google_purchase error mapping (400, 401, 403, 409)
    assert!(matches!(
        client.verify_google_purchase("expired-jwt", "gp-tok", "rem_premium_yearly"),
        Err(SyncError::Unauthorized)
    ));
    assert!(matches!(
        client.verify_google_purchase("err-expired", "gp-tok", "rem_premium_yearly"),
        Err(SyncError::Http { status: 400, message })
            if message == "This subscription has expired. [subscription_expired]"
    ));
    assert!(matches!(
        client.verify_google_purchase("err-revoked", "gp-tok", "rem_premium_yearly"),
        Err(SyncError::Http { status: 403, message })
            if message == "This Google Play purchase was refunded or revoked. [purchase_revoked]"
    ));
    assert!(matches!(
        client.verify_google_purchase("err-linked", "gp-tok", "rem_premium_yearly"),
        Err(SyncError::Http { status: 409, message })
            if message == "Purchase already linked to another account. [google_purchase_already_linked]"
    ));

    // check_auth_status error mappings & verify_dev_token whitespace trimming
    assert!(matches!(
        client.get_account("expired-jwt"),
        Err(SyncError::Unauthorized)
    ));
    assert!(matches!(
        client.get_account("bad-json"),
        Err(SyncError::InvalidResponse(_))
    ));
    assert!(matches!(
        client.get_account("err-msg"),
        Err(SyncError::Http { status: 400, message }) if message == "custom message"
    ));
    assert!(matches!(
        client.get_account("err-code"),
        Err(SyncError::Http { status: 403, message }) if message == "forbidden_code"
    ));
    assert!(matches!(
        client.get_account("err-plain"),
        Err(SyncError::Http { status: 503, message }) if message == "down"
    ));
    assert!(matches!(
        verify_dev_token(&server.base_url, "   "),
        Err(SyncError::NotAuthenticated(_))
    ));
    let dev_creds = verify_dev_token(&server.base_url, " good-jwt ").unwrap();
    assert_eq!(
        (dev_creds.account_id(), dev_creds.bearer_token()),
        ("usr_1", "good-jwt")
    );

    server.finish();
}

#[test]
fn http_transport_covers_status_errors_and_asset_endpoints() {
    let server = MockHttpServer::start(|req| match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/sync") => match req.header("authorization") {
            Some("Bearer paywall-json") => MockHttpResponse::json(
                402,
                "Payment Required",
                r#"{"error":"subscription_required","message":"Upgrade needed","upgradeUrl":"https://rem.app/billing"}"#,
            ),
            Some("Bearer paywall-empty") => {
                MockHttpResponse::bytes(402, "Payment Required", None, Vec::new())
            }
            Some("Bearer too-large") => {
                MockHttpResponse::text(413, "Payload Too Large", "batch exceeds 1MB limit")
            }
            Some("Bearer server-err") => {
                MockHttpResponse::text(500, "Internal Server Error", "boom")
            }
            _ => MockHttpResponse::text(404, "Not Found", "unexpected"),
        },
        ("POST", "/v1/assets/missing") => {
            MockHttpResponse::json(200, "OK", r#"{"missing":["abc123"]}"#)
        }
        ("PUT", "/v1/assets/abc123") => MockHttpResponse::json(200, "OK", r#"{"stored":true}"#),
        ("GET", "/v1/assets/abc123") => MockHttpResponse::bytes(
            200,
            "OK",
            Some("image/png; charset=binary"),
            vec![0x89, b'P', b'N', b'G'],
        ),
        ("GET", "/v1/assets/no-ct") => {
            MockHttpResponse::bytes(200, "OK", None, vec![0x01, 0x02, 0x03])
        }
        _ => MockHttpResponse::text(404, "Not Found", "not found"),
    });

    assert!(matches!(
        HttpTransport::new(&server.base_url, "   "),
        Err(SyncError::NotConfigured(_))
    ));

    // All 3 asset endpoints (including charset stripping & missing Content-Type fallback)
    let transport = HttpTransport::new(&server.base_url, "  valid-tok  ").unwrap();
    assert_eq!(
        transport
            .post_missing_assets(&["abc123".into(), "def456".into()])
            .unwrap(),
        vec!["abc123"]
    );
    let png_bytes = [0x89, b'P', b'N', b'G'];
    transport
        .put_asset("abc123", "image/png", &png_bytes)
        .unwrap();
    let downloaded = transport.get_asset("abc123").unwrap();
    assert_eq!(
        (downloaded.mime.as_str(), downloaded.bytes.as_slice()),
        ("image/png", &png_bytes[..])
    );
    let fallback = transport.get_asset("no-ct").unwrap();
    assert_eq!(
        (fallback.mime.as_str(), fallback.bytes.as_slice()),
        ("application/octet-stream", &[0x01, 0x02, 0x03][..])
    );

    let captured = server.captured();
    assert_eq!(captured.len(), 4);
    assert_eq!(
        (captured[0].method.as_str(), captured[0].path.as_str()),
        ("POST", "/v1/assets/missing")
    );
    assert_eq!(
        captured[0].header("authorization"),
        Some("Bearer valid-tok")
    );
    assert_eq!(captured[0].header("content-type"), Some("application/json"));
    assert_eq!(
        captured[0].json(),
        serde_json::json!({ "hashes": ["abc123", "def456"] })
    );

    assert_eq!(
        (captured[1].method.as_str(), captured[1].path.as_str()),
        ("PUT", "/v1/assets/abc123")
    );
    assert_eq!(
        captured[1].header("authorization"),
        Some("Bearer valid-tok")
    );
    assert_eq!(captured[1].header("content-type"), Some("image/png"));
    assert_eq!(captured[1].body, png_bytes);

    assert_eq!(
        (captured[2].method.as_str(), captured[2].path.as_str()),
        ("GET", "/v1/assets/abc123")
    );
    assert_eq!(
        captured[2].header("authorization"),
        Some("Bearer valid-tok")
    );
    assert_eq!(
        (captured[3].method.as_str(), captured[3].path.as_str()),
        ("GET", "/v1/assets/no-ct")
    );
    assert_eq!(
        captured[3].header("authorization"),
        Some("Bearer valid-tok")
    );

    // Status error mappings: 402 (JSON + default fallback), 413, 500
    let dummy_req = SyncRequest {
        device_id: "dev00001".into(),
        since_seq: 0,
        limit: 10,
        ops: vec![],
    };
    assert!(matches!(
        HttpTransport::new(&server.base_url, "paywall-json").unwrap().post_sync(&dummy_req),
        Err(SyncError::SubscriptionRequired { message, upgrade_url })
            if message == "Upgrade needed" && upgrade_url.as_deref() == Some("https://rem.app/billing")
    ));
    assert!(matches!(
        HttpTransport::new(&server.base_url, "paywall-empty").unwrap().post_sync(&dummy_req),
        Err(SyncError::SubscriptionRequired { message, upgrade_url })
            if message == "Cloud sync requires an active rem Cloud subscription." && upgrade_url.is_none()
    ));
    assert!(matches!(
        HttpTransport::new(&server.base_url, "too-large").unwrap().post_sync(&dummy_req),
        Err(SyncError::PayloadTooLarge(body)) if body == "batch exceeds 1MB limit"
    ));
    assert!(matches!(
        HttpTransport::new(&server.base_url, "server-err").unwrap().post_sync(&dummy_req),
        Err(SyncError::Http { status: 500, message }) if message == "boom"
    ));

    server.finish();
}

#[test]
fn loopback_oauth_server_handles_edge_cases_and_pkce_exchange() {
    // 405 Method Not Allowed, 404 Not Found, 400 State Mismatch
    let server = LoopbackOAuthServer::bind().unwrap();
    let addr = loopback_addr(server.redirect_uri());
    let sender = thread::spawn(move || {
        assert!(send_raw_http(
            &addr,
            "POST /auth/callback HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )
        .starts_with("HTTP/1.1 405"));
        assert!(send_raw_http(
            &addr,
            "GET /favicon.ico HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )
        .starts_with("HTTP/1.1 404"));
        assert!(send_raw_http(
            &addr,
            "GET /auth/callback?code=abc&state=wrong HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )
        .starts_with("HTTP/1.1 400"));
    });
    assert!(server
        .wait_for_code("expected-state", Duration::from_secs(5))
        .unwrap_err()
        .to_string()
        .contains("state mismatch"));
    sender.join().unwrap();

    // Error callback with error_description -> 200 OK page + Err
    let server2 = LoopbackOAuthServer::bind().unwrap();
    let addr2 = loopback_addr(server2.redirect_uri());
    let sender2 = thread::spawn(move || {
        let resp = send_raw_http(
            &addr2,
            "GET /auth/callback?state=st2&error=access_denied&error_description=User+cancelled HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        assert!(resp.starts_with("HTTP/1.1 200"));
    });
    assert!(server2
        .wait_for_code("st2", Duration::from_secs(5))
        .unwrap_err()
        .to_string()
        .contains("access_denied: User cancelled"));
    sender2.join().unwrap();

    // Missing code -> 400 Bad Request + Err
    let server3 = LoopbackOAuthServer::bind().unwrap();
    let addr3 = loopback_addr(server3.redirect_uri());
    let sender3 = thread::spawn(move || {
        let resp = send_raw_http(
            &addr3,
            "GET /auth/callback?state=st3&code= HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        assert!(resp.starts_with("HTTP/1.1 400"));
    });
    assert!(server3
        .wait_for_code("st3", Duration::from_secs(5))
        .unwrap_err()
        .to_string()
        .contains("authorization code"));
    sender3.join().unwrap();

    // Timeout & insecure browser URL rejection
    assert!(LoopbackOAuthServer::bind()
        .unwrap()
        .wait_for_code("st4", Duration::from_millis(60))
        .unwrap_err()
        .to_string()
        .contains("timed out"));
    assert!(open_system_browser("http://evil.example.com/phish").is_err());
    assert!(open_system_browser("not a url").is_err());

    // End-to-end `run_loopback_oauth` verifying PKCE SHA-256 challenge/verifier match
    let mock_auth = MockHttpServer::start(|req| {
        assert_eq!(
            (req.method.as_str(), req.path.as_str()),
            ("POST", "/v1/auth/exchange")
        );
        MockHttpResponse::json(200, "OK", sample_token_json("usr_oauth", "jwt-o", "rt-o"))
    });
    let mut cb_handle: Option<thread::JoinHandle<()>> = None;
    let mut expected_redirect_uri = String::new();
    let mut expected_challenge = String::new();

    let creds = run_loopback_oauth(
        &mock_auth.base_url,
        OAuthProvider::Apple,
        "dev00001",
        5_000,
        Duration::from_secs(5),
        |authorize_url| {
            let parsed = url::Url::parse(authorize_url).unwrap();
            assert_eq!(parsed.path(), "/v1/auth/apple/start");
            let mut state = String::new();
            for (k, v) in parsed.query_pairs() {
                match k.as_ref() {
                    "redirect_uri" => expected_redirect_uri = v.into_owned(),
                    "code_challenge" => expected_challenge = v.into_owned(),
                    "code_challenge_method" => assert_eq!(v, "S256"),
                    "state" => state = v.into_owned(),
                    _ => {}
                }
            }
            let cb_addr = loopback_addr(&expected_redirect_uri);
            cb_handle = Some(thread::spawn(move || {
                let req = format!(
                    "GET /auth/callback?code=live_code_99&state={state} HTTP/1.1\r\nHost: {cb_addr}\r\n\r\n"
                );
                assert!(send_raw_http(&cb_addr, &req).starts_with("HTTP/1.1 200"));
            }));
            Ok(())
        },
    )
    .unwrap();

    cb_handle.expect("callback thread spawned").join().unwrap();
    assert_eq!(
        (creds.account_id(), creds.bearer_token()),
        ("usr_oauth", "jwt-o")
    );

    let captured = mock_auth.captured();
    assert_eq!(captured.len(), 1);
    let body = captured[0].json();
    assert_eq!(body["code"], "live_code_99");
    assert_eq!(body["redirectUri"], expected_redirect_uri);
    assert_eq!(body["deviceId"], "dev00001");
    let verifier = body["codeVerifier"]
        .as_str()
        .expect("codeVerifier must be present");
    assert_eq!(
        URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes())),
        expected_challenge
    );

    mock_auth.finish();
}

#[test]
fn stored_credentials_debug_redacts_secrets_and_needs_refresh_boundaries() {
    let oauth = StoredCredentials::OAuth {
        account_id: "usr_1".into(),
        email: Some("a@b.com".into()),
        provider: "google".into(),
        access_token: "super-secret-jwt".into(),
        access_expires_at: 10_000,
        refresh_token: "super-secret-refresh".into(),
        device_id: None,
    };
    let oauth_dbg = format!("{oauth:?}");
    assert!(oauth_dbg.contains("<redacted>"));
    assert!(!oauth_dbg.contains("super-secret-jwt"));
    assert!(!oauth_dbg.contains("super-secret-refresh"));

    assert!(!oauth.needs_refresh(9_999, 0));
    assert!(oauth.needs_refresh(10_000, 0));
    assert!(!oauth.needs_refresh(8_999, 1_000));
    assert!(oauth.needs_refresh(9_000, 1_000));
    assert!(oauth.needs_refresh(i64::MAX, 60_000));

    let dev = StoredCredentials::DevToken {
        account_id: "dev_1".into(),
        token: "secret-dev-token".into(),
    };
    let dev_dbg = format!("{dev:?}");
    assert!(dev_dbg.contains("<redacted>"));
    assert!(!dev_dbg.contains("secret-dev-token"));
    assert_eq!(dev.email(), None);
    assert!(!dev.needs_refresh(i64::MAX, 60_000));
}

fn accept_with_timeout(listener: &TcpListener, timeout: Duration) -> TcpStream {
    let deadline = Instant::now() + timeout;
    loop {
        match listener.accept() {
            Ok((stream, _)) => {
                stream.set_nonblocking(false).unwrap();
                stream.set_read_timeout(Some(timeout)).unwrap();
                return stream;
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(Instant::now() < deadline, "timed out waiting for WS client");
                thread::sleep(Duration::from_millis(10));
            }
            Err(err) => panic!("accept failed: {err}"),
        }
    }
}

#[test]
#[allow(clippy::result_large_err)]
fn poke_listener_double_401_terminates_after_single_force_refresh() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();
    let captured_headers = Arc::new(Mutex::new(Vec::<(String, String, String)>::new()));
    let captured_srv = Arc::clone(&captured_headers);

    let server_thread = thread::spawn(move || {
        for _ in 0..2 {
            let stream = accept_with_timeout(&listener, Duration::from_secs(5));
            let _ = accept_hdr(stream, |req: &WsRequest, _resp: WsResponse| {
                let hdr = |name| {
                    req.headers()
                        .get(name)
                        .and_then(|v| v.to_str().ok())
                        .unwrap_or("")
                        .to_owned()
                };
                captured_srv.lock().unwrap().push((
                    req.uri().to_string(),
                    hdr("authorization"),
                    hdr("x-rem-device-id"),
                ));
                let mut err = ErrorResponse::new(Some("unauthorized".into()));
                *err.status_mut() = StatusCode::UNAUTHORIZED;
                Err(err)
            });
        }
    });

    let force_calls = Arc::new(Mutex::new(Vec::<bool>::new()));
    let force_calls_bg = Arc::clone(&force_calls);
    let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let events_cb = Arc::clone(&events);
    let url = format!("http://127.0.0.1:{port}");

    let handle = spawn_poke_listener(
        move |force_refresh| {
            force_calls_bg.lock().unwrap().push(force_refresh);
            Ok(PokeAuth {
                server_url: url.clone(),
                device_id: "dev00001".into(),
                access_token: if force_refresh {
                    "refreshed-tok"
                } else {
                    "stale-tok"
                }
                .into(),
                refreshed: force_refresh,
            })
        },
        move |ev| events_cb.lock().unwrap().push(ev),
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(50),
        },
    );

    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    handle.join();
    server_thread.join().unwrap();

    assert_eq!(*force_calls.lock().unwrap(), vec![false, true]);
    assert_eq!(
        *events.lock().unwrap(),
        vec![PokeEvent::AuthFailed, PokeEvent::SessionExpired]
    );
    assert_eq!(
        *captured_headers.lock().unwrap(),
        vec![
            (
                "/v1/sync/ws".into(),
                "Bearer stale-tok".into(),
                "dev00001".into()
            ),
            (
                "/v1/sync/ws".into(),
                "Bearer refreshed-tok".into(),
                "dev00001".into()
            ),
        ]
    );
}

#[test]
fn poke_listener_replies_to_server_pings_and_parses_negative_poke_messages() {
    assert_eq!(
        parse_poke_message(r#"{"type":"poke","latestSeq":77}"#),
        Some(77)
    );
    assert_eq!(
        parse_poke_message(r#"{"type":"other","latestSeq":77}"#),
        None
    );
    assert_eq!(parse_poke_message(r#"{"type":"poke"}"#), None);
    assert_eq!(parse_poke_message("not-json"), None);

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();

    let server_thread = thread::spawn(move || {
        let stream = accept_with_timeout(&listener, Duration::from_secs(5));
        let mut ws = accept(stream).unwrap();

        ws.send(Message::Text("pong".into())).unwrap();
        ws.send(Message::Text("ping".into())).unwrap();
        assert_eq!(ws.read().unwrap(), Message::Text("pong".into()));

        ws.send(Message::Ping(vec![1, 2, 3].into())).unwrap();
        assert_eq!(ws.read().unwrap(), Message::Pong(vec![1, 2, 3].into()));

        ws.send(Message::Close(Some(CloseFrame {
            code: CloseCode::Library(POKE_CLOSE_ACCOUNT_DELETED),
            reason: "done".into(),
        })))
        .unwrap();
    });

    let url = format!("http://127.0.0.1:{port}");
    let handle = spawn_poke_listener(
        move |_force_refresh| {
            Ok(PokeAuth {
                server_url: url.clone(),
                device_id: "dev00001".into(),
                access_token: "tok-ws".into(),
                refreshed: false,
            })
        },
        |_ev| {},
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(100),
        },
    );

    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    assert!(!handle.is_connected());
    handle.join();
    server_thread.join().unwrap();
}

#[test]
#[allow(clippy::result_large_err)]
fn poke_listener_resets_post_401_state_after_network_failure_and_recovers_on_next_401() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();

    let server_thread = thread::spawn(move || {
        // Attempt 1: 401 on stale token -> triggers force_refresh.
        let s1 = accept_with_timeout(&listener, Duration::from_secs(5));
        let _ = accept_hdr(s1, |_req: &WsRequest, _resp: WsResponse| {
            let mut err = ErrorResponse::new(Some("expired".into()));
            *err.status_mut() = StatusCode::UNAUTHORIZED;
            Err(err)
        });

        // Attempt 2: after force_refresh, immediately drop TCP connection (simulating network drop / sleep).
        let s2 = accept_with_timeout(&listener, Duration::from_secs(5));
        drop(s2);

        // Attempt 3: later reconnect gets 401 again (token expired while offline) -> MUST retry force_refresh, NOT emit SessionExpired!
        let s3 = accept_with_timeout(&listener, Duration::from_secs(5));
        let _ = accept_hdr(s3, |_req: &WsRequest, _resp: WsResponse| {
            let mut err = ErrorResponse::new(Some("expired-after-offline".into()));
            *err.status_mut() = StatusCode::UNAUTHORIZED;
            Err(err)
        });

        // Attempt 4: fresh token from second force_refresh succeeds -> Connected, then close cleanly.
        let s4 = accept_with_timeout(&listener, Duration::from_secs(5));
        let mut ws = accept_hdr(s4, |req: &WsRequest, resp: WsResponse| {
            let auth = req
                .headers()
                .get("authorization")
                .and_then(|v| v.to_str().ok())
                .unwrap_or("");
            assert_eq!(auth, "Bearer tok-3");
            Ok(resp)
        })
        .unwrap();
        ws.send(Message::Close(Some(CloseFrame {
            code: CloseCode::Library(POKE_CLOSE_ACCOUNT_DELETED),
            reason: "test_done".into(),
        })))
        .unwrap();
    });

    let auth_calls = Arc::new(Mutex::new(Vec::<(bool, Option<String>)>::new()));
    let auth_calls_bg = Arc::clone(&auth_calls);
    let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let events_cb = Arc::clone(&events);
    let url = format!("http://127.0.0.1:{port}");
    let current_tok = Arc::new(Mutex::new("tok-1".to_owned()));
    let current_tok_bg = Arc::clone(&current_tok);

    let handle = spawn_poke_listener_with_retry(
        move |force_refresh, failed_token| {
            auth_calls_bg
                .lock()
                .unwrap()
                .push((force_refresh, failed_token.map(str::to_owned)));
            let mut tok = current_tok_bg.lock().unwrap();
            if force_refresh {
                *tok = match tok.as_str() {
                    "tok-1" => "tok-2".to_owned(),
                    _ => "tok-3".to_owned(),
                };
            }
            Ok(PokeAuth {
                server_url: url.clone(),
                device_id: "dev00001".into(),
                access_token: tok.clone(),
                refreshed: force_refresh,
            })
        },
        move |ev| events_cb.lock().unwrap().push(ev),
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(50),
        },
    );

    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    handle.join();
    server_thread.join().unwrap();

    let recorded_events = events.lock().unwrap().clone();
    assert!(
        !recorded_events.contains(&PokeEvent::SessionExpired),
        "network failure after force_refresh must reset post-401 state instead of emitting false SessionExpired: {recorded_events:?}"
    );
    assert!(recorded_events.contains(&PokeEvent::Connected));
    assert_eq!(
        *auth_calls.lock().unwrap(),
        vec![
            (false, None),
            (true, Some("tok-1".into())),
            (false, None),
            (true, Some("tok-2".into())),
        ]
    );
}

#[test]
#[allow(clippy::result_large_err)]
fn poke_listener_preserves_force_refresh_across_transient_auth_provider_error() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();

    let server_thread = thread::spawn(move || {
        // Attempt 1: 401 -> listener requests force_refresh (which will fail with Transport).
        let s1 = accept_with_timeout(&listener, Duration::from_secs(5));
        let _ = accept_hdr(s1, |_req: &WsRequest, _resp: WsResponse| {
            let mut err = ErrorResponse::new(Some("expired".into()));
            *err.status_mut() = StatusCode::UNAUTHORIZED;
            Err(err)
        });

        // Attempt 3: after transient auth error, listener retries force_refresh directly and
        // connects cleanly with the refreshed token (no wasted extra 401 round-trip).
        let s2 = accept_with_timeout(&listener, Duration::from_secs(5));
        let mut ws = accept_hdr(s2, |req: &WsRequest, resp: WsResponse| {
            let auth = req
                .headers()
                .get("authorization")
                .and_then(|v| v.to_str().ok())
                .unwrap_or("");
            assert_eq!(auth, "Bearer fresh-2");
            Ok(resp)
        })
        .unwrap();
        ws.send(Message::Close(Some(CloseFrame {
            code: CloseCode::Library(POKE_CLOSE_ACCOUNT_DELETED),
            reason: "done".into(),
        })))
        .unwrap();
    });

    let step = Arc::new(Mutex::new(0usize));
    let step_bg = Arc::clone(&step);
    let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let events_cb = Arc::clone(&events);
    let url = format!("http://127.0.0.1:{port}");

    let handle = spawn_poke_listener_with_retry(
        move |force_refresh, failed_token| {
            let mut s = step_bg.lock().unwrap();
            *s += 1;
            match *s {
                1 => {
                    assert!(!force_refresh);
                    assert_eq!(failed_token, None);
                    Ok(PokeAuth {
                        server_url: url.clone(),
                        device_id: "dev00001".into(),
                        access_token: "stale-1".into(),
                        refreshed: false,
                    })
                }
                2 => {
                    assert!(force_refresh);
                    assert_eq!(failed_token, Some("stale-1"));
                    Err(SyncError::Transport("network temporarily offline".into()))
                }
                _ => {
                    assert!(force_refresh);
                    assert_eq!(failed_token, Some("stale-1"));
                    Ok(PokeAuth {
                        server_url: url.clone(),
                        device_id: "dev00001".into(),
                        access_token: "fresh-2".into(),
                        refreshed: true,
                    })
                }
            }
        },
        move |ev| events_cb.lock().unwrap().push(ev),
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(50),
        },
    );

    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    handle.join();
    server_thread.join().unwrap();

    let recorded = events.lock().unwrap().clone();
    assert!(!recorded.contains(&PokeEvent::SessionExpired));
    assert!(recorded.contains(&PokeEvent::Connected));
}

#[test]
fn loopback_oauth_resists_stray_malformed_and_nonslash_requests_and_accepts_absolute_form() {
    // 1. Stray malformed (`:bad`), non-slash authority smuggling (`@evil.com`), protocol-relative
    //    (`//evil.com`), and oversized request lines must respond 400 and NOT abort `wait_for_code`.
    let server = LoopbackOAuthServer::bind().unwrap();
    let addr = loopback_addr(server.redirect_uri());
    let sender = thread::spawn(move || {
        assert!(
            send_raw_http(&addr, "GET :bad HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
                .starts_with("HTTP/1.1 400")
        );
        assert!(send_raw_http(
            &addr,
            "GET @evil.com/auth/callback?code=smuggled&state=st_ok HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        .starts_with("HTTP/1.1 400"));
        assert!(send_raw_http(
            &addr,
            "GET //evil.com/auth/callback?code=smuggled&state=st_ok HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        .starts_with("HTTP/1.1 400"));
        let oversized = format!("GET /{} HTTP/1.1\r\n\r\n", "a".repeat(9000));
        assert!(send_raw_http(&addr, &oversized).starts_with("HTTP/1.1 400"));
        assert!(send_raw_http(
            &addr,
            "GET /auth/callback?code=real_code&state=st_ok HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        .starts_with("HTTP/1.1 200"));
    });
    assert_eq!(
        server
            .wait_for_code("st_ok", Duration::from_secs(5))
            .unwrap(),
        "real_code"
    );
    sender.join().unwrap();

    // 2. RFC 9112 absolute-form target matching the bound loopback listener succeeds.
    let server2 = LoopbackOAuthServer::bind().unwrap();
    let redirect2 = server2.redirect_uri().to_owned();
    let addr2 = loopback_addr(&redirect2);
    let sender2 = thread::spawn(move || {
        let req =
            format!("GET {redirect2}?code=abs_code&state=st_abs HTTP/1.1\r\nHost: {addr2}\r\n\r\n");
        assert!(send_raw_http(&addr2, &req).starts_with("HTTP/1.1 200"));
    });
    assert_eq!(
        server2
            .wait_for_code("st_abs", Duration::from_secs(5))
            .unwrap(),
        "abs_code"
    );
    sender2.join().unwrap();
}

#[test]
fn loopback_oauth_enforces_deadline_across_silent_and_repeated_connections() {
    // Silent TCP client must not push `wait_for_code` past its timeout.
    let server = LoopbackOAuthServer::bind().unwrap();
    let addr = loopback_addr(server.redirect_uri());
    let holder = thread::spawn(move || {
        let _sock = TcpStream::connect(&addr).unwrap();
        thread::sleep(Duration::from_millis(800));
    });
    let start = Instant::now();
    let err = server
        .wait_for_code("st_timeout", Duration::from_millis(150))
        .unwrap_err();
    let elapsed = start.elapsed();
    holder.join().unwrap();
    assert!(err.to_string().contains("timed out"));
    assert!(
        elapsed < Duration::from_millis(500),
        "silent client stalled wait_for_code past deadline: {elapsed:?}"
    );

    // Repeated non-callback requests must not bypass `deadline`.
    let server2 = LoopbackOAuthServer::bind().unwrap();
    let addr2 = loopback_addr(server2.redirect_uri());
    let stop = Arc::new(AtomicBool::new(false));
    let stop_bg = Arc::clone(&stop);
    let spammer = thread::spawn(move || {
        while !stop_bg.load(Ordering::Acquire) {
            if let Ok(mut s) = TcpStream::connect(&addr2) {
                let _ = s.write_all(b"GET /favicon.ico HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
            }
            thread::sleep(Duration::from_millis(10));
        }
    });
    let start2 = Instant::now();
    let err2 = server2
        .wait_for_code("st_spam", Duration::from_millis(150))
        .unwrap_err();
    let elapsed2 = start2.elapsed();
    stop.store(true, Ordering::Release);
    spammer.join().unwrap();
    assert!(err2.to_string().contains("timed out"));
    assert!(
        elapsed2 < Duration::from_millis(500),
        "repeated non-callback connections bypassed deadline: {elapsed2:?}"
    );
}

#[test]
#[allow(clippy::result_large_err)]
fn poke_listener_performs_live_refresh_after_401_on_reused_unrefreshed_keychain_token() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();

    let server_thread = thread::spawn(move || {
        // Attempt 1: AT1 -> 401
        let s1 = accept_with_timeout(&listener, Duration::from_secs(5));
        let _ = accept_hdr(s1, |req: &WsRequest, _resp: WsResponse| {
            assert_eq!(req.headers().get("authorization").unwrap(), "Bearer AT1");
            let mut err = ErrorResponse::new(Some("expired".into()));
            *err.status_mut() = StatusCode::UNAUTHORIZED;
            Err(err)
        });

        // Attempt 2: reused AT2 (unrefreshed Keychain token) -> 401
        let s2 = accept_with_timeout(&listener, Duration::from_secs(5));
        let _ = accept_hdr(s2, |req: &WsRequest, _resp: WsResponse| {
            assert_eq!(req.headers().get("authorization").unwrap(), "Bearer AT2");
            let mut err = ErrorResponse::new(Some("also_expired".into()));
            *err.status_mut() = StatusCode::UNAUTHORIZED;
            Err(err)
        });

        // Attempt 3: live-refreshed AT3 -> 101 Connected, then stop cleanly.
        let s3 = accept_with_timeout(&listener, Duration::from_secs(5));
        let mut ws = accept_hdr(s3, |req: &WsRequest, resp: WsResponse| {
            assert_eq!(req.headers().get("authorization").unwrap(), "Bearer AT3");
            Ok(resp)
        })
        .unwrap();
        ws.send(Message::Close(Some(CloseFrame {
            code: CloseCode::Library(POKE_CLOSE_ACCOUNT_DELETED),
            reason: "done".into(),
        })))
        .unwrap();
    });

    let calls = Arc::new(Mutex::new(Vec::<(bool, Option<String>)>::new()));
    let calls_bg = Arc::clone(&calls);
    let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let events_cb = Arc::clone(&events);
    let url = format!("http://127.0.0.1:{port}");

    let handle = spawn_poke_listener_with_retry(
        move |force_refresh, failed_tok| {
            let mut log = calls_bg.lock().unwrap();
            log.push((force_refresh, failed_tok.map(str::to_owned)));
            match log.len() {
                1 => Ok(PokeAuth {
                    server_url: url.clone(),
                    device_id: "dev00001".into(),
                    access_token: "AT1".into(),
                    refreshed: false,
                }),
                // Simulates Keychain holding a different, unrefreshed AT2.
                2 => Ok(PokeAuth {
                    server_url: url.clone(),
                    device_id: "dev00001".into(),
                    access_token: "AT2".into(),
                    refreshed: false,
                }),
                // Second retry triggers an actual refresh -> AT3.
                _ => Ok(PokeAuth {
                    server_url: url.clone(),
                    device_id: "dev00001".into(),
                    access_token: "AT3".into(),
                    refreshed: true,
                }),
            }
        },
        move |ev| events_cb.lock().unwrap().push(ev),
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(50),
        },
    );

    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    handle.join();
    server_thread.join().unwrap();

    assert_eq!(
        *calls.lock().unwrap(),
        vec![
            (false, None),
            (true, Some("AT1".into())),
            (true, Some("AT2".into())),
        ]
    );
    let recorded = events.lock().unwrap().clone();
    assert!(!recorded.contains(&PokeEvent::SessionExpired));
    assert!(recorded.contains(&PokeEvent::Connected));
}

#[test]
fn poke_listener_applies_exponential_backoff_on_immediate_non_4000_close() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();

    let accept_times = Arc::new(Mutex::new(Vec::<Instant>::new()));
    let accept_times_srv = Arc::clone(&accept_times);
    let server_thread = thread::spawn(move || {
        for i in 0..4 {
            let stream = accept_with_timeout(&listener, Duration::from_secs(5));
            accept_times_srv.lock().unwrap().push(Instant::now());
            let mut ws = accept(stream).unwrap();
            let code = if i < 3 {
                4002
            } else {
                POKE_CLOSE_ACCOUNT_DELETED
            };
            let _ = ws.close(Some(CloseFrame {
                code: CloseCode::Library(code),
                reason: "immediate_close".into(),
            }));
            let _ = ws.flush();
        }
    });

    let url = format!("http://127.0.0.1:{port}");
    let handle = spawn_poke_listener(
        move |_| {
            Ok(PokeAuth {
                server_url: url.clone(),
                device_id: "dev00001".into(),
                access_token: "tok".into(),
                refreshed: false,
            })
        },
        |_| {},
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(400),
        },
    );

    server_thread.join().unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    handle.join();

    let times = accept_times.lock().unwrap().clone();
    assert_eq!(times.len(), 4);
    let gap1 = times[1].duration_since(times[0]);
    let gap2 = times[2].duration_since(times[1]);
    let gap3 = times[3].duration_since(times[2]);
    assert!(
        gap3 >= Duration::from_millis(150),
        "expected exponential backoff across immediate closes, got gap1={gap1:?} gap2={gap2:?} gap3={gap3:?}"
    );
}
