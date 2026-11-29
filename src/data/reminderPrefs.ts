export const DAILY_REMINDER_KEY = 'rem-daily-reminder'
export const DAILY_REMINDER_LAST_SENT_KEY = 'rem-daily-reminder-last-sent'
export const DEFAULT_DAILY_REMINDER_TIME = '09:00'

export interface DailyReminderPrefs {
  enabled: boolean
  /** 24-hour local wall-clock time in "HH:MM" format. */
  time: string
}

const TIME_PATTERN = /^(\d{1,2}):(\d{2})$/

export function normalizeReminderTime(raw: string | null | undefined): string {
  if (!raw) return DEFAULT_DAILY_REMINDER_TIME
  const match = TIME_PATTERN.exec(raw.trim())
  if (!match) return DEFAULT_DAILY_REMINDER_TIME
  const hours = Number.parseInt(match[1], 10)
  const minutes = Number.parseInt(match[2], 10)
  if (
    !Number.isInteger(hours) ||
    !Number.isInteger(minutes) ||
    hours < 0 ||
    hours > 23 ||
    minutes < 0 ||
    minutes > 59
  ) {
    return DEFAULT_DAILY_REMINDER_TIME
  }
  return `${String(hours).padStart(2, '0')}:${String(minutes).padStart(2, '0')}`
}

export function parseReminderTime(time: string): { hours: number; minutes: number } {
  const normalized = normalizeReminderTime(time)
  const [h, m] = normalized.split(':')
  return { hours: Number.parseInt(h, 10), minutes: Number.parseInt(m, 10) }
}

export function localDateKey(nowMs: number): string {
  const d = new Date(nowMs)
  const y = d.getFullYear()
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${y}-${m}-${day}`
}

export function todayReminderTargetMs(nowMs: number, time: string): number {
  const d = new Date(nowMs)
  const { hours, minutes } = parseReminderTime(time)
  return new Date(d.getFullYear(), d.getMonth(), d.getDate(), hours, minutes, 0, 0).getTime()
}

/**
 * Computes the next local wall-clock timestamp (ms) at which the daily reminder should check
 * due cards. Always strictly greater than `nowMs` so enabling a reminder never fires immediately.
 */
export function computeNextReminderAt(
  nowMs: number,
  time: string,
  lastSentDate: string | null,
): number {
  const todayKey = localDateKey(nowMs)
  const todayTarget = todayReminderTargetMs(nowMs, time)
  if (lastSentDate !== todayKey && todayTarget > nowMs) {
    return todayTarget
  }
  const d = new Date(nowMs)
  const { hours, minutes } = parseReminderTime(time)
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1, hours, minutes, 0, 0).getTime()
}

export function getDailyReminderPrefs(): DailyReminderPrefs {
  const defaults: DailyReminderPrefs = {
    enabled: false,
    time: DEFAULT_DAILY_REMINDER_TIME,
  }
  try {
    if (typeof localStorage === 'undefined') return defaults
    const raw = localStorage.getItem(DAILY_REMINDER_KEY)
    if (!raw) return defaults
    const parsed = JSON.parse(raw) as Partial<DailyReminderPrefs> | null
    if (!parsed || typeof parsed !== 'object') return defaults
    return {
      enabled: parsed.enabled === true,
      time: normalizeReminderTime(typeof parsed.time === 'string' ? parsed.time : undefined),
    }
  } catch {
    return defaults
  }
}

export function setDailyReminderPrefs(prefs: DailyReminderPrefs): DailyReminderPrefs {
  const normalized: DailyReminderPrefs = {
    enabled: Boolean(prefs.enabled),
    time: normalizeReminderTime(prefs.time),
  }
  try {
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(DAILY_REMINDER_KEY, JSON.stringify(normalized))
    }
  } catch {
    // Non-fatal: ignore storage errors in restricted webviews or quota exhaustion.
  }
  return normalized
}

export function getLastReminderSentDate(): string | null {
  try {
    if (typeof localStorage === 'undefined') return null
    const value = localStorage.getItem(DAILY_REMINDER_LAST_SENT_KEY)
    return value && value.trim().length > 0 ? value.trim() : null
  } catch {
    return null
  }
}

export function setLastReminderSentDate(dateKey: string | null): void {
  try {
    if (typeof localStorage === 'undefined') return
    if (dateKey === null) {
      localStorage.removeItem(DAILY_REMINDER_LAST_SENT_KEY)
    } else {
      localStorage.setItem(DAILY_REMINDER_LAST_SENT_KEY, dateKey)
    }
  } catch {
    // Non-fatal: ignore storage errors in restricted webviews or quota exhaustion.
  }
}
