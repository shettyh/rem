import { processPendingAccountDeletions } from './oauth'
import type { Env } from './types'

/** Keep revoked refresh tokens for 30 days so token-family reuse detection catches recent replays. */
export const REVOKED_REFRESH_TOKEN_RETENTION_MS = 30 * 86_400_000
/** Keep Polar webhook deduplication keys for 24 hours (well beyond the 5-minute signature window). */
export const POLAR_BILLING_EVENT_RETENTION_MS = 24 * 60 * 60 * 1000
/** Keep Apple ASN v2 deduplication keys for 9 days (beyond the 8-day signedDate window). */
export const APPLE_BILLING_EVENT_RETENTION_MS = 9 * 86_400_000
/** Keep Google Play RTDN deduplication keys for 9 days (beyond Pub/Sub's 7-day retry retention). */
export const GOOGLE_PLAY_BILLING_EVENT_RETENTION_MS = 9 * 86_400_000

const DELETE_BATCH_SIZE = 5000
const MAX_BATCHES_PER_TABLE = 100

export interface CleanupReport {
  oauthCodes: number
  refreshTokens: number
  consumedAppleTokens: number
  oauthStates: number
  rateLimits: number
  billingEvents: number
  pendingAccountDeletions: number
}

function isNoSuchTableError(err: unknown): boolean {
  const message = err instanceof Error ? err.message : String(err ?? '')
  return message.includes('no such table')
}

async function deleteInBatches(
  db: D1Database,
  label: string,
  sql: string,
  params: unknown[],
): Promise<number> {
  let total = 0
  try {
    for (let batch = 0; batch < MAX_BATCHES_PER_TABLE; batch++) {
      const res = await db
        .prepare(sql)
        .bind(...params, DELETE_BATCH_SIZE)
        .run()
      const changes = res.meta.changes ?? 0
      total += changes
      if (changes < DELETE_BATCH_SIZE) break
    }
  } catch (err) {
    if (!isNoSuchTableError(err)) {
      console.error(`[maintenance] cleanup failed for ${label}:`, err)
    }
  }
  return total
}

/**
 * Purge expired PKCE codes, expired or long-revoked refresh tokens,
 * consumed Apple native identity tokens, expired OAuth state entries,
 * expired D1 rate-limit buckets, old billing_events deduplication rows,
 * and retry any pending partial account deletions.
 * Invoked daily by the Cloudflare Cron Trigger (`scheduled`).
 */
export async function cleanupExpiredRecords(
  env: Env,
  now = Date.now(),
): Promise<CleanupReport> {
  if (!env.DB) {
    return {
      oauthCodes: 0,
      refreshTokens: 0,
      consumedAppleTokens: 0,
      oauthStates: 0,
      rateLimits: 0,
      billingEvents: 0,
      pendingAccountDeletions: 0,
    }
  }

  const oauthCodes = await deleteInBatches(
    env.DB,
    'oauth_codes',
    `DELETE FROM oauth_codes
     WHERE rowid IN (SELECT rowid FROM oauth_codes WHERE expires_at <= ?1 LIMIT ?2)`,
    [now],
  )

  const revokedCutoff = now - REVOKED_REFRESH_TOKEN_RETENTION_MS
  const refreshTokens = await deleteInBatches(
    env.DB,
    'refresh_tokens',
    `DELETE FROM refresh_tokens
     WHERE rowid IN (
       SELECT rowid FROM refresh_tokens
       WHERE expires_at <= ?1
          OR (revoked_at IS NOT NULL AND revoked_at <= ?2)
       LIMIT ?3
     )`,
    [now, revokedCutoff],
  )

  const consumedAppleTokens = await deleteInBatches(
    env.DB,
    'consumed_apple_tokens',
    `DELETE FROM consumed_apple_tokens
     WHERE rowid IN (SELECT rowid FROM consumed_apple_tokens WHERE expires_at <= ?1 LIMIT ?2)`,
    [now],
  )

  const oauthStates = await deleteInBatches(
    env.DB,
    'oauth_states',
    `DELETE FROM oauth_states
     WHERE rowid IN (SELECT rowid FROM oauth_states WHERE expires_at <= ?1 LIMIT ?2)`,
    [now],
  )

  // rate_limits.expires_at is stored in Unix seconds by http.ts:checkRateLimit.
  const nowSec = Math.floor(now / 1000)
  const rateLimits = await deleteInBatches(
    env.DB,
    'rate_limits',
    `DELETE FROM rate_limits
     WHERE rowid IN (SELECT rowid FROM rate_limits WHERE expires_at <= ?1 LIMIT ?2)`,
    [nowSec],
  )

  const polarCutoff = now - POLAR_BILLING_EVENT_RETENTION_MS
  const appleCutoff = now - APPLE_BILLING_EVENT_RETENTION_MS
  const googleCutoff = now - GOOGLE_PLAY_BILLING_EVENT_RETENTION_MS
  const billingEvents = await deleteInBatches(
    env.DB,
    'billing_events',
    `DELETE FROM billing_events
     WHERE rowid IN (
       SELECT rowid FROM billing_events
       WHERE (provider = 'polar' AND processed_at <= ?1)
          OR (provider = 'apple' AND processed_at <= ?2)
          OR (provider = 'google_play' AND processed_at <= ?3)
       LIMIT ?4
     )`,
    [polarCutoff, appleCutoff, googleCutoff],
  )

  let pendingAccountDeletions = 0
  try {
    pendingAccountDeletions = await processPendingAccountDeletions(env, now)
  } catch (err) {
    if (!isNoSuchTableError(err)) {
      console.error('[maintenance] processPendingAccountDeletions failed:', err)
    }
  }

  return {
    oauthCodes,
    refreshTokens,
    consumedAppleTokens,
    oauthStates,
    rateLimits,
    billingEvents,
    pendingAccountDeletions,
  }
}
