use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use rem_core::{Collection, SyncMode};
use rem_sync::{
    connect_collection, create_polar_checkout_authenticated, create_polar_portal_authenticated,
    credential_token_hash, delete_cloud_account, fetch_account_authenticated,
    load_collection_credentials, open_system_browser, prepare_poke_auth_for_retry,
    run_loopback_oauth, sign_out, spawn_poke_listener_with_retry, start_trial_authenticated,
    sync_authenticated, verify_dev_token, AccountProfile, AuthClient, AuthProviders,
    CredentialStore, EntitlementInfo, EntitlementState, HttpAuthClient, KeyringCredentialStore,
    OAuthProvider, PokeEvent, PokeListenerConfig, PokeListenerHandle, StoredCredentials, SyncError,
    DEFAULT_CLOUD_SERVER_URL, DEFAULT_OAUTH_TIMEOUT,
};
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, State};

pub const EVENT_SYNC_STATE_CHANGED: &str = "sync:state-changed";
pub const EVENT_STORAGE_REMOTE_APPLIED: &str = "storage:remote-applied";
const SESSION_EXPIRED_MESSAGE: &str = "Your cloud session expired. Sign in again to reconnect.";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum SyncActivity {
    Idle,
    Syncing,
    Error,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncStatusSnapshot {
    pub mode: SyncMode,
    pub activity: SyncActivity,
    pub default_server_url: String,
    pub server_url: Option<String>,
    pub account_id: Option<String>,
    pub email: Option<String>,
    pub provider: Option<String>,
    pub signed_in: bool,
    pub device_id: String,
    pub last_seq: u64,
    pub pending_outbox: u64,
    pub last_synced_at: Option<i64>,
    pub last_error: Option<String>,
    pub needs_reauth: bool,
    pub subscription_required: bool,
    pub upgrade_url: Option<String>,
    pub entitlement: Option<EntitlementInfo>,
    pub poke_connected: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum SignInOutcome {
    #[serde(rename_all = "camelCase")]
    Connected {
        snapshot: Box<SyncStatusSnapshot>,
        synced: bool,
        sync_error: Option<String>,
    },
    #[serde(rename_all = "camelCase")]
    AccountMismatch {
        bound_server_url: String,
        bound_account_id: String,
        incoming_server_url: String,
        incoming_account_id: String,
        incoming_email: Option<String>,
        incoming_provider: String,
    },
}

#[derive(Default)]
struct SyncRuntimeState {
    activity: Option<SyncActivity>,
    last_synced_at: Option<i64>,
    last_error: Option<String>,
    needs_reauth: bool,
    expired_refresh_token_hash: Option<[u8; 32]>,
    last_known_signed_in: bool,
    subscription_required: bool,
    upgrade_url: Option<String>,
    entitlement: Option<EntitlementInfo>,
    cached_email: Option<String>,
    cached_provider: Option<String>,
    pending_switch: Option<(String, StoredCredentials)>,
    poke_connected: bool,
    poke_generation: u64,
    poke_listener: Option<PokeListenerHandle>,
}

impl SyncRuntimeState {
    fn is_sync_paused(&self) -> bool {
        self.subscription_required || self.entitlement.as_ref().is_some_and(|e| !e.sync_enabled)
    }

    fn clear_signed_out_metadata(&mut self) {
        self.activity = Some(SyncActivity::Idle);
        self.last_error = None;
        self.needs_reauth = false;
        self.expired_refresh_token_hash = None;
        self.last_known_signed_in = false;
        self.subscription_required = false;
        self.upgrade_url = None;
        self.entitlement = None;
        self.cached_email = None;
        self.cached_provider = None;
    }

    fn maybe_auto_clear_reauth(&mut self, creds: &StoredCredentials) -> bool {
        if !self.needs_reauth {
            return false;
        }
        let Some(expired_hash) = self.expired_refresh_token_hash else {
            return false;
        };
        if credential_token_hash(creds) != expired_hash {
            self.needs_reauth = false;
            self.expired_refresh_token_hash = None;
            self.last_error = None;
            self.activity = Some(SyncActivity::Idle);
            return true;
        }
        false
    }
}

enum StoredCredsLookup {
    Unbound,
    Loaded(Option<StoredCredentials>),
    StoreError,
}

enum PokeCredLookup {
    Ready(StoredCredentials),
    SignedOut,
    TransientStoreError,
}

enum PokeReconcileAction {
    Stop {
        old_handle: Option<PokeListenerHandle>,
        was_connected: bool,
    },
    Noop,
    Spawn {
        old_handle: Option<PokeListenerHandle>,
        next_gen: u64,
    },
}

#[derive(Default)]
pub struct SyncManager {
    runtime: Mutex<SyncRuntimeState>,
    /// Single-flight lock so overlapping sync triggers serialize cleanly.
    sync_lock: Mutex<()>,
}

impl SyncManager {
    pub fn snapshot(&self, collection: &Collection) -> Result<SyncStatusSnapshot, String> {
        let store = KeyringCredentialStore;
        self.snapshot_with_store(collection, &store)
    }

    fn snapshot_with_store(
        &self,
        collection: &Collection,
        store: &dyn CredentialStore,
    ) -> Result<SyncStatusSnapshot, String> {
        let state = collection.sync_state().map_err(|err| err.to_string())?;
        let pending_outbox = collection
            .pending_outbox_count()
            .map_err(|err| err.to_string())?;

        let lookup = match (&state.server_url, &state.account_id) {
            (Some(url), Some(account_id)) => {
                match load_collection_credentials(store, url, account_id, &state.device_id) {
                    Ok(creds) => StoredCredsLookup::Loaded(creds),
                    Err(err) => {
                        log::warn!(
                            "rem-sync credential store read error during status snapshot: {err}"
                        );
                        StoredCredsLookup::StoreError
                    }
                }
            }
            _ => StoredCredsLookup::Unbound,
        };

        let mut rt = self
            .runtime
            .lock()
            .map_err(|_| "sync runtime lock poisoned".to_owned())?;

        let (stored, signed_in) = match lookup {
            StoredCredsLookup::Loaded(Some(creds)) => {
                rt.last_known_signed_in = true;
                rt.cached_email = creds.email().map(str::to_owned);
                rt.cached_provider = Some(creds.provider().to_owned());
                rt.maybe_auto_clear_reauth(&creds);
                (Some(creds), true)
            }
            StoredCredsLookup::Loaded(None) | StoredCredsLookup::Unbound => {
                rt.clear_signed_out_metadata();
                (None, false)
            }
            StoredCredsLookup::StoreError => {
                // Keep last-known signed-in state on transient Keychain errors (e.g. locked
                // Keychain after wake) rather than flashing Setup mode.
                let presumed_signed_in = rt.last_known_signed_in || state.mode == SyncMode::Cloud;
                (None, presumed_signed_in)
            }
        };

        let activity = rt.activity.unwrap_or(SyncActivity::Idle);
        Ok(SyncStatusSnapshot {
            mode: state.mode,
            activity,
            default_server_url: DEFAULT_CLOUD_SERVER_URL.to_owned(),
            server_url: state.server_url,
            account_id: state.account_id,
            email: stored
                .as_ref()
                .and_then(|c| c.email().map(str::to_owned))
                .or_else(|| rt.cached_email.clone()),
            provider: stored
                .as_ref()
                .map(|c| c.provider().to_owned())
                .or_else(|| rt.cached_provider.clone()),
            signed_in,
            device_id: state.device_id,
            last_seq: state.last_seq,
            pending_outbox,
            last_synced_at: rt.last_synced_at,
            last_error: rt.last_error.clone(),
            needs_reauth: rt.needs_reauth && signed_in,
            subscription_required: rt.subscription_required,
            upgrade_url: rt.upgrade_url.clone(),
            entitlement: rt.entitlement.clone(),
            poke_connected: rt.poke_connected,
        })
    }

    pub fn reconcile_poke_listener(&self, app: &AppHandle, collection: &Collection) {
        self.reconcile_poke_listener_inner(app, collection, false);
    }

    fn restart_poke_listener(&self, app: &AppHandle, collection: &Collection) {
        self.reconcile_poke_listener_inner(app, collection, true);
    }

    fn stop_poke_listener(&self) -> bool {
        let (old_handle, was_connected) = match self.runtime.lock() {
            Ok(mut rt) => {
                rt.poke_generation = rt.poke_generation.wrapping_add(1);
                let old = rt.poke_listener.take();
                let was_connected = rt.poke_connected;
                rt.poke_connected = false;
                (old, was_connected)
            }
            Err(_) => return false,
        };
        drop(old_handle);
        was_connected
    }

    fn stop_poke_listener_for_gen(&self, expected_gen: u64) -> bool {
        let old_handle = match self.runtime.lock() {
            Ok(mut rt) => {
                if rt.poke_generation != expected_gen {
                    return false;
                }
                rt.poke_generation = rt.poke_generation.wrapping_add(1);
                let old = rt.poke_listener.take();
                rt.poke_connected = false;
                old
            }
            Err(_) => return false,
        };
        drop(old_handle);
        true
    }

    fn set_poke_connected_for_gen(&self, expected_gen: u64, connected: bool) -> bool {
        match self.runtime.lock() {
            Ok(mut rt) => {
                if rt.poke_generation != expected_gen || rt.poke_connected == connected {
                    return false;
                }
                rt.poke_connected = connected;
                true
            }
            Err(_) => false,
        }
    }

    fn is_current_poke_gen(&self, expected_gen: u64) -> bool {
        self.runtime
            .lock()
            .map(|rt| rt.poke_generation == expected_gen)
            .unwrap_or(false)
    }

    fn prepare_poke_reconcile(
        &self,
        collection: &Collection,
        store: &dyn CredentialStore,
        force_restart: bool,
    ) -> PokeReconcileAction {
        let lookup = match collection.sync_state() {
            Ok(state) if state.mode == SyncMode::Cloud => {
                match (&state.server_url, &state.account_id) {
                    (Some(url), Some(account_id)) => {
                        match load_collection_credentials(store, url, account_id, &state.device_id)
                        {
                            Ok(Some(creds)) => PokeCredLookup::Ready(creds),
                            Ok(None) => PokeCredLookup::SignedOut,
                            Err(err) => {
                                log::warn!(
                                    "rem-sync credential store read error during poke reconcile: {err}"
                                );
                                PokeCredLookup::TransientStoreError
                            }
                        }
                    }
                    _ => PokeCredLookup::SignedOut,
                }
            }
            _ => PokeCredLookup::SignedOut,
        };

        let Ok(mut rt) = self.runtime.lock() else {
            return PokeReconcileAction::Noop;
        };

        match lookup {
            PokeCredLookup::Ready(creds) => {
                rt.last_known_signed_in = true;
                rt.maybe_auto_clear_reauth(&creds);
                if rt.is_sync_paused() || rt.needs_reauth {
                    rt.poke_generation = rt.poke_generation.wrapping_add(1);
                    let old_handle = rt.poke_listener.take();
                    let was_connected = rt.poke_connected;
                    rt.poke_connected = false;
                    return PokeReconcileAction::Stop {
                        old_handle,
                        was_connected,
                    };
                }
                if rt.poke_listener.as_ref().is_some_and(|h| !h.is_finished()) && !force_restart {
                    return PokeReconcileAction::Noop;
                }
                rt.poke_generation = rt.poke_generation.wrapping_add(1);
                let old_handle = rt.poke_listener.take();
                rt.poke_connected = false;
                PokeReconcileAction::Spawn {
                    old_handle,
                    next_gen: rt.poke_generation,
                }
            }
            PokeCredLookup::TransientStoreError => {
                if rt.is_sync_paused() || rt.needs_reauth {
                    rt.poke_generation = rt.poke_generation.wrapping_add(1);
                    let old_handle = rt.poke_listener.take();
                    let was_connected = rt.poke_connected;
                    rt.poke_connected = false;
                    return PokeReconcileAction::Stop {
                        old_handle,
                        was_connected,
                    };
                }
                // Keep any running poke listener alive across transient Keychain lock errors.
                PokeReconcileAction::Noop
            }
            PokeCredLookup::SignedOut => {
                rt.clear_signed_out_metadata();
                rt.poke_generation = rt.poke_generation.wrapping_add(1);
                let old_handle = rt.poke_listener.take();
                let was_connected = rt.poke_connected;
                rt.poke_connected = false;
                PokeReconcileAction::Stop {
                    old_handle,
                    was_connected,
                }
            }
        }
    }

    fn reconcile_poke_listener_inner(
        &self,
        app: &AppHandle,
        collection: &Collection,
        force_restart: bool,
    ) {
        let store = KeyringCredentialStore;
        let (old_handle, next_gen) =
            match self.prepare_poke_reconcile(collection, &store, force_restart) {
                PokeReconcileAction::Stop {
                    old_handle,
                    was_connected,
                } => {
                    drop(old_handle);
                    if was_connected {
                        if let Ok(snap) = self.snapshot(collection) {
                            emit_status(app, &snap);
                        }
                    }
                    return;
                }
                PokeReconcileAction::Noop => return,
                PokeReconcileAction::Spawn {
                    old_handle,
                    next_gen,
                } => (old_handle, next_gen),
            };
        drop(old_handle);

        let app_for_auth = app.clone();
        let auth_provider = move |force_refresh: bool, failed_access_token: Option<&str>| {
            let manager = app_for_auth.state::<SyncManager>();
            if !manager.is_current_poke_gen(next_gen) {
                return Err(SyncError::NotConfigured("poke listener superseded".into()));
            }
            let collection = app_for_auth.state::<Collection>();
            let store = KeyringCredentialStore;
            prepare_poke_auth_for_retry(
                &collection,
                &store,
                now_millis(),
                force_refresh,
                failed_access_token,
            )
        };

        let app_for_events = app.clone();
        let on_event = move |event: PokeEvent| {
            let manager = app_for_events.state::<SyncManager>();
            if !manager.is_current_poke_gen(next_gen) {
                return;
            }
            match event {
                PokeEvent::Connected => {
                    if manager.set_poke_connected_for_gen(next_gen, true) {
                        let collection = app_for_events.state::<Collection>();
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_for_events, &snap);
                        }
                    }
                }
                PokeEvent::Disconnected => {
                    if manager.set_poke_connected_for_gen(next_gen, false) {
                        let collection = app_for_events.state::<Collection>();
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_for_events, &snap);
                        }
                    }
                }
                PokeEvent::AuthFailed => {
                    if manager.set_poke_connected_for_gen(next_gen, false) {
                        let collection = app_for_events.state::<Collection>();
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_for_events, &snap);
                        }
                    }
                }
                PokeEvent::SessionExpired => {
                    if manager.stop_poke_listener_for_gen(next_gen) {
                        let collection = app_for_events.state::<Collection>();
                        manager.record_session_expired(
                            &collection,
                            SESSION_EXPIRED_MESSAGE.to_owned(),
                        );
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_for_events, &snap);
                        }
                    }
                }
                PokeEvent::Poke { latest_seq } => {
                    let collection = app_for_events.state::<Collection>();
                    let local_seq = collection.sync_state().map(|s| s.last_seq).unwrap_or(0);
                    if !should_trigger_poke_sync(latest_seq, local_seq) {
                        return;
                    }
                    let app_sync = app_for_events.clone();
                    tauri::async_runtime::spawn_blocking(move || {
                        let collection = app_sync.state::<Collection>();
                        let manager = app_sync.state::<SyncManager>();
                        let Ok(_guard) = manager.sync_lock.lock() else {
                            return;
                        };
                        let current_seq = collection.sync_state().map(|s| s.last_seq).unwrap_or(0);
                        if !should_trigger_poke_sync(latest_seq, current_seq) {
                            return;
                        }
                        let _ = run_sync_with_lock_held(&app_sync, &collection, &manager);
                    });
                }
                PokeEvent::SubscriptionRequired => {
                    let app_sub = app_for_events.clone();
                    tauri::async_runtime::spawn_blocking(move || {
                        let collection = app_sub.state::<Collection>();
                        let manager = app_sub.state::<SyncManager>();
                        if !manager.stop_poke_listener_for_gen(next_gen) {
                            return;
                        }
                        let store = KeyringCredentialStore;
                        match fetch_account_authenticated(&collection, &store, now_millis()) {
                            Ok(profile) => {
                                manager.record_account_profile(&profile);
                            }
                            Err(SyncError::Unauthorized) => {
                                manager.record_session_expired(
                                    &collection,
                                    SESSION_EXPIRED_MESSAGE.to_owned(),
                                );
                            }
                            Err(_) => {
                                manager.record_subscription_required(
                                    "Active rem Cloud subscription required for sync.".to_owned(),
                                    None,
                                );
                            }
                        }
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_sub, &snap);
                        }
                    });
                }
                PokeEvent::AccountDeleted => {
                    if manager.stop_poke_listener_for_gen(next_gen) {
                        let collection = app_for_events.state::<Collection>();
                        if let Ok(snap) = manager.snapshot(&collection) {
                            emit_status(&app_for_events, &snap);
                        }
                    }
                }
            }
        };

        let handle =
            spawn_poke_listener_with_retry(auth_provider, on_event, PokeListenerConfig::default());
        let discarded = match self.runtime.lock() {
            Ok(mut rt) => {
                if rt.poke_generation == next_gen {
                    rt.poke_listener = Some(handle);
                    None
                } else {
                    Some(handle)
                }
            }
            Err(_) => Some(handle),
        };
        drop(discarded);
    }

    fn record_account_profile(&self, profile: &AccountProfile) {
        if let Ok(mut rt) = self.runtime.lock() {
            if let Some(email) = &profile.email {
                rt.cached_email = Some(email.clone());
            }
            let sync_enabled = profile
                .entitlement
                .as_ref()
                .map(|e| e.sync_enabled)
                .unwrap_or(profile.sync_enabled);
            let was_needs_reauth = rt.needs_reauth;
            rt.entitlement = profile.entitlement.clone();
            rt.subscription_required = !sync_enabled;
            rt.upgrade_url = profile.upgrade_url.clone();
            rt.needs_reauth = false;
            rt.expired_refresh_token_hash = None;
            rt.last_known_signed_in = true;
            if sync_enabled
                || was_needs_reauth
                || matches!(
                    profile.entitlement.as_ref().map(|e| e.state),
                    Some(EntitlementState::None)
                )
            {
                rt.last_error = None;
                rt.activity = Some(SyncActivity::Idle);
            }
        }
    }

    fn set_activity(&self, activity: SyncActivity, last_error: Option<String>) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.activity = Some(activity);
            rt.last_error = last_error;
            if activity == SyncActivity::Syncing {
                rt.subscription_required = false;
            }
        }
    }

    fn record_session_expired(&self, collection: &Collection, message: String) {
        let store = KeyringCredentialStore;
        self.record_session_expired_with_store(collection, &store, message);
    }

    fn record_session_expired_with_store(
        &self,
        collection: &Collection,
        store: &dyn CredentialStore,
        message: String,
    ) {
        let expired_hash = collection.sync_state().ok().and_then(|state| {
            let (Some(url), Some(account_id)) = (&state.server_url, &state.account_id) else {
                return None;
            };
            load_collection_credentials(store, url, account_id, &state.device_id)
                .ok()
                .flatten()
                .map(|creds| credential_token_hash(&creds))
        });

        if let Ok(mut rt) = self.runtime.lock() {
            rt.activity = Some(SyncActivity::Error);
            rt.last_error = Some(message);
            rt.needs_reauth = true;
            rt.expired_refresh_token_hash = expired_hash;
        }
    }

    fn clear_needs_reauth(&self) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.needs_reauth = false;
            rt.expired_refresh_token_hash = None;
            rt.last_known_signed_in = true;
            rt.last_error = None;
            rt.activity = Some(SyncActivity::Idle);
        }
    }

    fn record_subscription_required(&self, message: String, upgrade_url: Option<String>) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.activity = Some(SyncActivity::Idle);
            rt.last_error = Some(message);
            rt.needs_reauth = false;
            rt.expired_refresh_token_hash = None;
            rt.subscription_required = true;
            rt.upgrade_url = upgrade_url;
            if rt.entitlement.as_ref().is_some_and(|e| e.sync_enabled) {
                rt.entitlement = None;
            }
        }
    }

    fn record_success(&self, now: i64) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.activity = Some(SyncActivity::Idle);
            rt.last_synced_at = Some(now);
            rt.last_error = None;
            rt.needs_reauth = false;
            rt.expired_refresh_token_hash = None;
            rt.last_known_signed_in = true;
            rt.subscription_required = false;
            rt.upgrade_url = None;
            if rt.entitlement.as_ref().is_some_and(|e| !e.sync_enabled) {
                rt.entitlement = None;
            }
        }
    }

    fn clear_session_metadata(&self) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.clear_signed_out_metadata();
            rt.pending_switch = None;
        }
    }

    fn stash_pending_switch(&self, server_url: String, creds: StoredCredentials) {
        if let Ok(mut rt) = self.runtime.lock() {
            rt.pending_switch = Some((server_url, creds));
        }
    }

    fn take_pending_switch(&self) -> Option<(String, StoredCredentials)> {
        self.runtime
            .lock()
            .ok()
            .and_then(|mut rt| rt.pending_switch.take())
    }
}

fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

fn should_trigger_poke_sync(poke_latest_seq: u64, local_last_seq: u64) -> bool {
    poke_latest_seq > local_last_seq
}

fn format_sync_error(err: &SyncError) -> String {
    match err {
        SyncError::Unauthorized => SESSION_EXPIRED_MESSAGE.to_owned(),
        other => other.to_string(),
    }
}

fn handle_command_auth_error(
    app: &AppHandle,
    collection: &Collection,
    manager: &SyncManager,
    err: &SyncError,
) -> String {
    let msg = format_sync_error(err);
    if matches!(err, SyncError::Unauthorized) {
        manager.stop_poke_listener();
        manager.record_session_expired(collection, msg.clone());
        if let Ok(snap) = manager.snapshot(collection) {
            emit_status(app, &snap);
        }
    }
    msg
}

fn emit_status(app: &AppHandle, snapshot: &SyncStatusSnapshot) {
    let _ = app.emit(EVENT_SYNC_STATE_CHANGED, snapshot);
}

fn run_sync_locked(
    app: &AppHandle,
    collection: &Collection,
    manager: &SyncManager,
) -> Result<SyncStatusSnapshot, String> {
    let _guard = manager
        .sync_lock
        .lock()
        .map_err(|_| "sync lock poisoned".to_owned())?;
    run_sync_with_lock_held(app, collection, manager)
}

fn run_sync_with_lock_held(
    app: &AppHandle,
    collection: &Collection,
    manager: &SyncManager,
) -> Result<SyncStatusSnapshot, String> {
    manager.set_activity(SyncActivity::Syncing, None);
    if let Ok(snap) = manager.snapshot(collection) {
        emit_status(app, &snap);
    }

    let now = now_millis();
    let store = KeyringCredentialStore;
    match sync_authenticated(collection, &store, now) {
        Ok(report) => {
            manager.record_success(now_millis());
            manager.reconcile_poke_listener(app, collection);
            if report.applied_ops > 0 {
                let _ = app.emit(EVENT_STORAGE_REMOTE_APPLIED, report.applied_ops);
            }
            let snap = manager.snapshot(collection)?;
            emit_status(app, &snap);
            Ok(snap)
        }
        Err(SyncError::SubscriptionRequired {
            message,
            upgrade_url,
        }) => {
            manager.stop_poke_listener();
            manager.record_subscription_required(message.clone(), upgrade_url);
            if let Ok(profile) = fetch_account_authenticated(collection, &store, now_millis()) {
                manager.record_account_profile(&profile);
            }
            if let Ok(snap) = manager.snapshot(collection) {
                emit_status(app, &snap);
            }
            Err(message)
        }
        Err(SyncError::Unauthorized) => {
            manager.stop_poke_listener();
            let msg = SESSION_EXPIRED_MESSAGE.to_owned();
            manager.record_session_expired(collection, msg.clone());
            if let Ok(snap) = manager.snapshot(collection) {
                emit_status(app, &snap);
            }
            Err(msg)
        }
        Err(err) => {
            let msg = format_sync_error(&err);
            manager.set_activity(SyncActivity::Error, Some(msg.clone()));
            if let Ok(snap) = manager.snapshot(collection) {
                emit_status(app, &snap);
            }
            Err(msg)
        }
    }
}

fn finish_connect(
    app: &AppHandle,
    collection: &Collection,
    manager: &SyncManager,
    server_url: &str,
    creds: StoredCredentials,
    reset_existing_binding: bool,
) -> Result<SignInOutcome, String> {
    let _guard = manager
        .sync_lock
        .lock()
        .map_err(|_| "sync lock poisoned".to_owned())?;
    let store = KeyringCredentialStore;
    let now = now_millis();
    match connect_collection(
        collection,
        &store,
        server_url,
        &creds,
        now,
        reset_existing_binding,
    ) {
        Ok(_) => {
            manager.clear_needs_reauth();
            // Inspect GET /v1/account first so newly signed-in `state == "none"` accounts land
            // cleanly on activation choices without triggering a spurious 402 sync error.
            if let Ok(profile) = fetch_account_authenticated(collection, &store, now_millis()) {
                manager.record_account_profile(&profile);
                let can_sync = profile
                    .entitlement
                    .as_ref()
                    .map(|e| e.sync_enabled)
                    .unwrap_or(profile.sync_enabled);
                if !can_sync {
                    manager.stop_poke_listener();
                    let snapshot = manager.snapshot(collection)?;
                    emit_status(app, &snapshot);
                    return Ok(SignInOutcome::Connected {
                        snapshot: Box::new(snapshot),
                        synced: false,
                        sync_error: None,
                    });
                }
            }

            manager.restart_poke_listener(app, collection);
            match run_sync_with_lock_held(app, collection, manager) {
                Ok(snapshot) => Ok(SignInOutcome::Connected {
                    snapshot: Box::new(snapshot),
                    synced: true,
                    sync_error: None,
                }),
                Err(err) => {
                    let snapshot = manager.snapshot(collection)?;
                    emit_status(app, &snapshot);
                    Ok(SignInOutcome::Connected {
                        snapshot: Box::new(snapshot),
                        synced: false,
                        sync_error: Some(err),
                    })
                }
            }
        }
        Err(SyncError::AccountMismatch {
            bound_server_url,
            bound_account_id,
            incoming_server_url,
            incoming_account_id,
        }) => {
            let incoming_email = creds.email().map(str::to_owned);
            let incoming_provider = creds.provider().to_owned();
            manager.stash_pending_switch(incoming_server_url.clone(), creds);
            Ok(SignInOutcome::AccountMismatch {
                bound_server_url,
                bound_account_id,
                incoming_server_url,
                incoming_account_id,
                incoming_email,
                incoming_provider,
            })
        }
        Err(err) => Err(format_sync_error(&err)),
    }
}

#[tauri::command]
pub fn sync_get_status(
    collection: State<'_, Collection>,
    manager: State<'_, SyncManager>,
) -> Result<SyncStatusSnapshot, String> {
    manager.snapshot(&collection)
}

#[tauri::command]
pub async fn sync_fetch_providers(server_url: String) -> Result<AuthProviders, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let client = HttpAuthClient::new(&server_url).map_err(|err| err.to_string())?;
        client.fetch_providers().map_err(|err| err.to_string())
    })
    .await
    .map_err(|err| format!("sync task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_sign_in_oauth(
    app: AppHandle,
    server_url: String,
    provider: OAuthProvider,
) -> Result<SignInOutcome, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let device_id = collection
            .sync_state()
            .map_err(|err| err.to_string())?
            .device_id;

        let creds = run_loopback_oauth(
            &server_url,
            provider,
            &device_id,
            now_millis(),
            DEFAULT_OAUTH_TIMEOUT,
            open_system_browser,
        )
        .map_err(|err| err.to_string())?;

        finish_connect(&app, &collection, &manager, &server_url, creds, false)
    })
    .await
    .map_err(|err| format!("sign-in task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_sign_in_token(
    app: AppHandle,
    server_url: String,
    token: String,
) -> Result<SignInOutcome, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let creds = verify_dev_token(&server_url, &token).map_err(|err| err.to_string())?;
        finish_connect(&app, &collection, &manager, &server_url, creds, false)
    })
    .await
    .map_err(|err| format!("token sign-in task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_confirm_account_switch(app: AppHandle) -> Result<SignInOutcome, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let Some((server_url, creds)) = manager.take_pending_switch() else {
            return Err("no pending account switch to confirm".into());
        };
        finish_connect(&app, &collection, &manager, &server_url, creds, true)
    })
    .await
    .map_err(|err| format!("account switch task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_cancel_account_switch(app: AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        let manager = app.state::<SyncManager>();
        if let Some((server_url, creds)) = manager.take_pending_switch() {
            if let Some(refresh_token) = creds.refresh_token() {
                if let Ok(client) = HttpAuthClient::new(&server_url) {
                    let _ = client.logout(refresh_token);
                }
            }
        }
        Ok(())
    })
    .await
    .map_err(|err| format!("cancel switch task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_now(app: AppHandle) -> Result<SyncStatusSnapshot, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        run_sync_locked(&app, &collection, &manager)
    })
    .await
    .map_err(|err| format!("sync task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_refresh_account(app: AppHandle) -> Result<SyncStatusSnapshot, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        let store = KeyringCredentialStore;
        let profile = fetch_account_authenticated(&collection, &store, now_millis())
            .map_err(|err| handle_command_auth_error(&app, &collection, &manager, &err))?;
        manager.record_account_profile(&profile);
        manager.reconcile_poke_listener(&app, &collection);
        let snap = manager.snapshot(&collection)?;
        emit_status(&app, &snap);
        Ok(snap)
    })
    .await
    .map_err(|err| format!("account refresh task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_start_trial(app: AppHandle) -> Result<SyncStatusSnapshot, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        let store = KeyringCredentialStore;
        let profile = start_trial_authenticated(&collection, &store, now_millis())
            .map_err(|err| handle_command_auth_error(&app, &collection, &manager, &err))?;
        manager.record_account_profile(&profile);
        let can_sync = profile
            .entitlement
            .as_ref()
            .map(|e| e.sync_enabled)
            .unwrap_or(profile.sync_enabled);
        if can_sync {
            manager.restart_poke_listener(&app, &collection);
            run_sync_with_lock_held(&app, &collection, &manager)
        } else {
            manager.stop_poke_listener();
            let snap = manager.snapshot(&collection)?;
            emit_status(&app, &snap);
            Ok(snap)
        }
    })
    .await
    .map_err(|err| format!("start trial task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_sign_out(app: AppHandle) -> Result<SyncStatusSnapshot, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        manager.stop_poke_listener();
        let store = KeyringCredentialStore;
        if let Err(err) = sign_out(&collection, &store) {
            manager.reconcile_poke_listener(&app, &collection);
            return Err(format_sync_error(&err));
        }
        manager.clear_session_metadata();
        let snap = manager.snapshot(&collection)?;
        emit_status(&app, &snap);
        Ok(snap)
    })
    .await
    .map_err(|err| format!("sign-out task failed: {err}"))?
}

#[tauri::command]
pub fn sync_open_external_url(url: String) -> Result<(), String> {
    open_system_browser(&url).map_err(|err| err.to_string())
}

#[tauri::command]
pub async fn sync_open_polar_checkout(app: AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        let store = KeyringCredentialStore;
        let checkout_url =
            create_polar_checkout_authenticated(&collection, &store, now_millis())
                .map_err(|err| handle_command_auth_error(&app, &collection, &manager, &err))?;
        open_system_browser(&checkout_url).map_err(|err| err.to_string())
    })
    .await
    .map_err(|err| format!("checkout task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_open_polar_portal(app: AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        let store = KeyringCredentialStore;
        let portal_url = create_polar_portal_authenticated(&collection, &store, now_millis())
            .map_err(|err| handle_command_auth_error(&app, &collection, &manager, &err))?;
        open_system_browser(&portal_url).map_err(|err| err.to_string())
    })
    .await
    .map_err(|err| format!("billing portal task failed: {err}"))?
}

#[tauri::command]
pub async fn sync_delete_account(app: AppHandle) -> Result<SyncStatusSnapshot, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        let manager = app.state::<SyncManager>();
        let _guard = manager
            .sync_lock
            .lock()
            .map_err(|_| "sync lock poisoned".to_owned())?;
        manager.stop_poke_listener();
        let store = KeyringCredentialStore;
        if let Err(err) = delete_cloud_account(&collection, &store, now_millis()) {
            let msg = handle_command_auth_error(&app, &collection, &manager, &err);
            manager.reconcile_poke_listener(&app, &collection);
            return Err(msg);
        }
        manager.clear_session_metadata();
        let snap = manager.snapshot(&collection)?;
        emit_status(&app, &snap);
        Ok(snap)
    })
    .await
    .map_err(|err| format!("account deletion task failed: {err}"))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn poke_seq_gating_only_triggers_when_server_seq_advances() {
        assert!(should_trigger_poke_sync(11, 10));
        assert!(!should_trigger_poke_sync(10, 10));
        assert!(!should_trigger_poke_sync(9, 10));
    }

    #[test]
    fn sync_manager_poke_generation_guards_stale_callbacks() {
        let manager = SyncManager::default();
        assert!(manager.is_current_poke_gen(0));
        assert!(manager.set_poke_connected_for_gen(0, true));
        assert!(!manager.set_poke_connected_for_gen(0, true)); // idempotent
        assert!(!manager.set_poke_connected_for_gen(99, false)); // stale gen ignored

        let was_connected = manager.stop_poke_listener();
        assert!(was_connected);
        assert!(!manager.is_current_poke_gen(0));
        assert!(manager.is_current_poke_gen(1));
        assert!(!manager.set_poke_connected_for_gen(0, true));
    }

    struct TempTestCollection {
        dir: std::path::PathBuf,
        collection: Collection,
    }

    impl TempTestCollection {
        fn open(label: &str) -> Self {
            use std::sync::atomic::{AtomicU64, Ordering};
            static SEQ: AtomicU64 = AtomicU64::new(0);
            let n = SEQ.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "rem-sync-manager-test-{}-{}-{n}",
                label,
                std::process::id()
            ));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            let collection = Collection::open(dir.join("rem.sqlite")).unwrap();
            Self { dir, collection }
        }
    }

    impl Drop for TempTestCollection {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    #[test]
    fn stop_poke_listener_for_gen_handles_early_event_before_listener_handle_is_installed() {
        let manager = SyncManager::default();
        // Before `rt.poke_listener = Some(handle)` runs, `poke_listener` is None and `poke_connected` is false.
        assert!(manager.is_current_poke_gen(0));
        assert!(
            manager.stop_poke_listener_for_gen(0),
            "early SessionExpired for active generation must not be dropped when handle is not yet stored"
        );
        assert!(!manager.is_current_poke_gen(0));
        assert!(manager.is_current_poke_gen(1));
        // Stale / duplicate stop for gen 0 is ignored.
        assert!(!manager.stop_poke_listener_for_gen(0));
    }

    #[test]
    fn sync_manager_auto_clears_needs_reauth_when_keychain_token_changes() {
        use rem_sync::{save_collection_credentials, MemoryCredentialStore};

        let temp = TempTestCollection::open("reauth");
        let store = MemoryCredentialStore::default();
        let server_url = "https://sync.example.com";
        let account_id = "usr_reauth";

        let initial_creds = StoredCredentials::OAuth {
            account_id: account_id.into(),
            email: Some("alice@example.com".into()),
            provider: "apple".into(),
            access_token: "jwt-old".into(),
            access_expires_at: 999_999,
            refresh_token: "rt-expired".into(),
            device_id: None,
        };
        connect_collection(
            &temp.collection,
            &store,
            server_url,
            &initial_creds,
            1_000,
            false,
        )
        .unwrap();
        let device_id = temp.collection.sync_state().unwrap().device_id;

        let manager = SyncManager::default();
        manager.record_session_expired_with_store(
            &temp.collection,
            &store,
            SESSION_EXPIRED_MESSAGE.to_owned(),
        );

        // Same token in Keychain -> needs_reauth stays true and poke stays stopped.
        let snap1 = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(snap1.signed_in);
        assert!(snap1.needs_reauth);
        assert!(matches!(
            manager.prepare_poke_reconcile(&temp.collection, &store, false),
            PokeReconcileAction::Stop { .. }
        ));

        // Simulate `rem sync login` in CLI replacing the refresh token in Keychain.
        let cli_creds = StoredCredentials::OAuth {
            account_id: account_id.into(),
            email: Some("alice@example.com".into()),
            provider: "apple".into(),
            access_token: "jwt-from-cli".into(),
            access_expires_at: 9_999_999,
            refresh_token: "rt-fresh-from-cli".into(),
            device_id: Some(device_id.clone()),
        };
        save_collection_credentials(&store, server_url, account_id, &device_id, &cli_creds)
            .unwrap();

        // snapshot() auto-clears needs_reauth & last_error.
        let snap2 = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(snap2.signed_in);
        assert!(!snap2.needs_reauth);
        assert!(snap2.last_error.is_none());
        assert_eq!(snap2.activity, SyncActivity::Idle);

        // Also verify prepare_poke_reconcile() auto-clears needs_reauth directly and allows poke spawn.
        manager.record_session_expired_with_store(
            &temp.collection,
            &store,
            SESSION_EXPIRED_MESSAGE.to_owned(),
        );
        let cli_creds_2 = StoredCredentials::OAuth {
            account_id: account_id.into(),
            email: Some("alice@example.com".into()),
            provider: "apple".into(),
            access_token: "jwt-from-cli-2".into(),
            access_expires_at: 9_999_999,
            refresh_token: "rt-fresh-from-cli-2".into(),
            device_id: Some(device_id.clone()),
        };
        save_collection_credentials(&store, server_url, account_id, &device_id, &cli_creds_2)
            .unwrap();
        assert!(matches!(
            manager.prepare_poke_reconcile(&temp.collection, &store, false),
            PokeReconcileAction::Spawn { .. }
        ));
        let snap3 = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(!snap3.needs_reauth);
    }

    #[test]
    fn sync_manager_preserves_signed_in_and_poke_listener_on_transient_credential_store_error() {
        use rem_sync::MemoryCredentialStore;

        struct LockedKeychainStore {
            inner: MemoryCredentialStore,
            locked: Mutex<bool>,
        }

        impl CredentialStore for LockedKeychainStore {
            fn load(
                &self,
                server_url: &str,
                account_id: &str,
            ) -> Result<Option<StoredCredentials>, SyncError> {
                if *self.locked.lock().unwrap() {
                    return Err(SyncError::CredentialStore("Keychain is locked".into()));
                }
                self.inner.load(server_url, account_id)
            }

            fn save(
                &self,
                server_url: &str,
                account_id: &str,
                credentials: &StoredCredentials,
            ) -> Result<(), SyncError> {
                self.inner.save(server_url, account_id, credentials)
            }

            fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
                self.inner.delete(server_url, account_id)
            }
        }

        let temp = TempTestCollection::open("locked");
        let store = LockedKeychainStore {
            inner: MemoryCredentialStore::default(),
            locked: Mutex::new(false),
        };
        let server_url = "https://sync.example.com";
        let creds = StoredCredentials::OAuth {
            account_id: "usr_lock".into(),
            email: Some("locked@example.com".into()),
            provider: "google".into(),
            access_token: "jwt-1".into(),
            access_expires_at: 999_999,
            refresh_token: "rt-1".into(),
            device_id: None,
        };
        connect_collection(&temp.collection, &store, server_url, &creds, 1_000, false).unwrap();

        let manager = SyncManager::default();
        let healthy = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(healthy.signed_in);
        assert_eq!(healthy.email.as_deref(), Some("locked@example.com"));

        // Lock Keychain transiently: MUST keep signed_in=true and MUST NOT tear down poke listener.
        *store.locked.lock().unwrap() = true;
        let during_lock = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(
            during_lock.signed_in,
            "transient Keychain lock error must not flash signed_in=false"
        );
        assert_eq!(during_lock.email.as_deref(), Some("locked@example.com"));
        assert!(
            matches!(
                manager.prepare_poke_reconcile(&temp.collection, &store, false),
                PokeReconcileAction::Noop
            ),
            "transient Keychain lock error must not stop running poke listener"
        );
    }

    #[test]
    fn entitlement_and_subscription_required_stay_consistent_across_success_and_402() {
        use rem_sync::{EntitlementInfo, EntitlementState, MemoryCredentialStore};

        let temp = TempTestCollection::open("entitlement-sub-sync");
        let store = MemoryCredentialStore::default();
        let creds = StoredCredentials::OAuth {
            account_id: "usr_sub".into(),
            email: Some("sub@example.com".into()),
            provider: "google".into(),
            access_token: "jwt-1".into(),
            access_expires_at: 999_999,
            refresh_token: "rt-1".into(),
            device_id: None,
        };
        connect_collection(
            &temp.collection,
            &store,
            "https://sync.example.com",
            &creds,
            1_000,
            false,
        )
        .unwrap();

        let make_profile = |state: EntitlementState, sync_enabled: bool| AccountProfile {
            id: "usr_sub".into(),
            email: Some("sub@example.com".into()),
            providers: vec!["google".into()],
            auth_method: "oauth".into(),
            sync_enabled,
            subscription_required: !sync_enabled,
            subscription_status: None,
            upgrade_url: None,
            entitlement: Some(EntitlementInfo {
                state,
                sync_enabled,
                provider: Some("polar".into()),
                plan: Some("annual".into()),
                expires_at: None,
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 14,
                price_display: "$5/year".into(),
                can_subscribe_polar: !sync_enabled,
                can_manage_billing: sync_enabled,
            }),
        };

        // Expired entitlement -> user subscribes -> sync_now succeeds -> poke listener resumes.
        let manager = SyncManager::default();
        manager.record_account_profile(&make_profile(EntitlementState::Expired, false));
        manager.record_success(2_000);
        let snap_ok = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(!snap_ok.subscription_required);
        assert!(snap_ok.entitlement.is_none());
        assert!(matches!(
            manager.prepare_poke_reconcile(&temp.collection, &store, false),
            PokeReconcileAction::Spawn { .. }
        ));

        // Active entitlement -> subscription expires -> 402 pauses poke listener even if profile refresh fails.
        manager.record_account_profile(&make_profile(EntitlementState::Active, true));
        manager.record_subscription_required("Active subscription required".into(), None);
        let snap_sub = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(snap_sub.subscription_required);
        assert!(snap_sub.entitlement.is_none());
        assert!(matches!(
            manager.prepare_poke_reconcile(&temp.collection, &store, false),
            PokeReconcileAction::Stop { .. }
        ));
    }

    #[test]
    fn external_sign_out_clears_stale_metadata_while_preserving_pending_switch() {
        use rem_sync::{EntitlementInfo, EntitlementState, MemoryCredentialStore};

        let temp = TempTestCollection::open("external-signout");
        let store = MemoryCredentialStore::default();
        let server_url = "https://sync.example.com";
        let creds = StoredCredentials::OAuth {
            account_id: "usr_cli".into(),
            email: Some("alice@example.com".into()),
            provider: "apple".into(),
            access_token: "jwt-1".into(),
            access_expires_at: 999_999,
            refresh_token: "rt-1".into(),
            device_id: None,
        };
        connect_collection(&temp.collection, &store, server_url, &creds, 1_000, false).unwrap();

        let manager = SyncManager::default();
        let _ = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        manager.record_account_profile(&AccountProfile {
            id: "usr_cli".into(),
            email: Some("alice@example.com".into()),
            providers: vec!["apple".into()],
            auth_method: "oauth".into(),
            sync_enabled: false,
            subscription_required: true,
            subscription_status: None,
            upgrade_url: Some("https://sync.example.com/upgrade".into()),
            entitlement: Some(EntitlementInfo {
                state: EntitlementState::Expired,
                sync_enabled: false,
                provider: Some("polar".into()),
                plan: None,
                expires_at: None,
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 14,
                price_display: "$5/year".into(),
                can_subscribe_polar: true,
                can_manage_billing: false,
            }),
        });
        manager.stash_pending_switch(server_url.into(), creds.clone());

        // Simulate `rem sync logout` in CLI.
        sign_out(&temp.collection, &store).unwrap();
        let snap = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(!snap.signed_in);
        assert_eq!(snap.email, None);
        assert_eq!(snap.provider, None);
        assert_eq!(snap.entitlement, None);
        assert!(!snap.subscription_required);
        assert_eq!(snap.upgrade_url, None);
        assert_eq!(snap.last_error, None);
        assert_eq!(snap.activity, SyncActivity::Idle);

        // Stashed account switch is preserved across passive snapshots.
        assert!(manager.take_pending_switch().is_some());

        // Re-signing in via CLI afterwards is not wedged by prior Expired entitlement.
        let fresh = StoredCredentials::OAuth {
            account_id: "usr_cli".into(),
            email: Some("alice@example.com".into()),
            provider: "apple".into(),
            access_token: "jwt-2".into(),
            access_expires_at: 9_999_999,
            refresh_token: "rt-2".into(),
            device_id: None,
        };
        connect_collection(&temp.collection, &store, server_url, &fresh, 2_000, false).unwrap();
        assert!(matches!(
            manager.prepare_poke_reconcile(&temp.collection, &store, false),
            PokeReconcileAction::Spawn { .. }
        ));
    }

    #[test]
    fn record_account_profile_clears_session_expired_error_even_for_expired_entitlement() {
        use rem_sync::{EntitlementInfo, EntitlementState, MemoryCredentialStore};

        let temp = TempTestCollection::open("profile-clears-reauth-error");
        let store = MemoryCredentialStore::default();
        let creds = StoredCredentials::OAuth {
            account_id: "usr_exp".into(),
            email: Some("exp@example.com".into()),
            provider: "google".into(),
            access_token: "jwt-1".into(),
            access_expires_at: 999_999,
            refresh_token: "rt-1".into(),
            device_id: None,
        };
        connect_collection(
            &temp.collection,
            &store,
            "https://sync.example.com",
            &creds,
            1_000,
            false,
        )
        .unwrap();

        let expired_profile = AccountProfile {
            id: "usr_exp".into(),
            email: Some("exp@example.com".into()),
            providers: vec!["google".into()],
            auth_method: "oauth".into(),
            sync_enabled: false,
            subscription_required: true,
            subscription_status: None,
            upgrade_url: None,
            entitlement: Some(EntitlementInfo {
                state: EntitlementState::Expired,
                sync_enabled: false,
                provider: Some("polar".into()),
                plan: None,
                expires_at: None,
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 14,
                price_display: "$5/year".into(),
                can_subscribe_polar: true,
                can_manage_billing: false,
            }),
        };

        let manager = SyncManager::default();
        manager.record_session_expired_with_store(
            &temp.collection,
            &store,
            SESSION_EXPIRED_MESSAGE.to_owned(),
        );
        manager.record_account_profile(&expired_profile);
        let snap = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert!(!snap.needs_reauth);
        assert!(snap.subscription_required);
        assert_eq!(snap.activity, SyncActivity::Idle);
        assert_eq!(snap.last_error, None);

        // When coming from a 402 subscription error (not needs_reauth), preserve the 402 message.
        manager.record_subscription_required("Active subscription required.".into(), None);
        manager.record_account_profile(&expired_profile);
        let snap_402 = manager
            .snapshot_with_store(&temp.collection, &store)
            .unwrap();
        assert_eq!(snap_402.activity, SyncActivity::Idle);
        assert_eq!(
            snap_402.last_error.as_deref(),
            Some("Active subscription required.")
        );
    }
}
