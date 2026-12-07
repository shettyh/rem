// src/features/cards/CardEditorPage.tsx
import { useCallback, useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { useBlocker, useLocation, useNavigate, useParams } from 'react-router-dom'
import { useStorage } from '../../data/StorageContext'
import type { Deck } from '../../domain/models'
import { ConfirmDialog } from '../../ui/ConfirmDialog'
import { DeckIcon } from '../../ui/DeckIcon'
import { EmptyIcon } from '../../ui/EmptyIcon'
import { PageHeader } from '../../ui/PageHeader'
import { formatShortcut } from '../../ui/platform'
import { formatDeckPath } from '../decks/deckTree'
import { RichMarkdownEditor, type EditorHandle } from './RichMarkdownEditor'
import { EditorToolbar } from './EditorToolbar'
import { loadAssetUrl } from './assetUrl'
import { isSystemTag, mergeUserTags, parseUserTags, userTags } from './cardTags'
import { extractClozeIndices, nextClozeIndex } from './cloze'
import {
  composeOcclusionDocument,
  extractOcclusionDocument,
  extractOcclusionIndices,
  type OcclusionBlock,
} from './occlusion'
import { OcclusionEditor } from './OcclusionEditor'
import { cardStatus } from './DeckDetailPage'

interface CardDraft {
  front: string
  back: string
  tagsKey: string
}

const EMPTY_DRAFT: CardDraft = { front: '', back: '', tagsKey: '' }

/** Full-screen create/edit card screen. Route params: deckId, optional cardId. */
export function CardEditorPage() {
  const { deckId, cardId } = useParams()
  const storage = useStorage()
  const navigate = useNavigate()
  const location = useLocation()
  const editing = Boolean(cardId)
  const returnTo = (location.state as { returnTo?: string } | null)?.returnTo

  const [deck, setDeck] = useState<Deck>()
  const [deckTagPool, setDeckTagPool] = useState<string[]>([])
  const [front, setFront] = useState('')
  const [back, setBack] = useState('')
  const [tags, setTags] = useState<string[]>([])
  const [userTagChips, setUserTagChips] = useState<string[]>([])
  const [tagDraft, setTagDraft] = useState('')
  const [suspended, setSuspended] = useState(false)
  const [isClozeCard, setIsClozeCard] = useState(false)
  const [reviewMeta, setReviewMeta] = useState<{ reps: number; nextLabel: string } | null>(null)
  const [baseline, setBaseline] = useState<CardDraft | null>(editing ? null : EMPTY_DRAFT)
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [savedCount, setSavedCount] = useState(0)
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)
  const [mediaError, setMediaError] = useState<string | null>(null)
  const savingRef = useRef(false)
  const allowNavigationRef = useRef(false)
  const tagInputRef = useRef<HTMLInputElement>(null)
  const occlusionInputRef = useRef<HTMLInputElement>(null)
  // The field the shared toolbar should act on — defaults to Front, follows focus.
  const [active, setActive] = useState<EditorHandle | null>(null)
  const frontHandle = useRef<EditorHandle | null>(null)
  const backHandle = useRef<EditorHandle | null>(null)

  useEffect(() => {
    if (!deckId) return
    let live = true
    Promise.all([storage.getDeck(deckId), storage.listCards(deckId)]).then(([d, deckCards]) => {
      if (!live) return
      if (d) setDeck(d)
      const unique = [...new Set(deckCards.flatMap((c) => userTags(c.tags)))].sort((a, b) =>
        a.localeCompare(b),
      )
      setDeckTagPool(unique)
    })
    return () => {
      live = false
    }
  }, [deckId, storage, savedCount])

  const [cardMissing, setCardMissing] = useState(false)
  const [loadingCard, setLoadingCard] = useState(Boolean(cardId))

  useEffect(() => {
    allowNavigationRef.current = false
    if (!cardId) {
      setCardMissing(false)
      setLoadingCard(false)
      return
    }
    let live = true
    setCardMissing(false)
    setLoadingCard(true)
    setBaseline(null)
    setFront('')
    setBack('')
    setTags([])
    setUserTagChips([])
    setTagDraft('')
    setSuspended(false)
    setReviewMeta(null)
    storage.getCard(cardId).then((card) => {
      if (!live) return
      setLoadingCard(false)
      if (!card) {
        setCardMissing(true)
        return
      }
      const currentUserTags = userTags(card.tags)
      setFront(card.front)
      setBack(card.back)
      setTags(card.tags)
      setUserTagChips(currentUserTags)
      setTagDraft('')
      setSuspended(card.suspended)
      setIsClozeCard(Boolean(card.clozeIndex))
      if (card.scheduling.reps > 0) {
        const st = cardStatus(card, Date.now())
        setReviewMeta({
          reps: card.scheduling.reps,
          nextLabel: st.kind === 'scheduled' ? `Next review in ${st.label}` : `Status: ${st.label}`,
        })
      } else {
        setReviewMeta(null)
      }
      setBaseline({
        front: card.front,
        back: card.back,
        tagsKey: currentUserTags.join(', '),
      })
    })
    return () => {
      live = false
    }
  }, [cardId, storage])

  const combinedTagInput = [...userTagChips, tagDraft].filter(Boolean).join(', ')
  const currentTagsKey = parseUserTags(combinedTagInput).join(', ')

  const ingestAsset = async (file: File, mimeOverride?: string) => {
    setMediaError(null)
    const bytes = new Uint8Array(await file.arrayBuffer())
    const asset = await storage.putAsset(bytes, mimeOverride || file.type || 'application/octet-stream')
    return { hash: asset.hash, mime: asset.mime }
  }
  const resolveAsset = (hash: string) => loadAssetUrl(storage, hash)
  const dirty = !cardMissing && baseline !== null && (
    front !== baseline.front || back !== baseline.back || currentTagsKey !== baseline.tagsKey
  )
  const blocker = useBlocker(({ currentLocation, nextLocation }) =>
    !allowNavigationRef.current &&
    dirty &&
    `${currentLocation.pathname}${currentLocation.search}` !==
      `${nextLocation.pathname}${nextLocation.search}`,
  )

  useEffect(() => {
    function onBeforeUnload(event: BeforeUnloadEvent) {
      if (!dirty || allowNavigationRef.current) return
      event.preventDefault()
      event.returnValue = ''
    }
    window.addEventListener('beforeunload', onBeforeUnload)
    return () => window.removeEventListener('beforeunload', onBeforeUnload)
  }, [dirty])

  const onFrontReady = useCallback((h: EditorHandle) => {
    frontHandle.current = h
    setActive((cur) => cur ?? h)
  }, [])
  const onBackReady = useCallback((h: EditorHandle) => {
    backHandle.current = h
  }, [])

  function leaveEditor() {
    navigate(returnTo ?? `/decks/${deckId}`)
  }

  function commitTagDraft(raw = tagDraft) {
    if (!raw.trim()) {
      setTagDraft('')
      return
    }
    setUserTagChips((prev) => parseUserTags([...prev, raw].join(', ')))
    setTagDraft('')
  }

  function addSuggestedTag(tag: string) {
    setUserTagChips((prev) => parseUserTags([...prev, tag].join(', ')))
    tagInputRef.current?.focus()
  }

  function removeTagChip(tag: string) {
    setUserTagChips((prev) => prev.filter((item) => item !== tag))
  }

  function handleTagDraftChange(nextValue: string) {
    if (!nextValue.includes(',')) {
      setTagDraft(nextValue)
      return
    }
    const lastComma = nextValue.lastIndexOf(',')
    const committedPart = nextValue.slice(0, lastComma)
    const trailingPart = nextValue.slice(lastComma + 1).trimStart()
    if (committedPart.trim()) {
      setUserTagChips((prev) => parseUserTags([...prev, committedPart].join(', ')))
    }
    setTagDraft(trailingPart)
  }

  function onTagKeyDown(event: ReactKeyboardEvent<HTMLInputElement>) {
    if (event.key === 'Enter') {
      event.preventDefault()
      commitTagDraft()
    } else if (event.key === 'Backspace' && tagDraft === '' && userTagChips.length > 0) {
      setUserTagChips((prev) => prev.slice(0, -1))
    }
  }

  const occlusionDoc = extractOcclusionDocument(front)
  const isOcclusionMode = occlusionDoc !== null
  const occlusionIndices = extractOcclusionIndices(front)
  const canInsertCloze = (!editing || isClozeCard) && !isOcclusionMode
  const canStartOcclusion = !editing || isOcclusionMode

  const startOcclusionFromFile = useCallback(async (file: File) => {
    if (!file.type.startsWith('image/')) {
      setMediaError('Please select an image file for Image Occlusion.')
      return
    }
    if (file.size > 25 * 1024 * 1024) {
      setMediaError('Image exceeds the 25 MB upload limit.')
      return
    }
    try {
      const { hash } = await ingestAsset(file)
      const existingDoc = extractOcclusionDocument(front)
      if (existingDoc) {
        setFront(
          composeOcclusionDocument(
            existingDoc.header,
            { ...existingDoc.block, image: `asset:${hash}` },
            existingDoc.footer,
          ),
        )
      } else {
        const plainTitle = front
          .replace(/!\[[^\]]*\]\([^)]*\)/g, '')
          .trim()
        const newBlock: OcclusionBlock = {
          v: 1,
          image: `asset:${hash}`,
          mode: 'hide-all',
          masks: [],
        }
        setFront(composeOcclusionDocument(plainTitle, newBlock))
      }
    } catch (err) {
      setMediaError(err instanceof Error ? err.message : 'Could not attach image.')
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [front, storage])

  const triggerImageOcclusion = useCallback(() => {
    if (!canStartOcclusion) return
    if (isOcclusionMode) {
      occlusionInputRef.current?.click()
      return
    }
    // Only promote an existing Markdown image (`![...](asset:<hash>)`) whose stored MIME is `image/*`
    // (never promote audio links like `[Audio: ...](asset:<hash>)`).
    const imgMatch = front.match(/!\[[^\]]*\]\(asset:([0-9a-f]{64})[^)]*\)/)
    if (imgMatch) {
      const hash = imgMatch[1]
      void storage.getAsset(hash).then((asset) => {
        if (asset && asset.mime.startsWith('image/')) {
          setFront((prev) => {
            if (extractOcclusionDocument(prev)) return prev
            const plainTitle = prev.replace(/!\[[^\]]*\]\([^)]*\)/g, '').trim()
            const newBlock: OcclusionBlock = {
              v: 1,
              image: `asset:${hash}`,
              mode: 'hide-all',
              masks: [],
            }
            return composeOcclusionDocument(plainTitle, newBlock, '', true)
          })
        } else {
          occlusionInputRef.current?.click()
        }
      })
      return
    }
    occlusionInputRef.current?.click()
  }, [canStartOcclusion, isOcclusionMode, front, storage])

  const updateOcclusionHeader = useCallback((nextHeader: string) => {
    setFront((prev) => {
      const doc = extractOcclusionDocument(prev)
      if (!doc) return prev
      return composeOcclusionDocument(nextHeader, doc.block, doc.footer, true)
    })
  }, [])

  const updateOcclusionBlock = useCallback((nextBlock: OcclusionBlock) => {
    setFront((prev) => {
      const doc = extractOcclusionDocument(prev)
      if (!doc) return prev
      return composeOcclusionDocument(doc.header, nextBlock, doc.footer)
    })
  }, [])

  const exitOcclusionMode = useCallback(() => {
    if (editing) return
    setFront((prev) => {
      const doc = extractOcclusionDocument(prev)
      if (!doc) return prev
      return [doc.header, `![](${doc.block.image})`, doc.footer]
        .filter((s) => s.trim().length > 0)
        .join('\n\n')
    })
  }, [editing])

  const insertCloze = useCallback(() => {
    if (!canInsertCloze) return
    const target = frontHandle.current ?? active
    if (!target) return
    const ed = target.editor
    const { from, to } = ed.state.selection
    const selectedText = ed.state.doc.textBetween(from, to, ' ')
    const idx = nextClozeIndex(front)
    if (selectedText) {
      ed.chain().focus().insertContent(`{{c${idx}::${selectedText}}}`).run()
    } else {
      const prefix = `{{c${idx}::`
      const snippet = `${prefix}}}`
      const cursorPos = from + prefix.length
      ed.chain().focus().insertContent(snippet).setTextSelection(cursorPos).run()
    }
  }, [active, canInsertCloze, front])

  const canSave =
    Boolean(front.trim())
    && Boolean(deckId)
    && (!isOcclusionMode || occlusionIndices.length > 0)

  const save = useCallback(async (addAnother = false) => {
    if (savingRef.current || !canSave || !deckId) return
    savingRef.current = true
    setSaving(true)
    setSaveError(null)
    try {
      const nextTags = mergeUserTags(tags, combinedTagInput)
      let createdCount = 1
      if (editing && cardId) {
        if (isClozeCard) {
          await storage.updateClozeNote(cardId, front, back, nextTags)
        } else {
          await storage.updateCard(cardId, { front, back, tags: nextTags })
        }
      } else {
        const created = await storage.createCardOrCloze(deckId, front, back, nextTags)
        createdCount = Math.max(1, created.length)
      }
      await storage.sweepOrphanAssets()

      if (addAnother && !editing) {
        setFront('')
        setBack('')
        setTags([])
        setUserTagChips([])
        setTagDraft('')
        setBaseline(EMPTY_DRAFT)
        setSavedCount((n) => n + createdCount)
        if (frontHandle.current && !frontHandle.current.editor.isDestroyed) {
          frontHandle.current.editor.commands.focus('end')
        }
        return
      }

      allowNavigationRef.current = true
      leaveEditor()
    } catch (err) {
      console.error('card save failed', err)
      setSaveError(err instanceof Error ? err.message : 'Could not save card.')
    } finally {
      savingRef.current = false
      setSaving(false)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [canSave, front, back, tags, combinedTagInput, deckId, cardId, editing, isClozeCard, storage, returnTo])

  async function remove() {
    if (savingRef.current || !cardId) return
    savingRef.current = true
    setSaving(true)
    setSaveError(null)
    try {
      await storage.deleteCard(cardId)
      await storage.sweepOrphanAssets()
      allowNavigationRef.current = true
      leaveEditor()
    } catch (err) {
      console.error('card delete failed', err)
      setConfirmDelete(false)
      setSaveError(err instanceof Error ? err.message : 'Could not delete card.')
    } finally {
      savingRef.current = false
      setSaving(false)
    }
  }

  async function discardAndLeave() {
    allowNavigationRef.current = true
    try {
      await storage.sweepOrphanAssets()
    } catch {
      // Best-effort cleanup on discard.
    }
    if (blocker.state === 'blocked') blocker.proceed()
  }

  async function toggleSuspendedState(nextSuspended: boolean) {
    if (savingRef.current || !cardId) return
    savingRef.current = true
    setSaving(true)
    setSaveError(null)
    try {
      await storage.updateCard(cardId, { suspended: nextSuspended })
      setSuspended(nextSuspended)
    } catch (err) {
      console.error('card suspend toggle failed', err)
      setSaveError(
        err instanceof Error
          ? err.message
          : nextSuspended
            ? 'Could not suspend card.'
            : 'Could not unsuspend card.',
      )
    } finally {
      savingRef.current = false
      setSaving(false)
    }
  }

  // ⌘⏎ / Ctrl+⏎ saves, ⌘⇧⏎ saves & starts another new card, Esc cancels.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.isComposing || e.defaultPrevented) return
      if (document.querySelector('dialog[open], [role="dialog"]')) return
      if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
        if (cardMissing || loadingCard) return
        e.preventDefault()
        void save(e.shiftKey && !editing)
      } else if ((e.metaKey || e.ctrlKey) && e.shiftKey && e.key.toLowerCase() === 'c') {
        const tag = (e.target as HTMLElement | null)?.tagName ?? ''
        if (cardMissing || loadingCard || !canInsertCloze || tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return
        e.preventDefault()
        insertCloze()
      } else if (e.key === 'Escape') {
        e.preventDefault()
        leaveEditor()
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [save, insertCloze, editing, cardMissing, loadingCard])

  const clozeIndices = extractClozeIndices(front)

  const systemTags = tags.filter(isSystemTag)
  const existingKeys = new Set(userTagChips.map((t) => t.toLocaleLowerCase()))
  const draftNeedle = tagDraft.trim().toLocaleLowerCase()
  const suggestedTags = deckTagPool
    .filter((tag) => {
      const key = tag.toLocaleLowerCase()
      if (existingKeys.has(key)) return false
      return !draftNeedle || key.includes(draftNeedle)
    })
    .slice(0, 6)

  const deckLabel = deck ? formatDeckPath(deck.name) : null
  const title = (
    <>
      <span className="header-title-text">{editing ? 'Edit card' : 'New card'}</span>
      {deckLabel && (
        <span className="header-deck-chip" title={deckLabel}>
          {deck && <DeckIcon icon={deck.icon} size={12} className="header-deck-chip-icon" />}
          <span className="header-deck-chip-label">{deckLabel}</span>
        </span>
      )}
    </>
  )

  const actions = (
    <>
      <button className="btn btn-ghost" onClick={leaveEditor} disabled={saving}>
        Cancel
      </button>
      {!editing && (
        <button className="btn btn-ghost" onClick={() => void save(true)} disabled={saving || !canSave}>
          Save &amp; add another
        </button>
      )}
      <button className="btn btn-primary" onClick={() => void save(false)} disabled={saving || loadingCard || !canSave}>
        Save card
      </button>
    </>
  )

  if (loadingCard) {
    return (
      <>
        <PageHeader title={title} actions={actions} />
        <div className="card-editor">
          <p className="editor-loading" role="status">Loading card…</p>
        </div>
      </>
    )
  }

  if (cardMissing) {
    return (
      <>
        <PageHeader
          title={title}
          actions={
            <button className="btn btn-ghost" onClick={leaveEditor}>
              Back
            </button>
          }
        />
        <div className="review-terminal">
          <div className="empty-state">
            <EmptyIcon kind="cards" />
            <h3>Card not found</h3>
            <p>This card was deleted or is no longer available.</p>
            <button className="btn btn-primary cta" onClick={leaveEditor}>
              Return
            </button>
          </div>
        </div>
      </>
    )
  }

  return (
    <>
      <PageHeader title={title} actions={actions} />
      <div className="card-editor">
        {savedCount > 0 && (
          <p className="editor-saved-notice" role="status">
            {savedCount === 1 ? 'Card saved.' : `${savedCount} cards saved.`} Ready for the next one.
          </p>
        )}

        <input
          ref={occlusionInputRef}
          type="file"
          accept="image/*"
          style={{ display: 'none' }}
          aria-label="Choose image for occlusion"
          onChange={(e) => {
            const file = e.target.files?.[0]
            if (file) void startOcclusionFromFile(file)
            e.target.value = ''
          }}
        />

        <div className="md-toolbar-bar">
          <EditorToolbar
            editor={active?.editor ?? null}
            onImage={() => active?.openImagePicker()}
            onAudio={() => active?.openAudioPicker()}
            onCloze={canInsertCloze ? insertCloze : undefined}
            onImageOcclusion={canStartOcclusion ? triggerImageOcclusion : undefined}
            occlusionActive={isOcclusionMode}
          />
        </div>

        {(saveError || mediaError) && (
          <p className="editor-error" role="alert">
            {saveError ?? mediaError}
          </p>
        )}

        {isOcclusionMode && (
          <p className="editor-cloze-hint" role="status">
            {occlusionIndices.length === 0
              ? 'Image Occlusion · draw at least one mask on the diagram to save.'
              : editing
                ? `Image Occlusion (${occlusionIndices.map((n) => `#${n}`).join(', ')}) · edits update all sibling mask cards.`
                : `Image Occlusion · creates ${occlusionIndices.length} ${occlusionIndices.length === 1 ? 'card' : 'cards'} (${occlusionIndices.map((n) => `#${n}`).join(', ')}).`}
          </p>
        )}

        {!isOcclusionMode && ((!editing && clozeIndices.length > 0) || isClozeCard) && (
          <p className="editor-cloze-hint" role="status">
            {editing && isClozeCard
              ? `Cloze note (${clozeIndices.map((n) => `c${n}`).join(', ') || 'cloze'}) · edits update sibling cards.`
              : `Cloze note · creates ${clozeIndices.length} ${clozeIndices.length === 1 ? 'card' : 'cards'} (${clozeIndices.map((n) => `c${n}`).join(', ')}).`}
          </p>
        )}

        <section className="card-editor-surface" aria-label="Card content">
          <div className="editor-field editor-field--front">
            <div className="editor-field-label">{isOcclusionMode ? 'Image Occlusion' : 'Front'}</div>
            {occlusionDoc ? (
              <OcclusionEditor
                key={cardId ?? 'new-occlusion'}
                header={occlusionDoc.header}
                onHeaderChange={updateOcclusionHeader}
                block={occlusionDoc.block}
                onBlockChange={updateOcclusionBlock}
                onReplaceImage={startOcclusionFromFile}
                onRemoveOcclusion={!editing ? exitOcclusionMode : undefined}
              />
            ) : (
              <RichMarkdownEditor
                value={front}
                onChange={setFront}
                placeholder="Type the prompt…"
                ariaLabel="Front"
                autoFocus={!editing}
                resolveAsset={resolveAsset}
                ingestAsset={ingestAsset}
                onMediaError={setMediaError}
                onReady={onFrontReady}
                onFocus={() => frontHandle.current && setActive(frontHandle.current)}
              />
            )}
          </div>

          <div className="editor-field editor-field--back">
            <div className="editor-field-label">{isOcclusionMode ? 'Extra (optional)' : 'Back'}</div>
            <RichMarkdownEditor
              value={back}
              onChange={setBack}
              placeholder={isOcclusionMode ? 'Optional notes shown after reveal…' : 'Type the answer…'}
              ariaLabel="Back"
              resolveAsset={resolveAsset}
              ingestAsset={ingestAsset}
              onMediaError={setMediaError}
              onReady={onBackReady}
              onFocus={() => backHandle.current && setActive(backHandle.current)}
            />
          </div>
        </section>

        <div className="editor-tag-field">
          <div className="field-rule">
            <label className="field-rule-label" htmlFor="card-tags">Tags</label>
            <span className="field-rule-line" />
          </div>
          <div
            className="tag-chip-box"
            onClick={() => tagInputRef.current?.focus()}
          >
            {userTagChips.map((tag) => (
              <span key={tag} className="tag-chip">
                {tag}
                <button
                  type="button"
                  className="tag-chip-remove"
                  aria-label={`Remove tag ${tag}`}
                  onClick={(event) => {
                    event.stopPropagation()
                    removeTagChip(tag)
                  }}
                >
                  ×
                </button>
              </span>
            ))}
            <input
              ref={tagInputRef}
              id="card-tags"
              className="tag-chip-input"
              value={tagDraft}
              onChange={(event) => handleTagDraftChange(event.target.value)}
              onKeyDown={onTagKeyDown}
              onBlur={() => commitTagDraft()}
              placeholder={userTagChips.length === 0 ? 'Add tags (press Enter or comma)…' : 'Add another…'}
            />
          </div>
          {suggestedTags.length > 0 && (
            <div className="tag-suggestions" aria-label="Suggested deck tags">
              <span className="tag-suggestions-label">Deck tags:</span>
              {suggestedTags.map((tag) => (
                <button
                  key={tag}
                  type="button"
                  className="tag-suggest-btn"
                  onMouseDown={(event) => event.preventDefault()}
                  onClick={() => addSuggestedTag(tag)}
                >
                  + {tag}
                </button>
              ))}
            </div>
          )}
          <p className="editor-tag-hint">Press Enter or comma to add a tag. The leech tag is managed automatically.</p>
        </div>

        <div className="editor-foot">
          <span className="editor-hint">
            {editing
              ? `${formatShortcut({ mod: true, key: 'Enter' })} Save · Esc Cancel`
              : `${formatShortcut({ mod: true, key: 'Enter' })} Save · ${formatShortcut({ mod: true, shift: true, key: 'Enter' })} Save & add another · Esc Cancel`}
          </span>
          {editing && reviewMeta && (
            <span className="editor-review-meta">
              {reviewMeta.nextLabel} · {reviewMeta.reps} {reviewMeta.reps === 1 ? 'review' : 'reviews'}
            </span>
          )}
          {editing && (
            <div className="editor-card-state">
              {systemTags.length > 0 && (
                <div className="editor-tags" aria-label="System tags">
                  {systemTags.map((tag) => <span key={tag} className="status-tag status-leech">{tag}</span>)}
                </div>
              )}
              {!suspended && systemTags.length > 0 && <span className="muted">Active</span>}
              <button
                type="button"
                className="btn btn-ghost"
                disabled={saving}
                onClick={() => void toggleSuspendedState(!suspended)}
              >
                {suspended ? 'Unsuspend card' : 'Suspend card'}
              </button>
            </div>
          )}
          {editing && (
            <button className="btn btn-danger-outline editor-delete" onClick={() => setConfirmDelete(true)}>
              Delete card
            </button>
          )}
        </div>
      </div>

      {blocker.state === 'blocked' && (
        <ConfirmDialog
          title="Discard unsaved changes?"
          description="Your edits to this card have not been saved."
          confirmLabel="Discard changes"
          cancelLabel="Keep editing"
          danger
          onCancel={() => blocker.reset()}
          onConfirm={() => void discardAndLeave()}
        />
      )}

      {confirmDelete && (
        <ConfirmDialog
          title="Delete this card?"
          description="This permanently removes the card and its review history. This cannot be undone."
          confirmLabel="Delete permanently"
          cancelLabel="Keep card"
          danger
          onCancel={() => setConfirmDelete(false)}
          onConfirm={() => void remove()}
        />
      )}
    </>
  )
}
