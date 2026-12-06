import { env } from 'cloudflare:test'
import { beforeAll, describe, expect, it } from 'vitest'
import m0008 from '../migrations/0008_security_hardening.sql?raw'
import {
  applySecurityHeaders,
  BodyTooLargeError,
  checkRateLimit,
  getClientIp,
  InvalidContentTypeError,
  isSafeHttpsUrl,
  noStoreJson,
  peekRateLimit,
  readFormParamsWithCap,
  readJsonWithCap,
  readResponseJsonWithCap,
  readStreamWithCap,
  readTextWithCap,
  timingSafeHmacEqual,
} from '../src/http'
import type { Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env

function chunkedRequest(chunks: Uint8Array[], headers?: HeadersInit): Request {
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk)
      }
      controller.close()
    },
  })
  return new Request('https://sync.example.com/test', {
    method: 'POST',
    headers,
    body: stream,
  })
}

describe('shared HTTP & crypto security helpers + 0008 migration', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
  })

  it('0008 migration splits cleanly on semicolons, defaults email_verified to 0, and enforces unique non-null original_transaction_id', async () => {
    // Ensure legacy test pattern (`raw.split(';')`) has no comment-only or broken chunks.
    const rawStatements = m0008
      .split(';')
      .map((s) => s.trim())
      .filter((s) => s.length > 0)
    expect(rawStatements.length).toBeGreaterThanOrEqual(10)

    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      'INSERT INTO users(id, email, created_at) VALUES (?1, ?2, ?3)',
    )
      .bind('usr_0008_a', 'a@example.com', now)
      .run()
    await TEST_ENV.DB!.prepare(
      'INSERT INTO users(id, email, created_at) VALUES (?1, ?2, ?3)',
    )
      .bind('usr_0008_b', 'b@example.com', now)
      .run()

    const userRow = await TEST_ENV.DB!.prepare(
      'SELECT email_verified FROM users WHERE id = ?1',
    )
      .bind('usr_0008_a')
      .first<{ email_verified: number }>()
    expect(userRow?.email_verified).toBe(0)

    // Multiple NULL original_transaction_id rows are permitted, duplicate non-NULL is rejected.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, original_transaction_id, updated_at)
       VALUES (?1, 'active', 'premium', 'apple', 'orig_tx_unique_1', ?2)`,
    )
      .bind('usr_0008_a', now)
      .run()

    await expect(
      TEST_ENV.DB!.prepare(
        `INSERT INTO user_entitlements(user_id, status, plan, provider, original_transaction_id, updated_at)
         VALUES (?1, 'active', 'premium', 'apple', 'orig_tx_unique_1', ?2)`,
      )
        .bind('usr_0008_b', now)
        .run(),
    ).rejects.toThrow()

    // New security tables exist and accept writes.
    await TEST_ENV.DB!.prepare(
      'INSERT INTO revoked_apple_transactions(original_transaction_id, revoked_at, reason) VALUES (?1, ?2, ?3)',
    )
      .bind('orig_tx_revoked_1', now, 'REFUND')
      .run()
    await TEST_ENV.DB!.prepare(
      'INSERT INTO trial_claims(identity_hmac, claimed_at) VALUES (?1, ?2)',
    )
      .bind('hmac_abc', now)
      .run()
    await TEST_ENV.DB!.prepare(
      'INSERT INTO consumed_apple_tokens(token_hash, expires_at) VALUES (?1, ?2)',
    )
      .bind('tok_hash_1', now + 60_000)
      .run()
    await TEST_ENV.DB!.prepare(
      'INSERT INTO oauth_states(state_id, created_at, expires_at) VALUES (?1, ?2, ?3)',
    )
      .bind('state_1', now, now + 60_000)
      .run()
  })

  it('caps streaming reads even when Content-Length is missing or spoofed', async () => {
    const enc = new TextEncoder()
    const okReq = chunkedRequest([enc.encode('hello '), enc.encode('world')])
    expect(await readTextWithCap(okReq, 11)).toBe('hello world')

    // Missing Content-Length overflowing stream aborts with BodyTooLargeError.
    const overflowReq = chunkedRequest([new Uint8Array(6), new Uint8Array(6)])
    await expect(readStreamWithCap(overflowReq, 10)).rejects.toBeInstanceOf(BodyTooLargeError)

    // Spoofed small Content-Length still aborts when actual chunks exceed cap.
    const spoofedReq = chunkedRequest([new Uint8Array(12)], { 'Content-Length': '4' })
    await expect(readStreamWithCap(spoofedReq, 10)).rejects.toBeInstanceOf(BodyTooLargeError)

    // Declared Content-Length over cap rejects fast.
    const declaredBigReq = new Request('https://sync.example.com/test', {
      method: 'POST',
      headers: { 'Content-Length': '9999' },
      body: 'hi',
    })
    await expect(readStreamWithCap(declaredBigReq, 10)).rejects.toBeInstanceOf(BodyTooLargeError)

    // JSON helper parses valid JSON and distinguishes overflow vs syntax error.
    const jsonReq = new Request('https://sync.example.com/test', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ok: true }),
    })
    expect(await readJsonWithCap<{ ok: boolean }>(jsonReq, 64)).toEqual({ ok: true })
  })

  it('reads bounded form params for urlencoded and multipart, rejecting non-form or oversized bodies', async () => {
    const urlEncoded = new Request('https://sync.example.com/cb', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8' },
      body: 'code=abc&state=xyz',
    })
    const params = await readFormParamsWithCap(urlEncoded, 1024)
    expect(params.get('code')).toBe('abc')
    expect(params.get('state')).toBe('xyz')

    const form = new FormData()
    form.set('code', 'apple-123')
    form.set('state', 'st-456')
    const multipartReq = new Request('https://sync.example.com/cb', {
      method: 'POST',
      body: form,
    })
    const mpParams = await readFormParamsWithCap(multipartReq, 4096)
    expect(mpParams.get('code')).toBe('apple-123')
    expect(mpParams.get('state')).toBe('st-456')

    const jsonInstead = new Request('https://sync.example.com/cb', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{"code":"abc"}',
    })
    await expect(readFormParamsWithCap(jsonInstead, 1024)).rejects.toBeInstanceOf(
      InvalidContentTypeError,
    )

    const oversizedForm = new Request('https://sync.example.com/cb', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: `code=${'a'.repeat(200)}`,
    })
    await expect(readFormParamsWithCap(oversizedForm, 64)).rejects.toBeInstanceOf(BodyTooLargeError)
  })

  it('compares strings via constant-time HMAC equality across equal, different, and differing-length inputs', async () => {
    expect(await timingSafeHmacEqual('secret-token-123', 'secret-token-123')).toBe(true)
    expect(await timingSafeHmacEqual('', '')).toBe(true)
    expect(await timingSafeHmacEqual('secret-token-123', 'secret-token-124')).toBe(false)
    expect(await timingSafeHmacEqual('short', 'much-longer-string')).toBe(false)
    expect(await timingSafeHmacEqual('abc', '')).toBe(false)
  })

  it('applies security headers safely to mutable and immutable responses and preserves existing headers', async () => {
    const redirect = Response.redirect('https://sync.example.com/premium', 302)
    const hardened = applySecurityHeaders(redirect, {
      isHttps: true,
      noStore: true,
      frameOptions: 'DENY',
      csp: "default-src 'none'",
      contentDisposition: 'attachment',
    })
    expect(hardened.status).toBe(302)
    expect(hardened.headers.get('Location')).toBe('https://sync.example.com/premium')
    expect(hardened.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(hardened.headers.get('Referrer-Policy')).toBe('no-referrer')
    expect(hardened.headers.get('Strict-Transport-Security')).toContain('max-age=')
    expect(hardened.headers.get('X-Frame-Options')).toBe('DENY')
    expect(hardened.headers.get('Content-Security-Policy')).toBe("default-src 'none'")
    expect(hardened.headers.get('Cache-Control')).toBe('no-store')
    expect(hardened.headers.get('Pragma')).toBe('no-cache')
    expect(hardened.headers.get('Content-Disposition')).toBe('attachment')

    const jsonResp = noStoreJson({ ok: true }, 201, { 'X-Custom': '1' })
    expect(jsonResp.status).toBe(201)
    expect(jsonResp.headers.get('Cache-Control')).toBe('no-store')
    expect(jsonResp.headers.get('Pragma')).toBe('no-cache')
    expect(jsonResp.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(jsonResp.headers.get('X-Custom')).toBe('1')
    expect(await jsonResp.json()).toEqual({ ok: true })
  })

  it('enforces atomic D1 rate limits with exact retryAfterSec and fails safe when db is undefined', async () => {
    expect(await checkRateLimit(undefined, 'auth:1.2.3.4', 5, 60, 100)).toEqual({
      allowed: true,
      remaining: 5,
      retryAfterSec: 0,
    })

    const key = 'test-bucket:198.51.100.1'
    expect(await checkRateLimit(TEST_ENV.DB, key, 2, 60, 100)).toEqual({
      allowed: true,
      remaining: 1,
      retryAfterSec: 0,
    })
    expect(await checkRateLimit(TEST_ENV.DB, key, 2, 60, 105)).toEqual({
      allowed: true,
      remaining: 0,
      retryAfterSec: 0,
    })
    // Window [60, 120): at t=105, retryAfterSec = 120 - 105 = 15.
    expect(await checkRateLimit(TEST_ENV.DB, key, 2, 60, 105)).toEqual({
      allowed: false,
      remaining: 0,
      retryAfterSec: 15,
    })
    // Next window [120, 180) resets cleanly.
    expect(await checkRateLimit(TEST_ENV.DB, key, 2, 60, 120)).toEqual({
      allowed: true,
      remaining: 1,
      retryAfterSec: 0,
    })
  })

  it('extracts only CF-Connecting-IP and validates https URLs strictly', () => {
    const spoofed = new Request('https://sync.example.com/test', {
      headers: { 'X-Forwarded-For': '1.2.3.4', 'X-Real-IP': '5.6.7.8' },
    })
    expect(getClientIp(spoofed)).toBe('unknown')

    const cfReq = new Request('https://sync.example.com/test', {
      headers: {
        'X-Forwarded-For': '1.2.3.4',
        'CF-Connecting-IP': '203.0.113.42',
      },
    })
    expect(getClientIp(cfReq)).toBe('203.0.113.42')

    expect(isSafeHttpsUrl('https://polar.sh/checkout/abc')).toBe(true)
    expect(isSafeHttpsUrl('http://polar.sh/checkout/abc')).toBe(false)
    expect(isSafeHttpsUrl('javascript:alert(1)')).toBe(false)
    expect(isSafeHttpsUrl('data:text/html,hi')).toBe(false)
    expect(isSafeHttpsUrl('')).toBe(false)
    expect(isSafeHttpsUrl(null)).toBe(false)
    expect(isSafeHttpsUrl(123)).toBe(false)
  })

  it('normalizes IPv6 addresses to canonical /64 prefixes, unwraps IPv4-mapped IPv6, and rejects malformed IPs', () => {
    const ipOf = (val: string) =>
      getClientIp(
        new Request('https://sync.example.com/test', {
          headers: { 'CF-Connecting-IP': val },
        }),
      )

    // Same /64 with varied formatting and /128 suffixes map to one canonical bucket.
    expect(ipOf('2001:0db8:abcd:0012:0000:0000:0000:0001')).toBe('2001:db8:abcd:12::/64')
    expect(ipOf('2001:DB8:ABCD:12:aaaa:bbbb:cccc:dddd')).toBe('2001:db8:abcd:12::/64')
    expect(ipOf('2001:db8:abcd:12::ffff:9999')).toBe('2001:db8:abcd:12::/64')

    // Distinct /64 stays separate.
    expect(ipOf('2001:db8:abcd:13::1')).toBe('2001:db8:abcd:13::/64')

    // RFC 5952 zero compression on prefixes.
    expect(ipOf('2001:0db8:0000:0000:1:2:3:4')).toBe('2001:db8::/64')
    expect(ipOf('2001:0:0:1::5')).toBe('2001:0:0:1::/64')
    expect(ipOf('::1')).toBe('::/64')
    expect(ipOf('::')).toBe('::/64')
    expect(ipOf('fe80::1234')).toBe('fe80::/64')

    // IPv4-mapped IPv6 unwraps to canonical IPv4 in dotted-quad and hex forms.
    expect(ipOf('::ffff:198.51.100.7')).toBe('198.51.100.7')
    expect(ipOf('::FFFF:c633:6407')).toBe('198.51.100.7')
    expect(ipOf('0:0:0:0:0:ffff:198.51.100.7')).toBe('198.51.100.7')

    // Invalid IPv4 / IPv6 fall back to 'unknown'.
    expect(ipOf('01.2.3.4')).toBe('unknown')
    expect(ipOf('999.1.1.1')).toBe('unknown')
    expect(ipOf('2001::db8::1')).toBe('unknown')
    expect(ipOf('1:2:3:4:5:6:7::8')).toBe('unknown')
    expect(ipOf('::1%eth0')).toBe('unknown')
    expect(ipOf('[2001:db8::1]')).toBe('unknown')
    expect(ipOf('not-an-ip')).toBe('unknown')
  })

  it('supports read-only peekRateLimit, guards fractional sub-second windows, and honors failClosed on D1 errors', async () => {
    const key = 'peek-bucket:198.51.100.50'
    expect(await peekRateLimit(TEST_ENV.DB, key, 2, 60, 100)).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })

    // Repeated peeks never write or increment rate_limits.
    expect(await peekRateLimit(TEST_ENV.DB, key, 2, 60, 101)).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })
    const rowBefore = await TEST_ENV.DB!.prepare(
      'SELECT count FROM rate_limits WHERE bucket_key = ?1',
    )
      .bind(key)
      .first<{ count: number }>()
    expect(rowBefore).toBeNull()

    await checkRateLimit(TEST_ENV.DB, key, 2, 60, 100)
    expect(await peekRateLimit(TEST_ENV.DB, key, 2, 60, 102)).toEqual({
      allowed: true,
      remaining: 1,
      retryAfterSec: 0,
    })

    await checkRateLimit(TEST_ENV.DB, key, 2, 60, 103)
    expect(await peekRateLimit(TEST_ENV.DB, key, 2, 60, 105)).toEqual({
      allowed: false,
      remaining: 0,
      retryAfterSec: 15,
    })

    // Confirm peek did NOT bump count past 2.
    const rowAfter = await TEST_ENV.DB!.prepare(
      'SELECT count FROM rate_limits WHERE bucket_key = ?1 AND window_start = 60',
    )
      .bind(key)
      .first<{ count: number }>()
    expect(rowAfter?.count).toBe(2)

    // Sub-second fractional windowSeconds (floor -> 0) returns allowed safely without NaN.
    expect(await checkRateLimit(TEST_ENV.DB, key, 2, 0.5, 105)).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })
    expect(await peekRateLimit(TEST_ENV.DB, key, 2, 0.5, 105)).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })

    // failClosed denies on non-migration D1 errors while still allowing missing table errors.
    const failingDb = {
      prepare: () => {
        throw new Error('D1_NETWORK_TIMEOUT')
      },
    } as unknown as D1Database
    expect(await checkRateLimit(failingDb, key, 2, 60, 105)).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })
    expect(await checkRateLimit(failingDb, key, 2, 60, 105, { failClosed: true })).toEqual({
      allowed: false,
      remaining: 0,
      retryAfterSec: 15,
    })
    expect(await peekRateLimit(failingDb, key, 2, 60, 105, { failClosed: true })).toEqual({
      allowed: false,
      remaining: 0,
      retryAfterSec: 15,
    })

    const missingTableDb = {
      prepare: () => {
        throw new Error('no such table: rate_limits')
      },
    } as unknown as D1Database
    expect(await checkRateLimit(missingTableDb, key, 2, 60, 105, { failClosed: true })).toEqual({
      allowed: true,
      remaining: 2,
      retryAfterSec: 0,
    })
  })

  it('caps outbound JSON response reads in readResponseJsonWithCap', async () => {
    const okResp = new Response(JSON.stringify({ keys: [1, 2] }), {
      headers: { 'Content-Type': 'application/json' },
    })
    expect(await readResponseJsonWithCap<{ keys: number[] }>(okResp, 64)).toEqual({ keys: [1, 2] })

    const declaredTooBig = new Response('{"ok":true}', {
      headers: { 'Content-Length': '1024' },
    })
    await expect(readResponseJsonWithCap(declaredTooBig, 64)).rejects.toBeInstanceOf(
      BodyTooLargeError,
    )

    const enc = new TextEncoder()
    const streamedTooBig = new Response(
      new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(enc.encode('{"data":"'))
          controller.enqueue(enc.encode('x'.repeat(100)))
          controller.enqueue(enc.encode('"}'))
          controller.close()
        },
      }),
    )
    await expect(readResponseJsonWithCap(streamedTooBig, 32)).rejects.toBeInstanceOf(
      BodyTooLargeError,
    )
  })
})
