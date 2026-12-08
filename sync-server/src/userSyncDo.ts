import { DurableObject } from 'cloudflare:workers'
import { BodyTooLargeError, readReaderWithCap } from './http'
import { createSnapshotReducer, extractAssetRefsFromText, validateOpsChunkJson } from './reducer'
import type {
  BootstrapInfo,
  Env,
  PokeMessage,
  QuotaCheckResult,
  RemoteSyncOp,
  SyncRequest,
  SyncResponse,
  SyncRpcResult,
} from './types'

const MAX_SYNC_LIMIT = 500
const DEFAULT_SYNC_LIMIT = 500
const MAX_PUSH_BATCH = 500
const MAX_OP_PAYLOAD_BYTES = 256 * 1024
const MAX_BATCH_PAYLOAD_BYTES = 2 * 1024 * 1024
const MAX_PULL_RESPONSE_BYTES = 2 * 1024 * 1024
const MAX_COMPACTION_CHUNK_BYTES = 2 * 1024 * 1024
const MAX_SNAPSHOT_DECOMPRESSED_BYTES = 32 * 1024 * 1024
const GUNZIP_WRITE_CHUNK_BYTES = 16 * 1024
const DEFAULT_MAX_DO_STORAGE_BYTES = 24 * 1024 * 1024
const PRUNE_PRESSURE_HIGH_WATER_NUM = 4
const PRUNE_PRESSURE_HIGH_WATER_DEN = 5
const PRUNE_PRESSURE_TARGET_NUM = 1
const PRUNE_PRESSURE_TARGET_DEN = 2
const DELETE_OP_QUOTA_HEADROOM_BYTES = 256 * 1024
const OP_ROW_OVERHEAD_BYTES = 64
const OP_ROW_BYTES_SQL =
  'LENGTH(CAST(payload AS BLOB)) + LENGTH(CAST(op_id AS BLOB)) * 2 + LENGTH(CAST(device_id AS BLOB)) + 64'
const OP_STORAGE_BYTES_VERSION = '2'
const MAX_ASSET_ROWS = 50_000
const ASSET_RESERVATION_TTL_MS = 5 * 60_000
const MIN_R2_RECONCILE_AGE_MS = 5 * 60_000
const DEFAULT_MAX_CLOCK_DRIFT_MS = 86_400_000
const DEFAULT_MAX_WS_CONNECTIONS = 32
const MAX_WS_PER_DEVICE = 4
const MAX_FAMILY_ID_LENGTH = 128
const FORGET_ASSET_GRACE_MS = 60_000
const MAX_R2_RECONCILE_PAGES = 5
const R2_RECONCILE_PAGE_LIMIT = 500
const MAX_DEVICE_ID_LENGTH = 64
const DEFAULT_COMPACT_AFTER_OPS = 5000
const DEFAULT_RETAIN_TAIL_OPS = 2000
const DEFAULT_RETAIN_TAIL_DAYS = 30
const DEFAULT_ASSET_GC_GRACE_DAYS = 30
const COMPACTION_CHUNK_SIZE = 500
const COMPACTION_ALARM_DELAY_MS = 1000
const MS_PER_DAY = 86_400_000
const HLC_RE = /^\d{13}-\d{4}-[a-z0-9]{8}$/
const TEXT_ENCODER = new TextEncoder()
const TEXT_DECODER = new TextDecoder()

export const WS_CLOSE_CONNECTION_LIMIT = 4000
export const WS_CLOSE_ACCOUNT_DELETED = 4001
export const WS_CLOSE_SESSION_REVOKED = 4002

interface WsAttachment {
  deviceId: string
  familyId?: string
  connectedAt?: number
  connSeq?: number
}

function computeOpStorageBytes(
  payloadByteLength: number,
  opId: string,
  deviceId: string,
): number {
  return (
    payloadByteLength +
    TEXT_ENCODER.encode(opId).byteLength * 2 +
    TEXT_ENCODER.encode(deviceId).byteLength +
    OP_ROW_OVERHEAD_BYTES
  )
}

function isDeleteOpType(type: string): boolean {
  return type === 'cardDelete' || type === 'deckDelete'
}

function parsePositiveInt(raw: string | undefined, fallback: number): number {
  if (!raw) return fallback
  const parsed = Number.parseInt(raw, 10)
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback
}

function parseNonNegativeInt(raw: string | undefined, fallback: number): number {
  if (raw === undefined || raw === '') return fallback
  const parsed = Number.parseInt(raw, 10)
  return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : fallback
}

function concatUint8Arrays(chunks: Uint8Array[], totalBytes: number): Uint8Array {
  if (chunks.length === 0) return new Uint8Array(0)
  if (chunks.length === 1) return chunks[0]
  const out = new Uint8Array(totalBytes)
  let offset = 0
  for (const chunk of chunks) {
    out.set(chunk, offset)
    offset += chunk.byteLength
  }
  return out
}

async function readAllBytes(stream: ReadableStream<Uint8Array>): Promise<Uint8Array> {
  const reader = stream.getReader()
  const chunks: Uint8Array[] = []
  let totalBytes = 0
  try {
    while (true) {
      const { value, done } = await reader.read()
      if (done) break
      if (!value || value.byteLength === 0) continue
      chunks.push(value)
      totalBytes += value.byteLength
    }
    return concatUint8Arrays(chunks, totalBytes)
  } finally {
    reader.releaseLock()
  }
}

async function gzipBytes(input: Uint8Array): Promise<Uint8Array> {
  const compressed = new Response(input).body!.pipeThrough(new CompressionStream('gzip'))
  return readAllBytes(compressed)
}

export async function gunzipBytesToString(
  bytes: Uint8Array,
  maxBytes = MAX_SNAPSHOT_DECOMPRESSED_BYTES,
): Promise<string> {
  if (bytes.byteLength >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) {
    const ds = new DecompressionStream('gzip')
    const writer = ds.writable.getWriter()
    writer.closed.catch(() => {})
    writer.ready.catch(() => {})
    let stopWriting = false
    const writePromise = (async (): Promise<unknown> => {
      try {
        for (let offset = 0; offset < bytes.byteLength; offset += GUNZIP_WRITE_CHUNK_BYTES) {
          if (stopWriting) break
          await writer.ready
          if (stopWriting) break
          const end = Math.min(offset + GUNZIP_WRITE_CHUNK_BYTES, bytes.byteLength)
          await writer.write(bytes.subarray(offset, end))
        }
        if (!stopWriting) {
          await writer.close()
        }
        return null
      } catch (err) {
        return err
      } finally {
        try {
          writer.releaseLock()
        } catch {
          // ignore
        }
        writer.closed.catch(() => {})
      }
    })()

    try {
      const plain = await readReaderWithCap(ds.readable.getReader(), maxBytes)
      const writeErr = await writePromise
      if (writeErr !== null) {
        throw writeErr instanceof Error ? writeErr : new Error(String(writeErr))
      }
      return TEXT_DECODER.decode(plain)
    } catch (err) {
      stopWriting = true
      await writer.abort().catch(() => {})
      await writePromise
      if (err instanceof BodyTooLargeError) {
        throw new Error(`snapshot exceeds maximum decompressed size of ${maxBytes} bytes`)
      }
      throw err
    }
  }
  if (bytes.byteLength > maxBytes) {
    throw new Error(`snapshot exceeds maximum decompressed size of ${maxBytes} bytes`)
  }
  return TEXT_DECODER.decode(bytes)
}

function snapshotR2Key(userId: string, snapshotSeq: number): string {
  return `users/${userId}/snapshots/${snapshotSeq}.json.gz`
}

function assetR2Key(userId: string, hash: string): string {
  return `users/${userId}/assets/${hash}`
}

function validationFailure(error: string): SyncRpcResult {
  return { status: 'invalid', error }
}

export class UserSyncDO extends DurableObject<Env> {
  private schemaReady = false
  private cachedUserId: string | null = null
  private generation = 0
  private compactionInFlight: Promise<void> | null = null
  private pendingR2Deletes = new Map<string, Set<Promise<void>>>()
  private nextWsSeq = 0
  private closingSockets = new WeakSet<WebSocket>()
  private maxSnapshotDecompressedBytes = MAX_SNAPSHOT_DECOMPRESSED_BYTES
  private maxAssetRows = MAX_ASSET_ROWS

  private isSocketOpen(ws: WebSocket): boolean {
    if (this.closingSockets.has(ws)) return false
    // Cloudflare Workers WebSocket: 1 === READY_STATE_OPEN (2 === CLOSING, 3 === CLOSED).
    return ws.readyState === undefined || ws.readyState === 1
  }

  private closeSocketSafely(ws: WebSocket, code: number, reason: string): boolean {
    if (!this.isSocketOpen(ws)) return false
    this.closingSockets.add(ws)
    try {
      ws.close(code, reason)
      return true
    } catch {
      return false
    }
  }

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env)
    // Auto-respond to WebSocket keepalive "ping" frames with "pong" without waking the DO.
    this.ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair('ping', 'pong'))
  }

  private ensureSchema(): void {
    if (this.schemaReady) return
    this.ctx.storage.transactionSync(() => {
      this.ctx.storage.sql.exec(`
        CREATE TABLE IF NOT EXISTS ops (
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          op_id TEXT UNIQUE NOT NULL,
          device_id TEXT NOT NULL,
          payload TEXT NOT NULL,
          created_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS assets (
          hash TEXT PRIMARY KEY,
          size_bytes INTEGER NOT NULL,
          mime TEXT NOT NULL,
          uploaded_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS asset_usage (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          total_bytes INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS asset_reservations (
          hash TEXT PRIMARY KEY,
          size_bytes INTEGER NOT NULL,
          expires_at INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_asset_reservations_expires_at
          ON asset_reservations(expires_at);

        CREATE TABLE IF NOT EXISTS sync_meta (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        );
      `)
    })
    this.schemaReady = true
  }

  private getMeta(key: string): string | null {
    const rows = this.ctx.storage.sql
      .exec<{ value: string }>('SELECT value FROM sync_meta WHERE key = ?', key)
      .toArray()
    return rows.length > 0 ? rows[0].value : null
  }

  private getMetaInt(key: string, fallback = 0): number {
    const raw = this.getMeta(key)
    if (raw === null) return fallback
    const parsed = Number.parseInt(raw, 10)
    return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : fallback
  }

  private setMeta(key: string, value: string): void {
    this.ctx.storage.sql.exec(
      'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
      key,
      value,
    )
  }

  private persistUserId(userId?: string): void {
    if (!userId || userId.length === 0) return
    if (this.cachedUserId === userId) return
    this.setMeta('user_id', userId)
    this.cachedUserId = userId
  }

  private readLatestSeq(): number {
    const metaRaw = this.getMeta('latest_seq')
    if (metaRaw !== null) {
      const parsed = Number.parseInt(metaRaw, 10)
      if (Number.isSafeInteger(parsed) && parsed >= 0) {
        return parsed
      }
    }
    // Lazy one-time backfill for DOs created before sync_meta existed.
    const row = this.ctx.storage.sql
      .exec<{ latest_seq: number }>('SELECT COALESCE(MAX(seq), 0) AS latest_seq FROM ops')
      .one()
    this.setMeta('latest_seq', String(row.latest_seq))
    return row.latest_seq
  }

  private readOpStorageBytes(): number {
    const metaRaw = this.getMeta('op_storage_bytes')
    const version = this.getMeta('op_storage_bytes_v')
    if (metaRaw !== null && version === OP_STORAGE_BYTES_VERSION) {
      const parsed = Number.parseInt(metaRaw, 10)
      if (Number.isSafeInteger(parsed) && parsed >= 0) {
        return parsed
      }
    }
    const row = this.ctx.storage.sql
      .exec<{ total: number }>(`SELECT COALESCE(SUM(${OP_ROW_BYTES_SQL}), 0) AS total FROM ops`)
      .one()
    this.setMeta('op_storage_bytes', String(row.total))
    this.setMeta('op_storage_bytes_v', OP_STORAGE_BYTES_VERSION)
    this.ctx.storage.sql.exec("DELETE FROM sync_meta WHERE key = 'uncompacted_op_bytes'")
    return row.total
  }

  private hasTable(tableName: string): boolean {
    if (this.schemaReady) return true
    const rows = this.ctx.storage.sql
      .exec<{ name: string }>(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        tableName,
      )
      .toArray()
    return rows.length > 0
  }

  private readUncompactedOpBytes(snapshotSeq: number): number {
    const metaRaw = this.getMeta('uncompacted_op_bytes')
    const version = this.getMeta('op_storage_bytes_v')
    if (metaRaw !== null && version === OP_STORAGE_BYTES_VERSION) {
      const parsed = Number.parseInt(metaRaw, 10)
      if (Number.isSafeInteger(parsed) && parsed >= 0) {
        return parsed
      }
    }
    const total =
      snapshotSeq <= 0
        ? this.readOpStorageBytes()
        : this.ctx.storage.sql
            .exec<{ total: number }>(
              `SELECT COALESCE(SUM(${OP_ROW_BYTES_SQL}), 0) AS total FROM ops WHERE seq > ?`,
              snapshotSeq,
            )
            .one().total
    this.setMeta('uncompacted_op_bytes', String(total))
    return total
  }

  private readAssetCount(): number {
    const metaRaw = this.getMeta('asset_count')
    if (metaRaw !== null) {
      const parsed = Number.parseInt(metaRaw, 10)
      if (Number.isSafeInteger(parsed) && parsed >= 0) {
        return parsed
      }
    }
    const row = this.ctx.storage.sql
      .exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM assets')
      .one()
    this.setMeta('asset_count', String(row.cnt))
    return row.cnt
  }

  private async waitForPendingR2Deletes(hashes: Iterable<string>): Promise<void> {
    if (this.pendingR2Deletes.size === 0) return
    while (true) {
      const pending: Promise<void>[] = []
      for (const hash of hashes) {
        const set = this.pendingR2Deletes.get(hash)
        if (set) {
          for (const inflight of set) pending.push(inflight)
        }
      }
      if (pending.length === 0) return
      await Promise.all(pending)
    }
  }

  private async deleteAssetKeysCoordinated(
    userId: string,
    hashes: string[],
    preferSingleKey = false,
  ): Promise<void> {
    if (hashes.length === 0) return
    // Register a shared gate per hash synchronously before awaiting R2.delete so concurrent
    // checkAssetQuota / recordAsset / missingAssets serialize behind all overlapping deletions.
    let resolveGate!: () => void
    const gate = new Promise<void>((resolve) => {
      resolveGate = resolve
    })
    const uniqueHashes = [...new Set(hashes)]
    for (const hash of uniqueHashes) {
      let set = this.pendingR2Deletes.get(hash)
      if (!set) {
        set = new Set()
        this.pendingR2Deletes.set(hash, set)
      }
      set.add(gate)
    }
    try {
      const r2Keys = uniqueHashes.map((hash) => assetR2Key(userId, hash))
      if (preferSingleKey && r2Keys.length === 1) {
        await this.env.ASSETS.delete(r2Keys[0])
      } else {
        await this.env.ASSETS.delete(r2Keys)
      }
    } finally {
      for (const hash of uniqueHashes) {
        const set = this.pendingR2Deletes.get(hash)
        if (set) {
          set.delete(gate)
          if (set.size === 0) {
            this.pendingR2Deletes.delete(hash)
          }
        }
      }
      resolveGate()
    }
  }

  private async scheduleAlarmIfSooner(targetMs: number): Promise<void> {
    const existing = await this.ctx.storage.getAlarm()
    if (existing !== null && existing <= targetMs) {
      return
    }
    await this.ctx.storage.setAlarm(targetMs)
  }

  private async scheduleImmediateCompactionAlarm(gen: number): Promise<void> {
    try {
      await this.scheduleAlarmIfSooner(Date.now() + COMPACTION_ALARM_DELAY_MS)
    } catch (err) {
      if (this.generation === gen && this.schemaReady) {
        this.setMeta('compaction_scheduled', '0')
      }
      console.error('[sync-server] failed to schedule compaction alarm:', err)
    }
  }

  private async scheduleDeferredPruneAlarm(targetMs: number): Promise<void> {
    try {
      await this.scheduleAlarmIfSooner(targetMs)
    } catch (err) {
      console.error('[sync-server] failed to schedule deferred prune alarm:', err)
    }
  }

  private computePrunePlan(
    snapshotSeq: number,
    currentLatestSeq: number,
    nowMs: number,
    retainTailOps: number,
    retainTailDays: number,
  ): { pruneSeq: number; hasPrunableRows: boolean; nextPruneAlarmMs: number | null } {
    const maxPruneByCount = Math.min(snapshotSeq, currentLatestSeq - retainTailOps)
    let maxPruneByAge = snapshotSeq
    let nextPruneAlarmMs: number | null = null
    if (retainTailDays > 0 && maxPruneByCount > 0) {
      const retainTailMs = retainTailDays * MS_PER_DAY
      const ageCutoffMs = nowMs - retainTailMs
      const firstRecent = this.ctx.storage.sql
        .exec<{ first_seq: number | null }>(
          'SELECT MIN(seq) AS first_seq FROM ops WHERE created_at >= ?',
          ageCutoffMs,
        )
        .one()
      if (firstRecent.first_seq !== null) {
        maxPruneByAge = firstRecent.first_seq - 1
        if (maxPruneByCount > maxPruneByAge) {
          const blockingRow = this.ctx.storage.sql
            .exec<{ created_at: number }>(
              'SELECT created_at FROM ops WHERE seq = ?',
              firstRecent.first_seq,
            )
            .toArray()
          if (blockingRow.length > 0) {
            nextPruneAlarmMs = Math.max(
              nowMs + COMPACTION_ALARM_DELAY_MS,
              blockingRow[0].created_at + retainTailMs + 1,
            )
          }
        }
      }
    }
    const pruneSeq = Math.min(maxPruneByCount, maxPruneByAge)
    let hasPrunableRows = false
    if (pruneSeq > 0) {
      const found = this.ctx.storage.sql
        .exec<{ seq: number }>('SELECT seq FROM ops WHERE seq <= ? LIMIT 1', pruneSeq)
        .toArray()
      hasPrunableRows = found.length > 0
    }
    return { pruneSeq, hasPrunableRows, nextPruneAlarmMs }
  }

  private pruneCompactedOpsToTarget(
    snapshotSeq: number,
    targetBytes: number,
  ): { opBytes: number; nextMinRetainedSeq: number; pruned: boolean } {
    let currentOpBytes = this.readOpStorageBytes()
    let nextMinRetainedSeq = this.getMetaInt('min_retained_seq', 0)
    if (snapshotSeq <= 0 || currentOpBytes <= targetBytes) {
      return { opBytes: currentOpBytes, nextMinRetainedSeq, pruned: false }
    }
    const cursor = this.ctx.storage.sql.exec<{ seq: number; row_bytes: number }>(
      `SELECT seq, (${OP_ROW_BYTES_SQL}) AS row_bytes FROM ops WHERE seq <= ? ORDER BY seq ASC`,
      snapshotSeq,
    )
    let freed = 0
    let cutoffSeq = 0
    for (const row of cursor) {
      freed += row.row_bytes
      cutoffSeq = row.seq
      if (currentOpBytes - freed <= targetBytes) {
        break
      }
    }
    if (cutoffSeq <= 0) {
      return { opBytes: currentOpBytes, nextMinRetainedSeq, pruned: false }
    }
    this.ctx.storage.sql.exec('DELETE FROM ops WHERE seq <= ?', cutoffSeq)
    currentOpBytes = Math.max(0, currentOpBytes - freed)
    this.setMeta('op_storage_bytes', String(currentOpBytes))
    if (cutoffSeq > nextMinRetainedSeq) {
      nextMinRetainedSeq = cutoffSeq
      this.setMeta('min_retained_seq', String(nextMinRetainedSeq))
    }
    return { opBytes: currentOpBytes, nextMinRetainedSeq, pruned: true }
  }

  private applyOpPruning(
    snapshotSeq: number,
    currentLatestSeq: number,
    nowMs: number,
    retainTailOps: number,
    retainTailDays: number,
    maxDoStorageBytes: number,
  ): { nextMinRetainedSeq: number; nextPruneAlarmMs: number | null } {
    let nextMinRetainedSeq = this.getMetaInt('min_retained_seq', 0)
    const plan = this.computePrunePlan(
      snapshotSeq,
      currentLatestSeq,
      nowMs,
      retainTailOps,
      retainTailDays,
    )
    let nextPruneAlarmMs = plan.nextPruneAlarmMs
    if (plan.pruneSeq > 0) {
      if (plan.hasPrunableRows) {
        const currentOpBytes = this.readOpStorageBytes()
        const freedRow = this.ctx.storage.sql
          .exec<{ freed: number }>(
            `SELECT COALESCE(SUM(${OP_ROW_BYTES_SQL}), 0) AS freed FROM ops WHERE seq <= ?`,
            plan.pruneSeq,
          )
          .one()
        this.ctx.storage.sql.exec('DELETE FROM ops WHERE seq <= ?', plan.pruneSeq)
        this.setMeta('op_storage_bytes', String(Math.max(0, currentOpBytes - freedRow.freed)))
      }
      if (plan.pruneSeq > nextMinRetainedSeq) {
        nextMinRetainedSeq = plan.pruneSeq
        this.setMeta('min_retained_seq', String(nextMinRetainedSeq))
      }
    }

    // RETAIN_TAIL_OPS and RETAIN_TAIL_DAYS are convenience optimizations for incremental sync.
    // Once DO SQLite op storage crosses the high-water threshold (80% of MAX_DO_STORAGE_BYTES),
    // reclaim oldest already-compacted ops (seq <= snapshotSeq) down to 50% headroom so accounts
    // with heavy recent activity can never deadlock on 413 storage_quota_exceeded for 30 days.
    const highWaterBytes = Math.max(
      1,
      Math.floor(
        (maxDoStorageBytes * PRUNE_PRESSURE_HIGH_WATER_NUM) / PRUNE_PRESSURE_HIGH_WATER_DEN,
      ),
    )
    if (this.readOpStorageBytes() > highWaterBytes) {
      const targetBytes = Math.max(
        0,
        Math.floor((maxDoStorageBytes * PRUNE_PRESSURE_TARGET_NUM) / PRUNE_PRESSURE_TARGET_DEN),
      )
      const pressure = this.pruneCompactedOpsToTarget(snapshotSeq, targetBytes)
      if (pressure.pruned) {
        nextMinRetainedSeq = pressure.nextMinRetainedSeq
        nextPruneAlarmMs = this.computePrunePlan(
          snapshotSeq,
          currentLatestSeq,
          nowMs,
          retainTailOps,
          retainTailDays,
        ).nextPruneAlarmMs
      }
    }

    return { nextMinRetainedSeq, nextPruneAlarmMs }
  }

  private readTotalAssetBytes(): number {
    const usageRow = this.ctx.storage.sql
      .exec<{ total_bytes: number }>('SELECT total_bytes FROM asset_usage WHERE id = 1')
      .toArray()
    if (usageRow.length > 0) {
      return usageRow[0].total_bytes
    }
    // Lazy one-time backfill for new or legacy DOs created before asset_usage existed.
    const sumRow = this.ctx.storage.sql
      .exec<{ total: number }>('SELECT COALESCE(SUM(size_bytes), 0) AS total FROM assets')
      .one()
    this.ctx.storage.sql.exec(
      'INSERT OR REPLACE INTO asset_usage (id, total_bytes) VALUES (1, ?)',
      sumRow.total,
    )
    return sumRow.total
  }

  private readWsInfo(ws: WebSocket): {
    ws: WebSocket
    deviceId: string | undefined
    familyId: string | undefined
    connectedAt: number
    connSeq: number
  } {
    let attachment: WsAttachment | null = null
    try {
      attachment = ws.deserializeAttachment() as WsAttachment | null
    } catch {
      attachment = null
    }
    let deviceId = attachment?.deviceId
    if (!deviceId) {
      const tags = this.ctx.getTags(ws)
      deviceId = tags[0]
    }
    const familyId =
      typeof attachment?.familyId === 'string' && attachment.familyId.length > 0
        ? attachment.familyId
        : undefined
    return {
      ws,
      deviceId,
      familyId,
      connectedAt: typeof attachment?.connectedAt === 'number' ? attachment.connectedAt : 0,
      connSeq: typeof attachment?.connSeq === 'number' ? attachment.connSeq : 0,
    }
  }

  private broadcastPoke(senderDeviceId: string, latestSeq: number): void {
    const sockets = this.ctx.getWebSockets()
    if (sockets.length === 0) return
    const message: PokeMessage = { type: 'poke', latestSeq }
    const payload = JSON.stringify(message)
    for (const ws of sockets) {
      if (!this.isSocketOpen(ws)) continue
      const targetDeviceId = this.readWsInfo(ws).deviceId
      if (targetDeviceId === senderDeviceId) continue
      try {
        ws.send(payload)
      } catch {
        this.closeSocketSafely(ws, 1011, 'poke send failed')
      }
    }
  }

  async closeWebSockets(reason = 'session_revoked', familyId?: string): Promise<number> {
    const closeCode =
      reason === 'account_deleted' ? WS_CLOSE_ACCOUNT_DELETED : WS_CLOSE_SESSION_REVOKED
    const targetFamilyId =
      typeof familyId === 'string' && familyId.trim().length > 0 ? familyId.trim() : undefined
    const sockets = this.ctx.getWebSockets()
    let closed = 0
    for (const ws of sockets) {
      if (targetFamilyId !== undefined) {
        const socketFamilyId = this.readWsInfo(ws).familyId
        // Close matching family sockets AND legacy pre-PR sockets lacking a familyId.
        if (socketFamilyId !== undefined && socketFamilyId !== targetFamilyId) {
          continue
        }
      }
      if (this.closeSocketSafely(ws, closeCode, reason)) {
        closed += 1
      }
    }
    return closed
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response(JSON.stringify({ error: 'upgrade_required' }), {
        status: 426,
        headers: { 'Content-Type': 'application/json', Upgrade: 'websocket' },
      })
    }
    const deviceId = request.headers.get('X-Rem-Device-Id')?.trim() ?? ''
    if (deviceId.length === 0 || deviceId.length > MAX_DEVICE_ID_LENGTH) {
      return new Response(JSON.stringify({ error: 'invalid_device_id' }), {
        status: 400,
        headers: { 'Content-Type': 'application/json' },
      })
    }
    const userId = request.headers.get('X-Rem-User-Id')?.trim()
    if (userId) {
      this.ensureSchema()
      this.persistUserId(userId)
    }

    const maxWsConnections = parsePositiveInt(
      this.env.MAX_WS_CONNECTIONS,
      DEFAULT_MAX_WS_CONNECTIONS,
    )
    const perDeviceCap = Math.min(MAX_WS_PER_DEVICE, maxWsConnections)
    const existing = this.ctx
      .getWebSockets()
      .filter((ws) => this.isSocketOpen(ws))
      .map((ws) => this.readWsInfo(ws))
      .sort((a, b) => a.connectedAt - b.connectedAt || a.connSeq - b.connSeq)

    const evicted = new Set<WebSocket>()
    const sameDevice = existing.filter((entry) => entry.deviceId === deviceId)
    while (sameDevice.length >= perDeviceCap) {
      const oldest = sameDevice.shift()!
      evicted.add(oldest.ws)
      this.closeSocketSafely(oldest.ws, WS_CLOSE_CONNECTION_LIMIT, 'connection_limit')
    }

    const remaining = existing.filter((entry) => !evicted.has(entry.ws))
    while (remaining.length >= maxWsConnections) {
      const oldest = remaining.shift()!
      this.closeSocketSafely(oldest.ws, WS_CLOSE_CONNECTION_LIMIT, 'connection_limit')
    }

    const rawFamilyId = request.headers.get('X-Rem-Family-Id')?.trim()
    const familyId =
      rawFamilyId && rawFamilyId.length > 0 && rawFamilyId.length <= MAX_FAMILY_ID_LENGTH
        ? rawFamilyId
        : undefined
    const pair = new WebSocketPair()
    const [client, server] = Object.values(pair)
    this.ctx.acceptWebSocket(server, [deviceId])
    server.serializeAttachment({
      deviceId,
      ...(familyId ? { familyId } : {}),
      connectedAt: Date.now(),
      connSeq: ++this.nextWsSeq,
    } satisfies WsAttachment)

    return new Response(null, {
      status: 101,
      webSocket: client,
    })
  }

  async webSocketMessage(_ws: WebSocket, _message: string | ArrayBuffer): Promise<void> {
    // Keepalive "ping" -> "pong" is handled via setWebSocketAutoResponse without waking the DO.
    // Ignore any other client messages safely.
  }

  async webSocketClose(
    ws: WebSocket,
    code: number,
    reason: string,
    _wasClean: boolean,
  ): Promise<void> {
    try {
      const safeCode = code === 1005 || code === 1006 || code === 1015 ? 1000 : code
      ws.close(safeCode, reason)
    } catch {
      // Socket already closed.
    }
  }

  async webSocketError(ws: WebSocket, _error: unknown): Promise<void> {
    try {
      ws.close(1011, 'websocket error')
    } catch {
      // Socket already closed.
    }
  }

  private async withCompactionLock<T>(fn: () => Promise<T>): Promise<T> {
    while (this.compactionInFlight) {
      try {
        await this.compactionInFlight
      } catch {
        // Prior compaction threw; proceed to acquire lock.
      }
    }
    let release!: () => void
    const lock = new Promise<void>((resolve) => {
      release = resolve
    })
    this.compactionInFlight = lock
    try {
      return await fn()
    } finally {
      if (this.compactionInFlight === lock) {
        this.compactionInFlight = null
      }
      release()
    }
  }

  async getBootstrapInfo(): Promise<BootstrapInfo | null> {
    this.ensureSchema()
    const snapshotR2Key = this.getMeta('snapshot_r2_key')
    const snapshotSeq = this.getMetaInt('snapshot_seq', 0)
    if (!snapshotR2Key || snapshotSeq <= 0) {
      return null
    }
    return { snapshotSeq, snapshotR2Key }
  }

  /**
   * Self-heal a missing R2 snapshot object when full op history is still present in DO SQLite
   * (`min_retained_seq === 0`). Accepts either `(expectedSnapshotR2Key?)` or
   * `(userId?, expectedSnapshotR2Key?)`. When `expectedSnapshotR2Key` is supplied and the current
   * `snapshot_r2_key` has already advanced, skips clobbering and returns the current metadata.
   */
  async rebuildMissingSnapshot(
    expectedSnapshotR2KeyOrUserId?: string,
    expectedSnapshotR2Key?: string,
  ): Promise<BootstrapInfo | null> {
    let userId: string | undefined
    let expectedKey: string | undefined
    if (expectedSnapshotR2Key !== undefined) {
      userId = expectedSnapshotR2KeyOrUserId
      expectedKey = expectedSnapshotR2Key
    } else if (
      expectedSnapshotR2KeyOrUserId &&
      expectedSnapshotR2KeyOrUserId.includes('/snapshots/')
    ) {
      expectedKey = expectedSnapshotR2KeyOrUserId
      const match = /^users\/([^/]+)\/snapshots\//.exec(expectedSnapshotR2KeyOrUserId)
      if (match) {
        userId = match[1]
      }
    } else {
      userId = expectedSnapshotR2KeyOrUserId
    }

    return this.withCompactionLock(async () => {
      this.ensureSchema()
      const gen = this.generation
      this.persistUserId(userId)

      const currentKey = this.getMeta('snapshot_r2_key')
      const currentSeq = this.getMetaInt('snapshot_seq', 0)
      if (expectedKey && currentKey !== expectedKey) {
        return currentKey && currentSeq > 0
          ? { snapshotSeq: currentSeq, snapshotR2Key: currentKey }
          : null
      }

      if (currentKey && currentSeq > 0 && typeof this.env.ASSETS.head === 'function') {
        const existingObj = await this.env.ASSETS.head(currentKey)
        if (this.generation !== gen || !this.schemaReady) {
          return null
        }
        if (existingObj !== null) {
          return { snapshotSeq: currentSeq, snapshotR2Key: currentKey }
        }
      }

      const minRetainedSeq = this.getMetaInt('min_retained_seq', 0)
      if (minRetainedSeq > 0) {
        return null
      }
      // Keep existing snapshot metadata and min_asset_safe_seq intact until the rebuilt
      // snapshot is durably written to R2.
      const result = await this.runCompactionLocked(Date.now(), { forceFullRebuild: true })
      if (!result.compacted || result.snapshotSeq <= 0) {
        return null
      }
      return this.getBootstrapInfo()
    })
  }

  async sync(req: SyncRequest, userId?: string): Promise<SyncRpcResult> {
    if (!req || typeof req !== 'object' || Array.isArray(req)) {
      return validationFailure('invalid sync request body')
    }
    if (
      typeof req.deviceId !== 'string' ||
      req.deviceId.trim().length === 0 ||
      req.deviceId.length > MAX_DEVICE_ID_LENGTH
    ) {
      return validationFailure('invalid deviceId')
    }
    if (!Number.isSafeInteger(req.sinceSeq) || req.sinceSeq < 0) {
      return validationFailure('invalid sinceSeq')
    }
    if (!Array.isArray(req.ops) || req.ops.length > MAX_PUSH_BATCH) {
      return validationFailure(`ops batch must contain at most ${MAX_PUSH_BATCH} entries`)
    }
    const rawLimit = req.limit ?? DEFAULT_SYNC_LIMIT
    if (!Number.isSafeInteger(rawLimit) || rawLimit < 1) {
      return validationFailure('invalid limit')
    }
    const limit = Math.min(rawLimit, MAX_SYNC_LIMIT)

    const now = Date.now()
    const maxClockDriftMs = parseNonNegativeInt(
      this.env.MAX_CLOCK_DRIFT_MS,
      DEFAULT_MAX_CLOCK_DRIFT_MS,
    )

    const preparedOps: Array<{
      opId: string
      payloadJson: string
      storageBytes: number
      isDelete: boolean
    }> = []
    let totalBatchBytes = 0

    for (const op of req.ops) {
      if (!op || typeof op !== 'object' || Array.isArray(op)) {
        return validationFailure('invalid op entry')
      }
      if (typeof op.opId !== 'string' || op.opId.trim().length === 0 || op.opId.length > 128) {
        return validationFailure('invalid opId')
      }
      if (!op.payload || typeof op.payload !== 'object' || Array.isArray(op.payload)) {
        return validationFailure('invalid op payload')
      }
      if (
        typeof op.payload.type !== 'string' ||
        op.payload.type.trim().length === 0 ||
        op.payload.type.length > 64
      ) {
        return validationFailure('op payload must include valid string type')
      }
      if (typeof op.payload.hlc !== 'string' || !HLC_RE.test(op.payload.hlc)) {
        return validationFailure('op payload must include canonical hlc')
      }
      const wallMs = Number.parseInt(op.payload.hlc.slice(0, 13), 10)
      if (!Number.isSafeInteger(wallMs) || wallMs > now + maxClockDriftMs) {
        return validationFailure(
          `hlc_clock_drift: op hlc wall_ms ${wallMs} exceeds allowed future drift`,
        )
      }
      let payloadJson: string
      try {
        payloadJson = JSON.stringify(op.payload)
      } catch {
        return validationFailure('op payload is not serializable')
      }
      const opBytes = TEXT_ENCODER.encode(payloadJson).byteLength
      if (opBytes > MAX_OP_PAYLOAD_BYTES) {
        return validationFailure(`op payload exceeds maximum size of ${MAX_OP_PAYLOAD_BYTES} bytes`)
      }
      totalBatchBytes += opBytes
      if (totalBatchBytes > MAX_BATCH_PAYLOAD_BYTES) {
        return validationFailure(
          `ops batch exceeds maximum serialized size of ${MAX_BATCH_PAYLOAD_BYTES} bytes`,
        )
      }
      preparedOps.push({
        opId: op.opId,
        payloadJson,
        storageBytes: computeOpStorageBytes(opBytes, op.opId, req.deviceId),
        isDelete: isDeleteOpType(op.payload.type),
      })
    }

    // Validate every incoming op against the Rust SyncOp schema and bounds before touching SQLite
    // so malformed ops or out-of-bounds DeckSettings/FsrsState can never poison compaction.
    if (preparedOps.length > 0) {
      const opsArrayJson = '[' + preparedOps.map((op) => op.payloadJson).join(',') + ']'
      try {
        validateOpsChunkJson(opsArrayJson)
      } catch (err) {
        const detail = err instanceof Error ? err.message : String(err)
        return validationFailure(`invalid_op_payload: ${detail}`)
      }
    }

    this.ensureSchema()
    const compactAfterOps = parsePositiveInt(this.env.COMPACT_AFTER_OPS, DEFAULT_COMPACT_AFTER_OPS)
    const maxDoStorageBytes = parsePositiveInt(
      this.env.MAX_DO_STORAGE_BYTES,
      DEFAULT_MAX_DO_STORAGE_BYTES,
    )
    const enableOpPruning = this.env.ENABLE_OP_PRUNING === 'true'
    const retainTailOps = parseNonNegativeInt(this.env.RETAIN_TAIL_OPS, DEFAULT_RETAIN_TAIL_OPS)
    const retainTailDays = parseNonNegativeInt(this.env.RETAIN_TAIL_DAYS, DEFAULT_RETAIN_TAIL_DAYS)

    const txResult = this.ctx.storage.transactionSync(():
      | {
          quotaExceeded: true
          shouldScheduleCompaction: boolean
          nextPruneAlarmMs: number | null
        }
      | {
          quotaExceeded: false
          response: SyncResponse
          insertedCount: number
          shouldScheduleCompaction: boolean
        } => {
      this.persistUserId(userId)

      const seenInBatch = new Set<string>()
      const newOps: Array<{
        opId: string
        payloadJson: string
        storageBytes: number
        isDelete: boolean
      }> = []
      let incomingNewBytes = 0

      for (const op of preparedOps) {
        if (seenInBatch.has(op.opId)) continue
        seenInBatch.add(op.opId)
        // Check existence before INSERT so retried opIds never burn AUTOINCREMENT seq values.
        const existing = this.ctx.storage.sql
          .exec<{ op_id: string }>('SELECT op_id FROM ops WHERE op_id = ?', op.opId)
          .toArray()
        if (existing.length === 0) {
          newOps.push(op)
          incomingNewBytes += op.storageBytes
        }
      }

      let currentOpBytes = this.readOpStorageBytes()
      const snapshotSeq = this.getMetaInt('snapshot_seq', 0)
      const snapshotR2Key = this.getMeta('snapshot_r2_key')
      const prevUncompactedBytes =
        incomingNewBytes > 0 ? this.readUncompactedOpBytes(snapshotSeq) : 0
      const allNewDeletes = newOps.length > 0 && newOps.every((op) => op.isDelete)
      const effectiveMaxDoStorageBytes = allNewDeletes
        ? maxDoStorageBytes + DELETE_OP_QUOTA_HEADROOM_BYTES
        : maxDoStorageBytes
      if (
        incomingNewBytes > 0 &&
        currentOpBytes + incomingNewBytes > effectiveMaxDoStorageBytes &&
        enableOpPruning &&
        snapshotSeq > 0 &&
        snapshotR2Key &&
        prevUncompactedBytes + incomingNewBytes <= effectiveMaxDoStorageBytes
      ) {
        // Reclaim already-compacted ops synchronously when doing so immediately unblocks the push.
        const targetBytes = Math.min(
          Math.floor((maxDoStorageBytes * PRUNE_PRESSURE_TARGET_NUM) / PRUNE_PRESSURE_TARGET_DEN),
          Math.max(0, effectiveMaxDoStorageBytes - incomingNewBytes),
        )
        const pressure = this.pruneCompactedOpsToTarget(snapshotSeq, targetBytes)
        currentOpBytes = pressure.opBytes
      }
      if (incomingNewBytes > 0 && currentOpBytes + incomingNewBytes > effectiveMaxDoStorageBytes) {
        let shouldScheduleCompaction = false
        let nextPruneAlarmMs: number | null = null
        if (this.getMeta('user_id') !== null) {
          const latestSeqForQuota = this.readLatestSeq()
          const prunePlan =
            enableOpPruning && snapshotSeq > 0
              ? this.computePrunePlan(
                  snapshotSeq,
                  latestSeqForQuota,
                  now,
                  retainTailOps,
                  retainTailDays,
                )
              : null
          const canActNow =
            latestSeqForQuota > snapshotSeq || (prunePlan !== null && prunePlan.hasPrunableRows)
          if (canActNow) {
            // Re-arm unconditionally under quota pressure (scheduleAlarmIfSooner is idempotent)
            // so a stale compaction_scheduled='1' flag can never leave an account wedged.
            this.setMeta('compaction_scheduled', '1')
            shouldScheduleCompaction = true
          } else if (prunePlan?.nextPruneAlarmMs !== null && prunePlan !== null) {
            nextPruneAlarmMs = prunePlan.nextPruneAlarmMs
          }
        }
        return { quotaExceeded: true, shouldScheduleCompaction, nextPruneAlarmMs }
      }

      let latestSeq = this.readLatestSeq()
      const ackedOpIds = preparedOps.map((op) => op.opId)
      let insertedCount = 0

      for (const op of newOps) {
        this.ctx.storage.sql.exec(
          'INSERT INTO ops(op_id, device_id, payload, created_at) VALUES (?, ?, ?, ?)',
          op.opId,
          req.deviceId,
          op.payloadJson,
          now,
        )
        const inserted = this.ctx.storage.sql
          .exec<{ seq: number }>('SELECT last_insert_rowid() AS seq')
          .one()
        if (inserted.seq > latestSeq) {
          latestSeq = inserted.seq
        }
        insertedCount += 1
      }

      const nextUncompactedBytes = prevUncompactedBytes + incomingNewBytes
      if (insertedCount > 0) {
        this.setMeta('latest_seq', String(latestSeq))
        this.setMeta('op_storage_bytes', String(currentOpBytes + incomingNewBytes))
        this.setMeta('uncompacted_op_bytes', String(nextUncompactedBytes))
      }

      const minRetainedSeq = this.getMetaInt('min_retained_seq', 0)
      const minAssetSafeSeq = this.getMetaInt('min_asset_safe_seq', 0)
      const effectiveMinSeq = Math.max(minRetainedSeq, minAssetSafeSeq)
      const bytePressureThreshold = Math.max(1, Math.floor(maxDoStorageBytes / 2))

      let shouldScheduleCompaction = false
      if (
        insertedCount > 0 &&
        this.getMeta('user_id') !== null &&
        this.getMeta('compaction_scheduled') !== '1' &&
        latestSeq > snapshotSeq &&
        (latestSeq - snapshotSeq >= compactAfterOps ||
          nextUncompactedBytes >= bytePressureThreshold)
      ) {
        this.setMeta('compaction_scheduled', '1')
        shouldScheduleCompaction = true
      }

      if (snapshotR2Key && snapshotSeq > 0 && req.sinceSeq < effectiveMinSeq) {
        return {
          quotaExceeded: false,
          insertedCount,
          shouldScheduleCompaction,
          response: {
            latestSeq,
            hasMore: false,
            ackedOpIds,
            ops: [],
            bootstrapRequired: true,
            snapshotSeq,
          },
        }
      }

      // Iterate the SQLite cursor lazily and enforce MAX_PULL_RESPONSE_BYTES so pulling large ops
      // can never OOM the DO or Worker isolate (always returning >= 1 op if rows exist).
      const cursor = this.ctx.storage.sql.exec<{
        seq: number
        op_id: string
        device_id: string
        payload: string
      }>(
        'SELECT seq, op_id, device_id, payload FROM ops WHERE seq > ? AND device_id != ? ORDER BY seq ASC LIMIT ?',
        req.sinceSeq,
        req.deviceId,
        limit + 1,
      )

      const ops: RemoteSyncOp[] = []
      let pullBytes = 0
      let hasMore = false
      for (const row of cursor) {
        if (ops.length >= limit) {
          hasMore = true
          break
        }
        const rowBytes =
          TEXT_ENCODER.encode(row.payload).byteLength +
          row.op_id.length +
          row.device_id.length +
          64
        if (ops.length > 0 && pullBytes + rowBytes > MAX_PULL_RESPONSE_BYTES) {
          hasMore = true
          break
        }
        ops.push({
          seq: row.seq,
          opId: row.op_id,
          deviceId: row.device_id,
          payload: JSON.parse(row.payload) as Record<string, unknown>,
        })
        pullBytes += rowBytes
      }

      return {
        quotaExceeded: false,
        insertedCount,
        shouldScheduleCompaction,
        response: {
          latestSeq,
          hasMore,
          ackedOpIds,
          ops,
        },
      }
    })

    const gen = this.generation
    if (txResult.quotaExceeded) {
      if (txResult.shouldScheduleCompaction) {
        await this.scheduleImmediateCompactionAlarm(gen)
      } else if (txResult.nextPruneAlarmMs !== null) {
        await this.scheduleDeferredPruneAlarm(txResult.nextPruneAlarmMs)
      }
      return validationFailure('storage_quota_exceeded')
    }

    if (txResult.insertedCount > 0) {
      this.broadcastPoke(req.deviceId, txResult.response.latestSeq)
    }

    if (txResult.shouldScheduleCompaction) {
      await this.scheduleImmediateCompactionAlarm(gen)
    }

    return { status: 'ok', response: txResult.response }
  }

  async alarm(): Promise<void> {
    await this.runCompaction(Date.now())
  }

  async runCompaction(nowMs = Date.now()): Promise<{
    compacted: boolean
    snapshotSeq: number
    prunedUpToSeq: number
    deletedAssets: string[]
  }> {
    return this.withCompactionLock(() => this.runCompactionLocked(nowMs))
  }

  private scanTailOpAssetRefs(tailCursor: number, referencedAssets: Set<string>): number {
    let cursor = tailCursor
    while (true) {
      const sqlCursor = this.ctx.storage.sql.exec<{ seq: number; payload: string }>(
        'SELECT seq, payload FROM ops WHERE seq > ? ORDER BY seq ASC LIMIT ?',
        cursor,
        COMPACTION_CHUNK_SIZE,
      )
      let rowCount = 0
      for (const row of sqlCursor) {
        rowCount += 1
        for (const hash of extractAssetRefsFromText(row.payload)) {
          referencedAssets.add(hash)
        }
        cursor = row.seq
      }
      if (rowCount === 0) break
    }
    return cursor
  }

  private async runCompactionLocked(
    nowMs = Date.now(),
    options?: { forceFullRebuild?: boolean },
  ): Promise<{
    compacted: boolean
    snapshotSeq: number
    prunedUpToSeq: number
    deletedAssets: string[]
  }> {
    this.ensureSchema()
    const forceFullRebuild = options?.forceFullRebuild === true
    const gen = this.generation
    const isStale = () => this.generation !== gen || !this.schemaReady
    const abortedResult = {
      compacted: false,
      snapshotSeq: 0,
      prunedUpToSeq: 0,
      deletedAssets: [] as string[],
    }

    try {
      const userId = this.getMeta('user_id')
      const prevSnapshotSeq = this.getMetaInt('snapshot_seq', 0)
      const prevSnapshotKey = this.getMeta('snapshot_r2_key')
      const prevMinRetainedSeq = this.getMetaInt('min_retained_seq', 0)
      const targetSeq = this.readLatestSeq()
      const enableOpPruning = this.env.ENABLE_OP_PRUNING === 'true'
      const retainTailOps = parseNonNegativeInt(this.env.RETAIN_TAIL_OPS, DEFAULT_RETAIN_TAIL_OPS)
      const retainTailDays = parseNonNegativeInt(
        this.env.RETAIN_TAIL_DAYS,
        DEFAULT_RETAIN_TAIL_DAYS,
      )
      const maxDoStorageBytes = parsePositiveInt(
        this.env.MAX_DO_STORAGE_BYTES,
        DEFAULT_MAX_DO_STORAGE_BYTES,
      )

      if (!userId || (forceFullRebuild ? targetSeq <= 0 : targetSeq <= prevSnapshotSeq)) {
        const pruneOnly = this.ctx.storage.transactionSync(() => {
          let nextMinRetainedSeq = prevMinRetainedSeq
          let nextPruneAlarmMs: number | null = null
          if (userId && enableOpPruning && prevSnapshotSeq > 0 && prevSnapshotKey) {
            const pruned = this.applyOpPruning(
              prevSnapshotSeq,
              Math.max(targetSeq, prevSnapshotSeq),
              nowMs,
              retainTailOps,
              retainTailDays,
              maxDoStorageBytes,
            )
            nextMinRetainedSeq = pruned.nextMinRetainedSeq
            nextPruneAlarmMs = pruned.nextPruneAlarmMs
          }
          this.setMeta('compaction_scheduled', '0')
          return { nextMinRetainedSeq, nextPruneAlarmMs }
        })
        if (pruneOnly.nextPruneAlarmMs !== null && !isStale()) {
          await this.scheduleDeferredPruneAlarm(pruneOnly.nextPruneAlarmMs)
          if (isStale()) return abortedResult
        }
        return {
          compacted: false,
          snapshotSeq: prevSnapshotSeq,
          prunedUpToSeq: pruneOnly.nextMinRetainedSeq,
          deletedAssets: [],
        }
      }

      let prevSnapshotJson: string | null = null
      let startSeq = forceFullRebuild ? 0 : prevSnapshotSeq

      if (!forceFullRebuild && prevSnapshotKey && prevSnapshotSeq > 0) {
        const prevObj = await this.env.ASSETS.get(prevSnapshotKey)
        if (isStale()) return abortedResult
        if (prevObj) {
          const maxCompressedSnapshotBytes = this.maxSnapshotDecompressedBytes * 2
          if (typeof prevObj.size === 'number' && prevObj.size > maxCompressedSnapshotBytes) {
            await prevObj.body?.cancel().catch(() => {})
            throw new Error(
              `snapshot exceeds maximum compressed size of ${maxCompressedSnapshotBytes} bytes`,
            )
          }
          let prevBytes: Uint8Array
          if (prevObj.body && typeof prevObj.body.getReader === 'function') {
            try {
              prevBytes = await readReaderWithCap(
                prevObj.body.getReader(),
                maxCompressedSnapshotBytes,
              )
            } catch (err) {
              if (err instanceof BodyTooLargeError) {
                throw new Error(
                  `snapshot exceeds maximum compressed size of ${maxCompressedSnapshotBytes} bytes`,
                )
              }
              throw err
            }
          } else {
            prevBytes = new Uint8Array(await prevObj.arrayBuffer())
            if (prevBytes.byteLength > maxCompressedSnapshotBytes) {
              throw new Error(
                `snapshot exceeds maximum compressed size of ${maxCompressedSnapshotBytes} bytes`,
              )
            }
          }
          if (isStale()) return abortedResult
          prevSnapshotJson = await gunzipBytesToString(prevBytes, this.maxSnapshotDecompressedBytes)
          if (isStale()) return abortedResult
        } else if (prevMinRetainedSeq === 0) {
          // Safe fallback: full op history is still in SQLite, so rebuild from scratch.
          prevSnapshotJson = null
          startSeq = 0
        } else {
          throw new Error(`missing base snapshot in R2: ${prevSnapshotKey}`)
        }
      }

      let snapshotJson: string
      let referencedAssets: Set<string>
      const reducer = createSnapshotReducer(prevSnapshotJson)
      prevSnapshotJson = null
      try {
        let cursorSeq = startSeq
        while (cursorSeq < targetSeq) {
          const sqlCursor = this.ctx.storage.sql.exec<{ seq: number; payload: string }>(
            'SELECT seq, payload FROM ops WHERE seq > ? AND seq <= ? ORDER BY seq ASC LIMIT ?',
            cursorSeq,
            targetSeq,
            COMPACTION_CHUNK_SIZE,
          )
          const chunkParts: string[] = []
          let chunkBytes = 2 // '[]'
          let lastSeqInChunk = cursorSeq
          for (const row of sqlCursor) {
            const entry = `{"seq":${row.seq},"payload":${row.payload}}`
            const entryBytes = TEXT_ENCODER.encode(entry).byteLength + 1
            if (chunkParts.length > 0 && chunkBytes + entryBytes > MAX_COMPACTION_CHUNK_BYTES) {
              break
            }
            chunkParts.push(entry)
            chunkBytes += entryBytes
            lastSeqInChunk = row.seq
          }
          if (chunkParts.length === 0) break
          const chunkJson = '[' + chunkParts.join(',') + ']'
          reducer.push_ops_chunk_json(chunkJson)
          cursorSeq = lastSeqInChunk
        }
        snapshotJson = reducer.finish_json()
        const refs = JSON.parse(reducer.referenced_assets_json()) as string[]
        referencedAssets = new Set(refs)
      } finally {
        reducer.free()
      }

      let snapshotEncoded: Uint8Array | null = TEXT_ENCODER.encode(snapshotJson)
      snapshotJson = ''
      const snapshotUncompressedBytes = snapshotEncoded.byteLength
      if (snapshotUncompressedBytes > this.maxSnapshotDecompressedBytes) {
        snapshotEncoded = null
        throw new Error(
          `compacted snapshot exceeds maximum uncompressed size of ${this.maxSnapshotDecompressedBytes} bytes`,
        )
      }

      const newSnapshotKey = snapshotR2Key(userId, targetSeq)
      const gzippedSnapshot = await gzipBytes(snapshotEncoded)
      snapshotEncoded = null
      if (isStale()) return abortedResult

      await this.env.ASSETS.put(newSnapshotKey, gzippedSnapshot, {
        httpMetadata: {
          contentType: 'application/json',
          contentEncoding: 'gzip',
        },
      })
      if (isStale()) {
        // Account deletion ran while the snapshot upload was in flight — best-effort clean up
        // so we never leave a zombie snapshot in R2.
        await this.env.ASSETS.delete(newSnapshotKey).catch(() => {})
        return abortedResult
      }

      const compactAfterOps = parsePositiveInt(
        this.env.COMPACT_AFTER_OPS,
        DEFAULT_COMPACT_AFTER_OPS,
      )
      const bytePressureThreshold = Math.max(1, Math.floor(maxDoStorageBytes / 2))

      const metaUpdate = this.ctx.storage.transactionSync((): {
        superseded: boolean
        snapshotSeq: number
        prunedUpToSeq: number
        needsReschedule: boolean
        nextPruneAlarmMs: number | null
      } => {
        const currentSnapshotSeq = this.getMetaInt('snapshot_seq', 0)
        if (forceFullRebuild ? targetSeq < currentSnapshotSeq : targetSeq <= currentSnapshotSeq) {
          return {
            superseded: true,
            snapshotSeq: currentSnapshotSeq,
            prunedUpToSeq: this.getMetaInt('min_retained_seq', 0),
            needsReschedule: false,
            nextPruneAlarmMs: null,
          }
        }

        const currentLatestSeq = Math.max(this.readLatestSeq(), targetSeq)
        this.setMeta('latest_seq', String(currentLatestSeq))
        this.setMeta('snapshot_seq', String(targetSeq))
        this.setMeta('snapshot_r2_key', newSnapshotKey)
        this.setMeta('snapshot_bytes', String(snapshotUncompressedBytes))

        const tailUncompacted =
          currentLatestSeq > targetSeq
            ? this.ctx.storage.sql
                .exec<{ total: number }>(
                  `SELECT COALESCE(SUM(${OP_ROW_BYTES_SQL}), 0) AS total FROM ops WHERE seq > ?`,
                  targetSeq,
                )
                .one().total
            : 0
        this.setMeta('uncompacted_op_bytes', String(tailUncompacted))

        let nextMinRetainedSeq = this.getMetaInt('min_retained_seq', 0)
        let nextPruneAlarmMs: number | null = null

        if (enableOpPruning) {
          const pruned = this.applyOpPruning(
            targetSeq,
            currentLatestSeq,
            nowMs,
            retainTailOps,
            retainTailDays,
            maxDoStorageBytes,
          )
          nextMinRetainedSeq = pruned.nextMinRetainedSeq
          nextPruneAlarmMs = pruned.nextPruneAlarmMs
        }

        const needsReschedule =
          currentLatestSeq > targetSeq &&
          (currentLatestSeq - targetSeq >= compactAfterOps ||
            tailUncompacted >= bytePressureThreshold)
        this.setMeta('compaction_scheduled', needsReschedule ? '1' : '0')
        return {
          superseded: false,
          snapshotSeq: targetSeq,
          prunedUpToSeq: nextMinRetainedSeq,
          needsReschedule,
          nextPruneAlarmMs,
        }
      })

      if (metaUpdate.superseded) {
        const activeKey = this.getMeta('snapshot_r2_key')
        if (activeKey !== newSnapshotKey) {
          await this.env.ASSETS.delete(newSnapshotKey).catch(() => {})
        }
        return {
          compacted: false,
          snapshotSeq: metaUpdate.snapshotSeq,
          prunedUpToSeq: metaUpdate.prunedUpToSeq,
          deletedAssets: [],
        }
      }

      if (metaUpdate.needsReschedule) {
        await this.scheduleImmediateCompactionAlarm(gen)
        if (isStale()) return abortedResult
      } else if (metaUpdate.nextPruneAlarmMs !== null) {
        await this.scheduleDeferredPruneAlarm(metaUpdate.nextPruneAlarmMs)
        if (isStale()) return abortedResult
      }

      // Best-effort cleanup of superseded snapshot in R2.
      if (prevSnapshotKey && prevSnapshotKey !== newSnapshotKey) {
        try {
          await this.env.ASSETS.delete(prevSnapshotKey)
        } catch (err) {
          console.error('[sync-server] best-effort delete of old R2 snapshot failed:', err)
        }
        if (isStale()) return abortedResult
      }

      // Slice 5: Grace-period orphan asset GC.
      // Atomically scan tail ops, remove orphan `assets` rows, decrement `asset_usage.total_bytes`,
      // and advance `min_asset_safe_seq` in SQLite *before* awaiting R2 deletes so concurrent
      // `missingAssets()` / `sync()` cannot race against an in-flight R2 deletion.
      const graceDays = parseNonNegativeInt(
        this.env.ASSET_GC_GRACE_DAYS,
        DEFAULT_ASSET_GC_GRACE_DAYS,
      )
      const gcCutoffMs = nowMs - graceDays * MS_PER_DAY
      const reconcileCutoffMs = nowMs - Math.max(graceDays * MS_PER_DAY, MIN_R2_RECONCILE_AGE_MS)
      const retrackCutoffMs = nowMs - MIN_R2_RECONCILE_AGE_MS
      let tailCursor = targetSeq

      const committedOrphans = this.ctx.storage.transactionSync((): string[] => {
        tailCursor = this.scanTailOpAssetRefs(tailCursor, referencedAssets)

        const candidateAssets = this.ctx.storage.sql
          .exec<{ hash: string; size_bytes: number }>(
            'SELECT hash, size_bytes FROM assets WHERE uploaded_at < ?',
            gcCutoffMs,
          )
          .toArray()

        const orphanAssets = candidateAssets.filter((asset) => !referencedAssets.has(asset.hash))
        if (orphanAssets.length === 0) {
          return []
        }

        const currentCount = this.readAssetCount()
        let freedBytes = 0
        const removedHashes: string[] = []
        for (const asset of orphanAssets) {
          this.ctx.storage.sql.exec('DELETE FROM assets WHERE hash = ?', asset.hash)
          freedBytes += asset.size_bytes
          removedHashes.push(asset.hash)
        }
        if (freedBytes > 0) {
          const currentTotal = this.readTotalAssetBytes()
          const nextTotal = Math.max(0, currentTotal - freedBytes)
          this.ctx.storage.sql.exec(
            'UPDATE asset_usage SET total_bytes = ? WHERE id = 1',
            nextTotal,
          )
        }
        this.setMeta('asset_count', String(Math.max(0, currentCount - removedHashes.length)))

        // Historical ops at seq <= targetSeq may still reference the GC'd orphan assets.
        // Advance min_asset_safe_seq so any client catching up from before targetSeq receives
        // bootstrapRequired: true and loads the clean snapshot instead of hitting 404 on R2.
        const prevSafe = this.getMetaInt('min_asset_safe_seq', 0)
        if (targetSeq > prevSafe) {
          this.setMeta('min_asset_safe_seq', String(targetSeq))
        }
        return removedHashes
      })

      const deletedAssets: string[] = []
      if (committedOrphans.length > 0) {
        const R2_DELETE_BATCH = 1000
        for (let i = 0; i < committedOrphans.length; i += R2_DELETE_BATCH) {
          if (isStale()) return abortedResult
          let batch = committedOrphans.slice(i, i + R2_DELETE_BATCH)
          if (i > 0) {
            // Re-check before subsequent batches in case a concurrent PUT re-uploaded or reserved a hash.
            const wallNow = Date.now()
            tailCursor = this.scanTailOpAssetRefs(tailCursor, referencedAssets)
            batch = batch.filter((hash) => {
              if (referencedAssets.has(hash)) return false
              const reuploaded = this.ctx.storage.sql
                .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
                .toArray()
              if (reuploaded.length > 0) return false
              const reserved = this.ctx.storage.sql
                .exec<{ hash: string }>(
                  'SELECT hash FROM asset_reservations WHERE hash = ? AND expires_at > ?',
                  hash,
                  wallNow,
                )
                .toArray()
              return reserved.length === 0
            })
            if (batch.length === 0) continue
          }
          await this.deleteAssetKeysCoordinated(userId, batch)
          deletedAssets.push(...batch)
          if (isStale()) return abortedResult
        }
      }

      // Bounded R2-prefix reconciliation:
      // - Re-track referenced untracked R2 objects into `assets` + `asset_usage` so they cannot live quota-free.
      // - Delete unreferenced untracked R2 objects older than max(GC grace, MIN_R2_RECONCILE_AGE_MS).
      // Persists `r2_reconcile_cursor` in `sync_meta` across compactions so large accounts reconcile all keys.
      if (!isStale() && typeof this.env.ASSETS.list === 'function') {
        try {
          const assetPrefix = `users/${userId}/assets/`
          let r2Cursor = this.getMeta('r2_reconcile_cursor') ?? undefined
          let completedFullSweep = false
          for (let page = 0; page < MAX_R2_RECONCILE_PAGES; page++) {
            if (isStale()) return abortedResult
            const listed = await this.env.ASSETS.list({
              prefix: assetPrefix,
              limit: R2_RECONCILE_PAGE_LIMIT,
              ...(r2Cursor ? { cursor: r2Cursor } : {}),
            })
            if (isStale()) return abortedResult

            if (listed.objects.length > 0) {
              const wallNow = Date.now()
              const untrackedHashes = this.ctx.storage.transactionSync((): string[] => {
                tailCursor = this.scanTailOpAssetRefs(tailCursor, referencedAssets)
                const toDelete: string[] = []
                const seenOnPage = new Set<string>()
                let retrackedBytes = 0
                let retrackedCount = 0

                for (const obj of listed.objects) {
                  if (!obj.key.startsWith(assetPrefix)) continue
                  const hash = obj.key.slice(assetPrefix.length)
                  if (hash.length === 0 || hash.includes('/') || seenOnPage.has(hash)) continue
                  seenOnPage.add(hash)

                  const tracked = this.ctx.storage.sql
                    .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
                    .toArray()
                  if (tracked.length > 0) continue

                  const reserved = this.ctx.storage.sql
                    .exec<{ hash: string }>(
                      'SELECT hash FROM asset_reservations WHERE hash = ? AND expires_at > ?',
                      hash,
                      wallNow,
                    )
                    .toArray()
                  if (reserved.length > 0) continue

                  const uploadedMs =
                    obj.uploaded instanceof Date ? obj.uploaded.getTime() : Number(obj.uploaded)
                  if (referencedAssets.has(hash)) {
                    if (!Number.isFinite(uploadedMs) || uploadedMs < retrackCutoffMs) {
                      const sizeBytes =
                        typeof obj.size === 'number' &&
                        Number.isSafeInteger(obj.size) &&
                        obj.size >= 0
                          ? obj.size
                          : 0
                      const effectiveUploadedMs = Number.isFinite(uploadedMs)
                        ? Math.floor(uploadedMs)
                        : nowMs
                      this.ctx.storage.sql.exec(
                        "INSERT OR IGNORE INTO assets(hash, size_bytes, mime, uploaded_at) VALUES (?, ?, 'application/octet-stream', ?)",
                        hash,
                        sizeBytes,
                        effectiveUploadedMs,
                      )
                      retrackedBytes += sizeBytes
                      retrackedCount += 1
                    }
                    continue
                  }

                  if (!Number.isFinite(uploadedMs) || uploadedMs >= reconcileCutoffMs) continue
                  toDelete.push(hash)
                }

                if (retrackedCount > 0) {
                  const currentTotal = this.readTotalAssetBytes()
                  const currentCount = this.readAssetCount()
                  this.ctx.storage.sql.exec(
                    'UPDATE asset_usage SET total_bytes = ? WHERE id = 1',
                    currentTotal + retrackedBytes,
                  )
                  this.setMeta('asset_count', String(currentCount + retrackedCount))
                }
                return toDelete
              })
              if (untrackedHashes.length > 0) {
                await this.deleteAssetKeysCoordinated(userId, untrackedHashes)
                if (isStale()) return abortedResult
              }
            }

            if (!listed.truncated || !listed.cursor) {
              r2Cursor = undefined
              completedFullSweep = true
              break
            }
            r2Cursor = listed.cursor
          }

          if (!isStale()) {
            if (completedFullSweep || !r2Cursor) {
              this.ctx.storage.sql.exec("DELETE FROM sync_meta WHERE key = 'r2_reconcile_cursor'")
            } else {
              this.setMeta('r2_reconcile_cursor', r2Cursor)
            }
          }
        } catch (err) {
          if (!isStale()) {
            this.ctx.storage.sql.exec("DELETE FROM sync_meta WHERE key = 'r2_reconcile_cursor'")
          }
          console.error('[sync-server] bounded R2 orphan reconciliation failed:', err)
        }

        // Best-effort reconciliation of leaked superseded R2 snapshots older than MIN_R2_RECONCILE_AGE_MS.
        if (!isStale()) {
          try {
            const snapshotPrefix = `users/${userId}/snapshots/`
            const snapshotCutoffMs = nowMs - MIN_R2_RECONCILE_AGE_MS
            let snapCursor = this.getMeta('r2_snapshot_reconcile_cursor') ?? undefined
            let completedSnapshotSweep = false
            for (let page = 0; page < MAX_R2_RECONCILE_PAGES; page++) {
              if (isStale()) return abortedResult
              const listed = await this.env.ASSETS.list({
                prefix: snapshotPrefix,
                limit: R2_RECONCILE_PAGE_LIMIT,
                ...(snapCursor ? { cursor: snapCursor } : {}),
              })
              if (isStale()) return abortedResult

              if (listed.objects.length > 0) {
                const activeSnapshotKey = this.getMeta('snapshot_r2_key')
                const staleSnapshotKeys: string[] = []
                for (const obj of listed.objects) {
                  if (!obj.key.startsWith(snapshotPrefix) || !obj.key.endsWith('.json.gz')) continue
                  if (obj.key === activeSnapshotKey || obj.key === newSnapshotKey) continue
                  const uploadedMs =
                    obj.uploaded instanceof Date ? obj.uploaded.getTime() : Number(obj.uploaded)
                  if (!Number.isFinite(uploadedMs) || uploadedMs >= snapshotCutoffMs) continue
                  staleSnapshotKeys.push(obj.key)
                }
                if (staleSnapshotKeys.length > 0) {
                  await this.env.ASSETS.delete(staleSnapshotKeys)
                  if (isStale()) return abortedResult
                }
              }

              if (!listed.truncated || !listed.cursor) {
                snapCursor = undefined
                completedSnapshotSweep = true
                break
              }
              snapCursor = listed.cursor
            }

            if (!isStale()) {
              if (completedSnapshotSweep || !snapCursor) {
                this.ctx.storage.sql.exec(
                  "DELETE FROM sync_meta WHERE key = 'r2_snapshot_reconcile_cursor'",
                )
              } else {
                this.setMeta('r2_snapshot_reconcile_cursor', snapCursor)
              }
            }
          } catch (err) {
            if (!isStale()) {
              this.ctx.storage.sql.exec(
                "DELETE FROM sync_meta WHERE key = 'r2_snapshot_reconcile_cursor'",
              )
            }
            console.error('[sync-server] bounded R2 snapshot reconciliation failed:', err)
          }
        }
      }

      return {
        compacted: true,
        snapshotSeq: targetSeq,
        prunedUpToSeq: metaUpdate.prunedUpToSeq,
        deletedAssets,
      }
    } catch (err) {
      if (isStale()) return abortedResult
      this.setMeta('compaction_scheduled', '0')
      throw err
    }
  }

  async missingAssets(hashes: string[]): Promise<string[]> {
    const gen = this.generation
    await this.waitForPendingR2Deletes(hashes)
    if (this.generation !== gen) {
      return [...new Set(hashes)]
    }
    this.ensureSchema()
    const now = Date.now()
    return this.ctx.storage.transactionSync(() => {
      const missing: string[] = []
      const seen = new Set<string>()
      for (const hash of hashes) {
        if (seen.has(hash)) continue
        seen.add(hash)
        const row = this.ctx.storage.sql
          .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
          .toArray()
        if (row.length === 0) {
          missing.push(hash)
        } else {
          this.ctx.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', now, hash)
        }
      }
      return missing
    })
  }

  async checkAssetQuota(
    hash: string,
    sizeBytes: number,
    maxQuotaBytes: number,
  ): Promise<QuotaCheckResult> {
    if (
      !Number.isSafeInteger(sizeBytes) ||
      sizeBytes < 0 ||
      !Number.isSafeInteger(maxQuotaBytes) ||
      maxQuotaBytes < 0
    ) {
      throw new Error('invalid asset quota parameters')
    }
    const gen = this.generation
    await this.waitForPendingR2Deletes([hash])
    if (this.generation !== gen) {
      throw new Error('storage reset while checking asset quota')
    }
    this.ensureSchema()
    const now = Date.now()
    return this.ctx.storage.transactionSync(() => {
      const existing = this.ctx.storage.sql
        .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
        .toArray()
      if (existing.length > 0) {
        this.ctx.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', now, hash)
        return { status: 'already_present' }
      }
      this.ctx.storage.sql.exec('DELETE FROM asset_reservations WHERE expires_at <= ?', now)
      const totalBytes = this.readTotalAssetBytes()
      const assetCount = this.readAssetCount()
      const reserved = this.ctx.storage.sql
        .exec<{ reserved_bytes: number; reserved_count: number }>(
          'SELECT COALESCE(SUM(size_bytes), 0) AS reserved_bytes, COUNT(*) AS reserved_count FROM asset_reservations WHERE hash != ?',
          hash,
        )
        .one()
      if (
        sizeBytes > maxQuotaBytes - totalBytes - reserved.reserved_bytes ||
        assetCount + reserved.reserved_count >= this.maxAssetRows
      ) {
        return { status: 'quota_exceeded' }
      }
      this.ctx.storage.sql.exec(
        'INSERT OR REPLACE INTO asset_reservations(hash, size_bytes, expires_at) VALUES (?, ?, ?)',
        hash,
        sizeBytes,
        now + ASSET_RESERVATION_TTL_MS,
      )
      return { status: 'allowed' }
    })
  }

  async recordAsset(
    hash: string,
    sizeBytes: number,
    mime: string,
    maxQuotaBytes: number,
  ): Promise<QuotaCheckResult> {
    if (
      !Number.isSafeInteger(sizeBytes) ||
      sizeBytes < 0 ||
      !Number.isSafeInteger(maxQuotaBytes) ||
      maxQuotaBytes < 0
    ) {
      throw new Error('invalid asset quota parameters')
    }
    const gen = this.generation
    await this.waitForPendingR2Deletes([hash])
    if (this.generation !== gen) {
      throw new Error('storage reset while recording asset')
    }
    this.ensureSchema()
    const now = Date.now()
    return this.ctx.storage.transactionSync(() => {
      this.ctx.storage.sql.exec('DELETE FROM asset_reservations WHERE hash = ?', hash)
      const existing = this.ctx.storage.sql
        .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
        .toArray()
      if (existing.length > 0) {
        this.ctx.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', now, hash)
        return { status: 'already_present' }
      }
      const totalBytes = this.readTotalAssetBytes()
      const assetCount = this.readAssetCount()
      if (sizeBytes > maxQuotaBytes - totalBytes || assetCount >= this.maxAssetRows) {
        return { status: 'quota_exceeded' }
      }
      this.ctx.storage.sql.exec(
        'INSERT INTO assets(hash, size_bytes, mime, uploaded_at) VALUES (?, ?, ?, ?)',
        hash,
        sizeBytes,
        mime,
        now,
      )
      this.ctx.storage.sql.exec(
        'UPDATE asset_usage SET total_bytes = total_bytes + ? WHERE id = 1',
        sizeBytes,
      )
      this.setMeta('asset_count', String(assetCount + 1))
      return { status: 'allowed' }
    })
  }

  async releaseAssetReservation(hash: string): Promise<void> {
    if (!hash || !this.hasTable('asset_reservations')) return
    this.ctx.storage.sql.exec('DELETE FROM asset_reservations WHERE hash = ?', hash)
  }

  async deleteUnrecordedAsset(userId: string, hash: string): Promise<void> {
    if (!userId || !hash) return
    const gen = this.generation
    await this.waitForPendingR2Deletes([hash])
    if (this.generation !== gen) return
    const hasMeta = this.hasTable('sync_meta')
    if (hasMeta) {
      const storedUserId = this.getMeta('user_id')
      if (storedUserId !== null && storedUserId !== userId) {
        return
      }
    }
    const hasAssets = this.hasTable('assets')
    const hasReservations = this.hasTable('asset_reservations')
    if (hasAssets || hasReservations) {
      const now = Date.now()
      const shouldDelete = this.ctx.storage.transactionSync((): boolean => {
        if (hasAssets) {
          const tracked = this.ctx.storage.sql
            .exec<{ hash: string }>('SELECT hash FROM assets WHERE hash = ?', hash)
            .toArray()
          if (tracked.length > 0) return false
        }
        if (hasReservations) {
          const reserved = this.ctx.storage.sql
            .exec<{ hash: string }>(
              'SELECT hash FROM asset_reservations WHERE hash = ? AND expires_at > ?',
              hash,
              now,
            )
            .toArray()
          if (reserved.length > 0) return false
        }
        return true
      })
      if (!shouldDelete) return
    }
    await this.deleteAssetKeysCoordinated(userId, [hash], true)
  }

  async touchAsset(hash: string): Promise<void> {
    if (!hash) return
    const gen = this.generation
    await this.waitForPendingR2Deletes([hash])
    if (this.generation !== gen || !this.hasTable('assets')) return
    this.ctx.storage.sql.exec('UPDATE assets SET uploaded_at = ? WHERE hash = ?', Date.now(), hash)
  }

  /**
   * Remove a stale asset row from DO SQLite only after confirming:
   *  1. The row was uploaded before `(min(notFoundBeforeMs, Date.now()) ?? Date.now()) - 60_000`
   *     (so concurrent GET/PUT races or future timestamps can never wipe a fresh asset's quota), AND
   *  2. `userId` matches the DO's stored `user_id` metadata when populated, AND
   *  3. `R2.head(r2Key) === null`, AND
   *  4. `uploaded_at` is still older than the cutoff after awaiting `R2.head`.
   */
  async forgetAsset(userId: string, hash: string, notFoundBeforeMs?: number): Promise<void> {
    if (!userId || !hash) return
    const gen = this.generation
    await this.waitForPendingR2Deletes([hash])
    if (this.generation !== gen || !this.hasTable('assets')) return
    this.ensureSchema()
    const storedUserId = this.getMeta('user_id')
    if (storedUserId !== null && storedUserId !== userId) {
      return
    }
    const now = Date.now()
    const referenceMs =
      typeof notFoundBeforeMs === 'number' && Number.isFinite(notFoundBeforeMs)
        ? Math.min(notFoundBeforeMs, now)
        : now
    const staleCutoffMs = referenceMs - FORGET_ASSET_GRACE_MS

    const preRow = this.ctx.storage.sql
      .exec<{ size_bytes: number; uploaded_at: number }>(
        'SELECT size_bytes, uploaded_at FROM assets WHERE hash = ?',
        hash,
      )
      .toArray()
    if (preRow.length === 0 || preRow[0].uploaded_at >= staleCutoffMs) {
      return
    }

    if (typeof this.env.ASSETS.head !== 'function') {
      return
    }
    const headObj = await this.env.ASSETS.head(assetR2Key(userId, hash))
    if (headObj !== null) {
      return
    }
    if (this.generation !== gen || !this.schemaReady) {
      return
    }

    this.ctx.storage.transactionSync(() => {
      const existing = this.ctx.storage.sql
        .exec<{ size_bytes: number; uploaded_at: number }>(
          'SELECT size_bytes, uploaded_at FROM assets WHERE hash = ?',
          hash,
        )
        .toArray()
      if (existing.length === 0 || existing[0].uploaded_at >= staleCutoffMs) {
        return
      }
      const currentCount = this.readAssetCount()
      this.ctx.storage.sql.exec('DELETE FROM assets WHERE hash = ?', hash)
      const currentTotal = this.readTotalAssetBytes()
      const nextTotal = Math.max(0, currentTotal - existing[0].size_bytes)
      this.ctx.storage.sql.exec('UPDATE asset_usage SET total_bytes = ? WHERE id = 1', nextTotal)
      this.setMeta('asset_count', String(Math.max(0, currentCount - 1)))
    })
  }

  async deleteAllData(): Promise<void> {
    await this.ctx.blockConcurrencyWhile(async () => {
      this.generation += 1
      await this.closeWebSockets('account_deleted')
      try {
        await this.ctx.storage.deleteAlarm()
        await this.ctx.storage.deleteAll()
      } finally {
        this.schemaReady = false
        this.cachedUserId = null
      }
    })
  }
}
