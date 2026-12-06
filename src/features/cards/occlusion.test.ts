import { describe, expect, it } from 'vitest'
import { forAll, pick, randBool, randInt, randString } from '../../test/prop'
import {
  MIN_MASK_EXTENT,
  composeOcclusionDocument,
  extractOcclusionDocument,
  extractOcclusionIndices,
  extractSiblingCardIndices,
  formatOcclusionLabel,
  hasImageOcclusion,
  nextOcclusionMaskId,
  occlusionBadgeLabel,
  parseOcclusionBlocks,
  parseOcclusionJson,
  sanitizeHeaderBeforeOcclusion,
  sanitizeOcclusionMask,
  serializeOcclusionBlock,
  splitMarkdownOcclusion,
  stripOcclusionMarkup,
  type OcclusionBlock,
} from './occlusion'
import { cardSnippet } from './DeckDetailPage'

const HASH = 'a'.repeat(64)

describe('image occlusion markdown helpers', () => {
  it('parses, sanitizes, and round-trips valid rem-occlusion blocks', () => {
    const block: OcclusionBlock = {
      v: 1,
      image: `asset:${HASH}`,
      mode: 'hide-all',
      alt: 'CPU Pipeline',
      masks: [
        { id: 2, type: 'ellipse', x: 0.5, y: 0.4, w: 0.25, h: 0.15 },
        { id: 1, type: 'rect', x: 0.123456, y: 0.2, w: 0.3, h: 0.1 },
        { id: 1, type: 'rect', x: 0.1, y: 0.35, w: 0.2, h: 0.1 },
      ],
    }

    const md = composeOcclusionDocument('CPU Pipeline', block, 'See Hennessy & Patterson')
    expect(hasImageOcclusion(md)).toBe(true)
    expect(extractOcclusionIndices(md)).toEqual([1, 2])
    expect(extractSiblingCardIndices(md)).toEqual([1, 2])
    expect(nextOcclusionMaskId(block.masks)).toBe(3)

    const doc = extractOcclusionDocument(md)
    expect(doc).not.toBeNull()
    expect(doc?.header).toBe('CPU Pipeline')
    expect(doc?.footer).toBe('See Hennessy & Patterson')
    expect(doc?.block.masks[1].x).toBe(0.1235)

    const segments = splitMarkdownOcclusion(md)
    expect(segments.map((s) => s.kind)).toEqual(['markdown', 'occlusion', 'markdown'])
  })

  it('rejects non-asset URLs, unsupported versions, and tiny/invalid masks', () => {
    expect(
      parseOcclusionJson(
        JSON.stringify({
          v: 1,
          image: 'https://example.com/x.png',
          masks: [{ id: 1, x: 0.1, y: 0.1, w: 0.2, h: 0.2 }],
        }),
      ),
    ).toBeNull()

    expect(
      parseOcclusionJson(
        JSON.stringify({
          v: 2,
          image: `asset:${HASH}`,
          masks: [{ id: 1, x: 0.1, y: 0.1, w: 0.2, h: 0.2 }],
        }),
      ),
    ).toBeNull()

    const sanitized = parseOcclusionJson(
      JSON.stringify({
        v: 1,
        image: `asset:${HASH}`,
        masks: [
          { id: 0, x: 0.1, y: 0.1, w: 0.2, h: 0.2 },
          { id: 1, x: -0.5, y: 0.85, w: 0.4, h: 0.4 },
          { id: 2, x: 0.1, y: 0.1, w: 0.0005, h: 0.2 },
        ],
      }),
    )
    expect(sanitized?.masks).toEqual([
      { id: 1, type: 'rect', x: 0, y: 0.85, w: 0.4, h: 0.15 },
    ])
  })

  it('produces readable previews and strips raw JSON from card snippets', () => {
    const block: OcclusionBlock = {
      v: 1,
      image: `asset:${HASH}`,
      mode: 'hide-one',
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.2, h: 0.2 },
        { id: 2, type: 'ellipse', x: 0.5, y: 0.5, w: 0.2, h: 0.2 },
      ],
    }
    const withoutHeader = serializeOcclusionBlock(block)
    expect(stripOcclusionMarkup(withoutHeader)).toBe('Image occlusion · 2 masks')
    expect(cardSnippet(withoutHeader)).toEqual({ text: 'Image occlusion · 2 masks', lang: null })

    // Imported Anki IO Enhanced cards put id=1 on active and id=2 on all inactive masks;
    // the preview should show actual total mask count rather than distinct ID count (2).
    const ioEnhancedBlock: OcclusionBlock = {
      v: 1,
      image: `asset:${HASH}`,
      mode: 'hide-all',
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.15, h: 0.1 },
        { id: 2, type: 'rect', x: 0.3, y: 0.1, w: 0.15, h: 0.1 },
        { id: 2, type: 'rect', x: 0.5, y: 0.1, w: 0.15, h: 0.1 },
        { id: 2, type: 'rect', x: 0.7, y: 0.1, w: 0.15, h: 0.1 },
        { id: 2, type: 'rect', x: 0.1, y: 0.4, w: 0.15, h: 0.1 },
      ],
    }
    const ioEnhancedMd = serializeOcclusionBlock(ioEnhancedBlock)
    expect(stripOcclusionMarkup(ioEnhancedMd)).toBe('Image occlusion · 5 masks')
    expect(formatOcclusionLabel({ alt: 'Brachial Plexus', masks: ioEnhancedBlock.masks })).toBe(
      'Image occlusion: Brachial Plexus',
    )
    expect(formatOcclusionLabel({ masks: [ioEnhancedBlock.masks[0]] })).toBe(
      'Image occlusion · 1 mask',
    )

    // Badge noise suppression: single-card IO Enhanced hides redundant "IO 1",
    // while multi-card / multi-group native IO keeps "IO 1" / "IO 2".
    expect(occlusionBadgeLabel(ioEnhancedMd, 1, 1)).toBeNull()
    expect(occlusionBadgeLabel(withoutHeader, 1, 2)).toBe('IO 1')
    expect(occlusionBadgeLabel(withoutHeader, 2, 2)).toBe('IO 2')
    const threeGroupMd = serializeOcclusionBlock({
      ...block,
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.2, h: 0.1 },
        { id: 2, type: 'rect', x: 0.4, y: 0.1, w: 0.2, h: 0.1 },
        { id: 3, type: 'rect', x: 0.7, y: 0.1, w: 0.2, h: 0.1 },
      ],
    })
    expect(occlusionBadgeLabel(threeGroupMd, 1, 1)).toBe('IO 1')

    const withHeader = composeOcclusionDocument('## TCP State Machine', block)
    expect(cardSnippet(withHeader)).toEqual({ text: 'TCP State Machine', lang: null })
    expect(parseOcclusionBlocks(withHeader)).toHaveLength(1)

    // Clearing header with syncAltFromHeader clears stale block.alt, and unclosed fences are closed
    const cleared = composeOcclusionDocument('', { ...block, alt: 'Old Title' }, '', true)
    expect(extractOcclusionDocument(cleared)?.block.alt).toBeUndefined()
    const fencedHeader = composeOcclusionDocument('```ts\nconst x = 1', block)
    expect(parseOcclusionBlocks(fencedHeader)).toHaveLength(1)

    // Bare CR in header and edge-touching mask coordinates stay valid after rounding
    const crHeader = composeOcclusionDocument('Title\r```', block)
    expect(parseOcclusionBlocks(crHeader)).toHaveLength(1)
    const edgeJson = JSON.stringify({
      v: 1,
      image: `asset:${HASH}`,
      masks: [{ id: 1, type: 'rect', x: 0.50005, y: 0, w: 0.49995, h: 1 }],
    })
    const parsedEdge = parseOcclusionJson(edgeJson)
    expect(parsedEdge).not.toBeNull()
    expect(parsedEdge!.masks[0].x + parsedEdge!.masks[0].w).toBeLessThanOrEqual(1)
  })

  it('property: occlusion blocks round-trip with full fidelity, fence-injected headers sanitize safely, and out-of-bounds masks clamp cleanly', () => {
    const alphabet = 'abc123\n\r`~{}[]":, \t#*'
    const fenceOpeners = ['```', '```ts', '````', '~~~', '~~~~md']
    const lineBreaks = ['\n', '\r', '\r\n']
    const altOptions = ['Diagram', 'Heart Chambers', 'CPU Pipeline', undefined] as const

    forAll(150, 0x51a7c0de, (rng) => {
      const maskCount = randInt(rng, 1, 6)
      const masks = Array.from({ length: maskCount }, (_, idx) => {
        const xi = randInt(rng, 0, 8000)
        const yi = randInt(rng, 0, 8000)
        const wi = randInt(rng, 200, 10000 - xi)
        const hi = randInt(rng, 200, 10000 - yi)
        return {
          id: randInt(rng, 1, idx + 1),
          type: pick(rng, ['rect', 'ellipse'] as const),
          x: xi / 10_000,
          y: yi / 10_000,
          w: wi / 10_000,
          h: hi / 10_000,
        }
      })
      const block: OcclusionBlock = {
        v: 1,
        image: `asset:${HASH}`,
        mode: pick(rng, ['hide-all', 'hide-one'] as const),
        alt: pick(rng, altOptions),
        masks,
      }

      // 1. Direct serializeOcclusionBlock -> parseOcclusionBlocks round-trip fidelity
      const serialized = serializeOcclusionBlock(block)
      const parsedSerialized = parseOcclusionBlocks(serialized)
      expect(parsedSerialized).toHaveLength(1)
      expect(parsedSerialized[0].block.image).toBe(block.image)
      expect(parsedSerialized[0].block.alt).toBe(block.alt)
      expect(parsedSerialized[0].block.mode).toBe(block.mode)
      expect(parsedSerialized[0].block.masks).toEqual(masks)

      // 2. Composed document round-trip, including explicit fence-injection headers
      const headerKind = randInt(rng, 0, 2)
      let header = ''
      if (headerKind === 1) {
        header = randString(rng, alphabet, 1, 24)
      } else if (headerKind === 2) {
        const opener = pick(rng, fenceOpeners)
        const brk = pick(rng, lineBreaks)
        const prefix = randBool(rng) ? `## Title${brk}` : ''
        const body = randString(rng, 'abc123 \t', 0, 16)
        header = `${prefix}${opener}${brk}${body}`
      }
      const footer = randBool(rng) ? randString(rng, alphabet, 0, 24) : ''

      const doc = composeOcclusionDocument(header, block, footer)
      expect(hasImageOcclusion(doc)).toBe(true)

      const parsed = parseOcclusionBlocks(doc)
      expect(parsed).toHaveLength(1)
      const expectedHeader = sanitizeHeaderBeforeOcclusion(header).trim()
      const derivedAlt = expectedHeader
        ? expectedHeader.split('\n')[0].replace(/^#+\s*/, '').trim()
        : ''
      const expectedAlt = derivedAlt || block.alt

      expect(parsed[0].block.image).toBe(block.image)
      expect(parsed[0].block.alt).toBe(expectedAlt)
      expect(parsed[0].block.mode).toBe(block.mode)
      expect(parsed[0].block.masks).toEqual(masks)

      const extracted = extractOcclusionDocument(doc)
      expect(extracted).not.toBeNull()
      expect(extracted!.header).toBe(expectedHeader)
      expect(extracted!.footer).toBe(footer.trim())
      expect(extracted!.block).toEqual(parsed[0].block)

      // 3. Out-of-bounds and unrounded mask coordinates clamp and round cleanly
      const rawMask = {
        id: randInt(rng, 1, 10),
        type: pick(rng, ['rect', 'ellipse'] as const),
        x: rng() * 2 - 0.5, // [-0.5, 1.5)
        y: rng() * 2 - 0.5,
        w: rng() * 1.7 - 0.2, // [-0.2, 1.5)
        h: rng() * 1.7 - 0.2,
      }
      const sanitized = sanitizeOcclusionMask(rawMask)
      if (rawMask.w < MIN_MASK_EXTENT || rawMask.h < MIN_MASK_EXTENT) {
        expect(sanitized).toBeNull()
      } else {
        expect(sanitized).not.toBeNull()
        const m = sanitized!
        expect(m.id).toBe(rawMask.id)
        expect(m.type).toBe(rawMask.type)
        expect(m.x).toBeGreaterThanOrEqual(0)
        expect(m.x).toBeLessThanOrEqual(1 - MIN_MASK_EXTENT)
        expect(m.y).toBeGreaterThanOrEqual(0)
        expect(m.y).toBeLessThanOrEqual(1 - MIN_MASK_EXTENT)
        expect(m.w).toBeGreaterThanOrEqual(MIN_MASK_EXTENT)
        expect(m.h).toBeGreaterThanOrEqual(MIN_MASK_EXTENT)
        expect(m.x + m.w).toBeLessThanOrEqual(1)
        expect(m.y + m.h).toBeLessThanOrEqual(1)
        expect(Math.round(m.x * 10_000) / 10_000).toBe(m.x)
        expect(Math.round(m.y * 10_000) / 10_000).toBe(m.y)
        expect(Math.round(m.w * 10_000) / 10_000).toBe(m.w)
        expect(Math.round(m.h * 10_000) / 10_000).toBe(m.h)
        if (rawMask.x < 0) expect(m.x).toBe(0)
        if (rawMask.y < 0) expect(m.y).toBe(0)
        expect(sanitizeOcclusionMask(m)).toEqual(m)
      }

      // 4. Arbitrary fuzzed strings must never throw
      const noise = randString(rng, alphabet, 0, 64)
      expect(() => parseOcclusionJson(noise)).not.toThrow()
      expect(() => parseOcclusionBlocks(noise)).not.toThrow()
      expect(() => stripOcclusionMarkup(noise)).not.toThrow()
    })
  })
})
