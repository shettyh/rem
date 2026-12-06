use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::process::{Command, Output, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use rem_core::Collection;
use serde_json::Value;
use tempfile::TempDir;

fn rem_cmd(db: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_rem"));
    cmd.env("REM_DATABASE_PATH", db)
        .env_remove("REM_SYNC_TOKEN");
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
    fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        listener.set_nonblocking(true).unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_bg = Arc::clone(&stop);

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
                                }
                            }
                        }
                        let mut body = vec![0u8; content_len];
                        if content_len > 0 {
                            let _ = reader.read_exact(&mut body);
                        }

                        let (status, resp_body) = if req_line.starts_with("POST /v1/sync") {
                            let parsed: Value =
                                serde_json::from_slice(&body).unwrap_or(Value::Null);
                            let acked: Vec<Value> = parsed["ops"]
                                .as_array()
                                .map(|ops| {
                                    ops.iter().filter_map(|o| o.get("opId").cloned()).collect()
                                })
                                .unwrap_or_default();
                            (
                                "200 OK",
                                serde_json::json!({
                                    "latestSeq": acked.len() as u64,
                                    "hasMore": false,
                                    "ackedOpIds": acked,
                                    "ops": []
                                })
                                .to_string(),
                            )
                        } else if req_line.starts_with("POST /v1/assets/missing") {
                            ("200 OK", r#"{"missing":[]}"#.to_owned())
                        } else if req_line.starts_with("GET /v1/bootstrap") {
                            ("404 Not Found", r#"{"error":"no_snapshot"}"#.to_owned())
                        } else {
                            ("200 OK", r#"{"ok":true}"#.to_owned())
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
    assert!(text.contains("mode\tlocal"));
    assert!(text.contains("signed_in\tfalse"));

    let status_json = run(rem_cmd(&db_path).args(["sync", "status", "--output", "json"]));
    assert!(status_json.status.success());
    let json = stdout_json(&status_json);
    assert_eq!(json["command"], "sync.status");
    assert_eq!(json["data"]["mode"], "local");
    assert_eq!(json["data"]["signedIn"], false);

    // Running sync in local mode fails cleanly
    let local_run = run(rem_cmd(&db_path).args(["sync", "run", "--output", "json"]));
    assert!(!local_run.status.success());

    // Bind collection to a local loopback sync server and sync via REM_SYNC_TOKEN
    let server = LoopbackSyncServer::start();
    {
        let coll = Collection::open(&db_path).unwrap();
        coll.create_deck("Rust", 1_000).unwrap();
        coll.enable_cloud_sync(&server.base_url, "dev-user", 1_010)
            .unwrap();
    }

    let status_cloud = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "dev-secret-tok")
        .args(["sync", "status"]));
    assert!(status_cloud.status.success());
    let cloud_text = String::from_utf8(status_cloud.stdout).unwrap();
    assert!(cloud_text.contains("mode\tcloud"));
    assert!(cloud_text.contains("signed_in\ttrue"));
    assert!(cloud_text.contains(&server.base_url));

    let sync_json = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "dev-secret-tok")
        .args(["sync", "run", "--output", "json"]));
    assert!(
        sync_json.status.success(),
        "{}",
        String::from_utf8_lossy(&sync_json.stderr)
    );
    let sync_body = stdout_json(&sync_json);
    assert_eq!(sync_body["command"], "sync.run");
    assert_eq!(sync_body["data"]["pushedOps"], 1);
    assert_eq!(sync_body["data"]["latestSeq"], 1);

    let sync_text = run(rem_cmd(&db_path)
        .env("REM_SYNC_TOKEN", "dev-secret-tok")
        .args(["sync", "run"]));
    assert!(sync_text.status.success());
    assert!(String::from_utf8(sync_text.stdout)
        .unwrap()
        .contains("synced\tpushed=0"));
}
