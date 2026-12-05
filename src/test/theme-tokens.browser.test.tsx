import { test, expect, afterEach, vi } from 'vitest'
import '../ui/styles.css'
import { DECK_PALETTE, resolveDeckColor } from '../ui/deckColor'
import { applyThemePreference, initThemeSync, THEME_KEY } from '../ui/theme'

afterEach(() => {
  delete document.documentElement.dataset.theme
  delete document.documentElement.dataset.themePref
  localStorage.removeItem(THEME_KEY)
  vi.restoreAllMocks()
})

function token(name: string): string {
  return getComputedStyle(document.documentElement).getPropertyValue(name).trim()
}

function bg(): string {
  return token('--bg')
}

function luminance(hex: string): number {
  const channels = hex.slice(1).match(/.{2}/g)?.map((value) => Number.parseInt(value, 16) / 255)
  if (!channels || channels.length !== 3) throw new Error(`Expected a hex color, received ${hex}`)
  const [r, g, b] = channels.map((value) =>
    value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4,
  )
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

function contrast(a: string, b: string): number {
  const [lighter, darker] = [luminance(a), luminance(b)].sort((x, y) => y - x)
  return (lighter + 0.05) / (darker + 0.05)
}

test('--bg resolves to the neutral light canvas by default', () => {
  expect(bg()).toBe('#ffffff')
})

test('--bg resolves to the neutral dark canvas under [data-theme=dark]', () => {
  document.documentElement.dataset.theme = 'dark'
  expect(bg()).toBe('#161413')
})

test.each([
  ['light', '#f1f0ee'],
  ['dark', '#262321'],
] as const)('%s routine selection stays neutral', (theme, selection) => {
  document.documentElement.dataset.theme = theme
  expect(token('--selection')).toBe(selection)
  expect(token('--accent-soft')).toBe(selection)
  expect(token('--accent-text')).toBe(token('--text'))
})

test.each(['light', 'dark'] as const)('%s static surfaces do not cast shadows', (theme) => {
  document.documentElement.dataset.theme = theme
  expect(token('--shadow-sm')).toBe('none')
})

test('application chrome uses pure native system font stacks with CJK fallbacks', () => {
  const sans = token('--font-sans')
  const serif = token('--font-serif')
  const mono = token('--font-mono')

  expect(sans).toContain('-apple-system')
  expect(sans).toContain('Hiragino Sans')
  expect(sans).toContain('PingFang SC')
  expect(sans).toContain('Apple SD Gothic Neo')
  expect(sans).toContain('Noto Sans CJK JP')

  expect(serif).toContain('ui-serif')
  expect(serif).not.toContain('Instrument Serif')
  expect(serif).toContain('Hiragino Mincho ProN')
  expect(serif).toContain('Noto Serif CJK JP')

  expect(mono.startsWith('ui-monospace')).toBe(true)
  expect(mono).toContain('SF Mono')
  expect(mono).toContain('Consolas')
  expect(mono).toContain('Noto Sans Mono CJK JP')
})

test.each(['light', 'dark'] as const)('%s CJK and Cyrillic card samples render cleanly without overflow', (theme) => {
  document.documentElement.dataset.theme = theme
  const container = document.createElement('div')
  container.className = 'markdown'
  container.style.width = '420px'
  container.style.fontFamily = 'var(--font-sans)'
  container.innerHTML = `
    <p><ruby>日本語<rt>にほんご</rt></ruby>の学習カードと、中文测试、한국어 복습 카드、Кириллица и <code>код_пример</code>.</p>
  `
  document.body.appendChild(container)
  try {
    const rect = container.getBoundingClientRect()
    expect(rect.height).toBeGreaterThan(0)
    expect(container.scrollWidth).toBeLessThanOrEqual(container.clientWidth + 1)
    const rt = container.querySelector('rt')!
    expect(getComputedStyle(rt).fontFamily).toContain('Hiragino Sans')
  } finally {
    container.remove()
  }
})

test.each(['light', 'dark'] as const)('%s text, accent, CTA, and grade tokens meet WCAG AA contrast (>= 4.5:1)', (theme) => {
  document.documentElement.dataset.theme = theme

  for (const foreground of ['--text', '--muted', '--faint', '--accent']) {
    for (const background of ['--bg', '--surface', '--sidebar', '--surface-inset']) {
      expect(
        contrast(token(foreground), token(background)),
        `${theme} ${foreground} on ${background}`,
      ).toBeGreaterThanOrEqual(4.5)
    }
  }

  for (const grade of ['--again', '--hard', '--good', '--easy']) {
    for (const background of ['--bg', '--surface', '--surface-inset']) {
      expect(
        contrast(token(grade), token(background)),
        `${theme} ${grade} on ${background}`,
      ).toBeGreaterThanOrEqual(4.5)
    }
  }

  expect(
    contrast(token('--on-accent'), token('--accent-fill')),
    `${theme} --on-accent on --accent-fill`,
  ).toBeGreaterThanOrEqual(4.5)
  expect(
    contrast(token('--on-accent'), token('--danger-fill')),
    `${theme} --on-accent on --danger-fill`,
  ).toBeGreaterThanOrEqual(4.5)
})

test('System / Light / Dark appearance syncs live with OS prefers-color-scheme changes', () => {
  let darkMatches = false
  const listeners = new Set<() => void>()
  vi.spyOn(window, 'matchMedia').mockImplementation(() => ({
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
  }) as unknown as MediaQueryList)

  applyThemePreference('system')
  const stop = initThemeSync()
  expect(document.documentElement.dataset.theme).toBe('light')
  expect(bg()).toBe('#ffffff')

  darkMatches = true
  for (const cb of listeners) cb()
  expect(document.documentElement.dataset.theme).toBe('dark')
  expect(bg()).toBe('#161413')

  applyThemePreference('light')
  expect(document.documentElement.dataset.theme).toBe('light')
  expect(bg()).toBe('#ffffff')

  applyThemePreference('dark')
  expect(document.documentElement.dataset.theme).toBe('dark')
  expect(bg()).toBe('#161413')

  stop()
})

test.each(['light', 'dark'] as const)('%s active occlusion controls use WCAG AA --accent-fill / --on-accent', (theme) => {
  document.documentElement.dataset.theme = theme
  const btn = document.createElement('button')
  btn.className = 'io-tool-btn is-active'
  btn.textContent = 'Rect'
  document.body.appendChild(btn)
  try {
    expect(contrast(token('--on-accent'), token('--accent-fill'))).toBeGreaterThanOrEqual(4.5)
    expect(getComputedStyle(btn).backgroundColor).not.toBe('rgba(0, 0, 0, 0)')
  } finally {
    btn.remove()
  }
})

test('DECK_PALETTE aligns with iOS RemColor.deckPalette and resolveDeckColor respects stored colors', () => {
  expect(DECK_PALETTE).toEqual([
    '#5a47e8',
    '#1e9b5e',
    '#d97914',
    '#dc2a2f',
    '#3ba0e8',
    '#6f6965',
  ])
  expect(resolveDeckColor('#1e9b5e', 'deck-1')).toBe('#1e9b5e')
  expect(resolveDeckColor('', 'deck-1')).toMatch(/^#[0-9a-f]{6}$/)
  expect(resolveDeckColor(undefined, 'deck-1')).toMatch(/^#[0-9a-f]{6}$/)
})
