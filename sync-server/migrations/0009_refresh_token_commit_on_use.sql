-- Strict single-lineage commit-on-next-use refresh token rotation (0009):
--   1. Track uncommitted predecessor state (`superseded_at`, `superseded_by`) separately from
--      permanent revocation (`revoked_at`) so dropped responses / overnight sleep can safely retry
--      on the same device until the successor commits by rotating forward.
--   2. Track bounded `retry_count` on superseded tokens to cap offline-victim replay attempts.
--   3. Add a partial index on active (unrevoked, unsuperseded) refresh tokens for O(1)
--      `verifyJwtAccountExists` session lookups.

ALTER TABLE refresh_tokens ADD COLUMN superseded_at INTEGER;
ALTER TABLE refresh_tokens ADD COLUMN superseded_by TEXT;
ALTER TABLE refresh_tokens ADD COLUMN retry_count INTEGER NOT NULL DEFAULT 0;

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_active_family
  ON refresh_tokens(family_id, user_id, expires_at)
  WHERE revoked_at IS NULL AND superseded_at IS NULL;
