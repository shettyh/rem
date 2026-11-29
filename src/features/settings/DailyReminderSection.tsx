import { useState } from 'react'
import { useReminderOptional } from '../../data/ReminderContext'
import {
  getDailyReminderPrefs,
  normalizeReminderTime,
  setDailyReminderPrefs,
  type DailyReminderPrefs,
} from '../../data/reminderPrefs'

/**
 * Optional local daily reminder control in Settings.
 * Persists preferences locally and delegates scheduling to ReminderProvider when mounted.
 */
export function DailyReminderSection() {
  const reminder = useReminderOptional()
  const [fallbackPrefs, setFallbackPrefs] = useState<DailyReminderPrefs>(() => getDailyReminderPrefs())

  const enabled = reminder ? reminder.enabled : fallbackPrefs.enabled
  const time = reminder ? reminder.time : fallbackPrefs.time

  function handleToggle(nextEnabled: boolean) {
    if (reminder) {
      reminder.setEnabled(nextEnabled)
    } else {
      setFallbackPrefs((prev) => setDailyReminderPrefs({ ...prev, enabled: nextEnabled }))
    }
  }

  function handleTimeChange(nextRaw: string) {
    const normalized = normalizeReminderTime(nextRaw)
    if (reminder) {
      reminder.setTime(normalized)
    } else {
      setFallbackPrefs((prev) => setDailyReminderPrefs({ ...prev, time: normalized }))
    }
  }

  return (
    <section className="settings-group" aria-labelledby="reminders-heading">
      <div className="settings-group-heading">
        <h2 id="reminders-heading">Reminders</h2>
        <p>A quiet local nudge when cards are still due.</p>
      </div>

      <div className="settings-panel">
        <label className="settings-toggle-row">
          <span>
            <strong>Daily study reminder</strong>
            <small>Send a native desktop notification at your chosen time if cards are still due.</small>
          </span>
          <input
            type="checkbox"
            checked={enabled}
            onChange={(e) => handleToggle(e.target.checked)}
          />
        </label>

        {enabled && (
          <div className="settings-action-row">
            <div className="settings-action-copy">
              <label htmlFor="daily-reminder-time">
                <strong>Reminder time</strong>
              </label>
              <span>Only notifies when at least one card is due and rem is open.</span>
            </div>
            <input
              id="daily-reminder-time"
              className="text-input settings-time-input"
              type="time"
              value={time}
              onChange={(e) => handleTimeChange(e.target.value)}
            />
          </div>
        )}
      </div>
    </section>
  )
}
