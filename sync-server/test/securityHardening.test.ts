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

      // Zero inline event handlers or inline style attributes in HTML outside <script>
      const { scriptBody, htmlWithoutScript } = extractSingleScriptBlock(html)
      expect(htmlWithoutScript).not.toMatch(/\son[a-z]+\s*=/i)
      expect(htmlWithoutScript).not.toMatch(/\sstyle\s*=/i)

      const styleOpen = '<style>'
      const styleStart = html.indexOf(styleOpen)
      expect(styleStart).toBeGreaterThan(-1)
      const styleEnd = html.indexOf('</style>', styleStart + styleOpen.length)
      expect(styleEnd).toBeGreaterThan(-1)
      const styleBody = html.slice(styleStart + styleOpen.length, styleEnd)

      const expectedHash = await sha256Base64(scriptBody)
      const expectedStyleHash = await sha256Base64(styleBody)

      expect(resp.headers.get('Content-Security-Policy')).toBe(
        `default-src 'none'; style-src 'sha256-${expectedStyleHash}'; script-src 'sha256-${expectedHash}'; ` +
          `connect-src 'self'; img-src 'self' data:; form-action 'none'; base-uri 'none'; frame-ancestors 'none'`,
      )

      // URL cleanup happens BEFORE awaiting /v1/auth/providers and uses canonical URI safely
      const replaceStateIdx = scriptBody.indexOf('history.replaceState({}, \'\', getCanonicalRedirectUri())')
      const providersFetchIdx = scriptBody.indexOf("fetch('/v1/auth/providers')")
      expect(replaceStateIdx).toBeGreaterThan(-1)
      expect(providersFetchIdx).toBeGreaterThan(replaceStateIdx)
      expect(scriptBody).not.toContain('history.replaceState({}, \'\', location.pathname)')

      // PKCE_KEY is only cleared AFTER verifying pkce.state === state
      const stateCheckIdx = scriptBody.indexOf('pkce.state !== state')
      const errRemoveIdx = scriptBody.indexOf('sessionStorage.removeItem(PKCE_KEY)', stateCheckIdx)
      expect(stateCheckIdx).toBeGreaterThan(-1)
      expect(errRemoveIdx).toBeGreaterThan(stateCheckIdx)

      // Hardened portal behaviors: random per-session deviceId (memoized in memory if sessionStorage
      // throws), single-flight refresh dedup, 401-only session clearing, allowlisted errors, https URL check
      expect(scriptBody).not.toContain("'web-portal'")
      expect(scriptBody).toContain('getOrCreateDeviceId')
      expect(scriptBody).toContain('memoizedDeviceId')
      expect(scriptBody).toContain('inFlightRefresh')
      expect(scriptBody).toContain('refreshResp.status === 401')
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
    expect(scriptBody).toContain('\\u003cscript\\u003e')

    // Extract the DEFAULT_PRICE_DISPLAY literal and verify exact round-trip evaluation
    const literalMatch = /const DEFAULT_PRICE_DISPLAY = ([^\n]+)/.exec(scriptBody)
    expect(literalMatch).not.toBeNull()
    expect(literalMatch![1]).not.toContain('<')
    expect(literalMatch![1]).not.toContain('>')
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

    // 3b. Additional passive raster/audio types are preserved on PUT and GET
    for (const allowedMime of [
      'image/bmp',
      'image/heic',
      'image/heif',
      'image/avif',
      'image/tiff',
      'audio/flac',
      'audio/aiff',
      'audio/opus',
    ]) {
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

    // 3c. Safe audio MIME aliases are canonicalized on PUT and GET
    for (const [alias, canonical] of [
      ['audio/x-m4a', 'audio/mp4'],
      ['audio/m4a', 'audio/mp4'],
      ['audio/mp3', 'audio/mpeg'],
      ['audio/x-wav', 'audio/wav'],
      ['audio/x-aiff', 'audio/aiff'],
    ] as const) {
      const aliasBytes = TEXT_ENCODER.encode(`sample-alias-${alias}`)
      const aliasHash = await sha256HexBytes(aliasBytes)
      const putAlias = await callWorker(`https://sync.example.com/v1/assets/${aliasHash}`, {
        method: 'PUT',
        headers: { ...devAuthHeader(user), 'Content-Type': `${alias}; codecs=test` },
        body: aliasBytes,
      })
      expect(putAlias.status).toBe(200)
      expect(await putAlias.json()).toEqual({
        hash: aliasHash,
        sizeBytes: aliasBytes.byteLength,
        mime: canonical,
      })

      const getAlias = await callWorker(`https://sync.example.com/v1/assets/${aliasHash}`, {
        method: 'GET',
        headers: devAuthHeader(user),
      })
      expect(getAlias.status).toBe(200)
      expect(getAlias.headers.get('Content-Type')).toBe(canonical)
    }

    // 3d. Active/document types (JS, PDF) stay coerced to application/octet-stream
    for (const activeMime of ['application/javascript', 'text/javascript', 'application/pdf']) {
      const activeBytes = TEXT_ENCODER.encode(`sample-active-${activeMime}`)
      const activeHash = await sha256HexBytes(activeBytes)
      const putActive = await callWorker(`https://sync.example.com/v1/assets/${activeHash}`, {
        method: 'PUT',
        headers: { ...devAuthHeader(user), 'Content-Type': activeMime },
        body: activeBytes,
      })
      expect(putActive.status).toBe(200)
      expect(await putActive.json()).toEqual({
        hash: activeHash,
        sizeBytes: activeBytes.byteLength,
        mime: 'application/octet-stream',
      })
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

  it('allows auto-decompressed Content-Encoding: gzip bodies up to 8 MB, caps above 8 MB at 413, and handles stream/gzip errors cleanly', async () => {
    const user = 'sync-gzip-fallback-user'
    const chunk = new Uint8Array(1024 * 1024).fill(0x41) // 'A' (not gzip magic 0x1f 0x8b)
    // 5 MB total (> 4 MB MAX_SYNC_WIRE_BYTES, <= 8 MB MAX_SYNC_DECOMPRESSED_BYTES) passes the cap
    // and reaches JSON parsing (400 invalid_json rather than 413 payload_too_large).
    const fiveMbStream = makeChunkedStream([chunk, chunk, chunk, chunk, chunk])
    const fiveMbReq = new Request('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json',
      },
      body: fiveMbStream,
      duplex: 'half',
    } as RequestInit)
    const fiveMbResp = await worker.fetch(fiveMbReq, TEST_ENV)
    expect(fiveMbResp.status).toBe(400)
    expect(((await fiveMbResp.json()) as { error: string }).error).toBe('invalid_json')

    // 9 MB auto-decompressed body (> 8 MB MAX_SYNC_DECOMPRESSED_BYTES) is rejected with 413.
    const nineMbStream = makeChunkedStream(Array.from({ length: 9 }, () => chunk))
    const oversizedReq = new Request('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json',
      },
      body: nineMbStream,
      duplex: 'half',
    } as RequestInit)
    const oversizedResp = await worker.fetch(oversizedReq, TEST_ENV)
    expect(oversizedResp.status).toBe(413)
    expect(((await oversizedResp.json()) as { error: string }).error).toBe('payload_too_large')

    // Fast-fail declared Content-Length > 4 MB cancels request.body cleanly.
    let bodyCanceled = false
    const cancelTrackStream = new ReadableStream<Uint8Array>({
      pull() {
        return new Promise(() => {})
      },
      cancel() {
        bodyCanceled = true
      },
    })
    const fastFailReq = new Request('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Type': 'application/json',
        'Content-Length': String(5 * 1024 * 1024),
      },
      body: cancelTrackStream,
      duplex: 'half',
    } as RequestInit)
    const fastFailResp = await worker.fetch(fastFailReq, TEST_ENV)
    expect(fastFailResp.status).toBe(413)
    expect(bodyCanceled).toBe(true)

    // Multi-chunk (> 32 KiB compressed) gzip stream writes in 16 KiB slices and decompresses cleanly.
    const randomBytes = new Uint8Array(24 * 1024)
    crypto.getRandomValues(randomBytes)
    let randomHex = ''
    for (let i = 0; i < randomBytes.byteLength; i++) {
      randomHex += randomBytes[i].toString(16).padStart(2, '0')
    }
    const largePayload = JSON.stringify({
      deviceId: 'dev-gz',
      sinceSeq: 0,
      ops: [],
      ignored: randomHex,
    })
    const compressedLarge = new Uint8Array(
      await new Response(
        new Response(largePayload).body!.pipeThrough(new CompressionStream('gzip')),
      ).arrayBuffer(),
    )
    expect(compressedLarge.byteLength).toBeGreaterThan(16 * 1024)
    const largeGzResp = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        ...devAuthHeader(user),
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json',
      },
      body: compressedLarge,
    })
    expect(largeGzResp.status).toBe(200)

    // Multi-chunk (> 48 KiB) stream where decompression errors after the first 16 KiB slice:
    // verifies 16 KiB write slicing, writer.abort() on decompressed error, early loop termination,
    // and 400 invalid_gzip response without deadlock (avoids workerd's internal C++ DecompressionStream
    // spurious unhandledrejection on Z_DATA_ERROR).
    const chunkSizes: number[] = []
    let writerAborted = false
    const globalScope = globalThis as unknown as {
      DecompressionStream: typeof DecompressionStream
    }
    const RealDecompressionStream = globalScope.DecompressionStream
    class MockErrorDecompressionStream {
      readonly readable: ReadableStream<Uint8Array>
      readonly writable: WritableStream<Uint8Array>
      constructor() {
        let readableController!: ReadableStreamDefaultController<Uint8Array>
        this.readable = new ReadableStream<Uint8Array>({
          start(controller) {
            readableController = controller
          },
        })
        this.writable = new WritableStream<Uint8Array>(
          {
            write(chunk, controller) {
              chunkSizes.push(chunk.byteLength)
              readableController.error(new TypeError('simulated corrupt deflate'))
              // Hold the write pending until writer.abort() triggers controller.signal to prove
              // decompressed.status === 'error' aborts the writer before awaiting writePromise.
              return new Promise<void>((_, reject) => {
                const signal = (controller as WritableStreamDefaultController & { signal?: AbortSignal })
                  .signal
                if (signal) {
                  if (signal.aborted) {
                    writerAborted = true
                    reject(new Error('aborted'))
                    return
                  }
                  signal.addEventListener(
                    'abort',
                    () => {
                      writerAborted = true
                      reject(new Error('aborted'))
                    },
                    { once: true },
                  )
                } else {
                  reject(new Error('aborted'))
                }
              })
            },
            abort() {
              writerAborted = true
            },
          },
          new CountQueuingStrategy({ highWaterMark: 1 }),
        )
      }
    }
    globalScope.DecompressionStream =
      MockErrorDecompressionStream as unknown as typeof DecompressionStream
    try {
      const corruptLarge = new Uint8Array(64 * 1024)
      corruptLarge.set([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0xff], 0)
      const corruptResp = await callWorker('https://sync.example.com/v1/sync', {
        method: 'POST',
        headers: {
          ...devAuthHeader(user),
          'Content-Encoding': 'gzip',
          'Content-Type': 'application/json',
        },
        body: corruptLarge,
      })
      expect(corruptResp.status).toBe(400)
      expect(((await corruptResp.json()) as { error: string }).error).toBe('invalid_gzip')
      expect(chunkSizes).toEqual([16 * 1024])
      expect(writerAborted).toBe(true)
    } finally {
      globalScope.DecompressionStream = RealDecompressionStream
    }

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

    // Pre-auth peek blocks even valid tokens from the throttled IP (closes online brute-force oracle)
    // and does NOT burn additional D1 writes on rate_limits.
    const blockedValidFromSameIp = await callWorker(
      'https://sync.example.com/v1/account',
      {
        headers: {
          ...devAuthHeader('valid-nat-user'),
          'CF-Connecting-IP': bruteIp,
        },
      },
      limitedEnv,
    )
    expect(blockedValidFromSameIp.status).toBe(429)

    const countRow = await TEST_ENV.DB!.prepare(
      `SELECT count FROM rate_limits WHERE bucket_key = ?1 ORDER BY window_start DESC LIMIT 1`,
    )
      .bind(`auth-fail:ip:${bruteIp}`)
      .first<{ count: number }>()
    expect(countRow?.count).toBe(2)

    // Valid authenticated request from a different IP succeeds.
    const validFromOtherIp = await callWorker(
      'https://sync.example.com/v1/account',
      {
        headers: {
          ...devAuthHeader('valid-nat-user'),
          'CF-Connecting-IP': '198.51.100.90',
        },
      },
      limitedEnv,
    )
    expect(validFromOtherIp.status).toBe(200)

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

  it('returns 404/405 for unmatched non-/v1/, /v1/auth/*, and /v1/webhooks/* routes without touching auth-fail:ip:*', async () => {
    const probeIp = '198.51.100.120'
    const limitedEnv: Env = { ...TEST_ENV, RATE_LIMIT_AUTH_PER_MIN: '10' }

    // Non-/v1/ unmatched routes return 404 immediately (no 401 auth oracle).
    for (const [method, path] of [
      ['GET', '/favicon.ico'],
      ['GET', '/wp-login.php'],
      ['POST', '/health'],
      ['GET', '/v1'],
    ] as const) {
      const resp = await callWorker(
        `https://sync.example.com${path}`,
        { method, headers: { 'CF-Connecting-IP': probeIp } },
        limitedEnv,
      )
      expect(resp.status).toBe(404)
      expect(await resp.json()).toEqual({ error: 'not_found' })
    }

    // Unmatched /v1/auth/* and /v1/webhooks/* return 404 or 405 cleanly without incrementing auth-fail.
    const unknownAuth = await callWorker(
      'https://sync.example.com/v1/auth/nonexistent',
      { method: 'GET', headers: { 'CF-Connecting-IP': probeIp } },
      limitedEnv,
    )
    expect(unknownAuth.status).toBe(404)

    const wrongAuthMethod = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      { method: 'GET', headers: { 'CF-Connecting-IP': probeIp } },
      limitedEnv,
    )
    expect(wrongAuthMethod.status).toBe(405)
    expect(wrongAuthMethod.headers.get('Allow')).toBe('POST')

    const wrongProvidersMethod = await callWorker(
      'https://sync.example.com/v1/auth/providers',
      { method: 'POST', headers: { 'CF-Connecting-IP': probeIp } },
      limitedEnv,
    )
    expect(wrongProvidersMethod.status).toBe(405)
    expect(wrongProvidersMethod.headers.get('Allow')).toBe('GET, HEAD')

    const unknownWebhook = await callWorker(
      'https://sync.example.com/v1/webhooks/unknown',
      { method: 'POST', headers: { 'CF-Connecting-IP': probeIp } },
      limitedEnv,
    )
    expect(unknownWebhook.status).toBe(404)

    const wrongWebhookMethod = await callWorker(
      'https://sync.example.com/v1/webhooks/polar',
      { method: 'GET', headers: { 'CF-Connecting-IP': probeIp } },
      limitedEnv,
    )
    expect(wrongWebhookMethod.status).toBe(405)
    expect(wrongWebhookMethod.headers.get('Allow')).toBe('POST')

    const authFailRow = await TEST_ENV.DB!.prepare(
      'SELECT count FROM rate_limits WHERE bucket_key = ?1',
    )
      .bind(`auth-fail:ip:${probeIp}`)
      .first<{ count: number }>()
    expect(authFailRow).toBeNull()
  })

  it('groups IPv6 /128 addresses under a shared /64 rate-limit bucket and enforces tighter per-user billing limits', async () => {
    const limitedEnv: Env = {
      ...TEST_ENV,
      RATE_LIMIT_AUTH_PER_MIN: '2',
      RATE_LIMIT_SYNC_PER_MIN: '50',
      RATE_LIMIT_BILLING_PER_MIN: '2',
    }

    // Two different /128 suffixes in the same /64 exhaust the limit; a third /128 gets 429.
    for (const suffix of ['1', '2']) {
      const resp = await callWorker(
        'https://sync.example.com/v1/auth/logout',
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'CF-Connecting-IP': `2001:db8:cafe:1::${suffix}`,
          },
          body: JSON.stringify({ refreshToken: 'missing' }),
        },
        limitedEnv,
      )
      expect(resp.status).toBe(200)
    }
    const blockedV6 = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'CF-Connecting-IP': '2001:0db8:cafe:0001:dead:beef::3',
        },
        body: JSON.stringify({ refreshToken: 'missing' }),
      },
      limitedEnv,
    )
    expect(blockedV6.status).toBe(429)

    // Different /64 is unaffected.
    const otherPrefix = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'CF-Connecting-IP': '2001:db8:cafe:2::1',
        },
        body: JSON.stringify({ refreshToken: 'missing' }),
      },
      limitedEnv,
    )
    expect(otherPrefix.status).toBe(200)

    // Tighter per-user billing rate limit throttles /v1/trial/start before sync limit.
    const headers = {
      ...devAuthHeader('billing-rl-user'),
      'CF-Connecting-IP': '198.51.100.130',
    }
    for (let i = 0; i < 2; i++) {
      const resp = await callWorker(
        'https://sync.example.com/v1/trial/start',
        { method: 'POST', headers },
        limitedEnv,
      )
      expect(resp.status).not.toBe(429)
    }
    const blockedBilling = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers },
      limitedEnv,
    )
    expect(blockedBilling.status).toBe(429)
    // Normal account read still succeeds under sync limit.
    const accountOk = await callWorker('https://sync.example.com/v1/account', { headers }, limitedEnv)
    expect(accountOk.status).toBe(200)
  })

  it('strips Authorization/Cookie and sets verified X-Rem-Family-Id on GET /v1/sync/ws upgrades', async () => {
    const userId = 'usr_ws_hdr_1'
    const familyId = 'fam_ws_hdr_1'
    const jwt = await createSeededJwtSession(userId, familyId)
    let capturedHeaders: Headers | null = null

    const wsSpyEnv: Env = {
      ...TEST_ENV,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            fetch: async (req: Request) => {
              capturedHeaders = new Headers(req.headers)
              return new Response('ok', { status: 200 })
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }

    const jwtResp = await callWorker(
      'https://sync.example.com/v1/sync/ws',
      {
        headers: {
          Authorization: `Bearer ${jwt}`,
          Cookie: 'rem_oauth_state=secret-cookie',
          Upgrade: 'websocket',
          'X-Rem-Device-Id': 'dev-ws-1',
          'X-Rem-Family-Id': 'spoofed-fam',
        },
      },
      wsSpyEnv,
    )
    expect(jwtResp.status).toBe(200)
    expect(capturedHeaders!.get('Authorization')).toBeNull()
    expect(capturedHeaders!.get('Cookie')).toBeNull()
    expect(capturedHeaders!.get('X-Rem-User-Id')).toBe(userId)
    expect(capturedHeaders!.get('X-Rem-Device-Id')).toBe('dev-ws-1')
    expect(capturedHeaders!.get('X-Rem-Family-Id')).toBe(familyId)

    // dev_token has no familyId -> spoofed X-Rem-Family-Id is stripped.
    capturedHeaders = null
    const devResp = await callWorker(
      'https://sync.example.com/v1/sync/ws',
      {
        headers: {
          ...devAuthHeader('dev-ws-user'),
          Cookie: 'session=secret',
          Upgrade: 'websocket',
          'X-Rem-Device-Id': 'dev-ws-2',
          'X-Rem-Family-Id': 'spoofed-dev-fam',
        },
      },
      wsSpyEnv,
    )
    expect(devResp.status).toBe(200)
    expect(capturedHeaders!.get('Authorization')).toBeNull()
    expect(capturedHeaders!.get('Cookie')).toBeNull()
    expect(capturedHeaders!.get('X-Rem-Family-Id')).toBeNull()
  })

  it('guards PUT /v1/assets/:hash against mid-upload account deletion, R2 put error, R2 heal touch, and quota rollback', async () => {
    const bytes = TEXT_ENCODER.encode('asset-race-bytes-1')
    const hash = await sha256HexBytes(bytes)

    // 1. Account deleted during R2 put -> deletes R2 object, releases reservation, returns 401 account_not_found.
    const raceUser = 'usr_asset_del_race'
    const raceJwt = await createSeededJwtSession(raceUser, 'fam_asset_race')
    const deletedKeys: string[] = []
    const releasedHashes: string[] = []
    const delRaceEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        put: async () => {
          // Simulate concurrent DELETE /v1/account completing while R2 put was in flight.
          await TEST_ENV.DB!.prepare('DELETE FROM refresh_tokens WHERE user_id = ?1')
            .bind(raceUser)
            .run()
          await TEST_ENV.DB!.prepare('DELETE FROM users WHERE id = ?1').bind(raceUser).run()
          return null
        },
        delete: async (key: string | string[]) => {
          deletedKeys.push(...(Array.isArray(key) ? key : [key]))
        },
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            checkAssetQuota: async () => ({ status: 'allowed' }),
            releaseAssetReservation: async (h: string) => {
              releasedHashes.push(h)
            },
            recordAsset: async () => {
              throw new Error('recordAsset must not run after account deletion')
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }
    const raceResp = await callWorker(
      `https://sync.example.com/v1/assets/${hash}`,
      {
        method: 'PUT',
        headers: { Authorization: `Bearer ${raceJwt}`, 'Content-Type': 'image/png' },
        body: bytes,
      },
      delRaceEnv,
    )
    expect(raceResp.status).toBe(401)
    expect(await raceResp.json()).toEqual({ error: 'account_not_found' })
    expect(deletedKeys).toEqual([`users/${raceUser}/assets/${hash}`])
    expect(releasedHashes).toEqual([hash])

    // 2. R2 put throws -> calls releaseAssetReservation and returns 500.
    releasedHashes.length = 0
    const putFailEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        put: async () => {
          throw new Error('simulated R2 failure')
        },
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            checkAssetQuota: async () => ({ status: 'allowed' }),
            releaseAssetReservation: async (h: string) => {
              releasedHashes.push(h)
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }
    const failResp = await callWorker(
      `https://sync.example.com/v1/assets/${hash}`,
      {
        method: 'PUT',
        headers: { ...devAuthHeader('r2-fail-user'), 'Content-Type': 'image/png' },
        body: bytes,
      },
      putFailEnv,
    )
    expect(failResp.status).toBe(500)
    expect(releasedHashes).toEqual([hash])

    // 3. already_present R2 heal calls touchAsset after R2 put.
    const touchedHashes: string[] = []
    const healEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        head: async () => null,
        put: async () => null,
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            checkAssetQuota: async () => ({ status: 'already_present' }),
            touchAsset: async (h: string) => {
              touchedHashes.push(h)
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }
    const healResp = await callWorker(
      `https://sync.example.com/v1/assets/${hash}`,
      {
        method: 'PUT',
        headers: { ...devAuthHeader('r2-heal-user'), 'Content-Type': 'image/png' },
        body: bytes,
      },
      healEnv,
    )
    expect(healResp.status).toBe(200)
    expect(touchedHashes).toEqual([hash])

    // 4. quota_exceeded on recordAsset prefers stub.deleteUnrecordedAsset over raw ASSETS.delete.
    const unrecordedDeletes: Array<{ userId: string; hash: string }> = []
    let rawR2DeleteCalled = false
    const quotaEnv: Env = {
      ...TEST_ENV,
      ASSETS: {
        ...TEST_ENV.ASSETS,
        put: async () => null,
        delete: async () => {
          rawR2DeleteCalled = true
        },
      } as unknown as R2Bucket,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            checkAssetQuota: async () => ({ status: 'allowed' }),
            recordAsset: async () => ({ status: 'quota_exceeded' }),
            deleteUnrecordedAsset: async (u: string, h: string) => {
              unrecordedDeletes.push({ userId: u, hash: h })
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }
    const quotaResp = await callWorker(
      `https://sync.example.com/v1/assets/${hash}`,
      {
        method: 'PUT',
        headers: { ...devAuthHeader('r2-quota-user'), 'Content-Type': 'image/png' },
        body: bytes,
      },
      quotaEnv,
    )
    expect(quotaResp.status).toBe(413)
    expect(unrecordedDeletes).toEqual([{ userId: 'r2-quota-user', hash }])
    expect(rawR2DeleteCalled).toBe(false)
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

  it('rejects JWT families with only superseded or revoked refresh_tokens via single-query verifyJwtAccountExists and applies migration 0009 index', async () => {
    // 1. Verify migration 0009 columns and active-family partial index exist in D1.
    const cols = await TEST_ENV.DB!.prepare('PRAGMA table_info(refresh_tokens)').all<{
      name: string
    }>()
    const colNames = cols.results.map((c) => c.name)
    expect(colNames).toContain('superseded_at')
    expect(colNames).toContain('superseded_by')
    expect(colNames).toContain('retry_count')

    const idx = await TEST_ENV.DB!.prepare(
      "SELECT name, sql FROM sqlite_master WHERE type = 'index' AND name = 'idx_refresh_tokens_active_family'",
    ).first<{ name: string; sql: string }>()
    expect(idx?.name).toBe('idx_refresh_tokens_active_family')
    expect(idx?.sql).toContain('revoked_at IS NULL AND superseded_at IS NULL')

    // 2. Active family succeeds on JWT routes with a single D1 prepare() call in verifyJwtAccountExists.
    const userId = 'usr_superseded_only_jwt'
    const familyId = 'fam-superseded-only'
    const jwt = await createSeededJwtSession(userId, familyId)
    const headers = { Authorization: `Bearer ${jwt}` }

    let prepareCalls = 0
    const countingEnv: Env = {
      ...TEST_ENV,
      DB: new Proxy(TEST_ENV.DB!, {
        get(target, prop, receiver) {
          if (prop === 'prepare') {
            return (sql: string) => {
              if (sql.includes('FROM refresh_tokens') && sql.includes('INNER JOIN users')) {
                prepareCalls += 1
              }
              return target.prepare(sql)
            }
          }
          const val = Reflect.get(target, prop, receiver)
          return typeof val === 'function' ? val.bind(target) : val
        },
      }),
    }

    const okResp = await callWorker('https://sync.example.com/v1/account', { headers }, countingEnv)
    expect(okResp.status).toBe(200)
    expect(prepareCalls).toBe(1)

    // 3. Mark the family's only row as superseded (revoked_at IS NULL, superseded_at IS NOT NULL):
    //    verifyJwtAccountExists MUST reject it on all JWT-protected routes.
    await TEST_ENV.DB!.prepare(
      'UPDATE refresh_tokens SET superseded_at = ?1, superseded_by = ?2 WHERE user_id = ?3 AND family_id = ?4',
    )
      .bind(Date.now(), 'next-hash-missing', userId, familyId)
      .run()

    const dummyHash = 'd'.repeat(64)
    for (const req of [
      new Request('https://sync.example.com/v1/account', { headers }),
      new Request('https://sync.example.com/v1/bootstrap', { headers }),
      new Request('https://sync.example.com/v1/sync/ws', {
        headers: { ...headers, Upgrade: 'websocket', 'X-Rem-Device-Id': 'dev-sup' },
      }),
      new Request(`https://sync.example.com/v1/assets/${dummyHash}`, { headers }),
    ]) {
      const resp = await worker.fetch(req, TEST_ENV)
      expect(resp.status).toBe(401)
      expect(await resp.json()).toEqual({ error: 'account_not_found' })
    }

    // 4. Deleting the user row while an active refresh_tokens row exists is still rejected by INNER JOIN users.
    const userOrphan = 'usr_orphan_rt_check'
    const famOrphan = 'fam-orphan-rt'
    const orphanJwt = await createSeededJwtSession(userOrphan, famOrphan)
    const fkBefore = await TEST_ENV.DB!.prepare('PRAGMA foreign_keys').first<{
      foreign_keys: number
    }>()
    try {
      await TEST_ENV.DB!.prepare('PRAGMA foreign_keys = OFF').run()
      await TEST_ENV.DB!.prepare('DELETE FROM users WHERE id = ?1').bind(userOrphan).run()
    } finally {
      if (fkBefore?.foreign_keys === 1) {
        await TEST_ENV.DB!.prepare('PRAGMA foreign_keys = ON').run()
      }
    }
    const orphanResp = await callWorker('https://sync.example.com/v1/account', {
      headers: { Authorization: `Bearer ${orphanJwt}` },
    })
    expect(orphanResp.status).toBe(401)
    expect(await orphanResp.json()).toEqual({ error: 'account_not_found' })
  })
})
