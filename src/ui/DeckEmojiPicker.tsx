import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ClipboardEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
} from 'react'
import { createPortal } from 'react-dom'
import { extractPastedEmoji } from '../domain/deckIcon'
import {
  EMOJI_CATEGORIES,
  emojiEntryFor,
  loadRecentEmojis,
  recordRecentEmoji,
  searchEmojiCatalog,
  type EmojiEntry,
} from './emojiCatalog'
import { isMacPlatform } from './platform'

export interface DeckEmojiPickerProps {
  value?: string
  onChange: (icon: string | null) => void
  size?: 'md' | 'sm'
  align?: 'left' | 'right'
  disabled?: boolean
  ariaLabel?: string
}

interface PopoverPosition {
  top: number
  left: number
  upward: boolean
}

const GRID_COLUMNS = 8
const RECENTS_CATEGORY_ID = 'recents'
const POPOVER_GAP = 6
const VIEWPORT_MARGIN = 12
const DEFAULT_POPOVER_WIDTH = 304
const DEFAULT_POPOVER_HEIGHT = 345
const DEFAULT_HEADER_HEIGHT = 56

function computePopoverPosition(
  triggerRect: DOMRect,
  align: 'left' | 'right',
  measuredWidth?: number,
  measuredHeight?: number,
): PopoverPosition {
  const viewportW = window.innerWidth
  const viewportH = window.innerHeight
  const maxW = Math.max(0, viewportW - VIEWPORT_MARGIN * 2)
  const maxH = Math.max(0, viewportH - VIEWPORT_MARGIN * 2)
  const width = Math.min(measuredWidth || DEFAULT_POPOVER_WIDTH, maxW)
  const height = Math.min(measuredHeight || DEFAULT_POPOVER_HEIGHT, maxH)

  const headerEl = document.querySelector<HTMLElement>('.page-header')
  const headerRect = headerEl?.getBoundingClientRect()
  const headerBottom =
    headerRect && headerRect.height > 0 && headerRect.top <= 4 ? headerRect.bottom : 0
  const topSafeEdge = Math.max(
    VIEWPORT_MARGIN,
    headerBottom > 0 ? headerBottom + 4 : DEFAULT_HEADER_HEIGHT,
  )

  const spaceBelow = viewportH - triggerRect.bottom - POPOVER_GAP - VIEWPORT_MARGIN
  const spaceAbove = triggerRect.top - POPOVER_GAP - topSafeEdge
  const upward = spaceBelow < height && spaceAbove > spaceBelow

  const rawTop = upward
    ? triggerRect.top - POPOVER_GAP - height
    : triggerRect.bottom + POPOVER_GAP
  const maxTop = Math.max(VIEWPORT_MARGIN, viewportH - height - VIEWPORT_MARGIN)
  const top = Math.min(Math.max(VIEWPORT_MARGIN, rawTop), maxTop)

  const idealLeft = align === 'right' ? triggerRect.right - width : triggerRect.left
  const maxLeft = Math.max(VIEWPORT_MARGIN, viewportW - width - VIEWPORT_MARGIN)
  const left = Math.min(Math.max(VIEWPORT_MARGIN, idealLeft), maxLeft)

  return { top: Math.round(top), left: Math.round(left), upward }
}

function CategoryTabIcon({ id }: { id: string }): ReactNode {
  switch (id) {
    case RECENTS_CATEGORY_ID:
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <circle cx="8" cy="8" r="5.75" />
          <path d="M8 4.75V8l2.25 1.5" />
        </svg>
      )
    case 'objects-study':
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <path d="M2.5 3.75A1.75 1.75 0 0 1 4.25 2H7.5v11.5H4.25A1.75 1.75 0 0 0 2.5 15V3.75Z" />
          <path d="M13.5 3.75A1.75 1.75 0 0 0 11.75 2H8.5v11.5h3.25A1.75 1.75 0 0 1 13.5 15V3.75Z" />
        </svg>
      )
    case 'animals-nature':
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <path d="M3 13c0-5.5 4.25-9.5 10-10-.5 5.75-4.5 10-10 10Z" />
          <path d="M3 13 8.5 7.5" />
        </svg>
      )
    case 'languages-places':
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <circle cx="8" cy="8" r="5.75" />
          <path d="M2.5 8h11M8 2.25c1.6 1.7 2.5 3.7 2.5 5.75S9.6 12.05 8 13.75c-1.6-1.7-2.5-3.7-2.5-5.75S6.4 3.95 8 2.25Z" />
        </svg>
      )
    case 'symbols-colors':
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <path d="M8 2.25 9.6 6.4 13.75 8 9.6 9.6 8 13.75 6.4 9.6 2.25 8 6.4 6.4 8 2.25Z" />
        </svg>
      )
    case 'smileys-people':
    default:
      return (
        <svg viewBox="0 0 16 16" aria-hidden="true">
          <circle cx="8" cy="8" r="5.75" />
          <circle cx="6.1" cy="6.8" r="0.65" fill="currentColor" stroke="none" />
          <circle cx="9.9" cy="6.8" r="0.65" fill="currentColor" stroke="none" />
          <path d="M5.75 9.6a2.7 2.7 0 0 0 4.5 0" />
        </svg>
      )
  }
}

export function DeckEmojiPicker({
  value,
  onChange,
  size = 'md',
  align = 'left',
  disabled = false,
  ariaLabel,
}: DeckEmojiPickerProps) {
  const [open, setOpen] = useState(false)
  const [popoverPos, setPopoverPos] = useState<PopoverPosition | null>(null)
  const [query, setQuery] = useState('')
  const [recents, setRecents] = useState<string[]>([])
  const [activeCategory, setActiveCategory] = useState<string>(EMOJI_CATEGORIES[0].id)
  const [activeCellKey, setActiveCellKey] = useState<string | null>(null)

  const wrapRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const popoverRef = useRef<HTMLDivElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const gridRef = useRef<HTMLDivElement>(null)
  const sectionRefs = useRef<Record<string, HTMLDivElement | null>>({})
  const isComposingRef = useRef(false)
  const programmaticScrollRef = useRef(false)
  const programmaticScrollTimerRef = useRef<number | null>(null)
  const prevHadQueryRef = useRef(false)

  const nativeShortcut = isMacPlatform() ? '⌃⌘Space' : 'Win+.'

  const clearProgrammaticScrollGuard = useCallback(() => {
    programmaticScrollRef.current = false
    if (programmaticScrollTimerRef.current !== null) {
      window.clearTimeout(programmaticScrollTimerRef.current)
      programmaticScrollTimerRef.current = null
    }
  }, [])

  const updatePopoverPosition = useCallback(() => {
    const trigger = triggerRef.current
    if (!trigger) return
    const triggerRect = trigger.getBoundingClientRect()
    if (triggerRect.bottom < 0 || triggerRect.top > window.innerHeight) {
      setOpen(false)
      return
    }
    const popoverRect = popoverRef.current?.getBoundingClientRect()
    setPopoverPos(
      computePopoverPosition(
        triggerRect,
        align,
        popoverRect?.width || undefined,
        popoverRect?.height || undefined,
      ),
    )
  }, [align])

  useLayoutEffect(() => {
    if (!open) return
    updatePopoverPosition()
  }, [open, updatePopoverPosition])

  useEffect(() => {
    if (!open) {
      clearProgrammaticScrollGuard()
      isComposingRef.current = false
      return
    }
    const loadedRecents = loadRecentEmojis()
    setRecents(loadedRecents)
    setActiveCategory(loadedRecents.length > 0 ? RECENTS_CATEGORY_ID : EMOJI_CATEGORIES[0].id)
    setActiveCellKey(null)
    prevHadQueryRef.current = false
    const raf = requestAnimationFrame(() => searchRef.current?.focus())
    const onMouseDown = (e: MouseEvent) => {
      const target = e.target as Node
      if (wrapRef.current?.contains(target) || popoverRef.current?.contains(target)) {
        return
      }
      setOpen(false)
    }
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.isComposing || isComposingRef.current) return
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        setOpen(false)
        triggerRef.current?.focus()
      }
    }
    const onViewportChange = (e: Event) => {
      if (e.type === 'scroll' && popoverRef.current?.contains(e.target as Node)) {
        return
      }
      updatePopoverPosition()
    }
    document.addEventListener('mousedown', onMouseDown)
    document.addEventListener('keydown', onKeyDown, { capture: true })
    window.addEventListener('resize', onViewportChange, { passive: true })
    window.addEventListener('scroll', onViewportChange, { capture: true, passive: true })
    return () => {
      cancelAnimationFrame(raf)
      clearProgrammaticScrollGuard()
      document.removeEventListener('mousedown', onMouseDown)
      document.removeEventListener('keydown', onKeyDown, { capture: true })
      window.removeEventListener('resize', onViewportChange)
      window.removeEventListener('scroll', onViewportChange, { capture: true })
    }
  }, [open, clearProgrammaticScrollGuard, updatePopoverPosition])

  function toggleOpen() {
    if (disabled) return
    if (!open && triggerRef.current) {
      setPopoverPos(computePopoverPosition(triggerRef.current.getBoundingClientRect(), align))
      setQuery('')
      setActiveCellKey(null)
    }
    setOpen((prev) => !prev)
  }

  function selectEmoji(emoji: string) {
    try {
      setRecents(recordRecentEmoji(emoji))
    } catch {
      // Never block icon selection if recents persistence/validation fails.
    }
    onChange(emoji)
    setOpen(false)
    setQuery('')
    triggerRef.current?.focus()
  }

  function clearEmoji() {
    onChange(null)
    setOpen(false)
    setQuery('')
    triggerRef.current?.focus()
  }

  function handleSearchChange(next: string, composing = false) {
    if (!composing) {
      const pasted = extractPastedEmoji(next)
      if (pasted) {
        selectEmoji(pasted)
        return
      }
    }
    setQuery(next)
  }

  function handleSearchPaste(e: ClipboardEvent<HTMLInputElement>) {
    const text = e.clipboardData.getData('text')
    const pasted = extractPastedEmoji(text)
    if (pasted) {
      e.preventDefault()
      selectEmoji(pasted)
    }
  }

  const trimmedQuery = query.trim()
  const filteredEntries = useMemo(
    () => (trimmedQuery ? searchEmojiCatalog(trimmedQuery) : []),
    [trimmedQuery],
  )
  const recentEntries = useMemo<EmojiEntry[]>(
    () => recents.map((emoji) => emojiEntryFor(emoji)),
    [recents],
  )
  const categoryTabs = useMemo(
    () => [
      ...(recentEntries.length > 0 ? [{ id: RECENTS_CATEGORY_ID, label: 'Recents' }] : []),
      ...EMOJI_CATEGORIES.map((category) => ({ id: category.id, label: category.label })),
    ],
    [recentEntries.length],
  )

  const allCellKeys = useMemo(() => {
    if (trimmedQuery) {
      return filteredEntries.map((entry) => `search:${entry.emoji}`)
    }
    const keys: string[] = []
    for (const entry of recentEntries) keys.push(`recent:${entry.emoji}`)
    for (const category of EMOJI_CATEGORIES) {
      for (const entry of category.items) keys.push(`${category.id}:${entry.emoji}`)
    }
    return keys
  }, [trimmedQuery, filteredEntries, recentEntries])

  const effectiveRovingCellKey = useMemo(() => {
    if (activeCellKey && allCellKeys.includes(activeCellKey)) return activeCellKey
    if (value) {
      const selectedKey = allCellKeys.find((key) => key.endsWith(`:${value}`))
      if (selectedKey) return selectedKey
    }
    return allCellKeys[0] ?? null
  }, [activeCellKey, allCellKeys, value])

  useEffect(() => {
    if (!open) return
    const hasQuery = trimmedQuery.length > 0
    if (prevHadQueryRef.current && !hasQuery) {
      clearProgrammaticScrollGuard()
      setActiveCategory(categoryTabs[0]?.id ?? EMOJI_CATEGORIES[0].id)
      setActiveCellKey(null)
      if (gridRef.current) {
        gridRef.current.scrollTop = 0
      }
    } else if (!prevHadQueryRef.current && hasQuery) {
      setActiveCellKey(null)
    }
    prevHadQueryRef.current = hasQuery
  }, [open, trimmedQuery, categoryTabs, clearProgrammaticScrollGuard])

  function firstCellKeyForCategory(categoryId: string): string | null {
    if (categoryId === RECENTS_CATEGORY_ID) {
      return recentEntries[0] ? `recent:${recentEntries[0].emoji}` : null
    }
    const category = EMOJI_CATEGORIES.find((cat) => cat.id === categoryId)
    return category?.items[0] ? `${category.id}:${category.items[0].emoji}` : null
  }

  function jumpToCategory(categoryId: string) {
    setActiveCategory(categoryId)
    const firstKey = firstCellKeyForCategory(categoryId)
    if (firstKey) setActiveCellKey(firstKey)
    const body = gridRef.current
    const section = sectionRefs.current[categoryId]
    if (!body || !section) return
    programmaticScrollRef.current = true
    if (programmaticScrollTimerRef.current !== null) {
      window.clearTimeout(programmaticScrollTimerRef.current)
    }
    const targetTop = section.offsetTop - body.offsetTop - 8
    body.scrollTop = Math.max(0, targetTop)
    programmaticScrollTimerRef.current = window.setTimeout(() => {
      programmaticScrollRef.current = false
      programmaticScrollTimerRef.current = null
    }, 150)
  }

  function handleBodyScroll() {
    if (trimmedQuery || programmaticScrollRef.current) return
    const body = gridRef.current
    if (!body) return
    if (
      body.scrollHeight > body.clientHeight &&
      body.scrollTop + body.clientHeight >= body.scrollHeight - 2
    ) {
      const lastTab = categoryTabs[categoryTabs.length - 1]
      if (lastTab) setActiveCategory(lastTab.id)
      return
    }
    const threshold = body.scrollTop + body.offsetTop + 16
    let current = categoryTabs[0]?.id ?? EMOJI_CATEGORIES[0].id
    for (const tab of categoryTabs) {
      const section = sectionRefs.current[tab.id]
      if (section && section.offsetTop <= threshold) {
        current = tab.id
      }
    }
    setActiveCategory(current)
  }

  function handlePopoverKeyDown(e: ReactKeyboardEvent<HTMLDivElement>) {
    if (e.key !== 'Tab' || !popoverRef.current) return
    const focusables = Array.from(
      popoverRef.current.querySelectorAll<HTMLElement>(
        'input:not([disabled]), button:not([disabled]):not([tabindex="-1"]), [tabindex]:not([tabindex="-1"])',
      ),
    ).filter((el) => el.getClientRects().length > 0)
    if (focusables.length === 0) return
    e.preventDefault()
    const active = document.activeElement as HTMLElement | null
    const currentIdx = active ? focusables.indexOf(active) : -1
    if (currentIdx === -1) {
      ;(e.shiftKey ? focusables[focusables.length - 1] : focusables[0]).focus()
      return
    }
    const delta = e.shiftKey ? -1 : 1
    const nextIdx = (currentIdx + delta + focusables.length) % focusables.length
    focusables[nextIdx]?.focus()
  }

  function handleTabKeyDown(e: ReactKeyboardEvent<HTMLDivElement>) {
    const tabs = Array.from(
      e.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]'),
    )
    if (tabs.length === 0) return
    const idx = tabs.indexOf(document.activeElement as HTMLButtonElement)
    if (idx === -1) return
    let nextIdx: number | null = null
    if (e.key === 'ArrowRight') nextIdx = (idx + 1) % tabs.length
    else if (e.key === 'ArrowLeft') nextIdx = (idx - 1 + tabs.length) % tabs.length
    else if (e.key === 'Home') nextIdx = 0
    else if (e.key === 'End') nextIdx = tabs.length - 1
    if (nextIdx !== null) {
      e.preventDefault()
      const targetTab = categoryTabs[nextIdx]
      tabs[nextIdx]?.focus()
      if (targetTab) jumpToCategory(targetTab.id)
    }
  }

  function getGridSections(): HTMLButtonElement[][] {
    const grids = Array.from(
      gridRef.current?.querySelectorAll<HTMLElement>('.emoji-picker-grid') ?? [],
    )
    return grids
      .map((grid) =>
        Array.from(grid.querySelectorAll<HTMLButtonElement>('button.emoji-picker-cell')),
      )
      .filter((buttons) => buttons.length > 0)
  }

  function handleSearchKeyDown(e: ReactKeyboardEvent<HTMLInputElement>) {
    if (isComposingRef.current || e.nativeEvent.isComposing) return
    if (e.key === 'ArrowDown') {
      const rovingTarget =
        gridRef.current?.querySelector<HTMLButtonElement>('button.emoji-picker-cell[tabindex="0"]') ??
        gridRef.current?.querySelector<HTMLButtonElement>('button.emoji-picker-cell')
      if (rovingTarget) {
        e.preventDefault()
        rovingTarget.focus()
      }
    } else if (e.key === 'Enter') {
      e.preventDefault()
      if (trimmedQuery && filteredEntries.length > 0) {
        selectEmoji(filteredEntries[0].emoji)
      }
    }
  }

  function handleGridKeyDown(e: ReactKeyboardEvent<HTMLDivElement>) {
    const sections = getGridSections()
    if (sections.length === 0) return
    const activeEl = document.activeElement as HTMLButtonElement | null
    if (!activeEl) return

    let sectionIdx = -1
    let localIdx = -1
    for (let s = 0; s < sections.length; s++) {
      const found = sections[s].indexOf(activeEl)
      if (found !== -1) {
        sectionIdx = s
        localIdx = found
        break
      }
    }
    if (sectionIdx === -1) return

    const section = sections[sectionIdx]
    const row = Math.floor(localIdx / GRID_COLUMNS)
    const col = localIdx % GRID_COLUMNS
    const rowCount = Math.ceil(section.length / GRID_COLUMNS)

    let target: HTMLButtonElement | null = null
    if (e.key === 'ArrowRight') {
      if (localIdx + 1 < section.length) {
        target = section[localIdx + 1]
      } else if (sectionIdx + 1 < sections.length) {
        target = sections[sectionIdx + 1][0]
      } else {
        target = section[localIdx]
      }
    } else if (e.key === 'ArrowLeft') {
      if (localIdx > 0) {
        target = section[localIdx - 1]
      } else if (sectionIdx > 0) {
        const prevSec = sections[sectionIdx - 1]
        target = prevSec[prevSec.length - 1]
      } else {
        target = section[0]
      }
    } else if (e.key === 'ArrowDown') {
      if (row + 1 < rowCount) {
        target = section[Math.min(section.length - 1, (row + 1) * GRID_COLUMNS + col)]
      } else if (sectionIdx + 1 < sections.length) {
        const nextSec = sections[sectionIdx + 1]
        target = nextSec[Math.min(nextSec.length - 1, Math.min(GRID_COLUMNS - 1, col))]
      } else {
        target = section[localIdx]
      }
    } else if (e.key === 'ArrowUp') {
      if (row > 0) {
        target = section[(row - 1) * GRID_COLUMNS + col]
      } else if (sectionIdx > 0) {
        const prevSec = sections[sectionIdx - 1]
        const prevLastRowStart = Math.floor((prevSec.length - 1) / GRID_COLUMNS) * GRID_COLUMNS
        target = prevSec[Math.min(prevSec.length - 1, prevLastRowStart + col)]
      } else {
        e.preventDefault()
        searchRef.current?.focus()
        return
      }
    } else if (e.key === 'Home') {
      target = sections[0][0]
    } else if (e.key === 'End') {
      const lastSec = sections[sections.length - 1]
      target = lastSec[lastSec.length - 1]
    }

    if (target) {
      e.preventDefault()
      target.focus()
    }
  }

  const triggerLabel =
    ariaLabel ?? (value ? `Deck icon ${value} — change` : 'Choose deck icon')

  const popoverNode =
    open && popoverPos
      ? createPortal(
          <div
            ref={popoverRef}
            className={`emoji-picker-popover${popoverPos.upward ? ' is-upward' : ''}${align === 'right' ? ' is-right' : ''}`}
            style={{ top: popoverPos.top, left: popoverPos.left }}
            role="dialog"
            aria-label="Choose deck icon"
            onKeyDown={handlePopoverKeyDown}
          >
            <div className="emoji-picker-search-bar">
              <svg className="emoji-picker-search-icon" viewBox="0 0 16 16" aria-hidden="true">
                <circle cx="7" cy="7" r="4.5" />
                <path d="m10.5 10.5 3 3" />
              </svg>
              <input
                ref={searchRef}
                type="text"
                className="emoji-picker-search-input"
                placeholder="Search emoji or paste one…"
                aria-label="Search emoji or paste one"
                autoComplete="off"
                spellCheck={false}
                value={query}
                onCompositionStart={() => {
                  isComposingRef.current = true
                }}
                onCompositionEnd={(e) => {
                  isComposingRef.current = false
                  handleSearchChange(e.currentTarget.value, false)
                }}
                onChange={(e) => {
                  const composing =
                    isComposingRef.current ||
                    Boolean((e.nativeEvent as InputEvent | undefined)?.isComposing)
                  handleSearchChange(e.target.value, composing)
                }}
                onPaste={handleSearchPaste}
                onKeyDown={handleSearchKeyDown}
              />
            </div>

            {!trimmedQuery && (
              <div
                className="emoji-picker-tabs"
                role="tablist"
                aria-label="Emoji categories"
                onKeyDown={handleTabKeyDown}
              >
                {categoryTabs.map((tab) => {
                  const isActive = activeCategory === tab.id
                  return (
                    <button
                      key={tab.id}
                      type="button"
                      role="tab"
                      className={`emoji-picker-tab${isActive ? ' is-active' : ''}`}
                      aria-selected={isActive}
                      aria-label={tab.label}
                      title={tab.label}
                      tabIndex={isActive ? 0 : -1}
                      onMouseDown={(e) => e.preventDefault()}
                      onClick={() => jumpToCategory(tab.id)}
                    >
                      <CategoryTabIcon id={tab.id} />
                    </button>
                  )
                })}
              </div>
            )}

            <div
              ref={gridRef}
              className="emoji-picker-body"
              onScroll={handleBodyScroll}
              onKeyDown={handleGridKeyDown}
            >
              {trimmedQuery ? (
                filteredEntries.length > 0 ? (
                  <div className="emoji-picker-grid" role="group" aria-label="Search results">
                    {filteredEntries.map((entry) => {
                      const cellKey = `search:${entry.emoji}`
                      return (
                        <button
                          key={entry.emoji}
                          type="button"
                          className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                          title={entry.name}
                          aria-label={entry.name}
                          aria-pressed={entry.emoji === value}
                          tabIndex={effectiveRovingCellKey === cellKey ? 0 : -1}
                          onFocus={() => setActiveCellKey(cellKey)}
                          onMouseDown={(e) => e.preventDefault()}
                          onClick={() => selectEmoji(entry.emoji)}
                        >
                          {entry.emoji}
                        </button>
                      )
                    })}
                  </div>
                ) : (
                  <p className="emoji-picker-empty">
                    No matching emoji — press {nativeShortcut} to insert any emoji.
                  </p>
                )
              ) : (
                <>
                  {recentEntries.length > 0 && (
                    <div
                      className="emoji-picker-section"
                      ref={(el) => {
                        sectionRefs.current[RECENTS_CATEGORY_ID] = el
                      }}
                    >
                      <div className="emoji-picker-section-label">Recents</div>
                      <div className="emoji-picker-grid" role="group" aria-label="Recents">
                        {recentEntries.map((entry) => {
                          const cellKey = `recent:${entry.emoji}`
                          return (
                            <button
                              key={`recent-${entry.emoji}`}
                              type="button"
                              className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                              title={entry.name}
                              aria-label={entry.name}
                              aria-pressed={entry.emoji === value}
                              tabIndex={effectiveRovingCellKey === cellKey ? 0 : -1}
                              onFocus={() => setActiveCellKey(cellKey)}
                              onMouseDown={(e) => e.preventDefault()}
                              onClick={() => selectEmoji(entry.emoji)}
                            >
                              {entry.emoji}
                            </button>
                          )
                        })}
                      </div>
                    </div>
                  )}
                  {EMOJI_CATEGORIES.map((category) => (
                    <div
                      key={category.id}
                      className="emoji-picker-section"
                      ref={(el) => {
                        sectionRefs.current[category.id] = el
                      }}
                    >
                      <div className="emoji-picker-section-label">{category.label}</div>
                      <div className="emoji-picker-grid" role="group" aria-label={category.label}>
                        {category.items.map((entry) => {
                          const cellKey = `${category.id}:${entry.emoji}`
                          return (
                            <button
                              key={entry.emoji}
                              type="button"
                              className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                              title={entry.name}
                              aria-label={entry.name}
                              aria-pressed={entry.emoji === value}
                              tabIndex={effectiveRovingCellKey === cellKey ? 0 : -1}
                              onFocus={() => setActiveCellKey(cellKey)}
                              onMouseDown={(e) => e.preventDefault()}
                              onClick={() => selectEmoji(entry.emoji)}
                            >
                              {entry.emoji}
                            </button>
                          )
                        })}
                      </div>
                    </div>
                  ))}
                </>
              )}
            </div>

            <div className="emoji-picker-footer">
              <span className="emoji-picker-hint">{nativeShortcut} for all emoji</span>
              {value && (
                <button
                  type="button"
                  className="emoji-picker-remove"
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={clearEmoji}
                >
                  Remove
                </button>
              )}
            </div>
          </div>,
          document.body,
        )
      : null

  return (
    <div className="emoji-picker-wrap" ref={wrapRef}>
      <button
        ref={triggerRef}
        type="button"
        className={`emoji-picker-trigger emoji-picker-trigger--${size}${value ? ' has-value' : ''}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={triggerLabel}
        title={value ? 'Change deck icon' : 'Add deck icon'}
        disabled={disabled}
        onClick={toggleOpen}
      >
        {value ? (
          <span className="emoji-picker-trigger-glyph" aria-hidden="true">
            {value}
          </span>
        ) : (
          <svg
            className="emoji-picker-trigger-svg"
            viewBox="0 0 18 18"
            aria-hidden="true"
          >
            <circle cx="9" cy="9" r="6.75" />
            <circle cx="6.75" cy="7.5" r="0.7" fill="currentColor" stroke="none" />
            <circle cx="11.25" cy="7.5" r="0.7" fill="currentColor" stroke="none" />
            <path d="M6.5 10.75a3.1 3.1 0 0 0 5 0" />
          </svg>
        )}
      </button>

      {popoverNode}
    </div>
  )
}
