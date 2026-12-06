use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use flate2::read::GzDecoder;
use rem_core::{Collection, CompactedSnapshot, DeckSettings, Hlc, SyncOp};
use rem_sync::{
    build_poke_ws_url, connect_collection, create_polar_checkout_authenticated,
    create_polar_portal_authenticated, delete_cloud_account, fetch_account_authenticated,
    open_system_browser, parse_poke_message, prepare_poke_auth, run_loopback_oauth, sign_out,
    spawn_poke_listener, start_trial_authenticated, sync_authenticated,
    verify_apple_transaction_authenticated, verify_dev_token, AuthClient, CredentialStore,
    HttpAuthClient, HttpTransport, LoopbackOAuthServer, MemoryCredentialStore, OAuthProvider,
    PokeAuth, PokeEvent, PokeListenerConfig, StoredCredentials, SyncError, SyncRequest,
    SyncRequestOp, SyncTransport, POKE_CLOSE_ACCOUNT_DELETED,
};
use tempfile::TempDir;
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::CloseFrame;
use tungstenite::{accept, Message};

#[derive(Debug, Clone)]
struct CapturedRequest {
    method: String,
    path: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

struct MockHttpResponse {
    status: u16,
    reason: &'static str,
    content_type: &'static str,
    body: Vec<u8>,
}

impl MockHttpResponse {
    fn json(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self {
            status,
            reason,
            content_type: "application/json",
            body: body.into().into_bytes(),
        }
    }

    fn text(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self {
            status,
            reason,
            content_type: "text/plain",
            body: body.into().into_bytes(),
        }
    }

    fn bytes(status: u16, reason: &'static str, content_type: &'static str, body: Vec<u8>) -> Self {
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
                            let header = format!(
                                "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                resp.status,
                                resp.reason,
                                resp.content_type,
                                resp.body.len()
                            );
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
}

impl Drop for MockHttpServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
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
        "account": {
            "id": account_id,
            "email": "alice@example.com",
            "provider": "google"
        }
    })
    .to_string()
}

#[test]
fn http_auth_client_exercises_all_endpoints_and_error_mappings() {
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
        ("GET", "/v1/account") => match req.headers.get("authorization").map(String::as_str) {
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
        ("DELETE", "/v1/account") => MockHttpResponse::json(200, "OK", r#"{"deleted":true}"#),
        _ => MockHttpResponse::text(404, "Not Found", "missing"),
    });

    let client = HttpAuthClient::new(&server.base_url).unwrap();

    let providers = client.fetch_providers().unwrap();
    assert!(providers.google && providers.apple && !providers.dev_token);
    assert!(providers.subscription_required);
    assert_eq!(
        providers.upgrade_url.as_deref(),
        Some("https://rem.app/upgrade")
    );

    let exch = client
        .exchange_code(
            "code-1",
            "verifier-1",
            "http://127.0.0.1:9999/auth/callback",
            "dev00001",
        )
        .unwrap();
    assert_eq!(exch.access_token, "jwt-exch");

    let apple = client
        .exchange_apple_native(
            "id-tok",
            Some("auth-code"),
            "nonce-1",
            Some("a@b.com"),
            "dev00001",
        )
        .unwrap();
    assert_eq!(apple.account.id, "usr_apple");

    let refreshed = client.refresh_token("rt-exch", "dev00001").unwrap();
    assert_eq!(refreshed.refresh_token, "rt-ref");

    client.logout("rt-ref").unwrap();

    let profile = client.get_account("  good-jwt  ").unwrap();
    assert_eq!(profile.id, "usr_1");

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

    assert_eq!(client.start_trial("good-jwt").unwrap().id, "usr_1");
    assert_eq!(
        client.create_polar_checkout("good-jwt").unwrap(),
        "https://polar.sh/c/1"
    );
    assert_eq!(
        client.create_polar_portal("good-jwt").unwrap(),
        "https://polar.sh/p/1"
    );
    assert_eq!(
        client
            .verify_apple_transaction("good-jwt", "jws.payload.sig")
            .unwrap()
            .id,
        "usr_apple"
    );
    client.delete_account("good-jwt").unwrap();

    // Verify dev token wrapper
    assert!(matches!(
        verify_dev_token(&server.base_url, "   "),
        Err(SyncError::NotAuthenticated(_))
    ));
    let dev_creds = verify_dev_token(&server.base_url, " good-jwt ").unwrap();
    assert_eq!(dev_creds.account_id(), "usr_1");
    assert_eq!(dev_creds.bearer_token(), "good-jwt");
}

#[test]
fn http_transport_covers_gzip_bootstrap_assets_and_status_errors() {
    let server = MockHttpServer::start(|req| match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/sync") => {
            let auth = req.headers.get("authorization").map(String::as_str);
            if auth == Some("Bearer expired") {
                return MockHttpResponse::json(401, "Unauthorized", r#"{"error":"unauthorized"}"#);
            }
            if auth == Some("Bearer paywall") {
                return MockHttpResponse::json(
                    402,
                    "Payment Required",
                    r#"{"error":"subscription_required","message":"Upgrade needed","upgradeUrl":"https://rem.app/billing"}"#,
                );
            }
            if auth == Some("Bearer server-err") {
                return MockHttpResponse::text(500, "Internal Server Error", "boom");
            }
            // Verify gzip body decodes cleanly when Content-Encoding: gzip is set
            let raw_body =
                if req.headers.get("content-encoding").map(String::as_str) == Some("gzip") {
                    let mut decoder = GzDecoder::new(&req.body[..]);
                    let mut out = Vec::new();
                    decoder.read_to_end(&mut out).unwrap();
                    out
                } else {
                    req.body.clone()
                };
            let parsed: SyncRequest = serde_json::from_slice(&raw_body).unwrap();
            let acked: Vec<String> = parsed.ops.iter().map(|o| o.op_id.clone()).collect();
            MockHttpResponse::json(
                200,
                "OK",
                serde_json::json!({
                    "latestSeq": parsed.since_seq + parsed.ops.len() as u64,
                    "hasMore": false,
                    "ackedOpIds": acked,
                    "ops": [],
                })
                .to_string(),
            )
        }
        ("GET", "/v1/bootstrap") => {
            if req.headers.get("authorization").map(String::as_str) == Some("Bearer no-snap") {
                MockHttpResponse::text(404, "Not Found", "no snapshot")
            } else {
                let snap = CompactedSnapshot {
                    snapshot_seq: 42,
                    ..CompactedSnapshot::default()
                };
                MockHttpResponse::json(200, "OK", serde_json::to_string(&snap).unwrap())
            }
        }
        ("POST", "/v1/assets/missing") => {
            MockHttpResponse::json(200, "OK", r#"{"missing":["abc123"]}"#)
        }
        ("PUT", "/v1/assets/abc123") => MockHttpResponse::json(200, "OK", r#"{"stored":true}"#),
        ("GET", "/v1/assets/abc123") => {
            MockHttpResponse::bytes(200, "OK", "image/png", vec![0x89, b'P', b'N', b'G'])
        }
        _ => MockHttpResponse::text(404, "Not Found", "not found"),
    });

    assert!(matches!(
        HttpTransport::new(&server.base_url, "   "),
        Err(SyncError::NotConfigured(_))
    ));
    assert!(matches!(
        HttpTransport::new("http://example.com", "tok"),
        Err(SyncError::NotConfigured(_))
    ));

    let transport = HttpTransport::new(&server.base_url, "valid-tok").unwrap();

    // Small request stays uncompressed
    let small_resp = transport
        .post_sync(&SyncRequest {
            device_id: "dev00001".into(),
            since_seq: 0,
            limit: 100,
            ops: vec![],
        })
        .unwrap();
    assert_eq!(small_resp.latest_seq, 0);

    // Large compressible request (> 2 KiB) is gzipped
    let big_op = SyncRequestOp {
        op_id: "op-big".into(),
        payload: SyncOp::DeckUpsert {
            id: "d1".into(),
            name: "Deck ".repeat(600),
            color: "#7e6cff".into(),
            settings: DeckSettings::default(),
            created_at: 1_000,
            hlc: Hlc::new(1_000, 0, "dev00001").unwrap().to_string(),
        },
    };
    let big_resp = transport
        .post_sync(&SyncRequest {
            device_id: "dev00001".into(),
            since_seq: 1,
            limit: 100,
            ops: vec![big_op],
        })
        .unwrap();
    assert_eq!(big_resp.acked_op_ids, vec!["op-big"]);

    let captured = server.captured();
    assert_eq!(captured[0].headers.get("content-encoding"), None);
    assert_eq!(
        captured[1]
            .headers
            .get("content-encoding")
            .map(String::as_str),
        Some("gzip")
    );

    // Bootstrap 200 & 404
    let snap = transport.get_bootstrap().unwrap().unwrap();
    assert_eq!(snap.snapshot_seq, 42);
    let no_snap_transport = HttpTransport::new(&server.base_url, "no-snap").unwrap();
    assert!(no_snap_transport.get_bootstrap().unwrap().is_none());

    // Assets missing / put / get
    let missing = transport.post_missing_assets(&["abc123".into()]).unwrap();
    assert_eq!(missing, vec!["abc123"]);
    transport
        .put_asset("abc123", "image/png", &[0x89, b'P', b'N', b'G'])
        .unwrap();
    let downloaded = transport.get_asset("abc123").unwrap();
    assert_eq!(downloaded.mime, "image/png");
    assert_eq!(downloaded.bytes, vec![0x89, b'P', b'N', b'G']);

    // Error status mappings (401, 402, 500)
    let expired_t = HttpTransport::new(&server.base_url, "expired").unwrap();
    assert!(matches!(
        expired_t.post_sync(&SyncRequest {
            device_id: "dev00001".into(),
            since_seq: 0,
            limit: 10,
            ops: vec![],
        }),
        Err(SyncError::Unauthorized)
    ));

    let paywall_t = HttpTransport::new(&server.base_url, "paywall").unwrap();
    assert!(matches!(
        paywall_t.post_sync(&SyncRequest {
            device_id: "dev00001".into(),
            since_seq: 0,
            limit: 10,
            ops: vec![],
        }),
        Err(SyncError::SubscriptionRequired { message, upgrade_url })
            if message == "Upgrade needed" && upgrade_url.as_deref() == Some("https://rem.app/billing")
    ));

    let err_t = HttpTransport::new(&server.base_url, "server-err").unwrap();
    assert!(matches!(
        err_t.post_sync(&SyncRequest {
            device_id: "dev00001".into(),
            since_seq: 0,
            limit: 10,
            ops: vec![],
        }),
        Err(SyncError::Http { status: 500, .. })
    ));
}

#[test]
fn loopback_oauth_server_handles_edge_cases_and_full_run_loopback_oauth() {
    // Test 405, 404, state mismatch, error+description, missing code, timeout
    let server = LoopbackOAuthServer::bind().unwrap();
    let addr = server
        .redirect_uri()
        .trim_start_matches("http://")
        .trim_end_matches("/auth/callback")
        .to_owned();
    let addr_bg = addr.clone();
    let sender = thread::spawn(move || {
        // 1. POST -> 405 Method Not Allowed (server keeps waiting)
        let mut s1 = TcpStream::connect(&addr_bg).unwrap();
        s1.write_all(b"POST /auth/callback HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut r1 = String::new();
        let _ = s1.read_to_string(&mut r1);
        assert!(r1.contains("405"));

        // 2. Wrong path -> 404 Not Found (server keeps waiting)
        let mut s2 = TcpStream::connect(&addr_bg).unwrap();
        s2.write_all(b"GET /favicon.ico HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut r2 = String::new();
        let _ = s2.read_to_string(&mut r2);
        assert!(r2.contains("404"));

        // 3. Wrong state -> 400 Bad Request and terminates wait with Err
        let mut s3 = TcpStream::connect(&addr_bg).unwrap();
        s3.write_all(
            b"GET /auth/callback?code=abc&state=wrong HTTP/1.1\r\nHost: localhost\r\n\r\n",
        )
        .unwrap();
        let mut r3 = String::new();
        let _ = s3.read_to_string(&mut r3);
        assert!(r3.contains("400"));
    });
    let err = server
        .wait_for_code("expected-state", Duration::from_secs(5))
        .unwrap_err();
    assert!(err.to_string().contains("state mismatch"));
    sender.join().unwrap();

    // Error callback with error_description
    let server2 = LoopbackOAuthServer::bind().unwrap();
    let addr2 = server2
        .redirect_uri()
        .trim_start_matches("http://")
        .trim_end_matches("/auth/callback")
        .to_owned();
    let sender2 = thread::spawn(move || {
        let mut s = TcpStream::connect(&addr2).unwrap();
        s.write_all(
            b"GET /auth/callback?state=st2&error=access_denied&error_description=User+cancelled HTTP/1.1\r\nHost: localhost\r\n\r\n",
        )
        .unwrap();
    });
    let err2 = server2
        .wait_for_code("st2", Duration::from_secs(5))
        .unwrap_err();
    assert!(err2.to_string().contains("access_denied: User cancelled"));
    sender2.join().unwrap();

    // Missing code
    let server3 = LoopbackOAuthServer::bind().unwrap();
    let addr3 = server3
        .redirect_uri()
        .trim_start_matches("http://")
        .trim_end_matches("/auth/callback")
        .to_owned();
    let sender3 = thread::spawn(move || {
        let mut s = TcpStream::connect(&addr3).unwrap();
        s.write_all(b"GET /auth/callback?state=st3&code= HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
    });
    let err3 = server3
        .wait_for_code("st3", Duration::from_secs(5))
        .unwrap_err();
    assert!(err3.to_string().contains("authorization code"));
    sender3.join().unwrap();

    // Timeout
    let server4 = LoopbackOAuthServer::bind().unwrap();
    let err4 = server4
        .wait_for_code("st4", Duration::from_millis(60))
        .unwrap_err();
    assert!(err4.to_string().contains("timed out"));

    // Reject insecure browser URL without launching anything
    assert!(open_system_browser("http://evil.example.com/phish").is_err());
    assert!(open_system_browser("not a url").is_err());

    // Full end-to-end `run_loopback_oauth` against mock exchange server
    let mock_auth = MockHttpServer::start(|req| {
        assert_eq!(req.path, "/v1/auth/exchange");
        MockHttpResponse::json(200, "OK", sample_token_json("usr_oauth", "jwt-o", "rt-o"))
    });
    let creds = run_loopback_oauth(
        &mock_auth.base_url,
        OAuthProvider::Apple,
        "dev00001",
        5_000,
        Duration::from_secs(5),
        |authorize_url| {
            let parsed = url::Url::parse(authorize_url).unwrap();
            let mut redirect_uri = String::new();
            let mut state = String::new();
            for (k, v) in parsed.query_pairs() {
                if k == "redirect_uri" {
                    redirect_uri = v.into_owned();
                } else if k == "state" {
                    state = v.into_owned();
                }
            }
            let cb_addr = redirect_uri
                .trim_start_matches("http://")
                .trim_end_matches("/auth/callback")
                .to_owned();
            thread::spawn(move || {
                let mut s = TcpStream::connect(&cb_addr).unwrap();
                let req = format!(
                    "GET /auth/callback?code=live_code_99&state={state} HTTP/1.1\r\nHost: {cb_addr}\r\n\r\n"
                );
                let _ = s.write_all(req.as_bytes());
            });
            Ok(())
        },
    )
    .unwrap();
    assert_eq!(creds.account_id(), "usr_oauth");
    assert_eq!(creds.bearer_token(), "jwt-o");
}

#[test]
fn authenticated_session_http_wrappers_work_against_loopback_server() {
    let server = MockHttpServer::start(|req| match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/sync") => MockHttpResponse::json(
            200,
            "OK",
            r#"{"latestSeq":1,"hasMore":false,"ackedOpIds":[],"ops":[]}"#,
        ),
        ("GET", "/v1/account") => {
            MockHttpResponse::json(200, "OK", sample_account_json("usr_sess"))
        }
        ("POST", "/v1/trial/start") => {
            MockHttpResponse::json(200, "OK", sample_account_json("usr_sess"))
        }
        ("POST", "/v1/billing/polar/checkout") => {
            MockHttpResponse::json(200, "OK", r#"{"checkoutUrl":"https://polar.sh/chk"}"#)
        }
        ("POST", "/v1/billing/polar/portal") => {
            MockHttpResponse::json(200, "OK", r#"{"portalUrl":"https://polar.sh/prt"}"#)
        }
        ("POST", "/v1/billing/apple/verify") => {
            MockHttpResponse::json(200, "OK", sample_account_json("usr_sess"))
        }
        ("POST", "/v1/auth/logout") => MockHttpResponse::json(200, "OK", r#"{"ok":true}"#),
        ("DELETE", "/v1/account") => MockHttpResponse::json(200, "OK", r#"{"deleted":true}"#),
        _ => MockHttpResponse::text(404, "Not Found", "missing"),
    });

    let dir = TempDir::new().unwrap();
    let collection = Collection::open(dir.path().join("rem.sqlite")).unwrap();
    let store = MemoryCredentialStore::default();

    // Unconfigured collection errors cleanly
    assert!(matches!(
        sync_authenticated(&collection, &store, 1_000),
        Err(SyncError::NotConfigured(_))
    ));
    assert!(matches!(
        prepare_poke_auth(&collection, &store, 1_000, false),
        Err(SyncError::NotConfigured(_))
    ));

    let creds = StoredCredentials::OAuth {
        account_id: "usr_sess".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-live".into(),
        access_expires_at: 9_999_999,
        refresh_token: "rt-live".into(),
    };
    connect_collection(&collection, &store, &server.base_url, &creds, 1_000, false).unwrap();

    let poke_auth = prepare_poke_auth(&collection, &store, 1_000, false).unwrap();
    assert_eq!(poke_auth.access_token, "jwt-live");

    let report = sync_authenticated(&collection, &store, 1_000).unwrap();
    assert_eq!(report.latest_seq, 1);

    assert_eq!(
        fetch_account_authenticated(&collection, &store, 1_000)
            .unwrap()
            .id,
        "usr_sess"
    );
    assert_eq!(
        start_trial_authenticated(&collection, &store, 1_000)
            .unwrap()
            .id,
        "usr_sess"
    );
    assert_eq!(
        create_polar_checkout_authenticated(&collection, &store, 1_000).unwrap(),
        "https://polar.sh/chk"
    );
    assert_eq!(
        create_polar_portal_authenticated(&collection, &store, 1_000).unwrap(),
        "https://polar.sh/prt"
    );
    assert_eq!(
        verify_apple_transaction_authenticated(&collection, &store, "jws.tok", 1_000)
            .unwrap()
            .id,
        "usr_sess"
    );

    // Sign out preserves binding, then re-connect and delete cloud account
    sign_out(&collection, &store).unwrap();
    assert!(store.load(&server.base_url, "usr_sess").unwrap().is_none());

    connect_collection(&collection, &store, &server.base_url, &creds, 2_000, false).unwrap();
    delete_cloud_account(&collection, &store, 2_000).unwrap();
    assert!(collection.sync_state().unwrap().account_id.is_none());
}

#[test]
fn credentials_debug_redacts_secrets_and_error_display_covers_variants() {
    let oauth = StoredCredentials::OAuth {
        account_id: "usr_1".into(),
        email: Some("a@b.com".into()),
        provider: "google".into(),
        access_token: "super-secret-jwt".into(),
        access_expires_at: 10_000,
        refresh_token: "super-secret-refresh".into(),
    };
    let oauth_dbg = format!("{oauth:?}");
    assert!(oauth_dbg.contains("<redacted>"));
    assert!(!oauth_dbg.contains("super-secret-jwt"));
    assert!(!oauth_dbg.contains("super-secret-refresh"));
    assert!(oauth.needs_refresh(10_000, 0));
    assert!(!oauth.needs_refresh(5_000, 1_000));

    let dev = StoredCredentials::DevToken {
        account_id: "dev_1".into(),
        token: "secret-dev-token".into(),
    };
    let dev_dbg = format!("{dev:?}");
    assert!(dev_dbg.contains("<redacted>"));
    assert!(!dev_dbg.contains("secret-dev-token"));
    assert_eq!(dev.email(), None);
    assert!(!dev.needs_refresh(i64::MAX, 60_000));

    // Display formatting for SyncError variants
    let errs = [
        SyncError::NotConfigured("no url".into()),
        SyncError::NotAuthenticated("no creds".into()),
        SyncError::Unauthorized,
        SyncError::AccountMismatch {
            bound_server_url: "https://a.test".into(),
            bound_account_id: "u1".into(),
            incoming_server_url: "https://b.test".into(),
            incoming_account_id: "u2".into(),
        },
        SyncError::SubscriptionRequired {
            message: "upgrade".into(),
            upgrade_url: Some("https://rem.app".into()),
        },
        SyncError::OAuth("cancelled".into()),
        SyncError::CredentialStore("locked".into()),
        SyncError::Transport("timeout".into()),
        SyncError::Http {
            status: 502,
            message: "bad gateway".into(),
        },
        SyncError::InvalidResponse("bad json".into()),
        SyncError::PayloadTooLarge("too big".into()),
        SyncError::SubscriptionRequired {
            message: "upgrade".into(),
            upgrade_url: None,
        },
    ];
    for err in errs {
        assert!(!err.to_string().is_empty());
    }
}

#[test]
fn poke_listener_handles_pokes_keepalives_account_deleted_and_auth_rejections() {
    assert_eq!(
        build_poke_ws_url("https://sync.example.com/").unwrap(),
        "wss://sync.example.com/v1/sync/ws"
    );
    assert_eq!(
        build_poke_ws_url("http://127.0.0.1:8787").unwrap(),
        "ws://127.0.0.1:8787/v1/sync/ws"
    );
    assert!(build_poke_ws_url("http://insecure.example.com").is_err());

    assert_eq!(
        parse_poke_message(r#"{"type":"poke","latestSeq":77}"#),
        Some(77)
    );
    assert_eq!(
        parse_poke_message(r#"{"type":"other","latestSeq":77}"#),
        None
    );
    assert_eq!(parse_poke_message("not-json"), None);

    // 1. Live WebSocket poke server: receives poke, replies to text ping & WS ping, closes with 4001
    let ws_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let ws_port = ws_listener.local_addr().unwrap().port();
    let server_thread = thread::spawn(move || {
        let (stream, _) = ws_listener.accept().unwrap();
        let mut ws = accept(stream).unwrap();
        ws.send(Message::Text(r#"{"type":"poke","latestSeq":123}"#.into()))
            .unwrap();
        ws.send(Message::Text("pong".into())).unwrap();
        ws.send(Message::Text("ping".into())).unwrap();
        let reply = ws.read().unwrap();
        assert_eq!(reply, Message::Text("pong".into()));
        ws.send(Message::Ping(vec![1, 2, 3].into())).unwrap();
        let pong_reply = ws.read().unwrap();
        assert!(matches!(pong_reply, Message::Pong(_)));
        ws.send(Message::Close(Some(CloseFrame {
            code: CloseCode::Library(POKE_CLOSE_ACCOUNT_DELETED),
            reason: "account deleted".into(),
        })))
        .unwrap();
    });

    let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let events_cb = Arc::clone(&events);
    let url = format!("http://127.0.0.1:{ws_port}");
    let handle = spawn_poke_listener(
        move |_force_refresh| {
            Ok(PokeAuth {
                server_url: url.clone(),
                device_id: "dev00001".into(),
                access_token: "tok-ws".into(),
            })
        },
        move |ev| {
            events_cb.lock().unwrap().push(ev);
        },
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(100),
        },
    );

    // Wait for permanent shutdown triggered by close code 4001
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while !handle.is_finished() && std::time::Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(handle.is_finished());
    assert!(!handle.is_connected());
    handle.join();
    server_thread.join().unwrap();

    let got = events.lock().unwrap().clone();
    assert!(got.contains(&PokeEvent::Connected));
    assert!(got.contains(&PokeEvent::Poke { latest_seq: 123 }));
    assert!(got.contains(&PokeEvent::AccountDeleted));
    assert!(got.contains(&PokeEvent::Disconnected));

    // 2. HTTP 401 twice triggers force_refresh then SessionExpired and terminates
    let reject_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let reject_port = reject_listener.local_addr().unwrap().port();
    let reject_thread = thread::spawn(move || {
        for _ in 0..2 {
            let (mut stream, _) = reject_listener.accept().unwrap();
            let mut buf = [0u8; 1024];
            let _ = stream.read(&mut buf);
            let _ = stream.write_all(
                b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            );
        }
    });

    let force_calls = Arc::new(AtomicUsize::new(0));
    let force_calls_bg = Arc::clone(&force_calls);
    let reject_events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let reject_events_cb = Arc::clone(&reject_events);
    let reject_url = format!("http://127.0.0.1:{reject_port}");
    let reject_handle = spawn_poke_listener(
        move |force_refresh| {
            if force_refresh {
                force_calls_bg.fetch_add(1, Ordering::SeqCst);
            }
            Ok(PokeAuth {
                server_url: reject_url.clone(),
                device_id: "dev00001".into(),
                access_token: "expired".into(),
            })
        },
        move |ev| {
            reject_events_cb.lock().unwrap().push(ev);
        },
        PokeListenerConfig {
            ping_interval: Duration::from_secs(60),
            initial_backoff: Duration::from_millis(50),
            max_backoff: Duration::from_millis(50),
        },
    );

    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while !reject_handle.is_finished() && std::time::Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(reject_handle.is_finished());
    reject_handle.join();
    reject_thread.join().unwrap();

    assert_eq!(force_calls.load(Ordering::SeqCst), 1);
    let r_ev = reject_events.lock().unwrap().clone();
    assert_eq!(r_ev, vec![PokeEvent::AuthFailed, PokeEvent::SessionExpired]);

    // 3. auth_provider returning Unauthorized emits SessionExpired immediately without connecting
    let unauth_events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
    let unauth_cb = Arc::clone(&unauth_events);
    let unauth_handle = spawn_poke_listener(
        |_| Err(SyncError::Unauthorized),
        move |ev| unauth_cb.lock().unwrap().push(ev),
        PokeListenerConfig::default(),
    );
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    while !unauth_handle.is_finished() && std::time::Instant::now() < deadline {
        thread::sleep(Duration::from_millis(10));
    }
    assert!(unauth_handle.is_finished());
    assert_eq!(
        *unauth_events.lock().unwrap(),
        vec![PokeEvent::SessionExpired]
    );
}
