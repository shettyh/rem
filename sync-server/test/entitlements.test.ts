import { env } from 'cloudflare:test'
import { beforeAll, describe, expect, it } from 'vitest'
import { signHs256Jwt } from '../src/auth'
import {
  checkSyncEntitlement,
  closeUserWebSocketsBestEffort,
  computeEmailTrialClaimHmac,
  computeTrialClaimHmac,
  handleStartTrial,
} from '../src/entitlements'
import worker from '../src/index'
import { isAllowedClientRedirectUri } from '../src/oauth'
import type { AccountInfo, Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env

async function createUser(
  userId: string,
  email: string,
  opts?: { emailVerified?: 0 | 1; provider?: 'google' | 'apple'; providerSub?: string },
): Promise<string> {
  const now = Date.now()
  const emailVerified = opts?.emailVerified ?? 1
  const provider = opts?.provider ?? 'google'
  const providerSub = opts?.providerSub ?? `sub_${userId}`
  await TEST_ENV.DB!.prepare(
    'INSERT OR IGNORE INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, ?3, ?4)',
  )
    .bind(userId, email, emailVerified, now)
    .run()
  await TEST_ENV.DB!.prepare(
    `INSERT OR IGNORE INTO auth_identities(provider, provider_sub, user_id, email, created_at)
     VALUES (?1, ?2, ?3, ?4, ?5)`,
  )
    .bind(provider, providerSub, userId, email, now)
    .run()

  const nowSec = Math.floor(now / 1000)
  return signHs256Jwt(
    { sub: userId, typ: 'access', iat: nowSec, exp: nowSec + 900 },
    TEST_ENV.JWT_SECRET!,
  )
}

function callWorker(url: string, init?: RequestInit, customEnv: Env = TEST_ENV): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

const GATED_ENV: Env = {
  ...TEST_ENV,
  REQUIRE_SUBSCRIPTION: 'true',
  TRIAL_DAYS: '30',
  CLOUD_PRICE_DISPLAY: '$5/year',
  TRIAL_HMAC_SECRET: 'test-trial-hmac-secret-0123456789',
}

describe('Unified entitlements and optional 30-day trial', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
  })

  it('transitions none -> trialing -> expired and enforces one trial per account', async () => {
    const token = await createUser('usr_trial_1', 'trial1@example.com')

    // Newly signed-in user starts in `none` without burning the trial.
    const initialResp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${token}` } },
      GATED_ENV,
    )
    expect(initialResp.status).toBe(200)
    const initial = (await initialResp.json()) as AccountInfo
    expect(initial.syncEnabled).toBe(false)
    expect(initial.entitlement).toMatchObject({
      state: 'none',
      syncEnabled: false,
      provider: null,
      plan: null,
      expiresAt: null,
      canStartTrial: true,
      trialDays: 30,
      priceDisplay: '$5/year',
      canSubscribePolar: false,
      canManageBilling: false,
    })

    // Sync returns 402 with structured `state: 'none'`.
    const blockedSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'd1', sinceSeq: 0, ops: [] }),
      },
      GATED_ENV,
    )
    expect(blockedSync.status).toBe(402)
    expect(await blockedSync.json()).toMatchObject({
      error: 'subscription_required',
      state: 'none',
    })

    // Opt-in trial start activates sync for 30 days.
    const startResp = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      GATED_ENV,
    )
    expect(startResp.status).toBe(200)
    expect(startResp.headers.get('Cache-Control')).toContain('no-store')
    const started = (await startResp.json()) as AccountInfo
    expect(started.syncEnabled).toBe(true)
    expect(started.entitlement).toMatchObject({
      state: 'trialing',
      syncEnabled: true,
      provider: 'trial',
      plan: 'trial_30d',
      canStartTrial: false,
    })
    expect(started.entitlement.expiresAt).toBeGreaterThan(Date.now() + 29 * 86_400_000)

    // Calling POST /v1/trial/start again while trialing is idempotent.
    const repeatResp = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      GATED_ENV,
    )
    expect(repeatResp.status).toBe(200)
    const repeated = (await repeatResp.json()) as AccountInfo
    expect(repeated.entitlement.expiresAt).toBe(started.entitlement.expiresAt)

    // Sync now succeeds.
    const okSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'd1', sinceSeq: 0, ops: [] }),
      },
      GATED_ENV,
    )
    expect(okSync.status).toBe(200)

    // Expire the trial in D1.
    await TEST_ENV.DB!.prepare(
      'UPDATE user_entitlements SET current_period_end = ?1 WHERE user_id = ?2',
    )
      .bind(Date.now() - 1000, 'usr_trial_1')
      .run()

    const expiredResp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${token}` } },
      GATED_ENV,
    )
    const expired = (await expiredResp.json()) as AccountInfo
    expect(expired.syncEnabled).toBe(false)
    expect(expired.entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      canStartTrial: false,
    })

    // Sync returns 402 with `state: 'expired'`.
    const expiredSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'd1', sinceSeq: 0, ops: [] }),
      },
      GATED_ENV,
    )
    expect(expiredSync.status).toBe(402)
    expect(await expiredSync.json()).toMatchObject({
      error: 'subscription_required',
      state: 'expired',
    })

    // Cannot start a second trial once trial_started_at is recorded.
    const secondTrial = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      GATED_ENV,
    )
    expect(secondTrial.status).toBe(409)
    expect(await secondTrial.json()).toMatchObject({ error: 'trial_already_used' })
  })

  it('prevents infinite trial resets across DELETE /v1/account + re-signup using persistent trial_claims HMAC', async () => {
    const sharedProviderSub = 'google-sub-persistent-trial-user'
    const token1 = await createUser('usr_trial_reset_1', 'resetter@example.com', {
      provider: 'google',
      providerSub: sharedProviderSub,
    })

    // Start trial on first account
    const start1 = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token1}` } },
      GATED_ENV,
    )
    expect(start1.status).toBe(200)

    // Delete first account
    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      { method: 'DELETE', headers: { Authorization: `Bearer ${token1}` } },
      GATED_ENV,
    )
    expect(delResp.status).toBe(200)

    // Re-sign up with the exact same OAuth identity under a brand-new userId
    const token2 = await createUser('usr_trial_reset_2', 'resetter@example.com', {
      provider: 'google',
      providerSub: sharedProviderSub,
    })

    // Account info reports canStartTrial: false
    const acct2 = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${token2}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(acct2.syncEnabled).toBe(false)
    expect(acct2.entitlement).toMatchObject({
      state: 'none',
      canStartTrial: false,
    })

    // POST /v1/trial/start MUST reject with 409 trial_already_used
    const start2 = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token2}` } },
      GATED_ENV,
    )
    expect(start2.status).toBe(409)
    expect(await start2.json()).toMatchObject({ error: 'trial_already_used' })
  })

  it('requires email_verified = 1 for ALLOWED_EMAILS and early_access entitlements', async () => {
    const unverifiedVipToken = await createUser('usr_unverified_vip', 'vip-check@example.com', {
      emailVerified: 0,
    })
    const verifiedVipToken = await createUser('usr_verified_vip', 'vip-check@example.com', {
      emailVerified: 1,
    })
    const allowlistEnv: Env = {
      ...GATED_ENV,
      ALLOWED_EMAILS: 'vip-check@example.com',
    }

    // Unverified user with allowlisted email MUST NOT receive allowlist access
    const unverifiedResp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${unverifiedVipToken}` } },
      allowlistEnv,
    )
    expect(unverifiedResp.status).toBe(200)
    const unverifiedAcc = (await unverifiedResp.json()) as AccountInfo
    expect(unverifiedAcc.syncEnabled).toBe(false)
    expect(unverifiedAcc.entitlement.state).toBe('none')

    // Verified user with allowlisted email DOES receive allowlist access
    const verifiedResp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${verifiedVipToken}` } },
      allowlistEnv,
    )
    expect(verifiedResp.status).toBe(200)
    const verifiedAcc = (await verifiedResp.json()) as AccountInfo
    expect(verifiedAcc.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'allowlist',
      plan: 'allowlist',
    })

    // Same check for approved early_access table rows
    await TEST_ENV.DB!.prepare(
      `INSERT OR REPLACE INTO early_access(email, status, created_at, updated_at)
       VALUES ('early-check@example.com', 'approved', ?1, ?1)`,
    )
      .bind(Date.now())
      .run()

    const unverifiedEarlyToken = await createUser(
      'usr_unverified_early',
      'early-check@example.com',
      { emailVerified: 0 },
    )
    const verifiedEarlyToken = await createUser('usr_verified_early', 'early-check@example.com', {
      emailVerified: 1,
    })

    const unverifiedEarly = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${unverifiedEarlyToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(unverifiedEarly.syncEnabled).toBe(false)
    expect(unverifiedEarly.entitlement.state).toBe('none')

    const verifiedEarly = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${verifiedEarlyToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(verifiedEarly.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'allowlist',
      plan: 'early_access',
    })
  })

  it('grants active access to ALLOWED_EMAILS and deletes user_entitlements on account deletion', async () => {
    const token = await createUser('usr_vip_1', 'vip@example.com')
    const allowlistEnv: Env = {
      ...GATED_ENV,
      ALLOWED_EMAILS: 'vip@example.com',
    }

    const resp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${token}` } },
      allowlistEnv,
    )
    expect(resp.status).toBe(200)
    const acc = (await resp.json()) as AccountInfo
    expect(acc.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'allowlist',
      plan: 'allowlist',
      expiresAt: null,
      canStartTrial: false,
      canSubscribePolar: false,
      canManageBilling: false,
    })

    // Deleting a user with a trial entitlement cleans up user_entitlements.
    const delToken = await createUser('usr_del_ent', 'delent@example.com')
    await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${delToken}` } },
      GATED_ENV,
    )
    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      { method: 'DELETE', headers: { Authorization: `Bearer ${delToken}` } },
      GATED_ENV,
    )
    expect(delResp.status).toBe(200)
    const remainingEntitlement = await TEST_ENV.DB!.prepare(
      'SELECT user_id FROM user_entitlements WHERE user_id = ?1',
    )
      .bind('usr_del_ent')
      .first()
    expect(remainingEntitlement).toBeNull()
  })

  it('blocks past_due and paid-provider subscribers from calling POST /v1/trial/start, rejects NULL paid expiresAt, and gates dev_token bypass', async () => {
    const now = Date.now()

    // 1. past_due Polar subscriber cannot overwrite row with POST /v1/trial/start
    const pastDueToken = await createUser('usr_past_due_no_trial', 'pastdue-notrial@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, updated_at
       ) VALUES ('usr_past_due_no_trial', 'past_due', 'premium_yearly', 'polar', 'cus_pd_1', 'sub_pd_1', ?1, 0, NULL, ?2)`,
    )
      .bind(now + 2 * 86_400_000, now)
      .run()

    const pastDueTrialResp = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${pastDueToken}` } },
      GATED_ENV,
    )
    expect(pastDueTrialResp.status).toBe(409)
    expect(await pastDueTrialResp.json()).toMatchObject({ error: 'trial_not_eligible' })

    // Verify Polar metadata was NOT clobbered
    const rowAfter = await TEST_ENV.DB!.prepare(
      'SELECT provider, status, provider_customer_id FROM user_entitlements WHERE user_id = ?1',
    )
      .bind('usr_past_due_no_trial')
      .first<{ provider: string; status: string; provider_customer_id: string }>()
    expect(rowAfter).toEqual({
      provider: 'polar',
      status: 'past_due',
      provider_customer_id: 'cus_pd_1',
    })

    // 2. Paid active row with current_period_end = NULL fails closed (never perpetual access)
    const nullExpiryToken = await createUser('usr_null_paid_exp', 'nullexp@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, updated_at
       ) VALUES ('usr_null_paid_exp', 'active', 'premium_yearly', 'polar', 'cus_null_1', 'sub_null_1', NULL, 0, NULL, ?1)`,
    )
      .bind(now)
      .run()

    const nullExpAcct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${nullExpiryToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(nullExpAcct.syncEnabled).toBe(false)
    expect(nullExpAcct.entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      provider: 'polar',
      canStartTrial: false,
    })

    // 3. dev_token does NOT bypass entitlement when REQUIRE_SUBSCRIPTION='true' unless ALLOW_DEV_AUTH_IN_PROD='true'
    const deniedDev = await checkSyncEntitlement(
      { ...GATED_ENV, DEV_AUTH_TOKEN: 'secret-dev-token' },
      'dev-user',
      'dev_token',
      now,
    )
    expect(deniedDev.syncEnabled).toBe(false)
    expect(deniedDev.entitlement.state).toBe('none')

    const allowedDev = await checkSyncEntitlement(
      { ...GATED_ENV, DEV_AUTH_TOKEN: 'secret-dev-token', ALLOW_DEV_AUTH_IN_PROD: 'true' },
      'dev-user',
      'dev_token',
      now,
    )
    expect(allowedDev.syncEnabled).toBe(true)
    expect(allowedDev.entitlement.state).toBe('self_hosted')
  })

  it('computes paid active/past_due flags and double-subscription guards accurately', async () => {
    const polarEnv: Env = {
      ...GATED_ENV,
      POLAR_ACCESS_TOKEN: 'polar_test_token',
      POLAR_PRODUCT_ID: 'prod_test_123',
    }
    const now = Date.now()

    const appleToken = await createUser('usr_apple_sub', 'apple-sub@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_subscription_id, current_period_end,
         cancel_at_period_end, original_transaction_id, updated_at
       ) VALUES ('usr_apple_sub', 'active', 'premium_yearly', 'apple', 'orig_tx_1', ?1, 0, 'orig_tx_1', ?2)`,
    )
      .bind(now + 30 * 86_400_000, now)
      .run()

    const appleAcc = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${appleToken}` } },
        polarEnv,
      )
    ).json()) as AccountInfo
    expect(appleAcc.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'apple',
      canSubscribePolar: false,
      canManageBilling: false,
    })

    const polarToken = await createUser('usr_polar_sub', 'polar-sub@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, updated_at
       ) VALUES ('usr_polar_sub', 'past_due', 'premium_yearly', 'polar', 'cus_123', 'sub_123', ?1, 1, ?2)`,
    )
      .bind(now + 3 * 86_400_000, now)
      .run()

    const polarPastDue = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${polarToken}` } },
        polarEnv,
      )
    ).json()) as AccountInfo
    expect(polarPastDue.entitlement).toMatchObject({
      state: 'past_due',
      syncEnabled: true,
      provider: 'polar',
      cancelAtPeriodEnd: true,
      canManageBilling: true,
    })

    // Once grace window passes, past_due pauses sync cleanly.
    await TEST_ENV.DB!.prepare(
      'UPDATE user_entitlements SET current_period_end = ?1 WHERE user_id = ?2',
    )
      .bind(now - 1000, 'usr_polar_sub')
      .run()

    const polarPastDueLapsed = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${polarToken}` } },
        polarEnv,
      )
    ).json()) as AccountInfo
    expect(polarPastDueLapsed.entitlement).toMatchObject({
      state: 'past_due',
      syncEnabled: false,
      provider: 'polar',
      canManageBilling: true,
    })
  })

  it('allows same-origin /premium and /cloud web PKCE redirect URIs while rejecting cross-origin URIs', () => {
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/premium', 'https://rem-sync.shettyh.fyi'),
    ).toBe(true)
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/premium/', 'https://rem-sync.shettyh.fyi'),
    ).toBe(true)
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/cloud', 'https://rem-sync.shettyh.fyi'),
    ).toBe(true)
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/cloud/', 'https://rem-sync.shettyh.fyi'),
    ).toBe(true)
    expect(
      isAllowedClientRedirectUri('https://evil.example.com/premium', 'https://rem-sync.shettyh.fyi'),
    ).toBe(false)
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/other', 'https://rem-sync.shettyh.fyi'),
    ).toBe(false)
    expect(
      isAllowedClientRedirectUri('https://rem-sync.shettyh.fyi/premium?x=1', 'https://rem-sync.shettyh.fyi'),
    ).toBe(false)
    expect(isAllowedClientRedirectUri('rem://auth/callback', 'https://rem-sync.shettyh.fyi')).toBe(true)
    expect(isAllowedClientRedirectUri('rem://auth/callback/', 'https://rem-sync.shettyh.fyi')).toBe(true)
    expect(
      isAllowedClientRedirectUri('http://127.0.0.1:41234/auth/callback', 'https://rem-sync.shettyh.fyi'),
    ).toBe(true)
  })

  it('domain-separates trial claim HMACs (keyed & unkeyed) and blocks cross-provider verified-email trial resets', async () => {
    const keyedEnv: Env = { ...GATED_ENV, TRIAL_HMAC_SECRET: 'hmac-secret-domain-test' }
    const unkeyedEnv: Env = { ...GATED_ENV, TRIAL_HMAC_SECRET: '', JWT_SECRET: '' }

    // Domain separation between provider:sub and email HMACs in both keyed & unkeyed branches
    const provKeyed = await computeTrialClaimHmac(keyedEnv, 'google', 'alice@example.com')
    const emailKeyed = await computeEmailTrialClaimHmac(keyedEnv, 'alice@example.com')
    expect(provKeyed).not.toBe(emailKeyed)
    expect(provKeyed).toMatch(/^[0-9a-f]{64}$/)

    const provUnkeyed = await computeTrialClaimHmac(unkeyedEnv, 'google', 'alice@example.com')
    const emailUnkeyed = await computeEmailTrialClaimHmac(unkeyedEnv, 'alice@example.com')
    expect(provUnkeyed).not.toBe(emailUnkeyed)
    expect(provUnkeyed).not.toBe(provKeyed)

    // NFC + trim + lowercase normalization matches decomposed vs precomposed unicode emails
    const nfcHash = await computeEmailTrialClaimHmac(keyedEnv, '  Caf\u00e9@Example.COM ')
    const nfdHash = await computeEmailTrialClaimHmac(keyedEnv, 'cafe\u0301@example.com')
    expect(nfcHash).toBe(nfdHash)

    // Google verified user starts trial
    const googleToken = await createUser('usr_xprov_google', 'shared-trial@example.com', {
      emailVerified: 1,
      provider: 'google',
      providerSub: 'goog-sub-xprov-1',
    })
    const gStart = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${googleToken}` } },
      GATED_ENV,
    )
    expect(gStart.status).toBe(200)

    // Distinct Apple user with SAME verified email (mixed case) is blocked from a second trial
    const appleToken = await createUser('usr_xprov_apple', 'SHARED-TRIAL@example.com', {
      emailVerified: 1,
      provider: 'apple',
      providerSub: 'apple-sub-xprov-1',
    })
    const appleAcct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${appleToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(appleAcct.entitlement.canStartTrial).toBe(false)

    const aStart = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${appleToken}` } },
      GATED_ENV,
    )
    expect(aStart.status).toBe(409)
    expect(await aStart.json()).toMatchObject({ error: 'trial_already_used' })

    // Unverified user with the same email does NOT collide on verified-email HMAC
    const unverifiedToken = await createUser('usr_xprov_unverified', 'shared-trial@example.com', {
      emailVerified: 0,
      provider: 'apple',
      providerSub: 'apple-sub-xprov-unverified',
    })
    const unverifiedAcct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${unverifiedToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(unverifiedAcct.entitlement.canStartTrial).toBe(true)
  })

  it('rejects pre-0004 expired provider=trial rows (NULL trial_started_at), protects complimentary grants from race, and rethrows transient D1 errors', async () => {
    const now = Date.now()

    // 1. Pre-0004 expired provider='trial' with trial_started_at = NULL
    const legacyTrialToken = await createUser('usr_legacy_trial_null', 'legacy-trial@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, current_period_end, cancel_at_period_end, trial_started_at, updated_at
       ) VALUES ('usr_legacy_trial_null', 'canceled', 'trial_30d', 'trial', ?1, 0, NULL, ?1)`,
    )
      .bind(now - 86_400_000)
      .run()

    const legacyAcct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${legacyTrialToken}` } },
        GATED_ENV,
      )
    ).json()) as AccountInfo
    expect(legacyAcct.entitlement).toMatchObject({ state: 'expired', canStartTrial: false })

    const legacyStart = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${legacyTrialToken}` } },
      GATED_ENV,
    )
    expect(legacyStart.status).toBe(409)
    expect(await legacyStart.json()).toMatchObject({ error: 'trial_already_used' })

    // 2. Concurrent complimentary grant inserted right before db.batch is NOT downgraded and leaves no orphan trial_claims
    const compUserId = 'usr_comp_race'
    await createUser(compUserId, 'comp-race@example.com', {
      provider: 'google',
      providerSub: 'sub_comp_race_1',
    })
    const realDb = TEST_ENV.DB!
    let injectedGrant = false
    const racingDb = new Proxy(realDb, {
      get(target, prop, receiver) {
        if (prop === 'batch') {
          return async (stmts: D1PreparedStatement[]) => {
            if (!injectedGrant) {
              injectedGrant = true
              await realDb
                .prepare(
                  `INSERT INTO user_entitlements(
                     user_id, status, plan, provider, current_period_end, cancel_at_period_end, trial_started_at, updated_at
                   ) VALUES (?1, 'active', 'vip_manual', NULL, NULL, 0, NULL, ?2)`,
                )
                .bind(compUserId, now)
                .run()
            }
            return target.batch(stmts)
          }
        }
        const val = Reflect.get(target, prop, receiver)
        return typeof val === 'function' ? val.bind(target) : val
      },
    })
    const raceResp = await handleStartTrial({ ...GATED_ENV, DB: racingDb }, compUserId, 'jwt', now)
    expect(raceResp.status).toBe(200)
    const raceBody = (await raceResp.json()) as AccountInfo
    expect(raceBody.entitlement).toMatchObject({ state: 'active', plan: 'vip_manual', expiresAt: null })

    const compClaimHmac = await computeTrialClaimHmac(GATED_ENV, 'google', 'sub_comp_race_1')
    const orphanClaim = await realDb
      .prepare('SELECT identity_hmac FROM trial_claims WHERE identity_hmac = ?1')
      .bind(compClaimHmac)
      .first()
    expect(orphanClaim).toBeNull()

    // 3. Transient D1 errors in fetchEntitlementRow are rethrown (not silently swallowed as state='none')
    const brokenDb = new Proxy(realDb, {
      get(target, prop, receiver) {
        if (prop === 'prepare') {
          return (sql: string) => {
            if (sql.includes('FROM user_entitlements')) {
              return {
                bind: () => ({
                  first: async () => {
                    throw new Error('D1_ERROR: transient network timeout')
                  },
                }),
              }
            }
            return target.prepare(sql)
          }
        }
        const val = Reflect.get(target, prop, receiver)
        return typeof val === 'function' ? val.bind(target) : val
      },
    })
    await expect(
      checkSyncEntitlement({ ...GATED_ENV, DB: brokenDb }, 'usr_trial_1', 'jwt', now),
    ).rejects.toThrow('transient network timeout')

    // 4. closeUserWebSocketsBestEffort forwards optional familyId when supplied
    const closeCalls: Array<[string | undefined, string | undefined]> = []
    const mockNs = {
      idFromName: (id: string) => id,
      get: () => ({
        closeWebSockets: async (reason?: string, familyId?: string) => {
          closeCalls.push([reason, familyId])
          return 1
        },
      }),
    } as unknown as Env['USER_SYNC']
    await closeUserWebSocketsBestEffort({ ...GATED_ENV, USER_SYNC: mockNs }, 'usr_1', 'logout', 'fam_42')
    await closeUserWebSocketsBestEffort({ ...GATED_ENV, USER_SYNC: mockNs }, 'usr_1', 'entitlement_revoked')
    expect(closeCalls).toEqual([
      ['logout', 'fam_42'],
      ['entitlement_revoked', undefined],
    ])
  })

  it('applies migration 0008 hardening tables, indexes, and empty-string original_transaction_id exclusion', async () => {
    const tables = await TEST_ENV.DB!.prepare(
      `SELECT name FROM sqlite_master WHERE type = 'table'
       AND name IN ('revoked_apple_transaction_ids', 'pending_account_deletions')`,
    ).all<{ name: string }>()
    expect(tables.results.map((r) => r.name).sort()).toEqual([
      'pending_account_deletions',
      'revoked_apple_transaction_ids',
    ])

    const indexes = await TEST_ENV.DB!.prepare(
      `SELECT name FROM sqlite_master WHERE type = 'index'
       AND name IN (
         'idx_user_entitlements_orig_tx_unique',
         'idx_user_entitlements_provider_customer',
         'idx_user_entitlements_provider_sub',
         'idx_billing_events_processed_at',
         'idx_pending_account_deletions_next_retry'
       )`,
    ).all<{ name: string }>()
    expect(indexes.results.map((r) => r.name).sort()).toEqual([
      'idx_billing_events_processed_at',
      'idx_pending_account_deletions_next_retry',
      'idx_user_entitlements_orig_tx_unique',
      'idx_user_entitlements_provider_customer',
      'idx_user_entitlements_provider_sub',
    ])

    // Multiple rows with empty-string original_transaction_id do NOT collide under the tightened partial unique index
    await createUser('usr_empty_tx_1', 'empty1@example.com')
    await createUser('usr_empty_tx_2', 'empty2@example.com')
    const now = Date.now()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, original_transaction_id, updated_at)
       VALUES ('usr_empty_tx_1', 'canceled', 'premium_yearly', 'apple', '', ?1)`,
    )
      .bind(now)
      .run()
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, original_transaction_id, updated_at)
       VALUES ('usr_empty_tx_2', 'canceled', 'premium_yearly', 'apple', '', ?1)`,
    )
      .bind(now)
      .run()
  })
})
