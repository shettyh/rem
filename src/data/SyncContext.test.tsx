import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { freshStorage } from '../test/seed'
import { StorageProvider } from './StorageContext'
import type { AuthProviders, SignInOutcome, SyncClient, SyncStatus } from './SyncClient'
import {
  FOCUS_SETTLE_DELAY_MS,
  PERIODIC_SYNC_FALLBACK_MS,
  PERIODIC_SYNC_POKE_CONNECTED_MS,
  SyncProvider,
  periodicSyncIntervalMs,
  useSync,
  type SyncContextValue,
} from './SyncContext'

function makeFakeSyncClient(initial: Partial<SyncStatus> = {}) {
  let current: SyncStatus = {
    mode: 'cloud',
    activity: 'idle',
    defaultServerUrl: 'https://rem-sync.shettyh.fyi',
    serverUrl: 'https://rem-sync.shettyh.fyi',
    accountId: 'usr_123',
    email: 'alice@example.com',
    provider: 'google',
    signedIn: true,
    deviceId: 'dev_desktop_1',
    lastSeq: 10,
    pendingOutbox: 0,
    lastSyncedAt: null,
    lastError: null,
    subscriptionRequired: false,
    upgradeUrl: null,
    entitlement: null,
    pokeConnected: false,
    ...initial,
  }

  const statusListeners = new Set<(status: SyncStatus) => void>()
  const remoteListeners = new Set<(appliedOps: number) => void>()
  const syncNowSpy = vi.fn(async () => ({ ...current }))

  const emitStatus = (patch: Partial<SyncStatus>) => {
    current = { ...current, ...patch }
    for (const listener of statusListeners) {
      listener(current)
    }
  }

  const emitRemoteApplied = (appliedOps: number) => {
    for (const listener of remoteListeners) {
      listener(appliedOps)
    }
  }

  const client: SyncClient = {
    supported: true,
    getStatus: vi.fn(async () => ({ ...current })),
    fetchProviders: vi.fn(
      async (): Promise<AuthProviders> => ({
        google: true,
        apple: true,
        devToken: false,
        subscriptionRequired: false,
        upgradeUrl: null,
      }),
    ),
    signInOAuth: vi.fn(async (): Promise<SignInOutcome> => ({
      status: 'connected',
      snapshot: { ...current },
      synced: true,
      syncError: null,
    })),
    signInToken: vi.fn(async (): Promise<SignInOutcome> => ({
      status: 'connected',
      snapshot: { ...current },
      synced: true,
      syncError: null,
    })),
    confirmAccountSwitch: vi.fn(async (): Promise<SignInOutcome> => ({
      status: 'connected',
      snapshot: { ...current },
      synced: true,
      syncError: null,
    })),
    cancelAccountSwitch: vi.fn(async () => {}),
    syncNow: syncNowSpy,
    refreshAccount: vi.fn(async () => ({ ...current })),
    startTrial: vi.fn(async () => ({ ...current })),
    openPolarCheckout: vi.fn(async () => {}),
    openPolarPortal: vi.fn(async () => {}),
    signOut: vi.fn(
      async (): Promise<SyncStatus> => ({
        ...current,
        mode: 'local',
        signedIn: false,
        pokeConnected: false,
      }),
    ),
    deleteAccount: vi.fn(
      async (): Promise<SyncStatus> => ({
        ...current,
        mode: 'local',
        signedIn: false,
        pokeConnected: false,
      }),
    ),
    openExternalUrl: vi.fn(async () => {}),
    subscribeStatus: (listener) => {
      statusListeners.add(listener)
      return () => {
        statusListeners.delete(listener)
      }
    },
    subscribeRemoteApplied: (listener) => {
      remoteListeners.add(listener)
      return () => {
        remoteListeners.delete(listener)
      }
    },
  }

  return { client, syncNowSpy, emitStatus, emitRemoteApplied }
}

describe('SyncContext periodic polling backoff', () => {
  beforeEach(() => {
    vi.useFakeTimers()
  })

  afterEach(() => {
    vi.useRealTimers()
  })

  it('computes 30 min interval when WS poke is connected and 5 min fallback otherwise', () => {
    expect(periodicSyncIntervalMs(false)).toBe(5 * 60_000)
    expect(periodicSyncIntervalMs(true)).toBe(30 * 60_000)
  })

  it('switches periodic sync cadence between 5 min and 30 min based on pokeConnected', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy, emitStatus } = makeFakeSyncClient({ pokeConnected: false })

    render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client}>
          <div />
        </SyncProvider>
      </StorageProvider>,
    )

    // Flush startup getStatus -> refreshAccount -> initial triggerSync.
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    // Disconnected: polls every 5 minutes.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    // WS poke connects: backs off to 30 minutes (no sync after 5 or 25 minutes).
    await act(async () => {
      emitStatus({ pokeConnected: true })
      await Promise.resolve()
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS * 5)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    await act(async () => {
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_POKE_CONNECTED_MS - PERIODIC_SYNC_FALLBACK_MS * 5)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(3)

    // WS poke disconnects: immediately falls back to 5-minute polling.
    await act(async () => {
      emitStatus({ pokeConnected: false })
      await Promise.resolve()
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(4)
  })

  it('pauses automatic periodic and focus sync while needsReauth is true', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy, emitStatus } = makeFakeSyncClient({
      pokeConnected: false,
      needsReauth: true,
      activity: 'error',
      lastError: 'Your cloud session expired. Sign in again to reconnect.',
    })

    render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client}>
          <div />
        </SyncProvider>
      </StorageProvider>,
    )

    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(0)

    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      window.dispatchEvent(new Event('online'))
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS * 2)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(0)
    expect(client.refreshAccount).toHaveBeenCalledTimes(0)

    // Once reconnected (needsReauth cleared), periodic sync resumes normally.
    await act(async () => {
      emitStatus({ needsReauth: false, activity: 'idle', lastError: null })
      await Promise.resolve()
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)
  })

  it('does not trigger a duplicate startup sync when refreshAccount fails with session expired', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy, emitStatus } = makeFakeSyncClient({
      pokeConnected: false,
      needsReauth: false,
      activity: 'idle',
      lastError: null,
    })

    client.refreshAccount = vi.fn(async () => {
      emitStatus({
        needsReauth: true,
        activity: 'error',
        lastError: 'Your cloud session expired. Sign in again to reconnect.',
      })
      throw new Error('Your cloud session expired. Sign in again to reconnect.')
    })

    render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client}>
          <div />
        </SyncProvider>
      </StorageProvider>,
    )

    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })

    expect(client.refreshAccount).toHaveBeenCalledTimes(1)
    expect(syncNowSpy).toHaveBeenCalledTimes(0)
  })
})

describe('SyncContext local writes, wake events, and explicit actions', () => {
  beforeEach(() => {
    vi.useFakeTimers()
  })

  afterEach(() => {
    vi.useRealTimers()
  })

  it('debounces local writes, ignores remote-applied echo, and wakes on online/billing return', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy, emitRemoteApplied } = makeFakeSyncClient({ pokeConnected: true })
    let ctx!: SyncContextValue

    function Capture() {
      ctx = useSync()
      return null
    }

    render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client}>
          <Capture />
        </SyncProvider>
      </StorageProvider>,
    )

    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)
    expect(client.refreshAccount).toHaveBeenCalledTimes(1)

    // Remote-applied storage notification notifies UI subscribers only when appliedOps > 0
    // and must NOT trigger a bounce-back local sync
    const storageSpy = vi.fn()
    const unsubStorage = storage.subscribe(storageSpy)

    await act(async () => {
      emitRemoteApplied(0)
      await Promise.resolve()
    })
    expect(storageSpy).not.toHaveBeenCalled()
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    await act(async () => {
      emitRemoteApplied(3)
      await vi.advanceTimersByTimeAsync(5_000)
    })
    expect(storageSpy).toHaveBeenCalledTimes(1)
    expect(syncNowSpy).toHaveBeenCalledTimes(1)
    unsubStorage()

    // Two rapid local mutations coalesce into one debounced sync after 3s
    await act(async () => {
      await storage.createDeck('A')
      await vi.advanceTimersByTimeAsync(1_000)
      await storage.createDeck('B')
      await vi.advanceTimersByTimeAsync(2_999)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    await act(async () => {
      await vi.advanceTimersByTimeAsync(10)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    // Online event within 30s of last sync is throttled even after the 1.5s settle delay
    await act(async () => {
      window.dispatchEvent(new Event('online'))
      await vi.advanceTimersByTimeAsync(2_000)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    // Once past 30s, online event waits for the full 1.5s settle delay before syncing
    await act(async () => {
      await vi.advanceTimersByTimeAsync(29_000)
      window.dispatchEvent(new Event('online'))
      await vi.advanceTimersByTimeAsync(1_000)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    await act(async () => {
      await vi.advanceTimersByTimeAsync(600)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(3)

    // Returning from Polar checkout bypasses focus throttle and refreshes account once
    await act(async () => {
      await ctx.openPolarCheckout()
      window.dispatchEvent(new Event('focus'))
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(client.refreshAccount).toHaveBeenCalledTimes(2) // startup + billing return
    expect(syncNowSpy).toHaveBeenCalledTimes(4)

    // Subsequent plain focus within throttle does NOT trigger another refresh (flag cleared)
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(client.refreshAccount).toHaveBeenCalledTimes(2)
    expect(syncNowSpy).toHaveBeenCalledTimes(4)
  })

  it('waits for focus settle delay after wake, coalesces rapid focus events, and cancels on needsReauth or unmount', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy, emitStatus } = makeFakeSyncClient({ pokeConnected: true })

    const view = render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client}>
          <div />
        </SyncProvider>
      </StorageProvider>,
    )

    // Flush startup getStatus -> refreshAccount -> initial sync.
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    // Focus just before the 30s throttle expires must NOT schedule a delayed sync.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(29_000)
      window.dispatchEvent(new Event('focus'))
      await vi.advanceTimersByTimeAsync(FOCUS_SETTLE_DELAY_MS + 500)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    // Once past the 30s throttle, focus waits FOCUS_SETTLE_DELAY_MS and coalesces rapid re-focuses.
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      await vi.advanceTimersByTimeAsync(FOCUS_SETTLE_DELAY_MS - 500)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    // Re-focusing resets the settle timer so only one sync runs after the final focus settles.
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      await vi.advanceTimersByTimeAsync(FOCUS_SETTLE_DELAY_MS - 100)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

    await act(async () => {
      await vi.advanceTimersByTimeAsync(200)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    // If needsReauth turns true while a focus settle timer is pending, the callback skips syncing.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(31_000)
      window.dispatchEvent(new Event('focus'))
      await vi.advanceTimersByTimeAsync(500)
      emitStatus({
        needsReauth: true,
        activity: 'error',
        lastError: 'Your cloud session expired. Sign in again to reconnect.',
      })
      await vi.advanceTimersByTimeAsync(FOCUS_SETTLE_DELAY_MS)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)

    // Clear needsReauth, schedule a focus settle timer, then unmount before it fires -> cleaned up.
    await act(async () => {
      emitStatus({ needsReauth: false, activity: 'idle', lastError: null })
      await vi.advanceTimersByTimeAsync(31_000)
      window.dispatchEvent(new Event('focus'))
      await vi.advanceTimersByTimeAsync(500)
    })
    view.unmount()

    await act(async () => {
      await vi.advanceTimersByTimeAsync(FOCUS_SETTLE_DELAY_MS + 500)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(2)
  })

  it('updates status on explicit auth actions, propagates syncNow errors, and guards useSync', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy } = makeFakeSyncClient({
      mode: 'local',
      signedIn: false,
      email: null,
      provider: null,
    })
    const connectedSnapshot: SyncStatus = {
      mode: 'cloud',
      activity: 'idle',
      defaultServerUrl: 'https://rem-sync.shettyh.fyi',
      serverUrl: 'https://sync.example.com',
      accountId: 'usr_456',
      email: 'bob@example.com',
      provider: 'google',
      signedIn: true,
      deviceId: 'dev_desktop_1',
      lastSeq: 12,
      pendingOutbox: 0,
      lastSyncedAt: null,
      lastError: null,
      subscriptionRequired: false,
      upgradeUrl: null,
      entitlement: null,
      pokeConnected: true,
    }
    vi.mocked(client.signInOAuth).mockResolvedValueOnce({
      status: 'connected',
      snapshot: connectedSnapshot,
      synced: true,
      syncError: null,
    })

    let ctx!: SyncContextValue

    function Capture() {
      ctx = useSync()
      return null
    }

    render(
      <StorageProvider storage={storage}>
        <SyncProvider client={client} autoSync={false}>
          <Capture />
        </SyncProvider>
      </StorageProvider>,
    )

    await act(async () => {
      await Promise.resolve()
    })
    expect(ctx.status?.mode).toBe('local')
    expect(ctx.status?.signedIn).toBe(false)

    // Explicit signInOAuth forwards arguments, updates status, and clears busy
    await act(async () => {
      const outcome = await ctx.signInOAuth('https://sync.example.com', 'google')
      expect(outcome.status).toBe('connected')
    })
    expect(client.signInOAuth).toHaveBeenCalledWith('https://sync.example.com', 'google')
    expect(ctx.status?.mode).toBe('cloud')
    expect(ctx.status?.signedIn).toBe(true)
    expect(ctx.status?.email).toBe('bob@example.com')
    expect(ctx.busy).toBe(false)

    // Explicit signOut updates status back to local mode and clears busy
    await act(async () => {
      await ctx.signOut()
    })
    expect(client.signOut).toHaveBeenCalledTimes(1)
    expect(ctx.status?.mode).toBe('local')
    expect(ctx.status?.signedIn).toBe(false)
    expect(ctx.busy).toBe(false)

    // Explicit syncNow refreshes status, clears busy, and rethrows error on failure
    const getStatusCallsBefore = vi.mocked(client.getStatus).mock.calls.length
    syncNowSpy.mockRejectedValueOnce(new Error('network down'))
    await expect(
      act(async () => {
        await ctx.syncNow()
      }),
    ).rejects.toThrow('network down')
    expect(client.getStatus).toHaveBeenCalledTimes(getStatusCallsBefore + 1)
    expect(ctx.busy).toBe(false)

    // Calling useSync outside SyncProvider throws
    function BadConsumer() {
      useSync()
      return null
    }
    expect(() => render(<BadConsumer />)).toThrow('useSync must be used within a SyncProvider')
  })
})
