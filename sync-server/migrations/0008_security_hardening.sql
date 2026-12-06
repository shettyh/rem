-- Security hardening schema migration (0008):
--   1. Verified email tracking on users (fail-closed default = 0).
--      Trade-off: existing rows default to 0 rather than blindly backfilling to 1 so
--      previously spoofed/unverified emails cannot remain allowlisted. Paid and trialing
--      users are unaffected (entitlements come from user_entitlements). Existing
--      ALLOWED_EMAILS / early_access users re-verify automatically on next OAuth sign-in.
--   2. Safe deduplication of pre-existing duplicate original_transaction_id rows followed by
--      a tightened partial unique index on user_entitlements(original_transaction_id).
--   3. Partial index on refresh_tokens(revoked_at) for efficient scheduled cleanup.
--   4. Persistent revoked_apple_transactions and revoked_apple_transaction_ids tables retained
--      across account deletion.
--   5. Persistent non-PII trial_claims table retained across account deletion.
--   6. Single-use consumed_apple_tokens table for native Sign in with Apple replay protection.
--   7. Single-use oauth_states table for server-side OAuth transaction tracking.
--   8. D1-backed rate_limits table with atomic window counters and TTL index.
--   9. Durable pending_account_deletions retry queue for partial deletion recovery.
--  10. Secondary lookup and cleanup indexes on user_entitlements and billing_events.

ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 0;

DROP INDEX IF EXISTS idx_user_entitlements_orig_tx;

UPDATE user_entitlements
SET original_transaction_id = NULL
WHERE original_transaction_id IS NOT NULL
  AND original_transaction_id != ''
  AND user_id NOT IN (
    SELECT user_id FROM (
      SELECT
        user_id,
        ROW_NUMBER() OVER (
          PARTITION BY original_transaction_id
          ORDER BY
            CASE
              WHEN provider = 'apple' AND status = 'active' THEN 0
              WHEN status = 'active' THEN 1
              WHEN provider = 'apple' AND status = 'past_due' THEN 2
              WHEN status = 'past_due' THEN 3
              WHEN provider = 'apple' THEN 4
              ELSE 5
            END ASC,
            updated_at DESC,
            user_id ASC
        ) AS rn
      FROM user_entitlements
      WHERE original_transaction_id IS NOT NULL
        AND original_transaction_id != ''
    )
    WHERE rn = 1
  );

CREATE UNIQUE INDEX IF NOT EXISTS idx_user_entitlements_orig_tx_unique
  ON user_entitlements(original_transaction_id)
  WHERE original_transaction_id IS NOT NULL AND original_transaction_id != '';

CREATE INDEX IF NOT EXISTS idx_user_entitlements_provider_customer
  ON user_entitlements(provider, provider_customer_id)
  WHERE provider IS NOT NULL AND provider_customer_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_user_entitlements_provider_sub
  ON user_entitlements(provider, provider_subscription_id)
  WHERE provider IS NOT NULL AND provider_subscription_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_billing_events_processed_at
  ON billing_events(processed_at);

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_revoked_at
  ON refresh_tokens(revoked_at)
  WHERE revoked_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS revoked_apple_transactions (
  original_transaction_id TEXT PRIMARY KEY,
  revoked_at INTEGER NOT NULL,
  reason TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS revoked_apple_transaction_ids (
  transaction_id TEXT PRIMARY KEY,
  original_transaction_id TEXT NOT NULL,
  revoked_at INTEGER NOT NULL,
  reason TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_revoked_apple_tx_ids_orig_tx
  ON revoked_apple_transaction_ids(original_transaction_id);

CREATE TABLE IF NOT EXISTS pending_account_deletions (
  user_id TEXT PRIMARY KEY,
  apple_refresh_tokens_json TEXT,
  polar_subscription_id TEXT,
  do_deleted INTEGER NOT NULL DEFAULT 0,
  r2_deleted INTEGER NOT NULL DEFAULT 0,
  apple_revoked INTEGER NOT NULL DEFAULT 0,
  polar_revoked INTEGER NOT NULL DEFAULT 0,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  next_retry_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_pending_account_deletions_next_retry
  ON pending_account_deletions(next_retry_at);

CREATE TABLE IF NOT EXISTS trial_claims (
  identity_hmac TEXT PRIMARY KEY,
  claimed_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS consumed_apple_tokens (
  token_hash TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_consumed_apple_tokens_expires_at
  ON consumed_apple_tokens(expires_at);

CREATE TABLE IF NOT EXISTS oauth_states (
  state_id TEXT PRIMARY KEY,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_oauth_states_expires_at
  ON oauth_states(expires_at);

DROP TABLE IF EXISTS rate_limits;

CREATE TABLE IF NOT EXISTS rate_limits (
  bucket_key TEXT NOT NULL,
  window_start INTEGER NOT NULL,
  count INTEGER NOT NULL DEFAULT 1,
  expires_at INTEGER NOT NULL,
  PRIMARY KEY (bucket_key, window_start)
);

CREATE INDEX IF NOT EXISTS idx_rate_limits_expires_at
  ON rate_limits(expires_at);
