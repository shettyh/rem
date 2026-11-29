import { useReminderOptional } from '../../data/ReminderContext'
import { normalizeReminderTime } from '../../data/reminderPrefs'

/**
 * Optional local daily reminder control in Settings.
 * Shown only when the active ReminderProvider supports native notifications.
 */
export function DailyReminderSection() {
  const reminder = useReminderOptional()
  if (!reminder?.supported) return null
  const { enabled, time, lastError, setEnabled, setTime } = reminder

  function handleToggle(nextEnabled: boolean) {
    setEnabled(nextEnabled)
  }

  function handleTimeChange(nextRaw: string) {
    if (!nextRaw.trim()) return
    setTime(normalizeReminderTime(nextRaw))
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

        {lastError && (
          <div className="settings-feedback">
            <p className="settings-error" role="alert">
              {lastError}
            </p>
          </div>
        )}
      </div>
    </section>
  )
}
