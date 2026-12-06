import type { Env } from './types'

/** Keep revoked refresh tokens for 30 days so token-family reuse detection catches recent replays. */
export const REVOKED_REFRESH_TOKEN_RETENTION_MS = 30 * 86_400_000

export interface CleanupReport {
  oauthCodes: number
  refreshTokens: number
  consumedAppleTokens: number
  oauthStates: number
  rateLimits: number
}

/**
 * Purge expired PKCE codes, expired or long-revoked refresh tokens,
 * consumed Apple native identity tokens, expired OAuth state entries,
 * and expired D1 rate-limit buckets.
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
    }
  }

  let oauthCodes = 0
  let refreshTokens = 0
  let consumedAppleTokens = 0
  let oauthStates = 0
  let rateLimits = 0

  try {
    const res = await env.DB.prepare('DELETE FROM oauth_codes WHERE expires_at <= ?1')
      .bind(now)
      .run()
    oauthCodes = res.meta.changes ?? 0
  } catch {
    // Ignore if oauth_codes table is not migrated yet.
  }

  try {
    const revokedCutoff = now - REVOKED_REFRESH_TOKEN_RETENTION_MS
    const res = await env.DB.prepare(
      `DELETE FROM refresh_tokens
       WHERE expires_at <= ?1
          OR (revoked_at IS NOT NULL AND revoked_at <= ?2)`,
    )
      .bind(now, revokedCutoff)
      .run()
    refreshTokens = res.meta.changes ?? 0
  } catch {
    // Ignore if refresh_tokens table is not migrated yet.
  }

  try {
    const res = await env.DB.prepare('DELETE FROM consumed_apple_tokens WHERE expires_at <= ?1')
      .bind(now)
      .run()
    consumedAppleTokens = res.meta.changes ?? 0
  } catch {
    // Ignore if consumed_apple_tokens table is not migrated yet.
  }

  try {
    const res = await env.DB.prepare('DELETE FROM oauth_states WHERE expires_at <= ?1')
      .bind(now)
      .run()
    oauthStates = res.meta.changes ?? 0
  } catch {
    // Ignore if oauth_states table is not migrated yet.
  }

  try {
    // rate_limits.expires_at is stored in Unix seconds by http.ts:checkRateLimit.
    const nowSec = Math.floor(now / 1000)
    const res = await env.DB.prepare('DELETE FROM rate_limits WHERE expires_at <= ?1')
      .bind(nowSec)
      .run()
    rateLimits = res.meta.changes ?? 0
  } catch {
    // Ignore if rate_limits table is not migrated yet.
  }

  return { oauthCodes, refreshTokens, consumedAppleTokens, oauthStates, rateLimits }
}
