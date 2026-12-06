import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type ClipboardEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
} from 'react'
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

const GRID_COLUMNS = 8
const RECENTS_CATEGORY_ID = 'recents'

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
  const [upward, setUpward] = useState(false)
  const [query, setQuery] = useState('')
  const [recents, setRecents] = useState<string[]>([])
  const [activeCategory, setActiveCategory] = useState<string>(EMOJI_CATEGORIES[0].id)
  const wrapRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const gridRef = useRef<HTMLDivElement>(null)
  const sectionRefs = useRef<Record<string, HTMLDivElement | null>>({})

  const nativeShortcut = isMacPlatform() ? '⌃⌘Space' : 'Win+.'

  useEffect(() => {
    if (!open) return
    const loadedRecents = loadRecentEmojis()
    setRecents(loadedRecents)
    setActiveCategory(loadedRecents.length > 0 ? RECENTS_CATEGORY_ID : EMOJI_CATEGORIES[0].id)
    const raf = requestAnimationFrame(() => searchRef.current?.focus())
    const onMouseDown = (e: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(e.target as Node)) {
        setOpen(false)
      }
    }
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.isComposing) return
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        setOpen(false)
        triggerRef.current?.focus()
      }
    }
    document.addEventListener('mousedown', onMouseDown)
    document.addEventListener('keydown', onKeyDown, { capture: true })
    return () => {
      cancelAnimationFrame(raf)
      document.removeEventListener('mousedown', onMouseDown)
      document.removeEventListener('keydown', onKeyDown, { capture: true })
    }
  }, [open])

  function toggleOpen() {
    if (disabled) return
    if (!open && triggerRef.current) {
      const rect = triggerRef.current.getBoundingClientRect()
      setUpward(window.innerHeight - rect.bottom < 332 && rect.top > 332)
      setQuery('')
    }
    setOpen((prev) => !prev)
  }

  function selectEmoji(emoji: string) {
    setRecents(recordRecentEmoji(emoji))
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

  function handleSearchChange(next: string) {
    const pasted = extractPastedEmoji(next)
    if (pasted) {
      selectEmoji(pasted)
      return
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

  function jumpToCategory(categoryId: string) {
    setActiveCategory(categoryId)
    const body = gridRef.current
    const section = sectionRefs.current[categoryId]
    if (!body || !section) return
    const targetTop = section.offsetTop - body.offsetTop - 8
    body.scrollTop = Math.max(0, targetTop)
  }

  function handleBodyScroll() {
    if (trimmedQuery) return
    const body = gridRef.current
    if (!body) return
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

  function getGridButtons(): HTMLButtonElement[] {
    return Array.from(
      gridRef.current?.querySelectorAll<HTMLButtonElement>('button.emoji-picker-cell') ?? [],
    )
  }

  function handleSearchKeyDown(e: ReactKeyboardEvent<HTMLInputElement>) {
    if (e.nativeEvent.isComposing) return
    if (e.key === 'ArrowDown') {
      const buttons = getGridButtons()
      if (buttons.length > 0) {
        e.preventDefault()
        buttons[0].focus()
      }
    } else if (e.key === 'Enter') {
      e.preventDefault()
      if (trimmedQuery && filteredEntries.length > 0) {
        selectEmoji(filteredEntries[0].emoji)
      }
    }
  }

  function handleGridKeyDown(e: ReactKeyboardEvent<HTMLDivElement>) {
    const buttons = getGridButtons()
    if (buttons.length === 0) return
    const idx = buttons.indexOf(document.activeElement as HTMLButtonElement)
    if (idx === -1) return

    let nextIdx: number | null = null
    if (e.key === 'ArrowRight') nextIdx = Math.min(buttons.length - 1, idx + 1)
    else if (e.key === 'ArrowLeft') nextIdx = Math.max(0, idx - 1)
    else if (e.key === 'ArrowDown') nextIdx = Math.min(buttons.length - 1, idx + GRID_COLUMNS)
    else if (e.key === 'ArrowUp') {
      if (idx < GRID_COLUMNS) {
        e.preventDefault()
        searchRef.current?.focus()
        return
      }
      nextIdx = Math.max(0, idx - GRID_COLUMNS)
    } else if (e.key === 'Home') nextIdx = 0
    else if (e.key === 'End') nextIdx = buttons.length - 1

    if (nextIdx !== null) {
      e.preventDefault()
      buttons[nextIdx]?.focus()
    }
  }

  const triggerLabel =
    ariaLabel ?? (value ? `Deck icon ${value} — change` : 'Choose deck icon')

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

      {open && (
        <div
          className={`emoji-picker-popover${upward ? ' is-upward' : ''}${align === 'right' ? ' is-right' : ''}`}
          role="dialog"
          aria-label="Choose deck icon"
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
              onChange={(e) => handleSearchChange(e.target.value)}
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
                  {filteredEntries.map((entry) => (
                    <button
                      key={entry.emoji}
                      type="button"
                      className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                      title={entry.name}
                      aria-label={entry.name}
                      aria-pressed={entry.emoji === value}
                      onMouseDown={(e) => e.preventDefault()}
                      onClick={() => selectEmoji(entry.emoji)}
                    >
                      {entry.emoji}
                    </button>
                  ))}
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
                      {recentEntries.map((entry) => (
                        <button
                          key={`recent-${entry.emoji}`}
                          type="button"
                          className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                          title={entry.name}
                          aria-label={entry.name}
                          aria-pressed={entry.emoji === value}
                          onMouseDown={(e) => e.preventDefault()}
                          onClick={() => selectEmoji(entry.emoji)}
                        >
                          {entry.emoji}
                        </button>
                      ))}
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
                      {category.items.map((entry) => (
                        <button
                          key={entry.emoji}
                          type="button"
                          className={`emoji-picker-cell${entry.emoji === value ? ' is-selected' : ''}`}
                          title={entry.name}
                          aria-label={entry.name}
                          aria-pressed={entry.emoji === value}
                          onMouseDown={(e) => e.preventDefault()}
                          onClick={() => selectEmoji(entry.emoji)}
                        >
                          {entry.emoji}
                        </button>
                      ))}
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
        </div>
      )}
    </div>
  )
}
