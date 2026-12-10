use rem_core::{ApkgImportPreview, ApkgImportResult, Collection};
use serde::Serialize;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ffi::OsStr;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, State};

pub const OPEN_APKG_EVENT: &str = "rem://open-apkg";
const MAX_APKG_BYTES: u64 = 512 * 1024 * 1024;
const MAX_INITIAL_READ_CAPACITY: usize = 8 * 1024 * 1024;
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
    in_flight: HashSet<String>,
}

/// Coordinates OS file-open handoff (cold-start CLI args / macOS `RunEvent::Opened`
/// and warm-start open / single-instance events) without exposing arbitrary filesystem
/// paths to the webview.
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
        self.ingest_cli_args_with_base(args, None)
            .into_iter()
            .map(|(entry, _)| entry)
            .collect()
    }

    /// Parses CLI arguments relative to an optional `base_dir` (e.g. a second instance's
    /// working directory) and returns each queued entry along with whether the frontend is
    /// already ready to receive an immediate event emission.
    pub fn ingest_cli_args_with_base<I, S>(
        &self,
        args: I,
        base_dir: Option<&Path>,
    ) -> Vec<(OpenedApkgFile, bool)>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        let mut accepted = Vec::new();
        for arg in args {
            if let Some(raw_path) = parse_cli_arg_raw(arg.as_ref()) {
                if let Some(item) = self.enqueue_path_with_base(raw_path, base_dir) {
                    accepted.push(item);
                }
            }
        }
        accepted
    }

    /// Registers an OS-opened path if it is a supported `.apkg` or `.colpkg` file.
    ///
    /// Returns `Some((entry, should_emit))` where `should_emit` is `true` only once the
    /// frontend has signaled readiness (warm start) and `false` during cold start.
    #[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "android"))]
    pub fn enqueue_path(&self, path: PathBuf) -> Option<(OpenedApkgFile, bool)> {
        self.enqueue_path_with_base(path, None)
    }

    fn enqueue_path_with_base(
        &self,
        path: PathBuf,
        base_dir: Option<&Path>,
    ) -> Option<(OpenedApkgFile, bool)> {
        if !is_supported_anki_package_path(&path) {
            return None;
        }
        let display_name = path
            .file_name()
            .and_then(|name| name.to_str())
            .filter(|name| !name.is_empty())
            .map(str::to_owned);
        let path = absolutize_path(path, base_dir);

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
            if let Some(pos) = guard
                .pending
                .iter()
                .position(|entry| !guard.in_flight.contains(&entry.id))
            {
                if let Some(oldest) = guard.pending.remove(pos) {
                    guard.approved.remove(&oldest.id);
                }
            } else if let Some(evict_key) = guard
                .approved
                .keys()
                .find(|key| !guard.in_flight.contains(*key))
                .cloned()
            {
                guard.approved.remove(&evict_key);
            }
        }

        guard.next_id += 1;
        let id = format!("open-apkg-{}", guard.next_id);
        let file_name = display_name
            .or_else(|| {
                path.file_name()
                    .and_then(|name| name.to_str())
                    .filter(|name| !name.is_empty())
                    .map(str::to_owned)
            })
            .unwrap_or_else(|| "deck.apkg".to_owned());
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

    /// Atomically marks `id` as in-flight for import and returns its approved path.
    ///
    /// Prevents concurrent double-import of the same handle across async worker threads.
    pub fn begin_import(&self, id: &str) -> Result<PathBuf, String> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if guard.in_flight.contains(id) {
            return Err("Anki package import is already in progress.".to_owned());
        }
        let path = guard
            .approved
            .get(id)
            .cloned()
            .ok_or_else(|| "Opened Anki package handle is no longer valid.".to_owned())?;
        if guard
            .in_flight
            .iter()
            .any(|active_id| guard.approved.get(active_id) == Some(&path))
        {
            return Err("Anki package import is already in progress.".to_owned());
        }
        guard.in_flight.insert(id.to_owned());
        Ok(path)
    }

    /// Completes an in-flight import on success, removing the handle from all queues.
    pub fn complete_import(&self, id: &str) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.in_flight.remove(id);
        guard.pending.retain(|entry| entry.id != id);
        guard.approved.remove(id);
    }

    /// Releases an in-flight claim after a failed import so the caller can display the error,
    /// retry, or explicitly dismiss the handle.
    pub fn abort_import(&self, id: &str) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.in_flight.remove(id);
    }

    /// Removes a handled or cancelled file-open entry from pending and approved state.
    ///
    /// Ignores handles currently in flight so an active import cannot lose its lock or
    /// allow a concurrent duplicate import of the same file.
    pub fn dismiss(&self, id: &str) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if guard.in_flight.contains(id) {
            return;
        }
        guard.pending.retain(|entry| entry.id != id);
        guard.approved.remove(id);
    }
}

struct InFlightImportGuard<'a> {
    state: &'a OpenFileState,
    id: &'a str,
    completed: bool,
}

impl<'a> InFlightImportGuard<'a> {
    fn new(state: &'a OpenFileState, id: &'a str) -> Self {
        Self {
            state,
            id,
            completed: false,
        }
    }

    fn complete(mut self) {
        self.completed = true;
        self.state.complete_import(self.id);
    }
}

impl Drop for InFlightImportGuard<'_> {
    fn drop(&mut self) {
        if !self.completed {
            self.state.abort_import(self.id);
        }
    }
}

pub fn is_supported_anki_package_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("apkg") || ext.eq_ignore_ascii_case("colpkg"))
}

fn absolutize_path(path: PathBuf, base_dir: Option<&Path>) -> PathBuf {
    let resolved = if path.is_relative() {
        match base_dir {
            Some(base) if !base.as_os_str().is_empty() => base.join(&path),
            _ => std::env::current_dir()
                .map(|cwd| cwd.join(&path))
                .unwrap_or(path),
        }
    } else {
        path
    };
    std::fs::canonicalize(&resolved).unwrap_or(resolved)
}

fn parse_opened_url_raw(url: &tauri::Url) -> Option<PathBuf> {
    if url.scheme() != "file" {
        return None;
    }
    let path = url.to_file_path().ok()?;
    is_supported_anki_package_path(&path).then_some(path)
}

#[cfg(test)]
pub fn parse_opened_url(url: &tauri::Url) -> Option<PathBuf> {
    parse_opened_url_raw(url).map(|path| absolutize_path(path, None))
}

#[cfg(test)]
pub fn parse_cli_arg_path(arg: &OsStr) -> Option<PathBuf> {
    parse_cli_arg_path_with_base(arg, None)
}

fn has_file_url_scheme(text: &str) -> bool {
    text.get(..7)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("file://"))
}

fn parse_cli_arg_raw(arg: &OsStr) -> Option<PathBuf> {
    if arg.is_empty() {
        return None;
    }
    if let Some(text) = arg.to_str() {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return None;
        }
        if has_file_url_scheme(trimmed) {
            let url = tauri::Url::parse(trimmed).ok()?;
            return parse_opened_url_raw(&url);
        }
        if trimmed.starts_with('-') {
            return None;
        }
    }
    let path = PathBuf::from(arg);
    is_supported_anki_package_path(&path).then_some(path)
}

#[cfg(test)]
pub fn parse_cli_arg_path_with_base(arg: &OsStr, base_dir: Option<&Path>) -> Option<PathBuf> {
    parse_cli_arg_raw(arg).map(|path| absolutize_path(path, base_dir))
}

fn read_apkg_file(path: &Path) -> Result<Vec<u8>, String> {
    read_apkg_file_with_limit(path, MAX_APKG_BYTES)
}

fn read_apkg_file_with_limit(path: &Path, max_bytes: u64) -> Result<Vec<u8>, String> {
    let file = std::fs::File::open(path)
        .map_err(|err| format!("Could not access Anki archive ({err})."))?;
    let meta = file
        .metadata()
        .map_err(|err| format!("Could not access Anki archive ({err})."))?;
    if !meta.is_file() {
        return Err("Opened Anki package path is not a file.".to_owned());
    }
    if meta.len() > max_bytes {
        return Err("Anki archive exceeds the maximum supported size (512 MB).".to_owned());
    }
    let initial_cap = meta
        .len()
        .min(max_bytes)
        .min(MAX_INITIAL_READ_CAPACITY as u64) as usize;
    let mut buf = Vec::with_capacity(initial_cap);
    file.take(max_bytes.saturating_add(1))
        .read_to_end(&mut buf)
        .map_err(|err| format!("Could not read Anki archive ({err})."))?;
    if buf.len() as u64 > max_bytes {
        return Err("Anki archive exceeds the maximum supported size (512 MB).".to_owned());
    }
    Ok(buf)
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

fn run_claimed_import(
    state: &OpenFileState,
    collection: &Collection,
    id: &str,
    path: &Path,
    now: i64,
) -> Result<ApkgImportResult, String> {
    let guard = InFlightImportGuard::new(state, id);
    let bytes = read_apkg_file(path)?;
    let result = collection
        .import_apkg_bytes(&bytes, now)
        .map_err(|err| err.to_string())?;
    guard.complete();
    Ok(result)
}

#[cfg(test)]
pub(crate) fn handle_import_opened_apkg(
    state: &OpenFileState,
    collection: &Collection,
    id: &str,
    now: i64,
) -> Result<ApkgImportResult, String> {
    let path = state.begin_import(id)?;
    run_claimed_import(state, collection, id, &path, now)
}

fn focus_main_window(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
pub fn handle_opened_urls(app: &AppHandle, urls: Vec<tauri::Url>) {
    let state = app.state::<OpenFileState>();
    let mut emitted_any = false;
    for url in urls {
        if let Some(raw_path) = parse_opened_url_raw(&url) {
            if let Some((entry, should_emit)) = state.enqueue_path(raw_path) {
                if should_emit {
                    let _ = app.emit(OPEN_APKG_EVENT, &entry);
                    emitted_any = true;
                }
            }
        }
    }
    if emitted_any {
        focus_main_window(app);
    }
}

/// Routes CLI arguments from a second desktop app instance into the running instance's
/// `OpenFileState`, emitting `OPEN_APKG_EVENT` when the frontend is ready and bringing the
/// main window to the foreground.
#[cfg(desktop)]
pub fn handle_second_instance_args(app: &AppHandle, args: &[String], cwd: &str) {
    let state = app.state::<OpenFileState>();
    let base_dir = (!cwd.is_empty()).then(|| Path::new(cwd));
    for (entry, should_emit) in state.ingest_cli_args_with_base(args.iter().skip(1), base_dir) {
        if should_emit {
            let _ = app.emit(OPEN_APKG_EVENT, &entry);
        }
    }
    focus_main_window(app);
}

#[tauri::command]
pub fn file_open_ready(state: State<'_, OpenFileState>) -> Vec<OpenedApkgFile> {
    state.mark_ready_and_list()
}

#[tauri::command]
pub async fn file_open_preview_apkg(
    app: AppHandle,
    id: String,
    now: i64,
) -> Result<ApkgImportPreview, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<OpenFileState>();
        let collection = app.state::<Collection>();
        handle_preview_opened_apkg(&state, &collection, &id, now)
    })
    .await
    .map_err(|err| format!("file preview task failed: {err}"))?
}

#[tauri::command]
pub async fn file_open_import_apkg(
    app: AppHandle,
    id: String,
    now: i64,
) -> Result<ApkgImportResult, String> {
    let path = app.state::<OpenFileState>().begin_import(&id)?;
    let cleanup_app = app.clone();
    let cleanup_id = id.clone();
    let join = tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<OpenFileState>();
        let collection = app.state::<Collection>();
        run_claimed_import(&state, &collection, &id, &path, now)
    })
    .await;
    match join {
        Ok(result) => result,
        Err(err) => {
            cleanup_app
                .state::<OpenFileState>()
                .abort_import(&cleanup_id);
            Err(format!("file import task failed: {err}"))
        }
    }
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
    fn absolutizes_relative_cli_paths_and_deduplicates_canonical_equivalents() {
        let tmp = TempDir::new("relative-paths");
        let nested = tmp.path.join("sub");
        std::fs::create_dir_all(&nested).unwrap();
        let deck_path = nested.join("japanese.apkg");
        std::fs::write(&deck_path, b"placeholder").unwrap();
        let canonical = std::fs::canonicalize(&deck_path).unwrap();

        // Relative path resolved against explicit second-instance CWD.
        let parsed =
            parse_cli_arg_path_with_base(OsStr::new("sub/japanese.apkg"), Some(&tmp.path)).unwrap();
        assert!(parsed.is_absolute());
        assert_eq!(parsed, canonical);

        // Unresolvable relative path falls back to base_dir.join(path) (still absolute).
        let missing =
            parse_cli_arg_path_with_base(OsStr::new("missing.colpkg"), Some(&tmp.path)).unwrap();
        assert!(missing.is_absolute());
        assert_eq!(missing, tmp.path.join("missing.colpkg"));

        // Enqueueing via relative-resolved path and direct path deduplicates to one entry.
        let state = OpenFileState::default();
        let queued = state.ingest_cli_args_with_base(
            ["sub/japanese.apkg", "./sub/../sub/japanese.apkg"],
            Some(&tmp.path),
        );
        assert_eq!(queued.len(), 2);
        assert_eq!(queued[0].0.id, queued[1].0.id);
        assert_eq!(state.mark_ready_and_list().len(), 1);
    }

    #[test]
    fn read_apkg_file_enforces_regular_file_and_bounded_size() {
        let tmp = TempDir::new("bounded-read");

        // Directory is rejected.
        let err = read_apkg_file_with_limit(&tmp.path, 1024).unwrap_err();
        assert!(err.contains("not a file"), "unexpected error: {err}");

        // File within limit succeeds.
        let ok_path = tmp.path.join("small.apkg");
        std::fs::write(&ok_path, b"0123456789").unwrap();
        assert_eq!(
            read_apkg_file_with_limit(&ok_path, 10).unwrap(),
            b"0123456789"
        );

        // File exceeding limit is rejected without unbounded read.
        let too_big = tmp.path.join("big.apkg");
        std::fs::write(&too_big, b"0123456789X").unwrap();
        let err = read_apkg_file_with_limit(&too_big, 10).unwrap_err();
        assert!(
            err.contains("maximum supported size"),
            "unexpected error: {err}"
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
        // Failed import releases the in-flight claim and keeps the handle until dismissed
        // so caller can display error, retry, or clean up.
        assert!(state.resolve_path(&entry.id).is_ok());
        assert!(handle_import_opened_apkg(&state, &collection, &entry.id, NOW).is_err());
        state.dismiss(&entry.id);
        assert!(state.resolve_path(&entry.id).is_err());
    }

    #[test]
    fn concurrent_double_import_of_same_handle_is_rejected_until_completed_or_aborted() {
        let tmp = TempDir::new("double-import");
        let path = tmp.path.join("deck.apkg");
        std::fs::write(&path, b"placeholder").unwrap();
        let state = OpenFileState::default();
        let (entry, _) = state.enqueue_path(path).unwrap();

        // First claim succeeds; second concurrent claim on the same id is rejected.
        let claimed = state.begin_import(&entry.id).unwrap();
        assert!(claimed.is_absolute());
        let err = state.begin_import(&entry.id).unwrap_err();
        assert!(
            err.contains("already in progress"),
            "unexpected concurrent claim error: {err}"
        );

        // Aborting restores eligibility so a subsequent retry can claim again.
        state.abort_import(&entry.id);
        let _reclaimed = state.begin_import(&entry.id).unwrap();

        // Completing removes the handle from both pending and approved state.
        state.complete_import(&entry.id);
        assert!(state.resolve_path(&entry.id).is_err());
        assert!(state.begin_import(&entry.id).is_err());
        assert!(state.mark_ready_and_list().is_empty());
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

    #[test]
    fn dismiss_ignores_in_flight_handle_and_blocks_concurrent_double_import() {
        let tmp = TempDir::new("dismiss-in-flight");
        let path = tmp.path.join("japanese.apkg");
        std::fs::write(&path, b"placeholder").unwrap();

        let state = OpenFileState::default();
        let (first, _) = state.enqueue_path(path.clone()).unwrap();
        let _claimed = state.begin_import(&first.id).unwrap();

        // Dismissing while import is in flight must not remove the handle or unlock concurrent imports.
        state.dismiss(&first.id);
        assert!(state.resolve_path(&first.id).is_ok());

        let (reopened, _) = state.enqueue_path(path).unwrap();
        assert_eq!(reopened.id, first.id);
        assert!(state.begin_import(&reopened.id).is_err());

        // Once aborted, dismiss works normally.
        state.abort_import(&first.id);
        state.dismiss(&first.id);
        assert!(state.resolve_path(&first.id).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn symlink_apkg_with_extensionless_target_is_accepted_and_preserves_symlink_name() {
        use std::os::unix::fs::symlink;

        let tmp = TempDir::new("symlink-apkg");
        let blob_target = tmp.path.join("a9f3e2_download_blob");
        std::fs::write(&blob_target, b"placeholder").unwrap();
        let canonical_target = std::fs::canonicalize(&blob_target).unwrap();

        let link = tmp.path.join("Japanese Core.apkg");
        symlink(&blob_target, &link).unwrap();

        let state = OpenFileState::default();
        let queued = state.ingest_cli_args([link.as_os_str()]);
        assert_eq!(queued.len(), 1);
        assert_eq!(queued[0].file_name, "Japanese Core.apkg");
        assert_eq!(state.resolve_path(&queued[0].id).unwrap(), canonical_target);

        // Symlinked file:// URL also preserves the symlink display name and deduplicates to the same handle.
        let url = tauri::Url::from_file_path(&link).unwrap();
        let raw_from_url = parse_opened_url_raw(&url).unwrap();
        let (from_url, _) = state.enqueue_path(raw_from_url).unwrap();
        assert_eq!(from_url.id, queued[0].id);
        assert_eq!(from_url.file_name, "Japanese Core.apkg");
    }

    #[test]
    fn cli_arg_parses_file_url_scheme_case_insensitively() {
        assert_eq!(
            parse_cli_arg_path_with_base(
                OsStr::new("FILE:///tmp/My%20Deck.apkg"),
                Some(Path::new("/work"))
            ),
            Some(PathBuf::from("/tmp/My Deck.apkg"))
        );
        assert_eq!(
            parse_cli_arg_path_with_base(
                OsStr::new("File:///tmp/backup.COLPKG"),
                Some(Path::new("/work"))
            ),
            Some(PathBuf::from("/tmp/backup.COLPKG"))
        );
        assert_eq!(
            parse_cli_arg_path_with_base(
                OsStr::new("FILE:///tmp/notes.txt"),
                Some(Path::new("/work"))
            ),
            None
        );
    }
}
