import { describe, it, expect, beforeEach } from 'vitest'
import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { ThemeToggle } from './ThemeToggle'
import { THEME_KEY } from './theme'

describe('ThemeToggle', () => {
  beforeEach(() => {
    localStorage.clear()
    delete document.documentElement.dataset.theme
    delete document.documentElement.dataset.themePref
  })

  it('reflects an already-applied dark theme', () => {
    document.documentElement.dataset.theme = 'dark'
    render(<ThemeToggle />)

    const btn = screen.getByRole('button', { name: 'Appearance: Dark — switch to System' })
    expect(btn).toHaveTextContent('Dark')
  })

  it('cycles System -> Light -> Dark -> System and persists preference', async () => {
    render(<ThemeToggle />)
    const btn = screen.getByRole('button', { name: 'Appearance: System — switch to Light' })
    expect(btn).toHaveTextContent('System')

    await userEvent.click(btn)
    expect(document.documentElement.dataset.theme).toBe('light')
    expect(localStorage.getItem(THEME_KEY)).toBe('light')
    expect(btn).toHaveAccessibleName('Appearance: Light — switch to Dark')
    expect(btn).toHaveTextContent('Light')

    await userEvent.click(btn)
    expect(document.documentElement.dataset.theme).toBe('dark')
    expect(localStorage.getItem(THEME_KEY)).toBe('dark')
    expect(btn).toHaveAccessibleName('Appearance: Dark — switch to System')
    expect(btn).toHaveTextContent('Dark')

    await userEvent.click(btn)
    expect(document.documentElement.dataset.themePref).toBe('system')
    expect(localStorage.getItem(THEME_KEY)).toBe('system')
    expect(btn).toHaveAccessibleName('Appearance: System — switch to Light')
    expect(btn).toHaveTextContent('System')
  })
})
