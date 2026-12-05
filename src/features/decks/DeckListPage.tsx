import {
  useEffect,
  useRef,
  useState,
  type CSSProperties,
  type FocusEvent,
  type FormEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { Link, useNavigate, useLocation } from 'react-router-dom'
import { useStorage } from '../../data/StorageContext'
import { useStorageQuery } from '../../data/useStorageQuery'
import { ConfirmDialog } from '../../ui/ConfirmDialog'
import { EmptyIcon } from '../../ui/EmptyIcon'
import { PageHeader } from '../../ui/PageHeader'
import { loadDueOverview, type DeckOverview } from '../review/dueOverview'
import {
  buildDeckTree,
  COLLAPSED_DECKS_EVENT,
  describeDeckDelete,
  flattenVisibleDeckTree,
  loadCollapsedDeckPaths,
  pruneCollapsedDeckPaths,
  saveCollapsedDeckPaths,
  summarizeDeckSubtree,
  type DeckTreeNode,
} from './deckTree'
import {
  APKG_FILE_ACCEPT,
  BACKUP_FILE_ACCEPT,
  formatApkgReplaceDescription,
  formatBackupReplaceDescription,
  useDeckImport,
} from './useDeckImport'

/** Time-of-day greeting for the Today header. */
function greeting(hour: number): string {
  if (hour < 5) return 'Still up.'
  if (hour < 12) return 'Good morning.'
  if (hour < 18) return 'Good afternoon.'
  return 'Good evening.'
}

function todayDate(): string {
  return new Date().toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' })
}

/** Rough session time estimate (~10s per card) to lower the barrier to starting. */
function estimateStudyTime(cards: number): string {
  const seconds = cards * 10
  if (seconds < 60) return '< 1 min'
  const minutes = Math.round(seconds / 60)
  return `~${minutes} min`
}

export function DeckListPage() {
  const storage = useStorage()
  const navigate = useNavigate()
  const location = useLocation()
  const newDeckRef = useRef<HTMLInputElement>(null)
  const importMenuRef = useRef<HTMLDivElement>(null)
  const importTriggerRef = useRef<HTMLButtonElement>(null)
  const deckImport = useDeckImport(storage)
  const [name, setName] = useState('')
  const [deckError, setDeckError] = useState<string | null>(null)
  const [importMenuOpen, setImportMenuOpen] = useState(false)
  const [importMenuUpward, setImportMenuUpward] = useState(false)
  const [collapsedPaths, setCollapsedPaths] = useState<Set<string>>(() => loadCollapsedDeckPaths())
  const [pendingDelete, setPendingDelete] = useState<DeckTreeNode<DeckOverview> | null>(null)

  useEffect(() => {
    const sync = () => setCollapsedPaths(loadCollapsedDeckPaths())
    window.addEventListener(COLLAPSED_DECKS_EVENT, sync)
    return () => window.removeEventListener(COLLAPSED_DECKS_EVENT, sync)
  }, [])

  useEffect(() => {
    if (!importMenuOpen) return
    const firstItem = importMenuRef.current?.querySelector<HTMLButtonElement>('[role="menuitem"]')
    firstItem?.focus()
    const onDown = (e: MouseEvent) => {
      if (importMenuRef.current && !importMenuRef.current.contains(e.target as Node)) {
        setImportMenuOpen(false)
      }
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation()
        setImportMenuOpen(false)
        importTriggerRef.current?.focus()
      }
    }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [importMenuOpen])

  function toggleImportMenu() {
    if (!importMenuOpen && importTriggerRef.current) {
      const rect = importTriggerRef.current.getBoundingClientRect()
      setImportMenuUpward(window.innerHeight - rect.bottom < 160 && rect.top > 160)
    }
    setImportMenuOpen((open) => !open)
  }

  function handleImportWrapBlur(e: FocusEvent<HTMLDivElement>) {
    if (!importMenuOpen) return
    const nextTarget = e.relatedTarget as Node | null
    // Only close on focus moving to another element outside the menu (e.g. Tab).
    // On macOS WKWebView/WebKit, mouse-clicking a <button> blurs the active element
    // with relatedTarget === null before click fires; outside clicks are handled by
    // the document mousedown listener.
    if (nextTarget && !importMenuRef.current?.contains(nextTarget)) {
      setImportMenuOpen(false)
    }
  }

  function handleImportMenuKeyDown(e: ReactKeyboardEvent<HTMLDivElement>) {
    const items = Array.from(
      importMenuRef.current?.querySelectorAll<HTMLButtonElement>('[role="menuitem"]') ?? [],
    )
    if (items.length === 0) return
    const currentIndex = items.indexOf(document.activeElement as HTMLButtonElement)
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      items[(currentIndex + 1 + items.length) % items.length]?.focus()
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      items[(currentIndex - 1 + items.length) % items.length]?.focus()
    } else if (e.key === 'Home') {
      e.preventDefault()
      items[0]?.focus()
    } else if (e.key === 'End') {
      e.preventDefault()
      items[items.length - 1]?.focus()
    }
  }

  function toggleDeckPath(path: string) {
    const next = new Set(collapsedPaths)
    if (next.has(path)) next.delete(path)
    else next.add(path)
    setCollapsedPaths(next)
    saveCollapsedDeckPaths(next)
  }

  async function confirmDeleteNode(node: DeckTreeNode<DeckOverview>) {
    const summary = summarizeDeckSubtree(node)
    setPendingDelete(null)
    try {
      const deck = node.item?.deck ?? null
      if (deck) {
        await storage.deleteDeck(deck.id)
      } else {
        await storage.deleteDeckTree(node.path)
      }
      await storage.sweepOrphanAssets()
      const nextCollapsed = pruneCollapsedDeckPaths(loadCollapsedDeckPaths(), [
        node.path,
        ...summary.paths,
      ])
      setCollapsedPaths(nextCollapsed)
      saveCollapsedDeckPaths(nextCollapsed)
    } catch (err) {
      setDeckError(err instanceof Error ? err.message : 'Could not delete deck.')
    }
  }

  const overview = useStorageQuery(() => loadDueOverview(storage, Date.now()), [])

  const totalDue = overview?.totalDue ?? 0
  const reviewedToday = overview?.reviewedToday ?? 0

  // Focus the new-deck input when arriving via the sidebar "+".
  useEffect(() => {
    if ((location.state as { focusNewDeck?: number } | null)?.focusNewDeck) {
      newDeckRef.current?.scrollIntoView({ block: 'center' })
      newDeckRef.current?.focus()
    }
  }, [location.state])

  // Enter starts the cross-deck review session when something is due.
  const hasOverlayOpen = Boolean(
    importMenuOpen || pendingDelete || deckImport.pendingBackup || deckImport.pendingApkg,
  )
  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (hasOverlayOpen || e.isComposing || e.defaultPrevented) return
      if (e.metaKey || e.ctrlKey || e.altKey) return
      if (document.querySelector('dialog[open], [role="dialog"]')) return
      const target = e.target as HTMLElement | null
      const tag = target?.tagName ?? ''
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || tag === 'BUTTON' || tag === 'A' || target?.isContentEditable) return
      if (e.key === 'Enter' && totalDue > 0) {
        e.preventDefault()
        navigate('/study')
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [totalDue, navigate, hasOverlayOpen])

  async function addDeck(e: FormEvent) {
    e.preventDefault()
    const trimmed = name.trim()
    if (!trimmed) return
    try {
      await storage.createDeck(trimmed)
      setName('')
      setDeckError(null)
      deckImport.clearFeedback()
    } catch (err) {
      setDeckError(err instanceof Error ? err.message : 'Invalid deck name.')
    }
  }

  const loaded = overview !== undefined
  const decks = overview?.decks ?? []
  const deckCount = decks.length
  const sub = !loaded
    ? ''
    : deckCount === 0
      ? 'Create your first deck to start remembering.'
      : totalDue > 0
        ? `${totalDue} card${totalDue === 1 ? '' : 's'} due across ${deckCount} deck${deckCount === 1 ? '' : 's'}${reviewedToday > 0 ? ` · ${reviewedToday} reviewed today` : ''}.`
        : `All caught up across ${deckCount} deck${deckCount === 1 ? '' : 's'}.`

  return (
    <>
      <PageHeader title="Today" actions={<span className="header-date">{todayDate()}</span>} />
      <div className="today">
        <div className="today-inner">
          <h2 className="today-greet">{greeting(new Date().getHours())}</h2>
          <p className="today-sub">{sub}</p>

          {loaded && totalDue > 0 && (
            <section className="review-summary" aria-label="Review summary">
              <div className="review-summary-copy">
                <span className="review-summary-number">{totalDue}</span>
                <span className="review-summary-label">
                  <strong>{totalDue === 1 ? 'card due' : 'cards due'}</strong>
                  <span>
                    {overview?.totalNew ?? 0} new · {overview?.totalReview ?? 0} review · {estimateStudyTime(totalDue)}
                  </span>
                </span>
              </div>
              <Link to="/study" className="btn btn-primary review-summary-action">
                Start review <span className="kbd">↵</span>
              </Link>
            </section>
          )}

          {loaded && totalDue === 0 && deckCount > 0 && (
            <section className="review-summary is-caught-up" aria-label="Daily progress">
              <div className="review-summary-copy">
                <span className="caught-up-check" aria-hidden="true">
                  <svg viewBox="0 0 16 16" width="16" height="16" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
                    <path d="M3.5 8.5 6.5 11.5 12.5 4.5" />
                  </svg>
                </span>
                <span className="review-summary-label">
                  <strong>All caught up for today</strong>
                  <span>
                    {reviewedToday > 0
                      ? `${reviewedToday} card${reviewedToday === 1 ? '' : 's'} reviewed today — nice consistency.`
                      : 'No cards due right now. Add new cards or review your progress.'}
                  </span>
                </span>
              </div>
              <Link to="/stats" className="btn btn-ghost btn-sm review-summary-action">
                View stats
              </Link>
            </section>
          )}

          {deckCount > 0 && (
            <>
              <div className="today-decks-head">
                <h2>Your decks</h2>
                <span className="today-decks-count">
                  {deckCount} deck{deckCount === 1 ? '' : 's'}
                </span>
              </div>
              <nav className="deck-list" aria-label="Decks">
                {(() => {
                  const deckTree = buildDeckTree(decks)
                  const hasAnyNested = deckTree.some((root) => root.children.length > 0)
                  const visibleNodes = flattenVisibleDeckTree(deckTree, collapsedPaths)
                  return visibleNodes.map((node) => {
                    const hasChildren = node.children.length > 0
                    const isCollapsed = collapsedPaths.has(node.path)
                    const due = node.due
                    const newCount = node.newCount
                    const total = node.total
                    const studied = node.studied
                    const pct = total > 0 ? Math.min(1, studied / total) : 0
                    const ringCircumference = 2 * Math.PI * 7
                    const ringOffset = ringCircumference * (1 - pct)
                    const complete = total > 0 && studied >= total
                    const deck = node.item?.deck ?? null
                    const visualDepth = Math.min(node.depth, 5)
                    const isFolderLike = !deck || hasChildren
                    const canQuickDelete = !deck

                    const meta = (
                      <span className="deck-list-meta">
                        {due > 0 && <span className="deck-list-due has-due">{due} due</span>}
                        {newCount > 0 && <span>{newCount} new</span>}
                        {total > 0 && studied > 0 ? (
                          <span
                            className={`deck-progress-ring${complete ? ' is-complete' : ''}`}
                            title={`${studied} of ${total} studied`}
                          >
                            <svg viewBox="0 0 18 18" aria-hidden="true">
                              <circle className="deck-progress-track" cx="9" cy="9" r="7" />
                              <circle
                                className="deck-progress-fill"
                                cx="9"
                                cy="9"
                                r="7"
                                strokeDasharray={ringCircumference}
                                strokeDashoffset={ringOffset}
                              />
                            </svg>
                            <span>
                              {studied} / {total} studied
                            </span>
                          </span>
                        ) : (
                          <span>
                            {total} {total === 1 ? 'card' : 'cards'}
                          </span>
                        )}
                      </span>
                    )

                    return (
                      <div
                        key={deck ? deck.id : `group:${node.path}`}
                        className={`deck-list-row${node.depth > 0 ? ' deck-list-row--nested' : ''}${!deck ? ' deck-list-row--virtual' : ''}${hasAnyNested ? ' has-tree' : ''}`}
                        style={{ '--deck-depth': visualDepth } as CSSProperties}
                      >
                        {hasAnyNested &&
                          (hasChildren ? (
                            <button
                              type="button"
                              className={`deck-tree-toggle${isCollapsed ? '' : ' is-expanded'}`}
                              aria-label={isCollapsed ? `Expand ${node.label}` : `Collapse ${node.label}`}
                              aria-expanded={!isCollapsed}
                              onClick={() => toggleDeckPath(node.path)}
                            >
                              <svg className="deck-chevron" viewBox="0 0 12 12" aria-hidden="true">
                                <path d="M4.25 2.75 7.75 6l-3.5 3.25" />
                              </svg>
                            </button>
                          ) : (
                            <span className="deck-tree-spacer" aria-hidden="true" />
                          ))}
                        {deck ? (
                          <Link to={`/decks/${deck.id}`} className="deck-list-link">
                            {hasAnyNested &&
                              (isFolderLike ? (
                                <svg className="deck-icon deck-list-icon deck-folder-icon" viewBox="0 0 16 16" aria-hidden="true">
                                  <path d="M2 4.5A1.5 1.5 0 0 1 3.5 3h2.6a1.5 1.5 0 0 1 1.15.54l.65.78a1 1 0 0 0 .77.36h3.83A1.5 1.5 0 0 1 14 6.18v5.32A1.5 1.5 0 0 1 12.5 13h-9A1.5 1.5 0 0 1 2 11.5v-7Z" />
                                </svg>
                              ) : (
                                <svg className="deck-icon deck-list-icon" viewBox="0 0 16 16" aria-hidden="true">
                                  <rect x="2.5" y="3.5" width="10" height="8" rx="1.5" />
                                  <path d="M4.5 1.5h7a2 2 0 0 1 2 2v6" />
                                </svg>
                              ))}
                            <span className="deck-list-name">{node.label}</span>
                            {meta}
                          </Link>
                        ) : (
                          <button
                            type="button"
                            className="deck-list-link deck-list-folder-btn"
                            aria-expanded={!isCollapsed}
                            onClick={() => toggleDeckPath(node.path)}
                          >
                            <svg className="deck-icon deck-list-icon deck-folder-icon" viewBox="0 0 16 16" aria-hidden="true">
                              <path d="M2 4.5A1.5 1.5 0 0 1 3.5 3h2.6a1.5 1.5 0 0 1 1.15.54l.65.78a1 1 0 0 0 .77.36h3.83A1.5 1.5 0 0 1 14 6.18v5.32A1.5 1.5 0 0 1 12.5 13h-9A1.5 1.5 0 0 1 2 11.5v-7Z" />
                            </svg>
                            <span className="deck-list-name">{node.label}</span>
                            {meta}
                          </button>
                        )}
                        <div className="deck-list-actions">
                          {canQuickDelete && (
                            <button
                              type="button"
                              className="deck-list-delete"
                              aria-label={`Delete ${node.label}`}
                              title={`Delete ${node.label} and subdecks`}
                              onClick={(e) => {
                                e.stopPropagation()
                                setPendingDelete(node)
                              }}
                            >
                              <svg viewBox="0 0 16 16" aria-hidden="true">
                                <path d="M3 4.5h10M6 4.5V3.25A.75.75 0 0 1 6.75 2.5h2.5a.75.75 0 0 1 .75.75V4.5M5 4.5l.6 8.2a1 1 0 0 0 1 .93h2.8a1 1 0 0 0 1-.93l.6-8.2" />
                              </svg>
                            </button>
                          )}
                          {deck ? (
                            due > 0 ? (
                              <Link
                                to={`/decks/${deck.id}/study`}
                                className="btn btn-ghost btn-sm deck-list-study"
                                aria-label={`Study ${deck.name}`}
                              >
                                Study
                              </Link>
                            ) : (
                              <Link
                                to={`/decks/${deck.id}`}
                                className="deck-list-arrow"
                                aria-label={`Open ${deck.name}`}
                              >
                                ›
                              </Link>
                            )
                          ) : null}
                        </div>
                      </div>
                    )
                  })
                })()}
              </nav>
            </>
          )}

          <form className="add-row" onSubmit={addDeck}>
            <input
              ref={newDeckRef}
              className="text-input"
              placeholder="New deck name…"
              value={name}
              onChange={(e) => {
                setName(e.target.value)
                setDeckError(null)
              }}
              aria-label="New deck name"
            />
            <button
              className={loaded && deckCount === 0 ? 'btn btn-primary' : 'btn'}
              type="submit"
              disabled={!name.trim()}
            >
              Add deck
            </button>
            <div
              className="add-import-wrap"
              ref={importMenuRef}
              onMouseDown={(e) => {
                // Keep focus on the menuitem during pointer clicks so macOS WKWebView
                // does not fire a null-relatedTarget blur before the button click runs.
                if (importMenuOpen) e.preventDefault()
              }}
              onBlur={handleImportWrapBlur}
            >
              <button
                ref={importTriggerRef}
                type="button"
                className="btn btn-ghost add-import-trigger"
                aria-haspopup="menu"
                aria-expanded={importMenuOpen}
                disabled={deckImport.importing}
                onClick={toggleImportMenu}
                onKeyDown={(e) => {
                  if (e.key === 'ArrowDown' && !importMenuOpen) {
                    e.preventDefault()
                    toggleImportMenu()
                  }
                }}
              >
                <span>{deckImport.importing ? 'Importing…' : 'Import'}</span>
                <svg className="add-import-chevron" viewBox="0 0 12 12" aria-hidden="true">
                  <path
                    d="M3 4.5 6 7.5 9 4.5"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="1.5"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  />
                </svg>
              </button>
              {importMenuOpen && (
                <div
                  className={`add-import-menu${importMenuUpward ? ' is-upward' : ''}`}
                  role="menu"
                  aria-label="Import deck"
                  onKeyDown={handleImportMenuKeyDown}
                >
                  {deckImport.canImportApkg && (
                    <button
                      type="button"
                      role="menuitem"
                      className="add-import-opt"
                      onClick={() => {
                        setImportMenuOpen(false)
                        deckImport.openApkgPicker()
                      }}
                    >
                      <strong>Anki deck (.apkg)</strong>
                      <span>Decks, cloze, LaTeX, media &amp; history</span>
                    </button>
                  )}
                  <button
                    type="button"
                    role="menuitem"
                    className="add-import-opt"
                    onClick={() => {
                      setImportMenuOpen(false)
                      deckImport.openBackupPicker()
                    }}
                  >
                    <strong>rem backup (.json)</strong>
                    <span>Restore exported decks from a JSON file</span>
                  </button>
                </div>
              )}
            </div>
          </form>
          <input
            ref={deckImport.backupInputRef}
            className="settings-file-input"
            type="file"
            accept={BACKUP_FILE_ACCEPT}
            aria-label="Import backup file"
            onChange={deckImport.onBackupFile}
          />
          {deckImport.canImportApkg && (
            <input
              ref={deckImport.apkgInputRef}
              className="settings-file-input"
              type="file"
              accept={APKG_FILE_ACCEPT}
              aria-label="Import Anki deck file"
              onChange={deckImport.onApkgFile}
            />
          )}
          {deckError && <p className="ds-row-sub ds-error" role="alert">{deckError}</p>}
          {deckImport.error && <p className="ds-row-sub ds-error" role="alert">{deckImport.error}</p>}
          {deckImport.message && (
            <div className="add-import-status" role="status">
              <span>{deckImport.message}</span>
              <button
                type="button"
                className="add-import-status-dismiss"
                aria-label="Dismiss import status"
                onClick={deckImport.clearFeedback}
              >
                ×
              </button>
            </div>
          )}

          {loaded && deckCount === 0 && (
            <div className="empty-state">
              <EmptyIcon kind="decks" />
              <h3>No decks yet</h3>
              <p>Name a deck above to start building your memory, or import an existing deck.</p>
              <div className="empty-state-actions">
                {deckImport.canImportApkg && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={deckImport.importing}
                    onClick={deckImport.openApkgPicker}
                  >
                    Import Anki (.apkg)
                  </button>
                )}
                <button
                  type="button"
                  className="btn btn-ghost btn-sm"
                  disabled={deckImport.importing}
                  onClick={deckImport.openBackupPicker}
                >
                  Import JSON backup
                </button>
              </div>
            </div>
          )}
        </div>
      </div>
      {pendingDelete && (() => {
        const copy = describeDeckDelete(pendingDelete)
        return (
          <ConfirmDialog
            danger
            title={copy.title}
            description={copy.description}
            confirmLabel={copy.confirmLabel}
            onConfirm={() => void confirmDeleteNode(pendingDelete)}
            onCancel={() => setPendingDelete(null)}
          />
        )
      })()}
      {deckImport.pendingBackup && (
        <ConfirmDialog
          danger
          title="Replace existing decks?"
          description={formatBackupReplaceDescription(deckImport.pendingBackup)}
          confirmLabel={deckImport.importingBackup ? 'Importing…' : 'Replace'}
          confirmDisabled={deckImport.importingBackup}
          cancelDisabled={deckImport.importingBackup}
          onConfirm={() => void deckImport.confirmBackupImport()}
          onCancel={deckImport.cancelBackupImport}
        />
      )}
      {deckImport.pendingApkg && (
        <ConfirmDialog
          danger
          title="Replace existing decks?"
          description={formatApkgReplaceDescription(deckImport.pendingApkg.preview)}
          confirmLabel={deckImport.importingApkg ? 'Importing…' : 'Replace & import'}
          confirmDisabled={deckImport.importingApkg}
          cancelDisabled={deckImport.importingApkg}
          onConfirm={() => void deckImport.confirmApkgImport()}
          onCancel={deckImport.cancelApkgImport}
        />
      )}
    </>
  )
}
