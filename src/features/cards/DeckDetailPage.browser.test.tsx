import { afterEach, test, expect } from 'vitest'
import { page } from 'vitest/browser'
import { DeckDetailPage } from './DeckDetailPage'
import { DeckSettingsPage } from '../decks/DeckSettingsPage'
import { composeOcclusionDocument, serializeOcclusionBlock } from './occlusion'
import { freshStorage } from '../../test/seed'
import { renderRoute } from '../../test/renderRoute'

const SAMPLE_DIAGRAM_SVG = new TextEncoder().encode(
  `<svg xmlns="http://www.w3.org/2000/svg" width="160" height="120" viewBox="0 0 160 120">
    <rect width="160" height="120" fill="#eef2ff"/>
    <circle cx="80" cy="60" r="34" fill="#c7d2fe" stroke="#4f46e5" stroke-width="4"/>
  </svg>`,
)

afterEach(async () => {
  await page.viewport(1280, 800)
})

test('Options button opens the deck options screen', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
    extraRoutes: [{ path: '/decks/:deckId/options', element: <DeckSettingsPage /> }],
  })

  await page.getByRole('button', { name: 'Options' }).click()
  await expect.element(page.getByText('Deck Options')).toBeVisible()
})

test('Options shows alongside Add card when the deck has cards', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await storage.createCard(deck.id, 'front', 'back')
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  await expect.element(page.getByRole('button', { name: 'Options' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: '+ Add card' })).toBeVisible()
})

test('groups deck stats and cards into single quiet surfaces', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await storage.createCard(deck.id, 'Hola', 'Hello')
  await storage.createCard(deck.id, 'Adiós', 'Goodbye')
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  const summary = page.getByLabelText('Deck summary')
  const cardList = page.getByLabelText('Cards')
  await expect.element(summary).toBeVisible()
  await expect.element(cardList).toBeVisible()
  expect(summary.element().children).toHaveLength(3)
  expect(cardList.element().children).toHaveLength(2)

  const firstRow = cardList.element().querySelector<HTMLElement>('.card-row')!
  expect(getComputedStyle(firstRow).borderRadius).toBe('0px')
  const routineStatus = cardList.element().querySelector<HTMLElement>('.status-new')!
  expect(getComputedStyle(routineStatus).backgroundColor).toBe('rgba(0, 0, 0, 0)')
})

test('deck detail stays within the minimum supported window width', async () => {
  await page.viewport(760, 720)
  const storage = freshStorage()
  const deck = await storage.createDeck('A long deck name that still fits cleanly')
  await storage.createCard(
    deck.id,
    'A long card question that should truncate cleanly',
    'A long answer preview that should not make the row overflow',
    ['a-long-tag'],
  )
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })
  await expect.element(page.getByLabelText('Cards')).toBeVisible()

  const content = document.querySelector<HTMLElement>('.content')!
  expect(content.scrollWidth).toBe(content.clientWidth)
})

test('shows user tags and filters cards by tag', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await storage.createCard(deck.id, 'Ser vs estar', 'Two forms of “to be”', ['grammar'])
  await storage.createCard(deck.id, 'Hola', 'Hello', ['vocabulary'])
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  await expect.element(page.getByLabelText('Tags: grammar')).toBeVisible()
  await page.getByLabelText('Filter by tag').selectOptions('grammar')

  await expect.element(page.getByText('Ser vs estar')).toBeVisible()
  await expect.element(page.getByText('Hola', { exact: true })).not.toBeInTheDocument()
  await expect.element(page.getByText('1 of 2 cards')).toBeVisible()
})

test('searches cards and lets the user clear active filters', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Spanish')
  await storage.createCard(deck.id, 'Ser vs estar', 'Two forms of “to be”')
  await storage.createCard(deck.id, 'Hola', 'Hello')
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  await page.getByLabelText('Search cards').fill('estar')
  await expect.element(page.getByText('Ser vs estar')).toBeVisible()
  await expect.element(page.getByText('Hola', { exact: true })).not.toBeInTheDocument()

  await page.getByLabelText('Search cards').fill('nonexistent')
  await expect.element(page.getByRole('heading', { name: 'No matching cards' })).toBeVisible()
  await page.getByRole('button', { name: 'Clear filters' }).click()
  await expect.element(page.getByText('Hola', { exact: true })).toBeVisible()
})

test('shows caught-up pill beside title, code snippet preview, and status filter pills', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Rust')
  const card = await storage.createCard(
    deck.id,
    'Main program',
    '```rust\nfn main() {\n  println!("hi");\n}\n```',
  )
  await storage.updateCard(card.id, {
    scheduling: { ...card.scheduling, reps: 2, due: Date.now() + 86_400_000 * 10 },
  })
  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  await expect.element(page.getByText('Caught up')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Custom Study' })).toBeVisible()
  await expect.element(page.getByText('fn main() {')).toBeVisible()
  await expect.element(page.getByText('rust', { exact: true })).toBeVisible()

  await page.getByRole('button', { name: 'Suspend' }).click()
  await expect.element(page.getByText('suspended')).toBeVisible()

  await page.getByRole('button', { name: 'Suspended', exact: true }).click()
  await expect.element(page.getByText('Main program')).toBeVisible()
})

test('renders breadcrumb path and structured direct subdeck rows with Study actions', async () => {
  const storage = freshStorage()
  const leaf1 = await storage.createDeck('Anatomy::Unit 03::3.1 Intro')
  const leaf2 = await storage.createDeck('Anatomy::Unit 03::3.2 Epithelial Tissue')
  await storage.createCard(leaf1.id, 'Cell?', 'Yes')
  await storage.createCard(leaf2.id, 'Tissue?', 'Epithelial')

  const allDecks = await storage.listDecks()
  const root = allDecks.find((d) => d.name === 'Anatomy')!
  const unit03 = allDecks.find((d) => d.name === 'Anatomy::Unit 03')!

  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${unit03.id}`,
    element: <DeckDetailPage />,
  })

  // Header shows clean breadcrumb instead of raw "::" string, with clickable parent link.
  const crumbLink = page.getByLabelText('Deck path').getByRole('link', { name: 'Anatomy' })
  await expect.element(crumbLink).toBeVisible()
  expect(crumbLink.element().getAttribute('href')).toBe(`/decks/${root.id}`)
  await expect.element(page.getByLabelText('Deck path').getByText('Unit 03', { exact: true })).toBeVisible()

  // Direct subdecks render as structured rows with Study actions instead of pill chips.
  const subdeckList = page.getByLabelText('Subdecks list')
  await expect.element(subdeckList).toBeVisible()
  await expect.element(subdeckList.getByText('3.1 Intro')).toBeVisible()
  await expect.element(subdeckList.getByText('3.2 Epithelial Tissue')).toBeVisible()
  await expect.element(subdeckList.getByRole('link', { name: 'Study Anatomy::Unit 03::3.1 Intro' })).toBeVisible()
  expect(document.querySelector('.subdeck-chip')).toBeNull()

  // Container deck without direct cards shows compact footer instead of empty-state illustration.
  await expect.element(page.getByText(/All 2 cards live in the subdecks above/)).toBeVisible()
  expect(document.querySelector('.empty-state')).toBeNull()

  // Clicking the breadcrumb navigates up to the root deck showing only direct child "Unit 03" (not flattened grandchildren).
  await crumbLink.click()
  await expect.element(page.getByText('2 subdecks')).toBeVisible()
  await expect.element(subdeckList.getByText('Unit 03')).toBeVisible()
  await expect.element(subdeckList.getByText('3.1 Intro')).not.toBeInTheDocument()
})

test('windows multi-cloze previews around each active span and renders clean image occlusion rows', async () => {
  const storage = freshStorage()
  const deck = await storage.createDeck('Lower Limb Anatomy')
  const asset = await storage.putAsset(SAMPLE_DIAGRAM_SVG, 'image/svg+xml')

  await storage.createCardOrCloze(
    deck.id,
    'Name - Vastus Medialis. Origin - Intertrochanteric line, medial lip of linea aspera. Insertion - Quadriceps tendon to patella. Artery - {{c4::Femoral artery}}. Nerve - {{c5::Femoral nerve}}. Action - {{c7::Extends knee}}.',
    'Anterior compartment of thigh',
  )

  // Single-card Anki IO Enhanced style note (1 active mask id=1, 4 inactive id=2, untitled front, back remarks)
  const ioEnhancedFront = serializeOcclusionBlock({
    v: 1,
    image: `asset:${asset.hash}`,
    mode: 'hide-all',
    masks: [
      { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.3, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.5, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.7, y: 0.1, w: 0.15, h: 0.1 },
      { id: 2, type: 'rect', x: 0.1, y: 0.4, w: 0.15, h: 0.1 },
    ],
  })
  const ioEnhancedCards = await storage.createCardOrCloze(
    deck.id,
    ioEnhancedFront,
    'Femoral triangle boundaries',
  )
  // Keep only the c1 card to mirror single-card IO Enhanced notes
  for (const extra of ioEnhancedCards.filter((c) => c.clozeIndex !== 1)) {
    await storage.deleteCard(extra.id)
  }

  // Multi-card native IO note (2 sibling cards sharing one diagram)
  const nativeIoFront = composeOcclusionDocument('Anterior Thigh Diagram', {
    v: 1,
    image: `asset:${asset.hash}`,
    mode: 'hide-all',
    masks: [
      { id: 1, type: 'rect', x: 0.1, y: 0.2, w: 0.2, h: 0.15 },
      { id: 2, type: 'ellipse', x: 0.5, y: 0.5, w: 0.25, h: 0.15 },
    ],
  })
  await storage.createCardOrCloze(deck.id, nativeIoFront, 'Netter Plate 481')

  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${deck.id}`,
    element: <DeckDetailPage />,
  })

  // Cloze siblings each highlight their active answer instead of repeating "Name - Vastus Medialis..."
  await expect.element(page.getByText('c4', { exact: true })).toBeVisible()
  await expect.element(page.getByText('c5', { exact: true })).toBeVisible()
  await expect.element(page.getByText('c7', { exact: true })).toBeVisible()
  const highlights = [...document.querySelectorAll<HTMLElement>('.card-cloze-highlight')].map(
    (el) => el.textContent,
  )
  expect(highlights).toEqual(['Femoral artery', 'Femoral nerve', 'Extends knee'])

  // Single-card IO Enhanced promotes back text, shows actual 5-mask count without brackets, and hides noisy "IO 1"
  await expect.element(page.getByText('Femoral triangle boundaries')).toBeVisible()
  await expect.element(page.getByText('Image occlusion · 5 masks')).toBeVisible()
  expect(document.body.textContent).not.toContain('[Image occlusion')

  // Multi-card native IO keeps IO 1 and IO 2 badges
  const badges = [...document.querySelectorAll<HTMLElement>('.card-cloze-badge')].map(
    (el) => el.textContent,
  )
  expect(badges).toEqual(['c4', 'c5', 'c7', 'IO 1', 'IO 2'])

  // Thumbnails load asynchronously as blob URLs
  await expect
    .poll(() =>
      [...document.querySelectorAll<HTMLImageElement>('img.card-io-thumb-img')].filter((img) =>
        img.src.startsWith('blob:'),
      ).length,
    )
    .toBe(3)

  // Stays overflow-free at minimum supported desktop width
  await page.viewport(760, 720)
  const content = document.querySelector<HTMLElement>('.content')!
  expect(content.scrollWidth).toBe(content.clientWidth)
})

test('renders deck emoji in the header when set and on subdeck rows', async () => {
  const storage = freshStorage()
  const parent = await storage.createDeck('Japanese', '🇯🇵')
  const child = await storage.createDeck('Japanese::Kanji', '🌸')
  await storage.createCard(child.id, '日', 'sun / day')

  await renderRoute({
    storage,
    path: '/decks/:deckId',
    entry: `/decks/${parent.id}`,
    element: <DeckDetailPage />,
  })

  await expect.element(page.getByLabelText('Subdecks list').getByText('Kanji')).toBeVisible()
  expect(document.querySelector('.page-header .header-deck-emoji')?.textContent).toBe('🇯🇵')
  expect(document.querySelector('.subdecks-rows .deck-icon--emoji')?.textContent).toBe('🌸')

  // Inline + Subdeck form supports picking an emoji for the new subdeck
  await page.getByRole('button', { name: '+ Subdeck' }).click()
  await page.getByRole('button', { name: 'Choose subdeck icon' }).click()
  await page.getByRole('textbox', { name: 'Search emoji or paste one' }).fill('crab')
  await page.getByRole('button', { name: 'Crab' }).click()
  await page.getByPlaceholder('Subdeck inside Japanese…').fill('Vocab')
  await page.getByRole('button', { name: 'Create' }).click()

  await expect
    .poll(async () => (await storage.listDecks()).find((d) => d.name === 'Japanese::Vocab')?.icon)
    .toBe('🦀')
})
