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
import { defaultReminderClient, type ReminderClient } from './ReminderClient'
import {
  computeNextReminderAt,
  getDailyReminderPrefs,
  getLastReminderSentDate,
  localDateKey,
  normalizeReminderTime,
  setDailyReminderPrefs,
  setLastReminderSentDate,
  todayReminderTargetMs,
  type DailyReminderPrefs,
} from './reminderPrefs'
import { useStorage } from './StorageContext'

const DEFAULT_CHECK_INTERVAL_MS = 60_000

export interface ReminderContextValue {
  supported: boolean
  enabled: boolean
  time: string
  setEnabled: (enabled: boolean) => void
  setTime: (time: string) => void
}

const ReminderContext = createContext<ReminderContextValue | null>(null)

export function ReminderProvider({
  children,
  client = defaultReminderClient,
  autoSchedule = true,
  now = Date.now,
  checkIntervalMs = DEFAULT_CHECK_INTERVAL_MS,
}: {
  children: ReactNode
  client?: ReminderClient
  /** Disable background timers in deterministic UI tests unless explicitly enabled. */
  autoSchedule?: boolean
  /** Injectable wall clock for deterministic scheduler tests. */
  now?: () => number
  /** Maximum sleep interval between timer wakeups so OS sleep/wake clock jumps are caught promptly. */
  checkIntervalMs?: number
}) {
  const storage = useStorage()
  const [prefs, setPrefs] = useState<DailyReminderPrefs>(() => getDailyReminderPrefs())

  const prefsRef = useRef(prefs)
  prefsRef.current = prefs
  const checkingRef = useRef(false)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const setEnabled = useCallback((enabled: boolean) => {
    setPrefs((prev) => setDailyReminderPrefs({ ...prev, enabled }))
  }, [])

  const setTime = useCallback(
    (rawTime: string) => {
      const normalized = normalizeReminderTime(rawTime)
      const currentNow = now()
      // If the user moves the reminder to a later time today, allow today's new slot to fire.
      if (todayReminderTargetMs(currentNow, normalized) > currentNow) {
        setLastReminderSentDate(null)
      }
      setPrefs((prev) => setDailyReminderPrefs({ ...prev, time: normalized }))
    },
    [now],
  )

  useEffect(() => {
    if (!autoSchedule || !prefs.enabled || !client.supported) return

    let cancelled = false
    let timerId: number | null = null
    let scheduledAt = computeNextReminderAt(now(), prefs.time, getLastReminderSentDate())

    function clearTimer() {
      if (timerId !== null) {
        window.clearTimeout(timerId)
        timerId = null
      }
    }

    function armNextTick() {
      if (cancelled) return
      clearTimer()
      const remaining = scheduledAt - now()
      const delay = Math.max(0, Math.min(remaining, checkIntervalMs))
      timerId = window.setTimeout(() => {
        timerId = null
        void tick()
      }, delay)
    }

    async function tick() {
      if (cancelled || !mountedRef.current || !prefsRef.current.enabled) return
      const currentNow = now()
      if (currentNow < scheduledAt) {
        armNextTick()
        return
      }
      if (checkingRef.current) {
        armNextTick()
        return
      }

      const todayKey = localDateKey(currentNow)
      if (getLastReminderSentDate() === todayKey) {
        scheduledAt = computeNextReminderAt(currentNow, prefsRef.current.time, todayKey)
        armNextTick()
        return
      }

      checkingRef.current = true
      try {
        const summary = await storage.getTodaySummary(currentNow)
        if (cancelled || !mountedRef.current || !prefsRef.current.enabled) return
        if (summary.totalDue > 0) {
          await client.notifyIfDue(currentNow, summary.totalDue)
        }
        setLastReminderSentDate(todayKey)
      } catch {
        // Non-fatal: avoid tight retry loops if OS notification delivery fails.
      } finally {
        checkingRef.current = false
        scheduledAt = computeNextReminderAt(now(), prefsRef.current.time, todayKey)
        armNextTick()
      }
    }

    const onVisibilityOrFocus = () => {
      if (document.visibilityState === 'visible') {
        void tick()
      }
    }

    armNextTick()
    window.addEventListener('focus', onVisibilityOrFocus)
    document.addEventListener('visibilitychange', onVisibilityOrFocus)

    return () => {
      cancelled = true
      clearTimer()
      window.removeEventListener('focus', onVisibilityOrFocus)
      document.removeEventListener('visibilitychange', onVisibilityOrFocus)
    }
  }, [autoSchedule, checkIntervalMs, client, now, prefs.enabled, prefs.time, storage])

  const value = useMemo<ReminderContextValue>(
    () => ({
      supported: client.supported,
      enabled: prefs.enabled,
      time: prefs.time,
      setEnabled,
      setTime,
    }),
    [client.supported, prefs.enabled, prefs.time, setEnabled, setTime],
  )

  return <ReminderContext.Provider value={value}>{children}</ReminderContext.Provider>
}

export function useReminderOptional(): ReminderContextValue | null {
  return useContext(ReminderContext)
}
