import { act, render } from '@testing-library/react'
import { describe, expect, test, vi } from 'vitest'
import type { ApkgImportPreview, ApkgImportResult } from '../domain/models'
import { MemoryStorage } from '../test/memoryStorage'
import { StorageProvider } from './StorageContext'
import {
  formatApkgPreviewDescription,
  formatApkgReplaceDescription,
} from '../features/decks/useDeckImport'
import type { FileOpenClient, OpenedApkgFile } from './FileOpenClient'
import {
  FileOpenProvider,
  useFileOpenOptional,
  type FileOpenContextValue,
} from './FileOpenContext'

const SAMPLE_PREVIEW: ApkgImportPreview = {
  added: ['Japanese::JLPT N5'],
  replaced: [],
  totalCards: 12,
  mediaCount: 2,
  reviewLogs: 5,
  warnings: [],
}

const SAMPLE_RESULT: ApkgImportResult = {
  added: ['Japanese::JLPT N5'],
  replaced: [],
  importedCards: 12,
  importedReviews: 5,
  importedMedia: 2,
  warnings: [],
}

function makeMockFileOpenClient(opts: {
  coldStartFiles?: OpenedApkgFile[]
  previewById?: Record<string, ApkgImportPreview | Error>
  importById?: Record<string, ApkgImportResult | Error>
} = {}) {
  const listeners = new Set<(file: OpenedApkgFile) => void>()
  const callOrder: string[] = []

  const client: FileOpenClient & {
    emitWarmOpen: (file: OpenedApkgFile) => void
    callOrder: string[]
    markReady: ReturnType<typeof vi.fn>
    previewOpenedApkg: ReturnType<typeof vi.fn>
    importOpenedApkg: ReturnType<typeof vi.fn>
    dismissOpenedApkg: ReturnType<typeof vi.fn>
  } = {
    supported: true,
    callOrder,
    emitWarmOpen(file: OpenedApkgFile) {
      for (const listener of listeners) listener(file)
    },
    subscribeOpened: vi.fn(async (listener: (file: OpenedApkgFile) => void) => {
      callOrder.push('subscribe')
      listeners.add(listener)
      return () => {
        listeners.delete(listener)
      }
    }),
    markReady: vi.fn(async () => {
      callOrder.push('ready')
      return opts.coldStartFiles ?? []
    }),
    previewOpenedApkg: vi.fn(async (id: string) => {
      const outcome = opts.previewById?.[id] ?? SAMPLE_PREVIEW
      if (outcome instanceof Error) throw outcome
      return outcome
    }),
    importOpenedApkg: vi.fn(async (id: string) => {
      const outcome = opts.importById?.[id] ?? SAMPLE_RESULT
      if (outcome instanceof Error) throw outcome
      return outcome
    }),
    dismissOpenedApkg: vi.fn(async () => {}),
  }

  return client
}

function mountFileOpen(client: FileOpenClient, storage = new MemoryStorage()) {
  let latest: FileOpenContextValue | null = null
  function Probe() {
    latest = useFileOpenOptional()
    return null
  }
  const utils = render(
    <StorageProvider storage={storage}>
      <FileOpenProvider client={client}>
        <Probe />
      </FileOpenProvider>
    </StorageProvider>,
  )
  return {
    ...utils,
    storage,
    get current() {
      if (!latest) throw new Error('FileOpenContext not mounted')
      return latest
    },
  }
}

async function flushMicrotasks() {
  await act(async () => {
    await Promise.resolve()
    await Promise.resolve()
    await Promise.resolve()
  })
}

describe('FileOpenProvider', () => {
  test('subscribes before marking ready, previews cold-start .apkg, and notifies storage on import', async () => {
    const storage = new MemoryStorage()
    const notifySpy = vi.spyOn(storage, 'notifyExternalChange')
    const client = makeMockFileOpenClient({
      coldStartFiles: [{ id: 'open-apkg-1', fileName: 'jlpt-n5.apkg' }],
    })

    const mounted = mountFileOpen(client, storage)
    await flushMicrotasks()

    expect(client.callOrder).toEqual(['subscribe', 'ready'])
    expect(client.previewOpenedApkg).toHaveBeenCalledWith('open-apkg-1')
    expect(mounted.current.active).toEqual({
      file: { id: 'open-apkg-1', fileName: 'jlpt-n5.apkg' },
      status: 'preview',
      preview: SAMPLE_PREVIEW,
    })

    await act(async () => {
      await mounted.current.confirmImport()
    })

    expect(client.importOpenedApkg).toHaveBeenCalledWith('open-apkg-1')
    expect(notifySpy).toHaveBeenCalledTimes(1)
    expect(mounted.current.active).toBeNull()
    expect(mounted.current.notice).toContain('12 cards, 1 deck, 5 reviews, 2 media')
  })

  test('handles warm-start .colpkg events, deduplicates IDs, and advances queued files on dismiss', async () => {
    const client = makeMockFileOpenClient({
      previewById: {
        'open-apkg-1': { ...SAMPLE_PREVIEW, added: ['First'] },
        'open-apkg-2': { ...SAMPLE_PREVIEW, added: ['Second'] },
      },
    })

    const mounted = mountFileOpen(client)
    await flushMicrotasks()
    expect(mounted.current.active).toBeNull()

    await act(async () => {
      client.emitWarmOpen({ id: 'open-apkg-1', fileName: 'first.colpkg' })
      // Duplicate event for the same handle ID must be ignored.
      client.emitWarmOpen({ id: 'open-apkg-1', fileName: 'first.colpkg' })
      client.emitWarmOpen({ id: 'open-apkg-2', fileName: 'second.apkg' })
    })
    await flushMicrotasks()

    expect(mounted.current.active?.status).toBe('preview')
    expect(mounted.current.active?.file.fileName).toBe('first.colpkg')

    await act(async () => {
      await mounted.current.dismissActive()
    })
    await flushMicrotasks()

    expect(client.dismissOpenedApkg).toHaveBeenCalledWith('open-apkg-1')
    expect(mounted.current.active?.status).toBe('preview')
    expect(mounted.current.active?.file.fileName).toBe('second.apkg')
  })

  test('surfaces corrupt or empty archive preview errors cleanly', async () => {
    const client = makeMockFileOpenClient({
      coldStartFiles: [
        { id: 'open-apkg-1', fileName: 'corrupt.apkg' },
        { id: 'open-apkg-2', fileName: 'empty.colpkg' },
      ],
      previewById: {
        'open-apkg-1': new Error('Invalid zip header'),
        'open-apkg-2': {
          added: [],
          replaced: [],
          totalCards: 0,
          mediaCount: 0,
          reviewLogs: 0,
          warnings: ['No supported note types'],
        },
      },
    })

    const mounted = mountFileOpen(client)
    await flushMicrotasks()

    expect(mounted.current.active).toEqual({
      file: { id: 'open-apkg-1', fileName: 'corrupt.apkg' },
      status: 'error',
      error: 'Invalid zip header',
    })

    await act(async () => {
      await mounted.current.dismissActive()
    })
    await flushMicrotasks()

    expect(mounted.current.active).toEqual({
      file: { id: 'open-apkg-2', fileName: 'empty.colpkg' },
      status: 'error',
      error: 'No importable cards were found in empty.colpkg. (No supported note types)',
    })
  })

  test('guards dismissActive vs confirmImport same-tick races in both orders', async () => {
    let resolveImport!: (value: ApkgImportResult) => void
    const client = makeMockFileOpenClient({
      coldStartFiles: [
        { id: 'open-apkg-race-1', fileName: 'first.apkg' },
        { id: 'open-apkg-race-2', fileName: 'second.apkg' },
      ],
    })
    client.importOpenedApkg.mockImplementation(
      () =>
        new Promise<ApkgImportResult>((resolve) => {
          resolveImport = resolve
        }),
    )

    const mounted = mountFileOpen(client)
    await flushMicrotasks()
    expect(mounted.current.active?.status).toBe('preview')
    expect(mounted.current.active?.file.id).toBe('open-apkg-race-1')

    // Order 1: confirmImport followed immediately in the same tick by dismissActive.
    let importPromise!: Promise<void>
    await act(async () => {
      importPromise = mounted.current.confirmImport()
      await mounted.current.dismissActive()
    })
    expect(client.dismissOpenedApkg).not.toHaveBeenCalled()
    expect(client.importOpenedApkg).toHaveBeenCalledWith('open-apkg-race-1')

    await act(async () => {
      resolveImport(SAMPLE_RESULT)
      await importPromise
    })
    await flushMicrotasks()

    // Advances to second file.
    expect(mounted.current.active?.status).toBe('preview')
    expect(mounted.current.active?.file.id).toBe('open-apkg-race-2')

    // Order 2: dismissActive followed immediately in the same tick by confirmImport.
    await act(async () => {
      const dismissPromise = mounted.current.dismissActive()
      const confirmPromise = mounted.current.confirmImport()
      await Promise.all([dismissPromise, confirmPromise])
    })
    expect(client.dismissOpenedApkg).toHaveBeenCalledTimes(1)
    expect(client.dismissOpenedApkg).toHaveBeenCalledWith('open-apkg-race-2')
    expect(client.importOpenedApkg).toHaveBeenCalledTimes(1)
  })

  test('does not re-enqueue an already dismissed handle ID', async () => {
    const client = makeMockFileOpenClient({
      coldStartFiles: [{ id: 'open-apkg-once', fileName: 'once.apkg' }],
    })

    const mounted = mountFileOpen(client)
    await flushMicrotasks()
    expect(mounted.current.active?.file.id).toBe('open-apkg-once')

    await act(async () => {
      await mounted.current.dismissActive()
    })
    await flushMicrotasks()
    expect(mounted.current.active).toBeNull()

    // Re-emitting the dismissed handle ID must be ignored.
    await act(async () => {
      client.emitWarmOpen({ id: 'open-apkg-once', fileName: 'once.apkg' })
    })
    await flushMicrotasks()

    expect(mounted.current.active).toBeNull()
    expect(client.previewOpenedApkg).toHaveBeenCalledTimes(1)
  })
})

describe('apkg preview description singularization', () => {
  test('singularizes 1 review log vs plural review logs', () => {
    expect(
      formatApkgPreviewDescription(
        {
          added: ['Deck'],
          replaced: [],
          totalCards: 1,
          mediaCount: 0,
          reviewLogs: 1,
          warnings: [],
        },
        'one.apkg',
      ),
    ).toBe('Import one.apkg (1 card, 1 review log) into deck: Deck.')

    expect(
      formatApkgReplaceDescription(
        {
          added: [],
          replaced: ['Deck'],
          totalCards: 2,
          mediaCount: 0,
          reviewLogs: 1,
          warnings: [],
        },
        'one.apkg',
      ),
    ).toBe('Importing one.apkg (2 cards, 1 review log) will replace existing deck: Deck.')

    expect(
      formatApkgReplaceDescription(
        {
          added: [],
          replaced: ['Deck'],
          totalCards: 2,
          mediaCount: 0,
          reviewLogs: 3,
          warnings: [],
        },
        'many.apkg',
      ),
    ).toBe('Importing many.apkg (2 cards, 3 review logs) will replace existing deck: Deck.')
  })
})
