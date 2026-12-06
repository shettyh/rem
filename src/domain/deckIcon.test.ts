import { describe, expect, it } from 'vitest'
import {
  extractPastedEmoji,
  normalizeOptionalDeckIcon,
  validateDeckIcon,
} from './deckIcon'
import { EMOJI_CATEGORIES, searchEmojiCatalog } from '../ui/emojiCatalog'
import { MemoryStorage } from '../test/memoryStorage'

describe('validateDeckIcon', () => {
  it('accepts single emoji, ZWJ sequences, flags, and trims surrounding whitespace', () => {
    expect(validateDeckIcon('🦀')).toBe('🦀')
    expect(validateDeckIcon('  🇯🇵  ')).toBe('🇯🇵')
    expect(validateDeckIcon('👩‍⚕️')).toBe('👩‍⚕️')
    expect(validateDeckIcon('1️⃣')).toBe('1️⃣')
  })

  it('rejects blank, multi-grapheme, control-character, and oversized inputs', () => {
    expect(() => validateDeckIcon('')).toThrow(/blank/i)
    expect(() => validateDeckIcon('   ')).toThrow(/blank/i)
    expect(() => validateDeckIcon('🦀🔥')).toThrow(/single grapheme/i)
    expect(() => validateDeckIcon('ab')).toThrow(/single grapheme/i)
    expect(() => validateDeckIcon('\u0007')).toThrow(/control/i)
    // 33-byte synthetic single grapheme (combining marks exceeding 32 UTF-8 bytes)
    expect(() => validateDeckIcon(`a${'\u0301'.repeat(20)}`)).toThrow(/32 bytes/i)
  })

  it('normalizeOptionalDeckIcon drops invalid values instead of throwing', () => {
    expect(normalizeOptionalDeckIcon('🧬')).toBe('🧬')
    expect(normalizeOptionalDeckIcon('  🦀 ')).toBe('🦀')
    expect(normalizeOptionalDeckIcon('')).toBeUndefined()
    expect(normalizeOptionalDeckIcon('too many')).toBeUndefined()
    expect(normalizeOptionalDeckIcon(123)).toBeUndefined()
  })
})

describe('extractPastedEmoji', () => {
  it('extracts the first literal emoji grapheme cluster', () => {
    expect(extractPastedEmoji('🦀')).toBe('🦀')
    expect(extractPastedEmoji('👩‍⚕️')).toBe('👩‍⚕️')
    expect(extractPastedEmoji('🇯🇵')).toBe('🇯🇵')
    expect(extractPastedEmoji('🧬 biology')).toBe('🧬')
    expect(extractPastedEmoji('1️⃣')).toBe('1️⃣')
  })

  it('returns null for plain text search queries', () => {
    expect(extractPastedEmoji('')).toBeNull()
    expect(extractPastedEmoji('rust')).toBeNull()
    expect(extractPastedEmoji('japanese kanji')).toBeNull()
    expect(extractPastedEmoji('123')).toBeNull()
  })
})

describe('emojiCatalog', () => {
  it('contains only valid, unique single-grapheme deck icons', () => {
    const seen = new Set<string>()
    for (const category of EMOJI_CATEGORIES) {
      expect(category.items.length).toBeGreaterThan(0)
      for (const entry of category.items) {
        expect(validateDeckIcon(entry.emoji)).toBe(entry.emoji)
        expect(seen.has(entry.emoji)).toBe(false)
        seen.add(entry.emoji)
      }
    }
  })

  it('finds entries by name and keyword tokens', () => {
    expect(searchEmojiCatalog('rust').some((e) => e.emoji === '🦀')).toBe(true)
    expect(searchEmojiCatalog('japan').some((e) => e.emoji === '🇯🇵')).toBe(true)
    expect(searchEmojiCatalog('dna').some((e) => e.emoji === '🧬')).toBe(true)
  })
})

describe('MemoryStorage deck icon lifecycle', () => {
  it('creates, updates, clears, searches, summarizes, and imports deck icons', async () => {
    const storage = new MemoryStorage()
    const rust = await storage.createDeck('Rust', '🦀')
    const plain = await storage.createDeck('Plain')
    expect(rust.icon).toBe('🦀')
    expect('icon' in plain).toBe(false)

    await storage.createCard(rust.id, 'Ownership', 'Single owner at a time')
    const hits = await storage.searchCards('Ownership')
    expect(hits[0]?.deckIcon).toBe('🦀')

    const summary = await storage.getTodaySummary()
    expect(summary.decks.find((d) => d.id === rust.id)?.icon).toBe('🦀')
    expect(summary.decks.find((d) => d.id === plain.id)?.icon).toBeUndefined()

    // Rename without touching icon preserves icon
    await storage.updateDeck(rust.id, { name: 'Rust Lang' })
    expect((await storage.getDeck(rust.id))?.icon).toBe('🦀')

    // Update icon to a ZWJ emoji
    await storage.updateDeck(rust.id, { icon: '👩‍💻' })
    expect((await storage.getDeck(rust.id))?.icon).toBe('👩‍💻')

    // Clear icon with null
    await storage.updateDeck(rust.id, { icon: null })
    const cleared = await storage.getDeck(rust.id)
    expect(cleared?.icon).toBeUndefined()
    expect('icon' in cleared!).toBe(false)

    // Invalid icon rejected
    await expect(storage.createDeck('Bad', 'ab')).rejects.toThrow(/single grapheme/i)
  })
})
