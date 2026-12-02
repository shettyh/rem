import { invoke } from '@tauri-apps/api/core'

export type Theme = 'light' | 'dark'
export type ThemePreference = 'system' | Theme

export const THEME_KEY = 'rem-theme'
const THEME_CHANGE_EVENT = 'rem:theme-change'

function isTauriRuntime(): boolean {
  if (typeof window === 'undefined') return false
  return '__TAURI_INTERNALS__' in window || '__TAURI__' in window
}

export function systemTheme(): Theme {
  if (typeof window === 'undefined' || !window.matchMedia) return 'light'
  return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'
}

export function getStoredTheme(): Theme | null {
  if (typeof localStorage === 'undefined') return null
  const stored = localStorage.getItem(THEME_KEY)
  return stored === 'light' || stored === 'dark' ? stored : null
}

export function getStoredThemePreference(): ThemePreference {
  if (typeof localStorage === 'undefined') return 'system'
  const stored = localStorage.getItem(THEME_KEY)
  if (stored === 'light' || stored === 'dark' || stored === 'system') return stored
  return 'system'
}

export function resolveTheme(preference: ThemePreference): Theme {
  return preference === 'system' ? systemTheme() : preference
}

export function resolveInitialTheme(): Theme {
  return getStoredTheme() ?? systemTheme()
}

function syncNativeWindowTheme(preference: ThemePreference): void {
  if (!isTauriRuntime()) return
  void invoke('window_set_theme', {
    theme: preference === 'system' ? null : preference,
  }).catch(() => {
    // Non-fatal in environments without native window theme support.
  })
}

function notifyThemeChange(): void {
  if (typeof window !== 'undefined') {
    window.dispatchEvent(new Event(THEME_CHANGE_EVENT))
  }
}

export function applyThemePreference(preference: ThemePreference): Theme {
  const resolved = resolveTheme(preference)
  if (typeof document !== 'undefined') {
    document.documentElement.dataset.theme = resolved
    document.documentElement.dataset.themePref = preference
  }
  if (typeof localStorage !== 'undefined') {
    localStorage.setItem(THEME_KEY, preference)
  }
  syncNativeWindowTheme(preference)
  notifyThemeChange()
  return resolved
}

export function applyTheme(theme: Theme): void {
  applyThemePreference(theme)
}

export function subscribeTheme(listener: () => void): () => void {
  if (typeof window === 'undefined') return () => {}
  window.addEventListener(THEME_CHANGE_EVENT, listener)
  return () => window.removeEventListener(THEME_CHANGE_EVENT, listener)
}

/** Apply the current theme preference and live-sync when OS appearance changes under `system`. */
export function initThemeSync(): () => void {
  const stored = getStoredTheme()
  const pref = getStoredThemePreference()
  if (typeof document !== 'undefined') {
    if (stored) {
      document.documentElement.dataset.theme = stored
    } else if (!document.documentElement.dataset.theme) {
      document.documentElement.dataset.theme = systemTheme()
    }
    document.documentElement.dataset.themePref = pref
  }
  syncNativeWindowTheme(pref)

  if (typeof window === 'undefined' || !window.matchMedia) return () => {}
  const media = window.matchMedia('(prefers-color-scheme: dark)')
  const onChange = () => {
    if (getStoredThemePreference() !== 'system') return
    const next = media.matches ? 'dark' : 'light'
    document.documentElement.dataset.theme = next
    document.documentElement.dataset.themePref = 'system'
    syncNativeWindowTheme('system')
    notifyThemeChange()
  }
  media.addEventListener?.('change', onChange)
  return () => media.removeEventListener?.('change', onChange)
}
