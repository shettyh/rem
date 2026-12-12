import { env } from 'cloudflare:test'
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest'
import { encodeBase64Url, signHs256Jwt } from '../src/auth'
import {
  GOOGLE_RTDN_TYPE,
  cancelGooglePlaySubscriptionByToken,
  getGoogleOAuthTokenUrl,
  getGoogleOidcJwksUrl,
  getGooglePlayApiBase,
  resetGoogleBillingCaches,
  verifyGooglePubSubOidcToken,
} from '../src/googleBilling'
import worker from '../src/index'
import {
  GOOGLE_PLAY_BILLING_EVENT_RETENTION_MS,
  cleanupExpiredRecords,
} from '../src/maintenance'
import { signPolarWebhook } from '../src/polar'
import type { AccountInfo, Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env
const TEXT_ENCODER = new TextEncoder()
const DAY_MS = 86_400_000

const PACKAGE_NAME = 'com.shettyh.rem'
const PRODUCT_ID = 'rem_premium_yearly'
const RTDN_AUDIENCE = 'https://sync.example.com/v1/webhooks/google-rtdn'
const RTDN_EMAIL = 'play-rtdn-pusher@rem-test.iam.gserviceaccount.com'
const TEST_PLAY_API_BASE = 'https://play-test.local'
const TEST_JWKS_URL = 'https://jwks-test.local/certs'
const TEST_OAUTH_TOKEN_URL = 'https://oauth-test.local/token'

function bytesToBase64Std(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary)
}

function derToPem(der: ArrayBuffer, label: string): string {
  const b64 = bytesToBase64Std(new Uint8Array(der))
  const lines = b64.match(/.{1,64}/g) ?? []
  return `-----BEGIN ${label}-----\n${lines.join('\n')}\n-----END ${label}-----`
}

interface TestCryptoFixture {
  serviceAccountJson: string
  oidcKid: string
  oidcPrivateKey: CryptoKey
  oidcJwks: { keys: Array<JsonWebKey & { kid: string; alg: string; use: string }> }
}

let fixture: TestCryptoFixture

async function buildTestCryptoFixture(): Promise<TestCryptoFixture> {
  const [saKeys, oidcKeys] = (await Promise.all([
    crypto.subtle.generateKey(
      {
        name: 'RSASSA-PKCS1-v1_5',
        modulusLength: 2048,
        publicExponent: new Uint8Array([1, 0, 1]),
        hash: 'SHA-256',
      },
      true,
      ['sign', 'verify'],
    ),
    crypto.subtle.generateKey(
      {
        name: 'RSASSA-PKCS1-v1_5',
        modulusLength: 2048,
        publicExponent: new Uint8Array([1, 0, 1]),
        hash: 'SHA-256',
      },
      true,
      ['sign', 'verify'],
    ),
  ])) as [CryptoKeyPair, CryptoKeyPair]

  const saPkcs8 = (await crypto.subtle.exportKey('pkcs8', saKeys.privateKey)) as ArrayBuffer
  const saPem = derToPem(saPkcs8, 'PRIVATE KEY')
  const serviceAccountJson = JSON.stringify({
    type: 'service_account',
    client_email: 'rem-play-billing@rem-test.iam.gserviceaccount.com',
    private_key_id: 'sa-key-1',
    private_key: saPem,
  })

  const oidcPubJwk = (await crypto.subtle.exportKey('jwk', oidcKeys.publicKey)) as JsonWebKey
  const oidcKid = 'google-oidc-kid-1'
  return {
    serviceAccountJson,
    oidcKid,
    oidcPrivateKey: oidcKeys.privateKey,
    oidcJwks: {
      keys: [
        {
          ...oidcPubJwk,
          kid: oidcKid,
          alg: 'RS256',
          use: 'sig',
        },
      ],
    },
  }
}

function makeGoogleEnv(overrides: Partial<Env> = {}): Env {
  return {
    ...TEST_ENV,
    REQUIRE_SUBSCRIPTION: 'true',
    ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
    TRIAL_DAYS: '30',
    CLOUD_PRICE_DISPLAY: '$5/year',
    TRIAL_HMAC_SECRET: 'google-test-trial-hmac-secret',
    POLAR_ACCESS_TOKEN: 'polar_oat_test',
    POLAR_PRODUCT_ID: 'prod_polar_yearly',
    POLAR_WEBHOOK_SECRET: 'polar_whs_google_cross_test_secret',
    GOOGLE_PLAY_PACKAGE_NAME: PACKAGE_NAME,
    GOOGLE_PLAY_PRODUCT_ID: PRODUCT_ID,
    GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: fixture.serviceAccountJson,
    GOOGLE_RTDN_AUDIENCE: RTDN_AUDIENCE,
    GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL: RTDN_EMAIL,
    GOOGLE_PLAY_API_BASE: TEST_PLAY_API_BASE,
    GOOGLE_OIDC_JWKS_URL: TEST_JWKS_URL,
    GOOGLE_OAUTH_TOKEN_URL: TEST_OAUTH_TOKEN_URL,
    ...overrides,
  }
}

async function createUser(
  userId: string,
  email: string,
  opts?: { provider?: 'google' | 'apple'; providerSub?: string },
): Promise<string> {
  const now = Date.now()
  await TEST_ENV.DB!.prepare(
    'INSERT OR IGNORE INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 1, ?3)',
  )
    .bind(userId, email, now)
    .run()
  await TEST_ENV.DB!.prepare(
    `INSERT OR IGNORE INTO auth_identities(provider, provider_sub, user_id, email, created_at)
     VALUES (?1, ?2, ?3, ?4, ?5)`,
  )
    .bind(opts?.provider ?? 'google', opts?.providerSub ?? `sub_${userId}`, userId, email, now)
    .run()

  const nowSec = Math.floor(now / 1000)
  return signHs256Jwt(
    { sub: userId, typ: 'access', iat: nowSec, exp: nowSec + 900 },
    TEST_ENV.JWT_SECRET!,
  )
}

async function signPubSubOidcJwt(
  claimsOverrides: Record<string, unknown> = {},
  headerOverrides: Record<string, unknown> = {},
  signingKey: CryptoKey = fixture.oidcPrivateKey,
): Promise<string> {
  const nowSec = Math.floor(Date.now() / 1000)
  const header = {
    alg: 'RS256',
    typ: 'JWT',
    kid: fixture.oidcKid,
    ...headerOverrides,
  }
  const payload = {
    iss: 'https://accounts.google.com',
    aud: RTDN_AUDIENCE,
    azp: '113774264463038321964',
    sub: '113774264463038321964',
    email: RTDN_EMAIL,
    email_verified: true,
    iat: nowSec - 10,
    exp: nowSec + 300,
    ...claimsOverrides,
  }
  const headerB64 = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify(header)))
  const payloadB64 = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify(payload)))
  const sig = new Uint8Array(
    await crypto.subtle.sign(
      'RSASSA-PKCS1-v1_5',
      signingKey,
      TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`),
    ),
  )
  return `${headerB64}.${payloadB64}.${encodeBase64Url(sig)}`
}

function makePubSubBody(notification: Record<string, unknown>, messageId = `msg_${crypto.randomUUID()}`) {
  const encoded = bytesToBase64Std(TEXT_ENCODER.encode(JSON.stringify(notification)))
  return JSON.stringify({
    message: {
      data: encoded,
      messageId,
      publishTime: new Date().toISOString(),
    },
    subscription: 'projects/rem-test/subscriptions/play-rtdn-push',
  })
}

function makeSubV2(overrides: Record<string, unknown> = {}) {
  const futureIso = new Date(Date.now() + 365 * DAY_MS).toISOString()
  return {
    kind: 'androidpublisher#subscriptionPurchaseV2',
    subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
    acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING',
    latestOrderId: 'GPA.3301-1234-5678-00001',
    lineItems: [
      {
        productId: PRODUCT_ID,
        expiryTime: futureIso,
        autoRenewingPlan: { autoRenewEnabled: true },
      },
    ],
    ...overrides,
  }
}

interface MockGooglePlayOptions {
  subscriptions?: Record<string, Response | (() => Response)>
  ackStatus?: number
  cancelStatus?: number
  jwks?: unknown
  onAck?: (url: string, init?: RequestInit) => void
  onCancel?: (url: string, init?: RequestInit) => void
}

function mockGoogleFetch(opts: MockGooglePlayOptions = {}) {
  const ackCalls: string[] = []
  const cancelCalls: Array<{ url: string; body: unknown }> = []

  const spy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url

    if (url === TEST_OAUTH_TOKEN_URL) {
      return new Response(
        JSON.stringify({ access_token: 'ya29.test-google-access-token', expires_in: 3600 }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      )
    }

    if (url === TEST_JWKS_URL) {
      return new Response(JSON.stringify(opts.jwks ?? fixture.oidcJwks), {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'public, max-age=300',
        },
      })
    }

    if (url.startsWith(`${TEST_PLAY_API_BASE}/androidpublisher/v3/applications/`)) {
      if (url.endsWith(':acknowledge')) {
        ackCalls.push(url)
        opts.onAck?.(url, init)
        const status = opts.ackStatus ?? 204
        return new Response(status === 204 ? null : JSON.stringify({ error: 'ack_failed' }), {
          status,
        })
      }

      if (url.endsWith(':cancel')) {
        const parsedBody = init?.body ? JSON.parse(String(init.body)) : null
        cancelCalls.push({ url, body: parsedBody })
        opts.onCancel?.(url, init)
        const status = opts.cancelStatus ?? 204
        return new Response(status === 204 ? null : JSON.stringify({ error: 'cancel_failed' }), {
          status,
        })
      }

      const subMatch = /\/purchases\/subscriptionsv2\/tokens\/([^/?:]+)$/.exec(url)
      if (subMatch) {
        const token = decodeURIComponent(subMatch[1])
        const handler = opts.subscriptions?.[token]
        if (handler) {
          return typeof handler === 'function' ? handler() : handler.clone()
        }
        return new Response(JSON.stringify({ error: { code: 404, message: 'not found' } }), {
          status: 404,
          headers: { 'Content-Type': 'application/json' },
        })
      }
    }

    throw new Error(`Unexpected fetch URL in googleBilling test: ${url}`)
  })

  return { spy, ackCalls, cancelCalls }
}

function callWorker(url: string, init?: RequestInit, customEnv: Env = makeGoogleEnv()): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

describe('Google Play Billing v3, RTDN, cross-provider guards & web deletion', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
    fixture = await buildTestCryptoFixture()
  })

  afterEach(() => {
    vi.restoreAllMocks()
    resetGoogleBillingCaches()
  })

  it('guards test-only Google URL overrides behind ALLOW_UNSAFE_TEST_OVERRIDES', () => {
    const prodEnv: Env = {
      ...TEST_ENV,
      GOOGLE_PLAY_API_BASE: 'http://169.254.169.254/latest',
      GOOGLE_OIDC_JWKS_URL: 'http://evil.local/jwks',
      GOOGLE_OAUTH_TOKEN_URL: 'http://evil.local/token',
    }
    expect(getGooglePlayApiBase(prodEnv)).toBe('https://androidpublisher.googleapis.com')
    expect(getGoogleOidcJwksUrl(prodEnv)).toBe('https://www.googleapis.com/oauth2/v3/certs')
    expect(getGoogleOAuthTokenUrl(prodEnv)).toBe('https://oauth2.googleapis.com/token')

    const testEnv: Env = {
      ...prodEnv,
      ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
      GOOGLE_PLAY_API_BASE: 'https://play-test.local/',
    }
    expect(getGooglePlayApiBase(testEnv)).toBe('https://play-test.local')
    expect(getGoogleOidcJwksUrl(testEnv)).toBe('http://evil.local/jwks')
    expect(getGoogleOAuthTokenUrl(testEnv)).toBe('http://evil.local/token')
  })

  it('verifies a pending Google Play purchase, acknowledges via v1 :acknowledge, activates entitlement, and retires linkedPurchaseToken', async () => {
    const userId = 'usr_gp_verify_ok'
    const jwt = await createUser(userId, 'gp-ok@example.com')

    // Unconfigured returns 503
    const unconfiguredResp = await callWorker(
      'https://sync.example.com/v1/billing/google/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ purchaseToken: 'tok_unconf', productId: PRODUCT_ID }),
      },
      { ...TEST_ENV, REQUIRE_SUBSCRIPTION: 'true' },
    )
    expect(unconfiguredResp.status).toBe(503)
    expect(await unconfiguredResp.json()).toMatchObject({ error: 'google_billing_not_configured' })

    const oldToken = 'gp_tok_old_linked_1'
    const newToken = 'gp_tok_new_active_1'
    const expiryIso = new Date(Date.now() + 365 * DAY_MS).toISOString()

    const { ackCalls } = mockGoogleFetch({
      subscriptions: {
        [newToken]: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                linkedPurchaseToken: oldToken,
                acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
                lineItems: [
                  {
                    productId: PRODUCT_ID,
                    expiryTime: expiryIso,
                    autoRenewingPlan: { autoRenewEnabled: true },
                  },
                ],
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
      },
    })

    const verifyResp = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: newToken, productId: PRODUCT_ID }),
    })
    expect(verifyResp.status).toBe(200)
    expect(verifyResp.headers.get('Cache-Control')).toContain('no-store')
    const account = (await verifyResp.json()) as AccountInfo
    expect(account.syncEnabled).toBe(true)
    expect(account.subscriptionStatus).toBe('active')
    expect(account.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'google_play',
      plan: 'premium_yearly',
      cancelAtPeriodEnd: false,
      canStartTrial: false,
      canSubscribePolar: false,
      canManageBilling: false,
    })
    expect(ackCalls).toHaveLength(1)
    expect(ackCalls[0]).toContain(
      `/applications/${encodeURIComponent(PACKAGE_NAME)}/purchases/subscriptions/${encodeURIComponent(PRODUCT_ID)}/tokens/${encodeURIComponent(newToken)}:acknowledge`,
    )

    // Old linkedPurchaseToken was retired in revoked_google_purchases and cannot be replayed
    const retiredRow = await TEST_ENV.DB!.prepare(
      'SELECT reason FROM revoked_google_purchases WHERE purchase_token = ?1',
    )
      .bind(oldToken)
      .first<{ reason: string }>()
    expect(retiredRow?.reason).toBe('linked_purchase_superseded')

    const replayOldResp = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: oldToken, productId: PRODUCT_ID }),
    })
    expect(replayOldResp.status).toBe(403)
    expect(await replayOldResp.json()).toMatchObject({ error: 'purchase_revoked' })

    // Another account cannot claim the same purchaseToken (409)
    const otherJwt = await createUser('usr_gp_other_acct', 'gp-other@example.com')
    const stolenResp = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${otherJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: newToken, productId: PRODUCT_ID }),
    })
    expect(stolenResp.status).toBe(409)
    expect(await stolenResp.json()).toMatchObject({ error: 'google_purchase_already_linked' })
  })

  it('validates obfuscatedExternalAccountId, rejects paused/pending/expired/wrong-product purchases, and never acknowledges rejected purchases', async () => {
    const ownerId = 'usr_gp_owner_acct'
    const thiefId = 'usr_gp_thief_acct'
    await createUser(ownerId, 'gp-owner@example.com')
    const thiefJwt = await createUser(thiefId, 'gp-thief@example.com')

    const { ackCalls } = mockGoogleFetch({
      subscriptions: {
        tok_other_owner: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                externalAccountIdentifiers: { obfuscatedExternalAccountId: ownerId },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_paused: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                subscriptionState: 'SUBSCRIPTION_STATE_PAUSED',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: thiefId },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_pending: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                subscriptionState: 'SUBSCRIPTION_STATE_PENDING',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: thiefId },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_on_hold: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                subscriptionState: 'SUBSCRIPTION_STATE_ON_HOLD',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: thiefId },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_expired: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
                lineItems: [
                  {
                    productId: PRODUCT_ID,
                    expiryTime: new Date(Date.now() - 60_000).toISOString(),
                  },
                ],
                externalAccountIdentifiers: { obfuscatedExternalAccountId: thiefId },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_wrong_sku: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                lineItems: [
                  {
                    productId: 'different_sku',
                    expiryTime: new Date(Date.now() + 30 * DAY_MS).toISOString(),
                  },
                ],
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
      },
    })

    // Mismatched obfuscatedExternalAccountId belonging to existing user -> 403
    const mismatch = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${thiefJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: 'tok_other_owner', productId: PRODUCT_ID }),
    })
    expect(mismatch.status).toBe(403)
    expect(await mismatch.json()).toMatchObject({ error: 'obfuscated_account_id_mismatch' })

    // Paused / Pending / On-Hold / Expired / Wrong SKU -> 400
    for (const [token, expectedErr] of [
      ['tok_paused', 'subscription_paused'],
      ['tok_pending', 'subscription_pending'],
      ['tok_on_hold', 'subscription_on_hold'],
      ['tok_expired', 'subscription_expired'],
      ['tok_wrong_sku', 'product_id_mismatch'],
      ['tok_missing_404', 'invalid_purchase_token'],
    ] as const) {
      const resp = await callWorker('https://sync.example.com/v1/billing/google/verify', {
        method: 'POST',
        headers: { Authorization: `Bearer ${thiefJwt}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ purchaseToken: token, productId: PRODUCT_ID }),
      })
      expect(resp.status).toBe(400)
      expect(await resp.json()).toMatchObject({ error: expectedErr })
    }

    // Wrong productId in request body -> 400
    const badBodyProduct = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${thiefJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: 'tok_other_owner', productId: 'wrong_product' }),
    })
    expect(badBodyProduct.status).toBe(400)
    expect(await badBodyProduct.json()).toMatchObject({ error: 'product_id_mismatch' })

    // None of the rejected purchases were acknowledged!
    expect(ackCalls).toHaveLength(0)
  })

  it('rejects spoofed Pub/Sub OIDC tokens (issuer, audience, email_verified, email, expired, bad sig, unknown kid)', async () => {
    mockGoogleFetch()
    const googleEnv = makeGoogleEnv()

    const validJwt = await signPubSubOidcJwt()
    const validRes = await verifyGooglePubSubOidcToken(validJwt, googleEnv)
    expect(validRes.ok).toBe(true)

    // Wrong issuer
    const badIss = await signPubSubOidcJwt({ iss: 'https://evil.example.com' })
    expect(await verifyGooglePubSubOidcToken(badIss, googleEnv)).toEqual({
      ok: false,
      error: 'invalid_oidc_issuer',
    })

    // Wrong audience
    const badAud = await signPubSubOidcJwt({ aud: 'https://other.example.com/webhook' })
    expect(await verifyGooglePubSubOidcToken(badAud, googleEnv)).toEqual({
      ok: false,
      error: 'invalid_oidc_audience',
    })

    // email_verified false or string 'true'
    const unverified = await signPubSubOidcJwt({ email_verified: false })
    expect(await verifyGooglePubSubOidcToken(unverified, googleEnv)).toEqual({
      ok: false,
      error: 'oidc_email_not_verified',
    })
    const stringVerified = await signPubSubOidcJwt({ email_verified: 'true' })
    expect(await verifyGooglePubSubOidcToken(stringVerified, googleEnv)).toEqual({
      ok: false,
      error: 'oidc_email_not_verified',
    })

    // Wrong service account email
    const wrongEmail = await signPubSubOidcJwt({
      email: 'attacker@evil-project.iam.gserviceaccount.com',
    })
    expect(await verifyGooglePubSubOidcToken(wrongEmail, googleEnv)).toEqual({
      ok: false,
      error: 'invalid_oidc_email',
    })

    // Expired token
    const expired = await signPubSubOidcJwt({ exp: Math.floor(Date.now() / 1000) - 60 })
    expect(await verifyGooglePubSubOidcToken(expired, googleEnv)).toEqual({
      ok: false,
      error: 'expired_oidc_token',
    })

    // Tampered signature
    const parts = validJwt.split('.')
    const tampered = `${parts[0]}.${parts[1]}.${encodeBase64Url(new Uint8Array(256))}`
    expect(await verifyGooglePubSubOidcToken(tampered, googleEnv)).toEqual({
      ok: false,
      error: 'invalid_oidc_signature',
    })

    // Unknown kid
    const unknownKid = await signPubSubOidcJwt({}, { kid: 'non-existent-kid' })
    expect(await verifyGooglePubSubOidcToken(unknownKid, googleEnv)).toEqual({
      ok: false,
      error: 'unknown_oidc_kid',
    })

    // HTTP endpoint rejects missing Authorization and spoofed email with 401
    const noAuthResp = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: makePubSubBody({ testNotification: { version: '1.0' } }),
    })
    expect(noAuthResp.status).toBe(401)

    const spoofResp = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${wrongEmail}`,
        'Content-Type': 'application/json',
      },
      body: makePubSubBody({ testNotification: { version: '1.0' } }),
    })
    expect(spoofResp.status).toBe(401)
    expect(await spoofResp.json()).toMatchObject({ error: 'invalid_oidc_email' })
  })

  it('handles RTDN lifecycle: test, purchase+ack, grace+ack, paused/on-hold fail-closed, recovered, canceled, expired, revoked & voided + WS close', async () => {
    const userId = 'usr_gp_rtdn_life'
    const jwt = await createUser(userId, 'gp-rtdn@example.com')
    const token = 'gp_tok_rtdn_1'
    const oidcJwt = await signPubSubOidcJwt()
    const baseTime = Date.now()
    let subResponse = makeSubV2({
      subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
      acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING',
      externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
      lineItems: [
        {
          productId: PRODUCT_ID,
          expiryTime: new Date(baseTime + 365 * DAY_MS).toISOString(),
          autoRenewingPlan: { autoRenewEnabled: true },
        },
      ],
    })

    const { ackCalls } = mockGoogleFetch({
      subscriptions: {
        [token]: () =>
          new Response(JSON.stringify(subResponse), {
            status: 200,
            headers: { 'Content-Type': 'application/json' },
          }),
      },
    })

    // Spy on UserSyncDO closeWebSockets
    const closeWsCalls: string[] = []
    const origGet = TEST_ENV.USER_SYNC.get.bind(TEST_ENV.USER_SYNC)
    const customUserSync = {
      idFromName: TEST_ENV.USER_SYNC.idFromName.bind(TEST_ENV.USER_SYNC),
      get(id: DurableObjectId) {
        const stub = origGet(id)
        return new Proxy(stub, {
          get(target, prop) {
            if (prop === 'closeWebSockets') {
              return async (reason?: string) => {
                closeWsCalls.push(reason ?? '')
                return 1
              }
            }
            const val = Reflect.get(target, prop)
            return typeof val === 'function' ? val.bind(target) : val
          },
        })
      },
    } as unknown as Env['USER_SYNC']
    const rtdnEnv = makeGoogleEnv({ USER_SYNC: customUserSync })

    const sendRtdn = (notification: Record<string, unknown>, messageId?: string) =>
      callWorker(
        'https://sync.example.com/v1/webhooks/google-rtdn',
        {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${oidcJwt}`,
            'Content-Type': 'application/json',
          },
          body: makePubSubBody(notification, messageId),
        },
        rtdnEnv,
      )

    // 1. testNotification + deduplication
    const testMsgId = 'msg_test_1'
    const testResp = await sendRtdn({ packageName: PACKAGE_NAME, testNotification: { version: '1.0' } }, testMsgId)
    expect(testResp.status).toBe(200)
    expect(await testResp.json()).toEqual({ received: true, test: true })

    const dupResp = await sendRtdn({ packageName: PACKAGE_NAME, testNotification: { version: '1.0' } }, testMsgId)
    expect(dupResp.status).toBe(200)
    expect(await dupResp.json()).toEqual({ received: true, duplicate: true })

    // 2. SUBSCRIPTION_PURCHASED with PENDING ack -> acknowledges & activates
    const purchResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 1000),
      subscriptionNotification: {
        notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_PURCHASED,
        purchaseToken: token,
        subscriptionId: PRODUCT_ID,
      },
    })
    expect(purchResp.status).toBe(200)
    expect(ackCalls).toHaveLength(1)

    let acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.entitlement.state).toBe('active')
    expect(acct.entitlement.provider).toBe('google_play')
    expect(acct.syncEnabled).toBe(true)

    // 3. SUBSCRIPTION_IN_GRACE_PERIOD with PENDING ack -> acknowledges & sets past_due (syncEnabled=true)
    subResponse = makeSubV2({
      subscriptionState: 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD',
      acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING',
      externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
      lineItems: [
        {
          productId: PRODUCT_ID,
          expiryTime: new Date(baseTime + 7 * DAY_MS).toISOString(),
          autoRenewingPlan: { autoRenewEnabled: true },
        },
      ],
    })
    const graceResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 2000),
      subscriptionNotification: {
        notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_IN_GRACE_PERIOD,
        purchaseToken: token,
        subscriptionId: PRODUCT_ID,
      },
    })
    expect(graceResp.status).toBe(200)
    expect(ackCalls).toHaveLength(2)
    acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.entitlement.state).toBe('past_due')
    expect(acct.syncEnabled).toBe(true)
    expect(acct.entitlement.canSubscribePolar).toBe(false)

    // 4. SUBSCRIPTION_PAUSED -> fails closed immediately & closes WebSockets
    subResponse = makeSubV2({
      subscriptionState: 'SUBSCRIPTION_STATE_PAUSED',
      acknowledgementState: 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
      externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
    })
    const pausedResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 3000),
      subscriptionNotification: {
        notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_PAUSED,
        purchaseToken: token,
        subscriptionId: PRODUCT_ID,
      },
    })
    expect(pausedResp.status).toBe(200)
    expect(closeWsCalls).toHaveLength(1)
    acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.syncEnabled).toBe(false)
    expect(acct.entitlement.state).toBe('expired')

    // 5. SUBSCRIPTION_RECOVERED -> re-activates cleanly
    subResponse = makeSubV2({
      subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
      acknowledgementState: 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
      externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
      lineItems: [
        {
          productId: PRODUCT_ID,
          expiryTime: new Date(baseTime + 365 * DAY_MS).toISOString(),
          autoRenewingPlan: { autoRenewEnabled: true },
        },
      ],
    })
    const recResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 4000),
      subscriptionNotification: {
        notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_RECOVERED,
        purchaseToken: token,
        subscriptionId: PRODUCT_ID,
      },
    })
    expect(recResp.status).toBe(200)
    acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.syncEnabled).toBe(true)
    expect(acct.entitlement.state).toBe('active')

    // 6. SUBSCRIPTION_CANCELED with future expiry -> remains active with cancelAtPeriodEnd=true
    subResponse = makeSubV2({
      subscriptionState: 'SUBSCRIPTION_STATE_CANCELED',
      acknowledgementState: 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
      externalAccountIdentifiers: { obfuscatedExternalAccountId: userId },
      lineItems: [
        {
          productId: PRODUCT_ID,
          expiryTime: new Date(baseTime + 180 * DAY_MS).toISOString(),
          autoRenewingPlan: { autoRenewEnabled: false },
        },
      ],
    })
    const cancelResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 5000),
      subscriptionNotification: {
        notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_CANCELED,
        purchaseToken: token,
        subscriptionId: PRODUCT_ID,
      },
    })
    expect(cancelResp.status).toBe(200)
    acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.syncEnabled).toBe(true)
    expect(acct.entitlement.cancelAtPeriodEnd).toBe(true)

    // 7. voidedPurchaseNotification -> records revoked_google_purchases, expires immediately, closes WS, blocks replay
    const voidResp = await sendRtdn({
      packageName: PACKAGE_NAME,
      eventTimeMillis: String(baseTime + 6000),
      voidedPurchaseNotification: {
        purchaseToken: token,
        orderId: 'GPA.3301-1234-5678-00001',
        productType: 1,
        refundType: 1,
      },
    })
    expect(voidResp.status).toBe(200)
    expect(closeWsCalls).toHaveLength(2)

    acct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${jwt}` },
      }, rtdnEnv)
    ).json()) as AccountInfo
    expect(acct.syncEnabled).toBe(false)

    const revokedRow = await TEST_ENV.DB!.prepare(
      'SELECT revoked_order_id, reason FROM revoked_google_purchases WHERE purchase_token = ?1',
    )
      .bind(token)
      .first<{ revoked_order_id: string | null; reason: string }>()
    expect(revokedRow).toEqual({
      revoked_order_id: 'GPA.3301-1234-5678-00001',
      reason: 'voided_purchase',
    })

    // Replaying the voided token via /verify returns 403
    const replayResp = await callWorker(
      'https://sync.example.com/v1/billing/google/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ purchaseToken: token, productId: PRODUCT_ID }),
      },
      rtdnEnv,
    )
    expect(replayResp.status).toBe(403)
    expect(await replayResp.json()).toMatchObject({ error: 'purchase_revoked' })
  })

  it('handles SUBSCRIPTION_REVOKED RTDN even when Play API returns 503 and fails closed on SUBSCRIPTION_PENDING without clobbering an active trial', async () => {
    // Part A: SUBSCRIPTION_REVOKED fails closed immediately
    const revokedUser = 'usr_gp_rev_503'
    const revokedJwt = await createUser(revokedUser, 'gp-rev@example.com')
    const now = Date.now()
    const revokedToken = 'gp_tok_rev_503'
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'google_play', ?1, ?2, ?3, 0, NULL, NULL, ?4)`,
    )
      .bind(revokedUser, revokedToken, now + 90 * DAY_MS, now)
      .run()

    // Part B: Active trial user receiving PENDING RTDN keeps trial untouched
    const trialUser = 'usr_gp_trial_guard'
    const trialJwt = await createUser(trialUser, 'gp-trial@example.com')
    const startTrialResp = await callWorker('https://sync.example.com/v1/trial/start', {
      method: 'POST',
      headers: { Authorization: `Bearer ${trialJwt}` },
    })
    expect(startTrialResp.status).toBe(200)

    mockGoogleFetch({
      subscriptions: {
        [revokedToken]: () => new Response('upstream error', { status: 503 }),
        gp_tok_pending_trial: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                subscriptionState: 'SUBSCRIPTION_STATE_PENDING',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: trialUser },
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
      },
    })

    const oidcJwt = await signPubSubOidcJwt()
    const revResp = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'POST',
      headers: { Authorization: `Bearer ${oidcJwt}`, 'Content-Type': 'application/json' },
      body: makePubSubBody({
        packageName: PACKAGE_NAME,
        eventTimeMillis: String(now + 1000),
        subscriptionNotification: {
          notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_REVOKED,
          purchaseToken: revokedToken,
          subscriptionId: PRODUCT_ID,
        },
      }),
    })
    expect(revResp.status).toBe(200)

    const revAcct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${revokedJwt}` },
      })
    ).json()) as AccountInfo
    expect(revAcct.syncEnabled).toBe(false)

    const pendResp = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'POST',
      headers: { Authorization: `Bearer ${oidcJwt}`, 'Content-Type': 'application/json' },
      body: makePubSubBody({
        packageName: PACKAGE_NAME,
        eventTimeMillis: String(now + 2000),
        subscriptionNotification: {
          notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_PURCHASED,
          purchaseToken: 'gp_tok_pending_trial',
          subscriptionId: PRODUCT_ID,
        },
      }),
    })
    expect(pendResp.status).toBe(200)
    expect(await pendResp.json()).toMatchObject({ received: true, ignored: true, reason: 'active_trial' })

    const trialAcct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${trialJwt}` },
      })
    ).json()) as AccountInfo
    expect(trialAcct.entitlement.state).toBe('trialing')
    expect(trialAcct.syncEnabled).toBe(true)
  })

  it('enforces cross-provider guards between Google Play, Polar, Apple, and free trials', async () => {
    const now = Date.now()
    const googleUser = 'usr_gp_cross_gp'
    const googleJwt = await createUser(googleUser, 'cross-gp@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'google_play', ?1, 'gp_tok_cross_active', ?2, 0, NULL, NULL, ?3)`,
    )
      .bind(googleUser, now + 180 * DAY_MS, now)
      .run()

    // Polar checkout blocked with 409 already_subscribed_google_play
    const polarChk = await callWorker('https://sync.example.com/v1/billing/polar/checkout', {
      method: 'POST',
      headers: { Authorization: `Bearer ${googleJwt}` },
    })
    expect(polarChk.status).toBe(409)
    expect(await polarChk.json()).toMatchObject({ error: 'already_subscribed_google_play' })

    // Polar webhook cannot overwrite active Google Play subscription
    const polarBody = JSON.stringify({
      type: 'subscription.active',
      data: {
        id: 'sub_polar_cross_1',
        status: 'active',
        product_id: 'prod_polar_yearly',
        customer_id: 'cust_polar_cross_1',
        current_period_end: new Date(now + 365 * DAY_MS).toISOString(),
        metadata: { user_id: googleUser },
      },
    })
    const whId = `wh_cross_${crypto.randomUUID()}`
    const whTs = String(Math.floor(now / 1000))
    const whSig = await signPolarWebhook('polar_whs_google_cross_test_secret', whId, whTs, polarBody)
    const polarWhResp = await callWorker('https://sync.example.com/v1/webhooks/polar', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'webhook-id': whId,
        'webhook-timestamp': whTs,
        'webhook-signature': whSig,
      },
      body: polarBody,
    })
    expect(polarWhResp.status).toBe(200)
    expect(await polarWhResp.json()).toMatchObject({
      received: true,
      ignored: true,
      reason: 'active_google_play_subscription',
    })

    // Expired Google Play user cannot claim a free trial (409 trial_not_eligible)
    const expGoogleUser = 'usr_gp_cross_exp'
    const expGoogleJwt = await createUser(expGoogleUser, 'cross-gp-exp@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'canceled', 'premium_yearly', 'google_play', ?1, 'gp_tok_cross_exp', ?2, 1, NULL, NULL, ?3)`,
    )
      .bind(expGoogleUser, now - DAY_MS, now - DAY_MS)
      .run()

    const trialResp = await callWorker('https://sync.example.com/v1/trial/start', {
      method: 'POST',
      headers: { Authorization: `Bearer ${expGoogleJwt}` },
    })
    expect(trialResp.status).toBe(409)
    expect(await trialResp.json()).toMatchObject({ error: 'trial_not_eligible' })

    // Active Polar user cannot verify a Google Play purchase (409 already_subscribed_polar, and does NOT acknowledge)
    const polarUser = 'usr_gp_cross_polar'
    const polarJwt = await createUser(polarUser, 'cross-polar@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'polar', 'cust_p', 'sub_p', ?2, 0, NULL, NULL, ?3)`,
    )
      .bind(polarUser, now + 180 * DAY_MS, now)
      .run()

    // Active Apple user cannot verify a Google Play purchase (409 already_subscribed_apple)
    const appleUser = 'usr_gp_cross_apple'
    const appleJwt = await createUser(appleUser, 'cross-apple@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'apple', 'apple_tok', 'orig_tx_1', ?2, 0, NULL, 'orig_tx_1', ?3)`,
    )
      .bind(appleUser, now + 180 * DAY_MS, now)
      .run()

    const { ackCalls } = mockGoogleFetch({
      subscriptions: {
        tok_for_polar: () =>
          new Response(
            JSON.stringify(
              makeSubV2({ externalAccountIdentifiers: { obfuscatedExternalAccountId: polarUser } }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
        tok_for_apple: () =>
          new Response(
            JSON.stringify(
              makeSubV2({ externalAccountIdentifiers: { obfuscatedExternalAccountId: appleUser } }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
      },
    })

    const gpOnPolar = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${polarJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: 'tok_for_polar', productId: PRODUCT_ID }),
    })
    expect(gpOnPolar.status).toBe(409)
    expect(await gpOnPolar.json()).toMatchObject({ error: 'already_subscribed_polar' })

    const gpOnApple = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${appleJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: 'tok_for_apple', productId: PRODUCT_ID }),
    })
    expect(gpOnApple.status).toBe(409)
    expect(await gpOnApple.json()).toMatchObject({ error: 'already_subscribed_apple' })
    expect(ackCalls).toHaveLength(0)

    // Google RTDN also cannot overwrite active Polar or Apple subscription
    const oidcJwt = await signPubSubOidcJwt()
    const rtdnOnPolar = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'POST',
      headers: { Authorization: `Bearer ${oidcJwt}`, 'Content-Type': 'application/json' },
      body: makePubSubBody({
        packageName: PACKAGE_NAME,
        subscriptionNotification: {
          notificationType: GOOGLE_RTDN_TYPE.SUBSCRIPTION_PURCHASED,
          purchaseToken: 'tok_for_polar',
          subscriptionId: PRODUCT_ID,
        },
      }),
    })
    expect(rtdnOnPolar.status).toBe(200)
    expect(await rtdnOnPolar.json()).toMatchObject({
      received: true,
      ignored: true,
      reason: 'active_polar_subscription',
    })
    expect(ackCalls).toHaveLength(0)
  })

  it('cancels Google Play subscription with USER_REQUESTED_STOP_RENEWALS on account deletion, retries durably via pending_account_deletions, backfills trial_claims, and purges old billing_events', async () => {
    const now = Date.now()
    const userId = 'usr_gp_del_retry'
    const jwt = await createUser(userId, 'gp-del@example.com', {
      provider: 'google',
      providerSub: 'sub_gp_del_retry_unique',
    })
    const token = 'gp_tok_delete_retry_1'

    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'google_play', ?1, ?2, ?3, 0, NULL, NULL, ?4)`,
    )
      .bind(userId, token, now + 180 * DAY_MS, now)
      .run()

    // First cancel attempt returns 503 -> queued durably in pending_account_deletions
    const firstMock = mockGoogleFetch({ cancelStatus: 503 })
    const delResp = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${jwt}` },
    })
    expect(delResp.status).toBe(200)
    expect(firstMock.cancelCalls).toHaveLength(1)
    expect(firstMock.cancelCalls[0].url).toContain(
      `/purchases/subscriptionsv2/tokens/${encodeURIComponent(token)}:cancel`,
    )
    expect(firstMock.cancelCalls[0].body).toEqual({
      cancellationContext: { cancellationType: 'USER_REQUESTED_STOP_RENEWALS' },
    })

    const pendingRow = await TEST_ENV.DB!.prepare(
      `SELECT google_purchase_token, google_revoked, do_deleted, r2_deleted, attempts, next_retry_at
       FROM pending_account_deletions WHERE user_id = ?1`,
    )
      .bind(userId)
      .first<{
        google_purchase_token: string | null
        google_revoked: number
        do_deleted: number
        r2_deleted: number
        attempts: number
        next_retry_at: number
      }>()
    expect(pendingRow).toMatchObject({
      google_purchase_token: token,
      google_revoked: 0,
      do_deleted: 1,
      r2_deleted: 1,
      attempts: 1,
    })

    // trial_claims was backfilled: re-creating user with same OAuth identity cannot start a free trial
    const recreatedJwt = await createUser('usr_gp_del_recreated', 'gp-del@example.com', {
      provider: 'google',
      providerSub: 'sub_gp_del_retry_unique',
    })
    const retryTrial = await callWorker('https://sync.example.com/v1/trial/start', {
      method: 'POST',
      headers: { Authorization: `Bearer ${recreatedJwt}` },
    })
    expect(retryTrial.status).toBe(409)
    expect(await retryTrial.json()).toMatchObject({ error: 'trial_already_used' })

    // Seed old and fresh google_play billing_events rows to test maintenance purge
    const futureNow = (pendingRow?.next_retry_at ?? now) + 60_000
    await TEST_ENV.DB!.batch([
      TEST_ENV.DB!.prepare(
        `INSERT OR REPLACE INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', 'gp_evt_old', ?1)`,
      ).bind(futureNow - GOOGLE_PLAY_BILLING_EVENT_RETENTION_MS - 1000),
      TEST_ENV.DB!.prepare(
        `INSERT OR REPLACE INTO billing_events(provider, event_id, processed_at)
         VALUES ('google_play', 'gp_evt_fresh', ?1)`,
      ).bind(futureNow - 1000),
    ])

    // Second cancel attempt returns 204 during scheduled cleanup -> clears pending_account_deletions
    vi.restoreAllMocks()
    resetGoogleBillingCaches()
    const secondMock = mockGoogleFetch({ cancelStatus: 204 })
    const report = await cleanupExpiredRecords(makeGoogleEnv(), futureNow)
    expect(report.pendingAccountDeletions).toBeGreaterThanOrEqual(1)
    expect(secondMock.cancelCalls).toHaveLength(1)
    expect(secondMock.cancelCalls[0].body).toEqual({
      cancellationContext: { cancellationType: 'USER_REQUESTED_STOP_RENEWALS' },
    })

    const clearedPending = await TEST_ENV.DB!.prepare(
      'SELECT 1 FROM pending_account_deletions WHERE user_id = ?1',
    )
      .bind(userId)
      .first()
    expect(clearedPending).toBeNull()

    // Old google_play billing_events purged; fresh row kept
    const oldEvt = await TEST_ENV.DB!.prepare(
      `SELECT 1 FROM billing_events WHERE provider = 'google_play' AND event_id = 'gp_evt_old'`,
    ).first()
    const freshEvt = await TEST_ENV.DB!.prepare(
      `SELECT 1 FROM billing_events WHERE provider = 'google_play' AND event_id = 'gp_evt_fresh'`,
    ).first()
    expect(oldEvt).toBeNull()
    expect(freshEvt).not.toBeNull()

    // Direct helper returns true on 404 (already gone)
    vi.restoreAllMocks()
    resetGoogleBillingCaches()
    mockGoogleFetch({ cancelStatus: 404 })
    expect(await cancelGooglePlaySubscriptionByToken(makeGoogleEnv(), 'tok_gone')).toBe(true)
  })

  it('renders /premium web page with Google Play provider display and double-confirmation Delete cloud account UI', async () => {
    const resp = await callWorker('https://sync.example.com/premium')
    expect(resp.status).toBe(200)
    const html = await resp.text()

    expect(html).toContain('Google Play')
    expect(html).toContain("ent.provider === 'google_play'")
    expect(html).toContain('id="btn-delete-account"')
    expect(html).toContain('Delete cloud account')
    expect(html).toContain('id="delete-confirm-box"')
    expect(html).toContain('id="delete-confirm-input"')
    expect(html).toContain('id="btn-confirm-delete"')
    expect(html).toContain("authedFetch('/v1/account', { method: 'DELETE' })")
    expect(html).toContain("deleteConfirmInput.value.trim() !== 'DELETE'")
  })

  it('allows post-deletion Restore Purchases onto a new account, enforces method 405, and applies billing/webhook rate limits', async () => {
    const now = Date.now()
    const newUserId = 'usr_gp_restored_new'
    const newJwt = await createUser(newUserId, 'restored-new@example.com')
    const restoreToken = 'gp_tok_restore_after_delete'

    // Prior user usr_deleted_prior_999 no longer exists in `users`, so post-deletion restore succeeds
    mockGoogleFetch({
      subscriptions: {
        [restoreToken]: () =>
          new Response(
            JSON.stringify(
              makeSubV2({
                acknowledgementState: 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
                externalAccountIdentifiers: { obfuscatedExternalAccountId: 'usr_deleted_prior_999' },
                lineItems: [
                  {
                    productId: PRODUCT_ID,
                    expiryTime: new Date(now + 200 * DAY_MS).toISOString(),
                    autoRenewingPlan: { autoRenewEnabled: true },
                  },
                ],
              }),
            ),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          ),
      },
    })

    const restoreResp = await callWorker('https://sync.example.com/v1/billing/google/verify', {
      method: 'POST',
      headers: { Authorization: `Bearer ${newJwt}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ purchaseToken: restoreToken, productId: PRODUCT_ID }),
    })
    expect(restoreResp.status).toBe(200)
    const restoredAcct = (await restoreResp.json()) as AccountInfo
    expect(restoredAcct.entitlement.state).toBe('active')
    expect(restoredAcct.entitlement.provider).toBe('google_play')

    // GET /v1/webhooks/google-rtdn -> 405 Method Not Allowed
    const badMethod = await callWorker('https://sync.example.com/v1/webhooks/google-rtdn', {
      method: 'GET',
    })
    expect(badMethod.status).toBe(405)
    expect(badMethod.headers.get('Allow')).toBe('POST')

    // Rate-limit enforcement on /v1/billing/google/verify (RATE_LIMIT_BILLING_PER_MIN = 1)
    const rlUser = 'usr_gp_rl_test'
    const rlJwt = await createUser(rlUser, 'gp-rl@example.com')
    const rlEnv = makeGoogleEnv({ RATE_LIMIT_BILLING_PER_MIN: '1', RATE_LIMIT_WEBHOOK_PER_MIN: '1' })

    const firstVerify = await callWorker(
      'https://sync.example.com/v1/billing/google/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${rlJwt}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ purchaseToken: 'tok_missing_rl', productId: PRODUCT_ID }),
      },
      rlEnv,
    )
    expect(firstVerify.status).toBe(400)

    const secondVerify = await callWorker(
      'https://sync.example.com/v1/billing/google/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${rlJwt}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ purchaseToken: 'tok_missing_rl', productId: PRODUCT_ID }),
      },
      rlEnv,
    )
    expect(secondVerify.status).toBe(429)

    // Rate-limit enforcement on /v1/webhooks/google-rtdn (RATE_LIMIT_WEBHOOK_PER_MIN = 1)
    const ipHeader = { 'CF-Connecting-IP': '203.0.113.77', 'Content-Type': 'application/json' }
    const firstWh = await callWorker(
      'https://sync.example.com/v1/webhooks/google-rtdn',
      { method: 'POST', headers: ipHeader, body: '{}' },
      rlEnv,
    )
    expect(firstWh.status).toBe(401)

    const secondWh = await callWorker(
      'https://sync.example.com/v1/webhooks/google-rtdn',
      { method: 'POST', headers: ipHeader, body: '{}' },
      rlEnv,
    )
    expect(secondWh.status).toBe(429)
  })
})
