import {
  decodeBase64Url,
  decodeBase64UrlToString,
  encodeBase64Url,
  sha256HexBytes,
} from './auth'
import { closeUserWebSocketsBestEffort, getAccountInfo } from './entitlements'
import { BodyTooLargeError, noStoreJson, readJsonWithCap } from './http'
import type { AppleVerifyRequest, Env } from './types'

const TEXT_ENCODER = new TextEncoder()
const TEXT_DECODER = new TextDecoder()

/**
 * Official Apple Root CA - G3 (DER, base64).
 * Subject/Issuer: CN=Apple Root CA - G3, OU=Apple Certification Authority, O=Apple Inc., C=US
 * Validity: 2014-04-30 to 2039-04-30, ECDSA P-384 (secp384r1)
 * SHA-256: 63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179
 */
export const APPLE_ROOT_CA_G3_DER_B64 =
  'MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwSQXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcNMTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBSb290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtfTjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySrMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gAMGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM6BgD56KyKA=='

const MAX_CERT_DER_BYTES = 16 * 1024
const MAX_VERIFY_BODY_BYTES = 64 * 1024
const MAX_WEBHOOK_BODY_BYTES = 256 * 1024
const FUTURE_SIGNED_DATE_LEEWAY_MS = 5 * 60 * 1000
/** Covers Apple Production ASN v2's 157h retry schedule (1, 12, 24, 48, 72h with unchanged signedDate). */
const MAX_WEBHOOK_SIGNED_DATE_AGE_MS = 8 * 24 * 60 * 60 * 1000
const MAX_VERIFY_SIGNED_DATE_AGE_MS = 400 * 24 * 60 * 60 * 1000
const MAX_OID_CONTENT_BYTES = 128
const MAX_OID_ARC_BYTES = 20
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const BASE64URL_22_RE = /^[A-Za-z0-9_-]{22}$/

const OID_EC_PUBLIC_KEY = '1.2.840.10045.2.1'
const OID_KEY_USAGE = '2.5.29.15'
const OID_BASIC_CONSTRAINTS = '2.5.29.19'
/** Apple App Store & Mac App Store Receipt / JWS Signing Leaf Extension OID. */
export const OID_APPLE_APP_STORE_LEAF = '1.2.840.113635.100.6.11.1'
/** Apple Worldwide Developer Relations (WWDR) Intermediate CA Extension OID. */
export const OID_APPLE_WWDR_INTERMEDIATE = '1.2.840.113635.100.6.2.1'

/** RFC 5280 & Apple PKI extensions permitted to carry `critical = TRUE`. */
const ALLOWED_CRITICAL_EXTENSION_OIDS = new Set([
  OID_KEY_USAGE, // 2.5.29.15 Key Usage
  OID_BASIC_CONSTRAINTS, // 2.5.29.19 Basic Constraints
  '2.5.29.37', // Extended Key Usage
  '2.5.29.14', // Subject Key Identifier
  '2.5.29.35', // Authority Key Identifier
  OID_APPLE_APP_STORE_LEAF,
  OID_APPLE_WWDR_INTERMEDIATE,
])

const ALLOWED_IN_APP_OWNERSHIP_TYPES = new Set(['PURCHASED', 'FAMILY_SHARED'])

type EcCurve = 'P-256' | 'P-384' | 'P-521'
type EcHash = 'SHA-256' | 'SHA-384' | 'SHA-512'

const CURVE_BY_OID: Record<string, EcCurve> = {
  '1.2.840.10045.3.1.7': 'P-256',
  '1.3.132.0.34': 'P-384',
  '1.3.132.0.35': 'P-521',
}

const HASH_BY_SIG_OID: Record<string, EcHash> = {
  '1.2.840.10045.4.3.2': 'SHA-256',
  '1.2.840.10045.4.3.3': 'SHA-384',
  '1.2.840.10045.4.3.4': 'SHA-512',
}

interface DerNode {
  tag: number
  headerStart: number
  contentStart: number
  end: number
}

interface ParsedKeyUsage {
  present: boolean
  digitalSignature: boolean
  keyCertSign: boolean
}

interface ParsedX509Cert {
  raw: Uint8Array
  tbsRaw: Uint8Array
  signatureAlgorithmOid: string
  signatureDerBytes: Uint8Array
  issuerRaw: Uint8Array
  subjectRaw: Uint8Array
  notBeforeMs: number
  notAfterMs: number
  spkiRaw: Uint8Array
  namedCurve: EcCurve
  isCa: boolean
  pathLenConstraint: number | null
  keyUsage: ParsedKeyUsage
  extensionOids: Set<string>
}

export interface AppleTransactionPayload {
  transactionId?: string
  originalTransactionId?: string
  bundleId?: string
  productId?: string
  environment?: string
  purchaseDate?: number
  originalPurchaseDate?: number
  expiresDate?: number
  revocationDate?: number
  revocationReason?: number
  appAccountToken?: string
  signedDate?: number
  inAppOwnershipType?: string
}

export interface AppleRenewalInfoPayload {
  originalTransactionId?: string
  autoRenewProductId?: string
  productId?: string
  autoRenewStatus?: number
  expirationIntent?: number
  gracePeriodExpiresDate?: number
  isInBillingRetryPeriod?: boolean
  environment?: string
  signedDate?: number
}

export interface AppleNotificationPayload {
  notificationType?: string
  subtype?: string
  notificationUUID?: string
  version?: string
  signedDate?: number
  data?: {
    appAppleId?: number
    bundleId?: string
    environment?: string
    signedTransactionInfo?: string
    signedRenewalInfo?: string
    status?: number
  }
}

export interface AppleJwsVerifyOptions {
  trustedRootsDer?: Uint8Array[]
  nowMs?: number
  /** Maximum permitted age of payload.signedDate relative to nowMs (default 400 days). */
  maxSignedDateAgeMs?: number
  /** When true, reject JWS payloads missing a finite signedDate. */
  requireSignedDate?: boolean
}

function nonEmptyString(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed.length > 0 ? trimmed : null
}

function finiteNumber(raw: unknown): number | null {
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : null
}

export function decodeBase64Std(input: string): Uint8Array {
  const cleaned = input.replace(/\s+/g, '')
  const binary = atob(cleaned)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return bytes
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.byteLength !== b.byteLength) return false
  let diff = 0
  for (let i = 0; i < a.byteLength; i++) {
    diff |= a[i] ^ b[i]
  }
  return diff === 0
}

function coordLenForCurve(curve: EcCurve): number {
  switch (curve) {
    case 'P-256':
      return 32
    case 'P-384':
      return 48
    case 'P-521':
      return 66
  }
}

// ─── Minimal Strict ASN.1 DER Parser ─────────────────────────────────────────

function readDerNode(bytes: Uint8Array, offset: number, limit: number): DerNode {
  if (offset + 2 > limit) {
    throw new Error('der_truncated_header')
  }
  const tag = bytes[offset]
  if ((tag & 0x1f) === 0x1f) {
    throw new Error('der_unsupported_high_tag')
  }
  const lenByte = bytes[offset + 1]
  let contentStart = offset + 2
  let length = 0

  if ((lenByte & 0x80) === 0) {
    length = lenByte
  } else {
    const numOctets = lenByte & 0x7f
    if (numOctets === 0 || numOctets > 4) {
      throw new Error('der_invalid_length')
    }
    if (contentStart + numOctets > limit) {
      throw new Error('der_truncated_length')
    }
    if (bytes[contentStart] === 0x00) {
      throw new Error('der_non_canonical_length')
    }
    for (let i = 0; i < numOctets; i++) {
      length = length * 256 + bytes[contentStart + i]
    }
    if (length < 0x80) {
      throw new Error('der_non_canonical_length')
    }
    contentStart += numOctets
  }

  const end = contentStart + length
  if (!Number.isSafeInteger(length) || length < 0 || end > limit) {
    throw new Error('der_length_out_of_bounds')
  }

  return { tag, headerStart: offset, contentStart, end }
}

function readDerChildren(bytes: Uint8Array, container: DerNode): DerNode[] {
  const children: DerNode[] = []
  let pos = container.contentStart
  while (pos < container.end) {
    const node = readDerNode(bytes, pos, container.end)
    children.push(node)
    pos = node.end
  }
  if (pos !== container.end) {
    throw new Error('der_trailing_bytes')
  }
  return children
}

function decodeOid(bytes: Uint8Array, node: DerNode): string {
  const contentLen = node.end - node.contentStart
  if (node.tag !== 0x06 || contentLen <= 0 || contentLen > MAX_OID_CONTENT_BYTES) {
    throw new Error('der_invalid_oid')
  }
  const subids: bigint[] = []
  let value = 0n
  let arcBytes = 0
  let inArc = false
  for (let i = node.contentStart; i < node.end; i++) {
    const b = bytes[i]
    if (!inArc && b === 0x80) {
      throw new Error('der_non_canonical_oid')
    }
    arcBytes += 1
    if (arcBytes > MAX_OID_ARC_BYTES) {
      throw new Error('der_oid_overflow')
    }
    value = (value << 7n) | BigInt(b & 0x7f)
    inArc = true
    if ((b & 0x80) === 0) {
      subids.push(value)
      value = 0n
      arcBytes = 0
      inArc = false
    }
  }
  if (inArc || subids.length === 0) {
    throw new Error('der_truncated_oid')
  }
  const sub0 = subids[0]
  const firstTwo: [bigint, bigint] =
    sub0 < 40n ? [0n, sub0] : sub0 < 80n ? [1n, sub0 - 40n] : [2n, sub0 - 80n]
  const arcs: string[] = [firstTwo[0].toString(), firstTwo[1].toString()]
  for (let i = 1; i < subids.length; i++) {
    arcs.push(subids[i].toString())
  }
  return arcs.join('.')
}

function checkedUtcMs(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  second: number,
): number {
  if (
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > 31 ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59
  ) {
    throw new Error('der_invalid_calendar_time')
  }
  const ms = Date.UTC(year, month - 1, day, hour, minute, second)
  const d = new Date(ms)
  if (
    d.getUTCFullYear() !== year ||
    d.getUTCMonth() !== month - 1 ||
    d.getUTCDate() !== day ||
    d.getUTCHours() !== hour ||
    d.getUTCMinutes() !== minute ||
    d.getUTCSeconds() !== second
  ) {
    throw new Error('der_invalid_calendar_time')
  }
  return ms
}

function parseAsn1TimeMs(bytes: Uint8Array, node: DerNode): number {
  const str = TEXT_DECODER.decode(bytes.subarray(node.contentStart, node.end))
  if (node.tag === 0x17) {
    // UTCTime: YYMMDDHHMMSSZ
    const match = /^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(str)
    if (!match) throw new Error('der_invalid_utc_time')
    const yy = Number.parseInt(match[1], 10)
    const year = yy >= 50 ? 1900 + yy : 2000 + yy
    return checkedUtcMs(
      year,
      Number.parseInt(match[2], 10),
      Number.parseInt(match[3], 10),
      Number.parseInt(match[4], 10),
      Number.parseInt(match[5], 10),
      Number.parseInt(match[6], 10),
    )
  }
  if (node.tag === 0x18) {
    // GeneralizedTime: YYYYMMDDHHMMSS(.fff)?Z
    const match = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\.\d+)?Z$/.exec(str)
    if (!match) throw new Error('der_invalid_generalized_time')
    return checkedUtcMs(
      Number.parseInt(match[1], 10),
      Number.parseInt(match[2], 10),
      Number.parseInt(match[3], 10),
      Number.parseInt(match[4], 10),
      Number.parseInt(match[5], 10),
      Number.parseInt(match[6], 10),
    )
  }
  throw new Error('der_unsupported_time_tag')
}

function parseDerSignedSmallInt(bytes: Uint8Array, node: DerNode): number {
  if (node.tag !== 0x02 || node.contentStart >= node.end) {
    throw new Error('der_invalid_integer')
  }
  const len = node.end - node.contentStart
  if (len > 5) {
    throw new Error('der_integer_too_large')
  }
  const first = bytes[node.contentStart]
  if ((first & 0x80) !== 0) {
    // Negative two's complement integer
    return -1
  }
  let value = 0
  for (let i = node.contentStart; i < node.end; i++) {
    value = value * 256 + bytes[i]
  }
  return value
}

function parseBasicConstraints(extnValueBytes: Uint8Array): {
  isCa: boolean
  pathLenConstraint: number | null
} {
  const seq = readDerNode(extnValueBytes, 0, extnValueBytes.byteLength)
  if (seq.tag !== 0x30 || seq.end !== extnValueBytes.byteLength) {
    throw new Error('x509_invalid_basic_constraints')
  }
  const children = readDerChildren(extnValueBytes, seq)
  let isCa = false
  let pathLenConstraint: number | null = null
  let pos = 0

  if (pos < children.length && children[pos].tag === 0x01) {
    const boolNode = children[pos]
    if (boolNode.end - boolNode.contentStart !== 1) {
      throw new Error('x509_invalid_basic_constraints')
    }
    const boolByte = extnValueBytes[boolNode.contentStart]
    if (boolByte !== 0x00 && boolByte !== 0xff) {
      throw new Error('x509_invalid_basic_constraints')
    }
    isCa = boolByte === 0xff
    pos += 1
  }

  if (pos < children.length && children[pos].tag === 0x02) {
    pathLenConstraint = parseDerSignedSmallInt(extnValueBytes, children[pos])
    pos += 1
  }

  if (pos !== children.length) {
    throw new Error('x509_invalid_basic_constraints')
  }

  return { isCa, pathLenConstraint }
}

function parseKeyUsage(extnValueBytes: Uint8Array): ParsedKeyUsage {
  const bitNode = readDerNode(extnValueBytes, 0, extnValueBytes.byteLength)
  if (bitNode.tag !== 0x03 || bitNode.end !== extnValueBytes.byteLength) {
    throw new Error('x509_invalid_key_usage')
  }
  const contentLen = bitNode.end - bitNode.contentStart
  if (contentLen < 1) {
    throw new Error('x509_invalid_key_usage')
  }
  const unusedBits = extnValueBytes[bitNode.contentStart]
  if (unusedBits > 7) {
    throw new Error('x509_invalid_key_usage')
  }
  const data = extnValueBytes.subarray(bitNode.contentStart + 1, bitNode.end)
  if (data.byteLength === 0) {
    if (unusedBits !== 0) {
      throw new Error('x509_invalid_key_usage')
    }
    return { present: true, digitalSignature: false, keyCertSign: false }
  }
  if (unusedBits > 0 && (data[data.byteLength - 1] & ((1 << unusedBits) - 1)) !== 0) {
    throw new Error('x509_invalid_key_usage')
  }
  const totalBits = data.byteLength * 8 - unusedBits
  const hasBit = (bitIndex: number): boolean => {
    if (bitIndex >= totalBits) return false
    const byteIdx = bitIndex >> 3
    const mask = 0x80 >> (bitIndex & 7)
    return (data[byteIdx] & mask) !== 0
  }
  return {
    present: true,
    digitalSignature: hasBit(0),
    keyCertSign: hasBit(5),
  }
}

function parseX509Certificate(der: Uint8Array): ParsedX509Cert {
  if (der.byteLength > MAX_CERT_DER_BYTES) {
    throw new Error('x509_cert_too_large')
  }
  const certSeq = readDerNode(der, 0, der.byteLength)
  if (certSeq.tag !== 0x30 || certSeq.end !== der.byteLength) {
    throw new Error('x509_invalid_outer_sequence')
  }
  const certFields = readDerChildren(der, certSeq)
  if (certFields.length !== 3) {
    throw new Error('x509_invalid_field_count')
  }

  const [tbsNode, sigAlgNode, sigValNode] = certFields
  if (tbsNode.tag !== 0x30 || sigAlgNode.tag !== 0x30 || sigValNode.tag !== 0x03) {
    throw new Error('x509_invalid_top_level_tags')
  }

  const sigAlgChildren = readDerChildren(der, sigAlgNode)
  if (sigAlgChildren.length < 1) {
    throw new Error('x509_missing_sig_alg_oid')
  }
  const signatureAlgorithmOid = decodeOid(der, sigAlgChildren[0])
  // RFC 5758 §3.2: ECDSA signature AlgorithmIdentifier MUST omit parameters.
  if (HASH_BY_SIG_OID[signatureAlgorithmOid] && sigAlgChildren.length !== 1) {
    throw new Error('x509_invalid_sig_alg_params')
  }

  if (sigValNode.end - sigValNode.contentStart < 2 || der[sigValNode.contentStart] !== 0x00) {
    throw new Error('x509_invalid_signature_bitstring')
  }
  const signatureDerBytes = der.subarray(sigValNode.contentStart + 1, sigValNode.end)

  const tbsChildren = readDerChildren(der, tbsNode)
  let idx = 0
  if (idx < tbsChildren.length && tbsChildren[idx].tag === 0xa0) {
    idx += 1 // optional explicit [0] version
  }
  // serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo
  if (idx + 6 > tbsChildren.length) {
    throw new Error('x509_tbs_too_short')
  }
  const tbsSigAlgNode = tbsChildren[idx + 1]
  const issuerNode = tbsChildren[idx + 2]
  const validityNode = tbsChildren[idx + 3]
  const subjectNode = tbsChildren[idx + 4]
  const spkiNode = tbsChildren[idx + 5]

  if (
    tbsSigAlgNode.tag !== 0x30 ||
    issuerNode.tag !== 0x30 ||
    validityNode.tag !== 0x30 ||
    subjectNode.tag !== 0x30 ||
    spkiNode.tag !== 0x30
  ) {
    throw new Error('x509_invalid_tbs_structure')
  }
  const outerSigAlgRaw = der.subarray(sigAlgNode.headerStart, sigAlgNode.end)
  const tbsSigAlgRaw = der.subarray(tbsSigAlgNode.headerStart, tbsSigAlgNode.end)
  if (!bytesEqual(outerSigAlgRaw, tbsSigAlgRaw)) {
    throw new Error('x509_sig_alg_mismatch')
  }

  const validityChildren = readDerChildren(der, validityNode)
  if (validityChildren.length !== 2) {
    throw new Error('x509_invalid_validity')
  }
  const notBeforeMs = parseAsn1TimeMs(der, validityChildren[0])
  const notAfterMs = parseAsn1TimeMs(der, validityChildren[1])

  const spkiChildren = readDerChildren(der, spkiNode)
  if (spkiChildren.length < 2 || spkiChildren[0].tag !== 0x30) {
    throw new Error('x509_invalid_spki')
  }
  const spkiAlgChildren = readDerChildren(der, spkiChildren[0])
  if (spkiAlgChildren.length < 2) {
    throw new Error('x509_unsupported_key_algorithm')
  }
  const keyAlgOid = decodeOid(der, spkiAlgChildren[0])
  if (keyAlgOid !== OID_EC_PUBLIC_KEY) {
    throw new Error('x509_non_ec_public_key')
  }
  const curveOid = decodeOid(der, spkiAlgChildren[1])
  const namedCurve = CURVE_BY_OID[curveOid]
  if (!namedCurve) {
    throw new Error(`x509_unsupported_curve:${curveOid}`)
  }

  let isCa = false
  let pathLenConstraint: number | null = null
  let keyUsage: ParsedKeyUsage = { present: false, digitalSignature: false, keyCertSign: false }
  const extensionOids = new Set<string>()

  for (let i = idx + 6; i < tbsChildren.length; i++) {
    const extWrapper = tbsChildren[i]
    if (extWrapper.tag !== 0xa3) continue
    const extSeqList = readDerChildren(der, extWrapper)
    if (extSeqList.length !== 1 || extSeqList[0].tag !== 0x30) {
      throw new Error('x509_invalid_extensions')
    }
    const extensions = readDerChildren(der, extSeqList[0])
    for (const ext of extensions) {
      if (ext.tag !== 0x30) {
        throw new Error('x509_invalid_extension')
      }
      const extFields = readDerChildren(der, ext)
      if (extFields.length < 2 || extFields.length > 3) {
        throw new Error('x509_invalid_extension')
      }
      const extOid = decodeOid(der, extFields[0])
      if (extensionOids.has(extOid)) {
        throw new Error('x509_duplicate_extension')
      }
      extensionOids.add(extOid)

      let isCritical = false
      if (extFields.length === 3) {
        const critNode = extFields[1]
        if (critNode.tag !== 0x01 || critNode.end - critNode.contentStart !== 1) {
          throw new Error('x509_invalid_extension_critical')
        }
        const critByte = der[critNode.contentStart]
        if (critByte !== 0x00 && critByte !== 0xff) {
          throw new Error('x509_invalid_extension_critical')
        }
        isCritical = critByte === 0xff
      }
      if (isCritical && !ALLOWED_CRITICAL_EXTENSION_OIDS.has(extOid)) {
        throw new Error('x509_unknown_critical_extension')
      }

      const valueNode = extFields[extFields.length - 1]
      if (valueNode.tag !== 0x04) {
        throw new Error('x509_invalid_extension_value')
      }
      const valueBytes = der.subarray(valueNode.contentStart, valueNode.end)

      if (extOid === OID_BASIC_CONSTRAINTS) {
        const bc = parseBasicConstraints(valueBytes)
        isCa = bc.isCa
        pathLenConstraint = bc.pathLenConstraint
      } else if (extOid === OID_KEY_USAGE) {
        keyUsage = parseKeyUsage(valueBytes)
      }
    }
  }

  return {
    raw: der,
    tbsRaw: der.subarray(tbsNode.headerStart, tbsNode.end),
    signatureAlgorithmOid,
    signatureDerBytes,
    issuerRaw: der.subarray(issuerNode.headerStart, issuerNode.end),
    subjectRaw: der.subarray(subjectNode.headerStart, subjectNode.end),
    notBeforeMs,
    notAfterMs,
    spkiRaw: der.subarray(spkiNode.headerStart, spkiNode.end),
    namedCurve,
    isCa,
    pathLenConstraint,
    keyUsage,
    extensionOids,
  }
}

function derEcdsaSignatureToP1363(derSig: Uint8Array, coordLen: number): Uint8Array {
  const seq = readDerNode(derSig, 0, derSig.byteLength)
  if (seq.tag !== 0x30 || seq.end !== derSig.byteLength) {
    throw new Error('ecdsa_invalid_der_sig')
  }
  const parts = readDerChildren(derSig, seq)
  if (parts.length !== 2 || parts[0].tag !== 0x02 || parts[1].tag !== 0x02) {
    throw new Error('ecdsa_invalid_der_integers')
  }

  const out = new Uint8Array(coordLen * 2)
  for (let i = 0; i < 2; i++) {
    let start = parts[i].contentStart
    const end = parts[i].end
    if (start >= end) {
      throw new Error('ecdsa_integer_out_of_range')
    }
    if ((derSig[start] & 0x80) !== 0) {
      throw new Error('ecdsa_negative_integer')
    }
    if (end - start > 1 && derSig[start] === 0x00) {
      if ((derSig[start + 1] & 0x80) === 0) {
        throw new Error('ecdsa_non_canonical_integer')
      }
      start += 1
    }
    const len = end - start
    if (len <= 0 || len > coordLen || (len === 1 && derSig[start] === 0x00)) {
      throw new Error('ecdsa_integer_out_of_range')
    }
    out.set(derSig.subarray(start, end), i * coordLen + (coordLen - len))
  }
  return out
}

async function verifyCertSignedBy(child: ParsedX509Cert, parent: ParsedX509Cert): Promise<boolean> {
  if (!parent.isCa) return false
  if (!parent.keyUsage.present || !parent.keyUsage.keyCertSign) return false
  if (!bytesEqual(child.issuerRaw, parent.subjectRaw)) return false

  const hash = HASH_BY_SIG_OID[child.signatureAlgorithmOid]
  if (!hash) return false

  const parentKey = await crypto.subtle.importKey(
    'spki',
    parent.spkiRaw,
    { name: 'ECDSA', namedCurve: parent.namedCurve },
    false,
    ['verify'],
  )
  const p1363Sig = derEcdsaSignatureToP1363(
    child.signatureDerBytes,
    coordLenForCurve(parent.namedCurve),
  )
  return crypto.subtle.verify(
    { name: 'ECDSA', hash },
    parentKey,
    p1363Sig,
    child.tbsRaw,
  )
}

function getTrustedRootDers(env?: Env, override?: Uint8Array[]): Uint8Array[] {
  if (override && override.length > 0) {
    return override
  }
  const envRoot = env?.APPLE_ROOT_CA_DER_B64?.trim()
  const allowUnsafe = env?.ALLOW_UNSAFE_TEST_OVERRIDES?.trim().toLowerCase() === 'true'
  if (envRoot && envRoot.length > 0 && allowUnsafe) {
    return [decodeBase64Std(envRoot)]
  }
  return [decodeBase64Std(APPLE_ROOT_CA_G3_DER_B64)]
}

/**
 * Cryptographically verify an Apple StoreKit 2 / App Store Server Notifications v2 JWS:
 * - ES256 signature with leaf P-256 public key
 * - Strict `[leaf, intermediate, root]` or `[leaf, intermediate]` chain anchored to pinned Apple Root CA - G3
 * - RFC 5280 Basic Constraints, Key Usage, pathLenConstraint, and Apple App Store leaf + WWDR intermediate OIDs
 * - Bounded `signedDate` freshness window preventing expired-certificate backdating
 */
export async function verifyAppleJws<T extends { signedDate?: number }>(
  jws: string,
  env?: Env,
  options?: AppleJwsVerifyOptions,
): Promise<{ ok: true; payload: T } | { ok: false; error: string }> {
  const parts = jws.trim().split('.')
  if (parts.length !== 3) {
    return { ok: false, error: 'invalid_jws_format' }
  }
  const [headerB64, payloadB64, signatureB64] = parts

  let header: { alg?: unknown; x5c?: unknown }
  let payload: T
  let signatureBytes: Uint8Array
  try {
    header = JSON.parse(decodeBase64UrlToString(headerB64)) as { alg?: unknown; x5c?: unknown }
    payload = JSON.parse(decodeBase64UrlToString(payloadB64)) as T
    signatureBytes = decodeBase64Url(signatureB64)
  } catch {
    return { ok: false, error: 'invalid_jws_encoding' }
  }

  if (
    !header ||
    typeof header !== 'object' ||
    Array.isArray(header) ||
    !payload ||
    typeof payload !== 'object' ||
    Array.isArray(payload)
  ) {
    return { ok: false, error: 'invalid_jws_encoding' }
  }

  if (header.alg !== 'ES256') {
    return { ok: false, error: 'unsupported_jws_alg' }
  }
  if (signatureBytes.byteLength !== 64) {
    return { ok: false, error: 'invalid_jws_signature_length' }
  }
  // Enforce exact Apple x5c chain shape: [leaf, intermediate] or [leaf, intermediate, root].
  if (
    !Array.isArray(header.x5c) ||
    (header.x5c.length !== 2 && header.x5c.length !== 3) ||
    !header.x5c.every((entry) => typeof entry === 'string' && entry.length > 0)
  ) {
    return { ok: false, error: 'invalid_x5c_chain' }
  }

  let chain: ParsedX509Cert[]
  try {
    chain = (header.x5c as string[]).map((b64) => parseX509Certificate(decodeBase64Std(b64)))
  } catch {
    return { ok: false, error: 'invalid_x5c_certificate' }
  }

  let trustedRoots: ParsedX509Cert[]
  try {
    trustedRoots = getTrustedRootDers(env, options?.trustedRootsDer).map((der) =>
      parseX509Certificate(der),
    )
  } catch {
    return { ok: false, error: 'invalid_trusted_root_config' }
  }

  const nowMs = options?.nowMs ?? Date.now()
  const signedDate = finiteNumber(payload?.signedDate)
  if (options?.requireSignedDate && signedDate === null) {
    return { ok: false, error: 'missing_jws_signed_date' }
  }
  if (signedDate !== null && signedDate > nowMs + FUTURE_SIGNED_DATE_LEEWAY_MS) {
    return { ok: false, error: 'jws_signed_date_in_future' }
  }
  const maxAgeMs = options?.maxSignedDateAgeMs ?? MAX_VERIFY_SIGNED_DATE_AGE_MS
  if (signedDate !== null && signedDate < nowMs - maxAgeMs) {
    return { ok: false, error: 'jws_signed_date_too_old' }
  }
  const effectiveTimeMs = signedDate ?? nowMs

  const leaf = chain[0]
  const intermediate = chain[1]

  const checkLeafAndIntermediateMetadata = (): string | null => {
    if (leaf.isCa) return 'x5c_leaf_is_ca'
    if (!leaf.keyUsage.present || !leaf.keyUsage.digitalSignature || leaf.keyUsage.keyCertSign) {
      return 'x5c_leaf_invalid_key_usage'
    }
    if (!leaf.extensionOids.has(OID_APPLE_APP_STORE_LEAF)) {
      return 'x5c_missing_apple_leaf_oid'
    }
    if (leaf.namedCurve !== 'P-256') {
      return 'x5c_leaf_not_p256'
    }
    if (!intermediate.isCa) return 'x5c_intermediate_not_ca'
    if (!intermediate.keyUsage.present || !intermediate.keyUsage.keyCertSign) {
      return 'x5c_intermediate_invalid_key_usage'
    }
    if (intermediate.pathLenConstraint !== null && intermediate.pathLenConstraint < 0) {
      return 'x5c_intermediate_invalid_path_len'
    }
    if (!intermediate.extensionOids.has(OID_APPLE_WWDR_INTERMEDIATE)) {
      return 'x5c_missing_apple_intermediate_oid'
    }
    for (const cert of [leaf, intermediate]) {
      if (effectiveTimeMs < cert.notBeforeMs || effectiveTimeMs > cert.notAfterMs) {
        return 'x5c_certificate_expired'
      }
    }
    return null
  }

  // Anchor to pinned trusted root CA and verify every certificate link.
  let matchedRoot: ParsedX509Cert | null = null
  if (chain.length === 3) {
    const providedRoot = chain[2]
    const providedRootHash = await sha256HexBytes(providedRoot.raw)
    for (const root of trustedRoots) {
      const rootHash = await sha256HexBytes(root.raw)
      if (providedRootHash === rootHash) {
        matchedRoot = root
        break
      }
    }
    if (!matchedRoot) {
      return { ok: false, error: 'x5c_untrusted_root' }
    }
    try {
      const leafSigned = await verifyCertSignedBy(leaf, intermediate)
      const intSigned = await verifyCertSignedBy(intermediate, matchedRoot)
      if (!leafSigned || !intSigned) {
        return { ok: false, error: 'x5c_chain_signature_invalid' }
      }
    } catch {
      return { ok: false, error: 'x5c_chain_signature_invalid' }
    }
    const metaErr = checkLeafAndIntermediateMetadata()
    if (metaErr) {
      return { ok: false, error: metaErr }
    }
  } else {
    // 2-cert chain: [leaf, intermediate] anchoring directly to a pinned root CA.
    // Run cheap metadata, validity, and issuer checks before any ECDSA verification.
    const metaErr = checkLeafAndIntermediateMetadata()
    if (metaErr) {
      return { ok: false, error: metaErr }
    }
    if (!bytesEqual(leaf.issuerRaw, intermediate.subjectRaw)) {
      return { ok: false, error: 'x5c_chain_signature_invalid' }
    }
    for (const root of trustedRoots) {
      if (!bytesEqual(intermediate.issuerRaw, root.subjectRaw)) continue
      try {
        if (await verifyCertSignedBy(intermediate, root)) {
          matchedRoot = root
          break
        }
      } catch {
        // Try next trusted root
      }
    }
    if (!matchedRoot) {
      return { ok: false, error: 'x5c_untrusted_root' }
    }
    try {
      const leafSigned = await verifyCertSignedBy(leaf, intermediate)
      if (!leafSigned) {
        return { ok: false, error: 'x5c_chain_signature_invalid' }
      }
    } catch {
      return { ok: false, error: 'x5c_chain_signature_invalid' }
    }
  }

  if (matchedRoot.pathLenConstraint !== null && matchedRoot.pathLenConstraint < 1) {
    return { ok: false, error: 'x5c_root_invalid_path_len' }
  }
  if (effectiveTimeMs < matchedRoot.notBeforeMs || effectiveTimeMs > matchedRoot.notAfterMs) {
    return { ok: false, error: 'x5c_certificate_expired' }
  }

  // Verify JWS ES256 signature with the leaf certificate's P-256 public key.
  try {
    const leafKey = await crypto.subtle.importKey(
      'spki',
      leaf.spkiRaw,
      { name: 'ECDSA', namedCurve: 'P-256' },
      false,
      ['verify'],
    )
    const signingInput = TEXT_ENCODER.encode(`${headerB64}.${payloadB64}`)
    const valid = await crypto.subtle.verify(
      { name: 'ECDSA', hash: 'SHA-256' },
      leafKey,
      signatureBytes,
      signingInput,
    )
    if (!valid) {
      return { ok: false, error: 'invalid_jws_signature' }
    }
  } catch {
    return { ok: false, error: 'invalid_jws_signature' }
  }

  return { ok: true, payload }
}

// ─── Deterministic appAccountToken Mapping (Mirrored in iOS StoreKitManager) ─

function formatUuidBytes(bytes: Uint8Array): string {
  let hex = ''
  for (let i = 0; i < 16; i++) {
    hex += bytes[i].toString(16).padStart(2, '0')
  }
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`
}

function parseUuidBytes(uuid: string): Uint8Array | null {
  if (!UUID_RE.test(uuid)) return null
  const hex = uuid.replace(/-/g, '')
  const bytes = new Uint8Array(16)
  for (let i = 0; i < 16; i++) {
    bytes[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16)
  }
  return bytes
}

/**
 * Deterministic UUID derived from `userId` (mirrored identically in Swift `StoreKitManager.appAccountToken`).
 * - For standard `usr_<22-char-base64url>` IDs (16 random bytes): encodes those exact 16 bytes so ASN v2
 *   webhooks can reverse the token back to `userId` in O(1) even before `/verify` has been called.
 * - For canonical UUID user IDs: returns the lowercased UUID directly.
 * - For all other IDs: returns an RFC 9562 UUIDv8 derived from SHA-256("rem:apple-account-token:v1:" + userId).
 */
export async function deriveAppleAppAccountToken(userId: string): Promise<string> {
  if (userId.startsWith('usr_')) {
    const suffix = userId.slice(4)
    if (BASE64URL_22_RE.test(suffix)) {
      try {
        const raw = decodeBase64Url(suffix)
        if (raw.byteLength === 16) {
          return formatUuidBytes(raw)
        }
      } catch {
        // Fall through to hashed UUIDv8
      }
    }
  }

  if (UUID_RE.test(userId)) {
    return userId.toLowerCase()
  }

  const digest = new Uint8Array(
    await crypto.subtle.digest('SHA-256', TEXT_ENCODER.encode(`rem:apple-account-token:v1:${userId}`)),
  )
  const uuidBytes = digest.slice(0, 16)
  uuidBytes[6] = (uuidBytes[6] & 0x0f) | 0x80 // UUID v8
  uuidBytes[8] = (uuidBytes[8] & 0x3f) | 0x80 // RFC 4122/9562 variant
  return formatUuidBytes(uuidBytes)
}

export function userIdFromReversibleAppAccountToken(token: string): string | null {
  const bytes = parseUuidBytes(token)
  if (!bytes) return null
  return `usr_${encodeBase64Url(bytes)}`
}

function isHashedUuidV8(token: string): boolean {
  const bytes = parseUuidBytes(token)
  if (!bytes) return false
  return (bytes[6] & 0xf0) === 0x80 && (bytes[8] & 0xc0) === 0x80
}

// ─── Configuration & Revocation Helpers ──────────────────────────────────────

export function isAppleBillingConfigured(env: Env): boolean {
  return Boolean(env.APPLE_BUNDLE_ID?.trim() && env.APPLE_PRODUCT_ID?.trim())
}

function getAllowedAppleEnvironments(env: Env): Set<string> {
  const raw = env.APPLE_ENVIRONMENT?.trim()
  if (!raw) {
    // Fail-closed: only accept Production unless APPLE_ENVIRONMENT explicitly opts into Sandbox.
    return new Set(['Production'])
  }
  const parts = raw
    .split(',')
    .map((p) => p.trim())
    .filter((p) => p.length > 0)
  return new Set(parts.length > 0 ? parts : ['Production'])
}

function isEnvironmentAllowed(env: Env, actual: string | null): boolean {
  if (!actual) return false
  return getAllowedAppleEnvironments(env).has(actual)
}

function parseConfiguredAppleAppId(
  env: Env,
): { ok: true; appId: number | null } | { ok: false } {
  const raw = env.APPLE_APP_ID?.trim()
  if (!raw) return { ok: true, appId: null }
  if (!/^\d+$/.test(raw)) return { ok: false }
  const parsed = Number.parseInt(raw, 10)
  return Number.isSafeInteger(parsed) && parsed > 0 ? { ok: true, appId: parsed } : { ok: false }
}

function buildRecordRevokedTxStatement(
  db: D1Database,
  originalTransactionId: string,
  revokedAt: number,
  reason: string,
): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO revoked_apple_transactions (original_transaction_id, revoked_at, reason)
       VALUES (?1, ?2, ?3)
       ON CONFLICT(original_transaction_id) DO UPDATE SET
         reason = CASE
           WHEN excluded.revoked_at >= revoked_apple_transactions.revoked_at
           THEN excluded.reason
           ELSE revoked_apple_transactions.reason
         END,
         revoked_at = MAX(revoked_apple_transactions.revoked_at, excluded.revoked_at)`,
    )
    .bind(originalTransactionId, revokedAt, reason)
}

function buildRecordRevokedTxIdStatement(
  db: D1Database,
  transactionId: string,
  originalTransactionId: string,
  revokedAt: number,
  reason: string,
): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO revoked_apple_transaction_ids (transaction_id, original_transaction_id, revoked_at, reason)
       VALUES (?1, ?2, ?3, ?4)
       ON CONFLICT(transaction_id) DO UPDATE SET
         original_transaction_id = excluded.original_transaction_id,
         reason = CASE
           WHEN excluded.revoked_at >= revoked_apple_transaction_ids.revoked_at
           THEN excluded.reason
           ELSE revoked_apple_transaction_ids.reason
         END,
         revoked_at = MAX(revoked_apple_transaction_ids.revoked_at, excluded.revoked_at)`,
    )
    .bind(transactionId, originalTransactionId, revokedAt, reason)
}

function buildRevocationStatements(
  db: D1Database,
  originalTransactionId: string,
  transactionId: string | null,
  revokedAt: number,
  reason: string,
): D1PreparedStatement[] {
  const statements: D1PreparedStatement[] = [
    buildRecordRevokedTxStatement(db, originalTransactionId, revokedAt, reason),
  ]
  if (transactionId) {
    statements.push(
      buildRecordRevokedTxIdStatement(db, transactionId, originalTransactionId, revokedAt, reason),
    )
  }
  return statements
}

async function recordRevokedAppleTransaction(
  db: D1Database,
  originalTransactionId: string,
  transactionId: string | null,
  revokedAt: number,
  reason: string,
): Promise<void> {
  const stmts = buildRevocationStatements(db, originalTransactionId, transactionId, revokedAt, reason)
  if (stmts.length === 1) {
    await stmts[0].run()
  } else {
    await db.batch(stmts)
  }
}

// ─── POST /v1/billing/apple/verify ───────────────────────────────────────────

export async function handleVerifyAppleTransaction(
  request: Request,
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  nowMs = Date.now(),
): Promise<Response> {
  if (authMethod === 'dev_token' || !env.DB) {
    return noStoreJson(
      {
        error: 'billing_unavailable',
        message: 'App Store verification requires a signed-in rem Premium account.',
      },
      400,
    )
  }

  if (!isAppleBillingConfigured(env)) {
    return noStoreJson(
      {
        error: 'apple_billing_not_configured',
        message: 'App Store billing is not configured on this server yet.',
      },
      503,
    )
  }

  const userExists = await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
    .bind(userId)
    .first<{ id: string }>()
  if (!userExists) {
    return noStoreJson({ error: 'account_not_found' }, 401)
  }

  let body: AppleVerifyRequest
  try {
    body = await readJsonWithCap<AppleVerifyRequest>(request, MAX_VERIFY_BODY_BYTES)
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return noStoreJson({ error: 'payload_too_large', message: 'Request body too large.' }, 413)
    }
    return noStoreJson({ error: 'invalid_json', message: 'Invalid request body.' }, 400)
  }

  const signedTransactionInfo = nonEmptyString(body?.signedTransactionInfo)
  if (!signedTransactionInfo) {
    return noStoreJson(
      { error: 'missing_signed_transaction', message: 'Missing signedTransactionInfo.' },
      400,
    )
  }

  const verified = await verifyAppleJws<AppleTransactionPayload>(signedTransactionInfo, env, {
    nowMs,
    maxSignedDateAgeMs: MAX_VERIFY_SIGNED_DATE_AGE_MS,
    requireSignedDate: true,
  })
  if (!verified.ok) {
    return noStoreJson(
      { error: verified.error, message: 'Could not verify App Store transaction signature.' },
      400,
    )
  }

  const tx = verified.payload
  const expectedBundleId = env.APPLE_BUNDLE_ID!.trim()
  const expectedProductId = env.APPLE_PRODUCT_ID!.trim()

  if (nonEmptyString(tx.bundleId) !== expectedBundleId) {
    return noStoreJson(
      { error: 'bundle_id_mismatch', message: 'App Store transaction bundle ID does not match.' },
      400,
    )
  }

  if (nonEmptyString(tx.productId) !== expectedProductId) {
    return noStoreJson(
      { error: 'product_id_mismatch', message: 'App Store transaction product ID does not match.' },
      400,
    )
  }

  const txEnv = nonEmptyString(tx.environment)
  if (!isEnvironmentAllowed(env, txEnv)) {
    return noStoreJson(
      { error: 'environment_mismatch', message: 'App Store transaction environment is not allowed.' },
      400,
    )
  }

  const originalTransactionId = nonEmptyString(tx.originalTransactionId)
  if (!originalTransactionId) {
    return noStoreJson(
      { error: 'missing_original_transaction_id', message: 'Missing originalTransactionId.' },
      400,
    )
  }
  const transactionId = nonEmptyString(tx.transactionId)

  if (tx.inAppOwnershipType !== undefined && tx.inAppOwnershipType !== null) {
    const ownership = nonEmptyString(tx.inAppOwnershipType)
    if (!ownership || !ALLOWED_IN_APP_OWNERSHIP_TYPES.has(ownership)) {
      return noStoreJson(
        { error: 'invalid_ownership_type', message: 'Unsupported App Store inAppOwnershipType.' },
        400,
      )
    }
  }

  // Prevent sharing a single App Store subscription across multiple rem accounts.
  const existingOwner = await env.DB.prepare(
    'SELECT user_id FROM user_entitlements WHERE original_transaction_id = ?1',
  )
    .bind(originalTransactionId)
    .first<{ user_id: string }>()

  if (existingOwner && existingOwner.user_id !== userId) {
    return noStoreJson(
      {
        error: 'apple_transaction_already_linked',
        message: 'This App Store subscription is already linked to another rem account.',
      },
      409,
    )
  }

  // Validate appAccountToken ownership when present on the signed transaction.
  // Transactions without appAccountToken (e.g. App Store offer codes / external redemptions)
  // are permitted when unlinked (`existingOwner === null`); `idx_user_entitlements_orig_tx_unique`
  // prevents linking the same originalTransactionId to more than one rem account.
  const expectedAppAccountToken = (await deriveAppleAppAccountToken(userId)).toLowerCase()
  const txAppAccountToken = nonEmptyString(tx.appAccountToken)?.toLowerCase() ?? null
  if (txAppAccountToken !== null && txAppAccountToken !== expectedAppAccountToken) {
    // Allow post-deletion Restore Purchases when the transaction is unlinked and the prior
    // reversible user_id (or canonical UUID) encoded in appAccountToken no longer exists in `users`.
    // Irreversible hashed UUIDv8 tokens always fail closed because their owner cannot be resolved.
    let allowDeletedAccountRestore = false
    const reversedPriorUserId = userIdFromReversibleAppAccountToken(txAppAccountToken)
    if (!existingOwner && reversedPriorUserId && !isHashedUuidV8(txAppAccountToken)) {
      const priorByReversed = await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
        .bind(reversedPriorUserId)
        .first<{ id: string }>()
      const priorByDirectUuid = !priorByReversed
        ? await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
            .bind(txAppAccountToken)
            .first<{ id: string }>()
        : null
      const priorByCustomer =
        !priorByReversed && !priorByDirectUuid
          ? await env.DB.prepare(
              `SELECT user_id FROM user_entitlements
               WHERE provider = 'apple' AND provider_customer_id = ?1`,
            )
              .bind(txAppAccountToken)
              .first<{ user_id: string }>()
          : null
      allowDeletedAccountRestore = !priorByReversed && !priorByDirectUuid && !priorByCustomer
    }
    if (!allowDeletedAccountRestore) {
      return noStoreJson(
        {
          error: 'app_account_token_mismatch',
          message: 'App Store transaction belongs to a different rem account.',
        },
        403,
      )
    }
  }

  const revocationDate = finiteNumber(tx.revocationDate)
  const expiresDate = finiteNumber(tx.expiresDate)
  const txSignedDate = finiteNumber(tx.signedDate)!
  const appAccountToken = expectedAppAccountToken

  const userExisting = await env.DB.prepare(
    `SELECT provider, status, original_transaction_id, current_period_end, updated_at
     FROM user_entitlements WHERE user_id = ?1`,
  )
    .bind(userId)
    .first<{
      provider: string | null
      status: string
      original_transaction_id: string | null
      current_period_end: number | null
      updated_at: number
    }>()

  const sameOriginalTx =
    userExisting?.provider === 'apple' &&
    userExisting.original_transaction_id === originalTransactionId

  if (revocationDate !== null) {
    const effectivePeriodEnd = Math.min(revocationDate, nowMs)
    const effectiveRevokedAt = Math.max(effectivePeriodEnd, txSignedDate, revocationDate)
    await recordRevokedAppleTransaction(
      env.DB,
      originalTransactionId,
      transactionId,
      effectiveRevokedAt,
      'verify_revoked',
    )
    if (sameOriginalTx) {
      const revRes = await env.DB.prepare(
        `UPDATE user_entitlements
         SET status = 'canceled',
             current_period_end = ?2,
             cancel_at_period_end = 1,
             updated_at = MAX(updated_at, ?3)
         WHERE user_id = ?1
           AND provider = 'apple'
           AND original_transaction_id = ?4
           AND updated_at <= ?3`,
      )
        .bind(userId, effectivePeriodEnd, txSignedDate, originalTransactionId)
        .run()
      if ((revRes.meta.changes ?? 0) > 0) {
        await closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')
      }
    }
    return noStoreJson(
      {
        error: 'transaction_revoked',
        message: 'This App Store transaction has been refunded or revoked.',
      },
      403,
    )
  }

  // Reject any exact refunded transactionId OR any JWS signed at or before a prior REFUND/REVOKE
  // watermark for this originalTransactionId (both retained across account deletion), while
  // permitting genuinely newer post-refund re-subscriptions with a new transactionId.
  const revokedRow = await env.DB.prepare(
    'SELECT revoked_at FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
  )
    .bind(originalTransactionId)
    .first<{ revoked_at: number }>()
  if (revokedRow && txSignedDate <= revokedRow.revoked_at) {
    return noStoreJson(
      {
        error: 'transaction_revoked',
        message: 'This App Store transaction has been refunded or revoked.',
      },
      403,
    )
  }
  if (transactionId) {
    const revokedIdRow = await env.DB.prepare(
      'SELECT 1 AS revoked FROM revoked_apple_transaction_ids WHERE transaction_id = ?1',
    )
      .bind(transactionId)
      .first<{ revoked: number }>()
    if (revokedIdRow) {
      return noStoreJson(
        {
          error: 'transaction_revoked',
          message: 'This App Store transaction has been refunded or revoked.',
        },
        403,
      )
    }
  }

  if (expiresDate === null) {
    return noStoreJson(
      {
        error: 'missing_expires_date',
        message: 'App Store subscription transaction is missing expiresDate.',
      },
      400,
    )
  }

  if (expiresDate <= nowMs) {
    if (sameOriginalTx) {
      const expRes = await env.DB.prepare(
        `UPDATE user_entitlements
         SET status = 'canceled',
             current_period_end = ?2,
             cancel_at_period_end = 1,
             updated_at = MAX(updated_at, ?3)
         WHERE user_id = ?1
           AND provider = 'apple'
           AND original_transaction_id = ?4
           AND status = 'active'
           AND updated_at < ?3
           AND (current_period_end IS NULL OR current_period_end <= ?2)`,
      )
        .bind(userId, expiresDate, txSignedDate, originalTransactionId)
        .run()
      if ((expRes.meta.changes ?? 0) > 0) {
        await closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')
      }
    }
    return noStoreJson(
      {
        error: 'transaction_expired',
        message: 'This App Store subscription has expired.',
      },
      400,
    )
  }

  // Protect active / trialing / past_due-in-grace Polar subscriptions from being clobbered.
  if (
    userExisting?.provider === 'polar' &&
    (userExisting.status === 'active' ||
      userExisting.status === 'trialing' ||
      userExisting.status === 'past_due') &&
    userExisting.current_period_end !== null &&
    userExisting.current_period_end > nowMs
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed_polar',
        message:
          'Your rem Premium subscription is already active via web billing. Manage it on the rem Premium page.',
      },
      409,
    )
  }

  // Protect active / trialing / past_due-in-grace Google Play subscriptions from being clobbered.
  if (
    userExisting?.provider === 'google_play' &&
    (userExisting.status === 'active' ||
      userExisting.status === 'trialing' ||
      userExisting.status === 'past_due') &&
    userExisting.current_period_end !== null &&
    userExisting.current_period_end > nowMs
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed_google_play',
        message:
          'Your rem Premium subscription is already active via Google Play. Manage it in Google Play Subscriptions.',
      },
      409,
    )
  }

  // Protect active complimentary/manual grants (including provider IS NULL).
  if (
    userExisting &&
    (userExisting.provider === null ||
      (userExisting.provider !== 'apple' &&
        userExisting.provider !== 'polar' &&
        userExisting.provider !== 'google_play' &&
        userExisting.provider !== 'trial')) &&
    userExisting.status === 'active' &&
    (userExisting.current_period_end === null || userExisting.current_period_end > nowMs)
  ) {
    return noStoreJson(
      {
        error: 'already_subscribed',
        message: 'Your rem Premium subscription is already active.',
      },
      409,
    )
  }

  const txUpdatedAt = txSignedDate

  // Prevent stale transaction replay from rolling back newer Apple billing state.
  // If the account already has an active, non-expired Apple subscription for the SAME
  // originalTransactionId (e.g., Restore Purchases or SUBSCRIBED webhook winning the race),
  // return 200 idempotently without modifying D1 so StoreKit can finish the transaction.
  if (userExisting?.provider === 'apple' && txUpdatedAt <= userExisting.updated_at) {
    if (
      userExisting.status === 'active' &&
      sameOriginalTx &&
      userExisting.current_period_end !== null &&
      userExisting.current_period_end > nowMs
    ) {
      const info = await getAccountInfo(env, userId, authMethod, nowMs)
      return noStoreJson(info)
    }
    return noStoreJson(
      {
        error: 'stale_transaction',
        message: 'This App Store transaction is older than the latest billing state.',
      },
      409,
    )
  }

  let upsertChanges = 0
  try {
    // Use INSERT ... SELECT ... WHERE NOT EXISTS (...) so both INSERT and UPDATE paths
    // atomically reject transactions revoked by a concurrent REFUND/REVOKE webhook.
    const res = await env.DB.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       )
       SELECT ?1, 'active', 'premium_yearly', 'apple', ?2, ?3, ?4, 0, NULL, ?3, ?5
       WHERE NOT EXISTS (
         SELECT 1 FROM revoked_apple_transactions
         WHERE original_transaction_id = ?3 AND revoked_at >= ?5
       )
       AND (
         ?6 IS NULL
         OR NOT EXISTS (
           SELECT 1 FROM revoked_apple_transaction_ids
           WHERE transaction_id = ?6
         )
       )
       ON CONFLICT(user_id) DO UPDATE SET
         status = 'active',
         plan = excluded.plan,
         provider = 'apple',
         provider_customer_id = CASE
           WHEN user_entitlements.provider = 'apple'
           THEN COALESCE(excluded.provider_customer_id, user_entitlements.provider_customer_id)
           ELSE excluded.provider_customer_id
         END,
         provider_subscription_id = excluded.provider_subscription_id,
         original_transaction_id = excluded.original_transaction_id,
         current_period_end = excluded.current_period_end,
         cancel_at_period_end = CASE
           WHEN user_entitlements.provider = 'apple'
                AND user_entitlements.original_transaction_id = excluded.original_transaction_id
                AND user_entitlements.current_period_end = excluded.current_period_end
           THEN user_entitlements.cancel_at_period_end
           ELSE 0
         END,
         updated_at = excluded.updated_at
       WHERE (
         (
           (user_entitlements.provider IS NULL OR user_entitlements.provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
           AND (
             user_entitlements.status != 'active'
             OR (
               user_entitlements.current_period_end IS NOT NULL
               AND user_entitlements.current_period_end <= ?7
             )
           )
         )
         OR user_entitlements.provider = 'trial'
         OR (
           user_entitlements.provider IN ('polar', 'google_play')
           AND NOT (
             user_entitlements.status IN ('active', 'trialing', 'past_due')
             AND user_entitlements.current_period_end IS NOT NULL
             AND user_entitlements.current_period_end > ?7
           )
         )
         OR (
           user_entitlements.provider = 'apple'
           AND user_entitlements.updated_at < excluded.updated_at
         )
       )`,
    )
      .bind(
        userId,
        appAccountToken,
        originalTransactionId,
        expiresDate,
        txUpdatedAt,
        transactionId,
        nowMs,
      )
      .run()
    upsertChanges = res.meta.changes ?? 0
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed')) {
      return noStoreJson(
        {
          error: 'apple_transaction_already_linked',
          message: 'This App Store subscription is already linked to another rem account.',
        },
        409,
      )
    }
    throw err
  }

  if (upsertChanges === 0) {
    const latestRevoked = await env.DB.prepare(
      'SELECT revoked_at FROM revoked_apple_transactions WHERE original_transaction_id = ?1',
    )
      .bind(originalTransactionId)
      .first<{ revoked_at: number }>()
    const latestRevokedId = transactionId
      ? await env.DB.prepare(
          'SELECT 1 AS revoked FROM revoked_apple_transaction_ids WHERE transaction_id = ?1',
        )
          .bind(transactionId)
          .first<{ revoked: number }>()
      : null
    if ((latestRevoked && txSignedDate <= latestRevoked.revoked_at) || latestRevokedId) {
      return noStoreJson(
        {
          error: 'transaction_revoked',
          message: 'This App Store transaction has been refunded or revoked.',
        },
        403,
      )
    }

    const latest = await env.DB.prepare(
      `SELECT provider, status, original_transaction_id, current_period_end
       FROM user_entitlements WHERE user_id = ?1`,
    )
      .bind(userId)
      .first<{
        provider: string | null
        status: string
        original_transaction_id: string | null
        current_period_end: number | null
      }>()
    if (
      latest?.provider === 'polar' &&
      (latest.status === 'active' || latest.status === 'trialing' || latest.status === 'past_due') &&
      latest.current_period_end !== null &&
      latest.current_period_end > nowMs
    ) {
      return noStoreJson(
        {
          error: 'already_subscribed_polar',
          message:
            'Your rem Premium subscription is already active via web billing. Manage it on the rem Premium page.',
        },
        409,
      )
    }
    if (
      latest?.provider === 'google_play' &&
      (latest.status === 'active' || latest.status === 'trialing' || latest.status === 'past_due') &&
      latest.current_period_end !== null &&
      latest.current_period_end > nowMs
    ) {
      return noStoreJson(
        {
          error: 'already_subscribed_google_play',
          message:
            'Your rem Premium subscription is already active via Google Play. Manage it in Google Play Subscriptions.',
        },
        409,
      )
    }
    if (
      latest &&
      (latest.provider === null ||
        (latest.provider !== 'apple' &&
          latest.provider !== 'polar' &&
          latest.provider !== 'google_play' &&
          latest.provider !== 'trial')) &&
      latest.status === 'active' &&
      (latest.current_period_end === null || latest.current_period_end > nowMs)
    ) {
      return noStoreJson(
        {
          error: 'already_subscribed',
          message: 'Your rem Premium subscription is already active.',
        },
        409,
      )
    }
    if (
      latest?.provider === 'apple' &&
      latest.status === 'active' &&
      latest.original_transaction_id === originalTransactionId &&
      latest.current_period_end !== null &&
      latest.current_period_end > nowMs
    ) {
      const info = await getAccountInfo(env, userId, authMethod, nowMs)
      return noStoreJson(info)
    }
    return noStoreJson(
      {
        error: 'stale_transaction',
        message: 'This App Store transaction is older than the latest billing state.',
      },
      409,
    )
  }

  if (revokedRow && txSignedDate > revokedRow.revoked_at) {
    await env.DB.prepare(
      'DELETE FROM revoked_apple_transactions WHERE original_transaction_id = ?1 AND revoked_at < ?2',
    )
      .bind(originalTransactionId, txSignedDate)
      .run()
  }

  const updated = await getAccountInfo(env, userId, authMethod, nowMs)
  return noStoreJson(updated)
}

// ─── POST /v1/webhooks/apple (App Store Server Notifications v2) ──────────────

async function resolveAppleWebhookUserId(
  db: D1Database,
  originalTransactionId: string | null,
  appAccountToken: string | null,
): Promise<string | null> {
  if (originalTransactionId) {
    const byTx = await db
      .prepare('SELECT user_id FROM user_entitlements WHERE original_transaction_id = ?1')
      .bind(originalTransactionId)
      .first<{ user_id: string }>()
    if (byTx) return byTx.user_id
  }

  if (appAccountToken) {
    const normalized = appAccountToken.toLowerCase()
    const byCustomer = await db
      .prepare(
        `SELECT user_id FROM user_entitlements
         WHERE provider = 'apple' AND provider_customer_id = ?1`,
      )
      .bind(normalized)
      .first<{ user_id: string }>()
    if (byCustomer) return byCustomer.user_id

    const reversedUserId = userIdFromReversibleAppAccountToken(normalized)
    if (reversedUserId) {
      const user = await db
        .prepare('SELECT id FROM users WHERE id = ?1')
        .bind(reversedUserId)
        .first<{ id: string }>()
      if (user) return user.id
    }

    const directUser = await db
      .prepare('SELECT id FROM users WHERE id = ?1')
      .bind(normalized)
      .first<{ id: string }>()
    if (directUser) return directUser.id
  }

  return null
}

const HANDLED_APPLE_NOTIFICATIONS = new Set([
  'SUBSCRIBED',
  'DID_RENEW',
  'OFFER_REDEEMED',
  'DID_CHANGE_RENEWAL_STATUS',
  'DID_FAIL_TO_RENEW',
  'GRACE_PERIOD_EXPIRED',
  'EXPIRED',
  'REFUND',
  'REVOKE',
  'REFUND_REVERSED',
])

export async function handleAppleWebhook(
  request: Request,
  env: Env,
  nowMs = Date.now(),
): Promise<Response> {
  const configuredAppId = parseConfiguredAppleAppId(env)
  if (!env.DB || !isAppleBillingConfigured(env) || !configuredAppId.ok) {
    return noStoreJson({ error: 'apple_webhook_not_configured' }, 503)
  }

  let body: { signedPayload?: unknown }
  try {
    body = await readJsonWithCap<{ signedPayload?: unknown }>(request, MAX_WEBHOOK_BODY_BYTES)
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return noStoreJson({ error: 'payload_too_large' }, 413)
    }
    return noStoreJson({ error: 'invalid_json' }, 400)
  }

  const signedPayload = nonEmptyString(body?.signedPayload)
  if (!signedPayload) {
    return noStoreJson({ error: 'missing_signed_payload' }, 400)
  }

  const outerVerified = await verifyAppleJws<AppleNotificationPayload>(signedPayload, env, {
    nowMs,
    maxSignedDateAgeMs: MAX_WEBHOOK_SIGNED_DATE_AGE_MS,
    requireSignedDate: true,
  })
  if (!outerVerified.ok) {
    return noStoreJson({ error: outerVerified.error }, 401)
  }

  const notification = outerVerified.payload
  const notificationType = nonEmptyString(notification.notificationType)
  const notificationUUID = nonEmptyString(notification.notificationUUID)
  const subtype = nonEmptyString(notification.subtype)

  if (!notificationType || !notificationUUID) {
    return noStoreJson({ error: 'invalid_notification_payload' }, 400)
  }

  const alreadyProcessed = await env.DB.prepare(
    `SELECT 1 AS seen FROM billing_events WHERE provider = 'apple' AND event_id = ?1`,
  )
    .bind(notificationUUID)
    .first<{ seen: number }>()

  if (alreadyProcessed) {
    return noStoreJson({ received: true, duplicate: true })
  }

  const recordIgnoredEvent = async () => {
    await env.DB!.prepare(
      `INSERT OR IGNORE INTO billing_events(provider, event_id, processed_at)
       VALUES ('apple', ?1, ?2)`,
    )
      .bind(notificationUUID, nowMs)
      .run()
  }

  if (notificationType === 'TEST') {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, test: true })
  }

  if (!HANDLED_APPLE_NOTIFICATIONS.has(notificationType)) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'unhandled_notification_type' })
  }

  const expectedBundleId = env.APPLE_BUNDLE_ID!.trim()
  const expectedProductId = env.APPLE_PRODUCT_ID!.trim()

  const data = notification.data
  if (!data || typeof data !== 'object') {
    return noStoreJson({ error: 'missing_notification_data' }, 400)
  }

  const dataBundleId = nonEmptyString(data.bundleId)
  if (dataBundleId && dataBundleId !== expectedBundleId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'bundle_id_mismatch' })
  }

  const dataEnv = nonEmptyString(data.environment)
  if (dataEnv && !isEnvironmentAllowed(env, dataEnv)) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'environment_mismatch' })
  }

  const signedTransactionInfo = nonEmptyString(data.signedTransactionInfo)
  if (!signedTransactionInfo) {
    return noStoreJson({ error: 'missing_signed_transaction_info' }, 400)
  }

  const txVerified = await verifyAppleJws<AppleTransactionPayload>(signedTransactionInfo, env, {
    nowMs,
    maxSignedDateAgeMs: MAX_VERIFY_SIGNED_DATE_AGE_MS,
    requireSignedDate: true,
  })
  if (!txVerified.ok) {
    return noStoreJson({ error: txVerified.error }, 401)
  }

  const tx = txVerified.payload
  if (nonEmptyString(tx.bundleId) !== expectedBundleId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'bundle_id_mismatch' })
  }
  if (nonEmptyString(tx.productId) !== expectedProductId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'product_id_mismatch' })
  }
  const txEnv = nonEmptyString(tx.environment) ?? dataEnv
  if (!isEnvironmentAllowed(env, txEnv)) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'environment_mismatch' })
  }

  // Validate data.appAppleId against APPLE_APP_ID on Production webhooks when configured.
  const expectedAppId = configuredAppId.appId
  if (expectedAppId !== null && (txEnv === 'Production' || dataEnv === 'Production')) {
    const actualAppId = finiteNumber(data.appAppleId)
    if (actualAppId !== expectedAppId) {
      await recordIgnoredEvent()
      return noStoreJson({ received: true, ignored: true, reason: 'app_apple_id_mismatch' })
    }
  }

  const originalTransactionId = nonEmptyString(tx.originalTransactionId)
  if (!originalTransactionId) {
    return noStoreJson({ error: 'missing_original_transaction_id' }, 400)
  }
  const transactionId = nonEmptyString(tx.transactionId)

  let renewal: AppleRenewalInfoPayload | null = null
  const signedRenewalInfo = nonEmptyString(data.signedRenewalInfo)
  if (signedRenewalInfo) {
    const renewalVerified = await verifyAppleJws<AppleRenewalInfoPayload>(signedRenewalInfo, env, {
      nowMs,
      maxSignedDateAgeMs: MAX_VERIFY_SIGNED_DATE_AGE_MS,
      requireSignedDate: true,
    })
    if (!renewalVerified.ok) {
      return noStoreJson({ error: renewalVerified.error }, 401)
    }
    renewal = renewalVerified.payload
    const renewalOrigTx = nonEmptyString(renewal.originalTransactionId)
    if (renewalOrigTx && renewalOrigTx !== originalTransactionId) {
      return noStoreJson({ error: 'renewal_info_transaction_mismatch' }, 400)
    }
  }

  const appAccountToken = nonEmptyString(tx.appAccountToken)?.toLowerCase() ?? null
  const expiresDate = finiteNumber(tx.expiresDate)
  const revocationDate = finiteNumber(tx.revocationDate)
  const txSignedDate = finiteNumber(tx.signedDate)
  const gracePeriodExpiresDate = finiteNumber(renewal?.gracePeriodExpiresDate)
  const autoRenewStatus = finiteNumber(renewal?.autoRenewStatus)

  const eventSignedDate =
    finiteNumber(notification.signedDate) ?? txSignedDate ?? finiteNumber(renewal?.signedDate)
  const effectiveUpdatedAt = eventSignedDate ?? nowMs

  const isRevocationEvent =
    notificationType === 'REFUND' || notificationType === 'REVOKE' || revocationDate !== null
  const isRefundReversed = notificationType === 'REFUND_REVERSED' && revocationDate === null
  const effectivePeriodRevokedAt = revocationDate !== null ? Math.min(revocationDate, nowMs) : nowMs
  const effectiveRevokedWatermark = Math.max(
    effectivePeriodRevokedAt,
    effectiveUpdatedAt,
    txSignedDate ?? 0,
    revocationDate ?? 0,
  )

  const recordIgnoredWithOptionalRevocation = async () => {
    const stmts: D1PreparedStatement[] = []
    if (isRevocationEvent) {
      stmts.push(
        ...buildRevocationStatements(
          env.DB!,
          originalTransactionId,
          transactionId,
          effectiveRevokedWatermark,
          notificationType,
        ),
      )
    }
    stmts.push(
      env.DB!.prepare(
        `INSERT OR IGNORE INTO billing_events(provider, event_id, processed_at)
         VALUES ('apple', ?1, ?2)`,
      ).bind(notificationUUID, nowMs),
    )
    await env.DB!.batch(stmts)
  }

  const userId = await resolveAppleWebhookUserId(env.DB, originalTransactionId, appAccountToken)
  if (!userId) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'user_not_found' })
  }

  let mappedStatus: 'active' | 'past_due' | 'canceled'
  let periodEnd: number | null = expiresDate
  let cancelAtPeriodEnd = autoRenewStatus === 0

  if (isRevocationEvent) {
    mappedStatus = 'canceled'
    cancelAtPeriodEnd = true
    periodEnd = effectivePeriodRevokedAt
  } else {
    switch (notificationType) {
      case 'SUBSCRIBED':
      case 'DID_RENEW':
      case 'OFFER_REDEEMED': {
        if (expiresDate === null) {
          await recordIgnoredEvent()
          return noStoreJson({ received: true, ignored: true, reason: 'missing_expires_date' })
        } else if (expiresDate <= nowMs) {
          mappedStatus = 'canceled'
          cancelAtPeriodEnd = true
          periodEnd = expiresDate
        } else {
          mappedStatus = 'active'
        }
        break
      }

      case 'DID_CHANGE_RENEWAL_STATUS': {
        if (subtype === 'AUTO_RENEW_DISABLED' || autoRenewStatus === 0) {
          cancelAtPeriodEnd = true
        } else if (subtype === 'AUTO_RENEW_ENABLED' || autoRenewStatus === 1) {
          cancelAtPeriodEnd = false
        }
        const stillValid = expiresDate !== null && expiresDate > nowMs
        mappedStatus = stillValid ? 'active' : 'canceled'
        if (!stillValid) {
          periodEnd = expiresDate !== null ? Math.min(expiresDate, nowMs) : nowMs
        }
        break
      }

      case 'DID_FAIL_TO_RENEW': {
        mappedStatus = 'past_due'
        if (subtype === 'GRACE_PERIOD') {
          periodEnd = gracePeriodExpiresDate ?? expiresDate ?? nowMs
        } else {
          // Billing retry without active grace period -> pause sync immediately.
          periodEnd = expiresDate !== null ? Math.min(expiresDate, nowMs) : nowMs
        }
        break
      }

      case 'GRACE_PERIOD_EXPIRED': {
        mappedStatus = 'past_due'
        const graceEnd = gracePeriodExpiresDate ?? expiresDate
        periodEnd = graceEnd !== null ? Math.min(graceEnd, nowMs) : nowMs
        break
      }

      case 'EXPIRED': {
        mappedStatus = 'canceled'
        cancelAtPeriodEnd = true
        periodEnd = expiresDate !== null ? Math.min(expiresDate, nowMs) : nowMs
        break
      }

      case 'REFUND_REVERSED': {
        const stillValid = expiresDate !== null && expiresDate > nowMs
        mappedStatus = stillValid ? 'active' : 'canceled'
        if (!stillValid) {
          periodEnd = expiresDate !== null ? Math.min(expiresDate, nowMs) : nowMs
        }
        break
      }

      default:
        await recordIgnoredEvent()
        return noStoreJson({ received: true, ignored: true })
    }
  }

  const existing = await env.DB.prepare(
    `SELECT provider, status, original_transaction_id, current_period_end, updated_at
     FROM user_entitlements WHERE user_id = ?1`,
  )
    .bind(userId)
    .first<{
      provider: string | null
      status: string
      original_transaction_id: string | null
      current_period_end: number | null
      updated_at: number
    }>()

  const existingPaidPeriodValid = existing
    ? existing.current_period_end !== null && existing.current_period_end > nowMs
    : false
  const isDowngrade =
    mappedStatus === 'canceled' || mappedStatus === 'past_due' || cancelAtPeriodEnd
  const grantsActiveAccess =
    mappedStatus === 'active' ||
    (mappedStatus === 'past_due' && periodEnd !== null && periodEnd > nowMs)

  // Never let ANY unsolicited Apple webhook overwrite an active/trialing/past_due-in-grace Polar subscription.
  if (
    existing?.provider === 'polar' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_polar_subscription' })
  }

  // Never let ANY unsolicited Apple webhook overwrite an active/trialing/past_due-in-grace Google Play subscription.
  if (
    existing?.provider === 'google_play' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_google_play_subscription' })
  }

  // Never let ANY Apple webhook overwrite an active complimentary/manual grant (including provider IS NULL).
  if (
    existing &&
    (existing.provider === null ||
      (existing.provider !== 'apple' &&
        existing.provider !== 'polar' &&
        existing.provider !== 'google_play' &&
        existing.provider !== 'trial')) &&
    existing.status === 'active' &&
    (existing.current_period_end === null || existing.current_period_end > nowMs)
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({
      received: true,
      ignored: true,
      reason: 'active_complimentary_subscription',
    })
  }

  // Never let a downgrade/terminal Apple webhook destroy an active free trial.
  if (
    existing &&
    (existing.provider === 'trial' || existing.provider === null) &&
    existing.status === 'trialing' &&
    existingPaidPeriodValid &&
    !grantsActiveAccess
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'active_trial' })
  }

  // Never let a delayed downgrade for a superseded Apple originalTransactionId overwrite a newer active/grace one.
  if (
    isDowngrade &&
    existing?.provider === 'apple' &&
    (existing.status === 'active' || existing.status === 'past_due') &&
    existingPaidPeriodValid &&
    existing.original_transaction_id &&
    existing.original_transaction_id !== originalTransactionId
  ) {
    await recordIgnoredWithOptionalRevocation()
    return noStoreJson({ received: true, ignored: true, reason: 'superseded_transaction' })
  }

  if (existing?.provider === 'apple') {
    const isOlderTimestamp = eventSignedDate !== null && eventSignedDate < existing.updated_at
    const hasExactSameTx =
      Boolean(existing.original_transaction_id) &&
      existing.original_transaction_id === originalTransactionId
    const sameTx = !existing.original_transaction_id || hasExactSameTx
    const isSameOrNewerPeriod =
      existing.current_period_end === null ||
      expiresDate === null ||
      expiresDate >= existing.current_period_end
    // Do NOT drop REFUND/REVOKE (or revocationDate !== null) for the current/newer period
    // solely because a non-renewal event (e.g. DID_CHANGE_RENEWAL_STATUS) bumped updated_at.
    const allowSkewedRevocation = isRevocationEvent && hasExactSameTx && isSameOrNewerPeriod
    const isOlderPeriodOnActive =
      sameTx &&
      existing.status === 'active' &&
      existingPaidPeriodValid &&
      existing.current_period_end !== null &&
      expiresDate !== null &&
      expiresDate < existing.current_period_end &&
      !isRevocationEvent

    if ((isOlderTimestamp && !allowSkewedRevocation) || isOlderPeriodOnActive) {
      await recordIgnoredWithOptionalRevocation()
      return noStoreJson({ received: true, ignored: true, reason: 'stale_event' })
    }
  }

  const storedCustomerToken = appAccountToken ?? (await deriveAppleAppAccountToken(userId))

  const statements: D1PreparedStatement[] = [
    env.DB.prepare(
      `INSERT INTO billing_events(provider, event_id, processed_at)
       VALUES ('apple', ?1, ?2)`,
    ).bind(notificationUUID, nowMs),
    env.DB.prepare(
      `INSERT INTO user_entitlements (
         user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
         current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
       )
       SELECT ?1, ?2, 'premium_yearly', 'apple', ?3, ?4, ?5, ?6, NULL, ?4, ?7
       WHERE (
         ?10 = 1
         OR (
           ?12 = 1
           AND NOT EXISTS (
             SELECT 1 FROM revoked_apple_transactions
             WHERE original_transaction_id = ?4 AND revoked_at > ?7
           )
           AND (
             ?13 IS NULL
             OR NOT EXISTS (
               SELECT 1 FROM revoked_apple_transaction_ids
               WHERE transaction_id = ?13 AND revoked_at > ?7
             )
           )
         )
         OR (
           ?10 = 0
           AND ?12 = 0
           AND NOT EXISTS (
             SELECT 1 FROM revoked_apple_transactions
             WHERE original_transaction_id = ?4 AND revoked_at >= ?7
           )
           AND (
             ?13 IS NULL
             OR NOT EXISTS (
               SELECT 1 FROM revoked_apple_transaction_ids
               WHERE transaction_id = ?13
             )
           )
         )
       )
       ON CONFLICT(user_id) DO UPDATE SET
         status = excluded.status,
         plan = excluded.plan,
         provider = 'apple',
         provider_customer_id = CASE
           WHEN user_entitlements.provider = 'apple'
           THEN COALESCE(excluded.provider_customer_id, user_entitlements.provider_customer_id)
           ELSE excluded.provider_customer_id
         END,
         provider_subscription_id = CASE
           WHEN user_entitlements.provider = 'apple'
           THEN COALESCE(excluded.provider_subscription_id, user_entitlements.provider_subscription_id)
           ELSE excluded.provider_subscription_id
         END,
         original_transaction_id = CASE
           WHEN user_entitlements.provider = 'apple'
           THEN COALESCE(excluded.original_transaction_id, user_entitlements.original_transaction_id)
           ELSE excluded.original_transaction_id
         END,
         current_period_end = excluded.current_period_end,
         cancel_at_period_end = excluded.cancel_at_period_end,
         updated_at = CASE
           WHEN user_entitlements.provider = 'apple'
           THEN MAX(user_entitlements.updated_at, excluded.updated_at)
           ELSE excluded.updated_at
         END
       WHERE (
         (
           (user_entitlements.provider IS NULL OR user_entitlements.provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
           AND (
             user_entitlements.status != 'active'
             OR (
               user_entitlements.current_period_end IS NOT NULL
               AND user_entitlements.current_period_end <= ?8
             )
           )
           AND (
             ?14 = 1
             OR user_entitlements.status != 'trialing'
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
           )
         )
         OR (
           user_entitlements.provider = 'trial'
           AND (
             ?14 = 1
             OR user_entitlements.status != 'trialing'
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
           )
         )
         OR (
           user_entitlements.provider IN ('polar', 'google_play')
           AND NOT (
             user_entitlements.status IN ('active', 'trialing', 'past_due')
             AND user_entitlements.current_period_end IS NOT NULL
             AND user_entitlements.current_period_end > ?8
           )
         )
         OR (
           user_entitlements.provider = 'apple'
           AND (
             user_entitlements.updated_at <= excluded.updated_at
             OR (
               ?10 = 1
               AND user_entitlements.original_transaction_id IS NOT NULL
               AND excluded.original_transaction_id IS NOT NULL
               AND user_entitlements.original_transaction_id = excluded.original_transaction_id
               AND (
                 user_entitlements.current_period_end IS NULL
                 OR ?11 IS NULL
                 OR ?11 >= user_entitlements.current_period_end
               )
             )
           )
           AND (
             ?9 = 0
             OR user_entitlements.status NOT IN ('active', 'past_due')
             OR user_entitlements.current_period_end IS NULL
             OR user_entitlements.current_period_end <= ?8
             OR user_entitlements.original_transaction_id IS NULL
             OR excluded.original_transaction_id IS NULL
             OR user_entitlements.original_transaction_id = excluded.original_transaction_id
           )
         )
       )`,
    ).bind(
      userId,
      mappedStatus,
      storedCustomerToken,
      originalTransactionId,
      periodEnd,
      cancelAtPeriodEnd ? 1 : 0,
      effectiveUpdatedAt,
      nowMs,
      isDowngrade ? 1 : 0,
      isRevocationEvent ? 1 : 0,
      expiresDate,
      isRefundReversed ? 1 : 0,
      transactionId,
      grantsActiveAccess ? 1 : 0,
    ),
  ]

  const isNewActiveResubscription =
    !isRevocationEvent &&
    mappedStatus === 'active' &&
    (notificationType === 'SUBSCRIBED' ||
      notificationType === 'DID_RENEW' ||
      notificationType === 'OFFER_REDEEMED')

  if (isRevocationEvent) {
    statements.push(
      ...buildRevocationStatements(
        env.DB,
        originalTransactionId,
        transactionId,
        effectiveRevokedWatermark,
        notificationType,
      ),
    )
  } else if (isRefundReversed) {
    statements.push(
      env.DB.prepare(
        'DELETE FROM revoked_apple_transactions WHERE original_transaction_id = ?1 AND revoked_at <= ?2',
      ).bind(originalTransactionId, effectiveUpdatedAt),
    )
    if (transactionId) {
      statements.push(
        env.DB.prepare(
          'DELETE FROM revoked_apple_transaction_ids WHERE transaction_id = ?1 AND revoked_at <= ?2',
        ).bind(transactionId, effectiveUpdatedAt),
      )
    } else {
      statements.push(
        env.DB.prepare(
          'DELETE FROM revoked_apple_transaction_ids WHERE original_transaction_id = ?1 AND revoked_at <= ?2',
        ).bind(originalTransactionId, effectiveUpdatedAt),
      )
    }
  } else if (isNewActiveResubscription) {
    statements.push(
      env.DB.prepare(
        `DELETE FROM revoked_apple_transactions
         WHERE original_transaction_id = ?1
           AND revoked_at < ?2
           AND (
             ?3 IS NULL
             OR NOT EXISTS (
               SELECT 1 FROM revoked_apple_transaction_ids WHERE transaction_id = ?3
             )
           )
           AND EXISTS (
             SELECT 1 FROM user_entitlements
             WHERE user_id = ?4
               AND provider = 'apple'
               AND original_transaction_id = ?1
               AND status = 'active'
               AND updated_at >= ?2
           )`,
      ).bind(originalTransactionId, effectiveUpdatedAt, transactionId, userId),
    )
  }

  let upsertChanges = 0
  try {
    const batchResults = await env.DB.batch(statements)
    upsertChanges = batchResults[1]?.meta.changes ?? 0
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
      return noStoreJson({ received: true, duplicate: true })
    }
    if (msg.includes('UNIQUE constraint failed')) {
      if (isRevocationEvent) {
        await recordRevokedAppleTransaction(
          env.DB,
          originalTransactionId,
          transactionId,
          effectiveRevokedWatermark,
          notificationType,
        ).catch(() => undefined)
      }
      return noStoreJson(
        {
          error: 'apple_transaction_already_linked',
          message: 'This App Store subscription is already linked to another rem account.',
        },
        409,
      )
    }
    throw err
  }

  const revokedOrExpired =
    mappedStatus === 'canceled' ||
    (mappedStatus === 'past_due' && (periodEnd === null || periodEnd <= nowMs))
  if (upsertChanges > 0 && revokedOrExpired) {
    await closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')
  }

  return noStoreJson({ received: true })
}
