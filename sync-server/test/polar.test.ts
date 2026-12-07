import { env } from 'cloudflare:test'
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest'
import { signHs256Jwt } from '../src/auth'
import worker from '../src/index'
import {
  getPolarApiBase,
  revokePolarSubscriptionById,
  signPolarWebhook,
  verifyPolarWebhookSignature,
} from '../src/polar'
import type { AccountInfo, Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env
const WEBHOOK_SECRET = 'polar_whs_test_secret_1234567890'
const POLAR_API_BASE = 'https://sandbox-api.polar.sh'
const POLAR_PRODUCT_ID = 'prod_rem_premium_yearly'

const POLAR_ENV: Env = {
  ...TEST_ENV,
  REQUIRE_SUBSCRIPTION: 'true',
  TRIAL_DAYS: '30',
  CLOUD_PRICE_DISPLAY: '$5/year',
  POLAR_ACCESS_TOKEN: 'polar_oat_test_token',
  POLAR_PRODUCT_ID,
  POLAR_WEBHOOK_SECRET: WEBHOOK_SECRET,
  POLAR_API_BASE,
}

async function createUser(userId: string, email: string): Promise<string> {
  const now = Date.now()
  await TEST_ENV.DB!.prepare(
    'INSERT OR IGNORE INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 1, ?3)',
  )
    .bind(userId, email, now)
    .run()
  await TEST_ENV.DB!.prepare(
    `INSERT OR IGNORE INTO auth_identities(provider, provider_sub, user_id, email, created_at)
     VALUES ('google', ?1, ?2, ?3, ?4)`,
  )
    .bind(`sub_${userId}`, userId, email, now)
    .run()

  const nowSec = Math.floor(now / 1000)
  return signHs256Jwt(
    { sub: userId, typ: 'access', iat: nowSec, exp: nowSec + 900 },
    TEST_ENV.JWT_SECRET!,
  )
}

function callWorker(url: string, init?: RequestInit, customEnv: Env = POLAR_ENV): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

async function sendSignedPolarWebhook(
  payload: Record<string, unknown>,
  opts: {
    webhookId?: string
    timestampSec?: number
    secret?: string
    signatureHeaderOverride?: string
    customEnv?: Env
  } = {},
): Promise<Response> {
  const rawBody = JSON.stringify(payload)
  const webhookId = opts.webhookId ?? `wh_${crypto.randomUUID()}`
  const timestampSec = opts.timestampSec ?? Math.floor(Date.now() / 1000)
  const timestampStr = String(timestampSec)
  const signature =
    opts.signatureHeaderOverride ??
    (await signPolarWebhook(opts.secret ?? WEBHOOK_SECRET, webhookId, timestampStr, rawBody))

  return callWorker(
    'https://sync.example.com/v1/webhooks/polar',
    {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'webhook-id': webhookId,
        'webhook-timestamp': timestampStr,
        'webhook-signature': signature,
      },
      body: rawBody,
    },
    opts.customEnv ?? POLAR_ENV,
  )
}

describe('Polar billing (checkout, portal, webhooks, and account deletion)', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('creates a Polar checkout session with user metadata, emits no-store, and rejects when Polar is unconfigured', async () => {
    const token = await createUser('usr_polar_chk', 'checkout@example.com')

    const unconfiguredEnv: Env = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
    }
    const unconfigured = await callWorker(
      'https://sync.example.com/v1/billing/polar/checkout',
      { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      unconfiguredEnv,
    )
    expect(unconfigured.status).toBe(503)
    expect(unconfigured.headers.get('Cache-Control')).toContain('no-store')
    expect(await unconfigured.json()).toMatchObject({ error: 'polar_not_configured' })

    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(JSON.stringify({ id: 'chk_123', url: 'https://sandbox.polar.sh/checkout/chk_123' }), {
        status: 201,
        headers: { 'Content-Type': 'application/json' },
      }),
    )

    const resp = await callWorker('https://sync.example.com/v1/billing/polar/checkout', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}` },
    })
    expect(resp.status).toBe(200)
    expect(resp.headers.get('Cache-Control')).toContain('no-store')
    expect(await resp.json()).toEqual({
      checkoutUrl: 'https://sandbox.polar.sh/checkout/chk_123',
    })

    expect(fetchSpy).toHaveBeenCalledTimes(1)
    const [calledUrl, calledInit] = fetchSpy.mock.calls[0]
    expect(calledUrl).toBe(`${POLAR_API_BASE}/v1/checkouts/`)
    expect(calledInit?.method).toBe('POST')
    const sentBody = JSON.parse(String(calledInit?.body))
    expect(sentBody).toEqual({
      products: [POLAR_PRODUCT_ID],
      external_customer_id: 'usr_polar_chk',
      customer_email: 'checkout@example.com',
      metadata: { user_id: 'usr_polar_chk' },
      success_url: 'https://sync.example.com/premium?billing=success',
    })
  })

  it('rejects non-https checkoutUrl/portalUrl and guards unsafe POLAR_API_BASE overrides', async () => {
    const token = await createUser('usr_polar_url_guard', 'urlguard@example.com')

    // getPolarApiBase rejects non-https URL unless ALLOW_UNSAFE_TEST_OVERRIDES='true'
    expect(
      getPolarApiBase({ ...POLAR_ENV, POLAR_API_BASE: 'http://169.254.169.254/latest' }),
    ).toBe('https://api.polar.sh')
    expect(
      getPolarApiBase({ ...POLAR_ENV, POLAR_API_BASE: 'javascript:alert(1)' }),
    ).toBe('https://api.polar.sh')
    expect(
      getPolarApiBase({
        ...POLAR_ENV,
        POLAR_API_BASE: 'http://127.0.0.1:8787/',
        ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
      }),
    ).toBe('http://127.0.0.1:8787')

    // Non-https checkoutUrl (http:// and javascript:) rejected with 502
    for (const badUrl of ['http://evil.example.com/pay', 'javascript:alert(1)', 'data:text/html,hi']) {
      vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
        new Response(JSON.stringify({ id: 'chk_bad', url: badUrl }), {
          status: 201,
          headers: { 'Content-Type': 'application/json' },
        }),
      )
      const resp = await callWorker('https://sync.example.com/v1/billing/polar/checkout', {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}` },
      })
      expect(resp.status).toBe(502)
      expect(await resp.json()).toMatchObject({ error: 'polar_checkout_failed' })
    }

    // Non-https portalUrl rejected with 502
    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'polar', 'cust_bad_portal', 'sub_bad_portal', ?2, 0, NULL, NULL, ?3)`,
    )
      .bind('usr_polar_url_guard', now + 30 * 86_400_000, now)
      .run()

    vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(JSON.stringify({ id: 'cs_bad', customer_portal_url: 'http://insecure.example.com/portal' }), {
        status: 201,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    const badPortal = await callWorker('https://sync.example.com/v1/billing/polar/portal', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}` },
    })
    expect(badPortal.status).toBe(502)
    expect(await badPortal.json()).toMatchObject({ error: 'polar_portal_failed' })
  })

  it('blocks Polar checkout for active Apple subscribers and allowlisted users', async () => {
    const appleToken = await createUser('usr_apple_sub', 'apple@example.com')
    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'apple', NULL, 'orig_tx_1', ?2, 0, NULL, 'orig_tx_1', ?3)`,
    )
      .bind('usr_apple_sub', now + 200 * 86_400_000, now)
      .run()

    const appleBlocked = await callWorker('https://sync.example.com/v1/billing/polar/checkout', {
      method: 'POST',
      headers: { Authorization: `Bearer ${appleToken}` },
    })
    expect(appleBlocked.status).toBe(409)
    expect(await appleBlocked.json()).toMatchObject({ error: 'already_subscribed_apple' })

    const allowlistToken = await createUser('usr_allowlisted_vip', 'vip@example.com')
    const allowlistBlocked = await callWorker(
      'https://sync.example.com/v1/billing/polar/checkout',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${allowlistToken}` },
      },
      { ...POLAR_ENV, ALLOWED_EMAILS: 'vip@example.com' },
    )
    expect(allowlistBlocked.status).toBe(409)
    expect(await allowlistBlocked.json()).toMatchObject({ error: 'already_subscribed' })
  })

  it('rejects invalid signatures, tampered bodies, stale timestamps, oversized bodies, and supports whsec_ base64 secrets', async () => {
    const payload = {
      type: 'subscription.active',
      data: { id: 'sub_bad', status: 'active', product_id: POLAR_PRODUCT_ID },
    }

    // Missing headers
    const missing = await callWorker('https://sync.example.com/v1/webhooks/polar', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    })
    expect(missing.status).toBe(401)
    expect(await missing.json()).toMatchObject({ error: 'missing_webhook_headers' })

    // Wrong signing secret
    const wrongSig = await sendSignedPolarWebhook(payload, { secret: 'polar_whs_wrong_secret' })
    expect(wrongSig.status).toBe(401)
    expect(await wrongSig.json()).toMatchObject({ error: 'invalid_webhook_signature' })

    // Stale timestamp (> 5 minutes old)
    const stale = await sendSignedPolarWebhook(payload, {
      timestampSec: Math.floor(Date.now() / 1000) - 600,
    })
    expect(stale.status).toBe(401)
    expect(await stale.json()).toMatchObject({ error: 'webhook_timestamp_out_of_range' })

    // Future timestamp (> 5 minutes ahead)
    const future = await sendSignedPolarWebhook(payload, {
      timestampSec: Math.floor(Date.now() / 1000) + 600,
    })
    expect(future.status).toBe(401)
    expect(await future.json()).toMatchObject({ error: 'webhook_timestamp_out_of_range' })

    // Oversized webhook body (> 256 KB) rejected with 413 before parsing/verification
    const hugeBody = JSON.stringify({ type: 'checkout.created', data: { pad: 'x'.repeat(270 * 1024) } })
    const hugeResp = await callWorker('https://sync.example.com/v1/webhooks/polar', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'webhook-id': 'wh_huge_1',
        'webhook-timestamp': String(Math.floor(Date.now() / 1000)),
        'webhook-signature': 'v1,dummy',
      },
      body: hugeBody,
    })
    expect(hugeResp.status).toBe(413)
    expect(await hugeResp.json()).toMatchObject({ error: 'payload_too_large' })

    // Standard Webhooks whsec_<base64> secret format verified against raw base64-decoded HMAC key bytes
    const rawKeyBytes = new Uint8Array([
      0xde, 0xad, 0xbe, 0xef, 0x01, 0x23, 0x45, 0x67,
      0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98,
    ])
    let bin = ''
    for (const b of rawKeyBytes) bin += String.fromCharCode(b)
    const whsecSecret = `whsec_${btoa(bin)}`
    const whsecEnv: Env = { ...POLAR_ENV, POLAR_WEBHOOK_SECRET: whsecSecret }
    const whsecBody = JSON.stringify({ type: 'checkout.created', data: { id: 'chk_whsec' } })
    const whsecId = 'wh_std_whsec_1'
    const whsecTs = String(Math.floor(Date.now() / 1000))
    const cryptoKey = await crypto.subtle.importKey(
      'raw',
      rawKeyBytes,
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['sign'],
    )
    const mac = new Uint8Array(
      await crypto.subtle.sign(
        'HMAC',
        cryptoKey,
        new TextEncoder().encode(`${whsecId}.${whsecTs}.${whsecBody}`),
      ),
    )
    let macBin = ''
    for (const b of mac) macBin += String.fromCharCode(b)
    const whsecResp = await callWorker(
      'https://sync.example.com/v1/webhooks/polar',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'webhook-id': whsecId,
          'webhook-timestamp': whsecTs,
          'webhook-signature': `v1,${btoa(macBin)}`,
        },
        body: whsecBody,
      },
      whsecEnv,
    )
    expect(whsecResp.status).toBe(200)
    expect(await whsecResp.json()).toEqual({ received: true, ignored: true })

    // Polar's real backend whsec_<base64> signing format (literal UTF-8 bytes of the full whsec_ string) also verifies!
    const polarLiteralWhId = 'wh_polar_literal_whsec_1'
    const literalKey = await crypto.subtle.importKey(
      'raw',
      new TextEncoder().encode(whsecSecret),
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['sign'],
    )
    const literalMac = new Uint8Array(
      await crypto.subtle.sign(
        'HMAC',
        literalKey,
        new TextEncoder().encode(`${polarLiteralWhId}.${whsecTs}.${whsecBody}`),
      ),
    )
    let litBin = ''
    for (const b of literalMac) litBin += String.fromCharCode(b)
    const polarLiteralResp = await callWorker(
      'https://sync.example.com/v1/webhooks/polar',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'webhook-id': polarLiteralWhId,
          'webhook-timestamp': whsecTs,
          'webhook-signature': `v1,${btoa(litBin)}`,
        },
        body: whsecBody,
      },
      whsecEnv,
    )
    expect(polarLiteralResp.status).toBe(200)
    expect(await polarLiteralResp.json()).toEqual({ received: true, ignored: true })

    // Signature candidate list capped at 10 entries (prevents CPU amplification)
    const capWhId = 'wh_sig_cap_1'
    const capTs = String(Math.floor(Date.now() / 1000))
    const capValidSig = await signPolarWebhook(WEBHOOK_SECRET, capWhId, capTs, whsecBody)
    const paddedHeader = `${Array.from({ length: 10 }, (_, i) => `v1,bad${i}==`).join(' ')} ${capValidSig}`
    const capResp = await callWorker('https://sync.example.com/v1/webhooks/polar', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'webhook-id': capWhId,
        'webhook-timestamp': capTs,
        'webhook-signature': paddedHeader,
      },
      body: whsecBody,
    })
    expect(capResp.status).toBe(401)
    expect(await capResp.json()).toMatchObject({ error: 'invalid_webhook_signature' })

    // Rotated multi-signature header containing an invalid v1 entry alongside a valid v1 entry succeeds
    const rawBody = JSON.stringify({ type: 'checkout.created', data: { id: 'chk_noop' } })
    const whId = 'wh_rotated_sig_1'
    const ts = String(Math.floor(Date.now() / 1000))
    const validSig = await signPolarWebhook(WEBHOOK_SECRET, whId, ts, rawBody)
    const rotatedResp = await callWorker('https://sync.example.com/v1/webhooks/polar', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'webhook-id': whId,
        'webhook-timestamp': ts,
        'webhook-signature': `v1,invalidbase64== ${validSig}`,
      },
      body: rawBody,
    })
    expect(rotatedResp.status).toBe(200)
    expect(await rotatedResp.json()).toEqual({ received: true, ignored: true })
  })

  it('enforces product_id validation, fail-closed unknown status mapping, and non-null current_period_end', async () => {
    const token = await createUser('usr_polar_strict', 'strict@example.com')
    const futureEnd = new Date(Date.now() + 365 * 86_400_000).toISOString()

    // 1. Mismatched product_id ignored
    const wrongProd = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_wrong_prod',
        product_id: 'prod_some_other_cheap_item',
        status: 'active',
        customer_id: 'cust_strict',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_strict' },
      },
    })
    expect(wrongProd.status).toBe(200)
    expect(await wrongProd.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'product_id_mismatch',
    })

    // 2. Missing product_id ignored when POLAR_PRODUCT_ID is configured
    const missingProd = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_no_prod',
        status: 'active',
        customer_id: 'cust_strict',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_strict' },
      },
    })
    expect(missingProd.status).toBe(200)
    expect(await missingProd.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'product_id_mismatch',
    })

    // 3. Null current_period_end on active subscription ignored (never grants perpetual access)
    const nullPeriod = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_null_end',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_strict',
        current_period_end: null,
        metadata: { user_id: 'usr_polar_strict' },
      },
    })
    expect(nullPeriod.status).toBe(200)
    expect(await nullPeriod.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'missing_period_end',
    })

    const acctBefore = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctBefore.syncEnabled).toBe(false)
    expect(acctBefore.entitlement.state).toBe('none')

    // 4. Nested data.product.id accepted for valid active subscription
    const nestedProd = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_nested_prod',
        product: { id: POLAR_PRODUCT_ID },
        status: 'active',
        customer_id: 'cust_strict',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_strict' },
      },
    })
    expect(nestedProd.status).toBe(200)
    expect(await nestedProd.json()).toEqual({ received: true })
    const acctActive = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctActive.entitlement).toMatchObject({ state: 'active', syncEnabled: true })

    // 5. Unknown/unrecognized status (e.g. 'paused') fails CLOSED to expired / syncEnabled=false
    const unknownStatus = await sendSignedPolarWebhook({
      type: 'subscription.updated',
      data: {
        id: 'sub_nested_prod',
        product_id: POLAR_PRODUCT_ID,
        status: 'paused',
        customer_id: 'cust_strict',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_strict' },
      },
    })
    expect(unknownStatus.status).toBe(200)
    const acctPaused = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctPaused.syncEnabled).toBe(false)
    expect(acctPaused.entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      provider: 'polar',
    })
  })

  it('handles full Polar subscription lifecycle, deduplicates retries, preserves trial_started_at, and opens portal', async () => {
    const token = await createUser('usr_polar_life', 'life@example.com')

    // User starts free trial first so trial_started_at is sticky
    const trialResp = await callWorker('https://sync.example.com/v1/trial/start', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}` },
    })
    expect(trialResp.status).toBe(200)

    const futureEnd = new Date(Date.now() + 365 * 86_400_000).toISOString()
    const futureEndMs = Date.parse(futureEnd)

    // 1. subscription.active activates Polar subscription
    const whId1 = 'wh_life_active_1'
    const activeEvent = {
      type: 'subscription.active',
      data: {
        id: 'sub_polar_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_polar_1',
        current_period_end: futureEnd,
        cancel_at_period_end: false,
        metadata: { user_id: 'usr_polar_life' },
        customer: { id: 'cust_polar_1', external_id: 'usr_polar_life' },
      },
    }
    const resp1 = await sendSignedPolarWebhook(activeEvent, { webhookId: whId1 })
    expect(resp1.status).toBe(200)
    expect(resp1.headers.get('Cache-Control')).toContain('no-store')
    expect(await resp1.json()).toEqual({ received: true })

    // Duplicate delivery with same webhook-id is idempotent
    const dupResp = await sendSignedPolarWebhook(activeEvent, { webhookId: whId1 })
    expect(dupResp.status).toBe(200)
    expect(await dupResp.json()).toEqual({ received: true, duplicate: true })

    const acctActive = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctActive.syncEnabled).toBe(true)
    expect(acctActive.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'polar',
      plan: 'premium_yearly',
      expiresAt: futureEndMs,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
      canSubscribePolar: false,
      canManageBilling: true,
    })

    // Portal session creation works for Polar customer and sets no-store
    const portalSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(
        JSON.stringify({
          id: 'cs_123',
          customer_portal_url: 'https://sandbox.polar.sh/portal/cs_123',
        }),
        { status: 201, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    const portalResp = await callWorker('https://sync.example.com/v1/billing/polar/portal', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}` },
    })
    expect(portalResp.status).toBe(200)
    expect(portalResp.headers.get('Cache-Control')).toContain('no-store')
    expect(await portalResp.json()).toEqual({
      portalUrl: 'https://sandbox.polar.sh/portal/cs_123',
    })
    expect(portalSpy).toHaveBeenCalledTimes(1)
    expect(JSON.parse(String(portalSpy.mock.calls[0][1]?.body))).toEqual({
      customer_id: 'cust_polar_1',
    })

    // 2. subscription.updated -> past_due (grace period still active while current_period_end > now)
    const pastDueResp = await sendSignedPolarWebhook({
      type: 'subscription.updated',
      data: {
        id: 'sub_polar_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'past_due',
        customer_id: 'cust_polar_1',
        current_period_end: futureEnd,
        cancel_at_period_end: false,
      },
    })
    expect(pastDueResp.status).toBe(200)

    const acctPastDue = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctPastDue.entitlement).toMatchObject({
      state: 'past_due',
      syncEnabled: true,
      provider: 'polar',
      canManageBilling: true,
    })

    // 3. subscription.canceled with cancel_at_period_end=true keeps access until period end
    const cancelResp = await sendSignedPolarWebhook({
      type: 'subscription.canceled',
      data: {
        id: 'sub_polar_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'canceled',
        customer_id: 'cust_polar_1',
        current_period_end: futureEnd,
        cancel_at_period_end: true,
        ended_at: null,
      },
    })
    expect(cancelResp.status).toBe(200)

    const acctCancelScheduled = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctCancelScheduled.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      cancelAtPeriodEnd: true,
      canManageBilling: true,
    })

    // 4. subscription.uncanceled clears cancel_at_period_end
    const uncancelResp = await sendSignedPolarWebhook({
      type: 'subscription.uncanceled',
      data: {
        id: 'sub_polar_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_polar_1',
        current_period_end: futureEnd,
        cancel_at_period_end: false,
      },
    })
    expect(uncancelResp.status).toBe(200)

    const acctUncanceled = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctUncanceled.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      cancelAtPeriodEnd: false,
    })

    // 5. subscription.revoked immediately pauses sync and preserves sticky trial_started_at
    const revokeResp = await sendSignedPolarWebhook({
      type: 'subscription.revoked',
      data: {
        id: 'sub_polar_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'canceled',
        customer_id: 'cust_polar_1',
        current_period_end: futureEnd,
        ended_at: new Date().toISOString(),
        cancel_at_period_end: true,
      },
    })
    expect(revokeResp.status).toBe(200)

    const acctRevoked = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${token}` },
      })
    ).json()) as AccountInfo
    expect(acctRevoked.syncEnabled).toBe(false)
    expect(acctRevoked.entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      provider: 'polar',
      canStartTrial: false,
      canSubscribePolar: true,
      canManageBilling: true,
    })

    // Sync endpoint now blocks with 402 state='expired'
    const blockedSync = await callWorker('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'd1', sinceSeq: 0, ops: [] }),
    })
    expect(blockedSync.status).toBe(402)
    expect(await blockedSync.json()).toMatchObject({
      error: 'subscription_required',
      state: 'expired',
    })
  })

  it('rejects portal request when user has no Polar customer and revokes Polar subscription on account delete', async () => {
    const noCustToken = await createUser('usr_no_polar', 'nopolar@example.com')
    const missingPortal = await callWorker('https://sync.example.com/v1/billing/polar/portal', {
      method: 'POST',
      headers: { Authorization: `Bearer ${noCustToken}` },
    })
    expect(missingPortal.status).toBe(404)
    expect(await missingPortal.json()).toMatchObject({ error: 'no_polar_customer' })

    const delToken = await createUser('usr_polar_delete', 'deletepolar@example.com')
    const futureEnd = new Date(Date.now() + 365 * 86_400_000).toISOString()
    await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_polar_del_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_polar_del_1',
        current_period_end: futureEnd,
        cancel_at_period_end: false,
        customer: { id: 'cust_polar_del_1', external_id: 'usr_polar_delete' },
      },
    })

    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(JSON.stringify({ id: 'sub_polar_del_1', status: 'canceled' }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )

    const delResp = await callWorker('https://sync.example.com/v1/account', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${delToken}` },
    })
    expect(delResp.status).toBe(200)
    expect(await delResp.json()).toEqual({ deleted: true })
    expect(fetchSpy).toHaveBeenCalledTimes(1)
    expect(fetchSpy.mock.calls[0][0]).toBe(`${POLAR_API_BASE}/v1/subscriptions/sub_polar_del_1`)
    expect(fetchSpy.mock.calls[0][1]?.method).toBe('DELETE')
  })

  it('serves Polar checkout and portal controls on /premium web page', async () => {
    const resp = await callWorker('https://sync.example.com/premium')
    expect(resp.status).toBe(200)
    const html = await resp.text()
    expect(html).toContain('id="btn-subscribe-polar"')
    expect(html).toContain('id="btn-manage-billing"')
    expect(html).toContain('/v1/billing/polar/checkout')
    expect(html).toContain('/v1/billing/polar/portal')
    expect(html).toContain("initialParams.get('billing') === 'success'")
  })

  it('hardens Polar API base allowlist, webhook config/secret checks, unverified checkout email, status mapping, identity resolution, and revokePolarSubscriptionById', async () => {
    // 1. getPolarApiBase allows only api.polar.sh & sandbox-api.polar.sh unless ALLOW_UNSAFE_TEST_OVERRIDES='true'
    expect(getPolarApiBase({ ...POLAR_ENV, POLAR_API_BASE: 'https://api.polar.sh/' })).toBe(
      'https://api.polar.sh',
    )
    expect(getPolarApiBase({ ...POLAR_ENV, POLAR_API_BASE: 'https://sandbox-api.polar.sh///' })).toBe(
      'https://sandbox-api.polar.sh',
    )
    expect(getPolarApiBase({ ...POLAR_ENV, POLAR_API_BASE: 'https://evil.example.com' })).toBe(
      'https://api.polar.sh',
    )
    expect(
      getPolarApiBase({
        ...POLAR_ENV,
        POLAR_API_BASE: 'https://custom-test.example.com/',
        ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
      }),
    ).toBe('https://custom-test.example.com')

    // 2. Empty webhook secret fails closed with missing_webhook_secret
    expect(await verifyPolarWebhookSignature('   ', new Headers(), '{}')).toEqual({
      ok: false,
      error: 'missing_webhook_secret',
    })

    // 3. handlePolarWebhook fails closed with 503 when POLAR_PRODUCT_ID is unset
    const noProductEnv: Env = { ...POLAR_ENV, POLAR_PRODUCT_ID: undefined }
    const noProdResp = await sendSignedPolarWebhook(
      {
        type: 'subscription.active',
        data: { id: 'sub_no_cfg', status: 'active' },
      },
      { customEnv: noProductEnv },
    )
    expect(noProdResp.status).toBe(503)
    expect(await noProdResp.json()).toMatchObject({ error: 'polar_webhook_not_configured' })

    // 4. Checkout omits customer_email when email_verified = 0 and sets AbortSignal
    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      'INSERT OR IGNORE INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 0, ?3)',
    )
      .bind('usr_polar_unver', 'unverified@example.com', now)
      .run()
    const nowSec = Math.floor(now / 1000)
    const unverToken = await signHs256Jwt(
      { sub: 'usr_polar_unver', typ: 'access', iat: nowSec, exp: nowSec + 900 },
      TEST_ENV.JWT_SECRET!,
    )
    const chkSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(JSON.stringify({ url: 'https://sandbox.polar.sh/checkout/chk_u' }), {
        status: 201,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    const unverChk = await callWorker('https://sync.example.com/v1/billing/polar/checkout', {
      method: 'POST',
      headers: { Authorization: `Bearer ${unverToken}` },
    })
    expect(unverChk.status).toBe(200)
    const sentUnverBody = JSON.parse(String(chkSpy.mock.calls[0][1]?.body))
    expect(sentUnverBody.customer_email).toBeUndefined()
    expect(chkSpy.mock.calls[0][1]?.signal).toBeInstanceOf(AbortSignal)

    // 5. Missing subscription id ignored
    const futureEnd = new Date(now + 365 * 86_400_000).toISOString()
    const missingSubId = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: '   ',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_unver' },
      },
    })
    expect(missingSubId.status).toBe(200)
    expect(await missingSubId.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'missing_subscription_id',
    })

    // 6. Conflicting customer.external_id vs metadata.user_id ignored as user_not_found
    const conflictA = await createUser('usr_polar_conf_a', 'confa@example.com')
    await createUser('usr_polar_conf_b', 'confb@example.com')
    const conflictResp = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_conflict_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        current_period_end: futureEnd,
        metadata: { user_id: 'usr_polar_conf_a' },
        customer: { id: 'cust_conf', external_id: 'usr_polar_conf_b' },
      },
    })
    expect(conflictResp.status).toBe(200)
    expect(await conflictResp.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'user_not_found',
    })

    // 7. subscription.canceled with status='canceled' and cancel_at_period_end=false (immediate cancel) -> canceled, NOT active
    //    and non-boolean cancel_at_period_end="false" is treated as false; future ended_at is clamped to nowMs
    const immResp = await sendSignedPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_imm_cancel',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_imm',
        current_period_end: futureEnd,
        cancel_at_period_end: 'false',
        customer: { id: 'cust_imm', external_id: 'usr_polar_conf_a' },
      },
    })
    expect(immResp.status).toBe(200)
    const immAcctBefore = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${conflictA}` },
      })
    ).json()) as AccountInfo
    expect(immAcctBefore.entitlement.cancelAtPeriodEnd).toBe(false)

    // Already-linked provider_subscription_id stays pinned to usr_polar_conf_a even if metadata later names usr_polar_conf_b
    const pinnedCancel = await sendSignedPolarWebhook({
      type: 'subscription.canceled',
      data: {
        id: 'sub_imm_cancel',
        product_id: POLAR_PRODUCT_ID,
        status: 'canceled',
        customer_id: 'cust_imm',
        current_period_end: futureEnd,
        cancel_at_period_end: false,
        ended_at: null,
        metadata: { user_id: 'usr_polar_conf_b' },
      },
    })
    expect(pinnedCancel.status).toBe(200)
    const immAcctAfter = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${conflictA}` },
      })
    ).json()) as AccountInfo
    expect(immAcctAfter.entitlement).toMatchObject({ state: 'expired', syncEnabled: false })
    expect(immAcctAfter.entitlement.expiresAt!).toBeLessThanOrEqual(Date.now() + 1000)

    // subscription.canceled with unknown status ('paused') -> canceled, never active
    const unknownCancelUser = await createUser('usr_polar_unk_cancel', 'unkcancel@example.com')
    await sendSignedPolarWebhook({
      type: 'subscription.canceled',
      data: {
        id: 'sub_unk_cancel',
        product_id: POLAR_PRODUCT_ID,
        status: 'paused',
        current_period_end: futureEnd,
        cancel_at_period_end: true,
        ended_at: new Date(now + 60 * 86_400_000).toISOString(),
        customer: { id: 'cust_unk', external_id: 'usr_polar_unk_cancel' },
      },
    })
    const unkCancelAcct = (await (
      await callWorker('https://sync.example.com/v1/account', {
        headers: { Authorization: `Bearer ${unknownCancelUser}` },
      })
    ).json()) as AccountInfo
    expect(unkCancelAcct.entitlement).toMatchObject({ state: 'expired', syncEnabled: false })
    expect(unkCancelAcct.entitlement.expiresAt!).toBeLessThanOrEqual(Date.now() + 1000)

    // 8. revokePolarSubscriptionById return semantics and error logging
    expect(await revokePolarSubscriptionById(POLAR_ENV, null)).toBe(true)
    expect(await revokePolarSubscriptionById({ ...POLAR_ENV, POLAR_ACCESS_TOKEN: '' }, 'sub_1')).toBe(
      true,
    )

    const errSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const revSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(new Response(null, { status: 204 }))
      .mockResolvedValueOnce(new Response('not found', { status: 404 }))
      .mockResolvedValueOnce(new Response('server err', { status: 500 }))
      .mockRejectedValueOnce(new Error('network down'))

    expect(await revokePolarSubscriptionById(POLAR_ENV, 'sub_ok')).toBe(true)
    expect(revSpy.mock.calls[0][1]?.signal).toBeInstanceOf(AbortSignal)
    expect(await revokePolarSubscriptionById(POLAR_ENV, 'sub_404')).toBe(true)
    expect(errSpy).not.toHaveBeenCalled()
    expect(await revokePolarSubscriptionById(POLAR_ENV, 'sub_500')).toBe(false)
    expect(await revokePolarSubscriptionById(POLAR_ENV, 'sub_err')).toBe(false)
    expect(errSpy).toHaveBeenCalledTimes(2)
  })
})
