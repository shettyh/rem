import { describe, expect, it } from 'vitest'
import { forAll, pick, randBool, randInt, randString } from '../../test/prop'
import {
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

  it('property: composed occlusion blocks always round-trip cleanly and fuzzed inputs never throw', () => {
    const alphabet = 'abc123\n\r`~{}[]":, \t#*'
    forAll(150, 0x51a7c0de, (rng) => {
      const maskCount = randInt(rng, 1, 6)
      const masks = Array.from({ length: maskCount }, (_, idx) => {
        const x = Math.round(rng() * 8000) / 10000
        const y = Math.round(rng() * 8000) / 10000
        const w = Math.max(0.02, Math.round(rng() * (1 - x) * 10000) / 10000)
        const h = Math.max(0.02, Math.round(rng() * (1 - y) * 10000) / 10000)
        return {
          id: randInt(rng, 1, idx + 1),
          type: pick(rng, ['rect', 'ellipse'] as const),
          x,
          y,
          w,
          h,
        }
      })
      const block: OcclusionBlock = {
        v: 1,
        image: `asset:${HASH}`,
        mode: pick(rng, ['hide-all', 'hide-one'] as const),
        alt: randBool(rng) ? 'Diagram' : undefined,
        masks,
      }
      const header = randBool(rng) ? randString(rng, alphabet, 0, 24) : ''
      const footer = randBool(rng) ? randString(rng, alphabet, 0, 24) : ''
      const doc = composeOcclusionDocument(header, block, footer)

      expect(hasImageOcclusion(doc)).toBe(true)
      const parsed = parseOcclusionBlocks(doc)
      expect(parsed).toHaveLength(1)
      expect(parsed[0].block.mode).toBe(block.mode)
      expect(parsed[0].block.masks).toHaveLength(masks.length)
      for (const m of parsed[0].block.masks) {
        expect(m.x).toBeGreaterThanOrEqual(0)
        expect(m.y).toBeGreaterThanOrEqual(0)
        expect(m.x + m.w).toBeLessThanOrEqual(1)
        expect(m.y + m.h).toBeLessThanOrEqual(1)
      }

      // Arbitrary fuzzed strings must never throw
      const noise = randString(rng, alphabet, 0, 64)
      expect(() => parseOcclusionJson(noise)).not.toThrow()
      expect(() => parseOcclusionBlocks(noise)).not.toThrow()
      expect(() => stripOcclusionMarkup(noise)).not.toThrow()
    })
  })
})
