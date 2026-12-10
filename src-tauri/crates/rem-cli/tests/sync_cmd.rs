use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::process::{Command, Output, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use rem_core::Collection;
use serde_json::Value;
use tempfile::TempDir;

const TEST_TOKEN: &str = "dev-secret-tok";

fn rem_cmd(db: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_rem"));
    cmd.env("REM_DATABASE_PATH", db)
        .env_remove("REM_SYNC_TOKEN")
        .env_remove("HTTP_PROXY")
        .env_remove("HTTPS_PROXY")
        .env_remove("ALL_PROXY")
        .env_remove("http_proxy")
        .env_remove("https_proxy")
        .env_remove("all_proxy")
        .env("NO_PROXY", "127.0.0.1,localhost")
        .env("no_proxy", "127.0.0.1,localhost");
    cmd
}

fn run(cmd: &mut Command) -> Output {
    cmd.stdin(Stdio::null())
        .output()
        .expect("rem binary should execute")
}

fn stdout_json(output: &Output) -> Value {
    serde_json::from_slice(&output.stdout).expect("stdout should be JSON")
}

struct LoopbackSyncServer {
    base_url: String,
    stop: Arc<AtomicBool>,
    handle: Option<thread::JoinHandle<()>>,
}

impl LoopbackSyncServer {
    fn start(expected_token: &str) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        listener.set_nonblocking(true).unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_bg = Arc::clone(&stop);
        let seq = Arc::new(AtomicU64::new(0));
        let expected_auth = format!("Bearer {expected_token}");

        let handle = thread::spawn(move || {
            while !stop_bg.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        let _ = stream.set_nonblocking(false);
                        let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                        let mut reader = BufReader::new(&stream);
                        let mut req_line = String::new();
                        if reader.read_line(&mut req_line).unwrap_or(0) == 0 {
                            continue;
                        }
                        let mut content_len = 0usize;
                        let mut auth_header: Option<String> = None;
                        loop {
                            let mut line = String::new();
                            if reader.read_line(&mut line).unwrap_or(0) == 0 {
                                break;
                            }
                            let trimmed = line.trim();
                            if trimmed.is_empty() {
                                break;
                            }
                            if let Some((k, v)) = trimmed.split_once(':') {
                                if k.eq_ignore_ascii_case("content-length") {
                                    content_len = v.trim().parse().unwrap_or(0);
                                } else if k.eq_ignore_ascii_case("authorization") {
                                    auth_header = Some(v.trim().to_owned());
                                }
                            }
                        }
                        let mut body = vec![0u8; content_len];
                        if content_len > 0 {
                            let _ = reader.read_exact(&mut body);
                        }

                        let mut parts = req_line.split_whitespace();
                        let method = parts.next().unwrap_or("");
                        let route = parts.next().unwrap_or("").split('?').next().unwrap_or("");

                        let (status, resp_body) = if auth_header.as_deref()
                            != Some(expected_auth.as_str())
                        {
                            ("401 Unauthorized", r#"{"error":"unauthorized"}"#.to_owned())
                        } else {
                            match (method, route) {
                                ("POST", "/v1/sync") => {
                                    let parsed: Value =
                                        serde_json::from_slice(&body).unwrap_or(Value::Null);
                                    let acked: Vec<Value> = parsed["ops"]
                                        .as_array()
                                        .map(|ops| {
                                            ops.iter()
                                                .filter_map(|o| o.get("opId").cloned())
                                                .collect()
                                        })
                                        .unwrap_or_default();
                                    let added = acked.len() as u64;
                                    let latest_seq = seq.fetch_add(added, Ordering::AcqRel) + added;
                                    (
                                        "200 OK",
                                        serde_json::json!({
                                            "latestSeq": latest_seq,
                                            "hasMore": false,
                                            "ackedOpIds": acked,
                                            "ops": []
                                        })
                                        .to_string(),
                                    )
                                }
                                ("POST", "/v1/assets/missing") => {
                                    ("200 OK", r#"{"missing":[]}"#.to_owned())
                                }
                                ("GET", "/v1/bootstrap") => {
                                    ("404 Not Found", r#"{"error":"no_snapshot"}"#.to_owned())
                                }
                                _ => ("404 Not Found", r#"{"error":"not_found"}"#.to_owned()),
                            }
                        };

                        let resp = format!(
                            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{resp_body}",
                            resp_body.len()
                        );
                        let _ = stream.write_all(resp.as_bytes());
                        let _ = stream.flush();
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(_) => break,
                }
            }
        });

        Self {
            base_url: format!("http://127.0.0.1:{port}"),
            stop,
            handle: Some(handle),
        }
    }
}

impl Drop for LoopbackSyncServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

#[test]
fn sync_status_and_run_work_in_text_and_json_modes() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("rem.sqlite");

    // Local mode status (text & JSON)
    let status_text = run(rem_cmd(&db_path).args(["sync", "status"]));
    assert!(status_text.status.success());
    let text = String::from_utf8(status_text.stdout).unwrap();
    assert_eq!(
        text.lines().collect::<Vec<_>>(),
        vec![
            "mode\tlocal",
            "signed_in\tfalse",
            "last_seq\t0",
            "pending_outbox\t0",
        ]
    );

    let status_json = run(rem_cmd(&db_path).args(["sync", "status", "--output", "json"]));
    assert!(status_json.status.success());
    let json = stdout_json(&status_json);
    assert_eq!(json["version"], 1);
    assert_eq!(json["command"], "sync.status");
    assert_eq!(json["data"]["mode"], "local");
    assert!(json["data"]["serverUrl"].is_null());
    assert!(json["data"]["accountId"].is_null());
    assert_eq!(json["data"]["signedIn"], false);
    assert_eq!(json["data"]["lastSeq"], 0);
    assert_eq!(json["data"]["pendingOutbox"], 0);

    // Running sync in local mode fails with sync_not_configured (exit code 6)
    let local_run = run(rem_cmd(&db_path).args(["sync", "run", "--output", "json"]));
    assert_eq!(local_run.status.code(), Some(6));
    let local_err = stdout_json(&local_run);
    assert_eq!(local_err["version"], 1);
    assert_eq!(local_err["command"], "sync.run");
    assert_eq!(local_err["error"]["code"], "sync_not_configured");

    // Login with neither --provider nor --token is rejected by clap with usage_error (exit code 2)
    let bad_login = run(rem_cmd(&db_path).args(["sync", "login", "--output", "json"]));
    assert_eq!(bad_login.status.code(), Some(2));
    let login_err = stdout_json(&bad_login);
    assert_eq!(login_err["version"], 1);
    assert_eq!(login_err["command"], "sync.login");
    assert_eq!(login_err["error"]["code"], "usage_error");

    // Login with a blank --token reaches sync_login and fails with sync_not_authenticated (exit code 6)
    let blank_token_login =
        run(rem_cmd(&db_path).args(["sync", "login", "--token", "   ", "--output", "json"]));
    assert_eq!(blank_token_login.status.code(), Some(6));
    let blank_err = stdout_json(&blank_token_login);
    assert_eq!(blank_err["version"], 1);
    assert_eq!(blank_err["command"], "sync.login");
    assert_eq!(blank_err["error"]["code"], "sync_not_authenticated");

    // Bind collection to a local loopback sync server and sync via REM_SYNC_TOKEN
    let server = LoopbackSyncServer::start(TEST_TOKEN);
    {
        let coll = Collection::open(&db_path).unwrap();
        coll.create_deck("Rust", 1_000).unwrap();
        coll.enable_cloud_sync(&server.base_url, "dev-user", 1_010)
            .unwrap();
    }

    let server_line = format!("server\t{}", server.base_url);
    let status_cloud = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", TEST_TOKEN)
        .args(["sync", "status"]));
    assert!(status_cloud.status.success());
    let cloud_text = String::from_utf8(status_cloud.stdout).unwrap();
    assert_eq!(
        cloud_text.lines().collect::<Vec<_>>(),
        vec![
            "mode\tcloud",
            server_line.as_str(),
            "account\tdev-user",
            "signed_in\ttrue",
            "last_seq\t0",
            "pending_outbox\t1",
        ]
    );

    // Wrong bearer token is rejected by the server with 401 -> sync_unauthorized (exit code 6)
    let unauth_run = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "wrong-token")
        .args(["sync", "run", "--output", "json"]));
    assert_eq!(unauth_run.status.code(), Some(6));
    let unauth_err = stdout_json(&unauth_run);
    assert_eq!(unauth_err["command"], "sync.run");
    assert_eq!(unauth_err["error"]["code"], "sync_unauthorized");

    // Run #1 pushes the single queued op and advances server seq to 1
    let sync_json = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", TEST_TOKEN)
        .args(["sync", "run", "--output", "json"]));
    assert!(
        sync_json.status.success(),
        "{}",
        String::from_utf8_lossy(&sync_json.stderr)
    );
    let sync_body = stdout_json(&sync_json);
    assert_eq!(sync_body["version"], 1);
    assert_eq!(sync_body["command"], "sync.run");
    assert_eq!(sync_body["data"]["pushedOps"], 1);
    assert_eq!(sync_body["data"]["pulledOps"], 0);
    assert_eq!(sync_body["data"]["appliedOps"], 0);
    assert_eq!(sync_body["data"]["uploadedAssets"], 0);
    assert_eq!(sync_body["data"]["downloadedAssets"], 0);
    assert_eq!(sync_body["data"]["latestSeq"], 1);

    // Run #2 pushes nothing and preserves monotonic seq=1
    let sync_text = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", TEST_TOKEN)
        .args(["sync", "run"]));
    assert!(
        sync_text.status.success(),
        "{}",
        String::from_utf8_lossy(&sync_text.stderr)
    );
    assert_eq!(
        String::from_utf8(sync_text.stdout).unwrap().trim(),
        "synced\tpushed=0\tpulled=0\tapplied=0\tuploaded_assets=0\tdownloaded_assets=0\tseq=1"
    );

    // Post-sync status reflects seq=1 and cleared outbox
    let status_after = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", TEST_TOKEN)
        .args(["sync", "status"]));
    assert!(status_after.status.success());
    let after_text = String::from_utf8(status_after.stdout).unwrap();
    assert_eq!(
        after_text.lines().collect::<Vec<_>>(),
        vec![
            "mode\tcloud",
            server_line.as_str(),
            "account\tdev-user",
            "signed_in\ttrue",
            "last_seq\t1",
            "pending_outbox\t0",
        ]
    );
}

#[test]
fn sync_status_and_login_handle_env_token_consistently() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("rem.sqlite");

    // Local-only unconfigured collection must NOT report signedIn=true just because REM_SYNC_TOKEN is set.
    let local_status = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", TEST_TOKEN)
        .args(["sync", "status", "--output", "json"]));
    assert!(local_status.status.success());
    let local_json = stdout_json(&local_status);
    assert_eq!(local_json["data"]["mode"], "local");
    assert_eq!(local_json["data"]["signedIn"], false);

    // Blank REM_SYNC_TOKEN with neither --provider nor --token still fails with exit 2 (usage_error).
    let blank_env_login = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "   ")
        .args(["sync", "login", "--output", "json"]));
    assert_eq!(blank_env_login.status.code(), Some(2));
    assert_eq!(
        stdout_json(&blank_env_login)["error"]["code"],
        "usage_error"
    );

    // Non-empty REM_SYNC_TOKEN is accepted by `sync login` without --token (reaches server verification).
    let server = LoopbackSyncServer::start(TEST_TOKEN);
    let env_login = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "wrong-token")
        .args([
            "sync",
            "login",
            "--server",
            &server.base_url,
            "--output",
            "json",
        ]));
    assert_eq!(env_login.status.code(), Some(6));
    let env_err = stdout_json(&env_login);
    assert_eq!(env_err["command"], "sync.login");
    assert_eq!(env_err["error"]["code"], "sync_unauthorized");
}
