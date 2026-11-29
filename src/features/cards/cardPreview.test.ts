import { describe, it, expect } from 'vitest'
import { cardPreview, cardRowPreview, cardSnippet } from './DeckDetailPage'
import { buildClozePreview } from './cloze'
import { composeOcclusionDocument, serializeOcclusionBlock, type OcclusionBlock } from './occlusion'

const ASSET_HASH = 'b'.repeat(64)

describe('cardPreview', () => {
  it('strips leading heading markers', () => {
    expect(cardPreview('## what is the first init function in golang ?')).toBe(
      'what is the first init function in golang ?',
    )
  })

  it('uses the first non-empty line', () => {
    expect(cardPreview('\n\n# Title\nbody')).toBe('Title')
  })

  it('strips inline emphasis and code markers', () => {
    expect(cardPreview('Use **bold**, _italic_ and `code` here')).toBe(
      'Use bold, italic and code here',
    )
  })

  it('keeps only the link text', () => {
    expect(cardPreview('See [the docs](https://example.com)')).toBe('See the docs')
  })

  it('strips list and blockquote markers', () => {
    expect(cardPreview('- first item')).toBe('first item')
    expect(cardPreview('> a quote')).toBe('a quote')
  })

  it('skips code-fence openers and returns the first code line', () => {
    const md = '```rust\nfn main() {\n  println!("hi");\n}\n```'
    expect(cardPreview(md)).toBe('fn main() {')
    expect(cardSnippet(md)).toEqual({ text: 'fn main() {', lang: 'rust' })
  })

  it('handles untagged code fences', () => {
    expect(cardSnippet('```\nplain code\n```')).toEqual({ text: 'plain code', lang: null })
  })

  it('returns an empty string for blank input', () => {
    expect(cardPreview('   \n  ')).toBe('')
  })

  it('cleans image, audio asset links, and ruby furigana syntax', () => {
    expect(cardPreview('![diagram](asset:0123456789abcdef)')).toBe('diagram')
    expect(cardPreview('![](asset:0123456789abcdef)')).toBe('[image]')
    expect(cardPreview('[Audio: hola.mp3](asset:0123456789abcdef)')).toBe('Audio: hola.mp3')
    expect(cardPreview('{答|こた}えに **{丸|まる}** をつける')).toBe('答えに 丸 をつける')
  })
})

describe('cloze-aware card previews', () => {
  const anatomyNote =
    'Name - Vastus Medialis. Origin - Intertrochanteric line, medial lip of linea aspera. Insertion - Quadriceps tendon to patella. Artery - {{c4::Femoral artery}}. Nerve - {{c5::Femoral nerve}}. Action - {{c7::Extends knee}}.'

  it('windows multi-cloze single-line notes around each active cloze with leading ellipsis', () => {
    const c4 = buildClozePreview(anatomyNote, 4)
    const c5 = buildClozePreview(anatomyNote, 5)
    const c7 = buildClozePreview(anatomyNote, 7)

    expect(c4?.text).toBe('…Artery - Femoral artery. Nerve - Femoral nerve. Action - Extends knee.')
    expect(c4?.segments).toEqual([
      { text: '…Artery - ', active: false },
      { text: 'Femoral artery', active: true },
      { text: '. Nerve - Femoral nerve. Action - Extends knee.', active: false },
    ])

    expect(c5?.text).toBe('…Nerve - Femoral nerve. Action - Extends knee.')
    expect(c5?.segments.filter((s) => s.active).map((s) => s.text)).toEqual(['Femoral nerve'])

    expect(c7?.text).toBe('…Action - Extends knee.')
    expect(c7?.segments.filter((s) => s.active).map((s) => s.text)).toEqual(['Extends knee'])

    expect(cardPreview(anatomyNote, 4)).toBe(c4?.text)
    expect(cardPreview(anatomyNote, 5)).toBe(c5?.text)
    expect(cardPreview(anatomyNote, 7)).toBe(c7?.text)
  })

  it('windows multi-line cloze notes to the active line instead of repeating line 1', () => {
    const multiLine = [
      '## Vastus Medialis',
      '**Origin** - Intertrochanteric line and medial lip of linea aspera',
      '**Insertion** - Quadriceps tendon to patella',
      '**Artery** - {{c4::**Femoral** artery::vessel}}',
      '**Nerve** - {{c5::Femoral nerve}}',
    ].join('\n')

    const c4 = buildClozePreview(multiLine, 4)
    expect(c4?.text).toBe('…Artery - Femoral artery · Nerve - Femoral nerve')
    expect(c4?.segments).toEqual([
      { text: '…Artery - ', active: false },
      { text: 'Femoral artery', active: true },
      { text: ' · Nerve - Femoral nerve', active: false },
    ])
  })

  it('keeps the full opening prefix with no leading ellipsis when the active cloze is near the start', () => {
    const shortNote = 'The {{c1::mitochondria}} is the powerhouse of the cell.'
    const preview = buildClozePreview(shortNote, 1)
    expect(preview?.text).toBe('The mitochondria is the powerhouse of the cell.')
    expect(preview?.segments).toEqual([
      { text: 'The ', active: false },
      { text: 'mitochondria', active: true },
      { text: ' is the powerhouse of the cell.', active: false },
    ])
  })

  it('highlights multiple spans sharing the same active cloze index', () => {
    const dual = 'Both {{c1::actin}} and {{c1::myosin}} drive skeletal muscle contraction.'
    const preview = buildClozePreview(dual, 1)
    expect(preview?.segments.filter((s) => s.active).map((s) => s.text)).toEqual([
      'actin',
      'myosin',
    ])
  })

  it('snaps to a clean word boundary when windowing inside a long clause without punctuation', () => {
    const longClause =
      'When implementing a lock-free ring buffer in systems programming you must use {{c2::acquire-release}} memory ordering across threads'
    const preview = buildClozePreview(longClause, 2)
    expect(preview?.text.startsWith('…')).toBe(true)
    expect(preview?.text).toContain('acquire-release')
    expect(preview?.text.startsWith('…rogramming')).toBe(false)
    expect(preview?.segments.find((s) => s.active)?.text).toBe('acquire-release')
  })

  it('never splits UTF-16 surrogate pairs (emoji / supplementary CJK) on non-spaced window cuts', () => {
    // Odd leading ASCII char + repeated astral-plane emoji (2 UTF-16 code units each) forces
    // both `target = activeStart - leadingContext` and `winStart + maxLength` onto mid-surrogate offsets.
    const prefix = `x${'🧬'.repeat(25)}` // 1 + 50 = 51 UTF-16 units (no spaces)
    const suffix = `${'🫀'.repeat(40)}𠀀𠀁𠀂` // astral emoji + supplementary CJK Extension B
    const note = `${prefix}{{c2::右心室}}${suffix}`

    const preview = buildClozePreview(note, 2, {
      maxLeadingWithoutEllipsis: 20,
      leadingContext: 15, // 51 - 15 = 36 -> lands on low surrogate of 🧬 (aligned to 37)
      maxLength: 28, // 37 + 28 = 65 -> lands right after high surrogate of 🫀 at 64 (aligned to 64)
    })

    expect(preview).not.toBeNull()
    expect(preview!.text.startsWith('…')).toBe(true)
    expect(preview!.text.endsWith('…')).toBe(true)
    expect(preview!.segments.find((s) => s.active)?.text).toBe('右心室')

    // Verify zero lone UTF-16 surrogates in combined text and every segment
    const hasLoneSurrogate = (str: string) => {
      for (let i = 0; i < str.length; i += 1) {
        const c = str.charCodeAt(i)
        if (c >= 0xd800 && c <= 0xdbff) {
          const next = i + 1 < str.length ? str.charCodeAt(i + 1) : 0
          if (next < 0xdc00 || next > 0xdfff) return true
          i += 1
        } else if (c >= 0xdc00 && c <= 0xdfff) {
          return true
        }
      }
      return false
    }
    expect(hasLoneSurrogate(preview!.text)).toBe(false)
    for (const seg of preview!.segments) {
      expect(hasLoneSurrogate(seg.text)).toBe(false)
    }
  })

  it('returns null for missing index, empty cloze answer, or cloze inside code spans', () => {
    expect(buildClozePreview('Plain text', 1)).toBeNull()
    expect(buildClozePreview('Prefix {{c1::answer}}', null)).toBeNull()
    expect(buildClozePreview('Prefix {{c1::}} suffix', 1)).toBeNull()
    expect(buildClozePreview('Code `{{c1::ignored}}` only', 1)).toBeNull()
  })
})

describe('cardRowPreview for image occlusion and cloze cards', () => {
  const ioEnhancedBlock: OcclusionBlock = {
    v: 1,
    image: `asset:${ASSET_HASH}`,
    mode: 'hide-all',
    masks: [
      { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.3, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.5, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.7, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.1, y: 0.4, w: 0.15, h: 0.1 },
    ],
  }

  it('promotes back text on untitled occlusion-only cards and suppresses redundant IO 1 badge', () => {
    const preview = cardRowPreview(
      {
        front: serializeOcclusionBlock(ioEnhancedBlock),
        back: 'Femoral triangle boundaries and contents',
        clozeIndex: 1,
      },
      1,
    )

    expect(preview.badge).toBeNull()
    expect(preview.occlusionAssetHash).toBe(ASSET_HASH)
    expect(preview.frontSegments).toEqual([
      { text: 'Femoral triangle boundaries and contents', active: false },
    ])
    expect(preview.backText).toBe('Image occlusion · 5 masks')
    expect(preview.backLang).toBeNull()
  })

  it('falls back to clean bracket-free mask count when untitled IO card also has empty back', () => {
    const preview = cardRowPreview(
      {
        front: serializeOcclusionBlock(ioEnhancedBlock),
        back: '',
        clozeIndex: 1,
      },
      1,
    )

    expect(preview.badge).toBeNull()
    expect(preview.frontSegments).toEqual([{ text: 'Image occlusion · 5 masks', active: false }])
    expect(preview.backText).toBe('')
  })

  it('keeps header title and IO ordinal badges on multi-card native occlusion notes', () => {
    const titled = composeOcclusionDocument('## Anterior Thigh Muscles', {
      ...ioEnhancedBlock,
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.2, h: 0.1 },
        { id: 2, type: 'rect', x: 0.4, y: 0.1, w: 0.2, h: 0.1 },
      ],
    })
    const card1 = cardRowPreview({ front: titled, back: 'Netter plate 481', clozeIndex: 1 }, 2)
    const card2 = cardRowPreview({ front: titled, back: 'Netter plate 481', clozeIndex: 2 }, 2)

    expect(card1.badge).toBe('IO 1')
    expect(card2.badge).toBe('IO 2')
    expect(card1.frontSegments).toEqual([{ text: 'Anterior Thigh Muscles', active: false }])
    expect(card1.backText).toBe('Netter plate 481')
  })

  it('uses alt text when an occlusion block has alt but no header', () => {
    const withAlt = serializeOcclusionBlock({ ...ioEnhancedBlock, alt: 'Knee Ligaments' })
    const preview = cardRowPreview({ front: withAlt, back: 'ACL vs PCL', clozeIndex: 1 }, 1)

    expect(preview.frontSegments).toEqual([{ text: 'Image occlusion: Knee Ligaments', active: false }])
    expect(preview.backText).toBe('ACL vs PCL')
  })
})
