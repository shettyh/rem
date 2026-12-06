import { env, runInDurableObject, SELF } from 'cloudflare:test'
import { beforeAll, describe, expect, it } from 'vitest'
import worker from '../src/index'
import type { Env } from '../src/types'
import { applyAllMigrations } from './migrationsHelper'

const TEST_ENV = env as unknown as Env

const DEV_SECRET = 'test-dev-secret'
const JWT_SECRET = 'test-jwt-secret-key'

const DEFAULT_DECK_SETTINGS = {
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
}

function makeDeckUpsertPayload(id: string, name: string, hlc: string, createdAt = 1000) {
  return {
    type: 'deckUpsert',
    id,
    name,
    color: '#4f46e5',
    settings: DEFAULT_DECK_SETTINGS,
    createdAt,
    hlc,
  }
}

function makeCardCreatePayload(
  id: string,
  deckId: string,
  front: string,
  back: string,
  hlc: string,
  createdAt = 1001,
) {
  return {
    type: 'cardCreate',
    id,
    deckId,
    front,
    back,
    tags: [],
    createdAt,
    initialDue: createdAt,
    hlc,
  }
}

function authHeader(userId: string): Record<string, string> {
  return { Authorization: `Bearer ${DEV_SECRET}:${userId}` }
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

function toBase64Url(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i])
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

async function mintJwt(payload: Record<string, unknown>, secret = JWT_SECRET): Promise<string> {
  const enc = new TextEncoder()
  const headerB64 = toBase64Url(enc.encode(JSON.stringify({ alg: 'HS256', typ: 'JWT' })))
  const payloadB64 = toBase64Url(enc.encode(JSON.stringify(payload)))
  const key = await crypto.subtle.importKey(
    'raw',
    enc.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const sig = new Uint8Array(
    await crypto.subtle.sign('HMAC', key, enc.encode(`${headerB64}.${payloadB64}`)),
  )
  return `${headerB64}.${payloadB64}.${toBase64Url(sig)}`
}

describe('rem-sync-server', () => {
  beforeAll(async () => {
    await applyAllMigrations(TEST_ENV.DB!)
  })

  it('exposes an unauthenticated /health endpoint and rejects missing or bad tokens', async () => {
    const health = await SELF.fetch('https://sync.example.com/health')
    expect(health.status).toBe(200)
    expect(await health.json()).toEqual({ ok: true })

    const noAuth = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(noAuth.status).toBe(401)

    const badToken = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { Authorization: 'Bearer wrong-secret:alice' },
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(badToken.status).toBe(401)

    const badUserId = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { Authorization: `Bearer ${DEV_SECRET}:../evil` },
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(badUserId.status).toBe(401)
  })

  it('verifies HS256 JWTs and rejects expired or tampered tokens', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    await TEST_ENV.DB!.prepare(
      'INSERT OR REPLACE INTO users(id, email, email_verified, created_at) VALUES (?1, ?2, 1, ?3)',
    )
      .bind('jwt-user-1', 'jwt-user-1@example.com', Date.now())
      .run()
    const validJwt = await mintJwt({ sub: 'jwt-user-1', typ: 'access', exp: nowSec + 300 })
    const ok = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${validJwt}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(ok.status).toBe(200)
    expect(await ok.json()).toEqual({
      latestSeq: 0,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
    })

    const expiredJwt = await mintJwt({ sub: 'jwt-user-1', typ: 'access', exp: nowSec - 10 })
    const expired = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { Authorization: `Bearer ${expiredJwt}` },
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(expired.status).toBe(401)

    const wrongSigJwt = await mintJwt(
      { sub: 'jwt-user-1', typ: 'access', exp: nowSec + 300 },
      'other-secret',
    )
    const tampered = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { Authorization: `Bearer ${wrongSigJwt}` },
      body: JSON.stringify({ deviceId: 'dev1', sinceSeq: 0, ops: [] }),
    })
    expect(tampered.status).toBe(401)
  })

  it('assigns strict seq numbers, deduplicates opId retries, and paginates with hasMore', async () => {
    const user = 'sync-user-seq'
    const op1 = {
      opId: 'op-1',
      payload: makeDeckUpsertPayload('d1', 'Rust', '0000000001000-0000-aaaaaaaa', 1000),
    }
    const op2 = {
      opId: 'op-2',
      payload: makeCardCreatePayload('c1', 'd1', 'Q1', 'A1', '0000000001001-0000-aaaaaaaa', 1001),
    }
    const op3 = {
      opId: 'op-3',
      payload: { type: 'cardDelete', id: 'c1', hlc: '0000000001002-0000-aaaaaaaa' },
    }

    // Push op1 & op2 from device A -> echoed ops suppressed, latestSeq advances to 2.
    const push1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: [op1, op2] }),
    })
    expect(push1.status).toBe(200)
    const body1 = (await push1.json()) as {
      latestSeq: number
      hasMore: boolean
      ackedOpIds: string[]
      ops: Array<{ seq: number; opId: string; deviceId: string }>
    }
    expect(body1.latestSeq).toBe(2)
    expect(body1.hasMore).toBe(false)
    expect(body1.ackedOpIds).toEqual(['op-1', 'op-2'])
    expect(body1.ops).toEqual([])

    // Retry op2 alongside new op3 -> op2 deduplicated, op3 gets seq 3, own ops suppressed.
    const push2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 2, ops: [op2, op3] }),
    })
    expect(push2.status).toBe(200)
    const body2 = (await push2.json()) as {
      latestSeq: number
      ackedOpIds: string[]
      ops: Array<{ seq: number; opId: string }>
    }
    expect(body2.latestSeq).toBe(3)
    expect(body2.ackedOpIds).toEqual(['op-2', 'op-3'])
    expect(body2.ops).toEqual([])

    // Device B pulls with limit=2 -> gets seq 1..2 with hasMore=true, then seq 3 with hasMore=false.
    const pull1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 0, limit: 2, ops: [] }),
    })
    const p1 = (await pull1.json()) as {
      latestSeq: number
      hasMore: boolean
      ops: Array<{ seq: number; opId: string }>
    }
    expect(p1.latestSeq).toBe(3)
    expect(p1.hasMore).toBe(true)
    expect(p1.ops.map((o) => o.seq)).toEqual([1, 2])

    const pull2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 2, limit: 2, ops: [] }),
    })
    const p2 = (await pull2.json()) as {
      latestSeq: number
      hasMore: boolean
      ops: Array<{ seq: number; opId: string }>
    }
    expect(p2.latestSeq).toBe(3)
    expect(p2.hasMore).toBe(false)
    expect(p2.ops.map((o) => o.seq)).toEqual([3])
  })

  it('isolates ops and R2 assets strictly between users', async () => {
    const payload = new TextEncoder().encode('alice-secret-image')
    const hash = await sha256Hex(payload)

    // Alice pushes an op and uploads an asset.
    const syncAlice = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader('alice'), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'dev-a',
        sinceSeq: 0,
        ops: [
          {
            opId: 'alice-op-1',
            payload: makeDeckUpsertPayload('d-alice', 'Alice Deck', '0000000001000-0000-aaaaaaaa'),
          },
        ],
      }),
    })
    expect(syncAlice.status).toBe(200)

    const putAlice = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
      method: 'PUT',
      headers: { ...authHeader('alice'), 'Content-Type': 'image/png' },
      body: payload,
    })
    expect(putAlice.status).toBe(200)

    // Bob sees zero ops and cannot access Alice's asset.
    const syncBob = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader('bob'), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'dev-b', sinceSeq: 0, ops: [] }),
    })
    expect(await syncBob.json()).toEqual({
      latestSeq: 0,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
    })

    const bobAsset = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
      method: 'GET',
      headers: authHeader('bob'),
    })
    expect(bobAsset.status).toBe(404)
  })

  it('verifies asset SHA-256, checks missing via DO, streams from R2, and enforces size/quota limits', async () => {
    const user = 'asset-user'
    const bytes1 = new Uint8Array(900).fill(1)
    const hash1 = await sha256Hex(bytes1)
    const bytes2 = new Uint8Array(900).fill(2)
    const hash2 = await sha256Hex(bytes2)
    const bytes3 = new Uint8Array(900).fill(3)
    const hash3 = await sha256Hex(bytes3)
    const oversized = new Uint8Array(1500).fill(9)
    const oversizedHash = await sha256Hex(oversized)

    // Missing check reports both missing before upload.
    const missingBefore = await SELF.fetch('https://sync.example.com/v1/assets/missing', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ hashes: [hash1, hash2, hash1] }),
    })
    expect(missingBefore.status).toBe(200)
    expect(await missingBefore.json()).toEqual({ missing: [hash1, hash2] })

    // Hash mismatch rejected with 400.
    const mismatch = await SELF.fetch(`https://sync.example.com/v1/assets/${hash1}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytes2,
    })
    expect(mismatch.status).toBe(400)

    // Single asset exceeding MAX_ASSET_BYTES (1024 in test config) rejected with 413.
    const tooBig = await SELF.fetch(`https://sync.example.com/v1/assets/${oversizedHash}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: oversized,
    })
    expect(tooBig.status).toBe(413)

    // Valid upload succeeds and is idempotent on re-upload.
    const put1 = await SELF.fetch(`https://sync.example.com/v1/assets/${hash1}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytes1,
    })
    expect(put1.status).toBe(200)

    const put1Again = await SELF.fetch(`https://sync.example.com/v1/assets/${hash1}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytes1,
    })
    expect(put1Again.status).toBe(200)

    // Missing check now reports only hash2.
    const missingAfter = await SELF.fetch('https://sync.example.com/v1/assets/missing', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ hashes: [hash1, hash2] }),
    })
    expect(await missingAfter.json()).toEqual({ missing: [hash2] })

    // Download streams exact bytes with private no-store cache header.
    const get1 = await SELF.fetch(`https://sync.example.com/v1/assets/${hash1}`, {
      method: 'GET',
      headers: authHeader(user),
    })
    expect(get1.status).toBe(200)
    expect(get1.headers.get('Content-Type')).toBe('image/png')
    expect(get1.headers.get('Cache-Control')).toBe('no-store')
    expect(new Uint8Array(await get1.arrayBuffer())).toEqual(bytes1)

    // Upload second 900B asset (total 1800 <= 2048 quota) -> ok; third 900B asset (2700 > 2048) -> 413 quota_exceeded.
    const put2 = await SELF.fetch(`https://sync.example.com/v1/assets/${hash2}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/gif' },
      body: bytes2,
    })
    expect(put2.status).toBe(200)

    const put3 = await SELF.fetch(`https://sync.example.com/v1/assets/${hash3}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytes3,
    })
    expect(put3.status).toBe(413)
    expect(await put3.json()).toEqual({ error: 'quota_exceeded' })
  })

  it('tracks asset quota in O(1) SQLite row reads, backfills legacy DOs, and resets on deleteAllData', async () => {
    // 1. Legacy DO migration: pre-existing `assets` table with no `asset_usage` table yet.
    const legacyStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName('legacy-quota-user'))
    await runInDurableObject(legacyStub, async (_instance, state) => {
      state.storage.sql.exec(`
        CREATE TABLE IF NOT EXISTS assets (
          hash TEXT PRIMARY KEY,
          size_bytes INTEGER NOT NULL,
          mime TEXT NOT NULL,
          uploaded_at INTEGER NOT NULL
        );
      `)
      for (let i = 0; i < 20; i++) {
        const hash = i.toString(16).padStart(64, '0')
        state.storage.sql.exec(
          'INSERT INTO assets(hash, size_bytes, mime, uploaded_at) VALUES (?, ?, ?, ?)',
          hash,
          90,
          'audio/mpeg',
          1_700_000_000_000 + i,
        )
      }
    })

    // Pre-existing total is 20 * 90 = 1800 bytes. Quota 2048 -> 249B exceeds, 248B fits.
    const overHash = 'f'.repeat(64)
    const fitHash = 'e'.repeat(64)
    expect(await legacyStub.checkAssetQuota(overHash, 249, 2048)).toEqual({
      status: 'quota_exceeded',
    })
    expect(await legacyStub.checkAssetQuota(fitHash, 248, 2048)).toEqual({
      status: 'allowed',
    })
    expect(await legacyStub.recordAsset(fitHash, 248, 'audio/mpeg', 2048)).toEqual({
      status: 'allowed',
    })

    // Duplicate recordAsset for existing hash is idempotent and does not double-count total_bytes.
    expect(await legacyStub.recordAsset(fitHash, 248, 'audio/mpeg', 2048)).toEqual({
      status: 'already_present',
    })
    await runInDurableObject(legacyStub, async (_instance, state) => {
      const row = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(row.total_bytes).toBe(2048)
    })

    // 2. O(1) SQLite rowsRead check: after 50 assets exist, 10 more quota+record calls must not
    // scan the `assets` table (O(N^2) would read >1000 rows; O(1) reads ~40-60 rows).
    // Capture EVERY cursor returned by sql.exec (including INSERT/UPDATE/DDL) so no query is unmeasured.
    const perfStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName('perf-quota-user'))
    for (let i = 0; i < 50; i++) {
      const hash = i.toString(16).padStart(64, 'a')
      expect(await perfStub.recordAsset(hash, 10, 'audio/mpeg', 1_000_000)).toEqual({
        status: 'allowed',
      })
    }

    const { totalStatements, totalRowsReadForNextTen, coldStartRowsRead } = await runInDurableObject(
      perfStub,
      async (instance, state) => {
        const sql = state.storage.sql
        const origExec = sql.exec.bind(sql)
        const cursors: SqlStorageCursor<Record<string, SqlStorageValue>>[] = []
        sql.exec = ((query: string, ...bindings: unknown[]) => {
          const cursor = origExec(query, ...bindings)
          cursors.push(cursor)
          return cursor
        }) as typeof sql.exec

        try {
          for (let i = 50; i < 60; i++) {
            const hash = i.toString(16).padStart(64, 'a')
            const pre = await instance.checkAssetQuota(hash, 10, 1_000_000)
            expect(pre).toEqual({ status: 'allowed' })
            const rec = await instance.recordAsset(hash, 10, 'audio/mpeg', 1_000_000)
            expect(rec).toEqual({ status: 'allowed' })
          }
          const warmCount = cursors.length
          const warmRowsRead = cursors.reduce((sum, c) => sum + c.rowsRead, 0)

          // Simulate a cold start on the 60-asset DO: ensureSchema + checkAssetQuota must stay O(1)
          // and must NOT rescan `assets`.
          cursors.length = 0
          ;(instance as unknown as { schemaReady: boolean }).schemaReady = false
          const coldPre = await instance.checkAssetQuota('c'.repeat(64), 10, 1_000_000)
          expect(coldPre).toEqual({ status: 'allowed' })
          const coldRows = cursors.reduce((sum, c) => sum + c.rowsRead, 0)
          await instance.releaseAssetReservation('c'.repeat(64))

          return {
            totalStatements: warmCount,
            totalRowsReadForNextTen: warmRowsRead,
            coldStartRowsRead: coldRows,
          }
        } finally {
          sql.exec = origExec
        }
      },
    )

    // Each (checkAssetQuota + recordAsset) executes 6 statements (2 PK lookups, 2 usage reads,
    // 1 INSERT, 1 UPDATE). Assert both lower bound (spy actually measured rows) and upper bound (O(1)).
    expect(totalStatements).toBeGreaterThanOrEqual(60)
    expect(totalRowsReadForNextTen).toBeGreaterThanOrEqual(20)
    expect(totalRowsReadForNextTen).toBeLessThan(100)
    // Cold start on 60-asset DO must not scan all 60 rows.
    expect(coldStartRowsRead).toBeGreaterThan(0)
    expect(coldStartRowsRead).toBeLessThan(20)

    // 3. Lazy backfill fallback when asset_usage row is missing even while schemaReady is true.
    await runInDurableObject(perfStub, async (_instance, state) => {
      state.storage.sql.exec('DELETE FROM asset_usage')
    })
    // 60 assets * 10B = 600B -> 400B fits in 1000B quota, 401B exceeds.
    expect(await perfStub.checkAssetQuota('d'.repeat(64), 401, 1000)).toEqual({
      status: 'quota_exceeded',
    })
    expect(await perfStub.checkAssetQuota('d'.repeat(64), 400, 1000)).toEqual({
      status: 'allowed',
    })

    // 4. Invalid quota parameters are rejected cleanly (run inside DO to avoid @cloudflare/vitest-plugin RPC error hook).
    await runInDurableObject(perfStub, async (instance) => {
      await expect(instance.checkAssetQuota('d'.repeat(64), -1, 1000)).rejects.toThrow(
        'invalid asset quota parameters',
      )
      await expect(
        instance.recordAsset('d'.repeat(64), Number.NaN, 'audio/mpeg', 1000),
      ).rejects.toThrow('invalid asset quota parameters')
      await expect(instance.recordAsset('d'.repeat(64), 1.5, 'audio/mpeg', 1000)).rejects.toThrow(
        'invalid asset quota parameters',
      )
    })

    // 5. deleteAllData resets asset_usage cleanly so quota starts back at 0.
    await legacyStub.deleteAllData()
    expect(await legacyStub.checkAssetQuota(overHash, 2048, 2048)).toEqual({ status: 'allowed' })
    expect(await legacyStub.recordAsset(overHash, 2048, 'audio/mpeg', 2048)).toEqual({
      status: 'allowed',
    })

    // 6. Concurrent PUT /v1/assets/:hash uploads (same hash & competing for last quota bytes).
    const raceUser = 'concurrent-quota-user'
    const aBytes = new Uint8Array(900).fill(0x11)
    const aHash = await sha256Hex(aBytes)
    const bBytes = new Uint8Array(900).fill(0x22)
    const bHash = await sha256Hex(bBytes)
    const cBytes = new Uint8Array(900).fill(0x33)
    const cHash = await sha256Hex(cBytes)

    // Duplicate concurrent uploads of the exact same hash both succeed and count once (900B).
    const [dup1, dup2] = await Promise.all([
      SELF.fetch(`https://sync.example.com/v1/assets/${aHash}`, {
        method: 'PUT',
        headers: { ...authHeader(raceUser), 'Content-Type': 'audio/mpeg' },
        body: aBytes,
      }),
      SELF.fetch(`https://sync.example.com/v1/assets/${aHash}`, {
        method: 'PUT',
        headers: { ...authHeader(raceUser), 'Content-Type': 'audio/mpeg' },
        body: aBytes,
      }),
    ])
    expect(dup1.status).toBe(200)
    expect(dup2.status).toBe(200)

    // Two distinct 900B assets racing for remaining 1148B of 2048B quota: exactly one wins (200) and one gets 413.
    const [comp1, comp2] = await Promise.all([
      SELF.fetch(`https://sync.example.com/v1/assets/${bHash}`, {
        method: 'PUT',
        headers: { ...authHeader(raceUser), 'Content-Type': 'audio/mpeg' },
        body: bBytes,
      }),
      SELF.fetch(`https://sync.example.com/v1/assets/${cHash}`, {
        method: 'PUT',
        headers: { ...authHeader(raceUser), 'Content-Type': 'audio/mpeg' },
        body: cBytes,
      }),
    ])
    expect([comp1.status, comp2.status].sort((x, y) => x - y)).toEqual([200, 413])

    // Verify asset_usage.total_bytes matches exact SUM(size_bytes) = 1800B.
    const raceStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(raceUser))
    await runInDurableObject(raceStub, async (_instance, state) => {
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      const actual = state.storage.sql
        .exec<{ total: number }>('SELECT COALESCE(SUM(size_bytes), 0) AS total FROM assets')
        .one()
      expect(usage.total_bytes).toBe(1800)
      expect(actual.total).toBe(1800)
    })
  })

  it('self-heals DO-vs-R2 asset drift on GET and PUT so missing R2 objects do not cause permanent 404s', async () => {
    const user = 'asset-drift-user'
    const bytesA = new Uint8Array(128).fill(0xaa)
    const hashA = await sha256Hex(bytesA)
    const bytesB = new Uint8Array(128).fill(0xbb)
    const hashB = await sha256Hex(bytesB)

    // Upload both assets normally.
    for (const [hash, bytes] of [
      [hashA, bytesA],
      [hashB, bytesB],
    ] as const) {
      const put = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
        method: 'PUT',
        headers: { ...authHeader(user), 'Content-Type': 'image/png' },
        body: bytes,
      })
      expect(put.status).toBe(200)
    }

    // Simulate R2 drift on a stale (>60s old) asset: delete both objects from R2 while DO still has both rows.
    const driftStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    await runInDurableObject(driftStub, async (_instance, state) => {
      state.storage.sql.exec('UPDATE assets SET uploaded_at = ?', Date.now() - 120_000)
    })
    await TEST_ENV.ASSETS.delete(`users/${user}/assets/${hashA}`)
    await TEST_ENV.ASSETS.delete(`users/${user}/assets/${hashB}`)

    // 1. GET /v1/assets/:hashA returns 404 AND forgets stale DO row so /v1/assets/missing reports it missing!
    const getA = await SELF.fetch(`https://sync.example.com/v1/assets/${hashA}`, {
      headers: authHeader(user),
    })
    expect(getA.status).toBe(404)

    const missingAfterGet = await SELF.fetch('https://sync.example.com/v1/assets/missing', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ hashes: [hashA, hashB] }),
    })
    expect(missingAfterGet.status).toBe(200)
    expect(await missingAfterGet.json()).toEqual({ missing: [hashA] })

    // 2. PUT /v1/assets/:hashB heals R2 even when DO precheck returns already_present!
    const healPutB = await SELF.fetch(`https://sync.example.com/v1/assets/${hashB}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytesB,
    })
    expect(healPutB.status).toBe(200)

    const getB = await SELF.fetch(`https://sync.example.com/v1/assets/${hashB}`, {
      headers: authHeader(user),
    })
    expect(getB.status).toBe(200)
    expect(new Uint8Array(await getB.arrayBuffer())).toEqual(bytesB)
  })

  it('normalizes trailing/duplicate slashes on API routes and redirects browser GET / and /sync to /premium', async () => {
    const rootResp = await SELF.fetch('https://sync.example.com/', { redirect: 'manual' })
    expect(rootResp.status).toBe(302)
    expect(rootResp.headers.get('Location')).toBe('/premium')

    const syncPageResp = await SELF.fetch('https://sync.example.com/sync', { redirect: 'manual' })
    expect(syncPageResp.status).toBe(302)
    expect(syncPageResp.headers.get('Location')).toBe('/premium')

    const syncSlashResp = await SELF.fetch('https://sync.example.com/sync/', { redirect: 'manual' })
    expect(syncSlashResp.status).toBe(302)
    expect(syncSlashResp.headers.get('Location')).toBe('/premium')

    const healthSlash = await SELF.fetch('https://sync.example.com/health/')
    expect(healthSlash.status).toBe(200)
    expect(await healthSlash.json()).toEqual({ ok: true })

    const accountSlash = await SELF.fetch('https://sync.example.com/v1/account/', {
      headers: authHeader('slash-user'),
    })
    expect(accountSlash.status).toBe(200)

    const syncDoubleSlash = await SELF.fetch('https://sync.example.com//v1/sync/', {
      method: 'POST',
      headers: { ...authHeader('slash-user'), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'dev-slash', sinceSeq: 0, ops: [] }),
    })
    expect(syncDoubleSlash.status).toBe(200)
  })

  it('protects forgetAsset against GET/PUT quota-bypass races (fresh upload, R2 head present, and concurrent re-upload)', async () => {
    const user = 'forget-race-user'
    const bytes = new Uint8Array(512).fill(0x42)
    const hash = await sha256Hex(bytes)

    const putResp = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
      method: 'PUT',
      headers: { ...authHeader(user), 'Content-Type': 'image/png' },
      body: bytes,
    })
    expect(putResp.status).toBe(200)

    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))

    // 1. Fresh upload (<60s old) MUST NOT be forgotten even if R2 object is absent!
    await TEST_ENV.ASSETS.delete(`users/${user}/assets/${hash}`)
    await stub.forgetAsset(user, hash, Date.now())
    await runInDurableObject(stub, async (_instance, state) => {
      const row = state.storage.sql
        .exec<{ size_bytes: number }>('SELECT size_bytes FROM assets WHERE hash = ?', hash)
        .toArray()
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(row).toHaveLength(1)
      expect(usage.total_bytes).toBe(512)
    })

    // 2. Old row (>60s) whose R2 object IS present MUST NOT be forgotten!
    await TEST_ENV.ASSETS.put(`users/${user}/assets/${hash}`, bytes)
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', Date.now() - 120_000, hash)
    })
    await stub.forgetAsset(user, hash, Date.now())
    await runInDurableObject(stub, async (_instance, state) => {
      const row = state.storage.sql
        .exec<{ size_bytes: number }>('SELECT size_bytes FROM assets WHERE hash = ?', hash)
        .toArray()
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(row).toHaveLength(1)
      expect(usage.total_bytes).toBe(512)
    })

    // 3. Concurrent refresh during ASSETS.head() await prevents stale forgetAsset from wiping row/quota!
    await TEST_ENV.ASSETS.delete(`users/${user}/assets/${hash}`)
    await runInDurableObject(stub, async (instance, state) => {
      const mutable = instance as unknown as { env: Env }
      const origHead = mutable.env.ASSETS.head.bind(mutable.env.ASSETS)
      mutable.env = {
        ...mutable.env,
        ASSETS: {
          ...mutable.env.ASSETS,
          head: async (key: string) => {
            const res = await origHead(key)
            // Simulate concurrent PUT refreshing uploaded_at while R2.head() was in flight.
            state.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', Date.now(), hash)
            return res
          },
        } as unknown as R2Bucket,
      }
      await instance.forgetAsset(user, hash, Date.now())
      const row = state.storage.sql
        .exec<{ size_bytes: number }>('SELECT size_bytes FROM assets WHERE hash = ?', hash)
        .toArray()
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(row).toHaveLength(1)
      expect(usage.total_bytes).toBe(512)
    })

    // 4. Stale row (>60s) with genuinely missing R2 object IS forgotten and quota decremented cleanly.
    await runInDurableObject(stub, async (instance, state) => {
      state.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', Date.now() - 120_000, hash)
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, ASSETS: TEST_ENV.ASSETS }
      await instance.forgetAsset(user, hash, Date.now())
      const row = state.storage.sql
        .exec<{ size_bytes: number }>('SELECT size_bytes FROM assets WHERE hash = ?', hash)
        .toArray()
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(row).toHaveLength(0)
      expect(usage.total_bytes).toBe(0)
    })
  })

  it('paginates pull responses by cumulative byte budget (hasMore=true well below 500 rows)', async () => {
    const user = 'pull-byte-budget-user'
    const bigFront = 'X'.repeat(220 * 1024)
    const now = Date.now()

    // Push 12 ops of ~220 KiB each (~2.64 MiB total) across 2 batches of 6 ops (< 2 MiB per push batch).
    for (let batch = 0; batch < 2; batch++) {
      const ops = Array.from({ length: 6 }, (_, i) => {
        const idx = batch * 6 + i
        const hlc = `${String(now - 10_000 + idx).padStart(13, '0')}-0000-aaaaaaaa`
        return {
          opId: `big-op-${idx}`,
          payload: makeCardCreatePayload(`c-${idx}`, 'd1', bigFront, 'back', hlc, now - 10_000 + idx),
        }
      })
      const push = await SELF.fetch('https://sync.example.com/v1/sync', {
        method: 'POST',
        headers: { ...authHeader(user), 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops }),
      })
      expect(push.status).toBe(200)
    }

    // Pull with limit=500 from another device: byte budget (2 MiB) MUST cap page 1 well below 12 ops!
    const pull1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 0, limit: 500, ops: [] }),
    })
    expect(pull1.status).toBe(200)
    const page1 = (await pull1.json()) as {
      latestSeq: number
      hasMore: boolean
      ops: Array<{ seq: number; opId: string }>
    }
    expect(page1.latestSeq).toBe(12)
    expect(page1.hasMore).toBe(true)
    expect(page1.ops.length).toBeGreaterThanOrEqual(1)
    expect(page1.ops.length).toBeLessThan(12)

    // Page 2 delivers the remaining ops cleanly with hasMore=false.
    const lastSeq1 = page1.ops[page1.ops.length - 1].seq
    const pull2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: lastSeq1, limit: 500, ops: [] }),
    })
    expect(pull2.status).toBe(200)
    const page2 = (await pull2.json()) as {
      latestSeq: number
      hasMore: boolean
      ops: Array<{ seq: number; opId: string }>
    }
    expect(page2.hasMore).toBe(false)
    expect(page1.ops.length + page2.ops.length).toBe(12)
    expect([...page1.ops, ...page2.ops].map((o) => o.seq)).toEqual(
      Array.from({ length: 12 }, (_, i) => i + 1),
    )
  })

  it('enforces per-user DO storage quota (413 storage_quota_exceeded) while allowing idempotent retries and pulls', async () => {
    const user = 'do-storage-quota-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, MAX_DO_STORAGE_BYTES: '1500' }
    })

    const now = Date.now()
    const op1 = {
      opId: 'q-op-1',
      payload: makeCardCreatePayload(
        'c1',
        'd1',
        'A'.repeat(700),
        'B',
        `${String(now - 5000).padStart(13, '0')}-0000-aaaaaaaa`,
        now - 5000,
      ),
    }
    const op2 = {
      opId: 'q-op-2',
      payload: makeCardCreatePayload(
        'c2',
        'd1',
        'C'.repeat(900),
        'D',
        `${String(now - 4000).padStart(13, '0')}-0000-aaaaaaaa`,
        now - 4000,
      ),
    }

    // First op (~850B) fits within 1500B quota -> 200.
    const resp1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: [op1] }),
    })
    expect(resp1.status).toBe(200)

    // Second op (~1050B) would push total > 1500B -> 413 storage_quota_exceeded!
    const resp2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 1, ops: [op2] }),
    })
    expect(resp2.status).toBe(413)
    expect(await resp2.json()).toMatchObject({ error: 'storage_quota_exceeded' })

    // Idempotent retry of op1 still succeeds (0 new bytes) and pull from device B works.
    const retry1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: [op1] }),
    })
    expect(retry1.status).toBe(200)
    const retryBody = (await retry1.json()) as { latestSeq: number; ackedOpIds: string[] }
    expect(retryBody.latestSeq).toBe(1)
    expect(retryBody.ackedOpIds).toEqual(['q-op-1'])
  })

  it('rejects invalid SyncOp schemas, out-of-bounds DeckSettings/FsrsState, and future HLC clock drift at ingest (400)', async () => {
    const user = 'ingest-validation-user'
    const now = Date.now()
    const goodHlc = `${String(now - 1000).padStart(13, '0')}-0000-aaaaaaaa`

    const invalidOps: Array<{ label: string; op: unknown; expectedError: string }> = [
      {
        label: 'unknown op type',
        op: { opId: 'inv-1', payload: { type: 'bogusOpType', id: 'x', hlc: goodHlc } },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'incomplete deckUpsert missing settings',
        op: { opId: 'inv-2', payload: { type: 'deckUpsert', id: 'd1', name: 'Bad', hlc: goodHlc } },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'deckUpsert out-of-bounds desiredRetention',
        op: {
          opId: 'inv-3',
          payload: {
            ...makeDeckUpsertPayload('d-bad', 'Bad Retention', goodHlc),
            settings: { ...DEFAULT_DECK_SETTINGS, desiredRetention: 0.42 },
          },
        },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'deckUpsert overflowing fsrsWeights (f32 inf)',
        op: {
          opId: 'inv-4',
          payload: {
            ...makeDeckUpsertPayload('d-inf', 'Inf Weights', goodHlc),
            settings: { ...DEFAULT_DECK_SETTINGS, fsrsWeights: [1e300] },
          },
        },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'cardReview invalid FsrsState state > 3',
        op: {
          opId: 'inv-5',
          payload: {
            type: 'cardReview',
            cardId: 'c1',
            deckId: 'd1',
            reviewedAt: now - 1000,
            grade: 'good',
            scheduling: {
              kind: 'fsrs',
              stability: 2.0,
              difficulty: 5.0,
              reps: 1,
              lapses: 0,
              state: 9,
              step: 0,
              lastReview: now - 1000,
              due: now,
            },
            lastAgainAt: null,
            leechSuspended: false,
            leechTagAdded: false,
            reviewLogId: 'rl-bad-1',
            hlc: goodHlc,
          },
        },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'cardReview invalid FsrsState reps > 0 with stability 0',
        op: {
          opId: 'inv-6',
          payload: {
            type: 'cardReview',
            cardId: 'c1',
            deckId: 'd1',
            reviewedAt: now - 1000,
            grade: 'good',
            scheduling: {
              kind: 'fsrs',
              stability: 0.0,
              difficulty: 5.0,
              reps: 2,
              lapses: 0,
              state: 2,
              step: 0,
              lastReview: now - 1000,
              due: now,
            },
            lastAgainAt: null,
            leechSuspended: false,
            leechTagAdded: false,
            reviewLogId: 'rl-bad-2',
            hlc: goodHlc,
          },
        },
        expectedError: 'invalid_op_payload',
      },
      {
        label: 'future HLC clock drift beyond 24h',
        op: {
          opId: 'inv-7',
          payload: makeDeckUpsertPayload(
            'd-future',
            'Future',
            `${String(now + 2 * 86_400_000).padStart(13, '0')}-0000-aaaaaaaa`,
          ),
        },
        expectedError: 'hlc_clock_drift',
      },
      {
        label: 'extreme max HLC 9999999999999',
        op: {
          opId: 'inv-8',
          payload: { type: 'cardDelete', id: 'c1', hlc: '9999999999999-9999-aaaaaaaa' },
        },
        expectedError: 'hlc_clock_drift',
      },
    ]

    for (const tc of invalidOps) {
      const resp = await SELF.fetch('https://sync.example.com/v1/sync', {
        method: 'POST',
        headers: { ...authHeader(user), 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: [tc.op] }),
      })
      expect(resp.status, tc.label).toBe(400)
      expect(await resp.json(), tc.label).toMatchObject({ error: tc.expectedError })
    }

    // Zero ops written to DO after all rejected payloads.
    const verify = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 0, ops: [] }),
    })
    expect(verify.status).toBe(200)
    expect(await verify.json()).toEqual({
      latestSeq: 0,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
    })

    // Custom MAX_CLOCK_DRIFT_MS override works via worker.fetch / DO env.
    const driftUser = 'custom-drift-user'
    const driftStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(driftUser))
    await runInDurableObject(driftStub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, MAX_CLOCK_DRIFT_MS: '5000' }
    })
    const tooFarResp = await worker.fetch(
      new Request('https://sync.example.com/v1/sync', {
        method: 'POST',
        headers: { ...authHeader(driftUser), 'Content-Type': 'application/json' },
        body: JSON.stringify({
          deviceId: 'aaaaaaaa',
          sinceSeq: 0,
          ops: [
            {
              opId: 'drift-too-far',
              payload: {
                type: 'cardDelete',
                id: 'c1',
                hlc: `${String(Date.now() + 30_000).padStart(13, '0')}-0000-aaaaaaaa`,
              },
            },
          ],
        }),
      }),
      TEST_ENV,
    )
    expect(tooFarResp.status).toBe(400)
    expect(await tooFarResp.json()).toMatchObject({ error: 'hlc_clock_drift' })
  })

  it('enforces two-phase asset reservations, release/deleteUnrecorded/touch RPCs, and max asset row cap', async () => {
    const user = 'asset-reservation-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const hashA = '1'.repeat(64)
    const hashB = '2'.repeat(64)
    const hashC = '3'.repeat(64)

    // Populate user_id meta so cross-user guards can be exercised.
    const initResp = await stub.sync({ deviceId: 'dev1', sinceSeq: 0, ops: [] }, user)
    expect(initResp.status).toBe('ok')

    // 1. Reserve 700B of 1000B quota for hashA -> competing 500B hashB rejected, duplicate hashA allowed.
    expect(await stub.checkAssetQuota(hashA, 700, 1000)).toEqual({ status: 'allowed' })
    expect(await stub.checkAssetQuota(hashB, 500, 1000)).toEqual({ status: 'quota_exceeded' })
    expect(await stub.checkAssetQuota(hashA, 700, 1000)).toEqual({ status: 'allowed' })
    expect(await stub.checkAssetQuota(hashC, 300, 1000)).toEqual({ status: 'allowed' })

    // 2. deleteUnrecordedAsset refuses to delete an actively reserved R2 object.
    const r2KeyA = `users/${user}/assets/${hashA}`
    await TEST_ENV.ASSETS.put(r2KeyA, new Uint8Array([1, 2, 3]))
    await stub.deleteUnrecordedAsset(user, hashA)
    expect(await TEST_ENV.ASSETS.get(r2KeyA)).not.toBeNull()

    // 3. Releasing hashA frees quota for hashB and allows deleteUnrecordedAsset (only for matching userId).
    await stub.releaseAssetReservation(hashA)
    await stub.releaseAssetReservation(hashC)
    await stub.deleteUnrecordedAsset('wrong-user', hashA)
    expect(await TEST_ENV.ASSETS.get(r2KeyA)).not.toBeNull()
    await stub.deleteUnrecordedAsset(user, hashA)
    expect(await TEST_ENV.ASSETS.get(r2KeyA)).toBeNull()
    expect(await stub.checkAssetQuota(hashB, 500, 1000)).toEqual({ status: 'allowed' })

    // 4. Expired reservation is purged automatically by checkAssetQuota.
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec(
        'UPDATE asset_reservations SET expires_at = ? WHERE hash = ?',
        Date.now() - 1000,
        hashB,
      )
    })
    expect(await stub.checkAssetQuota(hashA, 900, 1000)).toEqual({ status: 'allowed' })
    await stub.releaseAssetReservation(hashA)

    // 5. Committed asset is protected from deleteUnrecordedAsset, and touchAsset refreshes uploaded_at.
    const r2KeyB = `users/${user}/assets/${hashB}`
    await TEST_ENV.ASSETS.put(r2KeyB, new Uint8Array([4, 5]))
    expect(await stub.recordAsset(hashB, 2, 'image/png', 1000)).toEqual({ status: 'allowed' })
    await stub.deleteUnrecordedAsset(user, hashB)
    expect(await TEST_ENV.ASSETS.get(r2KeyB)).not.toBeNull()

    const oldTs = Date.now() - 120_000
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', oldTs, hashB)
    })
    await stub.touchAsset(hashB)
    await stub.touchAsset('9'.repeat(64)) // no-op for missing hash
    await runInDurableObject(stub, async (_instance, state) => {
      const row = state.storage.sql
        .exec<{ uploaded_at: number }>('SELECT uploaded_at FROM assets WHERE hash = ?', hashB)
        .one()
      expect(row.uploaded_at).toBeGreaterThan(oldTs)
    })

    // 6. maxAssetRows cap enforced across committed assets + active reservations.
    await runInDurableObject(stub, async (instance) => {
      ;(instance as unknown as { maxAssetRows: number }).maxAssetRows = 2
      expect(await instance.checkAssetQuota(hashA, 1, 1000)).toEqual({ status: 'allowed' })
      // 1 committed + 1 reserved = 2 -> 3rd distinct hash rejected.
      expect(await instance.checkAssetQuota(hashC, 1, 1000)).toEqual({ status: 'quota_exceeded' })
      expect(await instance.recordAsset(hashA, 1, 'image/png', 1000)).toEqual({ status: 'allowed' })
      // 2 committed -> recordAsset also rejects 3rd distinct hash.
      expect(await instance.recordAsset(hashC, 1, 'image/png', 1000)).toEqual({
        status: 'quota_exceeded',
      })
    })

    // 7. deleteUnrecordedAsset serializes concurrent checkAssetQuota behind its in-flight R2 delete.
    const hashD = '8'.repeat(64)
    const r2KeyD = `users/${user}/assets/${hashD}`
    await TEST_ENV.ASSETS.put(r2KeyD, new Uint8Array([9]))
    await runInDurableObject(stub, async (instance) => {
      ;(instance as unknown as { maxAssetRows: number }).maxAssetRows = 50_000
      let releaseDel!: () => void
      const delGate = new Promise<void>((resolve) => {
        releaseDel = resolve
      })
      let startedDel!: () => void
      const delStarted = new Promise<void>((resolve) => {
        startedDel = resolve
      })
      const mutable = instance as unknown as { env: Env }
      const origDelete = TEST_ENV.ASSETS.delete.bind(TEST_ENV.ASSETS)
      mutable.env = {
        ...mutable.env,
        ASSETS: {
          ...mutable.env.ASSETS,
          delete: async (keys: string | string[]) => {
            startedDel()
            await delGate
            return origDelete(keys)
          },
        } as unknown as R2Bucket,
      }
      const delPromise = instance.deleteUnrecordedAsset(user, hashD)
      await delStarted
      let quotaDone = false
      const quotaPromise = instance.checkAssetQuota(hashD, 1, 1000).then((r) => {
        quotaDone = true
        return r
      })
      await Promise.resolve()
      await Promise.resolve()
      expect(quotaDone).toBe(false)
      releaseDel()
      await delPromise
      expect(await quotaPromise).toEqual({ status: 'allowed' })
      await instance.releaseAssetReservation(hashD)
      mutable.env = { ...mutable.env, ASSETS: TEST_ENV.ASSETS }
    })
    expect(await TEST_ENV.ASSETS.get(r2KeyD)).toBeNull()

    // 8. Post-deleteAllData cleanup RPCs do not recreate empty SQLite tables.
    await stub.deleteAllData()
    await stub.releaseAssetReservation(hashA)
    await stub.touchAsset(hashB)
    await stub.forgetAsset(user, hashB)
    await runInDurableObject(stub, async (_instance, state) => {
      const tables = state.storage.sql
        .exec<{ name: string }>(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('ops', 'assets', 'asset_usage', 'asset_reservations', 'sync_meta')",
        )
        .toArray()
      expect(tables).toEqual([])
    })
  })

  it('accounts for op_id/device_id/row overhead in op_storage_bytes, reserves delete headroom, and schedules compaction on quota exceeded', async () => {
    const user = 'op-bytes-and-delete-headroom-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const now = Date.now()

    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, MAX_DO_STORAGE_BYTES: '1200' }
    })

    const op1 = {
      opId: 'op-utf8-é-1',
      payload: makeCardCreatePayload(
        'c1',
        'd1',
        'A'.repeat(600),
        'B',
        `${String(now - 5000).padStart(13, '0')}-0000-aaaaaaaa`,
        now - 5000,
      ),
    }
    const push1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: [op1] }),
    })
    expect(push1.status).toBe(200)

    // Verify op_storage_bytes matches payload + op_id*2 + device_id + 64 and legacy v1 backfill works.
    await runInDurableObject(stub, async (_instance, state) => {
      const expected = state.storage.sql
        .exec<{ total: number }>(
          'SELECT COALESCE(SUM(LENGTH(CAST(payload AS BLOB)) + LENGTH(CAST(op_id AS BLOB)) * 2 + LENGTH(CAST(device_id AS BLOB)) + 64), 0) AS total FROM ops',
        )
        .one().total
      const recorded = Number.parseInt(
        state.storage.sql
          .exec<{ value: string }>("SELECT value FROM sync_meta WHERE key = 'op_storage_bytes'")
          .one().value,
        10,
      )
      expect(recorded).toBe(expected)

      // Clear any alarm scheduled by byte pressure and simulate a stale v1 counter.
      await state.storage.deleteAlarm()
      state.storage.sql.exec("DELETE FROM sync_meta WHERE key IN ('op_storage_bytes_v', 'compaction_scheduled')")
      state.storage.sql.exec("INSERT OR REPLACE INTO sync_meta(key, value) VALUES ('op_storage_bytes', '1')")
    })

    // Non-delete op pushes total past 1200B (after v1->v2 backfill) -> 413 AND schedules compaction alarm!
    const overOp = {
      opId: 'op-over-2',
      payload: makeCardCreatePayload(
        'c2',
        'd1',
        'C'.repeat(400),
        'D',
        `${String(now - 4000).padStart(13, '0')}-0000-aaaaaaaa`,
        now - 4000,
      ),
    }
    const overResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 1, ops: [overOp] }),
    })
    expect(overResp.status).toBe(413)
    expect(await overResp.json()).toMatchObject({ error: 'storage_quota_exceeded' })

    await runInDurableObject(stub, async (_instance, state) => {
      expect(await state.storage.getAlarm()).not.toBeNull()
    })

    // Mixed batch (new cardDelete + new cardCreate) is still rejected at quota.
    const mixedDel = {
      opId: 'op-del-mixed',
      payload: {
        type: 'cardDelete',
        id: 'c1',
        hlc: `${String(now - 3000).padStart(13, '0')}-0000-aaaaaaaa`,
      },
    }
    const mixedResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 1, ops: [mixedDel, overOp] }),
    })
    expect(mixedResp.status).toBe(413)

    // Delete-only batch (cardDelete + deckDelete) succeeds using the 256 KiB delete headroom even when over maxDoStorageBytes!
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec("INSERT OR REPLACE INTO sync_meta(key, value) VALUES ('op_storage_bytes', '1200')")
    })
    const delBatch = [
      {
        opId: 'op-del-c1',
        payload: {
          type: 'cardDelete',
          id: 'c1',
          hlc: `${String(now - 2000).padStart(13, '0')}-0000-aaaaaaaa`,
        },
      },
      {
        opId: 'op-del-d1',
        payload: {
          type: 'deckDelete',
          id: 'd1',
          hlc: `${String(now - 1000).padStart(13, '0')}-0000-aaaaaaaa`,
        },
      },
    ]
    const delResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 1, ops: delBatch }),
    })
    expect(delResp.status).toBe(200)

    // Exceeding the 256 KiB delete headroom is rejected with 413.
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec(
        "INSERT OR REPLACE INTO sync_meta(key, value) VALUES ('op_storage_bytes', ?)",
        String(1200 + 256 * 1024),
      )
    })
    const delOverResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 3,
        ops: [
          {
            opId: 'op-del-over',
            payload: {
              type: 'cardDelete',
              id: 'c9',
              hlc: `${String(now - 500).padStart(13, '0')}-0000-aaaaaaaa`,
            },
          },
        ],
      }),
    })
    expect(delOverResp.status).toBe(413)
  })

  it('clamps future notFoundBeforeMs and checks userId in forgetAsset', async () => {
    const user = 'forget-hardening-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const hash = '7'.repeat(64)

    await stub.sync({ deviceId: 'dev1', sinceSeq: 0, ops: [] }, user)
    expect(await stub.recordAsset(hash, 128, 'image/png', 4096)).toEqual({ status: 'allowed' })

    // Fresh upload must NOT be forgotten even if caller passes a far-future notFoundBeforeMs.
    await stub.forgetAsset(user, hash, Date.now() + 10 * 60_000)
    expect(await stub.missingAssets([hash])).toEqual([])

    // Backdate row past 60s grace: mismatched userId must NOT forget it or probe R2.
    let headCalled = false
    await runInDurableObject(stub, async (instance, state) => {
      state.storage.sql.exec(
        'UPDATE assets SET uploaded_at = ? WHERE hash = ?',
        Date.now() - 120_000,
        hash,
      )
      const mutable = instance as unknown as { env: Env }
      mutable.env = {
        ...mutable.env,
        ASSETS: {
          ...mutable.env.ASSETS,
          head: async () => {
            headCalled = true
            return null
          },
        } as unknown as R2Bucket,
      }
      await instance.forgetAsset('other-user', hash, Date.now())
      const rows = state.storage.sql
        .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
        .toArray()
      expect(rows).toHaveLength(1)
    })
    expect(headCalled).toBe(false)
  })
})
