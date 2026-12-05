/** Stable accent color per deck aligned with iOS `RemColor.deckPalette`. */
export const DECK_PALETTE = [
  '#5a47e8',
  '#1e9b5e',
  '#d97914',
  '#dc2a2f',
  '#3ba0e8',
  '#6f6965',
]

export function deckColor(id: string): string {
  let h = 0
  for (let i = 0; i < id.length; i++) h = (Math.imul(h, 31) + id.charCodeAt(i)) >>> 0
  return DECK_PALETTE[h % DECK_PALETTE.length]
}

export function resolveDeckColor(color: string | null | undefined, id: string): string {
  const trimmed = color?.trim()
  return trimmed && /^#[0-9a-fA-F]{6}$/.test(trimmed) ? trimmed : deckColor(id)
}
