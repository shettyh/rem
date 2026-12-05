import { useCallback, useEffect, useState } from 'react'
import { Outlet, useLocation, useNavigate } from 'react-router-dom'
import { useStorage } from '../data/StorageContext'
import { FileOpenImportHost } from '../features/decks/FileOpenImportHost'
import { SearchModal } from './SearchModal'
import { Sidebar } from './Sidebar'
import {
  getSidebarCollapsed,
  getSidebarHoverExpand,
  setSidebarCollapsed,
  subscribeSidebarPrefs,
} from './sidebarPrefs'
import { initThemeSync } from './theme'

function isTauriRuntime(): boolean {
  return typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)
}

/** App shell: persistent navigation, except during a focused study session. */
export function Layout() {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const storage = useStorage()
  const focusedReview =
    /^\/study\/?$/.test(pathname) || /^\/decks\/[^/]+\/study\/?$/.test(pathname)

  const [collapsed, setCollapsed] = useState<boolean>(() => getSidebarCollapsed())
  const [hoverExpand, setHoverExpand] = useState<boolean>(() => getSidebarHoverExpand())
  const [searchOpen, setSearchOpen] = useState(false)
  const closeSearch = useCallback(() => setSearchOpen(false), [])

  useEffect(() => initThemeSync(), [])

  useEffect(() => {
    if (focusedReview) setSearchOpen(false)
  }, [focusedReview])

  useEffect(() => {
    return subscribeSidebarPrefs(() => {
      setCollapsed(getSidebarCollapsed())
      setHoverExpand(getSidebarHoverExpand())
    })
  }, [])

  const openNewCard = useCallback(async () => {
    const match = pathname.match(/^\/decks\/([^/]+)/)
    if (match) {
      navigate(`/decks/${match[1]}/cards/new`)
      return
    }
    try {
      const decks = await storage.listDecks()
      if (decks.length > 0) {
        navigate(`/decks/${decks[0].id}/cards/new`)
        return
      }
    } catch {
      // Fall back to deck creation flow on `/` if decks cannot be listed.
    }
    navigate('/', { state: { focusNewDeck: Date.now() } })
  }, [navigate, pathname, storage])

  const openNewDeck = useCallback(() => {
    navigate('/', { state: { focusNewDeck: Date.now() } })
  }, [navigate])

  // Global desktop shortcuts:
  // ⌘\ / Ctrl+\ toggles sidebar rail; ⌘K / Ctrl+K opens search;
  // ⌘, / Ctrl+, opens Settings; ⌘N / Ctrl+N creates a card; ⌘⇧N creates a deck.
  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.isComposing || e.defaultPrevented) return
      if (!(e.metaKey || e.ctrlKey) || e.altKey) return
      const key = e.key.toLowerCase()

      const hasNativeDialog = Boolean(document.querySelector('dialog[open]'))
      const hasAnyDialog = hasNativeDialog || Boolean(document.querySelector('[role="dialog"]'))

      if (!e.shiftKey && key === ',') {
        if (hasNativeDialog) return
        e.preventDefault()
        setSearchOpen(false)
        navigate('/settings')
        return
      }

      if (focusedReview) return

      if (!e.shiftKey && e.key === '\\') {
        if (hasAnyDialog) return
        e.preventDefault()
        setSidebarCollapsed(!getSidebarCollapsed())
      } else if (!e.shiftKey && key === 'k') {
        if (hasNativeDialog) return
        e.preventDefault()
        setSearchOpen((prev) => !prev)
      } else if (!e.shiftKey && key === 'n') {
        if (hasNativeDialog) return
        e.preventDefault()
        setSearchOpen(false)
        void openNewCard()
      } else if (e.shiftKey && key === 'n') {
        if (hasNativeDialog) return
        e.preventDefault()
        setSearchOpen(false)
        openNewDeck()
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [focusedReview, navigate, openNewCard, openNewDeck])

  // Bridge native desktop menu bar commands (`rem:menu-action`) into router/shell state.
  useEffect(() => {
    if (!isTauriRuntime()) return
    let unlisten: (() => void) | null = null
    let cancelled = false

    void import('@tauri-apps/api/event')
      .then(({ listen }) =>
        listen<string>('rem:menu-action', (event) => {
          const action = event.payload
          if (action === 'settings') {
            setSearchOpen(false)
            navigate('/settings')
          } else if (action === 'search' && !focusedReview) {
            if (!document.querySelector('dialog[open]')) {
              setSearchOpen((prev) => !prev)
            }
          } else if (action === 'toggle-sidebar' && !focusedReview) {
            setSidebarCollapsed(!getSidebarCollapsed())
          } else if (action === 'new-card' && !focusedReview) {
            setSearchOpen(false)
            void openNewCard()
          } else if (action === 'new-deck' && !focusedReview) {
            setSearchOpen(false)
            openNewDeck()
          }
        }),
      )
      .then((fn) => {
        if (cancelled) fn()
        else unlisten = fn
      })
      .catch(() => {})

    return () => {
      cancelled = true
      unlisten?.()
    }
  }, [focusedReview, navigate, openNewCard, openNewDeck])

  const appClass = focusedReview
    ? 'app is-reviewing'
    : collapsed
      ? 'app is-sidebar-collapsed'
      : 'app'

  return (
    <div className={appClass}>
      {!focusedReview && (
        <Sidebar
          collapsed={collapsed}
          hoverExpand={hoverExpand}
          onToggleCollapse={() => setSidebarCollapsed(!collapsed)}
          onOpenSearch={() => setSearchOpen(true)}
        />
      )}
      <main className="content">
        <FileOpenImportHost />
        <Outlet />
      </main>
      <SearchModal open={searchOpen} onClose={closeSearch} />
    </div>
  )
}
