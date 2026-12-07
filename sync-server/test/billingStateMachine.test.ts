import { env } from 'cloudflare:test'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import {
  OID_APPLE_APP_STORE_LEAF,
  OID_APPLE_WWDR_INTERMEDIATE,
  deriveAppleAppAccountToken,
} from '../src/appleBilling'
import { encodeBase64Url, sha256HexBytes, signHs256Jwt } from '../src/auth'
import worker from '../src/index'
import { signPolarWebhook } from '../src/polar'
import type { AccountInfo, Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env
const TEXT_ENCODER = new TextEncoder()
const DAY_MS = 86_400_000
const WEBHOOK_SECRET = 'polar_whs_state_machine_secret_0123456789'
const POLAR_PRODUCT_ID = 'prod_polar_test'

// Deterministic xorshift32 PRNG for reproducible permutation tests.
function makeRng(seed: number): () => number {
  let state = seed >>> 0
  return () => {
    state ^= state << 13
    state ^= state >>> 17
    state ^= state << 5
    return (state >>> 0) / 0x100000000
  }
}

function shuffleDeterministic<T>(items: readonly T[], rng: () => number): T[] {
  const copy = [...items]
  for (let i = copy.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1))
    const tmp = copy[i]
    copy[i] = copy[j]
    copy[j] = tmp
  }
  return copy
}

// ─── Minimal ASN.1 DER X.509 Test Fixture Builder (Real WebCrypto ECDSA) ─────

function encodeBase64Std(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary)
}

function concatBytes(...chunks: Uint8Array[]): Uint8Array {
  const total = chunks.reduce((sum, c) => sum + c.byteLength, 0)
  const out = new Uint8Array(total)
  let offset = 0
  for (const c of chunks) {
    out.set(c, offset)
    offset += c.byteLength
  }
  return out
}

function derLength(len: number): Uint8Array {
  if (len < 0x80) return new Uint8Array([len])
  const bytes: number[] = []
  let rem = len
  while (rem > 0) {
    bytes.unshift(rem & 0xff)
    rem >>= 8
  }
  return new Uint8Array([0x80 | bytes.length, ...bytes])
}

function derTlv(tag: number, content: Uint8Array): Uint8Array {
  return concatBytes(new Uint8Array([tag]), derLength(content.byteLength), content)
}

function derSeq(...items: Uint8Array[]): Uint8Array {
  return derTlv(0x30, concatBytes(...items))
}

function derSet(...items: Uint8Array[]): Uint8Array {
  return derTlv(0x31, concatBytes(...items))
}

function derInt(value: Uint8Array): Uint8Array {
  let start = 0
  while (start < value.byteLength - 1 && value[start] === 0x00) start += 1
  let body = value.subarray(start)
  if ((body[0] & 0x80) !== 0) body = concatBytes(new Uint8Array([0x00]), body)
  return derTlv(0x02, body)
}

function derOid(oid: string): Uint8Array {
  const parts = oid.split('.').map((p) => Number.parseInt(p, 10))
  const out: number[] = [parts[0] * 40 + parts[1]]
  for (let i = 2; i < parts.length; i++) {
    let val = parts[i]
    const stack: number[] = [val & 0x7f]
    val = Math.floor(val / 128)
    while (val > 0) {
      stack.unshift((val & 0x7f) | 0x80)
      val = Math.floor(val / 128)
    }
    out.push(...stack)
  }
  return derTlv(0x06, new Uint8Array(out))
}

function derBitString(bytes: Uint8Array): Uint8Array {
  return derTlv(0x03, concatBytes(new Uint8Array([0x00]), bytes))
}

function derGeneralizedTime(ms: number): Uint8Array {
  const d = new Date(ms)
  const pad = (n: number, len = 2) => String(n).padStart(len, '0')
  const str =
    `${pad(d.getUTCFullYear(), 4)}${pad(d.getUTCMonth() + 1)}${pad(d.getUTCDate())}` +
    `${pad(d.getUTCHours())}${pad(d.getUTCMinutes())}${pad(d.getUTCSeconds())}Z`
  return derTlv(0x18, TEXT_ENCODER.encode(str))
}

function derCnName(commonName: string): Uint8Array {
  const atv = derSeq(derOid('2.5.4.3'), derTlv(0x0c, TEXT_ENCODER.encode(commonName)))
  return derSeq(derSet(atv))
}

function p1363ToDerEcdsa(rawSig: Uint8Array): Uint8Array {
  const half = rawSig.byteLength / 2
  return derSeq(derInt(rawSig.subarray(0, half)), derInt(rawSig.subarray(half)))
}

function derKeyUsageExtension(bits: { digitalSignature?: boolean; keyCertSign?: boolean; cRLSign?: boolean }): Uint8Array {
  let byte0 = 0
  if (bits.digitalSignature) byte0 |= 0x80
  if (bits.keyCertSign) byte0 |= 0x04
  if (bits.cRLSign) byte0 |= 0x02
  return derSeq(
    derOid('2.5.29.15'),
    derTlv(0x01, new Uint8Array([0xff])),
    derTlv(0x04, derBitString(new Uint8Array([byte0]))),
  )
}

function derMarkerExtension(oid: string): Uint8Array {
  return derSeq(derOid(oid), derTlv(0x04, new Uint8Array([0x05, 0x00])))
}

async function generateTestCert(params: {
  subjectCn: string
  issuerCn: string
  subjectPublicKey: CryptoKey
  issuerPrivateKey: CryptoKey
  issuerCurve: 'P-256' | 'P-384'
  isCa: boolean
  extraExtensionOids?: string[]
  notBeforeMs: number
  notAfterMs: number
  serial: number
}): Promise<Uint8Array> {
  const sigOid = params.issuerCurve === 'P-384' ? '1.2.840.10045.4.3.3' : '1.2.840.10045.4.3.2'
  const hash = params.issuerCurve === 'P-384' ? 'SHA-384' : 'SHA-256'
  const sigAlg = derSeq(derOid(sigOid))
  const spki = new Uint8Array(
    (await crypto.subtle.exportKey('spki', params.subjectPublicKey)) as ArrayBuffer,
  )
  const bcValue = params.isCa ? derSeq(derTlv(0x01, new Uint8Array([0xff]))) : derSeq()
  const bcExt = derSeq(
    derOid('2.5.29.19'),
    derTlv(0x01, new Uint8Array([0xff])),
    derTlv(0x04, bcValue),
  )
  const kuExt = derKeyUsageExtension(
    params.isCa ? { keyCertSign: true, cRLSign: true } : { digitalSignature: true },
  )
  const extItems = [bcExt, kuExt, ...(params.extraExtensionOids ?? []).map(derMarkerExtension)]
  const extensions = derTlv(0xa3, derSeq(...extItems))
  const tbs = derSeq(
    derTlv(0xa0, derInt(new Uint8Array([0x02]))),
    derInt(new Uint8Array([params.serial])),
    sigAlg,
    derCnName(params.issuerCn),
    derSeq(derGeneralizedTime(params.notBeforeMs), derGeneralizedTime(params.notAfterMs)),
    derCnName(params.subjectCn),
    spki,
    extensions,
  )
  const rawSig = new Uint8Array(
    await crypto.subtle.sign({ name: 'ECDSA', hash }, params.issuerPrivateKey, tbs),
  )
  return derSeq(tbs, sigAlg, derBitString(p1363ToDerEcdsa(rawSig)))
}

interface TestApplePki {
  rootDerB64: string
  intermediateDerB64: string
  leafDerB64: string
  leafPrivateKey: CryptoKey
}

async function createTestPki(): Promise<TestApplePki> {
  const now = Date.now()
  const rootKeyPair = (await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-384' },
    true,
    ['sign', 'verify'],
  )) as CryptoKeyPair
  const intermediateKeyPair = (await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' },
    true,
    ['sign', 'verify'],
  )) as CryptoKeyPair
  const leafKeyPair = (await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' },
    true,
    ['sign', 'verify'],
  )) as CryptoKeyPair

  const rootDer = await generateTestCert({
    subjectCn: 'Test Apple Root CA - G3',
    issuerCn: 'Test Apple Root CA - G3',
    subjectPublicKey: rootKeyPair.publicKey,
    issuerPrivateKey: rootKeyPair.privateKey,
    issuerCurve: 'P-384',
    isCa: true,
    notBeforeMs: now - 365 * DAY_MS,
    notAfterMs: now + 3650 * DAY_MS,
    serial: 1,
  })
  const intermediateDer = await generateTestCert({
    subjectCn: 'Test Apple WWDR CA - G6',
    issuerCn: 'Test Apple Root CA - G3',
    subjectPublicKey: intermediateKeyPair.publicKey,
    issuerPrivateKey: rootKeyPair.privateKey,
    issuerCurve: 'P-384',
    isCa: true,
    extraExtensionOids: [OID_APPLE_WWDR_INTERMEDIATE],
    notBeforeMs: now - 365 * DAY_MS,
    notAfterMs: now + 1825 * DAY_MS,
    serial: 2,
  })
  const leafDer = await generateTestCert({
    subjectCn: 'Test Apple StoreKit Leaf',
    issuerCn: 'Test Apple WWDR CA - G6',
    subjectPublicKey: leafKeyPair.publicKey,
    issuerPrivateKey: intermediateKeyPair.privateKey,
    issuerCurve: 'P-256',
    isCa: false,
    extraExtensionOids: [OID_APPLE_APP_STORE_LEAF],
    notBeforeMs: now - 30 * DAY_MS,
    notAfterMs: now + 365 * DAY_MS,
    serial: 3,
  })

  return {
    rootDerB64: encodeBase64Std(rootDer),
    intermediateDerB64: encodeBase64Std(intermediateDer),
    leafDerB64: encodeBase64Std(leafDer),
    leafPrivateKey: leafKeyPair.privateKey,
  }
}

async function signTestAppleJws(pki: TestApplePki, payload: Record<string, unknown>): Promise<string> {
  const x5c = [pki.leafDerB64, pki.intermediateDerB64, pki.rootDerB64]
  const headerB64 = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify({ alg: 'ES256', x5c })))
  const payloadB64 = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify(payload)))
  const signingInput = TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`)
  const sig = new Uint8Array(
    await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, pki.leafPrivateKey, signingInput),
  )
  return `${headerB64}.${payloadB64}.${encodeBase64Url(sig)}`
}

// ─── D1 & Worker Helpers ─────────────────────────────────────────────────────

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

function makeReversibleUserId(tag: number): string {
  const bytes = new Uint8Array(16)
  bytes[0] = 0x52
  bytes[1] = 0x45
  bytes[2] = 0x4d
  bytes[14] = (tag >> 8) & 0xff
  bytes[15] = tag & 0xff
  return `usr_${encodeBase64Url(bytes)}`
}

function callWorker(url: string, init: RequestInit | undefined, customEnv: Env): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

describe('Billing & entitlement state-machine hardening', () => {
  let pki: TestApplePki
  let billingEnv: Env

  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
    pki = await createTestPki()
    billingEnv = {
      ...TEST_ENV,
      REQUIRE_SUBSCRIPTION: 'true',
      TRIAL_DAYS: '30',
      CLOUD_PRICE_DISPLAY: '$5/year',
      POLAR_ACCESS_TOKEN: 'polar_oat_test',
      POLAR_PRODUCT_ID,
      POLAR_WEBHOOK_SECRET: WEBHOOK_SECRET,
      POLAR_API_BASE: 'https://sandbox-api.polar.sh',
      APPLE_BUNDLE_ID: 'com.shettyh.rem',
      APPLE_PRODUCT_ID: 'com.shettyh.rem.premium.yearly',
      APPLE_ENVIRONMENT: 'Production,Sandbox',
      APPLE_ROOT_CA_DER_B64: pki.rootDerB64,
      ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
      RATE_LIMIT_WEBHOOK_PER_MIN: '1000',
      RATE_LIMIT_SYNC_PER_MIN: '1000',
    }
  })

  async function sendPolarWebhook(
    payload: Record<string, unknown>,
    opts: { webhookId?: string; timestampSec?: number; customEnv?: Env } = {},
  ): Promise<Response> {
    const rawBody = JSON.stringify(payload)
    const webhookId = opts.webhookId ?? `wh_${crypto.randomUUID()}`
    const timestampSec = opts.timestampSec ?? Math.floor(Date.now() / 1000)
    const timestampStr = String(timestampSec)
    const signature = await signPolarWebhook(WEBHOOK_SECRET, webhookId, timestampStr, rawBody)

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
      opts.customEnv ?? billingEnv,
    )
  }

  async function sendAppleWebhook(params: {
    notificationType: string
    subtype?: string
    notificationUUID?: string
    signedDate: number
    originalTransactionId: string
    appAccountToken: string
    expiresDate: number
    revocationDate?: number
    renewal?: Record<string, unknown>
    customEnv?: Env
    signedTransactionOverride?: string
  }): Promise<Response> {
    const signedTransactionInfo =
      params.signedTransactionOverride ??
      (await signTestAppleJws(pki, {
        transactionId: `tx_${crypto.randomUUID()}`,
        originalTransactionId: params.originalTransactionId,
        bundleId: 'com.shettyh.rem',
        productId: 'com.shettyh.rem.premium.yearly',
        environment: 'Production',
        appAccountToken: params.appAccountToken,
        purchaseDate: params.signedDate,
        expiresDate: params.expiresDate,
        revocationDate: params.revocationDate,
        signedDate: params.signedDate,
      }))

    const signedRenewalInfo = params.renewal
      ? await signTestAppleJws(pki, {
          originalTransactionId: params.originalTransactionId,
          productId: 'com.shettyh.rem.premium.yearly',
          environment: 'Production',
          signedDate: params.signedDate,
          ...params.renewal,
        })
      : undefined

    const signedPayload = await signTestAppleJws(pki, {
      notificationType: params.notificationType,
      subtype: params.subtype,
      notificationUUID: params.notificationUUID ?? crypto.randomUUID(),
      version: '2.0',
      signedDate: params.signedDate,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo,
        signedRenewalInfo,
      },
    })

    return callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload }),
      },
      params.customEnv ?? billingEnv,
    )
  }

  async function fetchAccount(token: string, customEnv = billingEnv): Promise<AccountInfo> {
    const resp = await callWorker(
      'https://sync.example.com/v1/account',
      { headers: { Authorization: `Bearer ${token}` } },
      customEnv,
    )
    expect(resp.status).toBe(200)
    return (await resp.json()) as AccountInfo
  }

  it('rejects stale/out-of-order and superseded Polar webhooks without downgrading active access', async () => {
    const userId = 'usr_polar_ooo'
    const token = await createUser(userId, 'polar-ooo@example.com')
    const nowSec = Math.floor(Date.now() / 1000)
    const nowMs = nowSec * 1000
    const period1End = new Date(nowMs + 180 * DAY_MS).toISOString()
    const period2End = new Date(nowMs + 545 * DAY_MS).toISOString()

    // Start trial first to verify trial_started_at remains sticky across all events.
    const trialResp = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      billingEnv,
    )
    expect(trialResp.status).toBe(200)

    // Newer active subscription sub_new arrives first (period 2, newer timestamp).
    const activeResp = await sendPolarWebhook(
      {
        type: 'subscription.active',
        data: {
          id: 'sub_new',
          product_id: POLAR_PRODUCT_ID,
          status: 'active',
          customer_id: 'cust_ooo',
          current_period_end: period2End,
          modified_at: new Date(nowMs).toISOString(),
          cancel_at_period_end: false,
          metadata: { user_id: userId },
        },
      },
      { timestampSec: nowSec },
    )
    expect(activeResp.status).toBe(200)

    // 1. Delayed past_due / cancel-at-period-end / revoked for superseded subscription sub_old is ignored.
    for (const staleSubEvent of [
      { type: 'subscription.updated', status: 'past_due', cancel_at_period_end: false },
      { type: 'subscription.canceled', status: 'canceled', cancel_at_period_end: true, ended_at: null },
      {
        type: 'subscription.revoked',
        status: 'canceled',
        cancel_at_period_end: true,
        ended_at: new Date(nowMs - 5000).toISOString(),
      },
    ]) {
      const resp = await sendPolarWebhook(
        {
          type: staleSubEvent.type,
          data: {
            id: 'sub_old',
            product_id: POLAR_PRODUCT_ID,
            status: staleSubEvent.status,
            customer_id: 'cust_ooo',
            current_period_end: period1End,
            cancel_at_period_end: staleSubEvent.cancel_at_period_end,
            ended_at: staleSubEvent.ended_at,
            metadata: { user_id: userId },
          },
        },
        { timestampSec: nowSec },
      )
      expect(resp.status).toBe(200)
      expect(await resp.json()).toEqual({
        received: true,
        ignored: true,
        reason: 'superseded_subscription',
      })
    }

    // 2. Older-timestamp downgrade on same subscription sub_new is ignored.
    const olderTsPastDue = await sendPolarWebhook(
      {
        type: 'subscription.updated',
        data: {
          id: 'sub_new',
          product_id: POLAR_PRODUCT_ID,
          status: 'past_due',
          customer_id: 'cust_ooo',
          current_period_end: period2End,
          modified_at: new Date(nowMs - 30_000).toISOString(),
          metadata: { user_id: userId },
        },
      },
      { timestampSec: nowSec - 30 },
    )
    expect(olderTsPastDue.status).toBe(200)
    expect(await olderTsPastDue.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'stale_event',
    })

    // 3. Older-period past_due on same subscription sub_new (even with equal timestamp) is ignored.
    const olderPeriodPastDue = await sendPolarWebhook(
      {
        type: 'subscription.updated',
        data: {
          id: 'sub_new',
          product_id: POLAR_PRODUCT_ID,
          status: 'past_due',
          customer_id: 'cust_ooo',
          current_period_end: period1End,
          modified_at: new Date(nowMs).toISOString(),
          metadata: { user_id: userId },
        },
      },
      { timestampSec: nowSec },
    )
    expect(olderPeriodPastDue.status).toBe(200)
    expect(await olderPeriodPastDue.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'stale_event',
    })

    // Subscription stays active with period 2 expiry and sticky trial_started_at.
    const acct = await fetchAccount(token)
    expect(acct.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'polar',
      expiresAt: Date.parse(period2End),
      canStartTrial: false,
    })

    // 4. Legitimate newer revocation succeeds, and an older active webhook cannot resurrect it.
    const revokeResp = await sendPolarWebhook(
      {
        type: 'subscription.revoked',
        data: {
          id: 'sub_new',
          product_id: POLAR_PRODUCT_ID,
          status: 'canceled',
          customer_id: 'cust_ooo',
          current_period_end: period2End,
          ended_at: new Date(nowMs + 5000).toISOString(),
          modified_at: new Date(nowMs + 5000).toISOString(),
          metadata: { user_id: userId },
        },
      },
      { timestampSec: nowSec + 5 },
    )
    expect(revokeResp.status).toBe(200)
    expect((await fetchAccount(token)).entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      canStartTrial: false,
    })

    const staleResurrect = await sendPolarWebhook(
      {
        type: 'subscription.active',
        data: {
          id: 'sub_new',
          product_id: POLAR_PRODUCT_ID,
          status: 'active',
          customer_id: 'cust_ooo',
          current_period_end: period2End,
          modified_at: new Date(nowMs - 10_000).toISOString(),
          metadata: { user_id: userId },
        },
      },
      { timestampSec: nowSec - 10 },
    )
    expect(staleResurrect.status).toBe(200)
    expect(await staleResurrect.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'stale_event',
    })
    expect((await fetchAccount(token)).entitlement.state).toBe('expired')
  })

  it('converges deterministically across seeded out-of-order Polar and Apple webhook permutations', async () => {
    const rng = makeRng(0x5eed1234)
    const baseSec = Math.floor(Date.now() / 1000) - 60
    const baseMs = baseSec * 1000

    // Test 6 shuffled Polar sequences: latest event (t=30s) is active renewal -> must end active.
    for (let trial = 0; trial < 6; trial++) {
      const userId = `usr_perm_polar_${trial}`
      const token = await createUser(userId, `perm-polar-${trial}@example.com`)
      await callWorker(
        'https://sync.example.com/v1/trial/start',
        { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
        billingEnv,
      )

      const timeline = [
        {
          ts: baseSec,
          body: {
            type: 'subscription.created',
            data: {
              id: `sub_perm_${trial}`,
              product_id: POLAR_PRODUCT_ID,
              status: 'active',
              customer_id: `cust_perm_${trial}`,
              current_period_end: new Date(baseMs + 30 * DAY_MS).toISOString(),
              modified_at: new Date(baseMs).toISOString(),
              metadata: { user_id: userId },
            },
          },
        },
        {
          ts: baseSec + 10,
          body: {
            type: 'subscription.updated',
            data: {
              id: `sub_perm_${trial}`,
              product_id: POLAR_PRODUCT_ID,
              status: 'past_due',
              customer_id: `cust_perm_${trial}`,
              current_period_end: new Date(baseMs + 30 * DAY_MS).toISOString(),
              modified_at: new Date(baseMs + 10_000).toISOString(),
              metadata: { user_id: userId },
            },
          },
        },
        {
          ts: baseSec + 20,
          body: {
            type: 'subscription.canceled',
            data: {
              id: `sub_perm_${trial}`,
              product_id: POLAR_PRODUCT_ID,
              status: 'canceled',
              customer_id: `cust_perm_${trial}`,
              current_period_end: new Date(baseMs + 30 * DAY_MS).toISOString(),
              ended_at: new Date(baseMs + 20_000).toISOString(),
              modified_at: new Date(baseMs + 20_000).toISOString(),
              cancel_at_period_end: true,
              metadata: { user_id: userId },
            },
          },
        },
        {
          ts: baseSec + 30,
          body: {
            type: 'subscription.active',
            data: {
              id: `sub_perm_${trial}`,
              product_id: POLAR_PRODUCT_ID,
              status: 'active',
              customer_id: `cust_perm_${trial}`,
              current_period_end: new Date(baseMs + 365 * DAY_MS).toISOString(),
              modified_at: new Date(baseMs + 30_000).toISOString(),
              cancel_at_period_end: false,
              metadata: { user_id: userId },
            },
          },
        },
      ]

      const shuffled = shuffleDeterministic(timeline, rng)
      for (const ev of shuffled) {
        const resp = await sendPolarWebhook(ev.body, { timestampSec: ev.ts })
        expect(resp.status).toBe(200)
      }

      const acct = await fetchAccount(token)
      expect(acct.entitlement).toMatchObject({
        state: 'active',
        syncEnabled: true,
        provider: 'polar',
        expiresAt: baseMs + 365 * DAY_MS,
        canStartTrial: false,
      })
    }

    // Test 6 shuffled Apple ASN v2 sequences: latest event (t=30s) is DID_RENEW -> must end active.
    for (let trial = 0; trial < 6; trial++) {
      const userId = makeReversibleUserId(100 + trial)
      const token = await createUser(userId, `perm-apple-${trial}@example.com`)
      const appAccountToken = await deriveAppleAppAccountToken(userId)
      const origTx = `orig_perm_${trial}`

      const events = [
        {
          notificationType: 'SUBSCRIBED',
          signedDate: baseMs,
          expiresDate: baseMs + 30 * DAY_MS,
          renewal: { autoRenewStatus: 1 },
        },
        {
          notificationType: 'DID_FAIL_TO_RENEW',
          subtype: 'GRACE_PERIOD',
          signedDate: baseMs + 10_000,
          expiresDate: baseMs + 30 * DAY_MS,
          renewal: { autoRenewStatus: 1, gracePeriodExpiresDate: baseMs + 35 * DAY_MS },
        },
        {
          notificationType: 'EXPIRED',
          subtype: 'BILLING_RETRY',
          signedDate: baseMs + 20_000,
          expiresDate: baseMs + 30 * DAY_MS,
          renewal: { autoRenewStatus: 0 },
        },
        {
          notificationType: 'DID_RENEW',
          subtype: 'BILLING_RECOVERY',
          signedDate: baseMs + 30_000,
          expiresDate: baseMs + 395 * DAY_MS,
          renewal: { autoRenewStatus: 1 },
        },
      ]

      for (const ev of shuffleDeterministic(events, rng)) {
        const resp = await sendAppleWebhook({
          notificationType: ev.notificationType,
          subtype: ev.subtype,
          signedDate: ev.signedDate,
          originalTransactionId: origTx,
          appAccountToken,
          expiresDate: ev.expiresDate,
          renewal: ev.renewal,
        })
        expect(resp.status).toBe(200)
      }

      const acct = await fetchAccount(token)
      expect(acct.entitlement).toMatchObject({
        state: 'active',
        syncEnabled: true,
        provider: 'apple',
        expiresAt: baseMs + 395 * DAY_MS,
      })
    }
  })

  it('rejects stale/superseded Apple webhooks and guards active subscriptions across providers (downgrade AND non-downgrade clobbering)', async () => {
    const now = Date.now()
    const futureEnd = now + 300 * DAY_MS

    // A. Apple active user protected against Polar past_due, canceled, AND unsolicited subscription.active clobber.
    const appleUserId = makeReversibleUserId(201)
    const appleToken = await createUser(appleUserId, 'cross-apple@example.com')
    const appleAccountUuid = await deriveAppleAppAccountToken(appleUserId)

    const subResp = await sendAppleWebhook({
      notificationType: 'SUBSCRIBED',
      signedDate: now,
      originalTransactionId: 'orig_curr_apple',
      appAccountToken: appleAccountUuid,
      expiresDate: futureEnd,
      renewal: { autoRenewStatus: 1 },
    })
    expect(subResp.status).toBe(200)

    // Superseded Apple originalTransactionId downgrades (past_due and cancel-at-period-end) are ignored.
    const oldTxFail = await sendAppleWebhook({
      notificationType: 'DID_FAIL_TO_RENEW',
      signedDate: now + 1000,
      originalTransactionId: 'orig_old_apple',
      appAccountToken: appleAccountUuid,
      expiresDate: now - 1000,
    })
    expect(oldTxFail.status).toBe(200)
    expect(await oldTxFail.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'superseded_transaction',
    })

    const oldTxCancelAtEnd = await sendAppleWebhook({
      notificationType: 'DID_CHANGE_RENEWAL_STATUS',
      subtype: 'AUTO_RENEW_DISABLED',
      signedDate: now + 1000,
      originalTransactionId: 'orig_old_apple',
      appAccountToken: appleAccountUuid,
      expiresDate: now + 30 * DAY_MS,
      renewal: { autoRenewStatus: 0 },
    })
    expect(oldTxCancelAtEnd.status).toBe(200)
    expect(await oldTxCancelAtEnd.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'superseded_transaction',
    })

    // Prior-period REFUND with older signedDate is ignored as stale (while still persisting revocation watermark).
    const staleRefund = await sendAppleWebhook({
      notificationType: 'REFUND',
      signedDate: now - 5000,
      originalTransactionId: 'orig_curr_apple',
      appAccountToken: appleAccountUuid,
      expiresDate: futureEnd - 30 * DAY_MS,
      revocationDate: now - 5000,
    })
    expect(staleRefund.status).toBe(200)
    expect(await staleRefund.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'stale_event',
    })
    const staleRevRow = await TEST_ENV.DB!.prepare(
      'SELECT revoked_at, reason FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
    )
      .bind('orig_curr_apple')
      .first<{ revoked_at: number; reason: string }>()
    expect(staleRevRow).toEqual({ revoked_at: now - 5000, reason: 'REFUND' })
    const staleRevIdCount = await TEST_ENV.DB!.prepare(
      'SELECT COUNT(*) AS cnt FROM revoked_apple_transaction_ids WHERE original_transaction_id = ?1',
    )
      .bind('orig_curr_apple')
      .first<{ cnt: number }>()
    expect(staleRevIdCount?.cnt).toBe(1)

    // Polar past_due, cancel-at-period-end, AND non-downgrade subscription.active must NOT overwrite active Apple subscription.
    const polarPastDue = await sendPolarWebhook({
      type: 'subscription.updated',
      data: {
        id: 'sub_old_polar',
        product_id: POLAR_PRODUCT_ID,
        status: 'past_due',
        customer_id: 'cust_old_polar',
        current_period_end: new Date(now + 10 * DAY_MS).toISOString(),
        metadata: { user_id: appleUserId },
      },
    })
    expect(polarPastDue.status).toBe(200)
    expect(await polarPastDue.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_apple_subscription',
    })

    const polarCancelAtPeriodEnd = await sendPolarWebhook({
      type: 'subscription.canceled',
      data: {
        id: 'sub_old_polar',
        product_id: POLAR_PRODUCT_ID,
        status: 'canceled',
        customer_id: 'cust_old_polar',
        current_period_end: new Date(now + 10 * DAY_MS).toISOString(),
        cancel_at_period_end: true,
        ended_at: null,
        metadata: { user_id: appleUserId },
      },
    })
    expect(polarCancelAtPeriodEnd.status).toBe(200)
    expect(await polarCancelAtPeriodEnd.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_apple_subscription',
    })

    const polarActiveClobber = await sendPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_unsolicited_polar',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_unsolicited_polar',
        current_period_end: new Date(now + 365 * DAY_MS).toISOString(),
        metadata: { user_id: appleUserId },
      },
    })
    expect(polarActiveClobber.status).toBe(200)
    expect(await polarActiveClobber.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_apple_subscription',
    })

    expect((await fetchAccount(appleToken)).entitlement).toMatchObject({
      state: 'active',
      provider: 'apple',
      syncEnabled: true,
      cancelAtPeriodEnd: false,
      expiresAt: futureEnd,
    })

    // B. Polar active user protected against Apple past_due, cancel-at-period-end, EXPIRED, AND unsolicited SUBSCRIBED clobber.
    const polarUserId = makeReversibleUserId(202)
    const polarToken = await createUser(polarUserId, 'cross-polar@example.com')
    const polarUuid = await deriveAppleAppAccountToken(polarUserId)

    const polarActive = await sendPolarWebhook({
      type: 'subscription.active',
      data: {
        id: 'sub_curr_polar',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_curr_polar',
        current_period_end: new Date(futureEnd).toISOString(),
        metadata: { user_id: polarUserId },
      },
    })
    expect(polarActive.status).toBe(200)

    for (const notifType of ['DID_FAIL_TO_RENEW', 'GRACE_PERIOD_EXPIRED', 'EXPIRED', 'SUBSCRIBED']) {
      const resp = await sendAppleWebhook({
        notificationType: notifType,
        signedDate: now + 1000,
        originalTransactionId: `orig_cross_apple_${notifType}`,
        appAccountToken: polarUuid,
        expiresDate: notifType === 'SUBSCRIBED' ? now + 365 * DAY_MS : now - 1000,
      })
      expect(resp.status).toBe(200)
      expect(await resp.json()).toEqual({
        received: true,
        ignored: true,
        reason: 'active_polar_subscription',
      })
    }

    const appleCancelAtPeriodEnd = await sendAppleWebhook({
      notificationType: 'DID_CHANGE_RENEWAL_STATUS',
      subtype: 'AUTO_RENEW_DISABLED',
      signedDate: now + 1000,
      originalTransactionId: 'orig_stale_cross_apple',
      appAccountToken: polarUuid,
      expiresDate: now + 20 * DAY_MS,
      renewal: { autoRenewStatus: 0 },
    })
    expect(appleCancelAtPeriodEnd.status).toBe(200)
    expect(await appleCancelAtPeriodEnd.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_polar_subscription',
    })

    expect((await fetchAccount(polarToken)).entitlement).toMatchObject({
      state: 'active',
      provider: 'polar',
      syncEnabled: true,
      cancelAtPeriodEnd: false,
      expiresAt: futureEnd,
      canManageBilling: true,
    })
  })

  it('commits billing_events atomically with user_entitlements so failed writes retry cleanly', async () => {
    const now = Date.now()
    const futureEnd = now + 365 * DAY_MS

    function makeFailOnceBatchDb(realDb: D1Database): D1Database {
      let failNextBatch = true
      return new Proxy(realDb, {
        get(target, prop, receiver) {
          if (prop === 'batch') {
            return async (statements: D1PreparedStatement[]) => {
              if (failNextBatch) {
                failNextBatch = false
                throw new Error('simulated transient D1 batch failure')
              }
              return target.batch(statements)
            }
          }
          const val = Reflect.get(target, prop, receiver)
          return typeof val === 'function' ? val.bind(target) : val
        },
      })
    }

    // 1. Polar webhook atomic retry after batch failure
    const polarUser = 'usr_atomic_polar'
    const polarToken = await createUser(polarUser, 'atomic-polar@example.com')
    const polarWhId = 'wh_atomic_retry_1'
    const polarPayload = {
      type: 'subscription.active',
      data: {
        id: 'sub_atomic_1',
        product_id: POLAR_PRODUCT_ID,
        status: 'active',
        customer_id: 'cust_atomic_1',
        current_period_end: new Date(futureEnd).toISOString(),
        metadata: { user_id: polarUser },
      },
    }
    const flakyPolarEnv: Env = { ...billingEnv, DB: makeFailOnceBatchDb(TEST_ENV.DB!) }

    // Top-level fetch error boundary catches unhandled D1 error and returns 500 (no 1101 crash).
    const polarFailResp = await sendPolarWebhook(polarPayload, {
      webhookId: polarWhId,
      customEnv: flakyPolarEnv,
    })
    expect(polarFailResp.status).toBe(500)

    // billing_events must NOT have recorded the failed webhook.
    const polarEventAfterFail = await TEST_ENV.DB!.prepare(
      `SELECT event_id FROM billing_events WHERE provider = 'polar' AND event_id = ?1`,
    )
      .bind(polarWhId)
      .first()
    expect(polarEventAfterFail).toBeNull()

    // Retry with identical webhookId now succeeds and activates entitlement.
    const polarRetry = await sendPolarWebhook(polarPayload, {
      webhookId: polarWhId,
      customEnv: flakyPolarEnv,
    })
    expect(polarRetry.status).toBe(200)
    expect(await polarRetry.json()).toEqual({ received: true })
    expect((await fetchAccount(polarToken)).entitlement.state).toBe('active')

    // Subsequent duplicate delivery returns duplicate: true.
    const polarDup = await sendPolarWebhook(polarPayload, {
      webhookId: polarWhId,
      customEnv: flakyPolarEnv,
    })
    expect(polarDup.status).toBe(200)
    expect(await polarDup.json()).toEqual({ received: true, duplicate: true })

    // 2. Apple webhook atomic retry after batch failure + bad inner JWS never poisons billing_events
    const appleUser = makeReversibleUserId(301)
    const appleToken = await createUser(appleUser, 'atomic-apple@example.com')
    const appleUuid = await deriveAppleAppAccountToken(appleUser)
    const notifUuid = 'notif_atomic_retry_1'

    // First send an invalid inner signedTransactionInfo with this UUID -> 401 and NOT recorded.
    const badInner = await sendAppleWebhook({
      notificationType: 'SUBSCRIBED',
      notificationUUID: notifUuid,
      signedDate: now,
      originalTransactionId: 'orig_atomic_1',
      appAccountToken: appleUuid,
      expiresDate: futureEnd,
      signedTransactionOverride: 'not.a.validjws',
    })
    expect(badInner.status).toBe(401)
    const appleEventAfterBadInner = await TEST_ENV.DB!.prepare(
      `SELECT event_id FROM billing_events WHERE provider = 'apple' AND event_id = ?1`,
    )
      .bind(notifUuid)
      .first()
    expect(appleEventAfterBadInner).toBeNull()

    // Now simulate transient D1 batch failure on valid webhook -> 500, no billing_events row.
    const flakyAppleEnv: Env = { ...billingEnv, DB: makeFailOnceBatchDb(TEST_ENV.DB!) }
    const appleFailResp = await sendAppleWebhook({
      notificationType: 'SUBSCRIBED',
      notificationUUID: notifUuid,
      signedDate: now,
      originalTransactionId: 'orig_atomic_1',
      appAccountToken: appleUuid,
      expiresDate: futureEnd,
      customEnv: flakyAppleEnv,
    })
    expect(appleFailResp.status).toBe(500)

    const appleEventAfterFail = await TEST_ENV.DB!.prepare(
      `SELECT event_id FROM billing_events WHERE provider = 'apple' AND event_id = ?1`,
    )
      .bind(notifUuid)
      .first()
    expect(appleEventAfterFail).toBeNull()

    // Retry with identical notificationUUID succeeds and activates entitlement.
    const appleRetry = await sendAppleWebhook({
      notificationType: 'SUBSCRIBED',
      notificationUUID: notifUuid,
      signedDate: now,
      originalTransactionId: 'orig_atomic_1',
      appAccountToken: appleUuid,
      expiresDate: futureEnd,
      customEnv: flakyAppleEnv,
    })
    expect(appleRetry.status).toBe(200)
    expect(await appleRetry.json()).toEqual({ received: true })
    expect((await fetchAccount(appleToken)).entitlement).toMatchObject({
      state: 'active',
      provider: 'apple',
    })
  })

  it('rejects stale JWTs after DELETE /v1/account across account, trial, billing, sync, and asset routes', async () => {
    const userId = 'usr_deleted_ghost'
    const token = await createUser(userId, 'ghost@example.com')

    // Start trial and write an op + asset before deleting the account.
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/trial/start',
          { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
          billingEnv,
        )
      ).status,
    ).toBe(200)

    const assetBytes = TEXT_ENCODER.encode('ghost-asset-payload')
    const assetHash = await sha256HexBytes(assetBytes)
    expect(
      (
        await callWorker(
          `https://sync.example.com/v1/assets/${assetHash}`,
          {
            method: 'PUT',
            headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'image/png' },
            body: assetBytes,
          },
          billingEnv,
        )
      ).status,
    ).toBe(200)

    // Delete account.
    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      { method: 'DELETE', headers: { Authorization: `Bearer ${token}` } },
      billingEnv,
    )
    expect(delResp.status).toBe(200)

    const polarFetchSpy = vi.spyOn(globalThis, 'fetch')
    const selfHostedEnv: Env = { ...billingEnv, REQUIRE_SUBSCRIPTION: 'false' }

    const calls: Array<{ name: string; env: Env; url: string; init: RequestInit }> = [
      {
        name: 'GET /v1/account',
        env: billingEnv,
        url: 'https://sync.example.com/v1/account',
        init: { headers: { Authorization: `Bearer ${token}` } },
      },
      {
        name: 'POST /v1/trial/start',
        env: billingEnv,
        url: 'https://sync.example.com/v1/trial/start',
        init: { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      },
      {
        name: 'POST /v1/billing/polar/checkout',
        env: billingEnv,
        url: 'https://sync.example.com/v1/billing/polar/checkout',
        init: { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      },
      {
        name: 'POST /v1/billing/polar/portal',
        env: billingEnv,
        url: 'https://sync.example.com/v1/billing/polar/portal',
        init: { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      },
      {
        name: 'POST /v1/billing/apple/verify',
        env: billingEnv,
        url: 'https://sync.example.com/v1/billing/apple/verify',
        init: {
          method: 'POST',
          headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ signedTransactionInfo: 'a.b.c' }),
        },
      },
      {
        name: 'POST /v1/sync (self-hosted mode)',
        env: selfHostedEnv,
        url: 'https://sync.example.com/v1/sync',
        init: {
          method: 'POST',
          headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            deviceId: 'dev-ghost',
            sinceSeq: 0,
            ops: [
              {
                opId: 'ghost-op-1',
                payload: { type: 'deckUpsert', id: 'd1', hlc: '0000000001000-0000-aaaaaaaa' },
              },
            ],
          }),
        },
      },
      {
        name: 'POST /v1/assets/missing (self-hosted mode)',
        env: selfHostedEnv,
        url: 'https://sync.example.com/v1/assets/missing',
        init: {
          method: 'POST',
          headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ hashes: [assetHash] }),
        },
      },
      {
        name: 'PUT /v1/assets/:hash (self-hosted mode)',
        env: selfHostedEnv,
        url: `https://sync.example.com/v1/assets/${assetHash}`,
        init: {
          method: 'PUT',
          headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'image/png' },
          body: assetBytes,
        },
      },
    ]

    for (const c of calls) {
      const resp = await callWorker(c.url, c.init, c.env)
      expect(resp.status, `${c.name} should return 401`).toBe(401)
      expect(await resp.json(), `${c.name} error`).toEqual({ error: 'account_not_found' })
    }

    // Polar external checkout/portal API was never invoked, and no orphan R2/DO data was recreated.
    expect(polarFetchSpy).not.toHaveBeenCalled()
    expect(await TEST_ENV.ASSETS.get(`users/${userId}/assets/${assetHash}`)).toBeNull()
    const doStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(userId))
    const doCheck = await doStub.sync({ deviceId: 'dev-check', sinceSeq: 0, ops: [] }, userId)
    expect(doCheck).toEqual({
      status: 'ok',
      response: {
        latestSeq: 0,
        hasMore: false,
        ackedOpIds: [],
        ops: [],
      },
    })
  })

  it('closes active Durable Object WebSockets when Polar revokes or Apple refunds an entitlement', async () => {
    const now = Date.now()
    const futureEnd = now + 365 * DAY_MS

    // 1. Polar subscription.revoked closes open WS
    const polarUser = 'usr_ws_revoke_polar'
    const polarToken = await createUser(polarUser, 'ws-polar@example.com')
    expect(
      (
        await sendPolarWebhook({
          type: 'subscription.active',
          data: {
            id: 'sub_ws_polar',
            product_id: POLAR_PRODUCT_ID,
            status: 'active',
            customer_id: 'cust_ws_polar',
            current_period_end: new Date(futureEnd).toISOString(),
            metadata: { user_id: polarUser },
          },
        })
      ).status,
    ).toBe(200)

    const wsResp = await callWorker(
      'https://sync.example.com/v1/sync/ws',
      {
        headers: {
          Authorization: `Bearer ${polarToken}`,
          Upgrade: 'websocket',
          'X-Rem-Device-Id': 'dev-ws-polar',
        },
      },
      billingEnv,
    )
    expect(wsResp.status).toBe(101)
    const ws = wsResp.webSocket!
    ws.accept()
    const closedPromise = new Promise<{ code: number; reason: string }>((resolve) => {
      ws.addEventListener('close', (ev) => resolve({ code: ev.code, reason: ev.reason }))
    })

    const revokeResp = await sendPolarWebhook({
      type: 'subscription.revoked',
      data: {
        id: 'sub_ws_polar',
        product_id: POLAR_PRODUCT_ID,
        status: 'canceled',
        customer_id: 'cust_ws_polar',
        current_period_end: new Date(futureEnd).toISOString(),
        ended_at: new Date(now + 1000).toISOString(),
        modified_at: new Date(now + 1000).toISOString(),
        metadata: { user_id: polarUser },
      },
    })
    expect(revokeResp.status).toBe(200)

    const closed = await closedPromise
    expect(closed.code).toBe(4002)
    expect(closed.reason).toBe('entitlement_revoked')

    // 2. Apple REFUND closes open WS
    const appleUser = makeReversibleUserId(401)
    const appleToken = await createUser(appleUser, 'ws-apple@example.com')
    const appleUuid = await deriveAppleAppAccountToken(appleUser)
    expect(
      (
        await sendAppleWebhook({
          notificationType: 'SUBSCRIBED',
          signedDate: now,
          originalTransactionId: 'orig_ws_apple',
          appAccountToken: appleUuid,
          expiresDate: futureEnd,
        })
      ).status,
    ).toBe(200)

    const appleWsResp = await callWorker(
      'https://sync.example.com/v1/sync/ws',
      {
        headers: {
          Authorization: `Bearer ${appleToken}`,
          Upgrade: 'websocket',
          'X-Rem-Device-Id': 'dev-ws-apple',
        },
      },
      billingEnv,
    )
    expect(appleWsResp.status).toBe(101)
    const appleWs = appleWsResp.webSocket!
    appleWs.accept()
    const appleClosedPromise = new Promise<{ code: number; reason: string }>((resolve) => {
      appleWs.addEventListener('close', (ev) => resolve({ code: ev.code, reason: ev.reason }))
    })

    const appleRefundResp = await sendAppleWebhook({
      notificationType: 'REFUND',
      signedDate: now + 1000,
      originalTransactionId: 'orig_ws_apple',
      appAccountToken: appleUuid,
      expiresDate: futureEnd,
      revocationDate: now + 1000,
    })
    expect(appleRefundResp.status).toBe(200)

    const appleClosed = await appleClosedPromise
    expect(appleClosed.code).toBe(4002)
    expect(appleClosed.reason).toBe('entitlement_revoked')
  })

  it('applies skewed same-period Apple REFUND and Polar subscription.revoked, blocks same-second Polar resurrection, protects trials/grace/complimentary grants, and clears original_transaction_id on apple->polar transition', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const now = nowSec * 1000
    const futureEnd = now + 365 * DAY_MS

    // 1. Apple same-period REFUND arriving AFTER a slightly newer DID_CHANGE_RENEWAL_STATUS MUST still revoke!
    const skewAppleUser = makeReversibleUserId(501)
    const skewAppleToken = await createUser(skewAppleUser, 'skew-apple@example.com')
    const skewAppleUuid = await deriveAppleAppAccountToken(skewAppleUser)
    expect(
      (
        await sendAppleWebhook({
          notificationType: 'SUBSCRIBED',
          signedDate: now - 10_000,
          originalTransactionId: 'orig_skew_apple',
          appAccountToken: skewAppleUuid,
          expiresDate: futureEnd,
        })
      ).status,
    ).toBe(200)
    expect(
      (
        await sendAppleWebhook({
          notificationType: 'DID_CHANGE_RENEWAL_STATUS',
          subtype: 'AUTO_RENEW_DISABLED',
          signedDate: now,
          originalTransactionId: 'orig_skew_apple',
          appAccountToken: skewAppleUuid,
          expiresDate: futureEnd,
          renewal: { autoRenewStatus: 0 },
        })
      ).status,
    ).toBe(200)

    const skewedRefund = await sendAppleWebhook({
      notificationType: 'REFUND',
      signedDate: now - 2_000,
      originalTransactionId: 'orig_skew_apple',
      appAccountToken: skewAppleUuid,
      expiresDate: futureEnd,
      revocationDate: now - 2_000,
    })
    expect(skewedRefund.status).toBe(200)
    expect(await skewedRefund.json()).toEqual({ received: true })
    expect((await fetchAccount(skewAppleToken)).entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      provider: 'apple',
    })

    // Older REVOKE must not overwrite reason of a newer revocation watermark
    const olderWatermarkRevoke = await sendAppleWebhook({
      notificationType: 'REVOKE',
      signedDate: now - 8_000,
      originalTransactionId: 'orig_skew_apple',
      appAccountToken: skewAppleUuid,
      expiresDate: futureEnd - 30 * DAY_MS,
      revocationDate: now - 8_000,
    })
    expect(olderWatermarkRevoke.status).toBe(200)
    const wmRow = await TEST_ENV.DB!.prepare(
      'SELECT revoked_at, reason FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
    )
      .bind('orig_skew_apple')
      .first<{ revoked_at: number; reason: string }>()
    expect(wmRow).toEqual({ revoked_at: now - 2_000, reason: 'REFUND' })

    // 2. Polar subscription.revoked with older modified_at skew on SAME sub revokes & preserves MAX(updated_at);
    //    same-second subscription.active cannot resurrect it.
    const skewPolarUser = 'usr_skew_polar'
    const skewPolarToken = await createUser(skewPolarUser, 'skew-polar@example.com')
    expect(
      (
        await sendPolarWebhook(
          {
            type: 'subscription.active',
            data: {
              id: 'sub_skew_1',
              product_id: POLAR_PRODUCT_ID,
              status: 'active',
              customer_id: 'cust_skew_1',
              current_period_end: new Date(futureEnd).toISOString(),
              modified_at: new Date(now + 2_000).toISOString(),
              metadata: { user_id: skewPolarUser },
            },
          },
          { timestampSec: nowSec },
        )
      ).status,
    ).toBe(200)

    const skewedPolarRevoke = await sendPolarWebhook(
      {
        type: 'subscription.revoked',
        data: {
          id: 'sub_skew_1',
          product_id: POLAR_PRODUCT_ID,
          status: 'revoked',
          customer_id: 'cust_skew_1',
          current_period_end: new Date(futureEnd - 30 * DAY_MS).toISOString(),
          modified_at: new Date(now - 5_000).toISOString(),
          ended_at: new Date(now).toISOString(),
          metadata: { user_id: skewPolarUser },
        },
      },
      { timestampSec: nowSec },
    )
    expect(skewedPolarRevoke.status).toBe(200)
    expect(await skewedPolarRevoke.json()).toEqual({ received: true })
    expect((await fetchAccount(skewPolarToken)).entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
    })
    const polarRow = await TEST_ENV.DB!.prepare(
      'SELECT updated_at FROM user_entitlements WHERE user_id = ?1',
    )
      .bind(skewPolarUser)
      .first<{ updated_at: number }>()
    expect(polarRow?.updated_at).toBe(now + 2_000)

    // Same-timestamp subscription.active cannot resurrect canceled same subscription
    const sameTsResurrect = await sendPolarWebhook(
      {
        type: 'subscription.active',
        data: {
          id: 'sub_skew_1',
          product_id: POLAR_PRODUCT_ID,
          status: 'active',
          customer_id: 'cust_skew_1',
          current_period_end: new Date(futureEnd).toISOString(),
          modified_at: new Date(now + 2_000).toISOString(),
          metadata: { user_id: skewPolarUser },
        },
      },
      { timestampSec: nowSec },
    )
    expect(sameTsResurrect.status).toBe(200)
    expect(await sameTsResurrect.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'stale_event',
    })
    expect((await fetchAccount(skewPolarToken)).entitlement.state).toBe('expired')

    // 3. Active free trial is protected from downgrade/terminal Polar & Apple webhooks
    const trialUser = makeReversibleUserId(502)
    const trialToken = await createUser(trialUser, 'trial-protect@example.com')
    const trialUuid = await deriveAppleAppAccountToken(trialUser)
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/trial/start',
          { method: 'POST', headers: { Authorization: `Bearer ${trialToken}` } },
          billingEnv,
        )
      ).status,
    ).toBe(200)

    const polarDowngradeTrial = await sendPolarWebhook({
      type: 'subscription.revoked',
      data: {
        id: 'sub_old_trial',
        product_id: POLAR_PRODUCT_ID,
        status: 'revoked',
        current_period_end: new Date(now - 1000).toISOString(),
        metadata: { user_id: trialUser },
      },
    })
    expect(await polarDowngradeTrial.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_trial',
    })

    const appleDowngradeTrial = await sendAppleWebhook({
      notificationType: 'EXPIRED',
      signedDate: now,
      originalTransactionId: 'orig_old_trial',
      appAccountToken: trialUuid,
      expiresDate: now - 1000,
    })
    expect(await appleDowngradeTrial.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'active_trial',
    })
    expect((await fetchAccount(trialToken)).entitlement).toMatchObject({
      state: 'trialing',
      provider: 'trial',
      syncEnabled: true,
    })

    // 4. Cross-provider past_due grace & provider=NULL active complimentary grant are protected
    const appleGraceUser = makeReversibleUserId(503)
    await createUser(appleGraceUser, 'apple-grace@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, current_period_end, original_transaction_id, updated_at)
       VALUES (?1, 'past_due', 'premium_yearly', 'apple', ?2, 'orig_grace_a', ?3)`,
    )
      .bind(appleGraceUser, now + 5 * DAY_MS, now)
      .run()
    expect(
      await (
        await sendPolarWebhook({
          type: 'subscription.active',
          data: {
            id: 'sub_over_apple_grace',
            product_id: POLAR_PRODUCT_ID,
            status: 'active',
            current_period_end: new Date(futureEnd).toISOString(),
            metadata: { user_id: appleGraceUser },
          },
        })
      ).json(),
    ).toEqual({ received: true, ignored: true, reason: 'active_apple_subscription' })

    const compUser = makeReversibleUserId(504)
    const compUuid = await deriveAppleAppAccountToken(compUser)
    await createUser(compUser, 'comp-null-prov@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, current_period_end, updated_at)
       VALUES (?1, 'active', 'vip', NULL, NULL, ?2)`,
    )
      .bind(compUser, now)
      .run()
    expect(
      await (
        await sendPolarWebhook({
          type: 'subscription.active',
          data: {
            id: 'sub_over_comp',
            product_id: POLAR_PRODUCT_ID,
            status: 'active',
            current_period_end: new Date(futureEnd).toISOString(),
            metadata: { user_id: compUser },
          },
        })
      ).json(),
    ).toEqual({ received: true, ignored: true, reason: 'active_complimentary_subscription' })
    expect(
      await (
        await sendAppleWebhook({
          notificationType: 'SUBSCRIBED',
          signedDate: now,
          originalTransactionId: 'orig_over_comp',
          appAccountToken: compUuid,
          expiresDate: futureEnd,
        })
      ).json(),
    ).toEqual({ received: true, ignored: true, reason: 'active_complimentary_subscription' })

    // 5. Transitioning expired Apple -> active Polar clears original_transaction_id and does not leak Apple customer token
    const switchUser = 'usr_apple_to_polar'
    await createUser(switchUser, 'a2p@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, original_transaction_id, updated_at
       ) VALUES (?1, 'canceled', 'premium_yearly', 'apple', 'apple-cust-uuid', 'orig_a2p', ?2, 'orig_a2p', ?2)`,
    )
      .bind(switchUser, now - DAY_MS)
      .run()
    expect(
      (
        await sendPolarWebhook({
          type: 'subscription.active',
          data: {
            id: 'sub_a2p_new',
            product_id: POLAR_PRODUCT_ID,
            status: 'active',
            current_period_end: new Date(futureEnd).toISOString(),
            metadata: { user_id: switchUser },
          },
        })
      ).status,
    ).toBe(200)
    const switchedRow = await TEST_ENV.DB!.prepare(
      `SELECT provider, provider_customer_id, provider_subscription_id, original_transaction_id
       FROM user_entitlements WHERE user_id = ?1`,
    )
      .bind(switchUser)
      .first()
    expect(switchedRow).toEqual({
      provider: 'polar',
      provider_customer_id: null,
      provider_subscription_id: 'sub_a2p_new',
      original_transaction_id: null,
    })

    // 6. Atomic INSERT ... SELECT ... WHERE NOT EXISTS blocks /verify when REFUND races between pre-check and INSERT
    const raceUser = 'usr_verify_refund_race'
    const raceToken = await createUser(raceUser, 'vrr@example.com')
    const raceUuid = await deriveAppleAppAccountToken(raceUser)
    const raceJws = await signTestAppleJws(pki, {
      transactionId: 'tx_vrr_1',
      originalTransactionId: 'orig_vrr_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: raceUuid,
      expiresDate: futureEnd,
      signedDate: now,
    })
    const realDb = TEST_ENV.DB!
    let injectedRevoke = false
    const raceDb = new Proxy(realDb, {
      get(target, prop, receiver) {
        if (prop === 'prepare') {
          return (sql: string) => {
            const stmt = target.prepare(sql)
            if (sql.includes('INSERT INTO user_entitlements') && sql.includes('WHERE NOT EXISTS')) {
              return new Proxy(stmt, {
                get(sTarget, sProp, sReceiver) {
                  if (sProp === 'bind') {
                    return (...args: unknown[]) => {
                      const bound = sTarget.bind(...args)
                      return new Proxy(bound, {
                        get(bTarget, bProp, bReceiver) {
                          if (bProp === 'run') {
                            return async () => {
                              if (!injectedRevoke) {
                                injectedRevoke = true
                                await realDb
                                  .prepare(
                                    `INSERT INTO revoked_apple_transactions(original_transaction_id, revoked_at, reason)
                                     VALUES ('orig_vrr_1', ?1, 'REFUND')`,
                                  )
                                  .bind(now)
                                  .run()
                              }
                              return bTarget.run()
                            }
                          }
                          const bv = Reflect.get(bTarget, bProp, bReceiver)
                          return typeof bv === 'function' ? bv.bind(bTarget) : bv
                        },
                      })
                    }
                  }
                  const sv = Reflect.get(sTarget, sProp, sReceiver)
                  return typeof sv === 'function' ? sv.bind(sTarget) : sv
                },
              })
            }
            return stmt
          }
        }
        const val = Reflect.get(target, prop, receiver)
        return typeof val === 'function' ? val.bind(target) : val
      },
    })
    const raceResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${raceToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: raceJws }),
      },
      { ...billingEnv, DB: raceDb },
    )
    expect(raceResp.status).toBe(403)
    expect(await raceResp.json()).toMatchObject({ error: 'transaction_revoked' })
    expect(
      await realDb
        .prepare('SELECT user_id FROM user_entitlements WHERE user_id = ?1')
        .bind(raceUser)
        .first(),
    ).toBeNull()
  })
})
