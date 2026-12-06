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
import { getUpgradeUrl, isSubscriptionRequired } from './entitlements'
import {
  BodyTooLargeError,
  InvalidContentTypeError,
  isSafeHttpsUrl,
  noStoreJson,
  readFormParamsWithCap,
  readJsonWithCap,
} from './http'
import { getPolarApiBase } from './polar'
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

const ACCESS_TOKEN_TTL_SEC = 15 * 60
const REFRESH_TOKEN_TTL_MS = 90 * 24 * 60 * 60 * 1000
/** Allow a same-device retry of a just-rotated refresh token within 15s (dropped response / wake / race). */
export const REFRESH_ROTATION_GRACE_MS = 15 * 1000
const MAX_ACTIVE_FAMILY_TOKENS = 3
const OAUTH_STATE_TTL_SEC = 10 * 60
const OAUTH_CODE_TTL_MS = 2 * 60 * 1000
const MAX_AUTH_BODY_BYTES = 64 * 1024

const JWKS_MIN_TTL_SEC = 60
const JWKS_MAX_TTL_SEC = 3600
const JWKS_DEFAULT_TTL_SEC = 300
const JWKS_UNKNOWN_KID_COOLDOWN_MS = 30 * 1000

const OAUTH_STATE_COOKIE_NAME = 'rem_oauth_state'
const ENC_TOKEN_PREFIX = 'enc:v1:'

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
const TEXT_DECODER = new TextDecoder()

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

export function resetJwksCache(): void {
  jwksCache.clear()
}

export function isGoogleConfigured(env: Env): boolean {
  return Boolean(
    env.DB &&
      env.JWT_SECRET &&
      env.GOOGLE_CLIENT_ID &&
      env.GOOGLE_CLIENT_SECRET,
  )
}

export function isAppleConfigured(env: Env): boolean {
  return Boolean(
    env.DB &&
      env.JWT_SECRET &&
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
  if (!trimmed) return defaultUrl
  if (isSafeHttpsUrl(trimmed)) return trimmed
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
  if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') return false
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
): Promise<void> {
  if (!env.USER_SYNC) return
  try {
    const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(userId)) as unknown as {
      closeWebSockets?: (reason?: string) => Promise<number>
    }
    if (typeof stub.closeWebSockets === 'function') {
      await stub.closeWebSockets(reason)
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
      iat: nowSec,
      exp: nowSec + ACCESS_TOKEN_TTL_SEC,
    },
    jwtSecret,
  )
}

function extractVerifiedOidcEmail(claims: Record<string, unknown>): {
  email: string | null
  emailVerified: boolean
} {
  const verified = claims.email_verified === true || claims.email_verified === 'true'
  if (verified && typeof claims.email === 'string' && claims.email.trim().length > 0) {
    return { email: claims.email.trim(), emailVerified: true }
  }
  return { email: null, emailVerified: false }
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

async function deriveTokenAesKey(secret: string): Promise<CryptoKey> {
  const keyMaterial = await crypto.subtle.digest(
    'SHA-256',
    TEXT_ENCODER.encode(`rem:apple-refresh-token:v1:${secret}`),
  )
  return crypto.subtle.importKey('raw', keyMaterial, { name: 'AES-GCM' }, false, [
    'encrypt',
    'decrypt',
  ])
}

async function encryptProviderRefreshToken(env: Env, plaintext: string): Promise<string> {
  const secret = env.APPLE_TOKEN_ENCRYPTION_KEY?.trim() || env.JWT_SECRET?.trim()
  if (!secret) {
    throw new Error('missing_token_encryption_key')
  }
  const key = await deriveTokenAesKey(secret)
  const iv = new Uint8Array(12)
  crypto.getRandomValues(iv)
  const ct = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv },
    key,
    TEXT_ENCODER.encode(plaintext),
  )
  return `${ENC_TOKEN_PREFIX}${encodeBase64Url(iv)}:${encodeBase64Url(new Uint8Array(ct))}`
}

async function decryptProviderRefreshToken(env: Env, stored: string): Promise<string | null> {
  if (!stored.startsWith(ENC_TOKEN_PREFIX)) {
    // Backwards-compatible fallback for legacy plaintext rows created before encryption at rest.
    return stored
  }
  const body = stored.slice(ENC_TOKEN_PREFIX.length)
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
  if (iv.byteLength !== 12 || ct.byteLength === 0) return null

  const candidateSecrets = [
    env.APPLE_TOKEN_ENCRYPTION_KEY?.trim(),
    env.JWT_SECRET?.trim(),
  ].filter((s, idx, arr): s is string => Boolean(s && s.length > 0 && arr.indexOf(s) === idx))

  for (const secret of candidateSecrets) {
    try {
      const key = await deriveTokenAesKey(secret)
      const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, ct)
      return TEXT_DECODER.decode(pt)
    } catch {
      // Try next fallback key if available.
    }
  }
  console.error('[oauth] failed to decrypt stored provider_refresh_token')
  return null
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
    env.JWT_SECRET!,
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
  if (!env.DB || !env.JWT_SECRET) {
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

  const statePayload = state ? await verifyHs256Jwt(state, env.JWT_SECRET) : null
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
    return noStoreJson({ error: 'invalid_oauth_state' }, 400, clearCookieHeader)
  }

  // Defense-in-depth browser cookie binding: when the browser sends the `rem_oauth_state` cookie
  // issued on `/start`, require an exact match with the signed `state` JWT's `jti`.
  // When absent (e.g. strict third-party cookie blocking on Apple's cross-site `form_post` or
  // cookie-less native/test flows), single-use D1 `oauth_states` + mandatory PKCE S256 + client
  // `state` still enforce CSRF and replay protection.
  const stateCookie = getCookieValue(request, OAUTH_STATE_COOKIE_NAME)
  if (stateCookie !== null && !timingSafeStringEqual(stateCookie, statePayload.jti)) {
    return noStoreJson({ error: 'invalid_oauth_state' }, 400, clearCookieHeader)
  }

  // Atomically consume the single-use OAuth state transaction in D1 before any IdP token calls.
  const consumed = await env.DB.prepare(
    'DELETE FROM oauth_states WHERE state_id = ?1 AND expires_at > ?2 RETURNING state_id',
  )
    .bind(statePayload.jti, Date.now())
    .first<{ state_id: string }>()
  if (!consumed) {
    return noStoreJson({ error: 'invalid_oauth_state' }, 400, clearCookieHeader)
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
    emailVerified: boolean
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
    identity.emailVerified,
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
  if (!env.DB || !env.JWT_SECRET) {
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
    env.JWT_SECRET,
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
  if (!env.DB || !env.JWT_SECRET) {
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
  const tokenExpiresAtMs = Math.floor(Number(claims.exp)) * 1000
  const consumeRes = await env.DB.prepare(
    'INSERT OR IGNORE INTO consumed_apple_tokens(token_hash, expires_at) VALUES (?1, ?2)',
  )
    .bind(replayKeyHash, tokenExpiresAtMs)
    .run()
  if ((consumeRes.meta.changes ?? 0) !== 1) {
    return noStoreJson({ error: 'token_replayed' }, 401)
  }

  const { email, emailVerified } = extractVerifiedOidcEmail(claims)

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
      })
      if (resp.ok) {
        const data = (await resp.json()) as { id_token?: unknown; refresh_token?: unknown }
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
          })
          if (String(exchangedClaims.sub) === sub) {
            refreshToken = data.refresh_token
          } else {
            console.error('[oauth] apple native authorizationCode id_token sub mismatch')
          }
        }
      }
    } catch (err) {
      // Identity token is already cryptographically verified; don't fail sign-in on transient token fetch error.
      console.error('[oauth] apple native authorizationCode exchange failed:', err)
    }
  }

  const now = Date.now()
  const userId = await upsertOAuthUser(env, 'apple', sub, email, emailVerified, now, refreshToken)
  const deviceId = normalizeDeviceId(body.deviceId)
  const familyId = `fam_${randomToken(16)}`
  const tokens = await issueSessionTokens(
    env.DB,
    env.JWT_SECRET,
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

export async function handleTokenRefresh(request: Request, env: Env): Promise<Response> {
  if (!env.DB || !env.JWT_SECRET) {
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
    `SELECT token_hash, family_id, user_id, device_id, expires_at, revoked_at
     FROM refresh_tokens WHERE token_hash = ?1`,
  )
    .bind(tokenHash)
    .first<{
      token_hash: string
      family_id: string
      user_id: string
      device_id: string
      expires_at: number
      revoked_at: number | null
    }>()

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
  const deviceId = hasCallerDeviceId ? normalizeDeviceId(body.deviceId) : row.device_id
  const account = {
    id: user.id,
    email: user.email,
    provider: identity?.provider ?? 'unknown',
  }

  const respondGraceOrReuse = async (
    targetRow: {
      token_hash: string
      family_id: string
      user_id: string
      device_id: string
      expires_at: number
      revoked_at: number | null
    },
    graceNow: number,
  ): Promise<Response> => {
    const grace = await issueGraceTokensAtomically(
      env.DB!,
      env.JWT_SECRET!,
      targetRow,
      body.deviceId,
      graceNow,
    )
    if (grace.status === 'issued') {
      const response: AuthTokenResponse = {
        accessToken: grace.accessToken,
        expiresIn: ACCESS_TOKEN_TTL_SEC,
        refreshToken: grace.refreshToken,
        account,
      }
      return noStoreJson(response)
    }

    // Refresh token reuse detected outside grace window, from a different/logged-out session,
    // or exceeding the grace burst limit: revoke the entire token family and close WebSockets.
    await env.DB!.prepare(
      'UPDATE refresh_tokens SET revoked_at = ?1 WHERE family_id = ?2 AND revoked_at IS NULL',
    )
      .bind(graceNow, targetRow.family_id)
      .run()
    await bestEffortCloseWebSockets(env, targetRow.user_id, 'session_revoked')
    return noStoreJson({ error: 'refresh_token_reused' }, 401)
  }

  if (row.revoked_at !== null) {
    return respondGraceOrReuse(row, now)
  }

  const rotated = await rotateSessionTokensAtomically(
    env.DB,
    env.JWT_SECRET,
    tokenHash,
    row.user_id,
    row.family_id,
    deviceId,
    now,
  )
  if (!rotated) {
    // Another request rotated this token concurrently; allow within the same-device grace window.
    const retryNow = Date.now()
    const refreshedRow = await env.DB.prepare(
      `SELECT token_hash, family_id, user_id, device_id, expires_at, revoked_at
       FROM refresh_tokens WHERE token_hash = ?1`,
    )
      .bind(tokenHash)
      .first<{
        token_hash: string
        family_id: string
        user_id: string
        device_id: string
        expires_at: number
        revoked_at: number | null
      }>()
    if (!refreshedRow) {
      await env.DB.prepare(
        'UPDATE refresh_tokens SET revoked_at = ?1 WHERE family_id = ?2 AND revoked_at IS NULL',
      )
        .bind(retryNow, row.family_id)
        .run()
      await bestEffortCloseWebSockets(env, row.user_id, 'session_revoked')
      return noStoreJson({ error: 'refresh_token_reused' }, 401)
    }
    return respondGraceOrReuse(refreshedRow, retryNow)
  }

  const response: AuthTokenResponse = {
    accessToken: rotated.accessToken,
    expiresIn: ACCESS_TOKEN_TTL_SEC,
    refreshToken: rotated.refreshToken,
    account,
  }
  return noStoreJson(response)
}

type GraceIssuanceResult =
  | { status: 'issued'; accessToken: string; refreshToken: string }
  | { status: 'reused' }

async function issueGraceTokensAtomically(
  db: D1Database,
  jwtSecret: string,
  row: {
    token_hash: string
    family_id: string
    user_id: string
    device_id: string
    expires_at: number
    revoked_at: number | null
  },
  rawDeviceId: unknown,
  nowMs: number,
): Promise<GraceIssuanceResult> {
  if (row.revoked_at === null || row.expires_at <= nowMs) return { status: 'reused' }
  if (typeof rawDeviceId !== 'string' || rawDeviceId.trim().length === 0) {
    return { status: 'reused' }
  }
  const callerDeviceId = normalizeDeviceId(rawDeviceId)
  if (callerDeviceId === 'unknown' || row.device_id === 'unknown') return { status: 'reused' }
  if (callerDeviceId !== row.device_id) return { status: 'reused' }
  if (nowMs - row.revoked_at > REFRESH_ROTATION_GRACE_MS) return { status: 'reused' }

  const nowSec = Math.floor(nowMs / 1000)
  const accessToken = await signAccessJwt(row.user_id, row.family_id, nowSec, jwtSecret)

  const refreshToken = `rem_rt_${randomToken(32)}`
  const tokenHash = await sha256HexString(refreshToken)

  // Atomically mint a grace sibling ONLY while:
  // 1) the presented token is still revoked within the grace window for the same device,
  // 2) the family still has 1..(MAX_ACTIVE_FAMILY_TOKENS - 1) active tokens (proves not logged out
  //    or family-revoked and enforces the active sibling cap without TOCTOU), and
  // 3) no active token in the family belongs to a different device.
  const insertRes = await db
    .prepare(
      `INSERT INTO refresh_tokens(
         token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at
       )
       SELECT ?1, ?2, ?3, ?4, ?5, NULL, ?6
       WHERE EXISTS (
         SELECT 1
         FROM refresh_tokens
         WHERE token_hash = ?7
           AND family_id = ?2
           AND device_id = ?4
           AND revoked_at IS NOT NULL
           AND expires_at > ?6
           AND (?6 - revoked_at) <= ?8
       )
       AND (
         SELECT COUNT(*)
         FROM refresh_tokens
         WHERE family_id = ?2
           AND revoked_at IS NULL
           AND expires_at > ?6
       ) BETWEEN 1 AND ?9
       AND NOT EXISTS (
         SELECT 1
         FROM refresh_tokens
         WHERE family_id = ?2
           AND revoked_at IS NULL
           AND expires_at > ?6
           AND device_id != ?4
       )`,
    )
    .bind(
      tokenHash,
      row.family_id,
      row.user_id,
      callerDeviceId,
      nowMs + REFRESH_TOKEN_TTL_MS,
      nowMs,
      row.token_hash,
      REFRESH_ROTATION_GRACE_MS,
      MAX_ACTIVE_FAMILY_TOKENS - 1,
    )
    .run()

  if ((insertRes.meta.changes ?? 0) === 1) {
    return { status: 'issued', accessToken, refreshToken }
  }

  // Exceeding the grace burst cap, cross-device replay, or logged-out replay all trigger family revocation.
  return { status: 'reused' }
}

async function rotateSessionTokensAtomically(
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
  const tokenHash = await sha256HexString(refreshToken)
  const orphanCutoffMs = nowMs - REFRESH_ROTATION_GRACE_MS
  const orphanRevokedAtMs = Math.max(0, orphanCutoffMs - 1)
  const [revokeRes, insertRes] = await db.batch([
    db
      .prepare(
        'UPDATE refresh_tokens SET revoked_at = ?1 WHERE token_hash = ?2 AND revoked_at IS NULL',
      )
      .bind(nowMs, previousTokenHash),
    db
      .prepare(
        `INSERT INTO refresh_tokens(
           token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at
         )
         SELECT ?1, ?2, ?3, ?4, ?5, NULL, ?6
         WHERE changes() = 1`,
      )
      .bind(tokenHash, familyId, userId, deviceId, nowMs + REFRESH_TOKEN_TTL_MS, nowMs),
    // Prune older orphaned active siblings from past grace windows once the grace period has
    // elapsed so they cannot accumulate toward MAX_ACTIVE_FAMILY_TOKENS or stay usable for 90d.
    db
      .prepare(
        `UPDATE refresh_tokens
         SET revoked_at = ?1
         WHERE family_id = ?2
           AND token_hash != ?3
           AND revoked_at IS NULL
           AND created_at < ?4
           AND EXISTS (SELECT 1 FROM refresh_tokens WHERE token_hash = ?3)`,
      )
      .bind(orphanRevokedAtMs, familyId, tokenHash, orphanCutoffMs),
  ])

  if ((revokeRes.meta.changes ?? 0) !== 1 || (insertRes.meta.changes ?? 0) !== 1) {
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
      await bestEffortCloseWebSockets(env, row.user_id, 'session_revoked')
    }
  }

  return noStoreJson({ ok: true })
}

export async function deleteAccountData(env: Env, userId: string): Promise<void> {
  // 1. Read external revocation credentials (Apple refresh tokens & Polar subscription ID)
  //    into memory BEFORE deleting D1 records so concurrent requests cannot race against
  //    external network calls or DO/R2 purges.
  const appleRefreshTokens = await readAppleRefreshTokensForUser(env, userId)
  const polarSubscriptionId = await readPolarSubscriptionIdForUser(env, userId)

  // 2. Immediately delete D1 auth/account/entitlement rows (preserving persistent anti-abuse
  //    tables `trial_claims` and `revoked_apple_transactions`) so concurrent requests
  //    immediately fail `verifyJwtAccountExists` before DO/R2 deletion begins.
  if (env.DB) {
    await env.DB.batch([
      env.DB.prepare('DELETE FROM oauth_codes WHERE user_id = ?1').bind(userId),
      env.DB.prepare('DELETE FROM refresh_tokens WHERE user_id = ?1').bind(userId),
      env.DB.prepare('DELETE FROM auth_identities WHERE user_id = ?1').bind(userId),
      env.DB.prepare('DELETE FROM users WHERE id = ?1').bind(userId),
    ])
    try {
      await env.DB.prepare('DELETE FROM user_entitlements WHERE user_id = ?1').bind(userId).run()
    } catch {
      // Ignore if entitlements table has not been migrated yet.
    }
  }

  // 3-5. Close DO WebSockets, delete DO data, and purge R2 prefix.
  // Always run external Apple & Polar revocations in `finally` once D1 deletion commits so a
  // transient DO or R2 failure never leaves a deleted account actively billed by Polar or with
  // an unrevoked Apple refresh token.
  try {
    await bestEffortCloseWebSockets(env, userId, 'account_deleted')

    const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(userId))
    await stub.deleteAllData()

    const prefix = `users/${userId}/`
    let cursor: string | undefined
    do {
      const listed = await env.ASSETS.list({ prefix, cursor, limit: 1000 })
      if (listed.objects.length > 0) {
        await env.ASSETS.delete(listed.objects.map((o) => o.key))
      }
      cursor = listed.truncated ? listed.cursor : undefined
    } while (cursor)
  } finally {
    try {
      await revokeAppleRefreshTokens(env, appleRefreshTokens)
    } catch (err) {
      console.error('[oauth] apple token revocation failed during account deletion:', err)
    }
    try {
      await revokePolarSubscriptionById(env, polarSubscriptionId)
    } catch (err) {
      console.error('[oauth] polar subscription cancellation failed during account deletion:', err)
    }
  }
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

async function readAppleRefreshTokensForUser(env: Env, userId: string): Promise<string[]> {
  if (!env.DB || !canSignAppleClientSecret(env)) return []
  let rows: { provider_refresh_token: string | null }[] = []
  try {
    const result = await env.DB.prepare(
      `SELECT provider_refresh_token FROM auth_identities
       WHERE user_id = ?1 AND provider = 'apple' AND provider_refresh_token IS NOT NULL`,
    )
      .bind(userId)
      .all<{ provider_refresh_token: string | null }>()
    rows = result.results ?? []
  } catch {
    // Ignore if 0005_apple_refresh_token migration has not been applied yet.
    return []
  }

  const tokens: string[] = []
  for (const row of rows) {
    const raw = row.provider_refresh_token?.trim() ?? ''
    if (!raw) continue
    const decrypted = await decryptProviderRefreshToken(env, raw)
    if (decrypted && decrypted.trim().length > 0) {
      tokens.push(decrypted.trim())
    }
  }
  return tokens
}

async function revokeAppleRefreshTokens(env: Env, tokens: string[]): Promise<void> {
  if (tokens.length === 0 || !canSignAppleClientSecret(env)) return

  const clientIds = [
    ...new Set(
      [env.APPLE_CLIENT_ID?.trim(), getAppleNativeClientId(env)].filter(
        (id): id is string => Boolean(id && id.length > 0),
      ),
    ),
  ]
  if (clientIds.length === 0) return

  let revokeUrl: string
  try {
    revokeUrl = resolveOAuthUrl(env.APPLE_REVOKE_URL, DEFAULT_APPLE_REVOKE_URL, env)
  } catch (err) {
    console.error('[oauth] invalid apple revoke URL configuration:', err)
    return
  }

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
        })
        if (resp.ok) break
      } catch {
        // Best-effort revocation so account deletion always completes even if Apple is unreachable.
      }
    }
  }
}

async function readPolarSubscriptionIdForUser(env: Env, userId: string): Promise<string | null> {
  if (!env.DB || !env.POLAR_ACCESS_TOKEN?.trim()) return null
  try {
    const row = await env.DB.prepare(
      `SELECT provider, status, provider_subscription_id
       FROM user_entitlements WHERE user_id = ?1`,
    )
      .bind(userId)
      .first<{
        provider: string | null
        status: string
        provider_subscription_id: string | null
      }>()
    if (
      row?.provider === 'polar' &&
      row.provider_subscription_id &&
      (row.status === 'active' || row.status === 'past_due')
    ) {
      return row.provider_subscription_id
    }
  } catch {
    // Ignore if entitlements table has not been migrated yet.
  }
  return null
}

async function revokePolarSubscriptionById(
  env: Env,
  subscriptionId: string | null,
): Promise<void> {
  if (!subscriptionId || !env.POLAR_ACCESS_TOKEN?.trim()) return
  try {
    await fetch(
      `${getPolarApiBase(env)}/v1/subscriptions/${encodeURIComponent(subscriptionId)}`,
      {
        method: 'DELETE',
        headers: {
          Authorization: `Bearer ${env.POLAR_ACCESS_TOKEN.trim()}`,
          Accept: 'application/json',
        },
      },
    )
  } catch {
    // Best-effort cancellation: never block user-requested account deletion.
  }
}

async function upsertOAuthUser(
  env: Env,
  provider: OAuthProvider,
  providerSub: string,
  email: string | null,
  emailVerified: boolean,
  now: number,
  providerRefreshToken: string | null = null,
): Promise<string> {
  const db = env.DB!
  const verifiedFlag = email && emailVerified ? 1 : 0
  const verifiedEmail = verifiedFlag === 1 ? email : null
  const encryptedRefreshToken = providerRefreshToken
    ? await encryptProviderRefreshToken(env, providerRefreshToken)
    : null

  const existing = await db
    .prepare('SELECT user_id FROM auth_identities WHERE provider = ?1 AND provider_sub = ?2')
    .bind(provider, providerSub)
    .first<{ user_id: string }>()

  if (existing) {
    if (verifiedEmail) {
      await db.batch([
        db
          .prepare('UPDATE auth_identities SET email = ?1 WHERE provider = ?2 AND provider_sub = ?3')
          .bind(verifiedEmail, provider, providerSub),
        db
          .prepare('UPDATE users SET email = ?1, email_verified = 1 WHERE id = ?2')
          .bind(verifiedEmail, existing.user_id),
      ])
    } else {
      // Never promote an unverified login to email_verified = 1; clear any unverified email.
      await db
        .prepare('UPDATE users SET email = NULL, email_verified = 0 WHERE id = ?1 AND email_verified = 0')
        .bind(existing.user_id)
        .run()
    }
    if (encryptedRefreshToken) {
      try {
        await db
          .prepare(
            'UPDATE auth_identities SET provider_refresh_token = ?1 WHERE provider = ?2 AND provider_sub = ?3',
          )
          .bind(encryptedRefreshToken, provider, providerSub)
          .run()
      } catch {
        // Ignore if 0005_apple_refresh_token migration has not been applied yet.
      }
    }
    return existing.user_id
  }

  const userId = `usr_${randomToken(16)}`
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
  if (encryptedRefreshToken) {
    try {
      await db
        .prepare(
          'UPDATE auth_identities SET provider_refresh_token = ?1 WHERE provider = ?2 AND provider_sub = ?3',
        )
        .bind(encryptedRefreshToken, provider, providerSub)
        .run()
    } catch {
      // Ignore if 0005_apple_refresh_token migration has not been applied yet.
    }
  }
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
): Promise<{ sub: string; email: string | null; emailVerified: boolean }> {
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
  })
  if (!resp.ok) {
    throw new Error(`google token endpoint returned ${resp.status}`)
  }
  const data = (await resp.json()) as { id_token?: unknown }
  if (typeof data.id_token !== 'string') {
    throw new Error('google token response missing id_token')
  }

  const claims = await verifyOidcIdToken({
    idToken: data.id_token,
    jwksUrl,
    allowedIssuers: ['https://accounts.google.com', 'accounts.google.com'],
    expectedAudience: env.GOOGLE_CLIENT_ID!,
    expectedNonce,
  })
  const { email, emailVerified } = extractVerifiedOidcEmail(claims)
  return { sub: String(claims.sub), email, emailVerified }
}

async function exchangeAppleCode(
  env: Env,
  code: string,
  callbackUrl: string,
  expectedNonce: string,
): Promise<{ sub: string; email: string | null; emailVerified: boolean; refreshToken: string | null }> {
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
  })
  if (!resp.ok) {
    throw new Error(`apple token endpoint returned ${resp.status}`)
  }
  const data = (await resp.json()) as { id_token?: unknown; refresh_token?: unknown }
  if (typeof data.id_token !== 'string') {
    throw new Error('apple token response missing id_token')
  }

  const claims = await verifyOidcIdToken({
    idToken: data.id_token,
    jwksUrl,
    allowedIssuers: ['https://appleid.apple.com'],
    expectedAudience: env.APPLE_CLIENT_ID!,
    expectedNonce,
  })
  const { email, emailVerified } = extractVerifiedOidcEmail(claims)
  const refreshToken =
    typeof data.refresh_token === 'string' && data.refresh_token.length > 0
      ? data.refresh_token
      : null
  return { sub: String(claims.sub), email, emailVerified, refreshToken }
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

function parseCacheControlMaxAgeSec(cacheControl: string | null): number {
  if (!cacheControl) return JWKS_DEFAULT_TTL_SEC
  const match = /(?:^|,)\s*max-age\s*=\s*(\d+)/i.exec(cacheControl)
  if (!match) return JWKS_DEFAULT_TTL_SEC
  const parsed = Number.parseInt(match[1], 10)
  if (!Number.isFinite(parsed)) return JWKS_DEFAULT_TTL_SEC
  return Math.max(JWKS_MIN_TTL_SEC, Math.min(JWKS_MAX_TTL_SEC, parsed))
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

async function fetchJwksWithCaching(
  jwksUrl: string,
  kid: string,
  alg: 'RS256' | 'ES256',
  nowMs = Date.now(),
): Promise<JwkKey | null> {
  const cached = jwksCache.get(jwksUrl)
  if (cached && cached.expiresAtMs > nowMs) {
    const hit = matchJwk(cached.keys, kid, alg)
    if (hit) return hit
    // Unknown kid while cache is fresh: apply cooldown so dummy-kid traffic cannot amplify fetches.
    if (nowMs - cached.lastUnknownKidFetchMs < JWKS_UNKNOWN_KID_COOLDOWN_MS) {
      return null
    }
  }

  const jwksResp = await fetch(jwksUrl)
  if (!jwksResp.ok) {
    throw new Error(`jwks fetch failed: ${jwksResp.status}`)
  }
  const jwks = (await jwksResp.json()) as { keys?: JwkKey[] }
  const keys = Array.isArray(jwks?.keys) ? jwks.keys : []
  const ttlSec = parseCacheControlMaxAgeSec(jwksResp.headers.get('Cache-Control'))
  const matched = matchJwk(keys, kid, alg)
  jwksCache.set(jwksUrl, {
    keys,
    expiresAtMs: nowMs + ttlSec * 1000,
    lastUnknownKidFetchMs: matched ? (cached?.lastUnknownKidFetchMs ?? 0) : nowMs,
  })
  return matched
}

export async function verifyOidcIdToken(opts: {
  idToken: string
  jwksUrl: string
  allowedIssuers: string[]
  expectedAudience: string
  expectedNonce?: string
  requireNonce?: boolean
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

  const nowSec = Math.floor(Date.now() / 1000)
  if (typeof payload.exp !== 'number' || !Number.isFinite(payload.exp) || payload.exp <= nowSec) {
    throw new Error('expired id_token')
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

  const matched = await fetchJwksWithCaching(opts.jwksUrl, header.kid, header.alg)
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
