use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use rem_core::{Collection, CollectionError, SyncMode};
use sha2::{Digest, Sha256};

use crate::auth_client::{AuthClient, HttpAuthClient};
use crate::client::{sync_collection, SyncReport};
use crate::credentials::{
    delete_collection_credentials, load_collection_credentials, normalize_server_url,
    save_collection_credentials, scoped_credential_account, CredentialStore, StoredCredentials,
};
use crate::error::SyncError;
use crate::protocol::AccountProfile;
use crate::transport::{HttpTransport, SyncTransport};

const TOKEN_REFRESH_LEEWAY_MS: i64 = 60_000;
const REFRESH_RETRY_WINDOW: Duration = Duration::from_secs(30);
const REFRESH_RETRY_DELAY: Duration = Duration::from_millis(250);

/// Tracks elapsed wall-clock time (including across locks, long syncs, browser OAuth, and sleep)
/// relative to a caller-supplied `now_ms` baseline so synthetic timestamps in deterministic unit
/// tests keep working while real sessions never stamp stale `access_expires_at` values.
#[derive(Debug, Clone, Copy)]
pub(crate) struct WallClockAnchor {
    base_now_ms: i64,
    start_wall: SystemTime,
}

impl WallClockAnchor {
    pub(crate) fn new(base_now_ms: i64) -> Self {
        Self {
            base_now_ms,
            start_wall: SystemTime::now(),
        }
    }

    pub(crate) fn now_ms(&self) -> i64 {
        let elapsed_ms = SystemTime::now()
            .duration_since(self.start_wall)
            .map(|d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
            .unwrap_or(0);
        self.base_now_ms.saturating_add(elapsed_ms)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectResult {
    pub account_id: String,
    pub email: Option<String>,
    pub provider: String,
    pub server_url: String,
    pub enqueued_bootstrap_ops: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PokeAuth {
    pub server_url: String,
    pub device_id: String,
    pub access_token: String,
    /// `true` when this call performed a live OAuth token refresh (as opposed to reusing a
    /// cached or already-rotated Keychain token).
    pub refreshed: bool,
}

/// Prepare authenticated WebSocket poke credentials (`server_url`, `device_id`, fresh `access_token`)
/// for a cloud-synced collection, refreshing OAuth tokens when expiring soon or when `force_refresh`
/// is true (e.g. after a 401 handshake failure).
pub fn prepare_poke_auth(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
    force_refresh: bool,
) -> Result<PokeAuth, SyncError> {
    prepare_poke_auth_for_retry(collection, store, now_ms, force_refresh, None)
}

/// Like [`prepare_poke_auth`], but accepts the bearer token that just failed a WebSocket handshake
/// (`failed_access_token`). When `force_refresh` is true and Keychain already holds a different,
/// unexpired access token (e.g. rotated by a concurrent `sync_now`), it reuses that token instead
/// of performing a redundant refresh-token rotation.
pub fn prepare_poke_auth_for_retry(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
    force_refresh: bool,
    failed_access_token: Option<&str>,
) -> Result<PokeAuth, SyncError> {
    let state = collection.sync_state()?;
    if state.mode != SyncMode::Cloud {
        return Err(SyncError::NotConfigured("sync_mode is set to local".into()));
    }
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    prepare_poke_auth_for_retry_with_client(
        collection,
        store,
        &auth_client,
        now_ms,
        force_refresh,
        failed_access_token,
    )
}

pub fn prepare_poke_auth_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
    force_refresh: bool,
) -> Result<PokeAuth, SyncError> {
    prepare_poke_auth_for_retry_with_client(
        collection,
        store,
        auth_client,
        now_ms,
        force_refresh,
        None,
    )
}

pub fn prepare_poke_auth_for_retry_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
    force_refresh: bool,
    failed_access_token: Option<&str>,
) -> Result<PokeAuth, SyncError> {
    let clock = WallClockAnchor::new(now_ms);
    let state = collection.sync_state()?;
    if state.mode != SyncMode::Cloud {
        return Err(SyncError::NotConfigured("sync_mode is set to local".into()));
    }
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let account_id = state
        .account_id
        .ok_or_else(|| SyncError::NotConfigured("account_id is not set".into()))?;

    let mut creds = load_session_credentials(
        collection,
        store,
        &server_url,
        &account_id,
        &state.device_id,
    )?
    .ok_or_else(|| SyncError::NotAuthenticated("no stored credentials for this account".into()))?;

    let already_rotated_past_failed = failed_access_token
        .map(str::trim)
        .filter(|tok| !tok.is_empty())
        .is_some_and(|failed| creds.bearer_token().trim() != failed);

    let effective_now = clock.now_ms();
    let should_refresh = if force_refresh {
        !already_rotated_past_failed || creds.needs_refresh(effective_now, TOKEN_REFRESH_LEEWAY_MS)
    } else {
        creds.needs_refresh(effective_now, TOKEN_REFRESH_LEEWAY_MS)
    };

    let mut refreshed = false;
    if should_refresh {
        let (next_creds, did_live_refresh) = refresh_and_persist_with_status(
            collection,
            store,
            auth_client,
            &server_url,
            &account_id,
            &state.device_id,
            &creds,
            &clock,
        )?;
        creds = next_creds;
        refreshed = did_live_refresh;
    }

    Ok(PokeAuth {
        server_url,
        device_id: state.device_id,
        access_token: creds.bearer_token().to_owned(),
        refreshed,
    })
}

/// Validate a personal/self-hosted dev bearer token against `GET /v1/account` and return storable credentials.
pub fn verify_dev_token(server_url: &str, token: &str) -> Result<StoredCredentials, SyncError> {
    let trimmed = token.trim();
    if trimmed.is_empty() {
        return Err(SyncError::NotAuthenticated(
            "bearer token must not be blank".into(),
        ));
    }
    let auth_client = HttpAuthClient::new(server_url)?;
    verify_dev_token_with_client(&auth_client, trimmed)
}

pub fn verify_dev_token_with_client(
    auth_client: &dyn AuthClient,
    token: &str,
) -> Result<StoredCredentials, SyncError> {
    let profile = auth_client.get_account(token)?;
    Ok(StoredCredentials::DevToken {
        account_id: profile.id,
        token: token.trim().to_owned(),
    })
}

/// Bind `collection` to `(server_url, credentials.account_id())`, persisting tokens in `store`.
///
/// Rejects switching to a different `(server_url, account_id)` unless `reset_existing_binding` is `true`.
pub fn connect_collection(
    collection: &Collection,
    store: &dyn CredentialStore,
    server_url: &str,
    credentials: &StoredCredentials,
    now_ms: i64,
    reset_existing_binding: bool,
) -> Result<ConnectResult, SyncError> {
    let clock = WallClockAnchor::new(now_ms);
    let normalized_url = normalize_server_url(server_url);
    let incoming_account = credentials.account_id().to_owned();
    let state = collection.sync_state()?;
    let device_id = state.device_id.clone();

    let mut same_binding = false;
    if let (Some(bound_url), Some(bound_account)) = (&state.server_url, &state.account_id) {
        same_binding =
            normalize_server_url(bound_url) == normalized_url && bound_account == &incoming_account;
        if !same_binding {
            if !reset_existing_binding {
                return Err(SyncError::AccountMismatch {
                    bound_server_url: bound_url.clone(),
                    bound_account_id: bound_account.clone(),
                    incoming_server_url: normalized_url,
                    incoming_account_id: incoming_account,
                });
            }
            {
                let old_lock = refresh_lock_for(bound_url, bound_account, &device_id);
                let _old_in_proc = old_lock
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                let _old_cross_proc = acquire_cross_process_refresh_lock(
                    collection,
                    bound_url,
                    bound_account,
                    &device_id,
                );
                clear_pending_refresh_write(bound_url, bound_account, &device_id);
                let _ = delete_collection_credentials(store, bound_url, bound_account, &device_id);
            }
            collection.reset_cloud_sync()?;
        }
    }

    let lock = refresh_lock_for(&normalized_url, &incoming_account, &device_id);
    let _in_process_guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let _cross_process_guard = acquire_cross_process_refresh_lock(
        collection,
        &normalized_url,
        &incoming_account,
        &device_id,
    );

    // Snapshot pre-existing credentials when re-authenticating the same binding so an
    // `enable_cloud_sync` failure restores them instead of wiping a valid Keychain entry.
    let previous_creds = if same_binding {
        Some(load_collection_credentials(
            store,
            &normalized_url,
            &incoming_account,
            &device_id,
        ))
    } else {
        None
    };

    save_collection_credentials(
        store,
        &normalized_url,
        &incoming_account,
        &device_id,
        credentials,
    )?;
    // Only clear any in-process pending refresh write AFTER the new credentials are saved.
    clear_pending_refresh_write(&normalized_url, &incoming_account, &device_id);

    let rollback_credentials = || match &previous_creds {
        Some(Ok(Some(prev))) => {
            let _ = save_collection_credentials(
                store,
                &normalized_url,
                &incoming_account,
                &device_id,
                prev,
            );
        }
        Some(Err(_)) => {}
        Some(Ok(None)) | None => {
            let _ = delete_collection_credentials(
                store,
                &normalized_url,
                &incoming_account,
                &device_id,
            );
        }
    };

    let enqueued =
        match collection.enable_cloud_sync(&normalized_url, &incoming_account, clock.now_ms()) {
            Ok(count) => count,
            Err(CollectionError::Conflict { id, .. }) => {
                rollback_credentials();
                return Err(SyncError::AccountMismatch {
                    bound_server_url: state.server_url.unwrap_or_default(),
                    bound_account_id: id,
                    incoming_server_url: normalized_url,
                    incoming_account_id: incoming_account,
                });
            }
            Err(err) => {
                rollback_credentials();
                return Err(SyncError::Collection(err));
            }
        };

    Ok(ConnectResult {
        account_id: incoming_account,
        email: credentials.email().map(str::to_owned),
        provider: credentials.provider().to_owned(),
        server_url: normalized_url,
        enqueued_bootstrap_ops: enqueued,
    })
}

/// Sync `collection` using credentials from `store`, refreshing expired OAuth JWTs automatically.
pub fn sync_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<SyncReport, SyncError> {
    let state = collection.sync_state()?;
    if state.mode != SyncMode::Cloud {
        return Err(SyncError::NotConfigured("sync_mode is set to local".into()));
    }
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    sync_with_credentials(
        collection,
        store,
        &auth_client,
        |url, token| Ok(Box::new(HttpTransport::new(url, token)?)),
        now_ms,
    )
}

pub fn sync_with_credentials<F>(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    make_transport: F,
    now_ms: i64,
) -> Result<SyncReport, SyncError>
where
    F: Fn(&str, &str) -> Result<Box<dyn SyncTransport>, SyncError>,
{
    let clock = WallClockAnchor::new(now_ms);
    let state = collection.sync_state()?;
    if state.mode != SyncMode::Cloud {
        return Err(SyncError::NotConfigured("sync_mode is set to local".into()));
    }
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let account_id = state
        .account_id
        .ok_or_else(|| SyncError::NotConfigured("account_id is not set".into()))?;

    let mut creds = load_session_credentials(
        collection,
        store,
        &server_url,
        &account_id,
        &state.device_id,
    )?
    .ok_or_else(|| SyncError::NotAuthenticated("no stored credentials for this account".into()))?;

    if creds.needs_refresh(clock.now_ms(), TOKEN_REFRESH_LEEWAY_MS) {
        creds = refresh_and_persist(
            collection,
            store,
            auth_client,
            &server_url,
            &account_id,
            &state.device_id,
            &creds,
            &clock,
        )?;
    }

    let transport = make_transport(&server_url, creds.bearer_token())?;
    match sync_collection(collection, transport.as_ref(), clock.now_ms()) {
        Ok(report) => Ok(report),
        Err(SyncError::Unauthorized) if creds.refresh_token().is_some() => {
            let refreshed = refresh_and_persist(
                collection,
                store,
                auth_client,
                &server_url,
                &account_id,
                &state.device_id,
                &creds,
                &clock,
            )?;
            let retry_transport = make_transport(&server_url, refreshed.bearer_token())?;
            sync_collection(collection, retry_transport.as_ref(), clock.now_ms())
        }
        Err(err) => Err(err),
    }
}

/// Sign out: revoke server refresh token (best-effort), delete local Keychain entry, pause sync.
/// Local cards and account binding in `sync_meta` remain intact.
pub fn sign_out(collection: &Collection, store: &dyn CredentialStore) -> Result<(), SyncError> {
    sign_out_inner(collection, store, |server_url, refresh_token| {
        if let Ok(auth_client) = HttpAuthClient::new(server_url) {
            let _ = auth_client.logout(refresh_token);
        }
    })
}

pub fn sign_out_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
) -> Result<(), SyncError> {
    sign_out_inner(collection, store, |_server_url, refresh_token| {
        let _ = auth_client.logout(refresh_token);
    })
}

fn sign_out_inner<F>(
    collection: &Collection,
    store: &dyn CredentialStore,
    revoke: F,
) -> Result<(), SyncError>
where
    F: Fn(&str, &str),
{
    let state = collection.sync_state()?;
    let mut cred_delete_err: Option<SyncError> = None;

    if let (Some(server_url), Some(account_id)) = (&state.server_url, &state.account_id) {
        let lock = refresh_lock_for(server_url, account_id, &state.device_id);
        let _in_process_guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let _cross_process_guard = acquire_cross_process_refresh_lock(
            collection,
            server_url,
            account_id,
            &state.device_id,
        );

        let pending = take_pending_refresh_write(server_url, account_id, &state.device_id);
        let loaded_result =
            load_collection_credentials(store, server_url, account_id, &state.device_id);

        let mut tokens_to_revoke: Vec<String> = Vec::new();
        match loaded_result {
            Ok(Some(loaded)) => {
                let loaded_rt = loaded.refresh_token().map(str::to_owned);
                if let Some(p) = &pending {
                    if loaded_rt.as_deref() == Some(p.previous_refresh_token.as_str()) {
                        if let Some(rt) = p.updated.refresh_token() {
                            tokens_to_revoke.push(rt.to_owned());
                        }
                    } else {
                        if let Some(rt) = loaded_rt {
                            tokens_to_revoke.push(rt);
                        }
                        if let Some(pending_rt) = p.updated.refresh_token() {
                            if !tokens_to_revoke.iter().any(|t| t == pending_rt) {
                                tokens_to_revoke.push(pending_rt.to_owned());
                            }
                        }
                    }
                } else if let Some(rt) = loaded_rt {
                    tokens_to_revoke.push(rt);
                }
            }
            Ok(None) | Err(_) => {
                // Even if Keychain read failed (or returned None), still revoke any in-memory
                // rotated refresh token so the server session does not stay active.
                if let Some(rt) = pending
                    .as_ref()
                    .and_then(|p| p.updated.refresh_token().map(str::to_owned))
                {
                    tokens_to_revoke.push(rt);
                }
            }
        }

        for refresh_token in tokens_to_revoke {
            revoke(server_url, &refresh_token);
        }
        cred_delete_err =
            delete_collection_credentials(store, server_url, account_id, &state.device_id).err();
    }

    // Always pause local cloud sync even if Keychain deletion failed, since server logout ran.
    collection.disable_cloud_sync()?;
    if let Some(err) = cred_delete_err {
        return Err(err);
    }
    Ok(())
}

/// Permanently delete cloud data (`DELETE /v1/account`), remove Keychain credentials, and reset
/// local sync binding back to `Local only` while preserving all local decks and cards.
pub fn delete_cloud_account(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<(), SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    delete_cloud_account_with_client(collection, store, &auth_client, now_ms)
}

pub fn delete_cloud_account_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
) -> Result<(), SyncError> {
    let clock = WallClockAnchor::new(now_ms);
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let account_id = state
        .account_id
        .ok_or_else(|| SyncError::NotConfigured("account_id is not set".into()))?;

    let mut creds = load_session_credentials(
        collection,
        store,
        &server_url,
        &account_id,
        &state.device_id,
    )?
    .ok_or_else(|| SyncError::NotAuthenticated("sign in again before deleting account".into()))?;

    if creds.needs_refresh(clock.now_ms(), TOKEN_REFRESH_LEEWAY_MS) {
        creds = refresh_and_persist(
            collection,
            store,
            auth_client,
            &server_url,
            &account_id,
            &state.device_id,
            &creds,
            &clock,
        )?;
    }

    match auth_client.delete_account(creds.bearer_token()) {
        Ok(()) => {}
        Err(SyncError::Unauthorized) if creds.refresh_token().is_some() => {
            let refreshed = refresh_and_persist(
                collection,
                store,
                auth_client,
                &server_url,
                &account_id,
                &state.device_id,
                &creds,
                &clock,
            )?;
            auth_client.delete_account(refreshed.bearer_token())?;
        }
        Err(err) => return Err(err),
    }

    let cred_delete_err = {
        let lock = refresh_lock_for(&server_url, &account_id, &state.device_id);
        let _in_process_guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let _cross_process_guard = acquire_cross_process_refresh_lock(
            collection,
            &server_url,
            &account_id,
            &state.device_id,
        );
        clear_pending_refresh_write(&server_url, &account_id, &state.device_id);
        delete_collection_credentials(store, &server_url, &account_id, &state.device_id).err()
    };
    // The cloud account has already been permanently deleted on the server; unconditionally reset
    // local sync binding so the collection never remains wedged in Cloud mode.
    collection.reset_cloud_sync()?;
    if let Some(err) = cred_delete_err {
        log::warn!(
            "cloud account deleted and local sync reset, but credential cleanup failed: {err}"
        );
        return Err(err);
    }
    Ok(())
}

/// Fetch `GET /v1/account` using stored credentials, automatically refreshing expired OAuth JWTs.
pub fn fetch_account_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    fetch_account_with_client(collection, store, &auth_client, now_ms)
}

pub fn fetch_account_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.get_account(token)
    })
}

/// Start the optional no-card free trial (`POST /v1/trial/start`), automatically refreshing expired OAuth JWTs.
pub fn start_trial_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    start_trial_with_client(collection, store, &auth_client, now_ms)
}

pub fn start_trial_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.start_trial(token)
    })
}

/// Create a Polar Checkout Session (`POST /v1/billing/polar/checkout`), automatically refreshing expired OAuth JWTs.
pub fn create_polar_checkout_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<String, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    create_polar_checkout_with_client(collection, store, &auth_client, now_ms)
}

pub fn create_polar_checkout_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
) -> Result<String, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.create_polar_checkout(token)
    })
}

/// Create a Polar Customer Portal session (`POST /v1/billing/polar/portal`), automatically refreshing expired OAuth JWTs.
pub fn create_polar_portal_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    now_ms: i64,
) -> Result<String, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    create_polar_portal_with_client(collection, store, &auth_client, now_ms)
}

pub fn create_polar_portal_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
) -> Result<String, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.create_polar_portal(token)
    })
}

/// Verify a StoreKit 2 JWS transaction (`POST /v1/billing/apple/verify`), automatically refreshing expired OAuth JWTs.
pub fn verify_apple_transaction_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    signed_transaction_info: &str,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    verify_apple_transaction_with_client(
        collection,
        store,
        &auth_client,
        signed_transaction_info,
        now_ms,
    )
}

pub fn verify_apple_transaction_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    signed_transaction_info: &str,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.verify_apple_transaction(token, signed_transaction_info)
    })
}

/// Verify a Google Play subscription purchase (`POST /v1/billing/google/verify`), automatically refreshing expired OAuth JWTs.
pub fn verify_google_purchase_authenticated(
    collection: &Collection,
    store: &dyn CredentialStore,
    purchase_token: &str,
    product_id: &str,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let auth_client = HttpAuthClient::new(&server_url)?;
    verify_google_purchase_with_client(
        collection,
        store,
        &auth_client,
        purchase_token,
        product_id,
        now_ms,
    )
}

pub fn verify_google_purchase_with_client(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    purchase_token: &str,
    product_id: &str,
    now_ms: i64,
) -> Result<AccountProfile, SyncError> {
    with_authed_token(collection, store, auth_client, now_ms, |token| {
        auth_client.verify_google_purchase(token, purchase_token, product_id)
    })
}

fn with_authed_token<T, F>(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    now_ms: i64,
    op: F,
) -> Result<T, SyncError>
where
    F: Fn(&str) -> Result<T, SyncError>,
{
    let clock = WallClockAnchor::new(now_ms);
    let state = collection.sync_state()?;
    let server_url = state
        .server_url
        .ok_or_else(|| SyncError::NotConfigured("server_url is not set".into()))?;
    let account_id = state
        .account_id
        .ok_or_else(|| SyncError::NotConfigured("account_id is not set".into()))?;

    let mut creds = load_session_credentials(
        collection,
        store,
        &server_url,
        &account_id,
        &state.device_id,
    )?
    .ok_or_else(|| SyncError::NotAuthenticated("no stored credentials for this account".into()))?;

    if creds.needs_refresh(clock.now_ms(), TOKEN_REFRESH_LEEWAY_MS) {
        creds = refresh_and_persist(
            collection,
            store,
            auth_client,
            &server_url,
            &account_id,
            &state.device_id,
            &creds,
            &clock,
        )?;
    }

    match op(creds.bearer_token()) {
        Ok(value) => Ok(value),
        Err(SyncError::Unauthorized) if creds.refresh_token().is_some() => {
            let refreshed = refresh_and_persist(
                collection,
                store,
                auth_client,
                &server_url,
                &account_id,
                &state.device_id,
                &creds,
                &clock,
            )?;
            op(refreshed.bearer_token())
        }
        Err(err) => Err(err),
    }
}

#[derive(Clone)]
struct PendingRefreshWrite {
    previous_refresh_token: String,
    updated: StoredCredentials,
}

fn pending_refresh_writes() -> &'static Mutex<HashMap<String, PendingRefreshWrite>> {
    static PENDING: OnceLock<Mutex<HashMap<String, PendingRefreshWrite>>> = OnceLock::new();
    PENDING.get_or_init(|| Mutex::new(HashMap::new()))
}

fn has_pending_refresh_write(server_url: &str, account_id: &str, device_id: &str) -> bool {
    let key = refresh_lock_key(server_url, account_id, device_id);
    let guard = pending_refresh_writes()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.contains_key(&key)
}

fn peek_pending_refresh_write(
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Option<PendingRefreshWrite> {
    let key = refresh_lock_key(server_url, account_id, device_id);
    let guard = pending_refresh_writes()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.get(&key).cloned()
}

fn store_pending_refresh_write(
    server_url: &str,
    account_id: &str,
    device_id: &str,
    previous_refresh_token: String,
    updated: StoredCredentials,
) {
    let key = refresh_lock_key(server_url, account_id, device_id);
    let mut guard = pending_refresh_writes()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.insert(
        key,
        PendingRefreshWrite {
            previous_refresh_token,
            updated,
        },
    );
}

fn take_pending_refresh_write(
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Option<PendingRefreshWrite> {
    let key = refresh_lock_key(server_url, account_id, device_id);
    let mut guard = pending_refresh_writes()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.remove(&key)
}

fn clear_pending_refresh_write(server_url: &str, account_id: &str, device_id: &str) {
    let _ = take_pending_refresh_write(server_url, account_id, device_id);
}

fn reconcile_pending_refresh_write_locked(
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
    loaded: Option<StoredCredentials>,
) -> Result<Option<StoredCredentials>, SyncError> {
    let Some(pending) = peek_pending_refresh_write(server_url, account_id, device_id) else {
        return Ok(loaded);
    };

    match &loaded {
        Some(current)
            if current.refresh_token() == Some(pending.previous_refresh_token.as_str()) =>
        {
            save_credentials_with_retry(
                store,
                server_url,
                account_id,
                device_id,
                &pending.updated,
            )?;
            clear_pending_refresh_write(server_url, account_id, device_id);
            log::info!("flushed pending rotated credentials to credential store");
            Ok(Some(pending.updated))
        }
        _ => {
            clear_pending_refresh_write(server_url, account_id, device_id);
            log::info!(
                "discarded pending rotated credentials because credential store changed externally"
            );
            Ok(loaded)
        }
    }
}

fn load_session_credentials(
    collection: &Collection,
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Result<Option<StoredCredentials>, SyncError> {
    if !has_pending_refresh_write(server_url, account_id, device_id) {
        return load_collection_credentials(store, server_url, account_id, device_id);
    }

    let lock = refresh_lock_for(server_url, account_id, device_id);
    let _in_process_guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let _cross_process_guard =
        acquire_cross_process_refresh_lock(collection, server_url, account_id, device_id);

    let loaded = load_collection_credentials(store, server_url, account_id, device_id)?;
    reconcile_pending_refresh_write_locked(store, server_url, account_id, device_id, loaded)
}

fn refresh_lock_key(server_url: &str, account_id: &str, device_id: &str) -> String {
    format!(
        "{}|{}",
        normalize_server_url(server_url).to_lowercase(),
        scoped_credential_account(account_id, device_id)
    )
}

fn refresh_lock_for(server_url: &str, account_id: &str, device_id: &str) -> Arc<Mutex<()>> {
    static LOCKS: OnceLock<Mutex<HashMap<String, Arc<Mutex<()>>>>> = OnceLock::new();
    let key = refresh_lock_key(server_url, account_id, device_id);
    let map = LOCKS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut guard = map.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    Arc::clone(guard.entry(key).or_insert_with(|| Arc::new(Mutex::new(()))))
}

/// Acquire an exclusive advisory OS file lock next to the collection's SQLite database so
/// separate processes sharing the same Keychain entry (e.g. Desktop app + `rem` CLI) never
/// race on single-use refresh token rotation.
fn acquire_cross_process_refresh_lock(
    collection: &Collection,
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Option<File> {
    let db_path = collection.path();
    if db_path.as_os_str().is_empty() || db_path == Path::new(":memory:") {
        return None;
    }
    let parent = match db_path.parent() {
        Some(dir) if !dir.as_os_str().is_empty() => dir,
        _ => Path::new("."),
    };
    if fs::create_dir_all(parent).is_err() {
        return None;
    }
    let digest = Sha256::digest(refresh_lock_key(server_url, account_id, device_id).as_bytes());
    let mut hex_prefix = String::with_capacity(16);
    for byte in &digest[..8] {
        use std::fmt::Write as _;
        let _ = write!(&mut hex_prefix, "{byte:02x}");
    }
    let lock_path = parent.join(format!(".rem-sync-refresh-{hex_prefix}.lock"));
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(&lock_path)
        .ok()?;
    file.lock().ok()?;
    Some(file)
}

fn save_credentials_with_retry(
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
    updated: &StoredCredentials,
) -> Result<(), SyncError> {
    const BACKOFFS_MS: [u64; 4] = [50, 150, 400, 1000];
    let mut last_err = None;
    for attempt in 0..=BACKOFFS_MS.len() {
        match save_collection_credentials(store, server_url, account_id, device_id, updated) {
            Ok(()) => return Ok(()),
            Err(err) => {
                last_err = Some(err);
                if let Some(&delay_ms) = BACKOFFS_MS.get(attempt) {
                    thread::sleep(Duration::from_millis(delay_ms));
                }
            }
        }
    }
    Err(last_err.unwrap_or_else(|| SyncError::CredentialStore("failed to save credentials".into())))
}

#[allow(clippy::too_many_arguments)]
fn refresh_and_persist(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    server_url: &str,
    account_id: &str,
    device_id: &str,
    stale_creds: &StoredCredentials,
    clock: &WallClockAnchor,
) -> Result<StoredCredentials, SyncError> {
    refresh_and_persist_with_status(
        collection,
        store,
        auth_client,
        server_url,
        account_id,
        device_id,
        stale_creds,
        clock,
    )
    .map(|(creds, _)| creds)
}

#[allow(clippy::too_many_arguments)]
fn refresh_and_persist_with_status(
    collection: &Collection,
    store: &dyn CredentialStore,
    auth_client: &dyn AuthClient,
    server_url: &str,
    account_id: &str,
    device_id: &str,
    stale_creds: &StoredCredentials,
    clock: &WallClockAnchor,
) -> Result<(StoredCredentials, bool), SyncError> {
    let Some(stale_refresh) = stale_creds.refresh_token() else {
        return Err(SyncError::Unauthorized);
    };

    let lock = refresh_lock_for(server_url, account_id, device_id);
    let _in_process_guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let _cross_process_guard =
        acquire_cross_process_refresh_lock(collection, server_url, account_id, device_id);

    // Re-check persisted credentials after acquiring both locks (and flush any dirty in-process
    // write-back slot from a prior Keychain save failure): another thread or process (such as
    // `rem` CLI alongside Desktop) may have already rotated the single-use refresh token.
    // Reusing the stale token could trigger server-side reuse detection.
    let loaded = load_collection_credentials(store, server_url, account_id, device_id)?;
    let reconciled =
        reconcile_pending_refresh_write_locked(store, server_url, account_id, device_id, loaded)?;
    let latest_creds = match reconciled {
        Some(current) => {
            let rotated = current.refresh_token() != Some(stale_refresh)
                || current.bearer_token() != stale_creds.bearer_token();
            if rotated && !current.needs_refresh(clock.now_ms(), TOKEN_REFRESH_LEEWAY_MS) {
                return Ok((current, false));
            }
            current
        }
        None => {
            return Err(SyncError::NotAuthenticated(
                "no stored credentials for this account".into(),
            ));
        }
    };

    let Some(refresh_token) = latest_creds.refresh_token() else {
        return Err(SyncError::Unauthorized);
    };

    // Perform 1 bounded retry on `SyncError::Transport` within the 30s window (inside the
    // server's 60s concurrent rotation grace window) so a dropped HTTP response after the server
    // committed rotation recovers the new token pair instead of stranding the client on the old RT.
    let refresh_started = Instant::now();
    let response = match auth_client.refresh_token(refresh_token, device_id) {
        Ok(resp) => resp,
        Err(SyncError::Transport(first_err))
            if refresh_started.elapsed() < REFRESH_RETRY_WINDOW =>
        {
            log::warn!(
                "token refresh transport error ({first_err}); retrying once within grace window"
            );
            thread::sleep(REFRESH_RETRY_DELAY);
            if refresh_started.elapsed() < REFRESH_RETRY_WINDOW {
                auth_client.refresh_token(refresh_token, device_id)?
            } else {
                return Err(SyncError::Transport(first_err));
            }
        }
        Err(err) => return Err(err),
    };

    let updated =
        StoredCredentials::from_oauth_response(response, clock.now_ms()).with_device_id(device_id);
    if updated.account_id() != account_id {
        return Err(SyncError::InvalidResponse(
            "refreshed token belonged to a different account".into(),
        ));
    }

    // Re-check store before saving: if the user signed out or completed a fresh OAuth sign-in
    // while the refresh HTTP request was in flight, avoid resurrecting deleted credentials or
    // clobbering the newer login.
    match load_collection_credentials(store, server_url, account_id, device_id) {
        Ok(None) => {
            return Err(SyncError::NotAuthenticated(
                "credentials were removed during token refresh".into(),
            ));
        }
        Ok(Some(current)) if current.refresh_token() != Some(refresh_token) => {
            if !current.needs_refresh(clock.now_ms(), TOKEN_REFRESH_LEEWAY_MS) {
                return Ok((current, false));
            }
            if let Some(ext_rt) = current.refresh_token() {
                if let Ok(ext_resp) = auth_client.refresh_token(ext_rt, device_id) {
                    let ext_updated =
                        StoredCredentials::from_oauth_response(ext_resp, clock.now_ms())
                            .with_device_id(device_id);
                    if ext_updated.account_id() == account_id
                        && save_credentials_with_retry(
                            store,
                            server_url,
                            account_id,
                            device_id,
                            &ext_updated,
                        )
                        .is_ok()
                    {
                        return Ok((ext_updated, true));
                    }
                }
            }
            // External replacement was already expired and could not be refreshed; fall through
            // to persist our freshly minted `updated` credentials.
        }
        Ok(Some(_)) | Err(_) => {}
    }

    if let Err(err) =
        save_credentials_with_retry(store, server_url, account_id, device_id, &updated)
    {
        // Server has already rotated `refresh_token` -> `updated`. Keep the rotated credentials in
        // an in-process recovery slot so the next call flushes them instead of re-sending the
        // consumed refresh token and triggering server-side family revocation.
        log::warn!(
            "failed to persist rotated credentials to store ({err}); retaining in-process write-back slot"
        );
        store_pending_refresh_write(
            server_url,
            account_id,
            device_id,
            refresh_token.to_owned(),
            updated,
        );
        return Err(err);
    }
    Ok((updated, true))
}
