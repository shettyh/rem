use std::collections::HashSet;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::{Arc, Barrier, Mutex};
use std::thread;
use std::time::Duration;

use rem_core::{Collection, SyncMode};
use rem_sync::{
    build_authorize_url, connect_collection, create_polar_checkout_with_client,
    create_polar_portal_with_client, delete_cloud_account_with_client,
    delete_collection_credentials, fetch_account_with_client, generate_oauth_state,
    generate_pkce_pair, load_collection_credentials, save_collection_credentials,
    scoped_credential_account, sign_out_with_client, start_trial_with_client,
    sync_with_credentials, validate_server_url, verify_apple_transaction_with_client,
    verify_dev_token_with_client, verify_google_purchase_with_client, AccountProfile, AuthAccount,
    AuthClient, AuthProviders, AuthTokenResponse, CredentialStore, DownloadedAsset,
    EntitlementInfo, EntitlementState, LoopbackOAuthServer, MemoryCredentialStore, OAuthProvider,
    StoredCredentials, SyncError, SyncRequest, SyncResponse, SyncTransport,
};
use tempfile::TempDir;

struct MockAuthClient {
    valid_token: Mutex<String>,
    refresh_count: Mutex<usize>,
    logout_tokens: Mutex<Vec<String>>,
    deleted_tokens: Mutex<Vec<String>>,
    account_id: String,
}

impl MockAuthClient {
    fn new(account_id: &str, initial_token: &str) -> Self {
        Self {
            valid_token: Mutex::new(initial_token.to_owned()),
            refresh_count: Mutex::new(0),
            logout_tokens: Mutex::new(Vec::new()),
            deleted_tokens: Mutex::new(Vec::new()),
            account_id: account_id.to_owned(),
        }
    }
}

impl AuthClient for MockAuthClient {
    fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
        Ok(AuthProviders {
            google: true,
            apple: true,
            dev_token: true,
            subscription_required: false,
            upgrade_url: None,
        })
    }

    fn exchange_code(
        &self,
        _code: &str,
        _code_verifier: &str,
        _redirect_uri: &str,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        unimplemented!()
    }

    fn exchange_apple_native(
        &self,
        _identity_token: &str,
        _authorization_code: Option<&str>,
        _nonce: &str,
        _email: Option<&str>,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        unimplemented!()
    }

    fn refresh_token(
        &self,
        refresh_token: &str,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        let mut count = self.refresh_count.lock().unwrap();
        *count += 1;
        let next_access = format!("jwt-refreshed-{}", *count);
        let next_refresh = format!("{refresh_token}-rot-{}", *count);
        *self.valid_token.lock().unwrap() = next_access.clone();
        Ok(AuthTokenResponse {
            access_token: next_access,
            expires_in: 900,
            refresh_token: next_refresh,
            account: AuthAccount {
                id: self.account_id.clone(),
                email: Some("alice@example.com".into()),
                provider: "google".into(),
            },
        })
    }

    fn logout(&self, refresh_token: &str) -> Result<(), SyncError> {
        self.logout_tokens
            .lock()
            .unwrap()
            .push(refresh_token.to_owned());
        Ok(())
    }

    fn get_account(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
        if bearer_token == "valid-dev-token" {
            Ok(AccountProfile {
                id: "dev-user-42".into(),
                email: None,
                providers: vec!["dev_token".into()],
                auth_method: "dev_token".into(),
                sync_enabled: true,
                subscription_required: false,
                subscription_status: None,
                upgrade_url: None,
                entitlement: Some(EntitlementInfo {
                    state: EntitlementState::SelfHosted,
                    sync_enabled: true,
                    provider: Some("dev_token".into()),
                    plan: Some("self_hosted".into()),
                    expires_at: None,
                    cancel_at_period_end: false,
                    can_start_trial: false,
                    trial_days: 30,
                    price_display: "$5/year".into(),
                    can_subscribe_polar: false,
                    can_manage_billing: false,
                }),
            })
        } else if bearer_token == *self.valid_token.lock().unwrap() {
            Ok(AccountProfile {
                id: self.account_id.clone(),
                email: Some("alice@example.com".into()),
                providers: vec!["google".into()],
                auth_method: "jwt".into(),
                sync_enabled: false,
                subscription_required: true,
                subscription_status: Some("none".into()),
                upgrade_url: None,
                entitlement: Some(EntitlementInfo {
                    state: EntitlementState::None,
                    sync_enabled: false,
                    provider: None,
                    plan: None,
                    expires_at: None,
                    cancel_at_period_end: false,
                    can_start_trial: true,
                    trial_days: 30,
                    price_display: "$5/year".into(),
                    can_subscribe_polar: false,
                    can_manage_billing: false,
                }),
            })
        } else {
            Err(SyncError::Unauthorized)
        }
    }

    fn start_trial(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
        if bearer_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        Ok(AccountProfile {
            id: self.account_id.clone(),
            email: Some("alice@example.com".into()),
            providers: vec!["google".into()],
            auth_method: "jwt".into(),
            sync_enabled: true,
            subscription_required: true,
            subscription_status: Some("trialing".into()),
            upgrade_url: None,
            entitlement: Some(EntitlementInfo {
                state: EntitlementState::Trialing,
                sync_enabled: true,
                provider: Some("trial".into()),
                plan: Some("trial_30d".into()),
                expires_at: Some(9_999_999),
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 30,
                price_display: "$5/year".into(),
                can_subscribe_polar: false,
                can_manage_billing: false,
            }),
        })
    }

    fn create_polar_checkout(&self, bearer_token: &str) -> Result<String, SyncError> {
        if bearer_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        Ok("https://polar.sh/checkout/chk_test_123".into())
    }

    fn create_polar_portal(&self, bearer_token: &str) -> Result<String, SyncError> {
        if bearer_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        Ok("https://polar.sh/portal/ses_test_456".into())
    }

    fn verify_apple_transaction(
        &self,
        bearer_token: &str,
        signed_transaction_info: &str,
    ) -> Result<AccountProfile, SyncError> {
        if bearer_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        Ok(AccountProfile {
            id: self.account_id.clone(),
            email: Some("alice@example.com".into()),
            providers: vec!["apple".into()],
            auth_method: "jwt".into(),
            sync_enabled: true,
            subscription_required: true,
            subscription_status: Some("active".into()),
            upgrade_url: None,
            entitlement: Some(EntitlementInfo {
                state: EntitlementState::Active,
                sync_enabled: true,
                provider: Some("apple".into()),
                plan: Some(format!("jws_len:{}", signed_transaction_info.len())),
                expires_at: Some(9_999_999_999),
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 30,
                price_display: "$5/year".into(),
                can_subscribe_polar: false,
                can_manage_billing: false,
            }),
        })
    }

    fn verify_google_purchase(
        &self,
        access_token: &str,
        purchase_token: &str,
        product_id: &str,
    ) -> Result<AccountProfile, SyncError> {
        if access_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        if purchase_token == "revoked-token" {
            return Err(SyncError::Http {
                status: 403,
                message: "Purchase revoked [purchase_revoked]".into(),
            });
        }
        if purchase_token == "already-linked-token" {
            return Err(SyncError::Http {
                status: 409,
                message: "Already linked [google_purchase_already_linked]".into(),
            });
        }
        Ok(AccountProfile {
            id: self.account_id.clone(),
            email: Some("alice@example.com".into()),
            providers: vec!["google".into()],
            auth_method: "jwt".into(),
            sync_enabled: true,
            subscription_required: true,
            subscription_status: Some("active".into()),
            upgrade_url: None,
            entitlement: Some(EntitlementInfo {
                state: EntitlementState::Active,
                sync_enabled: true,
                provider: Some("google_play".into()),
                plan: Some(format!("{product_id}:{}", purchase_token.len())),
                expires_at: Some(9_999_999_999),
                cancel_at_period_end: false,
                can_start_trial: false,
                trial_days: 30,
                price_display: "$5/year".into(),
                can_subscribe_polar: false,
                can_manage_billing: false,
            }),
        })
    }

    fn delete_account(&self, bearer_token: &str) -> Result<(), SyncError> {
        if bearer_token != *self.valid_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        self.deleted_tokens
            .lock()
            .unwrap()
            .push(bearer_token.to_owned());
        Ok(())
    }
}

struct TokenCheckingTransport {
    expected_token: Arc<Mutex<String>>,
    token_used: String,
}

impl SyncTransport for TokenCheckingTransport {
    fn post_sync(&self, request: &SyncRequest) -> Result<SyncResponse, SyncError> {
        if self.token_used != *self.expected_token.lock().unwrap() {
            return Err(SyncError::Unauthorized);
        }
        Ok(SyncResponse {
            latest_seq: request.since_seq + request.ops.len() as u64,
            has_more: false,
            acked_op_ids: request.ops.iter().map(|op| op.op_id.clone()).collect(),
            ops: vec![],
            bootstrap_required: false,
            snapshot_seq: None,
        })
    }

    fn post_missing_assets(&self, _hashes: &[String]) -> Result<Vec<String>, SyncError> {
        Ok(vec![])
    }

    fn put_asset(&self, _hash: &str, _mime: &str, _bytes: &[u8]) -> Result<(), SyncError> {
        Ok(())
    }

    fn get_asset(&self, _hash: &str) -> Result<DownloadedAsset, SyncError> {
        Err(SyncError::Http {
            status: 404,
            message: "not found".into(),
        })
    }
}

fn open_temp_collection() -> (TempDir, Collection) {
    let dir = TempDir::new().unwrap();
    let collection = Collection::open(dir.path().join("rem.sqlite")).unwrap();
    (dir, collection)
}

#[test]
fn token_refresh_on_expiry_and_on_401_persists_rotated_credentials() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    collection.create_deck("Rust", 1_000).unwrap();

    let server_url = "https://sync.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_alice".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-initial".into(),
        access_expires_at: 2_000, // already near expiry at now = 1_990
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 1_500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    let auth = MockAuthClient::new("usr_alice", "jwt-initial");
    let expected = Arc::new(Mutex::new("jwt-refreshed-1".to_owned()));

    // Proactive refresh triggers because access_expires_at <= now + 60_000.
    let report = sync_with_credentials(
        &collection,
        &store,
        &auth,
        |_url, token| {
            Ok(Box::new(TokenCheckingTransport {
                expected_token: Arc::clone(&expected),
                token_used: token.to_owned(),
            }))
        },
        1_990,
    )
    .unwrap();
    assert_eq!(report.pushed_ops, 1);
    assert_eq!(*auth.refresh_count.lock().unwrap(), 1);

    let saved = load_collection_credentials(&store, server_url, "usr_alice", &device_id)
        .unwrap()
        .unwrap();
    assert_eq!(saved.bearer_token(), "jwt-refreshed-1");
    assert_eq!(saved.refresh_token(), Some("rt-1-rot-1"));

    // Simulate server rejecting non-expired token with 401 -> retries once after refresh.
    *expected.lock().unwrap() = "jwt-refreshed-2".into();
    let report2 = sync_with_credentials(
        &collection,
        &store,
        &auth,
        |_url, token| {
            Ok(Box::new(TokenCheckingTransport {
                expected_token: Arc::clone(&expected),
                token_used: token.to_owned(),
            }))
        },
        2_500,
    )
    .unwrap();
    assert_eq!(report2.pushed_ops, 0);
    assert_eq!(*auth.refresh_count.lock().unwrap(), 2);
    let saved2 = load_collection_credentials(&store, server_url, "usr_alice", &device_id)
        .unwrap()
        .unwrap();
    assert_eq!(saved2.bearer_token(), "jwt-refreshed-2");
    assert_eq!(saved2.refresh_token(), Some("rt-1-rot-1-rot-2"));
}

#[test]
fn sign_out_preserves_local_cards_and_enforces_account_switch_guard() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let deck = collection.create_deck("Biology", 1_000).unwrap();
    let server_url = "https://sync.example.com";

    let alice_creds = StoredCredentials::OAuth {
        account_id: "usr_alice".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-a".into(),
        access_expires_at: 999_999,
        refresh_token: "rt-alice".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &alice_creds, 1_100, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    // Sign out revokes refresh token, deletes Keychain entry, pauses sync, keeps deck & binding.
    let auth = MockAuthClient::new("usr_alice", "jwt-a");
    sign_out_with_client(&collection, &store, &auth).unwrap();
    assert_eq!(*auth.logout_tokens.lock().unwrap(), vec!["rt-alice"]);
    assert!(
        load_collection_credentials(&store, server_url, "usr_alice", &device_id)
            .unwrap()
            .is_none()
    );
    assert_eq!(collection.list_decks().unwrap().len(), 1);
    assert_eq!(collection.list_decks().unwrap()[0].id, deck.id);
    let state = collection.sync_state().unwrap();
    assert_eq!(state.mode, SyncMode::Local);
    assert_eq!(state.account_id.as_deref(), Some("usr_alice"));

    // Signing into a different account is rejected without reset_existing_binding.
    let bob_creds = StoredCredentials::OAuth {
        account_id: "usr_bob".into(),
        email: Some("bob@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-b".into(),
        access_expires_at: 999_999,
        refresh_token: "rt-bob".into(),
        device_id: None,
    };
    let conflict = connect_collection(&collection, &store, server_url, &bob_creds, 1_200, false);
    assert!(matches!(
        conflict,
        Err(SyncError::AccountMismatch {
            bound_account_id,
            incoming_account_id,
            ..
        }) if bound_account_id == "usr_alice" && incoming_account_id == "usr_bob"
    ));

    // Re-logging into Alice succeeds without resetting.
    connect_collection(&collection, &store, server_url, &alice_creds, 1_300, false).unwrap();
    assert_eq!(collection.sync_state().unwrap().mode, SyncMode::Cloud);

    // Explicit reset allows switching to Bob while keeping local decks.
    let switched =
        connect_collection(&collection, &store, server_url, &bob_creds, 1_400, true).unwrap();
    assert_eq!(switched.account_id, "usr_bob");
    assert_eq!(collection.list_decks().unwrap().len(), 1);
    assert!(
        load_collection_credentials(&store, server_url, "usr_alice", &device_id)
            .unwrap()
            .is_none()
    );
    assert!(
        load_collection_credentials(&store, server_url, "usr_bob", &device_id)
            .unwrap()
            .is_some()
    );
}

#[test]
fn delete_cloud_account_refreshes_if_needed_and_resets_local_binding() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    collection.create_deck("History", 1_000).unwrap();
    let server_url = "https://sync.example.com";

    let creds = StoredCredentials::OAuth {
        account_id: "usr_del".into(),
        email: Some("del@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-expired".into(),
        access_expires_at: 500, // expired
        refresh_token: "rt-del".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 1_000, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    let auth = MockAuthClient::new("usr_del", "jwt-old");
    delete_cloud_account_with_client(&collection, &store, &auth, 2_000).unwrap();

    assert_eq!(
        *auth.deleted_tokens.lock().unwrap(),
        vec!["jwt-refreshed-1"]
    );
    assert!(
        load_collection_credentials(&store, server_url, "usr_del", &device_id)
            .unwrap()
            .is_none()
    );
    let state = collection.sync_state().unwrap();
    assert_eq!(state.mode, SyncMode::Local);
    assert!(state.account_id.is_none());
    assert!(state.server_url.is_none());
    // Local decks are never deleted when deleting the cloud account.
    assert_eq!(collection.list_decks().unwrap().len(), 1);
}

#[test]
fn dev_token_verification_and_server_url_validation() {
    assert!(validate_server_url("https://sync.example.com").is_ok());
    assert!(validate_server_url("http://127.0.0.1:8787").is_ok());
    assert!(validate_server_url("http://localhost:8787").is_ok());
    assert!(validate_server_url("http://insecure.example.com").is_err());
    assert!(validate_server_url("").is_err());

    let auth = MockAuthClient::new("unused", "unused");
    let creds = verify_dev_token_with_client(&auth, "valid-dev-token").unwrap();
    assert_eq!(creds.account_id(), "dev-user-42");
    assert_eq!(creds.provider(), "dev_token");
    assert!(verify_dev_token_with_client(&auth, "bad-token").is_err());
}

#[test]
fn loopback_oauth_server_receives_code_and_rejects_state_mismatch() {
    let pkce = generate_pkce_pair();
    assert!(pkce.verifier.len() >= 43);
    assert!(pkce.challenge.len() >= 43);

    let server = LoopbackOAuthServer::bind().unwrap();
    let redirect = server.redirect_uri().to_owned();
    let state = generate_oauth_state();
    let auth_url = build_authorize_url(
        "https://sync.example.com",
        OAuthProvider::Google,
        &redirect,
        &pkce.challenge,
        &state,
    )
    .unwrap();
    assert!(auth_url.starts_with("https://sync.example.com/v1/auth/google/start?"));

    let addr = redirect
        .trim_start_matches("http://")
        .trim_end_matches("/auth/callback")
        .to_owned();
    let state_clone = state.clone();
    let sender = thread::spawn(move || {
        let mut stream = TcpStream::connect(&addr).unwrap();
        let req = format!(
            "GET /auth/callback?code=rem_code_abc&state={state_clone} HTTP/1.1\r\nHost: {addr}\r\n\r\n"
        );
        stream.write_all(req.as_bytes()).unwrap();
        let mut resp = String::new();
        let _ = stream.read_to_string(&mut resp);
        assert!(resp.contains("200 OK"));
    });

    let code = server
        .wait_for_code(&state, Duration::from_secs(5))
        .unwrap();
    assert_eq!(code, "rem_code_abc");
    sender.join().unwrap();
}

#[test]
fn entitlement_calls_refresh_jwt_on_401_for_account_trial_and_billing() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let server_url = "https://sync.example.com";

    let creds = StoredCredentials::OAuth {
        account_id: "usr_ent".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-stale".into(),
        access_expires_at: 500_000, // not expired locally, but server rejects with 401
        refresh_token: "rt-ent".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 1_000, false).unwrap();

    // 1. fetch_account refreshes on 401
    let auth = MockAuthClient::new("usr_ent", "jwt-different-on-server");
    let account = fetch_account_with_client(&collection, &store, &auth, 2_000).unwrap();
    assert_eq!(
        account.entitlement.as_ref().map(|e| e.state),
        Some(EntitlementState::None)
    );
    assert_eq!(*auth.refresh_count.lock().unwrap(), 1);

    // 2. start_trial refreshes on 401
    *auth.valid_token.lock().unwrap() = "jwt-rotated-elsewhere".into();
    let trial = start_trial_with_client(&collection, &store, &auth, 3_000).unwrap();
    assert_eq!(
        trial.entitlement.as_ref().map(|e| e.state),
        Some(EntitlementState::Trialing)
    );
    assert_eq!(*auth.refresh_count.lock().unwrap(), 2);

    // 3. create_polar_checkout refreshes on 401
    *auth.valid_token.lock().unwrap() = "jwt-rotated-checkout".into();
    let checkout_url =
        create_polar_checkout_with_client(&collection, &store, &auth, 5_000).unwrap();
    assert_eq!(checkout_url, "https://polar.sh/checkout/chk_test_123");
    assert_eq!(*auth.refresh_count.lock().unwrap(), 3);

    // 4. create_polar_portal refreshes on 401
    *auth.valid_token.lock().unwrap() = "jwt-rotated-portal".into();
    let portal_url = create_polar_portal_with_client(&collection, &store, &auth, 6_000).unwrap();
    assert_eq!(portal_url, "https://polar.sh/portal/ses_test_456");
    assert_eq!(*auth.refresh_count.lock().unwrap(), 4);

    // 5. verify_apple_transaction refreshes on 401
    *auth.valid_token.lock().unwrap() = "jwt-rotated-apple".into();
    let verified =
        verify_apple_transaction_with_client(&collection, &store, &auth, "hdr.pay.sig", 7_000)
            .unwrap();
    assert_eq!(
        verified.entitlement.as_ref().map(|e| e.state),
        Some(EntitlementState::Active)
    );
    assert_eq!(
        verified
            .entitlement
            .as_ref()
            .and_then(|e| e.provider.as_deref()),
        Some("apple")
    );
    assert_eq!(
        verified
            .entitlement
            .as_ref()
            .and_then(|e| e.plan.as_deref()),
        Some("jws_len:11")
    );
    assert_eq!(*auth.refresh_count.lock().unwrap(), 5);

    // 6. verify_google_purchase succeeds directly when token is valid
    let google_ok = verify_google_purchase_with_client(
        &collection,
        &store,
        &auth,
        "gp-token-ok",
        "rem_premium_yearly",
        7_500,
    )
    .unwrap();
    assert_eq!(
        google_ok.entitlement.as_ref().map(|e| e.state),
        Some(EntitlementState::Active)
    );
    assert_eq!(
        google_ok
            .entitlement
            .as_ref()
            .and_then(|e| e.provider.as_deref()),
        Some("google_play")
    );
    assert_eq!(
        google_ok
            .entitlement
            .as_ref()
            .and_then(|e| e.plan.as_deref()),
        Some("rem_premium_yearly:11")
    );
    assert_eq!(*auth.refresh_count.lock().unwrap(), 5);

    // 7. verify_google_purchase refreshes on 401 and retries
    *auth.valid_token.lock().unwrap() = "jwt-rotated-google".into();
    let google_refreshed = verify_google_purchase_with_client(
        &collection,
        &store,
        &auth,
        "gp-token-retry",
        "rem_premium_yearly",
        8_000,
    )
    .unwrap();
    assert_eq!(
        google_refreshed
            .entitlement
            .as_ref()
            .and_then(|e| e.provider.as_deref()),
        Some("google_play")
    );
    assert_eq!(
        google_refreshed
            .entitlement
            .as_ref()
            .and_then(|e| e.plan.as_deref()),
        Some("rem_premium_yearly:14")
    );
    assert_eq!(*auth.refresh_count.lock().unwrap(), 6);

    // 8. verify_google_purchase propagates 403/409 errors without refreshing
    let err_403 = verify_google_purchase_with_client(
        &collection,
        &store,
        &auth,
        "revoked-token",
        "rem_premium_yearly",
        8_500,
    );
    assert!(matches!(
        err_403,
        Err(SyncError::Http { status: 403, ref message }) if message.contains("purchase_revoked")
    ));
    let err_409 = verify_google_purchase_with_client(
        &collection,
        &store,
        &auth,
        "already-linked-token",
        "rem_premium_yearly",
        8_600,
    );
    assert!(matches!(
        err_409,
        Err(SyncError::Http { status: 409, ref message })
            if message.contains("google_purchase_already_linked")
    ));
    assert_eq!(*auth.refresh_count.lock().unwrap(), 6);
}

/// Simulates `sync-server`'s strict single-use rotating refresh tokens:
/// presenting any already-used refresh token revokes the entire family.
struct StrictRotatingAuthClient {
    state: Mutex<StrictRotatingState>,
    account_id: String,
}

struct StrictRotatingState {
    valid_access: String,
    active_refresh: String,
    revoked_refreshes: HashSet<String>,
    family_revoked: bool,
    refresh_count: usize,
}

impl StrictRotatingAuthClient {
    fn new(account_id: &str, access: &str, refresh: &str) -> Self {
        Self {
            state: Mutex::new(StrictRotatingState {
                valid_access: access.to_owned(),
                active_refresh: refresh.to_owned(),
                revoked_refreshes: HashSet::new(),
                family_revoked: false,
                refresh_count: 0,
            }),
            account_id: account_id.to_owned(),
        }
    }

    fn refresh_count(&self) -> usize {
        self.state.lock().unwrap().refresh_count
    }

    fn is_valid_access(&self, token: &str) -> bool {
        let state = self.state.lock().unwrap();
        !state.family_revoked && state.valid_access == token
    }
}

impl AuthClient for StrictRotatingAuthClient {
    fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
        unimplemented!()
    }

    fn exchange_code(
        &self,
        _code: &str,
        _code_verifier: &str,
        _redirect_uri: &str,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        unimplemented!()
    }

    fn exchange_apple_native(
        &self,
        _identity_token: &str,
        _authorization_code: Option<&str>,
        _nonce: &str,
        _email: Option<&str>,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        unimplemented!()
    }

    fn refresh_token(
        &self,
        refresh_token: &str,
        _device_id: &str,
    ) -> Result<AuthTokenResponse, SyncError> {
        // Hold a tiny delay to widen the race window if callers aren't serialized.
        thread::sleep(Duration::from_millis(25));
        let mut state = self.state.lock().unwrap();
        if state.family_revoked {
            return Err(SyncError::Unauthorized);
        }
        if state.revoked_refreshes.contains(refresh_token) {
            state.family_revoked = true;
            return Err(SyncError::Unauthorized);
        }
        if refresh_token != state.active_refresh {
            return Err(SyncError::Unauthorized);
        }
        state.revoked_refreshes.insert(refresh_token.to_owned());
        state.refresh_count += 1;
        let next_access = format!("jwt-strict-{}", state.refresh_count);
        let next_refresh = format!("rt-strict-{}", state.refresh_count);
        state.valid_access = next_access.clone();
        state.active_refresh = next_refresh.clone();
        Ok(AuthTokenResponse {
            access_token: next_access,
            expires_in: 900,
            refresh_token: next_refresh,
            account: AuthAccount {
                id: self.account_id.clone(),
                email: Some("alice@example.com".into()),
                provider: "google".into(),
            },
        })
    }

    fn logout(&self, _refresh_token: &str) -> Result<(), SyncError> {
        Ok(())
    }

    fn get_account(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
        if !self.is_valid_access(bearer_token) {
            return Err(SyncError::Unauthorized);
        }
        Ok(AccountProfile {
            id: self.account_id.clone(),
            email: Some("alice@example.com".into()),
            providers: vec!["google".into()],
            auth_method: "jwt".into(),
            sync_enabled: true,
            subscription_required: true,
            subscription_status: Some("active".into()),
            upgrade_url: None,
            entitlement: None,
        })
    }

    fn start_trial(&self, _bearer_token: &str) -> Result<AccountProfile, SyncError> {
        unimplemented!()
    }

    fn create_polar_checkout(&self, bearer_token: &str) -> Result<String, SyncError> {
        if !self.is_valid_access(bearer_token) {
            return Err(SyncError::Unauthorized);
        }
        Ok("https://polar.sh/checkout/chk_concurrent".into())
    }

    fn create_polar_portal(&self, bearer_token: &str) -> Result<String, SyncError> {
        if !self.is_valid_access(bearer_token) {
            return Err(SyncError::Unauthorized);
        }
        Ok("https://polar.sh/portal/ses_concurrent".into())
    }

    fn verify_apple_transaction(
        &self,
        _bearer_token: &str,
        _signed_transaction_info: &str,
    ) -> Result<AccountProfile, SyncError> {
        unimplemented!()
    }

    fn verify_google_purchase(
        &self,
        _access_token: &str,
        _purchase_token: &str,
        _product_id: &str,
    ) -> Result<AccountProfile, SyncError> {
        unimplemented!()
    }

    fn delete_account(&self, _bearer_token: &str) -> Result<(), SyncError> {
        unimplemented!()
    }
}

#[test]
fn concurrent_calls_serialize_refresh_without_triggering_token_reuse() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("rem.sqlite");
    let collection = Collection::open(&db_path).unwrap();
    let store = Arc::new(MemoryCredentialStore::default());
    let server_url = "https://sync-concurrent.example.com";

    // Access token is already expired -> all concurrent callers want to refresh.
    let creds = StoredCredentials::OAuth {
        account_id: "usr_race".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-initial".into(),
        device_id: None,
    };
    connect_collection(&collection, store.as_ref(), server_url, &creds, 500, false).unwrap();

    let auth = Arc::new(StrictRotatingAuthClient::new(
        "usr_race",
        "jwt-server-newer",
        "rt-initial",
    ));
    let barrier = Arc::new(Barrier::new(3));

    let t1 = {
        let db_path = db_path.clone();
        let store = Arc::clone(&store);
        let auth = Arc::clone(&auth);
        let barrier = Arc::clone(&barrier);
        thread::spawn(move || {
            let col = Collection::open(db_path).unwrap();
            barrier.wait();
            fetch_account_with_client(&col, store.as_ref(), auth.as_ref(), 2_000)
                .map(|profile| profile.id)
        })
    };

    let t2 = {
        let db_path = db_path.clone();
        let store = Arc::clone(&store);
        let auth = Arc::clone(&auth);
        let barrier = Arc::clone(&barrier);
        thread::spawn(move || {
            let col = Collection::open(db_path).unwrap();
            barrier.wait();
            create_polar_checkout_with_client(&col, store.as_ref(), auth.as_ref(), 2_000)
        })
    };

    let t3 = {
        let db_path = db_path.clone();
        let store = Arc::clone(&store);
        let auth = Arc::clone(&auth);
        let barrier = Arc::clone(&barrier);
        thread::spawn(move || {
            let col = Collection::open(db_path).unwrap();
            barrier.wait();
            create_polar_portal_with_client(&col, store.as_ref(), auth.as_ref(), 2_000)
        })
    };

    assert_eq!(t1.join().unwrap().unwrap(), "usr_race");
    assert_eq!(
        t2.join().unwrap().unwrap(),
        "https://polar.sh/checkout/chk_concurrent"
    );
    assert_eq!(
        t3.join().unwrap().unwrap(),
        "https://polar.sh/portal/ses_concurrent"
    );
    assert_eq!(auth.refresh_count(), 1);

    // Also test concurrent 401-triggered refresh when local expiry hasn't passed yet.
    auth.state.lock().unwrap().valid_access = "jwt-server-invalidated".into();
    let barrier2 = Arc::new(Barrier::new(2));
    let r1 = {
        let db_path = db_path.clone();
        let store = Arc::clone(&store);
        let auth = Arc::clone(&auth);
        let barrier = Arc::clone(&barrier2);
        thread::spawn(move || {
            let col = Collection::open(db_path).unwrap();
            barrier.wait();
            fetch_account_with_client(&col, store.as_ref(), auth.as_ref(), 3_000)
                .map(|profile| profile.id)
        })
    };
    let r2 = {
        let db_path = db_path.clone();
        let store = Arc::clone(&store);
        let auth = Arc::clone(&auth);
        let barrier = Arc::clone(&barrier2);
        thread::spawn(move || {
            let col = Collection::open(db_path).unwrap();
            barrier.wait();
            create_polar_checkout_with_client(&col, store.as_ref(), auth.as_ref(), 3_000)
        })
    };

    assert_eq!(r1.join().unwrap().unwrap(), "usr_race");
    assert_eq!(
        r2.join().unwrap().unwrap(),
        "https://polar.sh/checkout/chk_concurrent"
    );
    assert_eq!(auth.refresh_count(), 2);
}

#[test]
fn refresh_retries_transient_credential_store_save_failure() {
    struct FlakySaveStore {
        inner: MemoryCredentialStore,
        remaining_save_failures: Mutex<usize>,
    }

    impl CredentialStore for FlakySaveStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            self.inner.load(server_url, account_id)
        }

        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            let mut rem = self.remaining_save_failures.lock().unwrap();
            if *rem > 0 {
                *rem -= 1;
                return Err(SyncError::CredentialStore(
                    "keychain temporarily locked".into(),
                ));
            }
            self.inner.save(server_url, account_id, credentials)
        }

        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("rem.sqlite");
    let collection = Collection::open(&db_path).unwrap();
    let store = FlakySaveStore {
        inner: MemoryCredentialStore::default(),
        remaining_save_failures: Mutex::new(0),
    };
    let server_url = "https://sync-flaky-save.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_flaky".into(),
        email: Some("alice@example.com".into()),
        provider: "apple".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-initial".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    // Inject one transient save failure during token rotation -> retry should persist rotated tokens.
    *store.remaining_save_failures.lock().unwrap() = 1;
    let auth = StrictRotatingAuthClient::new("usr_flaky", "jwt-server-newer", "rt-initial");
    let profile = fetch_account_with_client(&collection, &store, &auth, 2_000).unwrap();
    assert_eq!(profile.id, "usr_flaky");
    assert_eq!(auth.refresh_count(), 1);
    let saved = load_collection_credentials(&store, server_url, "usr_flaky", &device_id)
        .unwrap()
        .unwrap();
    assert_eq!(saved.refresh_token(), Some("rt-strict-1"));
}

#[test]
fn refresh_does_not_resurrect_credentials_deleted_during_in_flight_refresh() {
    struct SignOutDuringRefreshAuth<'a> {
        store: &'a MemoryCredentialStore,
        server_url: &'a str,
        account_id: &'a str,
        device_id: &'a str,
    }

    impl AuthClient for SignOutDuringRefreshAuth<'_> {
        fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
            unimplemented!()
        }
        fn exchange_code(
            &self,
            _: &str,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn exchange_apple_native(
            &self,
            _: &str,
            _: Option<&str>,
            _: &str,
            _: Option<&str>,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn refresh_token(
            &self,
            _refresh_token: &str,
            _device_id: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            // Simulate user signing out while /v1/auth/refresh HTTP call was in flight.
            delete_collection_credentials(
                self.store,
                self.server_url,
                self.account_id,
                self.device_id,
            )
            .unwrap();
            Ok(AuthTokenResponse {
                access_token: "jwt-stale-after-signout".into(),
                expires_in: 900,
                refresh_token: "rt-stale-after-signout".into(),
                account: AuthAccount {
                    id: self.account_id.into(),
                    email: Some("alice@example.com".into()),
                    provider: "apple".into(),
                },
            })
        }
        fn logout(&self, _: &str) -> Result<(), SyncError> {
            Ok(())
        }
        fn get_account(&self, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn start_trial(&self, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn create_polar_checkout(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn create_polar_portal(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn verify_apple_transaction(&self, _: &str, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn verify_google_purchase(
            &self,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn delete_account(&self, _: &str) -> Result<(), SyncError> {
            unimplemented!()
        }
    }

    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("rem.sqlite");
    let collection = Collection::open(&db_path).unwrap();
    let store = MemoryCredentialStore::default();
    let server_url = "https://sync-signout-race.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_signout_race".into(),
        email: Some("alice@example.com".into()),
        provider: "apple".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-initial".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    let auth = SignOutDuringRefreshAuth {
        store: &store,
        server_url,
        account_id: "usr_signout_race",
        device_id: &device_id,
    };
    let err = fetch_account_with_client(&collection, &store, &auth, 2_000).unwrap_err();
    assert!(matches!(err, SyncError::NotAuthenticated(_)));
    assert!(
        load_collection_credentials(&store, server_url, "usr_signout_race", &device_id)
            .unwrap()
            .is_none(),
        "in-flight refresh must not resurrect deleted credentials after sign-out"
    );
}

#[test]
fn refresh_rejects_mismatched_account_id_without_overwriting_credentials() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let server_url = "https://sync-mismatch-refresh.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_expected".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-initial".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    let wrong_acct_auth = MockAuthClient::new("usr_different", "jwt-initial");
    let err = fetch_account_with_client(&collection, &store, &wrong_acct_auth, 2_000).unwrap_err();
    assert!(matches!(err, SyncError::InvalidResponse(_)));
    assert_eq!(
        load_collection_credentials(&store, server_url, "usr_expected", &device_id)
            .unwrap()
            .as_ref(),
        Some(&creds.with_device_id(&device_id))
    );
}

#[test]
fn delete_cloud_account_retries_once_on_401_with_refreshed_token() {
    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let server_url = "https://sync-delete-retry.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_del".into(),
        email: Some("alice@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-stale".into(),
        access_expires_at: 9_999_999,
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 1_000, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    let auth = MockAuthClient::new("usr_del", "jwt-server-rotated");
    delete_cloud_account_with_client(&collection, &store, &auth, 1_600).unwrap();

    assert_eq!(*auth.refresh_count.lock().unwrap(), 1);
    assert_eq!(
        *auth.deleted_tokens.lock().unwrap(),
        vec!["jwt-refreshed-1"]
    );
    assert!(
        load_collection_credentials(&store, server_url, "usr_del", &device_id)
            .unwrap()
            .is_none()
    );
    assert!(collection.sync_state().unwrap().account_id.is_none());
}

#[test]
fn refresh_propagates_permanent_credential_store_save_failure() {
    struct PermanentFailSaveStore {
        inner: MemoryCredentialStore,
        fail_saves: Mutex<bool>,
        save_attempts: Mutex<usize>,
    }

    impl CredentialStore for PermanentFailSaveStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            self.inner.load(server_url, account_id)
        }

        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            if *self.fail_saves.lock().unwrap() {
                *self.save_attempts.lock().unwrap() += 1;
                return Err(SyncError::CredentialStore("keychain read-only".into()));
            }
            self.inner.save(server_url, account_id, credentials)
        }

        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let (_dir, collection) = open_temp_collection();
    let store = PermanentFailSaveStore {
        inner: MemoryCredentialStore::default(),
        fail_saves: Mutex::new(false),
        save_attempts: Mutex::new(0),
    };
    let server_url = "https://sync-perm-save-fail.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_perm".into(),
        email: Some("alice@example.com".into()),
        provider: "apple".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    *store.fail_saves.lock().unwrap() = true;
    let auth = MockAuthClient::new("usr_perm", "jwt-old");
    let err = fetch_account_with_client(&collection, &store, &auth, 2_000).unwrap_err();
    assert!(matches!(err, SyncError::CredentialStore(msg) if msg == "keychain read-only"));
    assert_eq!(*store.save_attempts.lock().unwrap(), 5);
    assert_eq!(
        load_collection_credentials(&store, server_url, "usr_perm", &device_id)
            .unwrap()
            .as_ref(),
        Some(&creds.with_device_id(&device_id))
    );
}

#[test]
fn scoped_keychain_migration_writes_scoped_before_deleting_legacy_and_rejects_device_mismatch() {
    struct ToggleSaveFailStore {
        inner: MemoryCredentialStore,
        fail_saves: Mutex<bool>,
    }

    impl CredentialStore for ToggleSaveFailStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            self.inner.load(server_url, account_id)
        }

        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            if *self.fail_saves.lock().unwrap() {
                return Err(SyncError::CredentialStore("keychain locked".into()));
            }
            self.inner.save(server_url, account_id, credentials)
        }

        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let server_url = "https://sync-migration.example.com";
    let account_id = "usr_mig";
    let dev_a = "dev_aaaa";
    let dev_b = "dev_bbbb";

    let store = ToggleSaveFailStore {
        inner: MemoryCredentialStore::default(),
        fail_saves: Mutex::new(false),
    };

    // 1. Legacy unstamped entry: if scoped save fails, legacy MUST NOT be deleted.
    let legacy = StoredCredentials::OAuth {
        account_id: account_id.into(),
        email: Some("mig@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-legacy".into(),
        access_expires_at: 900_000,
        refresh_token: "rt-legacy".into(),
        device_id: None,
    };
    store.inner.save(server_url, account_id, &legacy).unwrap();

    *store.fail_saves.lock().unwrap() = true;
    let loaded_during_lock = load_collection_credentials(&store, server_url, account_id, dev_a)
        .unwrap()
        .unwrap();
    assert_eq!(loaded_during_lock.device_id(), Some(dev_a));
    // Legacy must still exist because scoped save failed.
    assert!(store.inner.load(server_url, account_id).unwrap().is_some());
    assert!(store
        .inner
        .load(server_url, &scoped_credential_account(account_id, dev_a))
        .unwrap()
        .is_none());

    // 2. Once save succeeds, scoped key is written AND legacy key is deleted.
    *store.fail_saves.lock().unwrap() = false;
    let migrated = load_collection_credentials(&store, server_url, account_id, dev_a)
        .unwrap()
        .unwrap();
    assert_eq!(migrated.device_id(), Some(dev_a));
    assert_eq!(migrated.refresh_token(), Some("rt-legacy"));
    assert!(
        store.inner.load(server_url, account_id).unwrap().is_none(),
        "legacy entry must be deleted only after scoped save succeeds"
    );
    let scoped = store
        .inner
        .load(server_url, &scoped_credential_account(account_id, dev_a))
        .unwrap()
        .unwrap();
    assert_eq!(scoped.device_id(), Some(dev_a));

    // 3. Legacy entry stamped for ANOTHER device must be ignored (returns Ok(None)) and NOT deleted.
    let other_device_legacy = StoredCredentials::OAuth {
        account_id: account_id.into(),
        email: Some("mig@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-other".into(),
        access_expires_at: 900_000,
        refresh_token: "rt-other".into(),
        device_id: Some("dev_other".into()),
    };
    store
        .inner
        .save(server_url, account_id, &other_device_legacy)
        .unwrap();
    assert!(
        load_collection_credentials(&store, server_url, account_id, dev_b)
            .unwrap()
            .is_none(),
        "device_b must ignore legacy credential stamped for another device"
    );
    assert!(
        store.inner.load(server_url, account_id).unwrap().is_some(),
        "device_b must not delete legacy credential belonging to another device"
    );

    // 4. Deleting device_b's credentials must NOT delete other_device's legacy entry,
    //    whereas deleting dev_other's credentials cleans up both scoped and legacy.
    let dev_b_creds = StoredCredentials::OAuth {
        account_id: account_id.into(),
        email: Some("mig@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-b".into(),
        access_expires_at: 900_000,
        refresh_token: "rt-b".into(),
        device_id: None,
    };
    save_collection_credentials(&store, server_url, account_id, dev_b, &dev_b_creds).unwrap();
    delete_collection_credentials(&store, server_url, account_id, dev_b).unwrap();
    assert!(store
        .inner
        .load(server_url, &scoped_credential_account(account_id, dev_b))
        .unwrap()
        .is_none());
    assert!(
        store.inner.load(server_url, account_id).unwrap().is_some(),
        "legacy entry belonging to dev_other must survive dev_b sign-out"
    );
    // dev_a's scoped entry is completely isolated from dev_b's deletion.
    assert!(
        load_collection_credentials(&store, server_url, account_id, dev_a)
            .unwrap()
            .is_some()
    );

    // Cleaning up dev_other removes the legacy entry stamped for dev_other.
    delete_collection_credentials(&store, server_url, account_id, "dev_other").unwrap();
    assert!(store.inner.load(server_url, account_id).unwrap().is_none());

    // 5. sign_out, delete_cloud_account, and connect_collection(reset=true) also remove unstamped legacy entries.
    let (_dir, collection) = open_temp_collection();
    let shared_store = MemoryCredentialStore::default();
    let creds = StoredCredentials::OAuth {
        account_id: "usr_cleanup".into(),
        email: Some("c@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-c".into(),
        access_expires_at: 999_999,
        refresh_token: "rt-c".into(),
        device_id: None,
    };
    connect_collection(&collection, &shared_store, server_url, &creds, 1_000, false).unwrap();
    // Simulate a leftover unstamped legacy entry alongside the scoped key.
    shared_store
        .save(server_url, "usr_cleanup", &creds)
        .unwrap();
    let auth = MockAuthClient::new("usr_cleanup", "jwt-c");
    sign_out_with_client(&collection, &shared_store, &auth).unwrap();
    assert!(shared_store
        .load(server_url, "usr_cleanup")
        .unwrap()
        .is_none());

    // Account switch with reset_existing_binding=true cleans up previous account's scoped + legacy.
    connect_collection(&collection, &shared_store, server_url, &creds, 1_100, false).unwrap();
    shared_store
        .save(server_url, "usr_cleanup", &creds)
        .unwrap();
    let creds2 = StoredCredentials::OAuth {
        account_id: "usr_cleanup_2".into(),
        email: Some("c2@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-c2".into(),
        access_expires_at: 999_999,
        refresh_token: "rt-c2".into(),
        device_id: None,
    };
    connect_collection(&collection, &shared_store, server_url, &creds2, 1_200, true).unwrap();
    let dev_id = collection.sync_state().unwrap().device_id;
    assert!(shared_store
        .load(server_url, "usr_cleanup")
        .unwrap()
        .is_none());
    assert!(shared_store
        .load(
            server_url,
            &scoped_credential_account("usr_cleanup", &dev_id)
        )
        .unwrap()
        .is_none());

    // delete_cloud_account cleans up scoped + legacy.
    shared_store
        .save(server_url, "usr_cleanup_2", &creds2)
        .unwrap();
    let auth2 = MockAuthClient::new("usr_cleanup_2", "jwt-c2");
    delete_cloud_account_with_client(&collection, &shared_store, &auth2, 1_300).unwrap();
    assert!(shared_store
        .load(server_url, "usr_cleanup_2")
        .unwrap()
        .is_none());
    assert!(shared_store
        .load(
            server_url,
            &scoped_credential_account("usr_cleanup_2", &dev_id)
        )
        .unwrap()
        .is_none());
}

#[test]
fn dirty_writeback_slot_flushes_rotated_token_on_next_call_instead_of_resending_stale_rt() {
    struct ControllableFailStore {
        inner: MemoryCredentialStore,
        fail_saves: Mutex<bool>,
    }

    impl CredentialStore for ControllableFailStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            self.inner.load(server_url, account_id)
        }

        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            if *self.fail_saves.lock().unwrap() {
                return Err(SyncError::CredentialStore("keychain locked".into()));
            }
            self.inner.save(server_url, account_id, credentials)
        }

        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let (_dir, collection) = open_temp_collection();
    let store = ControllableFailStore {
        inner: MemoryCredentialStore::default(),
        fail_saves: Mutex::new(false),
    };
    let server_url = "https://sync-writeback.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_wb".into(),
        email: Some("wb@example.com".into()),
        provider: "apple".into(),
        access_token: "jwt-initial".into(),
        access_expires_at: 1_000, // expired at now=2_000
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    // Strict single-use server: presenting `rt-1` a second time would revoke the entire family!
    let auth = StrictRotatingAuthClient::new("usr_wb", "jwt-server-newer", "rt-1");

    // 1. Keychain fails permanently during save after server rotates rt-1 -> rt-strict-1.
    *store.fail_saves.lock().unwrap() = true;
    let err = fetch_account_with_client(&collection, &store, &auth, 2_000).unwrap_err();
    assert!(matches!(err, SyncError::CredentialStore(_)));
    assert_eq!(auth.refresh_count(), 1);
    // Keychain still holds rt-1.
    assert_eq!(
        load_collection_credentials(&store, server_url, "usr_wb", &device_id)
            .unwrap()
            .unwrap()
            .refresh_token(),
        Some("rt-1")
    );

    // 2. Keychain unlocks: next call MUST flush rt-strict-1 to Keychain and use jwt-strict-1
    //    WITHOUT resending rt-1 to /v1/auth/refresh!
    *store.fail_saves.lock().unwrap() = false;
    let profile = fetch_account_with_client(&collection, &store, &auth, 2_500).unwrap();
    assert_eq!(profile.id, "usr_wb");
    assert_eq!(
        auth.refresh_count(),
        1,
        "must reuse flushed rotated token instead of resending stale rt-1"
    );
    let persisted = load_collection_credentials(&store, server_url, "usr_wb", &device_id)
        .unwrap()
        .unwrap();
    assert_eq!(persisted.refresh_token(), Some("rt-strict-1"));
    assert_eq!(persisted.bearer_token(), "jwt-strict-1");

    // 3. Even if the rotated access token later expires while in the dirty write-back slot,
    //    the next call flushes rt-strict-2 and rotates from rt-strict-2 (not rt-strict-1).
    *store.fail_saves.lock().unwrap() = true;
    let err2 = fetch_account_with_client(&collection, &store, &auth, 2_000_000).unwrap_err();
    assert!(matches!(err2, SyncError::CredentialStore(_)));
    assert_eq!(auth.refresh_count(), 2);

    *store.fail_saves.lock().unwrap() = false;
    // Advance past jwt-strict-2's expiry (2_000_000 + 900_000) -> flushes rt-strict-2, then rotates to rt-strict-3.
    let profile2 = fetch_account_with_client(&collection, &store, &auth, 4_000_000).unwrap();
    assert_eq!(profile2.id, "usr_wb");
    assert_eq!(auth.refresh_count(), 3);
    let persisted2 = load_collection_credentials(&store, server_url, "usr_wb", &device_id)
        .unwrap()
        .unwrap();
    assert_eq!(persisted2.refresh_token(), Some("rt-strict-3"));
}

#[test]
fn dirty_writeback_slot_discards_on_external_keychain_update_and_clears_on_sign_out() {
    struct ControllableFailStore {
        inner: MemoryCredentialStore,
        fail_saves: Mutex<bool>,
    }

    impl CredentialStore for ControllableFailStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            self.inner.load(server_url, account_id)
        }

        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            if *self.fail_saves.lock().unwrap() {
                return Err(SyncError::CredentialStore("keychain locked".into()));
            }
            self.inner.save(server_url, account_id, credentials)
        }

        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let (_dir, collection) = open_temp_collection();
    let store = ControllableFailStore {
        inner: MemoryCredentialStore::default(),
        fail_saves: Mutex::new(false),
    };
    let server_url = "https://sync-wb-external.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_wb_ext".into(),
        email: Some("ext@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    // Trigger save failure -> populates pending write-back slot { prev: rt-1, updated: rt-1-rot-1 }.
    *store.fail_saves.lock().unwrap() = true;
    let auth = MockAuthClient::new("usr_wb_ext", "jwt-cli-fresh");
    assert!(matches!(
        fetch_account_with_client(&collection, &store, &auth, 2_000),
        Err(SyncError::CredentialStore(_))
    ));

    // Simulate external process (e.g. `rem sync login` in CLI) writing a brand-new token into Keychain.
    *store.fail_saves.lock().unwrap() = false;
    let cli_creds = StoredCredentials::OAuth {
        account_id: "usr_wb_ext".into(),
        email: Some("ext@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-cli-fresh".into(),
        access_expires_at: 999_999,
        refresh_token: "rt-cli-fresh".into(),
        device_id: Some(device_id.clone()),
    };
    save_collection_credentials(&store, server_url, "usr_wb_ext", &device_id, &cli_creds).unwrap();
    *auth.valid_token.lock().unwrap() = "jwt-cli-fresh".into();

    // Next call must discard the stale pending slot and trust Keychain's `rt-cli-fresh`.
    let profile = fetch_account_with_client(&collection, &store, &auth, 2_500).unwrap();
    assert_eq!(profile.id, "usr_wb_ext");
    assert_eq!(
        load_collection_credentials(&store, server_url, "usr_wb_ext", &device_id)
            .unwrap()
            .unwrap()
            .refresh_token(),
        Some("rt-cli-fresh")
    );

    // Also verify sign_out clears a pending write-back slot and revokes the pending rotated token.
    let expired_creds = StoredCredentials::OAuth {
        account_id: "usr_wb_ext".into(),
        email: Some("ext@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-exp".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-before-signout".into(),
        device_id: Some(device_id.clone()),
    };
    connect_collection(
        &collection,
        &store,
        server_url,
        &expired_creds,
        1_500,
        false,
    )
    .unwrap();
    *store.fail_saves.lock().unwrap() = true;
    assert!(matches!(
        fetch_account_with_client(&collection, &store, &auth, 2_000),
        Err(SyncError::CredentialStore(_))
    ));
    *store.fail_saves.lock().unwrap() = false;
    sign_out_with_client(&collection, &store, &auth).unwrap();
    assert!(
        auth.logout_tokens
            .lock()
            .unwrap()
            .iter()
            .any(|tok| tok.starts_with("rt-before-signout-rot-")),
        "sign_out should revoke the rotated pending refresh token"
    );
    assert!(
        load_collection_credentials(&store, server_url, "usr_wb_ext", &device_id)
            .unwrap()
            .is_none()
    );
}

#[test]
fn refresh_retries_once_on_transport_error_and_bounds_retries() {
    struct FlakyTransportAuthClient {
        remaining_transport_failures: Mutex<usize>,
        refresh_attempts: Mutex<usize>,
        account_id: String,
    }

    impl AuthClient for FlakyTransportAuthClient {
        fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
            unimplemented!()
        }
        fn exchange_code(
            &self,
            _: &str,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn exchange_apple_native(
            &self,
            _: &str,
            _: Option<&str>,
            _: &str,
            _: Option<&str>,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn refresh_token(
            &self,
            refresh_token: &str,
            _device_id: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            *self.refresh_attempts.lock().unwrap() += 1;
            let mut rem = self.remaining_transport_failures.lock().unwrap();
            if *rem > 0 {
                *rem -= 1;
                return Err(SyncError::Transport("connection reset by peer".into()));
            }
            Ok(AuthTokenResponse {
                access_token: "jwt-after-transport-retry".into(),
                expires_in: 900,
                refresh_token: format!("{refresh_token}-recovered"),
                account: AuthAccount {
                    id: self.account_id.clone(),
                    email: Some("retry@example.com".into()),
                    provider: "google".into(),
                },
            })
        }
        fn logout(&self, _: &str) -> Result<(), SyncError> {
            Ok(())
        }
        fn get_account(&self, bearer_token: &str) -> Result<AccountProfile, SyncError> {
            if bearer_token != "jwt-after-transport-retry" {
                return Err(SyncError::Unauthorized);
            }
            Ok(AccountProfile {
                id: self.account_id.clone(),
                email: Some("retry@example.com".into()),
                providers: vec!["google".into()],
                auth_method: "jwt".into(),
                sync_enabled: true,
                subscription_required: false,
                subscription_status: None,
                upgrade_url: None,
                entitlement: None,
            })
        }
        fn start_trial(&self, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn create_polar_checkout(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn create_polar_portal(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn verify_apple_transaction(&self, _: &str, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn verify_google_purchase(
            &self,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn delete_account(&self, _: &str) -> Result<(), SyncError> {
            unimplemented!()
        }
    }

    let (_dir, collection) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let server_url = "https://sync-transport-retry.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_tr".into(),
        email: Some("retry@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-expired".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-tr-1".into(),
        device_id: None,
    };
    connect_collection(&collection, &store, server_url, &creds, 500, false).unwrap();
    let device_id = collection.sync_state().unwrap().device_id;

    // 1 transient transport failure -> retries once and succeeds.
    let auth_recover = FlakyTransportAuthClient {
        remaining_transport_failures: Mutex::new(1),
        refresh_attempts: Mutex::new(0),
        account_id: "usr_tr".into(),
    };
    let profile = fetch_account_with_client(&collection, &store, &auth_recover, 2_000).unwrap();
    assert_eq!(profile.id, "usr_tr");
    assert_eq!(*auth_recover.refresh_attempts.lock().unwrap(), 2);
    assert_eq!(
        load_collection_credentials(&store, server_url, "usr_tr", &device_id)
            .unwrap()
            .unwrap()
            .refresh_token(),
        Some("rt-tr-1-recovered")
    );

    // 2 consecutive transport failures -> stops after 1 retry (2 total attempts) with Transport error.
    let auth_offline = FlakyTransportAuthClient {
        remaining_transport_failures: Mutex::new(5),
        refresh_attempts: Mutex::new(0),
        account_id: "usr_tr".into(),
    };
    let err = fetch_account_with_client(&collection, &store, &auth_offline, 2_000_000).unwrap_err();
    assert!(matches!(err, SyncError::Transport(_)));
    assert_eq!(*auth_offline.refresh_attempts.lock().unwrap(), 2);
}

#[test]
fn delete_cloud_account_and_sign_out_always_update_local_mode_on_keychain_delete_error() {
    use std::sync::atomic::{AtomicBool, Ordering};

    struct DeleteFailStore {
        inner: MemoryCredentialStore,
        fail_delete: AtomicBool,
    }
    impl CredentialStore for DeleteFailStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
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
            if self.fail_delete.load(Ordering::SeqCst) {
                return Err(SyncError::CredentialStore("keychain delete failed".into()));
            }
            self.inner.delete(server_url, account_id)
        }
    }

    let server_url = "https://sync-atomic.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_atomic".into(),
        email: Some("atomic@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-atomic".into(),
        access_expires_at: 9_999_999,
        refresh_token: "rt-atomic".into(),
        device_id: None,
    };

    // 1. delete_cloud_account resets local DB even when Keychain delete fails after server DELETE.
    let (_dir1, col1) = open_temp_collection();
    let store1 = DeleteFailStore {
        inner: MemoryCredentialStore::default(),
        fail_delete: AtomicBool::new(false),
    };
    connect_collection(&col1, &store1, server_url, &creds, 1_000, false).unwrap();
    store1.fail_delete.store(true, Ordering::SeqCst);
    let auth1 = MockAuthClient::new("usr_atomic", "jwt-atomic");
    let del_err = delete_cloud_account_with_client(&col1, &store1, &auth1, 2_000).unwrap_err();
    assert!(matches!(del_err, SyncError::CredentialStore(_)));
    assert_eq!(
        auth1.deleted_tokens.lock().unwrap().as_slice(),
        &["jwt-atomic"]
    );
    let st1 = col1.sync_state().unwrap();
    assert_eq!(st1.mode, SyncMode::Local);
    assert!(st1.account_id.is_none());
    assert!(st1.server_url.is_none());

    // 2. sign_out pauses local cloud sync even when Keychain delete fails after server logout.
    let (_dir2, col2) = open_temp_collection();
    let store2 = DeleteFailStore {
        inner: MemoryCredentialStore::default(),
        fail_delete: AtomicBool::new(false),
    };
    connect_collection(&col2, &store2, server_url, &creds, 1_000, false).unwrap();
    store2.fail_delete.store(true, Ordering::SeqCst);
    let auth2 = MockAuthClient::new("usr_atomic", "jwt-atomic");
    let out_err = sign_out_with_client(&col2, &store2, &auth2).unwrap_err();
    assert!(matches!(out_err, SyncError::CredentialStore(_)));
    assert_eq!(
        auth2.logout_tokens.lock().unwrap().as_slice(),
        &["rt-atomic"]
    );
    assert_eq!(col2.sync_state().unwrap().mode, SyncMode::Local);
}

#[test]
fn sign_out_revokes_pending_refresh_token_on_load_error_and_connect_preserves_pending_on_save_fail()
{
    use std::sync::atomic::{AtomicBool, Ordering};

    struct FlakyStore {
        inner: MemoryCredentialStore,
        fail_load_once: AtomicBool,
        fail_save: AtomicBool,
    }
    impl CredentialStore for FlakyStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            if self.fail_load_once.swap(false, Ordering::SeqCst) {
                return Err(SyncError::CredentialStore("transient load error".into()));
            }
            self.inner.load(server_url, account_id)
        }
        fn save(
            &self,
            server_url: &str,
            account_id: &str,
            credentials: &StoredCredentials,
        ) -> Result<(), SyncError> {
            if self.fail_save.load(Ordering::SeqCst) {
                return Err(SyncError::CredentialStore("transient save error".into()));
            }
            self.inner.save(server_url, account_id, credentials)
        }
        fn delete(&self, server_url: &str, account_id: &str) -> Result<(), SyncError> {
            self.inner.delete(server_url, account_id)
        }
    }

    let server_url = "https://sync-pending-edge.example.com";
    let expired = StoredCredentials::OAuth {
        account_id: "usr_pe".into(),
        email: Some("pe@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-exp".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-orig".into(),
        device_id: None,
    };

    // Part A: failed `connect_collection` save must NOT wipe `pending_refresh_writes`.
    let (_dir_a, col_a) = open_temp_collection();
    let store_a = FlakyStore {
        inner: MemoryCredentialStore::default(),
        fail_load_once: AtomicBool::new(false),
        fail_save: AtomicBool::new(false),
    };
    connect_collection(&col_a, &store_a, server_url, &expired, 500, false).unwrap();
    let auth_a = MockAuthClient::new("usr_pe", "jwt-exp");
    store_a.fail_save.store(true, Ordering::SeqCst);
    assert!(matches!(
        fetch_account_with_client(&col_a, &store_a, &auth_a, 2_000),
        Err(SyncError::CredentialStore(_))
    ));
    assert_eq!(*auth_a.refresh_count.lock().unwrap(), 1);
    // Failed reconnect must preserve the pending write-back slot.
    assert!(connect_collection(&col_a, &store_a, server_url, &expired, 2_100, false).is_err());
    store_a.fail_save.store(false, Ordering::SeqCst);
    let profile = fetch_account_with_client(&col_a, &store_a, &auth_a, 2_200).unwrap();
    assert_eq!(profile.id, "usr_pe");
    assert_eq!(
        *auth_a.refresh_count.lock().unwrap(),
        1,
        "pending rotated credential must flush without redundant refresh"
    );

    // Part B: `sign_out` with Keychain load error still revokes in-memory pending RT.
    let (_dir_b, col_b) = open_temp_collection();
    let store_b = FlakyStore {
        inner: MemoryCredentialStore::default(),
        fail_load_once: AtomicBool::new(false),
        fail_save: AtomicBool::new(false),
    };
    connect_collection(&col_b, &store_b, server_url, &expired, 500, false).unwrap();
    let auth_b = MockAuthClient::new("usr_pe", "jwt-exp");
    store_b.fail_save.store(true, Ordering::SeqCst);
    assert!(matches!(
        fetch_account_with_client(&col_b, &store_b, &auth_b, 2_000),
        Err(SyncError::CredentialStore(_))
    ));
    store_b.fail_save.store(false, Ordering::SeqCst);
    store_b.fail_load_once.store(true, Ordering::SeqCst);
    sign_out_with_client(&col_b, &store_b, &auth_b).unwrap();
    assert!(
        auth_b
            .logout_tokens
            .lock()
            .unwrap()
            .iter()
            .any(|t| t == "rt-orig-rot-1"),
        "sign_out must revoke in-memory pending rotated refresh token even when load fails"
    );
}

#[test]
fn delete_collection_credentials_propagates_legacy_load_error() {
    use std::sync::atomic::{AtomicBool, Ordering};

    struct LoadFailStore {
        inner: MemoryCredentialStore,
        fail_load: AtomicBool,
    }
    impl CredentialStore for LoadFailStore {
        fn load(
            &self,
            server_url: &str,
            account_id: &str,
        ) -> Result<Option<StoredCredentials>, SyncError> {
            if self.fail_load.load(Ordering::SeqCst) {
                return Err(SyncError::CredentialStore("keychain locked".into()));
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

    let store = LoadFailStore {
        inner: MemoryCredentialStore::default(),
        fail_load: AtomicBool::new(false),
    };
    let url = "https://sync.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_leg_err".into(),
        email: None,
        provider: "google".into(),
        access_token: "jwt".into(),
        access_expires_at: 9_999_999,
        refresh_token: "rt".into(),
        device_id: None,
    };
    store.inner.save(url, "usr_leg_err", &creds).unwrap();
    store.fail_load.store(true, Ordering::SeqCst);
    let err = delete_collection_credentials(&store, url, "usr_leg_err", "dev00001").unwrap_err();
    assert!(matches!(err, SyncError::CredentialStore(_)));
}

#[test]
fn connect_collection_handles_url_casing_and_restores_credentials_on_same_binding_error() {
    let (_dir, col) = open_temp_collection();
    let store = MemoryCredentialStore::default();
    let creds = StoredCredentials::OAuth {
        account_id: "usr_case".into(),
        email: Some("case@example.com".into()),
        provider: "google".into(),
        access_token: "jwt-1".into(),
        access_expires_at: 9_999_999,
        refresh_token: "rt-1".into(),
        device_id: None,
    };

    // Case-insensitive host matching avoids false AccountMismatch.
    connect_collection(
        &col,
        &store,
        "https://Sync.Example.COM/",
        &creds,
        1_000,
        false,
    )
    .unwrap();
    let reconnected = connect_collection(
        &col,
        &store,
        "https://sync.example.com",
        &creds,
        1_100,
        false,
    )
    .unwrap();
    assert_eq!(reconnected.server_url, "https://sync.example.com");

    // Legacy trailing-slash binding in sync_meta also reconnects cleanly without wiping creds.
    let (_dir2, col2) = open_temp_collection();
    let store2 = MemoryCredentialStore::default();
    col2.enable_cloud_sync("https://Sync.Example.com/", "usr_case", 1_000)
        .unwrap();
    let dev2 = col2.sync_state().unwrap().device_id;
    save_collection_credentials(
        &store2,
        "https://sync.example.com",
        "usr_case",
        &dev2,
        &creds,
    )
    .unwrap();
    connect_collection(
        &col2,
        &store2,
        "https://sync.example.com",
        &creds,
        1_200,
        false,
    )
    .unwrap();
    assert!(
        load_collection_credentials(&store2, "https://sync.example.com", "usr_case", &dev2)
            .unwrap()
            .is_some()
    );
}

#[test]
fn refresh_and_persist_does_not_return_expired_midflight_external_replacement() {
    use rem_sync::prepare_poke_auth_for_retry_with_client;

    struct MidFlightReplacingAuth {
        store: Arc<MemoryCredentialStore>,
        server_url: String,
        account_id: String,
        device_id: String,
        injected: Mutex<bool>,
    }

    impl AuthClient for MidFlightReplacingAuth {
        fn fetch_providers(&self) -> Result<AuthProviders, SyncError> {
            unimplemented!()
        }
        fn exchange_code(
            &self,
            _: &str,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn exchange_apple_native(
            &self,
            _: &str,
            _: Option<&str>,
            _: &str,
            _: Option<&str>,
            _: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            unimplemented!()
        }
        fn refresh_token(
            &self,
            refresh_token: &str,
            _device_id: &str,
        ) -> Result<AuthTokenResponse, SyncError> {
            let mut injected = self.injected.lock().unwrap();
            if !*injected {
                *injected = true;
                // Simulate external writer placing an ALREADY-EXPIRED credential in Keychain.
                let ext = StoredCredentials::OAuth {
                    account_id: self.account_id.clone(),
                    email: None,
                    provider: "google".into(),
                    access_token: "jwt-expired-external".into(),
                    access_expires_at: 100,
                    refresh_token: "rt-external".into(),
                    device_id: Some(self.device_id.clone()),
                };
                save_collection_credentials(
                    self.store.as_ref(),
                    &self.server_url,
                    &self.account_id,
                    &self.device_id,
                    &ext,
                )
                .unwrap();
            }
            Ok(AuthTokenResponse {
                access_token: format!("jwt-fresh-from-{refresh_token}"),
                expires_in: 3600,
                refresh_token: format!("rt-fresh-from-{refresh_token}"),
                account: AuthAccount {
                    id: self.account_id.clone(),
                    email: None,
                    provider: "google".into(),
                },
            })
        }
        fn logout(&self, _: &str) -> Result<(), SyncError> {
            Ok(())
        }
        fn get_account(&self, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn start_trial(&self, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn create_polar_checkout(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn create_polar_portal(&self, _: &str) -> Result<String, SyncError> {
            unimplemented!()
        }
        fn verify_apple_transaction(&self, _: &str, _: &str) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn verify_google_purchase(
            &self,
            _: &str,
            _: &str,
            _: &str,
        ) -> Result<AccountProfile, SyncError> {
            unimplemented!()
        }
        fn delete_account(&self, _: &str) -> Result<(), SyncError> {
            unimplemented!()
        }
    }

    let (_dir, col) = open_temp_collection();
    let store = Arc::new(MemoryCredentialStore::default());
    let server_url = "https://sync-midflight.example.com";
    let creds = StoredCredentials::OAuth {
        account_id: "usr_mf".into(),
        email: None,
        provider: "google".into(),
        access_token: "jwt-old".into(),
        access_expires_at: 1_000,
        refresh_token: "rt-init".into(),
        device_id: None,
    };
    connect_collection(&col, store.as_ref(), server_url, &creds, 500, false).unwrap();
    let device_id = col.sync_state().unwrap().device_id;
    let auth = MidFlightReplacingAuth {
        store: Arc::clone(&store),
        server_url: server_url.to_owned(),
        account_id: "usr_mf".to_owned(),
        device_id: device_id.clone(),
        injected: Mutex::new(false),
    };

    let poke =
        prepare_poke_auth_for_retry_with_client(&col, store.as_ref(), &auth, 5_000, false, None)
            .unwrap();
    assert_ne!(poke.access_token, "jwt-expired-external");
    assert!(poke.refreshed);

    // Defense-in-depth: u64::MAX expires_in saturates instead of wrapping negative.
    let huge = StoredCredentials::from_oauth_response(
        AuthTokenResponse {
            access_token: "jwt-huge".into(),
            expires_in: u64::MAX,
            refresh_token: "rt-huge".into(),
            account: AuthAccount {
                id: "usr_mf".into(),
                email: None,
                provider: "google".into(),
            },
        },
        5_000,
    );
    assert!(!huge.needs_refresh(5_000, 60_000));
}
