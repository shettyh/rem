import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { freshStorage } from '../test/seed'
import { StorageProvider } from './StorageContext'
import type { AuthProviders, SignInOutcome, SyncClient, SyncStatus } from './SyncClient'
import {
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
      await vi.advanceTimersByTimeAsync(PERIODIC_SYNC_FALLBACK_MS * 2)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(0)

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

    // Remote-applied storage notification must NOT trigger a bounce-back local sync
    await act(async () => {
      emitRemoteApplied(3)
      await vi.advanceTimersByTimeAsync(5_000)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(1)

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

    // Online event settles for 1.5s; throttled within 30s of last sync, runs once past 30s
    await act(async () => {
      await vi.advanceTimersByTimeAsync(31_000)
      window.dispatchEvent(new Event('online'))
      await vi.advanceTimersByTimeAsync(1_600)
    })
    expect(syncNowSpy).toHaveBeenCalledTimes(3)

    // Returning from Polar checkout bypasses focus throttle and refreshes account
    const refreshSpy = vi.spyOn(client, 'refreshAccount')
    await act(async () => {
      await ctx.openPolarCheckout()
      window.dispatchEvent(new Event('focus'))
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(refreshSpy).toHaveBeenCalledTimes(2) // startup + billing return
  })

  it('handles explicit actions, syncNow error propagation, and useSync provider guard', async () => {
    const storage = freshStorage()
    const { client, syncNowSpy } = makeFakeSyncClient({
      mode: 'local',
      signedIn: false,
      entitlement: {
        state: 'none',
        syncEnabled: false,
        provider: null,
        plan: null,
        expiresAt: null,
        cancelAtPeriodEnd: false,
        canStartTrial: true,
        trialDays: 30,
        priceDisplay: '$5/year',
        canSubscribePolar: true,
        canManageBilling: false,
      },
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

    await act(async () => {
      await ctx.fetchProviders('https://sync.example.com')
      await ctx.signInOAuth('https://sync.example.com', 'google')
      await ctx.signInToken('https://sync.example.com', 'tok')
      await ctx.confirmAccountSwitch()
      await ctx.cancelAccountSwitch()
      await ctx.startTrial()
      await ctx.openPolarPortal()
      await ctx.openExternalUrl('https://rem.app')
      await ctx.signOut()
      await ctx.deleteAccount()
    })
    expect(ctx.status?.mode).toBe('local')

    // Explicit syncNow rethrows error after refreshing status
    syncNowSpy.mockRejectedValueOnce(new Error('network down'))
    await expect(
      act(async () => {
        await ctx.syncNow()
      }),
    ).rejects.toThrow('network down')

    // Calling useSync outside SyncProvider throws
    function BadConsumer() {
      useSync()
      return null
    }
    expect(() => render(<BadConsumer />)).toThrow('useSync must be used within a SyncProvider')
  })
})
