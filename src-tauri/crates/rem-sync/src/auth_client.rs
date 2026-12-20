use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
#[cfg(any(target_os = "macos", target_os = "linux"))]
use std::process::Command;
use std::time::{Duration, Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use reqwest::blocking::Client;
use reqwest::header::AUTHORIZATION;
use reqwest::StatusCode;
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;

use crate::credentials::{normalize_server_url, StoredCredentials};
use crate::error::SyncError;
use crate::protocol::{
    AccountProfile, AppleNativeAuthRequest, AuthProviders, AuthTokenResponse, LogoutRequest,
    OAuthProvider, PolarCheckoutResponse, PolarPortalResponse, TokenExchangeRequest,
    TokenRefreshRequest, VerifyAppleTransactionRequest, VerifyGooglePurchaseRequest,
};
use crate::session::WallClockAnchor;

const AUTH_CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const AUTH_HTTP_TIMEOUT: Duration = Duration::from_secs(30);
const REFRESH_HTTP_TIMEOUT: Duration = Duration::from_secs(12);
const MAX_CALLBACK_REQUEST_LINE_BYTES: usize = 8192;
const MAX_CALLBACK_HEADER_DRAIN_BYTES: usize = 16 * 1024;
const MAX_CALLBACK_READ_TIMEOUT: Duration = Duration::from_secs(2);
pub const DEFAULT_OAUTH_TIMEOUT: Duration = Duration::from_secs(180);

pub trait AuthClient: Send + Sync {
    fn fetch_providers(&self) -> Result<AuthProviders, SyncError>;
    fn exchange_code(
        &self,
        code: &str,
        code_verifier: &str,
        redirect_uri: &str,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError>;
    fn exchange_apple_native(
        &self,
        identity_token: &str,
        authorization_code: Option<&str>,
        nonce: &str,
        email: Option<&str>,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError>;
    fn refresh_token(
        &self,
        refresh_token: &str,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError>;
    fn logout(&self, refresh_token: &str) -> Result<(), SyncError>;
    fn get_account(&self, bearer_token: &str) -> Result<AccountProfile, SyncError>;
    fn start_trial(&self, bearer_token: &str) -> Result<AccountProfile, SyncError>;
    fn create_polar_checkout(&self, bearer_token: &str) -> Result<String, SyncError>;
    fn create_polar_portal(&self, bearer_token: &str) -> Result<String, SyncError>;
    fn verify_apple_transaction(
        &self,
        bearer_token: &str,
        signed_transaction_info: &str,
    ) -> Result<AccountProfile, SyncError>;
    fn verify_google_purchase(
        &self,
        access_token: &str,
        purchase_token: &str,
        product_id: &str,
    ) -> Result<AccountProfile, SyncError>;
    fn delete_account(&self, bearer_token: &str) -> Result<(), SyncError>;
}

#[derive(Debug, Clone)]
pub struct HttpAuthClient {
    base_url: String,
    client: Client,
}

impl HttpAuthClient {
    pub fn new(server_url: impl Into<String>) -> Result<Self, SyncError> {
        let base_url = normalize_server_url(&server_url.into());
        validate_server_url(&base_url)?;
        let client = Client::builder()
            .connect_timeout(AUTH_CONNECT_TIMEOUT)
            .timeout(AUTH_HTTP_TIMEOUT)
            .user_agent(concat!("rem-sync/", env!("CARGO_PKG_VERSION")))
            .build()
            .map_err(|error| SyncError::Transport(error.to_string()))?;
        Ok(Self { base_url, client })
    }

    fn endpoint(&self, path: &str) -> String {
        format!("{}{path}", self.base_url)
    }
}

pub fn validate_server_url(server_url: &str) -> Result<(), SyncError> {
    if server_url.trim().chars().any(char::is_control) {
        return Err(SyncError::NotConfigured(
            "sync server URL must not contain control characters".into(),
        ));
    }
    let trimmed = normalize_server_url(server_url);
    if trimmed.is_empty() {
        return Err(SyncError::NotConfigured(
            "sync server URL must not be blank".into(),
        ));
    }
    let parsed = Url::parse(&trimmed)
        .map_err(|err| SyncError::NotConfigured(format!("invalid sync server URL: {err}")))?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(SyncError::NotConfigured(
            "sync server URL must not include embedded credentials".into(),
        ));
    }
    if parsed.query().is_some() || parsed.fragment().is_some() {
        return Err(SyncError::NotConfigured(
            "sync server URL must not include query parameters or fragments".into(),
        ));
    }
    let scheme = parsed.scheme();
    let is_loopback = matches!(parsed.host_str(), Some("127.0.0.1" | "localhost"));
    if scheme != "https" && !(scheme == "http" && is_loopback) {
        return Err(SyncError::NotConfigured(
            "sync server URL must use https:// (or http://localhost / http://127.0.0.1 for local development)".into(),
        ));
    }
    Ok(())
}

impl AuthClient for HttpAuthClient {
    fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
        let response = self
            .client
            .get(self.endpoint("/v1/auth/providers"))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/auth/providers", response)?;
        response
            .json::<AuthProviders>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn exchange_code(
        &self,
        code: &str,
        code_verifier: &str,
        redirect_uri: &str,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/auth/exchange"))
            .json(&TokenExchangeRequest {
                code: code.to_owned(),
                code_verifier: code_verifier.to_owned(),
                redirect_uri: redirect_uri.to_owned(),
                device_id: device_id.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/auth/exchange", response)?;
        response
            .json::<AuthTokenResponse>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn exchange_apple_native(
        &self,
        identity_token: &str,
        authorization_code: Option<&str>,
        nonce: &str,
        email: Option<&str>,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/auth/apple/native"))
            .json(&AppleNativeAuthRequest {
                identity_token: identity_token.to_owned(),
                authorization_code: authorization_code.map(str::to_owned),
                nonce: nonce.to_owned(),
                email: email.map(str::to_owned),
                device_id: device_id.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/auth/apple/native", response)?;
        response
            .json::<AuthTokenResponse>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn refresh_token(
        &self,
        refresh_token: &str,
        device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/auth/refresh"))
            .timeout(REFRESH_HTTP_TIMEOUT)
            .json(&TokenRefreshRequest {
                refresh_token: refresh_token.to_owned(),
                device_id: device_id.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/auth/refresh", response)?;
        response
            .json::<AuthTokenResponse>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn logout(&self, refresh_token: &str) -> Result<(), SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/auth/logout"))
            .json(&LogoutRequest {
                refresh_token: refresh_token.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        check_auth_status("/v1/auth/logout", response)?;
        Ok(())
    }

    fn get_account(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
        let response = self
            .client
            .get(self.endpoint("/v1/account"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/account", response)?;
        response
            .json::<AccountProfile>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn start_trial(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/trial/start"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/trial/start", response)?;
        response
            .json::<AccountProfile>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn create_polar_checkout(&self, bearer_token: &str) -> Result<String, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/billing/polar/checkout"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/billing/polar/checkout", response)?;
        let parsed = response
            .json::<PolarCheckoutResponse>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))?;
        Ok(parsed.checkout_url)
    }

    fn create_polar_portal(&self, bearer_token: &str) -> Result<String, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/billing/polar/portal"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/billing/polar/portal", response)?;
        let parsed = response
            .json::<PolarPortalResponse>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))?;
        Ok(parsed.portal_url)
    }

    fn verify_apple_transaction(
        &self,
        bearer_token: &str,
        signed_transaction_info: &str,
    ) -> Result<AccountProfile, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/billing/apple/verify"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .json(&VerifyAppleTransactionRequest {
                signed_transaction_info: signed_transaction_info.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/billing/apple/verify", response)?;
        response
            .json::<AccountProfile>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn verify_google_purchase(
        &self,
        access_token: &str,
        purchase_token: &str,
        product_id: &str,
    ) -> Result<AccountProfile, SyncError> {
        let response = self
            .client
            .post(self.endpoint("/v1/billing/google/verify"))
            .header(AUTHORIZATION, format!("Bearer {}", access_token.trim()))
            .json(&VerifyGooglePurchaseRequest {
                purchase_token: purchase_token.to_owned(),
                product_id: product_id.to_owned(),
            })
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        let response = check_auth_status("/v1/billing/google/verify", response)?;
        response
            .json::<AccountProfile>()
            .map_err(|err| SyncError::InvalidResponse(err.to_string()))
    }

    fn delete_account(&self, bearer_token: &str) -> Result<(), SyncError> {
        let response = self
            .client
            .delete(self.endpoint("/v1/account"))
            .header(AUTHORIZATION, format!("Bearer {}", bearer_token.trim()))
            .send()
            .map_err(|err| SyncError::Transport(err.to_string()))?;
        check_auth_status("/v1/account", response)?;
        Ok(())
    }
}

#[derive(serde::Deserialize)]
struct ApiErrorBody {
    error: Option<String>,
    message: Option<String>,
}

pub(crate) fn format_api_error_body(body: &str) -> String {
    let parsed = serde_json::from_str::<ApiErrorBody>(body).ok();
    let code = parsed
        .as_ref()
        .and_then(|p| p.error.as_deref())
        .map(str::trim)
        .filter(|c| !c.is_empty());
    let message = parsed
        .as_ref()
        .and_then(|p| p.message.as_deref())
        .map(str::trim)
        .filter(|m| !m.is_empty());
    match (message, code) {
        (Some(msg), Some(code)) if !msg.contains(code) => format!("{msg} [{code}]"),
        (Some(msg), _) => msg.to_owned(),
        (None, Some(code)) => code.to_owned(),
        (None, None) => body.to_owned(),
    }
}

fn check_auth_status(
    endpoint: &str,
    response: reqwest::blocking::Response,
) -> Result<reqwest::blocking::Response, SyncError> {
    let status = response.status();
    if status.is_success() {
        return Ok(response);
    }
    let body = response.text().unwrap_or_default();
    let clean_message = format_api_error_body(&body);
    match status {
        StatusCode::UNAUTHORIZED => {
            log::warn!("rem-sync auth 401 on {endpoint}: {clean_message}");
            Err(SyncError::Unauthorized)
        }
        _ => Err(SyncError::Http {
            status: status.as_u16(),
            message: clean_message,
        }),
    }
}

#[derive(Debug, Clone)]
pub struct PkcePair {
    pub verifier: String,
    pub challenge: String,
}

pub fn generate_pkce_pair() -> PkcePair {
    let mut raw = [0u8; 32];
    raw[..16].copy_from_slice(Uuid::new_v4().as_bytes());
    raw[16..].copy_from_slice(Uuid::new_v4().as_bytes());
    let verifier = URL_SAFE_NO_PAD.encode(raw);
    let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
    PkcePair {
        verifier,
        challenge,
    }
}

pub fn generate_oauth_state() -> String {
    let mut raw = [0u8; 16];
    raw.copy_from_slice(Uuid::new_v4().as_bytes());
    URL_SAFE_NO_PAD.encode(raw)
}

pub fn build_authorize_url(
    server_url: &str,
    provider: OAuthProvider,
    redirect_uri: &str,
    code_challenge: &str,
    client_state: &str,
) -> Result<String, SyncError> {
    validate_server_url(server_url)?;
    let base = normalize_server_url(server_url);
    let mut url = Url::parse(&format!("{base}/v1/auth/{}/start", provider.as_str()))
        .map_err(|err| SyncError::OAuth(format!("invalid authorize URL: {err}")))?;
    url.query_pairs_mut()
        .append_pair("redirect_uri", redirect_uri)
        .append_pair("code_challenge", code_challenge)
        .append_pair("code_challenge_method", "S256")
        .append_pair("state", client_state);
    Ok(url.into())
}

/// Ephemeral `http://127.0.0.1:<port>/auth/callback` loopback receiver for desktop & CLI OAuth.
pub struct LoopbackOAuthServer {
    listener: TcpListener,
    port: u16,
    redirect_uri: String,
}

impl LoopbackOAuthServer {
    pub fn bind() -> Result<Self, SyncError> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .map_err(|err| SyncError::OAuth(format!("could not bind loopback callback: {err}")))?;
        let port = listener
            .local_addr()
            .map_err(|err| SyncError::OAuth(err.to_string()))?
            .port();
        listener
            .set_nonblocking(true)
            .map_err(|err| SyncError::OAuth(err.to_string()))?;
        Ok(Self {
            listener,
            port,
            redirect_uri: format!("http://127.0.0.1:{port}/auth/callback"),
        })
    }

    pub fn redirect_uri(&self) -> &str {
        &self.redirect_uri
    }

    pub fn wait_for_code(
        self,
        expected_state: &str,
        timeout: Duration,
    ) -> Result<String, SyncError> {
        let deadline = Instant::now() + timeout;
        loop {
            if Instant::now() >= deadline {
                return Err(SyncError::OAuth(
                    "sign-in timed out waiting for browser callback".into(),
                ));
            }
            match self.listener.accept() {
                Ok((stream, _)) => {
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    if remaining.is_zero() {
                        return Err(SyncError::OAuth(
                            "sign-in timed out waiting for browser callback".into(),
                        ));
                    }
                    if let Some(result) =
                        handle_callback_connection(stream, self.port, expected_state, remaining)
                    {
                        return result;
                    }
                }
                Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    if remaining.is_zero() {
                        return Err(SyncError::OAuth(
                            "sign-in timed out waiting for browser callback".into(),
                        ));
                    }
                    std::thread::sleep(remaining.min(Duration::from_millis(40)));
                }
                Err(err) => {
                    return Err(SyncError::OAuth(format!("callback accept failed: {err}")));
                }
            }
        }
    }
}

enum RequestLineRead {
    Line(String),
    EmptyOrTimedOut,
    Malformed,
}

fn read_request_line_bounded(
    stream: &mut TcpStream,
    max_bytes: usize,
    deadline: Instant,
) -> RequestLineRead {
    let mut line = Vec::with_capacity(256);
    let mut byte = [0u8; 1];
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return RequestLineRead::EmptyOrTimedOut;
        }
        let _ = stream.set_read_timeout(Some(remaining));
        match stream.read(&mut byte) {
            Ok(0) => {
                if line.is_empty() {
                    return RequestLineRead::EmptyOrTimedOut;
                }
                break;
            }
            Ok(_) => {
                line.push(byte[0]);
                if byte[0] == b'\n' {
                    break;
                }
                if line.len() > max_bytes {
                    return RequestLineRead::Malformed;
                }
            }
            Err(_) => return RequestLineRead::EmptyOrTimedOut,
        }
    }
    match String::from_utf8(line) {
        Ok(text) => RequestLineRead::Line(text),
        Err(_) => RequestLineRead::Malformed,
    }
}

fn drain_buffered_request_headers(stream: &mut TcpStream) {
    if stream.set_nonblocking(true).is_err() {
        return;
    }
    let mut scratch = [0u8; 1024];
    let mut drained = 0usize;
    while drained < MAX_CALLBACK_HEADER_DRAIN_BYTES {
        match stream.read(&mut scratch) {
            Ok(0) => break,
            Ok(n) => drained += n,
            Err(_) => break,
        }
    }
    let _ = stream.set_nonblocking(false);
}

fn parse_callback_target(target: &str, bound_port: u16) -> Option<Url> {
    if target.starts_with('/') {
        if target.starts_with("//") {
            return None;
        }
        return Url::parse(&format!("http://127.0.0.1:{bound_port}{target}")).ok();
    }
    // RFC 9112 §3.2.2 absolute-form (e.g. sent through an HTTP proxy): must target this listener.
    if target.len() >= 7 && target[..7].eq_ignore_ascii_case("http://") {
        let parsed = Url::parse(target).ok()?;
        if parsed.scheme() != "http" {
            return None;
        }
        if !parsed.username().is_empty() || parsed.password().is_some() {
            return None;
        }
        let host_ok = matches!(parsed.host_str(), Some("127.0.0.1" | "localhost"));
        if host_ok && parsed.port() == Some(bound_port) {
            return Some(parsed);
        }
    }
    None
}

fn handle_callback_connection(
    mut stream: TcpStream,
    bound_port: u16,
    expected_state: &str,
    remaining: Duration,
) -> Option<Result<String, SyncError>> {
    let read_budget = remaining.min(MAX_CALLBACK_READ_TIMEOUT);
    let conn_deadline = Instant::now() + read_budget;
    let _ = stream.set_nonblocking(false);
    let _ = stream.set_read_timeout(Some(read_budget));
    let _ = stream.set_write_timeout(Some(read_budget));

    let request_line = match read_request_line_bounded(
        &mut stream,
        MAX_CALLBACK_REQUEST_LINE_BYTES,
        conn_deadline,
    ) {
        RequestLineRead::Line(line) => line,
        RequestLineRead::EmptyOrTimedOut => return None,
        RequestLineRead::Malformed => {
            let _ = write_http_html(&mut stream, "400 Bad Request", "Malformed request.");
            return None;
        }
    };
    drain_buffered_request_headers(&mut stream);

    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let Some(path_and_query) = parts.next() else {
        let _ = write_http_html(&mut stream, "400 Bad Request", "Malformed request.");
        return None;
    };
    if method != "GET" {
        let _ = write_http_html(&mut stream, "405 Method Not Allowed", "Method not allowed.");
        return None;
    }

    let Some(parsed) = parse_callback_target(path_and_query, bound_port) else {
        let _ = write_http_html(&mut stream, "400 Bad Request", "Malformed request.");
        return None;
    };
    if parsed.path() != "/auth/callback" {
        let _ = write_http_html(&mut stream, "404 Not Found", "Not found.");
        return None;
    }

    let mut code: Option<String> = None;
    let mut state: Option<String> = None;
    let mut error: Option<String> = None;
    let mut error_description: Option<String> = None;
    for (k, v) in parsed.query_pairs() {
        match k.as_ref() {
            "code" => code = Some(v.into_owned()),
            "state" => state = Some(v.into_owned()),
            "error" => error = Some(v.into_owned()),
            "error_description" => error_description = Some(v.into_owned()),
            _ => {}
        }
    }

    if state.as_deref() != Some(expected_state) {
        let _ = write_http_html(
            &mut stream,
            "400 Bad Request",
            "Sign-in state mismatch. Please retry from rem.",
        );
        return Some(Err(SyncError::OAuth(
            "OAuth state mismatch on callback".into(),
        )));
    }

    if let Some(err_code) = error {
        let detail = error_description
            .map(|d| format!("{err_code}: {d}"))
            .unwrap_or(err_code);
        let _ = write_http_html(
            &mut stream,
            "200 OK",
            "Sign-in was cancelled or failed. You can close this tab and return to rem.",
        );
        return Some(Err(SyncError::OAuth(detail)));
    }

    let Some(code) = code.filter(|c| !c.is_empty()) else {
        let _ = write_http_html(
            &mut stream,
            "400 Bad Request",
            "Missing authorization code. Please retry from rem.",
        );
        return Some(Err(SyncError::OAuth(
            "callback did not include an authorization code".into(),
        )));
    };

    let _ = write_http_html(
        &mut stream,
        "200 OK",
        "Signed in to rem. You can close this tab and return to the app.",
    );
    Some(Ok(code))
}

fn write_http_html(stream: &mut TcpStream, status: &str, message: &str) -> std::io::Result<()> {
    let body = format!(
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>rem</title>\
         <style>body{{font-family:-apple-system,BlinkMacSystemFont,sans-serif;\
         max-width:460px;margin:80px auto;padding:0 24px;color:#1f1d1b;line-height:1.5}}\
         h1{{font-size:20px;margin-bottom:8px}}</style></head>\
         <body><h1>rem</h1><p>{message}</p></body></html>"
    );
    let response = format!(
        "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    stream.write_all(response.as_bytes())?;
    stream.flush()
}

fn validate_browser_url(url: &str) -> Result<String, SyncError> {
    if url.chars().any(char::is_control) {
        return Err(SyncError::OAuth(
            "browser URL must not contain control characters".into(),
        ));
    }
    let parsed =
        Url::parse(url).map_err(|err| SyncError::OAuth(format!("invalid browser URL: {err}")))?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(SyncError::OAuth(
            "refusing to open browser URL with embedded credentials".into(),
        ));
    }
    let scheme = parsed.scheme();
    let is_loopback = matches!(parsed.host_str(), Some("127.0.0.1" | "localhost"));
    if scheme != "https" && !(scheme == "http" && is_loopback) {
        return Err(SyncError::OAuth(
            "refusing to open non-HTTPS sign-in URL".into(),
        ));
    }
    Ok(parsed.into())
}

#[cfg(target_os = "windows")]
fn launch_windows_browser(url: &str) -> Result<(), SyncError> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;

    #[link(name = "shell32")]
    extern "system" {
        fn ShellExecuteW(
            hwnd: *mut std::ffi::c_void,
            lp_operation: *const u16,
            lp_file: *const u16,
            lp_parameters: *const u16,
            lp_directory: *const u16,
            n_show_cmd: i32,
        ) -> isize;
    }

    const SW_SHOWNORMAL: i32 = 1;
    let operation: Vec<u16> = OsStr::new("open")
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let file: Vec<u16> = OsStr::new(url)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();

    // SAFETY: `operation` and `file` are NUL-terminated UTF-16 buffers valid for the duration
    // of the FFI call; null pointers are permitted by Win32 `ShellExecuteW` for hwnd/params/dir.
    let result = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            operation.as_ptr(),
            file.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            SW_SHOWNORMAL,
        )
    };
    if result > 32 {
        Ok(())
    } else {
        Err(SyncError::OAuth(format!(
            "could not launch system browser (ShellExecuteW error {result})"
        )))
    }
}

pub fn open_system_browser(url: &str) -> Result<(), SyncError> {
    let canonical = validate_browser_url(url)?;

    #[cfg(target_os = "macos")]
    {
        let status = Command::new("open").arg(&canonical).status();
        match status {
            Ok(exit) if exit.success() => Ok(()),
            Ok(exit) => Err(SyncError::OAuth(format!(
                "system browser exited with status {exit}"
            ))),
            Err(err) => Err(SyncError::OAuth(format!(
                "could not launch system browser: {err}"
            ))),
        }
    }

    #[cfg(target_os = "linux")]
    {
        let status = Command::new("xdg-open").arg(&canonical).status();
        match status {
            Ok(exit) if exit.success() => Ok(()),
            Ok(exit) => Err(SyncError::OAuth(format!(
                "system browser exited with status {exit}"
            ))),
            Err(err) => Err(SyncError::OAuth(format!(
                "could not launch system browser: {err}"
            ))),
        }
    }

    #[cfg(target_os = "windows")]
    {
        launch_windows_browser(&canonical)
    }

    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        let _ = canonical;
        Err(SyncError::OAuth(
            "opening system browser directly is not supported on this platform; use native web authentication".into(),
        ))
    }
}

/// Complete browser OAuth login using an ephemeral loopback callback and PKCE.
pub fn run_loopback_oauth<F>(
    server_url: &str,
    provider: OAuthProvider,
    device_id: &str,
    now_ms: i64,
    timeout: Duration,
    on_authorize_url: F,
) -> Result<StoredCredentials, SyncError>
where
    F: FnOnce(&str) -> Result<(), SyncError>,
{
    let clock = WallClockAnchor::new(now_ms);
    let server = LoopbackOAuthServer::bind()?;
    let redirect_uri = server.redirect_uri().to_owned();
    let pkce = generate_pkce_pair();
    let state = generate_oauth_state();
    let authorize_url =
        build_authorize_url(server_url, provider, &redirect_uri, &pkce.challenge, &state)?;
    on_authorize_url(&authorize_url)?;

    let code = server.wait_for_code(&state, timeout)?;
    let auth_client = HttpAuthClient::new(server_url)?;
    let tokens = auth_client.exchange_code(&code, &pkce.verifier, &redirect_uri, device_id)?;
    Ok(StoredCredentials::from_oauth_response(tokens, clock.now_ms()).with_device_id(device_id))
}

#[cfg(test)]
mod tests {
    use super::{
        format_api_error_body, parse_callback_target, validate_browser_url, validate_server_url,
    };

    #[test]
    fn format_api_error_body_preserves_machine_error_codes() {
        assert_eq!(
            format_api_error_body(
                r#"{"error":"transaction_revoked","message":"This App Store transaction has been refunded or revoked."}"#
            ),
            "This App Store transaction has been refunded or revoked. [transaction_revoked]"
        );
        assert_eq!(
            format_api_error_body(
                r#"{"error":"transaction_expired","message":"This App Store subscription has expired."}"#
            ),
            "This App Store subscription has expired. [transaction_expired]"
        );
        assert_eq!(
            format_api_error_body(
                r#"{"error":"stale_transaction","message":"This App Store transaction is older than the latest billing state."}"#
            ),
            "This App Store transaction is older than the latest billing state. [stale_transaction]"
        );
        assert_eq!(
            format_api_error_body(r#"{"error":"transaction_revoked"}"#),
            "transaction_revoked"
        );
        assert_eq!(
            format_api_error_body(r#"{"message":"Human only"}"#),
            "Human only"
        );
        assert_eq!(
            format_api_error_body(r#"{"error":"rate_limited","message":"rate_limited"}"#),
            "rate_limited"
        );
        assert_eq!(format_api_error_body("raw body"), "raw body");
    }

    #[test]
    fn validate_server_url_rejects_userinfo_query_fragment_and_control_chars() {
        assert!(validate_server_url("https://sync.example.com").is_ok());
        assert!(validate_server_url("https://Sync.Example.com/").is_ok());
        assert!(validate_server_url("http://127.0.0.1:8787").is_ok());
        assert!(validate_server_url("http://localhost:8787").is_ok());

        for bad in [
            "https://sync.example.com?foo=bar",
            "https://sync.example.com/prefix?",
            "https://sync.example.com#frag",
            "http://127.0.0.1/prefix#",
            "https://user:pass@sync.example.com",
            "http://evil.com@localhost",
            "https://sync.example.com/\nfoo",
            "https://sync.example.com/\rfoo",
            "https://sync.example.com/\tfoo",
            "https://sync.example.com/\0foo",
        ] {
            assert!(
                validate_server_url(bad).is_err(),
                "expected validate_server_url to reject {bad:?}"
            );
        }
    }

    #[test]
    fn validate_browser_url_canonicalizes_and_rejects_control_chars_and_userinfo() {
        let oauth_url = "https://rem-sync.shettyh.fyi/v1/auth/google/start?redirect_uri=http%3A%2F%2F127.0.0.1%3A54321%2Fauth%2Fcallback&code_challenge=abc&code_challenge_method=S256&state=xyz";
        assert_eq!(validate_browser_url(oauth_url).unwrap(), oauth_url);
        assert_eq!(
            validate_browser_url("HTTPS://Example.COM/path?a=1&b=2").unwrap(),
            "https://example.com/path?a=1&b=2"
        );
        assert!(validate_browser_url("http://127.0.0.1:8787/v1/auth/google/start?a=1&b=2").is_ok());

        for bad in [
            "http://evil.example.com/phish",
            "https://user:secret@example.com/login",
            "https://example.com/login\r\n&calc.exe",
            "https://example.com/login\tfoo",
            "https://example.com/login\0foo",
            "javascript:alert(1)",
            "file:///etc/passwd",
        ] {
            assert!(
                validate_browser_url(bad).is_err(),
                "expected validate_browser_url to reject {bad:?}"
            );
        }
    }

    #[test]
    fn parse_callback_target_accepts_origin_and_loopback_absolute_form_only() {
        let origin = parse_callback_target("/auth/callback?code=c1&state=s1", 4321).unwrap();
        assert_eq!(origin.path(), "/auth/callback");

        let abs =
            parse_callback_target("http://127.0.0.1:4321/auth/callback?code=c2&state=s2", 4321)
                .unwrap();
        assert_eq!(abs.path(), "/auth/callback");

        let abs_localhost =
            parse_callback_target("http://localhost:4321/auth/callback?code=c3&state=s3", 4321)
                .unwrap();
        assert_eq!(abs_localhost.path(), "/auth/callback");

        for bad in [
            ":bad",
            "@evil.com/auth/callback?code=c&state=s",
            "//evil.com/auth/callback?code=c&state=s",
            "http://127.0.0.1:9999/auth/callback?code=c&state=s",
            "http://evil.com:4321/auth/callback?code=c&state=s",
            "http://user@127.0.0.1:4321/auth/callback?code=c&state=s",
            "https://127.0.0.1:4321/auth/callback?code=c&state=s",
        ] {
            assert!(
                parse_callback_target(bad, 4321).is_none(),
                "expected parse_callback_target to reject {bad:?}"
            );
        }
    }
}
