use std::collections::HashMap;
use std::fmt;
use std::sync::Mutex;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;

use crate::error::SyncError;
use crate::protocol::AuthTokenResponse;

#[cfg(feature = "keyring")]
const KEYRING_SERVICE: &str = "com.shettyh.rem.sync";

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum StoredCredentials {
    #[serde(rename_all = "camelCase")]
    OAuth {
        account_id: String,
        email: Option<String>,
        provider: String,
        access_token: String,
        access_expires_at: i64,
        refresh_token: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        device_id: Option<String>,
    },
    #[serde(rename_all = "camelCase")]
    DevToken { account_id: String, token: String },
}

impl fmt::Debug for StoredCredentials {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::OAuth {
                account_id,
                email,
                provider,
                access_expires_at,
                device_id,
                ..
            } => f
                .debug_struct("StoredCredentials::OAuth")
                .field("account_id", account_id)
                .field("email", email)
                .field("provider", provider)
                .field("access_expires_at", access_expires_at)
                .field("device_id", device_id)
                .field("access_token", &"<redacted>")
                .field("refresh_token", &"<redacted>")
                .finish(),
            Self::DevToken { account_id, .. } => f
                .debug_struct("StoredCredentials::DevToken")
                .field("account_id", account_id)
                .field("token", &"<redacted>")
                .finish(),
        }
    }
}

impl StoredCredentials {
    pub fn from_oauth_response(response: AuthTokenResponse, now_ms: i64) -> Self {
        let ttl_ms = i64::try_from(response.expires_in)
            .unwrap_or(i64::MAX)
            .saturating_mul(1_000);
        Self::OAuth {
            account_id: response.account.id,
            email: response.account.email,
            provider: response.account.provider,
            access_token: response.access_token,
            access_expires_at: now_ms.saturating_add(ttl_ms),
            refresh_token: response.refresh_token,
            device_id: None,
        }
    }

    pub fn device_id(&self) -> Option<&str> {
        match self {
            Self::OAuth { device_id, .. } => device_id
                .as_deref()
                .map(str::trim)
                .filter(|d| !d.is_empty()),
            Self::DevToken { .. } => None,
        }
    }

    pub fn with_device_id(self, device_id: &str) -> Self {
        let trimmed = device_id.trim();
        match self {
            Self::OAuth {
                account_id,
                email,
                provider,
                access_token,
                access_expires_at,
                refresh_token,
                ..
            } => Self::OAuth {
                account_id,
                email,
                provider,
                access_token,
                access_expires_at,
                refresh_token,
                device_id: (!trimmed.is_empty()).then(|| trimmed.to_owned()),
            },
            dev @ Self::DevToken { .. } => dev,
        }
    }

    pub fn account_id(&self) -> &str {
        match self {
            Self::OAuth { account_id, .. } | Self::DevToken { account_id, .. } => account_id,
        }
    }

    pub fn email(&self) -> Option<&str> {
        match self {
            Self::OAuth { email, .. } => email.as_deref(),
            Self::DevToken { .. } => None,
        }
    }

    pub fn provider(&self) -> &str {
        match self {
            Self::OAuth { provider, .. } => provider,
            Self::DevToken { .. } => "dev_token",
        }
    }

    pub fn bearer_token(&self) -> &str {
        match self {
            Self::OAuth { access_token, .. } => access_token,
            Self::DevToken { token, .. } => token,
        }
    }

    pub fn refresh_token(&self) -> Option<&str> {
        match self {
            Self::OAuth { refresh_token, .. } => Some(refresh_token),
            Self::DevToken { .. } => None,
        }
    }

    pub fn needs_refresh(&self, now_ms: i64, leeway_ms: i64) -> bool {
        match self {
            Self::OAuth {
                access_expires_at, ..
            } => *access_expires_at <= now_ms.saturating_add(leeway_ms),
            Self::DevToken { .. } => false,
        }
    }
}

pub trait CredentialStore: Send + Sync {
    fn load(
        &self,
        server_url: &str,
        account_id: &str,
    ) -> Result<Option<StoredCredentials>, SyncError>;

    fn save(
        &self,
        server_url: &str,
        account_id: &str,
        credentials: &StoredCredentials,
    ) -> Result<(), SyncError>;

    fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError>;
}

pub fn normalize_server_url(server_url: &str) -> String {
    let trimmed = server_url.trim().trim_end_matches('/');
    if trimmed.is_empty() || trimmed.chars().any(char::is_control) {
        return trimmed.to_owned();
    }
    if let Ok(parsed) = Url::parse(trimmed) {
        // `Url` canonicalizes case-insensitive scheme and host per RFC 3986 while preserving
        // path case, query, fragment, and userinfo for downstream validation.
        return parsed.as_str().trim_end_matches('/').to_owned();
    }
    trimmed.to_owned()
}

/// Build the Keychain account identifier scoped by `(account_id, device_id)`.
///
/// Falls back to `account_id` alone when `device_id` is empty.
pub fn scoped_credential_account(account_id: &str, device_id: &str) -> String {
    let acct = account_id.trim();
    let dev = device_id.trim();
    if dev.is_empty() {
        acct.to_owned()
    } else {
        format!("{acct}|{dev}")
    }
}

/// Compute a deterministic SHA-256 fingerprint of a credential's active session token
/// (refresh token for OAuth, bearer token for dev tokens) without exposing secret material.
pub fn credential_token_hash(credentials: &StoredCredentials) -> [u8; 32] {
    let secret = credentials
        .refresh_token()
        .unwrap_or_else(|| credentials.bearer_token());
    let digest = Sha256::digest(secret.as_bytes());
    let mut out = [0u8; 32];
    out.copy_from_slice(&digest);
    out
}

/// Load credentials for a specific `(server_url, account_id, device_id)`, transparently migrating
/// legacy unscoped entries (`account_id`) to the device-scoped key (`"{account_id}|{device_id}"`).
///
/// Legacy migration is one-way and safe against cross-device contamination:
/// - If a legacy entry is already stamped for a *different* `device_id`, it is ignored (`Ok(None)`).
/// - Otherwise, the entry is stamped with `device_id`, written to the scoped key, and **only after
///   the scoped save succeeds**, the legacy entry is deleted.
pub fn load_collection_credentials(
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Result<Option<StoredCredentials>, SyncError> {
    let dev = device_id.trim();
    if dev.is_empty() {
        return store.load(server_url, account_id);
    }

    let scoped_account = scoped_credential_account(account_id, dev);
    if let Some(creds) = store.load(server_url, &scoped_account)? {
        return Ok(Some(creds));
    }

    let Some(legacy) = store.load(server_url, account_id)? else {
        return Ok(None);
    };

    if let Some(other_device) = legacy.device_id() {
        if other_device != dev {
            log::warn!(
                "ignoring legacy credential entry stamped for different device_id ({other_device} != {dev})"
            );
            return Ok(None);
        }
    }

    let migrated = legacy.with_device_id(dev);
    match store.save(server_url, &scoped_account, &migrated) {
        Ok(()) => {
            if let Err(err) = store.delete(server_url, account_id) {
                log::warn!("failed to delete legacy credential after scoped migration: {err}");
            }
        }
        Err(err) => {
            log::warn!("failed to save migrated scoped credential; preserving legacy entry: {err}");
        }
    }

    Ok(Some(migrated))
}

/// Save credentials under the device-scoped key `"{account_id}|{device_id}"`, stamping `device_id`
/// onto OAuth credentials.
pub fn save_collection_credentials(
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
    credentials: &StoredCredentials,
) -> Result<(), SyncError> {
    let scoped_account = scoped_credential_account(account_id, device_id);
    let stamped = credentials.clone().with_device_id(device_id);
    store.save(server_url, &scoped_account, &stamped)
}

/// Delete credentials for `(server_url, account_id, device_id)`, removing both the scoped entry
/// and any legacy unscoped entry belonging to this device (or unstamped).
pub fn delete_collection_credentials(
    store: &dyn CredentialStore,
    server_url: &str,
    account_id: &str,
    device_id: &str,
) -> Result<(), SyncError> {
    let dev = device_id.trim();
    let scoped_account = scoped_credential_account(account_id, dev);
    store.delete(server_url, &scoped_account)?;

    if !dev.is_empty() {
        if let Some(legacy) = store.load(server_url, account_id)? {
            if legacy.device_id().is_none() || legacy.device_id() == Some(dev) {
                store.delete(server_url, account_id)?;
            }
        }
    }
    Ok(())
}

fn keyring_account_key(server_url: &str, account_id: &str) -> String {
    format!(
        "{}|{}",
        normalize_server_url(server_url).to_lowercase(),
        account_id.trim()
    )
}

/// OS Keychain credential store backed by `keyring` (macOS Keychain, Linux Secret Service, Windows Credential Manager).
#[cfg(feature = "keyring")]
#[derive(Debug, Default, Clone, Copy)]
pub struct KeyringCredentialStore;

#[cfg(feature = "keyring")]
impl KeyringCredentialStore {
    fn entry(server_url: &str, account_id: &str) -> Result<keyring::Entry, SyncError> {
        let user = keyring_account_key(server_url, account_id);
        keyring::Entry::new(KEYRING_SERVICE, &user)
            .map_err(|err| SyncError::CredentialStore(err.to_string()))
    }
}

#[cfg(feature = "keyring")]
impl CredentialStore for KeyringCredentialStore {
    fn load(
        &self,
        server_url: &str,
        account_id: &str,
    ) -> Result<Option<StoredCredentials>, SyncError> {
        let entry = Self::entry(server_url, account_id)?;
        match entry.get_password() {
            Ok(raw) => {
                let parsed = serde_json::from_str::<StoredCredentials>(&raw)
                    .map_err(|err| SyncError::CredentialStore(err.to_string()))?;
                Ok(Some(parsed))
            }
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(err) => Err(SyncError::CredentialStore(err.to_string())),
        }
    }

    fn save(
        &self,
        server_url: &str,
        account_id: &str,
        credentials: &StoredCredentials,
    ) -> Result<(), SyncError> {
        let entry = Self::entry(server_url, account_id)?;
        let serialized = serde_json::to_string(credentials)
            .map_err(|err| SyncError::CredentialStore(err.to_string()))?;
        entry
            .set_password(&serialized)
            .map_err(|err| SyncError::CredentialStore(err.to_string()))
    }

    fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
        let entry = Self::entry(server_url, account_id)?;
        match entry.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(err) => Err(SyncError::CredentialStore(err.to_string())),
        }
    }
}

/// In-memory credential store for deterministic unit & integration tests.
#[derive(Debug, Default)]
pub struct MemoryCredentialStore {
    entries: Mutex<HashMap<String, StoredCredentials>>,
}

impl CredentialStore for MemoryCredentialStore {
    fn load(
        &self,
        server_url: &str,
        account_id: &str,
    ) -> Result<Option<StoredCredentials>, SyncError> {
        let guard = self
            .entries
            .lock()
            .map_err(|_| SyncError::CredentialStore("lock poisoned".into()))?;
        Ok(guard
            .get(&keyring_account_key(server_url, account_id))
            .cloned())
    }

    fn save(
        &self,
        server_url: &str,
        account_id: &str,
        credentials: &StoredCredentials,
    ) -> Result<(), SyncError> {
        let mut guard = self
            .entries
            .lock()
            .map_err(|_| SyncError::CredentialStore("lock poisoned".into()))?;
        guard.insert(
            keyring_account_key(server_url, account_id),
            credentials.clone(),
        );
        Ok(())
    }

    fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
        let mut guard = self
            .entries
            .lock()
            .map_err(|_| SyncError::CredentialStore("lock poisoned".into()))?;
        guard.remove(&keyring_account_key(server_url, account_id));
        Ok(())
    }
}
