import {
  decodeBase64Url,
  decodeBase64UrlToString,
  encodeBase64Url,
  timingSafeStringEqual,
} from './auth'
import { closeUserWebSocketsBestEffort, getAccountInfo } from './entitlements'
import {
  BodyTooLargeError,
  noStoreJson,
  readJsonWithCap,
  readResponseJsonWithCap,
} from './http'
import type { Env, GoogleVerifyRequest } from './types'

const TEXT_ENCODER = new TextEncoder()
const TEXT_DECODER = new TextDecoder('utf-8', { fatal: true, ignoreBOM: false })

const DEFAULT_GOOGLE_PLAY_PACKAGE_NAME = 'com.shettyh.rem'
const DEFAULT_GOOGLE_PLAY_PRODUCT_ID = 'rem_premium_yearly'
const DEFAULT_GOOGLE_PLAY_API_BASE = 'https://androidpublisher.googleapis.com'
const DEFAULT_GOOGLE_OIDC_JWKS_URL = 'https://www.googleapis.com/oauth2/v3/certs'
const DEFAULT_GOOGLE_OAUTH_TOKEN_URL = 'https://oauth2.googleapis.com/token'

const ANDROID_PUBLISHER_SCOPE = 'https://www.googleapis.com/auth/androidpublisher'
const GOOGLE_ALLOWED_OIDC_ISSUERS = new Set([
  'https://accounts.google.com',
  'accounts.google.com',
])

const OUTBOUND_FETCH_TIMEOUT_MS = 10_000
const MAX_VERIFY_BODY_BYTES = 16 * 1024
const MAX_RTDN_BODY_BYTES = 256 * 1024
const MAX_GOOGLE_RESPONSE_BYTES = 256 * 1024
const MAX_PURCHASE_TOKEN_LENGTH = 2048
const ACCESS_TOKEN_REFRESH_BUFFER_MS = 60 * 1000

const JWKS_MIN_TTL_SEC = 60
const JWKS_MAX_TTL_SEC = 3600
const JWKS_DEFAULT_TTL_SEC = 300
const JWKS_UNKNOWN_KID_COOLDOWN_MS = 30 * 1000

// Official Google Play RTDN SubscriptionNotification.notificationType enum values.
export const GOOGLE_RTDN_TYPE = {
  SUBSCRIPTION_RECOVERED: 1,
  SUBSCRIPTION_RENEWED: 2,
  SUBSCRIPTION_CANCELED: 3,
  SUBSCRIPTION_PURCHASED: 4,
  SUBSCRIPTION_ON_HOLD: 5,
  SUBSCRIPTION_IN_GRACE_PERIOD: 6,
  SUBSCRIPTION_RESTARTED: 7,
  SUBSCRIPTION_PRICE_CHANGE_CONFIRMED: 8,
  SUBSCRIPTION_DEFERRED: 9,
  SUBSCRIPTION_PAUSED: 10,
  SUBSCRIPTION_PAUSE_SCHEDULE_CHANGED: 11,
  SUBSCRIPTION_REVOKED: 12,
  SUBSCRIPTION_EXPIRED: 13,
  SUBSCRIPTION_PRICE_CHANGE_UPDATED: 19,
  SUBSCRIPTION_PENDING_PURCHASE_CANCELED: 20,
} as const

const HANDLED_SUBSCRIPTION_NOTIFICATION_TYPES = new Set<number>(Object.values(GOOGLE_RTDN_TYPE))

interface GoogleServiceAccount {
  client_email: string
  private_key: string
  private_key_id?: string
}

interface CachedAccessToken {
  accessToken: string
  expiresAtMs: number
}

interface JwkKey extends JsonWebKey {
  kid?: string
  alg?: string
  use?: string
}

interface JwksCacheEntry {
  keys: JwkKey[]
  expiresAtMs: number
  lastUnknownKidFetchMs: number
}

export interface GoogleSubscriptionLineItem {
  productId?: string
  expiryTime?: string
  autoRenewingPlan?: {
    autoRenewEnabled?: boolean
  }
  prepaidPlan?: {
    allowExtendAfterTime?: string
  }
  offerDetails?: {
    basePlanId?: string
    offerId?: string
  }
}

export interface GoogleSubscriptionPurchaseV2 {
  kind?: string
  regionCode?: string
  startTime?: string
  subscriptionState?: string
  linkedPurchaseToken?: string
  acknowledgementState?: string
  latestOrderId?: string
  testPurchase?: Record<string, unknown>
  pausedStateContext?: {
    autoResumeTime?: string
  }
  canceledStateContext?: {
    userInitiatedCancellation?: { cancelTime?: string }
    systemInitiatedCancellation?: Record<string, unknown>
    developerInitiatedCancellation?: Record<string, unknown>
    replacementCancellation?: Record<string, unknown>
  }
  externalAccountIdentifiers?: {
    externalAccountId?: string
    obfuscatedExternalAccountId?: string
    obfuscatedExternalProfileId?: string
  }
  lineItems?: GoogleSubscriptionLineItem[]
}

interface PubSubPushEnvelope {
  message?: {
    data?: unknown
    messageId?: unknown
    publishTime?: unknown
  }
  subscription?: unknown
}

interface GoogleDeveloperNotification {
  version?: string
  packageName?: string
  eventTimeMillis?: string | number
  subscriptionNotification?: {
    version?: string
    notificationType?: number
    purchaseToken?: string
    subscriptionId?: string
  }
  voidedPurchaseNotification?: {
    purchaseToken?: string
    orderId?: string
    productType?: number
    refundType?: number
  }
  testNotification?: {
    version?: string
  }
}

const accessTokenCache = new Map<string, CachedAccessToken>()
const jwksCache = new Map<string, JwksCacheEntry>()
const jwksInFlight = new Map<string, Promise<{ keys: JwkKey[]; ttlSec: number }>>()

export function resetGoogleBillingCaches(): void {
  accessTokenCache.clear()
  jwksCache.clear()
  jwksInFlight.clear()
}

function nonEmptyString(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed.length > 0 ? trimmed : null
}

function parseIsoTimestampMs(raw: unknown): number | null {
  if (typeof raw !== 'string' || raw.trim().length === 0) return null
  const ms = Date.parse(raw)
  return Number.isFinite(ms) ? ms : null
}

function parseMillis(raw: unknown): number | null {
  if (typeof raw === 'number' && Number.isFinite(raw)) return Math.floor(raw)
  if (typeof raw === 'string' && /^\d+$/.test(raw.trim())) {
    const parsed = Number.parseInt(raw.trim(), 10)
    return Number.isSafeInteger(parsed) ? parsed : null
  }
  return null
}

function stripTrailingSlashes(raw: string): string {
  let end = raw.length
  while (end > 0 && raw.charCodeAt(end - 1) === 47) {
    end -= 1
  }
  return raw.slice(0, end)
}

function allowUnsafeTestOverrides(env: Env): boolean {
  return env.ALLOW_UNSAFE_TEST_OVERRIDES?.trim().toLowerCase() === 'true'
}

export function getGooglePlayPackageName(env: Env): string {
  return env.GOOGLE_PLAY_PACKAGE_NAME?.trim() || DEFAULT_GOOGLE_PLAY_PACKAGE_NAME
}

export function getGooglePlayProductId(env: Env): string {
  return env.GOOGLE_PLAY_PRODUCT_ID?.trim() || DEFAULT_GOOGLE_PLAY_PRODUCT_ID
}

export function getGooglePlayApiBase(env: Env): string {
  const raw = env.GOOGLE_PLAY_API_BASE?.trim()
  if (!raw || !allowUnsafeTestOverrides(env)) return DEFAULT_GOOGLE_PLAY_API_BASE
  const normalized = stripTrailingSlashes(raw)
  return normalized.length > 0 ? normalized : DEFAULT_GOOGLE_PLAY_API_BASE
}

export function getGoogleOidcJwksUrl(env: Env): string {
  const raw = env.GOOGLE_OIDC_JWKS_URL?.trim()
  if (!raw || !allowUnsafeTestOverrides(env)) return DEFAULT_GOOGLE_OIDC_JWKS_URL
  return raw
}

export function getGoogleOAuthTokenUrl(env: Env): string {
  const raw = env.GOOGLE_OAUTH_TOKEN_URL?.trim()
  if (!raw || !allowUnsafeTestOverrides(env)) return DEFAULT_GOOGLE_OAUTH_TOKEN_URL
  return raw
}

function parseServiceAccount(env: Env): GoogleServiceAccount | null {
  const raw = env.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON?.trim()
  if (!raw) return null
  try {
    const parsed = JSON.parse(raw) as Record<string, unknown>
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null
    const clientEmail = nonEmptyString(parsed.client_email)
    const privateKey = nonEmptyString(parsed.private_key)
    if (!clientEmail || !privateKey) return null
    const privateKeyId = nonEmptyString(parsed.private_key_id) ?? undefined
    return {
      client_email: clientEmail,
      private_key: privateKey,
      private_key_id: privateKeyId,
    }
  } catch {
    return null
  }
}

export function isGooglePlayBillingConfigured(env: Env): boolean {
  return parseServiceAccount(env) !== null
}

export function isGoogleRtdnConfigured(env: Env): boolean {
  return Boolean(
    isGooglePlayBillingConfigured(env) &&
      env.GOOGLE_RTDN_AUDIENCE?.trim() &&
      env.GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL?.trim(),
  )
}

function pemToDer(pem: string): ArrayBuffer {
  const normalized = pem
    .replace(/\\n/g, '\n')
    .replace(/-----BEGIN [^-]+-----/g, '')
    .replace(/-----END [^-]+-----/g, '')
    .replace(/\s+/g, '')
  const binary = atob(normalized)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return bytes.buffer
}

function decodeBase64StdToString(input: string): string {
  const cleaned = input.replace(/\s+/g, '')
  const binary = atob(cleaned)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return TEXT_DECODER.decode(bytes)
}

function isValidPurchaseToken(raw: unknown): raw is string {
  if (typeof raw !== 'string') return false
  const trimmed = raw.trim()
  if (trimmed.length === 0 || trimmed.length > MAX_PURCHASE_TOKEN_LENGTH) return false
  if (trimmed !== raw) return false
  return !/[\s\u0000-\u001f\u007f]/.test(trimmed)
}

// ─── Google Service Account OAuth2 Access Token Minting ─────────────────────

async function getGooglePlayAccessToken(env: Env, nowMs = Date.now()): Promise<string> {
  const sa = parseServiceAccount(env)
  if (!sa) {
    throw new Error('google_service_account_missing')
  }
  const tokenUrl = getGoogleOAuthTokenUrl(env)
  const cacheKey = `${sa.client_email}|${tokenUrl}`
  const cached = accessTokenCache.get(cacheKey)
  if (cached && cached.expiresAtMs - ACCESS_TOKEN_REFRESH_BUFFER_MS > nowMs) {
    return cached.accessToken
  }

  const nowSec = Math.floor(nowMs / 1000)
  const header: Record<string, string> = { alg: 'RS256', typ: 'JWT' }
  if (sa.private_key_id) {
    header.kid = sa.private_key_id
  }
  const headerB64 = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify(header)))
  const payloadB64 = encodeBase64Url(
    TEXT_ENCODER.encode(
      JSON.stringify({
        iss: sa.client_email,
        scope: ANDROID_PUBLISHER_SCOPE,
        aud: tokenUrl,
        iat: nowSec,
        exp: nowSec + 3600,
      }),
    ),
  )

  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(sa.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const signingInput = TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`)
  const sig = new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, signingInput))
  const assertion = `${headerB64}.${payloadB64}.${encodeBase64Url(sig)}`

  const form = new URLSearchParams({
    grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
    assertion,
  })
  const resp = await fetch(tokenUrl, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: form.toString(),
    signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
  })
  if (!resp.ok) {
    await resp.body?.cancel().catch(() => undefined)
    throw new Error(`google_oauth_token_failed:${resp.status}`)
  }
  const data = await readResponseJsonWithCap<{ access_token?: unknown; expires_in?: unknown }>(
    resp,
    MAX_GOOGLE_RESPONSE_BYTES,
  )
  const accessToken = nonEmptyString(data.access_token)
  if (!accessToken) {
    throw new Error('google_oauth_token_missing')
  }
  const expiresInSec =
    typeof data.expires_in === 'number' && Number.isFinite(data.expires_in) && data.expires_in > 0
      ? Math.min(3600, Math.floor(data.expires_in))
      : 3600
  accessTokenCache.set(cacheKey, {
    accessToken,
    expiresAtMs: nowMs + expiresInSec * 1000,
  })
  return accessToken
}

// ─── Google Play Developer API v3 Helpers ───────────────────────────────────

type FetchSubscriptionResult =
  | { status: 'ok'; subscription: GoogleSubscriptionPurchaseV2 }
  | { status: 'not_found' }
  | { status: 'error'; httpStatus?: number }

async function fetchGoogleSubscriptionV2(
  env: Env,
  packageName: string,
  purchaseToken: string,
  nowMs = Date.now(),
): Promise<FetchSubscriptionResult> {
  let accessToken: string
  try {
    accessToken = await getGooglePlayAccessToken(env, nowMs)
  } catch (err) {
    console.error('[google-billing] failed to mint Google Play access token:', err)
    return { status: 'error' }
  }

  const url = `${getGooglePlayApiBase(env)}/androidpublisher/v3/applications/${encodeURIComponent(
    packageName,
  )}/purchases/subscriptionsv2/tokens/${encodeURIComponent(purchaseToken)}`

  let resp: Response
  try {
    resp = await fetch(url, {
      method: 'GET',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        Accept: 'application/json',
      },
      signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
    })
  } catch (err) {
    console.error('[google-billing] subscriptionsv2.get network error:', err)
    return { status: 'error' }
  }

  if (resp.status === 404 || resp.status === 410 || resp.status === 400) {
    await resp.body?.cancel().catch(() => undefined)
    return { status: 'not_found' }
  }
  if (!resp.ok) {
    await resp.body?.cancel().catch(() => undefined)
    console.error(`[google-billing] subscriptionsv2.get returned HTTP ${resp.status}`)
    return { status: 'error', httpStatus: resp.status }
  }

  try {
    const subscription = await readResponseJsonWithCap<GoogleSubscriptionPurchaseV2>(
      resp,
      MAX_GOOGLE_RESPONSE_BYTES,
    )
    if (!subscription || typeof subscription !== 'object' || Array.isArray(subscription)) {
      return { status: 'error' }
    }
    return { status: 'ok', subscription }
  } catch (err) {
    console.error('[google-billing] failed to parse subscriptionsv2.get response:', err)
    return { status: 'error' }
  }
}

async function acknowledgeGoogleSubscriptionV1(
  env: Env,
  packageName: string,
  productId: string,
  purchaseToken: string,
  nowMs = Date.now(),
): Promise<boolean> {
  let accessToken: string
  try {
    accessToken = await getGooglePlayAccessToken(env, nowMs)
  } catch (err) {
    console.error('[google-billing] failed to mint access token for acknowledge:', err)
    return false
  }

  const url = `${getGooglePlayApiBase(env)}/androidpublisher/v3/applications/${encodeURIComponent(
    packageName,
  )}/purchases/subscriptions/${encodeURIComponent(productId)}/tokens/${encodeURIComponent(
    purchaseToken,
  )}:acknowledge`

  try {
    const resp = await fetch(url, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify({}),
      signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
    })
    await resp.body?.cancel().catch(() => undefined)
    if (resp.ok || resp.status === 204) {
      return true
    }
    console.error(`[google-billing] v1 :acknowledge returned HTTP ${resp.status}`)
    return false
  } catch (err) {
    console.error('[google-billing] v1 :acknowledge network error:', err)
    return false
  }
}

/**
 * Cancel a Google Play subscription during account deletion using Subscriptions v2 `:cancel`
 * with `cancellationType: "USER_REQUESTED_STOP_RENEWALS"`.
 * Returns `true` when canceled, already gone (404/410), or Google billing is unconfigured;
 * returns `false` on transient errors so `pending_account_deletions` retries with backoff.
 */
export async function cancelGooglePlaySubscriptionByToken(
  env: Env,
  purchaseToken: string | null,
  nowMs = Date.now(),
): Promise<boolean> {
  const token = nonEmptyString(purchaseToken)
  if (!token || !isGooglePlayBillingConfigured(env)) return true

  let accessToken: string
  try {
    accessToken = await getGooglePlayAccessToken(env, nowMs)
  } catch (err) {
    console.error('[google-billing] failed to mint access token for cancel:', err)
    return false
  }

  const packageName = getGooglePlayPackageName(env)
  const url = `${getGooglePlayApiBase(env)}/androidpublisher/v3/applications/${encodeURIComponent(
    packageName,
  )}/purchases/subscriptionsv2/tokens/${encodeURIComponent(token)}:cancel`

  try {
    const resp = await fetch(url, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify({
        cancellationContext: {
          cancellationType: 'USER_REQUESTED_STOP_RENEWALS',
        },
      }),
      signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
    })
    await resp.body?.cancel().catch(() => undefined)
    if (resp.ok || resp.status === 204 || resp.status === 404 || resp.status === 410) {
      return true
    }
    console.error(`[google-billing] subscriptionsv2 :cancel returned HTTP ${resp.status}`)
    return false
  } catch (err) {
    console.error('[google-billing] subscriptionsv2 :cancel network error:', err)
    return false
  }
}

// ─── Pub/Sub Push OIDC JWT Verification ─────────────────────────────────────

function parseCacheControlMaxAgeSec(
  cacheControl: string | null,
  ageHeader: string | null = null,
): number {
  if (!cacheControl) return JWKS_DEFAULT_TTL_SEC
  if (/(?:^|,)\s*(?:no-store|no-cache)(?:\s*=|\s*,|\s*$)/i.test(cacheControl)) {
    return 0
  }
  const match = /(?:^|,)\s*max-age\s*=\s*(\d+)(?:\s*,|\s*$)/i.exec(cacheControl)
  if (!match) return JWKS_DEFAULT_TTL_SEC
  const parsed = Number.parseInt(match[1], 10)
  if (!Number.isSafeInteger(parsed)) return JWKS_DEFAULT_TTL_SEC
  if (parsed === 0) return 0

  let ageSec = 0
  if (ageHeader) {
    const trimmedAge = ageHeader.trim()
    if (/^\d+$/.test(trimmedAge)) {
      const parsedAge = Number.parseInt(trimmedAge, 10)
      if (Number.isSafeInteger(parsedAge) && parsedAge > 0) {
        ageSec = parsedAge
      }
    }
  }
  const remaining = Math.max(0, parsed - ageSec)
  if (remaining === 0) return 0
  const capped = Math.min(JWKS_MAX_TTL_SEC, remaining)
  return ageSec > 0 ? capped : Math.max(JWKS_MIN_TTL_SEC, capped)
}

function matchJwk(keys: JwkKey[], kid: string, alg: 'RS256' | 'ES256'): JwkKey | null {
  const expectedKty = alg === 'RS256' ? 'RSA' : 'EC'
  for (const k of keys) {
    if (!k || typeof k !== 'object') continue
    if (k.kid !== kid) continue
    if (k.use !== undefined && k.use !== 'sig') continue
    if (k.alg !== undefined && k.alg !== alg) continue
    if (k.kty !== undefined && k.kty !== expectedKty) continue
    return k
  }
  return null
}

async function fetchJwksNetwork(jwksUrl: string): Promise<{ keys: JwkKey[]; ttlSec: number }> {
  const inFlight = jwksInFlight.get(jwksUrl)
  if (inFlight) return inFlight

  const promise = (async () => {
    const resp = await fetch(jwksUrl, {
      signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
    })
    if (!resp.ok) {
      await resp.body?.cancel().catch(() => undefined)
      throw new Error(`jwks_fetch_failed:${resp.status}`)
    }
    const jwks = await readResponseJsonWithCap<{ keys?: unknown }>(resp, MAX_GOOGLE_RESPONSE_BYTES)
    if (!jwks || typeof jwks !== 'object' || !Array.isArray(jwks.keys)) {
      throw new Error('invalid_jwks_payload')
    }
    const keys = jwks.keys.filter(
      (k): k is JwkKey => Boolean(k && typeof k === 'object' && !Array.isArray(k)),
    )
    if (keys.length === 0) {
      throw new Error('empty_jwks_payload')
    }
    const ttlSec = parseCacheControlMaxAgeSec(
      resp.headers.get('Cache-Control'),
      resp.headers.get('Age'),
    )
    return { keys, ttlSec }
  })()

  jwksInFlight.set(jwksUrl, promise)
  try {
    return await promise
  } finally {
    if (jwksInFlight.get(jwksUrl) === promise) {
      jwksInFlight.delete(jwksUrl)
    }
  }
}

async function fetchJwksWithCaching(
  jwksUrl: string,
  kid: string,
  alg: 'RS256' | 'ES256',
  nowMs: number,
): Promise<JwkKey | null> {
  const cached = jwksCache.get(jwksUrl)
  if (cached && cached.expiresAtMs > nowMs) {
    const hit = matchJwk(cached.keys, kid, alg)
    if (hit) return hit
    if (nowMs - cached.lastUnknownKidFetchMs < JWKS_UNKNOWN_KID_COOLDOWN_MS) {
      return null
    }
  }

  const { keys, ttlSec } = await fetchJwksNetwork(jwksUrl)
  const matched = matchJwk(keys, kid, alg)
  if (ttlSec > 0) {
    const prevCooldownMs = jwksCache.get(jwksUrl)?.lastUnknownKidFetchMs ?? 0
    jwksCache.set(jwksUrl, {
      keys,
      expiresAtMs: nowMs + ttlSec * 1000,
      lastUnknownKidFetchMs: matched ? prevCooldownMs : nowMs,
    })
  } else {
    jwksCache.delete(jwksUrl)
  }
  return matched
}

/**
 * Verify a Google Cloud Pub/Sub Push OIDC JWT:
 * - Pins `iss` to `https://accounts.google.com` or `accounts.google.com`
 * - Pins `aud === GOOGLE_RTDN_AUDIENCE`
 * - Pins `email_verified === true` (strict boolean)
 * - Pins `email === GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL` (case-insensitive)
 * - Verifies RS256/ES256 signature against Google's OIDC JWKS before accepting
 */
export async function verifyGooglePubSubOidcToken(
  token: string,
  env: Env,
  nowMs = Date.now(),
): Promise<{ ok: true; claims: Record<string, unknown> } | { ok: false; error: string }> {
  const expectedAudience = env.GOOGLE_RTDN_AUDIENCE?.trim()
  const expectedEmail = env.GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL?.trim().toLowerCase()
  if (!expectedAudience || !expectedEmail) {
    return { ok: false, error: 'google_rtdn_not_configured' }
  }

  const parts = token.trim().split('.')
  if (parts.length !== 3) {
    return { ok: false, error: 'invalid_oidc_token_format' }
  }
  const [headerB64, payloadB64, sigB64] = parts

  let rawHeader: unknown
  let rawPayload: unknown
  let signatureBytes: Uint8Array
  try {
    rawHeader = JSON.parse(decodeBase64UrlToString(headerB64))
    rawPayload = JSON.parse(decodeBase64UrlToString(payloadB64))
    signatureBytes = decodeBase64Url(sigB64)
  } catch {
    return { ok: false, error: 'invalid_oidc_token_encoding' }
  }

  if (
    !rawHeader ||
    typeof rawHeader !== 'object' ||
    Array.isArray(rawHeader) ||
    !rawPayload ||
    typeof rawPayload !== 'object' ||
    Array.isArray(rawPayload)
  ) {
    return { ok: false, error: 'invalid_oidc_token_structure' }
  }

  const header = rawHeader as { alg?: unknown; kid?: unknown }
  const payload = rawPayload as Record<string, unknown>

  if (header.alg !== 'RS256' && header.alg !== 'ES256') {
    return { ok: false, error: 'unsupported_oidc_alg' }
  }
  if (typeof header.kid !== 'string' || header.kid.trim().length === 0) {
    return { ok: false, error: 'missing_oidc_kid' }
  }

  // Validate cheap claims before fetching JWKS.
  if (typeof payload.iss !== 'string' || !GOOGLE_ALLOWED_OIDC_ISSUERS.has(payload.iss)) {
    return { ok: false, error: 'invalid_oidc_issuer' }
  }
  if (typeof payload.aud !== 'string' || !timingSafeStringEqual(payload.aud, expectedAudience)) {
    return { ok: false, error: 'invalid_oidc_audience' }
  }
  if (payload.email_verified !== true) {
    return { ok: false, error: 'oidc_email_not_verified' }
  }
  if (
    typeof payload.email !== 'string' ||
    !timingSafeStringEqual(payload.email.trim().toLowerCase(), expectedEmail)
  ) {
    return { ok: false, error: 'invalid_oidc_email' }
  }

  const nowSec = Math.floor(nowMs / 1000)
  if (typeof payload.exp !== 'number' || !Number.isFinite(payload.exp) || payload.exp <= nowSec) {
    return { ok: false, error: 'expired_oidc_token' }
  }
  if (payload.nbf !== undefined) {
    if (typeof payload.nbf !== 'number' || !Number.isFinite(payload.nbf) || payload.nbf > nowSec) {
      return { ok: false, error: 'oidc_token_not_yet_valid' }
    }
  }
  if (typeof payload.sub !== 'string' || payload.sub.trim().length === 0) {
    return { ok: false, error: 'missing_oidc_sub' }
  }

  let matched: JwkKey | null
  try {
    matched = await fetchJwksWithCaching(getGoogleOidcJwksUrl(env), header.kid, header.alg, nowMs)
  } catch {
    return { ok: false, error: 'oidc_jwks_fetch_failed' }
  }
  if (!matched) {
    return { ok: false, error: 'unknown_oidc_kid' }
  }

  try {
    const signingInput = TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`)
    let valid = false
    if (header.alg === 'RS256') {
      const key = await crypto.subtle.importKey(
        'jwk',
        matched,
        { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
        false,
        ['verify'],
      )
      valid = await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, signatureBytes, signingInput)
    } else {
      const key = await crypto.subtle.importKey(
        'jwk',
        matched,
        { name: 'ECDSA', namedCurve: 'P-256' },
        false,
        ['verify'],
      )
      valid = await crypto.subtle.verify(
        { name: 'ECDSA', hash: 'SHA-256' },
        key,
        signatureBytes,
        signingInput,
      )
    }
    if (!valid) {
      return { ok: false, error: 'invalid_oidc_signature' }
    }
  } catch {
    return { ok: false, error: 'invalid_oidc_signature' }
  }

  return { ok: true, claims: payload }
}

// ─── D1 Helpers ─────────────────────────────────────────────────────────────

function buildRecordRevokedGoogleStatement(
  db: D1Database,
  purchaseToken: string,
  revokedOrderId: string | null,
  revokedAt: number,
  reason: string,
): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO revoked_google_purchases (purchase_token, revoked_order_id, revoked_at, reason)
       VALUES (?1, ?2, ?3, ?4)
       ON CONFLICT(purchase_token) DO UPDATE SET
         revoked_order_id = COALESCE(excluded.revoked_order_id, revoked_google_purchases.revoked_order_id),
         reason = CASE
           WHEN excluded.revoked_at >= revoked_google_purchases.revoked_at
           THEN excluded.reason
           ELSE revoked_google_purchases.reason
         END,
         revoked_at = MAX(revoked_google_purchases.revoked_at, excluded.revoked_at)`,
    )
    .bind(purchaseToken, revokedOrderId, revokedAt, reason)
}

function findMatchingLineItem(
  sub: GoogleSubscriptionPurchaseV2,
  expectedProductId: string,
): GoogleSubscriptionLineItem | null {
  if (!Array.isArray(sub.lineItems)) return null
  for (const item of sub.lineItems) {
    if (item && nonEmptyString(item.productId) === expectedProductId) {
      return item
    }
  }
  return null
}

// ─── POST /v1/billing/google/verify ─────────────────────────────────────────

export async function handleVerifyGooglePurchase(
  request: Request,
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  nowMs = Date.now(),
): Promise<Response> {
  if (authMethod === 'dev_token' || !env.DB) {
    return noStoreJson(
      {
        error: 'billing_unavailable',
        message: 'Google Play verification requires a signed-in rem Premium account.',
      },
      400,
    )
  }

  if (!isGooglePlayBillingConfigured(env)) {
    return noStoreJson(
      {
        error: 'google_billing_not_configured',
        message: 'Google Play billing is not configured on this server yet.',
      },
      503,
    )
  }

  const userExists = await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
    .bind(userId)
    .first<{ id: string }>()
  if (!userExists) {
    return noStoreJson({ error: 'account_not_found' }, 401)
  }

  let body: GoogleVerifyRequest
  try {
    body = await readJsonWithCap<GoogleVerifyRequest>(request, MAX_VERIFY_BODY_BYTES)
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return noStoreJson({ error: 'payload_too_large', message: 'Request body too large.' }, 413)
    }
    return noStoreJson({ error: 'invalid_json', message: 'Invalid request body.' }, 400)
  }

  const purchaseToken = body?.purchaseToken
  if (!isValidPurchaseToken(purchaseToken)) {
    return noStoreJson(
      { error: 'missing_purchase_token', message: 'Missing or invalid purchaseToken.' },
      400,
    )
  }

  const expectedProductId = getGooglePlayProductId(env)
  const productId = nonEmptyString(body?.productId)
  if (!productId || productId !== expectedProductId) {
    return noStoreJson(
      { error: 'product_id_mismatch', message: 'Google Play product ID does not match.' },
      400,
    )
  }

  // Fast-reject revoked, refunded, or superseded purchase tokens.
  const revokedRow = await env.DB.prepare(
    'SELECT reason FROM revoked_google_purchases WHERE purchase_token = ?1',
  )
    .bind(purchaseToken)
    .first<{ reason: string }>()
  if (revokedRow) {
    return noStoreJson(
      {
        error: 'purchase_revoked',
        message: 'This Google Play purchase has been refunded, revoked, or replaced.',
      },
      403,
    )
  }

  // Prevent linking a single Google Play purchase token to multiple rem accounts.
  const existingOwner = await env.DB.prepare(
    `SELECT user_id FROM user_entitlements
     WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
  )
    .bind(purchaseToken)
    .first<{ user_id: string }>()
  if (existingOwner && existingOwner.user_id !== userId) {
    return noStoreJson(
      {
        error: 'google_purchase_already_linked',
        message: 'This Google Play subscription is already linked to another rem account.',
      },
      409,
    )
  }

  const packageName = getGooglePlayPackageName(env)
  const fetched = await fetchGoogleSubscriptionV2(env, packageName, purchaseToken, nowMs)
  if (fetched.status === 'not_found') {
    return noStoreJson(
      {
        error: 'invalid_purchase_token',
        message: 'Could not find this Google Play subscription.',
      },
      400,
    )
  }
  if (fetched.status === 'error') {
    return noStoreJson(
      {
        error: 'google_play_api_error',
        message: 'Could not verify subscription with Google Play right now.',
      },
      502,
    )
  }

  const sub = fetched.subscription
  const lineItem = findMatchingLineItem(sub, expectedProductId)
  if (!lineItem) {
    return noStoreJson(
      { error: 'product_id_mismatch', message: 'Google Play subscription product does not match.' },
      400,
    )
  }

  const expiryMs = parseIsoTimestampMs(lineItem.expiryTime)
  if (expiryMs === null) {
    return noStoreJson(
      {
        error: 'missing_expiry_time',
        message: 'Google Play subscription is missing expiryTime.',
      },
      400,
    )
  }

  // Validate obfuscatedExternalAccountId ownership when present on the subscription.
  const obfuscatedAccountId = nonEmptyString(
    sub.externalAccountIdentifiers?.obfuscatedExternalAccountId,
  )
  if (obfuscatedAccountId !== null && obfuscatedAccountId !== userId) {
    let allowDeletedAccountRestore = false
    if (!existingOwner) {
      const priorUser = await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
        .bind(obfuscatedAccountId)
        .first<{ id: string }>()
      const priorEnt = !priorUser
        ? await env.DB.prepare(
            `SELECT user_id FROM user_entitlements
             WHERE provider = 'google_play' AND provider_customer_id = ?1`,
          )
            .bind(obfuscatedAccountId)
            .first<{ user_id: string }>()
        : null
      allowDeletedAccountRestore = !priorUser && !priorEnt
    }
    if (!allowDeletedAccountRestore) {
      return noStoreJson(
        {
          error: 'obfuscated_account_id_mismatch',
          message: 'This Google Play subscription belongs to a different rem account.',
        },
        403,
      )
    }
  }

  const linkedPurchaseToken = nonEmptyString(sub.linkedPurchaseToken)
  if (linkedPurchaseToken && linkedPurchaseToken !== purchaseToken) {
    const linkedOwner = await env.DB.prepare(
      `SELECT user_id FROM user_entitlements
       WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
    )
      .bind(linkedPurchaseToken)
      .first<{ user_id: string }>()
    if (linkedOwner && linkedOwner.user_id !== userId) {
      return noStoreJson(
        {
          error: 'google_purchase_already_linked',
          message: 'The replaced Google Play subscription is linked to another rem account.',
        },
        409,
      )
    }
  }

  const subscriptionState = nonEmptyString(sub.subscriptionState) ?? 'SUBSCRIPTION_STATE_UNSPECIFIED'
  const autoRenewDisabled = lineItem.autoRenewingPlan?.autoRenewEnabled === false

  let mappedStatus: 'active' | 'past_due'
  let cancelAtPeriodEnd = autoRenewDisabled

  if (subscriptionState === 'SUBSCRIPTION_STATE_ACTIVE') {
    if (expiryMs <= nowMs) {
      return noStoreJson(
        { error: 'subscription_expired', message: 'This Google Play subscription has expired.' },
        400,
      )
    }
    mappedStatus = 'active'
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD') {
    if (expiryMs <= nowMs) {
      return noStoreJson(
        { error: 'subscription_expired', message: 'This Google Play subscription grace period has ended.' },
        400,
      )
    }
    mappedStatus = 'past_due'
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_CANCELED') {
    if (expiryMs <= nowMs) {
      return noStoreJson(
        { error: 'subscription_expired', message: 'This Google Play subscription has expired.' },
        400,
      )
    }
    mappedStatus = 'active'
    cancelAtPeriodEnd = true
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_EXPIRED') {
    return noStoreJson(
      { error: 'subscription_expired', message: 'This Google Play subscription has expired.' },
      400,
    )
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_PAUSED') {
    return noStoreJson(
      { error: 'subscription_paused', message: 'This Google Play subscription is paused.' },
      400,
    )
  } else if (
    subscriptionState === 'SUBSCRIPTION_STATE_PENDING' ||
    subscriptionState === 'SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED'
  ) {
    return noStoreJson(
      {
        error: 'subscription_pending',
        message: 'This Google Play subscription payment is still pending.',
      },
      400,
    )
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_ON_HOLD') {
    return noStoreJson(
      {
        error: 'subscription_on_hold',
        message: 'This Google Play subscription is on hold due to a payment issue.',
      },
      400,
    )
  } else {
    return noStoreJson(
      {
        error: 'subscription_not_active',
        message: 'This Google Play subscription is not active.',
      },
      400,
    )
  }

  // Check cross-provider guards BEFORE acknowledging the purchase so conflicting purchases
  // are never acknowledged and can be refunded cleanly by Google Play.
  const userExisting = await env.DB.prepare(
    `SELECT provider, status, provider_subscription_id, current_period_end, updated_at
     FROM user_entitlements WHERE user_id = ?1`,
  )
    .bind(userId)
    .first<{
      provider: string | null
      status: string
      provider_subscription_id: string | null
      current_period_end: number | null
      updated_at: number
    }>()

  const existingPeriodFuture =
    userExisting !== null &&
    userExisting.current_period_end !== null &&
    userExisting.current_period_end > nowMs

  if (
    userExisting?.provider === 'polar' &&
    (userExisting.status === 'active' ||
      userExisting.status === 'trialing' ||
      userExisting.status === 'past_due') &&
    existingPeriodFuture
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed_polar',
        message:
          'Your rem Premium subscription is already active via web billing. Manage it on the rem Premium page.',
      },
      409,
    )
  }

  if (
    userExisting?.provider === 'apple' &&
    (userExisting.status === 'active' ||
      userExisting.status === 'trialing' ||
      userExisting.status === 'past_due') &&
    existingPeriodFuture
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed_apple',
        message:
          'Your rem Premium subscription is already active via the Apple App Store. Manage it in iOS Subscriptions.',
      },
      409,
    )
  }

  if (
    userExisting &&
    (userExisting.provider === null ||
      (userExisting.provider !== 'apple' &&
        userExisting.provider !== 'polar' &&
        userExisting.provider !== 'google_play' &&
        userExisting.provider !== 'trial')) &&
    userExisting.status === 'active' &&
    (userExisting.current_period_end === null || userExisting.current_period_end > nowMs)
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed',
        message: 'Your rem Premium subscription is already active.',
      },
      409,
    )
  }

  // Acknowledge pending Google Play purchases via v1 :acknowledge before activating entitlement.
  if (sub.acknowledgementState === 'ACKNOWLEDGEMENT_STATE_PENDING') {
    const acked = await acknowledgeGoogleSubscriptionV1(
      env,
      packageName,
      expectedProductId,
      purchaseToken,
      nowMs,
    )
    if (!acked) {
      return noStoreJson(
        {
          error: 'google_play_acknowledge_failed',
          message: 'Could not acknowledge Google Play subscription. Please try again.',
        },
        502,
      )
    }
  }

  const statements: D1PreparedStatement[] = [
    env.DB.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       )
       SELECT ?1, ?2, 'premium_yearly', 'google_play', ?3, ?4, ?5, ?6, NULL, NULL, ?7
       WHERE NOT EXISTS (
         SELECT 1 FROM revoked_google_purchases WHERE purchase_token = ?4
       )
       ON CONFLICT(user_id) DO UPDATE SET
         status = excluded.status,
         plan = excluded.plan,
         provider = 'google_play',
         provider_customer_id = excluded.provider_customer_id,
         provider_subscription_id = excluded.provider_subscription_id,
         original_transaction_id = NULL,
         current_period_end = excluded.current_period_end,
         cancel_at_period_end = excluded.cancel_at_period_end,
         updated_at = MAX(user_entitlements.updated_at, excluded.updated_at)
       WHERE NOT EXISTS (
         SELECT 1 FROM revoked_google_purchases WHERE purchase_token = excluded.provider_subscription_id
       )
       AND (
         (
           (user_entitlements.provider IS NULL OR user_entitlements.provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
           AND (
             user_entitlements.status != 'active'
             OR (
               user_entitlements.current_period_end IS NOT NULL
               AND user_entitlements.current_period_end <= ?8
             )
           )
         )
         OR user_entitlements.provider = 'trial'
         OR (
           user_entitlements.provider IN ('apple', 'polar')
           AND NOT (
             user_entitlements.status IN ('active', 'trialing', 'past_due')
             AND user_entitlements.current_period_end IS NOT NULL
             AND user_entitlements.current_period_end > ?8
           )
         )
         OR user_entitlements.provider = 'google_play'
       )`,
    ).bind(
      userId,
      mappedStatus,
      userId,
      purchaseToken,
      expiryMs,
      cancelAtPeriodEnd ? 1 : 0,
      nowMs,
      nowMs,
    ),
  ]

  if (linkedPurchaseToken && linkedPurchaseToken !== purchaseToken) {
    statements.push(
      env.DB.prepare(
        `INSERT INTO revoked_google_purchases (purchase_token, revoked_order_id, revoked_at, reason)
         SELECT ?1, NULL, ?2, 'linked_purchase_superseded'
         WHERE EXISTS (
           SELECT 1 FROM user_entitlements
           WHERE user_id = ?3
             AND provider = 'google_play'
             AND provider_subscription_id = ?4
         )
         ON CONFLICT(purchase_token) DO NOTHING`,
      ).bind(linkedPurchaseToken, nowMs, userId, purchaseToken),
    )
  }

  let upsertChanges = 0
  try {
    const results = await env.DB.batch(statements)
    upsertChanges = results[0]?.meta.changes ?? 0
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed')) {
      return noStoreJson(
        {
          error: 'google_purchase_already_linked',
          message: 'This Google Play subscription is already linked to another rem account.',
        },
        409,
      )
    }
    throw err
  }

  if (upsertChanges === 0) {
    const latestRevoked = await env.DB.prepare(
      'SELECT 1 AS revoked FROM revoked_google_purchases WHERE purchase_token = ?1',
    )
      .bind(purchaseToken)
      .first<{ revoked: number }>()
    if (latestRevoked) {
      return noStoreJson(
        {
          error: 'purchase_revoked',
          message: 'This Google Play purchase has been refunded, revoked, or replaced.',
        },
        403,
      )
    }
    const latest = await env.DB.prepare(
      'SELECT provider, status, current_period_end FROM user_entitlements WHERE user_id = ?1',
    )
      .bind(userId)
      .first<{ provider: string | null; status: string; current_period_end: number | null }>()
    if (latest?.provider === 'polar') {
      return noStoreJson(
        {
          error: 'already_subscribed_polar',
          message:
            'Your rem Premium subscription is already active via web billing. Manage it on the rem Premium page.',
        },
        409,
      )
    }
    if (latest?.provider === 'apple') {
      return noStoreJson(
        {
          error: 'already_subscribed_apple',
          message:
            'Your rem Premium subscription is already active via the Apple App Store. Manage it in iOS Subscriptions.',
        },
        409,
      )
    }
    return noStoreJson(
      {
        error: 'already_subscribed',
        message: 'Your rem Premium subscription is already active.',
      },
      409,
    )
  }

  const updated = await getAccountInfo(env, userId, authMethod, nowMs)
  return noStoreJson(updated)
}

// ─── POST /v1/webhooks/google-rtdn ──────────────────────────────────────────

async function resolveGoogleRtdnUserId(
  db: D1Database,
  purchaseToken: string,
  linkedPurchaseToken: string | null,
  obfuscatedExternalAccountId: string | null,
): Promise<string | null> {
  const byToken = await db
    .prepare(
      `SELECT user_id FROM user_entitlements
       WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
    )
    .bind(purchaseToken)
    .first<{ user_id: string }>()
  if (byToken) return byToken.user_id

  if (linkedPurchaseToken && linkedPurchaseToken !== purchaseToken) {
    const byLinked = await db
      .prepare(
        `SELECT user_id FROM user_entitlements
         WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
      )
      .bind(linkedPurchaseToken)
      .first<{ user_id: string }>()
    if (byLinked) return byLinked.user_id
  }

  if (obfuscatedExternalAccountId) {
    const byUser = await db
      .prepare('SELECT id FROM users WHERE id = ?1')
      .bind(obfuscatedExternalAccountId)
      .first<{ id: string }>()
    if (byUser) return byUser.id

    const byCustomer = await db
      .prepare(
        `SELECT user_id FROM user_entitlements
         WHERE provider = 'google_play' AND provider_customer_id = ?1`,
      )
      .bind(obfuscatedExternalAccountId)
      .first<{ user_id: string }>()
    if (byCustomer) return byCustomer.user_id
  }

  return null
}

export async function handleGoogleRtdnWebhook(
  request: Request,
  env: Env,
  nowMs = Date.now(),
): Promise<Response> {
  if (!env.DB || !isGoogleRtdnConfigured(env)) {
    return noStoreJson({ error: 'google_rtdn_not_configured' }, 503)
  }

  const authHeader = request.headers.get('Authorization')?.trim() ?? ''
  const bearerMatch = /^Bearer\s+(\S+)$/i.exec(authHeader)
  if (!bearerMatch) {
    return noStoreJson({ error: 'missing_oidc_token' }, 401)
  }

  const oidcResult = await verifyGooglePubSubOidcToken(bearerMatch[1], env, nowMs)
  if (!oidcResult.ok) {
    return noStoreJson({ error: oidcResult.error }, 401)
  }

  let envelope: PubSubPushEnvelope
  try {
    envelope = await readJsonWithCap<PubSubPushEnvelope>(request, MAX_RTDN_BODY_BYTES)
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return noStoreJson({ error: 'payload_too_large' }, 413)
    }
    return noStoreJson({ error: 'invalid_json' }, 400)
  }

  const encodedData = nonEmptyString(envelope?.message?.data)
  const messageId = nonEmptyString(envelope?.message?.messageId)
  if (!encodedData || !messageId) {
    return noStoreJson({ error: 'invalid_pubsub_envelope' }, 400)
  }

  let notification: GoogleDeveloperNotification
  try {
    const decoded = decodeBase64StdToString(encodedData)
    const parsed = JSON.parse(decoded) as unknown
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return noStoreJson({ error: 'invalid_rtdn_payload' }, 400)
    }
    notification = parsed as GoogleDeveloperNotification
  } catch {
    return noStoreJson({ error: 'invalid_rtdn_payload' }, 400)
  }

  const alreadyProcessed = await env.DB.prepare(
    `SELECT 1 AS seen FROM billing_events WHERE provider = 'google_play' AND event_id = ?1`,
  )
    .bind(messageId)
    .first<{ seen: number }>()
  if (alreadyProcessed) {
    return noStoreJson({ received: true, duplicate: true })
  }

  const recordIgnoredEvent = async () => {
    await env.DB!.prepare(
      `INSERT OR IGNORE INTO billing_events(provider, event_id, processed_at)
       VALUES ('google_play', ?1, ?2)`,
    )
      .bind(messageId, nowMs)
      .run()
  }

  const expectedPackageName = getGooglePlayPackageName(env)
  const actualPackageName = nonEmptyString(notification.packageName)
  if (actualPackageName && actualPackageName !== expectedPackageName) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'package_name_mismatch' })
  }

  // 1. Test notification
  if (notification.testNotification) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, test: true })
  }

  const eventTimeMs = parseMillis(notification.eventTimeMillis) ?? nowMs

  // 2. Voided purchase notification (chargeback / refund / void)
  if (notification.voidedPurchaseNotification) {
    const voided = notification.voidedPurchaseNotification
    const purchaseToken = nonEmptyString(voided.purchaseToken)
    if (!purchaseToken) {
      return noStoreJson({ error: 'missing_purchase_token' }, 400)
    }
    const orderId = nonEmptyString(voided.orderId)
    const owner = await env.DB.prepare(
      `SELECT user_id FROM user_entitlements
       WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
    )
      .bind(purchaseToken)
      .first<{ user_id: string }>()

    const stmts: D1PreparedStatement[] = [
      env.DB.prepare(
        `INSERT INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', ?1, ?2)`,
      ).bind(messageId, nowMs),
      buildRecordRevokedGoogleStatement(env.DB, purchaseToken, orderId, eventTimeMs, 'voided_purchase'),
    ]
    if (owner) {
      stmts.push(
        env.DB.prepare(
          `UPDATE user_entitlements
           SET status = 'canceled',
               current_period_end = MIN(COALESCE(current_period_end, ?2), ?2),
               cancel_at_period_end = 1,
               updated_at = MAX(updated_at, ?3)
           WHERE user_id = ?1
             AND provider = 'google_play'
             AND provider_subscription_id = ?4`,
        ).bind(owner.user_id, nowMs, eventTimeMs, purchaseToken),
      )
    }

    let updatedChanges = 0
    try {
      const results = await env.DB.batch(stmts)
      updatedChanges = owner ? (results[2]?.meta.changes ?? 0) : 0
    } catch (err) {
      const msg = err instanceof Error ? err.message : ''
      if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
        return noStoreJson({ received: true, duplicate: true })
      }
      throw err
    }

    if (owner && updatedChanges > 0) {
      await closeUserWebSocketsBestEffort(env, owner.user_id, 'entitlement_revoked')
    }
    return noStoreJson({ received: true })
  }

  // 3. Subscription notifications (all SUBSCRIPTION_* types)
  const subNotif = notification.subscriptionNotification
  if (!subNotif) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'unhandled_notification_type' })
  }

  const notificationType = subNotif.notificationType
  if (
    typeof notificationType !== 'number' ||
    !HANDLED_SUBSCRIPTION_NOTIFICATION_TYPES.has(notificationType)
  ) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'unhandled_notification_type' })
  }

  const purchaseToken = nonEmptyString(subNotif.purchaseToken)
  if (!purchaseToken) {
    return noStoreJson({ error: 'missing_purchase_token' }, 400)
  }

  const isRevokedNotif = notificationType === GOOGLE_RTDN_TYPE.SUBSCRIPTION_REVOKED
  const expectedProductId = getGooglePlayProductId(env)

  const fetched = await fetchGoogleSubscriptionV2(env, expectedPackageName, purchaseToken, nowMs)
  if (fetched.status === 'error') {
    if (!isRevokedNotif) {
      return noStoreJson({ error: 'google_play_api_error' }, 503)
    }
    // For SUBSCRIPTION_REVOKED, fail closed immediately even if Play API is transiently unreachable:
    // record revocation and expire any matching local entitlement.
    const localOwner = await env.DB.prepare(
      `SELECT user_id FROM user_entitlements
       WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
    )
      .bind(purchaseToken)
      .first<{ user_id: string }>()
    const stmts: D1PreparedStatement[] = [
      env.DB.prepare(
        `INSERT INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', ?1, ?2)`,
      ).bind(messageId, nowMs),
      buildRecordRevokedGoogleStatement(
        env.DB,
        purchaseToken,
        null,
        eventTimeMs,
        'SUBSCRIPTION_REVOKED',
      ),
    ]
    if (localOwner) {
      stmts.push(
        env.DB.prepare(
          `UPDATE user_entitlements
           SET status = 'canceled',
               current_period_end = MIN(COALESCE(current_period_end, ?2), ?2),
               cancel_at_period_end = 1,
               updated_at = MAX(updated_at, ?3)
           WHERE user_id = ?1
             AND provider = 'google_play'
             AND provider_subscription_id = ?4`,
        ).bind(localOwner.user_id, nowMs, eventTimeMs, purchaseToken),
      )
    }
    let updated = 0
    try {
      const results = await env.DB.batch(stmts)
      updated = localOwner ? (results[2]?.meta.changes ?? 0) : 0
    } catch (err) {
      const msg = err instanceof Error ? err.message : ''
      if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
        return noStoreJson({ received: true, duplicate: true })
      }
      throw err
    }
    if (localOwner && updated > 0) {
      await closeUserWebSocketsBestEffort(env, localOwner.user_id, 'entitlement_revoked')
    }
    return noStoreJson({ received: true })
  }

  if (fetched.status === 'not_found') {
    const localOwner = await env.DB.prepare(
      `SELECT user_id FROM user_entitlements
       WHERE provider = 'google_play' AND provider_subscription_id = ?1`,
    )
      .bind(purchaseToken)
      .first<{ user_id: string }>()
    const shouldExpireLocal =
      isRevokedNotif ||
      notificationType === GOOGLE_RTDN_TYPE.SUBSCRIPTION_EXPIRED ||
      notificationType === GOOGLE_RTDN_TYPE.SUBSCRIPTION_PENDING_PURCHASE_CANCELED

    const stmts: D1PreparedStatement[] = [
      env.DB.prepare(
        `INSERT INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', ?1, ?2)`,
      ).bind(messageId, nowMs),
    ]
    if (isRevokedNotif) {
      stmts.push(
        buildRecordRevokedGoogleStatement(
          env.DB,
          purchaseToken,
          null,
          eventTimeMs,
          'SUBSCRIPTION_REVOKED',
        ),
      )
    }
    if (shouldExpireLocal && localOwner) {
      stmts.push(
        env.DB.prepare(
          `UPDATE user_entitlements
           SET status = 'canceled',
               current_period_end = MIN(COALESCE(current_period_end, ?2), ?2),
               cancel_at_period_end = 1,
               updated_at = MAX(updated_at, ?3)
           WHERE user_id = ?1
             AND provider = 'google_play'
             AND provider_subscription_id = ?4`,
        ).bind(localOwner.user_id, nowMs, eventTimeMs, purchaseToken),
      )
    }
    let updated = 0
    try {
      const results = await env.DB.batch(stmts)
      if (shouldExpireLocal && localOwner) {
        updated = results[results.length - 1]?.meta.changes ?? 0
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : ''
      if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
        return noStoreJson({ received: true, duplicate: true })
      }
      throw err
    }
    if (localOwner && updated > 0) {
      await closeUserWebSocketsBestEffort(env, localOwner.user_id, 'entitlement_revoked')
    }
    return noStoreJson({ received: true, ignored: !shouldExpireLocal })
  }

  const sub = fetched.subscription
  const lineItem = findMatchingLineItem(sub, expectedProductId)
  if (!lineItem) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'product_id_mismatch' })
  }

  const linkedPurchaseToken = nonEmptyString(sub.linkedPurchaseToken)
  const obfuscatedAccountId = nonEmptyString(
    sub.externalAccountIdentifiers?.obfuscatedExternalAccountId,
  )
  const latestOrderId = nonEmptyString(sub.latestOrderId)
  const expiryMs = parseIsoTimestampMs(lineItem.expiryTime)
  const subscriptionState = nonEmptyString(sub.subscriptionState) ?? 'SUBSCRIPTION_STATE_UNSPECIFIED'
  const autoRenewDisabled = lineItem.autoRenewingPlan?.autoRenewEnabled === false

  const recordIgnoredWithOptionalRevocation = async () => {
    const stmts: D1PreparedStatement[] = []
    if (isRevokedNotif) {
      stmts.push(
        buildRecordRevokedGoogleStatement(
          env.DB!,
          purchaseToken,
          latestOrderId,
          eventTimeMs,
          'SUBSCRIPTION_REVOKED',
        ),
      )
    }
    stmts.push(
      env.DB!.prepare(
        `INSERT OR IGNORE INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', ?1, ?2)`,
      ).bind(messageId, nowMs),
    )
    await env.DB!.batch(stmts)
  }

  const userId = await resolveGoogleRtdnUserId(
    env.DB,
    purchaseToken,
    linkedPurchaseToken,
    obfuscatedAccountId,
  )
  if (!userId) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'user_not_found' })
  }

  // Reject non-revocation RTDN for an already revoked/voided/superseded purchase token.
  if (!isRevokedNotif) {
    const revokedRow = await env.DB.prepare(
      'SELECT 1 AS revoked FROM revoked_google_purchases WHERE purchase_token = ?1',
    )
      .bind(purchaseToken)
      .first<{ revoked: number }>()
    if (revokedRow) {
      await recordIgnoredEvent()
      return noStoreJson({ received: true, ignored: true, reason: 'purchase_revoked' })
    }
  }

  // Map authoritative Play v2 subscriptionState (failing closed on PAUSED, PENDING, ON_HOLD,
  // EXPIRED, PENDING_PURCHASE_CANCELED, UNSPECIFIED, or unknown states).
  let mappedStatus: 'active' | 'past_due' | 'canceled'
  let periodEnd: number
  let cancelAtPeriodEnd = autoRenewDisabled

  if (isRevokedNotif) {
    mappedStatus = 'canceled'
    cancelAtPeriodEnd = true
    periodEnd = expiryMs !== null ? Math.min(expiryMs, nowMs) : nowMs
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_ACTIVE') {
    if (expiryMs !== null && expiryMs > nowMs) {
      mappedStatus = 'active'
      periodEnd = expiryMs
    } else {
      mappedStatus = 'canceled'
      cancelAtPeriodEnd = true
      periodEnd = expiryMs !== null ? Math.min(expiryMs, nowMs) : nowMs
    }
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD') {
    mappedStatus = 'past_due'
    periodEnd = expiryMs ?? nowMs
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_CANCELED') {
    cancelAtPeriodEnd = true
    if (expiryMs !== null && expiryMs > nowMs) {
      mappedStatus = 'active'
      periodEnd = expiryMs
    } else {
      mappedStatus = 'canceled'
      periodEnd = expiryMs !== null ? Math.min(expiryMs, nowMs) : nowMs
    }
  } else if (subscriptionState === 'SUBSCRIPTION_STATE_ON_HOLD') {
    // Fail closed immediately on account hold.
    mappedStatus = 'past_due'
    periodEnd = expiryMs !== null ? Math.min(expiryMs, nowMs) : nowMs
  } else {
    // Fail closed on SUBSCRIPTION_STATE_PAUSED, SUBSCRIPTION_STATE_PENDING,
    // SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED, SUBSCRIPTION_STATE_EXPIRED,
    // SUBSCRIPTION_STATE_UNSPECIFIED, or any unknown state.
    mappedStatus = 'canceled'
    cancelAtPeriodEnd = true
    periodEnd = expiryMs !== null ? Math.min(expiryMs, nowMs) : nowMs
  }

  const existing = await env.DB.prepare(
    `SELECT provider, status, provider_subscription_id, current_period_end, updated_at
     FROM user_entitlements WHERE user_id = ?1`,
  )
    .bind(userId)
    .first<{
      provider: string | null
      status: string
      provider_subscription_id: string | null
      current_period_end: number | null
      updated_at: number
    }>()

  const existingPaidPeriodValid =
    existing !== null &&
    existing.current_period_end !== null &&
    existing.current_period_end > nowMs
  const grantsActiveAccess =
    mappedStatus === 'active' || (mappedStatus === 'past_due' && periodEnd > nowMs)
  const isDowngrade =
    mappedStatus === 'canceled' || mappedStatus === 'past_due' || cancelAtPeriodEnd

  // Cross-provider protection: never overwrite active/trialing/past_due-in-grace Apple or Polar subs.
  if (
    existing?.provider === 'apple' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_apple_subscription' })
  }

  if (
    existing?.provider === 'polar' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_polar_subscription' })
  }

  // Protect active complimentary/manual grants.
  if (
    existing &&
    (existing.provider === null ||
      (existing.provider !== 'apple' &&
        existing.provider !== 'polar' &&
        existing.provider !== 'google_play' &&
        existing.provider !== 'trial')) &&
    existing.status === 'active' &&
    (existing.current_period_end === null || existing.current_period_end > nowMs)
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({
      received: true,
      ignored: true,
      reason: 'active_complimentary_subscription',
    })
  }

  // Never let a non-granting RTDN (e.g. PENDING / PAUSED / EXPIRED) clobber an active free trial.
  if (
    existing &&
    (existing.provider === 'trial' || existing.provider === null) &&
    existing.status === 'trialing' &&
    existingPaidPeriodValid &&
    !grantsActiveAccess
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_trial' })
  }

  // If this notification is PENDING/PAUSED/EXPIRED for a user with NO existing google_play row,
  // do not insert a brand-new canceled row that would burn trial eligibility for an unpurchased/pending flow.
  if (
    !grantsActiveAccess &&
    existing?.provider !== 'google_play' &&
    (subscriptionState === 'SUBSCRIPTION_STATE_PENDING' ||
      subscriptionState === 'SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED')
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'subscription_pending' })
  }

  // Never let a delayed downgrade for a superseded Google Play token overwrite a newer active/grace token.
  if (
    isDowngrade &&
    existing?.provider === 'google_play' &&
    (existing.status === 'active' || existing.status === 'past_due') &&
    existingPaidPeriodValid &&
    existing.provider_subscription_id &&
    existing.provider_subscription_id !== purchaseToken &&
    existing.provider_subscription_id !== linkedPurchaseToken
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'superseded_purchase' })
  }

  // Guard against out-of-order stale events for the same Google Play entitlement,
  // while always allowing revocation for the current token.
  if (existing?.provider === 'google_play') {
    const isOlderTimestamp = eventTimeMs < existing.updated_at
    const sameToken =
      !existing.provider_subscription_id || existing.provider_subscription_id === purchaseToken
    const allowSkewedRevocation = isRevokedNotif && sameToken
    if (isOlderTimestamp && !allowSkewedRevocation) {
      await recordIgnoredWithOptionalRevocation()
      return noStoreJson({ received: true, ignored: true, reason: 'stale_event' })
    }
  }

  // Acknowledge active or in-grace purchases via v1 :acknowledge when pending.
  if (
    grantsActiveAccess &&
    !isRevokedNotif &&
    sub.acknowledgementState === 'ACKNOWLEDGEMENT_STATE_PENDING'
  ) {
    const acked = await acknowledgeGoogleSubscriptionV1(
      env,
      expectedPackageName,
      expectedProductId,
      purchaseToken,
      nowMs,
    )
    if (!acked) {
      // Return 503 so Pub/Sub retries until acknowledgment succeeds.
      return noStoreJson({ error: 'google_play_acknowledge_failed' }, 503)
    }
  }

  const effectiveUpdatedAt = Math.max(eventTimeMs, existing?.provider === 'google_play' ? existing.updated_at : 0)

  const statements: D1PreparedStatement[] = [
    env.DB.prepare(
      `INSERT INTO billing_events(provider, event_id, processed_at)
       VALUES ('google_play', ?1, ?2)`,
    ).bind(messageId, nowMs),
    env.DB.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       )
       SELECT ?1, ?2, 'premium_yearly', 'google_play', ?3, ?4, ?5, ?6, NULL, NULL, ?7
       WHERE (
         ?10 = 1
         OR NOT EXISTS (
           SELECT 1 FROM revoked_google_purchases WHERE purchase_token = ?4
         )
       )
       ON CONFLICT(user_id) DO UPDATE SET
         status = excluded.status,
         plan = excluded.plan,
         provider = 'google_play',
         provider_customer_id = excluded.provider_customer_id,
         provider_subscription_id = excluded.provider_subscription_id,
         original_transaction_id = NULL,
         current_period_end = excluded.current_period_end,
         cancel_at_period_end = excluded.cancel_at_period_end,
         updated_at = CASE
           WHEN user_entitlements.provider = 'google_play'
           THEN MAX(user_entitlements.updated_at, excluded.updated_at)
           ELSE excluded.updated_at
         END
       WHERE (
         ?10 = 1
         OR NOT EXISTS (
           SELECT 1 FROM revoked_google_purchases WHERE purchase_token = excluded.provider_subscription_id
         )
       )
       AND (
         (
           (user_entitlements.provider IS NULL OR user_entitlements.provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
           AND (
             user_entitlements.status != 'active'
             OR (
               user_entitlements.current_period_end IS NOT NULL
               AND user_entitlements.current_period_end <= ?8
             )
           )
           AND (
             ?11 = 1
             OR user_entitlements.status != 'trialing'
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
           )
         )
         OR (
           user_entitlements.provider = 'trial'
           AND (
             ?11 = 1
             OR user_entitlements.status != 'trialing'
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
           )
         )
         OR (
           user_entitlements.provider IN ('apple', 'polar')
           AND NOT (
             user_entitlements.status IN ('active', 'trialing', 'past_due')
             AND user_entitlements.current_period_end IS NOT NULL
             AND user_entitlements.current_period_end > ?8
           )
         )
         OR (
           user_entitlements.provider = 'google_play'
           AND (
             ?10 = 1
             OR user_entitlements.updated_at <= excluded.updated_at
           )
           AND (
             ?9 = 0
             OR user_entitlements.status NOT IN ('active', 'past_due')
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
             OR user_entitlements.provider_subscription_id IS NULL
             OR user_entitlements.provider_subscription_id = excluded.provider_subscription_id
             OR (?12 IS NOT NULL AND user_entitlements.provider_subscription_id = ?12)
           )
         )
       )`,
    ).bind(
      userId,
      mappedStatus,
      userId,
      purchaseToken,
      periodEnd,
      cancelAtPeriodEnd ? 1 : 0,
      effectiveUpdatedAt,
      nowMs,
      isDowngrade ? 1 : 0,
      isRevokedNotif ? 1 : 0,
      grantsActiveAccess ? 1 : 0,
      linkedPurchaseToken,
    ),
  ]

  if (isRevokedNotif) {
    statements.push(
      buildRecordRevokedGoogleStatement(
        env.DB,
        purchaseToken,
        latestOrderId,
        eventTimeMs,
        'SUBSCRIPTION_REVOKED',
      ),
    )
  } else if (linkedPurchaseToken && linkedPurchaseToken !== purchaseToken && grantsActiveAccess) {
    statements.push(
      env.DB.prepare(
        `INSERT INTO revoked_google_purchases (purchase_token, revoked_order_id, revoked_at, reason)
         SELECT ?1, NULL, ?2, 'linked_purchase_superseded'
         WHERE EXISTS (
           SELECT 1 FROM user_entitlements
           WHERE user_id = ?3
             AND provider = 'google_play'
             AND provider_subscription_id = ?4
         )
         ON CONFLICT(purchase_token) DO NOTHING`,
      ).bind(linkedPurchaseToken, nowMs, userId, purchaseToken),
    )
  }

  let upsertChanges = 0
  try {
    const results = await env.DB.batch(statements)
    upsertChanges = results[1]?.meta.changes ?? 0
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
      return noStoreJson({ received: true, duplicate: true })
    }
    if (msg.includes('UNIQUE constraint failed')) {
      if (isRevokedNotif) {
        await buildRecordRevokedGoogleStatement(
          env.DB,
          purchaseToken,
          latestOrderId,
          eventTimeMs,
          'SUBSCRIPTION_REVOKED',
        )
          .run()
          .catch(() => undefined)
      }
      return noStoreJson(
        {
          error: 'google_purchase_already_linked',
          message: 'This Google Play subscription is already linked to another rem account.',
        },
        409,
      )
    }
    throw err
  }

  if (upsertChanges > 0 && !grantsActiveAccess) {
    await closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')
  }

  return noStoreJson({ received: true })
}
