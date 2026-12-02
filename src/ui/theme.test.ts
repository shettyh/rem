import { describe, it, expect, beforeEach, vi } from 'vitest'
import {
  THEME_KEY,
  getStoredTheme,
  getStoredThemePreference,
  resolveInitialTheme,
  applyTheme,
  applyThemePreference,
  initThemeSync,
} from './theme'

describe('theme', () => {
  beforeEach(() => {
    localStorage.clear()
    delete document.documentElement.dataset.theme
    delete document.documentElement.dataset.themePref
    vi.restoreAllMocks()
  })

  it('getStoredTheme returns null when unset, system, or invalid', () => {
    expect(getStoredTheme()).toBeNull()
    localStorage.setItem(THEME_KEY, 'banana')
    expect(getStoredTheme()).toBeNull()
    localStorage.setItem(THEME_KEY, 'system')
    expect(getStoredTheme()).toBeNull()
    expect(getStoredThemePreference()).toBe('system')
  })

  it('getStoredTheme returns a stored valid theme', () => {
    localStorage.setItem(THEME_KEY, 'dark')
    expect(getStoredTheme()).toBe('dark')
    expect(getStoredThemePreference()).toBe('dark')
  })

  it('resolveInitialTheme falls back to system (light in jsdom) when unset', () => {
    expect(resolveInitialTheme()).toBe('light')
  })

  it('applyTheme and applyThemePreference set data attributes and persist', () => {
    applyTheme('dark')
    expect(document.documentElement.dataset.theme).toBe('dark')
    expect(document.documentElement.dataset.themePref).toBe('dark')
    expect(localStorage.getItem(THEME_KEY)).toBe('dark')

    applyThemePreference('system')
    expect(document.documentElement.dataset.themePref).toBe('system')
    expect(localStorage.getItem(THEME_KEY)).toBe('system')
  })

  it('initThemeSync tracks OS prefers-color-scheme changes while in system mode', () => {
    const originalMatchMedia = window.matchMedia
    let darkMatches = false
    const listeners = new Set<() => void>()
    Object.defineProperty(window, 'matchMedia', {
      configurable: true,
      writable: true,
      value: () => ({
        get matches() {
          return darkMatches
        },
        media: '(prefers-color-scheme: dark)',
        onchange: null,
        addEventListener: (_event: string, cb: () => void) => {
          listeners.add(cb)
        },
        removeEventListener: (_event: string, cb: () => void) => {
          listeners.delete(cb)
        },
        addListener: () => {},
        removeListener: () => {},
        dispatchEvent: () => true,
      }),
    })

    try {
      applyThemePreference('system')
      const stop = initThemeSync()
      expect(document.documentElement.dataset.theme).toBe('light')

      darkMatches = true
      for (const cb of listeners) cb()
      expect(document.documentElement.dataset.theme).toBe('dark')

      // Explicit theme ignores OS changes.
      applyThemePreference('light')
      darkMatches = true
      for (const cb of listeners) cb()
      expect(document.documentElement.dataset.theme).toBe('light')

      stop()
    } finally {
      Object.defineProperty(window, 'matchMedia', {
        configurable: true,
        writable: true,
        value: originalMatchMedia,
      })
    }
  })
})
