import {
  decodeBase64Url,
  decodeBase64UrlToString,
  encodeBase64Url,
  isDevAuthEnabled,
  pkceS256Challenge,
  randomToken,
  sha256HexString,
  signHs256Jwt,
  timingSafeStringEqual,
  verifyHs256Jwt,
  verifyJwtAccountExists,
} from './auth'
import {
  computeEmailTrialClaimHmac,
  computeTrialClaimHmac,
  getUpgradeUrl,
  isSubscriptionRequired,
} from './entitlements'
import { cancelGooglePlaySubscriptionByToken } from './googleBilling'
import {
  BodyTooLargeError,
  InvalidContentTypeError,
  noStoreJson,
  readFormParamsWithCap,
  readJsonWithCap,
  readResponseJsonWithCap,
} from './http'
import { revokePolarSubscriptionById } from './polar'
import type {
  AppleNativeAuthRequest,
  AuthProvidersResponse,
  AuthTokenResponse,
  Env,
  LogoutRequest,
  OAuthProvider,
  TokenExchangeRequest,
  TokenRefreshRequest,
} from './types'

export { verifyJwtAccountExists }

export const ACCESS_TOKEN_TTL_SEC = 60 * 60
const REFRESH_TOKEN_TTL_MS = 90 * 24 * 60 * 60 * 1000
/** Window during which concurrent same-device retries keep sibling active tokens alive until one commits. */
export const CONCURRENT_RACE_WINDOW_MS = 60 * 1000
/** Maximum same-device retries allowed on an uncommitted superseded token before revoking the family. */
export const MAX_SUPERSEDED_RETRIES = 5
const OAUTH_STATE_TTL_SEC = 10 * 60
const OAUTH_CODE_TTL_MS = 2 * 60 * 1000
const MAX_AUTH_BODY_BYTES = 64 * 1024

const JWKS_MIN_TTL_SEC = 60
const JWKS_MAX_TTL_SEC = 3600
const JWKS_DEFAULT_TTL_SEC = 300
const JWKS_UNKNOWN_KID_COOLDOWN_MS = 30 * 1000
const OUTBOUND_FETCH_TIMEOUT_MS = 10_000
const MAX_OAUTH_RESPONSE_BYTES = 256 * 1024

const PENDING_DELETION_BATCH_SIZE = 25
const MAX_PENDING_DELETION_ATTEMPTS = 10
const BASE_DELETION_RETRY_DELAY_MS = 60 * 1000
const MAX_DELETION_RETRY_DELAY_MS = 24 * 60 * 60 * 1000

const OAUTH_STATE_COOKIE_NAME = 'rem_oauth_state'
const ENC_TOKEN_PREFIX_V1 = 'enc:v1:'
const ENC_TOKEN_PREFIX_V2 = 'enc:v2:'

const ALLOWED_IDP_ERRORS = new Set([
  'access_denied',
  'temporarily_unavailable',
  'invalid_request',
  'unauthorized_client',
  'unsupported_response_type',
  'invalid_scope',
  'server_error',
  'user_cancelled_authorize',
])

const DEFAULT_GOOGLE_AUTH_URL = 'https://accounts.google.com/o/oauth2/v2/auth'
const DEFAULT_GOOGLE_TOKEN_URL = 'https://oauth2.googleapis.com/token'
const DEFAULT_GOOGLE_JWKS_URL = 'https://www.googleapis.com/oauth2/v3/certs'

const DEFAULT_APPLE_AUTH_URL = 'https://appleid.apple.com/auth/authorize'
const DEFAULT_APPLE_TOKEN_URL = 'https://appleid.apple.com/auth/token'
const DEFAULT_APPLE_JWKS_URL = 'https://appleid.apple.com/auth/keys'
const DEFAULT_APPLE_REVOKE_URL = 'https://appleid.apple.com/auth/revoke'

const PKCE_CHALLENGE_RE = /^[A-Za-z0-9_-]{43,128}$/
const PKCE_VERIFIER_RE = /^[A-Za-z0-9._~-]{43,128}$/
const TEXT_ENCODER = new TextEncoder()
const TEXT_DECODER = new TextDecoder('utf-8', { fatal: true, ignoreBOM: false })

type EmailVerificationState = 'verified' | 'explicitly_unverified' | 'omitted'

interface StoredAppleRefreshToken {
  providerSub: string
  token: string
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

const jwksCache = new Map<string, JwksCacheEntry>()
const jwksInFlight = new Map<string, Promise<{ keys: JwkKey[]; ttlSec: number }>>()

export function resetJwksCache(): void {
  jwksCache.clear()
  jwksInFlight.clear()
}

function getJwtSecret(env: Env): string {
  return env.JWT_SECRET?.trim() ?? ''
}

function isSchemaMissingError(err: unknown): boolean {
  const message = err instanceof Error ? err.message : String(err ?? '')
  return message.includes('no such table') || message.includes('no such column')
}

export function isGoogleConfigured(env: Env): boolean {
  return Boolean(
    env.DB &&
      getJwtSecret(env) &&
      env.GOOGLE_CLIENT_ID &&
      env.GOOGLE_CLIENT_SECRET,
  )
}

export function isAppleConfigured(env: Env): boolean {
  return Boolean(
    env.DB &&
      getJwtSecret(env) &&
      env.APPLE_CLIENT_ID &&
      env.APPLE_TEAM_ID &&
      env.APPLE_KEY_ID &&
      env.APPLE_PRIVATE_KEY,
  )
}

function getAppleNativeClientId(env: Env): string | null {
  const explicit = env.APPLE_IOS_CLIENT_ID?.trim()
  if (explicit) return explicit
  const bundle = env.APPLE_BUNDLE_ID?.trim()
  if (bundle) return bundle
  const web = env.APPLE_CLIENT_ID?.trim()
  return web || null
}

function canSignAppleClientSecret(env: Env): boolean {
  return Boolean(env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY)
}

function resolveOAuthUrl(override: string | undefined, defaultUrl: string, env: Env): string {
  const trimmed = override?.trim()
  if (!trimmed || trimmed === defaultUrl) return defaultUrl
  if (env.ALLOW_UNSAFE_TEST_OVERRIDES?.trim().toLowerCase() === 'true') {
    return trimmed
  }
  throw new Error('unsafe_oauth_url_override')
}

export function getAuthProviders(env: Env): AuthProvidersResponse {
  return {
    google: isGoogleConfigured(env),
    apple: isAppleConfigured(env),
    devToken: isDevAuthEnabled(env),
    subscriptionRequired: isSubscriptionRequired(env),
    upgradeUrl: getUpgradeUrl(env),
  }
}

export function isAllowedClientRedirectUri(raw: string, requestOrigin?: string): boolean {
  if (raw === 'rem://auth/callback' || raw === 'rem://auth/callback/') return true
  let url: URL
  try {
    url = new URL(raw)
  } catch {
    return false
  }
  if (url.username || url.password || url.search || url.hash) return false

  // Same-origin web PKCE callback for /premium and /cloud (used for web trial & billing).
  if (
    requestOrigin &&
    url.origin === requestOrigin &&
    (url.pathname === '/premium' ||
      url.pathname === '/premium/' ||
      url.pathname === '/cloud' ||
      url.pathname === '/cloud/')
  ) {
    return true
  }

  if (url.protocol !== 'http:') return false
  if (url.hostname !== '127.0.0.1') return false
  if (url.pathname !== '/auth/callback') return false
  const port = Number.parseInt(url.port, 10)
  return Number.isInteger(port) && port >= 1024 && port <= 65535
}

async function readAuthJson<T>(
  request: Request,
): Promise<{ ok: true; body: T } | { ok: false; response: Response }> {
  try {
    const body = await readJsonWithCap<T>(request, MAX_AUTH_BODY_BYTES)
    return { ok: true, body }
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return { ok: false, response: noStoreJson({ error: 'payload_too_large' }, 413) }
    }
    return { ok: false, response: noStoreJson({ error: 'invalid_json' }, 400) }
  }
}

async function bestEffortCloseWebSockets(
  env: Env,
  userId: string,
  reason: string,
  familyId?: string,
): Promise<void> {
  if (!env.USER_SYNC) return
  try {
    const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(userId)) as unknown as {
      closeWebSockets?: (reason?: string, familyId?: string) => Promise<number>
    }
    if (typeof stub.closeWebSockets === 'function') {
      if (familyId !== undefined) {
        await stub.closeWebSockets(reason, familyId)
      } else {
        await stub.closeWebSockets(reason)
      }
    }
  } catch {
    // Best-effort revocation of active WebSockets.
  }
}

function signAccessJwt(
  userId: string,
  familyId: string,
  nowSec: number,
  jwtSecret: string,
): Promise<string> {
  return signHs256Jwt(
    {
      sub: userId,
      typ: 'access',
      fam: familyId,
      jti: randomToken(12),
      iat: nowSec,
      exp: nowSec + ACCESS_TOKEN_TTL_SEC,
    },
    jwtSecret,
  )
}

function extractVerifiedOidcEmail(claims: Record<string, unknown>): {
  email: string | null
  emailState: EmailVerificationState
} {
  if (claims.email_verified === true || claims.email_verified === 'true') {
    if (typeof claims.email === 'string' && claims.email.trim().length > 0) {
      return { email: claims.email.trim(), emailState: 'verified' }
    }
    return { email: null, emailState: 'omitted' }
  }
  if (claims.email_verified === false || claims.email_verified === 'false') {
    return { email: null, emailState: 'explicitly_unverified' }
  }
  return { email: null, emailState: 'omitted' }
}

function getCookieValue(request: Request, name: string): string | null {
  const header = request.headers.get('Cookie')
  if (!header) return null
  for (const part of header.split(';')) {
    const eqIdx = part.indexOf('=')
    if (eqIdx === -1) continue
    const k = part.slice(0, eqIdx).trim()
    if (k === name) {
      return part.slice(eqIdx + 1).trim()
    }
  }
  return null
}

function buildOAuthStateCookie(
  stateId: string,
  provider: OAuthProvider,
  isHttps: boolean,
): string {
  // Apple uses cross-site `response_mode=form_post`, which requires `SameSite=None; Secure` on HTTPS
  // for browsers that permit third-party cookies; Google uses top-level GET (`SameSite=Lax`).
  const sameSite = provider === 'apple' && isHttps ? 'None' : 'Lax'
  const securePart = isHttps ? '; Secure' : ''
  return `${OAUTH_STATE_COOKIE_NAME}=${stateId}; HttpOnly; Path=/v1/auth/; Max-Age=${OAUTH_STATE_TTL_SEC}; SameSite=${sameSite}${securePart}`
}

function buildClearOAuthStateCookie(provider: OAuthProvider, isHttps: boolean): string {
  const sameSite = provider === 'apple' && isHttps ? 'None' : 'Lax'
  const securePart = isHttps ? '; Secure' : ''
  return `${OAUTH_STATE_COOKIE_NAME}=; HttpOnly; Path=/v1/auth/; Max-Age=0; SameSite=${sameSite}${securePart}`
}

function redirectToClient(
  redirectUri: string,
  params: Record<string, string | undefined>,
  extraHeaders?: Record<string, string>,
): Response {
  const url = new URL(redirectUri)
  for (const [k, v] of Object.entries(params)) {
    if (v !== undefined && v.length > 0) {
      url.searchParams.set(k, v)
    }
  }
  return new Response(null, {
    status: 302,
    headers: {
      Location: url.toString(),
      'Cache-Control': 'no-store',
      Pragma: 'no-cache',
      ...extraHeaders,
    },
  })
}

function parseProvider(raw: string): OAuthProvider | null {
  if (raw === 'google' || raw === 'apple') return raw
  return null
}

function serverCallbackUrl(requestUrl: URL, provider: OAuthProvider): string {
  return `${requestUrl.origin}/v1/auth/${provider}/callback`
}

async function deriveTokenAesKeyV1(secret: string): Promise<CryptoKey> {
  const keyMaterial = await crypto.subtle.digest(
    'SHA-256',
    TEXT_ENCODER.encode(`rem:apple-refresh-token:v1:${secret}`),
  )
  return crypto.subtle.importKey('raw', keyMaterial, { name: 'AES-GCM' }, false, ['decrypt'])
}

async function deriveTokenAesKeyV2(secret: string): Promise<CryptoKey> {
  const baseKey = await crypto.subtle.importKey(
    'raw',
    TEXT_ENCODER.encode(secret),
    'HKDF',
    false,
    ['deriveKey'],
  )
  return crypto.subtle.deriveKey(
    {
      name: 'HKDF',
      hash: 'SHA-256',
      salt: TEXT_ENCODER.encode('rem:apple-refresh-token:salt:v2'),
      info: TEXT_ENCODER.encode('rem:apple-refresh-token:aes-256-gcm:v2'),
    },
    baseKey,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt', 'decrypt'],
  )
}

function getTokenDecryptionSecrets(env: Env): string[] {
  return [
    env.APPLE_TOKEN_ENCRYPTION_KEY?.trim(),
    env.APPLE_TOKEN_ENCRYPTION_KEY_PREV?.trim(),
    env.JWT_SECRET?.trim(),
  ].filter((s, idx, arr): s is string => Boolean(s && s.length > 0 && arr.indexOf(s) === idx))
}

function parseIvAndCiphertext(body: string): { iv: Uint8Array; ct: Uint8Array } | null {
  const colonIdx = body.indexOf(':')
  if (colonIdx === -1) return null
  const ivB64 = body.slice(0, colonIdx)
  const ctB64 = body.slice(colonIdx + 1)
  if (!ivB64 || !ctB64 || ctB64.includes(':')) return null
  let iv: Uint8Array
  let ct: Uint8Array
  try {
    iv = decodeBase64Url(ivB64)
    ct = decodeBase64Url(ctB64)
  } catch {
    return null
  }
  // AES-GCM requires a 12-byte nonce and at least a 16-byte authentication tag.
  if (iv.byteLength !== 12 || ct.byteLength < 16) return null
  return { iv, ct }
}

async function encryptProviderRefreshToken(
  env: Env,
  plaintext: string,
  provider: OAuthProvider,
  providerSub: string,
): Promise<string> {
  const secret = env.APPLE_TOKEN_ENCRYPTION_KEY?.trim() || getJwtSecret(env)
  if (!secret) {
    throw new Error('missing_token_encryption_key')
  }
  const key = await deriveTokenAesKeyV2(secret)
  const iv = new Uint8Array(12)
  crypto.getRandomValues(iv)
  const additionalData = TEXT_ENCODER.encode(`${provider}:${providerSub}`)
  const ct = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv, additionalData },
    key,
    TEXT_ENCODER.encode(plaintext),
  )
  return `${ENC_TOKEN_PREFIX_V2}${encodeBase64Url(iv)}:${encodeBase64Url(new Uint8Array(ct))}`
}

async function decryptProviderRefreshToken(
  env: Env,
  stored: string,
  aad?: string,
): Promise<string | null> {
  if (stored.startsWith(ENC_TOKEN_PREFIX_V2)) {
    if (!aad) {
      console.error('[oauth] missing AAD while decrypting enc:v2 provider_refresh_token')
      return null
    }
    const parsed = parseIvAndCiphertext(stored.slice(ENC_TOKEN_PREFIX_V2.length))
    if (!parsed) return null
    const additionalData = TEXT_ENCODER.encode(aad)
    for (const secret of getTokenDecryptionSecrets(env)) {
      try {
        const key = await deriveTokenAesKeyV2(secret)
        const pt = await crypto.subtle.decrypt(
          { name: 'AES-GCM', iv: parsed.iv, additionalData },
          key,
          parsed.ct,
        )
        return TEXT_DECODER.decode(pt)
      } catch {
        // Try next fallback key if available.
      }
    }
    console.error('[oauth] failed to decrypt stored enc:v2 provider_refresh_token')
    return null
  }

  if (stored.startsWith(ENC_TOKEN_PREFIX_V1)) {
    const parsed = parseIvAndCiphertext(stored.slice(ENC_TOKEN_PREFIX_V1.length))
    if (!parsed) return null
    for (const secret of getTokenDecryptionSecrets(env)) {
      try {
        const key = await deriveTokenAesKeyV1(secret)
        const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: parsed.iv }, key, parsed.ct)
        return TEXT_DECODER.decode(pt)
      } catch {
        // Try next fallback key if available.
      }
    }
    console.error('[oauth] failed to decrypt stored enc:v1 provider_refresh_token')
    return null
  }

  // Backwards-compatible fallback for legacy plaintext rows created before encryption at rest.
  return stored
}

export async function handleOAuthStart(
  request: Request,
  env: Env,
  rawProvider: string,
): Promise<Response> {
  const provider = parseProvider(rawProvider)
  if (!provider) {
    return noStoreJson({ error: 'unsupported_provider' }, 404)
  }
  if (provider === 'google' && !isGoogleConfigured(env)) {
    return noStoreJson({ error: 'provider_not_configured' }, 503)
  }
  if (provider === 'apple' && !isAppleConfigured(env)) {
    return noStoreJson({ error: 'provider_not_configured' }, 503)
  }

  const url = new URL(request.url)
  const redirectUri = url.searchParams.get('redirect_uri') ?? ''
  const codeChallenge = url.searchParams.get('code_challenge') ?? ''
  const method = url.searchParams.get('code_challenge_method') ?? 'S256'
  const clientState = (url.searchParams.get('state') ?? '').trim()

  if (!isAllowedClientRedirectUri(redirectUri, url.origin)) {
    return noStoreJson({ error: 'invalid_redirect_uri' }, 400)
  }
  if (method !== 'S256' || !PKCE_CHALLENGE_RE.test(codeChallenge)) {
    return noStoreJson({ error: 'invalid_pkce_challenge' }, 400)
  }
  if (clientState.length === 0 || clientState.length > 256) {
    return noStoreJson({ error: 'invalid_state' }, 400)
  }

  let baseAuthUrl: string
  try {
    baseAuthUrl =
      provider === 'google'
        ? resolveOAuthUrl(env.GOOGLE_AUTH_URL, DEFAULT_GOOGLE_AUTH_URL, env)
        : resolveOAuthUrl(env.APPLE_AUTH_URL, DEFAULT_APPLE_AUTH_URL, env)
  } catch (err) {
    console.error('[oauth] invalid auth URL configuration:', err)
    return noStoreJson({ error: 'provider_not_configured' }, 503)
  }

  const nonce = randomToken(16)
  const stateId = randomToken(24)
  const nowMs = Date.now()
  const nowSec = Math.floor(nowMs / 1000)

  await env.DB!.prepare(
    'INSERT INTO oauth_states(state_id, created_at, expires_at) VALUES (?1, ?2, ?3)',
  )
    .bind(stateId, nowMs, nowMs + OAUTH_STATE_TTL_SEC * 1000)
    .run()

  const stateToken = await signHs256Jwt(
    {
      typ: 'oauth_state',
      jti: stateId,
      provider,
      redirectUri,
      codeChallenge,
      nonce,
      clientState,
      exp: nowSec + OAUTH_STATE_TTL_SEC,
    },
    getJwtSecret(env),
  )

  const callbackUrl = serverCallbackUrl(url, provider)
  const isHttps = url.protocol === 'https:'
  const stateCookie = buildOAuthStateCookie(stateId, provider, isHttps)

  if (provider === 'google') {
    const authUrl = new URL(baseAuthUrl)
    authUrl.searchParams.set('client_id', env.GOOGLE_CLIENT_ID!)
    authUrl.searchParams.set('redirect_uri', callbackUrl)
    authUrl.searchParams.set('response_type', 'code')
    authUrl.searchParams.set('scope', 'openid email')
    authUrl.searchParams.set('state', stateToken)
    authUrl.searchParams.set('nonce', nonce)
    authUrl.searchParams.set('prompt', 'select_account')
    return new Response(null, {
      status: 302,
      headers: {
        Location: authUrl.toString(),
        'Cache-Control': 'no-store',
        Pragma: 'no-cache',
        'Set-Cookie': stateCookie,
      },
    })
  }

  const authUrl = new URL(baseAuthUrl)
  authUrl.searchParams.set('client_id', env.APPLE_CLIENT_ID!)
  authUrl.searchParams.set('redirect_uri', callbackUrl)
  authUrl.searchParams.set('response_type', 'code')
  authUrl.searchParams.set('response_mode', 'form_post')
  authUrl.searchParams.set('scope', 'name email')
  authUrl.searchParams.set('state', stateToken)
  authUrl.searchParams.set('nonce', nonce)
  return new Response(null, {
    status: 302,
    headers: {
      Location: authUrl.toString(),
      'Cache-Control': 'no-store',
      Pragma: 'no-cache',
      'Set-Cookie': stateCookie,
    },
  })
}

export async function handleOAuthCallback(
  request: Request,
  env: Env,
  rawProvider: string,
): Promise<Response> {
  const provider = parseProvider(rawProvider)
  if (!provider) {
    return noStoreJson({ error: 'unsupported_provider' }, 404)
  }
  const jwtSecret = getJwtSecret(env)
  if (!env.DB || !jwtSecret) {
    return noStoreJson({ error: 'auth_not_configured' }, 503)
  }

  const url = new URL(request.url)
  const isHttps = url.protocol === 'https:'
  const clearCookieHeader = { 'Set-Cookie': buildClearOAuthStateCookie(provider, isHttps) }
  let code = ''
  let state = ''
  let idpError = ''

  if (request.method === 'POST') {
    let form: URLSearchParams
    try {
      form = await readFormParamsWithCap(request, MAX_AUTH_BODY_BYTES)
    } catch (err) {
      if (err instanceof BodyTooLargeError) {
        return noStoreJson({ error: 'payload_too_large' }, 413)
      }
      if (err instanceof InvalidContentTypeError) {
        return noStoreJson({ error: 'invalid_content_type' }, 400)
      }
      return noStoreJson({ error: 'invalid_request' }, 400)
    }
    code = form.get('code') ?? ''
    state = form.get('state') ?? ''
    idpError = form.get('error') ?? ''
  } else {
    code = url.searchParams.get('code') ?? ''
    state = url.searchParams.get('state') ?? ''
    idpError = url.searchParams.get('error') ?? ''
  }

  const statePayload = state ? await verifyHs256Jwt(state, jwtSecret) : null
  if (
    !statePayload ||
    statePayload.typ !== 'oauth_state' ||
    typeof statePayload.jti !== 'string' ||
    statePayload.jti.length === 0 ||
    statePayload.provider !== provider ||
    typeof statePayload.redirectUri !== 'string' ||
    !isAllowedClientRedirectUri(statePayload.redirectUri, url.origin) ||
    typeof statePayload.codeChallenge !== 'string' ||
    typeof statePayload.nonce !== 'string' ||
    typeof statePayload.clientState !== 'string' ||
    statePayload.clientState.length === 0
  ) {
    // Do NOT clear `rem_oauth_state` here so a forged/stray callback cannot abort an in-flight login.
    return noStoreJson({ error: 'invalid_oauth_state' }, 400)
  }

  // Browser cookie binding against login CSRF:
  // - Google uses top-level GET redirects where browsers always deliver the `SameSite=Lax` cookie,
  //   so require an exact `rem_oauth_state` cookie match.
  // - Apple uses cross-site `response_mode=form_post` where strict third-party cookie blocking may
  //   omit `SameSite=None` cookies; enforce exact match whenever the cookie is present, while
  //   single-use D1 `oauth_states` + mandatory PKCE S256 + client `state` guard cookie-less posts.
  const stateCookie = getCookieValue(request, OAUTH_STATE_COOKIE_NAME)
  if (provider === 'google') {
    if (stateCookie === null || !timingSafeStringEqual(stateCookie, statePayload.jti)) {
      return noStoreJson({ error: 'invalid_oauth_state' }, 400)
    }
  } else if (stateCookie !== null && !timingSafeStringEqual(stateCookie, statePayload.jti)) {
    return noStoreJson({ error: 'invalid_oauth_state' }, 400)
  }

  // Atomically consume the single-use OAuth state transaction in D1 before any IdP token calls.
  const consumed = await env.DB.prepare(
    'DELETE FROM oauth_states WHERE state_id = ?1 AND expires_at > ?2 RETURNING state_id',
  )
    .bind(statePayload.jti, Date.now())
    .first<{ state_id: string }>()
  if (!consumed) {
    return noStoreJson({ error: 'invalid_oauth_state' }, 400)
  }

  const clientRedirectUri = statePayload.redirectUri
  const clientState = statePayload.clientState

  if (idpError) {
    const sanitizedError = ALLOWED_IDP_ERRORS.has(idpError) ? idpError : 'provider_error'
    return redirectToClient(
      clientRedirectUri,
      { error: sanitizedError, state: clientState },
      clearCookieHeader,
    )
  }
  if (!code) {
    return redirectToClient(
      clientRedirectUri,
      { error: 'missing_code', state: clientState },
      clearCookieHeader,
    )
  }

  const callbackUrl = serverCallbackUrl(url, provider)
  let identity: {
    sub: string
    email: string | null
    emailState: EmailVerificationState
    refreshToken?: string | null
  }
  try {
    identity =
      provider === 'google'
        ? await exchangeGoogleCode(env, code, callbackUrl, statePayload.nonce)
        : await exchangeAppleCode(env, code, callbackUrl, statePayload.nonce)
  } catch (err) {
    console.error(`[oauth] ${provider} callback code exchange failed:`, err)
    return redirectToClient(
      clientRedirectUri,
      { error: 'oauth_failed', state: clientState },
      clearCookieHeader,
    )
  }

  const now = Date.now()
  const userId = await upsertOAuthUser(
    env,
    provider,
    identity.sub,
    identity.email,
    identity.emailState,
    now,
    identity.refreshToken ?? null,
  )

  const oneTimeCode = `rem_code_${randomToken(32)}`
  const codeHash = await sha256HexString(oneTimeCode)
  await env.DB.prepare(
    `INSERT INTO oauth_codes(
       code_hash, user_id, provider, email, code_challenge, redirect_uri, expires_at, created_at
     ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)`,
  )
    .bind(
      codeHash,
      userId,
      provider,
      identity.email,
      statePayload.codeChallenge,
      clientRedirectUri,
      now + OAUTH_CODE_TTL_MS,
      now,
    )
    .run()

  return redirectToClient(
    clientRedirectUri,
    { code: oneTimeCode, state: clientState },
    clearCookieHeader,
  )
}

export async function handleTokenExchange(request: Request, env: Env): Promise<Response> {
  const jwtSecret = getJwtSecret(env)
  if (!env.DB || !jwtSecret) {
    return noStoreJson({ error: 'auth_not_configured' }, 503)
  }

  const parsed = await readAuthJson<TokenExchangeRequest>(request)
  if (!parsed.ok) return parsed.response
  const body = parsed.body

  const requestOrigin = new URL(request.url).origin
  if (
    !body ||
    typeof body.code !== 'string' ||
    body.code.length === 0 ||
    typeof body.codeVerifier !== 'string' ||
    !PKCE_VERIFIER_RE.test(body.codeVerifier) ||
    typeof body.redirectUri !== 'string' ||
    !isAllowedClientRedirectUri(body.redirectUri, requestOrigin)
  ) {
    return noStoreJson({ error: 'invalid_request' }, 400)
  }

  const codeHash = await sha256HexString(body.code)
  const row = await env.DB.prepare(
    `SELECT code_hash, user_id, provider, email, code_challenge, redirect_uri, expires_at
     FROM oauth_codes WHERE code_hash = ?1`,
  )
    .bind(codeHash)
    .first<{
      code_hash: string
      user_id: string
      provider: string
      email: string | null
      code_challenge: string
      redirect_uri: string
      expires_at: number
    }>()

  if (!row) {
    return noStoreJson({ error: 'invalid_code' }, 401)
  }

  const deleted = await env.DB.prepare('DELETE FROM oauth_codes WHERE code_hash = ?1')
    .bind(codeHash)
    .run()
  if ((deleted.meta.changes ?? 0) !== 1) {
    return noStoreJson({ error: 'invalid_code' }, 401)
  }

  const now = Date.now()
  if (row.expires_at <= now) {
    return noStoreJson({ error: 'code_expired' }, 401)
  }
  if (row.redirect_uri !== body.redirectUri) {
    return noStoreJson({ error: 'redirect_uri_mismatch' }, 401)
  }

  const computedChallenge = await pkceS256Challenge(body.codeVerifier)
  if (!timingSafeStringEqual(computedChallenge, row.code_challenge)) {
    return noStoreJson({ error: 'invalid_pkce_verifier' }, 401)
  }

  const deviceId = normalizeDeviceId(body.deviceId)
  const familyId = `fam_${randomToken(16)}`
  const tokens = await issueSessionTokens(
    env.DB,
    jwtSecret,
    row.user_id,
    familyId,
    deviceId,
    now,
  )

  const response: AuthTokenResponse = {
    accessToken: tokens.accessToken,
    expiresIn: ACCESS_TOKEN_TTL_SEC,
    refreshToken: tokens.refreshToken,
    account: {
      id: row.user_id,
      email: row.email,
      provider: row.provider,
    },
  }
  return noStoreJson(response)
}

export async function handleAppleNativeAuth(request: Request, env: Env): Promise<Response> {
  const jwtSecret = getJwtSecret(env)
  if (!env.DB || !jwtSecret) {
    return noStoreJson({ error: 'auth_not_configured' }, 503)
  }
  const nativeClientId = getAppleNativeClientId(env)
  if (!nativeClientId) {
    return noStoreJson({ error: 'provider_not_configured' }, 503)
  }

  const parsed = await readAuthJson<AppleNativeAuthRequest>(request)
  if (!parsed.ok) return parsed.response
  const body = parsed.body

  const identityToken = typeof body?.identityToken === 'string' ? body.identityToken.trim() : ''
  const rawNonce = typeof body?.nonce === 'string' ? body.nonce.trim() : ''
  if (!identityToken || rawNonce.length < 16 || rawNonce.length > 256) {
    return noStoreJson({ error: 'invalid_request' }, 400)
  }

  let appleJwksUrl: string
  try {
    appleJwksUrl = resolveOAuthUrl(env.APPLE_JWKS_URL, DEFAULT_APPLE_JWKS_URL, env)
  } catch (err) {
    console.error('[oauth] invalid apple JWKS URL configuration:', err)
    return noStoreJson({ error: 'provider_not_configured' }, 503)
  }

  const expectedNonce = await sha256HexString(rawNonce)
  let claims: Record<string, unknown>
  try {
    claims = await verifyOidcIdToken({
      idToken: identityToken,
      jwksUrl: appleJwksUrl,
      allowedIssuers: ['https://appleid.apple.com'],
      expectedAudience: nativeClientId,
      expectedNonce,
    })
  } catch (err) {
    console.error('[oauth] apple native identityToken verification failed:', err)
    return noStoreJson({ error: 'invalid_identity_token' }, 401)
  }

  // Single-use replay protection for native Apple sign-in keyed on canonical verified (sub, nonce)
  // rather than raw JWT encoding so base64url/ECDSA signature malleability cannot bypass replay checks.
  const sub = String(claims.sub)
  const replayKeyHash = await sha256HexString(`apple_native:${sub}:${expectedNonce}`)
  const tokenExpiresAtMs = Math.ceil(Number(claims.exp)) * 1000
  const consumeRes = await env.DB.prepare(
    'INSERT OR IGNORE INTO consumed_apple_tokens(token_hash, expires_at) VALUES (?1, ?2)',
  )
    .bind(replayKeyHash, tokenExpiresAtMs)
    .run()
  if ((consumeRes.meta.changes ?? 0) !== 1) {
    return noStoreJson({ error: 'token_replayed' }, 401)
  }

  const { email, emailState } = extractVerifiedOidcEmail(claims)

  // Exchange native authorizationCode (when provided) to capture Apple's refresh_token
  // for Guideline 5.1.1(v) token revocation during DELETE /v1/account.
  // Verify the returned id_token cryptographically and bind its `sub` to `claims.sub`.
  let refreshToken: string | null = null
  const authCode =
    typeof body.authorizationCode === 'string' ? body.authorizationCode.trim() : ''
  if (authCode.length > 0 && canSignAppleClientSecret(env)) {
    try {
      const appleTokenUrl = resolveOAuthUrl(env.APPLE_TOKEN_URL, DEFAULT_APPLE_TOKEN_URL, env)
      const clientSecret = await signAppleClientSecret(env, nativeClientId)
      const form = new URLSearchParams({
        code: authCode,
        client_id: nativeClientId,
        client_secret: clientSecret,
        grant_type: 'authorization_code',
      })
      const resp = await fetch(appleTokenUrl, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: form.toString(),
        signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
      })
      if (resp.ok) {
        const data = await readResponseJsonWithCap<{ id_token?: unknown; refresh_token?: unknown }>(
          resp,
          MAX_OAUTH_RESPONSE_BYTES,
        )
        if (
          typeof data.id_token === 'string' &&
          data.id_token.length > 0 &&
          typeof data.refresh_token === 'string' &&
          data.refresh_token.length > 0
        ) {
          const exchangedClaims = await verifyOidcIdToken({
            idToken: data.id_token,
            jwksUrl: appleJwksUrl,
            allowedIssuers: ['https://appleid.apple.com'],
            expectedAudience: nativeClientId,
            requireNonce: false,
            bypassUnknownKidCooldown: true,
          })
          if (String(exchangedClaims.sub) === sub) {
            refreshToken = data.refresh_token
          } else {
            console.error('[oauth] apple native authorizationCode id_token sub mismatch')
          }
        }
      } else {
        await resp.body?.cancel().catch(() => {})
      }
    } catch (err) {
      // Identity token is already cryptographically verified; don't fail sign-in on transient token fetch error.
      console.error('[oauth] apple native authorizationCode exchange failed:', err)
    }
  }

  const now = Date.now()
  const userId = await upsertOAuthUser(env, 'apple', sub, email, emailState, now, refreshToken)
  const deviceId = normalizeDeviceId(body.deviceId)
  const familyId = `fam_${randomToken(16)}`
  const tokens = await issueSessionTokens(
    env.DB,
    jwtSecret,
    userId,
    familyId,
    deviceId,
    now,
  )

  const response: AuthTokenResponse = {
    accessToken: tokens.accessToken,
    expiresIn: ACCESS_TOKEN_TTL_SEC,
    refreshToken: tokens.refreshToken,
    account: {
      id: userId,
      email,
      provider: 'apple',
    },
  }
  return noStoreJson(response)
}

interface RefreshTokenRow {
  token_hash: string
  family_id: string
  user_id: string
  device_id: string
  expires_at: number
  revoked_at: number | null
  superseded_at: number | null
  superseded_by: string | null
  retry_count: number
}

export async function handleTokenRefresh(request: Request, env: Env): Promise<Response> {
  const jwtSecret = getJwtSecret(env)
  if (!env.DB || !jwtSecret) {
    return noStoreJson({ error: 'auth_not_configured' }, 503)
  }

  const parsed = await readAuthJson<TokenRefreshRequest>(request)
  if (!parsed.ok) return parsed.response
  const body = parsed.body
  if (!body || typeof body.refreshToken !== 'string' || body.refreshToken.length === 0) {
    return noStoreJson({ error: 'invalid_request' }, 400)
  }

  const tokenHash = await sha256HexString(body.refreshToken)
  const row = await env.DB.prepare(
    `SELECT token_hash, family_id, user_id, device_id, expires_at, revoked_at, superseded_at, superseded_by, retry_count
     FROM refresh_tokens WHERE token_hash = ?1`,
  )
    .bind(tokenHash)
    .first<RefreshTokenRow>()

  if (!row) {
    return noStoreJson({ error: 'invalid_refresh_token' }, 401)
  }

  const now = Date.now()
  if (row.expires_at <= now) {
    return noStoreJson({ error: 'refresh_token_expired' }, 401)
  }

  const user = await env.DB.prepare('SELECT id, email FROM users WHERE id = ?1')
    .bind(row.user_id)
    .first<{ id: string; email: string | null }>()
  if (!user) {
    return noStoreJson({ error: 'account_not_found' }, 401)
  }
  const identity = await env.DB.prepare(
    'SELECT provider FROM auth_identities WHERE user_id = ?1 ORDER BY created_at ASC LIMIT 1',
  )
    .bind(row.user_id)
    .first<{ provider: string }>()

  const hasCallerDeviceId = typeof body.deviceId === 'string' && body.deviceId.trim().length > 0
  const callerDeviceId = hasCallerDeviceId ? normalizeDeviceId(body.deviceId) : null
  // Keep `device_id` immutable once bound to a non-'unknown' device so a token family
  // cannot be rebound or downgraded to 'unknown' on normal refresh rotation.
  const deviceId =
    row.device_id !== 'unknown'
      ? row.device_id
      : callerDeviceId && callerDeviceId !== 'unknown'
        ? callerDeviceId
        : 'unknown'
  const account = {
    id: user.id,
    email: user.email,
    provider: identity?.provider ?? 'unknown',
  }

  const revokeFamilyAndRespondReused = async (
    familyId: string,
    userId: string,
    revokeNow: number,
  ): Promise<Response> => {
    await env.DB!.prepare(
      'UPDATE refresh_tokens SET revoked_at = ?1 WHERE family_id = ?2 AND revoked_at IS NULL',
    )
      .bind(revokeNow, familyId)
      .run()
    await bestEffortCloseWebSockets(env, userId, 'session_revoked', familyId)
    return noStoreJson({ error: 'refresh_token_reused' }, 401)
  }

  const respondSupersededOrRevoked = async (
    targetRow: RefreshTokenRow,
    attemptNow: number,
  ): Promise<Response> => {
    if (targetRow.revoked_at !== null) {
      return revokeFamilyAndRespondReused(targetRow.family_id, targetRow.user_id, attemptNow)
    }
    if (targetRow.superseded_at !== null) {
      const retry = await retrySupersededTokenAtomically(
        env.DB!,
        jwtSecret,
        targetRow,
        callerDeviceId,
        attemptNow,
      )
      if (retry.status === 'issued') {
        const response: AuthTokenResponse = {
          accessToken: retry.accessToken,
          expiresIn: ACCESS_TOKEN_TTL_SEC,
          refreshToken: retry.refreshToken,
          account,
        }
        return noStoreJson(response)
      }
      return revokeFamilyAndRespondReused(targetRow.family_id, targetRow.user_id, attemptNow)
    }
    return revokeFamilyAndRespondReused(targetRow.family_id, targetRow.user_id, attemptNow)
  }

  if (row.revoked_at !== null || row.superseded_at !== null) {
    return respondSupersededOrRevoked(row, now)
  }

  // If a session is already bound to a specific device and a different device presents its
  // active refresh token, immediately treat it as token theft and revoke that family.
  if (
    row.device_id !== 'unknown' &&
    callerDeviceId !== null &&
    callerDeviceId !== 'unknown' &&
    callerDeviceId !== row.device_id
  ) {
    return revokeFamilyAndRespondReused(row.family_id, row.user_id, now)
  }

  const rotated = await rotateActiveTokenAtomically(
    env.DB,
    jwtSecret,
    tokenHash,
    row.user_id,
    row.family_id,
    deviceId,
    now,
  )
  if (!rotated) {
    // Another request superseded or revoked this token concurrently; re-read and dispatch.
    const retryNow = Date.now()
    const refreshedRow = await env.DB.prepare(
      `SELECT token_hash, family_id, user_id, device_id, expires_at, revoked_at, superseded_at, superseded_by, retry_count
       FROM refresh_tokens WHERE token_hash = ?1`,
    )
      .bind(tokenHash)
      .first<RefreshTokenRow>()
    if (!refreshedRow) {
      return revokeFamilyAndRespondReused(row.family_id, row.user_id, retryNow)
    }
    if (refreshedRow.expires_at <= retryNow) {
      return noStoreJson({ error: 'refresh_token_expired' }, 401)
    }
    return respondSupersededOrRevoked(refreshedRow, retryNow)
  }

  const response: AuthTokenResponse = {
    accessToken: rotated.accessToken,
    expiresIn: ACCESS_TOKEN_TTL_SEC,
    refreshToken: rotated.refreshToken,
    account,
  }
  return noStoreJson(response)
}

type SupersededRetryResult =
  | { status: 'issued'; accessToken: string; refreshToken: string }
  | { status: 'reused' }

async function retrySupersededTokenAtomically(
  db: D1Database,
  jwtSecret: string,
  row: RefreshTokenRow,
  callerDeviceId: string | null,
  nowMs: number,
): Promise<SupersededRetryResult> {
  if (row.revoked_at !== null || row.superseded_at === null || row.expires_at <= nowMs) {
    return { status: 'reused' }
  }
  if (!callerDeviceId || callerDeviceId === 'unknown' || row.device_id === 'unknown') {
    return { status: 'reused' }
  }
  if (callerDeviceId !== row.device_id) {
    return { status: 'reused' }
  }
  if (row.retry_count >= MAX_SUPERSEDED_RETRIES) {
    return { status: 'reused' }
  }

  const nowSec = Math.floor(nowMs / 1000)
  const accessToken = await signAccessJwt(row.user_id, row.family_id, nowSec, jwtSecret)

  const refreshToken = `rem_rt_${randomToken(32)}`
  const newHash = await sha256HexString(refreshToken)
  const raceCutoffMs = nowMs - CONCURRENT_RACE_WINDOW_MS

  // Atomically mint a replacement active token for an uncommitted superseded predecessor using
  // CAS on `superseded_by = newHash` (zero `changes()` dependence):
  // 1) Increment `retry_count` and bind `superseded_by = newHash` only if still superseded,
  //    same-device, unexpired, below MAX_SUPERSEDED_RETRIES, and an active successor exists.
  // 2) Insert the new active token only if Stmt 1 won (`superseded_by = newHash`).
  // 3) Revoke older unconfirmed active tokens outside CONCURRENT_RACE_WINDOW_MS so they become
  //    immediate reuse tripwires if held by an attacker.
  const [updateRes, insertRes] = await db.batch([
    db
      .prepare(
        `UPDATE refresh_tokens
         SET retry_count = retry_count + 1,
             superseded_by = ?1
         WHERE token_hash = ?2
           AND family_id = ?3
           AND device_id = ?4
           AND revoked_at IS NULL
           AND superseded_at IS NOT NULL
           AND expires_at > ?5
           AND retry_count < ?6
           AND EXISTS (
             SELECT 1
             FROM refresh_tokens
             WHERE family_id = ?3
               AND revoked_at IS NULL
               AND superseded_at IS NULL
               AND expires_at > ?5
           )`,
      )
      .bind(
        newHash,
        row.token_hash,
        row.family_id,
        callerDeviceId,
        nowMs,
        MAX_SUPERSEDED_RETRIES,
      ),
    db
      .prepare(
        `INSERT INTO refresh_tokens(
           token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at
         )
         SELECT ?1, ?2, ?3, ?4, ?5, NULL, ?6
         WHERE EXISTS (
           SELECT 1
           FROM refresh_tokens
           WHERE token_hash = ?7
             AND superseded_by = ?1
             AND revoked_at IS NULL
             AND superseded_at IS NOT NULL
         )`,
      )
      .bind(
        newHash,
        row.family_id,
        row.user_id,
        callerDeviceId,
        nowMs + REFRESH_TOKEN_TTL_MS,
        nowMs,
        row.token_hash,
      ),
    db
      .prepare(
        `UPDATE refresh_tokens
         SET revoked_at = ?1
         WHERE family_id = ?2
           AND token_hash != ?3
           AND revoked_at IS NULL
           AND superseded_at IS NULL
           AND created_at <= ?4
           AND EXISTS (
             SELECT 1
             FROM refresh_tokens
             WHERE token_hash = ?3
               AND revoked_at IS NULL
           )`,
      )
      .bind(nowMs, row.family_id, newHash, raceCutoffMs),
  ])

  if ((updateRes.meta.changes ?? 0) !== 1 || (insertRes.meta.changes ?? 0) !== 1) {
    return { status: 'reused' }
  }
  return { status: 'issued', accessToken, refreshToken }
}

async function rotateActiveTokenAtomically(
  db: D1Database,
  jwtSecret: string,
  previousTokenHash: string,
  userId: string,
  familyId: string,
  deviceId: string,
  nowMs: number,
): Promise<{ accessToken: string; refreshToken: string } | null> {
  const nowSec = Math.floor(nowMs / 1000)
  const accessToken = await signAccessJwt(userId, familyId, nowSec, jwtSecret)

  const refreshToken = `rem_rt_${randomToken(32)}`
  const newHash = await sha256HexString(refreshToken)

  // Strict single-lineage commit-on-next-use forward rotation using CAS on `superseded_by = newHash`
  // (zero `changes()` dependence):
  // 1) Mark the presented active token as superseded (`superseded_at`, `superseded_by = newHash`)
  //    and upgrade legacy `device_id = 'unknown'` if the caller supplied a real device ID.
  // 2) Insert the new active token only if Stmt 1 won (`superseded_by = newHash`).
  // 3) Permanently revoke ALL other unrevoked tokens in the family (prior superseded predecessors
  //    AND any concurrent sibling active tokens), preventing lockstep coexistence attacks.
  const [supersedeRes, insertRes] = await db.batch([
    db
      .prepare(
        `UPDATE refresh_tokens
         SET superseded_at = ?1,
             superseded_by = ?2,
             device_id = CASE WHEN device_id = 'unknown' THEN ?3 ELSE device_id END
         WHERE token_hash = ?4
           AND revoked_at IS NULL
           AND superseded_at IS NULL
           AND expires_at > ?1`,
      )
      .bind(nowMs, newHash, deviceId, previousTokenHash),
    db
      .prepare(
        `INSERT INTO refresh_tokens(
           token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at
         )
         SELECT ?1, ?2, ?3, ?4, ?5, NULL, ?6
         WHERE EXISTS (
           SELECT 1
           FROM refresh_tokens
           WHERE token_hash = ?7
             AND superseded_by = ?1
             AND revoked_at IS NULL
         )`,
      )
      .bind(
        newHash,
        familyId,
        userId,
        deviceId,
        nowMs + REFRESH_TOKEN_TTL_MS,
        nowMs,
        previousTokenHash,
      ),
    db
      .prepare(
        `UPDATE refresh_tokens
         SET revoked_at = ?1
         WHERE family_id = ?2
           AND token_hash NOT IN (?3, ?4)
           AND revoked_at IS NULL
           AND EXISTS (
             SELECT 1
             FROM refresh_tokens
             WHERE token_hash = ?4
               AND revoked_at IS NULL
           )`,
      )
      .bind(nowMs, familyId, previousTokenHash, newHash),
  ])

  if ((supersedeRes.meta.changes ?? 0) !== 1 || (insertRes.meta.changes ?? 0) !== 1) {
    return null
  }
  return { accessToken, refreshToken }
}

export async function handleLogout(request: Request, env: Env): Promise<Response> {
  const parsed = await readAuthJson<LogoutRequest>(request)
  if (!parsed.ok) return parsed.response
  const body = parsed.body
  if (!body || typeof body.refreshToken !== 'string' || body.refreshToken.length === 0) {
    return noStoreJson({ error: 'invalid_request' }, 400)
  }

  if (env.DB) {
    const tokenHash = await sha256HexString(body.refreshToken)
    const row = await env.DB.prepare(
      'SELECT family_id, user_id FROM refresh_tokens WHERE token_hash = ?1',
    )
      .bind(tokenHash)
      .first<{ family_id: string; user_id: string }>()
    if (row) {
      await env.DB.prepare(
        'UPDATE refresh_tokens SET revoked_at = ?1 WHERE family_id = ?2 AND revoked_at IS NULL',
      )
        .bind(Date.now(), row.family_id)
        .run()
      await bestEffortCloseWebSockets(env, row.user_id, 'session_revoked', row.family_id)
    }
  }

  return noStoreJson({ ok: true })
}

function computeDeletionRetryDelayMs(attempts: number): number {
  const exponent = Math.max(0, Math.min(20, attempts - 1))
  return Math.min(MAX_DELETION_RETRY_DELAY_MS, BASE_DELETION_RETRY_DELAY_MS * 2 ** exponent)
}

function shouldBackfillTrialFromEntitlement(row: {
  provider: string | null
  trial_started_at?: number | null
} | null): boolean {
  if (!row) return false
  return (
    (row.trial_started_at !== undefined && row.trial_started_at !== null) ||
    row.provider === 'apple' ||
    row.provider === 'polar' ||
    row.provider === 'google_play' ||
    row.provider === 'trial'
  )
}

function extractRevocablePolarSubId(
  row: {
    provider: string | null
    status: string
    provider_subscription_id: string | null
  } | null,
): string | null {
  if (!row || row.provider !== 'polar') return null
  const subId = row.provider_subscription_id?.trim() ?? ''
  if (!subId) return null
  if (row.status === 'active' || row.status === 'past_due' || row.status === 'trialing') {
    return subId
  }
  return null
}

function extractRevocableGooglePurchaseToken(
  row: {
    provider: string | null
    status: string
    provider_subscription_id: string | null
  } | null,
): string | null {
  if (!row || row.provider !== 'google_play') return null
  const token = row.provider_subscription_id?.trim() ?? ''
  if (!token) return null
  if (row.status === 'active' || row.status === 'past_due' || row.status === 'trialing') {
    return token
  }
  return null
}

async function prepareEncryptedAppleTokens(
  env: Env,
  rows: Array<{ provider: string; provider_sub: string; provider_refresh_token?: string | null }>,
): Promise<{ stored: StoredAppleRefreshToken[]; ephemeralPlaintext: string[] }> {
  const stored: StoredAppleRefreshToken[] = []
  const ephemeralPlaintext: string[] = []
  const seen = new Set<string>()
  for (const row of rows) {
    if (row.provider !== 'apple') continue
    const raw = row.provider_refresh_token?.trim() ?? ''
    if (!raw) continue
    const dedupeKey = `${row.provider_sub}:${raw}`
    if (seen.has(dedupeKey)) continue
    seen.add(dedupeKey)
    if (raw.startsWith(ENC_TOKEN_PREFIX_V2) || raw.startsWith(ENC_TOKEN_PREFIX_V1)) {
      stored.push({ providerSub: row.provider_sub, token: raw })
    } else {
      // Never persist legacy plaintext refresh tokens into pending_account_deletions; re-encrypt at rest.
      try {
        const encrypted = await encryptProviderRefreshToken(env, raw, 'apple', row.provider_sub)
        stored.push({ providerSub: row.provider_sub, token: encrypted })
      } catch {
        ephemeralPlaintext.push(raw)
      }
    }
  }
  return { stored, ephemeralPlaintext }
}

function parseStoredAppleTokensJson(raw: string | null): StoredAppleRefreshToken[] | null {
  if (!raw || raw.trim().length === 0) return []
  try {
    const parsed = JSON.parse(raw) as unknown
    if (!Array.isArray(parsed)) return null
    const out: StoredAppleRefreshToken[] = []
    for (const item of parsed) {
      if (typeof item === 'string' && item.trim().length > 0) {
        out.push({ providerSub: '', token: item.trim() })
      } else if (
        item &&
        typeof item === 'object' &&
        typeof (item as { providerSub?: unknown }).providerSub === 'string' &&
        typeof (item as { token?: unknown }).token === 'string' &&
        (item as { token: string }).token.trim().length > 0
      ) {
        out.push({
          providerSub: (item as { providerSub: string }).providerSub,
          token: (item as { token: string }).token.trim(),
        })
      }
    }
    return out
  } catch (err) {
    console.error('[oauth] failed to parse pending_account_deletions.apple_refresh_tokens_json:', err)
    return null
  }
}

async function decryptStoredAppleTokens(
  env: Env,
  stored: StoredAppleRefreshToken[],
): Promise<{ tokens: string[]; allDecrypted: boolean }> {
  const tokens: string[] = []
  let allDecrypted = true
  for (const entry of stored) {
    const aad = entry.providerSub ? `apple:${entry.providerSub}` : undefined
    const decrypted = await decryptProviderRefreshToken(env, entry.token, aad)
    if (decrypted && decrypted.trim().length > 0) {
      tokens.push(decrypted.trim())
    } else {
      allDecrypted = false
    }
  }
  return { tokens, allDecrypted }
}

async function computeBackfillTrialHmacs(
  env: Env,
  identities: Array<{ provider: string; provider_sub: string }>,
  verifiedEmail: string | null,
): Promise<string[]> {
  const unique = new Set<string>()
  for (const id of identities) {
    if (!id.provider || !id.provider_sub) continue
    unique.add(await computeTrialClaimHmac(env, id.provider, id.provider_sub))
  }
  if (verifiedEmail) {
    unique.add(await computeEmailTrialClaimHmac(env, verifiedEmail))
  }
  return Array.from(unique)
}

async function purgeUserR2Prefix(env: Env, userId: string): Promise<void> {
  const prefix = `users/${userId}/`
  let cursor: string | undefined
  do {
    const listed = await env.ASSETS.list({ prefix, cursor, limit: 1000 })
    if (listed.objects.length > 0) {
      await env.ASSETS.delete(listed.objects.map((o) => o.key))
    }
    cursor = listed.truncated ? listed.cursor : undefined
  } while (cursor)
}

async function deleteVerifiedEarlyAccessRow(env: Env, verifiedEmail: string | null): Promise<void> {
  if (!env.DB || !verifiedEmail) return
  const normalized = verifiedEmail.normalize('NFC').trim().toLowerCase()
  if (!normalized) return
  try {
    await env.DB.prepare('DELETE FROM early_access WHERE LOWER(email) = ?1')
      .bind(normalized)
      .run()
  } catch (err) {
    if (!isSchemaMissingError(err)) {
      console.error('[oauth] failed to delete early_access row during account deletion:', err)
    }
  }
}

async function updatePendingAccountDeletionRow(
  env: Env,
  userId: string,
  flags: {
    doDeleted: boolean
    r2Deleted: boolean
    appleRevoked: boolean
    polarRevoked: boolean
    googleRevoked: boolean
  },
  nextAttempts: number,
  nowMs: number,
): Promise<void> {
  if (!env.DB) return
  try {
    if (
      flags.doDeleted &&
      flags.r2Deleted &&
      flags.appleRevoked &&
      flags.polarRevoked &&
      flags.googleRevoked
    ) {
      await env.DB.prepare('DELETE FROM pending_account_deletions WHERE user_id = ?1')
        .bind(userId)
        .run()
      return
    }
    const nextRetryAt = nowMs + computeDeletionRetryDelayMs(nextAttempts)
    try {
      await env.DB.prepare(
        `UPDATE pending_account_deletions
         SET do_deleted = ?1,
             r2_deleted = ?2,
             apple_revoked = ?3,
             polar_revoked = ?4,
             google_revoked = ?5,
             attempts = ?6,
             next_retry_at = ?7
         WHERE user_id = ?8`,
      )
        .bind(
          flags.doDeleted ? 1 : 0,
          flags.r2Deleted ? 1 : 0,
          flags.appleRevoked ? 1 : 0,
          flags.polarRevoked ? 1 : 0,
          flags.googleRevoked ? 1 : 0,
          nextAttempts,
          nextRetryAt,
          userId,
        )
        .run()
    } catch (innerErr) {
      if (!isSchemaMissingError(innerErr)) throw innerErr
      await env.DB.prepare(
        `UPDATE pending_account_deletions
         SET do_deleted = ?1,
             r2_deleted = ?2,
             apple_revoked = ?3,
             polar_revoked = ?4,
             attempts = ?5,
             next_retry_at = ?6
         WHERE user_id = ?7`,
      )
        .bind(
          flags.doDeleted ? 1 : 0,
          flags.r2Deleted ? 1 : 0,
          flags.appleRevoked ? 1 : 0,
          flags.polarRevoked ? 1 : 0,
          nextAttempts,
          nextRetryAt,
          userId,
        )
        .run()
    }
    if (nextAttempts >= MAX_PENDING_DELETION_ATTEMPTS) {
      console.error(
        `[oauth] pending account deletion exhausted retries (${nextAttempts}) for user=${userId}`,
        flags,
      )
    }
  } catch (err) {
    if (!isSchemaMissingError(err)) {
      console.error('[oauth] failed to update pending_account_deletions:', err)
    }
  }
}

export async function deleteAccountData(env: Env, userId: string): Promise<void> {
  const now = Date.now()
  let storedAppleTokens: StoredAppleRefreshToken[] = []
  let ephemeralApplePlaintext: string[] = []
  let polarSubscriptionId: string | null = null
  let googlePurchaseToken: string | null = null
  let verifiedEmail: string | null = null
  let pendingRowInserted = false

  // 1 & 2. Capture revocation info, atomically backfill `trial_claims`, delete D1 account rows
  //        (preserving persistent anti-abuse tables `trial_claims`, `revoked_apple_transactions`,
  //        and `revoked_google_purchases`), and enqueue a `pending_account_deletions` row
  //        (with encrypted Apple tokens only) so any partial DO/R2/external revocation failure
  //        is retried by scheduled maintenance.
  if (env.DB) {
    let preUser: { email: string | null; email_verified?: number } | null = null
    try {
      preUser = await env.DB.prepare('SELECT email, email_verified FROM users WHERE id = ?1')
        .bind(userId)
        .first<{ email: string | null; email_verified: number }>()
    } catch (err) {
      if (isSchemaMissingError(err)) {
        preUser = await env.DB.prepare('SELECT email FROM users WHERE id = ?1')
          .bind(userId)
          .first<{ email: string | null }>()
      } else {
        throw err
      }
    }
    if (preUser?.email_verified === 1 && preUser.email?.trim()) {
      verifiedEmail = preUser.email.trim()
    }

    let preIdentities: Array<{
      provider: string
      provider_sub: string
      provider_refresh_token?: string | null
    }> = []
    try {
      const res = await env.DB.prepare(
        'SELECT provider, provider_sub, provider_refresh_token FROM auth_identities WHERE user_id = ?1',
      )
        .bind(userId)
        .all<{ provider: string; provider_sub: string; provider_refresh_token: string | null }>()
      preIdentities = res.results ?? []
    } catch (err) {
      if (isSchemaMissingError(err)) {
        const res = await env.DB.prepare(
          'SELECT provider, provider_sub FROM auth_identities WHERE user_id = ?1',
        )
          .bind(userId)
          .all<{ provider: string; provider_sub: string }>()
        preIdentities = res.results ?? []
      } else {
        throw err
      }
    }

    let preEntitlement: {
      provider: string | null
      status: string
      provider_subscription_id: string | null
      trial_started_at?: number | null
    } | null = null
    try {
      preEntitlement = await env.DB.prepare(
        `SELECT provider, status, provider_subscription_id, trial_started_at
         FROM user_entitlements WHERE user_id = ?1`,
      )
        .bind(userId)
        .first<{
          provider: string | null
          status: string
          provider_subscription_id: string | null
          trial_started_at: number | null
        }>()
    } catch (err) {
      if (isSchemaMissingError(err)) {
        try {
          preEntitlement = await env.DB.prepare(
            `SELECT provider, status, provider_subscription_id
             FROM user_entitlements WHERE user_id = ?1`,
          )
            .bind(userId)
            .first<{
              provider: string | null
              status: string
              provider_subscription_id: string | null
            }>()
        } catch (innerErr) {
          if (!isSchemaMissingError(innerErr)) throw innerErr
        }
      } else {
        throw err
      }
    }

    const prePrepared = await prepareEncryptedAppleTokens(env, preIdentities)
    storedAppleTokens = prePrepared.stored
    ephemeralApplePlaintext = prePrepared.ephemeralPlaintext
    polarSubscriptionId = extractRevocablePolarSubId(preEntitlement)
    googlePurchaseToken = extractRevocableGooglePurchaseToken(preEntitlement)

    const preTrialHmacs = await computeBackfillTrialHmacs(env, preIdentities, verifiedEmail)
    const preTokensJson =
      storedAppleTokens.length > 0 ? JSON.stringify(storedAppleTokens) : null
    const initialRetryAt = now + BASE_DELETION_RETRY_DELAY_MS

    try {
      const trialBackfillStmts = preTrialHmacs.map((hmac) =>
        env.DB!.prepare(
          `INSERT OR IGNORE INTO trial_claims(identity_hmac, claimed_at)
           SELECT ?1, ?2
           WHERE EXISTS (
             SELECT 1 FROM user_entitlements
             WHERE user_id = ?3
               AND (trial_started_at IS NOT NULL OR provider IN ('apple', 'polar', 'google_play', 'trial'))
           )`,
        ).bind(hmac, now, userId),
      )

      const authIdentitiesIdx = trialBackfillStmts.length + 2
      const entitlementsIdx = trialBackfillStmts.length + 3
      const usersIdx = trialBackfillStmts.length + 4

      const batchResults = await env.DB.batch([
        ...trialBackfillStmts,
        env.DB.prepare('DELETE FROM oauth_codes WHERE user_id = ?1').bind(userId),
        env.DB.prepare('DELETE FROM refresh_tokens WHERE user_id = ?1').bind(userId),
        env.DB.prepare(
          `DELETE FROM auth_identities
           WHERE user_id = ?1
           RETURNING provider, provider_sub, provider_refresh_token`,
        ).bind(userId),
        env.DB.prepare(
          `DELETE FROM user_entitlements
           WHERE user_id = ?1
           RETURNING provider, status, provider_subscription_id, trial_started_at`,
        ).bind(userId),
        env.DB.prepare(
          `DELETE FROM users
           WHERE id = ?1
           RETURNING email, email_verified`,
        ).bind(userId),
        env.DB.prepare(
          `INSERT OR REPLACE INTO pending_account_deletions(
             user_id, apple_refresh_tokens_json, polar_subscription_id, google_purchase_token,
             do_deleted, r2_deleted, apple_revoked, polar_revoked, google_revoked,
             attempts, created_at, next_retry_at
           ) VALUES (?1, ?2, ?3, ?4, 0, 0, ?5, ?6, ?7, 0, ?8, ?9)`,
        ).bind(
          userId,
          preTokensJson,
          polarSubscriptionId,
          googlePurchaseToken,
          storedAppleTokens.length === 0 && ephemeralApplePlaintext.length === 0 ? 1 : 0,
          polarSubscriptionId === null ? 1 : 0,
          googlePurchaseToken === null ? 1 : 0,
          now,
          initialRetryAt,
        ),
      ])
      pendingRowInserted = true

      const deletedIdentities = (batchResults[authIdentitiesIdx]?.results ?? []) as Array<{
        provider: string
        provider_sub: string
        provider_refresh_token: string | null
      }>
      const deletedEntitlements = (batchResults[entitlementsIdx]?.results ?? []) as Array<{
        provider: string | null
        status: string
        provider_subscription_id: string | null
        trial_started_at: number | null
      }>
      const deletedUsers = (batchResults[usersIdx]?.results ?? []) as Array<{
        email: string | null
        email_verified: number
      }>

      const deletedUser = deletedUsers[0] ?? null
      if (deletedUser?.email_verified === 1 && deletedUser.email?.trim()) {
        verifiedEmail = deletedUser.email.trim()
      }

      // Merge any credentials added concurrently between the pre-read and DELETE ... RETURNING.
      const mergedPrepared = await prepareEncryptedAppleTokens(env, [
        ...preIdentities,
        ...deletedIdentities,
      ])
      storedAppleTokens = mergedPrepared.stored
      ephemeralApplePlaintext = mergedPrepared.ephemeralPlaintext

      const deletedEnt = deletedEntitlements[0] ?? null
      const returnedPolarSub = extractRevocablePolarSubId(deletedEnt)
      if (returnedPolarSub) {
        polarSubscriptionId = returnedPolarSub
      }
      const returnedGoogleToken = extractRevocableGooglePurchaseToken(deletedEnt)
      if (returnedGoogleToken) {
        googlePurchaseToken = returnedGoogleToken
      }

      const finalTokensJson =
        storedAppleTokens.length > 0 ? JSON.stringify(storedAppleTokens) : null
      if (
        finalTokensJson !== preTokensJson ||
        polarSubscriptionId !== extractRevocablePolarSubId(preEntitlement) ||
        googlePurchaseToken !== extractRevocableGooglePurchaseToken(preEntitlement)
      ) {
        await env.DB.prepare(
          `UPDATE pending_account_deletions
           SET apple_refresh_tokens_json = ?1,
               polar_subscription_id = ?2,
               google_purchase_token = ?3,
               apple_revoked = ?4,
               polar_revoked = ?5,
               google_revoked = ?6
           WHERE user_id = ?7`,
        )
          .bind(
            finalTokensJson,
            polarSubscriptionId,
            googlePurchaseToken,
            storedAppleTokens.length === 0 && ephemeralApplePlaintext.length === 0 ? 1 : 0,
            polarSubscriptionId === null ? 1 : 0,
            googlePurchaseToken === null ? 1 : 0,
            userId,
          )
          .run()
      }

      // Backfill any trial_claims HMACs for identities/emails added concurrently before DELETE.
      if (shouldBackfillTrialFromEntitlement(deletedEnt)) {
        const finalHmacs = await computeBackfillTrialHmacs(env, deletedIdentities, verifiedEmail)
        const preSet = new Set(preTrialHmacs)
        const missingHmacs = finalHmacs.filter((h) => !preSet.has(h))
        if (missingHmacs.length > 0) {
          await env.DB.batch(
            missingHmacs.map((hmac) =>
              env.DB!.prepare(
                'INSERT OR IGNORE INTO trial_claims(identity_hmac, claimed_at) VALUES (?1, ?2)',
              ).bind(hmac, now),
            ),
          )
        }
      }
    } catch (err) {
      if (!isSchemaMissingError(err)) {
        throw err
      }
      // Graceful fallback for unit tests running partial pre-0010 migration schemas.
      if (shouldBackfillTrialFromEntitlement(preEntitlement) && preTrialHmacs.length > 0) {
        try {
          await env.DB.batch(
            preTrialHmacs.map((hmac) =>
              env.DB!.prepare(
                'INSERT OR IGNORE INTO trial_claims(identity_hmac, claimed_at) VALUES (?1, ?2)',
              ).bind(hmac, now),
            ),
          )
        } catch (trialErr) {
          if (!isSchemaMissingError(trialErr)) throw trialErr
        }
      }
      await env.DB.batch([
        env.DB.prepare('DELETE FROM oauth_codes WHERE user_id = ?1').bind(userId),
        env.DB.prepare('DELETE FROM refresh_tokens WHERE user_id = ?1').bind(userId),
        env.DB.prepare('DELETE FROM auth_identities WHERE user_id = ?1').bind(userId),
        env.DB.prepare('DELETE FROM users WHERE id = ?1').bind(userId),
      ])
      try {
        await env.DB.prepare('DELETE FROM user_entitlements WHERE user_id = ?1').bind(userId).run()
      } catch (entErr) {
        if (!isSchemaMissingError(entErr)) throw entErr
      }
      try {
        await env.DB.prepare(
          `INSERT OR REPLACE INTO pending_account_deletions(
             user_id, apple_refresh_tokens_json, polar_subscription_id,
             do_deleted, r2_deleted, apple_revoked, polar_revoked,
             attempts, created_at, next_retry_at
           ) VALUES (?1, ?2, ?3, 0, 0, ?4, ?5, 0, ?6, ?7)`,
        )
          .bind(
            userId,
            preTokensJson,
            polarSubscriptionId,
            storedAppleTokens.length === 0 && ephemeralApplePlaintext.length === 0 ? 1 : 0,
            polarSubscriptionId === null ? 1 : 0,
            now,
            initialRetryAt,
          )
          .run()
        pendingRowInserted = true
      } catch (pendErr) {
        if (!isSchemaMissingError(pendErr)) throw pendErr
      }
    }

    await deleteVerifiedEarlyAccessRow(env, verifiedEmail)
  }

  // 3-7. Run DO deletion, R2 prefix purge, Apple revocation, Polar revocation, and Google Play
  //      cancellation in separate try/catch blocks so no single failure skips any remaining step.
  let doDeleted = false
  let r2Deleted = false
  let appleRevoked = false
  let polarRevoked = false
  let googleRevoked = false
  let doError: unknown = null
  let r2Error: unknown = null

  try {
    await bestEffortCloseWebSockets(env, userId, 'account_deleted')
    const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(userId))
    await stub.deleteAllData()
    doDeleted = true
  } catch (err) {
    doError = err
    console.error('[oauth] DO deletion failed during account deletion:', err)
  }

  try {
    await purgeUserR2Prefix(env, userId)
    r2Deleted = true
  } catch (err) {
    r2Error = err
    console.error('[oauth] R2 purge failed during account deletion:', err)
  }

  try {
    const { tokens: decryptedTokens, allDecrypted } = await decryptStoredAppleTokens(
      env,
      storedAppleTokens,
    )
    const allAppleTokens = [...new Set([...decryptedTokens, ...ephemeralApplePlaintext])]
    if (allAppleTokens.length === 0) {
      appleRevoked = allDecrypted
    } else {
      const revokedOk = await revokeAppleRefreshTokens(env, allAppleTokens)
      appleRevoked = revokedOk && allDecrypted
    }
  } catch (err) {
    console.error('[oauth] apple token revocation failed during account deletion:', err)
    appleRevoked = false
  }

  try {
    polarRevoked = await revokePolarSubscriptionById(env, polarSubscriptionId)
  } catch (err) {
    console.error('[oauth] polar subscription cancellation failed during account deletion:', err)
    polarRevoked = false
  }

  try {
    googleRevoked = await cancelGooglePlaySubscriptionByToken(env, googlePurchaseToken)
  } catch (err) {
    console.error(
      '[oauth] google play subscription cancellation failed during account deletion:',
      err,
    )
    googleRevoked = false
  }

  if (pendingRowInserted) {
    await updatePendingAccountDeletionRow(
      env,
      userId,
      { doDeleted, r2Deleted, appleRevoked, polarRevoked, googleRevoked },
      1,
      Date.now(),
    )
  }

  if (doError !== null) {
    throw doError
  }
  if (r2Error !== null) {
    throw r2Error
  }
}

/**
 * Retry incomplete account deletions persisted in `pending_account_deletions`.
 * Processes a bounded batch per run with exponential backoff and capped attempts.
 * Returns the number of pending deletions fully completed and cleared in this run.
 */
export async function processPendingAccountDeletions(
  env: Env,
  now = Date.now(),
): Promise<number> {
  if (!env.DB) return 0

  let rows: Array<{
    user_id: string
    apple_refresh_tokens_json: string | null
    polar_subscription_id: string | null
    google_purchase_token: string | null
    do_deleted: number
    r2_deleted: number
    apple_revoked: number
    polar_revoked: number
    google_revoked: number
    attempts: number
  }> = []
  try {
    const res = await env.DB.prepare(
      `SELECT user_id, apple_refresh_tokens_json, polar_subscription_id, google_purchase_token,
              do_deleted, r2_deleted, apple_revoked, polar_revoked, google_revoked, attempts
       FROM pending_account_deletions
       WHERE next_retry_at <= ?1 AND attempts < ?2
       ORDER BY next_retry_at ASC
       LIMIT ?3`,
    )
      .bind(now, MAX_PENDING_DELETION_ATTEMPTS, PENDING_DELETION_BATCH_SIZE)
      .all<{
        user_id: string
        apple_refresh_tokens_json: string | null
        polar_subscription_id: string | null
        google_purchase_token: string | null
        do_deleted: number
        r2_deleted: number
        apple_revoked: number
        polar_revoked: number
        google_revoked: number
        attempts: number
      }>()
    rows = res.results ?? []
  } catch (err) {
    if (!isSchemaMissingError(err)) {
      throw err
    }
    try {
      const legacyRes = await env.DB.prepare(
        `SELECT user_id, apple_refresh_tokens_json, polar_subscription_id,
                do_deleted, r2_deleted, apple_revoked, polar_revoked, attempts
         FROM pending_account_deletions
         WHERE next_retry_at <= ?1 AND attempts < ?2
         ORDER BY next_retry_at ASC
         LIMIT ?3`,
      )
        .bind(now, MAX_PENDING_DELETION_ATTEMPTS, PENDING_DELETION_BATCH_SIZE)
        .all<{
          user_id: string
          apple_refresh_tokens_json: string | null
          polar_subscription_id: string | null
          do_deleted: number
          r2_deleted: number
          apple_revoked: number
          polar_revoked: number
          attempts: number
        }>()
      rows = (legacyRes.results ?? []).map((r) => ({
        ...r,
        google_purchase_token: null,
        google_revoked: 1,
      }))
    } catch (innerErr) {
      if (isSchemaMissingError(innerErr)) {
        return 0
      }
      throw innerErr
    }
  }

  let completed = 0
  for (const row of rows) {
    let doDeleted = row.do_deleted === 1
    let r2Deleted = row.r2_deleted === 1
    let appleRevoked = row.apple_revoked === 1
    let polarRevoked = row.polar_revoked === 1
    let googleRevoked = row.google_revoked === 1

    if (!doDeleted) {
      try {
        await bestEffortCloseWebSockets(env, row.user_id, 'account_deleted')
        const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(row.user_id))
        await stub.deleteAllData()
        doDeleted = true
      } catch (err) {
        console.error(`[oauth] retry DO deletion failed for user=${row.user_id}:`, err)
      }
    }

    if (!r2Deleted) {
      try {
        await purgeUserR2Prefix(env, row.user_id)
        r2Deleted = true
      } catch (err) {
        console.error(`[oauth] retry R2 purge failed for user=${row.user_id}:`, err)
      }
    }

    if (!appleRevoked) {
      const parsedTokens = parseStoredAppleTokensJson(row.apple_refresh_tokens_json)
      if (parsedTokens === null) {
        appleRevoked = false
      } else if (parsedTokens.length === 0) {
        appleRevoked = true
      } else {
        try {
          const { tokens, allDecrypted } = await decryptStoredAppleTokens(env, parsedTokens)
          if (tokens.length === 0) {
            appleRevoked = allDecrypted
          } else {
            appleRevoked = (await revokeAppleRefreshTokens(env, tokens)) && allDecrypted
          }
        } catch (err) {
          console.error(`[oauth] retry apple revocation failed for user=${row.user_id}:`, err)
          appleRevoked = false
        }
      }
    }

    if (!polarRevoked) {
      try {
        polarRevoked = await revokePolarSubscriptionById(env, row.polar_subscription_id)
      } catch (err) {
        console.error(`[oauth] retry polar revocation failed for user=${row.user_id}:`, err)
        polarRevoked = false
      }
    }

    if (!googleRevoked) {
      try {
        googleRevoked = await cancelGooglePlaySubscriptionByToken(env, row.google_purchase_token)
      } catch (err) {
        console.error(`[oauth] retry google play cancellation failed for user=${row.user_id}:`, err)
        googleRevoked = false
      }
    }

    await updatePendingAccountDeletionRow(
      env,
      row.user_id,
      { doDeleted, r2Deleted, appleRevoked, polarRevoked, googleRevoked },
      row.attempts + 1,
      now,
    )
    if (doDeleted && r2Deleted && appleRevoked && polarRevoked && googleRevoked) {
      completed += 1
    }
  }

  return completed
}

async function issueSessionTokens(
  db: D1Database,
  jwtSecret: string,
  userId: string,
  familyId: string,
  deviceId: string,
  nowMs: number,
): Promise<{ accessToken: string; refreshToken: string }> {
  const nowSec = Math.floor(nowMs / 1000)
  const accessToken = await signAccessJwt(userId, familyId, nowSec, jwtSecret)

  const refreshToken = `rem_rt_${randomToken(32)}`
  const tokenHash = await sha256HexString(refreshToken)
  await db
    .prepare(
      `INSERT INTO refresh_tokens(
         token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at
       ) VALUES (?1, ?2, ?3, ?4, ?5, NULL, ?6)`,
    )
    .bind(tokenHash, familyId, userId, deviceId, nowMs + REFRESH_TOKEN_TTL_MS, nowMs)
    .run()

  return { accessToken, refreshToken }
}

async function revokeAppleRefreshTokens(env: Env, tokens: string[]): Promise<boolean> {
  if (tokens.length === 0) return true
  if (!canSignAppleClientSecret(env)) {
    console.error('[oauth] cannot revoke apple refresh tokens: missing Apple signing credentials')
    return false
  }

  const clientIds = [
    ...new Set(
      [env.APPLE_CLIENT_ID?.trim(), getAppleNativeClientId(env)].filter(
        (id): id is string => Boolean(id && id.length > 0),
      ),
    ),
  ]
  if (clientIds.length === 0) {
    console.error('[oauth] cannot revoke apple refresh tokens: no Apple client IDs configured')
    return false
  }

  let revokeUrl: string
  try {
    revokeUrl = resolveOAuthUrl(env.APPLE_REVOKE_URL, DEFAULT_APPLE_REVOKE_URL, env)
  } catch (err) {
    console.error('[oauth] invalid apple revoke URL configuration:', err)
    return false
  }

  // RFC 7009 §2.2: revocation endpoints may return HTTP 200 even for tokens owned by a different
  // client_id, so attempt revocation against ALL configured clientIds without breaking on 200.
  let allSucceeded = true
  for (const token of tokens) {
    for (const clientId of clientIds) {
      try {
        const clientSecret = await signAppleClientSecret(env, clientId)
        const form = new URLSearchParams({
          client_id: clientId,
          client_secret: clientSecret,
          token,
          token_type_hint: 'refresh_token',
        })
        const resp = await fetch(revokeUrl, {
          method: 'POST',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: form.toString(),
          signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
        })
        await resp.body?.cancel().catch(() => {})
        if (!resp.ok) {
          allSucceeded = false
          console.error(
            `[oauth] apple token revocation failed for client_id=${clientId}: HTTP ${resp.status}`,
          )
        }
      } catch (err) {
        allSucceeded = false
        console.error(
          `[oauth] apple token revocation request error for client_id=${clientId}:`,
          err,
        )
      }
    }
  }
  return allSucceeded
}

async function storeEncryptedProviderRefreshToken(
  db: D1Database,
  provider: OAuthProvider,
  providerSub: string,
  encryptedRefreshToken: string | null,
): Promise<void> {
  if (!encryptedRefreshToken) return
  try {
    await db
      .prepare(
        'UPDATE auth_identities SET provider_refresh_token = ?1 WHERE provider = ?2 AND provider_sub = ?3',
      )
      .bind(encryptedRefreshToken, provider, providerSub)
      .run()
  } catch (err) {
    if (!isSchemaMissingError(err)) {
      throw err
    }
    // Ignore if 0005_apple_refresh_token migration has not been applied yet.
  }
}

async function updateExistingOAuthUser(
  db: D1Database,
  userId: string,
  provider: OAuthProvider,
  providerSub: string,
  verifiedEmail: string | null,
  emailState: EmailVerificationState,
  encryptedRefreshToken: string | null,
): Promise<void> {
  if (emailState === 'verified' && verifiedEmail) {
    await db.batch([
      db
        .prepare('UPDATE auth_identities SET email = ?1 WHERE provider = ?2 AND provider_sub = ?3')
        .bind(verifiedEmail, provider, providerSub),
      db
        .prepare('UPDATE users SET email = ?1, email_verified = 1 WHERE id = ?2')
        .bind(verifiedEmail, userId),
    ])
  } else if (emailState === 'explicitly_unverified') {
    // Explicit `email_verified: false` / `'false'` revokes any previously verified email.
    await db.batch([
      db
        .prepare(
          'UPDATE auth_identities SET email = NULL WHERE provider = ?1 AND provider_sub = ?2',
        )
        .bind(provider, providerSub),
      db.prepare('UPDATE users SET email = NULL, email_verified = 0 WHERE id = ?1').bind(userId),
    ])
  } else {
    // Claim omitted (e.g. subsequent Sign in with Apple logins): preserve an existing verified
    // email, while clearing both users.email and auth_identities.email when unverified.
    await db.batch([
      db
        .prepare(
          `UPDATE auth_identities
           SET email = NULL
           WHERE provider = ?1 AND provider_sub = ?2
             AND EXISTS (SELECT 1 FROM users WHERE id = ?3 AND email_verified = 0)`,
        )
        .bind(provider, providerSub, userId),
      db
        .prepare('UPDATE users SET email = NULL, email_verified = 0 WHERE id = ?1 AND email_verified = 0')
        .bind(userId),
    ])
  }
  await storeEncryptedProviderRefreshToken(db, provider, providerSub, encryptedRefreshToken)
}

async function upsertOAuthUser(
  env: Env,
  provider: OAuthProvider,
  providerSub: string,
  email: string | null,
  emailState: EmailVerificationState,
  now: number,
  providerRefreshToken: string | null = null,
): Promise<string> {
  const db = env.DB!
  const verifiedFlag = email && emailState === 'verified' ? 1 : 0
  const verifiedEmail = verifiedFlag === 1 ? email : null
  const encryptedRefreshToken = providerRefreshToken
    ? await encryptProviderRefreshToken(env, providerRefreshToken, provider, providerSub)
    : null

  const existing = await db
    .prepare('SELECT user_id FROM auth_identities WHERE provider = ?1 AND provider_sub = ?2')
    .bind(provider, providerSub)
    .first<{ user_id: string }>()

  if (existing) {
    await updateExistingOAuthUser(
      db,
      existing.user_id,
      provider,
      providerSub,
      verifiedEmail,
      emailState,
      encryptedRefreshToken,
    )
    return existing.user_id
  }

  const userId = `usr_${randomToken(16)}`
  try {
    await db.batch([
      db
        .prepare('INSERT INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, ?3, ?4)')
        .bind(userId, verifiedEmail, verifiedFlag, now),
      db
        .prepare(
          `INSERT INTO auth_identities(provider, provider_sub, user_id, email, created_at)
           VALUES (?1, ?2, ?3, ?4, ?5)`,
        )
        .bind(provider, providerSub, userId, verifiedEmail, now),
    ])
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err ?? '')
    if (message.includes('UNIQUE constraint failed')) {
      const raced = await db
        .prepare('SELECT user_id FROM auth_identities WHERE provider = ?1 AND provider_sub = ?2')
        .bind(provider, providerSub)
        .first<{ user_id: string }>()
      if (raced) {
        await updateExistingOAuthUser(
          db,
          raced.user_id,
          provider,
          providerSub,
          verifiedEmail,
          emailState,
          encryptedRefreshToken,
        )
        return raced.user_id
      }
    }
    throw err
  }
  await storeEncryptedProviderRefreshToken(db, provider, providerSub, encryptedRefreshToken)
  return userId
}

function normalizeDeviceId(raw: unknown): string {
  if (typeof raw !== 'string') return 'unknown'
  const trimmed = raw.trim()
  if (trimmed.length === 0) return 'unknown'
  return trimmed.slice(0, 64)
}

async function exchangeGoogleCode(
  env: Env,
  code: string,
  callbackUrl: string,
  expectedNonce: string,
): Promise<{ sub: string; email: string | null; emailState: EmailVerificationState }> {
  const tokenUrl = resolveOAuthUrl(env.GOOGLE_TOKEN_URL, DEFAULT_GOOGLE_TOKEN_URL, env)
  const jwksUrl = resolveOAuthUrl(env.GOOGLE_JWKS_URL, DEFAULT_GOOGLE_JWKS_URL, env)

  const form = new URLSearchParams({
    code,
    client_id: env.GOOGLE_CLIENT_ID!,
    client_secret: env.GOOGLE_CLIENT_SECRET!,
    redirect_uri: callbackUrl,
    grant_type: 'authorization_code',
  })
  const resp = await fetch(tokenUrl, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: form.toString(),
    signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
  })
  if (!resp.ok) {
    await resp.body?.cancel().catch(() => {})
    throw new Error(`google token endpoint returned ${resp.status}`)
  }
  const data = await readResponseJsonWithCap<{ id_token?: unknown }>(resp, MAX_OAUTH_RESPONSE_BYTES)
  if (typeof data.id_token !== 'string') {
    throw new Error('google token response missing id_token')
  }

  const claims = await verifyOidcIdToken({
    idToken: data.id_token,
    jwksUrl,
    allowedIssuers: ['https://accounts.google.com', 'accounts.google.com'],
    expectedAudience: env.GOOGLE_CLIENT_ID!,
    expectedNonce,
    bypassUnknownKidCooldown: true,
  })
  const { email, emailState } = extractVerifiedOidcEmail(claims)
  return { sub: String(claims.sub), email, emailState }
}

async function exchangeAppleCode(
  env: Env,
  code: string,
  callbackUrl: string,
  expectedNonce: string,
): Promise<{
  sub: string
  email: string | null
  emailState: EmailVerificationState
  refreshToken: string | null
}> {
  const tokenUrl = resolveOAuthUrl(env.APPLE_TOKEN_URL, DEFAULT_APPLE_TOKEN_URL, env)
  const jwksUrl = resolveOAuthUrl(env.APPLE_JWKS_URL, DEFAULT_APPLE_JWKS_URL, env)

  const clientSecret = await signAppleClientSecret(env)
  const form = new URLSearchParams({
    code,
    client_id: env.APPLE_CLIENT_ID!,
    client_secret: clientSecret,
    redirect_uri: callbackUrl,
    grant_type: 'authorization_code',
  })
  const resp = await fetch(tokenUrl, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: form.toString(),
    signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
  })
  if (!resp.ok) {
    await resp.body?.cancel().catch(() => {})
    throw new Error(`apple token endpoint returned ${resp.status}`)
  }
  const data = await readResponseJsonWithCap<{ id_token?: unknown; refresh_token?: unknown }>(
    resp,
    MAX_OAUTH_RESPONSE_BYTES,
  )
  if (typeof data.id_token !== 'string') {
    throw new Error('apple token response missing id_token')
  }

  const claims = await verifyOidcIdToken({
    idToken: data.id_token,
    jwksUrl,
    allowedIssuers: ['https://appleid.apple.com'],
    expectedAudience: env.APPLE_CLIENT_ID!,
    expectedNonce,
    bypassUnknownKidCooldown: true,
  })
  const { email, emailState } = extractVerifiedOidcEmail(claims)
  const refreshToken =
    typeof data.refresh_token === 'string' && data.refresh_token.length > 0
      ? data.refresh_token
      : null
  return { sub: String(claims.sub), email, emailState, refreshToken }
}

async function signAppleClientSecret(env: Env, clientIdOverride?: string): Promise<string> {
  const clientId = clientIdOverride ?? env.APPLE_CLIENT_ID!
  const nowSec = Math.floor(Date.now() / 1000)
  const headerB64 = encodeBase64Url(
    TEXT_ENCODER.encode(JSON.stringify({ alg: 'ES256', kid: env.APPLE_KEY_ID! })),
  )
  const payloadB64 = encodeBase64Url(
    TEXT_ENCODER.encode(
      JSON.stringify({
        iss: env.APPLE_TEAM_ID!,
        iat: nowSec,
        exp: nowSec + 300,
        aud: 'https://appleid.apple.com',
        sub: clientId,
      }),
    ),
  )

  const pkcs8 = pemToDer(env.APPLE_PRIVATE_KEY!)
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pkcs8,
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  )
  const signingInput = TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`)
  const sig = new Uint8Array(
    await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, signingInput),
  )
  return `${headerB64}.${payloadB64}.${encodeBase64Url(sig)}`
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
    const jwksResp = await fetch(jwksUrl, {
      signal: AbortSignal.timeout(OUTBOUND_FETCH_TIMEOUT_MS),
    })
    if (!jwksResp.ok) {
      await jwksResp.body?.cancel().catch(() => {})
      throw new Error(`jwks fetch failed: ${jwksResp.status}`)
    }
    const jwks = await readResponseJsonWithCap<{ keys?: unknown }>(
      jwksResp,
      MAX_OAUTH_RESPONSE_BYTES,
    )
    if (!jwks || typeof jwks !== 'object' || !Array.isArray(jwks.keys)) {
      throw new Error('invalid jwks payload')
    }
    const keys = jwks.keys.filter(
      (k): k is JwkKey => Boolean(k && typeof k === 'object' && !Array.isArray(k)),
    )
    if (keys.length === 0) {
      throw new Error('empty jwks payload')
    }
    const ttlSec = parseCacheControlMaxAgeSec(
      jwksResp.headers.get('Cache-Control'),
      jwksResp.headers.get('Age'),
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
  bypassUnknownKidCooldown = false,
): Promise<JwkKey | null> {
  const nowMs = Date.now()
  const cached = jwksCache.get(jwksUrl)
  if (cached && cached.expiresAtMs > nowMs) {
    const hit = matchJwk(cached.keys, kid, alg)
    if (hit) return hit
    // Unknown kid while cache is fresh: apply cooldown on unauthenticated paths so dummy-kid
    // traffic cannot amplify fetches or starve server-authenticated code exchanges.
    if (
      !bypassUnknownKidCooldown &&
      nowMs - cached.lastUnknownKidFetchMs < JWKS_UNKNOWN_KID_COOLDOWN_MS
    ) {
      return null
    }
  }

  const { keys, ttlSec } = await fetchJwksNetwork(jwksUrl)
  const fetchedAtMs = Date.now()
  const matched = matchJwk(keys, kid, alg)
  if (ttlSec > 0) {
    const prevCooldownMs = jwksCache.get(jwksUrl)?.lastUnknownKidFetchMs ?? 0
    jwksCache.set(jwksUrl, {
      keys,
      expiresAtMs: fetchedAtMs + ttlSec * 1000,
      lastUnknownKidFetchMs:
        matched || bypassUnknownKidCooldown ? prevCooldownMs : fetchedAtMs,
    })
  } else {
    jwksCache.delete(jwksUrl)
  }
  return matched
}

export async function verifyOidcIdToken(opts: {
  idToken: string
  jwksUrl: string
  allowedIssuers: string[]
  expectedAudience: string
  expectedNonce?: string
  requireNonce?: boolean
  bypassUnknownKidCooldown?: boolean
}): Promise<Record<string, unknown>> {
  const parts = opts.idToken.split('.')
  if (parts.length !== 3) throw new Error('malformed id_token')
  const [headerB64, payloadB64, sigB64] = parts

  let rawHeader: unknown
  let rawPayload: unknown
  try {
    rawHeader = JSON.parse(decodeBase64UrlToString(headerB64))
    rawPayload = JSON.parse(decodeBase64UrlToString(payloadB64))
  } catch {
    throw new Error('malformed id_token encoding')
  }

  if (
    !rawHeader ||
    typeof rawHeader !== 'object' ||
    Array.isArray(rawHeader) ||
    !rawPayload ||
    typeof rawPayload !== 'object' ||
    Array.isArray(rawPayload)
  ) {
    throw new Error('malformed id_token structure')
  }

  const header = rawHeader as { alg?: unknown; kid?: unknown }
  const payload = rawPayload as Record<string, unknown>

  if (header.alg !== 'RS256' && header.alg !== 'ES256') {
    throw new Error(`unsupported id_token alg: ${String(header.alg)}`)
  }
  if (typeof header.kid !== 'string' || header.kid.trim().length === 0) {
    throw new Error('id_token missing kid')
  }

  let signatureBytes: Uint8Array
  try {
    signatureBytes = decodeBase64Url(sigB64)
  } catch {
    throw new Error('malformed id_token encoding')
  }

  // Validate cheap claims before fetching JWKS so garbage/expired/wrong-issuer tokens
  // cannot trigger outbound JWKS fetches.
  if (typeof payload.iss !== 'string' || !opts.allowedIssuers.includes(payload.iss)) {
    throw new Error('invalid id_token issuer')
  }
  if (Array.isArray(payload.aud)) {
    if (!payload.aud.includes(opts.expectedAudience)) {
      throw new Error('invalid id_token audience')
    }
    if (payload.aud.length > 1) {
      if (typeof payload.azp !== 'string' || payload.azp !== opts.expectedAudience) {
        throw new Error('invalid id_token azp')
      }
    }
  } else if (payload.aud !== opts.expectedAudience) {
    throw new Error('invalid id_token audience')
  }
  if (typeof payload.azp === 'string' && payload.azp !== opts.expectedAudience) {
    throw new Error('invalid id_token azp')
  }

  const nowSec = Math.floor(Date.now() / 1000)
  if (typeof payload.exp !== 'number' || !Number.isFinite(payload.exp) || payload.exp <= nowSec) {
    throw new Error('expired id_token')
  }
  if (payload.nbf !== undefined) {
    if (typeof payload.nbf !== 'number' || !Number.isFinite(payload.nbf) || payload.nbf > nowSec) {
      throw new Error('id_token not yet valid')
    }
  }
  if (typeof payload.sub !== 'string' || payload.sub.length === 0) {
    throw new Error('id_token missing sub')
  }

  const requireNonce = opts.requireNonce !== false
  if (requireNonce) {
    if (
      typeof opts.expectedNonce !== 'string' ||
      typeof payload.nonce !== 'string' ||
      !timingSafeStringEqual(payload.nonce, opts.expectedNonce)
    ) {
      throw new Error('id_token nonce mismatch')
    }
  }

  const matched = await fetchJwksWithCaching(
    opts.jwksUrl,
    header.kid,
    header.alg,
    opts.bypassUnknownKidCooldown === true,
  )
  if (!matched) {
    throw new Error('no matching jwk for id_token')
  }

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
    throw new Error('invalid id_token signature')
  }

  return payload
}
