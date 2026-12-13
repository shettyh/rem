import {
  checkSyncEntitlement,
  closeUserWebSocketsBestEffort,
  isPolarConfigured,
} from './entitlements'
import {
  BodyTooLargeError,
  isSafeHttpsUrl,
  noStoreJson,
  readTextWithCap,
  timingSafeHmacEqual,
} from './http'
import type { Env, PolarCheckoutResponse, PolarPortalResponse } from './types'

const DEFAULT_POLAR_API_BASE = 'https://api.polar.sh'
const ALLOWED_POLAR_API_BASES = new Set([
  'https://api.polar.sh',
  'https://sandbox-api.polar.sh',
])
const POLAR_FETCH_TIMEOUT_MS = 10_000
const WEBHOOK_TOLERANCE_SECONDS = 5 * 60
const MAX_POLAR_WEBHOOK_BODY_BYTES = 256 * 1024
const MAX_WEBHOOK_SIGNATURE_CANDIDATES = 10
const TEXT_ENCODER = new TextEncoder()

const POLAR_SUBSCRIPTION_EVENTS = new Set([
  'subscription.created',
  'subscription.active',
  'subscription.updated',
  'subscription.canceled',
  'subscription.uncanceled',
  'subscription.revoked',
])

interface PolarSubscriptionPayload {
  id?: unknown
  status?: unknown
  product_id?: unknown
  product?: {
    id?: unknown
  } | null
  customer_id?: unknown
  current_period_end?: unknown
  ends_at?: unknown
  ended_at?: unknown
  modified_at?: unknown
  cancel_at_period_end?: unknown
  metadata?: Record<string, unknown> | null
  customer?: {
    id?: unknown
    external_id?: unknown
  } | null
}

interface PolarWebhookEnvelope {
  type?: unknown
  data?: PolarSubscriptionPayload | null
}

export function getPolarApiBase(env: Env): string {
  const raw = env.POLAR_API_BASE?.trim()
  if (!raw) return DEFAULT_POLAR_API_BASE
  let end = raw.length
  while (end > 0 && raw.charCodeAt(end - 1) === 47) {
    end -= 1
  }
  const normalized = raw.slice(0, end)
  const allowUnsafe = env.ALLOW_UNSAFE_TEST_OVERRIDES?.trim().toLowerCase() === 'true'
  if (allowUnsafe) {
    return normalized.length > 0 ? normalized : DEFAULT_POLAR_API_BASE
  }
  const lower = normalized.toLowerCase()
  return ALLOWED_POLAR_API_BASES.has(lower) ? lower : DEFAULT_POLAR_API_BASE
}

function encodeBase64(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary)
}

function decodeBase64Std(input: string): Uint8Array {
  const cleaned = input.replace(/\s+/g, '')
  const binary = atob(cleaned)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return bytes
}

/**
 * Derive candidate Standard Webhooks HMAC key material:
 * - For `whsec_<base64>` secrets, try BOTH the base64-decoded bytes (Standard Webhooks spec)
 *   AND the literal UTF-8 bytes of the full secret string (Polar backend signing format).
 * - For legacy raw secrets (e.g. `polar_whs_...`), use literal UTF-8 bytes.
 */
function getWebhookSecretKeyCandidates(secret: string): Uint8Array[] {
  const trimmed = secret.trim()
  const literalBytes = TEXT_ENCODER.encode(trimmed)
  if (trimmed.startsWith('whsec_')) {
    const b64Part = trimmed.slice('whsec_'.length)
    if (b64Part.length > 0) {
      try {
        const decoded = decodeBase64Std(b64Part)
        if (decoded.byteLength > 0) {
          return [decoded, literalBytes]
        }
      } catch {
        // Fall through to literal UTF-8 bytes if not valid base64.
      }
    }
  }
  return [literalBytes]
}

async function computeStandardWebhookSignatureWithKey(
  keyBytes: Uint8Array,
  webhookId: string,
  webhookTimestamp: string,
  rawBody: string,
): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw',
    keyBytes,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const signedContent = TEXT_ENCODER.encode(`${webhookId}.${webhookTimestamp}.${rawBody}`)
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, signedContent))
  return encodeBase64(sig)
}

async function computeStandardWebhookSignature(
  secret: string,
  webhookId: string,
  webhookTimestamp: string,
  rawBody: string,
): Promise<string> {
  const [primaryKey] = getWebhookSecretKeyCandidates(secret)
  return computeStandardWebhookSignatureWithKey(primaryKey, webhookId, webhookTimestamp, rawBody)
}

export async function signPolarWebhook(
  secret: string,
  webhookId: string,
  webhookTimestamp: string,
  rawBody: string,
): Promise<string> {
  const b64 = await computeStandardWebhookSignature(secret, webhookId, webhookTimestamp, rawBody)
  return `v1,${b64}`
}

export async function verifyPolarWebhookSignature(
  secret: string,
  headers: Headers,
  rawBody: string,
  nowSec = Math.floor(Date.now() / 1000),
): Promise<{ ok: true; webhookId: string; timestampSec: number } | { ok: false; error: string }> {
  if (!secret || secret.trim().length === 0) {
    return { ok: false, error: 'missing_webhook_secret' }
  }

  const webhookId = headers.get('webhook-id')?.trim() ?? ''
  const webhookTimestamp = headers.get('webhook-timestamp')?.trim() ?? ''
  const webhookSignature = headers.get('webhook-signature')?.trim() ?? ''

  if (!webhookId || !webhookTimestamp || !webhookSignature) {
    return { ok: false, error: 'missing_webhook_headers' }
  }

  if (!/^\d+$/.test(webhookTimestamp)) {
    return { ok: false, error: 'invalid_webhook_timestamp' }
  }

  const ts = Number.parseInt(webhookTimestamp, 10)
  if (!Number.isSafeInteger(ts) || Math.abs(nowSec - ts) > WEBHOOK_TOLERANCE_SECONDS) {
    return { ok: false, error: 'webhook_timestamp_out_of_range' }
  }

  const keyCandidates = getWebhookSecretKeyCandidates(secret)
  const expectedSignatures = await Promise.all(
    keyCandidates.map((keyBytes) =>
      computeStandardWebhookSignatureWithKey(keyBytes, webhookId, webhookTimestamp, rawBody),
    ),
  )

  const candidates = webhookSignature
    .split(/\s+/)
    .filter((token) => token.length > 0)
    .slice(0, MAX_WEBHOOK_SIGNATURE_CANDIDATES)
  for (const token of candidates) {
    const commaIdx = token.indexOf(',')
    if (commaIdx === -1) continue
    const version = token.slice(0, commaIdx)
    const sig = token.slice(commaIdx + 1)
    if (version === 'v1' && sig.length > 0) {
      for (const expected of expectedSignatures) {
        if (await timingSafeHmacEqual(sig, expected)) {
          return { ok: true, webhookId, timestampSec: ts }
        }
      }
    }
  }

  return { ok: false, error: 'invalid_webhook_signature' }
}

function parseIsoTimestampMs(raw: unknown): number | null {
  if (typeof raw !== 'string' || raw.trim().length === 0) return null
  const ms = Date.parse(raw)
  return Number.isFinite(ms) ? ms : null
}

function nonEmptyString(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed.length > 0 ? trimmed : null
}

async function resolveWebhookUserId(
  db: D1Database,
  data: PolarSubscriptionPayload,
  subscriptionId: string | null,
  customerId: string | null,
): Promise<string | null> {
  // 1. Check already-linked provider_subscription_id first so metadata edits cannot reassign an active sub.
  if (subscriptionId) {
    const bySub = await db
      .prepare(
        `SELECT user_id FROM user_entitlements
         WHERE provider = 'polar' AND provider_subscription_id = ?1`,
      )
      .bind(subscriptionId)
      .first<{ user_id: string }>()
    if (bySub) return bySub.user_id
  }

  // 2. Prefer customer.external_id over metadata.user_id; fail closed if both are present and disagree.
  const externalCustomerId = nonEmptyString(data.customer?.external_id)
  const metaUserId = nonEmptyString(data.metadata?.user_id)
  if (externalCustomerId && metaUserId && externalCustomerId !== metaUserId) {
    return null
  }

  const primaryCandidate = externalCustomerId ?? metaUserId
  if (primaryCandidate) {
    const user = await db
      .prepare('SELECT id FROM users WHERE id = ?1')
      .bind(primaryCandidate)
      .first<{ id: string }>()
    if (user) return user.id
  }

  if (customerId) {
    const byCust = await db
      .prepare(
        `SELECT user_id FROM user_entitlements
         WHERE provider = 'polar' AND provider_customer_id = ?1`,
      )
      .bind(customerId)
      .first<{ user_id: string }>()
    if (byCust) return byCust.user_id
  }

  return null
}

export async function handleCreatePolarCheckout(
  request: Request,
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  now = Date.now(),
): Promise<Response> {
  if (authMethod === 'dev_token' || !env.DB) {
    return noStoreJson(
      {
        error: 'billing_unavailable',
        message: 'rem Premium checkout requires a signed-in account.',
      },
      400,
    )
  }

  if (!isPolarConfigured(env)) {
    return noStoreJson(
      {
        error: 'polar_not_configured',
        message: 'Web billing is not configured on this server yet.',
      },
      503,
    )
  }

  const current = await checkSyncEntitlement(env, userId, authMethod, now)
  const ent = current.entitlement

  if (ent.provider === 'apple' && (ent.state === 'active' || ent.state === 'past_due')) {
    return noStoreJson(
      {
        error: 'already_subscribed_apple',
        message:
          'Your rem Premium subscription is already active via the Apple App Store. Manage it in iOS Subscriptions.',
      },
      409,
    )
  }

  if (ent.provider === 'google_play' && (ent.state === 'active' || ent.state === 'past_due')) {
    return noStoreJson(
      {
        error: 'already_subscribed_google_play',
        message:
          'Your rem Premium subscription is already active via Google Play. Manage it in Google Play Subscriptions.',
      },
      409,
    )
  }

  if (ent.state === 'active') {
    return noStoreJson(
      {
        error: 'already_subscribed',
        message: 'Your rem Premium subscription is already active.',
      },
      409,
    )
  }

  let user: { id: string; email: string | null; email_verified: number | null } | null = null
  try {
    user = await env.DB.prepare('SELECT id, email, email_verified FROM users WHERE id = ?1')
      .bind(userId)
      .first<{ id: string; email: string | null; email_verified: number | null }>()
  } catch (err) {
    const msg = err instanceof Error ? err.message.toLowerCase() : ''
    if (!msg.includes('no such column')) {
      throw err
    }
    const legacy = await env.DB.prepare('SELECT id, email FROM users WHERE id = ?1')
      .bind(userId)
      .first<{ id: string; email: string | null }>()
    user = legacy ? { ...legacy, email_verified: 0 } : null
  }
  if (!user) {
    return noStoreJson({ error: 'account_not_found' }, 401)
  }

  const origin = new URL(request.url).origin
  const payload: Record<string, unknown> = {
    products: [env.POLAR_PRODUCT_ID!.trim()],
    external_customer_id: userId,
    metadata: { user_id: userId },
    success_url: `${origin}/premium?billing=success`,
  }
  if (user.email_verified === 1 && user.email) {
    payload.customer_email = user.email
  }

  let resp: Response
  try {
    resp = await fetch(`${getPolarApiBase(env)}/v1/checkouts/`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${env.POLAR_ACCESS_TOKEN!.trim()}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(POLAR_FETCH_TIMEOUT_MS),
    })
  } catch {
    return noStoreJson(
      {
        error: 'polar_checkout_failed',
        message: 'Could not reach Polar checkout service.',
      },
      502,
    )
  }

  if (!resp.ok) {
    await resp.body?.cancel().catch(() => undefined)
    return noStoreJson(
      {
        error: 'polar_checkout_failed',
        message: `Could not start checkout (Polar returned ${resp.status}).`,
      },
      502,
    )
  }

  const data = (await resp.json().catch(() => null)) as { url?: unknown } | null
  const checkoutUrl = nonEmptyString(data?.url)
  if (!checkoutUrl || !isSafeHttpsUrl(checkoutUrl)) {
    return noStoreJson(
      {
        error: 'polar_checkout_failed',
        message: 'Polar checkout response returned an invalid checkout URL.',
      },
      502,
    )
  }

  const result: PolarCheckoutResponse = { checkoutUrl }
  return noStoreJson(result)
}

export async function handleCreatePolarPortal(
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
): Promise<Response> {
  if (authMethod === 'dev_token' || !env.DB) {
    return noStoreJson(
      {
        error: 'billing_unavailable',
        message: 'Billing management requires a signed-in account.',
      },
      400,
    )
  }

  if (!isPolarConfigured(env)) {
    return noStoreJson(
      {
        error: 'polar_not_configured',
        message: 'Web billing is not configured on this server yet.',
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

  const row = await env.DB.prepare(
    'SELECT provider, provider_customer_id FROM user_entitlements WHERE user_id = ?1',
  )
    .bind(userId)
    .first<{ provider: string | null; provider_customer_id: string | null }>()

  const customerId = row?.provider === 'polar' ? nonEmptyString(row.provider_customer_id) : null
  if (!customerId) {
    return noStoreJson(
      {
        error: 'no_polar_customer',
        message: 'No Polar billing profile was found for this account.',
      },
      404,
    )
  }

  let resp: Response
  try {
    resp = await fetch(`${getPolarApiBase(env)}/v1/customer-sessions/`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${env.POLAR_ACCESS_TOKEN!.trim()}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify({ customer_id: customerId }),
      signal: AbortSignal.timeout(POLAR_FETCH_TIMEOUT_MS),
    })
  } catch {
    return noStoreJson(
      {
        error: 'polar_portal_failed',
        message: 'Could not reach Polar billing portal service.',
      },
      502,
    )
  }

  if (!resp.ok) {
    await resp.body?.cancel().catch(() => undefined)
    return noStoreJson(
      {
        error: 'polar_portal_failed',
        message: `Could not open billing portal (Polar returned ${resp.status}).`,
      },
      502,
    )
  }

  const data = (await resp.json().catch(() => null)) as {
    customer_portal_url?: unknown
  } | null
  const portalUrl = nonEmptyString(data?.customer_portal_url)
  if (!portalUrl || !isSafeHttpsUrl(portalUrl)) {
    return noStoreJson(
      {
        error: 'polar_portal_failed',
        message: 'Polar customer session response returned an invalid portal URL.',
      },
      502,
    )
  }

  const result: PolarPortalResponse = { portalUrl }
  return noStoreJson(result)
}

export async function handlePolarWebhook(
  request: Request,
  env: Env,
  nowMs = Date.now(),
): Promise<Response> {
  const secret = env.POLAR_WEBHOOK_SECRET?.trim()
  const expectedProductId = env.POLAR_PRODUCT_ID?.trim()
  if (!env.DB || !secret || !expectedProductId) {
    return noStoreJson({ error: 'polar_webhook_not_configured' }, 503)
  }

  let rawBody: string
  try {
    rawBody = await readTextWithCap(request, MAX_POLAR_WEBHOOK_BODY_BYTES)
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      return noStoreJson({ error: 'payload_too_large' }, 413)
    }
    return noStoreJson({ error: 'invalid_body' }, 400)
  }

  const verified = await verifyPolarWebhookSignature(
    secret,
    request.headers,
    rawBody,
    Math.floor(nowMs / 1000),
  )
  if (!verified.ok) {
    return noStoreJson({ error: verified.error }, 401)
  }

  let envelope: PolarWebhookEnvelope
  try {
    envelope = JSON.parse(rawBody) as PolarWebhookEnvelope
  } catch {
    return noStoreJson({ error: 'invalid_json' }, 400)
  }

  const eventType = nonEmptyString(envelope?.type)
  if (!eventType || !envelope.data || typeof envelope.data !== 'object') {
    return noStoreJson({ error: 'invalid_webhook_payload' }, 400)
  }

  const alreadyProcessed = await env.DB.prepare(
    `SELECT 1 AS seen FROM billing_events WHERE provider = 'polar' AND event_id = ?1`,
  )
    .bind(verified.webhookId)
    .first<{ seen: number }>()

  if (alreadyProcessed) {
    return noStoreJson({ received: true, duplicate: true })
  }

  const recordIgnoredEvent = async () => {
    await env.DB!.prepare(
      `INSERT OR IGNORE INTO billing_events(provider, event_id, processed_at)
       VALUES ('polar', ?1, ?2)`,
    )
      .bind(verified.webhookId, nowMs)
      .run()
  }

  if (!POLAR_SUBSCRIPTION_EVENTS.has(eventType)) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true })
  }

  const data = envelope.data

  // Verify subscription belongs to the configured Polar product (required fail-closed above).
  const eventProductId = nonEmptyString(data.product_id) ?? nonEmptyString(data.product?.id)
  if (eventProductId !== expectedProductId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'product_id_mismatch' })
  }

  const subscriptionId = nonEmptyString(data.id)
  if (!subscriptionId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'missing_subscription_id' })
  }
  const customerId = nonEmptyString(data.customer_id) ?? nonEmptyString(data.customer?.id)
  const userId = await resolveWebhookUserId(env.DB, data, subscriptionId, customerId)
  if (!userId) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'user_not_found' })
  }

  const rawStatus = nonEmptyString(data.status)?.toLowerCase() ?? ''
  if (rawStatus === 'incomplete') {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'subscription_incomplete' })
  }

  const rawPeriodEnd =
    parseIsoTimestampMs(data.current_period_end) ?? parseIsoTimestampMs(data.ends_at)
  let periodEnd = rawPeriodEnd
  const endedAt = parseIsoTimestampMs(data.ended_at)
  const clampedEndedAt = endedAt !== null ? Math.min(endedAt, nowMs) : null
  const terminalPeriodEnd =
    clampedEndedAt ?? (periodEnd !== null ? Math.min(periodEnd, nowMs) : nowMs)
  let cancelAtPeriodEnd = data.cancel_at_period_end === true
  const isTerminalRevocation =
    eventType === 'subscription.revoked' ||
    rawStatus === 'revoked' ||
    rawStatus === 'unpaid' ||
    rawStatus === 'incomplete_expired'
  let mappedStatus: 'active' | 'past_due' | 'canceled' | 'expired'

  if (isTerminalRevocation) {
    mappedStatus = 'canceled'
    cancelAtPeriodEnd = true
    periodEnd = terminalPeriodEnd
  } else if (rawStatus === 'past_due') {
    mappedStatus = 'past_due'
    if (eventType === 'subscription.canceled') {
      cancelAtPeriodEnd = true
    }
  } else if (eventType === 'subscription.canceled' || rawStatus === 'canceled') {
    cancelAtPeriodEnd = true
    // Only keep access until period end for explicitly valid scheduled-cancellation shapes
    // (active/trialing, or Polar's `status: 'canceled'` with `cancel_at_period_end === true` and no `ended_at`).
    // Never map immediate cancellations or unknown statuses to 'active'.
    const statusAllowsRemainingPeriod =
      rawStatus === 'active' ||
      rawStatus === 'trialing' ||
      (rawStatus === 'canceled' && data.cancel_at_period_end === true)
    const hasRemainingPeriod =
      statusAllowsRemainingPeriod &&
      endedAt === null &&
      periodEnd !== null &&
      periodEnd > nowMs
    mappedStatus = hasRemainingPeriod ? 'active' : 'canceled'
    if (!hasRemainingPeriod) {
      periodEnd = terminalPeriodEnd
    }
  } else if (eventType === 'subscription.uncanceled') {
    if ((rawStatus === 'active' || rawStatus === 'trialing') && periodEnd !== null && periodEnd > nowMs) {
      mappedStatus = 'active'
      cancelAtPeriodEnd = false
    } else if (periodEnd === null && (rawStatus === 'active' || rawStatus === 'trialing')) {
      await recordIgnoredEvent()
      return noStoreJson({ received: true, ignored: true, reason: 'missing_period_end' })
    } else {
      mappedStatus = 'expired'
      cancelAtPeriodEnd = true
      periodEnd = terminalPeriodEnd
    }
  } else if (rawStatus === 'active' || rawStatus === 'trialing') {
    // Allowlist strictly 'active' and 'trialing'; require finite non-null current_period_end.
    if (periodEnd === null) {
      await recordIgnoredEvent()
      return noStoreJson({ received: true, ignored: true, reason: 'missing_period_end' })
    }
    if (periodEnd <= nowMs) {
      mappedStatus = 'expired'
      cancelAtPeriodEnd = true
    } else {
      mappedStatus = 'active'
    }
  } else {
    // Fail-closed on any unknown or unrecognized Polar subscription status.
    mappedStatus = 'expired'
    cancelAtPeriodEnd = true
    periodEnd = terminalPeriodEnd
  }

  const existing = await env.DB.prepare(
    `SELECT provider, status, provider_subscription_id, current_period_end, updated_at
     FROM user_entitlements WHERE user_id = ?1`,
  )
    .bind(userId)
    .first<{
      provider: string | null
      status: string
      provider_subscription_id: string | null
      current_period_end: number | null
      updated_at: number
    }>()

  const existingPaidPeriodValid = existing
    ? existing.current_period_end !== null && existing.current_period_end > nowMs
    : false
  const isDowngrade =
    mappedStatus === 'canceled' ||
    mappedStatus === 'expired' ||
    mappedStatus === 'past_due' ||
    cancelAtPeriodEnd
  const grantsActiveAccess =
    mappedStatus === 'active' ||
    (mappedStatus === 'past_due' && periodEnd !== null && periodEnd > nowMs)

  // Never let ANY unsolicited Polar webhook overwrite an active/trialing/past_due-in-grace Apple subscription.
  if (
    existing?.provider === 'apple' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'active_apple_subscription' })
  }

  // Never let ANY unsolicited Polar webhook overwrite an active/trialing/past_due-in-grace Google Play subscription.
  if (
    existing?.provider === 'google_play' &&
    (existing.status === 'active' ||
      existing.status === 'trialing' ||
      existing.status === 'past_due') &&
    existingPaidPeriodValid
  ) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'active_google_play_subscription' })
  }

  // Never let ANY Polar webhook overwrite an active complimentary/manual grant (including provider IS NULL).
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
    await recordIgnoredEvent()
    return noStoreJson({
      received: true,
      ignored: true,
      reason: 'active_complimentary_subscription',
    })
  }

  // Never let a downgrade/terminal Polar webhook destroy an active free trial.
  if (
    existing &&
    (existing.provider === 'trial' || existing.provider === null) &&
    existing.status === 'trialing' &&
    existingPaidPeriodValid &&
    !grantsActiveAccess
  ) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'active_trial' })
  }

  // Never let a delayed downgrade for a superseded Polar subscription overwrite a newer active/grace one.
  if (
    isDowngrade &&
    existing?.provider === 'polar' &&
    (existing.status === 'active' || existing.status === 'past_due') &&
    existingPaidPeriodValid &&
    existing.provider_subscription_id &&
    existing.provider_subscription_id !== subscriptionId
  ) {
    await recordIgnoredEvent()
    return noStoreJson({ received: true, ignored: true, reason: 'superseded_subscription' })
  }

  const modifiedAtMs = parseIsoTimestampMs(data.modified_at)
  const hasMsPrecision = modifiedAtMs !== null
  const eventTimeMs = modifiedAtMs ?? verified.timestampSec * 1000
  let effectiveEventTimeMs = eventTimeMs

  if (existing?.provider === 'polar') {
    const isOlderTimestamp = hasMsPrecision
      ? eventTimeMs < existing.updated_at
      : Math.floor(eventTimeMs / 1000) < Math.floor(existing.updated_at / 1000)
    const hasExactSameSub =
      Boolean(existing.provider_subscription_id) &&
      existing.provider_subscription_id === subscriptionId
    const sameSub = !existing.provider_subscription_id || hasExactSameSub
    const isOlderPeriodOnActive =
      sameSub &&
      existing.status === 'active' &&
      existingPaidPeriodValid &&
      existing.current_period_end !== null &&
      rawPeriodEnd !== null &&
      rawPeriodEnd < existing.current_period_end &&
      !isTerminalRevocation
    const allowSkewedRevocation = isTerminalRevocation && hasExactSameSub
    const isSameSecondResurrection =
      !isTerminalRevocation &&
      hasExactSameSub &&
      existing.status === 'canceled' &&
      mappedStatus !== 'canceled' &&
      (hasMsPrecision
        ? eventTimeMs === existing.updated_at
        : Math.floor(eventTimeMs / 1000) === Math.floor(existing.updated_at / 1000))

    if (
      (isOlderTimestamp && !allowSkewedRevocation) ||
      isOlderPeriodOnActive ||
      isSameSecondResurrection
    ) {
      await recordIgnoredEvent()
      return noStoreJson({ received: true, ignored: true, reason: 'stale_event' })
    }

    if (
      !hasMsPrecision &&
      Math.floor(eventTimeMs / 1000) === Math.floor(existing.updated_at / 1000)
    ) {
      effectiveEventTimeMs = Math.max(eventTimeMs, existing.updated_at)
    }
  }

  let upsertChanges = 0
  try {
    const batchResults = await env.DB.batch([
      env.DB.prepare(
        `INSERT INTO billing_events(provider, event_id, processed_at)
         VALUES ('polar', ?1, ?2)`,
      ).bind(verified.webhookId, nowMs),
      env.DB.prepare(
        `INSERT INTO user_entitlements (
           user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
           current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
         ) VALUES (?1, ?2, 'premium_yearly', 'polar', ?3, ?4, ?5, ?6, NULL, NULL, ?7)
         ON CONFLICT(user_id) DO UPDATE SET
           status = excluded.status,
           plan = excluded.plan,
           provider = 'polar',
           provider_customer_id = CASE
             WHEN user_entitlements.provider = 'polar'
             THEN COALESCE(excluded.provider_customer_id, user_entitlements.provider_customer_id)
             ELSE excluded.provider_customer_id
           END,
           provider_subscription_id = CASE
             WHEN user_entitlements.provider = 'polar'
             THEN COALESCE(excluded.provider_subscription_id, user_entitlements.provider_subscription_id)
             ELSE excluded.provider_subscription_id
           END,
           original_transaction_id = NULL,
           current_period_end = excluded.current_period_end,
           cancel_at_period_end = excluded.cancel_at_period_end,
           updated_at = CASE
             WHEN user_entitlements.provider = 'polar'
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
               ?11 = 1
               OR user_entitlements.status != 'trialing'
               OR user_entitlements.current_period_end IS NULL
               OR user_entitlements.current_period_end <= ?8
             )
           )
           OR (
             user_entitlements.provider = 'trial'
             AND (
               ?11 = 1
               OR user_entitlements.status != 'trialing'
               OR user_entitlements.current_period_end IS NULL
               OR user_entitlements.current_period_end <= ?8
             )
           )
           OR (
             user_entitlements.provider IN ('apple', 'google_play')
             AND NOT (
               user_entitlements.status IN ('active', 'trialing', 'past_due')
               AND user_entitlements.current_period_end IS NOT NULL
               AND user_entitlements.current_period_end > ?8
             )
           )
           OR (
             user_entitlements.provider = 'polar'
             AND (
               (
                 ?10 = 1
                 AND user_entitlements.provider_subscription_id IS NOT NULL
                 AND excluded.provider_subscription_id IS NOT NULL
                 AND user_entitlements.provider_subscription_id = excluded.provider_subscription_id
               )
               OR (
                 user_entitlements.updated_at <= excluded.updated_at
                 AND NOT (
                   ?10 = 0
                   AND user_entitlements.status = 'canceled'
                   AND excluded.status != 'canceled'
                   AND user_entitlements.provider_subscription_id IS NOT NULL
                   AND excluded.provider_subscription_id IS NOT NULL
                   AND user_entitlements.provider_subscription_id = excluded.provider_subscription_id
                   AND user_entitlements.updated_at = excluded.updated_at
                 )
               )
             )
             AND (
               ?9 = 0
               OR user_entitlements.status NOT IN ('active', 'past_due')
               OR user_entitlements.current_period_end IS NULL
               OR user_entitlements.current_period_end <= ?8
               OR user_entitlements.provider_subscription_id IS NULL
               OR excluded.provider_subscription_id IS NULL
               OR user_entitlements.provider_subscription_id = excluded.provider_subscription_id
             )
           )
         )`,
      ).bind(
        userId,
        mappedStatus,
        customerId,
        subscriptionId,
        periodEnd,
        cancelAtPeriodEnd ? 1 : 0,
        effectiveEventTimeMs,
        nowMs,
        isDowngrade ? 1 : 0,
        isTerminalRevocation ? 1 : 0,
        grantsActiveAccess ? 1 : 0,
      ),
    ])
    upsertChanges = batchResults[1]?.meta.changes ?? 0
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed') && msg.includes('billing_events')) {
      return noStoreJson({ received: true, duplicate: true })
    }
    throw err
  }

  const revokedOrExpired =
    mappedStatus === 'canceled' ||
    mappedStatus === 'expired' ||
    (mappedStatus === 'past_due' && (periodEnd === null || periodEnd <= nowMs))
  if (upsertChanges > 0 && revokedOrExpired) {
    await closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')
  }

  return noStoreJson({ received: true })
}

export async function revokePolarSubscriptionById(
  env: Env,
  subscriptionId: string | null,
): Promise<boolean> {
  const subId = nonEmptyString(subscriptionId)
  const accessToken = env.POLAR_ACCESS_TOKEN?.trim()
  if (!subId || !accessToken) return true

  try {
    const resp = await fetch(
      `${getPolarApiBase(env)}/v1/subscriptions/${encodeURIComponent(subId)}`,
      {
        method: 'DELETE',
        headers: {
          Authorization: `Bearer ${accessToken}`,
          Accept: 'application/json',
        },
        signal: AbortSignal.timeout(POLAR_FETCH_TIMEOUT_MS),
      },
    )
    await resp.body?.cancel().catch(() => undefined)
    if (resp.ok || resp.status === 404) {
      return true
    }
    console.error(`[polar] failed to revoke subscription ${subId}: HTTP ${resp.status}`)
    return false
  } catch (err) {
    console.error(`[polar] error revoking subscription ${subId}:`, err)
    return false
  }
}

export async function revokePolarSubscriptionForAccountDeletion(
  env: Env,
  userId: string,
  subscriptionIdOverride?: string | null,
): Promise<void> {
  if (!env.POLAR_ACCESS_TOKEN?.trim()) return

  let subscriptionId = nonEmptyString(subscriptionIdOverride)
  if (!subscriptionId) {
    if (!env.DB) return
    let row: {
      provider: string | null
      status: string
      provider_subscription_id: string | null
    } | null = null
    try {
      row = await env.DB.prepare(
        `SELECT provider, status, provider_subscription_id
         FROM user_entitlements WHERE user_id = ?1`,
      )
        .bind(userId)
        .first<{
          provider: string | null
          status: string
          provider_subscription_id: string | null
        }>()
    } catch {
      return
    }

    if (
      row?.provider !== 'polar' ||
      !row.provider_subscription_id ||
      (row.status !== 'active' && row.status !== 'past_due')
    ) {
      return
    }
    subscriptionId = row.provider_subscription_id
  }

  await revokePolarSubscriptionById(env, subscriptionId)
}
