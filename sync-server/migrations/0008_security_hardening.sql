-- Security hardening schema migration (0008):
--   1. Verified email tracking on users (fail-closed default = 0).
--      Trade-off: existing rows default to 0 rather than blindly backfilling to 1 so
--      previously spoofed/unverified emails cannot remain allowlisted. Paid and trialing
--      users are unaffected (entitlements come from user_entitlements). Existing
--      ALLOWED_EMAILS / early_access users re-verify automatically on next OAuth sign-in.
--   2. Partial unique index on user_entitlements(original_transaction_id) to prevent
--      concurrent multi-account linking races.
--   3. Partial index on refresh_tokens(revoked_at) for efficient scheduled cleanup.
--   4. Persistent revoked_apple_transactions table retained across account deletion.
--   5. Persistent non-PII trial_claims table retained across account deletion.
--   6. Single-use consumed_apple_tokens table for native Sign in with Apple replay protection.
--   7. Single-use oauth_states table for server-side OAuth transaction tracking.
--   8. D1-backed rate_limits table with atomic window counters and TTL index.

ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 0;

DROP INDEX IF EXISTS idx_user_entitlements_orig_tx;

CREATE UNIQUE INDEX IF NOT EXISTS idx_user_entitlements_orig_tx_unique
  ON user_entitlements(original_transaction_id)
  WHERE original_transaction_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_revoked_at
  ON refresh_tokens(revoked_at)
  WHERE revoked_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS revoked_apple_transactions (
  original_transaction_id TEXT PRIMARY KEY,
  revoked_at INTEGER NOT NULL,
  reason TEXT NOT NULL
);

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
