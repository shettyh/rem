/** Platform detection and OS-appropriate keyboard shortcut formatting. */
export function isMacPlatform(): boolean {
  if (typeof document !== 'undefined') {
    const attr = document.documentElement.dataset.platform
    if (attr === 'mac') return true
    if (attr === 'other') return false
  }
  if (typeof navigator === 'undefined') return false
  return /Mac/.test(navigator.platform || '') || /Mac/.test(navigator.userAgent || '')
}

export interface ShortcutSpec {
  mod?: boolean
  shift?: boolean
  alt?: boolean
  key: string
}

/** Format a keyboard shortcut for the active desktop platform (`⌘K` on macOS, `Ctrl+K` elsewhere). */
export function formatShortcut({ mod = false, shift = false, alt = false, key }: ShortcutSpec): string {
  const mac = isMacPlatform()
  if (mac) {
    const keyGlyph = key === 'Enter' ? '⏎' : key
    return `${alt ? '⌥' : ''}${shift ? '⇧' : ''}${mod ? '⌘' : ''}${keyGlyph}`
  }
  const parts: string[] = []
  if (mod) parts.push('Ctrl')
  if (alt) parts.push('Alt')
  if (shift) parts.push('Shift')
  parts.push(key === '⏎' ? 'Enter' : key)
  return parts.join('+')
}
