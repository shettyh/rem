import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import { useStorage } from './StorageContext'
import {
  defaultSyncClient,
  type AuthProviders,
  type OAuthProvider,
  type SignInOutcome,
  type SyncClient,
  type SyncStatus,
} from './SyncClient'

const WRITE_DEBOUNCE_MS = 3_000
const FOCUS_SYNC_THROTTLE_MS = 30_000
export const FOCUS_SETTLE_DELAY_MS = 1_500
const ONLINE_SETTLE_DELAY_MS = 1_500
export const PERIODIC_SYNC_FALLBACK_MS = 5 * 60_000
export const PERIODIC_SYNC_POKE_CONNECTED_MS = 30 * 60_000

export function periodicSyncIntervalMs(pokeConnected: boolean): number {
  return pokeConnected ? PERIODIC_SYNC_POKE_CONNECTED_MS : PERIODIC_SYNC_FALLBACK_MS
}

function isSyncPaused(status: SyncStatus | null): boolean {
  if (!status) return false
  if (status.entitlement) return !status.entitlement.syncEnabled
  return status.subscriptionRequired
}

export interface SyncContextValue {
  supported: boolean
  status: SyncStatus | null
  busy: boolean
  refreshStatus: () => Promise<SyncStatus | null>
  refreshAccount: () => Promise<SyncStatus>
  startTrial: () => Promise<SyncStatus>
  openPolarCheckout: () => Promise<void>
  openPolarPortal: () => Promise<void>
  fetchProviders: (serverUrl: string) => Promise<AuthProviders>
  signInOAuth: (serverUrl: string, provider: OAuthProvider) => Promise<SignInOutcome>
  signInToken: (serverUrl: string, token: string) => Promise<SignInOutcome>
  confirmAccountSwitch: () => Promise<SignInOutcome>
  cancelAccountSwitch: () => Promise<void>
  syncNow: () => Promise<SyncStatus | null>
  signOut: () => Promise<SyncStatus>
  deleteAccount: () => Promise<SyncStatus>
  openExternalUrl: (url: string) => Promise<void>
}

const SyncContext = createContext<SyncContextValue | null>(null)

export function SyncProvider({
  children,
  client = defaultSyncClient,
  autoSync = true,
}: {
  children: ReactNode
  client?: SyncClient
  /** Disable background timers in deterministic UI tests when desired. */
  autoSync?: boolean
}) {
  const storage = useStorage()
  const [status, setStatus] = useState<SyncStatus | null>(null)
  const [busy, setBusy] = useState(false)

  const statusRef = useRef<SyncStatus | null>(null)
  const syncingRef = useRef(false)
  const refreshingAccountRef = useRef(false)
  const skipLocalNotifyRef = useRef(false)
  const lastAutoSyncAtRef = useRef(0)
  const lastFocusRefreshAtRef = useRef(0)
  const pendingBillingReturnRef = useRef(false)
  const didStartupSyncRef = useRef(false)

  const updateStatus = useCallback((next: SyncStatus) => {
    statusRef.current = next
    setStatus(next)
  }, [])

  const refreshStatus = useCallback(async () => {
    try {
      const next = await client.getStatus()
      updateStatus(next)
      return next
    } catch {
      return null
    }
  }, [client, updateStatus])

  const triggerSync = useCallback(
    async (silent: boolean) => {
      if (!client.supported || syncingRef.current) return statusRef.current
      if (silent) {
        const current = statusRef.current
        if (!current || current.mode !== 'cloud' || !current.signedIn || current.needsReauth || isSyncPaused(current)) {
          return current
        }
      }
      syncingRef.current = true
      if (!silent) setBusy(true)
      try {
        const next = await client.syncNow()
        updateStatus(next)
        lastAutoSyncAtRef.current = Date.now()
        return next
      } catch (err) {
        await refreshStatus()
        if (!silent) throw err
        return null
      } finally {
        syncingRef.current = false
        if (!silent) setBusy(false)
      }
    },
    [client, refreshStatus, updateStatus],
  )

  useEffect(() => {
    let active = true
    void client.getStatus().then(async (initial) => {
      if (!active) return
      updateStatus(initial)
      if (
        !autoSync ||
        !client.supported ||
        initial.mode !== 'cloud' ||
        !initial.signedIn ||
        initial.needsReauth
      ) {
        return
      }
      if (didStartupSyncRef.current) return
      didStartupSyncRef.current = true

      let current = initial
      try {
        current = await client.refreshAccount()
        if (active) updateStatus(current)
      } catch {
        // Refresh may have emitted a `needsReauth` status event or failed transiently;
        // consult the latest snapshot rather than the stale pre-refresh `initial` object.
        const latest = statusRef.current ?? (await refreshStatus()) ?? initial
        current = latest
      }
      if (active && !isSyncPaused(current) && !current.needsReauth) {
        void triggerSync(true)
      }
    })

    const unsubStatus = client.subscribeStatus((next) => {
      if (active) updateStatus(next)
    })
    const unsubRemote = client.subscribeRemoteApplied((appliedOps) => {
      if (!active || appliedOps <= 0) return
      skipLocalNotifyRef.current = true
      storage.notifyExternalChange?.()
      skipLocalNotifyRef.current = false
    })

    return () => {
      active = false
      unsubStatus()
      unsubRemote()
    }
  }, [autoSync, client, refreshStatus, storage, triggerSync, updateStatus])

  // Debounced sync after local mutations + periodic & focus sync when Cloud sync is active.
  useEffect(() => {
    if (!autoSync || !client.supported) return
    let debounceTimer: number | null = null
    let wakeTimer: number | null = null

    const scheduleLocalSync = () => {
      if (skipLocalNotifyRef.current) return
      const current = statusRef.current
      if (
        !current ||
        current.mode !== 'cloud' ||
        !current.signedIn ||
        current.needsReauth ||
        isSyncPaused(current)
      ) {
        return
      }
      if (debounceTimer !== null) window.clearTimeout(debounceTimer)
      debounceTimer = window.setTimeout(() => {
        debounceTimer = null
        void triggerSync(true)
      }, WRITE_DEBOUNCE_MS)
    }

    const unsubStorage = storage.subscribe(scheduleLocalSync)

    const refreshAccountOnWake = () => {
      if (refreshingAccountRef.current) return
      refreshingAccountRef.current = true
      void client
        .refreshAccount()
        .then((refreshed) => {
          updateStatus(refreshed)
          if (!isSyncPaused(refreshed) && !refreshed.needsReauth) {
            void triggerSync(true)
          }
        })
        .catch(() => {})
        .finally(() => {
          refreshingAccountRef.current = false
        })
    }

    const onWake = () => {
      const current = statusRef.current
      if (!current || current.mode !== 'cloud' || !current.signedIn || current.needsReauth) return
      const now = Date.now()
      if (pendingBillingReturnRef.current) {
        pendingBillingReturnRef.current = false
        lastFocusRefreshAtRef.current = now
        refreshAccountOnWake()
        return
      }
      if (isSyncPaused(current)) {
        if (now - lastFocusRefreshAtRef.current < FOCUS_SYNC_THROTTLE_MS) return
        lastFocusRefreshAtRef.current = now
        refreshAccountOnWake()
        return
      }
      if (now - lastAutoSyncAtRef.current < FOCUS_SYNC_THROTTLE_MS) return
      void triggerSync(true)
    }

    const scheduleWake = (delayMs: number) => {
      // Give the OS network stack a brief moment after wake before firing HTTP calls.
      if (wakeTimer !== null) window.clearTimeout(wakeTimer)
      wakeTimer = window.setTimeout(() => {
        wakeTimer = null
        onWake()
      }, delayMs)
    }

    const onFocus = () => {
      const current = statusRef.current
      if (!current || current.mode !== 'cloud' || !current.signedIn || current.needsReauth) return
      if (pendingBillingReturnRef.current) {
        if (wakeTimer !== null) {
          window.clearTimeout(wakeTimer)
          wakeTimer = null
        }
        onWake()
        return
      }
      const now = Date.now()
      if (isSyncPaused(current)) {
        if (now - lastFocusRefreshAtRef.current < FOCUS_SYNC_THROTTLE_MS) return
      } else if (now - lastAutoSyncAtRef.current < FOCUS_SYNC_THROTTLE_MS) {
        return
      }
      scheduleWake(FOCUS_SETTLE_DELAY_MS)
    }

    const onOnline = () => {
      scheduleWake(ONLINE_SETTLE_DELAY_MS)
    }

    window.addEventListener('focus', onFocus)
    window.addEventListener('online', onOnline)

    return () => {
      unsubStorage()
      if (debounceTimer !== null) window.clearTimeout(debounceTimer)
      if (wakeTimer !== null) window.clearTimeout(wakeTimer)
      window.removeEventListener('focus', onFocus)
      window.removeEventListener('online', onOnline)
    }
  }, [autoSync, client, storage, triggerSync, updateStatus])

  // Periodic fallback sync: 30 min while real-time WS poke channel is connected, 5 min otherwise.
  const pokeConnected = Boolean(status?.pokeConnected)
  useEffect(() => {
    if (!autoSync || !client.supported) return
    const intervalMs = periodicSyncIntervalMs(pokeConnected)
    const interval = window.setInterval(() => {
      const current = statusRef.current
      if (
        !current ||
        current.mode !== 'cloud' ||
        !current.signedIn ||
        current.needsReauth ||
        isSyncPaused(current)
      ) {
        return
      }
      void triggerSync(true)
    }, intervalMs)

    return () => {
      window.clearInterval(interval)
    }
  }, [autoSync, client, pokeConnected, triggerSync])

  const fetchProviders = useCallback(
    (serverUrl: string) => client.fetchProviders(serverUrl),
    [client],
  )

  const refreshAccount = useCallback(async () => {
    setBusy(true)
    try {
      const next = await client.refreshAccount()
      updateStatus(next)
      return next
    } finally {
      setBusy(false)
    }
  }, [client, updateStatus])

  const startTrial = useCallback(async () => {
    setBusy(true)
    try {
      const next = await client.startTrial()
      updateStatus(next)
      return next
    } finally {
      setBusy(false)
    }
  }, [client, updateStatus])

  const openPolarCheckout = useCallback(async () => {
    setBusy(true)
    try {
      await client.openPolarCheckout()
      pendingBillingReturnRef.current = true
    } finally {
      setBusy(false)
    }
  }, [client])

  const openPolarPortal = useCallback(async () => {
    setBusy(true)
    try {
      await client.openPolarPortal()
      pendingBillingReturnRef.current = true
    } finally {
      setBusy(false)
    }
  }, [client])

  const signInOAuth = useCallback(
    async (serverUrl: string, provider: OAuthProvider) => {
      setBusy(true)
      try {
        const outcome = await client.signInOAuth(serverUrl, provider)
        if (outcome.status === 'connected') updateStatus(outcome.snapshot)
        return outcome
      } finally {
        setBusy(false)
      }
    },
    [client, updateStatus],
  )

  const signInToken = useCallback(
    async (serverUrl: string, token: string) => {
      setBusy(true)
      try {
        const outcome = await client.signInToken(serverUrl, token)
        if (outcome.status === 'connected') updateStatus(outcome.snapshot)
        return outcome
      } finally {
        setBusy(false)
      }
    },
    [client, updateStatus],
  )

  const confirmAccountSwitch = useCallback(async () => {
    setBusy(true)
    try {
      const outcome = await client.confirmAccountSwitch()
      if (outcome.status === 'connected') updateStatus(outcome.snapshot)
      return outcome
    } finally {
      setBusy(false)
    }
  }, [client, updateStatus])

  const cancelAccountSwitch = useCallback(() => client.cancelAccountSwitch(), [client])

  const syncNow = useCallback(() => triggerSync(false), [triggerSync])

  const signOut = useCallback(async () => {
    setBusy(true)
    try {
      const next = await client.signOut()
      updateStatus(next)
      return next
    } finally {
      setBusy(false)
    }
  }, [client, updateStatus])

  const deleteAccount = useCallback(async () => {
    setBusy(true)
    try {
      const next = await client.deleteAccount()
      updateStatus(next)
      return next
    } finally {
      setBusy(false)
    }
  }, [client, updateStatus])

  const openExternalUrl = useCallback((url: string) => client.openExternalUrl(url), [client])

  const value = useMemo<SyncContextValue>(
    () => ({
      supported: client.supported,
      status,
      busy,
      refreshStatus,
      refreshAccount,
      startTrial,
      openPolarCheckout,
      openPolarPortal,
      fetchProviders,
      signInOAuth,
      signInToken,
      confirmAccountSwitch,
      cancelAccountSwitch,
      syncNow,
      signOut,
      deleteAccount,
      openExternalUrl,
    }),
    [
      client.supported,
      status,
      busy,
      refreshStatus,
      refreshAccount,
      startTrial,
      openPolarCheckout,
      openPolarPortal,
      fetchProviders,
      signInOAuth,
      signInToken,
      confirmAccountSwitch,
      cancelAccountSwitch,
      syncNow,
      signOut,
      deleteAccount,
      openExternalUrl,
    ],
  )

  return <SyncContext.Provider value={value}>{children}</SyncContext.Provider>
}

export function useSync(): SyncContextValue {
  const ctx = useContext(SyncContext)
  if (!ctx) {
    throw new Error('useSync must be used within a SyncProvider')
  }
  return ctx
}

export function useSyncOptional(): SyncContextValue | null {
  return useContext(SyncContext)
}
