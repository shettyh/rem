import { Link, useLocation } from 'react-router-dom'
import { useFileOpenOptional } from '../../data/FileOpenContext'
import { ConfirmDialog } from '../../ui/ConfirmDialog'
import { formatApkgPreviewDescription, formatApkgReplaceDescription } from './useDeckImport'

/**
 * Renders the OS file-open `.apkg`/`.colpkg` import preview modal and completion banner
 * from anywhere in the desktop shell.
 */
export function FileOpenImportHost() {
  const fileOpen = useFileOpenOptional()
  const { pathname } = useLocation()

  if (!fileOpen) return null
  const { active, notice, confirmImport, dismissActive, clearNotice } = fileOpen

  return (
    <>
      {notice && (
        <div className="file-open-notice" role="status" aria-live="polite">
          <span>{notice}</span>
          <div className="file-open-notice-actions">
            {pathname !== '/' && (
              <Link to="/" className="file-open-notice-link" onClick={clearNotice}>
                View decks
              </Link>
            )}
            <button
              type="button"
              className="add-import-status-dismiss"
              aria-label="Dismiss import status"
              onClick={clearNotice}
            >
              ×
            </button>
          </div>
        </div>
      )}

      {active?.status === 'loading' && (
        <ConfirmDialog
          title="Reading Anki package…"
          description={`Inspecting ${active.file.fileName}…`}
          confirmLabel="Import"
          confirmDisabled
          onConfirm={() => {}}
          onCancel={() => void dismissActive()}
        />
      )}

      {active?.status === 'error' && (
        <ConfirmDialog
          title="Could not import Anki package"
          description={active.error}
          confirmLabel="Close"
          hideCancel
          onConfirm={() => void dismissActive()}
          onCancel={() => void dismissActive()}
        />
      )}

      {(active?.status === 'preview' || active?.status === 'importing') && (() => {
        const isReplace = active.preview.replaced.length > 0
        const deckTotal = active.preview.added.length + active.preview.replaced.length
        const isImporting = active.status === 'importing'
        const confirmLabel = isImporting
          ? 'Importing…'
          : isReplace
            ? 'Replace & import'
            : deckTotal === 1
              ? 'Import deck'
              : 'Import decks'
        return (
          <ConfirmDialog
            danger={isReplace}
            title={isReplace ? 'Replace existing decks?' : 'Import Anki deck?'}
            description={
              isReplace
                ? formatApkgReplaceDescription(active.preview, active.file.fileName)
                : formatApkgPreviewDescription(active.preview, active.file.fileName)
            }
            confirmLabel={confirmLabel}
            confirmDisabled={isImporting}
            cancelDisabled={isImporting}
            onConfirm={() => void confirmImport()}
            onCancel={() => void dismissActive()}
          />
        )
      })()}
    </>
  )
}
