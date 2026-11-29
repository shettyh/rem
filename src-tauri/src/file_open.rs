use rem_core::{ApkgImportPreview, ApkgImportResult, Collection};
use serde::Serialize;
use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tauri::State;
#[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
use tauri::{AppHandle, Emitter, Manager};

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
pub const OPEN_APKG_EVENT: &str = "rem://open-apkg";
const MAX_APKG_BYTES: u64 = 512 * 1024 * 1024;
const MAX_TRACKED_FILES: usize = 64;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenedApkgFile {
    pub id: String,
    pub file_name: String,
}

#[derive(Debug, Default)]
struct OpenFileQueue {
    ready: bool,
    next_id: u64,
    pending: VecDeque<OpenedApkgFile>,
    approved: HashMap<String, PathBuf>,
}

/// Coordinates OS file-open handoff (cold-start CLI args / macOS `RunEvent::Opened`
/// and warm-start open events) without exposing arbitrary filesystem paths to the webview.
#[derive(Default)]
pub struct OpenFileState {
    inner: Mutex<OpenFileQueue>,
}

impl OpenFileState {
    /// Parses startup CLI arguments (Windows / Linux file association launches) and
    /// queues any supported `.apkg` / `.colpkg` paths.
    pub fn ingest_cli_args<I, S>(&self, args: I) -> Vec<OpenedApkgFile>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        let mut accepted = Vec::new();
        for arg in args {
            if let Some(path) = parse_cli_arg_path(arg.as_ref()) {
                if let Some((entry, _)) = self.enqueue_path(path) {
                    accepted.push(entry);
                }
            }
        }
        accepted
    }

    /// Registers an OS-opened path if it is a supported `.apkg` or `.colpkg` file.
    ///
    /// Returns `Some((entry, should_emit))` where `should_emit` is `true` only once the
    /// frontend has signaled readiness (warm start) and `false` during cold start.
    pub fn enqueue_path(&self, path: PathBuf) -> Option<(OpenedApkgFile, bool)> {
        if !is_supported_anki_package_path(&path) {
            return None;
        }
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());

        if let Some(existing) = guard
            .pending
            .iter()
            .find(|entry| guard.approved.get(&entry.id) == Some(&path))
            .cloned()
        {
            return Some((existing, guard.ready));
        }

        if guard.approved.len() >= MAX_TRACKED_FILES {
            if let Some(oldest) = guard.pending.pop_front() {
                guard.approved.remove(&oldest.id);
            } else if let Some(first_key) = guard.approved.keys().next().cloned() {
                guard.approved.remove(&first_key);
            }
        }

        guard.next_id += 1;
        let id = format!("open-apkg-{}", guard.next_id);
        let file_name = path
            .file_name()
            .and_then(|name| name.to_str())
            .filter(|name| !name.is_empty())
            .unwrap_or("deck.apkg")
            .to_owned();
        let entry = OpenedApkgFile {
            id: id.clone(),
            file_name,
        };
        guard.approved.insert(id, path);
        guard.pending.push_back(entry.clone());
        Some((entry, guard.ready))
    }

    /// Marks the frontend listener as ready and returns all currently pending files.
    ///
    /// Pending files stay tracked until explicitly imported or dismissed so React
    /// StrictMode mount/remount cycles cannot lose a cold-start handoff.
    pub fn mark_ready_and_list(&self) -> Vec<OpenedApkgFile> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.ready = true;
        guard.pending.iter().cloned().collect()
    }

    /// Resolves an opaque OS-open handle to its approved filesystem path.
    pub fn resolve_path(&self, id: &str) -> Result<PathBuf, String> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .approved
            .get(id)
            .cloned()
            .ok_or_else(|| "Opened Anki package handle is no longer valid.".to_owned())
    }

    /// Removes a handled or cancelled file-open entry from pending and approved state.
    pub fn dismiss(&self, id: &str) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.pending.retain(|entry| entry.id != id);
        guard.approved.remove(id);
    }
}

pub fn is_supported_anki_package_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("apkg") || ext.eq_ignore_ascii_case("colpkg"))
}

pub fn parse_opened_url(url: &tauri::Url) -> Option<PathBuf> {
    if url.scheme() != "file" {
        return None;
    }
    let path = url.to_file_path().ok()?;
    is_supported_anki_package_path(&path).then_some(path)
}

pub fn parse_cli_arg_path(arg: &OsStr) -> Option<PathBuf> {
    if arg.is_empty() {
        return None;
    }
    if let Some(text) = arg.to_str() {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return None;
        }
        if trimmed.starts_with("file://") {
            let url = tauri::Url::parse(trimmed).ok()?;
            return parse_opened_url(&url);
        }
        if trimmed.starts_with('-') {
            return None;
        }
    }
    let path = PathBuf::from(arg);
    is_supported_anki_package_path(&path).then_some(path)
}

fn read_apkg_file(path: &Path) -> Result<Vec<u8>, String> {
    let meta =
        std::fs::metadata(path).map_err(|err| format!("Could not access Anki archive ({err})."))?;
    if !meta.is_file() {
        return Err("Opened Anki package path is not a file.".to_owned());
    }
    if meta.len() > MAX_APKG_BYTES {
        return Err("Anki archive exceeds the maximum supported size (512 MB).".to_owned());
    }
    std::fs::read(path).map_err(|err| format!("Could not read Anki archive ({err})."))
}

pub(crate) fn handle_preview_opened_apkg(
    state: &OpenFileState,
    collection: &Collection,
    id: &str,
    now: i64,
) -> Result<ApkgImportPreview, String> {
    let path = state.resolve_path(id)?;
    let bytes = read_apkg_file(&path)?;
    collection
        .preview_apkg_bytes(&bytes, now)
        .map_err(|err| err.to_string())
}

pub(crate) fn handle_import_opened_apkg(
    state: &OpenFileState,
    collection: &Collection,
    id: &str,
    now: i64,
) -> Result<ApkgImportResult, String> {
    let path = state.resolve_path(id)?;
    let bytes = read_apkg_file(&path)?;
    let result = collection
        .import_apkg_bytes(&bytes, now)
        .map_err(|err| err.to_string())?;
    state.dismiss(id);
    Ok(result)
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
pub fn handle_opened_urls(app: &AppHandle, urls: Vec<tauri::Url>) {
    let state = app.state::<OpenFileState>();
    let mut emitted_any = false;
    for url in urls {
        if let Some(path) = parse_opened_url(&url) {
            if let Some((entry, should_emit)) = state.enqueue_path(path) {
                if should_emit {
                    let _ = app.emit(OPEN_APKG_EVENT, &entry);
                    emitted_any = true;
                }
            }
        }
    }
    if emitted_any {
        if let Some(window) = app.get_webview_window("main") {
            let _ = window.unminimize();
            let _ = window.show();
            let _ = window.set_focus();
        }
    }
}

#[tauri::command]
pub fn file_open_ready(state: State<'_, OpenFileState>) -> Vec<OpenedApkgFile> {
    state.mark_ready_and_list()
}

#[tauri::command]
pub fn file_open_preview_apkg(
    state: State<'_, OpenFileState>,
    collection: State<'_, Collection>,
    id: String,
    now: i64,
) -> Result<ApkgImportPreview, String> {
    handle_preview_opened_apkg(&state, &collection, &id, now)
}

#[tauri::command]
pub fn file_open_import_apkg(
    state: State<'_, OpenFileState>,
    collection: State<'_, Collection>,
    id: String,
    now: i64,
) -> Result<ApkgImportResult, String> {
    handle_import_opened_apkg(&state, &collection, &id, now)
}

#[tauri::command]
pub fn file_open_dismiss(state: State<'_, OpenFileState>, id: String) {
    state.dismiss(&id);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    const NOW: i64 = 1_760_000_000_000;

    struct TempDir {
        path: PathBuf,
    }

    impl TempDir {
        fn new(label: &str) -> Self {
            static COUNTER: AtomicU64 = AtomicU64::new(0);
            let n = COUNTER.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "rem-file-open-test-{}-{}-{n}",
                label,
                std::process::id()
            ));
            std::fs::create_dir_all(&path).unwrap();
            Self { path }
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.path);
        }
    }

    #[test]
    fn filters_cli_args_and_file_urls_to_apkg_and_colpkg() {
        assert_eq!(
            parse_cli_arg_path(OsStr::new("/tmp/Japanese Core.apkg")),
            Some(PathBuf::from("/tmp/Japanese Core.apkg"))
        );
        assert_eq!(
            parse_cli_arg_path(OsStr::new("/tmp/ARCHIVE.COLPKG")),
            Some(PathBuf::from("/tmp/ARCHIVE.COLPKG"))
        );
        assert_eq!(parse_cli_arg_path(OsStr::new("-psn_0_12345")), None);
        assert_eq!(parse_cli_arg_path(OsStr::new("--inspect")), None);
        assert_eq!(parse_cli_arg_path(OsStr::new("/tmp/notes.txt")), None);
        assert_eq!(parse_cli_arg_path(OsStr::new("")), None);

        let url = tauri::Url::parse("file:///tmp/My%20Deck.apkg").unwrap();
        assert_eq!(
            parse_opened_url(&url),
            Some(PathBuf::from("/tmp/My Deck.apkg"))
        );

        let colpkg_url = tauri::Url::parse("file:///tmp/backup.colpkg").unwrap();
        assert_eq!(
            parse_opened_url(&colpkg_url),
            Some(PathBuf::from("/tmp/backup.colpkg"))
        );

        let http_url = tauri::Url::parse("https://example.com/deck.apkg").unwrap();
        assert_eq!(parse_opened_url(&http_url), None);

        let pdf_url = tauri::Url::parse("file:///tmp/book.pdf").unwrap();
        assert_eq!(parse_opened_url(&pdf_url), None);

        // file:// URL passed as CLI arg is also accepted.
        assert_eq!(
            parse_cli_arg_path(OsStr::new("file:///tmp/JLPT%20N5.apkg")),
            Some(PathBuf::from("/tmp/JLPT N5.apkg"))
        );
    }

    #[test]
    fn cold_start_queues_until_frontend_ready_and_warm_start_emits_immediately() {
        let state = OpenFileState::default();

        // Cold start: CLI args and early macOS Opened events queue without emitting.
        let queued = state.ingest_cli_args(["--debug", "/tmp/first.apkg", "/tmp/ignore.json"]);
        assert_eq!(queued.len(), 1);
        assert_eq!(queued[0].file_name, "first.apkg");

        let (second, should_emit_cold) = state
            .enqueue_path(PathBuf::from("/tmp/second.colpkg"))
            .unwrap();
        assert!(!should_emit_cold);
        assert_eq!(second.file_name, "second.colpkg");

        // Duplicate path while pending does not create a second queue entry.
        let (dup, should_emit_dup) = state
            .enqueue_path(PathBuf::from("/tmp/first.apkg"))
            .unwrap();
        assert!(!should_emit_dup);
        assert_eq!(dup.id, queued[0].id);

        // Frontend readiness returns both cold-start entries in FIFO order and is
        // StrictMode-safe (repeated ready calls see unacknowledged items).
        let first_list = state.mark_ready_and_list();
        assert_eq!(first_list.len(), 2);
        assert_eq!(first_list[0].file_name, "first.apkg");
        assert_eq!(first_list[1].file_name, "second.colpkg");
        assert_eq!(state.mark_ready_and_list(), first_list);

        // Warm start after ready: enqueue returns should_emit = true.
        let (third, should_emit_warm) = state
            .enqueue_path(PathBuf::from("/tmp/third.apkg"))
            .unwrap();
        assert!(should_emit_warm);
        assert_eq!(third.file_name, "third.apkg");

        // Dismiss removes the handle from pending and approved lookup.
        state.dismiss(&queued[0].id);
        assert!(state.resolve_path(&queued[0].id).is_err());
        let remaining = state.mark_ready_and_list();
        assert_eq!(remaining.len(), 2);
        assert_eq!(remaining[0].file_name, "second.colpkg");
        assert_eq!(remaining[1].file_name, "third.apkg");
    }

    #[test]
    fn preview_and_import_reject_unknown_handles_and_invalid_archives() {
        let tmp = TempDir::new("preview-error");
        let collection = Collection::open(tmp.path.join("rem.sqlite")).unwrap();
        let state = OpenFileState::default();

        assert!(handle_preview_opened_apkg(&state, &collection, "missing-id", NOW).is_err());
        assert!(handle_import_opened_apkg(&state, &collection, "missing-id", NOW).is_err());

        let corrupt_path = tmp.path.join("broken.apkg");
        std::fs::write(&corrupt_path, b"not-a-zip-file").unwrap();
        let (entry, _) = state.enqueue_path(corrupt_path).unwrap();

        assert!(handle_preview_opened_apkg(&state, &collection, &entry.id, NOW).is_err());
        assert!(handle_import_opened_apkg(&state, &collection, &entry.id, NOW).is_err());
        // Failed import keeps the handle until dismissed so caller can display error and clean up.
        assert!(state.resolve_path(&entry.id).is_ok());
        state.dismiss(&entry.id);
        assert!(state.resolve_path(&entry.id).is_err());
    }

    #[test]
    fn opened_apkg_file_serializes_with_camel_case_wire_keys() {
        let entry = OpenedApkgFile {
            id: "open-apkg-1".into(),
            file_name: "spanish.apkg".into(),
        };
        assert_eq!(
            serde_json::to_value(&entry).unwrap(),
            serde_json::json!({
                "id": "open-apkg-1",
                "fileName": "spanish.apkg",
            })
        );
    }
}
