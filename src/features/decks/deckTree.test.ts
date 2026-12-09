import { describe, expect, it } from 'vitest'
import { DEFAULT_DECK_SETTINGS, type Deck } from '../../domain/models'
import { forAll, pick, randInt } from '../../test/prop'
import {
  buildDeckTree,
  deckAncestorPaths,
  deckIsDescendantOrSelf,
  deckIsDirectChild,
  deckIsStrictDescendant,
  describeDeckDelete,
  flattenVisibleDeckTree,
  normalizeDeckName,
  pruneCollapsedDeckPaths,
  summarizeDeckSubtree,
  type DeckMetricsItem,
  type DeckTreeNode,
} from './deckTree'

function makeDeck(id: string, name: string): Deck {
  return {
    id,
    name,
    createdAt: 0,
    updatedAt: 0,
    color: '#7e6cff',
    schedulerKind: 'fsrs',
    settings: { ...DEFAULT_DECK_SETTINGS },
  }
}

describe('deckTree', () => {
  it('normalizes :: paths and checks descendant membership safely', () => {
    expect(normalizeDeckName(' CS :: Systems :: Rust ')).toBe('CS::Systems::Rust')
    expect(normalizeDeckName('Rust: Ownership')).toBe('Rust: Ownership')
    expect(normalizeDeckName('CS :: Rust: Ownership')).toBe('CS::Rust: Ownership')
    expect(normalizeDeckName('Notes:')).toBe('Notes:')
    expect(normalizeDeckName('A::B:')).toBe('A::B:')
    expect(normalizeDeckName(':A::B')).toBe(':A::B')
    expect(() => normalizeDeckName('   ')).toThrow()
    expect(() => normalizeDeckName('::Rust')).toThrow()
    expect(() => normalizeDeckName('Rust::')).toThrow()
    expect(() => normalizeDeckName('CS::::Rust')).toThrow()
    expect(() => normalizeDeckName('Notes:: : ::Sub')).toThrow()
    expect(() => normalizeDeckName('Notes:::Sub')).toThrow()
    expect(() => normalizeDeckName('Notes: ::Sub')).toThrow()
    expect(() => normalizeDeckName('Notes:: :Sub')).toThrow()
    expect(() => normalizeDeckName('A:::')).toThrow()
    expect(() => normalizeDeckName(':::B')).toThrow()
    expect(deckIsDescendantOrSelf('CS::Rust', 'CS')).toBe(true)
    expect(deckIsDescendantOrSelf('CSS', 'CS')).toBe(false)
    expect(deckAncestorPaths('Rust')).toEqual([])
    expect(deckAncestorPaths('CS::Systems::Rust')).toEqual(['CS', 'CS::Systems'])
    expect(deckIsDirectChild('CS::Rust', 'CS')).toBe(true)
    expect(deckIsDirectChild('CS::Rust::Async', 'CS')).toBe(false)
    expect(deckIsDirectChild('CS', 'CS')).toBe(false)
  })

  it('preserves duplicate-named decks without overwriting them', () => {
    const tree = buildDeckTree([
      { deck: makeDeck('1', 'CS'), due: 2, newCount: 1, total: 5, studied: 4 },
      { deck: makeDeck('2', 'CS'), due: 3, newCount: 2, total: 6, studied: 4 },
    ])
    expect(tree).toHaveLength(2)
    expect(tree[0].item?.deck.id).toBe('1')
    expect(tree[1].item?.deck.id).toBe('2')
  })

  it('builds a nested tree with virtual folders and rolled-up counts', () => {
    const tree = buildDeckTree([
      { deck: makeDeck('1', 'CS'), due: 2, newCount: 1, total: 5, studied: 4 },
      { deck: makeDeck('2', 'CS::Rust'), due: 3, newCount: 2, total: 8, studied: 6 },
      { deck: makeDeck('3', 'Languages::Japanese'), due: 4, newCount: 1, total: 10, studied: 3 },
    ])

    expect(tree).toHaveLength(2)
    expect(tree[0].path).toBe('CS')
    expect(tree[0].due).toBe(5)
    expect(tree[0].total).toBe(13)
    expect(tree[0].children).toHaveLength(1)
    expect(tree[0].children[0].label).toBe('Rust')

    // Virtual parent folder synthesized for Languages::Japanese
    expect(tree[1].path).toBe('Languages')
    expect(tree[1].item).toBeNull()
    expect(tree[1].due).toBe(4)
    expect(tree[1].children[0].label).toBe('Japanese')

    const expanded = flattenVisibleDeckTree(tree, new Set())
    expect(expanded.map((n) => n.path)).toEqual(['CS', 'CS::Rust', 'Languages', 'Languages::Japanese'])

    const collapsed = flattenVisibleDeckTree(tree, new Set(['CS']))
    expect(collapsed.map((n) => n.path)).toEqual(['CS', 'Languages', 'Languages::Japanese'])
  })

  it('checks strict descendants, summarizes subtrees, formats delete copy, and prunes collapsed paths', () => {
    expect(deckIsStrictDescendant('CS', 'CS')).toBe(false)
    expect(deckIsStrictDescendant('CS::Rust', 'CS')).toBe(true)
    expect(deckIsStrictDescendant('CSS', 'CS')).toBe(false)

    const tree = buildDeckTree([
      { deck: makeDeck('1', 'Anatomy::Unit 01::Cells'), due: 2, newCount: 1, total: 10, studied: 4 },
      { deck: makeDeck('2', 'Anatomy::Unit 02::Bones'), due: 3, newCount: 2, total: 15, studied: 5 },
      { deck: makeDeck('3', 'CS'), due: 1, newCount: 0, total: 4, studied: 4 },
      { deck: makeDeck('4', 'CS::Rust'), due: 2, newCount: 1, total: 6, studied: 2 },
      { deck: makeDeck('5', 'Solo'), due: 0, newCount: 0, total: 0, studied: 0 },
    ])

    // Virtual parent folder "Anatomy"
    const anatomy = tree[0]
    expect(summarizeDeckSubtree(anatomy)).toEqual({
      deckCount: 2,
      subdeckCount: 2,
      cardCount: 25,
      deckIds: ['1', '2'],
      paths: [
        'Anatomy',
        'Anatomy::Unit 01',
        'Anatomy::Unit 01::Cells',
        'Anatomy::Unit 02',
        'Anatomy::Unit 02::Bones',
      ],
    })
    expect(describeDeckDelete(anatomy)).toEqual({
      title: 'Delete "Anatomy"?',
      description: 'Permanently deletes 2 subdecks and 25 cards inside "Anatomy". This can\'t be undone.',
      confirmLabel: 'Delete all',
    })

    // Real parent deck "CS"
    const cs = tree[1]
    expect(summarizeDeckSubtree(cs)).toMatchObject({
      deckCount: 2,
      subdeckCount: 1,
      cardCount: 10,
      deckIds: ['3', '4'],
    })
    expect(describeDeckDelete(cs)).toEqual({
      title: 'Delete "CS" and subdecks?',
      description: 'Permanently deletes "CS", 1 subdeck, and 10 cards total. This can\'t be undone.',
      confirmLabel: 'Delete all',
    })

    // Empty leaf deck "Solo"
    expect(describeDeckDelete(tree[2])).toEqual({
      title: 'Delete "Solo"?',
      description: 'Permanently deletes the empty deck "Solo". This can\'t be undone.',
      confirmLabel: 'Delete deck',
    })

    const pruned = pruneCollapsedDeckPaths(
      new Set(['Anatomy', 'Anatomy::Unit 01', 'Anatomy2', 'CS']),
      ['Anatomy'],
    )
    expect([...pruned]).toEqual(['Anatomy2', 'CS'])
  })

  it('property: buildDeckTree preserves hierarchy, rolled-up counts, collapse visibility, and permutation invariance', () => {
    const segments = ['CS', 'Math', 'Bio', 'Rust', 'Linear', 'Cells', 'Async']

    interface CanonicalNode {
      path: string
      label: string
      depth: number
      deckId: string | null
      due: number
      newCount: number
      total: number
      studied: number
      children: CanonicalNode[]
    }

    const canonicalize = (nodes: DeckTreeNode<DeckMetricsItem>[]): CanonicalNode[] =>
      nodes
        .map((n) => ({
          path: n.path,
          label: n.label,
          depth: n.depth,
          deckId: n.item?.deck.id ?? null,
          due: n.due,
          newCount: n.newCount,
          total: n.total,
          studied: n.studied,
          children: canonicalize(n.children),
        }))
        .sort((a, b) => a.path.localeCompare(b.path))

    const assertTreeInvariants = (
      node: DeckTreeNode<DeckMetricsItem>,
      parent: DeckTreeNode<DeckMetricsItem> | null,
    ) => {
      if (parent === null) {
        expect(node.depth).toBe(0)
      } else {
        expect(node.depth).toBe(parent.depth + 1)
        expect(node.path.startsWith(`${parent.path}::`)).toBe(true)
      }
      if (node.item) {
        expect(node.depth).toBe(node.item.deck.name.split('::').length - 1)
      }

      let expectedTotal = node.item?.total ?? 0
      let expectedDue = node.item?.due ?? 0
      let expectedNew = node.item?.newCount ?? 0
      let expectedStudied = node.item?.studied ?? 0
      for (const child of node.children) {
        assertTreeInvariants(child, node)
        expectedTotal += child.total
        expectedDue += child.due
        expectedNew += child.newCount
        expectedStudied += child.studied
      }
      expect(node.total).toBe(expectedTotal)
      expect(node.due).toBe(expectedDue)
      expect(node.newCount).toBe(expectedNew)
      expect(node.studied).toBe(expectedStudied)
    }

    forAll(100, 0xdec07eee, (rng) => {
      const count = randInt(rng, 2, 12)
      const items: DeckMetricsItem[] = Array.from({ length: count }, (_, i) => {
        // Ensure at least one nested deck so hierarchy & collapse invariants are always exercised
        const depth = i === 0 ? randInt(rng, 2, 3) : randInt(rng, 1, 3)
        const name = Array.from({ length: depth }, () => pick(rng, segments)).join('::')
        const total = randInt(rng, 0, 20)
        const studied = randInt(rng, 0, total)
        const due = randInt(rng, 0, total)
        const newCount = randInt(rng, 0, total - studied)
        return { deck: makeDeck(`d${i}`, name), due, newCount, total, studied }
      })

      const inputIds = new Set(items.map((it) => it.deck.id))
      const tree = buildDeckTree(items)

      // 1. Recursive hierarchy and rolled-up count invariants (rejects flat lists)
      for (const root of tree) {
        assertTreeInvariants(root, null)
      }

      const visible = flattenVisibleDeckTree(tree, new Set())
      const realNodes = visible.filter((n) => n.item !== null)
      expect(realNodes).toHaveLength(items.length)

      // Sum of top-level root counts equals total across all input decks
      expect(tree.reduce((sum, node) => sum + node.total, 0)).toBe(
        items.reduce((sum, it) => sum + (it.total ?? 0), 0),
      )
      expect(tree.reduce((sum, node) => sum + node.due, 0)).toBe(
        items.reduce((sum, it) => sum + it.due, 0),
      )
      expect(tree.reduce((sum, node) => sum + node.newCount, 0)).toBe(
        items.reduce((sum, it) => sum + (it.newCount ?? 0), 0),
      )
      expect(tree.reduce((sum, node) => sum + node.studied, 0)).toBe(
        items.reduce((sum, it) => sum + (it.studied ?? 0), 0),
      )

      // 2. Non-empty collapsedPaths hides every descendant of collapsed parents
      const expandable = visible.filter((n) => n.children.length > 0)
      expect(expandable.length).toBeGreaterThan(0)
      const collapsedTarget = pick(rng, expandable)
      const collapsedVisible = flattenVisibleDeckTree(tree, new Set([collapsedTarget.path]))
      expect(collapsedVisible.length).toBeLessThan(visible.length)
      expect(collapsedVisible.some((n) => n.path === collapsedTarget.path)).toBe(true)
      for (const node of collapsedVisible) {
        expect(node.path.startsWith(`${collapsedTarget.path}::`)).toBe(false)
      }

      // 3. summarizeDeckSubtree yields truly unique deckIds belonging to the input set
      const seenAcrossRoots = new Set<string>()
      for (const root of tree) {
        const summary = summarizeDeckSubtree(root)
        expect(summary.deckCount).toBe(summary.deckIds.length)
        expect(new Set(summary.deckIds).size).toBe(summary.deckIds.length)
        expect(summary.cardCount).toBe(root.total)
        for (const id of summary.deckIds) {
          expect(inputIds.has(id)).toBe(true)
          expect(seenAcrossRoots.has(id)).toBe(false)
          seenAcrossRoots.add(id)
        }
      }
      expect(seenAcrossRoots.size).toBe(inputIds.size)

      // 4. For unique deck names, shuffling input order yields identical hierarchy and rolled-up counts
      const uniqueByName = new Map<string, DeckMetricsItem>()
      for (const item of items) {
        if (!uniqueByName.has(item.deck.name)) {
          uniqueByName.set(item.deck.name, item)
        }
      }
      const uniqueItems = [...uniqueByName.values()]
      const shuffled = [...uniqueItems]
      for (let i = shuffled.length - 1; i > 0; i -= 1) {
        const j = randInt(rng, 0, i)
        ;[shuffled[i], shuffled[j]] = [shuffled[j], shuffled[i]]
      }
      expect(canonicalize(buildDeckTree(shuffled))).toEqual(canonicalize(buildDeckTree(uniqueItems)))
    })
  })
})
