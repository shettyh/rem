import { afterEach, test, expect, vi } from 'vitest'
import { page, userEvent } from 'vitest/browser'
import { DeckListPage } from './DeckListPage'
import { serializeBackup, type DeckBackup } from '../../data/backup'
import type { Storage } from '../../data/Storage'
import { DEFAULT_DECK_SETTINGS } from '../../domain/models'
import { freshStorage } from '../../test/seed'
import { renderRoute } from '../../test/renderRoute'

afterEach(async () => {
  await page.viewport(1280, 800)
})

test('creates a deck using the FSRS scheduler', async () => {
  const storage = freshStorage()
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await page.getByLabelText('New deck name').fill('Algorithms')
  await page.getByRole('button', { name: 'Add deck' }).click()

  await expect.poll(async () => (await storage.listDecks())[0]?.schedulerKind).toBe('fsrs')
})

test('presents decks with monochrome identity icons instead of color markers', async () => {
  const storage = freshStorage()
  await storage.createDeck('Spanish')
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  const deckList = page.getByLabelText('Decks')
  await expect.element(deckList).toBeVisible()
  expect(deckList.element().querySelector('.deck-list-dot')).toBeNull()
  expect(document.querySelector('.deck-dot')).toBeNull()
  expect(document.querySelector('.deck-icon')).toBeTruthy()
  await expect.element(page.getByText('FSRS')).not.toBeInTheDocument()
})

test('presents due cards with one compact action instead of a gradient panel', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await storage.createCard(deck.id, 'Hola', 'Hello')
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  const summary = page.getByLabelText('Review summary')
  const action = page.getByRole('link', { name: /Start review/ })
  await expect.element(summary).toBeVisible()
  await expect.element(action).toBeVisible()

  expect(getComputedStyle(summary.element()).backgroundImage).toBe('none')
  expect(action.element().getBoundingClientRect().width).toBeLessThan(
    summary.element().getBoundingClientRect().width / 2,
  )
})

test('Today stays within the minimum supported window width', async () => {
  await page.viewport(760, 720)
  const storage = freshStorage()
  const deck = await storage.createDeck('A long deck name that still fits cleanly')
  await storage.createCard(deck.id, 'Question', 'Answer')
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })
  await expect.element(page.getByLabelText('Review summary')).toBeVisible()

  const content = document.querySelector<HTMLElement>('.content')!
  expect(content.scrollWidth).toBe(content.clientWidth)
})

test('renders studied progress as an inline ring beside deck metadata instead of an underline bar', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Rust')
  const card = await storage.createCard(deck.id, 'Main', 'fn main() {}')
  await storage.updateCard(card.id, {
    scheduling: { ...card.scheduling, state: 2, reps: 1, due: Date.now() + 86_400_000 * 5 },
  })
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await expect.element(page.getByText('1 / 1 studied')).toBeVisible()
  expect(document.querySelector('.deck-list-progress')).toBeNull()
  expect(document.querySelector('.deck-progress-ring.is-complete')).toBeTruthy()
})

test('formats nested decks with aligned chevrons, icons, typography, and progressive indentation', async () => {
  localStorage.removeItem('rem:collapsed-deck-paths')
  const storage = freshStorage()
  const u1 = await storage.createDeck('Anatomy::Unit 01::Cells')
  const u3 = await storage.createDeck('Anatomy::Unit 03')
  const u3Child = await storage.createDeck('Anatomy::Unit 03::3.1 Intro')
  const rust = await storage.createDeck('Rust')
  await storage.createCard(u1.id, 'Q1', 'A1')
  await storage.createCard(u3.id, 'Q2', 'A2')
  await storage.createCard(u3Child.id, 'Q3', 'A3')
  await storage.createCard(rust.id, 'Q4', 'A4')

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })
  await expect.element(page.getByText('3.1 Intro').first()).toBeVisible()
  await expect
    .poll(() => document.querySelectorAll('.side-decks .side-deck-row').length)
    .toBe(6)

  const sidebar = document.querySelector<HTMLElement>('.side-decks')!
  const rows = [...sidebar.querySelectorAll<HTMLElement>('.side-deck-row')]
  const byLabel = (label: string) =>
    rows.find((row) => row.querySelector('.nav-grow')?.textContent?.trim() === label)!

  const anatomyRow = byLabel('Anatomy')
  const rustRow = byLabel('Rust')
  const unit01Row = byLabel('Unit 01')
  const unit03Row = byLabel('Unit 03')
  const introRow = byLabel('3.1 Intro')

  // Depth 0 virtual folder and depth 0 leaf deck share identical typography and icon/label X alignment.
  const anatomyMain = anatomyRow.querySelector<HTMLElement>('.side-deck-main')!
  const rustMain = rustRow.querySelector<HTMLElement>('.side-deck-main')!
  expect(getComputedStyle(anatomyMain).fontSize).toBe(getComputedStyle(rustMain).fontSize)
  expect(getComputedStyle(anatomyMain).fontWeight).toBe(getComputedStyle(rustMain).fontWeight)
  expect(getComputedStyle(anatomyMain).cursor).toBe(getComputedStyle(rustMain).cursor)
  expect(
    Math.abs(
      anatomyRow.querySelector('.nav-grow')!.getBoundingClientRect().left -
        rustRow.querySelector('.nav-grow')!.getBoundingClientRect().left,
    ),
  ).toBeLessThan(1)

  // Real parent deck (Unit 03, depth 1) aligns its chevron & label with virtual sibling (Unit 01, depth 1),
  // indented strictly to the right of depth 0 (Anatomy).
  const anatomyChevronLeft = anatomyRow.querySelector('.deck-tree-toggle')!.getBoundingClientRect().left
  const unit01ChevronLeft = unit01Row.querySelector('.deck-tree-toggle')!.getBoundingClientRect().left
  const unit03ChevronLeft = unit03Row.querySelector('.deck-tree-toggle')!.getBoundingClientRect().left
  expect(unit03ChevronLeft).toBeGreaterThan(anatomyChevronLeft)
  expect(Math.abs(unit03ChevronLeft - unit01ChevronLeft)).toBeLessThan(1)

  // Depth 2 child (3.1 Intro) icon is strictly indented to the right of its depth 1 real parent (Unit 03).
  const unit03IconLeft = unit03Row.querySelector('.deck-icon')!.getBoundingClientRect().left
  const introIconLeft = introRow.querySelector('.deck-icon')!.getBoundingClientRect().left
  expect(introIconLeft).toBeGreaterThan(unit03IconLeft)

  // Uses crisp SVG chevron rather than raw Unicode triangle glyph.
  expect(anatomyRow.querySelector('.deck-tree-toggle svg.deck-chevron')).toBeTruthy()
  expect(anatomyRow.querySelector('.deck-tree-toggle')?.textContent?.trim()).toBe('')
})

test('materialized parent decks show Study buttons, consistent folder icons, and open their deck page', async () => {
  localStorage.removeItem('rem:collapsed-deck-paths')
  const storage = freshStorage()
  const d1 = await storage.createDeck('JLPT::N5::Vocab')
  const d2 = await storage.createDeck('JLPT::N4::Kanji')
  const keep = await storage.createDeck('Rust')
  await storage.createCard(d1.id, 'Q1', 'A1')
  await storage.createCard(d2.id, 'Q2', 'A2')
  await storage.createCard(keep.id, 'Q3', 'A3')

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })
  const deckList = page.getByLabelText('Decks')
  await expect.element(deckList.getByText('JLPT')).toBeVisible()

  // Materialized parent deck gets a Study button and links to its own deck page (no hover-only delete mismatch on Today).
  const jlptStudy = deckList.getByRole('link', { name: 'Study JLPT' })
  await expect.element(jlptStudy).toBeVisible()
  const rustStudy = deckList.getByRole('link', { name: 'Study Rust' })
  await expect.element(rustStudy).toBeVisible()
  expect(deckList.element().querySelector('.deck-list-row--virtual')).toBeNull()
  expect(deckList.element().querySelector('.deck-list-delete')).toBeNull()

  // Clicking JLPT in the sidebar navigates to its DeckDetailPage instead of only toggling collapse.
  const sidebarLink = document.querySelector<HTMLAnchorElement>('.side-decks a.side-deck-main[title="JLPT"]')
  expect(sidebarLink).toBeTruthy()
  expect(sidebarLink!.querySelector('.deck-folder-icon')).toBeTruthy()
})

function makeBackupFile(decks: DeckBackup[], filename = 'backup.json'): File {
  return new File([serializeBackup(decks, 1_700_000_000_000)], filename, {
    type: 'application/json',
  })
}

function makeSampleDeckBackup(name: string): DeckBackup {
  return {
    name,
    createdAt: 1,
    schedulerKind: 'fsrs',
    settings: DEFAULT_DECK_SETTINGS,
    cards: [
      {
        front: 'Question',
        back: 'Answer',
        createdAt: 1,
        updatedAt: 1,
        tags: [],
        suspended: false,
        lastAgainAt: null,
        scheduling: {
          kind: 'fsrs',
          stability: 0,
          difficulty: 0,
          reps: 0,
          lapses: 0,
          state: 0,
          step: 0,
          lastReview: null,
          due: 1,
        },
        reviews: [],
      },
    ],
  }
}

test('offers Anki and JSON import from the add-deck row and empty state', async () => {
  const storage: Storage = freshStorage()
  storage.previewApkg = vi.fn(async () => ({
    added: ['Japanese'],
    replaced: [],
    totalCards: 2,
    mediaCount: 0,
    reviewLogs: 0,
    warnings: [],
  }))
  storage.importApkg = vi.fn(async () => {
    await storage.createDeck('Japanese')
    return {
      added: ['Japanese'],
      replaced: [],
      importedCards: 2,
      importedReviews: 0,
      importedMedia: 0,
      warnings: [],
    }
  })

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await expect.element(page.getByRole('button', { name: 'Import Anki (.apkg)' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Import JSON backup' })).toBeVisible()

  const importBtn = page.getByRole('button', { name: 'Import', exact: true })
  await importBtn.click()
  await expect.element(page.getByRole('menuitem', { name: /Anki deck \(\.apkg\)/ })).toBeVisible()
  await expect.element(page.getByRole('menuitem', { name: /rem backup \(\.json\)/ })).toBeVisible()

  // Escape closes the menu and restores focus to the trigger.
  await userEvent.keyboard('{Escape}')
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).not.toBeInTheDocument()

  // Importing an .apkg archive with no conflicts imports immediately and displays summary feedback.
  const apkgFile = new File([new Uint8Array([0x50, 0x4b, 0x03, 0x04])], 'japanese.apkg', {
    type: 'application/zip',
  })
  await page.getByLabelText('Import Anki deck file').upload(apkgFile)

  await expect.element(page.getByText('Imported Anki deck: 2 cards, 1 deck.')).toBeVisible()
  await expect.poll(async () => (await storage.listDecks()).map((d) => d.name)).toEqual(['Japanese'])
})

test('clicking Anki or JSON options in the Import dropdown opens the corresponding file picker even under WebKit button-blur behavior', async () => {
  const storage: Storage = freshStorage()
  storage.previewApkg = vi.fn()
  storage.importApkg = vi.fn()

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  const apkgInput = document.querySelector<HTMLInputElement>('input[aria-label="Import Anki deck file"]')!
  const backupInput = document.querySelector<HTMLInputElement>('input[aria-label="Import backup file"]')!
  const apkgClickSpy = vi.spyOn(apkgInput, 'click').mockImplementation(() => {})
  const backupClickSpy = vi.spyOn(backupInput, 'click').mockImplementation(() => {})

  const importBtn = page.getByRole('button', { name: 'Import', exact: true })

  // Clicking "Anki deck (.apkg)" in the dropdown opens the .apkg file picker and closes the menu.
  await importBtn.click()
  const ankiItem = page.getByRole('menuitem', { name: /Anki deck \(\.apkg\)/ })
  await expect.element(ankiItem).toBeVisible()

  // Simulate macOS WKWebView/WebKit mousedown on a <button>, which blurs the active element
  // with relatedTarget === null before mouseup/click.
  const ankiEl = ankiItem.element() as HTMLButtonElement
  const mouseDownEvent = new MouseEvent('mousedown', { bubbles: true, cancelable: true })
  ankiEl.dispatchEvent(mouseDownEvent)
  expect(mouseDownEvent.defaultPrevented).toBe(true)
  ankiEl.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: null }))
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).toBeVisible()

  await ankiItem.click()
  expect(apkgClickSpy).toHaveBeenCalledTimes(1)
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).not.toBeInTheDocument()

  // Clicking "rem backup (.json)" opens the backup file picker and closes the menu.
  await importBtn.click()
  const backupItem = page.getByRole('menuitem', { name: /rem backup \(\.json\)/ })
  await expect.element(backupItem).toBeVisible()
  await backupItem.click()
  expect(backupClickSpy).toHaveBeenCalledTimes(1)
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).not.toBeInTheDocument()

  // Clicking the Import trigger while open closes the menu instead of blurring and reopening it.
  await importBtn.click()
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).toBeVisible()
  const triggerEl = importBtn.element() as HTMLButtonElement
  triggerEl.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: null }))
  await importBtn.click()
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).not.toBeInTheDocument()

  // Moving focus to another control outside the menu (e.g. Tab) still dismisses the menu.
  await importBtn.click()
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).toBeVisible()
  ;(document.querySelector<HTMLInputElement>('input[aria-label="New deck name"]')!).focus()
  await expect.element(page.getByRole('menu', { name: 'Import deck' })).not.toBeInTheDocument()
})

test('imports JSON backup from Today and confirms before replacing same-named decks', async () => {
  const storage = freshStorage()
  await storage.createDeck('Spanish')
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  // Fresh deck imports directly.
  await page.getByLabelText('Import backup file').upload(makeBackupFile([makeSampleDeckBackup('Rust')]))
  await expect.element(page.getByText('Imported 1 deck.')).toBeVisible()
  await expect
    .poll(async () => (await storage.listDecks()).map((d) => d.name).sort())
    .toEqual(['Rust', 'Spanish'])

  // Same-named deck opens confirmation dialog before replacing.
  await page.getByLabelText('Import backup file').upload(makeBackupFile([makeSampleDeckBackup('Spanish')]))
  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).toBeVisible()
  await expect.element(page.getByText(/will replace existing deck: Spanish/)).toBeVisible()
  await page.getByRole('button', { name: 'Replace', exact: true }).click()

  await expect.element(page.getByText('Imported 1 deck (replaced 1).')).toBeVisible()
})

test('confirms Anki .apkg replacement and rejects empty JSON backups on Today', async () => {
  const storage: Storage = freshStorage()
  await storage.createDeck('Spanish')
  storage.previewApkg = vi.fn(async () => ({
    added: ['Spanish::Verbs'],
    replaced: ['Spanish'],
    totalCards: 5,
    mediaCount: 1,
    reviewLogs: 3,
    warnings: [],
  }))
  storage.importApkg = vi.fn(async () => ({
    added: ['Spanish::Verbs'],
    replaced: ['Spanish'],
    importedCards: 5,
    importedReviews: 3,
    importedMedia: 1,
    warnings: [],
  }))

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  // Empty JSON backup surfaces an error.
  await page.getByLabelText('Import backup file').upload(makeBackupFile([]))
  await expect.element(page.getByText('Backup file contains no decks.')).toBeVisible()

  // Conflicting .apkg prompts before calling importApkg.
  const apkgFile = new File([new Uint8Array([0x50, 0x4b, 0x03, 0x04])], 'spanish.apkg', {
    type: 'application/zip',
  })
  await page.getByLabelText('Import Anki deck file').upload(apkgFile)

  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).toBeVisible()
  expect(storage.importApkg).not.toHaveBeenCalled()
  await page.getByRole('button', { name: 'Replace & import' }).click()

  expect(storage.importApkg).toHaveBeenCalledTimes(1)
  await expect
    .element(page.getByText('Imported Anki deck: 5 cards, 2 decks, 3 reviews, 1 media (replaced 1).'))
    .toBeVisible()
})

test('closes replace confirmation modal and surfaces error if replacement import fails', async () => {
  const storage: Storage = freshStorage()
  await storage.createDeck('Spanish')
  storage.previewApkg = vi.fn(async () => ({
    added: [],
    replaced: ['Spanish'],
    totalCards: 3,
    mediaCount: 0,
    reviewLogs: 0,
    warnings: [],
  }))
  storage.importApkg = vi.fn(async () => {
    throw new Error('Corrupt archive payload')
  })

  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  const apkgFile = new File([new Uint8Array([0x50, 0x4b, 0x03, 0x04])], 'bad.apkg', {
    type: 'application/zip',
  })
  await page.getByLabelText('Import Anki deck file').upload(apkgFile)

  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).toBeVisible()
  await page.getByRole('button', { name: 'Replace & import' }).click()

  await expect.element(page.getByRole('heading', { name: 'Replace existing decks?' })).not.toBeInTheDocument()
  await expect.element(page.getByRole('alert')).toHaveTextContent('Corrupt archive payload')
})

test('creates a deck with an emoji picked via search and aligns icon rows in Today and Sidebar', async () => {
  localStorage.removeItem('rem:recent-deck-emojis')
  const storage = freshStorage()
  await storage.createDeck('Plain Deck')
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await page.getByRole('button', { name: 'Choose deck icon' }).click()
  const searchInput = page.getByRole('textbox', { name: 'Search emoji or paste one' })
  await expect.element(searchInput).toBeVisible()
  await searchInput.fill('crab')
  await page.getByRole('button', { name: 'Crab' }).click()

  // Trigger now shows the selected emoji and popover closes
  await expect.element(searchInput).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: /Deck icon 🦀/ })).toBeVisible()

  await page.getByLabelText('New deck name').fill('Rust')
  await page.getByRole('button', { name: 'Add deck' }).click()

  await expect.poll(async () => {
    const decks = await storage.listDecks()
    return decks.find((d) => d.name === 'Rust')?.icon
  }).toBe('🦀')

  // Trigger resets after submit
  await expect.element(page.getByRole('button', { name: 'Choose deck icon' })).toBeVisible()

  // Both Today and Sidebar render the emoji and keep labels aligned with emoji-less siblings
  const todayList = document.querySelector<HTMLElement>('.deck-list')!
  const todayRows = [...todayList.querySelectorAll<HTMLElement>('.deck-list-row')]
  const rustToday = todayRows.find((r) => r.textContent?.includes('Rust'))!
  const plainToday = todayRows.find((r) => r.textContent?.includes('Plain Deck'))!
  expect(rustToday.querySelector('.deck-icon--emoji')?.textContent).toBe('🦀')
  expect(plainToday.querySelector('.deck-icon svg')).toBeTruthy()
  expect(
    Math.abs(
      rustToday.querySelector('.deck-list-name')!.getBoundingClientRect().left -
        plainToday.querySelector('.deck-list-name')!.getBoundingClientRect().left,
    ),
  ).toBeLessThan(1)

  const sidebar = document.querySelector<HTMLElement>('.side-decks')!
  const sideRows = [...sidebar.querySelectorAll<HTMLElement>('.side-deck-row')]
  const rustSide = sideRows.find((r) => r.textContent?.includes('Rust'))!
  const plainSide = sideRows.find((r) => r.textContent?.includes('Plain Deck'))!
  expect(rustSide.querySelector('.deck-icon--emoji')?.textContent).toBe('🦀')
  expect(
    Math.abs(
      rustSide.querySelector('.nav-grow')!.getBoundingClientRect().left -
        plainSide.querySelector('.nav-grow')!.getBoundingClientRect().left,
    ),
  ).toBeLessThan(1)
})

test('immediately selects a literal pasted or system-inserted emoji and records it in Recents', async () => {
  localStorage.removeItem('rem:recent-deck-emojis')
  const storage = freshStorage()
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await page.getByRole('button', { name: 'Choose deck icon' }).click()
  const searchInput = page.getByRole('textbox', { name: 'Search emoji or paste one' })
  await searchInput.fill('👩‍⚕️')

  await expect.element(searchInput).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: /Deck icon 👩‍⚕️/ })).toBeVisible()

  // Reopen picker: Recents tab & section now appear, category tabs jump smoothly, and Escape closes it
  await page.getByRole('button', { name: /Deck icon 👩‍⚕️/ }).click()
  const recentsTab = page.getByRole('tab', { name: 'Recents' })
  const languagesTab = page.getByRole('tab', { name: 'Languages & Places' })
  await expect.element(recentsTab).toHaveAttribute('aria-selected', 'true')
  await expect.element(page.getByRole('group', { name: 'Recents' })).toBeVisible()

  await languagesTab.click()
  await expect.element(languagesTab).toHaveAttribute('aria-selected', 'true')
  const pickerBody = document.querySelector<HTMLElement>('.emoji-picker-body')!
  expect(pickerBody.scrollTop).toBeGreaterThan(0)

  await userEvent.keyboard('{Escape}')
  await expect.element(page.getByRole('dialog', { name: 'Choose deck icon' })).not.toBeInTheDocument()
})

test('Smileys & People tab stays selected and clearing search resets active tab and scroll position', async () => {
  localStorage.removeItem('rem:recent-deck-emojis')
  const storage = freshStorage()
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await page.getByRole('button', { name: 'Choose deck icon' }).click()
  const smileysTab = page.getByRole('tab', { name: 'Smileys & People' })
  const objectsTab = page.getByRole('tab', { name: 'Objects & Study' })

  await smileysTab.click()
  // Allow any async scroll event and programmatic scroll timer to settle.
  await new Promise((resolve) => setTimeout(resolve, 200))
  await expect.element(smileysTab).toHaveAttribute('aria-selected', 'true')

  // Scrolling to bottom manually also keeps Smileys & People selected.
  const pickerBody = document.querySelector<HTMLElement>('.emoji-picker-body')!
  pickerBody.scrollTop = pickerBody.scrollHeight
  pickerBody.dispatchEvent(new Event('scroll'))
  await expect.element(smileysTab).toHaveAttribute('aria-selected', 'true')

  // Searching then clearing resets active tab back to the first tab and scrollTop to 0.
  const searchInput = page.getByRole('textbox', { name: 'Search emoji or paste one' })
  await searchInput.fill('crab')
  await expect.element(page.getByRole('button', { name: 'Crab' })).toBeVisible()
  await searchInput.fill('')

  await expect.element(objectsTab).toHaveAttribute('aria-selected', 'true')
  await expect.poll(() => document.querySelector<HTMLElement>('.emoji-picker-body')?.scrollTop).toBe(0)
})

test('picker supports roving tabIndex, Tab trapping, section-aware arrow navigation, IME composition, and text selection', async () => {
  localStorage.removeItem('rem:recent-deck-emojis')
  const storage = freshStorage()
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  await page.getByRole('button', { name: 'Choose deck icon' }).click()
  const dialog = page.getByRole('dialog', { name: 'Choose deck icon' })
  await expect.element(dialog).toBeVisible()

  const searchInput = page.getByRole('textbox', { name: 'Search emoji or paste one' })
  const searchEl = searchInput.element() as HTMLInputElement
  expect(getComputedStyle(searchEl).userSelect).toBe('text')

  // Only one grid cell is tabbable (roving tabIndex)
  const tabbableCells = dialog.element().querySelectorAll('button.emoji-picker-cell[tabindex="0"]')
  expect(tabbableCells).toHaveLength(1)

  // IME composition does not auto-select a provisional emoji mid-composition
  searchEl.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
  await userEvent.fill(searchInput, '🦀')
  await expect.element(dialog).toBeVisible()
  searchEl.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '🦀' }))
  await expect.element(dialog).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: /Deck icon 🦀/ })).toBeVisible()

  // Reopen with a selected value so Remove button is also present; test Tab trap order
  await page.getByRole('button', { name: /Deck icon 🦀/ }).click()
  const reopenedDialog = page.getByRole('dialog', { name: 'Choose deck icon' })
  await expect.element(reopenedDialog).toBeVisible()
  const reopenedSearch = page.getByRole('textbox', { name: 'Search emoji or paste one' }).element() as HTMLInputElement
  reopenedSearch.focus()
  await userEvent.keyboard('{Tab}')
  expect((document.activeElement as HTMLElement)?.getAttribute('role')).toBe('tab')
  await userEvent.keyboard('{Tab}')
  expect((document.activeElement as HTMLElement)?.classList.contains('emoji-picker-cell')).toBe(true)
  await userEvent.keyboard('{Tab}')
  expect((document.activeElement as HTMLElement)?.textContent).toBe('Remove')
  // Tab wraps back inside dialog to search input
  await userEvent.keyboard('{Tab}')
  expect(document.activeElement).toBe(reopenedSearch)

  // Section-aware ArrowDown across partial last row of Objects & Study (36 items -> last row has 4 items, cols 0..3)
  const objectsButtons = Array.from(
    reopenedDialog
      .element()
      .querySelectorAll<HTMLButtonElement>('[role="group"][aria-label="Objects & Study"] button.emoji-picker-cell'),
  )
  const animalsButtons = Array.from(
    reopenedDialog
      .element()
      .querySelectorAll<HTMLButtonElement>('[role="group"][aria-label="Animals & Nature"] button.emoji-picker-cell'),
  )
  // Item 34 is row 4, col 2 (0-indexed) in Objects & Study
  objectsButtons[34].focus()
  await userEvent.keyboard('{ArrowDown}')
  // Should land on row 0, col 2 of Animals & Nature (not col 6!)
  expect(document.activeElement).toBe(animalsButtons[2])
  // ArrowUp returns to row 4, col 2 of Objects & Study
  await userEvent.keyboard('{ArrowUp}')
  expect(document.activeElement).toBe(objectsButtons[34])
})

test('emoji picker portals to document.body and paints above sticky page-header without clipping', async () => {
  localStorage.removeItem('rem:recent-deck-emojis')
  await page.viewport(900, 440)
  const storage = freshStorage()
  for (let i = 1; i <= 5; i++) {
    await storage.createDeck(`Deck ${i}`)
  }
  await renderRoute({ storage, entry: '/', path: '/', element: <DeckListPage /> })

  const trigger = page.getByRole('button', { name: 'Choose deck icon' })
  await trigger.element().scrollIntoView({ block: 'center' })
  await trigger.click()

  const popover = document.querySelector<HTMLElement>('.emoji-picker-popover')!
  expect(popover).toBeTruthy()
  // Portaled directly under document.body (outside .today-inner's transform stacking context)
  expect(popover.parentElement).toBe(document.body)
  expect(popover.closest('.today-inner')).toBeNull()

  const rect = popover.getBoundingClientRect()
  expect(rect.top).toBeGreaterThanOrEqual(0)
  expect(rect.bottom).toBeLessThanOrEqual(window.innerHeight)
  expect(rect.left).toBeGreaterThanOrEqual(0)
  expect(rect.right).toBeLessThanOrEqual(window.innerWidth)

  // Verify the top of the popover is clickable above .page-header (not covered by header)
  const hitEl = document.elementFromPoint(rect.left + rect.width / 2, rect.top + 12)
  expect(popover.contains(hitEl)).toBe(true)
})
