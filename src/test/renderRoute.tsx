import { StrictMode, type ReactElement } from 'react'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { render } from 'vitest-browser-react'
import { Layout } from '../ui/Layout'
import { FileOpenProvider } from '../data/FileOpenContext'
import { ReminderProvider } from '../data/ReminderContext'
import { StorageProvider } from '../data/StorageContext'
import { SyncProvider } from '../data/SyncContext'
import { UpdaterProvider } from '../data/UpdaterContext'
import type { FileOpenClient } from '../data/FileOpenClient'
import type { ReminderClient } from '../data/ReminderClient'
import type { Storage } from '../data/Storage'
import type { SyncClient } from '../data/SyncClient'
import type { UpdaterClient } from '../data/UpdaterClient'

/**
 * Mount a page element at `path` (visited via `entry`) under the real Layout and a
 * MemoryRouter, with `storage` injected. Wrapped in a screenshot target div.
 */
export function renderRoute(opts: {
  storage: Storage
  /** Optional sync client override for testing cloud sync states. */
  syncClient?: SyncClient
  /** Enable SyncProvider background focus/auto-sync handlers (default false for deterministic tests). */
  autoSync?: boolean
  /** Optional updater client override for testing update and CLI states. */
  updaterClient?: UpdaterClient
  /** Enable UpdaterProvider background checks (default false for deterministic tests). */
  autoCheck?: boolean
  /** Override UpdaterProvider startup check delay in milliseconds. */
  updaterStartupDelayMs?: number
  /** Optional OS file-open client override for testing `.apkg`/`.colpkg` handoff. */
  fileOpenClient?: FileOpenClient
  /** Optional desktop reminder client override for testing daily reminders. */
  reminderClient?: ReminderClient
  /** Enable ReminderProvider background scheduling (default false for deterministic tests). */
  autoReminder?: boolean
  /** Injectable wall clock for deterministic reminder tests. */
  reminderNow?: () => number
  /** Override reminder poll interval in milliseconds. */
  reminderCheckIntervalMs?: number
  /** Route pattern, e.g. '/decks/:deckId'. */
  path: string
  /** URL actually visited, e.g. '/decks/abc'. */
  entry: string
  element: ReactElement
  /** Optional additional routes registered alongside the primary one. */
  extraRoutes?: { path: string; element: ReactElement }[]
  /** Wrap the rendered tree in React.StrictMode (default false). */
  strictMode?: boolean
}) {
  const router = createMemoryRouter(
    [
      {
        element: <Layout />,
        children: [
          { path: opts.path, element: opts.element },
          ...(opts.extraRoutes ?? []),
        ],
      },
    ],
    { initialEntries: [opts.entry] },
  )

  const tree = (
    <div data-testid="screen">
      <StorageProvider storage={opts.storage}>
        <SyncProvider client={opts.syncClient} autoSync={opts.autoSync ?? false}>
          <UpdaterProvider
            client={opts.updaterClient}
            autoCheck={opts.autoCheck ?? false}
            startupDelayMs={opts.updaterStartupDelayMs}
          >
            <FileOpenProvider client={opts.fileOpenClient}>
              <ReminderProvider
                client={opts.reminderClient}
                autoSchedule={opts.autoReminder ?? false}
                now={opts.reminderNow}
                checkIntervalMs={opts.reminderCheckIntervalMs}
              >
                <RouterProvider router={router} />
              </ReminderProvider>
            </FileOpenProvider>
          </UpdaterProvider>
        </SyncProvider>
      </StorageProvider>
    </div>
  )

  return render(opts.strictMode ? <StrictMode>{tree}</StrictMode> : tree)
}
