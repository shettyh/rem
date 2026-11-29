import { test, expect, vi } from 'vitest'
import { page } from 'vitest/browser'
import type { FileOpenClient, OpenedApkgFile } from '../../data/FileOpenClient'
import type { ApkgImportPreview, ApkgImportResult } from '../../domain/models'
import { freshStorage } from '../../test/seed'
import { renderRoute } from '../../test/renderRoute'
import { DeckListPage } from './DeckListPage'

function makeBrowserFileOpenClient(opts: {
  coldStartFiles?: OpenedApkgFile[]
  preview: (id: string) => Promise<ApkgImportPreview>
  importFile: (id: string) => Promise<ApkgImportResult>
}) {
  const listeners = new Set<(file: OpenedApkgFile) => void>()
  const client: FileOpenClient & {
    emitWarmOpen: (file: OpenedApkgFile) => void
    dismissOpenedApkg: ReturnType<typeof vi.fn>
    importOpenedApkg: ReturnType<typeof vi.fn>
  } = {
    supported: true,
    emitWarmOpen(file: OpenedApkgFile) {
      for (const listener of listeners) listener(file)
    },
    markReady: vi.fn(async () => opts.coldStartFiles ?? []),
    subscribeOpened: vi.fn(async (listener: (file: OpenedApkgFile) => void) => {
      listeners.add(listener)
      return () => {
        listeners.delete(listener)
      }
    }),
    previewOpenedApkg: vi.fn((id: string) => opts.preview(id)),
    importOpenedApkg: vi.fn((id: string) => opts.importFile(id)),
    dismissOpenedApkg: vi.fn(async () => {}),
  }
  return client
}

test('cold-start .apkg handoff opens import preview dialog and refreshes decks on confirm', async () => {
  const storage = freshStorage()
  const fileOpenClient = makeBrowserFileOpenClient({
    coldStartFiles: [{ id: 'open-apkg-1', fileName: 'japanese-core.apkg' }],
    preview: async () => ({
      added: ['Japanese::Core'],
      replaced: [],
      totalCards: 24,
      mediaCount: 3,
      reviewLogs: 0,
      warnings: [],
    }),
    importFile: async () => {
      await storage.createDeck('Japanese::Core')
      return {
        added: ['Japanese::Core'],
        replaced: [],
        importedCards: 24,
        importedReviews: 0,
        importedMedia: 3,
        warnings: [],
      }
    },
  })

  await renderRoute({
    storage,
    fileOpenClient,
    entry: '/',
    path: '/',
    element: <DeckListPage />,
  })

  await expect.element(page.getByRole('heading', { name: 'Import Anki deck?' })).toBeVisible()
  await expect
    .element(page.getByText('Import japanese-core.apkg (24 cards, 3 media) into deck: Japanese::Core.'))
    .toBeVisible()

  await page.getByRole('button', { name: 'Import deck' }).click()

  expect(fileOpenClient.importOpenedApkg).toHaveBeenCalledWith('open-apkg-1')
  await expect
    .element(page.getByText('Imported Anki deck: 24 cards, 1 deck, 3 media.'))
    .toBeVisible()
  await expect.element(page.getByText('Core').first()).toBeVisible()
})

test('warm-start .colpkg handoff prompts before replacing existing decks and dismisses cleanly on cancel', async () => {
  const storage = freshStorage()
  await storage.createDeck('Spanish')

  const fileOpenClient = makeBrowserFileOpenClient({
    preview: async () => ({
      added: ['Spanish::Verbs'],
      replaced: ['Spanish'],
      totalCards: 10,
      mediaCount: 0,
      reviewLogs: 4,
      warnings: [],
    }),
    importFile: async () => {
      await storage.createDeck('Spanish::Verbs')
      return {
        added: ['Spanish::Verbs'],
        replaced: ['Spanish'],
        importedCards: 10,
        importedReviews: 4,
        importedMedia: 0,
        warnings: [],
      }
    },
  })

  await renderRoute({
    storage,
    fileOpenClient,
    entry: '/',
    path: '/',
    element: <DeckListPage />,
  })

  await expect.element(page.getByText('Spanish').first()).toBeVisible()

  // Warm-start OS file-open event arrives while the app is running.
  fileOpenClient.emitWarmOpen({ id: 'open-apkg-2', fileName: 'spanish-collection.colpkg' })

  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).toBeVisible()
  await expect
    .element(
      page.getByText(
        'Importing spanish-collection.colpkg (10 cards, 4 review logs) (adding 1 new deck) will replace existing deck: Spanish.',
      ),
    )
    .toBeVisible()

  await page.getByRole('button', { name: 'Cancel' }).click()
  expect(fileOpenClient.dismissOpenedApkg).toHaveBeenCalledWith('open-apkg-2')
  expect(fileOpenClient.importOpenedApkg).not.toHaveBeenCalled()
  await expect
    .element(page.getByRole('heading', { name: 'Replace existing decks?' }))
    .not.toBeInTheDocument()

  // Opening again and confirming completes the replacement import.
  fileOpenClient.emitWarmOpen({ id: 'open-apkg-3', fileName: 'spanish-collection.colpkg' })
  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).toBeVisible()
  await page.getByRole('button', { name: 'Replace & import' }).click()

  expect(fileOpenClient.importOpenedApkg).toHaveBeenCalledWith('open-apkg-3')
  await expect
    .element(page.getByText('Imported Anki deck: 10 cards, 2 decks, 4 reviews (replaced 1).'))
    .toBeVisible()
})

test('shows a single-button error dialog when an OS-opened .apkg fails preview', async () => {
  const storage = freshStorage()
  const fileOpenClient = makeBrowserFileOpenClient({
    coldStartFiles: [{ id: 'open-apkg-bad', fileName: 'corrupt.apkg' }],
    preview: async () => {
      throw new Error('Archive is not a valid zip file.')
    },
    importFile: async () => {
      throw new Error('Should not be called')
    },
  })

  await renderRoute({
    storage,
    fileOpenClient,
    entry: '/',
    path: '/',
    element: <DeckListPage />,
  })

  await expect.element(page.getByRole('heading', { name: 'Could not import Anki package' })).toBeVisible()
  await expect.element(page.getByText('Archive is not a valid zip file.')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Cancel' })).not.toBeInTheDocument()

  await page.getByRole('button', { name: 'Close' }).click()
  expect(fileOpenClient.dismissOpenedApkg).toHaveBeenCalledWith('open-apkg-bad')
  await expect
    .element(page.getByRole('heading', { name: 'Could not import Anki package' }))
    .not.toBeInTheDocument()
})

test('preview dialog stays open under React.StrictMode despite async dialog close event', async () => {
  const storage = freshStorage()
  const fileOpenClient = makeBrowserFileOpenClient({
    coldStartFiles: [{ id: 'open-apkg-strict', fileName: 'strict-deck.apkg' }],
    preview: async () => ({
      added: ['Strict::Deck'],
      replaced: [],
      totalCards: 1,
      mediaCount: 0,
      reviewLogs: 1,
      warnings: [],
    }),
    importFile: async () => {
      await storage.createDeck('Strict::Deck')
      return {
        added: ['Strict::Deck'],
        replaced: [],
        importedCards: 1,
        importedReviews: 1,
        importedMedia: 0,
        warnings: [],
      }
    },
  })

  await renderRoute({
    storage,
    fileOpenClient,
    strictMode: true,
    entry: '/',
    path: '/',
    element: <DeckListPage />,
  })

  await expect.element(page.getByRole('heading', { name: 'Import Anki deck?' })).toBeVisible()
  // Allow any asynchronous <dialog> `close` event queued by StrictMode's dev cleanup to fire.
  await new Promise((resolve) => setTimeout(resolve, 60))

  await expect.element(page.getByRole('heading', { name: 'Import Anki deck?' })).toBeVisible()
  await expect
    .element(page.getByText('Import strict-deck.apkg (1 card, 1 review log) into deck: Strict::Deck.'))
    .toBeVisible()
  expect(fileOpenClient.dismissOpenedApkg).not.toHaveBeenCalled()

  await page.getByRole('button', { name: 'Import deck' }).click()
  expect(fileOpenClient.importOpenedApkg).toHaveBeenCalledWith('open-apkg-strict')
  await expect
    .element(page.getByText('Imported Anki deck: 1 card, 1 deck, 1 review.'))
    .toBeVisible()
})
