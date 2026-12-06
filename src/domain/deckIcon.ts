/** Maximum UTF-8 byte length for a deck icon (matches `rem-core::validate_deck_icon`). */
export const MAX_DECK_ICON_BYTES = 32

const CONTROL_CHAR_RE = /\p{Cc}/u
const EXTENDED_PICTOGRAPHIC_RE = /\p{Extended_Pictographic}/u
const FLAG_PAIR_RE = /\p{Regional_Indicator}{2}/u
const KEYCAP_RE = /^[#*0-9]\uFE0F?\u20E3$/u

const utf8Encoder = new TextEncoder()
const graphemeSegmenter =
  typeof Intl !== 'undefined' && 'Segmenter' in Intl
    ? new Intl.Segmenter(undefined, { granularity: 'grapheme' })
    : null

/** Split a string into Unicode extended grapheme clusters. */
export function segmentGraphemes(text: string): string[] {
  if (!text) return []
  if (graphemeSegmenter) {
    return Array.from(graphemeSegmenter.segment(text), (part) => part.segment)
  }
  return Array.from(text)
}

/**
 * Validate and normalize a single-grapheme deck icon.
 * Matches `rem-core::validate_deck_icon`: trims whitespace, rejects empty strings,
 * inputs longer than 32 UTF-8 bytes, control characters, or != 1 grapheme cluster.
 */
export function validateDeckIcon(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed) {
    throw new Error('deck icon must not be blank')
  }
  if (utf8Encoder.encode(trimmed).length > MAX_DECK_ICON_BYTES) {
    throw new Error('deck icon must be at most 32 bytes')
  }
  if (CONTROL_CHAR_RE.test(trimmed)) {
    throw new Error('deck icon must not contain control characters')
  }
  if (segmentGraphemes(trimmed).length !== 1) {
    throw new Error('deck icon must be a single grapheme cluster')
  }
  return trimmed
}

/** Parse an untrusted optional icon (e.g. from a JSON backup), dropping invalid values. */
export function normalizeOptionalDeckIcon(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  try {
    return validateDeckIcon(raw)
  } catch {
    return undefined
  }
}

/** Whether a single grapheme cluster is an emoji (pictograph, flag pair, or keycap). */
export function isEmojiGrapheme(grapheme: string): boolean {
  return (
    EXTENDED_PICTOGRAPHIC_RE.test(grapheme) ||
    FLAG_PAIR_RE.test(grapheme) ||
    KEYCAP_RE.test(grapheme)
  )
}

/**
 * Extract and validate the first literal emoji grapheme cluster from pasted/typed text
 * (e.g. inserted via macOS `⌃⌘Space` or Windows `Win+.`). Returns null for plain search words.
 */
export function extractPastedEmoji(raw: string): string | null {
  for (const grapheme of segmentGraphemes(raw)) {
    if (!isEmojiGrapheme(grapheme)) continue
    try {
      return validateDeckIcon(grapheme)
    } catch {
      continue
    }
  }
  return null
}
