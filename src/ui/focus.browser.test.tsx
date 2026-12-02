import { expect, test } from 'vitest'
import { render } from 'vitest-browser-react'
import { userEvent } from 'vitest/browser'
import './styles.css'

test('keyboard navigation gives controls a consistent visible focus ring', async () => {
  const { container } = await render(
    <div>
      <button type="button">Action</button>
      <a href="#target">Destination</a>
      <input aria-label="Name" />
      <select aria-label="Choice"><option>One</option></select>
    </div>,
  )

  const button = container.querySelector<HTMLButtonElement>('button')!
  expect(getComputedStyle(button).fontFamily).toBe(getComputedStyle(document.body).fontFamily)

  // Enter keyboard focus modality via Tab. On WebKit without Full Keyboard
  // Access (e.g. macOS default), plain Tab skips buttons and links and jumps
  // straight to the text input; when that happens, verify Tab still focused
  // the text input and check each control's keyboard focus-visible ring.
  await userEvent.tab()
  const tabsToAllControls = document.activeElement === button
  if (!tabsToAllControls) {
    expect(navigator.userAgent).toMatch(/AppleWebKit/)
    expect(navigator.userAgent).not.toMatch(/Chrome/)
    expect(document.activeElement).toBe(container.querySelector('input'))
  }

  for (const [index, selector] of ['button', 'a', 'input', 'select'].entries()) {
    const control = container.querySelector<HTMLElement>(selector)!
    if (tabsToAllControls) {
      if (index > 0) await userEvent.tab()
    } else {
      control.focus()
    }
    expect(document.activeElement).toBe(control)
    expect(control.matches(':focus-visible')).toBe(true)
    expect(getComputedStyle(control).outlineWidth).toBe('2px')
    expect(getComputedStyle(control).outlineStyle).toBe('solid')
  }
})
