import { describe, expect, it } from 'vitest'
import {
  MAX_DECK_ICON_BYTES,
  extractPastedEmoji,
  isEmojiGrapheme,
  normalizeOptionalDeckIcon,
  segmentGraphemesFallback,
  validateDeckIcon,
} from './deckIcon'
import { EMOJI_CATEGORIES, loadRecentEmojis, searchEmojiCatalog } from '../ui/emojiCatalog'
import { MemoryStorage } from '../test/memoryStorage'

describe('validateDeckIcon', () => {
  it('accepts single emoji, 35-byte and 41-byte ZWJ sequences, flags, subdivision flags, keycaps, and VS16 pictographs', () => {
    expect(MAX_DECK_ICON_BYTES).toBe(64)
    expect(validateDeckIcon('🦀')).toBe('🦀')
    expect(validateDeckIcon('  🇯🇵  ')).toBe('🇯🇵')
    expect(validateDeckIcon('👩‍⚕️')).toBe('👩‍⚕️')
    expect(validateDeckIcon('👩🏽‍❤️‍💋‍👨🏾')).toBe('👩🏽‍❤️‍💋‍👨🏾')
    expect(validateDeckIcon('👨🏻‍👩🏼‍👧🏽‍👦🏾')).toBe('👨🏻‍👩🏼‍👧🏽‍👦🏾')
    expect(validateDeckIcon('🏴󠁧󠁢󠁥󠁮󠁧󠁿')).toBe('🏴󠁧󠁢󠁥󠁮󠁧󠁿')
    expect(validateDeckIcon('1️⃣')).toBe('1️⃣')
    expect(validateDeckIcon('#️⃣')).toBe('#️⃣')
    expect(validateDeckIcon('*️⃣')).toBe('*️⃣')
    expect(validateDeckIcon('©️')).toBe('©️')
    expect(validateDeckIcon('✏️')).toBe('✏️')
    expect(validateDeckIcon('☀️')).toBe('☀️')
  })

  it('rejects blank, multi-grapheme, control, BiDi/Cf/BOM/invisible, non-emoji, and oversized inputs', () => {
    expect(() => validateDeckIcon('')).toThrow(/blank/i)
    expect(() => validateDeckIcon('   ')).toThrow(/blank/i)
    expect(() => validateDeckIcon('🦀🔥')).toThrow(/single grapheme/i)
    expect(() => validateDeckIcon('ab')).toThrow(/single grapheme/i)
    expect(() => validateDeckIcon('\u0007')).toThrow(/control/i)
    // Exceeds 64 UTF-8 bytes
    expect(() => validateDeckIcon(`a${'\u0301'.repeat(35)}`)).toThrow(/64 bytes/i)

    // BiDi, Cf, BOM, C1 NEL, invisible fillers, lone ZWJ / VS16 / skin tone / regional indicator
    for (const bad of [
      '\u0085',
      '\u0085🦀',
      '🦀\u0085',
      '\u200B',
      '\u200C',
      '\u200E',
      '\u200F',
      '\u202A',
      '\u202E',
      '\u2060',
      '\u2066',
      '\uFEFF',
      '\uFEFF🦀',
      '🦀\uFEFF',
      '🦀\u200B',
      '🦀\u200C',
      '🦀\u202E',
      '\u00AD',
      '\u034F',
      '🦀\u034F',
      '\u3164',
      '\u200D',
      '🦀\u200D',
      '\u200D🦀',
      '🦀\u200D\u200D🔥',
      '\uFE0F',
      '🦀\uFE0E',
      '🏽',
      '🇯',
      '🦀\u{E0061}',
      '\u{E0067}\u{E007F}',
      '🏴\u{E007F}',
      '🏴\u{E0067}\u{E007F}\u{E007F}',
      '🏴\u200D🦀\u{E007F}',
      '🦀\u20E3',
      '🦀\uFF9E',
      '🦀\u0E33',
    ]) {
      expect(() => validateDeckIcon(bad), `should reject ${JSON.stringify(bad)}`).toThrow()
      expect(isEmojiGrapheme(bad), `isEmojiGrapheme should reject ${JSON.stringify(bad)}`).toBe(false)
    }

    // Non-emoji graphemes, bare text symbols, Zalgo, PUA
    for (const nonEmoji of ['a', '1', '<', '©', '®', '™', 'ℹ', '\u0301', 'a\u0301\u0302', '🦀\u0301', '\uE000']) {
      expect(() => validateDeckIcon(nonEmoji), `should reject ${JSON.stringify(nonEmoji)}`).toThrow()
    }
  })

  it('normalizeOptionalDeckIcon drops invalid values instead of throwing', () => {
    expect(normalizeOptionalDeckIcon('🧬')).toBe('🧬')
    expect(normalizeOptionalDeckIcon('  🦀 ')).toBe('🦀')
    expect(normalizeOptionalDeckIcon('👩🏽‍❤️‍💋‍👨🏾')).toBe('👩🏽‍❤️‍💋‍👨🏾')
    expect(normalizeOptionalDeckIcon('')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('a')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('®')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('\uFEFF🦀')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('\u202E')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('too many')).toBeUndefined()
    expect(normalizeOptionalDeckIcon(123)).toBeUndefined()
  })
})

describe('extractPastedEmoji & segmentGraphemesFallback', () => {
  it('extracts the first literal emoji grapheme cluster', () => {
    expect(extractPastedEmoji('🦀')).toBe('🦀')
    expect(extractPastedEmoji('👩‍⚕️')).toBe('👩‍⚕️')
    expect(extractPastedEmoji('👩🏽‍❤️‍💋‍👨🏾')).toBe('👩🏽‍❤️‍💋‍👨🏾')
    expect(extractPastedEmoji('🏴󠁧󠁢󠁥󠁮󠁧󠁿')).toBe('🏴󠁧󠁢󠁥󠁮󠁧󠁿')
    expect(extractPastedEmoji('🇯🇵')).toBe('🇯🇵')
    expect(extractPastedEmoji('🧬 biology')).toBe('🧬')
    expect(extractPastedEmoji('1️⃣')).toBe('1️⃣')
    expect(extractPastedEmoji('©️ 2026')).toBe('©️')
    expect(extractPastedEmoji('✏️ notes')).toBe('✏️')
  })

  it('returns null for plain text search queries and bare text symbols', () => {
    expect(extractPastedEmoji('')).toBeNull()
    expect(extractPastedEmoji('rust')).toBeNull()
    expect(extractPastedEmoji('japanese kanji')).toBeNull()
    expect(extractPastedEmoji('123')).toBeNull()
    expect(extractPastedEmoji('Rust®')).toBeNull()
    expect(extractPastedEmoji('© 2026')).toBeNull()
    expect(extractPastedEmoji('Brand™')).toBeNull()
    expect(extractPastedEmoji('info ℹ')).toBeNull()
  })

  it('segments multi-codepoint emoji clusters cleanly when Intl.Segmenter is unavailable', () => {
    expect(segmentGraphemesFallback('👩🏽‍❤️‍💋‍👨🏾')).toEqual(['👩🏽‍❤️‍💋‍👨🏾'])
    expect(segmentGraphemesFallback('🏴󠁧󠁢󠁥󠁮󠁧󠁿')).toEqual(['🏴󠁧󠁢󠁥󠁮󠁧󠁿'])
    expect(segmentGraphemesFallback('🇯🇵')).toEqual(['🇯🇵'])
    expect(segmentGraphemesFallback('1️⃣')).toEqual(['1️⃣'])
    expect(segmentGraphemesFallback('🦀🔥')).toEqual(['🦀', '🔥'])
  })
})

describe('emojiCatalog', () => {
  it('contains 152 unique valid single-emoji deck icons passing both isEmojiGrapheme and validateDeckIcon', () => {
    const seen = new Set<string>()
    for (const category of EMOJI_CATEGORIES) {
      expect(category.items.length).toBeGreaterThan(0)
      for (const entry of category.items) {
        expect(isEmojiGrapheme(entry.emoji)).toBe(true)
        expect(validateDeckIcon(entry.emoji)).toBe(entry.emoji)
        expect(seen.has(entry.emoji)).toBe(false)
        seen.add(entry.emoji)
      }
    }
    expect(seen.size).toBe(152)
  })

  it('finds entries by name and keyword tokens', () => {
    expect(searchEmojiCatalog('rust').some((e) => e.emoji === '🦀')).toBe(true)
    expect(searchEmojiCatalog('japan').some((e) => e.emoji === '🇯🇵')).toBe(true)
    expect(searchEmojiCatalog('dna').some((e) => e.emoji === '🧬')).toBe(true)
  })

  it('filters poisoned non-emoji and invisible recent entries from localStorage', () => {
    const storageKey = 'rem:recent-deck-emojis'
    const original = globalThis.localStorage
    const store = new Map<string, string>([
      [
        storageKey,
        JSON.stringify(['🦀', 'a', '®', '\u202E', '\u200B', '\uFEFF🦀', '👩🏽‍❤️‍💋‍👨🏾', '🦀']),
      ],
    ])
    Object.defineProperty(globalThis, 'localStorage', {
      configurable: true,
      value: {
        getItem: (k: string) => store.get(k) ?? null,
        setItem: (k: string, v: string) => store.set(k, v),
        removeItem: (k: string) => store.delete(k),
      },
    })
    try {
      expect(loadRecentEmojis()).toEqual(['🦀', '👩🏽‍❤️‍💋‍👨🏾'])
    } finally {
      Object.defineProperty(globalThis, 'localStorage', {
        configurable: true,
        value: original,
      })
    }
  })
})

describe('MemoryStorage deck icon lifecycle', () => {
  it('creates, updates, clears, searches, summarizes, and imports deck icons', async () => {
    const storage = new MemoryStorage()
    const rust = await storage.createDeck('Rust', '🦀')
    const plain = await storage.createDeck('Plain')
    const blankIcon = await storage.createDeck('Blank Icon', '   ')
    expect(rust.icon).toBe('🦀')
    expect('icon' in plain).toBe(false)
    expect('icon' in blankIcon).toBe(false)

    await storage.createCard(rust.id, 'Ownership', 'Single owner at a time')
    const hits = await storage.searchCards('Ownership')
    expect(hits[0]?.deckIcon).toBe('🦀')

    const summary = await storage.getTodaySummary()
    expect(summary.decks.find((d) => d.id === rust.id)?.icon).toBe('🦀')
    expect(summary.decks.find((d) => d.id === plain.id)?.icon).toBeUndefined()

    // Rename without touching icon preserves icon
    await storage.updateDeck(rust.id, { name: 'Rust Lang' })
    expect((await storage.getDeck(rust.id))?.icon).toBe('🦀')

    // Update icon to a 35-byte skin-toned ZWJ emoji
    await storage.updateDeck(rust.id, { icon: '👩🏽‍❤️‍💋‍👨🏾' })
    expect((await storage.getDeck(rust.id))?.icon).toBe('👩🏽‍❤️‍💋‍👨🏾')

    // Clear icon with null
    await storage.updateDeck(rust.id, { icon: null })
    const cleared = await storage.getDeck(rust.id)
    expect(cleared?.icon).toBeUndefined()
    expect('icon' in cleared!).toBe(false)

    // Invalid icons rejected
    await expect(storage.createDeck('Bad', 'ab')).rejects.toThrow(/single grapheme/i)
    await expect(storage.createDeck('Bad ASCII', 'a')).rejects.toThrow(/emoji/i)
    await expect(storage.createDeck('Bad BOM', '\uFEFF')).rejects.toThrow()
  })
})
