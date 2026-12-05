import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { RouterProvider } from 'react-router-dom'
import { router } from './routes'
import { StorageProvider } from '../data/StorageContext'
import { SyncProvider } from '../data/SyncContext'
import { UpdaterProvider } from '../data/UpdaterContext'
import { FileOpenProvider } from '../data/FileOpenContext'
import { ReminderProvider } from '../data/ReminderContext'
import { applyCardTextSize, getStoredCardTextSize } from '../ui/cardTextSize'
import { EmptyIcon } from '../ui/EmptyIcon'
import { initThemeSync } from '../ui/theme'
import '../ui/styles.css'

applyCardTextSize(getStoredCardTextSize())
initThemeSync()

/** rem is a native app; the Tauri IPC bridge is always present inside the desktop window. */
const isDesktop = '__TAURI_INTERNALS__' in window || '__TAURI__' in window

/** Shown when the web bundle is opened in a plain browser instead of the desktop app. */
function DesktopOnly() {
  return (
    <div className="desktop-only">
      <div className="empty-state">
        <EmptyIcon kind="cards" />
        <h3>rem is a desktop app</h3>
        <p>
          rem runs natively with a local SQLite collection, which a browser can't open directly.
          Launch it with <code>npm run app:dev</code>, or install the desktop build. This
          localhost URL is just the desktop window's internal source.
        </p>
      </div>
    </div>
  )
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    {isDesktop ? (
      <StorageProvider>
        <SyncProvider>
          <UpdaterProvider>
            <FileOpenProvider>
              <ReminderProvider>
                <RouterProvider router={router} />
              </ReminderProvider>
            </FileOpenProvider>
          </UpdaterProvider>
        </SyncProvider>
      </StorageProvider>
    ) : (
      <DesktopOnly />
    )}
  </StrictMode>,
)
