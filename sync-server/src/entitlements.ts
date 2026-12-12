import { isDevAuthEnabled } from './auth'
import { noStoreJson } from './http'
import type {
  AccountInfo,
  EntitlementInfo,
  EntitlementState,
  Env,
  SubscriptionStatus,
} from './types'

const DEFAULT_TRIAL_DAYS = 30
const DEFAULT_PRICE_DISPLAY = '$5/year'
const DAY_MS = 86_400_000
const TEXT_ENCODER = new TextEncoder()

export interface SyncEntitlementResult {
  syncEnabled: boolean
  subscriptionRequired: boolean
  subscriptionStatus: SubscriptionStatus
  upgradeUrl: string | null
  entitlement: EntitlementInfo
}

interface EntitlementRow {
  status: string
  plan: string | null
  provider: string | null
  provider_customer_id: string | null
  provider_subscription_id: string | null
  current_period_end: number | null
  cancel_at_period_end: number | null
  trial_started_at: number | null
  original_transaction_id: string | null
}

function bytesToHex(bytes: Uint8Array): string {
  let hex = ''
  for (let i = 0; i < bytes.byteLength; i++) {
    hex += bytes[i].toString(16).padStart(2, '0')
  }
  return hex
}

function isMissingSchemaError(err: unknown): boolean {
  const msg = err instanceof Error ? err.message.toLowerCase() : ''
  return msg.includes('no such column') || msg.includes('no such table')
}

async function computeDomainHmacHex(env: Env, domainMessage: string): Promise<string> {
  const encoded = TEXT_ENCODER.encode(domainMessage)
  const secret = env.TRIAL_HMAC_SECRET?.trim() || env.JWT_SECRET?.trim() || ''
  if (secret.length > 0) {
    const key = await crypto.subtle.importKey(
      'raw',
      TEXT_ENCODER.encode(secret),
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['sign'],
    )
    const mac = await crypto.subtle.sign('HMAC', key, encoded)
    return bytesToHex(new Uint8Array(mac))
  }
  const digest = await crypto.subtle.digest('SHA-256', encoded)
  return bytesToHex(new Uint8Array(digest))
}

export async function computeTrialClaimHmac(
  env: Env,
  provider: string,
  providerSub: string,
): Promise<string> {
  return computeDomainHmacHex(env, `rem:trial-claim:v1:${provider}:${providerSub}`)
}

export async function computeEmailTrialClaimHmac(
  env: Env,
  normalizedEmail: string,
): Promise<string> {
  const canonical = normalizedEmail.normalize('NFC').trim().toLowerCase()
  return computeDomainHmacHex(env, `rem:trial-claim-email:v1:${canonical}`)
}

async function getUserTrialClaimHmacs(env: Env, userId: string): Promise<string[]> {
  if (!env.DB) return []
  const identities = await env.DB.prepare(
    'SELECT provider, provider_sub FROM auth_identities WHERE user_id = ?1',
  )
    .bind(userId)
    .all<{ provider: string; provider_sub: string }>()
  const unique = new Set<string>()
  for (const row of identities.results) {
    if (!row.provider || !row.provider_sub) continue
    unique.add(await computeTrialClaimHmac(env, row.provider, row.provider_sub))
  }
  try {
    const user = await env.DB.prepare('SELECT email, email_verified FROM users WHERE id = ?1')
      .bind(userId)
      .first<{ email: string | null; email_verified: number | null }>()
    const trimmedEmail = user?.email_verified === 1 ? user.email?.trim() : ''
    if (trimmedEmail) {
      unique.add(await computeEmailTrialClaimHmac(env, trimmedEmail))
    }
  } catch (err) {
    if (!isMissingSchemaError(err)) {
      throw err
    }
  }
  return Array.from(unique)
}

async function hasPriorTrialClaim(env: Env, userId: string): Promise<boolean> {
  if (!env.DB) return false
  try {
    const hmacs = await getUserTrialClaimHmacs(env, userId)
    for (const hmac of hmacs) {
      const row = await env.DB.prepare(
        'SELECT 1 AS claimed FROM trial_claims WHERE identity_hmac = ?1',
      )
        .bind(hmac)
        .first<{ claimed: number }>()
      if (row) return true
    }
    return false
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('no such table')) {
      return false
    }
    throw err
  }
}

/**
 * Best-effort close active Durable Object WebSockets for a user when their
 * paid entitlement is revoked or expires.
 */
export async function closeUserWebSocketsBestEffort(
  env: Env,
  userId: string,
  reason = 'entitlement_revoked',
  familyId?: string,
): Promise<void> {
  if (!env.USER_SYNC) return
  try {
    const stub = env.USER_SYNC.get(env.USER_SYNC.idFromName(userId)) as unknown as {
      closeWebSockets?: (r?: string, f?: string) => Promise<number>
    }
    if (typeof stub.closeWebSockets === 'function') {
      if (familyId !== undefined) {
        await stub.closeWebSockets(reason, familyId)
      } else {
        await stub.closeWebSockets(reason)
      }
    }
  } catch {
    // Best-effort: never fail billing operations on DO RPC error.
  }
}

export function isSubscriptionRequired(env: Env): boolean {
  return env.REQUIRE_SUBSCRIPTION?.trim().toLowerCase() === 'true'
}

export function getUpgradeUrl(env: Env): string | null {
  const trimmed = env.UPGRADE_URL?.trim()
  return trimmed && trimmed.length > 0 ? trimmed : null
}

export function getTrialDays(env: Env): number {
  const raw = env.TRIAL_DAYS?.trim()
  if (!raw) return DEFAULT_TRIAL_DAYS
  const parsed = Number.parseInt(raw, 10)
  return Number.isFinite(parsed) && parsed > 0 && parsed <= 365 ? parsed : DEFAULT_TRIAL_DAYS
}

export function getPriceDisplay(env: Env): string {
  const trimmed = env.CLOUD_PRICE_DISPLAY?.trim()
  return trimmed && trimmed.length > 0 ? trimmed : DEFAULT_PRICE_DISPLAY
}

export function isPolarConfigured(env: Env): boolean {
  return Boolean(env.POLAR_ACCESS_TOKEN?.trim() && env.POLAR_PRODUCT_ID?.trim())
}

function isEmailAllowlisted(env: Env, email: string | null): boolean {
  if (!email || !env.ALLOWED_EMAILS) return false
  const target = email.trim().toLowerCase()
  if (!target) return false
  return env.ALLOWED_EMAILS.split(',')
    .map((entry) => entry.trim().toLowerCase())
    .filter((entry) => entry.length > 0)
    .includes(target)
}

function parseSubscriptionStatus(raw: string | null | undefined): SubscriptionStatus {
  switch (raw) {
    case 'active':
    case 'trialing':
    case 'past_due':
    case 'canceled':
    case 'allowlisted':
      return raw
    default:
      return 'none'
  }
}

async function fetchEntitlementRow(db: D1Database, userId: string): Promise<EntitlementRow | null> {
  try {
    return await db
      .prepare(
        `SELECT status, plan, provider, provider_customer_id, provider_subscription_id,
                current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id
         FROM user_entitlements WHERE user_id = ?1`,
      )
      .bind(userId)
      .first<EntitlementRow>()
  } catch (err) {
    if (!isMissingSchemaError(err)) {
      throw err
    }
    const msg = err instanceof Error ? err.message.toLowerCase() : ''
    if (msg.includes('no such table')) {
      return null
    }
    // Fallback if migration 0004 columns have not been applied yet.
    try {
      const legacy = await db
        .prepare(
          `SELECT status, plan, provider, provider_customer_id, provider_subscription_id, current_period_end
           FROM user_entitlements WHERE user_id = ?1`,
        )
        .bind(userId)
        .first<{
          status: string
          plan: string | null
          provider: string | null
          provider_customer_id: string | null
          provider_subscription_id: string | null
          current_period_end: number | null
        }>()
      if (!legacy) return null
      return {
        ...legacy,
        cancel_at_period_end: 0,
        trial_started_at: null,
        original_transaction_id: null,
      }
    } catch (innerErr) {
      if (!isMissingSchemaError(innerErr)) {
        throw innerErr
      }
      return null
    }
  }
}

function makeEntitlementInfo(
  env: Env,
  fields: {
    state: EntitlementState
    syncEnabled: boolean
    provider: string | null
    plan: string | null
    expiresAt: number | null
    cancelAtPeriodEnd: boolean
    canStartTrial: boolean
    canManageBilling?: boolean
  },
): EntitlementInfo {
  const polarConfigured = isPolarConfigured(env)
  const canSubscribePolar =
    polarConfigured &&
    fields.state !== 'self_hosted' &&
    fields.state !== 'active' &&
    !(
      fields.state === 'past_due' &&
      (fields.provider === 'apple' || fields.provider === 'google_play')
    )

  return {
    state: fields.state,
    syncEnabled: fields.syncEnabled,
    provider: fields.provider,
    plan: fields.plan,
    expiresAt: fields.expiresAt,
    cancelAtPeriodEnd: fields.cancelAtPeriodEnd,
    canStartTrial: fields.canStartTrial,
    trialDays: getTrialDays(env),
    priceDisplay: getPriceDisplay(env),
    canSubscribePolar,
    canManageBilling: Boolean(fields.canManageBilling && polarConfigured),
  }
}

export async function checkSyncEntitlement(
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  now = Date.now(),
): Promise<SyncEntitlementResult> {
  const required = isSubscriptionRequired(env)
  const upgradeUrl = getUpgradeUrl(env)

  // 1. Self-hosted mode or authorized dev_token (only when dev auth is explicitly enabled)
  if (!required || (authMethod === 'dev_token' && isDevAuthEnabled(env))) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'self_hosted',
      syncEnabled: true,
      provider: authMethod === 'dev_token' ? 'dev_token' : 'self_hosted',
      plan: 'self_hosted',
      expiresAt: null,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: true,
      subscriptionRequired: required,
      subscriptionStatus: required ? 'allowlisted' : 'none',
      upgradeUrl,
      entitlement,
    }
  }

  if (authMethod === 'dev_token') {
    const entitlement = makeEntitlementInfo(env, {
      state: 'none',
      syncEnabled: false,
      provider: null,
      plan: null,
      expiresAt: null,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: false,
      subscriptionRequired: true,
      subscriptionStatus: 'none',
      upgradeUrl,
      entitlement,
    }
  }

  if (!env.DB) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'none',
      syncEnabled: false,
      provider: null,
      plan: null,
      expiresAt: null,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: false,
      subscriptionRequired: true,
      subscriptionStatus: 'none',
      upgradeUrl,
      entitlement,
    }
  }

  // 2. Allowlist (ALLOWED_EMAILS or legacy approved early_access row) — requires email_verified = 1
  let user: { email: string | null; email_verified: number | null } | null = null
  try {
    user = await env.DB.prepare('SELECT email, email_verified FROM users WHERE id = ?1')
      .bind(userId)
      .first<{ email: string | null; email_verified: number | null }>()
  } catch (err) {
    if (!isMissingSchemaError(err)) {
      throw err
    }
    // Fail closed if migration 0008 has not been applied yet: never trust unverified emails.
    user = null
  }
  const normalizedEmail =
    user?.email_verified === 1 ? (user.email?.trim().toLowerCase() ?? null) : null

  if (isEmailAllowlisted(env, normalizedEmail)) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'active',
      syncEnabled: true,
      provider: 'allowlist',
      plan: 'allowlist',
      expiresAt: null,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: true,
      subscriptionRequired: true,
      subscriptionStatus: 'allowlisted',
      upgradeUrl,
      entitlement,
    }
  }

  if (normalizedEmail) {
    try {
      const earlyAccess = await env.DB.prepare(
        'SELECT status FROM early_access WHERE email = ?1',
      )
        .bind(normalizedEmail)
        .first<{ status: string }>()
      if (earlyAccess?.status === 'approved') {
        const entitlement = makeEntitlementInfo(env, {
          state: 'active',
          syncEnabled: true,
          provider: 'allowlist',
          plan: 'early_access',
          expiresAt: null,
          cancelAtPeriodEnd: false,
          canStartTrial: false,
        })
        return {
          syncEnabled: true,
          subscriptionRequired: true,
          subscriptionStatus: 'allowlisted',
          upgradeUrl,
          entitlement,
        }
      }
    } catch (err) {
      if (!isMissingSchemaError(err)) {
        throw err
      }
      // Ignore if the early_access migration has not been applied yet.
    }
  }

  // 3. user_entitlements row
  const row = await fetchEntitlementRow(env.DB, userId)
  if (!row) {
    const alreadyClaimed = await hasPriorTrialClaim(env, userId)
    const entitlement = makeEntitlementInfo(env, {
      state: 'none',
      syncEnabled: false,
      provider: null,
      plan: null,
      expiresAt: null,
      cancelAtPeriodEnd: false,
      canStartTrial: !alreadyClaimed,
    })
    return {
      syncEnabled: false,
      subscriptionRequired: true,
      subscriptionStatus: 'none',
      upgradeUrl,
      entitlement,
    }
  }

  const provider = row.provider ?? null
  const plan = row.plan ?? null
  const expiresAt = row.current_period_end ?? null
  const cancelAtPeriodEnd = Boolean(row.cancel_at_period_end)
  const hasPolarCustomer = provider === 'polar' && Boolean(row.provider_customer_id)
  const isPaidProvider =
    provider === 'apple' || provider === 'polar' || provider === 'google_play'
  // Paid providers (Apple/Polar/Google Play) MUST have a finite, non-null future expiration timestamp.
  const paidPeriodValid = expiresAt !== null && Number.isFinite(expiresAt) && expiresAt > now
  const manualPeriodValid = expiresAt === null || (Number.isFinite(expiresAt) && expiresAt > now)

  // 3a. Paid active subscription
  if (isPaidProvider && row.status === 'active' && paidPeriodValid) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'active',
      syncEnabled: true,
      provider,
      plan,
      expiresAt,
      cancelAtPeriodEnd,
      canStartTrial: false,
      canManageBilling: hasPolarCustomer,
    })
    return {
      syncEnabled: true,
      subscriptionRequired: true,
      subscriptionStatus: 'active',
      upgradeUrl,
      entitlement,
    }
  }

  // 3b. Paid past_due (grace period while now < expiresAt)
  if (isPaidProvider && row.status === 'past_due') {
    const graceActive = paidPeriodValid
    const entitlement = makeEntitlementInfo(env, {
      state: 'past_due',
      syncEnabled: graceActive,
      provider,
      plan,
      expiresAt,
      cancelAtPeriodEnd,
      canStartTrial: false,
      canManageBilling: hasPolarCustomer,
    })
    return {
      syncEnabled: graceActive,
      subscriptionRequired: true,
      subscriptionStatus: 'past_due',
      upgradeUrl,
      entitlement,
    }
  }

  // 3c. Manual / complimentary active grant
  if (!isPaidProvider && provider !== 'trial' && row.status === 'active' && manualPeriodValid) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'active',
      syncEnabled: true,
      provider: provider ?? 'allowlist',
      plan: plan ?? 'allowlist',
      expiresAt,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: true,
      subscriptionRequired: true,
      subscriptionStatus: 'active',
      upgradeUrl,
      entitlement,
    }
  }

  // 3d. Trialing
  if ((provider === 'trial' || row.status === 'trialing') && row.status === 'trialing' && paidPeriodValid) {
    const entitlement = makeEntitlementInfo(env, {
      state: 'trialing',
      syncEnabled: true,
      provider: provider ?? 'trial',
      plan: plan ?? `trial_${getTrialDays(env)}d`,
      expiresAt,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
    })
    return {
      syncEnabled: true,
      subscriptionRequired: true,
      subscriptionStatus: 'trialing',
      upgradeUrl,
      entitlement,
    }
  }

  // 3e. Expired (prior entitlement/trial row exists, no longer active)
  // Reject pre-0004 expired provider='trial' (or status='trialing') rows even when trial_started_at IS NULL.
  let canStartTrial =
    row.trial_started_at === null &&
    !isPaidProvider &&
    provider !== 'trial' &&
    row.status !== 'trialing'
  if (canStartTrial) {
    canStartTrial = !(await hasPriorTrialClaim(env, userId))
  }
  const entitlement = makeEntitlementInfo(env, {
    state: 'expired',
    syncEnabled: false,
    provider,
    plan,
    expiresAt,
    cancelAtPeriodEnd,
    canStartTrial,
    canManageBilling: hasPolarCustomer,
  })
  return {
    syncEnabled: false,
    subscriptionRequired: true,
    subscriptionStatus: parseSubscriptionStatus(row.status),
    upgradeUrl,
    entitlement,
  }
}

export async function getAccountInfo(
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  now = Date.now(),
): Promise<AccountInfo> {
  const result = await checkSyncEntitlement(env, userId, authMethod, now)
  if (authMethod === 'dev_token' || !env.DB) {
    return {
      id: userId,
      email: null,
      providers: authMethod === 'dev_token' ? ['dev_token'] : [],
      authMethod,
      ...result,
    }
  }

  const user = await env.DB.prepare('SELECT id, email FROM users WHERE id = ?1')
    .bind(userId)
    .first<{ id: string; email: string | null }>()
  const identities = await env.DB.prepare(
    'SELECT provider FROM auth_identities WHERE user_id = ?1 ORDER BY created_at ASC',
  )
    .bind(userId)
    .all<{ provider: string }>()

  return {
    id: user?.id ?? userId,
    email: user?.email ?? null,
    providers: identities.results.map((r) => r.provider),
    authMethod,
    ...result,
  }
}

export async function handleStartTrial(
  env: Env,
  userId: string,
  authMethod: 'jwt' | 'dev_token',
  now = Date.now(),
): Promise<Response> {
  if (authMethod === 'dev_token') {
    if (!isDevAuthEnabled(env)) {
      return noStoreJson(
        {
          error: 'dev_token_forbidden',
          message: 'Dev auth token is not enabled on this server.',
        },
        403,
      )
    }
    const info = await getAccountInfo(env, userId, authMethod, now)
    return noStoreJson(info)
  }

  if (!env.DB) {
    const info = await getAccountInfo(env, userId, authMethod, now)
    return noStoreJson(info)
  }

  const userExists = await env.DB.prepare('SELECT id FROM users WHERE id = ?1')
    .bind(userId)
    .first<{ id: string }>()
  if (!userExists) {
    return noStoreJson({ error: 'account_not_found' }, 401)
  }

  const current = await getAccountInfo(env, userId, authMethod, now)
  const state = current.entitlement.state
  if (state === 'self_hosted' || state === 'active' || state === 'trialing') {
    return noStoreJson(current)
  }

  if (
    state === 'past_due' ||
    current.entitlement.provider === 'apple' ||
    current.entitlement.provider === 'polar' ||
    current.entitlement.provider === 'google_play'
  ) {
    return noStoreJson(
      {
        error: 'trial_not_eligible',
        message: 'Accounts with a paid or past-due subscription are not eligible for a free trial.',
      },
      409,
    )
  }

  const existing = await fetchEntitlementRow(env.DB, userId)
  if (
    existing &&
    (existing.trial_started_at !== null ||
      existing.provider === 'trial' ||
      existing.status === 'trialing')
  ) {
    return noStoreJson(
      {
        error: 'trial_already_used',
        message: 'The free trial has already been used for this account.',
      },
      409,
    )
  }
  if (
    existing &&
    (existing.provider === 'apple' ||
      existing.provider === 'polar' ||
      existing.provider === 'google_play' ||
      existing.status === 'past_due')
  ) {
    return noStoreJson(
      {
        error: 'trial_not_eligible',
        message: 'Accounts with a paid or past-due subscription are not eligible for a free trial.',
      },
      409,
    )
  }

  const trialDays = getTrialDays(env)
  const periodEnd = now + trialDays * DAY_MS
  const plan = `trial_${trialDays}d`
  const claimHmacs = await getUserTrialClaimHmacs(env, userId)

  const upsertStmt = env.DB.prepare(
    `INSERT INTO user_entitlements (
       user_id, status, plan, provider, provider_customer_id, provider_subscription_id,
       current_period_end, cancel_at_period_end, trial_started_at, original_transaction_id, updated_at
     ) VALUES (?1, 'trialing', ?2, 'trial', NULL, NULL, ?3, 0, ?4, NULL, ?4)
     ON CONFLICT(user_id) DO UPDATE SET
       status = 'trialing',
       plan = excluded.plan,
       provider = 'trial',
       current_period_end = excluded.current_period_end,
       cancel_at_period_end = 0,
       trial_started_at = COALESCE(user_entitlements.trial_started_at, excluded.trial_started_at),
       updated_at = excluded.updated_at
     WHERE user_entitlements.trial_started_at IS NULL
       AND (user_entitlements.provider IS NULL OR user_entitlements.provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
       AND user_entitlements.status NOT IN ('past_due', 'trialing')
       AND (
         user_entitlements.status != 'active'
         OR (
           user_entitlements.current_period_end IS NOT NULL
           AND user_entitlements.current_period_end <= ?4
         )
       )`,
  ).bind(userId, plan, periodEnd, now)

  let upsertChanges = 0
  try {
    if (claimHmacs.length > 0) {
      // Only record trial_claims when user_entitlements is eligible for the upsert;
      // UNIQUE violation on any claim HMAC atomically rolls back the whole batch.
      const statements: D1PreparedStatement[] = claimHmacs.map((hmac) =>
        env.DB!.prepare(
          `INSERT INTO trial_claims (identity_hmac, claimed_at)
           SELECT ?1, ?2
           WHERE NOT EXISTS (
             SELECT 1 FROM user_entitlements
             WHERE user_id = ?3
               AND NOT (
                 trial_started_at IS NULL
                 AND (provider IS NULL OR provider NOT IN ('apple', 'polar', 'google_play', 'trial'))
                 AND status NOT IN ('past_due', 'trialing')
                 AND (
                   status != 'active'
                   OR (current_period_end IS NOT NULL AND current_period_end <= ?2)
                 )
               )
           )`,
        ).bind(hmac, now, userId),
      )
      statements.push(upsertStmt)
      const results = await env.DB.batch(statements)
      upsertChanges = results[results.length - 1]?.meta.changes ?? 0
    } else {
      const res = await upsertStmt.run()
      upsertChanges = res.meta.changes ?? 0
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : ''
    if (msg.includes('UNIQUE constraint failed') && msg.includes('trial_claims')) {
      return noStoreJson(
        {
          error: 'trial_already_used',
          message: 'The free trial has already been used for this account.',
        },
        409,
      )
    }
    throw err
  }

  if (upsertChanges === 0) {
    const latest = await fetchEntitlementRow(env.DB, userId)
    if (
      latest &&
      latest.status === 'active' &&
      (latest.provider === 'apple' ||
      latest.provider === 'polar' ||
      latest.provider === 'google_play'
        ? latest.current_period_end !== null && latest.current_period_end > now
        : latest.provider !== 'trial' &&
          (latest.current_period_end === null || latest.current_period_end > now))
    ) {
      return noStoreJson(await getAccountInfo(env, userId, authMethod, now))
    }
    if (
      latest &&
      (latest.provider === 'apple' ||
        latest.provider === 'polar' ||
        latest.provider === 'google_play' ||
        latest.status === 'past_due')
    ) {
      return noStoreJson(
        {
          error: 'trial_not_eligible',
          message: 'Accounts with a paid or past-due subscription are not eligible for a free trial.',
        },
        409,
      )
    }
    return noStoreJson(
      {
        error: 'trial_already_used',
        message: 'The free trial has already been used for this account.',
      },
      409,
    )
  }

  const updated = await getAccountInfo(env, userId, authMethod, now)
  return noStoreJson(updated)
}
