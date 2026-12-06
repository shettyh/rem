import { env, runDurableObjectAlarm, runInDurableObject, SELF } from 'cloudflare:test'
import { describe, expect, it } from 'vitest'
import type { Env } from '../src/types'
import { gunzipBytesToString } from '../src/userSyncDo'

const TEST_ENV = env as unknown as Env
const DEV_SECRET = 'test-dev-secret'
const MS_PER_DAY = 86_400_000

function authHeader(userId: string): Record<string, string> {
  return { Authorization: `Bearer ${DEV_SECRET}:${userId}` }
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

async function gunzipJson<T>(bytes: Uint8Array): Promise<T> {
  let rawBytes = bytes
  if (bytes.byteLength >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) {
    const stream = new Response(bytes).body!.pipeThrough(new DecompressionStream('gzip'))
    rawBytes = new Uint8Array(await new Response(stream).arrayBuffer())
  }
  return JSON.parse(new TextDecoder().decode(rawBytes)) as T
}

function makeDeckUpsertOp(id: string, name: string, ms: number, dev = 'aaaaaaaa') {
  return {
    opId: `op-deck-${id}-${ms}`,
    payload: {
      type: 'deckUpsert',
      id,
      name,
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
      createdAt: ms,
      hlc: `${String(ms).padStart(13, '0')}-0000-${dev}`,
    },
  }
}

function makeCardCreateOp(
  id: string,
  deckId: string,
  front: string,
  back: string,
  ms: number,
  dev = 'aaaaaaaa',
) {
  return {
    opId: `op-card-${id}-${ms}`,
    payload: {
      type: 'cardCreate',
      id,
      deckId,
      front,
      back,
      tags: ['v1'],
      createdAt: ms,
      initialDue: ms,
      hlc: `${String(ms).padStart(13, '0')}-0000-${dev}`,
    },
  }
}

function makeCardPatchOp(id: string, front: string, back: string, ms: number, dev = 'aaaaaaaa') {
  return {
    opId: `op-patch-${id}-${ms}`,
    payload: {
      type: 'cardContentPatch',
      id,
      front,
      back,
      tags: ['v2'],
      hlc: `${String(ms).padStart(13, '0')}-0000-${dev}`,
    },
  }
}

function makeCardReviewOp(
  cardId: string,
  deckId: string,
  reviewLogId: string,
  ms: number,
  dev = 'aaaaaaaa',
) {
  return {
    opId: `op-rev-${reviewLogId}`,
    payload: {
      type: 'cardReview',
      cardId,
      deckId,
      reviewedAt: ms,
      grade: 'good',
      scheduling: {
        kind: 'fsrs',
        stability: 3.5,
        difficulty: 5.0,
        reps: 1,
        lapses: 0,
        state: 2,
        step: 0,
        lastReview: ms,
        due: ms + MS_PER_DAY,
      },
      lastAgainAt: null,
      leechSuspended: false,
      leechTagAdded: false,
      reviewLogId,
      hlc: `${String(ms).padStart(13, '0')}-0000-${dev}`,
    },
  }
}

interface CompactedSnapshot {
  schemaVersion: number
  snapshotSeq: number
  maxHlc: string
  decks: Array<{ id: string; name: string }>
  cards: Array<{ id: string; deckId: string; front: string; back: string; tags: string[] }>
  reviewLogs: Array<[string, string, string, number, string]>
  tombstones: Array<{ id: string; kind: string; deletedAt: number; hlc: string }>
}

describe('Slice 3: WASM compaction, /v1/bootstrap, and retention pruning', () => {
  it('returns 404 from /v1/bootstrap before any snapshot exists and compacts via DO alarm with incremental R2 updates', async () => {
    const user = 'compact-alarm-user'

    // Unauthenticated /v1/bootstrap returns 401.
    const unauthBootstrap = await SELF.fetch('https://sync.example.com/v1/bootstrap')
    expect(unauthBootstrap.status).toBe(401)

    // Before compaction, /v1/bootstrap returns 404.
    const beforeBootstrap = await SELF.fetch('https://sync.example.com/v1/bootstrap', {
      headers: authHeader(user),
    })
    expect(beforeBootstrap.status).toBe(404)

    // Lower COMPACT_AFTER_OPS on this DO instance so 4 ops triggers the compaction alarm.
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, COMPACT_AFTER_OPS: '4', ENABLE_OP_PRUNING: 'false' }
    })

    const t0 = 1_700_000_000_000
    const ops1 = [
      makeDeckUpsertOp('d1', 'Japanese', t0),
      makeCardCreateOp('c1', 'd1', 'Front 1', 'Back 1', t0 + 1),
      makeCardPatchOp('c1', 'Front 1 edited', 'Back 1 edited', t0 + 2),
      makeCardReviewOp('c1', 'd1', 'rl-1', t0 + 3),
    ]

    const push1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops: ops1 }),
    })
    expect(push1.status).toBe(200)

    // Alarm should have been scheduled automatically and run WASM compaction.
    const ran1 = await runDurableObjectAlarm(stub)
    expect(ran1).toBe(true)

    // Verify immutable R2 snapshot at seq 4 exists.
    const r2Snap4 = await TEST_ENV.ASSETS.get(`users/${user}/snapshots/4.json.gz`)
    expect(r2Snap4).not.toBeNull()
    const snap4Bytes = new Uint8Array(await r2Snap4!.arrayBuffer())
    expect(snap4Bytes[0]).toBe(0x1f)
    expect(snap4Bytes[1]).toBe(0x8b)
    const snap4 = await gunzipJson<CompactedSnapshot>(snap4Bytes)
    expect(snap4.schemaVersion).toBe(1)
    expect(snap4.snapshotSeq).toBe(4)
    expect(snap4.decks.map((d) => [d.id, d.name])).toEqual([['d1', 'Japanese']])
    expect(snap4.cards).toHaveLength(1)
    expect(snap4.cards[0].front).toBe('Front 1 edited')
    expect(snap4.cards[0].back).toBe('Back 1 edited')
    expect(snap4.reviewLogs).toEqual([['rl-1', 'd1', 'c1', t0 + 3, 'good']])

    // Verify GET /v1/bootstrap returns exact headers and gzipped JSON stream.
    const bootResp = await SELF.fetch('https://sync.example.com/v1/bootstrap', {
      headers: authHeader(user),
    })
    expect(bootResp.status).toBe(200)
    expect(bootResp.headers.get('Content-Type')).toBe('application/json')
    expect(bootResp.headers.get('Content-Encoding')).toBe('gzip')
    expect(bootResp.headers.get('X-Rem-Snapshot-Seq')).toBe('4')
    expect(bootResp.headers.get('ETag')).toBeTruthy()
    const bootSnap = await gunzipJson<CompactedSnapshot>(new Uint8Array(await bootResp.arrayBuffer()))
    expect(bootSnap.snapshotSeq).toBe(4)
    expect(bootSnap.cards[0].front).toBe('Front 1 edited')

    // With ENABLE_OP_PRUNING="false", ops are NOT pruned and incremental sync from seq 0 still works.
    const pullNoPrune = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 0, ops: [] }),
    })
    const pullNoPruneBody = (await pullNoPrune.json()) as {
      bootstrapRequired?: boolean
      ops: Array<{ seq: number }>
      latestSeq: number
    }
    expect(pullNoPruneBody.bootstrapRequired).toBeUndefined()
    expect(pullNoPruneBody.latestSeq).toBe(4)
    expect(pullNoPruneBody.ops.map((o) => o.seq)).toEqual([1, 2, 3, 4])

    // Push 4 more ops to trigger a SECOND incremental compaction (loads seq 4 snapshot, produces seq 8, deletes seq 4).
    const ops2 = [
      makeCardCreateOp('c2', 'd1', 'Second card', 'Back 2', t0 + 10),
      makeCardCreateOp('c3', 'd1', 'Deleted card', 'Back 3', t0 + 11),
      {
        opId: 'op-del-c3',
        payload: {
          type: 'cardDelete',
          id: 'c3',
          hlc: `${String(t0 + 12).padStart(13, '0')}-0000-aaaaaaaa`,
        },
      },
      makeCardReviewOp('c2', 'd1', 'rl-2', t0 + 13),
    ]
    const push2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 4, ops: ops2 }),
    })
    expect(push2.status).toBe(200)

    const ran2 = await runDurableObjectAlarm(stub)
    expect(ran2).toBe(true)

    // Superseded seq 4 snapshot should have been best-effort deleted; seq 8 snapshot exists.
    expect(await TEST_ENV.ASSETS.get(`users/${user}/snapshots/4.json.gz`)).toBeNull()
    const r2Snap8 = await TEST_ENV.ASSETS.get(`users/${user}/snapshots/8.json.gz`)
    expect(r2Snap8).not.toBeNull()
    const snap8 = await gunzipJson<CompactedSnapshot>(new Uint8Array(await r2Snap8!.arrayBuffer()))
    expect(snap8.snapshotSeq).toBe(8)
    expect(snap8.cards.map((c) => c.id).sort()).toEqual(['c1', 'c2'])
    expect(snap8.tombstones.some((t) => t.id === 'c3' && t.kind === 'card')).toBe(true)
    expect(snap8.reviewLogs).toHaveLength(2)
  })

  it('prunes ops respecting RETAIN_TAIL_OPS and RETAIN_TAIL_DAYS, never regresses latestSeq, and acks stale offline pushes before bootstrapRequired', async () => {
    const user = 'prune-retention-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))

    const nowMs = Date.now()
    const t0 = nowMs - 40 * MS_PER_DAY

    // Push 6 ops from device A.
    const ops = [
      makeDeckUpsertOp('d1', 'Retention Deck', t0),
      makeCardCreateOp('c1', 'd1', 'Card 1', 'B1', t0 + 1),
      makeCardCreateOp('c2', 'd1', 'Card 2', 'B2', t0 + 2),
      makeCardCreateOp('c3', 'd1', 'Card 3', 'B3', t0 + 3),
      makeCardCreateOp('c4', 'd1', 'Card 4', 'B4', t0 + 4),
      makeCardCreateOp('c5', 'd1', 'Card 5', 'B5', t0 + 5),
    ]
    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops }),
    })
    expect(pushResp.status).toBe(200)

    // Backdate ops 1..3 to 45 days ago, keep ops 4..6 as 5 days ago.
    await runInDurableObject(stub, async (instance, state) => {
      state.storage.sql.exec('UPDATE ops SET created_at = ? WHERE seq <= 3', nowMs - 45 * MS_PER_DAY)
      state.storage.sql.exec('UPDATE ops SET created_at = ? WHERE seq >= 4', nowMs - 5 * MS_PER_DAY)
      const mutable = instance as unknown as { env: Env }
      mutable.env = {
        ...mutable.env,
        ENABLE_OP_PRUNING: 'true',
        RETAIN_TAIL_OPS: '2',
        RETAIN_TAIL_DAYS: '30',
      }
      const res = await instance.runCompaction(nowMs)
      expect(res.compacted).toBe(true)
      expect(res.snapshotSeq).toBe(6)
      // Count limit would allow pruning up to seq 4 (6-2), but age limit (30d) protects seq 4..6 -> prune up to seq 3!
      expect(res.prunedUpToSeq).toBe(3)
      const remaining = state.storage.sql
        .exec<{ seq: number }>('SELECT seq FROM ops ORDER BY seq ASC')
        .toArray()
      expect(remaining.map((r) => r.seq)).toEqual([4, 5, 6])
    })

    // Caught-up client (sinceSeq=3 == minRetainedSeq=3) gets normal incremental ops 4..6 without bootstrapRequired.
    const caughtUp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 3, ops: [] }),
    })
    const caughtUpJson = (await caughtUp.json()) as {
      bootstrapRequired?: boolean
      ops: Array<{ seq: number }>
      latestSeq: number
    }
    expect(caughtUpJson.bootstrapRequired).toBeUndefined()
    expect(caughtUpJson.ops.map((o) => o.seq)).toEqual([4, 5, 6])
    expect(caughtUpJson.latestSeq).toBe(6)

    // Stale client (sinceSeq=1 < minRetainedSeq=3) pushes an offline edit:
    // server MUST still persist & ack the pushed op, advance latestSeq to 7, and return bootstrapRequired: true!
    const offlineOp = makeCardPatchOp('c1', 'Offline edit from stale device', 'B1', nowMs, 'cccccccc')
    const staleResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'cccccccc', sinceSeq: 1, ops: [offlineOp] }),
    })
    expect(staleResp.status).toBe(200)
    expect(await staleResp.json()).toEqual({
      latestSeq: 7,
      hasMore: false,
      ackedOpIds: [offlineOp.opId],
      ops: [],
      bootstrapRequired: true,
      snapshotSeq: 6,
    })

    // Verify another device can pull the stale client's persisted offline op at seq 7!
    const otherPull = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 6, ops: [] }),
    })
    const otherJson = (await otherPull.json()) as {
      latestSeq: number
      ops: Array<{ seq: number; opId: string }>
    }
    expect(otherJson.latestSeq).toBe(7)
    expect(otherJson.ops.map((o) => [o.seq, o.opId])).toEqual([[7, offlineOp.opId]])

    // Now prune ALL ops (RETAIN_TAIL_OPS=0, RETAIN_TAIL_DAYS=0) and verify latestSeq NEVER regresses!
    await runInDurableObject(stub, async (instance, state) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = {
        ...mutable.env,
        ENABLE_OP_PRUNING: 'true',
        RETAIN_TAIL_OPS: '0',
        RETAIN_TAIL_DAYS: '0',
      }
      const res = await instance.runCompaction(nowMs + 1000)
      expect(res.compacted).toBe(true)
      expect(res.snapshotSeq).toBe(7)
      expect(res.prunedUpToSeq).toBe(7)
      const count = state.storage.sql
        .exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM ops')
        .one()
      expect(count.cnt).toBe(0)
    })

    // Even with an empty `ops` table, latestSeq stays 7 (never regresses to 0) and next insert gets seq 8!
    const afterFullPrune = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 7, ops: [] }),
    })
    expect(await afterFullPrune.json()).toEqual({
      latestSeq: 7,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
    })

    const nextOp = makeCardPatchOp('c2', 'After full prune', 'B2', nowMs + 2000, 'bbbbbbbb')
    const afterInsert = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 7, ops: [nextOp] }),
    })
    const afterInsertJson = (await afterInsert.json()) as { latestSeq: number }
    expect(afterInsertJson.latestSeq).toBe(8)
  })
})

describe('Slice 5: Grace-period R2 orphan asset GC', () => {
  it('deletes only unreferenced assets past grace period, protects snapshot + tail-op + grace-window assets, and updates asset_usage', async () => {
    const user = 'asset-gc-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))

    const uploadAsset = async (tag: number, size = 200) => {
      const bytes = new Uint8Array(size).fill(tag)
      const hash = await sha256Hex(bytes)
      const resp = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
        method: 'PUT',
        headers: { ...authHeader(user), 'Content-Type': 'image/png' },
        body: bytes,
      })
      expect(resp.status).toBe(200)
      return hash
    }

    const liveHash = await uploadAsset(1, 200)
    const orphanHash = await uploadAsset(2, 200)
    const graceHash = await uploadAsset(3, 200)
    const tailHash = await uploadAsset(4, 200)

    const nowMs = Date.now()
    const t0 = nowMs - 40 * MS_PER_DAY

    // Card 1 initially references orphanHash, then gets patched to reference liveHash.
    const ops = [
      makeDeckUpsertOp('d1', 'Media Deck', t0),
      makeCardCreateOp('c1', 'd1', `![old](asset:${orphanHash})`, 'back', t0 + 1),
      makeCardPatchOp('c1', `![live](asset:${liveHash})`, 'back', t0 + 2),
    ]
    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops }),
    })
    expect(pushResp.status).toBe(200)

    // Set asset uploaded_at timestamps:
    // - liveHash, orphanHash, tailHash: 40 days old (past 30-day grace period)
    // - graceHash: 10 days old (within 30-day grace period)
    // Also simulate an uncompacted tail op (seq=4, arrived concurrently after targetSeq=3)
    // by inserting seq 4 referencing tailHash AFTER reading targetSeq=3 via a custom R2 put hook!
    await runInDurableObject(stub, async (instance, state) => {
      state.storage.sql.exec(
        'UPDATE assets SET uploaded_at = ? WHERE hash IN (?, ?, ?)',
        nowMs - 40 * MS_PER_DAY,
        liveHash,
        orphanHash,
        tailHash,
      )
      state.storage.sql.exec(
        'UPDATE assets SET uploaded_at = ? WHERE hash = ?',
        nowMs - 10 * MS_PER_DAY,
        graceHash,
      )

      const mutable = instance as unknown as { env: Env }
      const origPut = mutable.env.ASSETS.put.bind(mutable.env.ASSETS)
      let tailInserted = false
      mutable.env = {
        ...mutable.env,
        ASSET_GC_GRACE_DAYS: '30',
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          delete: mutable.env.ASSETS.delete.bind(mutable.env.ASSETS),
          list: mutable.env.ASSETS.list.bind(mutable.env.ASSETS),
          put: async (key: string, value: Parameters<R2Bucket['put']>[1], opts?: R2PutOptions) => {
            const res = await origPut(key, value, opts)
            if (!tailInserted && key.includes('/snapshots/')) {
              tailInserted = true
              // Simulate an op arriving concurrently while snapshot seq=3 was being written to R2!
              const tailOp = makeCardCreateOp('c-tail', 'd1', `![tail](asset:${tailHash})`, 'b', nowMs)
              state.storage.sql.exec(
                'INSERT INTO ops(op_id, device_id, payload, created_at) VALUES (?, ?, ?, ?)',
                tailOp.opId,
                'aaaaaaaa',
                JSON.stringify(tailOp.payload),
                nowMs,
              )
              state.storage.sql.exec(
                "INSERT OR REPLACE INTO sync_meta(key, value) VALUES ('latest_seq', '4')",
              )
            }
            return res
          },
        } as unknown as R2Bucket,
      }

      const result = await instance.runCompaction(nowMs)
      expect(result.compacted).toBe(true)
      expect(result.snapshotSeq).toBe(3)
      // ONLY orphanHash should be deleted!
      expect(result.deletedAssets).toEqual([orphanHash])

      // Verify asset_usage.total_bytes was decremented accurately (800 - 200 = 600).
      const usage = state.storage.sql
        .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
        .one()
      expect(usage.total_bytes).toBe(600)
    })

    // Verify R2 state: orphanHash gone, liveHash / graceHash / tailHash still present.
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${orphanHash}`)).toBeNull()
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${liveHash}`)).not.toBeNull()
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${graceHash}`)).not.toBeNull()
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${tailHash}`)).not.toBeNull()

    // Verify /v1/assets/missing reports orphanHash missing and the other 3 present.
    const missingResp = await SELF.fetch('https://sync.example.com/v1/assets/missing', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ hashes: [liveHash, orphanHash, graceHash, tailHash] }),
    })
    expect(missingResp.status).toBe(200)
    expect(await missingResp.json()).toEqual({ missing: [orphanHash] })

    // A client catching up from before the GC snapshot (sinceSeq=1 < snapshotSeq=3) MUST receive
    // bootstrapRequired: true instead of replaying seq=2 (which referenced the GC'd orphanHash and
    // would cause GET /v1/assets/:orphanHash -> 404 on iOS 1.0.0 clients).
    const behindClient = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 1, ops: [] }),
    })
    expect(behindClient.status).toBe(200)
    expect(await behindClient.json()).toEqual({
      latestSeq: 4,
      hasMore: false,
      ackedOpIds: [],
      ops: [],
      bootstrapRequired: true,
      snapshotSeq: 3,
    })

    // A client already at sinceSeq=3 continues normal incremental sync (receives tail op seq=4).
    const caughtUpClient = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'bbbbbbbb', sinceSeq: 3, ops: [] }),
    })
    expect(caughtUpClient.status).toBe(200)
    const caughtUpBody = (await caughtUpClient.json()) as {
      bootstrapRequired?: boolean
      ops: Array<{ seq: number }>
    }
    expect(caughtUpBody.bootstrapRequired).toBeUndefined()
    expect(caughtUpBody.ops.map((o) => o.seq)).toEqual([4])
  })

  it('self-heals GET /v1/bootstrap when the R2 snapshot object is missing but full op history is retained', async () => {
    const user = 'bootstrap-self-heal-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const t0 = 1_700_000_000_000

    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [
          makeDeckUpsertOp('d1', 'Self-heal Deck', t0),
          makeCardCreateOp('c1', 'd1', 'Front', 'Back', t0 + 1),
        ],
      }),
    })
    expect(pushResp.status).toBe(200)

    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, ENABLE_OP_PRUNING: 'false' }
      const res = await instance.runCompaction(t0 + 1000)
      expect(res.compacted).toBe(true)
      expect(res.snapshotSeq).toBe(2)
    })

    // Simulate R2 missing the snapshot object while DO metadata still points to it.
    await TEST_ENV.ASSETS.delete(`users/${user}/snapshots/2.json.gz`)
    expect(await TEST_ENV.ASSETS.get(`users/${user}/snapshots/2.json.gz`)).toBeNull()

    // GET /v1/bootstrap should rebuild from DO ops and serve 200 instead of 404.
    const healed = await SELF.fetch('https://sync.example.com/v1/bootstrap', {
      headers: authHeader(user),
    })
    expect(healed.status).toBe(200)
    expect(healed.headers.get('X-Rem-Snapshot-Seq')).toBe('2')
    const snap = await gunzipJson<CompactedSnapshot>(new Uint8Array(await healed.arrayBuffer()))
    expect(snap.snapshotSeq).toBe(2)
    expect(snap.cards).toHaveLength(1)
  })

  it('aborts compaction cleanly and removes in-flight R2 snapshot if deleteAllData runs mid-compaction', async () => {
    const user = 'delete-mid-compaction-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const t0 = 1_700_000_000_000

    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [makeDeckUpsertOp('d1', 'Doomed Deck', t0)],
      }),
    })
    expect(pushResp.status).toBe(200)

    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      const origPut = mutable.env.ASSETS.put.bind(mutable.env.ASSETS)
      const origDelete = mutable.env.ASSETS.delete.bind(mutable.env.ASSETS)
      mutable.env = {
        ...mutable.env,
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          list: mutable.env.ASSETS.list.bind(mutable.env.ASSETS),
          delete: origDelete,
          put: async (key: string, value: Parameters<R2Bucket['put']>[1], opts?: R2PutOptions) => {
            const res = await origPut(key, value, opts)
            // Simulate concurrent DELETE /v1/account finishing while snapshot upload was in flight.
            await instance.deleteAllData()
            return res
          },
        } as unknown as R2Bucket,
      }

      const result = await instance.runCompaction(t0 + 1000)
      expect(result).toEqual({
        compacted: false,
        snapshotSeq: 0,
        prunedUpToSeq: 0,
        deletedAssets: [],
      })
    })

    // Zero zombie snapshot left behind in R2 after concurrent deleteAllData().
    expect(await TEST_ENV.ASSETS.get(`users/${user}/snapshots/1.json.gz`)).toBeNull()
  })

  it('chunks compaction by byte budget, caps snapshot decompression size, and reconciles untracked R2 orphans', async () => {
    const user = 'compact-chunk-and-reconcile-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const t0 = Date.now() - 40 * MS_PER_DAY
    const bigFront = 'Y'.repeat(220 * 1024)

    // 1. Push deck + 12 large (~220 KiB) card ops (>2.6 MiB total, well below 500-op chunk limit).
    const firstBatch = [
      makeDeckUpsertOp('d-big', 'Big Deck', t0),
      ...Array.from({ length: 6 }, (_, i) =>
        makeCardCreateOp(`c-big-${i}`, 'd-big', bigFront, 'back', t0 + 1 + i),
      ),
    ]
    const secondBatch = Array.from({ length: 6 }, (_, i) =>
      makeCardCreateOp(`c-big-${i + 6}`, 'd-big', bigFront, 'back', t0 + 7 + i),
    )
    for (const ops of [firstBatch, secondBatch]) {
      const resp = await SELF.fetch('https://sync.example.com/v1/sync', {
        method: 'POST',
        headers: { ...authHeader(user), 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops }),
      })
      expect(resp.status).toBe(200)
    }

    // Plant two untracked R2 objects (absent from DO `assets`): one old (>30d) and one fresh (<30d).
    const oldOrphanHash = 'a'.repeat(64)
    const freshUntrackedHash = 'b'.repeat(64)
    const oldOrphanKey = `users/${user}/assets/${oldOrphanHash}`
    const freshUntrackedKey = `users/${user}/assets/${freshUntrackedHash}`
    await TEST_ENV.ASSETS.put(oldOrphanKey, new Uint8Array([1, 2, 3]))
    await TEST_ENV.ASSETS.put(freshUntrackedKey, new Uint8Array([4, 5, 6]))

    const nowMs = Date.now()
    await runInDurableObject(stub, async (instance, state) => {
      const mutable = instance as unknown as { env: Env }
      const origList = mutable.env.ASSETS.list.bind(mutable.env.ASSETS)
      const origExec = state.storage.sql.exec.bind(state.storage.sql)
      let opsSelectCalls = 0
      state.storage.sql.exec = ((query: string, ...bindings: unknown[]) => {
        if (query.includes('SELECT seq, payload FROM ops WHERE seq > ? AND seq <= ?')) {
          opsSelectCalls += 1
        }
        return origExec(query, ...bindings)
      }) as typeof state.storage.sql.exec

      mutable.env = {
        ...mutable.env,
        ASSET_GC_GRACE_DAYS: '30',
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          put: mutable.env.ASSETS.put.bind(mutable.env.ASSETS),
          delete: mutable.env.ASSETS.delete.bind(mutable.env.ASSETS),
          head: mutable.env.ASSETS.head.bind(mutable.env.ASSETS),
          list: async (opts?: R2ListOptions) => {
            const listed = await origList(opts)
            // Adjust uploaded timestamps deterministically: oldOrphan is 45d old, freshUntracked is 5d old.
            return {
              ...listed,
              objects: listed.objects.map((obj) => ({
                ...obj,
                uploaded:
                  obj.key === oldOrphanKey
                    ? new Date(nowMs - 45 * MS_PER_DAY)
                    : new Date(nowMs - 5 * MS_PER_DAY),
              })),
            }
          },
        } as unknown as R2Bucket,
      }

      try {
        const res = await instance.runCompaction(nowMs)
        expect(res.compacted).toBe(true)
        expect(res.snapshotSeq).toBe(13)
        // Byte-budget chunking (2 MiB) MUST have split the 13 ops across >=2 chunks even though 13 << 500!
        expect(opsSelectCalls).toBeGreaterThanOrEqual(2)
      } finally {
        state.storage.sql.exec = origExec
      }
    })

    // Verify compacted snapshot has all 12 large cards intact.
    const r2Snap = await TEST_ENV.ASSETS.get(`users/${user}/snapshots/13.json.gz`)
    expect(r2Snap).not.toBeNull()
    const snap = await gunzipJson<CompactedSnapshot>(new Uint8Array(await r2Snap!.arrayBuffer()))
    expect(snap.cards).toHaveLength(12)

    // Verify bounded R2-prefix reconciliation deleted ONLY the old untracked R2 orphan.
    expect(await TEST_ENV.ASSETS.get(oldOrphanKey)).toBeNull()
    expect(await TEST_ENV.ASSETS.get(freshUntrackedKey)).not.toBeNull()

    // Verify gunzipBytesToString aborts cleanly when decompressed size exceeds cap.
    const rawBomb = new Uint8Array(256 * 1024).fill(0x41)
    const compressedBomb = new Uint8Array(
      await new Response(
        new Response(rawBomb).body!.pipeThrough(new CompressionStream('gzip')),
      ).arrayBuffer(),
    )
    await expect(gunzipBytesToString(compressedBomb, 64 * 1024)).rejects.toThrow(
      /exceeds maximum decompressed size/,
    )
  })

  it('refreshes uploaded_at on checkAssetQuota/missingAssets and commits orphan removals in SQLite before R2.delete', async () => {
    const user = 'gc-toctou-refresh-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))

    const uploadAsset = async (tag: number) => {
      const bytes = new Uint8Array(200).fill(tag)
      const hash = await sha256Hex(bytes)
      const resp = await SELF.fetch(`https://sync.example.com/v1/assets/${hash}`, {
        method: 'PUT',
        headers: { ...authHeader(user), 'Content-Type': 'image/png' },
        body: bytes,
      })
      expect(resp.status).toBe(200)
      return hash
    }

    const quotaRefreshedHash = await uploadAsset(11)
    const missingRefreshedHash = await uploadAsset(12)
    const trueOrphanHash = await uploadAsset(13)

    const nowMs = Date.now()
    const t0 = nowMs - 40 * MS_PER_DAY
    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [makeDeckUpsertOp('d1', 'GC Refresh Deck', t0)],
      }),
    })
    expect(pushResp.status).toBe(200)

    // Backdate all 3 assets to 40 days ago (past 30-day grace).
    await runInDurableObject(stub, async (_instance, state) => {
      state.storage.sql.exec('UPDATE assets SET uploaded_at = ?', nowMs - 40 * MS_PER_DAY)
    })

    // Refresh #1 via checkAssetQuota (already_present) and #2 via missingAssets.
    expect(await stub.checkAssetQuota(quotaRefreshedHash, 200, 10_000)).toEqual({
      status: 'already_present',
    })
    expect(await stub.missingAssets([missingRefreshedHash])).toEqual([])

    // Hook ASSETS.delete to verify SQLite rows & asset_usage are ALREADY committed BEFORE R2 delete resolves!
    let sawSqliteDeletedBeforeR2Delete = false
    let sawMissingBeforeR2Delete = false
    await runInDurableObject(stub, async (instance, state) => {
      const mutable = instance as unknown as { env: Env }
      const origDelete = mutable.env.ASSETS.delete.bind(mutable.env.ASSETS)
      mutable.env = {
        ...mutable.env,
        ASSET_GC_GRACE_DAYS: '30',
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          put: mutable.env.ASSETS.put.bind(mutable.env.ASSETS),
          list: mutable.env.ASSETS.list.bind(mutable.env.ASSETS),
          head: mutable.env.ASSETS.head.bind(mutable.env.ASSETS),
          delete: async (keys: string | string[]) => {
            const keyList = Array.isArray(keys) ? keys : [keys]
            if (keyList.some((k) => k.endsWith(trueOrphanHash))) {
              const row = state.storage.sql
                .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', trueOrphanHash)
                .toArray()
              const usage = state.storage.sql
                .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
                .one()
              sawSqliteDeletedBeforeR2Delete = row.length === 0 && usage.total_bytes === 400
              const missing = await instance.missingAssets([trueOrphanHash])
              sawMissingBeforeR2Delete = missing.length === 1 && missing[0] === trueOrphanHash
            }
            return origDelete(keys)
          },
        } as unknown as R2Bucket,
      }

      const result = await instance.runCompaction(nowMs)
      expect(result.compacted).toBe(true)
      expect(result.deletedAssets).toEqual([trueOrphanHash])
    })

    expect(sawSqliteDeletedBeforeR2Delete).toBe(true)
    expect(sawMissingBeforeR2Delete).toBe(true)
    // Both refreshed assets MUST survive GC; trueOrphanHash MUST be deleted.
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${quotaRefreshedHash}`)).not.toBeNull()
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${missingRefreshedHash}`)).not.toBeNull()
    expect(await TEST_ENV.ASSETS.get(`users/${user}/assets/${trueOrphanHash}`)).toBeNull()
  })

  it('serializes concurrent compactions and skips clobbering on stale rebuildMissingSnapshot expectedSnapshotR2Key', async () => {
    const user = 'rebuild-stale-key-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const t0 = Date.now() - 10_000

    // Push 2 ops and compact -> snapshot seq 2.
    const push1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [
          makeDeckUpsertOp('d1', 'Deck', t0),
          makeCardCreateOp('c1', 'd1', 'Q1', 'A1', t0 + 1),
        ],
      }),
    })
    expect(push1.status).toBe(200)
    const compact1 = await stub.runCompaction(Date.now())
    expect(compact1.compacted).toBe(true)
    expect(compact1.snapshotSeq).toBe(2)

    // Push 1 more op -> test concurrent runCompaction() calls serialize via compactionInFlight mutex.
    const push2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 2,
        ops: [makeCardCreateOp('c2', 'd1', 'Q2', 'A2', t0 + 2)],
      }),
    })
    expect(push2.status).toBe(200)

    const [cA, cB] = await Promise.all([
      stub.runCompaction(Date.now()),
      stub.runCompaction(Date.now()),
    ])
    // Exactly one compacted seq 3; the second waited for lock and saw targetSeq <= prevSnapshotSeq.
    expect([cA.compacted, cB.compacted].sort()).toEqual([false, true])
    expect(cA.snapshotSeq).toBe(3)
    expect(cB.snapshotSeq).toBe(3)

    // Calling rebuildMissingSnapshot with a STALE expectedSnapshotR2Key (seq 2) MUST NOT clobber seq 3!
    const staleKey = `users/${user}/snapshots/2.json.gz`
    const currentKey = `users/${user}/snapshots/3.json.gz`
    const info = await stub.rebuildMissingSnapshot(staleKey)
    expect(info).toEqual({ snapshotSeq: 3, snapshotR2Key: currentKey })
    expect(await stub.getBootstrapInfo()).toEqual({ snapshotSeq: 3, snapshotR2Key: currentKey })
    expect(await TEST_ENV.ASSETS.get(currentKey)).not.toBeNull()
  })

  it('stores uncompressed snapshot_bytes, rejects oversized snapshots before R2 put, and avoids legacy DO op_storage_bytes double-subtraction', async () => {
    const user = 'snapshot-bytes-and-legacy-prune-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const nowMs = Date.now()
    const t0 = nowMs - 40 * MS_PER_DAY
    // Highly compressible 16 KiB card content (gzips to <200 bytes, uncompressed >16 KiB).
    const compressibleFront = 'A'.repeat(16 * 1024)

    const ops = [
      makeDeckUpsertOp('d1', 'Compressible Deck', t0),
      makeCardCreateOp('c1', 'd1', compressibleFront, 'B1', t0 + 1),
      makeCardCreateOp('c2', 'd1', 'Short front 2', 'B2', t0 + 2),
      makeCardCreateOp('c3', 'd1', 'Short front 3', 'B3', t0 + 3),
    ]
    const pushResp = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: 'aaaaaaaa', sinceSeq: 0, ops }),
    })
    expect(pushResp.status).toBe(200)

    // 1. Simulate a legacy DO (delete op_storage_bytes from sync_meta) and prune ops 1..2 while keeping 3..4.
    await runInDurableObject(stub, async (instance, state) => {
      state.storage.sql.exec("DELETE FROM sync_meta WHERE key = 'op_storage_bytes'")
      state.storage.sql.exec('UPDATE ops SET created_at = ? WHERE seq <= 2', nowMs - 45 * MS_PER_DAY)
      state.storage.sql.exec('UPDATE ops SET created_at = ? WHERE seq >= 3', nowMs - 2 * MS_PER_DAY)
      const mutable = instance as unknown as { env: Env }
      mutable.env = {
        ...mutable.env,
        ENABLE_OP_PRUNING: 'true',
        RETAIN_TAIL_OPS: '2',
        RETAIN_TAIL_DAYS: '30',
      }
      const res = await instance.runCompaction(nowMs)
      expect(res.compacted).toBe(true)
      expect(res.snapshotSeq).toBe(4)
      expect(res.prunedUpToSeq).toBe(2)

      // Verify op_storage_bytes matches the EXACT remaining ops byte sum (no double-subtraction!).
      const recordedOpBytes = Number.parseInt(
        state.storage.sql
          .exec<{ value: string }>("SELECT value FROM sync_meta WHERE key = 'op_storage_bytes'")
          .one().value,
        10,
      )
      const actualRemainingBytes = state.storage.sql
        .exec<{ total: number }>(
          'SELECT COALESCE(SUM(LENGTH(CAST(payload AS BLOB))), 0) AS total FROM ops',
        )
        .one().total
      expect(actualRemainingBytes).toBeGreaterThan(0)
      expect(recordedOpBytes).toBe(actualRemainingBytes)

      // Verify snapshot_bytes recorded UNCOMPRESSED byte length (> 16 KiB, far larger than gzipped size).
      const recordedSnapshotBytes = Number.parseInt(
        state.storage.sql
          .exec<{ value: string }>("SELECT value FROM sync_meta WHERE key = 'snapshot_bytes'")
          .one().value,
        10,
      )
      const r2Obj = await TEST_ENV.ASSETS.get(`users/${user}/snapshots/4.json.gz`)
      expect(r2Obj).not.toBeNull()
      expect(r2Obj!.size).toBeLessThan(2048)
      expect(recordedSnapshotBytes).toBeGreaterThan(16 * 1024)
    })

    // 2. Subsequent push sees uncompressed snapshot_bytes against MAX_DO_STORAGE_BYTES (17 KiB) -> 413!
    await runInDurableObject(stub, async (instance) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = { ...mutable.env, MAX_DO_STORAGE_BYTES: String(17 * 1024) }
    })
    const overQuotaPush = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 4,
        ops: [makeCardCreateOp('c-over', 'd1', 'Z'.repeat(2048), 'B', nowMs + 1)],
      }),
    })
    expect(overQuotaPush.status).toBe(413)
    expect(await overQuotaPush.json()).toMatchObject({ error: 'storage_quota_exceeded' })

    // 3. Oversized compacted snapshot (> maxSnapshotDecompressedBytes) fails cleanly BEFORE ASSETS.put!
    const capUser = 'snapshot-size-cap-user'
    const capStub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(capUser))
    const capPush = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(capUser), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [
          makeDeckUpsertOp('d-cap', 'Cap Deck', nowMs - 2000),
          makeCardCreateOp('c-cap', 'd-cap', 'Q'.repeat(4096), 'A', nowMs - 1000),
        ],
      }),
    })
    expect(capPush.status).toBe(200)

    let putCalled = false
    await runInDurableObject(capStub, async (instance) => {
      const mutable = instance as unknown as { env: Env; maxSnapshotDecompressedBytes: number }
      mutable.maxSnapshotDecompressedBytes = 1024
      mutable.env = {
        ...mutable.env,
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          delete: mutable.env.ASSETS.delete.bind(mutable.env.ASSETS),
          list: mutable.env.ASSETS.list.bind(mutable.env.ASSETS),
          head: mutable.env.ASSETS.head.bind(mutable.env.ASSETS),
          put: async (...args: Parameters<R2Bucket['put']>) => {
            putCalled = true
            return TEST_ENV.ASSETS.put(...args)
          },
        } as unknown as R2Bucket,
      }
      await expect(instance.runCompaction(nowMs)).rejects.toThrow(
        /compacted snapshot exceeds maximum uncompressed size/,
      )
    })
    expect(putCalled).toBe(false)
    expect(await TEST_ENV.ASSETS.get(`users/${capUser}/snapshots/2.json.gz`)).toBeNull()
  })

  it('persists r2_reconcile_cursor across compactions so accounts with >5 R2 list pages reconcile all orphans', async () => {
    const user = 'r2-reconcile-cursor-user'
    const stub = TEST_ENV.USER_SYNC.get(TEST_ENV.USER_SYNC.idFromName(user))
    const nowMs = Date.now()
    const t0 = nowMs - 40 * MS_PER_DAY
    const page6OrphanHash = 'f'.repeat(64)
    const page6OrphanKey = `users/${user}/assets/${page6OrphanHash}`
    await TEST_ENV.ASSETS.put(page6OrphanKey, new Uint8Array([9, 8, 7]))

    const push1 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 0,
        ops: [makeDeckUpsertOp('d1', 'Cursor Deck', t0)],
      }),
    })
    expect(push1.status).toBe(200)

    const seenCursors: Array<string | undefined> = []
    const makePagedList = (): R2Bucket['list'] =>
      (async (opts?: R2ListOptions) => {
        seenCursors.push(opts?.cursor)
        const pageIdx = opts?.cursor ? Number.parseInt(opts.cursor.replace('page-', ''), 10) : 0
        if (pageIdx < 5) {
          return {
            objects: [],
            truncated: true,
            cursor: `page-${pageIdx + 1}`,
            delimitedPrefixes: [],
          }
        }
        return {
          objects: [
            {
              key: page6OrphanKey,
              uploaded: new Date(nowMs - 45 * MS_PER_DAY),
            } as R2Object,
          ],
          truncated: false,
          delimitedPrefixes: [],
        }
      }) as R2Bucket['list']

    // Compaction 1 scans pages 0..4 (5 pages) and persists `r2_reconcile_cursor = 'page-5'`.
    await runInDurableObject(stub, async (instance, state) => {
      const mutable = instance as unknown as { env: Env }
      mutable.env = {
        ...mutable.env,
        ASSET_GC_GRACE_DAYS: '30',
        ASSETS: {
          ...mutable.env.ASSETS,
          get: mutable.env.ASSETS.get.bind(mutable.env.ASSETS),
          put: mutable.env.ASSETS.put.bind(mutable.env.ASSETS),
          delete: mutable.env.ASSETS.delete.bind(mutable.env.ASSETS),
          head: mutable.env.ASSETS.head.bind(mutable.env.ASSETS),
          list: makePagedList(),
        } as unknown as R2Bucket,
      }
      const res1 = await instance.runCompaction(nowMs)
      expect(res1.compacted).toBe(true)
      const savedCursor = state.storage.sql
        .exec<{ value: string }>("SELECT value FROM sync_meta WHERE key = 'r2_reconcile_cursor'")
        .toArray()
      expect(savedCursor).toEqual([{ value: 'page-5' }])
    })
    // Page-6 orphan not reached yet on first compaction.
    expect(await TEST_ENV.ASSETS.get(page6OrphanKey)).not.toBeNull()

    // Push 1 more op and run Compaction 2: resumes from 'page-5', deletes page-6 orphan, and clears cursor!
    const push2 = await SELF.fetch('https://sync.example.com/v1/sync', {
      method: 'POST',
      headers: { ...authHeader(user), 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'aaaaaaaa',
        sinceSeq: 1,
        ops: [makeCardCreateOp('c1', 'd1', 'Q', 'A', t0 + 1)],
      }),
    })
    expect(push2.status).toBe(200)

    await runInDurableObject(stub, async (instance, state) => {
      const res2 = await instance.runCompaction(nowMs)
      expect(res2.compacted).toBe(true)
      const savedCursor = state.storage.sql
        .exec<{ value: string }>("SELECT value FROM sync_meta WHERE key = 'r2_reconcile_cursor'")
        .toArray()
      expect(savedCursor).toEqual([])
    })

    expect(seenCursors).toEqual([undefined, 'page-1', 'page-2', 'page-3', 'page-4', 'page-5'])
    expect(await TEST_ENV.ASSETS.get(page6OrphanKey)).toBeNull()
  })
})
