-- Google Play Billing Library & Real-Time Developer Notifications (0010):
--   1. Partial UNIQUE index preventing the same Google Play purchase token from being linked
--      to multiple rem accounts simultaneously.
--   2. Persistent revoked_google_purchases table retained across account deletion to prevent
--      replay of voided, refunded, revoked, or superseded (linkedPurchaseToken) tokens.
--   3. Durable Google Play subscription cancellation tracking in pending_account_deletions.

CREATE UNIQUE INDEX IF NOT EXISTS idx_user_entitlements_google_token
  ON user_entitlements(provider_subscription_id)
  WHERE provider = 'google_play'
    AND provider_subscription_id IS NOT NULL
    AND provider_subscription_id != '';

CREATE TABLE IF NOT EXISTS revoked_google_purchases (
  purchase_token TEXT PRIMARY KEY,
  revoked_order_id TEXT,
  revoked_at INTEGER NOT NULL,
  reason TEXT NOT NULL
);

ALTER TABLE pending_account_deletions ADD COLUMN google_purchase_token TEXT;
ALTER TABLE pending_account_deletions ADD COLUMN google_revoked INTEGER NOT NULL DEFAULT 1;
