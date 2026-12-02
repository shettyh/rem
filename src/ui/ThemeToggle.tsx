import { useEffect, useState } from 'react'
import {
  type ThemePreference,
  applyThemePreference,
  getStoredThemePreference,
  subscribeTheme,
} from './theme'

const ORDER: ThemePreference[] = ['system', 'light', 'dark']

const LABELS: Record<ThemePreference, string> = {
  system: 'System',
  light: 'Light',
  dark: 'Dark',
}

function readPreference(): ThemePreference {
  const stored = getStoredThemePreference()
  if (stored !== 'system') return stored
  const prefAttr = document.documentElement.dataset.themePref
  if (prefAttr === 'system' || prefAttr === 'light' || prefAttr === 'dark') return prefAttr
  const applied = document.documentElement.dataset.theme
  if (applied === 'light' || applied === 'dark') {
    // Respect tests or callers that set dataset.theme directly without localStorage.
    return localStorage.getItem('rem-theme') === 'system' ? 'system' : applied
  }
  return 'system'
}

/** Sidebar-footer button that cycles System → Light → Dark appearance. */
export function ThemeToggle() {
  const [preference, setPreference] = useState<ThemePreference>(() => readPreference())

  useEffect(() => {
    return subscribeTheme(() => {
      setPreference(getStoredThemePreference())
    })
  }, [])

  const nextPreference = ORDER[(ORDER.indexOf(preference) + 1) % ORDER.length]
  const currentLabel = LABELS[preference]
  const nextLabel = LABELS[nextPreference]
  const actionLabel = `Appearance: ${currentLabel} — switch to ${nextLabel}`

  function cycle() {
    applyThemePreference(nextPreference)
    setPreference(nextPreference)
  }

  return (
    <button
      type="button"
      className="theme-toggle"
      aria-label={actionLabel}
      title={actionLabel}
      onClick={cycle}
    >
      <span className="theme-icon" aria-hidden="true">
        {preference === 'dark' ? (
          <svg viewBox="0 0 16 16">
            <path
              d="M11.8 10.7A5.4 5.4 0 0 1 5.3 4.2 5.5 5.5 0 1 0 11.8 10.7Z"
              fill="currentColor"
              stroke="none"
            />
          </svg>
        ) : preference === 'light' ? (
          <svg viewBox="0 0 16 16">
            <circle cx="8" cy="8" r="2.7" />
            <path d="M8 1v1.5M8 13.5V15M1 8h1.5M13.5 8H15M3 3l1.1 1.1M11.9 11.9 13 13M13 3l-1.1 1.1M4.1 11.9 3 13" />
          </svg>
        ) : (
          <svg viewBox="0 0 16 16">
            <circle cx="8" cy="8" r="5.5" />
            <path d="M8 2.5v11A5.5 5.5 0 0 1 8 2.5Z" fill="currentColor" stroke="none" />
          </svg>
        )}
      </span>
      <span className="theme-toggle-label">{currentLabel}</span>
    </button>
  )
}
