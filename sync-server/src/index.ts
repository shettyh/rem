import { handleAppleWebhook, handleVerifyAppleTransaction } from './appleBilling'
import { authenticateRequest, sha256HexBytes, verifyJwtAccountExists } from './auth'
import { renderCloudPage } from './cloudPage'
import { checkSyncEntitlement, getAccountInfo, handleStartTrial } from './entitlements'
import { handleGoogleRtdnWebhook, handleVerifyGooglePurchase } from './googleBilling'
import {
  applySecurityHeaders,
  BodyTooLargeError,
  checkRateLimit,
  getClientIp,
  noStoreJson,
  peekRateLimit,
  readJsonWithCap,
  readReaderWithCap,
  readStreamWithCap,
} from './http'
import { renderPrivacyPage, renderSupportPage, renderTermsPage } from './legalPages'
import { cleanupExpiredRecords } from './maintenance'
import {
  deleteAccountData,
  getAuthProviders,
  handleAppleNativeAuth,
  handleLogout,
  handleOAuthCallback,
  handleOAuthStart,
  handleTokenExchange,
  handleTokenRefresh,
} from './oauth'
import {
  handleCreatePolarCheckout,
  handleCreatePolarPortal,
  handlePolarWebhook,
} from './polar'
import type { Env, MissingAssetsRequest, SyncRequest, SyncRpcResult } from './types'
import { UserSyncDO } from './userSyncDo'

export { UserSyncDO }

const SHA256_HEX_RE = /^[0-9a-f]{64}$/
const DEFAULT_MAX_ASSET_BYTES = 10 * 1024 * 1024
const DEFAULT_MAX_USER_QUOTA_BYTES = 500 * 1024 * 1024
const MAX_MISSING_HASHES = 500
const MAX_MISSING_ASSETS_BODY_BYTES = 64 * 1024
const MAX_SYNC_WIRE_BYTES = 4 * 1024 * 1024
const MAX_SYNC_DECOMPRESSED_BYTES = 8 * 1024 * 1024
const GZIP_WRITE_CHUNK_BYTES = 16 * 1024
const MAX_DEVICE_ID_LENGTH = 64
const MAX_ASSET_MIME_LENGTH = 128
const DEFAULT_RATE_LIMIT_AUTH_PER_MIN = 60
const DEFAULT_RATE_LIMIT_WEBHOOK_PER_MIN = 120
const DEFAULT_RATE_LIMIT_SYNC_PER_MIN = 300
const DEFAULT_RATE_LIMIT_BILLING_PER_MIN = 30
const RATE_LIMIT_WINDOW_SECONDS = 60
const TEXT_DECODER = new TextDecoder()

const ALLOWED_ASSET_MIME_TYPES = new Set([
  'image/png',
  'image/jpeg',
  'image/webp',
  'image/gif',
  'image/bmp',
  'image/heic',
  'image/heif',
  'image/avif',
  'image/tiff',
  'audio/mpeg',
  'audio/mp4',
  'audio/ogg',
  'audio/wav',
  'audio/webm',
  'audio/aac',
  'audio/flac',
  'audio/aiff',
  'audio/opus',
])

const ASSET_MIME_ALIASES: Readonly<Record<string, string>> = {
  'audio/x-m4a': 'audio/mp4',
  'audio/m4a': 'audio/mp4',
  'audio/mp3': 'audio/mpeg',
  'audio/x-wav': 'audio/wav',
  'audio/x-aiff': 'audio/aiff',
}

export function sanitizeAssetContentType(raw: string | null | undefined): string {
  if (!raw) return 'application/octet-stream'
  const mediaType = raw.split(';')[0].trim().toLowerCase()
  if (mediaType.length === 0 || mediaType.length > MAX_ASSET_MIME_LENGTH) {
    return 'application/octet-stream'
  }
  const canonical = Object.prototype.hasOwnProperty.call(ASSET_MIME_ALIASES, mediaType)
    ? ASSET_MIME_ALIASES[mediaType]
    : mediaType
  return ALLOWED_ASSET_MIME_TYPES.has(canonical) ? canonical : 'application/octet-stream'
}

type ReadBodyResult =
  | { status: 'ok'; text: string }
  | { status: 'too_large' }
  | { status: 'invalid_gzip' }
  | { status: 'unsupported_encoding' }

function concatChunks(chunks: Uint8Array[], totalBytes: number): Uint8Array {
  if (chunks.length === 0) return new Uint8Array(0)
  if (chunks.length === 1) return chunks[0]
  const out = new Uint8Array(totalBytes)
  let offset = 0
  for (const chunk of chunks) {
    out.set(chunk, offset)
    offset += chunk.byteLength
  }
  return out
}

async function readReaderResult(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  maxBytes: number,
  initialChunks: Uint8Array[] = [],
  initialBytes = 0,
): Promise<{ status: 'ok'; bytes: Uint8Array } | { status: 'too_large' } | { status: 'error' }> {
  try {
    const bytes = await readReaderWithCap(reader, maxBytes, initialChunks, initialBytes)
    return { status: 'ok', bytes }
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return { status: 'too_large' }
    }
    return { status: 'error' }
  }
}

async function readSyncRequestText(request: Request): Promise<ReadBodyResult> {
  const rawEncoding = request.headers.get('Content-Encoding')
  const encodings = rawEncoding
    ? rawEncoding
        .split(',')
        .map((part) => part.trim().toLowerCase())
        .filter((part) => part.length > 0 && part !== 'identity')
    : []

  const contentLengthHeader = request.headers.get('Content-Length')
  const declaredLen = contentLengthHeader ? Number.parseInt(contentLengthHeader, 10) : Number.NaN

  if (encodings.length === 0) {
    if (Number.isFinite(declaredLen) && declaredLen > MAX_SYNC_WIRE_BYTES) {
      await request.body?.cancel().catch(() => {})
      return { status: 'too_large' }
    }
    if (!request.body) {
      return { status: 'ok', text: '' }
    }
    const read = await readReaderResult(request.body.getReader(), MAX_SYNC_WIRE_BYTES)
    if (read.status === 'too_large') return read
    if (read.status === 'error') return { status: 'ok', text: '' }
    return { status: 'ok', text: TEXT_DECODER.decode(read.bytes) }
  }

  if (encodings.length !== 1 || (encodings[0] !== 'gzip' && encodings[0] !== 'x-gzip')) {
    await request.body?.cancel().catch(() => {})
    return { status: 'unsupported_encoding' }
  }

  if (Number.isFinite(declaredLen) && declaredLen > MAX_SYNC_WIRE_BYTES) {
    await request.body?.cancel().catch(() => {})
    return { status: 'too_large' }
  }
  if (!request.body) {
    return { status: 'ok', text: '' }
  }

  // Peek the first 2 bytes to detect whether the body is raw gzip (magic 0x1f 0x8b)
  // or was already auto-decompressed by the runtime/proxy.
  const bodyReader = request.body.getReader()
  const prefixChunks: Uint8Array[] = []
  let prefixBytes = 0
  let reachedEof = false

  try {
    while (prefixBytes < 2) {
      const { value, done } = await bodyReader.read()
      if (done) {
        reachedEof = true
        break
      }
      if (!value || value.byteLength === 0) continue
      prefixBytes += value.byteLength
      if (prefixBytes > MAX_SYNC_DECOMPRESSED_BYTES) {
        await bodyReader.cancel().catch(() => {})
        try {
          bodyReader.releaseLock()
        } catch {
          // ignore
        }
        bodyReader.closed.catch(() => {})
        return { status: 'too_large' }
      }
      prefixChunks.push(value)
    }
  } catch {
    await bodyReader.cancel().catch(() => {})
    try {
      bodyReader.releaseLock()
    } catch {
      // ignore
    }
    bodyReader.closed.catch(() => {})
    return { status: 'invalid_gzip' }
  }

  const prefix = concatChunks(prefixChunks, prefixBytes)
  const isGzipMagic = prefix.byteLength >= 2 && prefix[0] === 0x1f && prefix[1] === 0x8b

  if (!isGzipMagic) {
    if (reachedEof) {
      try {
        bodyReader.releaseLock()
      } catch {
        // ignore
      }
      bodyReader.closed.catch(() => {})
      return { status: 'ok', text: TEXT_DECODER.decode(prefix) }
    }
    const read = await readReaderResult(
      bodyReader,
      MAX_SYNC_DECOMPRESSED_BYTES,
      [prefix],
      prefix.byteLength,
    )
    if (read.status === 'too_large') return read
    if (read.status === 'error') return { status: 'ok', text: '' }
    return { status: 'ok', text: TEXT_DECODER.decode(read.bytes) }
  }

  let compressedBytes: Uint8Array
  if (reachedEof) {
    try {
      bodyReader.releaseLock()
    } catch {
      // ignore
    }
    bodyReader.closed.catch(() => {})
    if (prefix.byteLength > MAX_SYNC_WIRE_BYTES) {
      return { status: 'too_large' }
    }
    compressedBytes = prefix
  } else {
    const compressedRead = await readReaderResult(
      bodyReader,
      MAX_SYNC_WIRE_BYTES,
      [prefix],
      prefix.byteLength,
    )
    if (compressedRead.status === 'too_large') {
      return { status: 'too_large' }
    }
    if (compressedRead.status === 'error') {
      return { status: 'invalid_gzip' }
    }
    compressedBytes = compressedRead.bytes
  }

  // RFC 1952: minimal valid gzip member is 10-byte header + 8-byte trailer (18 bytes),
  // with compression method byte (index 2) === 8 (deflate) and reserved FLG bits 5..7 === 0.
  if (
    compressedBytes.byteLength < 18 ||
    compressedBytes[2] !== 0x08 ||
    (compressedBytes[3] & 0xe0) !== 0
  ) {
    return { status: 'invalid_gzip' }
  }

  const ds = new DecompressionStream('gzip')
  const writer = ds.writable.getWriter()
  writer.closed.catch(() => {})
  writer.ready.catch(() => {})
  const outReader = ds.readable.getReader()
  outReader.closed.catch(() => {})

  let stopWriting = false
  const writePromise = (async (): Promise<unknown> => {
    try {
      for (let offset = 0; offset < compressedBytes.byteLength; offset += GZIP_WRITE_CHUNK_BYTES) {
        if (stopWriting) break
        await writer.ready
        if (stopWriting) break
        const end = Math.min(offset + GZIP_WRITE_CHUNK_BYTES, compressedBytes.byteLength)
        const writeOp = writer.write(compressedBytes.subarray(offset, end))
        writer.ready.catch(() => {})
        await writeOp
      }
      if (!stopWriting) {
        await writer.close()
      }
      return null
    } catch (err) {
      return err
    } finally {
      writer.ready.catch(() => {})
      writer.closed.catch(() => {})
      try {
        writer.releaseLock()
      } catch {
        // ignore
      }
      writer.ready.catch(() => {})
      writer.closed.catch(() => {})
    }
  })()

  const decompressed = await readReaderResult(outReader, MAX_SYNC_DECOMPRESSED_BYTES)
  if (decompressed.status === 'too_large') {
    stopWriting = true
    await writer.abort().catch(() => {})
    await writePromise
    return { status: 'too_large' }
  }
  if (decompressed.status === 'error') {
    stopWriting = true
    await writer.abort().catch(() => {})
    await writePromise
    return { status: 'invalid_gzip' }
  }

  const writeErr = await writePromise
  if (writeErr !== null) {
    return { status: 'invalid_gzip' }
  }

  return { status: 'ok', text: TEXT_DECODER.decode(decompressed.bytes) }
}

function jsonResponse(
  body: unknown,
  status = 200,
  extraHeaders?: Record<string, string>,
): Response {
  return noStoreJson(body, status, extraHeaders)
}

function rateLimitExceededResponse(retryAfterSec: number): Response {
  return noStoreJson(
    { error: 'rate_limit_exceeded', message: 'too many requests; please retry later' },
    429,
    { 'Retry-After': String(Math.max(1, Math.floor(retryAfterSec))) },
  )
}

function isHttpsRequest(request: Request): boolean {
  try {
    return new URL(request.url).protocol === 'https:'
  } catch {
    return false
  }
}

function shouldNoStoreResponse(pathname: string): boolean {
  return pathname.startsWith('/v1/') || pathname === '/premium' || pathname === '/cloud'
}

function methodNotAllowedResponse(allow: string): Response {
  return noStoreJson({ error: 'method_not_allowed' }, 405, { Allow: allow })
}

function parsePositiveInt(raw: string | undefined, fallback: number): number {
  if (!raw) return fallback
  const parsed = Number.parseInt(raw, 10)
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback
}

function assetR2Key(userId: string, hash: string): string {
  return `users/${userId}/assets/${hash}`
}

function isDurableObjectQuotaError(err: unknown): boolean {
  if (typeof err === 'object' && err !== null && (err as { overloaded?: unknown }).overloaded === true) {
    return true
  }
  const message = err instanceof Error ? err.message : String(err ?? '')
  return /exceeded allowed rows|free tier|daily free limit|storage (limit|quota) exceeded|SQLITE_FULL|overloaded/i.test(
    message,
  )
}

function storageErrorResponse(context: string, err: unknown): Response {
  console.error(`[sync-server] ${context} failed:`, err)
  if (isDurableObjectQuotaError(err)) {
    return jsonResponse(
      {
        error: 'storage_limit_exceeded',
        message: 'sync storage temporarily unavailable (server storage limit exceeded)',
      },
      503,
      { 'Cache-Control': 'no-store', 'Retry-After': '60' },
    )
  }
  return jsonResponse({ error: 'internal_error', message: 'sync storage error' }, 500)
}

function normalizePathname(raw: string): string {
  if (raw.length <= 1) return raw
  const collapsed = raw.replace(/\/{2,}/g, '/')
  return collapsed.length > 1 ? collapsed.replace(/\/+$/, '') || '/' : collapsed
}

function stripBodyForHead(method: string, response: Response): Response {
  if (method !== 'HEAD') return response
  return new Response(null, {
    status: response.status,
    statusText: response.statusText,
    headers: response.headers,
  })
}

async function handleRequest(request: Request, env: Env, url: URL, pathname: string): Promise<Response> {
  const isGetOrHead = request.method === 'GET' || request.method === 'HEAD'

  if (isGetOrHead && pathname === '/health') {
    return stripBodyForHead(request.method, jsonResponse({ ok: true }))
  }

  if (isGetOrHead && (pathname === '/' || pathname === '/sync')) {
    return new Response(null, {
      status: 302,
      headers: {
        Location: '/premium',
        'Cache-Control': 'public, max-age=300',
      },
    })
  }

  if (isGetOrHead && (pathname === '/premium' || pathname === '/cloud')) {
    return stripBodyForHead(request.method, await renderCloudPage(env))
  }

  if (isGetOrHead && pathname === '/privacy') {
    return stripBodyForHead(request.method, renderPrivacyPage())
  }

  if (isGetOrHead && pathname === '/terms') {
    return stripBodyForHead(request.method, renderTermsPage())
  }

  if (isGetOrHead && pathname === '/support') {
    return stripBodyForHead(request.method, renderSupportPage())
  }

  if (!pathname.startsWith('/v1/')) {
    return jsonResponse({ error: 'not_found' }, 404)
  }

  const clientIp = getClientIp(request)
  const authLimit = parsePositiveInt(env.RATE_LIMIT_AUTH_PER_MIN, DEFAULT_RATE_LIMIT_AUTH_PER_MIN)

  // Public auth routes (never fall through to authenticateRequest / auth-fail:ip:*)
  if (pathname === '/v1/auth/providers') {
    if (!isGetOrHead) {
      return methodNotAllowedResponse('GET, HEAD')
    }
    const providersLimit = Math.max(authLimit * 5, 300)
    const rl = await checkRateLimit(
      env.DB,
      `auth-providers:ip:${clientIp}`,
      providersLimit,
      RATE_LIMIT_WINDOW_SECONDS,
    )
    if (!rl.allowed) {
      return stripBodyForHead(request.method, rateLimitExceededResponse(rl.retryAfterSec))
    }
    return stripBodyForHead(request.method, jsonResponse(getAuthProviders(env)))
  }

  if (pathname.startsWith('/v1/auth/')) {
    const rl = await checkRateLimit(
      env.DB,
      `auth:ip:${clientIp}`,
      authLimit,
      RATE_LIMIT_WINDOW_SECONDS,
      undefined,
      { failClosed: true },
    )
    if (!rl.allowed) {
      return rateLimitExceededResponse(rl.retryAfterSec)
    }

    const oauthStartMatch = /^\/v1\/auth\/([a-z]+)\/start$/.exec(pathname)
    if (oauthStartMatch) {
      if (request.method !== 'GET') return methodNotAllowedResponse('GET')
      return handleOAuthStart(request, env, oauthStartMatch[1])
    }

    const oauthCallbackMatch = /^\/v1\/auth\/([a-z]+)\/callback$/.exec(pathname)
    if (oauthCallbackMatch) {
      if (request.method !== 'GET' && request.method !== 'POST') {
        return methodNotAllowedResponse('GET, POST')
      }
      return handleOAuthCallback(request, env, oauthCallbackMatch[1])
    }

    if (pathname === '/v1/auth/exchange') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleTokenExchange(request, env)
    }

    if (pathname === '/v1/auth/apple/native') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleAppleNativeAuth(request, env)
    }

    if (pathname === '/v1/auth/refresh') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleTokenRefresh(request, env)
    }

    if (pathname === '/v1/auth/logout') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleLogout(request, env)
    }

    return jsonResponse({ error: 'not_found' }, 404)
  }

  // Public webhook routes (never fall through to authenticateRequest / auth-fail:ip:*)
  if (pathname.startsWith('/v1/webhooks/')) {
    const webhookLimit = parsePositiveInt(
      env.RATE_LIMIT_WEBHOOK_PER_MIN,
      DEFAULT_RATE_LIMIT_WEBHOOK_PER_MIN,
    )
    const rl = await checkRateLimit(
      env.DB,
      `webhook:ip:${clientIp}`,
      webhookLimit,
      RATE_LIMIT_WINDOW_SECONDS,
    )
    if (!rl.allowed) {
      return rateLimitExceededResponse(rl.retryAfterSec)
    }

    if (pathname === '/v1/webhooks/polar') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handlePolarWebhook(request, env)
    }

    if (pathname === '/v1/webhooks/apple') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleAppleWebhook(request, env)
    }

    if (pathname === '/v1/webhooks/google-rtdn') {
      if (request.method !== 'POST') return methodNotAllowedResponse('POST')
      return handleGoogleRtdnWebhook(request, env)
    }

    return jsonResponse({ error: 'not_found' }, 404)
  }

  if (pathname === '/v1/waitlist') {
    if (request.method !== 'POST') {
      return methodNotAllowedResponse('POST')
    }
    return jsonResponse(
      {
        error: 'waitlist_retired',
        message:
          'The early-access waitlist has been retired. Start a 30-day free trial at /premium.',
        premiumUrl: `${url.origin}/premium`,
      },
      410,
    )
  }

  // Authenticated routes: peek auth-fail:ip:* BEFORE verifying tokens or querying D1 users
  // so throttled IPs cannot brute-force credentials or burn extra D1 writes.
  const failBucketKey = `auth-fail:ip:${clientIp}`
  const failPeek = await peekRateLimit(env.DB, failBucketKey, authLimit, RATE_LIMIT_WINDOW_SECONDS)
  if (!failPeek.allowed) {
    return rateLimitExceededResponse(failPeek.retryAfterSec)
  }

  const auth = await authenticateRequest(request, env)
  if (!auth) {
    const rl = await checkRateLimit(env.DB, failBucketKey, authLimit, RATE_LIMIT_WINDOW_SECONDS)
    if (!rl.allowed) {
      return rateLimitExceededResponse(rl.retryAfterSec)
    }
    return jsonResponse({ error: 'unauthorized' }, 401)
  }

  if (auth.authMethod === 'jwt') {
    const exists = await verifyJwtAccountExists(env, auth.userId, auth.familyId)
    if (!exists) {
      const rl = await checkRateLimit(env.DB, failBucketKey, authLimit, RATE_LIMIT_WINDOW_SECONDS)
      if (!rl.allowed) {
        return rateLimitExceededResponse(rl.retryAfterSec)
      }
      return jsonResponse({ error: 'account_not_found' }, 401)
    }
  }

  const syncLimit = parsePositiveInt(env.RATE_LIMIT_SYNC_PER_MIN, DEFAULT_RATE_LIMIT_SYNC_PER_MIN)
  const syncRl = await checkRateLimit(
    env.DB,
    `sync:user:${auth.userId}`,
    syncLimit,
    RATE_LIMIT_WINDOW_SECONDS,
  )
  if (!syncRl.allowed) {
    return rateLimitExceededResponse(syncRl.retryAfterSec)
  }

  if (pathname === '/v1/account') {
    if (request.method === 'GET') {
      const info = await getAccountInfo(env, auth.userId, auth.authMethod)
      return jsonResponse(info)
    }
    if (request.method === 'DELETE') {
      if (auth.authMethod === 'dev_token') {
        return jsonResponse(
          {
            error: 'dev_token_forbidden',
            message: 'account deletion is not permitted with dev token authentication',
          },
          403,
        )
      }
      try {
        await deleteAccountData(env, auth.userId)
        return jsonResponse({ deleted: true })
      } catch (err) {
        return storageErrorResponse('DELETE /v1/account', err)
      }
    }
  }

  if (pathname === '/v1/trial/start' || pathname.startsWith('/v1/billing/')) {
    const billingLimit = parsePositiveInt(
      env.RATE_LIMIT_BILLING_PER_MIN,
      DEFAULT_RATE_LIMIT_BILLING_PER_MIN,
    )
    const billingRl = await checkRateLimit(
      env.DB,
      `billing:user:${auth.userId}`,
      billingLimit,
      RATE_LIMIT_WINDOW_SECONDS,
    )
    if (!billingRl.allowed) {
      return rateLimitExceededResponse(billingRl.retryAfterSec)
    }
  }

  if (request.method === 'POST' && pathname === '/v1/trial/start') {
    return handleStartTrial(env, auth.userId, auth.authMethod)
  }

  if (request.method === 'POST' && pathname === '/v1/billing/polar/checkout') {
    return handleCreatePolarCheckout(request, env, auth.userId, auth.authMethod)
  }

  if (request.method === 'POST' && pathname === '/v1/billing/polar/portal') {
    return handleCreatePolarPortal(env, auth.userId, auth.authMethod)
  }

  if (request.method === 'POST' && pathname === '/v1/billing/apple/verify') {
    return handleVerifyAppleTransaction(request, env, auth.userId, auth.authMethod)
  }

  if (request.method === 'POST' && pathname === '/v1/billing/google/verify') {
    return handleVerifyGooglePurchase(request, env, auth.userId, auth.authMethod)
  }

  const entitlement = await checkSyncEntitlement(env, auth.userId, auth.authMethod)
  if (!entitlement.syncEnabled) {
    return jsonResponse(
      {
        error: 'subscription_required',
        state: entitlement.entitlement.state,
        message: 'Cloud sync requires an active rem Premium plan or free trial.',
        upgradeUrl: entitlement.upgradeUrl,
      },
      402,
    )
  }

  const getUserSyncStub = () => env.USER_SYNC.get(env.USER_SYNC.idFromName(auth.userId))

  if (request.method === 'GET' && pathname === '/v1/sync/ws') {
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return jsonResponse(
        { error: 'upgrade_required', message: 'WebSocket upgrade required' },
        426,
        { Upgrade: 'websocket' },
      )
    }
    const deviceId = request.headers.get('X-Rem-Device-Id')?.trim() ?? ''
    if (deviceId.length === 0 || deviceId.length > MAX_DEVICE_ID_LENGTH) {
      return jsonResponse(
        { error: 'invalid_device_id', message: 'missing or invalid X-Rem-Device-Id header' },
        400,
      )
    }
    try {
      const wsHeaders = new Headers(request.headers)
      wsHeaders.delete('Authorization')
      wsHeaders.delete('Cookie')
      wsHeaders.set('X-Rem-Device-Id', deviceId)
      wsHeaders.set('X-Rem-User-Id', auth.userId)
      if (auth.familyId) {
        wsHeaders.set('X-Rem-Family-Id', auth.familyId)
      } else {
        wsHeaders.delete('X-Rem-Family-Id')
      }
      const wsRequest = new Request('https://user-sync.internal/ws', {
        method: 'GET',
        headers: wsHeaders,
      })
      return await getUserSyncStub().fetch(wsRequest)
    } catch (err) {
      return storageErrorResponse('GET /v1/sync/ws', err)
    }
  }

  if (request.method === 'GET' && pathname === '/v1/bootstrap') {
    const stub = getUserSyncStub()
    let bootstrap
    try {
      bootstrap = await stub.getBootstrapInfo()
    } catch (err) {
      return storageErrorResponse('GET /v1/bootstrap', err)
    }
    if (!bootstrap) {
      return jsonResponse({ error: 'no_snapshot' }, 404)
    }
    let object
    try {
      object = await env.ASSETS.get(bootstrap.snapshotR2Key)
    } catch (err) {
      return storageErrorResponse('GET /v1/bootstrap R2 get', err)
    }
    if (!object) {
      // Self-heal when DO metadata points to a missing R2 snapshot while full op history is retained.
      try {
        if (typeof stub.rebuildMissingSnapshot === 'function') {
          const rebuilt = await stub.rebuildMissingSnapshot(bootstrap.snapshotR2Key)
          if (rebuilt) {
            bootstrap = rebuilt
            object = await env.ASSETS.get(rebuilt.snapshotR2Key)
          }
        }
      } catch (err) {
        console.error('[sync-server] GET /v1/bootstrap self-heal failed:', err)
      }
    }
    if (!object) {
      return jsonResponse({ error: 'no_snapshot' }, 404)
    }
    const headers = new Headers()
    headers.set('Content-Type', 'application/json')
    headers.set('Content-Encoding', 'gzip')
    headers.set('X-Rem-Snapshot-Seq', String(bootstrap.snapshotSeq))
    headers.set('Cache-Control', 'no-store')
    if (object.httpEtag) {
      headers.set('ETag', object.httpEtag)
    }
    return new Response(object.body, {
      status: 200,
      headers,
      encodeBody: 'manual',
    } as ResponseInit)
  }

  if (request.method === 'POST' && pathname === '/v1/sync') {
    const readResult = await readSyncRequestText(request)
    if (readResult.status === 'unsupported_encoding') {
      return jsonResponse(
        { error: 'unsupported_content_encoding', message: 'only gzip Content-Encoding is supported' },
        415,
      )
    }
    if (readResult.status === 'too_large') {
      return jsonResponse({ error: 'payload_too_large', message: 'sync request body too large' }, 413)
    }
    if (readResult.status === 'invalid_gzip') {
      return jsonResponse(
        { error: 'invalid_gzip', message: 'failed to decompress gzip sync request body' },
        400,
      )
    }
    let body: SyncRequest
    try {
      body = JSON.parse(readResult.text) as SyncRequest
    } catch {
      return jsonResponse({ error: 'invalid_json' }, 400)
    }
    try {
      const result = (await getUserSyncStub().sync(body, auth.userId)) as SyncRpcResult
      if (result.status === 'invalid') {
        if (result.error === 'storage_quota_exceeded') {
          return jsonResponse(
            { error: 'storage_quota_exceeded', message: 'sync storage quota exceeded' },
            413,
          )
        }
        if (result.error.startsWith('invalid_op_payload')) {
          return jsonResponse({ error: 'invalid_op_payload', message: result.error }, 400)
        }
        if (result.error.startsWith('hlc_clock_drift')) {
          return jsonResponse({ error: 'hlc_clock_drift', message: result.error }, 400)
        }
        return jsonResponse({ error: 'invalid_request', message: result.error }, 400)
      }
      return jsonResponse(result.response)
    } catch (err) {
      return storageErrorResponse('POST /v1/sync', err)
    }
  }

  if (request.method === 'POST' && pathname === '/v1/assets/missing') {
    let body: MissingAssetsRequest
    try {
      body = await readJsonWithCap<MissingAssetsRequest>(request, MAX_MISSING_ASSETS_BODY_BYTES)
    } catch (err) {
      if (err instanceof BodyTooLargeError) {
        return jsonResponse({ error: 'payload_too_large' }, 413)
      }
      return jsonResponse({ error: 'invalid_json' }, 400)
    }
    if (
      !body ||
      !Array.isArray(body.hashes) ||
      body.hashes.length > MAX_MISSING_HASHES ||
      !body.hashes.every((h) => typeof h === 'string' && SHA256_HEX_RE.test(h))
    ) {
      return jsonResponse({ error: 'invalid_hashes' }, 400)
    }
    try {
      const missing = await getUserSyncStub().missingAssets(body.hashes)
      return jsonResponse({ missing })
    } catch (err) {
      return storageErrorResponse('POST /v1/assets/missing', err)
    }
  }

  const assetMatch = /^\/v1\/assets\/([0-9a-f]{64})$/.exec(pathname)
  if (assetMatch) {
    const hash = assetMatch[1]

    if (request.method === 'PUT') {
      const maxAssetBytes = parsePositiveInt(env.MAX_ASSET_BYTES, DEFAULT_MAX_ASSET_BYTES)
      const maxUserQuotaBytes = parsePositiveInt(
        env.MAX_USER_QUOTA_BYTES,
        DEFAULT_MAX_USER_QUOTA_BYTES,
      )

      let bytes: Uint8Array
      try {
        bytes = await readStreamWithCap(request, maxAssetBytes)
      } catch (err) {
        if (err instanceof BodyTooLargeError) {
          return jsonResponse({ error: 'asset_too_large' }, 413)
        }
        return jsonResponse({ error: 'invalid_body' }, 400)
      }
      if (bytes.byteLength === 0) {
        return jsonResponse({ error: 'empty_asset' }, 400)
      }
      if (bytes.byteLength > maxAssetBytes) {
        return jsonResponse({ error: 'asset_too_large' }, 413)
      }

      const computed = await sha256HexBytes(bytes)
      if (computed !== hash) {
        return jsonResponse({ error: 'hash_mismatch' }, 400)
      }

      const mime = sanitizeAssetContentType(request.headers.get('Content-Type'))

      let stub
      let precheck
      try {
        stub = getUserSyncStub()
        precheck = await stub.checkAssetQuota(hash, bytes.byteLength, maxUserQuotaBytes)
      } catch (err) {
        return storageErrorResponse('PUT /v1/assets checkAssetQuota', err)
      }
      if (precheck.status === 'quota_exceeded') {
        return jsonResponse({ error: 'quota_exceeded' }, 413)
      }
      const extStub = stub as unknown as {
        releaseAssetReservation?: (hash: string) => Promise<void>
        deleteUnrecordedAsset?: (userId: string, hash: string) => Promise<void>
        touchAsset?: (hash: string) => Promise<void>
      }
      const r2Key = assetR2Key(auth.userId, hash)
      if (precheck.status === 'already_present') {
        // Heal DO-vs-R2 drift: if DO thinks the asset exists but R2 is missing it, restore the R2 object.
        if (typeof env.ASSETS.head === 'function') {
          try {
            const existingObj = await env.ASSETS.head(r2Key)
            if (!existingObj) {
              await env.ASSETS.put(r2Key, bytes, {
                httpMetadata: { contentType: mime },
              })
              if (auth.authMethod === 'jwt') {
                const stillExists = await verifyJwtAccountExists(env, auth.userId, auth.familyId)
                if (!stillExists) {
                  await env.ASSETS.delete(r2Key).catch((deleteErr) => {
                    console.error(
                      '[sync-server] PUT /v1/assets R2 heal deleted-account cleanup failed:',
                      deleteErr,
                    )
                  })
                  return jsonResponse({ error: 'account_not_found' }, 401)
                }
              }
              if (typeof extStub.touchAsset === 'function') {
                await extStub.touchAsset(hash)
              }
            }
          } catch (err) {
            return storageErrorResponse('PUT /v1/assets R2 heal', err)
          }
        }
        return jsonResponse({ hash, sizeBytes: bytes.byteLength, mime })
      }

      try {
        await env.ASSETS.put(r2Key, bytes, {
          httpMetadata: { contentType: mime },
        })
      } catch (err) {
        if (typeof extStub.releaseAssetReservation === 'function') {
          await extStub.releaseAssetReservation(hash).catch((relErr) => {
            console.error('[sync-server] PUT /v1/assets releaseAssetReservation failed:', relErr)
          })
        }
        return storageErrorResponse('PUT /v1/assets R2 put', err)
      }

      if (auth.authMethod === 'jwt') {
        const stillExists = await verifyJwtAccountExists(env, auth.userId, auth.familyId)
        if (!stillExists) {
          await env.ASSETS.delete(r2Key).catch((deleteErr) => {
            console.error(
              '[sync-server] PUT /v1/assets deleted-account R2 cleanup failed:',
              deleteErr,
            )
          })
          if (typeof extStub.releaseAssetReservation === 'function') {
            await extStub.releaseAssetReservation(hash).catch(() => {})
          }
          return jsonResponse({ error: 'account_not_found' }, 401)
        }
      }

      let recorded
      try {
        recorded = await stub.recordAsset(hash, bytes.byteLength, mime, maxUserQuotaBytes)
      } catch (err) {
        // Do not blindly delete the R2 object on an unknown exception: a concurrent upload
        // may have already recorded this content-addressed hash in UserSyncDO.
        return storageErrorResponse('PUT /v1/assets recordAsset', err)
      }
      if (recorded.status === 'quota_exceeded') {
        try {
          if (typeof extStub.deleteUnrecordedAsset === 'function') {
            await extStub.deleteUnrecordedAsset(auth.userId, hash)
          } else {
            await env.ASSETS.delete(r2Key)
          }
        } catch (deleteErr) {
          console.error('[sync-server] PUT /v1/assets quota rollback R2 delete failed:', deleteErr)
        }
        return jsonResponse({ error: 'quota_exceeded' }, 413)
      }

      return jsonResponse({ hash, sizeBytes: bytes.byteLength, mime })
    }

    if (request.method === 'GET') {
      const r2Key = assetR2Key(auth.userId, hash)
      const notFoundBeforeMs = Date.now()
      let object
      try {
        object = await env.ASSETS.get(r2Key)
      } catch (err) {
        return storageErrorResponse('GET /v1/assets R2 get', err)
      }
      if (!object) {
        // Purge any stale DO asset row so another device holding the bytes will re-upload on next sync.
        try {
          const stub = getUserSyncStub()
          if (typeof stub.forgetAsset === 'function') {
            await stub.forgetAsset(auth.userId, hash, notFoundBeforeMs)
          }
        } catch (forgetErr) {
          console.error('[sync-server] GET /v1/assets forgetAsset failed:', forgetErr)
        }
        return jsonResponse({ error: 'not_found' }, 404)
      }
      const safeContentType = sanitizeAssetContentType(object.httpMetadata?.contentType)
      const headers = new Headers()
      headers.set('Content-Type', safeContentType)
      headers.set('Cache-Control', 'no-store')
      headers.set('Pragma', 'no-cache')
      headers.set('Content-Length', String(object.size))
      headers.set('X-Content-Type-Options', 'nosniff')
      headers.set('Content-Disposition', 'attachment')
      headers.set('Content-Security-Policy', "default-src 'none'; sandbox")
      if (object.httpEtag) {
        headers.set('ETag', object.httpEtag)
      }
      return new Response(object.body, { status: 200, headers })
    }
  }

  return jsonResponse({ error: 'not_found' }, 404)
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const isHttps = isHttpsRequest(request)
    try {
      const url = new URL(request.url)
      const pathname = normalizePathname(url.pathname)
      const response = await handleRequest(request, env, url, pathname)
      return applySecurityHeaders(response, {
        isHttps,
        noStore: shouldNoStoreResponse(pathname),
        frameOptions: 'DENY',
      })
    } catch (err) {
      console.error('[sync-server] unhandled fetch error:', err)
      const fallback = noStoreJson(
        { error: 'internal_error', message: 'internal server error' },
        500,
      )
      return applySecurityHeaders(fallback, {
        isHttps,
        noStore: true,
        frameOptions: 'DENY',
      })
    }
  },

  async scheduled(
    _controller: ScheduledController,
    env: Env,
    _ctx: ExecutionContext,
  ): Promise<void> {
    await cleanupExpiredRecords(env)
  },
} satisfies ExportedHandler<Env>
