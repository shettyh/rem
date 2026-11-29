import { test, expect, afterEach } from 'vitest'
import '../ui/styles.css'

afterEach(() => {
  delete document.documentElement.dataset.theme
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
  ['dark', '#24211f'],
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

test('application chrome uses the system font stack', () => {
  expect(token('--font-sans')).toContain('-apple-system')
})

test('font stacks include non-Latin and CJK system fallbacks alongside bundled Latin fonts', () => {
  const sans = token('--font-sans')
  const serif = token('--font-serif')
  const mono = token('--font-mono')

  expect(sans).toContain('Hiragino Sans')
  expect(sans).toContain('PingFang SC')
  expect(sans).toContain('Apple SD Gothic Neo')
  expect(sans).toContain('Noto Sans CJK JP')

  expect(serif).toContain('Instrument Serif')
  expect(serif).toContain('Hiragino Mincho ProN')
  expect(serif).toContain('Noto Serif CJK JP')

  expect(mono).toContain('Space Mono')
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

test.each(['light', 'dark'] as const)('%s secondary text remains readable on app surfaces', (theme) => {
  document.documentElement.dataset.theme = theme
  for (const foreground of ['--muted', '--faint']) {
    for (const background of ['--bg', '--surface', '--sidebar', '--surface-inset']) {
      expect(
        contrast(token(foreground), token(background)),
        `${foreground} on ${background}`,
      ).toBeGreaterThanOrEqual(4.5)
    }
  }
})
