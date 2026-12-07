import { describe, expect, it } from 'vitest'
import { render } from 'vitest-browser-react'
import { StrictMode, useState } from 'react'
import { StorageProvider } from '../../data/StorageContext'
import { freshStorage } from '../../test/seed'
import { MarkdownView } from './MarkdownView'
import { OcclusionEditor } from './OcclusionEditor'
import { serializeOcclusionBlock, type OcclusionBlock } from './occlusion'

// Minimal valid 1x1 PNG so <img> loads cleanly in headless Chromium.
const TINY_PNG = new Uint8Array([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xde, 0x00, 0x00, 0x00,
  0x0c, 0x49, 0x44, 0x41, 0x54, 0x08, 0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d, 0xb0, 0x00, 0x00, 0x00,
  0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
])

// Real-sized 200x200 SVG image so pointer drags operate on real pixel geometry.
const DIAGRAM_SVG = new TextEncoder().encode(
  '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200"><rect width="200" height="200" fill="#e5e7eb"/></svg>',
)

describe('Image Occlusion viewer & editor', () => {
  it('renders hide-all and hide-one masks accurately across unrevealed, revealed, and peek-all states', async () => {
    const storage = freshStorage()
    const asset = await storage.putAsset(TINY_PNG, 'image/png')

    const hideAllSource = serializeOcclusionBlock({
      v: 1,
      image: `asset:${asset.hash}`,
      mode: 'hide-all',
      alt: 'Diagram',
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.3, h: 0.2 },
        { id: 2, type: 'ellipse', x: 0.5, y: 0.5, w: 0.3, h: 0.2 },
      ],
    })

    const unrevealed = await render(
      <StorageProvider storage={storage}>
        <MarkdownView source={hideAllSource} clozeIndex={1} clozeRevealed={false} />
      </StorageProvider>,
    )
    await expect.poll(() => unrevealed.container.querySelector('img.io-img')?.getAttribute('src')).toMatch(/^blob:/)
    expect(unrevealed.container.querySelector('[data-mask-id="1"]')?.getAttribute('data-mask-state')).toBe('active')
    expect(unrevealed.container.querySelector('[data-mask-id="2"]')?.getAttribute('data-mask-state')).toBe('inactive')

    const revealed = await render(
      <StorageProvider storage={storage}>
        <MarkdownView source={hideAllSource} clozeIndex={1} clozeRevealed={true} />
      </StorageProvider>,
    )
    await expect.poll(() => revealed.container.querySelector('img.io-img')?.getAttribute('src')).toMatch(/^blob:/)
    expect(revealed.container.querySelector('[data-mask-id="1"]')?.getAttribute('data-mask-state')).toBe('revealed')
    expect(revealed.container.querySelector('[data-mask-id="2"]')?.getAttribute('data-mask-state')).toBe('inactive')

    const peekBtn = revealed.getByRole('button', { name: 'Show all masks' })
    await peekBtn.click()
    expect(revealed.container.querySelector('[data-mask-id="2"]')?.getAttribute('data-mask-state')).toBe('peek')

    const hideOneSource = serializeOcclusionBlock({
      v: 1,
      image: `asset:${asset.hash}`,
      mode: 'hide-one',
      masks: [
        { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.3, h: 0.2 },
        { id: 2, type: 'rect', x: 0.5, y: 0.5, w: 0.3, h: 0.2 },
      ],
    })
    const hideOne = await render(
      <StorageProvider storage={storage}>
        <MarkdownView source={hideOneSource} clozeIndex={1} clozeRevealed={false} />
      </StorageProvider>,
    )
    await expect.poll(() => hideOne.container.querySelector('img.io-img')?.getAttribute('src')).toMatch(/^blob:/)
    expect(hideOne.container.querySelector('[data-mask-id="1"]')).not.toBeNull()
    expect(hideOne.container.querySelector('[data-mask-id="2"]')).toBeNull()
  })

  it('supports grouping, ungrouping, mode switching, delete, and undo/redo in OcclusionEditor', async () => {
    const storage = freshStorage()
    const asset = await storage.putAsset(TINY_PNG, 'image/png')

    function Harness() {
      const [header, setHeader] = useState('Heart')
      const [block, setBlock] = useState<OcclusionBlock>({
        v: 1,
        image: `asset:${asset.hash}`,
        mode: 'hide-all',
        masks: [
          { id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.25, h: 0.2 },
          { id: 2, type: 'ellipse', x: 0.5, y: 0.5, w: 0.25, h: 0.2 },
        ],
      })
      return (
        <StrictMode>
          <StorageProvider storage={storage}>
            <OcclusionEditor
              header={header}
              onHeaderChange={setHeader}
              block={block}
              onBlockChange={setBlock}
              onReplaceImage={async () => {}}
            />
          </StorageProvider>
        </StrictMode>
      )
    }

    const screen = await render(<Harness />)
    await expect.poll(() => screen.container.querySelector('img.io-img')?.getAttribute('src')).toMatch(/^blob:/)
    expect(screen.container.textContent).toContain('2 masks · 2 cards')

    // Switch to Select tool, select first mask, Shift-select second mask, and Group them
    await screen.getByRole('button', { name: 'Select' }).click()
    const svg = screen.container.querySelector('svg.io-svg') as Element
    const mask0 = screen.container.querySelector('[data-editor-mask-index="0"]') as Element
    const mask1 = screen.container.querySelector('[data-editor-mask-index="1"]') as Element
    mask0.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, clientX: 20, clientY: 20 }))
    svg.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0 }))
    await expect.poll(() => mask0.classList.contains('is-selected')).toBe(true)

    mask1.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, shiftKey: true, clientX: 60, clientY: 60 }))
    svg.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0 }))
    await expect.poll(() => mask1.classList.contains('is-selected')).toBe(true)

    const groupBtn = screen.getByRole('button', { name: 'Group', exact: true })
    await groupBtn.click()
    expect(screen.container.textContent).toContain('2 masks · 1 card')

    // Undo restores 2 cards
    await screen.getByRole('button', { name: 'Undo' }).click()
    expect(screen.container.textContent).toContain('2 masks · 2 cards')

    // Redo re-applies grouping
    await screen.getByRole('button', { name: 'Redo' }).click()
    expect(screen.container.textContent).toContain('2 masks · 1 card')

    // Switch mode to Hide one, guess one
    await screen.getByRole('button', { name: 'Hide one, guess one' }).click()
    expect(
      screen.getByRole('button', { name: 'Hide one, guess one' }).element().getAttribute('aria-pressed'),
    ).toBe('true')

    // Re-select grouped mask and Ungroup it back into 2 cards
    mask0.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, clientX: 20, clientY: 20 }))
    svg.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0 }))
    await expect.poll(() => mask0.classList.contains('is-selected')).toBe(true)
    await screen.getByRole('button', { name: 'Ungroup', exact: true }).click()
    expect(screen.container.textContent).toContain('2 masks · 2 cards')

    // Delete selected mask via Delete button
    mask0.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, clientX: 20, clientY: 20 }))
    svg.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0 }))
    await expect.poll(() => mask0.classList.contains('is-selected')).toBe(true)
    await screen.getByRole('button', { name: 'Delete' }).click()
    expect(screen.container.textContent).toContain('1 mask · 1 card')
  })

  it('draws rect and ellipse masks with expected geometry and moves a mask via pointer drag', async () => {
    const storage = freshStorage()
    const asset = await storage.putAsset(DIAGRAM_SVG, 'image/svg+xml')

    function Harness() {
      const [header, setHeader] = useState('Diagram')
      const [block, setBlock] = useState<OcclusionBlock>({
        v: 1,
        image: `asset:${asset.hash}`,
        mode: 'hide-all',
        masks: [],
      })
      return (
        <StrictMode>
          <StorageProvider storage={storage}>
            <OcclusionEditor
              header={header}
              onHeaderChange={setHeader}
              block={block}
              onBlockChange={setBlock}
              onReplaceImage={async () => {}}
            />
          </StorageProvider>
        </StrictMode>
      )
    }

    const screen = await render(<Harness />)
    await expect.poll(() => screen.container.querySelector('img.io-img')?.getAttribute('src')).toMatch(/^blob:/)
    await expect.poll(() => screen.container.querySelector('svg.io-svg')?.getAttribute('viewBox')).toBe('0 0 200 200')

    const svg = screen.container.querySelector('svg.io-svg') as SVGSVGElement
    await expect.poll(() => svg.getBoundingClientRect().width).toBeGreaterThanOrEqual(100)
    const rect = svg.getBoundingClientRect()

    // Draw a rectangle mask from (0.15, 0.2) to (0.45, 0.5)
    await screen.getByRole('button', { name: 'Rect' }).click()
    svg.dispatchEvent(
      new PointerEvent('pointerdown', {
        bubbles: true,
        button: 0,
        pointerId: 1,
        clientX: rect.left + rect.width * 0.15,
        clientY: rect.top + rect.height * 0.2,
      }),
    )
    await expect.poll(() => screen.container.querySelector('rect.io-mask--draft')).not.toBeNull()

    svg.dispatchEvent(
      new PointerEvent('pointermove', {
        bubbles: true,
        button: 0,
        pointerId: 1,
        clientX: rect.left + rect.width * 0.45,
        clientY: rect.top + rect.height * 0.5,
      }),
    )
    await expect
      .poll(() => Number(screen.container.querySelector('rect.io-mask--draft')?.getAttribute('width') ?? 0))
      .toBeGreaterThan(0)

    svg.dispatchEvent(
      new PointerEvent('pointerup', {
        bubbles: true,
        button: 0,
        pointerId: 1,
        clientX: rect.left + rect.width * 0.45,
        clientY: rect.top + rect.height * 0.5,
      }),
    )
    await expect.poll(() => screen.container.querySelector('.io-mask--draft')).toBeNull()
    await expect.poll(() => screen.container.textContent).toContain('1 mask · 1 card')

    const drawnRect = screen.container.querySelector('[data-editor-mask-index="0"] rect.io-mask') as SVGRectElement
    expect(drawnRect).not.toBeNull()
    expect(Number(drawnRect.getAttribute('x')) / 200).toBeCloseTo(0.15, 2)
    expect(Number(drawnRect.getAttribute('y')) / 200).toBeCloseTo(0.2, 2)
    expect(Number(drawnRect.getAttribute('width')) / 200).toBeCloseTo(0.3, 2)
    expect(Number(drawnRect.getAttribute('height')) / 200).toBeCloseTo(0.3, 2)

    // Draw an ellipse mask from (0.55, 0.15) to (0.85, 0.45)
    await screen.getByRole('button', { name: 'Ellipse' }).click()
    svg.dispatchEvent(
      new PointerEvent('pointerdown', {
        bubbles: true,
        button: 0,
        pointerId: 2,
        clientX: rect.left + rect.width * 0.55,
        clientY: rect.top + rect.height * 0.15,
      }),
    )
    await expect.poll(() => screen.container.querySelector('ellipse.io-mask--draft')).not.toBeNull()

    svg.dispatchEvent(
      new PointerEvent('pointermove', {
        bubbles: true,
        button: 0,
        pointerId: 2,
        clientX: rect.left + rect.width * 0.85,
        clientY: rect.top + rect.height * 0.45,
      }),
    )
    await expect
      .poll(() => Number(screen.container.querySelector('ellipse.io-mask--draft')?.getAttribute('rx') ?? 0))
      .toBeGreaterThan(0)

    svg.dispatchEvent(
      new PointerEvent('pointerup', {
        bubbles: true,
        button: 0,
        pointerId: 2,
        clientX: rect.left + rect.width * 0.85,
        clientY: rect.top + rect.height * 0.45,
      }),
    )
    await expect.poll(() => screen.container.querySelector('.io-mask--draft')).toBeNull()
    await expect.poll(() => screen.container.textContent).toContain('2 masks · 2 cards')

    const drawnEllipse = screen.container.querySelector(
      '[data-editor-mask-index="1"] ellipse.io-mask',
    ) as SVGEllipseElement
    expect(drawnEllipse).not.toBeNull()
    expect(Number(drawnEllipse.getAttribute('cx')) / 200).toBeCloseTo(0.7, 2)
    expect(Number(drawnEllipse.getAttribute('cy')) / 200).toBeCloseTo(0.3, 2)
    expect(Number(drawnEllipse.getAttribute('rx')) / 200).toBeCloseTo(0.15, 2)
    expect(Number(drawnEllipse.getAttribute('ry')) / 200).toBeCloseTo(0.15, 2)

    // Move the drawn rect mask by (+0.1, +0.15) in Select mode and verify its SVG coordinates change
    await screen.getByRole('button', { name: 'Select' }).click()
    const rectGroup = screen.container.querySelector('[data-editor-mask-index="0"]') as Element
    const beforeX = Number(drawnRect.getAttribute('x'))
    const beforeY = Number(drawnRect.getAttribute('y'))

    rectGroup.dispatchEvent(
      new PointerEvent('pointerdown', {
        bubbles: true,
        button: 0,
        pointerId: 3,
        clientX: rect.left + rect.width * 0.3,
        clientY: rect.top + rect.height * 0.35,
      }),
    )
    await expect.poll(() => rectGroup.classList.contains('is-selected')).toBe(true)

    svg.dispatchEvent(
      new PointerEvent('pointermove', {
        bubbles: true,
        button: 0,
        pointerId: 3,
        clientX: rect.left + rect.width * 0.4,
        clientY: rect.top + rect.height * 0.5,
      }),
    )
    await expect.poll(() => Number(drawnRect.getAttribute('x'))).toBeCloseTo(beforeX + 20, 0)
    await expect.poll(() => Number(drawnRect.getAttribute('y'))).toBeCloseTo(beforeY + 30, 0)

    svg.dispatchEvent(
      new PointerEvent('pointerup', {
        bubbles: true,
        button: 0,
        pointerId: 3,
        clientX: rect.left + rect.width * 0.4,
        clientY: rect.top + rect.height * 0.5,
      }),
    )
    expect(Number(drawnRect.getAttribute('x'))).toBeCloseTo(beforeX + 20, 0)
    expect(Number(drawnRect.getAttribute('y'))).toBeCloseTo(beforeY + 30, 0)
  })

  it('updates stage transform on zoom controls and pan drag without mutating masks', async () => {
    const storage = freshStorage()
    const asset = await storage.putAsset(DIAGRAM_SVG, 'image/svg+xml')

    function Harness() {
      const [header, setHeader] = useState('Zoom & Pan')
      const [block, setBlock] = useState<OcclusionBlock>({
        v: 1,
        image: `asset:${asset.hash}`,
        mode: 'hide-all',
        masks: [{ id: 1, type: 'rect', x: 0.1, y: 0.1, w: 0.25, h: 0.2 }],
      })
      return (
        <StrictMode>
          <StorageProvider storage={storage}>
            <OcclusionEditor
              header={header}
              onHeaderChange={setHeader}
              block={block}
              onBlockChange={setBlock}
              onReplaceImage={async () => {}}
            />
          </StorageProvider>
        </StrictMode>
      )
    }

    const screen = await render(<Harness />)
    await expect.poll(() => screen.container.querySelector('svg.io-svg')?.getAttribute('viewBox')).toBe('0 0 200 200')

    const stage = screen.container.querySelector('.io-stage') as HTMLElement
    const svg = screen.container.querySelector('svg.io-svg') as SVGSVGElement
    expect(stage.style.transform).toBe('translate(0px, 0px) scale(1)')

    // Zoom in, reset, zoom out, reset
    await screen.getByRole('button', { name: 'Zoom in' }).click()
    await expect.poll(() => stage.style.transform).toBe('translate(0px, 0px) scale(1.25)')

    await screen.getByRole('button', { name: '125%' }).click()
    await expect.poll(() => stage.style.transform).toBe('translate(0px, 0px) scale(1)')

    await screen.getByRole('button', { name: 'Zoom out' }).click()
    await expect.poll(() => stage.style.transform).toBe('translate(0px, 0px) scale(0.75)')

    await screen.getByRole('button', { name: '75%' }).click()
    await expect.poll(() => stage.style.transform).toBe('translate(0px, 0px) scale(1)')

    // Pan tool drag translates .io-stage without changing mask count
    await screen.getByRole('button', { name: 'Pan' }).click()
    svg.dispatchEvent(
      new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 4, clientX: 50, clientY: 50 }),
    )
    await expect
      .poll(() => {
        svg.dispatchEvent(
          new PointerEvent('pointermove', { bubbles: true, button: 0, pointerId: 4, clientX: 90, clientY: 80 }),
        )
        return stage.style.transform
      })
      .toBe('translate(40px, 30px) scale(1)')

    svg.dispatchEvent(
      new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 4, clientX: 90, clientY: 80 }),
    )
    expect(stage.style.transform).toBe('translate(40px, 30px) scale(1)')
    expect(screen.container.textContent).toContain('1 mask · 1 card')
  })
})
