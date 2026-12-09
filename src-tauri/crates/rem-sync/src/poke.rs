use std::io::ErrorKind;
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde::Deserialize;
use tungstenite::client::IntoClientRequest;
use tungstenite::error::UrlError;
use tungstenite::handshake::client::{Request as WsRequest, Response as WsResponse};
use tungstenite::http::header::{HeaderValue, AUTHORIZATION};
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::stream::MaybeTlsStream;
use tungstenite::{client_tls, Error as WsError, HandshakeError, Message, WebSocket};
use url::Url;

use crate::auth_client::validate_server_url;
use crate::credentials::normalize_server_url;
use crate::error::SyncError;
use crate::session::PokeAuth;

pub const POKE_CLOSE_CONNECTION_LIMIT: u16 = 4000;
pub const POKE_CLOSE_ACCOUNT_DELETED: u16 = 4001;
const CONNECTION_LIMIT_MIN_COOLDOWN: Duration = Duration::from_secs(30);
const HEALTHY_SESSION_RESET_WINDOW: Duration = Duration::from_secs(10);
const MAX_REUSED_UNREFRESHED_401_HOPS: u8 = 2;
const SOCKET_POLL_TIMEOUT: Duration = Duration::from_millis(250);
const SOCKET_WRITE_TIMEOUT: Duration = Duration::from_secs(10);
const WS_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const WS_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PokeEvent {
    Connected,
    Disconnected,
    Poke { latest_seq: u64 },
    AuthFailed,
    SessionExpired,
    SubscriptionRequired,
    AccountDeleted,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PokeListenerConfig {
    /// Interval for sending `"ping"` text keepalives (server auto-responds `"pong"` without waking DO).
    pub ping_interval: Duration,
    /// Initial reconnect backoff after disconnect or transient error.
    pub initial_backoff: Duration,
    /// Maximum reconnect backoff cap.
    pub max_backoff: Duration,
}

impl Default for PokeListenerConfig {
    fn default() -> Self {
        Self {
            ping_interval: Duration::from_secs(45),
            initial_backoff: Duration::from_secs(1),
            max_backoff: Duration::from_secs(60),
        }
    }
}

/// Handle for a running background WebSocket poke listener thread.
/// Dropping the handle signals clean shutdown.
pub struct PokeListenerHandle {
    shutdown: Arc<AtomicBool>,
    connected: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl PokeListenerHandle {
    pub fn is_connected(&self) -> bool {
        self.connected.load(Ordering::Acquire)
    }

    pub fn is_finished(&self) -> bool {
        self.thread
            .as_ref()
            .is_none_or(|handle| handle.is_finished())
    }

    pub fn stop(&self) {
        self.shutdown.store(true, Ordering::Release);
    }

    pub fn join(mut self) {
        self.stop();
        if let Some(handle) = self.thread.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for PokeListenerHandle {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Convert a validated sync `server_url` (`https://...` or loopback `http://...`) into the
/// WebSocket poke endpoint `wss://.../v1/sync/ws` (or `ws://.../v1/sync/ws`).
pub fn build_poke_ws_url(server_url: &str) -> Result<String, SyncError> {
    let base = normalize_server_url(server_url);
    validate_server_url(&base)?;
    let mut url = Url::parse(&format!("{base}/v1/sync/ws"))
        .map_err(|err| SyncError::NotConfigured(format!("invalid sync server URL: {err}")))?;
    let ws_scheme = match url.scheme() {
        "https" => "wss",
        "http" => "ws",
        other => {
            return Err(SyncError::NotConfigured(format!(
                "unsupported server URL scheme: {other}"
            )));
        }
    };
    url.set_scheme(ws_scheme)
        .map_err(|_| SyncError::NotConfigured("failed to build WebSocket URL".into()))?;
    Ok(url.into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PokeFrame {
    #[serde(rename = "type")]
    kind: String,
    latest_seq: Option<u64>,
}

/// Parse a server text frame into `Some(latest_seq)` if it is `{"type":"poke","latestSeq":N}`.
pub fn parse_poke_message(text: &str) -> Option<u64> {
    let frame: PokeFrame = serde_json::from_str(text).ok()?;
    if frame.kind == "poke" {
        frame.latest_seq
    } else {
        None
    }
}

/// Spawn a lightweight background WebSocket listener for `GET /v1/sync/ws`.
///
/// - `auth_provider(force_refresh)`: returns fresh `{ server_url, device_id, access_token }`.
///   Called with `force_refresh = false` normally and `true` after an HTTP 401 handshake rejection.
/// - `on_event`: invoked on connect, disconnect, poke frames, auth/subscription errors, and account deletion.
pub fn spawn_poke_listener<AuthFn, EventFn>(
    auth_provider: AuthFn,
    on_event: EventFn,
    config: PokeListenerConfig,
) -> PokeListenerHandle
where
    AuthFn: Fn(bool) -> Result<PokeAuth, SyncError> + Send + 'static,
    EventFn: Fn(PokeEvent) + Send + 'static,
{
    spawn_poke_listener_with_retry(
        move |force_refresh, _failed_token| auth_provider(force_refresh),
        on_event,
        config,
    )
}

/// Like [`spawn_poke_listener`], but passes the rejected bearer token (`Option<&str>`) to
/// `auth_provider` on a 401-triggered `force_refresh` so the provider can skip needless token
/// rotation when Keychain already holds a newer, unexpired access token.
pub fn spawn_poke_listener_with_retry<AuthFn, EventFn>(
    auth_provider: AuthFn,
    on_event: EventFn,
    config: PokeListenerConfig,
) -> PokeListenerHandle
where
    AuthFn: Fn(bool, Option<&str>) -> Result<PokeAuth, SyncError> + Send + 'static,
    EventFn: Fn(PokeEvent) + Send + 'static,
{
    let shutdown = Arc::new(AtomicBool::new(false));
    let connected = Arc::new(AtomicBool::new(false));

    let shutdown_bg = Arc::clone(&shutdown);
    let connected_bg = Arc::clone(&connected);

    let thread = thread::spawn(move || {
        run_poke_loop(auth_provider, on_event, config, shutdown_bg, connected_bg);
    });

    PokeListenerHandle {
        shutdown,
        connected,
        thread: Some(thread),
    }
}

fn run_poke_loop<AuthFn, EventFn>(
    auth_provider: AuthFn,
    on_event: EventFn,
    config: PokeListenerConfig,
    shutdown: Arc<AtomicBool>,
    connected: Arc<AtomicBool>,
) where
    AuthFn: Fn(bool, Option<&str>) -> Result<PokeAuth, SyncError>,
    EventFn: Fn(PokeEvent),
{
    let initial_backoff = config.initial_backoff.max(Duration::from_millis(50));
    let mut backoff = initial_backoff;
    let max_backoff = config.max_backoff.max(backoff);
    let mut consecutive_limit_closes: u32 = 0;
    let mut force_refresh = false;
    let mut failed_access_token: Option<String> = None;
    let mut reused_401_hops: u8 = 0;

    while !shutdown.load(Ordering::Acquire) {
        let used_force_refresh = force_refresh;
        let prev_failed_token = if force_refresh {
            failed_access_token.clone()
        } else {
            None
        };
        let auth = match auth_provider(force_refresh, prev_failed_token.as_deref()) {
            Ok(auth) => {
                force_refresh = false;
                failed_access_token = None;
                auth
            }
            Err(SyncError::NotConfigured(_)) | Err(SyncError::NotAuthenticated(_)) => {
                on_event(PokeEvent::AuthFailed);
                break;
            }
            Err(SyncError::Unauthorized) => {
                // `auth_provider` already attempted refresh-and-persist; 401 here means the
                // refresh token itself was rejected. Stop looping so we don't hammer /refresh.
                on_event(PokeEvent::SessionExpired);
                break;
            }
            Err(SyncError::SubscriptionRequired { .. }) => {
                force_refresh = false;
                failed_access_token = None;
                reused_401_hops = 0;
                on_event(PokeEvent::SubscriptionRequired);
                sleep_interruptible(max_backoff, &shutdown);
                continue;
            }
            Err(err) => {
                log::warn!("poke auth provider transient error: {err}");
                // Preserve `force_refresh` and `failed_access_token` across transient errors
                // (e.g. 503/network/Keychain lock) so the next attempt retries refreshing instead
                // of re-sending the already-rejected access token to `/v1/sync/ws`.
                sleep_interruptible(backoff, &shutdown);
                backoff = backoff.saturating_mul(2).min(max_backoff);
                continue;
            }
        };

        let ws_url = match build_poke_ws_url(&auth.server_url) {
            Ok(url) => url,
            Err(_) => {
                sleep_interruptible(max_backoff, &shutdown);
                continue;
            }
        };

        let mut request = match ws_url.into_client_request() {
            Ok(req) => req,
            Err(_) => {
                sleep_interruptible(max_backoff, &shutdown);
                continue;
            }
        };
        let Ok(auth_val) = HeaderValue::from_str(&format!("Bearer {}", auth.access_token.trim()))
        else {
            on_event(PokeEvent::AuthFailed);
            sleep_interruptible(max_backoff, &shutdown);
            continue;
        };
        let Ok(device_val) = HeaderValue::from_str(auth.device_id.trim()) else {
            sleep_interruptible(max_backoff, &shutdown);
            continue;
        };
        request.headers_mut().insert(AUTHORIZATION, auth_val);
        request.headers_mut().insert("X-Rem-Device-Id", device_val);

        ensure_rustls_crypto_provider();
        let mut socket = match connect_ws_with_timeout(request, &shutdown) {
            Ok((socket, _response)) => socket,
            Err(WsError::Http(resp)) => {
                match resp.status().as_u16() {
                    401 => {
                        let reused_different_unrefreshed = used_force_refresh
                            && !auth.refreshed
                            && reused_401_hops < MAX_REUSED_UNREFRESHED_401_HOPS
                            && prev_failed_token
                                .as_deref()
                                .map(str::trim)
                                .is_some_and(|prev| prev != auth.access_token.trim());
                        if used_force_refresh && !reused_different_unrefreshed {
                            log::warn!(
                                "poke WS upgrade returned 401 immediately after force_refresh; emitting SessionExpired"
                            );
                            on_event(PokeEvent::SessionExpired);
                            break;
                        }
                        if reused_different_unrefreshed {
                            reused_401_hops = reused_401_hops.saturating_add(1);
                        } else {
                            reused_401_hops = 0;
                        }
                        force_refresh = true;
                        failed_access_token = Some(auth.access_token.clone());
                        on_event(PokeEvent::AuthFailed);
                        sleep_interruptible(backoff, &shutdown);
                        backoff = backoff.saturating_mul(2).min(max_backoff);
                    }
                    402 => {
                        reused_401_hops = 0;
                        on_event(PokeEvent::SubscriptionRequired);
                        sleep_interruptible(max_backoff, &shutdown);
                    }
                    status => {
                        reused_401_hops = 0;
                        log::warn!("poke WS upgrade failed with HTTP {status}");
                        sleep_interruptible(backoff, &shutdown);
                        backoff = backoff.saturating_mul(2).min(max_backoff);
                    }
                }
                continue;
            }
            Err(err) => {
                reused_401_hops = 0;
                log::warn!("poke WS connect error: {err}");
                sleep_interruptible(backoff, &shutdown);
                backoff = backoff.saturating_mul(2).min(max_backoff);
                continue;
            }
        };

        set_socket_timeouts(
            socket.get_ref(),
            Some(SOCKET_POLL_TIMEOUT),
            Some(SOCKET_WRITE_TIMEOUT),
        );
        reused_401_hops = 0;
        connected.store(true, Ordering::Release);
        on_event(PokeEvent::Connected);

        let connected_at = Instant::now();
        let mut last_ping = connected_at;
        let mut permanent_stop = false;
        let mut close_code: Option<u16> = None;

        while !shutdown.load(Ordering::Acquire) {
            if last_ping.elapsed() >= config.ping_interval {
                if socket.send(Message::Text("ping".into())).is_err() {
                    break;
                }
                last_ping = Instant::now();
            }

            match socket.read() {
                Ok(Message::Text(text)) => {
                    let s = text.as_str();
                    if s == "pong" {
                        continue;
                    }
                    if s == "ping" {
                        if socket.send(Message::Text("pong".into())).is_err() {
                            break;
                        }
                        continue;
                    }
                    if let Some(latest_seq) = parse_poke_message(s) {
                        on_event(PokeEvent::Poke { latest_seq });
                    }
                }
                Ok(Message::Ping(payload)) => {
                    if socket.send(Message::Pong(payload)).is_err() {
                        break;
                    }
                }
                Ok(Message::Pong(_)) | Ok(Message::Binary(_)) | Ok(Message::Frame(_)) => {}
                Ok(Message::Close(frame)) => {
                    close_code = frame.as_ref().and_then(|f| match f.code {
                        CloseCode::Library(code) => Some(code),
                        _ => None,
                    });
                    if close_code == Some(POKE_CLOSE_ACCOUNT_DELETED) {
                        permanent_stop = true;
                        on_event(PokeEvent::AccountDeleted);
                    }
                    break;
                }
                Err(WsError::Io(ref err))
                    if matches!(err.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) =>
                {
                    continue;
                }
                Err(_) => break,
            }
        }

        let _ = socket.close(None);
        connected.store(false, Ordering::Release);
        on_event(PokeEvent::Disconnected);

        if permanent_stop || shutdown.load(Ordering::Acquire) {
            break;
        }
        let delay = if close_code == Some(POKE_CLOSE_CONNECTION_LIMIT) {
            let cooldown_floor = CONNECTION_LIMIT_MIN_COOLDOWN.min(max_backoff);
            if connected_at.elapsed() >= cooldown_floor {
                consecutive_limit_closes = 0;
            }
            let delay = connection_limit_backoff(max_backoff, consecutive_limit_closes);
            consecutive_limit_closes = consecutive_limit_closes.saturating_add(1);
            backoff = initial_backoff;
            delay
        } else {
            // Includes close code 4002 (session_revoked / entitlement_revoked), which stays
            // reconnectable so the next upgrade handshake cleanly hits HTTP 401/402.
            // Only reset backoff after a connection stayed healthy long enough; immediate
            // disconnect loops must still back off exponentially.
            consecutive_limit_closes = 0;
            let healthy_window = HEALTHY_SESSION_RESET_WINDOW.min(max_backoff);
            if connected_at.elapsed() >= healthy_window {
                backoff = initial_backoff;
            }
            let delay = backoff;
            backoff = backoff.saturating_mul(2).min(max_backoff);
            delay
        };
        sleep_interruptible(delay, &shutdown);
    }
}

/// Compute a longer cooldown after server close code `4000` (`connection_limit`) so competing
/// instances sharing a `deviceId` do not evict each other round-robin at 1s intervals.
fn connection_limit_backoff(max_backoff: Duration, consecutive_limit_closes: u32) -> Duration {
    let base = CONNECTION_LIMIT_MIN_COOLDOWN.min(max_backoff);
    let factor = 1u32 << consecutive_limit_closes.min(3);
    base.saturating_mul(factor).min(max_backoff)
}

fn connect_ws_with_timeout(
    request: WsRequest,
    shutdown: &AtomicBool,
) -> Result<(WebSocket<MaybeTlsStream<TcpStream>>, WsResponse), WsError> {
    let uri = request.uri();
    let host = uri.host().ok_or(WsError::Url(UrlError::NoHostName))?;
    let port = uri.port_u16().unwrap_or_else(|| match uri.scheme_str() {
        Some("wss") => 443,
        _ => 80,
    });
    let host_for_dns = host.trim_start_matches('[').trim_end_matches(']');
    let addrs: Vec<SocketAddr> = (host_for_dns, port).to_socket_addrs()?.collect();
    if addrs.is_empty() {
        return Err(WsError::Url(UrlError::UnableToConnect(uri.to_string())));
    }

    let per_addr_timeout = WS_CONNECT_TIMEOUT
        .checked_div(addrs.len().min(3) as u32)
        .unwrap_or(WS_CONNECT_TIMEOUT)
        .max(Duration::from_secs(2));
    let mut last_err = None;
    let mut connected_stream = None;
    for addr in addrs {
        if shutdown.load(Ordering::Acquire) {
            return Err(WsError::Io(std::io::Error::new(
                ErrorKind::Interrupted,
                "poke listener shutting down",
            )));
        }
        match TcpStream::connect_timeout(&addr, per_addr_timeout) {
            Ok(stream) => {
                connected_stream = Some(stream);
                break;
            }
            Err(err) => {
                last_err = Some(err);
            }
        }
    }

    let stream = match connected_stream {
        Some(stream) => stream,
        None => {
            return Err(match last_err {
                Some(err) => WsError::Io(err),
                None => WsError::Url(UrlError::UnableToConnect(uri.to_string())),
            });
        }
    };
    let _ = stream.set_nodelay(true);
    let _ = stream.set_read_timeout(Some(WS_HANDSHAKE_TIMEOUT));
    let _ = stream.set_write_timeout(Some(WS_HANDSHAKE_TIMEOUT));

    match client_tls(request, stream) {
        Ok(pair) => Ok(pair),
        Err(HandshakeError::Failure(err)) => Err(err),
        Err(HandshakeError::Interrupted(_)) => Err(WsError::Io(std::io::Error::new(
            ErrorKind::TimedOut,
            "WebSocket handshake interrupted",
        ))),
    }
}

fn set_socket_timeouts(
    stream: &MaybeTlsStream<TcpStream>,
    read_timeout: Option<Duration>,
    write_timeout: Option<Duration>,
) {
    match stream {
        MaybeTlsStream::Plain(tcp) => {
            let _ = tcp.set_read_timeout(read_timeout);
            let _ = tcp.set_write_timeout(write_timeout);
        }
        MaybeTlsStream::Rustls(tls) => {
            let _ = tls.get_ref().set_read_timeout(read_timeout);
            let _ = tls.get_ref().set_write_timeout(write_timeout);
        }
        _ => {}
    }
}

/// Install a process-default `rustls` crypto provider if one has not been installed yet.
///
/// In the full workspace binary (`app`), Cargo feature unification enables both `aws_lc_rs`
/// (via `reqwest`) and `ring` (via `tauri-plugin-updater`) on `rustls 0.23`. Calling
/// `tungstenite::connect` on `wss://` without an explicit default provider would panic inside
/// `rustls::ClientConfig::builder()`.
fn ensure_rustls_crypto_provider() {
    if rustls::crypto::CryptoProvider::get_default().is_none() {
        let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
    }
}

fn sleep_interruptible(duration: Duration, shutdown: &AtomicBool) {
    let deadline = Instant::now().checked_add(duration);
    while !shutdown.load(Ordering::Acquire) {
        let step = match deadline {
            Some(dl) => {
                let now = Instant::now();
                if now >= dl {
                    break;
                }
                (dl - now).min(Duration::from_millis(100))
            }
            None => Duration::from_millis(100),
        };
        thread::sleep(step);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installs_rustls_default_crypto_provider_idempotently() {
        ensure_rustls_crypto_provider();
        ensure_rustls_crypto_provider();
        assert!(rustls::crypto::CryptoProvider::get_default().is_some());
    }

    #[test]
    fn connection_limit_close_applies_long_cooldown_capped_at_max_backoff() {
        let default_cfg = PokeListenerConfig::default();
        assert_eq!(
            connection_limit_backoff(default_cfg.max_backoff, 0),
            Duration::from_secs(30)
        );
        assert_eq!(
            connection_limit_backoff(default_cfg.max_backoff, 1),
            Duration::from_secs(60)
        );
        assert_eq!(
            connection_limit_backoff(default_cfg.max_backoff, 5),
            Duration::from_secs(60)
        );
        // Respects smaller explicit max_backoff bounds (e.g. in tests).
        assert_eq!(
            connection_limit_backoff(Duration::from_millis(300), 0),
            Duration::from_millis(300)
        );
    }

    #[test]
    fn close_4000_waits_cooldown_while_4002_reconnects_and_4001_stops() {
        use std::net::TcpListener;
        use std::sync::Mutex;
        use tungstenite::accept;
        use tungstenite::protocol::CloseFrame;

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server_url = format!("http://{addr}");

        let accept_times = Arc::new(Mutex::new(Vec::<Instant>::new()));
        let accept_times_srv = Arc::clone(&accept_times);
        let server = thread::spawn(move || {
            let codes = [
                (POKE_CLOSE_CONNECTION_LIMIT, "connection_limit"),
                (4002, "session_revoked"),
                (POKE_CLOSE_ACCOUNT_DELETED, "account_deleted"),
            ];
            for (code, reason) in codes {
                let (stream, _) = listener.accept().unwrap();
                accept_times_srv.lock().unwrap().push(Instant::now());
                let mut ws = accept(stream).unwrap();
                let _ = ws.close(Some(CloseFrame {
                    code: CloseCode::Library(code),
                    reason: reason.into(),
                }));
                let _ = ws.flush();
            }
        });

        let events = Arc::new(Mutex::new(Vec::<PokeEvent>::new()));
        let events_bg = Arc::clone(&events);
        let handle = spawn_poke_listener(
            move |_| {
                Ok(PokeAuth {
                    server_url: server_url.clone(),
                    device_id: "dev12345".into(),
                    access_token: "tok".into(),
                    refreshed: false,
                })
            },
            move |event| events_bg.lock().unwrap().push(event),
            PokeListenerConfig {
                ping_interval: Duration::from_secs(10),
                initial_backoff: Duration::from_millis(50),
                max_backoff: Duration::from_millis(350),
            },
        );

        server.join().unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline && !handle.is_finished() {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(handle.is_finished(), "listener should stop after 4001");
        handle.join();

        let times = accept_times.lock().unwrap().clone();
        assert_eq!(times.len(), 3);
        let gap_after_4000 = times[1].duration_since(times[0]);
        let gap_after_4002 = times[2].duration_since(times[1]);
        assert!(
            gap_after_4000 >= Duration::from_millis(280),
            "expected >= 280ms cooldown after close 4000, got {gap_after_4000:?}"
        );
        assert!(
            gap_after_4002 < gap_after_4000,
            "expected close 4002 to reconnect faster than close 4000 (4002={gap_after_4002:?}, 4000={gap_after_4000:?})"
        );
        assert!(events.lock().unwrap().contains(&PokeEvent::AccountDeleted));
    }
}
