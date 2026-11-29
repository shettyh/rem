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
})
