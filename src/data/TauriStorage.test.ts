import { describe, expect, it } from 'vitest'
import type { InvokeArgs, InvokeOptions } from '@tauri-apps/api/core'
import type { Deck } from '../domain/models'
import { TauriStorage, type StorageInvoke } from './TauriStorage'

const deck: Deck = {
  id: 'd1',
  name: 'Rust',
  createdAt: 1,
  updatedAt: 1,
  color: '#7e6cff',
  schedulerKind: 'fsrs',
  settings: {
    newPerDay: 20,
    maxReviews: 200,
    learnSteps: '1m 10m',
    insertionOrder: 'sequential',
    relearnSteps: '10m',
    minimumInterval: 1,
    leechThreshold: 8,
    leechAction: 'suspend',
    buryRelated: true,
    showTimer: false,
    desiredRetention: 0.9,
    maximumInterval: 36500,
    fsrsWeights: null,
  },
}

function fakeInvoke(
  respond: (
    command: string,
    args: InvokeArgs | undefined,
    options?: InvokeOptions,
  ) => unknown,
): { invoke: StorageInvoke; calls: Array<[string, InvokeArgs | undefined]> } {
  const calls: Array<[string, InvokeArgs | undefined]> = []
  const invoke: StorageInvoke = async <T>(
    command: string,
    args?: InvokeArgs,
    options?: InvokeOptions,
  ) => {
    calls.push([command, args])
    return respond(command, args, options) as T
  }
  return { invoke, calls }
}

describe('TauriStorage', () => {
  it('forwards mutations to typed commands and notifies subscribers after success', async () => {
    const fake = fakeInvoke((command) => {
      if (command === 'storage_create_deck') return deck
      if (command === 'storage_list_decks') return [deck]
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 123)
    let notifications = 0
    storage.subscribe(() => notifications++)

    expect(await storage.createDeck('Rust')).toEqual(deck)
    expect(await storage.listDecks()).toEqual([deck])
    expect(fake.calls).toEqual([
      ['storage_create_deck', { name: 'Rust', icon: null, now: 123 }],
      ['storage_list_decks', undefined],
    ])
    expect(notifications).toBe(1)
  })

  it('forwards deck icon creation, update, clear, and omitted patch fields', async () => {
    const iconDeck: Deck = { ...deck, icon: '🦀' }
    const fake = fakeInvoke((command) => {
      if (command === 'storage_create_deck') return iconDeck
      if (command === 'storage_update_deck') return undefined
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 456)

    expect(await storage.createDeck('Rust', '🦀')).toEqual(iconDeck)
    expect(await storage.createDeck('Plain Blank', '   ')).toEqual(iconDeck)
    expect(await storage.createDeck('Plain Empty', '')).toEqual(iconDeck)
    await storage.updateDeck('d1', { icon: '🧬' })
    await storage.updateDeck('d1', { icon: null })
    await storage.updateDeck('d1', { name: 'Systems' })

    expect(fake.calls).toEqual([
      ['storage_create_deck', { name: 'Rust', icon: '🦀', now: 456 }],
      ['storage_create_deck', { name: 'Plain Blank', icon: null, now: 456 }],
      ['storage_create_deck', { name: 'Plain Empty', icon: null, now: 456 }],
      ['storage_update_deck', { id: 'd1', patch: { icon: '🧬' }, now: 456 }],
      ['storage_update_deck', { id: 'd1', patch: { icon: null }, now: 456 }],
      ['storage_update_deck', { id: 'd1', patch: { name: 'Systems' }, now: 456 }],
    ])
  })

  it('forwards draft proposal, listing, and resolution through native commands', async () => {
    const draft = {
      id: 'draft-1',
      deckId: deck.id,
      front: 'Question',
      back: 'Answer',
      tags: ['rust'],
      rationale: 'Worth remembering',
      sources: [{ locator: 'src/lib.rs:1-5', label: 'Core' }],
      proposedBy: 'pi',
      createdAt: 123,
      updatedAt: 123,
      revision: 0,
    }
    const fake = fakeInvoke((command) => {
      if (command === 'storage_propose_drafts') {
        return { outcomes: [{ status: 'created', value: draft }] }
      }
      if (command === 'storage_list_drafts') return [draft]
      if (command === 'storage_resolve_draft') return { status: 'rejected' }
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 123)
    let notifications = 0
    storage.subscribe(() => notifications++)
    const input = {
      front: draft.front,
      back: draft.back,
      tags: draft.tags,
      rationale: draft.rationale,
      sources: draft.sources,
    }

    await expect(storage.proposeDrafts(deck.id, [input], { proposedBy: 'pi' })).resolves.toEqual({
      outcomes: [{ status: 'created', value: draft }],
    })
    await expect(storage.listDrafts()).resolves.toEqual([draft])
    await expect(storage.resolveDraft(draft.id, 0, { decision: 'reject' })).resolves.toEqual({
      status: 'rejected',
    })
    expect(fake.calls).toEqual([
      ['storage_propose_drafts', {
        deckId: deck.id,
        inputs: [input],
        metadata: { proposedBy: 'pi' },
        now: 123,
        dryRun: false,
      }],
      ['storage_list_drafts', undefined],
      ['storage_resolve_draft', {
        draftId: draft.id,
        expectedRevision: 0,
        decision: { decision: 'reject' },
        now: 123,
      }],
    ])
    expect(notifications).toBe(2)
  })

  it('forwards the opaque native study session lifecycle', async () => {
    const view = {
      current: null,
      revealed: false,
      nextStates: null,
      reviewed: 0,
      remaining: 0,
      preview: false,
      canUndo: false,
      notice: null,
    }
    const fake = fakeInvoke((command) => {
      if (command === 'study_start') return { sessionId: 'study-1', view }
      if (command === 'study_reveal') return { ...view, revealed: true }
      if (command === 'study_grade') return { status: 'graded', view: { ...view, canUndo: true } }
      if (command === 'study_advance_preview') return view
      if (command === 'study_undo_last_grade') return view
      if (command === 'study_suspend_current') return view
      if (command === 'study_end') return undefined
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 123)
    let notifications = 0
    storage.subscribe(() => notifications++)
    const request = { deckId: deck.id, custom: null }

    await expect(storage.startStudy(request)).resolves.toEqual({ sessionId: 'study-1', view })
    await storage.revealStudy('study-1')
    await storage.gradeStudy('study-1', 'good')
    await storage.undoStudyGrade('study-1')
    await storage.suspendStudyCard('study-1')
    await storage.advanceStudyPreview('study-1')
    await storage.endStudy('study-1')

    expect(fake.calls).toEqual([
      ['study_start', { request, now: 123 }],
      ['study_reveal', { sessionId: 'study-1', now: 123 }],
      ['study_grade', { sessionId: 'study-1', grade: 'good', now: 123 }],
      ['study_undo_last_grade', { sessionId: 'study-1', now: 123 }],
      ['study_suspend_current', { sessionId: 'study-1', now: 123 }],
      ['study_advance_preview', { sessionId: 'study-1', now: 123 }],
      ['study_end', { sessionId: 'study-1' }],
    ])
    expect(notifications).toBe(3)
  })

  it('maps native null option values to undefined', async () => {
    const fake = fakeInvoke(() => null)
    const storage = new TauriStorage(fake.invoke)

    expect(await storage.getDeck('missing')).toBeUndefined()
    expect(await storage.getCard('missing')).toBeUndefined()
    expect(await storage.getAsset('missing')).toBeUndefined()
  })

  it('streams Uint8Array asset bytes across raw binary IPC', async () => {
    const nativeAsset = { hash: 'a'.repeat(64), mime: 'image/png', bytes: [1, 2, 3], createdAt: 9 }
    const fake = fakeInvoke((command, args, options) => {
      if (command === 'storage_put_asset') {
        expect(args).toEqual(new Uint8Array([1, 2, 3]))
        expect(options?.headers).toEqual({ 'x-rem-mime': 'image/png', 'x-rem-now': '123' })
        return nativeAsset
      }
      if (command === 'storage_get_asset') return nativeAsset
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 123)

    const created = await storage.putAsset(new Uint8Array([1, 2, 3]), 'image/png')
    const loaded = await storage.getAsset(nativeAsset.hash)

    expect(created.bytes).toEqual(new Uint8Array([1, 2, 3]))
    expect(loaded?.bytes).toEqual(new Uint8Array([1, 2, 3]))
  })

  it('forwards cross-deck search and unified stats to native commands', async () => {
    const fake = fakeInvoke((command) => {
      if (command === 'storage_search_cards') return []
      if (command === 'storage_get_stats') {
        return {
          historyCount: 0,
          totalReviews: 0,
          recallRate: null,
          currentStreakDays: 0,
          activeDays: 0,
          grades: { again: 0, hard: 0, good: 0, easy: 0 },
          daily: [],
          byDeck: [],
          upcoming7d: [],
        }
      }
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 456)

    await expect(storage.searchCards('rust', { deckId: 'd1', limit: 25 })).resolves.toEqual([])
    await expect(storage.getStats('d1', 30)).resolves.toMatchObject({ totalReviews: 0 })

    expect(fake.calls).toEqual([
      ['storage_search_cards', { query: 'rust', deckId: 'd1', limit: 25 }],
      ['storage_get_stats', { deckId: 'd1', days: 30, now: 456 }],
    ])
  })

  it('forwards deleteDeckTree to native command and notifies subscribers', async () => {
    const fake = fakeInvoke((command) => {
      if (command === 'storage_delete_deck_tree') return ['d1', 'd2']
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 789)
    let notifications = 0
    storage.subscribe(() => notifications++)

    await expect(storage.deleteDeckTree('Anatomy')).resolves.toEqual(['d1', 'd2'])
    expect(fake.calls).toEqual([
      ['storage_delete_deck_tree', { path: 'Anatomy', now: 789 }],
    ])
    expect(notifications).toBe(1)
  })

  it('streams raw Uint8Array bytes with x-rem-now for previewApkg and importApkg and notifies only on import', async () => {
    const payload = new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x14, 0x00])
    const preview = {
      added: ['Japanese::Core'],
      replaced: [],
      totalCards: 12,
      mediaCount: 3,
      reviewLogs: 5,
      warnings: ['Skipped 1 empty card'],
    }
    const imported = {
      added: ['Japanese::Core'],
      replaced: [],
      importedCards: 12,
      importedReviews: 5,
      importedMedia: 3,
      warnings: ['Skipped 1 empty card'],
    }
    const seenHeaders: Array<Record<string, string> | Headers | undefined> = []
    const fake = fakeInvoke((command, args, options) => {
      seenHeaders.push(options?.headers as Record<string, string> | Headers | undefined)
      if (command === 'storage_preview_apkg') {
        expect(args).toBeInstanceOf(Uint8Array)
        expect(args).toEqual(payload)
        expect(options?.headers).toEqual({ 'x-rem-now': '1760000000000' })
        return preview
      }
      if (command === 'storage_import_apkg') {
        expect(args).toBeInstanceOf(Uint8Array)
        expect(args).toEqual(payload)
        expect(options?.headers).toEqual({ 'x-rem-now': '1760000000000' })
        return imported
      }
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 1760000000000)
    let notifications = 0
    storage.subscribe(() => notifications++)

    await expect(storage.previewApkg(payload)).resolves.toEqual(preview)
    expect(notifications).toBe(0)

    await expect(storage.importApkg(payload)).resolves.toEqual(imported)
    expect(notifications).toBe(1)

    expect(fake.calls).toEqual([
      ['storage_preview_apkg', payload],
      ['storage_import_apkg', payload],
    ])
    expect(seenHeaders).toEqual([
      { 'x-rem-now': '1760000000000' },
      { 'x-rem-now': '1760000000000' },
    ])
  })

  it('does not notify subscribers when importApkg fails', async () => {
    const payload = new Uint8Array([1, 2, 3])
    const fake = fakeInvoke((command) => {
      if (command === 'storage_import_apkg') {
        return Promise.reject(new Error('invalid apkg archive'))
      }
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => 999)
    let notifications = 0
    storage.subscribe(() => notifications++)

    await expect(storage.importApkg(payload)).rejects.toThrow('invalid apkg archive')
    expect(notifications).toBe(0)
  })

  it('forwards createCardOrCloze and updateClozeNote and notifies subscribers', async () => {
    const scheduling = {
      kind: 'fsrs' as const,
      stability: 0,
      difficulty: 0,
      reps: 0,
      lapses: 0,
      state: 0,
      step: 0,
      lastReview: null,
      due: 1000,
    }
    const createdCards = [
      {
        id: 'c1',
        deckId: deck.id,
        front: '{{c1::Ownership}} prevents {{c2::data races}}',
        back: 'Rust core guarantee',
        createdAt: 1000,
        updatedAt: 1000,
        tags: ['rust'],
        suspended: false,
        lastAgainAt: null,
        scheduling,
        siblingGroupId: 'grp-1',
        clozeIndex: 1,
      },
      {
        id: 'c2',
        deckId: deck.id,
        front: '{{c1::Ownership}} prevents {{c2::data races}}',
        back: 'Rust core guarantee',
        createdAt: 1000,
        updatedAt: 1000,
        tags: ['rust'],
        suspended: false,
        lastAgainAt: null,
        scheduling,
        siblingGroupId: 'grp-1',
        clozeIndex: 2,
      },
    ]
    const updatedCards = [
      {
        ...createdCards[0],
        front: '{{c1::Borrowing}} prevents {{c2::aliasing}}',
        back: 'Updated note',
        tags: [],
        updatedAt: 2000,
      },
      {
        ...createdCards[1],
        front: '{{c1::Borrowing}} prevents {{c2::aliasing}}',
        back: 'Updated note',
        tags: [],
        updatedAt: 2000,
      },
    ]

    let clock = 1000
    const fake = fakeInvoke((command) => {
      if (command === 'storage_create_card_or_cloze') return createdCards
      if (command === 'storage_update_cloze_note') return updatedCards
      throw new Error(`unexpected command ${command}`)
    })
    const storage = new TauriStorage(fake.invoke, () => clock)
    let notifications = 0
    storage.subscribe(() => notifications++)

    await expect(
      storage.createCardOrCloze(
        deck.id,
        '{{c1::Ownership}} prevents {{c2::data races}}',
        'Rust core guarantee',
        ['rust'],
      ),
    ).resolves.toEqual(createdCards)
    expect(notifications).toBe(1)

    clock = 2000
    await expect(
      storage.updateClozeNote(
        'c1',
        '{{c1::Borrowing}} prevents {{c2::aliasing}}',
        'Updated note',
      ),
    ).resolves.toEqual(updatedCards)
    expect(notifications).toBe(2)

    clock = 3000
    await expect(
      storage.createCardOrCloze(deck.id, 'Plain front', 'Plain back'),
    ).resolves.toEqual(createdCards)
    expect(notifications).toBe(3)

    expect(fake.calls).toEqual([
      [
        'storage_create_card_or_cloze',
        {
          deckId: deck.id,
          front: '{{c1::Ownership}} prevents {{c2::data races}}',
          back: 'Rust core guarantee',
          tags: ['rust'],
          now: 1000,
        },
      ],
      [
        'storage_update_cloze_note',
        {
          cardId: 'c1',
          front: '{{c1::Borrowing}} prevents {{c2::aliasing}}',
          back: 'Updated note',
          tags: [],
          now: 2000,
        },
      ],
      [
        'storage_create_card_or_cloze',
        {
          deckId: deck.id,
          front: 'Plain front',
          back: 'Plain back',
          tags: [],
          now: 3000,
        },
      ],
    ])
  })
})
