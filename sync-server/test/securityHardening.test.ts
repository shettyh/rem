import { env } from 'cloudflare:test'
import { beforeAll, describe, expect, it } from 'vitest'
import { sha256HexBytes, signHs256Jwt } from '../src/auth'
import { applySecurityHeaders } from '../src/http'
import worker from '../src/index'
import { LEGAL_PAGE_CSP } from '../src/legalPages'
import type { Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env
const TEXT_ENCODER = new TextEncoder()

function callWorker(url: string, init?: RequestInit, customEnv: Env = TEST_ENV): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

function devAuthHeader(userId = 'sec-dev-user'): Record<string, string> {
  return { Authorization: `Bearer ${TEST_ENV.DEV_AUTH_TOKEN}:${userId}` }
}

async function sha256Base64(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', TEXT_ENCODER.encode(text))
  const bytes = new Uint8Array(digest)
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary)
}

function extractSingleScriptBlock(html: string): {
  scriptBody: string
  htmlWithoutScript: string
} {
  const openTag = '<script>'
  const closeTag = '</script>'
  const lowerHtml = html.toLowerCase()
  const openIdx = html.indexOf(openTag)
  expect(openIdx).toBeGreaterThan(-1)
  expect(lowerHtml.indexOf('<script')).toBe(openIdx)
  const contentStart = openIdx + openTag.length
  expect(lowerHtml.indexOf('<script', contentStart)).toBe(-1)

  const closeIdx = html.indexOf(closeTag, contentStart)
  expect(closeIdx).toBeGreaterThan(-1)
  expect(lowerHtml.indexOf('</script', contentStart)).toBe(closeIdx)
  expect(lowerHtml.indexOf('</script', closeIdx + closeTag.length)).toBe(-1)

  return {
    scriptBody: html.slice(contentStart, closeIdx),
    htmlWithoutScript: html.slice(0, openIdx) + html.slice(closeIdx + closeTag.length),
  }
}

function makeChunkedStream(chunks: Uint8Array[]): ReadableStream<Uint8Array> {
  let idx = 0
  return new ReadableStream<Uint8Array>({
    pull(controller) {
      if (idx < chunks.length) {
        controller.enqueue(chunks[idx++])
      } else {
        controller.close()
      }
    },
  })
}

async function createSeededJwtSession(
  userId: string,
  familyId: string,
  customEnv: Env = TEST_ENV,
): Promise<string> {
  const nowMs = Date.now()
  await customEnv.DB!.prepare(
    `INSERT INTO users (id, email, email_verified, created_at)
     VALUES (?1, ?2, 1, ?3)`,
  )
    .bind(userId, `${userId}@example.com`, nowMs)
    .run()

  await customEnv.DB!.prepare(
    `INSERT INTO refresh_tokens (token_hash, user_id, family_id, device_id, created_at, expires_at, revoked_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL)`,
  )
    .bind(`hash-${familyId}`, userId, familyId, 'device-1', nowMs, nowMs + 86_400_000)
    .run()

  const nowSec = Math.floor(nowMs / 1000)
  return signHs256Jwt(
    {
      sub: userId,
      typ: 'access',
      fam: familyId,
      iat: nowSec,
      exp: nowSec + 900,
    },
    customEnv.JWT_SECRET!,
  )
}

describe('Edge, web portal, and router security hardening', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
  })

  it('applies baseline security headers, HSTS on HTTPS only, relative /premium redirect, and Cache-Control: no-store', async () => {
    // 302 redirect uses relative Location: /premium
    for (const path of ['/', '/sync']) {
      const resp = await callWorker(`https://sync.example.com${path}`)
      expect(resp.status).toBe(302)
      expect(resp.headers.get('Location')).toBe('/premium')
      expect(resp.headers.get('X-Content-Type-Options')).toBe('nosniff')
      expect(resp.headers.get('Referrer-Policy')).toBe('no-referrer')
      expect(resp.headers.get('X-Frame-Options')).toBe('DENY')
      expect(resp.headers.get('Strict-Transport-Security')).toBe(
        'max-age=63072000; includeSubDomains',
      )
    }

    // HTTP (non-HTTPS) omits HSTS while keeping other security headers
    const httpHealth = await callWorker('http://localhost:8787/health')
    expect(httpHealth.status).toBe(200)
    expect(httpHealth.headers.get('Strict-Transport-Security')).toBeNull()
    expect(httpHealth.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(httpHealth.headers.get('Referrer-Policy')).toBe('no-referrer')
    expect(httpHealth.headers.get('X-Frame-Options')).toBe('DENY')

    // /v1/* API responses emit Cache-Control: no-store and security headers
    const providersResp = await callWorker('https://sync.example.com/v1/auth/providers')
    expect(providersResp.status).toBe(200)
    expect(providersResp.headers.get('Cache-Control')).toBe('no-store')
    expect(providersResp.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(providersResp.headers.get('Referrer-Policy')).toBe('no-referrer')
    expect(providersResp.headers.get('X-Frame-Options')).toBe('DENY')
    expect(providersResp.headers.get('Strict-Transport-Security')).toBe(
      'max-age=63072000; includeSubDomains',
    )

    const accountResp = await callWorker('https://sync.example.com/v1/account', {
      headers: devAuthHeader('hdr-user'),
    })
    expect(accountResp.status).toBe(200)
    expect(accountResp.headers.get('Cache-Control')).toBe('no-store')
    expect(accountResp.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(accountResp.headers.get('X-Frame-Options')).toBe('DENY')

    // /premium?code=1 and /cloud?code=1 emit Cache-Control: no-store
    for (const url of [
      'https://sync.example.com/premium?code=1&state=abc',
      'https://sync.example.com/cloud?code=1&state=abc',
    ]) {
      const resp = await callWorker(url)
      expect(resp.status).toBe(200)
      expect(resp.headers.get('Cache-Control')).toBe('no-store')
      expect(resp.headers.get('X-Content-Type-Options')).toBe('nosniff')
      expect(resp.headers.get('Referrer-Policy')).toBe('no-referrer')
      expect(resp.headers.get('X-Frame-Options')).toBe('DENY')
      expect(resp.headers.get('Strict-Transport-Security')).toBe(
        'max-age=63072000; includeSubDomains',
      )
    }
  })

  it('emits exact SHA-256 CSP script hash on /premium & /cloud and script-src none on legal pages', async () => {
    for (const path of ['/premium', '/cloud']) {
      const resp = await callWorker(`https://sync.example.com${path}`)
      expect(resp.status).toBe(200)
      const html = await resp.text()

      // Zero inline event handlers in HTML outside <script>
      const { scriptBody, htmlWithoutScript } = extractSingleScriptBlock(html)
      expect(htmlWithoutScript).not.toMatch(/\son[a-z]+\s*=/i)

      const expectedHash = await sha256Base64(scriptBody)

      expect(resp.headers.get('Content-Security-Policy')).toBe(
        `default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-${expectedHash}'; ` +
          `connect-src 'self'; img-src 'self' data:; form-action 'none'; base-uri 'none'; frame-ancestors 'none'`,
      )

      // URL cleanup happens BEFORE awaiting /v1/auth/providers
      const replaceStateIdx = scriptBody.indexOf('history.replaceState')
      const providersFetchIdx = scriptBody.indexOf("fetch('/v1/auth/providers')")
      expect(replaceStateIdx).toBeGreaterThan(-1)
      expect(providersFetchIdx).toBeGreaterThan(replaceStateIdx)

      // Hardened portal behaviors: random per-session deviceId, allowlisted errors, https URL check
      expect(scriptBody).not.toContain("'web-portal'")
      expect(scriptBody).toContain('getOrCreateDeviceId')
      expect(scriptBody).toContain('ALLOWED_OAUTH_ERRORS')
      expect(scriptBody).toContain("user_cancelled_authorize: 'Sign-in was canceled.'")
      expect(scriptBody).toContain('invalid_request:')
      expect(scriptBody).toContain('unauthorized_client:')
      expect(scriptBody).toContain('unsupported_response_type:')
      expect(scriptBody).toContain('invalid_scope:')
      expect(scriptBody).toContain('missing_code:')
      expect(scriptBody).toContain('isSafeHttpsUrl')
    }

    for (const path of ['/privacy', '/terms', '/support']) {
      const resp = await callWorker(`https://sync.example.com${path}`)
      expect(resp.status).toBe(200)
      expect(resp.headers.get('Content-Security-Policy')).toBe(LEGAL_PAGE_CSP)
      expect(resp.headers.get('Content-Security-Policy')).toContain("script-src 'none'")
      expect(resp.headers.get('X-Frame-Options')).toBe('DENY')
      expect(resp.headers.get('X-Content-Type-Options')).toBe('nosniff')
      expect(resp.headers.get('Referrer-Policy')).toBe('no-referrer')
      expect(resp.headers.get('Strict-Transport-Security')).toBe(
        'max-age=63072000; includeSubDomains',
      )
    }
  })

  it('safely serializes CLOUD_PRICE_DISPLAY with special characters into valid JS without double-encoding', async () => {
    const trickyPrice = `$5's \\ " <script>alert(1)</script>`
    const customEnv: Env = {
      ...TEST_ENV,
      CLOUD_PRICE_DISPLAY: trickyPrice,
    }
    const resp = await callWorker('https://sync.example.com/premium', undefined, customEnv)
    expect(resp.status).toBe(200)
    const html = await resp.text()

    const { scriptBody } = extractSingleScriptBlock(html)

    // Exact CSP hash still matches for customized price display
    const expectedHash = await sha256Base64(scriptBody)
    expect(resp.headers.get('Content-Security-Policy')).toContain(`'sha256-${expectedHash}'`)

    // Must not break out of <script> or HTML-entity double-encode inside JS
    expect(scriptBody).not.toContain('</script>')
    expect(scriptBody).not.toContain('&#39;')
    expect(scriptBody).toContain('\\u003cscript>')

    // Extract the DEFAULT_PRICE_DISPLAY literal and verify exact round-trip evaluation
    const literalMatch = /const DEFAULT_PRICE_DISPLAY = ([^\n]+)/.exec(scriptBody)
    expect(literalMatch).not.toBeNull()
    expect(JSON.parse(literalMatch![1])).toBe(trickyPrice)

    // Entire script parses as syntactically valid JavaScript
    expect(() => new Function(scriptBody)).not.toThrow()
  })

  it('enforces asset MIME allowlist on PUT and sandboxed attachment serving on GET (including legacy R2 objects)', async () => {
    const user = 'asset-mime-user'

    // 1. text/html coerced to application/octet-stream
    const htmlBytes = TEXT_ENCODER.encode('<html><body><script>alert(1)</script></body></html>')
    const htmlHash = await sha256HexBytes(htmlBytes)
    const putHtml = await callWorker(`https://sync.example.com/v1/assets/${htmlHash}`, {
      method: 'PUT',
      headers: { ...devAuthHeader(user), 'Content-Type': 'text/html; charset=utf-8' },
      body: htmlBytes,
    })
    expect(putHtml.status).toBe(200)
    expect(await putHtml.json()).toEqual({
      hash: htmlHash,
      sizeBytes: htmlBytes.byteLength,
      mime: 'application/octet-stream',
    })

    const getHtml = await callWorker(`https://sync.example.com/v1/assets/${htmlHash}`, {
      method: 'GET',
      headers: devAuthHeader(user),
    })
    expect(getHtml.status).toBe(200)
    expect(getHtml.headers.get('Content-Type')).toBe('application/octet-stream')
    expect(getHtml.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(getHtml.headers.get('Content-Disposition')).toBe('attachment')
    expect(getHtml.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox")
    expect(getHtml.headers.get('Cache-Control')).toBe('no-store')

    // 2. image/svg+xml coerced to application/octet-stream
    const svgBytes = TEXT_ENCODER.encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>')
    const svgHash = await sha256HexBytes(svgBytes)
    const putSvg = await callWorker(`https://sync.example.com/v1/assets/${svgHash}`, {
      method: 'PUT',
      headers: { ...devAuthHeader(user), 'Content-Type': 'image/svg+xml' },
      body: svgBytes,
    })
    expect(putSvg.status).toBe(200)
    expect(await putSvg.json()).toEqual({
      hash: svgHash,
      sizeBytes: svgBytes.byteLength,
      mime: 'application/octet-stream',
    })

    // 3. image/png preserved (parameters stripped and lowercased)
    const pngBytes = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    const pngHash = await sha256HexBytes(pngBytes)
    const putPng = await callWorker(`https://sync.example.com/v1/assets/${pngHash}`, {
      method: 'PUT',
      headers: { ...devAuthHeader(user), 'Content-Type': 'IMAGE/PNG; charset=binary' },
      body: pngBytes,
    })
    expect(putPng.status).toBe(200)
    expect(await putPng.json()).toEqual({
      hash: pngHash,
      sizeBytes: pngBytes.byteLength,
      mime: 'image/png',
    })

    const getPng = await callWorker(`https://sync.example.com/v1/assets/${pngHash}`, {
      method: 'GET',
      headers: devAuthHeader(user),
    })
    expect(getPng.status).toBe(200)
    expect(getPng.headers.get('Content-Type')).toBe('image/png')
    expect(getPng.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(getPng.headers.get('Content-Disposition')).toBe('attachment')
    expect(getPng.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox")

    // 3b. image/bmp, audio/flac, and audio/aiff are preserved on PUT and GET
    for (const allowedMime of ['image/bmp', 'audio/flac', 'audio/aiff']) {
      const mediaBytes = TEXT_ENCODER.encode(`sample-bytes-for-${allowedMime}`)
      const mediaHash = await sha256HexBytes(mediaBytes)
      const putMedia = await callWorker(`https://sync.example.com/v1/assets/${mediaHash}`, {
        method: 'PUT',
        headers: { ...devAuthHeader(user), 'Content-Type': allowedMime },
        body: mediaBytes,
      })
      expect(putMedia.status).toBe(200)
      expect(await putMedia.json()).toEqual({
        hash: mediaHash,
        sizeBytes: mediaBytes.byteLength,
        mime: allowedMime,
      })

      const getMedia = await callWorker(`https://sync.example.com/v1/assets/${mediaHash}`, {
        method: 'GET',
        headers: devAuthHeader(user),
      })
      expect(getMedia.status).toBe(200)
      expect(getMedia.headers.get('Content-Type')).toBe(allowedMime)
      expect(getMedia.headers.get('X-Content-Type-Options')).toBe('nosniff')
      expect(getMedia.headers.get('Content-Disposition')).toBe('attachment')
      expect(getMedia.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox")
    }

    // 4. Legacy R2 object stored directly with text/html is STILL coerced at read time
    const legacyBytes = TEXT_ENCODER.encode('<h1>legacy</h1>')
    const legacyHash = await sha256HexBytes(legacyBytes)
    await TEST_ENV.ASSETS.put(`users/${user}/assets/${legacyHash}`, legacyBytes, {
      httpMetadata: { contentType: 'text/html' },
    })
    const getLegacy = await callWorker(`https://sync.example.com/v1/assets/${legacyHash}`, {
      method: 'GET',
      headers: devAuthHeader(user),
    })
    expect(getLegacy.status).toBe(200)
    expect(getLegacy.headers.get('Content-Type')).toBe('application/octet-stream')
    expect(getLegacy.headers.get('Content-Disposition')).toBe('attachment')
    expect(getLegacy.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox")
  })

  it('rejects chunked oversized bodies without Content-Length with 413 on PUT /v1/assets/:hash and POST /v1/assets/missing', async () => {
    const user = 'chunked-cap-user'

    // PUT /v1/assets/:hash (TEST_ENV.MAX_ASSET_BYTES is 1024)
    const oversizedStream = makeChunkedStream([
      new Uint8Array(600).fill(1),
      new Uint8Array(600).fill(2),
    ])
    const dummyHash = 'a'.repeat(64)
    const putReq = new Request(`https://sync.example.com/v1/assets/${dummyHash}`, {
      method: 'PUT',
      headers: {
        ...devAuthHeader(user),
        'Content-Type': 'image/png',
      },
      body: oversizedStream,
      duplex: 'half',
    } as RequestInit)
    expect(putReq.headers.get('Content-Length')).toBeNull()
    const putResp = await worker.fetch(putReq, TEST_ENV)
    expect(putResp.status).toBe(413)
    expect(await putResp.json()).toEqual({ error: 'asset_too_large' })

    // POST /v1/assets/missing (64 KB cap)
    const hugeJsonStream = makeChunkedStream([
      TEXT_ENCODER.encode('{"hashes":["'),
      TEXT_ENCODER.encode('a'.repeat(40 * 1024)),
      TEXT_ENCODER.encode('b'.repeat(40 * 1024)),
      TEXT_ENCODER.encode('"]}'),
    ])
    const missingReq = new Request('https://sync.example.com/v1/assets/missing', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Type': 'application/json',
      },
      body: hugeJsonStream,
      duplex: 'half',
    } as RequestInit)
    expect(missingReq.headers.get('Content-Length')).toBeNull()
    const missingResp = await worker.fetch(missingReq, TEST_ENV)
    expect(missingResp.status).toBe(413)
    expect(await missingResp.json()).toEqual({ error: 'payload_too_large' })
  })

  it('enforces per-IP and per-user rate limits with 429 + Retry-After and ignores spoofed X-Forwarded-For', async () => {
    const limitedEnv: Env = {
      ...TEST_ENV,
      RATE_LIMIT_AUTH_PER_MIN: '2',
      RATE_LIMIT_WEBHOOK_PER_MIN: '2',
      RATE_LIMIT_SYNC_PER_MIN: '2',
    }

    // 1. Auth per-IP rate limit (constant CF-Connecting-IP, varying spoofed X-Forwarded-For)
    for (let i = 1; i <= 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/auth/logout',
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'CF-Connecting-IP': '198.51.100.10',
            'X-Forwarded-For': `203.0.113.${i}`,
          },
          body: JSON.stringify({ refreshToken: 'nonexistent' }),
        },
        limitedEnv,
      )
      expect(resp.status).not.toBe(429)
    }

    const blockedAuth = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'CF-Connecting-IP': '198.51.100.10',
          'X-Forwarded-For': '203.0.113.99',
        },
        body: JSON.stringify({ refreshToken: 'nonexistent' }),
      },
      limitedEnv,
    )
    expect(blockedAuth.status).toBe(429)
    expect(blockedAuth.headers.get('Cache-Control')).toBe('no-store')
    expect(Number(blockedAuth.headers.get('Retry-After'))).toBeGreaterThanOrEqual(1)
    expect(((await blockedAuth.json()) as { error: string }).error).toBe('rate_limit_exceeded')

    // Distinct CF-Connecting-IP is NOT affected
    const otherIpAuth = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'CF-Connecting-IP': '198.51.100.11',
        },
        body: JSON.stringify({ refreshToken: 'nonexistent' }),
      },
      limitedEnv,
    )
    expect(otherIpAuth.status).not.toBe(429)

    // 2. Webhook per-IP rate limit
    for (let i = 1; i <= 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/webhooks/apple',
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'CF-Connecting-IP': '198.51.100.20',
            'X-Forwarded-For': `192.0.2.${i}`,
          },
          body: '{}',
        },
        limitedEnv,
      )
      expect(resp.status).not.toBe(429)
    }

    const blockedWebhook = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'CF-Connecting-IP': '198.51.100.20',
          'X-Forwarded-For': '192.0.2.99',
        },
        body: '{}',
      },
      limitedEnv,
    )
    expect(blockedWebhook.status).toBe(429)
    expect(blockedWebhook.headers.get('Cache-Control')).toBe('no-store')
    expect(Number(blockedWebhook.headers.get('Retry-After'))).toBeGreaterThanOrEqual(1)

    // 3. Authenticated per-user rate limit
    for (let i = 0; i < 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/account',
        { headers: devAuthHeader('rate-user-a') },
        limitedEnv,
      )
      expect(resp.status).toBe(200)
    }
    const blockedUser = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: devAuthHeader('rate-user-a') },
      limitedEnv,
    )
    expect(blockedUser.status).toBe(429)
    expect(blockedUser.headers.get('Cache-Control')).toBe('no-store')
    expect(Number(blockedUser.headers.get('Retry-After'))).toBeGreaterThanOrEqual(1)

    // Different user is unaffected
    const otherUser = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: devAuthHeader('rate-user-b') },
      limitedEnv,
    )
    expect(otherUser.status).toBe(200)
  })

  it('rejects DEV_AUTH_TOKEN on DELETE /v1/account with 403 dev_token_forbidden', async () => {
    const resp = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: devAuthHeader('no-delete-dev-user'),
    })
    expect(resp.status).toBe(403)
    expect(resp.headers.get('Cache-Control')).toBe('no-store')
    expect(await resp.json()).toMatchObject({ error: 'dev_token_forbidden' })
  })

  it('rejects stale JWTs after DELETE /v1/account and after session revocation on /v1/bootstrap, /v1/sync/ws, and GET /v1/assets/:hash', async () => {
    // Part A: Stale JWT after DELETE /v1/account
    const userA = 'usr_stale_delete_1'
    const tokenA = await createSeededJwtSession(userA, 'fam-delete-1')
    const headersA = { Authorization: `Bearer ${tokenA}` }

    const accountBefore = await callWorker('https://sync.example.com/v1/account', {
      headers: headersA,
    })
    expect(accountBefore.status).toBe(200)

    const delResp = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: headersA,
    })
    expect(delResp.status).toBe(200)

    const dummyHash = 'b'.repeat(64)
    const bootstrapAfter = await callWorker('https://sync.example.com/v1/bootstrap', {
      headers: headersA,
    })
    expect(bootstrapAfter.status).toBe(401)
    expect(await bootstrapAfter.json()).toEqual({ error: 'account_not_found' })

    const wsAfter = await callWorker('https://sync.example.com/v1/sync/ws', {
      headers: {
        ...headersA,
        Upgrade: 'websocket',
        'X-Rem-Device-Id': 'dev-1',
      },
    })
    expect(wsAfter.status).toBe(401)
    expect(await wsAfter.json()).toEqual({ error: 'account_not_found' })

    const assetAfter = await callWorker(`https://sync.example.com/v1/assets/${dummyHash}`, {
      headers: headersA,
    })
    expect(assetAfter.status).toBe(401)
    expect(await assetAfter.json()).toEqual({ error: 'account_not_found' })

    // Part B: JWT whose refresh_tokens family was revoked is rejected on all JWT routes
    const userB = 'usr_stale_revoked_2'
    const familyB = 'fam-revoked-2'
    const tokenB = await createSeededJwtSession(userB, familyB)
    const headersB = { Authorization: `Bearer ${tokenB}` }

    const okBeforeRevoke = await callWorker('https://sync.example.com/v1/account', {
      headers: headersB,
    })
    expect(okBeforeRevoke.status).toBe(200)

    await TEST_ENV.DB!.prepare(
      'UPDATE refresh_tokens SET revoked_at = ?1 WHERE user_id = ?2 AND family_id = ?3',
    )
      .bind(Date.now(), userB, familyB)
      .run()

    for (const req of [
      new Request('https://sync.example.com/v1/bootstrap', { headers: headersB }),
      new Request('https://sync.example.com/v1/sync/ws', {
        headers: { ...headersB, Upgrade: 'websocket', 'X-Rem-Device-Id': 'dev-2' },
      }),
      new Request(`https://sync.example.com/v1/assets/${dummyHash}`, { headers: headersB }),
    ]) {
      const resp = await worker.fetch(req, TEST_ENV)
      expect(resp.status).toBe(401)
      expect(await resp.json()).toEqual({ error: 'account_not_found' })
    }
  })

  it('passes pre-R2-get notFoundBeforeMs timestamp to forgetAsset on GET /v1/assets/:hash miss', async () => {
    const user = 'forget-ts-user'
    const missingHash = 'c'.repeat(64)
    let r2GetTime = 0
    let forgetCall: { userId: string; hash: string; notFoundBeforeMs?: number } | null = null

    const customEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        get: async () => {
          r2GetTime = Date.now()
          return null
        },
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            forgetAsset: async (userId: string, hash: string, notFoundBeforeMs?: number) => {
              forgetCall = { userId, hash, notFoundBeforeMs }
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }

    const beforeMs = Date.now()
    const resp = await callWorker(
      `https://sync.example.com/v1/assets/${missingHash}`,
      { headers: devAuthHeader(user) },
      customEnv,
    )
    expect(resp.status).toBe(404)
    expect(forgetCall).not.toBeNull()
    expect(forgetCall!.userId).toBe(user)
    expect(forgetCall!.hash).toBe(missingHash)
    expect(typeof forgetCall!.notFoundBeforeMs).toBe('number')
    expect(forgetCall!.notFoundBeforeMs!).toBeGreaterThanOrEqual(beforeMs)
    expect(forgetCall!.notFoundBeforeMs!).toBeLessThanOrEqual(r2GetTime)
  })

  it('caps uncompressed Content-Encoding: gzip fallback on POST /v1/sync at 4 MB and handles stream read errors cleanly', async () => {
    const user = 'sync-gzip-fallback-user'
    const chunk = new Uint8Array(1024 * 1024).fill(0x41) // 'A' (not gzip magic 0x1f 0x8b)
    // 5 MB total (> 4 MB MAX_SYNC_WIRE_BYTES, < 8 MB MAX_SYNC_DECOMPRESSED_BYTES)
    const fiveMbStream = makeChunkedStream([chunk, chunk, chunk, chunk, chunk])
    const oversizedReq = new Request('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json',
      },
      body: fiveMbStream,
      duplex: 'half',
    } as RequestInit)
    const oversizedResp = await worker.fetch(oversizedReq, TEST_ENV)
    expect(oversizedResp.status).toBe(413)
    expect(((await oversizedResp.json()) as { error: string }).error).toBe('payload_too_large')

    // Stream error during prefix peek returns 400 invalid_gzip instead of unhandled crash
    const failingStream = new ReadableStream<Uint8Array>({
      pull() {
        throw new Error('simulated network reset')
      },
    })
    const failingReq = new Request('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json',
      },
      body: failingStream,
      duplex: 'half',
    } as RequestInit)
    const failingResp = await worker.fetch(failingReq, TEST_ENV)
    expect(failingResp.status).toBe(400)
    expect(((await failingResp.json()) as { error: string }).error).toBe('invalid_gzip')
  })

  it('passes expectedSnapshotR2Key to rebuildMissingSnapshot on GET /v1/bootstrap R2 miss', async () => {
    const user = 'bootstrap-rebuild-key-user'
    const expectedKey = `users/${user}/snapshots/42.json.gz`
    let passedArg: string | undefined

    const customEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        get: async () => null,
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            getBootstrapInfo: async () => ({ snapshotSeq: 42, snapshotR2Key: expectedKey }),
            rebuildMissingSnapshot: async (arg?: string) => {
              passedArg = arg
              return null
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }

    const resp = await callWorker(
      'https://sync.example.com/v1/bootstrap',
      { headers: devAuthHeader(user) },
      customEnv,
    )
    expect(resp.status).toBe(404)
    expect(passedArg).toBe(expectedKey)
  })

  it('catches unexpected errors in top-level fetch() boundary and returns sanitized 500 JSON with security headers', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const jwt = await signHs256Jwt(
      {
        sub: 'usr_err_boundary',
        typ: 'access',
        fam: 'fam-err',
        iat: nowSec,
        exp: nowSec + 900,
      },
      TEST_ENV.JWT_SECRET!,
    )

    const brokenEnv: Env = {
      ...TEST_ENV,
      DB: {
        prepare: () => {
          throw new Error('SUPER_SECRET_DB_STACK_DETAIL')
        },
      } as unknown as D1Database,
    }

    // verifyJwtAccountExists rethrows non-"no such table" D1 errors, exercising top-level fetch() catch
    const resp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${jwt}` } },
      brokenEnv,
    )
    expect(resp.status).toBe(500)
    expect(resp.headers.get('Cache-Control')).toBe('no-store')
    expect(resp.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(resp.headers.get('X-Frame-Options')).toBe('DENY')
    expect(resp.headers.get('Strict-Transport-Security')).toBe(
      'max-age=63072000; includeSubDomains',
    )
    const text = await resp.text()
    expect(text).not.toContain('SUPER_SECRET_DB_STACK_DETAIL')
    expect(JSON.parse(text)).toEqual({
      error: 'internal_error',
      message: 'internal server error',
    })
  })

  it('uses a separate generous rate-limit bucket for /v1/auth/providers and throttles 401 auth-fail attempts per IP', async () => {
    const limitedEnv: Env = {
      ...TEST_ENV,
      RATE_LIMIT_AUTH_PER_MIN: '2',
    }
    const ip = '198.51.100.77'

    // Exhaust auth:ip:<ip> on /v1/auth/logout
    for (let i = 0; i < 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/auth/logout',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': ip },
          body: JSON.stringify({ refreshToken: 'nonexistent' }),
        },
        limitedEnv,
      )
      expect(resp.status).not.toBe(429)
    }
    const blockedLogout = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': ip },
        body: JSON.stringify({ refreshToken: 'nonexistent' }),
      },
      limitedEnv,
    )
    expect(blockedLogout.status).toBe(429)

    // /v1/auth/providers has its own generous bucket (>= 300/min), so it still returns 200 for the same IP
    const providersResp = await callWorker(
      'https://sync.example.com/v1/auth/providers',
      { headers: { 'CF-Connecting-IP': ip } },
      limitedEnv,
    )
    expect(providersResp.status).toBe(200)

    // 401 failed auth attempts on authenticated /v1/* routes are rate-limited per IP (auth-fail:ip:<ip>)
    const bruteIp = '198.51.100.88'
    for (let i = 1; i <= 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/account',
        {
          headers: {
            Authorization: `Bearer wrong-token-${i}`,
            'CF-Connecting-IP': bruteIp,
            'X-Forwarded-For': `203.0.113.${i}`,
          },
        },
        limitedEnv,
      )
      expect(resp.status).toBe(401)
    }

    const throttledFail = await callWorker(
      'https://sync.example.com/v1/account',
      {
        headers: {
          Authorization: 'Bearer wrong-token-3',
          'CF-Connecting-IP': bruteIp,
          'X-Forwarded-For': '203.0.113.99',
        },
      },
      limitedEnv,
    )
    expect(throttledFail.status).toBe(429)
    expect(throttledFail.headers.get('Cache-Control')).toBe('no-store')
    expect(Number(throttledFail.headers.get('Retry-After'))).toBeGreaterThanOrEqual(1)
    expect(((await throttledFail.json()) as { error: string }).error).toBe('rate_limit_exceeded')

    // Valid authenticated request from the same IP is NOT blocked by auth-fail bucket
    const validFromSameIp = await callWorker(
      'https://sync.example.com/v1/account',
      {
        headers: {
          ...devAuthHeader('valid-nat-user'),
          'CF-Connecting-IP': bruteIp,
        },
      },
      limitedEnv,
    )
    expect(validFromSameIp.status).toBe(200)

    // Different CF-Connecting-IP still receives 401 (not 429)
    const otherIpFail = await callWorker(
      'https://sync.example.com/v1/account',
      {
        headers: {
          Authorization: 'Bearer wrong-token-other',
          'CF-Connecting-IP': '198.51.100.89',
        },
      },
      limitedEnv,
    )
    expect(otherIpFail.status).toBe(401)
  })

  it('preserves multiple Set-Cookie headers, gzipped manual-encoded bodies, and WebSocket 101 passthrough in applySecurityHeaders', async () => {
    // 1. Multiple Set-Cookie headers preserved
    const cookieHeaders = new Headers({ 'Content-Type': 'text/plain' })
    cookieHeaders.append('Set-Cookie', 'a=1; HttpOnly; Secure; Path=/')
    cookieHeaders.append('Set-Cookie', 'b=2; HttpOnly; Secure; Path=/v1/auth/')
    const cookieResp = applySecurityHeaders(new Response('ok', { status: 200, headers: cookieHeaders }), {
      isHttps: true,
      noStore: true,
      frameOptions: 'DENY',
    })
    expect(cookieResp.headers.getSetCookie()).toEqual([
      'a=1; HttpOnly; Secure; Path=/',
      'b=2; HttpOnly; Secure; Path=/v1/auth/',
    ])
    expect(cookieResp.headers.get('X-Content-Type-Options')).toBe('nosniff')
    expect(cookieResp.headers.get('X-Frame-Options')).toBe('DENY')
    expect(cookieResp.headers.get('Cache-Control')).toBe('no-store')

    // 2. Content-Encoding: gzip (encodeBody: 'manual') preserves exact compressed wire bytes
    const rawJson = JSON.stringify({ hello: 'compressed-bootstrap' })
    const compressedStream = new Response(rawJson).body!.pipeThrough(new CompressionStream('gzip'))
    const gzipBytes = new Uint8Array(await new Response(compressedStream).arrayBuffer())
    const gzipResp = new Response(gzipBytes, {
      status: 200,
      headers: {
        'Content-Type': 'application/json',
        'Content-Encoding': 'gzip',
      },
      encodeBody: 'manual',
    } as ResponseInit)
    const wrappedGzip = applySecurityHeaders(gzipResp, { isHttps: true, noStore: true })
    expect(wrappedGzip.headers.get('Content-Encoding')).toBe('gzip')
    expect(wrappedGzip.headers.get('Cache-Control')).toBe('no-store')
    expect(wrappedGzip.headers.get('X-Content-Type-Options')).toBe('nosniff')
    // Decompressing the raw wire body yields exact original JSON
    const wireBytes = new Uint8Array(await wrappedGzip.arrayBuffer())
    expect(wireBytes[0]).toBe(0x1f)
    expect(wireBytes[1]).toBe(0x8b)
    const decompressedText = await new Response(
      new Response(wireBytes).body!.pipeThrough(new DecompressionStream('gzip')),
    ).text()
    expect(decompressedText).toBe(rawJson)

    // 3. WebSocket 101 upgrade response passes through untouched (same reference)
    const wsPair = new WebSocketPair()
    const wsResp = new Response(null, { status: 101, webSocket: wsPair[0] })
    const wrappedWs = applySecurityHeaders(wsResp, {
      isHttps: true,
      noStore: true,
      frameOptions: 'DENY',
    })
    expect(wrappedWs).toBe(wsResp)
    expect(wrappedWs.status).toBe(101)
    wsPair[1].accept()
    wsPair[1].close()
  })
})
