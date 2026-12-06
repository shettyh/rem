const TEXT_ENCODER = new TextEncoder()
const TEXT_DECODER = new TextDecoder()

export class BodyTooLargeError extends Error {
  readonly maxBytes: number

  constructor(maxBytes: number, message = `Request body exceeds maximum size of ${maxBytes} bytes`) {
    super(message)
    this.name = 'BodyTooLargeError'
    this.maxBytes = maxBytes
  }
}

export class InvalidContentTypeError extends Error {
  readonly contentType: string | null

  constructor(contentType: string | null, message = 'Unsupported Content-Type') {
    super(message)
    this.name = 'InvalidContentTypeError'
    this.contentType = contentType
  }
}

export interface SecurityHeadersOptions {
  isHttps?: boolean
  noStore?: boolean
  csp?: string
  frameOptions?: string
  contentDisposition?: string
}

export interface RateLimitResult {
  allowed: boolean
  remaining: number
  retryAfterSec: number
}

export interface RateLimitOptions {
  failClosed?: boolean
}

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

/**
 * Read a ReadableStreamDefaultReader up to `maxBytes`, aborting immediately on overflow.
 * Throws `BodyTooLargeError` if the stream exceeds `maxBytes`, or a wrapped `Error` if the
 * underlying reader fails.
 */
export async function readReaderWithCap(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  maxBytes: number,
  initialChunks: Uint8Array[] = [],
  initialBytes = 0,
): Promise<Uint8Array> {
  const limit = Math.max(0, Math.floor(maxBytes))
  const chunks = [...initialChunks]
  let totalBytes = initialBytes

  if (totalBytes > limit) {
    await reader.cancel().catch(() => {})
    try {
      reader.releaseLock()
    } catch {
      // ignore
    }
    reader.closed.catch(() => {})
    throw new BodyTooLargeError(limit)
  }

  try {
    while (true) {
      let step: ReadableStreamReadResult<Uint8Array>
      try {
        step = await reader.read()
      } catch (err) {
        throw new Error(
          `Failed to read stream body: ${err instanceof Error ? err.message : String(err)}`,
        )
      }
      if (step.done) break
      const value = step.value
      if (!value || value.byteLength === 0) continue
      totalBytes += value.byteLength
      if (totalBytes > limit) {
        await reader.cancel().catch(() => {})
        throw new BodyTooLargeError(limit)
      }
      chunks.push(value)
    }
    return concatChunks(chunks, totalBytes)
  } finally {
    reader.closed.catch(() => {})
    try {
      reader.releaseLock()
    } catch {
      // ignore
    }
    reader.closed.catch(() => {})
  }
}

/**
 * Stream a Request body up to `maxBytes`.
 * Handles missing or spoofed Content-Length headers by enforcing the cap on streamed chunks
 * and cancelling immediately on overflow.
 */
export async function readStreamWithCap(request: Request, maxBytes: number): Promise<Uint8Array> {
  const limit = Math.max(0, Math.floor(maxBytes))
  const contentLengthHeader = request.headers.get('Content-Length')
  if (contentLengthHeader) {
    const declaredLen = Number.parseInt(contentLengthHeader, 10)
    if (Number.isFinite(declaredLen) && declaredLen > limit) {
      await request.body?.cancel().catch(() => {})
      throw new BodyTooLargeError(limit)
    }
  }

  if (!request.body) {
    return new Uint8Array(0)
  }

  return readReaderWithCap(request.body.getReader(), limit)
}

export async function readTextWithCap(request: Request, maxBytes: number): Promise<string> {
  const bytes = await readStreamWithCap(request, maxBytes)
  return TEXT_DECODER.decode(bytes)
}

export async function readJsonWithCap<T = unknown>(
  request: Request,
  maxBytes: number,
): Promise<T> {
  const text = await readTextWithCap(request, maxBytes)
  return JSON.parse(text) as T
}

export async function readResponseJsonWithCap<T = unknown>(
  response: Response,
  maxBytes: number,
): Promise<T> {
  const limit = Math.max(0, Math.floor(maxBytes))
  const contentLengthHeader = response.headers.get('Content-Length')
  if (contentLengthHeader) {
    const declaredLen = Number.parseInt(contentLengthHeader, 10)
    if (Number.isFinite(declaredLen) && declaredLen > limit) {
      await response.body?.cancel().catch(() => {})
      throw new BodyTooLargeError(limit)
    }
  }
  if (!response.body) {
    return JSON.parse('') as T
  }
  const bytes = await readReaderWithCap(response.body.getReader(), limit)
  return JSON.parse(TEXT_DECODER.decode(bytes)) as T
}

/**
 * Bounded replacement for uncapped `request.formData()` on form POST callbacks (e.g. Apple OAuth).
 * Supports `application/x-www-form-urlencoded` and bounded `multipart/form-data`, throwing
 * `BodyTooLargeError` on overflow and `InvalidContentTypeError` for non-form or malformed payloads.
 */
export async function readFormParamsWithCap(
  request: Request,
  maxBytes: number,
): Promise<URLSearchParams> {
  const rawContentType = request.headers.get('Content-Type')
  const mediaType = (rawContentType ?? '').split(';')[0].trim().toLowerCase()

  if (
    mediaType !== 'application/x-www-form-urlencoded' &&
    mediaType !== 'multipart/form-data'
  ) {
    await request.body?.cancel().catch(() => {})
    throw new InvalidContentTypeError(
      rawContentType,
      `Expected application/x-www-form-urlencoded or multipart/form-data, got ${mediaType || 'none'}`,
    )
  }

  const bytes = await readStreamWithCap(request, maxBytes)

  if (mediaType === 'application/x-www-form-urlencoded') {
    return new URLSearchParams(TEXT_DECODER.decode(bytes))
  }

  // Parse bounded multipart/form-data buffer into URLSearchParams safely.
  try {
    const bounded = new Response(bytes, {
      headers: { 'Content-Type': rawContentType! },
    })
    const form = await bounded.formData()
    const params = new URLSearchParams()
    form.forEach((value, key) => {
      if (typeof value === 'string') {
        params.append(key, value)
      }
    })
    return params
  } catch (err) {
    throw new InvalidContentTypeError(
      rawContentType,
      `Invalid multipart/form-data body: ${err instanceof Error ? err.message : String(err)}`,
    )
  }
}

/**
 * Constant-time string comparison using an ephemeral per-call HMAC-SHA256 key so neither
 * string contents nor string lengths leak via timing.
 */
export async function timingSafeHmacEqual(a: string, b: string): Promise<boolean> {
  const rawKey = new Uint8Array(32)
  crypto.getRandomValues(rawKey)
  const key = await crypto.subtle.importKey(
    'raw',
    rawKey,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const [macA, macB] = await Promise.all([
    crypto.subtle.sign('HMAC', key, TEXT_ENCODER.encode(a)),
    crypto.subtle.sign('HMAC', key, TEXT_ENCODER.encode(b)),
  ])
  const bytesA = new Uint8Array(macA)
  const bytesB = new Uint8Array(macB)
  if (bytesA.byteLength !== bytesB.byteLength) return false
  let diff = 0
  for (let i = 0; i < bytesA.byteLength; i++) {
    diff |= bytesA[i] ^ bytesB[i]
  }
  return diff === 0
}

/**
 * Clone headers and attach baseline security headers safely, even when `response` has
 * immutable headers (e.g. from `fetch()` or `Response.redirect()`).
 * Passes WebSocket 101 upgrade responses through unmodified.
 */
export function applySecurityHeaders(
  response: Response,
  options?: SecurityHeadersOptions,
): Response {
  if (
    response.status === 101 ||
    Boolean((response as Response & { webSocket?: unknown }).webSocket)
  ) {
    return response
  }

  const headers = new Headers(response.headers)
  headers.set('X-Content-Type-Options', 'nosniff')
  if (!headers.has('Referrer-Policy')) {
    headers.set('Referrer-Policy', 'no-referrer')
  }
  if (options?.isHttps && !headers.has('Strict-Transport-Security')) {
    headers.set('Strict-Transport-Security', 'max-age=63072000; includeSubDomains')
  }
  if (options?.frameOptions) {
    headers.set('X-Frame-Options', options.frameOptions)
  }
  if (options?.csp) {
    headers.set('Content-Security-Policy', options.csp)
  }
  if (options?.noStore) {
    headers.set('Cache-Control', 'no-store')
    headers.set('Pragma', 'no-cache')
  }
  if (options?.contentDisposition) {
    headers.set('Content-Disposition', options.contentDisposition)
  }

  const init: ResponseInit & { encodeBody?: 'manual' } = {
    status: response.status,
    statusText: response.statusText,
    headers,
  }
  if (headers.has('Content-Encoding')) {
    init.encodeBody = 'manual'
  }

  return new Response(response.body, init as ResponseInit)
}

export function noStoreJson(
  body: unknown,
  status = 200,
  extraHeaders?: Record<string, string>,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Cache-Control': 'no-store',
      Pragma: 'no-cache',
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      ...extraHeaders,
    },
  })
}

/**
 * Read-only check against the D1 `rate_limits` fixed-window counter without incrementing it.
 * Returns `allowed: true` iff the current window's count is strictly less than `limit`.
 */
export async function peekRateLimit(
  db: D1Database | undefined,
  key: string,
  limit: number,
  windowSeconds: number,
  nowSec?: number,
  options?: RateLimitOptions,
): Promise<RateLimitResult> {
  const windowSec = Math.floor(windowSeconds)
  if (limit <= 0) {
    return { allowed: false, remaining: 0, retryAfterSec: Math.max(1, Number.isFinite(windowSec) ? windowSec : 1) }
  }
  if (!db || !Number.isFinite(windowSec) || windowSec <= 0) {
    return { allowed: true, remaining: limit, retryAfterSec: 0 }
  }

  const now = nowSec !== undefined ? Math.floor(nowSec) : Math.floor(Date.now() / 1000)
  const windowStart = Math.floor(now / windowSec) * windowSec
  const expiresAt = windowStart + windowSec

  try {
    const row = await db
      .prepare(
        `SELECT count FROM rate_limits
         WHERE bucket_key = ?1 AND window_start = ?2`,
      )
      .bind(key, windowStart)
      .first<{ count: number }>()

    const count = row?.count ?? 0
    const allowed = count < limit
    const remaining = Math.max(0, limit - count)
    const retryAfterSec = allowed ? 0 : Math.max(1, expiresAt - now)
    return { allowed, remaining, retryAfterSec }
  } catch (err) {
    const message = err instanceof Error ? err.message : ''
    if (message.includes('no such table') || message.includes('no such column')) {
      return { allowed: true, remaining: limit, retryAfterSec: 0 }
    }
    console.error('[sync-server] peekRateLimit failed:', err)
    if (options?.failClosed) {
      return { allowed: false, remaining: 0, retryAfterSec: Math.max(1, expiresAt - now) }
    }
    return { allowed: true, remaining: limit, retryAfterSec: 0 }
  }
}

/**
 * Atomic fixed-window rate limiter backed by D1 `rate_limits`.
 * Fails safe (allows) when `db` is undefined (isolated unit tests) or if the `rate_limits`
 * table has not been migrated yet. Set `options.failClosed` to deny on non-migration D1 errors.
 */
export async function checkRateLimit(
  db: D1Database | undefined,
  key: string,
  limit: number,
  windowSeconds: number,
  nowSec?: number,
  options?: RateLimitOptions,
): Promise<RateLimitResult> {
  const windowSec = Math.floor(windowSeconds)
  if (limit <= 0) {
    return { allowed: false, remaining: 0, retryAfterSec: Math.max(1, Number.isFinite(windowSec) ? windowSec : 1) }
  }
  if (!db || !Number.isFinite(windowSec) || windowSec <= 0) {
    return { allowed: true, remaining: limit, retryAfterSec: 0 }
  }

  const now = nowSec !== undefined ? Math.floor(nowSec) : Math.floor(Date.now() / 1000)
  const windowStart = Math.floor(now / windowSec) * windowSec
  const expiresAt = windowStart + windowSec

  try {
    const row = await db
      .prepare(
        `INSERT INTO rate_limits (bucket_key, window_start, count, expires_at)
         VALUES (?1, ?2, 1, ?3)
         ON CONFLICT(bucket_key, window_start) DO UPDATE SET
           count = rate_limits.count + 1
         RETURNING count`,
      )
      .bind(key, windowStart, expiresAt)
      .first<{ count: number }>()

    const count = row?.count ?? 1
    const allowed = count <= limit
    const remaining = Math.max(0, limit - count)
    const retryAfterSec = allowed ? 0 : Math.max(1, expiresAt - now)
    return { allowed, remaining, retryAfterSec }
  } catch (err) {
    const message = err instanceof Error ? err.message : ''
    if (message.includes('no such table') || message.includes('no such column')) {
      return { allowed: true, remaining: limit, retryAfterSec: 0 }
    }
    console.error('[sync-server] checkRateLimit failed:', err)
    if (options?.failClosed) {
      return { allowed: false, remaining: 0, retryAfterSec: Math.max(1, expiresAt - now) }
    }
    return { allowed: true, remaining: limit, retryAfterSec: 0 }
  }
}

const IPV4_OCTET_RE = /^(?:0|[1-9][0-9]{0,2})$/
const IPV6_HEXTET_RE = /^[0-9a-f]{1,4}$/
const IPV6_ALLOWED_CHARS_RE = /^[0-9a-f:.]+$/

function parseIpv4(raw: string): number[] | null {
  const parts = raw.split('.')
  if (parts.length !== 4) return null
  const octets: number[] = []
  for (const part of parts) {
    if (!IPV4_OCTET_RE.test(part)) return null
    const val = Number.parseInt(part, 10)
    if (val < 0 || val > 255) return null
    octets.push(val)
  }
  return octets
}

function parseIpv6Side(side: string, allowEmbeddedIpv4: boolean): number[] | null {
  if (side.length === 0) return []
  const segments = side.split(':')
  const hextets: number[] = []
  for (let i = 0; i < segments.length; i++) {
    const seg = segments[i]
    if (seg.length === 0) return null
    if (i === segments.length - 1 && allowEmbeddedIpv4 && seg.includes('.')) {
      const v4 = parseIpv4(seg)
      if (!v4) return null
      hextets.push((v4[0] << 8) | v4[1], (v4[2] << 8) | v4[3])
    } else {
      if (!IPV6_HEXTET_RE.test(seg)) return null
      hextets.push(Number.parseInt(seg, 16))
    }
  }
  return hextets
}

function parseIpv6(raw: string): number[] | null {
  const lower = raw.toLowerCase()
  if (!lower.includes(':') || !IPV6_ALLOWED_CHARS_RE.test(lower)) return null
  const halves = lower.split('::')
  if (halves.length > 2) return null

  if (halves.length === 1) {
    const groups = parseIpv6Side(halves[0], true)
    return groups && groups.length === 8 ? groups : null
  }

  const left = parseIpv6Side(halves[0], false)
  const right = parseIpv6Side(halves[1], true)
  if (!left || !right) return null
  const missing = 8 - (left.length + right.length)
  if (missing < 1) return null
  return [...left, ...new Array<number>(missing).fill(0), ...right]
}

function formatCanonicalIpv6(hextets: number[]): string {
  // RFC 5952 §4.2: compress the longest run of consecutive 0 hextets of length >= 2 (leftmost on tie).
  let bestStart = -1
  let bestLen = 0
  let curStart = -1
  let curLen = 0
  for (let i = 0; i < 8; i++) {
    if (hextets[i] === 0) {
      if (curStart === -1) {
        curStart = i
        curLen = 1
      } else {
        curLen += 1
      }
      if (curLen > bestLen) {
        bestStart = curStart
        bestLen = curLen
      }
    } else {
      curStart = -1
      curLen = 0
    }
  }

  if (bestLen < 2) {
    return hextets.map((h) => h.toString(16)).join(':')
  }
  const left = hextets
    .slice(0, bestStart)
    .map((h) => h.toString(16))
    .join(':')
  const right = hextets
    .slice(bestStart + bestLen)
    .map((h) => h.toString(16))
    .join(':')
  return `${left}::${right}`
}

/**
 * Extract and normalize the client IP strictly from Cloudflare's edge-injected `CF-Connecting-IP`
 * header. Never trusts spoofable headers such as `X-Forwarded-For` or `X-Real-IP`.
 * Unwraps IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`) to canonical IPv4 and groups all other
 * IPv6 addresses by their canonical `/64` prefix to prevent `/128` rotation rate-limit bypasses.
 */
export function getClientIp(request: Request): string {
  const raw = request.headers.get('CF-Connecting-IP')?.trim()
  if (!raw || raw.length > 64) return 'unknown'

  const v4 = parseIpv4(raw)
  if (v4) {
    return `${v4[0]}.${v4[1]}.${v4[2]}.${v4[3]}`
  }

  const v6 = parseIpv6(raw)
  if (!v6) return 'unknown'

  // IPv4-mapped IPv6 (`::ffff:0:0/96`) -> unwrap to canonical IPv4.
  if (
    v6[0] === 0 &&
    v6[1] === 0 &&
    v6[2] === 0 &&
    v6[3] === 0 &&
    v6[4] === 0 &&
    v6[5] === 0xffff
  ) {
    return `${v6[6] >> 8}.${v6[6] & 0xff}.${v6[7] >> 8}.${v6[7] & 0xff}`
  }

  return `${formatCanonicalIpv6([v6[0], v6[1], v6[2], v6[3], 0, 0, 0, 0])}/64`
}

/**
 * Return true iff `raw` is a syntactically valid URL using the `https:` scheme.
 */
export function isSafeHttpsUrl(raw: unknown): raw is string {
  if (typeof raw !== 'string' || raw.length === 0) return false
  try {
    return new URL(raw).protocol === 'https:'
  } catch {
    return false
  }
}
