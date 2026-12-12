import { env } from 'cloudflare:test'
import { beforeAll, describe, expect, it } from 'vitest'
import {
  APPLE_ROOT_CA_G3_DER_B64,
  OID_APPLE_APP_STORE_LEAF,
  OID_APPLE_WWDR_INTERMEDIATE,
  decodeBase64Std,
  deriveAppleAppAccountToken,
  userIdFromReversibleAppAccountToken,
  verifyAppleJws,
} from '../src/appleBilling'
import { encodeBase64Url, sha256HexBytes, signHs256Jwt } from '../src/auth'
import worker from '../src/index'
import type { AccountInfo, Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env
const TEXT_ENCODER = new TextEncoder()
const DAY_MS = 86_400_000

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
  while (start < value.byteLength - 1 && value[start] === 0x00) {
    start += 1
  }
  let body = value.subarray(start)
  if ((body[0] & 0x80) !== 0) {
    body = concatBytes(new Uint8Array([0x00]), body)
  }
  return derTlv(0x02, body)
}

function derSignedInt(n: number): Uint8Array {
  if (n < 0) {
    // Small negative two's complement byte (e.g. -1 -> 0xff)
    return derTlv(0x02, new Uint8Array([n & 0xff]))
  }
  if (n === 0) return derTlv(0x02, new Uint8Array([0x00]))
  const bytes: number[] = []
  let rem = n
  while (rem > 0) {
    bytes.unshift(rem & 0xff)
    rem >>= 8
  }
  return derInt(new Uint8Array(bytes))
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

function derBitString(bytes: Uint8Array, unusedBits = 0): Uint8Array {
  return derTlv(0x03, concatBytes(new Uint8Array([unusedBits]), bytes))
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
  if (bits.digitalSignature) byte0 |= 0x80 // bit 0
  if (bits.keyCertSign) byte0 |= 0x04 // bit 5
  if (bits.cRLSign) byte0 |= 0x02 // bit 6
  const bitString = derBitString(new Uint8Array([byte0]), 0)
  return derSeq(derOid('2.5.29.15'), derTlv(0x01, new Uint8Array([0xff])), derTlv(0x04, bitString))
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
  pathLenConstraint?: number
  keyUsage?: { digitalSignature?: boolean; keyCertSign?: boolean; cRLSign?: boolean } | null
  extraExtensionOids?: string[]
  notBeforeMs: number
  notAfterMs: number
  serial?: number
}): Promise<Uint8Array> {
  const sigOid = params.issuerCurve === 'P-384' ? '1.2.840.10045.4.3.3' : '1.2.840.10045.4.3.2'
  const hash = params.issuerCurve === 'P-384' ? 'SHA-384' : 'SHA-256'
  const sigAlg = derSeq(derOid(sigOid))

  const spki = new Uint8Array(
    (await crypto.subtle.exportKey('spki', params.subjectPublicKey)) as ArrayBuffer,
  )

  const bcItems: Uint8Array[] = []
  if (params.isCa) {
    bcItems.push(derTlv(0x01, new Uint8Array([0xff])))
  }
  if (params.pathLenConstraint !== undefined) {
    bcItems.push(derSignedInt(params.pathLenConstraint))
  }
  const bcExt = derSeq(
    derOid('2.5.29.19'),
    derTlv(0x01, new Uint8Array([0xff])),
    derTlv(0x04, derSeq(...bcItems)),
  )

  const extList: Uint8Array[] = [bcExt]
  if (params.keyUsage !== null) {
    const ku =
      params.keyUsage ??
      (params.isCa ? { keyCertSign: true, cRLSign: true } : { digitalSignature: true })
    extList.push(derKeyUsageExtension(ku))
  }
  for (const oid of params.extraExtensionOids ?? []) {
    extList.push(derMarkerExtension(oid))
  }
  const extensions = derTlv(0xa3, derSeq(...extList))

  const tbs = derSeq(
    derTlv(0xa0, derInt(new Uint8Array([0x02]))), // v3
    derInt(new Uint8Array([params.serial ?? 1])),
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
  const derSig = p1363ToDerEcdsa(rawSig)
  return derSeq(tbs, sigAlg, derBitString(derSig))
}

interface TestApplePki {
  rootDer: Uint8Array
  rootDerB64: string
  intermediateDerB64: string
  leafDerB64: string
  leafPrivateKey: CryptoKey
  intermediateKeyPair: CryptoKeyPair
  rootKeyPair: CryptoKeyPair
}

async function createTestPki(opts?: {
  leafNotBeforeMs?: number
  leafNotAfterMs?: number
  leafIsCa?: boolean
  leafKeyUsage?: { digitalSignature?: boolean; keyCertSign?: boolean; cRLSign?: boolean } | null
  leafOids?: string[]
  intermediateIsCa?: boolean
  intermediateKeyUsage?: { digitalSignature?: boolean; keyCertSign?: boolean; cRLSign?: boolean } | null
  intermediatePathLen?: number
  intermediateOids?: string[]
}): Promise<TestApplePki> {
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
    keyUsage: { keyCertSign: true, cRLSign: true },
    notBeforeMs: now - 5 * 365 * DAY_MS,
    notAfterMs: now + 3650 * DAY_MS,
    serial: 1,
  })
  const intermediateDer = await generateTestCert({
    subjectCn: 'Test Apple WWDR CA - G6',
    issuerCn: 'Test Apple Root CA - G3',
    subjectPublicKey: intermediateKeyPair.publicKey,
    issuerPrivateKey: rootKeyPair.privateKey,
    issuerCurve: 'P-384',
    isCa: opts?.intermediateIsCa ?? true,
    pathLenConstraint: opts?.intermediatePathLen,
    keyUsage: opts?.intermediateKeyUsage === undefined ? { keyCertSign: true, cRLSign: true } : opts.intermediateKeyUsage,
    extraExtensionOids: opts?.intermediateOids ?? [OID_APPLE_WWDR_INTERMEDIATE],
    notBeforeMs: now - 5 * 365 * DAY_MS,
    notAfterMs: now + 1825 * DAY_MS,
    serial: 2,
  })
  const leafDer = await generateTestCert({
    subjectCn: 'Test Apple StoreKit Leaf',
    issuerCn: 'Test Apple WWDR CA - G6',
    subjectPublicKey: leafKeyPair.publicKey,
    issuerPrivateKey: intermediateKeyPair.privateKey,
    issuerCurve: 'P-256',
    isCa: opts?.leafIsCa ?? false,
    keyUsage: opts?.leafKeyUsage === undefined ? { digitalSignature: true } : opts.leafKeyUsage,
    extraExtensionOids: opts?.leafOids ?? [OID_APPLE_APP_STORE_LEAF],
    notBeforeMs: opts?.leafNotBeforeMs ?? now - 30 * DAY_MS,
    notAfterMs: opts?.leafNotAfterMs ?? now + 365 * DAY_MS,
    serial: 3,
  })

  return {
    rootDer,
    rootDerB64: encodeBase64Std(rootDer),
    intermediateDerB64: encodeBase64Std(intermediateDer),
    leafDerB64: encodeBase64Std(leafDer),
    leafPrivateKey: leafKeyPair.privateKey,
    intermediateKeyPair,
    rootKeyPair,
  }
}

async function signTestAppleJws(
  pki: TestApplePki,
  payload: Record<string, unknown>,
  opts?: { omitRoot?: boolean; extraX5c?: string[] },
): Promise<string> {
  const x5c = opts?.extraX5c
    ? opts.extraX5c
    : opts?.omitRoot
      ? [pki.leafDerB64, pki.intermediateDerB64]
      : [pki.leafDerB64, pki.intermediateDerB64, pki.rootDerB64]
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
     VALUES ('apple', ?1, ?2, ?3, ?4)`,
  )
    .bind(`sub_${userId}`, userId, email, now)
    .run()

  const nowSec = Math.floor(now / 1000)
  return signHs256Jwt(
    { sub: userId, typ: 'access', iat: nowSec, exp: nowSec + 900 },
    TEST_ENV.JWT_SECRET!,
  )
}

function makeAppleEnv(pki: TestApplePki, extra?: Partial<Env>): Env {
  return {
    ...TEST_ENV,
    REQUIRE_SUBSCRIPTION: 'true',
    TRIAL_DAYS: '30',
    CLOUD_PRICE_DISPLAY: '$5/year',
    POLAR_ACCESS_TOKEN: 'polar_oat_test',
    POLAR_PRODUCT_ID: 'prod_polar_test',
    APPLE_BUNDLE_ID: 'com.shettyh.rem',
    APPLE_PRODUCT_ID: 'com.shettyh.rem.premium.yearly',
    APPLE_ENVIRONMENT: 'Production,Sandbox',
    APPLE_ROOT_CA_DER_B64: pki.rootDerB64,
    ALLOW_UNSAFE_TEST_OVERRIDES: 'true',
    ...extra,
  }
}

function callWorker(url: string, init: RequestInit | undefined, customEnv: Env): Promise<Response> {
  return worker.fetch(new Request(url, init), customEnv)
}

describe('Apple StoreKit 2 JWS verification & App Store Server Notifications v2', () => {
  let pki: TestApplePki

  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
    pki = await createTestPki()
  })

  it('embeds the official Apple Root CA - G3 DER matching its known SHA-256 fingerprint', async () => {
    const der = decodeBase64Std(APPLE_ROOT_CA_G3_DER_B64)
    const sha = await sha256HexBytes(der)
    expect(sha).toBe('63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179')
  })

  it('derives deterministic appAccountToken UUIDs matching iOS Swift test vectors', async () => {
    // 1. Standard 16-byte production userId (`usr_` + 22 base64url chars) is bijectively reversible
    const raw16 = new Uint8Array([
      0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef,
      0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10,
    ])
    const prodUserId = `usr_${encodeBase64Url(raw16)}`
    expect(prodUserId).toBe('usr_ASNFZ4mrze_-3LqYdlQyEA')
    const prodToken = await deriveAppleAppAccountToken(prodUserId)
    expect(prodToken).toBe('01234567-89ab-cdef-fedc-ba9876543210')
    expect(userIdFromReversibleAppAccountToken(prodToken)).toBe(prodUserId)

    // 2. Non-standard userId produces deterministic RFC 9562 UUIDv8 (verified identically in RemAppTests.swift)
    const customToken = await deriveAppleAppAccountToken('usr_test_entitlement')
    expect(customToken).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
    expect(await deriveAppleAppAccountToken('usr_test_entitlement')).toBe(customToken)
    expect(customToken).toBe('ffeedbb4-45cf-8678-85e8-487c7c392293')
  })

  it('verifies valid 3-cert and 2-cert x5c chains and rejects tampered, rogue, non-CA, OID-less, bad-key-usage, and expired chains', async () => {
    const now = Date.now()
    const payload = {
      originalTransactionId: '10000001',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      signedDate: now,
    }

    // Valid 3-cert chain
    const jws3 = await signTestAppleJws(pki, payload)
    const ok3 = await verifyAppleJws(jws3, undefined, { trustedRootsDer: [pki.rootDer], nowMs: now })
    expect(ok3.ok).toBe(true)

    // Valid 2-cert chain (omitting root cert in x5c)
    const jws2 = await signTestAppleJws(pki, payload, { omitRoot: true })
    const ok2 = await verifyAppleJws(jws2, undefined, { trustedRootsDer: [pki.rootDer], nowMs: now })
    expect(ok2.ok).toBe(true)

    // 4-cert chain rejected (exact shape [leaf, intermediate] or [leaf, intermediate, root])
    const jws4 = await signTestAppleJws(pki, payload, {
      extraX5c: [pki.leafDerB64, pki.intermediateDerB64, pki.rootDerB64, pki.rootDerB64],
    })
    expect(
      await verifyAppleJws(jws4, undefined, { trustedRootsDer: [pki.rootDer], nowMs: now }),
    ).toEqual({ ok: false, error: 'invalid_x5c_chain' })

    // Tampered payload rejected
    const parts = jws3.split('.')
    const tamperedPayload = encodeBase64Url(
      TEXT_ENCODER.encode(JSON.stringify({ ...payload, originalTransactionId: '99999999' })),
    )
    const tampered = await verifyAppleJws(`${parts[0]}.${tamperedPayload}.${parts[2]}`, undefined, {
      trustedRootsDer: [pki.rootDer],
      nowMs: now,
    })
    expect(tampered).toEqual({ ok: false, error: 'invalid_jws_signature' })

    // Rogue root CA rejected against pinned root (both test root and real Apple Root CA - G3)
    const roguePki = await createTestPki()
    const rogueJws = await signTestAppleJws(roguePki, payload)
    const rogueRes = await verifyAppleJws(rogueJws, undefined, {
      trustedRootsDer: [pki.rootDer],
      nowMs: now,
    })
    expect(rogueRes).toEqual({ ok: false, error: 'x5c_untrusted_root' })

    const againstRealAppleRoot = await verifyAppleJws(jws3, undefined, { nowMs: now })
    expect(againstRealAppleRoot).toEqual({ ok: false, error: 'x5c_untrusted_root' })

    // APPLE_ROOT_CA_DER_B64 env override is IGNORED without ALLOW_UNSAFE_TEST_OVERRIDES='true'
    const envWithoutOptIn: Env = {
      ...TEST_ENV,
      APPLE_ROOT_CA_DER_B64: pki.rootDerB64,
    }
    expect(await verifyAppleJws(jws3, envWithoutOptIn, { nowMs: now })).toEqual({
      ok: false,
      error: 'x5c_untrusted_root',
    })

    // Non-CA intermediate rejected
    const nonCaPki = await createTestPki({ intermediateIsCa: false })
    const nonCaJws = await signTestAppleJws(nonCaPki, payload)
    const nonCaRes = await verifyAppleJws(nonCaJws, undefined, {
      trustedRootsDer: [nonCaPki.rootDer],
      nowMs: now,
    })
    expect(nonCaRes).toEqual({ ok: false, error: 'x5c_chain_signature_invalid' })

    // Forged developer cert signed by WWDR intermediate WITHOUT App Store leaf OID 1.2.840.113635.100.6.11.1 -> rejected!
    const devCertPki = await createTestPki({ leafOids: [] })
    const devCertJws = await signTestAppleJws(devCertPki, payload)
    expect(
      await verifyAppleJws(devCertJws, undefined, {
        trustedRootsDer: [devCertPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_missing_apple_leaf_oid' })

    // Intermediate missing WWDR OID 1.2.840.113635.100.6.2.1 -> rejected!
    const noWwdrPki = await createTestPki({ intermediateOids: [] })
    const noWwdrJws = await signTestAppleJws(noWwdrPki, payload)
    expect(
      await verifyAppleJws(noWwdrJws, undefined, {
        trustedRootsDer: [noWwdrPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_missing_apple_intermediate_oid' })

    // Leaf with isCa: true -> rejected!
    const caLeafPki = await createTestPki({ leafIsCa: true })
    const caLeafJws = await signTestAppleJws(caLeafPki, payload)
    expect(
      await verifyAppleJws(caLeafJws, undefined, {
        trustedRootsDer: [caLeafPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_leaf_is_ca' })

    // Leaf missing digitalSignature key usage -> rejected!
    const noDigSigPki = await createTestPki({ leafKeyUsage: { digitalSignature: false } })
    const noDigSigJws = await signTestAppleJws(noDigSigPki, payload)
    expect(
      await verifyAppleJws(noDigSigJws, undefined, {
        trustedRootsDer: [noDigSigPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_leaf_invalid_key_usage' })

    // Leaf with keyCertSign: true -> rejected!
    const certSignLeafPki = await createTestPki({
      leafKeyUsage: { digitalSignature: true, keyCertSign: true },
    })
    const certSignLeafJws = await signTestAppleJws(certSignLeafPki, payload)
    expect(
      await verifyAppleJws(certSignLeafJws, undefined, {
        trustedRootsDer: [certSignLeafPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_leaf_invalid_key_usage' })

    // Intermediate missing keyCertSign -> rejected!
    const noCertSignIntPki = await createTestPki({
      intermediateKeyUsage: { digitalSignature: true, keyCertSign: false },
    })
    const noCertSignIntJws = await signTestAppleJws(noCertSignIntPki, payload)
    expect(
      await verifyAppleJws(noCertSignIntJws, undefined, {
        trustedRootsDer: [noCertSignIntPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_chain_signature_invalid' })

    // Intermediate with negative pathLenConstraint -> rejected!
    const negPathLenPki = await createTestPki({ intermediatePathLen: -1 })
    const negPathLenJws = await signTestAppleJws(negPathLenPki, payload)
    expect(
      await verifyAppleJws(negPathLenJws, undefined, {
        trustedRootsDer: [negPathLenPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_intermediate_invalid_path_len' })

    // Expired leaf certificate rejected when signedDate is after leaf expiry,
    // accepted within 400-day /verify window when signedDate fell inside leaf validity,
    // and rejected when backdated beyond maxSignedDateAgeMs (e.g. >400 days or >24h for webhooks).
    const expiredLeafPki = await createTestPki({
      leafNotBeforeMs: now - 600 * DAY_MS,
      leafNotAfterMs: now - 10 * DAY_MS,
    })
    const expiredAtSign = await signTestAppleJws(expiredLeafPki, { ...payload, signedDate: now })
    expect(
      await verifyAppleJws(expiredAtSign, undefined, {
        trustedRootsDer: [expiredLeafPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_certificate_expired' })

    const validWhenSigned = await signTestAppleJws(expiredLeafPki, {
      ...payload,
      signedDate: now - 30 * DAY_MS,
    })
    expect(
      (
        await verifyAppleJws(validWhenSigned, undefined, {
          trustedRootsDer: [expiredLeafPki.rootDer],
          nowMs: now,
        })
      ).ok,
    ).toBe(true)

    // Backdated > 24h rejected with webhook freshness window
    expect(
      await verifyAppleJws(validWhenSigned, undefined, {
        trustedRootsDer: [expiredLeafPki.rootDer],
        nowMs: now,
        maxSignedDateAgeMs: 24 * 60 * 60 * 1000,
      }),
    ).toEqual({ ok: false, error: 'jws_signed_date_too_old' })

    // Backdated > 400 days rejected even for /verify
    const ancientBackdated = await signTestAppleJws(expiredLeafPki, {
      ...payload,
      signedDate: now - 450 * DAY_MS,
    })
    expect(
      await verifyAppleJws(ancientBackdated, undefined, {
        trustedRootsDer: [expiredLeafPki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'jws_signed_date_too_old' })

    // Future signedDate rejected
    const futureSigned = await signTestAppleJws(pki, { ...payload, signedDate: now + 60 * 60 * 1000 })
    expect(
      await verifyAppleJws(futureSigned, undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'jws_signed_date_in_future' })
  })

  it('verifies StoreKit 2 transactions on POST /v1/billing/apple/verify and enforces bundle/product/env/ownership/token guards', async () => {
    const tokenA = await createUser('usr_apple_verify_a', 'apple-a@example.com')
    const tokenB = await createUser('usr_apple_verify_b', 'apple-b@example.com')
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()
    const expiresDate = now + 365 * DAY_MS

    // Unconfigured env returns 503 with Cache-Control: no-store
    const unconfiguredEnv: Env = { ...TEST_ENV, REQUIRE_SUBSCRIPTION: 'true' }
    const unconfiguredResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: 'a.b.c' }),
      },
      unconfiguredEnv,
    )
    expect(unconfiguredResp.status).toBe(503)
    expect(unconfiguredResp.headers.get('Cache-Control')).toContain('no-store')
    expect(await unconfiguredResp.json()).toMatchObject({ error: 'apple_billing_not_configured' })

    // Wrong bundleId rejected
    const wrongBundleJws = await signTestAppleJws(pki, {
      transactionId: 'tx_wrong_bundle',
      originalTransactionId: 'orig_wrong_bundle',
      bundleId: 'com.evil.other',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate,
      signedDate: now,
    })
    const wrongBundleResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: wrongBundleJws }),
      },
      appleEnv,
    )
    expect(wrongBundleResp.status).toBe(400)
    expect(await wrongBundleResp.json()).toMatchObject({ error: 'bundle_id_mismatch' })

    // Wrong productId rejected
    const wrongProdJws = await signTestAppleJws(pki, {
      transactionId: 'tx_wrong_prod',
      originalTransactionId: 'orig_wrong_prod',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.other',
      environment: 'Production',
      expiresDate,
      signedDate: now,
    })
    const wrongProdResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: wrongProdJws }),
      },
      appleEnv,
    )
    expect(wrongProdResp.status).toBe(400)
    expect(await wrongProdResp.json()).toMatchObject({ error: 'product_id_mismatch' })

    // Sandbox rejected by DEFAULT when APPLE_ENVIRONMENT is unset (fail-closed Production-only default)
    const sandboxJws = await signTestAppleJws(pki, {
      transactionId: 'tx_sb_1',
      originalTransactionId: 'orig_sb_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Sandbox',
      expiresDate,
      signedDate: now,
    })
    const defaultProdEnv = makeAppleEnv(pki, { APPLE_ENVIRONMENT: undefined })
    const defaultProdResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: sandboxJws }),
      },
      defaultProdEnv,
    )
    expect(defaultProdResp.status).toBe(400)
    expect(await defaultProdResp.json()).toMatchObject({ error: 'environment_mismatch' })

    // Sandbox also rejected when APPLE_ENVIRONMENT is explicitly 'Production'
    const prodOnlyResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: sandboxJws }),
      },
      makeAppleEnv(pki, { APPLE_ENVIRONMENT: 'Production' }),
    )
    expect(prodOnlyResp.status).toBe(400)
    expect(await prodOnlyResp.json()).toMatchObject({ error: 'environment_mismatch' })

    // Missing expiresDate rejected (fail-closed)
    const noExpiryJws = await signTestAppleJws(pki, {
      transactionId: 'tx_no_exp',
      originalTransactionId: 'orig_no_exp',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      signedDate: now,
    })
    const noExpiryResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: noExpiryJws }),
      },
      appleEnv,
    )
    expect(noExpiryResp.status).toBe(400)
    expect(await noExpiryResp.json()).toMatchObject({ error: 'missing_expires_date' })

    // appAccountToken ownership mismatch rejected with 403 (even for an unlinked transaction)
    const tokenAUuid = await deriveAppleAppAccountToken('usr_apple_verify_a')
    const wrongOwnerTokenJws = await signTestAppleJws(pki, {
      transactionId: 'tx_wrong_acct_tok',
      originalTransactionId: 'orig_wrong_acct_tok',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: tokenAUuid,
      expiresDate,
      signedDate: now,
    })
    const mismatchResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenB}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: wrongOwnerTokenJws }),
      },
      appleEnv,
    )
    expect(mismatchResp.status).toBe(403)
    expect(await mismatchResp.json()).toMatchObject({ error: 'app_account_token_mismatch' })

    // Start trial first so we verify trial_started_at stays sticky after Apple upgrade
    const trialResp = await callWorker(
      'https://sync.example.com/v1/trial/start',
      { method: 'POST', headers: { Authorization: `Bearer ${tokenA}` } },
      appleEnv,
    )
    expect(trialResp.status).toBe(200)

    // Valid transaction activates Apple Premium and hides Polar subscribe
    const validJws = await signTestAppleJws(pki, {
      transactionId: 'tx_2001',
      originalTransactionId: 'orig_2001',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Sandbox',
      appAccountToken: tokenAUuid,
      purchaseDate: now,
      expiresDate,
      signedDate: now,
    })
    const okResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: validJws }),
      },
      appleEnv,
    )
    expect(okResp.status).toBe(200)
    expect(okResp.headers.get('Cache-Control')).toContain('no-store')
    const acctA = (await okResp.json()) as AccountInfo
    expect(acctA.syncEnabled).toBe(true)
    expect(acctA.entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'apple',
      plan: 'premium_yearly',
      expiresAt: expiresDate,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
      canSubscribePolar: false,
      canManageBilling: false,
    })

    // Sync endpoint now succeeds
    const syncResp = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'ios-1', sinceSeq: 0, ops: [] }),
      },
      appleEnv,
    )
    expect(syncResp.status).toBe(200)

    // Second account cannot hijack the same originalTransactionId
    const hijackResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenB}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: validJws }),
      },
      appleEnv,
    )
    expect(hijackResp.status).toBe(409)
    expect(await hijackResp.json()).toMatchObject({ error: 'apple_transaction_already_linked' })

    // Oversized /verify body (> 64 KB) rejected with 413
    const oversizedVerify = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: 'x'.repeat(70 * 1024) }),
      },
      appleEnv,
    )
    expect(oversizedVerify.status).toBe(413)
    expect(await oversizedVerify.json()).toMatchObject({ error: 'payload_too_large' })
  })

  it('blocks stale /verify replay after REFUND/REVOKE (same account and after DELETE /v1/account) and enforces original_transaction_id uniqueness', async () => {
    const userId = 'usr_apple_refund_replay'
    const token = await createUser(userId, 'refund-replay@example.com')
    const appAccountToken = await deriveAppleAppAccountToken(userId)
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()
    const origTx = 'orig_refund_replay_1'
    const expiresDate = now + 365 * DAY_MS

    // 1. User verifies genuine initial StoreKit 2 transaction
    const initialJws = await signTestAppleJws(pki, {
      transactionId: 'tx_init_1',
      originalTransactionId: origTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken,
      purchaseDate: now - 60_000,
      expiresDate,
      signedDate: now - 60_000,
    })
    const initResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: initialJws }),
      },
      appleEnv,
    )
    expect(initResp.status).toBe(200)

    // 2. Re-verifying the same active JWS (Restore Purchases / Transaction.updates / webhook race)
    //    returns 200 idempotently so StoreKit can call transaction.finish().
    const idempotentRestoreResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: initialJws }),
      },
      appleEnv,
    )
    expect(idempotentRestoreResp.status).toBe(200)
    expect(((await idempotentRestoreResp.json()) as AccountInfo).entitlement).toMatchObject({
      state: 'active',
      provider: 'apple',
      syncEnabled: true,
    })

    // 2b. Replaying an older JWS over a newer non-active (EXPIRED/canceled) Apple state returns 409 stale_transaction
    const expiredWebhookTxJws = await signTestAppleJws(pki, {
      transactionId: 'tx_init_1',
      originalTransactionId: origTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken,
      purchaseDate: now - 60_000,
      expiresDate,
      signedDate: now - 10_000,
    })
    const expiredWebhookPayload = await signTestAppleJws(pki, {
      notificationType: 'EXPIRED',
      notificationUUID: 'notif_expired_before_stale_verify',
      version: '2.0',
      signedDate: now - 10_000,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: expiredWebhookTxJws,
      },
    })
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/webhooks/apple',
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ signedPayload: expiredWebhookPayload }),
          },
          appleEnv,
        )
      ).status,
    ).toBe(200)

    const staleOverExpiredResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: initialJws }),
      },
      appleEnv,
    )
    expect(staleOverExpiredResp.status).toBe(409)
    expect(await staleOverExpiredResp.json()).toMatchObject({ error: 'stale_transaction' })

    // 3. Genuine REFUND webhook arrives and revokes entitlement
    const refundTxJws = await signTestAppleJws(pki, {
      transactionId: 'tx_init_1',
      originalTransactionId: origTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken,
      purchaseDate: now - 60_000,
      expiresDate,
      revocationDate: now - 5_000,
      revocationReason: 0,
      signedDate: now,
    })
    const refundPayload = await signTestAppleJws(pki, {
      notificationType: 'REFUND',
      notificationUUID: 'notif_refund_replay_1',
      version: '2.0',
      signedDate: now,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: refundTxJws,
      },
    })
    const refundResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: refundPayload }),
      },
      appleEnv,
    )
    expect(refundResp.status).toBe(200)

    // 4. Replaying saved initialJws on the same account MUST fail with 403 transaction_revoked
    const replayAfterRefund = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: initialJws }),
      },
      appleEnv,
    )
    expect(replayAfterRefund.status).toBe(403)
    expect(await replayAfterRefund.json()).toMatchObject({ error: 'transaction_revoked' })

    const acctStillExpired = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${token}` } },
        appleEnv,
      )
    ).json()) as AccountInfo
    expect(acctStillExpired.syncEnabled).toBe(false)
    expect(acctStillExpired.entitlement.state).toBe('expired')

    // 5. Delete account and recreate a brand-new account; replaying pre-refund JWS STILL fails with 403!
    const delResp = await callWorker(
      'https://sync.example.com/v1/account',
      { method: 'DELETE', headers: { Authorization: `Bearer ${token}` } },
      appleEnv,
    )
    expect(delResp.status).toBe(200)

    const newUserId = 'usr_apple_refund_recreated'
    const newToken = await createUser(newUserId, 'refund-replay@example.com')
    const newUserTokenUuid = await deriveAppleAppAccountToken(newUserId)
    const preRefundReplayJws = await signTestAppleJws(pki, {
      transactionId: 'tx_init_1',
      originalTransactionId: origTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: newUserTokenUuid,
      purchaseDate: now - 60_000,
      expiresDate,
      signedDate: now - 60_000,
    })
    const postDeleteReplay = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${newToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: preRefundReplayJws }),
      },
      appleEnv,
    )
    expect(postDeleteReplay.status).toBe(403)
    expect(await postDeleteReplay.json()).toMatchObject({ error: 'transaction_revoked' })

    // 5b. Legitimate post-refund re-subscription reusing the SAME originalTransactionId with
    //     a genuinely newer Apple-signed JWS (signedDate > revoked_at, no revocationDate) succeeds!
    const resubscribeJws = await signTestAppleJws(pki, {
      transactionId: 'tx_resub_2',
      originalTransactionId: origTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: newUserTokenUuid,
      purchaseDate: now + 5_000,
      expiresDate: now + 365 * DAY_MS,
      signedDate: now + 5_000,
    })
    const resubResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${newToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: resubscribeJws }),
      },
      appleEnv,
    )
    expect(resubResp.status).toBe(200)
    expect(((await resubResp.json()) as AccountInfo).entitlement).toMatchObject({
      state: 'active',
      provider: 'apple',
      syncEnabled: true,
    })

    // Missing signedDate on /verify is rejected (cannot bypass revoked_at comparison)
    const missingSignedDateJws = await signTestAppleJws(pki, {
      transactionId: 'tx_no_signed_date',
      originalTransactionId: 'orig_no_signed_date',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: now + 365 * DAY_MS,
    })
    const missingSignedResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${newToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: missingSignedDateJws }),
      },
      appleEnv,
    )
    expect(missingSignedResp.status).toBe(400)
    expect(await missingSignedResp.json()).toMatchObject({ error: 'missing_jws_signed_date' })

    // 6. Concurrent /verify for the same originalTransactionId across two accounts -> only one succeeds, other gets 409
    const raceToken1 = await createUser('usr_race_tx_1', 'race1@example.com')
    const raceToken2 = await createUser('usr_race_tx_2', 'race2@example.com')
    const sharedOrigTx = 'orig_race_unique_1'
    const sharedJws = await signTestAppleJws(pki, {
      transactionId: 'tx_race_1',
      originalTransactionId: sharedOrigTx,
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate,
      signedDate: now,
    })
    const [r1, r2] = await Promise.all([
      callWorker(
        'https://sync.example.com/v1/billing/apple/verify',
        {
          method: 'POST',
          headers: { Authorization: `Bearer ${raceToken1}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ signedTransactionInfo: sharedJws }),
        },
        appleEnv,
      ),
      callWorker(
        'https://sync.example.com/v1/billing/apple/verify',
        {
          method: 'POST',
          headers: { Authorization: `Bearer ${raceToken2}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ signedTransactionInfo: sharedJws }),
        },
        appleEnv,
      ),
    ])
    const statuses = [r1.status, r2.status].sort((a, b) => a - b)
    expect(statuses).toEqual([200, 409])
    const conflictResp = r1.status === 409 ? r1 : r2
    expect(await conflictResp.json()).toMatchObject({ error: 'apple_transaction_already_linked' })

    const linkedRows = await TEST_ENV.DB!.prepare(
      'SELECT user_id FROM user_entitlements WHERE original_transaction_id = ?1',
    )
      .bind(sharedOrigTx)
      .all<{ user_id: string }>()
    expect(linkedRows.results).toHaveLength(1)
  })

  it('validates appAppleId on Production webhooks, rejects backdated expired-cert webhooks, and caps webhook body size', async () => {
    const raw16 = new Uint8Array([
      0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80,
      0x90, 0xa0, 0xb0, 0xc0, 0xd0, 0xe0, 0xf0, 0x01,
    ])
    const userId = `usr_${encodeBase64Url(raw16)}`
    const userToken = await createUser(userId, 'app-id-check@example.com')
    const appAccountToken = await deriveAppleAppAccountToken(userId)
    const now = Date.now()
    const envWithAppId = makeAppleEnv(pki, { APPLE_APP_ID: '6740123456' })

    const makeNotif = async (opts: {
      appAppleId?: number
      signedDate?: number
      uuid: string
      pkiOverride?: TestApplePki
    }) => {
      const signer = opts.pkiOverride ?? pki
      const sDate = opts.signedDate ?? now
      const signedTransactionInfo = await signTestAppleJws(signer, {
        transactionId: `tx_${opts.uuid}`,
        originalTransactionId: `orig_${opts.uuid}`,
        bundleId: 'com.shettyh.rem',
        productId: 'com.shettyh.rem.premium.yearly',
        environment: 'Production',
        appAccountToken,
        expiresDate: now + 365 * DAY_MS,
        signedDate: sDate,
      })
      return signTestAppleJws(signer, {
        notificationType: 'SUBSCRIBED',
        notificationUUID: opts.uuid,
        version: '2.0',
        signedDate: sDate,
        data: {
          appAppleId: opts.appAppleId,
          bundleId: 'com.shettyh.rem',
          environment: 'Production',
          signedTransactionInfo,
        },
      })
    }

    // Wrong appAppleId ignored
    const wrongAppIdPayload = await makeNotif({ appAppleId: 9999999, uuid: 'notif_wrong_appid' })
    const wrongResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: wrongAppIdPayload }),
      },
      envWithAppId,
    )
    expect(wrongResp.status).toBe(200)
    expect(await wrongResp.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'app_apple_id_mismatch',
    })

    // Missing appAppleId on Production ignored when APPLE_APP_ID is configured
    const missingAppIdPayload = await makeNotif({ uuid: 'notif_missing_appid' })
    const missingResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: missingAppIdPayload }),
      },
      envWithAppId,
    )
    expect(missingResp.status).toBe(200)
    expect(await missingResp.json()).toEqual({
      received: true,
      ignored: true,
      reason: 'app_apple_id_mismatch',
    })

    // Expired cert with backdated signedDate (> 8d ago) rejected on webhook with 401
    const expiredPki = await createTestPki({
      leafNotBeforeMs: now - 90 * DAY_MS,
      leafNotAfterMs: now - 5 * DAY_MS,
    })
    const backdatedPayload = await makeNotif({
      appAppleId: 6740123456,
      signedDate: now - 10 * DAY_MS,
      uuid: 'notif_backdated_expired',
      pkiOverride: expiredPki,
    })
    const backdatedResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: backdatedPayload }),
      },
      makeAppleEnv(expiredPki, { APPLE_APP_ID: '6740123456' }),
    )
    expect(backdatedResp.status).toBe(401)
    expect(await backdatedResp.json()).toMatchObject({ error: 'jws_signed_date_too_old' })

    // Oversized webhook body (> 256 KB) rejected with 413
    const hugeWebhook = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: 'a'.repeat(270 * 1024) }),
      },
      envWithAppId,
    )
    expect(hugeWebhook.status).toBe(413)
    expect(await hugeWebhook.json()).toMatchObject({ error: 'payload_too_large' })

    // Matching appAppleId activates subscription cleanly
    const validAppIdPayload = await makeNotif({ appAppleId: 6740123456, uuid: 'notif_good_appid' })
    const okResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: validAppIdPayload }),
      },
      envWithAppId,
    )
    expect(okResp.status).toBe(200)
    expect(await okResp.json()).toEqual({ received: true })
    const acct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${userToken}` } },
        envWithAppId,
      )
    ).json()) as AccountInfo
    expect(acct.entitlement).toMatchObject({ state: 'active', provider: 'apple', syncEnabled: true })
  })

  it('processes full ASN v2 lifecycle (SUBSCRIBED via reversible appAccountToken, renewal status, grace period, renew, expire, refund, idempotency)', async () => {
    const raw16 = new Uint8Array([
      0xaa, 0xbb, 0xcc, 0xdd, 0x11, 0x22, 0x33, 0x44,
      0x55, 0x66, 0x77, 0x88, 0x99, 0x00, 0xab, 0xcd,
    ])
    const userId = `usr_${encodeBase64Url(raw16)}`
    const userToken = await createUser(userId, 'asn-lifecycle@example.com')
    const appAccountToken = await deriveAppleAppAccountToken(userId)
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()
    const origTx = 'orig_asn_lifecycle_1'

    async function sendNotification(params: {
      notificationType: string
      subtype?: string
      notificationUUID?: string
      txOverrides?: Record<string, unknown>
      renewal?: Record<string, unknown>
    }): Promise<Response> {
      const signedTransactionInfo = await signTestAppleJws(pki, {
        transactionId: `tx_${crypto.randomUUID()}`,
        originalTransactionId: origTx,
        bundleId: 'com.shettyh.rem',
        productId: 'com.shettyh.rem.premium.yearly',
        environment: 'Production',
        appAccountToken,
        purchaseDate: now,
        expiresDate: now + 365 * DAY_MS,
        signedDate: now,
        ...params.txOverrides,
      })
      const signedRenewalInfo = params.renewal
        ? await signTestAppleJws(pki, {
            originalTransactionId: origTx,
            productId: 'com.shettyh.rem.premium.yearly',
            environment: 'Production',
            signedDate: now,
            ...params.renewal,
          })
        : undefined

      const signedPayload = await signTestAppleJws(pki, {
        notificationType: params.notificationType,
        subtype: params.subtype,
        notificationUUID: params.notificationUUID ?? crypto.randomUUID(),
        version: '2.0',
        signedDate: now,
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
        appleEnv,
      )
    }

    async function fetchAcct(): Promise<AccountInfo> {
      const r = await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${userToken}` } },
        appleEnv,
      )
      expect(r.status).toBe(200)
      return (await r.json()) as AccountInfo
    }

    // 0. Invalid/untrusted outer JWS rejected with 401
    const badWebhook = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: 'bad.jws.payload' }),
      },
      appleEnv,
    )
    expect(badWebhook.status).toBe(401)

    // 0b. TEST notification succeeds
    const testPayload = await signTestAppleJws(pki, {
      notificationType: 'TEST',
      notificationUUID: 'notif_test_1',
      version: '2.0',
      signedDate: now,
    })
    const testResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: testPayload }),
      },
      appleEnv,
    )
    expect(testResp.status).toBe(200)
    expect(await testResp.json()).toEqual({ received: true, test: true })

    // 1. SUBSCRIBED resolves user purely via reversible appAccountToken (no prior /verify call!)
    const subUuid = 'notif_sub_1'
    const subResp = await sendNotification({
      notificationType: 'SUBSCRIBED',
      subtype: 'INITIAL_BUY',
      notificationUUID: subUuid,
      renewal: { autoRenewStatus: 1 },
    })
    expect(subResp.status).toBe(200)
    expect(await subResp.json()).toEqual({ received: true })

    // Duplicate notificationUUID is idempotent
    const dupResp = await sendNotification({
      notificationType: 'SUBSCRIBED',
      subtype: 'INITIAL_BUY',
      notificationUUID: subUuid,
    })
    expect(dupResp.status).toBe(200)
    expect(await dupResp.json()).toEqual({ received: true, duplicate: true })

    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      provider: 'apple',
      plan: 'premium_yearly',
      cancelAtPeriodEnd: false,
      canSubscribePolar: false,
    })

    // 2. DID_CHANGE_RENEWAL_STATUS (AUTO_RENEW_DISABLED) sets cancelAtPeriodEnd=true while keeping access
    expect(
      (
        await sendNotification({
          notificationType: 'DID_CHANGE_RENEWAL_STATUS',
          subtype: 'AUTO_RENEW_DISABLED',
          renewal: { autoRenewStatus: 0 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      cancelAtPeriodEnd: true,
    })

    // 2b. AUTO_RENEW_ENABLED clears cancelAtPeriodEnd
    expect(
      (
        await sendNotification({
          notificationType: 'DID_CHANGE_RENEWAL_STATUS',
          subtype: 'AUTO_RENEW_ENABLED',
          renewal: { autoRenewStatus: 1 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      cancelAtPeriodEnd: false,
    })

    // 3. DID_FAIL_TO_RENEW (GRACE_PERIOD) -> past_due with syncEnabled=true during grace
    const graceEnd = now + 7 * DAY_MS
    expect(
      (
        await sendNotification({
          notificationType: 'DID_FAIL_TO_RENEW',
          subtype: 'GRACE_PERIOD',
          renewal: { autoRenewStatus: 1, gracePeriodExpiresDate: graceEnd, isInBillingRetryPeriod: true },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'past_due',
      syncEnabled: true,
      provider: 'apple',
      expiresAt: graceEnd,
    })

    // 4. GRACE_PERIOD_EXPIRED -> past_due with syncEnabled=false
    expect(
      (
        await sendNotification({
          notificationType: 'GRACE_PERIOD_EXPIRED',
          renewal: { autoRenewStatus: 1, gracePeriodExpiresDate: now - 1000 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'past_due',
      syncEnabled: false,
      provider: 'apple',
    })

    // 5. DID_RENEW recovers back to active with extended expiry
    const renewedEnd = now + 730 * DAY_MS
    expect(
      (
        await sendNotification({
          notificationType: 'DID_RENEW',
          subtype: 'BILLING_RECOVERY',
          txOverrides: { expiresDate: renewedEnd },
          renewal: { autoRenewStatus: 1 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'active',
      syncEnabled: true,
      expiresAt: renewedEnd,
      cancelAtPeriodEnd: false,
    })

    // 6. REFUND immediately pauses sync & blocks /v1/sync with 402
    expect(
      (
        await sendNotification({
          notificationType: 'REFUND',
          txOverrides: { revocationDate: now - 500, revocationReason: 0 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
      provider: 'apple',
    })
    const blockedSync = await callWorker(
      'https://sync.example.com/v1/sync',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${userToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'ios-1', sinceSeq: 0, ops: [] }),
      },
      appleEnv,
    )
    expect(blockedSync.status).toBe(402)
    expect(await blockedSync.json()).toMatchObject({ error: 'subscription_required', state: 'expired' })

    // 7. EXPIRED keeps sync paused
    expect(
      (
        await sendNotification({
          notificationType: 'EXPIRED',
          subtype: 'VOLUNTARY',
          txOverrides: { expiresDate: now - 1000 },
        })
      ).status,
    ).toBe(200)
    expect((await fetchAcct()).entitlement).toMatchObject({
      state: 'expired',
      syncEnabled: false,
    })
  })

  it('never overwrites an active Polar subscription with a stale Apple EXPIRED/REFUND webhook', async () => {
    const userId = 'usr_polar_protected'
    const token = await createUser(userId, 'polar-prot@example.com')
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()
    const futureEnd = now + 300 * DAY_MS

    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       ) VALUES (?1, 'active', 'premium_yearly', 'polar', 'cust_p_1', 'sub_p_1', ?2, 0, NULL, 'orig_old_apple', ?3)`,
    )
      .bind(userId, futureEnd, now)
      .run()

    const signedTransactionInfo = await signTestAppleJws(pki, {
      transactionId: 'tx_stale_apple',
      originalTransactionId: 'orig_old_apple',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: now - 1000,
      signedDate: now,
    })
    const signedPayload = await signTestAppleJws(pki, {
      notificationType: 'EXPIRED',
      notificationUUID: 'notif_stale_apple_1',
      version: '2.0',
      signedDate: now,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo,
      },
    })

    const resp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload }),
      },
      appleEnv,
    )
    expect(resp.status).toBe(200)
    expect(await resp.json()).toMatchObject({
      received: true,
      ignored: true,
      reason: 'active_polar_subscription',
    })

    const acct = (await (
      await callWorker(
        'https://sync.example.com/v1/account',
        { headers: { Authorization: `Bearer ${token}` } },
        appleEnv,
      )
    ).json()) as AccountInfo
    expect(acct.entitlement).toMatchObject({
      state: 'active',
      provider: 'polar',
      syncEnabled: true,
    })
  })

  it('serves Privacy Policy (/privacy), Terms of Use (/terms), and Support (/support) pages for App Store & Google Play compliance', async () => {
    const appleEnv = makeAppleEnv(pki)

    const privacy = await callWorker('https://sync.example.com/privacy', undefined, appleEnv)
    expect(privacy.status).toBe(200)
    expect(privacy.headers.get('Content-Type')).toContain('text/html')
    const privacyHtml = await privacy.text()
    expect(privacyHtml).toContain('Privacy Policy')
    expect(privacyHtml).toContain('Cloud Sync &rarr; Account &rarr; Delete cloud account')
    expect(privacyHtml).toContain('Android')
    expect(privacyHtml).toContain('https://rem-sync.shettyh.fyi/premium')
    expect(privacyHtml).toContain('mailto:manjunathshetty@live.com')
    expect(privacyHtml).not.toContain('/cloud')
    expect(privacyHtml).not.toMatch(/polar/i)

    const terms = await callWorker('https://sync.example.com/terms', undefined, appleEnv)
    expect(terms.status).toBe(200)
    expect(terms.headers.get('Content-Type')).toContain('text/html')
    const termsHtml = await terms.text()
    expect(termsHtml).toContain('Terms of Use')
    expect(termsHtml).toContain('stdeula')
    expect(termsHtml).toContain('Google Play')
    expect(termsHtml).toContain('https://rem-sync.shettyh.fyi/premium')
    expect(termsHtml).toContain('mailto:manjunathshetty@live.com')
    expect(termsHtml).not.toContain('/cloud')
    expect(termsHtml).not.toMatch(/polar/i)

    const support = await callWorker('https://sync.example.com/support', undefined, appleEnv)
    expect(support.status).toBe(200)
    expect(support.headers.get('Content-Type')).toContain('text/html')
    const supportHtml = await support.text()
    expect(supportHtml).toContain('Support')
    expect(supportHtml).toContain('mailto:manjunathshetty@live.com')
    expect(supportHtml).toContain('Restore purchases')
    expect(supportHtml).toContain('Google Play')
    expect(supportHtml).toContain('Delete cloud account')
    expect(supportHtml).toContain('https://rem-sync.shettyh.fyi/premium')
    expect(supportHtml).not.toContain('/cloud')
    expect(supportHtml).not.toMatch(/polar/i)
  })

  it('accepts 6-day-old ASN v2 retries within 8-day window, fails closed on malformed APPLE_APP_ID, and validates webhook originalTransactionId & renewalInfo match', async () => {
    const raw16 = new Uint8Array([
      0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x11, 0x22,
      0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0x02,
    ])
    const userId = `usr_${encodeBase64Url(raw16)}`
    await createUser(userId, 'retry-window@example.com')
    const appAccountToken = await deriveAppleAppAccountToken(userId)
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()

    // Malformed APPLE_APP_ID (e.g. "id123") fails closed with 503
    const badAppIdResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: 'a.b.c' }),
      },
      makeAppleEnv(pki, { APPLE_APP_ID: 'id6740123456' }),
    )
    expect(badAppIdResp.status).toBe(503)
    expect(await badAppIdResp.json()).toMatchObject({ error: 'apple_webhook_not_configured' })

    // 6-day-old retry (144h, inside Apple's 157h retry window / 8-day cap) is accepted
    const retrySignedDate = now - 6 * DAY_MS
    const retryTx = await signTestAppleJws(pki, {
      transactionId: 'tx_retry_6d',
      originalTransactionId: 'orig_retry_6d',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken,
      expiresDate: now + 359 * DAY_MS,
      signedDate: retrySignedDate,
    })
    const retryOuter = await signTestAppleJws(pki, {
      notificationType: 'SUBSCRIBED',
      notificationUUID: 'notif_retry_6d',
      version: '2.0',
      signedDate: retrySignedDate,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: retryTx,
      },
    })
    const retryResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: retryOuter }),
      },
      appleEnv,
    )
    expect(retryResp.status).toBe(200)
    expect(await retryResp.json()).toEqual({ received: true })

    // 9-day-old webhook rejected with 401 jws_signed_date_too_old
    const oldOuter = await signTestAppleJws(pki, {
      notificationType: 'TEST',
      notificationUUID: 'notif_retry_9d',
      version: '2.0',
      signedDate: now - 9 * DAY_MS,
    })
    const oldResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: oldOuter }),
      },
      appleEnv,
    )
    expect(oldResp.status).toBe(401)
    expect(await oldResp.json()).toMatchObject({ error: 'jws_signed_date_too_old' })

    // Missing originalTransactionId on webhook returns 400
    const noOrigTx = await signTestAppleJws(pki, {
      transactionId: 'tx_no_orig',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: now + 30 * DAY_MS,
      signedDate: now,
    })
    const noOrigOuter = await signTestAppleJws(pki, {
      notificationType: 'SUBSCRIBED',
      notificationUUID: 'notif_no_orig',
      version: '2.0',
      signedDate: now,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: noOrigTx,
      },
    })
    const noOrigResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: noOrigOuter }),
      },
      appleEnv,
    )
    expect(noOrigResp.status).toBe(400)
    expect(await noOrigResp.json()).toMatchObject({ error: 'missing_original_transaction_id' })

    // Mismatched signedRenewalInfo.originalTransactionId returns 400
    const goodTx = await signTestAppleJws(pki, {
      transactionId: 'tx_ren_mm',
      originalTransactionId: 'orig_ren_a',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: now + 30 * DAY_MS,
      signedDate: now,
    })
    const mismatchedRenewal = await signTestAppleJws(pki, {
      originalTransactionId: 'orig_ren_b',
      autoRenewStatus: 0,
      signedDate: now,
    })
    const mmOuter = await signTestAppleJws(pki, {
      notificationType: 'DID_CHANGE_RENEWAL_STATUS',
      notificationUUID: 'notif_ren_mm',
      version: '2.0',
      signedDate: now,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: goodTx,
        signedRenewalInfo: mismatchedRenewal,
      },
    })
    const mmResp = await callWorker(
      'https://sync.example.com/v1/webhooks/apple',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedPayload: mmOuter }),
      },
      appleEnv,
    )
    expect(mmResp.status).toBe(400)
    expect(await mmResp.json()).toMatchObject({ error: 'renewal_info_transaction_mismatch' })
  })

  it('permits post-deletion Restore Purchases, guards stale expired/revoked /verify, protects Polar/complimentary rows, and rejects exact refunded transactionId', async () => {
    const appleEnv = makeAppleEnv(pki)
    const now = Date.now()
    const futureEnd = now + 365 * DAY_MS

    // 1. Reversible user A owns an unlinked transaction; while A exists, B is rejected (403).
    //    After A deletes their account, B can restore the paid transaction cleanly (200).
    const rawA = new Uint8Array([
      0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x41, 0x38,
      0x91, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38,
    ])
    const userA = `usr_${encodeBase64Url(rawA)}`
    const tokenA = await createUser(userA, 'restore-a@example.com')
    const tokenAUuid = await deriveAppleAppAccountToken(userA)
    const userB = 'usr_restore_target_b'
    const tokenB = await createUser(userB, 'restore-b@example.com')

    const restoreJws = await signTestAppleJws(pki, {
      transactionId: 'tx_restore_1',
      originalTransactionId: 'orig_restore_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: tokenAUuid,
      expiresDate: futureEnd,
      signedDate: now - 5_000,
    })

    const hijackBeforeDelete = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenB}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: restoreJws }),
      },
      appleEnv,
    )
    expect(hijackBeforeDelete.status).toBe(403)
    expect(await hijackBeforeDelete.json()).toMatchObject({ error: 'app_account_token_mismatch' })

    // Verify on A, then delete A
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/billing/apple/verify',
          {
            method: 'POST',
            headers: { Authorization: `Bearer ${tokenA}`, 'Content-Type': 'application/json' },
            body: JSON.stringify({ signedTransactionInfo: restoreJws }),
          },
          appleEnv,
        )
      ).status,
    ).toBe(200)
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/account',
          { method: 'DELETE', headers: { Authorization: `Bearer ${tokenA}` } },
          appleEnv,
        )
      ).status,
    ).toBe(200)

    const restoreAfterDelete = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenB}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: restoreJws }),
      },
      appleEnv,
    )
    expect(restoreAfterDelete.status).toBe(200)
    expect(((await restoreAfterDelete.json()) as AccountInfo).entitlement).toMatchObject({
      state: 'active',
      provider: 'apple',
      syncEnabled: true,
    })

    // 2. Exact refunded transactionId is rejected even when a replayed JWS carries a slightly newer signedDate
    const refundTx = await signTestAppleJws(pki, {
      transactionId: 'tx_restore_1',
      originalTransactionId: 'orig_restore_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: tokenAUuid,
      expiresDate: futureEnd,
      revocationDate: now,
      signedDate: now,
    })
    const refundNotif = await signTestAppleJws(pki, {
      notificationType: 'REFUND',
      notificationUUID: 'notif_restore_refund_1',
      version: '2.0',
      signedDate: now,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: refundTx,
      },
    })
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/webhooks/apple',
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ signedPayload: refundNotif }),
          },
          appleEnv,
        )
      ).status,
    ).toBe(200)

    const sameTxIdNewerSigned = await signTestAppleJws(pki, {
      transactionId: 'tx_restore_1',
      originalTransactionId: 'orig_restore_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: await deriveAppleAppAccountToken(userB),
      expiresDate: futureEnd,
      signedDate: now + 5_000,
    })
    const blockedSameTxId = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${tokenB}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: sameTxIdNewerSigned }),
      },
      appleEnv,
    )
    expect(blockedSameTxId.status).toBe(403)
    expect(await blockedSameTxId.json()).toMatchObject({ error: 'transaction_revoked' })

    // Stale REFUND_REVERSED (older than revoked_at) cannot clear the newer refund watermark
    const staleRevTx = await signTestAppleJws(pki, {
      transactionId: 'tx_restore_1',
      originalTransactionId: 'orig_restore_1',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: futureEnd,
      signedDate: now - 10_000,
    })
    const staleRevOuter = await signTestAppleJws(pki, {
      notificationType: 'REFUND_REVERSED',
      notificationUUID: 'notif_stale_rev_rev',
      version: '2.0',
      signedDate: now - 10_000,
      data: {
        bundleId: 'com.shettyh.rem',
        environment: 'Production',
        signedTransactionInfo: staleRevTx,
      },
    })
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/webhooks/apple',
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ signedPayload: staleRevOuter }),
          },
          appleEnv,
        )
      ).status,
    ).toBe(200)
    const stillRevokedRow = await TEST_ENV.DB!.prepare(
      'SELECT revoked_at FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
    )
      .bind('orig_restore_1')
      .first<{ revoked_at: number }>()
    expect(stillRevokedRow?.revoked_at).toBe(now)

    // 3. Stale expired & revoked Year-1 JWS on /verify must NOT wipe past_due grace, Year-2 renewal, or Polar row
    const yr2User = 'usr_apple_yr2'
    const yr2Token = await createUser(yr2User, 'yr2@example.com')
    const yr2Uuid = await deriveAppleAppAccountToken(yr2User)
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, original_transaction_id, updated_at
       ) VALUES (?1, 'past_due', 'premium_yearly', 'apple', ?2, 'orig_yr2', ?3, 0, 'orig_yr2', ?4)`,
    )
      .bind(yr2User, yr2Uuid, now + 7 * DAY_MS, now)
      .run()

    const staleExpiredYr1 = await signTestAppleJws(pki, {
      transactionId: 'tx_yr1_exp',
      originalTransactionId: 'orig_yr2',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: yr2Uuid,
      expiresDate: now - 10_000,
      signedDate: now - 10_000,
    })
    const expResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${yr2Token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: staleExpiredYr1 }),
      },
      appleEnv,
    )
    expect(expResp.status).toBe(400)
    expect(await expResp.json()).toMatchObject({ error: 'transaction_expired' })

    const graceAfter = await TEST_ENV.DB!.prepare(
      'SELECT status, current_period_end, updated_at FROM user_entitlements WHERE user_id = ?1',
    )
      .bind(yr2User)
      .first<{ status: string; current_period_end: number; updated_at: number }>()
    expect(graceAfter).toEqual({
      status: 'past_due',
      current_period_end: now + 7 * DAY_MS,
      updated_at: now,
    })

    // Older revoked Year-1 JWS also preserves newer Year-2 active row
    await TEST_ENV.DB!.prepare(
      `UPDATE user_entitlements SET status = 'active', current_period_end = ?2, updated_at = ?3 WHERE user_id = ?1`,
    )
      .bind(yr2User, now + 365 * DAY_MS, now)
      .run()
    const staleRevokedYr1 = await signTestAppleJws(pki, {
      transactionId: 'tx_yr1_rev',
      originalTransactionId: 'orig_yr2',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      appAccountToken: yr2Uuid,
      expiresDate: now - 5000,
      revocationDate: now - 60_000,
      signedDate: now - 60_000,
    })
    const staleRevResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${yr2Token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: staleRevokedYr1 }),
      },
      appleEnv,
    )
    expect(staleRevResp.status).toBe(403)
    const yr2RowAfter = await TEST_ENV.DB!.prepare(
      'SELECT status, current_period_end, updated_at FROM user_entitlements WHERE user_id = ?1',
    )
      .bind(yr2User)
      .first<{ status: string; current_period_end: number; updated_at: number }>()
    expect(yr2RowAfter).toEqual({
      status: 'active',
      current_period_end: now + 365 * DAY_MS,
      updated_at: now,
    })

    // 4. Active/past_due Polar row & active complimentary (provider=NULL) row protected from /verify clobbering
    const polarUser = 'usr_verify_polar_guard'
    const polarToken = await createUser(polarUser, 'vpg@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, original_transaction_id, updated_at
       ) VALUES (?1, 'past_due', 'premium_yearly', 'polar', 'cus_vpg', 'sub_vpg', ?2, 'orig_vpg_legacy', ?3)`,
    )
      .bind(polarUser, now + 5 * DAY_MS, now)
      .run()

    // Expired Apple JWS carrying legacy original_transaction_id must NOT mutate provider='polar' row
    const polarLegacyExp = await signTestAppleJws(pki, {
      transactionId: 'tx_vpg_exp',
      originalTransactionId: 'orig_vpg_legacy',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: now - 1000,
      signedDate: now + 1000,
    })
    expect(
      (
        await callWorker(
          'https://sync.example.com/v1/billing/apple/verify',
          {
            method: 'POST',
            headers: { Authorization: `Bearer ${polarToken}`, 'Content-Type': 'application/json' },
            body: JSON.stringify({ signedTransactionInfo: polarLegacyExp }),
          },
          appleEnv,
        )
      ).status,
    ).toBe(400)
    expect(
      (
        await TEST_ENV.DB!.prepare(
          'SELECT provider, status FROM user_entitlements WHERE user_id = ?1',
        )
          .bind(polarUser)
          .first()
      ),
    ).toEqual({ provider: 'polar', status: 'past_due' })

    const activeOverPolar = await signTestAppleJws(pki, {
      transactionId: 'tx_vpg_new',
      originalTransactionId: 'orig_vpg_new',
      bundleId: 'com.shettyh.rem',
      productId: 'com.shettyh.rem.premium.yearly',
      environment: 'Production',
      expiresDate: futureEnd,
      signedDate: now + 2000,
    })
    const polarGuardResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${polarToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: activeOverPolar }),
      },
      appleEnv,
    )
    expect(polarGuardResp.status).toBe(409)
    expect(await polarGuardResp.json()).toMatchObject({ error: 'already_subscribed_polar' })

    const compUser = 'usr_verify_comp_guard'
    const compToken = await createUser(compUser, 'vcg@example.com')
    await TEST_ENV.DB!.prepare(
      `INSERT INTO user_entitlements(user_id, status, plan, provider, current_period_end, updated_at)
       VALUES (?1, 'active', 'vip', NULL, NULL, ?2)`,
    )
      .bind(compUser, now)
      .run()
    const compGuardResp = await callWorker(
      'https://sync.example.com/v1/billing/apple/verify',
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${compToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ signedTransactionInfo: activeOverPolar }),
      },
      appleEnv,
    )
    expect(compGuardResp.status).toBe(409)
    expect(await compGuardResp.json()).toMatchObject({ error: 'already_subscribed' })
  })

  it('enforces strict X.509 DER checks (sigAlg match, RFC 5758 params, critical extensions, VLQ/BigInt OIDs, calendar dates, unused KU bits, negative ECDSA sig, 2-cert ordering)', async () => {
    const now = Date.now()
    const payload = { originalTransactionId: 'orig_x509', signedDate: now }

    // Helper to build a custom leaf signed by pki.intermediateKeyPair
    const leafKp = (await crypto.subtle.generateKey(
      { name: 'ECDSA', namedCurve: 'P-256' },
      true,
      ['sign', 'verify'],
    )) as CryptoKeyPair
    const leafSpki = new Uint8Array(
      (await crypto.subtle.exportKey('spki', leafKp.publicKey)) as ArrayBuffer,
    )
    const signLeafJws = async (leafDer: Uint8Array, omitRoot = false): Promise<string> => {
      const x5c = omitRoot
        ? [encodeBase64Std(leafDer), pki.intermediateDerB64]
        : [encodeBase64Std(leafDer), pki.intermediateDerB64, pki.rootDerB64]
      const h = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify({ alg: 'ES256', x5c })))
      const p = encodeBase64Url(TEXT_ENCODER.encode(JSON.stringify(payload)))
      const sig = new Uint8Array(
        await crypto.subtle.sign(
          { name: 'ECDSA', hash: 'SHA-256' },
          leafKp.privateKey,
          TEXT_ENCODER.encode(`${h}.${p}`),
        ),
      )
      return `${h}.${p}.${encodeBase64Url(sig)}`
    }

    const baseExts = [
      derSeq(derOid('2.5.29.19'), derTlv(0x01, new Uint8Array([0xff])), derTlv(0x04, derSeq())),
      derKeyUsageExtension({ digitalSignature: true }),
      derMarkerExtension(OID_APPLE_APP_STORE_LEAF),
    ]
    const buildCustomLeaf = async (opts: {
      tbsSigAlg?: Uint8Array
      outerSigAlg?: Uint8Array
      validity?: Uint8Array
      exts?: Uint8Array[]
      derSigOverride?: Uint8Array
    }): Promise<Uint8Array> => {
      const ecdsa256 = derSeq(derOid('1.2.840.10045.4.3.2'))
      const tbs = derSeq(
        derTlv(0xa0, derInt(new Uint8Array([0x02]))),
        derInt(new Uint8Array([0x09])),
        opts.tbsSigAlg ?? ecdsa256,
        derCnName('Test Apple WWDR CA - G6'),
        opts.validity ?? derSeq(derGeneralizedTime(now - DAY_MS), derGeneralizedTime(now + DAY_MS)),
        derCnName('Custom Leaf'),
        leafSpki,
        derTlv(0xa3, derSeq(...(opts.exts ?? baseExts))),
      )
      const rawSig = new Uint8Array(
        await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, pki.intermediateKeyPair.privateKey, tbs),
      )
      return derSeq(
        tbs,
        opts.outerSigAlg ?? ecdsa256,
        derBitString(opts.derSigOverride ?? p1363ToDerEcdsa(rawSig)),
      )
    }

    // 1. Large arc-2 VLQ OID (2.999.1 -> sub0=1079 -> 0x88 0x37) & 128-bit UUID OID (2.25.<big>) accepted when non-critical
    const arc2OidNode = derTlv(0x06, new Uint8Array([0x88, 0x37, 0x01]))
    const uuidOidNode = derTlv(
      0x06,
      new Uint8Array([
        0x69, // 2*40 + 25 = 105
        0x81, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f, // > Number.MAX_SAFE_INTEGER
      ]),
    )
    const knownCritEku = derSeq(
      derOid('2.5.29.37'),
      derTlv(0x01, new Uint8Array([0xff])),
      derTlv(0x04, derSeq(derOid('1.3.6.1.5.5.7.3.3'))),
    )
    const validBigOidLeaf = await buildCustomLeaf({
      exts: [
        ...baseExts,
        derSeq(arc2OidNode, derTlv(0x04, new Uint8Array([0x05, 0x00]))),
        derSeq(uuidOidNode, derTlv(0x04, new Uint8Array([0x05, 0x00]))),
        knownCritEku,
      ],
    })
    expect(
      (await verifyAppleJws(await signLeafJws(validBigOidLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      })).ok,
    ).toBe(true)

    // 2. Non-canonical OID with leading 0x80 rejected
    const badOidLeaf = await buildCustomLeaf({
      exts: [
        ...baseExts,
        derSeq(derTlv(0x06, new Uint8Array([0x55, 0x80, 0x01])), derTlv(0x04, new Uint8Array([0x05, 0x00]))),
      ],
    })
    expect(
      await verifyAppleJws(await signLeafJws(badOidLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 3. Unknown critical extension rejected
    const unknownCritLeaf = await buildCustomLeaf({
      exts: [
        ...baseExts,
        derSeq(derOid('1.2.3.4.5.99'), derTlv(0x01, new Uint8Array([0xff])), derTlv(0x04, new Uint8Array([0x05, 0x00]))),
      ],
    })
    expect(
      await verifyAppleJws(await signLeafJws(unknownCritLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 4. Non-BOOLEAN extFields[1] in 3-field extension rejected
    const badCritTagLeaf = await buildCustomLeaf({
      exts: [
        ...baseExts,
        derSeq(derOid('1.2.3.4.5.98'), derTlv(0x02, new Uint8Array([0x01])), derTlv(0x04, new Uint8Array([0x05, 0x00]))),
      ],
    })
    expect(
      await verifyAppleJws(await signLeafJws(badCritTagLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 5. Outer vs TBS signatureAlgorithm mismatch rejected
    const mismatchSigAlgLeaf = await buildCustomLeaf({
      tbsSigAlg: derSeq(derOid('1.2.840.10045.4.3.2')),
      outerSigAlg: derSeq(derOid('1.2.840.10045.4.3.3')),
    })
    expect(
      await verifyAppleJws(await signLeafJws(mismatchSigAlgLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 6. ECDSA signatureAlgorithm with trailing NULL parameter (violates RFC 5758 §3.2) rejected
    const ecdsaWithNull = derSeq(derOid('1.2.840.10045.4.3.2'), new Uint8Array([0x05, 0x00]))
    const nullParamLeaf = await buildCustomLeaf({
      tbsSigAlg: ecdsaWithNull,
      outerSigAlg: ecdsaWithNull,
    })
    expect(
      await verifyAppleJws(await signLeafJws(nullParamLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 7. Out-of-range calendar date (Feb 30) rejected
    const badDateLeaf = await buildCustomLeaf({
      validity: derSeq(
        derTlv(0x18, TEXT_ENCODER.encode('20260230000000Z')),
        derGeneralizedTime(now + DAY_MS),
      ),
    })
    expect(
      await verifyAppleJws(await signLeafJws(badDateLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 8. Non-zero unused bits in KeyUsage rejected
    const badKuLeaf = await buildCustomLeaf({
      exts: [
        baseExts[0],
        derSeq(
          derOid('2.5.29.15'),
          derTlv(0x01, new Uint8Array([0xff])),
          derTlv(0x04, derBitString(new Uint8Array([0x81]), 1)),
        ),
        baseExts[2],
      ],
    })
    expect(
      await verifyAppleJws(await signLeafJws(badKuLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 9. Negative DER ECDSA signature integer rejected
    const negSigLeaf = await buildCustomLeaf({
      derSigOverride: derSeq(derTlv(0x02, new Uint8Array([0x80, 0x01])), derTlv(0x02, new Uint8Array([0x01]))),
    })
    expect(
      await verifyAppleJws(await signLeafJws(negSigLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_chain_signature_invalid' })

    // 10. Non-minimal DER long-form length (0x81 0x02) & high-tag form (0x1f) rejected
    const nonMinimalLenLeaf = await buildCustomLeaf({
      exts: [
        ...baseExts,
        derSeq(derOid('1.2.3.4.5.97'), new Uint8Array([0x04, 0x81, 0x02, 0x05, 0x00])),
      ],
    })
    expect(
      await verifyAppleJws(await signLeafJws(nonMinimalLenLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    const highTagLeaf = await buildCustomLeaf({
      exts: [...baseExts, new Uint8Array([0x1f, 0x20, 0x00])],
    })
    expect(
      await verifyAppleJws(await signLeafJws(highTagLeaf), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'invalid_x5c_certificate' })

    // 11. 2-cert chain runs cheap leaf OID check BEFORE verifying intermediate/root signatures
    const noOidLeaf = await buildCustomLeaf({
      exts: [baseExts[0], baseExts[1]],
      derSigOverride: derSeq(derTlv(0x02, new Uint8Array([0x01])), derTlv(0x02, new Uint8Array([0x01]))),
    })
    expect(
      await verifyAppleJws(await signLeafJws(noOidLeaf, true), undefined, {
        trustedRootsDer: [pki.rootDer],
        nowMs: now,
      }),
    ).toEqual({ ok: false, error: 'x5c_missing_apple_leaf_oid' })
  })
})
