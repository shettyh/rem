/** Maximum UTF-8 byte length for a deck icon (matches `rem-core::validate_deck_icon`). */
export const MAX_DECK_ICON_BYTES = 64

const EDGE_WHITESPACE_RE =
  /^(?:(?!\u0085)\p{White_Space})+|(?:(?!\u0085)\p{White_Space})+$/gu
const CONTROL_CHAR_RE = /\p{Cc}/u
const FORMAT_CHAR_RE = /\p{Cf}/u
const COMBINING_MARK_RE = /\p{M}/u
const DISALLOWED_INVISIBLE_RE = /[\u034F\u115F\u1160\u3164\uFFA0\uFE0E]/u
const EMOJI_PRESENTATION_RE = /\p{Emoji_Presentation}/u
const EXTENDED_PICTOGRAPHIC_RE = /\p{Extended_Pictographic}/u
const EMOJI_MODIFIER_RE = /\p{Emoji_Modifier}/u
const FLAG_PAIR_RE = /^\p{Regional_Indicator}{2}$/u
const KEYCAP_RE = /^[#*0-9]\uFE0F?\u20E3$/u
const SUBDIVISION_FLAG_RE = /^\u{1F3F4}[\u{E0020}-\u{E007E}]+\u{E007F}$/u
const FALLBACK_GRAPHEME_RE =
  /\p{Regional_Indicator}{2}|[#*0-9]\uFE0F?\u20E3|\u{1F3F4}[\u{E0020}-\u{E007E}]+\u{E007F}|(?:\p{Extended_Pictographic}(?:\uFE0F|\p{Emoji_Modifier})?)(?:\u200D\p{Extended_Pictographic}(?:\uFE0F|\p{Emoji_Modifier})?)*|\P{M}\p{M}*|[\s\S]/gu

const utf8Encoder = new TextEncoder()
const graphemeSegmenter =
  typeof Intl !== 'undefined' && 'Segmenter' in Intl
    ? new Intl.Segmenter(undefined, { granularity: 'grapheme' })
    : null

/** Trim Unicode White_Space at both ends (matching Rust `str::trim()`, without stripping U+FEFF). */
export function trimDeckIconWhitespace(raw: string): string {
  return raw.replace(EDGE_WHITESPACE_RE, '')
}

/** Emoji-aware fallback grapheme segmentation when `Intl.Segmenter` is unavailable. */
export function segmentGraphemesFallback(text: string): string[] {
  if (!text) return []
  return text.match(FALLBACK_GRAPHEME_RE) ?? Array.from(text)
}

/** Split a string into Unicode extended grapheme clusters. */
export function segmentGraphemes(text: string): string[] {
  if (!text) return []
  if (graphemeSegmenter) {
    return Array.from(graphemeSegmenter.segment(text), (part) => part.segment)
  }
  return segmentGraphemesFallback(text)
}

function isSubdivisionTagCodePoint(cp: number): boolean {
  return cp >= 0xe0020 && cp <= 0xe007f
}

function hasDisallowedFormatOrInvisible(text: string): boolean {
  if (DISALLOWED_INVISIBLE_RE.test(text)) return true
  if (text.startsWith('\u200D') || text.endsWith('\u200D') || text.includes('\u200D\u200D')) {
    return true
  }
  const isValidKeycap = KEYCAP_RE.test(text)
  const isValidSubdivisionFlag = SUBDIVISION_FLAG_RE.test(text)
  for (const ch of text) {
    if (COMBINING_MARK_RE.test(ch) && ch !== '\uFE0F' && !(isValidKeycap && ch === '\u20E3')) {
      return true
    }
    if (!FORMAT_CHAR_RE.test(ch)) continue
    if (ch === '\u200D') continue
    const cp = ch.codePointAt(0)
    if (isValidSubdivisionFlag && cp !== undefined && isSubdivisionTagCodePoint(cp)) continue
    return true
  }
  return false
}

/**
 * Validate and normalize a single-emoji deck icon.
 * Matches `rem-core::validate_deck_icon`: trims Unicode whitespace (without stripping BOM),
 * rejects empty strings, inputs longer than 64 UTF-8 bytes, control/BiDi/invisible format
 * characters, != 1 extended grapheme cluster, and non-emoji graphemes.
 */
export function validateDeckIcon(raw: string): string {
  const trimmed = trimDeckIconWhitespace(raw)
  if (!trimmed) {
    throw new Error('deck icon must not be blank')
  }
  if (utf8Encoder.encode(trimmed).length > MAX_DECK_ICON_BYTES) {
    throw new Error(`deck icon must be at most ${MAX_DECK_ICON_BYTES} bytes`)
  }
  if (CONTROL_CHAR_RE.test(trimmed)) {
    throw new Error('deck icon must not contain control characters')
  }
  if (hasDisallowedFormatOrInvisible(trimmed)) {
    throw new Error('deck icon must not contain invisible or format characters')
  }
  if (segmentGraphemes(trimmed).length !== 1) {
    throw new Error('deck icon must be a single grapheme cluster')
  }
  if (!isEmojiGrapheme(trimmed)) {
    throw new Error('deck icon must be an emoji')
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

/**
 * Whether a single grapheme cluster is a valid emoji:
 * - regional-indicator flag pair,
 * - keycap sequence (`[#*0-9]\uFE0F?\u20E3`),
 * - subdivision flag tag sequence (`\u{1F3F4}[\u{E0020}-\u{E007E}]+\u{E007F}`), or
 * - pictograph / ZWJ / skin-tone / VS16 sequence whose every codepoint is whitelisted
 *   and contains an emoji-presented pictograph, VS16, or skin-tone modifier.
 */
export function isEmojiGrapheme(grapheme: string): boolean {
  if (!grapheme || CONTROL_CHAR_RE.test(grapheme)) {
    return false
  }
  if (FLAG_PAIR_RE.test(grapheme) || KEYCAP_RE.test(grapheme) || SUBDIVISION_FLAG_RE.test(grapheme)) {
    return true
  }
  if (grapheme.startsWith('\u200D') || grapheme.endsWith('\u200D') || grapheme.includes('\u200D\u200D')) {
    return false
  }

  let hasExtendedPictographic = false
  let hasEmojiPresentation = false
  let hasVs16 = false
  let hasSkinTone = false

  for (const ch of grapheme) {
    if (EXTENDED_PICTOGRAPHIC_RE.test(ch)) {
      hasExtendedPictographic = true
      if (EMOJI_PRESENTATION_RE.test(ch)) {
        hasEmojiPresentation = true
      }
    } else if (ch === '\uFE0F') {
      hasVs16 = true
    } else if (EMOJI_MODIFIER_RE.test(ch)) {
      hasSkinTone = true
    } else if (ch === '\u200D') {
      // Allowed between emoji components (leading/trailing/consecutive already rejected).
    } else {
      return false
    }
  }

  return hasExtendedPictographic && (hasEmojiPresentation || hasVs16 || hasSkinTone)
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
