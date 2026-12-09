import { env } from 'cloudflare:test'
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest'
import {
  authenticateRequest,
  decodeBase64Url,
  decodeBase64UrlToString,
  isDevAuthEnabled,
  signHs256Jwt,
  verifyHs256Jwt,
} from '../src/auth'
import { computeEmailTrialClaimHmac, computeTrialClaimHmac } from '../src/entitlements'
import worker from '../src/index'
import {
  APPLE_BILLING_EVENT_RETENTION_MS,
  cleanupExpiredRecords,
  POLAR_BILLING_EVENT_RETENTION_MS,
  REVOKED_REFRESH_TOKEN_RETENTION_MS,
} from '../src/maintenance'
import {
  ACCESS_TOKEN_TTL_SEC,
  CONCURRENT_RACE_WINDOW_MS,
  deleteAccountData,
  isAllowedClientRedirectUri,
  MAX_SUPERSEDED_RETRIES,
  processPendingAccountDeletions,
  resetJwksCache,
  verifyJwtAccountExists,
  verifyOidcIdToken,
} from '../src/oauth'
import type { Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env

function toBase64Url(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i])
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

async function pkceChallenge(verifier: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))
  return toBase64Url(new Uint8Array(digest))
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

function derToPem(der: ArrayBuffer, label: string): string {
  const bytes = new Uint8Array(der)
  let binary = ''
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i])
  const b64 = btoa(binary).match(/.{1,64}/g)?.join('\n') ?? ''
  return `-----BEGIN ${label}-----\n${b64}\n-----END ${label}-----`
}

async function generateRs256KeyPair() {
  const pair = (await crypto.subtle.generateKey(
    {
      name: 'RSASSA-PKCS1-v1_5',
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256',
    },
    true,
    ['sign', 'verify'],
  )) as CryptoKeyPair
  const publicJwk = (await crypto.subtle.exportKey('jwk', pair.publicKey)) as JsonWebKey
  return { privateKey: pair.privateKey, publicJwk: { ...publicJwk, kid: 'test-rsa-1', alg: 'RS256' } }
}

async function generateEs256KeyPair() {
  const pair = (await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' },
    true,
    ['sign', 'verify'],
  )) as CryptoKeyPair
  const publicJwk = (await crypto.subtle.exportKey('jwk', pair.publicKey)) as JsonWebKey
  const pkcs8 = (await crypto.subtle.exportKey('pkcs8', pair.privateKey)) as ArrayBuffer
  return {
    privateKey: pair.privateKey,
    privatePem: derToPem(pkcs8, 'PRIVATE KEY'),
    publicJwk: { ...publicJwk, kid: 'test-ec-1', alg: 'ES256' },
  }
}

async function signRs256Jwt(
  payload: Record<string, unknown>,
  privateKey: CryptoKey,
  kid = 'test-rsa-1',
): Promise<string> {
  const enc = new TextEncoder()
  const headerB64 = toBase64Url(enc.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT', kid })))
  const payloadB64 = toBase64Url(enc.encode(JSON.stringify(payload)))
  const sig = new Uint8Array(
    await crypto.subtle.sign('RSASSA-PKCS1-v1_5', privateKey, enc.encode(`${headerB64}.${payloadB64}`)),
  )
  return `${headerB64}.${payloadB64}.${toBase64Url(sig)}`
}

async function signEs256Jwt(
  payload: Record<string, unknown>,
  privateKey: CryptoKey,
  kid = 'test-ec-1',
): Promise<string> {
  const enc = new TextEncoder()
  const headerB64 = toBase64Url(enc.encode(JSON.stringify({ alg: 'ES256', typ: 'JWT', kid })))
  const payloadB64 = toBase64Url(enc.encode(JSON.stringify(payload)))
  const sig = new Uint8Array(
    await crypto.subtle.sign(
      { name: 'ECDSA', hash: 'SHA-256' },
      privateKey,
      enc.encode(`${headerB64}.${payloadB64}`),
    ),
  )
  return `${headerB64}.${payloadB64}.${toBase64Url(sig)}`
}

async function applyAuthMigration() {
  await applyAllMigrations(TEST_ENV.DB!)
}

function callWorker(url: string, init?: RequestInit, customEnv: Env = TEST_ENV): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

describe('OAuth, token refresh, isolation, and account deletion', () => {
  let googleKey: Awaited<ReturnType<typeof generateRs256KeyPair>>
  let appleClientKey: Awaited<ReturnType<typeof generateEs256KeyPair>>
  let appleIdpKey: Awaited<ReturnType<typeof generateEs256KeyPair>>

  beforeAll(async () => {
    await applyAuthMigration()
    googleKey = await generateRs256KeyPair()
    appleClientKey = await generateEs256KeyPair()
    appleIdpKey = await generateEs256KeyPair()
  })

  afterEach(async () => {
    vi.restoreAllMocks()
    resetJwksCache()
    try {
      await TEST_ENV.DB!.prepare('DELETE FROM rate_limits').run()
    } catch {
      // ignore if table not present
    }
  })

  async function completeGoogleLogin(opts: {
    sub: string
    email: string
    emailVerified?: unknown
    redirectUri?: string
    deviceId?: string
    env?: Env
  }) {
    const activeEnv = opts.env ?? TEST_ENV
    const redirectUri = opts.redirectUri ?? 'http://127.0.0.1:41234/auth/callback'
    const verifier = 'google_pkce_verifier_0123456789abcdefghijklmnopqrstuvwxyz'
    const challenge = await pkceChallenge(verifier)

    const startUrl = new URL('https://sync.example.com/v1/auth/google/start')
    startUrl.searchParams.set('redirect_uri', redirectUri)
    startUrl.searchParams.set('code_challenge', challenge)
    startUrl.searchParams.set('code_challenge_method', 'S256')
    startUrl.searchParams.set('state', 'client-csrf-123')

    const startResp = await callWorker(startUrl.toString(), undefined, activeEnv)
    expect(startResp.status).toBe(302)
    const setCookieHeader = startResp.headers.get('Set-Cookie') ?? ''
    const stateCookiePair = setCookieHeader.split(';')[0]
    expect(stateCookiePair).toMatch(/^rem_oauth_state=.+/)
    const idpUrl = new URL(startResp.headers.get('Location')!)
    expect(idpUrl.origin).toBe('https://accounts.google.com')
    const serverState = idpUrl.searchParams.get('state')!
    const nonce = idpUrl.searchParams.get('nonce')!

    const nowSec = Math.floor(Date.now() / 1000)
    const claims: Record<string, unknown> = {
      iss: 'https://accounts.google.com',
      aud: 'google-test-client-id',
      sub: opts.sub,
      email: opts.email,
      nonce,
      iat: nowSec,
      exp: nowSec + 300,
    }
    if (opts.emailVerified === undefined) {
      claims.email_verified = true
    } else if (opts.emailVerified !== 'OMIT') {
      claims.email_verified = opts.emailVerified
    }
    const idToken = await signRs256Jwt(claims, googleKey.privateKey)

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://oauth2.googleapis.com/token') {
        return new Response(JSON.stringify({ id_token: idToken }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://www.googleapis.com/oauth2/v3/certs') {
        return new Response(JSON.stringify({ keys: [googleKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      throw new Error(`unexpected outbound fetch: ${target}`)
    })

    const cbUrl = new URL('https://sync.example.com/v1/auth/google/callback')
    cbUrl.searchParams.set('code', 'idp-auth-code-1')
    cbUrl.searchParams.set('state', serverState)
    const cbResp = await callWorker(
      cbUrl.toString(),
      { headers: { Cookie: stateCookiePair } },
      activeEnv,
    )
    expect(cbResp.status).toBe(302)
    const clientCallback = new URL(cbResp.headers.get('Location')!)
    expect(clientCallback.origin + clientCallback.pathname).toBe(redirectUri)
    expect(clientCallback.searchParams.get('state')).toBe('client-csrf-123')
    const oneTimeCode = clientCallback.searchParams.get('code')!
    expect(oneTimeCode).toMatch(/^rem_code_/)

    const exchangeResp = await callWorker(
      'https://sync.example.com/v1/auth/exchange',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          code: oneTimeCode,
          codeVerifier: verifier,
          redirectUri,
          deviceId: opts.deviceId ?? 'dev-mac-1',
        }),
      },
      activeEnv,
    )
    expect(exchangeResp.status).toBe(200)
    expect(exchangeResp.headers.get('Cache-Control')).toBe('no-store')
    return (await exchangeResp.json()) as {
      accessToken: string
      expiresIn: number
      refreshToken: string
      account: { id: string; email: string | null; provider: string }
    }
  }

  it('reports configured auth providers and rejects disallowed redirect URIs', async () => {
    const providers = await callWorker('https://sync.example.com/v1/auth/providers')
    expect(providers.status).toBe(200)
    expect(await providers.json()).toEqual({
      google: true,
      apple: false,
      devToken: true,
      subscriptionRequired: false,
      upgradeUrl: null,
    })

    const challenge = await pkceChallenge('verifier_0123456789abcdefghijklmnopqrstuvwxyz_12345')
    const evilRedirect = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent('https://evil.example.com/auth/callback')}&code_challenge=${challenge}`,
    )
    expect(evilRedirect.status).toBe(400)
  })

  it('completes Google OAuth + PKCE, rotates refresh tokens, detects reuse, and supports logout', async () => {
    const session = await completeGoogleLogin({
      sub: 'google-sub-alice',
      email: 'alice@example.com',
    })
    expect(session.account.id).toMatch(/^usr_/)
    expect(session.account.email).toBe('alice@example.com')
    expect(session.account.provider).toBe('google')
    expect(ACCESS_TOKEN_TTL_SEC).toBe(3600)
    expect(session.expiresIn).toBe(ACCESS_TOKEN_TTL_SEC)

    const accountResp = await callWorker('https://sync.example.com/v1/account', {
      headers: { Authorization: `Bearer ${session.accessToken}` },
    })
    expect(accountResp.status).toBe(200)
    expect(await accountResp.json()).toEqual({
      id: session.account.id,
      email: 'alice@example.com',
      providers: ['google'],
      authMethod: 'jwt',
      syncEnabled: true,
      subscriptionRequired: false,
      subscriptionStatus: 'none',
      upgradeUrl: null,
      entitlement: {
        state: 'self_hosted',
        syncEnabled: true,
        provider: 'self_hosted',
        plan: 'self_hosted',
        expiresAt: null,
        cancelAtPeriodEnd: false,
        canStartTrial: false,
        trialDays: 30,
        priceDisplay: '$5/year',
        canSubscribePolar: false,
        canManageBilling: false,
      },
    })

    const devAccountResp = await callWorker('https://sync.example.com/v1/account', {
      headers: { Authorization: 'Bearer test-dev-secret:selfhost-u1' },
    })
    expect(devAccountResp.status).toBe(200)
    expect(await devAccountResp.json()).toEqual({
      id: 'selfhost-u1',
      email: null,
      providers: ['dev_token'],
      authMethod: 'dev_token',
      syncEnabled: true,
      subscriptionRequired: false,
      subscriptionStatus: 'none',
      upgradeUrl: null,
      entitlement: {
        state: 'self_hosted',
        syncEnabled: true,
        provider: 'dev_token',
        plan: 'self_hosted',
        expiresAt: null,
        cancelAtPeriodEnd: false,
        canStartTrial: false,
        trialDays: 30,
        priceDisplay: '$5/year',
        canSubscribePolar: false,
        canManageBilling: false,
      },
    })

    // Refresh rotates the refresh token and issues a valid new access token.
    const refresh1 = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(refresh1.status).toBe(200)
    const refreshed = (await refresh1.json()) as typeof session
    expect(refreshed.refreshToken).not.toBe(session.refreshToken)
    expect(refreshed.account.id).toBe(session.account.id)

    // Reusing the OLD refresh token fails and revokes the entire token family.
    const reuse = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session.refreshToken }),
    })
    expect(reuse.status).toBe(401)
    expect(await reuse.json()).toEqual({ error: 'refresh_token_reused' })

    // Even the newly rotated token from the same family is now revoked.
    const afterReuse = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: refreshed.refreshToken }),
    })
    expect(afterReuse.status).toBe(401)

    // Re-login maps to the exact same account ID, then logout revokes the new token.
    const session2 = await completeGoogleLogin({
      sub: 'google-sub-alice',
      email: 'alice@example.com',
    })
    expect(session2.account.id).toBe(session.account.id)

    const logoutResp = await callWorker('https://sync.example.com/v1/auth/logout', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session2.refreshToken }),
    })
    expect(logoutResp.status).toBe(200)

    const afterLogout = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session2.refreshToken }),
    })
    expect(afterLogout.status).toBe(401)
  })

  it('completes Sign in with Apple form_post flow with ES256 client secret and rem:// callback', async () => {
    const envWithApple: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
    }
    const redirectUri = 'rem://auth/callback'
    const verifier = 'apple_pkce_verifier_0123456789abcdefghijklmnopqrstuvwxyz'
    const challenge = await pkceChallenge(verifier)

    const startResp = await callWorker(
      `https://sync.example.com/v1/auth/apple/start?redirect_uri=${encodeURIComponent(redirectUri)}&code_challenge=${challenge}&state=apple-csrf-1`,
      undefined,
      envWithApple,
    )
    expect(startResp.status).toBe(302)
    const appleAuthUrl = new URL(startResp.headers.get('Location')!)
    expect(appleAuthUrl.origin).toBe('https://appleid.apple.com')
    expect(appleAuthUrl.searchParams.get('response_mode')).toBe('form_post')
    const serverState = appleAuthUrl.searchParams.get('state')!
    const nonce = appleAuthUrl.searchParams.get('nonce')!

    const nowSec = Math.floor(Date.now() / 1000)
    const appleIdToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem.test',
        sub: 'apple-sub-001',
        email: 'appleuser@privaterelay.appleid.com',
        email_verified: 'true',
        nonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(JSON.stringify({ id_token: appleIdToken }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      throw new Error(`unexpected outbound fetch: ${target}`)
    })

    const form = new FormData()
    form.set('code', 'apple-code-xyz')
    form.set('state', serverState)
    const cbResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/callback',
      { method: 'POST', body: form },
      envWithApple,
    )
    expect(cbResp.status).toBe(302)
    const location = cbResp.headers.get('Location')!
    expect(location.startsWith('rem://auth/callback?code=rem_code_')).toBe(true)
    const oneTimeCode = new URL(location).searchParams.get('code')!

    // Wrong PKCE verifier is rejected and consumes the one-time code.
    const badExchange = await callWorker(
      'https://sync.example.com/v1/auth/exchange',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          code: oneTimeCode,
          codeVerifier: 'wrong_verifier_0123456789abcdefghijklmnopqrstuvwxyz',
          redirectUri,
        }),
      },
      envWithApple,
    )
    expect(badExchange.status).toBe(401)
  })

  it('stores Apple refresh_token and revokes it with Apple on DELETE /v1/account (Guideline 5.1.1(v))', async () => {
    const envWithApple: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
    }
    const redirectUri = 'rem://auth/callback'
    const verifier = 'apple_revoke_pkce_verifier_0123456789abcdefghijklmnopqrstuvwxyz'
    const challenge = await pkceChallenge(verifier)

    const startResp = await callWorker(
      `https://sync.example.com/v1/auth/apple/start?redirect_uri=${encodeURIComponent(redirectUri)}&code_challenge=${challenge}&state=apple-csrf-revoke`,
      undefined,
      envWithApple,
    )
    expect(startResp.status).toBe(302)
    const appleAuthUrl = new URL(startResp.headers.get('Location')!)
    const serverState = appleAuthUrl.searchParams.get('state')!
    const nonce = appleAuthUrl.searchParams.get('nonce')!

    const nowSec = Math.floor(Date.now() / 1000)
    const appleIdToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem.test',
        sub: 'apple-sub-revoke-test',
        email: 'revoke-me@privaterelay.appleid.com',
        email_verified: true,
        nonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    const revokeCalls: URLSearchParams[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(
          JSON.stringify({
            id_token: appleIdToken,
            refresh_token: 'apple_rt_secret_12345',
          }),
          {
            status: 200,
            headers: { 'Content-Type': 'application/json' },
          },
        )
      }
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/revoke') {
        const body = typeof init?.body === 'string' ? init.body : ''
        revokeCalls.push(new URLSearchParams(body))
        return new Response(null, { status: 200 })
      }
      throw new Error(`unexpected outbound fetch: ${target}`)
    })

    const form = new FormData()
    form.set('code', 'apple-code-revoke')
    form.set('state', serverState)
    const cbResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/callback',
      { method: 'POST', body: form },
      envWithApple,
    )
    expect(cbResp.status).toBe(302)
    const oneTimeCode = new URL(cbResp.headers.get('Location')!).searchParams.get('code')!

    const exchangeResp = await callWorker(
      'https://sync.example.com/v1/auth/exchange',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          code: oneTimeCode,
          codeVerifier: verifier,
          redirectUri,
          deviceId: 'dev-iphone-1',
        }),
      },
      envWithApple,
    )
    expect(exchangeResp.status).toBe(200)
    const session = (await exchangeResp.json()) as { accessToken: string; account: { id: string } }

    const stored = await TEST_ENV.DB!.prepare(
      `SELECT provider_refresh_token FROM auth_identities WHERE user_id = ?1 AND provider = 'apple'`,
    )
      .bind(session.account.id)
      .first<{ provider_refresh_token: string | null }>()
    // Stored encrypted at rest (enc:v2:... with HKDF-SHA256 + AAD), never plaintext.
    expect(stored?.provider_refresh_token).toMatch(/^enc:v2:/)
    expect(stored?.provider_refresh_token).not.toContain('apple_rt_secret_12345')

    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${session.accessToken}` },
      },
      envWithApple,
    )
    expect(delResp.status).toBe(200)
    expect(await delResp.json()).toEqual({ deleted: true })

    expect(revokeCalls).toHaveLength(1)
    expect(revokeCalls[0].get('client_id')).toBe('com.shettyh.rem.test')
    expect(revokeCalls[0].get('token')).toBe('apple_rt_secret_12345')
    expect(revokeCalls[0].get('token_type_hint')).toBe('refresh_token')
    expect(revokeCalls[0].get('client_secret')?.split('.')).toHaveLength(3)
  })

  it('authenticates native iOS Sign in with Apple via POST /v1/auth/apple/native and revokes native refresh_token on delete', async () => {
    const envWithApple: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
    }
    const rawNonce = 'native_ios_apple_nonce_0123456789abcdef'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)

    const nativeIdToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-native-001',
        email: 'native@privaterelay.appleid.com',
        email_verified: true,
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    const tokenCalls: URLSearchParams[] = []
    const revokeCalls: URLSearchParams[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/token') {
        const params = new URLSearchParams(typeof init?.body === 'string' ? init.body : '')
        tokenCalls.push(params)
        return new Response(
          JSON.stringify({
            id_token: nativeIdToken,
            refresh_token: 'apple_native_rt_999',
          }),
          {
            status: 200,
            headers: { 'Content-Type': 'application/json' },
          },
        )
      }
      if (target === 'https://appleid.apple.com/auth/revoke') {
        const params = new URLSearchParams(typeof init?.body === 'string' ? init.body : '')
        revokeCalls.push(params)
        // Simulate Apple accepting revocation only for the matching native bundle client_id.
        if (params.get('client_id') === 'com.shettyh.rem') {
          return new Response(null, { status: 200 })
        }
        return new Response(JSON.stringify({ error: 'invalid_grant' }), { status: 400 })
      }
      throw new Error(`unexpected outbound fetch: ${target}`)
    })

    // Wrong nonce is rejected with 401.
    const badNonceResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: nativeIdToken,
          nonce: 'wrong_nonce_0123456789abcdef',
          deviceId: 'dev-iphone-native',
        }),
      },
      envWithApple,
    )
    expect(badNonceResp.status).toBe(401)

    // Valid native identityToken + authorizationCode creates session and stores native refresh_token.
    const okResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: nativeIdToken,
          authorizationCode: 'native-auth-code-abc',
          nonce: rawNonce,
          email: 'native@privaterelay.appleid.com',
          deviceId: 'dev-iphone-native',
        }),
      },
      envWithApple,
    )
    expect(okResp.status).toBe(200)
    const session = (await okResp.json()) as {
      accessToken: string
      refreshToken: string
      account: { id: string; email: string | null; provider: string }
    }
    expect(session.account.provider).toBe('apple')
    expect(session.account.email).toBe('native@privaterelay.appleid.com')
    expect(tokenCalls).toHaveLength(1)
    expect(tokenCalls[0].get('client_id')).toBe('com.shettyh.rem')
    expect(tokenCalls[0].get('code')).toBe('native-auth-code-abc')

    // Deleting the account retries with com.shettyh.rem and revokes the native refresh_token.
    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${session.accessToken}` },
      },
      envWithApple,
    )
    expect(delResp.status).toBe(200)
    expect(revokeCalls.some((c) => c.get('client_id') === 'com.shettyh.rem' && c.get('token') === 'apple_native_rt_999')).toBe(true)
    await TEST_ENV.DB!.prepare('DELETE FROM pending_account_deletions WHERE user_id = ?1')
      .bind(session.account.id)
      .run()
  })

  it('enforces two-user OAuth isolation and purges DO + R2 + D1 on DELETE /v1/account', async () => {
    const userA = await completeGoogleLogin({
      sub: 'google-iso-a',
      email: 'iso-a@example.com',
    })
    const userB = await completeGoogleLogin({
      sub: 'google-iso-b',
      email: 'iso-b@example.com',
    })
    expect(userA.account.id).not.toBe(userB.account.id)

    const bytes = new TextEncoder().encode('private-user-a-image')
    const hash = await sha256Hex(bytes)

    const putAsset = await callWorker(`https://sync.example.com/v1/assets/${hash}`, {
      method: 'PUT',
      headers: {
        Authorization: `Bearer ${userA.accessToken}`,
        'Content-Type': 'image/png',
      },
      body: bytes,
    })
    expect(putAsset.status).toBe(200)

    const syncA = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${userA.accessToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        deviceId: 'dev-a',
        sinceSeq: 0,
        ops: [
          {
            opId: 'op-iso-a-1',
            payload: {
              type: 'deckUpsert',
              id: 'd-a',
              name: 'Deck A',
              color: '#4f46e5',
              settings: {
                newPerDay: 20,
                maxReviews: 200,
                learnSteps: '1m 10m',
                insertionOrder: 'sequential',
                relearnSteps: '10m',
                minimumInterval: 1,
                leechThreshold: 8,
                leechAction: 'tag',
                buryRelated: true,
                showTimer: false,
                desiredRetention: 0.9,
                maximumInterval: 36500,
                fsrsWeights: null,
              },
              createdAt: 1000,
              hlc: '0000000001000-0000-aaaaaaaa',
            },
          },
        ],
      }),
    })
    expect(syncA.status).toBe(200)

    // User B sees neither User A's ops nor User A's asset.
    const syncB = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${userB.accessToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ deviceId: 'dev-b', sinceSeq: 0, ops: [] }),
    })
    expect(await syncB.json()).toEqual({
      latestSeq: 0,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
    })
    const assetB = await callWorker(`https://sync.example.com/v1/assets/${hash}`, {
      headers: { Authorization: `Bearer ${userB.accessToken}` },
    })
    expect(assetB.status).toBe(404)

    // User A deletes their account.
    const delA = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${userA.accessToken}` },
    })
    expect(delA.status).toBe(200)
    expect(await delA.json()).toEqual({ deleted: true })

    // User A's stale JWT is rejected with 401 account_not_found, and R2/DO/refresh token are purged.
    const staleJwtAsset = await callWorker(`https://sync.example.com/v1/assets/${hash}`, {
      headers: { Authorization: `Bearer ${userA.accessToken}` },
    })
    expect(staleJwtAsset.status).toBe(401)
    expect(await staleJwtAsset.json()).toEqual({ error: 'account_not_found' })

    const staleJwtSync = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${userA.accessToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ deviceId: 'dev-a', sinceSeq: 0, ops: [] }),
    })
    expect(staleJwtSync.status).toBe(401)
    expect(await staleJwtSync.json()).toEqual({ error: 'account_not_found' })

    const refreshAfterDel = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: userA.refreshToken }),
    })
    expect(refreshAfterDel.status).toBe(401)

    // Verify underlying R2 object and DO op log were actually purged, and dev_token cannot impersonate usr_*.
    expect(await TEST_ENV.ASSETS.get(`users/${userA.account.id}/assets/${hash}`)).toBeNull()
    const devImpersonate = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${TEST_ENV.DEV_AUTH_TOKEN}:${userA.account.id}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ deviceId: 'dev-a', sinceSeq: 0, ops: [] }),
    })
    expect(devImpersonate.status).toBe(401)
    const doStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(userA.account.id))
    const doResult = await doStub.sync({ deviceId: 'dev-a', sinceSeq: 0, ops: [] }, userA.account.id)
    expect(doResult).toEqual({
      status: 'ok',
      response: {
        latestSeq: 0,
        hasMore: false,
        ackedOpIds: [],
        ops: [],
      },
    })
  })

  it('blocks unpaid users with 402 when REQUIRE_SUBSCRIPTION is true, while allowing allowlisted and subscribed users', async () => {
    const gatedEnv: Env = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
      ALLOWED_EMAILS: 'vip@example.com, owner@example.com',
      UPGRADE_URL: 'https://shettyh.fyi/rem-cloud',
    }

    const providers = await callWorker('https://sync.example.com/v1/auth/providers', undefined, gatedEnv)
    expect(await providers.json()).toEqual({
      google: true,
      apple: false,
      devToken: false,
      subscriptionRequired: true,
      upgradeUrl: 'https://shettyh.fyi/rem-cloud',
    })

    const unpaid = await completeGoogleLogin({
      sub: 'google-sub-unpaid',
      email: 'unpaid@example.com',
    })
    const allowlisted = await completeGoogleLogin({
      sub: 'google-sub-vip',
      email: 'VIP@example.com',
    })

    // Unpaid user can inspect their account, but sync & asset routes return 402.
    const unpaidAccount = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${unpaid.accessToken}` } },
      gatedEnv,
    )
    expect(unpaidAccount.status).toBe(200)
    expect(await unpaidAccount.json()).toMatchObject({
      id: unpaid.account.id,
      syncEnabled: false,
      subscriptionRequired: true,
      subscriptionStatus: 'none',
      upgradeUrl: 'https://shettyh.fyi/rem-cloud',
    })

    const blockedSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${unpaid.accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ deviceId: 'dev-u', sinceSeq: 0, ops: [] }),
      },
      gatedEnv,
    )
    expect(blockedSync.status).toBe(402)
    expect(await blockedSync.json()).toMatchObject({
      error: 'subscription_required',
      upgradeUrl: 'https://shettyh.fyi/rem-cloud',
    })

    const assetHash = await sha256Hex(new TextEncoder().encode('blocked-asset'))
    const blockedAsset = await callWorker(
      `https://sync.example.com/v1/assets/${assetHash}`,
      {
        method: 'PUT',
        headers: {
          Authorization: `Bearer ${unpaid.accessToken}`,
          'Content-Type': 'image/png',
        },
        body: 'blocked-asset',
      },
      gatedEnv,
    )
    expect(blockedAsset.status).toBe(402)

    // Allowlisted user can sync immediately.
    const vipSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${allowlisted.accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ deviceId: 'dev-vip', sinceSeq: 0, ops: [] }),
      },
      gatedEnv,
    )
    expect(vipSync.status).toBe(200)

    // Granting an active entitlement in D1 immediately unblocks the previously unpaid user.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, current_period_end, updated_at)
       VALUES (?1, 'active', 'cloud', 'manual', ?2, ?3)`,
    )
      .bind(unpaid.account.id, Date.now() + 86_400_000, Date.now())
      .run()

    const unblockedSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${unpaid.accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ deviceId: 'dev-u', sinceSeq: 0, ops: [] }),
      },
      gatedEnv,
    )
    expect(unblockedSync.status).toBe(200)
  })

  it('serves /premium and /cloud pages, retires /v1/waitlist with 410, and still honors legacy approved early_access rows', async () => {
    const gatedEnv: Env = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
      UPGRADE_URL: 'https://rem-sync.shettyh.fyi/premium',
    }

    for (const path of ['/premium', '/premium/', '/cloud', '/cloud/']) {
      const page = await callWorker(`https://sync.example.com${path}`, undefined, gatedEnv)
      expect(page.status).toBe(200)
      expect(page.headers.get('Content-Type')).toContain('text/html')
      const html = await page.text()
      expect(html).toContain('rem Premium')
      expect(html).toContain('/v1/trial/start')
      expect(html).not.toContain('/v1/invites/redeem')
    }

    const retiredWaitlist = await callWorker(
      'https://sync.example.com/v1/waitlist',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'beta@example.com' }),
      },
      gatedEnv,
    )
    expect(retiredWaitlist.status).toBe(410)
    expect(await retiredWaitlist.json()).toMatchObject({
      error: 'waitlist_retired',
      premiumUrl: 'https://sync.example.com/premium',
    })

    const betaUser = await completeGoogleLogin({
      sub: 'google-sub-beta',
      email: 'beta@example.com',
    })

    // Legacy approved row in early_access continues to grant active allowlisted access.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO early_access(email, status, created_at, updated_at)
       VALUES ('beta@example.com', 'approved', ?1, ?1)
       ON CONFLICT(email) DO UPDATE SET status = 'approved', updated_at = ?1`,
    )
      .bind(Date.now())
      .run()

    const accountResp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${betaUser.accessToken}` } },
      gatedEnv,
    )
    expect(accountResp.status).toBe(200)
    expect(await accountResp.json()).toMatchObject({
      email: 'beta@example.com',
      syncEnabled: true,
      subscriptionRequired: true,
      subscriptionStatus: 'allowlisted',
      entitlement: {
        state: 'active',
        syncEnabled: true,
        provider: 'allowlist',
        plan: 'early_access',
        expiresAt: null,
        canStartTrial: false,
      },
    })

    const approvedSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${betaUser.accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ deviceId: 'dev-beta', sinceSeq: 0, ops: [] }),
      },
      gatedEnv,
    )
    expect(approvedSync.status).toBe(200)
  })

  it('scheduled cleanup purges expired oauth_codes and expired/old revoked refresh_tokens while preserving active and recently revoked tokens', async () => {
    const now = Date.now()
    const userId = 'usr_cleanup_test'
    await TEST_ENV.DB!.prepare(
      'INSERT OR IGNORE INTO users(id, email, created_at) VALUES (?1, ?2, ?3)',
    )
      .bind(userId, 'cleanup@example.com', now)
      .run()

    // Seed expired and live oauth_codes.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO oauth_codes(code_hash, user_id, provider, email, code_challenge, redirect_uri, expires_at, created_at)
       VALUES ('expired_code', ?1, 'google', 'cleanup@example.com', 'ch', 'rem://auth/callback', ?2, ?3),
              ('live_code', ?1, 'google', 'cleanup@example.com', 'ch', 'rem://auth/callback', ?4, ?3)`,
    )
      .bind(userId, now - 10_000, now - 60_000, now + 60_000)
      .run()

    // Seed active, expired, recently revoked (keep for replay detection), and old revoked (purge) refresh tokens.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO refresh_tokens(token_hash, family_id, user_id, device_id, expires_at, revoked_at, created_at)
       VALUES ('rt_active', 'fam1', ?1, 'd1', ?2, NULL, ?3),
              ('rt_expired', 'fam2', ?1, 'd1', ?4, NULL, ?3),
              ('rt_revoked_recent', 'fam3', ?1, 'd1', ?2, ?5, ?3),
              ('rt_revoked_old', 'fam4', ?1, 'd1', ?2, ?6, ?3)`,
    )
      .bind(
        userId,
        now + 86_400_000,
        now - 1000,
        now - 5_000,
        now - 60_000,
        now - REVOKED_REFRESH_TOKEN_RETENTION_MS - 60_000,
      )
      .run()

    const report = await cleanupExpiredRecords(TEST_ENV, now)
    expect(report.oauthCodes).toBeGreaterThanOrEqual(1)
    expect(report.refreshTokens).toBeGreaterThanOrEqual(2)

    const remainingCodes = (
      await TEST_ENV.DB!.prepare('SELECT code_hash FROM oauth_codes WHERE user_id = ?1')
        .bind(userId)
        .all<{ code_hash: string }>()
    ).results.map((r) => r.code_hash)
    expect(remainingCodes).toEqual(['live_code'])

    const remainingTokens = (
      await TEST_ENV.DB!.prepare(
        'SELECT token_hash FROM refresh_tokens WHERE user_id = ?1 ORDER BY token_hash',
      )
        .bind(userId)
        .all<{ token_hash: string }>()
    ).results.map((r) => r.token_hash)
    expect(remainingTokens).toEqual(['rt_active', 'rt_revoked_recent'])
  })

  it('supports commit-on-next-use recovery across dropped responses, overnight sleep (>1h), concurrent races within 60s, and unique JWT jti', async () => {
    expect(CONCURRENT_RACE_WINDOW_MS).toBe(60_000)
    expect(MAX_SUPERSEDED_RETRIES).toBe(5)

    // 1. Dropped response / overnight sleep (>15s, >1h) recovery on the same device:
    //    retrying superseded T0 succeeds even hours later AND revokes the older unconfirmed T1a
    //    so T1a becomes a reuse tripwire.
    const sessionSleep = await completeGoogleLogin({
      sub: 'google-sub-sleep-recovery',
      email: 'sleep@example.com',
      deviceId: 'dev-mac-1',
    })
    const t0Sleep = sessionSleep.refreshToken

    const rotSleep = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: t0Sleep, deviceId: 'dev-mac-1' }),
    })
    expect(rotSleep.status).toBe(200)
    const t1aSleep = (await rotSleep.json()) as typeof sessionSleep
    expect(t1aSleep.expiresIn).toBe(ACCESS_TOKEN_TTL_SEC)
    expect(t1aSleep.refreshToken).not.toBe(t0Sleep)
    // Unique jti ensures access tokens minted within the same second differ.
    expect(t1aSleep.accessToken).not.toBe(sessionSleep.accessToken)
    const jwtPayload0 = await verifyHs256Jwt(sessionSleep.accessToken, TEST_ENV.JWT_SECRET!)
    const jwtPayload1 = await verifyHs256Jwt(t1aSleep.accessToken, TEST_ENV.JWT_SECRET!)
    expect(typeof jwtPayload0?.jti).toBe('string')
    expect(typeof jwtPayload1?.jti).toBe('string')
    expect(jwtPayload0?.jti).not.toBe(jwtPayload1?.jti)
    expect(Number(jwtPayload1?.exp) - Number(jwtPayload1?.iat)).toBe(ACCESS_TOKEN_TTL_SEC)

    // Simulate overnight sleep (8 hours elapsed after dropped response): backdate superseded_at and created_at.
    const eightHoursAgo = Date.now() - 8 * 60 * 60 * 1000
    const t0SleepHash = await sha256Hex(new TextEncoder().encode(t0Sleep))
    const t1aSleepHash = await sha256Hex(new TextEncoder().encode(t1aSleep.refreshToken))
    await TEST_ENV.DB!.batch([
      TEST_ENV.DB!.prepare('UPDATE refresh_tokens SET superseded_at = ?1 WHERE token_hash = ?2').bind(
        eightHoursAgo,
        t0SleepHash,
      ),
      TEST_ENV.DB!.prepare('UPDATE refresh_tokens SET created_at = ?1 WHERE token_hash = ?2').bind(
        eightHoursAgo,
        t1aSleepHash,
      ),
    ])

    const overnightRetry = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: t0Sleep, deviceId: 'dev-mac-1' }),
    })
    expect(overnightRetry.status).toBe(200)
    const t1bSleep = (await overnightRetry.json()) as typeof sessionSleep
    expect(t1bSleep.refreshToken).not.toBe(t0Sleep)
    expect(t1bSleep.refreshToken).not.toBe(t1aSleep.refreshToken)

    // Prior unconfirmed active token T1a (>60s old) was immediately revoked as a reuse tripwire.
    const t1aRow = await TEST_ENV.DB!.prepare(
      'SELECT revoked_at, superseded_at FROM refresh_tokens WHERE token_hash = ?1',
    )
      .bind(t1aSleepHash)
      .first<{ revoked_at: number | null; superseded_at: number | null }>()
    expect(t1aRow?.revoked_at).not.toBeNull()

    // Presenting the revoked unconfirmed T1a trips full family revocation, killing T1b too.
    const staleT1aReplay = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: t1aSleep.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(staleT1aReplay.status).toBe(401)
    expect(await staleT1aReplay.json()).toEqual({ error: 'refresh_token_reused' })

    const t1bAfterTripwire = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: t1bSleep.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(t1bAfterTripwire.status).toBe(401)
    expect(await t1bAfterTripwire.json()).toEqual({ error: 'refresh_token_reused' })

    // 2. Concurrent same-device race within CONCURRENT_RACE_WINDOW_MS (60s) keeps both siblings
    //    valid until one rotates forward, which permanently revokes T0 and the unused sibling.
    const sessionRace = await completeGoogleLogin({
      sub: 'google-sub-race-window',
      email: 'race@example.com',
      deviceId: 'dev-mac-1',
    })
    const t0Race = sessionRace.refreshToken

    const [raceRespA, raceRespB] = await Promise.all([
      callWorker('https://sync.example.com/v1/auth/refresh', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t0Race, deviceId: 'dev-mac-1' }),
      }),
      callWorker('https://sync.example.com/v1/auth/refresh', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t0Race, deviceId: 'dev-mac-1' }),
      }),
    ])
    expect(raceRespA.status).toBe(200)
    expect(raceRespB.status).toBe(200)
    const siblingA = (await raceRespA.json()) as typeof sessionRace
    const siblingB = (await raceRespB.json()) as typeof sessionRace
    expect(siblingA.refreshToken).not.toBe(siblingB.refreshToken)
    expect(siblingA.accessToken).not.toBe(siblingB.accessToken)

    // Both siblings are currently active in D1 because they were issued within 60s.
    const sibAHash = await sha256Hex(new TextEncoder().encode(siblingA.refreshToken))
    const sibBHash = await sha256Hex(new TextEncoder().encode(siblingB.refreshToken))
    const sibRows = await TEST_ENV.DB!.prepare(
      'SELECT token_hash, revoked_at, superseded_at FROM refresh_tokens WHERE token_hash IN (?1, ?2)',
    )
      .bind(sibAHash, sibBHash)
      .all<{ token_hash: string; revoked_at: number | null; superseded_at: number | null }>()
    expect(sibRows.results).toHaveLength(2)
    for (const r of sibRows.results) {
      expect(r.revoked_at).toBeNull()
      expect(r.superseded_at).toBeNull()
    }

    // Client commits siblingA by rotating it forward -> T2a; T0 and unused siblingB are revoked.
    const commitResp = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: siblingA.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(commitResp.status).toBe(200)
    const committed = (await commitResp.json()) as typeof sessionRace

    const t0RaceHash = await sha256Hex(new TextEncoder().encode(t0Race))
    const revokedCheck = await TEST_ENV.DB!.prepare(
      'SELECT token_hash, revoked_at FROM refresh_tokens WHERE token_hash IN (?1, ?2)',
    )
      .bind(t0RaceHash, sibBHash)
      .all<{ token_hash: string; revoked_at: number | null }>()
    expect(revokedCheck.results).toHaveLength(2)
    for (const r of revokedCheck.results) {
      expect(r.revoked_at).not.toBeNull()
    }

    // Replaying now-revoked T0 even on the same device immediately revokes the family (including T2a).
    const replayCommittedPredecessor = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: t0Race, deviceId: 'dev-mac-1' }),
    })
    expect(replayCommittedPredecessor.status).toBe(401)
    expect(await replayCommittedPredecessor.json()).toEqual({ error: 'refresh_token_reused' })

    const deadAfterPredecessorReplay = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: committed.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(deadAfterPredecessorReplay.status).toBe(401)

    // 3. Different deviceId replaying a superseded token immediately revokes the entire family.
    const sessionCross = await completeGoogleLogin({
      sub: 'google-sub-cross-superseded',
      email: 'cross-sup@example.com',
      deviceId: 'dev-mac-1',
    })
    const firstCross = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionCross.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(firstCross.status).toBe(200)
    const crossT1 = (await firstCross.json()) as typeof sessionCross

    const crossReplay = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionCross.refreshToken, deviceId: 'dev-attacker-99' }),
    })
    expect(crossReplay.status).toBe(401)
    expect(await crossReplay.json()).toEqual({ error: 'refresh_token_reused' })

    const victimAfterCross = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: crossT1.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(victimAfterCross.status).toBe(401)
  })

  it('blocks lockstep coexistence attacks and enforces offline-victim superseded retry cap', async () => {
    // 1. Lockstep coexistence attack blocked:
    //    Victim rotates T0 -> T1a. Attacker (with stolen T0 + spoofed deviceId) retries T0 -> T1b,
    //    then rotates T1b -> T2b. Forward rotation MUST immediately revoke victim's T1a so when
    //    victim next presents T1a, the entire family (including attacker's T2b) is revoked.
    const closeCalls: Array<{ reason?: string; familyId?: string }> = []
    const envWithWsSpy: Env = {
      ...TEST_ENV,
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: (id: DurableObjectId) => {
          const stub = TEST_ENV.USER_SYNC.get(id)
          return new Proxy(stub, {
            get(target, prop, receiver) {
              if (prop === 'closeWebSockets') {
                return async (reason?: string, familyId?: string) => {
                  closeCalls.push({ reason, familyId })
                  return 1
                }
              }
              const val = Reflect.get(target, prop, receiver)
              return typeof val === 'function' ? val.bind(target) : val
            },
          })
        },
      } as unknown as Env['USER_SYNC'],
    }

    const sessionLockstep = await completeGoogleLogin({
      sub: 'google-sub-lockstep',
      email: 'lockstep@example.com',
      deviceId: 'dev-mac-1',
      env: envWithWsSpy,
    })
    const t0 = sessionLockstep.refreshToken

    const victimRot1 = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t0, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(victimRot1.status).toBe(200)
    const t1a = (await victimRot1.json()) as typeof sessionLockstep

    // Attacker replays superseded T0 with spoofed deviceId -> gets T1b.
    const attackerRetry = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t0, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(attackerRetry.status).toBe(200)
    const t1b = (await attackerRetry.json()) as typeof sessionLockstep

    // Attacker rotates T1b -> T2b.
    const attackerRot2 = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t1b.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(attackerRot2.status).toBe(200)
    const t2b = (await attackerRot2.json()) as typeof sessionLockstep

    // Victim's T1a MUST already be revoked in D1.
    const t1aHash = await sha256Hex(new TextEncoder().encode(t1a.refreshToken))
    const t1aState = await TEST_ENV.DB!.prepare(
      'SELECT revoked_at FROM refresh_tokens WHERE token_hash = ?1',
    )
      .bind(t1aHash)
      .first<{ revoked_at: number | null }>()
    expect(t1aState?.revoked_at).not.toBeNull()

    // Victim presents T1a -> 401 refresh_token_reused, revokes attacker's T2b, closes WS for family.
    const victimPresentsT1a = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t1a.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(victimPresentsT1a.status).toBe(401)
    expect(await victimPresentsT1a.json()).toEqual({ error: 'refresh_token_reused' })
    expect(closeCalls).toHaveLength(1)
    expect(closeCalls[0].reason).toBe('session_revoked')
    expect(closeCalls[0].familyId).toMatch(/^fam_/)

    // Attacker's T2b and access JWT are both dead.
    const attackerT2bDead = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: t2b.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(attackerT2bDead.status).toBe(401)
    const t2bAuthCtx = await authenticateRequest(
      new Request('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${t2b.accessToken}` },
      }),
      envWithWsSpy,
    )
    expect(
      await verifyJwtAccountExists(envWithWsSpy, t2bAuthCtx!.userId, t2bAuthCtx!.familyId),
    ).toBe(false)

    // 2. Offline-victim retry cap: MAX_SUPERSEDED_RETRIES (5) retries succeed, 6th revokes family.
    closeCalls.length = 0
    const sessionCap = await completeGoogleLogin({
      sub: 'google-sub-retry-cap',
      email: 'cap@example.com',
      deviceId: 'dev-mac-1',
      env: envWithWsSpy,
    })
    const capFirst = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: sessionCap.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(capFirst.status).toBe(200)
    const mintedTokens: string[] = [((await capFirst.json()) as typeof sessionCap).refreshToken]

    for (let i = 1; i <= MAX_SUPERSEDED_RETRIES; i++) {
      const retryResp = await callWorker(
        'https://sync.example.com/v1/auth/refresh',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ refreshToken: sessionCap.refreshToken, deviceId: 'dev-mac-1' }),
        },
        envWithWsSpy,
      )
      expect(retryResp.status).toBe(200)
      mintedTokens.push(((await retryResp.json()) as typeof sessionCap).refreshToken)
    }

    // 6th superseded retry exceeds MAX_SUPERSEDED_RETRIES -> revokes entire family + closes WS.
    const sixthRetry = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: sessionCap.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(sixthRetry.status).toBe(401)
    expect(await sixthRetry.json()).toEqual({ error: 'refresh_token_reused' })
    expect(closeCalls).toHaveLength(1)

    for (const deadToken of mintedTokens) {
      const deadResp = await callWorker(
        'https://sync.example.com/v1/auth/refresh',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ refreshToken: deadToken, deviceId: 'dev-mac-1' }),
        },
        envWithWsSpy,
      )
      expect(deadResp.status).toBe(401)
    }
  })

  it('revokes both active and superseded tokens on logout and account deletion', async () => {
    // 1. Logout using active T1 revokes both T0 (superseded) and T1 (active).
    const sessionLogout = await completeGoogleLogin({
      sub: 'google-sub-logout-superseded',
      email: 'logout-sup@example.com',
      deviceId: 'dev-mac-1',
    })
    const logoutRot = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLogout.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(logoutRot.status).toBe(200)
    const logoutT1 = (await logoutRot.json()) as typeof sessionLogout

    const logoutResp = await callWorker('https://sync.example.com/v1/auth/logout', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: logoutT1.refreshToken }),
    })
    expect(logoutResp.status).toBe(200)

    const retrySupersededAfterLogout = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLogout.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(retrySupersededAfterLogout.status).toBe(401)
    expect(await retrySupersededAfterLogout.json()).toEqual({ error: 'refresh_token_reused' })

    // 2. Logout using superseded T0 also revokes active T1.
    const sessionLogoutOld = await completeGoogleLogin({
      sub: 'google-sub-logout-via-superseded',
      email: 'logout-via-sup@example.com',
      deviceId: 'dev-mac-1',
    })
    const logoutOldRot = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLogoutOld.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(logoutOldRot.status).toBe(200)
    const logoutOldT1 = (await logoutOldRot.json()) as typeof sessionLogoutOld

    const logoutViaT0 = await callWorker('https://sync.example.com/v1/auth/logout', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLogoutOld.refreshToken }),
    })
    expect(logoutViaT0.status).toBe(200)

    const activeAfterLogoutViaT0 = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: logoutOldT1.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(activeAfterLogoutViaT0.status).toBe(401)
    expect(await activeAfterLogoutViaT0.json()).toEqual({ error: 'refresh_token_reused' })

    // 3. Account deletion removes both active and superseded rows.
    const sessionDel = await completeGoogleLogin({
      sub: 'google-sub-delete-superseded',
      email: 'delete-sup@example.com',
      deviceId: 'dev-mac-1',
    })
    const delRot = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionDel.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(delRot.status).toBe(200)
    const delT1 = (await delRot.json()) as typeof sessionDel

    const delResp = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${delT1.accessToken}` },
    })
    expect(delResp.status).toBe(200)

    for (const token of [sessionDel.refreshToken, delT1.refreshToken]) {
      const resp = await callWorker('https://sync.example.com/v1/auth/refresh', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: token, deviceId: 'dev-mac-1' }),
      })
      expect(resp.status).toBe(401)
      expect(await resp.json()).toEqual({ error: 'invalid_refresh_token' })
    }
  })

  it('upgrades legacy unknown device_id on first rotation, keeps bound device_id immutable, and rejects cross-device active takeover', async () => {
    // 1. Legacy `device_id = 'unknown'` upgrades cleanly on first rotation so both T0 and T1 are
    //    bound to the caller's device and subsequent same-device superseded retries succeed.
    const sessionLegacy = await completeGoogleLogin({
      sub: 'google-sub-legacy-unknown',
      email: 'legacy@example.com',
      deviceId: '',
    })
    const legacyT0Hash = await sha256Hex(new TextEncoder().encode(sessionLegacy.refreshToken))
    const beforeUpgrade = await TEST_ENV.DB!.prepare(
      'SELECT device_id FROM refresh_tokens WHERE token_hash = ?1',
    )
      .bind(legacyT0Hash)
      .first<{ device_id: string }>()
    expect(beforeUpgrade?.device_id).toBe('unknown')

    const upgradedResp = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLegacy.refreshToken, deviceId: 'dev-upgraded-1' }),
    })
    expect(upgradedResp.status).toBe(200)
    const upgradedT1 = (await upgradedResp.json()) as typeof sessionLegacy
    const upgradedT1Hash = await sha256Hex(new TextEncoder().encode(upgradedT1.refreshToken))

    const upgradedRows = await TEST_ENV.DB!.prepare(
      'SELECT token_hash, device_id FROM refresh_tokens WHERE token_hash IN (?1, ?2)',
    )
      .bind(legacyT0Hash, upgradedT1Hash)
      .all<{ token_hash: string; device_id: string }>()
    expect(upgradedRows.results).toHaveLength(2)
    for (const r of upgradedRows.results) {
      expect(r.device_id).toBe('dev-upgraded-1')
    }

    // Same-device superseded retry on upgraded T0 succeeds!
    const retryUpgradedT0 = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLegacy.refreshToken, deviceId: 'dev-upgraded-1' }),
    })
    expect(retryUpgradedT0.status).toBe(200)

    // Cross-device retry on upgraded T0 revokes family.
    const crossUpgraded = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionLegacy.refreshToken, deviceId: 'dev-attacker' }),
    })
    expect(crossUpgraded.status).toBe(401)
    expect(await crossUpgraded.json()).toEqual({ error: 'refresh_token_reused' })

    // 2. Un-upgraded `device_id = 'unknown'` cannot retry superseded tokens.
    const sessionStillUnknown = await completeGoogleLogin({
      sub: 'google-sub-still-unknown',
      email: 'still-unknown@example.com',
      deviceId: '',
    })
    const rotUnknown = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionStillUnknown.refreshToken }),
    })
    expect(rotUnknown.status).toBe(200)
    const retryUnknownSuperseded = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionStillUnknown.refreshToken, deviceId: 'unknown' }),
    })
    expect(retryUnknownSuperseded.status).toBe(401)
    expect(await retryUnknownSuperseded.json()).toEqual({ error: 'refresh_token_reused' })

    // 3. Cross-device active rotation on a bound device_id is rejected immediately and revokes family.
    const session2 = await completeGoogleLogin({
      sub: 'google-sub-cross-takeover',
      email: 'takeover@example.com',
    })
    const attackerRotate = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session2.refreshToken, deviceId: 'dev-attacker-99' }),
    })
    expect(attackerRotate.status).toBe(401)
    expect(await attackerRotate.json()).toEqual({ error: 'refresh_token_reused' })

    const victimRetry = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session2.refreshToken, deviceId: 'dev-mac-1' }),
    })
    expect(victimRetry.status).toBe(401)
    expect(await victimRetry.json()).toEqual({ error: 'refresh_token_reused' })

    // 4. Sending deviceId: 'unknown' or omitting it keeps bound device_id immutable ('dev-mac-1').
    const sessionImmutable = await completeGoogleLogin({
      sub: 'google-sub-immutable-dev',
      email: 'immutable@example.com',
      deviceId: 'dev-mac-1',
    })
    const unknownDeviceRotate = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: sessionImmutable.refreshToken, deviceId: 'unknown' }),
    })
    expect(unknownDeviceRotate.status).toBe(200)
    const immRotated = (await unknownDeviceRotate.json()) as typeof sessionImmutable
    const immHash = await sha256Hex(new TextEncoder().encode(immRotated.refreshToken))
    const immRow = await TEST_ENV.DB!.prepare(
      'SELECT device_id FROM refresh_tokens WHERE token_hash = ?1',
    )
      .bind(immHash)
      .first<{ device_id: string }>()
    expect(immRow?.device_id).toBe('dev-mac-1')

    // 5. Non-string deviceId never triggers a 500 crash and preserves bound device_id.
    const session3 = await completeGoogleLogin({
      sub: 'google-sub-nonstring-dev',
      email: 'nonstring@example.com',
    })
    const weirdDevice = await callWorker('https://sync.example.com/v1/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: session3.refreshToken, deviceId: 12345 }),
    })
    expect(weirdDevice.status).toBe(200)
  })

  it('handles HEAD requests on public read-only routes without returning 401', async () => {
    const htmlPaths = ['/premium', '/cloud', '/privacy', '/terms', '/support']
    for (const path of htmlPaths) {
      const resp = await callWorker(`https://sync.example.com${path}`, { method: 'HEAD' })
      expect(resp.status).toBe(200)
      expect(resp.headers.get('Content-Type')).toContain('text/html')
      expect(await resp.text()).toBe('')
    }

    for (const path of ['/', '/sync']) {
      const resp = await callWorker(`https://sync.example.com${path}`, { method: 'HEAD' })
      expect(resp.status).toBe(302)
      expect(['/premium', 'https://sync.example.com/premium']).toContain(
        resp.headers.get('Location'),
      )
      expect(await resp.text()).toBe('')
    }

    for (const path of ['/health', '/v1/auth/providers']) {
      const resp = await callWorker(`https://sync.example.com${path}`, { method: 'HEAD' })
      expect(resp.status).toBe(200)
      expect(resp.headers.get('Content-Type')).toContain('application/json')
      expect(await resp.text()).toBe('')
    }

    // Authenticated routes still reject unauthenticated HEAD requests.
    const authResp = await callWorker('https://sync.example.com/v1/account', { method: 'HEAD' })
    expect(authResp.status).toBe(401)
  })

  it('rejects unverified/omitted email_verified claims and ignores unsigned Apple body.email and form user.email fallbacks (#3)', async () => {
    const gatedEnv: Env = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
      ALLOWED_EMAILS: 'vip-spoof@example.com',
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
    }

    // 1. Google login with email_verified: false must NOT store email or grant allowlist.
    const unverifiedGoogle = await completeGoogleLogin({
      sub: 'google-sub-unverified-false',
      email: 'vip-spoof@example.com',
      emailVerified: false,
      env: gatedEnv,
    })
    expect(unverifiedGoogle.account.email).toBeNull()
    const googleRowFalse = await TEST_ENV.DB!.prepare(
      'SELECT email, email_verified FROM users WHERE id = ?1',
    )
      .bind(unverifiedGoogle.account.id)
      .first<{ email: string | null; email_verified: number }>()
    expect(googleRowFalse).toEqual({ email: null, email_verified: 0 })

    const syncBlockedFalse = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${unverifiedGoogle.accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ deviceId: 'dev-1', sinceSeq: 0, ops: [] }),
      },
      gatedEnv,
    )
    expect(syncBlockedFalse.status).toBe(402)

    // 2. Google login omitting email_verified must NOT store email or grant allowlist.
    const omittedGoogle = await completeGoogleLogin({
      sub: 'google-sub-unverified-omit',
      email: 'vip-spoof@example.com',
      emailVerified: 'OMIT',
      env: gatedEnv,
    })
    expect(omittedGoogle.account.email).toBeNull()
    const googleRowOmit = await TEST_ENV.DB!.prepare(
      'SELECT email, email_verified FROM users WHERE id = ?1',
    )
      .bind(omittedGoogle.account.id)
      .first<{ email: string | null; email_verified: number }>()
    expect(googleRowOmit).toEqual({ email: null, email_verified: 0 })

    // 3. Apple native auth ignores spoofed body.email when claims.email is absent/unverified.
    const rawNonce = 'spoof_apple_native_nonce_0123456789'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)
    const noEmailAppleToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-spoof-native',
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })
    const nativeSpoofResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: noEmailAppleToken,
          nonce: rawNonce,
          email: 'vip-spoof@example.com',
        }),
      },
      gatedEnv,
    )
    expect(nativeSpoofResp.status).toBe(200)
    const nativeSpoofSession = (await nativeSpoofResp.json()) as {
      accessToken: string
      account: { id: string; email: string | null }
    }
    expect(nativeSpoofSession.account.email).toBeNull()
    const nativeRow = await TEST_ENV.DB!.prepare(
      'SELECT email, email_verified FROM users WHERE id = ?1',
    )
      .bind(nativeSpoofSession.account.id)
      .first<{ email: string | null; email_verified: number }>()
    expect(nativeRow).toEqual({ email: null, email_verified: 0 })

    // 4. Apple form_post callback ignores unsigned form user.email field.
    vi.restoreAllMocks()
    resetJwksCache()
    const redirectUri = 'rem://auth/callback'
    const verifier = 'apple_spoof_verifier_0123456789abcdefghijklmnopqrstuvwxyz'
    const challenge = await pkceChallenge(verifier)
    const startResp = await callWorker(
      `https://sync.example.com/v1/auth/apple/start?redirect_uri=${encodeURIComponent(redirectUri)}&code_challenge=${challenge}&state=spoof-state-1`,
      undefined,
      gatedEnv,
    )
    const appleAuthUrl = new URL(startResp.headers.get('Location')!)
    const serverState = appleAuthUrl.searchParams.get('state')!
    const cbNonce = appleAuthUrl.searchParams.get('nonce')!
    const appleNoEmailToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem.test',
        sub: 'apple-sub-spoof-form',
        nonce: cbNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(JSON.stringify({ id_token: appleNoEmailToken }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })
    const form = new FormData()
    form.set('code', 'apple-spoof-code')
    form.set('state', serverState)
    form.set('user', JSON.stringify({ email: 'vip-spoof@example.com' }))
    const cbResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/callback',
      { method: 'POST', body: form },
      gatedEnv,
    )
    expect(cbResp.status).toBe(302)
    const oneTimeCode = new URL(cbResp.headers.get('Location')!).searchParams.get('code')!
    const exchangeResp = await callWorker(
      'https://sync.example.com/v1/auth/exchange',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ code: oneTimeCode, codeVerifier: verifier, redirectUri }),
      },
      gatedEnv,
    )
    expect(exchangeResp.status).toBe(200)
    const formSpoofSession = (await exchangeResp.json()) as {
      accessToken: string
      account: { id: string; email: string | null }
    }
    expect(formSpoofSession.account.email).toBeNull()
    const formRow = await TEST_ENV.DB!.prepare(
      'SELECT email, email_verified FROM users WHERE id = ?1',
    )
      .bind(formSpoofSession.account.id)
      .first<{ email: string | null; email_verified: number }>()
    expect(formRow).toEqual({ email: null, email_verified: 0 })
  })

  it('caches JWKS across repeated verifications and enforces unknown-kid refetch cooldown (#5)', async () => {
    resetJwksCache()
    let jwksFetchCount = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://www.googleapis.com/oauth2/v3/certs') {
        jwksFetchCount += 1
        return new Response(JSON.stringify({ keys: [googleKey.publicJwk] }), {
          status: 200,
          headers: {
            'Content-Type': 'application/json',
            'Cache-Control': 'public, max-age=300',
          },
        })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    const nowSec = Math.floor(Date.now() / 1000)
    const validToken = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'jwks-cache-user',
        nonce: 'nonce-cache-1',
        iat: nowSec,
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )

    // 3 repeated verifications hit JWKS endpoint exactly once.
    for (let i = 0; i < 3; i++) {
      const claims = await verifyOidcIdToken({
        idToken: validToken,
        jwksUrl: 'https://www.googleapis.com/oauth2/v3/certs',
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'nonce-cache-1',
      })
      expect(claims.sub).toBe('jwks-cache-user')
    }
    expect(jwksFetchCount).toBe(1)

    // Flood of 5 unknown-kid tokens triggers at most 1 refetch within the 30s cooldown.
    for (let i = 0; i < 5; i++) {
      const dummyKidToken = await signRs256Jwt(
        {
          iss: 'https://accounts.google.com',
          aud: 'google-test-client-id',
          sub: 'jwks-cache-user',
          nonce: 'nonce-cache-1',
          iat: nowSec,
          exp: nowSec + 300,
        },
        googleKey.privateKey,
        `unknown-kid-${i}`,
      )
      await expect(
        verifyOidcIdToken({
          idToken: dummyKidToken,
          jwksUrl: 'https://www.googleapis.com/oauth2/v3/certs',
          allowedIssuers: ['https://accounts.google.com'],
          expectedAudience: 'google-test-client-id',
          expectedNonce: 'nonce-cache-1',
        }),
      ).rejects.toThrow('no matching jwk')
    }
    // 1 initial fetch + at most 1 cooldown-gated unknown-kid refetch = 2 total (NOT 6).
    expect(jwksFetchCount).toBe(2)
  })

  it('enforces single-use OAuth state, state cookie binding, body caps (413), form Content-Type (400), and error sanitization (#5, #6, #18, #23, #25)', async () => {
    const redirectUri = 'http://127.0.0.1:41234/auth/callback'
    const verifier = 'state_replay_verifier_0123456789abcdefghijklmnopqrstuvwxyz'
    const challenge = await pkceChallenge(verifier)

    // Missing client state on /start is rejected with 400.
    const missingStateResp = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent(redirectUri)}&code_challenge=${challenge}`,
    )
    expect(missingStateResp.status).toBe(400)
    expect(missingStateResp.headers.get('Cache-Control')).toBe('no-store')

    // Valid /start sets HttpOnly state cookie and returns signed state JWT.
    const startResp = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent(redirectUri)}&code_challenge=${challenge}&state=client-state-abc`,
    )
    expect(startResp.status).toBe(302)
    expect(startResp.headers.get('Cache-Control')).toBe('no-store')
    const setCookie = startResp.headers.get('Set-Cookie') ?? ''
    expect(setCookie).toContain('rem_oauth_state=')
    expect(setCookie).toContain('HttpOnly')
    expect(setCookie).toContain('Path=/v1/auth/')
    const stateCookiePair = setCookie.split(';')[0]
    const idpUrl = new URL(startResp.headers.get('Location')!)
    const serverState = idpUrl.searchParams.get('state')!

    // Invalid state JWT is rejected WITHOUT clearing rem_oauth_state cookie.
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      return new Response('secret upstream internal stack trace', { status: 500 })
    })
    const invalidJwtCb = await callWorker(
      'https://sync.example.com/v1/auth/google/callback?code=code-1&state=not-a-valid-jwt',
      { headers: { Cookie: stateCookiePair } },
    )
    expect(invalidJwtCb.status).toBe(400)
    expect(invalidJwtCb.headers.get('Set-Cookie')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()

    // Missing rem_oauth_state cookie on Google callback is rejected without consuming state or clearing cookie.
    const missingCookieCb = await callWorker(
      `https://sync.example.com/v1/auth/google/callback?code=code-1&state=${encodeURIComponent(serverState)}`,
    )
    expect(missingCookieCb.status).toBe(400)
    expect(missingCookieCb.headers.get('Set-Cookie')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()

    // Mismatched rem_oauth_state cookie is rejected without consuming state, clearing cookie, or calling IdP.
    const badCookieCb = await callWorker(
      `https://sync.example.com/v1/auth/google/callback?code=code-1&state=${encodeURIComponent(serverState)}`,
      { headers: { Cookie: 'rem_oauth_state=wrong-cookie-id' } },
    )
    expect(badCookieCb.status).toBe(400)
    expect(badCookieCb.headers.get('Set-Cookie')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()

    // First valid callback WITH matching cookie consumes state, clears cookie, and sanitizes upstream IdP failure.
    const firstCb = await callWorker(
      `https://sync.example.com/v1/auth/google/callback?code=code-1&state=${encodeURIComponent(serverState)}`,
      { headers: { Cookie: stateCookiePair } },
    )
    expect(firstCb.status).toBe(302)
    expect(firstCb.headers.get('Set-Cookie')).toContain('Max-Age=0')
    const errRedirect = new URL(firstCb.headers.get('Location')!)
    expect(errRedirect.searchParams.get('error')).toBe('oauth_failed')
    expect(errRedirect.searchParams.get('error_description')).toBeNull()
    expect(fetchSpy).toHaveBeenCalledTimes(1)

    // Replaying the exact same state token fails immediately with 400 (no Set-Cookie) and makes ZERO outbound fetches.
    const replayCb = await callWorker(
      `https://sync.example.com/v1/auth/google/callback?code=code-1&state=${encodeURIComponent(serverState)}`,
      { headers: { Cookie: stateCookiePair } },
    )
    expect(replayCb.status).toBe(400)
    expect(replayCb.headers.get('Set-Cookie')).toBeNull()
    expect(await replayCb.json()).toEqual({ error: 'invalid_oauth_state' })
    expect(fetchSpy).toHaveBeenCalledTimes(1)

    // Malformed Content-Type on POST /v1/auth/apple/callback returns 400 (not 500 crash).
    const malformedAppleCb = await callWorker('https://sync.example.com/v1/auth/apple/callback', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ code: 'abc', state: 'xyz' }),
    })
    expect(malformedAppleCb.status).toBe(400)
    expect(malformedAppleCb.headers.get('Cache-Control')).toBe('no-store')

    // Oversized (> 64 KB) JSON bodies return 413 payload_too_large across auth POST endpoints.
    const oversizedBody = JSON.stringify({ padding: 'x'.repeat(70 * 1024) })
    for (const path of ['/v1/auth/exchange', '/v1/auth/refresh', '/v1/auth/logout', '/v1/auth/apple/native']) {
      const resp = await callWorker(`https://sync.example.com${path}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: oversizedBody,
      })
      expect(resp.status).toBe(413)
      expect(resp.headers.get('Cache-Control')).toBe('no-store')
      expect(await resp.json()).toEqual({ error: 'payload_too_large' })
    }
  })

  it('immediately invalidates access JWTs via fam claim and closes scoped DO WebSockets on logout and refresh-token reuse (#13)', async () => {
    const closeCalls: Array<{ reason?: string; familyId?: string }> = []
    const envWithWsSpy: Env = {
      ...TEST_ENV,
      USER_SYNC: {
        idFromName: (name: string) => TEST_ENV.USER_SYNC.idFromName(name),
        get: (id: DurableObjectId) => {
          const realStub = TEST_ENV.USER_SYNC.get(id)
          return new Proxy(realStub, {
            get(target, prop, receiver) {
              if (prop === 'closeWebSockets') {
                return async (reason?: string, familyId?: string) => {
                  closeCalls.push({ reason, familyId })
                  return 1
                }
              }
              const val = Reflect.get(target, prop, receiver)
              return typeof val === 'function' ? val.bind(target) : val
            },
          })
        },
      } as unknown as Env['USER_SYNC'],
    }

    // 1. Logout invalidates access JWT immediately via `fam` claim and closes WebSockets.
    const session1 = await completeGoogleLogin({
      sub: 'google-sub-fam-logout',
      email: 'fam-logout@example.com',
      env: envWithWsSpy,
    })
    const authCtx1 = await authenticateRequest(
      new Request('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${session1.accessToken}` },
      }),
      envWithWsSpy,
    )
    expect(authCtx1?.familyId).toMatch(/^fam_/)
    expect(await verifyJwtAccountExists(envWithWsSpy, authCtx1!.userId, authCtx1!.familyId)).toBe(true)

    const logoutResp = await callWorker(
      'https://sync.example.com/v1/auth/logout',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: session1.refreshToken }),
      },
      envWithWsSpy,
    )
    expect(logoutResp.status).toBe(200)
    expect(logoutResp.headers.get('Cache-Control')).toBe('no-store')
    expect(await verifyJwtAccountExists(envWithWsSpy, authCtx1!.userId, authCtx1!.familyId)).toBe(false)
    expect(closeCalls).toEqual([{ reason: 'session_revoked', familyId: authCtx1!.familyId }])

    // 2. Refresh-token reuse revokes family, immediately invalidates access JWT, and closes only that family's WebSockets.
    closeCalls.length = 0
    const session2 = await completeGoogleLogin({
      sub: 'google-sub-fam-reuse',
      email: 'fam-reuse@example.com',
      env: envWithWsSpy,
    })
    const rotatedResp = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: session2.refreshToken, deviceId: 'dev-mac-1' }),
      },
      envWithWsSpy,
    )
    expect(rotatedResp.status).toBe(200)
    const rotated = (await rotatedResp.json()) as typeof session2
    const authCtx2 = await authenticateRequest(
      new Request('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${rotated.accessToken}` },
      }),
      envWithWsSpy,
    )
    expect(authCtx2?.familyId).toMatch(/^fam_/)
    expect(await verifyJwtAccountExists(envWithWsSpy, authCtx2!.userId, authCtx2!.familyId)).toBe(true)

    // Replay old token without deviceId -> triggers reuse revocation.
    const reuseResp = await callWorker(
      'https://sync.example.com/v1/auth/refresh',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken: session2.refreshToken }),
      },
      envWithWsSpy,
    )
    expect(reuseResp.status).toBe(401)
    expect(await verifyJwtAccountExists(envWithWsSpy, authCtx2!.userId, authCtx2!.familyId)).toBe(false)
    expect(closeCalls).toEqual([{ reason: 'session_revoked', familyId: authCtx2!.familyId }])
  })

  it('prevents /v1/auth/apple/native identityToken replay and rejects mismatched authorizationCode id_token.sub (#24)', async () => {
    const envWithApple: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
    }
    const rawNonce = 'native_replay_nonce_0123456789abcdef'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)

    const userIdToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-native-replay',
        email: 'replay@privaterelay.appleid.com',
        email_verified: true,
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    // Token endpoint returns an id_token belonging to a DIFFERENT Apple subject!
    const otherSubIdToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-victim-other',
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(
          JSON.stringify({
            id_token: otherSubIdToken,
            refresh_token: 'apple_rt_wrong_subject_should_not_store',
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    // First call succeeds for user, but MUST NOT store the mismatched subject's refresh_token.
    const first = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: userIdToken,
          authorizationCode: 'mismatched-auth-code',
          nonce: rawNonce,
        }),
      },
      envWithApple,
    )
    expect(first.status).toBe(200)
    expect(first.headers.get('Cache-Control')).toBe('no-store')
    const session = (await first.json()) as { account: { id: string } }

    const stored = await TEST_ENV.DB!.prepare(
      `SELECT provider_refresh_token FROM auth_identities WHERE user_id = ?1 AND provider = 'apple'`,
    )
      .bind(session.account.id)
      .first<{ provider_refresh_token: string | null }>()
    expect(stored?.provider_refresh_token).toBeNull()

    // Replaying the exact same identityToken is rejected with 401 token_replayed.
    const replay = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: userIdToken,
          nonce: rawNonce,
        }),
      },
      envWithApple,
    )
    expect(replay.status).toBe(401)
    expect(await replay.json()).toEqual({ error: 'token_replayed' })

    // Replaying with mutated sigB64 (padding `=`, `+`/`/` substitution, or whitespace) is rejected with 401.
    const [hdr, pay, sig] = userIdToken.split('.')
    const mutatedTokens = [
      `${hdr}.${pay}.${sig}=`,
      `${hdr}.${pay}.${sig.replace(/-/g, '+').replace(/_/g, '/')}`,
      `${hdr}.${pay}.${sig.slice(0, 4)} ${sig.slice(4)}`,
    ]
    for (const mutated of mutatedTokens) {
      const resp = await callWorker(
        'https://sync.example.com/v1/auth/apple/native',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ identityToken: mutated, nonce: rawNonce }),
        },
        envWithApple,
      )
      expect(resp.status).toBe(401)
    }

    // Replaying a freshly re-signed ES256 token with the same (sub, nonce) is still rejected as token_replayed.
    const resignedSameSubNonce = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-native-replay',
        email: 'replay@privaterelay.appleid.com',
        email_verified: true,
        nonce: hashedNonce,
        iat: nowSec + 1,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )
    expect(resignedSameSubNonce).not.toBe(userIdToken)
    const resignedReplay = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ identityToken: resignedSameSubNonce, nonce: rawNonce }),
      },
      envWithApple,
    )
    expect(resignedReplay.status).toBe(401)
    expect(await resignedReplay.json()).toEqual({ error: 'token_replayed' })

    // Strict base64url decoder rejects padding, standard base64 chars, and whitespace.
    expect(() => decodeBase64Url('abc=')).toThrow()
    expect(() => decodeBase64Url('ab+c')).toThrow()
    expect(() => decodeBase64Url('ab/c')).toThrow()
    expect(() => decodeBase64Url('ab c')).toThrow()
  })

  it('encrypts Apple provider_refresh_token with APPLE_TOKEN_ENCRYPTION_KEY and deletes D1 before DO/R2 while keeping trial_claims & revoked_apple_transactions (#8, #27)', async () => {
    const envWithEncKey: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
      APPLE_TOKEN_ENCRYPTION_KEY: 'dedicated-apple-token-enc-secret-2026',
    }
    const rawNonce = 'enc_key_apple_nonce_0123456789abcdef'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)

    const idToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-enc-toctou',
        email: 'enc@privaterelay.appleid.com',
        email_verified: true,
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    const order: string[] = []
    const revokedTokens: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(
          JSON.stringify({ id_token: idToken, refresh_token: 'apple_rt_dedicated_enc_777' }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (target === 'https://appleid.apple.com/auth/revoke') {
        order.push('apple_revoke')
        const params = new URLSearchParams(typeof init?.body === 'string' ? init.body : '')
        revokedTokens.push(params.get('token') ?? '')
        return new Response(null, { status: 200 })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    const loginResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: idToken,
          authorizationCode: 'enc-auth-code-1',
          nonce: rawNonce,
        }),
      },
      envWithEncKey,
    )
    expect(loginResp.status).toBe(200)
    const session = (await loginResp.json()) as { account: { id: string } }

    const stored = await TEST_ENV.DB!.prepare(
      `SELECT provider_refresh_token FROM auth_identities WHERE user_id = ?1 AND provider = 'apple'`,
    )
      .bind(session.account.id)
      .first<{ provider_refresh_token: string | null }>()
    expect(stored?.provider_refresh_token).toMatch(/^enc:v2:/)
    expect(stored?.provider_refresh_token).not.toContain('apple_rt_dedicated_enc_777')

    // Seed persistent anti-abuse tables that MUST survive account deletion.
    await TEST_ENV.DB!.prepare(
      'INSERT OR REPLACE INTO trial_claims(identity_hmac, claimed_at) VALUES (?1, ?2)',
    )
      .bind('hmac_keep_me', Date.now())
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO revoked_apple_transactions(original_transaction_id, revoked_at, reason)
       VALUES (?1, ?2, 'refund')`,
    )
      .bind('orig_tx_keep_me', Date.now())
      .run()

    let userExistsDuringDoDelete: boolean | null = null
    const envWithOrderSpy: Env = {
      ...envWithEncKey,
      USER_SYNC: {
        idFromName: (name: string) => TEST_ENV.USER_SYNC.idFromName(name),
        get: (id: DurableObjectId) => {
          const realStub = TEST_ENV.USER_SYNC.get(id)
          return new Proxy(realStub, {
            get(target, prop, receiver) {
              if (prop === 'deleteAllData') {
                return async () => {
                  order.push('do_delete')
                  userExistsDuringDoDelete = await verifyJwtAccountExists(
                    envWithEncKey,
                    session.account.id,
                  )
                  return realStub.deleteAllData()
                }
              }
              if (prop === 'closeWebSockets') {
                return async () => {
                  order.push('ws_close')
                  return 0
                }
              }
              const val = Reflect.get(target, prop, receiver)
              return typeof val === 'function' ? val.bind(target) : val
            },
          })
        },
      } as unknown as Env['USER_SYNC'],
    }

    await deleteAccountData(envWithOrderSpy, session.account.id)

    // D1 user row was ALREADY deleted before DO deletion & Apple revocation ran!
    // Per RFC 7009 §2.2, Apple revocation hits ALL configured client_ids (web + native).
    expect(userExistsDuringDoDelete).toBe(false)
    expect(order).toEqual(['ws_close', 'do_delete', 'apple_revoke', 'apple_revoke'])
    expect(revokedTokens).toEqual(['apple_rt_dedicated_enc_777', 'apple_rt_dedicated_enc_777'])

    // Persistent anti-abuse tables remain intact after deletion.
    const trialClaim = await TEST_ENV.DB!.prepare(
      'SELECT identity_hmac FROM trial_claims WHERE identity_hmac = ?1',
    )
      .bind('hmac_keep_me')
      .first<{ identity_hmac: string }>()
    expect(trialClaim?.identity_hmac).toBe('hmac_keep_me')
    const revokedTx = await TEST_ENV.DB!.prepare(
      'SELECT original_transaction_id FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
    )
      .bind('orig_tx_keep_me')
      .first<{ original_transaction_id: string }>()
    expect(revokedTx?.original_transaction_id).toBe('orig_tx_keep_me')
  })

  it('guards DEV_AUTH_TOKEN when REQUIRE_SUBSCRIPTION is true, blocks usr_* impersonation, and hides devToken in /v1/auth/providers (#14)', async () => {
    const prodEnv: Env = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
    }
    expect(isDevAuthEnabled(TEST_ENV)).toBe(true)
    expect(isDevAuthEnabled(prodEnv)).toBe(false)
    expect(isDevAuthEnabled({ ...prodEnv, ALLOW_DEV_AUTH_IN_PROD: 'true' })).toBe(true)

    const providersResp = await callWorker('https://sync.example.com/v1/auth/providers', undefined, prodEnv)
    expect((await providersResp.json()) as { devToken: boolean }).toMatchObject({ devToken: false })

    // Dev token fails auth in REQUIRE_SUBSCRIPTION='true' mode.
    const prodDevAttempt = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${TEST_ENV.DEV_AUTH_TOKEN}:dev-test-1` } },
      prodEnv,
    )
    expect(prodDevAttempt.status).toBe(401)

    // Even when enabled in dev/self-hosted mode, dev_token cannot target usr_* OAuth account IDs.
    const usrAttempt = await callWorker('https://sync.example.com/v1/account', {
      headers: { Authorization: `Bearer ${TEST_ENV.DEV_AUTH_TOKEN}:usr_victim123` },
    })
    expect(usrAttempt.status).toBe(401)

    // Explicitly opting in with ALLOW_DEV_AUTH_IN_PROD='true' re-enables non-usr_ dev_token.
    const optInEnv: Env = { ...prodEnv, ALLOW_DEV_AUTH_IN_PROD: 'true' }
    const optInOk = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${TEST_ENV.DEV_AUTH_TOKEN}:selfhost-ok` } },
      optInEnv,
    )
    expect(optInOk.status).toBe(200)
  })

  it('tightens verifyOidcIdToken, drops payload.typ === undefined fallback on access JWTs, and guards non-HTTPS URL overrides (#27)', async () => {
    const enc = new TextEncoder()
    const nowSec = Math.floor(Date.now() / 1000)
    const jwksUrl = 'https://www.googleapis.com/oauth2/v3/certs'

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === jwksUrl) {
        return new Response(
          JSON.stringify({
            keys: [
              googleKey.publicJwk,
              { ...googleKey.publicJwk, kid: 'enc-key-1', use: 'enc' },
            ],
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    // 1. alg: none rejected
    const algNoneToken = `${toBase64Url(enc.encode(JSON.stringify({ alg: 'none', kid: 'test-rsa-1' })))}.${toBase64Url(enc.encode(JSON.stringify({ iss: 'https://accounts.google.com', aud: 'google-test-client-id', sub: 'u1', nonce: 'n1', exp: nowSec + 300 })))}.`
    await expect(
      verifyOidcIdToken({
        idToken: algNoneToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('unsupported id_token alg')

    // 2. Missing kid rejected
    const noKidHeader = toBase64Url(enc.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })))
    const validPayloadB64 = toBase64Url(
      enc.encode(
        JSON.stringify({
          iss: 'https://accounts.google.com',
          aud: 'google-test-client-id',
          sub: 'u1',
          nonce: 'n1',
          exp: nowSec + 300,
        }),
      ),
    )
    const noKidSig = new Uint8Array(
      await crypto.subtle.sign(
        'RSASSA-PKCS1-v1_5',
        googleKey.privateKey,
        enc.encode(`${noKidHeader}.${validPayloadB64}`),
      ),
    )
    await expect(
      verifyOidcIdToken({
        idToken: `${noKidHeader}.${validPayloadB64}.${toBase64Url(noKidSig)}`,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('missing kid')

    // 3. JWK with use: 'enc' rejected
    const encUseToken = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
      'enc-key-1',
    )
    await expect(
      verifyOidcIdToken({
        idToken: encUseToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('no matching jwk')

    // 4. Wrong iss rejected
    const wrongIss = await signRs256Jwt(
      {
        iss: 'https://evil.example.com',
        aud: 'google-test-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: wrongIss,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('invalid id_token issuer')

    // 5. Wrong aud & multi-aud without matching azp rejected
    const wrongAud = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'other-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: wrongAud,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('invalid id_token audience')

    const multiAudBadAzp = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: ['google-test-client-id', 'other-client-id'],
        azp: 'other-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: multiAudBadAzp,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('invalid id_token azp')

    // 6. Expired exp rejected
    const expiredToken = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec - 10,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: expiredToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('expired id_token')

    // 7. Access JWT missing `typ: 'access'` is rejected by authenticateRequest.
    const noTypJwt = await signHs256Jwt(
      { sub: 'usr_notyp_123', iat: nowSec, exp: nowSec + 300 },
      TEST_ENV.JWT_SECRET!,
    )
    const noTypAuth = await authenticateRequest(
      new Request('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${noTypJwt}` },
      }),
      TEST_ENV,
    )
    expect(noTypAuth).toBeNull()

    const wrongTypJwt = await signHs256Jwt(
      { sub: 'usr_wrongtyp_123', typ: 'oauth_state', iat: nowSec, exp: nowSec + 300 },
      TEST_ENV.JWT_SECRET!,
    )
    const wrongTypAuth = await authenticateRequest(
      new Request('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${wrongTypJwt}` },
      }),
      TEST_ENV,
    )
    expect(wrongTypAuth).toBeNull()

    // 8. Non-HTTPS OAuth URL override is rejected unless ALLOW_UNSAFE_TEST_OVERRIDES='true'.
    const challenge = await pkceChallenge('unsafe_url_verifier_0123456789abcdefghijklmnopqrstuvwxyz')
    const unsafeStart = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent('http://127.0.0.1:41234/auth/callback')}&code_challenge=${challenge}&state=st-1`,
      undefined,
      { ...TEST_ENV, GOOGLE_AUTH_URL: 'http://127.0.0.1:9999/auth' },
    )
    expect(unsafeStart.status).toBe(503)

    const allowedOverrideStart = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent('http://127.0.0.1:41234/auth/callback')}&code_challenge=${challenge}&state=st-2`,
      undefined,
      {
        ...TEST_ENV,
        GOOGLE_AUTH_URL: 'http://127.0.0.1:9999/auth',
        ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
      },
    )
    expect(allowedOverrideStart.status).toBe(302)
  })

  it('maintenance cleanup prunes expired consumed_apple_tokens, oauth_states, and rate_limits while preserving active rows (#27)', async () => {
    const now = Date.now()
    const nowSec = Math.floor(now / 1000)

    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO consumed_apple_tokens(token_hash, expires_at)
       VALUES ('apple_tok_expired', ?1), ('apple_tok_live', ?2)`,
    )
      .bind(now - 5_000, now + 60_000)
      .run()

    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO oauth_states(state_id, created_at, expires_at)
       VALUES ('state_expired', ?1, ?2), ('state_live', ?1, ?3)`,
    )
      .bind(now - 60_000, now - 1_000, now + 60_000)
      .run()

    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO rate_limits(bucket_key, window_start, count, expires_at)
       VALUES ('rl_expired', ?1, 5, ?2), ('rl_live', ?3, 2, ?4)`,
    )
      .bind(nowSec - 120, nowSec - 60, nowSec, nowSec + 60)
      .run()

    const report = await cleanupExpiredRecords(TEST_ENV, now)
    expect(report.consumedAppleTokens).toBeGreaterThanOrEqual(1)
    expect(report.oauthStates).toBeGreaterThanOrEqual(1)
    expect(report.rateLimits).toBeGreaterThanOrEqual(1)

    const liveAppleTokens = (
      await TEST_ENV.DB!.prepare(
        `SELECT token_hash FROM consumed_apple_tokens WHERE token_hash IN ('apple_tok_expired', 'apple_tok_live')`,
      ).all<{ token_hash: string }>()
    ).results.map((r) => r.token_hash)
    expect(liveAppleTokens).toEqual(['apple_tok_live'])

    const liveStates = (
      await TEST_ENV.DB!.prepare(
        `SELECT state_id FROM oauth_states WHERE state_id IN ('state_expired', 'state_live')`,
      ).all<{ state_id: string }>()
    ).results.map((r) => r.state_id)
    expect(liveStates).toEqual(['state_live'])

    const liveRateLimits = (
      await TEST_ENV.DB!.prepare(
        `SELECT bucket_key FROM rate_limits WHERE bucket_key IN ('rl_expired', 'rl_live')`,
      ).all<{ bucket_key: string }>()
    ).results.map((r) => r.bucket_key)
    expect(liveRateLimits).toEqual(['rl_live'])
  })

  it('always executes Apple and Polar revocations in deleteAccountData even when DO deletion throws (#29.5)', async () => {
    const envWithBoth: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
      POLAR_ACCESS_TOKEN: 'polar_test_secret_token',
      POLAR_API_BASE: 'https://api.polar.sh',
    }
    const rawNonce = 'do_fail_revoke_nonce_0123456789abcdef'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)

    const idToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem',
        sub: 'apple-sub-do-fail-revoke',
        email: 'dofail@privaterelay.appleid.com',
        email_verified: true,
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300,
      },
      appleIdpKey.privateKey,
    )

    const revokedAppleTokens: string[] = []
    const cancelledPolarSubs: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(
          JSON.stringify({ id_token: idToken, refresh_token: 'apple_rt_survives_do_throw' }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (target === 'https://appleid.apple.com/auth/revoke') {
        const params = new URLSearchParams(typeof init?.body === 'string' ? init.body : '')
        revokedAppleTokens.push(params.get('token') ?? '')
        return new Response(null, { status: 200 })
      }
      if (target.startsWith('https://api.polar.sh/v1/subscriptions/') && init?.method === 'DELETE') {
        cancelledPolarSubs.push(target)
        return new Response(null, { status: 204 })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    const loginResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: idToken,
          authorizationCode: 'do-fail-auth-code',
          nonce: rawNonce,
        }),
      },
      envWithBoth,
    )
    expect(loginResp.status).toBe(200)
    const session = (await loginResp.json()) as { account: { id: string } }

    // Seed an active Polar subscription for the same user.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'polar', 'cust_do_fail', 'sub_polar_do_fail_1', ?2, 0, NULL, NULL, ?3)`,
    )
      .bind(session.account.id, Date.now() + 86_400_000, Date.now())
      .run()

    // Simulate a transient Durable Object failure during deleteAllData().
    const envWithFailingDo: Env = {
      ...envWithBoth,
      USER_SYNC: {
        idFromName: (name: string) => TEST_ENV.USER_SYNC.idFromName(name),
        get: () => ({
          closeWebSockets: async () => 0,
          deleteAllData: async () => {
            throw new Error('transient DO outage')
          },
        }),
      } as unknown as Env['USER_SYNC'],
    }

    await expect(deleteAccountData(envWithFailingDo, session.account.id)).rejects.toThrow(
      'transient DO outage',
    )

    // D1 user row was deleted AND both external revocations (across all Apple clientIds) still ran!
    expect(await verifyJwtAccountExists(envWithBoth, session.account.id)).toBe(false)
    expect(revokedAppleTokens).toEqual([
      'apple_rt_survives_do_throw',
      'apple_rt_survives_do_throw',
    ])
    expect(cancelledPolarSubs).toEqual(['https://api.polar.sh/v1/subscriptions/sub_polar_do_fail_1'])
    // Pending account deletion row tracks failed DO deletion for retry, with encrypted tokens only.
    const pendingRow = await TEST_ENV.DB!.prepare(
      `SELECT do_deleted, r2_deleted, apple_revoked, polar_revoked, apple_refresh_tokens_json, attempts
       FROM pending_account_deletions WHERE user_id = ?1`,
    )
      .bind(session.account.id)
      .first<{
        do_deleted: number
        r2_deleted: number
        apple_revoked: number
        polar_revoked: number
        apple_refresh_tokens_json: string | null
        attempts: number
      }>()
    expect(pendingRow).toMatchObject({
      do_deleted: 0,
      r2_deleted: 1,
      apple_revoked: 1,
      polar_revoked: 1,
      attempts: 1,
    })
    expect(pendingRow?.apple_refresh_tokens_json).not.toContain('apple_rt_survives_do_throw')
    await TEST_ENV.DB!.prepare('DELETE FROM pending_account_deletions WHERE user_id = ?1')
      .bind(session.account.id)
      .run()
  })

  it('validates cheap OIDC claims before fetching JWKS so garbage/expired/wrong-issuer tokens trigger zero outbound fetches (#29)', async () => {
    resetJwksCache()
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      throw new Error('JWKS should not be fetched for invalid claims')
    })

    const nowSec = Math.floor(Date.now() / 1000)
    const badTokens = [
      await signRs256Jwt(
        {
          iss: 'https://evil.example.com',
          aud: 'google-test-client-id',
          sub: 'u1',
          nonce: 'n1',
          exp: nowSec + 300,
        },
        googleKey.privateKey,
      ),
      await signRs256Jwt(
        {
          iss: 'https://accounts.google.com',
          aud: 'wrong-aud',
          sub: 'u1',
          nonce: 'n1',
          exp: nowSec + 300,
        },
        googleKey.privateKey,
      ),
      await signRs256Jwt(
        {
          iss: 'https://accounts.google.com',
          aud: 'google-test-client-id',
          sub: 'u1',
          nonce: 'n1',
          exp: nowSec - 60,
        },
        googleKey.privateKey,
      ),
      await signRs256Jwt(
        {
          iss: 'https://accounts.google.com',
          aud: 'google-test-client-id',
          sub: 'u1',
          nonce: 'wrong-nonce',
          exp: nowSec + 300,
        },
        googleKey.privateKey,
      ),
    ]

    for (const token of badTokens) {
      await expect(
        verifyOidcIdToken({
          idToken: token,
          jwksUrl: 'https://www.googleapis.com/oauth2/v3/certs',
          allowedIssuers: ['https://accounts.google.com'],
          expectedAudience: 'google-test-client-id',
          expectedNonce: 'n1',
        }),
      ).rejects.toThrow()
    }
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('rejects non-canonical base64url trailing pad bits, invalid UTF-8, future nbf, single-aud azp mismatch, HTTPS URL overrides, and localhost redirects', async () => {
    // Non-zero trailing pad bits: 0xff encodes to '_w'; '_x' alters unused low 4 bits.
    expect(decodeBase64Url('_w')).toEqual(new Uint8Array([0xff]))
    expect(() => decodeBase64Url('_x')).toThrow('non-canonical base64url')
    // [0xff, 0xff] encodes to '__8'; '__9' alters unused low 2 bits.
    expect(decodeBase64Url('__8')).toEqual(new Uint8Array([0xff, 0xff]))
    expect(() => decodeBase64Url('__9')).toThrow('non-canonical base64url')
    // Invalid UTF-8 bytes throw under fatal decoder.
    expect(() => decodeBase64UrlToString('_w')).toThrow()

    // Trimmed JWT_SECRET & future nbf rejection.
    const nowSec = Math.floor(Date.now() / 1000)
    const paddedSecretEnv: Env = {
      ...TEST_ENV,
      JWT_SECRET: `  ${TEST_ENV.JWT_SECRET}  `,
      DEV_AUTH_TOKEN: '  part1:part2  ',
    }
    const validJwt = await signHs256Jwt(
      { sub: 'usr_trim_1', typ: 'access', iat: nowSec, nbf: nowSec - 5, exp: nowSec + 300 },
      TEST_ENV.JWT_SECRET!,
    )
    expect(await verifyHs256Jwt(validJwt, `  ${TEST_ENV.JWT_SECRET}  `)).not.toBeNull()
    expect(
      await authenticateRequest(
        new Request('https://sync.example.com/v1/account', {
          headers: { Authorization: `Bearer ${validJwt}` },
        }),
        paddedSecretEnv,
      ),
    ).toEqual({ userId: 'usr_trim_1', authMethod: 'jwt' })

    const futureNbfJwt = await signHs256Jwt(
      { sub: 'usr_nbf_1', typ: 'access', iat: nowSec, nbf: nowSec + 60, exp: nowSec + 300 },
      TEST_ENV.JWT_SECRET!,
    )
    expect(await verifyHs256Jwt(futureNbfJwt, TEST_ENV.JWT_SECRET!)).toBeNull()

    // DEV_AUTH_TOKEN supports colons inside secret, trims whitespace, and blocks case-insensitive USR_*.
    expect(
      await authenticateRequest(
        new Request('https://sync.example.com/v1/account', {
          headers: { Authorization: 'Bearer part1:part2' },
        }),
        paddedSecretEnv,
      ),
    ).toEqual({ userId: 'dev-user', authMethod: 'dev_token' })
    expect(
      await authenticateRequest(
        new Request('https://sync.example.com/v1/account', {
          headers: { Authorization: 'Bearer part1:part2:alice-dev' },
        }),
        paddedSecretEnv,
      ),
    ).toEqual({ userId: 'alice-dev', authMethod: 'dev_token' })
    expect(
      await authenticateRequest(
        new Request('https://sync.example.com/v1/account', {
          headers: { Authorization: 'Bearer part1:part2:USR_upper_victim' },
        }),
        paddedSecretEnv,
      ),
    ).toBeNull()

    // verifyOidcIdToken rejects future nbf and mismatched azp even on single-audience tokens.
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      throw new Error('should reject before JWKS fetch')
    })
    const futureOidc = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'u1',
        nonce: 'n1',
        nbf: nowSec + 30,
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: futureOidc,
        jwksUrl: 'https://www.googleapis.com/oauth2/v3/certs',
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('not yet valid')

    const singleAudBadAzp = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        azp: 'other-client-id',
        sub: 'u1',
        nonce: 'n1',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )
    await expect(
      verifyOidcIdToken({
        idToken: singleAudBadAzp,
        jwksUrl: 'https://www.googleapis.com/oauth2/v3/certs',
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n1',
      }),
    ).rejects.toThrow('invalid id_token azp')
    expect(fetchSpy).not.toHaveBeenCalled()

    // Any non-default HTTPS OAuth URL override is rejected unless ALLOW_UNSAFE_TEST_OVERRIDES='true'.
    const challenge = await pkceChallenge('https_override_verifier_0123456789abcdefghijklmnop')
    const blockedHttpsOverride = await callWorker(
      `https://sync.example.com/v1/auth/google/start?redirect_uri=${encodeURIComponent('http://127.0.0.1:41234/auth/callback')}&code_challenge=${challenge}&state=st-https`,
      undefined,
      { ...TEST_ENV, GOOGLE_AUTH_URL: 'https://evil.example.com/oauth/authorize' },
    )
    expect(blockedHttpsOverride.status).toBe(503)

    // localhost loopback redirect URI is rejected; 127.0.0.1 loopback remains allowed.
    expect(isAllowedClientRedirectUri('http://localhost:41234/auth/callback')).toBe(false)
    expect(isAllowedClientRedirectUri('http://127.0.0.1:41234/auth/callback')).toBe(true)
  })

  it('deduplicates concurrent JWKS fetches, keeps cached keys on empty upstream payloads, bypasses cooldown when requested, and honors no-store/Age', async () => {
    resetJwksCache()
    const jwksUrl = 'https://www.googleapis.com/oauth2/v3/certs'
    const nowSec = Math.floor(Date.now() / 1000)
    const token = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'u-jwks',
        nonce: 'n-jwks',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
    )

    let releaseFetch!: () => void
    const gate = new Promise<void>((resolve) => {
      releaseFetch = resolve
    })
    let fetchCount = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      fetchCount += 1
      if (fetchCount === 1) {
        await gate
        return new Response(JSON.stringify({ keys: [googleKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=300' },
        })
      }
      // Return empty keys array on unknown-kid refresh -> must throw and NOT wipe cached key.
      return new Response(JSON.stringify({ keys: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=300' },
      })
    })

    // 3 concurrent cold verifications collapse into 1 outbound fetch.
    const p1 = verifyOidcIdToken({
      idToken: token,
      jwksUrl,
      allowedIssuers: ['https://accounts.google.com'],
      expectedAudience: 'google-test-client-id',
      expectedNonce: 'n-jwks',
    })
    const p2 = verifyOidcIdToken({
      idToken: token,
      jwksUrl,
      allowedIssuers: ['https://accounts.google.com'],
      expectedAudience: 'google-test-client-id',
      expectedNonce: 'n-jwks',
    })
    const p3 = verifyOidcIdToken({
      idToken: token,
      jwksUrl,
      allowedIssuers: ['https://accounts.google.com'],
      expectedAudience: 'google-test-client-id',
      expectedNonce: 'n-jwks',
    })
    releaseFetch()
    await Promise.all([p1, p2, p3])
    expect(fetchCount).toBe(1)

    // Unknown kid fetches empty `{ keys: [] }` -> rejects with empty jwks payload without overwriting cache.
    const unknownToken = await signRs256Jwt(
      {
        iss: 'https://accounts.google.com',
        aud: 'google-test-client-id',
        sub: 'u-jwks',
        nonce: 'n-jwks',
        exp: nowSec + 300,
      },
      googleKey.privateKey,
      'missing-kid-1',
    )
    await expect(
      verifyOidcIdToken({
        idToken: unknownToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n-jwks',
      }),
    ).rejects.toThrow('empty jwks payload')
    expect(fetchCount).toBe(2)

    // Original cached key still validates with ZERO extra fetch!
    await verifyOidcIdToken({
      idToken: token,
      jwksUrl,
      allowedIssuers: ['https://accounts.google.com'],
      expectedAudience: 'google-test-client-id',
      expectedNonce: 'n-jwks',
    })
    expect(fetchCount).toBe(2)

    // Now return valid keyset with cooldown triggered, then verify bypassUnknownKidCooldown triggers a refetch.
    resetJwksCache()
    fetchCount = 0
    vi.restoreAllMocks()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      fetchCount += 1
      return new Response(JSON.stringify({ keys: [googleKey.publicJwk] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=300' },
      })
    })
    await expect(
      verifyOidcIdToken({
        idToken: unknownToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n-jwks',
      }),
    ).rejects.toThrow('no matching jwk')
    expect(fetchCount).toBe(1)
    // Unauthenticated call stays on cooldown.
    await expect(
      verifyOidcIdToken({
        idToken: unknownToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n-jwks',
      }),
    ).rejects.toThrow('no matching jwk')
    expect(fetchCount).toBe(1)
    // Server-authenticated call with bypassUnknownKidCooldown: true refetches immediately.
    await expect(
      verifyOidcIdToken({
        idToken: unknownToken,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n-jwks',
        bypassUnknownKidCooldown: true,
      }),
    ).rejects.toThrow('no matching jwk')
    expect(fetchCount).toBe(2)

    // Cache-Control: no-store and Age >= max-age prevent stale caching.
    resetJwksCache()
    fetchCount = 0
    vi.restoreAllMocks()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      fetchCount += 1
      const headers: Record<string, string> =
        fetchCount === 1
          ? { 'Content-Type': 'application/json', 'Cache-Control': 'no-store, max-age=600' }
          : { 'Content-Type': 'application/json', 'Cache-Control': 'max-age=300', Age: '300' }
      return new Response(JSON.stringify({ keys: [googleKey.publicJwk] }), { status: 200, headers })
    })
    for (let i = 0; i < 3; i++) {
      await verifyOidcIdToken({
        idToken: token,
        jwksUrl,
        allowedIssuers: ['https://accounts.google.com'],
        expectedAudience: 'google-test-client-id',
        expectedNonce: 'n-jwks',
      })
    }
    expect(fetchCount).toBe(3)
  })

  it('handles tri-state email_verified (clears on explicit false, preserves verified on omit, clears unverified auth_identities.email)', async () => {
    const initial = await completeGoogleLogin({
      sub: 'google-sub-tristate',
      email: 'verified-tri@example.com',
      emailVerified: true,
    })
    const userId = initial.account.id

    // Omitting email_verified preserves existing verified email.
    await completeGoogleLogin({
      sub: 'google-sub-tristate',
      email: 'verified-tri@example.com',
      emailVerified: 'OMIT',
    })
    expect(
      await TEST_ENV.DB!.prepare('SELECT email, email_verified FROM users WHERE id = ?1')
        .bind(userId)
        .first(),
    ).toEqual({ email: 'verified-tri@example.com', email_verified: 1 })

    // Explicit email_verified: false clears users.email, users.email_verified, AND auth_identities.email.
    await completeGoogleLogin({
      sub: 'google-sub-tristate',
      email: 'verified-tri@example.com',
      emailVerified: false,
    })
    expect(
      await TEST_ENV.DB!.prepare('SELECT email, email_verified FROM users WHERE id = ?1')
        .bind(userId)
        .first(),
    ).toEqual({ email: null, email_verified: 0 })
    expect(
      await TEST_ENV.DB!.prepare(
        `SELECT email FROM auth_identities WHERE provider = 'google' AND provider_sub = 'google-sub-tristate'`,
      ).first(),
    ).toEqual({ email: null })

    // Legacy unverified auth_identities.email is also cleared when email_verified is omitted.
    await TEST_ENV.DB!.prepare(
      `UPDATE auth_identities SET email = 'stale@example.com' WHERE provider = 'google' AND provider_sub = 'google-sub-tristate'`,
    ).run()
    await completeGoogleLogin({
      sub: 'google-sub-tristate',
      email: 'stale@example.com',
      emailVerified: 'OMIT',
    })
    expect(
      await TEST_ENV.DB!.prepare(
        `SELECT email FROM auth_identities WHERE provider = 'google' AND provider_sub = 'google-sub-tristate'`,
      ).first(),
    ).toEqual({ email: null })
  })

  it('backfills trial_claims, deletes verified early_access, purges R2 even on DO failure, and retries pending_account_deletions', async () => {
    const userId = 'usr_del_retry_full'
    const now = Date.now()
    const email = 'RetryDelete@Example.com'
    await TEST_ENV.DB!.prepare(
      'INSERT INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 1, ?3)',
    )
      .bind(userId, email, now)
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO auth_identities(provider, provider_sub, user_id, email, created_at)
       VALUES ('google', 'g-sub-retry-del', ?1, ?2, ?3)`,
    )
      .bind(userId, email, now)
      .run()
    // Pre-0008 paid user without a trial_claims row yet.
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, provider_subscription_id, updated_at)
       VALUES (?1, 'active', 'premium', 'polar', 'sub_retry_polar_1', ?2)`,
    )
      .bind(userId, now)
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO early_access(email, status, created_at, updated_at)
       VALUES ('retrydelete@example.com', 'approved', ?1, ?1)`,
    )
      .bind(now)
      .run()

    const r2Key = `users/${userId}/assets/${'d'.repeat(64)}`
    await TEST_ENV.ASSETS.put(r2Key, 'secret-bytes')

    let polarCalls = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://api.polar.sh/v1/subscriptions/sub_retry_polar_1' && init?.method === 'DELETE') {
        polarCalls += 1
        // Fail on first attempt (500), succeed on retry (204).
        return new Response(null, { status: polarCalls === 1 ? 500 : 204 })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    let failDo = true
    let doDeleteAttempts = 0
    const retryEnv: Env = {
      ...TEST_ENV,
      POLAR_ACCESS_TOKEN: 'polar_retry_secret',
      USER_SYNC: {
        idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
        get: () =>
          ({
            closeWebSockets: async () => 0,
            deleteAllData: async () => {
              doDeleteAttempts += 1
              if (failDo) throw new Error('DO temporarily unavailable')
            },
          }) as unknown as DurableObjectStub<never>,
      } as unknown as Env['USER_SYNC'],
    }

    await expect(deleteAccountData(retryEnv, userId)).rejects.toThrow('DO temporarily unavailable')

    // R2 was STILL purged despite DO failure!
    expect(await TEST_ENV.ASSETS.get(r2Key)).toBeNull()
    // Verified early_access row was deleted.
    expect(
      await TEST_ENV.DB!.prepare(
        `SELECT email FROM early_access WHERE email = 'retrydelete@example.com'`,
      ).first(),
    ).toBeNull()

    // Both provider identity HMAC and verified email HMAC were backfilled into trial_claims.
    const idHmac = await computeTrialClaimHmac(retryEnv, 'google', 'g-sub-retry-del')
    const emailHmac = await computeEmailTrialClaimHmac(retryEnv, email)
    for (const h of [idHmac, emailHmac]) {
      const row = await TEST_ENV.DB!.prepare(
        'SELECT identity_hmac FROM trial_claims WHERE identity_hmac = ?1',
      )
        .bind(h)
        .first<{ identity_hmac: string }>()
      expect(row?.identity_hmac).toBe(h)
    }

    // Pending row exists with r2_deleted=1, do_deleted=0, polar_revoked=0.
    const pending1 = await TEST_ENV.DB!.prepare(
      `SELECT do_deleted, r2_deleted, apple_revoked, polar_revoked, attempts, next_retry_at
       FROM pending_account_deletions WHERE user_id = ?1`,
    )
      .bind(userId)
      .first<{
        do_deleted: number
        r2_deleted: number
        apple_revoked: number
        polar_revoked: number
        attempts: number
        next_retry_at: number
      }>()
    expect(pending1).toMatchObject({
      do_deleted: 0,
      r2_deleted: 1,
      apple_revoked: 1,
      polar_revoked: 0,
      attempts: 1,
    })

    // Running processPendingAccountDeletions before next_retry_at skips it.
    expect(await processPendingAccountDeletions(retryEnv, now)).toBe(0)

    // Once DO and Polar recover and backoff elapses, maintenance completes and deletes the pending row.
    failDo = false
    const completed = await processPendingAccountDeletions(retryEnv, pending1!.next_retry_at + 1000)
    expect(completed).toBe(1)
    expect(doDeleteAttempts).toBe(2)
    expect(polarCalls).toBe(2)
    expect(
      await TEST_ENV.DB!.prepare('SELECT user_id FROM pending_account_deletions WHERE user_id = ?1')
        .bind(userId)
        .first(),
    ).toBeNull()
  })

  it('supports enc:v2 key rotation via APPLE_TOKEN_ENCRYPTION_KEY_PREV, legacy enc:v1 decryption, and rejects AAD tampering', async () => {
    const oldKey = 'apple-enc-key-v1-old'
    const newKey = 'apple-enc-key-v2-new'
    const envOld: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_TOKEN_ENCRYPTION_KEY: oldKey,
    }
    const rawNonce = 'key_rot_apple_nonce_0123456789abcdef'
    const hashedNonce = await sha256Hex(new TextEncoder().encode(rawNonce))
    const nowSec = Math.floor(Date.now() / 1000)
    const idToken = await signEs256Jwt(
      {
        iss: 'https://appleid.apple.com',
        aud: 'com.shettyh.rem.test',
        sub: 'apple-sub-key-rot',
        nonce: hashedNonce,
        iat: nowSec,
        exp: nowSec + 300.4,
      },
      appleIdpKey.privateKey,
    )

    const revoked: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const target = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (target === 'https://appleid.apple.com/auth/keys') {
        return new Response(JSON.stringify({ keys: [appleIdpKey.publicJwk] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (target === 'https://appleid.apple.com/auth/token') {
        return new Response(
          JSON.stringify({ id_token: idToken, refresh_token: 'apple_rt_rotated_secret' }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (target === 'https://appleid.apple.com/auth/revoke') {
        const params = new URLSearchParams(typeof init?.body === 'string' ? init.body : '')
        revoked.push(params.get('token') ?? '')
        return new Response(null, { status: 200 })
      }
      throw new Error(`unexpected fetch: ${target}`)
    })

    const loginResp = await callWorker(
      'https://sync.example.com/v1/auth/apple/native',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          identityToken: idToken,
          authorizationCode: 'rot-auth-code',
          nonce: rawNonce,
        }),
      },
      envOld,
    )
    expect(loginResp.status).toBe(200)
    const session = (await loginResp.json()) as { account: { id: string } }

    // consumed_apple_tokens stores Math.ceil(exp) * 1000 for fractional exp.
    const replayHash = await sha256Hex(
      new TextEncoder().encode(`apple_native:apple-sub-key-rot:${hashedNonce}`),
    )
    const consumedRow = await TEST_ENV.DB!.prepare(
      'SELECT expires_at FROM consumed_apple_tokens WHERE token_hash = ?1',
    )
      .bind(replayHash)
      .first<{ expires_at: number }>()
    expect(consumedRow?.expires_at).toBe(Math.ceil(nowSec + 300.4) * 1000)

    const encRow = await TEST_ENV.DB!.prepare(
      `SELECT provider_refresh_token FROM auth_identities WHERE user_id = ?1`,
    )
      .bind(session.account.id)
      .first<{ provider_refresh_token: string }>()
    expect(encRow?.provider_refresh_token).toMatch(/^enc:v2:/)

    // Rotate encryption key: decrypt succeeds using APPLE_TOKEN_ENCRYPTION_KEY_PREV.
    const envRotated: Env = {
      ...TEST_ENV,
      APPLE_PRIVATE_KEY: appleClientKey.privatePem,
      APPLE_TOKEN_ENCRYPTION_KEY: newKey,
      APPLE_TOKEN_ENCRYPTION_KEY_PREV: oldKey,
    }
    await deleteAccountData(envRotated, session.account.id)
    expect(revoked).toEqual(['apple_rt_rotated_secret'])

    // Transplanting the enc:v2 ciphertext to a different provider_sub fails AAD authentication!
    revoked.length = 0
    const victimId = 'usr_aad_tamper'
    await TEST_ENV.DB!.prepare(
      'INSERT INTO users(id, email, email_verified, created_at) VALUES (?1, NULL, 0, ?2)',
    )
      .bind(victimId, Date.now())
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO auth_identities(provider, provider_sub, user_id, email, created_at, provider_refresh_token)
       VALUES ('apple', 'apple-sub-different-owner', ?1, NULL, ?2, ?3)`,
    )
      .bind(victimId, Date.now(), encRow!.provider_refresh_token)
      .run()
    await deleteAccountData(envOld, victimId)
    expect(revoked).toEqual([])
    const failedPending = await TEST_ENV.DB!.prepare(
      'SELECT apple_revoked FROM pending_account_deletions WHERE user_id = ?1',
    )
      .bind(victimId)
      .first<{ apple_revoked: number }>()
    expect(failedPending?.apple_revoked).toBe(0)
    await TEST_ENV.DB!.prepare('DELETE FROM pending_account_deletions WHERE user_id = ?1')
      .bind(victimId)
      .run()

    // Legacy enc:v1: ciphertext still decrypts and revokes cleanly.
    const v1KeyBytes = await crypto.subtle.digest(
      'SHA-256',
      new TextEncoder().encode(`rem:apple-refresh-token:v1:${oldKey}`),
    )
    const v1Key = await crypto.subtle.importKey('raw', v1KeyBytes, { name: 'AES-GCM' }, false, [
      'encrypt',
    ])
    const iv = new Uint8Array(12).fill(7)
    const ct = new Uint8Array(
      await crypto.subtle.encrypt(
        { name: 'AES-GCM', iv },
        v1Key,
        new TextEncoder().encode('apple_rt_legacy_v1'),
      ),
    )
    const v1Stored = `enc:v1:${toBase64Url(iv)}:${toBase64Url(ct)}`
    const v1User = 'usr_legacy_v1_tok'
    await TEST_ENV.DB!.prepare(
      'INSERT INTO users(id, email, email_verified, created_at) VALUES (?1, NULL, 0, ?2)',
    )
      .bind(v1User, Date.now())
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO auth_identities(provider, provider_sub, user_id, email, created_at, provider_refresh_token)
       VALUES ('apple', 'apple-sub-legacy-v1', ?1, NULL, ?2, ?3)`,
    )
      .bind(v1User, Date.now(), v1Stored)
      .run()
    await deleteAccountData(envRotated, v1User)
    expect(revoked).toEqual(['apple_rt_legacy_v1'])
  })

  it('prunes old Polar (>24h) and Apple (>9d) billing_events in batched maintenance cleanup and logs non-missing-table errors', async () => {
    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO billing_events(provider, event_id, processed_at)
       VALUES ('polar', 'evt_polar_old', ?1),
              ('polar', 'evt_polar_fresh', ?2),
              ('apple', 'evt_apple_old', ?3),
              ('apple', 'evt_apple_fresh', ?4)`,
    )
      .bind(
        now - POLAR_BILLING_EVENT_RETENTION_MS - 1_000,
        now - 12 * 60 * 60 * 1000,
        now - APPLE_BILLING_EVENT_RETENTION_MS - 1_000,
        now - 5 * 86_400_000,
      )
      .run()

    const report = await cleanupExpiredRecords(TEST_ENV, now)
    expect(report.billingEvents).toBeGreaterThanOrEqual(2)

    const remaining = (
      await TEST_ENV.DB!.prepare(
        `SELECT event_id FROM billing_events
         WHERE event_id IN ('evt_polar_old', 'evt_polar_fresh', 'evt_apple_old', 'evt_apple_fresh')
         ORDER BY event_id`,
      ).all<{ event_id: string }>()
    ).results.map((r) => r.event_id)
    expect(remaining).toEqual(['evt_apple_fresh', 'evt_polar_fresh'])

    // Non-"no such table" D1 errors are logged via console.error rather than silently swallowed.
    const errSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const brokenDb = {
      prepare: () => {
        throw new Error('SQLITE_BUSY: database is locked')
      },
    } as unknown as D1Database
    await cleanupExpiredRecords({ ...TEST_ENV, DB: brokenDb }, now)
    expect(errSpy).toHaveBeenCalled()
  })

  it('recovers cleanly when concurrent first-time OAuth logins race on auth_identities UNIQUE constraint', async () => {
    const rawSub = 'google-sub-race-first'
    const realDb = TEST_ENV.DB!
    let injectedRace = false
    const racedUserId = 'usr_raced_winner_1'

    const racingDb = new Proxy(realDb, {
      get(target, prop, receiver) {
        if (prop === 'batch') {
          return async (stmts: D1PreparedStatement[]) => {
            // Simulate another isolate inserting the exact same (provider, provider_sub)
            // right between our SELECT and our INSERT batch!
            if (!injectedRace && stmts.length === 2) {
              injectedRace = true
              const now = Date.now()
              await realDb.batch([
                realDb
                  .prepare(
                    'INSERT INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 1, ?3)',
                  )
                  .bind(racedUserId, 'race@example.com', now),
                realDb
                  .prepare(
                    `INSERT INTO auth_identities(provider, provider_sub, user_id, email, created_at)
                     VALUES ('google', ?1, ?2, ?3, ?4)`,
                  )
                  .bind(rawSub, racedUserId, 'race@example.com', now),
              ])
            }
            return target.batch(stmts)
          }
        }
        const val = Reflect.get(target, prop, receiver)
        return typeof val === 'function' ? val.bind(target) : val
      },
    })

    const session = await completeGoogleLogin({
      sub: rawSub,
      email: 'race@example.com',
      env: { ...TEST_ENV, DB: racingDb },
    })
    expect(injectedRace).toBe(true)
    expect(session.account.id).toBe(racedUserId)
  })
})
