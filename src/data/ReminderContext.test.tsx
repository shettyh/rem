import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'
import { MemoryStorage } from '../test/memoryStorage'
import { StorageProvider } from './StorageContext'
import type { ReminderClient } from './ReminderClient'
import {
  ReminderProvider,
  useReminderOptional,
  type ReminderContextValue,
} from './ReminderContext'
import {
  computeNextReminderAt,
  DAILY_REMINDER_KEY,
  DAILY_REMINDER_LAST_SENT_KEY,
  DEFAULT_DAILY_REMINDER_TIME,
  getDailyReminderPrefs,
  getLastReminderSentDate,
  localDateKey,
  normalizeReminderTime,
  setDailyReminderPrefs,
  setLastReminderSentDate,
} from './reminderPrefs'

function makeLocalMs(year: number, monthIndex: number, day: number, hours: number, minutes: number, seconds = 0): number {
  return new Date(year, monthIndex, day, hours, minutes, seconds, 0).getTime()
}

function makeReminderClient(supported = true) {
  const notifyIfDue = vi.fn(async (_now: number, dueCount: number) => ({
    sent: dueCount > 0,
    dueCount,
  }))
  return {
    supported,
    notifyIfDue,
  } satisfies ReminderClient
}

function mountReminder(
  storage: MemoryStorage,
  client: ReminderClient,
  opts: { autoSchedule?: boolean; now?: () => number; checkIntervalMs?: number } = {},
) {
  let latest: ReminderContextValue | null = null
  function Probe() {
    latest = useReminderOptional()
    return null
  }
  const utils = render(
    <StorageProvider storage={storage}>
      <ReminderProvider
        client={client}
        autoSchedule={opts.autoSchedule ?? true}
        now={opts.now}
        checkIntervalMs={opts.checkIntervalMs ?? 60_000}
      >
        <Probe />
      </ReminderProvider>
    </StorageProvider>,
  )
  return {
    ...utils,
    get current() {
      if (!latest) throw new Error('ReminderContext not mounted')
      return latest
    },
  }
}

afterEach(() => {
  vi.useRealTimers()
  localStorage.removeItem(DAILY_REMINDER_KEY)
  localStorage.removeItem(DAILY_REMINDER_LAST_SENT_KEY)
})

describe('reminderPrefs', () => {
  test('normalizes valid times and falls back cleanly on malformed values', () => {
    expect(normalizeReminderTime('9:05')).toBe('09:05')
    expect(normalizeReminderTime('21:30')).toBe('21:30')
    expect(normalizeReminderTime('00:00')).toBe('00:00')
    expect(normalizeReminderTime('24:00')).toBe(DEFAULT_DAILY_REMINDER_TIME)
    expect(normalizeReminderTime('12:60')).toBe(DEFAULT_DAILY_REMINDER_TIME)
    expect(normalizeReminderTime('not-a-time')).toBe(DEFAULT_DAILY_REMINDER_TIME)
    expect(normalizeReminderTime('')).toBe(DEFAULT_DAILY_REMINDER_TIME)
  })

  test('defaults to disabled at 09:00, persists changes, and tolerates corrupt storage', () => {
    expect(getDailyReminderPrefs()).toEqual({ enabled: false, time: '09:00' })

    setDailyReminderPrefs({ enabled: true, time: '20:15' })
    expect(getDailyReminderPrefs()).toEqual({ enabled: true, time: '20:15' })

    localStorage.setItem(DAILY_REMINDER_KEY, '{bad json')
    expect(getDailyReminderPrefs()).toEqual({ enabled: false, time: '09:00' })
  })

  test('computeNextReminderAt schedules today when ahead, and tomorrow when passed or already sent', () => {
    const morning = makeLocalMs(2026, 4, 15, 8, 30)
    const todayNine = makeLocalMs(2026, 4, 15, 9, 0)
    const tomorrowNine = makeLocalMs(2026, 4, 16, 9, 0)

    expect(computeNextReminderAt(morning, '09:00', null)).toBe(todayNine)
    expect(computeNextReminderAt(morning, '09:00', localDateKey(morning))).toBe(tomorrowNine)
    expect(computeNextReminderAt(todayNine, '09:00', null)).toBe(tomorrowNine)
    expect(computeNextReminderAt(makeLocalMs(2026, 4, 15, 14, 0), '09:00', null)).toBe(tomorrowNine)
  })

  test('tolerates throwing localStorage across all preference reads and writes', () => {
    const getSpy = vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new DOMException('Blocked', 'SecurityError')
    })
    const setSpy = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Quota exceeded', 'QuotaExceededError')
    })
    const removeSpy = vi.spyOn(Storage.prototype, 'removeItem').mockImplementation(() => {
      throw new DOMException('Blocked', 'SecurityError')
    })
    try {
      expect(getDailyReminderPrefs()).toEqual({ enabled: false, time: DEFAULT_DAILY_REMINDER_TIME })
      expect(setDailyReminderPrefs({ enabled: true, time: '18:30' })).toEqual({
        enabled: true,
        time: '18:30',
      })
      expect(getLastReminderSentDate()).toBeNull()
      expect(() => setLastReminderSentDate('2026-05-15')).not.toThrow()
      expect(() => setLastReminderSentDate(null)).not.toThrow()
    } finally {
      getSpy.mockRestore()
      setSpy.mockRestore()
      removeSpy.mockRestore()
    }
  })
})

describe('ReminderProvider scheduling', () => {
  beforeEach(() => {
    vi.useFakeTimers()
  })

  test('fires once at the scheduled time when cards are due, and does not repeat the same day', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 50)
    vi.setSystemTime(startMs)
    setDailyReminderPrefs({ enabled: true, time: '09:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Japanese')
    await storage.createCard(deck.id, '勉強', 'Study')
    const client = makeReminderClient()

    mountReminder(storage, client, { now: () => Date.now() })

    // Not yet 09:00
    await act(async () => {
      await vi.advanceTimersByTimeAsync(9_000)
    })
    expect(client.notifyIfDue).not.toHaveBeenCalled()

    // Crosses 09:00 -> fires once with 1 due card
    await act(async () => {
      await vi.advanceTimersByTimeAsync(2_000)
    })
    expect(client.notifyIfDue).toHaveBeenCalledTimes(1)
    expect(client.notifyIfDue).toHaveBeenCalledWith(expect.any(Number), 1)

    // Subsequent ticks on the same day do not fire again
    await act(async () => {
      await vi.advanceTimersByTimeAsync(120_000)
    })
    expect(client.notifyIfDue).toHaveBeenCalledTimes(1)
  })

  test('skips notification when no cards are due', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 55)
    vi.setSystemTime(startMs)
    setDailyReminderPrefs({ enabled: true, time: '09:00' })

    const storage = new MemoryStorage()
    await storage.createDeck('Empty deck')
    const client = makeReminderClient()

    mountReminder(storage, client, { now: () => Date.now() })

    await act(async () => {
      await vi.advanceTimersByTimeAsync(10_000)
    })
    expect(client.notifyIfDue).not.toHaveBeenCalled()
  })

  test('does not fire when disabled and never fires immediately when toggled on past the time', async () => {
    const afternoonMs = makeLocalMs(2026, 4, 15, 14, 0, 0)
    vi.setSystemTime(afternoonMs)
    setDailyReminderPrefs({ enabled: false, time: '09:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Rust')
    await storage.createCard(deck.id, 'Pin', 'Unmovable')
    const client = makeReminderClient()

    const mounted = mountReminder(storage, client, { now: () => Date.now() })

    await act(async () => {
      await vi.advanceTimersByTimeAsync(120_000)
    })
    expect(client.notifyIfDue).not.toHaveBeenCalled()

    // Enabling a 09:00 reminder at 14:00 schedules tomorrow rather than firing right away.
    act(() => {
      mounted.current.setEnabled(true)
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(120_000)
    })
    expect(client.notifyIfDue).not.toHaveBeenCalled()

    // Rescheduling to 14:05 (a future time today) fires when 14:05 arrives.
    setLastReminderSentDate(localDateKey(Date.now()))
    act(() => {
      mounted.current.setTime('14:05')
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(3 * 60_000)
    })
    expect(client.notifyIfDue).toHaveBeenCalledTimes(1)
  })

  test('overnight sleep/wake before today reminder time reschedules instead of firing early', async () => {
    let clockMs = makeLocalMs(2026, 4, 15, 20, 0, 0)
    vi.setSystemTime(clockMs)
    setDailyReminderPrefs({ enabled: true, time: '21:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('History')
    await storage.createCard(deck.id, '1969', 'Moon landing')
    const client = makeReminderClient()

    mountReminder(storage, client, { now: () => clockMs, checkIntervalMs: 60_000 })

    // Simulate laptop sleeping through May 15 21:00 and waking on May 16 at 08:00 AM.
    clockMs = makeLocalMs(2026, 4, 16, 8, 0, 0)
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      await Promise.resolve()
      await Promise.resolve()
    })

    expect(client.notifyIfDue).not.toHaveBeenCalled()
    expect(getLastReminderSentDate()).toBeNull()

    // Now advance wall clock to May 16 21:00 and trigger timer tick -> fires at the intended time.
    clockMs = makeLocalMs(2026, 4, 16, 21, 0, 0)
    await act(async () => {
      await vi.advanceTimersByTimeAsync(60_000)
    })

    expect(client.notifyIfDue).toHaveBeenCalledTimes(1)
    expect(getLastReminderSentDate()).toBe('2026-05-16')
  })

  test('does not busy-spin setTimeout(0) when focus fires while notifyIfDue is in flight', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 55)
    vi.setSystemTime(startMs)
    setDailyReminderPrefs({ enabled: true, time: '09:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Math')
    await storage.createCard(deck.id, '2+2', '4')

    let resolveNotify!: (value: { sent: boolean; dueCount: number }) => void
    const notifyIfDue = vi.fn(
      () =>
        new Promise<{ sent: boolean; dueCount: number }>((resolve) => {
          resolveNotify = resolve
        }),
    )
    const client: ReminderClient = { supported: true, notifyIfDue }

    mountReminder(storage, client, { now: () => Date.now() })

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5_000)
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(1)

    const setTimeoutSpy = vi.spyOn(window, 'setTimeout')
    try {
      await act(async () => {
        window.dispatchEvent(new Event('focus'))
        window.dispatchEvent(new Event('focus'))
        await Promise.resolve()
      })
      // No timer should be scheduled while the in-flight tick is still pending.
      expect(setTimeoutSpy).not.toHaveBeenCalled()
      expect(notifyIfDue).toHaveBeenCalledTimes(1)

      await act(async () => {
        resolveNotify({ sent: true, dueCount: 1 })
        await Promise.resolve()
        await Promise.resolve()
      })
      // Once the in-flight tick finishes, `finally` re-arms with a positive delay.
      expect(setTimeoutSpy).toHaveBeenCalledTimes(1)
      expect(setTimeoutSpy.mock.calls[0][1]).toBeGreaterThan(0)
    } finally {
      setTimeoutSpy.mockRestore()
    }
  })

  test('setTime during an in-flight notifyIfDue does not get clobbered with today sent date', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 55)
    vi.setSystemTime(startMs)
    setDailyReminderPrefs({ enabled: true, time: '09:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Biology')
    await storage.createCard(deck.id, 'ATP', 'Energy')

    let resolveFirst!: (value: { sent: boolean; dueCount: number }) => void
    let callCount = 0
    const notifyIfDue = vi.fn(() => {
      callCount += 1
      if (callCount === 1) {
        return new Promise<{ sent: boolean; dueCount: number }>((resolve) => {
          resolveFirst = resolve
        })
      }
      return Promise.resolve({ sent: true, dueCount: 1 })
    })
    const client: ReminderClient = { supported: true, notifyIfDue }

    const mounted = mountReminder(storage, client, { now: () => Date.now() })

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5_000)
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(1)

    // User reschedules to 09:05 while the 09:00 notification IPC is still pending.
    act(() => {
      mounted.current.setTime('09:05')
    })

    // First notification completes afterwards — must NOT overwrite lastSentDate.
    await act(async () => {
      resolveFirst({ sent: true, dueCount: 1 })
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(getLastReminderSentDate()).toBeNull()

    // Advancing to 09:05 fires the newly scheduled reminder.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5 * 60_000)
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(2)
    expect(getLastReminderSentDate()).toBe('2026-05-15')
  })

  test('surfaces notifyIfDue delivery failures in lastError and clears on retry success or pref change', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 55)
    vi.setSystemTime(startMs)
    setDailyReminderPrefs({ enabled: true, time: '09:00' })

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Physics')
    await storage.createCard(deck.id, 'F=ma', 'Newton')

    let shouldFail = true
    const notifyIfDue = vi.fn(async () => {
      if (shouldFail) throw new Error('Notifications are disabled in System Settings.')
      return { sent: true, dueCount: 1 }
    })
    const client: ReminderClient = { supported: true, notifyIfDue }

    const mounted = mountReminder(storage, client, { now: () => Date.now() })

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5_000)
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(1)
    expect(mounted.current.lastError).toBe('Notifications are disabled in System Settings.')

    // Does not retry immediately on subsequent ticks the same day.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(120_000)
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(1)

    // Next day's successful delivery clears lastError without user intervention.
    shouldFail = false
    await act(async () => {
      vi.setSystemTime(makeLocalMs(2026, 4, 16, 9, 0, 0))
      window.dispatchEvent(new Event('focus'))
      await Promise.resolve()
      await Promise.resolve()
    })
    expect(notifyIfDue).toHaveBeenCalledTimes(2)
    expect(mounted.current.lastError).toBeNull()

    // Another failure is cleared when toggling or changing the reminder time.
    shouldFail = true
    act(() => {
      mounted.current.setTime('09:05')
    })
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5 * 60_000)
    })
    expect(mounted.current.lastError).toBe('Notifications are disabled in System Settings.')

    act(() => {
      mounted.current.setEnabled(false)
    })
    expect(mounted.current.lastError).toBeNull()
  })

  test('operates cleanly when localStorage throws during mount, updates, and ticks', async () => {
    const startMs = makeLocalMs(2026, 4, 15, 8, 59, 55)
    vi.setSystemTime(startMs)

    const storage = new MemoryStorage()
    const deck = await storage.createDeck('Chemistry')
    await storage.createCard(deck.id, 'H2O', 'Water')
    const client = makeReminderClient()

    const getSpy = vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new DOMException('Blocked', 'SecurityError')
    })
    const setSpy = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Quota exceeded', 'QuotaExceededError')
    })
    const removeSpy = vi.spyOn(Storage.prototype, 'removeItem').mockImplementation(() => {
      throw new DOMException('Blocked', 'SecurityError')
    })

    try {
      const mounted = mountReminder(storage, client, { now: () => Date.now() })
      expect(mounted.current.enabled).toBe(false)

      act(() => {
        mounted.current.setEnabled(true)
        mounted.current.setTime('09:00')
      })

      await act(async () => {
        await vi.advanceTimersByTimeAsync(5_000)
      })
      expect(client.notifyIfDue).toHaveBeenCalledTimes(1)
    } finally {
      getSpy.mockRestore()
      setSpy.mockRestore()
      removeSpy.mockRestore()
    }
  })
})
