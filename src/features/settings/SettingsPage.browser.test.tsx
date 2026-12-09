import { test, expect, vi } from 'vitest'
import { page } from 'vitest/browser'
import { SettingsPage } from './SettingsPage'
import { freshStorage } from '../../test/seed'
import { renderRoute } from '../../test/renderRoute'
import { serializeBackup, type DeckBackup } from '../../data/backup'
import { DEFAULT_DECK_SETTINGS } from '../../domain/models'
import {
  DEFAULT_CLOUD_SERVER_URL,
  type AuthProviders,
  type EntitlementInfo,
  type OAuthProvider,
  type SignInOutcome,
  type SyncClient,
  type SyncStatus,
} from '../../data/SyncClient'
import type { ReminderClient } from '../../data/ReminderClient'
import type { CliStatus, PendingUpdateHandle, UpdaterClient } from '../../data/UpdaterClient'
import packageInfo from '../../../package.json'

function renderSettings(
  storage: ReturnType<typeof freshStorage>,
  syncClient?: SyncClient,
  updaterClient?: UpdaterClient,
  autoSync = false,
  updaterOpts: { autoCheck?: boolean; updaterStartupDelayMs?: number } = {},
  reminderOpts: {
    reminderClient?: ReminderClient
    autoReminder?: boolean
    reminderNow?: () => number
    reminderCheckIntervalMs?: number
  } = {},
) {
  return renderRoute({
    storage,
    syncClient,
    autoSync,
    updaterClient,
    autoCheck: updaterOpts.autoCheck,
    updaterStartupDelayMs: updaterOpts.updaterStartupDelayMs,
    reminderClient: reminderOpts.reminderClient,
    autoReminder: reminderOpts.autoReminder,
    reminderNow: reminderOpts.reminderNow,
    reminderCheckIntervalMs: reminderOpts.reminderCheckIntervalMs,
    entry: '/settings',
    path: '/settings',
    element: <SettingsPage />,
  })
}

function makeMockSyncClient(
  initial: Partial<SyncStatus> = {},
  overrides: Partial<SyncClient> = {},
): SyncClient & { current: SyncStatus } {
  let current: SyncStatus = {
    mode: 'local',
    activity: 'idle',
    defaultServerUrl: DEFAULT_CLOUD_SERVER_URL,
    serverUrl: null,
    accountId: null,
    email: null,
    provider: null,
    signedIn: false,
    deviceId: 'dev-test-1',
    lastSeq: 0,
    pendingOutbox: 0,
    lastSyncedAt: null,
    lastError: null,
    subscriptionRequired: false,
    upgradeUrl: null,
    entitlement: null,
    ...initial,
  }
  const listeners = new Set<(s: SyncStatus) => void>()
  const emit = (next: SyncStatus) => {
    current = next
    for (const l of listeners) l(next)
  }

  return {
    get current() {
      return current
    },
    set current(val) {
      current = val
    },
    supported: true,
    getStatus: vi.fn(async () => current),
    fetchProviders: vi.fn(
      async (): Promise<AuthProviders> => ({
        google: true,
        apple: true,
        devToken: true,
        subscriptionRequired: true,
        upgradeUrl: 'https://rem-sync.shettyh.fyi/cloud',
      }),
    ),
    signInOAuth: vi.fn(async (serverUrl: string, provider: OAuthProvider): Promise<SignInOutcome> => {
      const next: SyncStatus = {
        ...current,
        mode: 'cloud',
        serverUrl,
        accountId: 'usr_alice',
        email: 'alice@example.com',
        provider,
        signedIn: true,
        lastSyncedAt: Date.now(),
        lastError: null,
      }
      emit(next)
      return { status: 'connected', snapshot: next, synced: true, syncError: null }
    }),
    signInToken: vi.fn(async (serverUrl: string): Promise<SignInOutcome> => {
      const next: SyncStatus = {
        ...current,
        mode: 'cloud',
        serverUrl,
        accountId: 'selfhost-1',
        email: null,
        provider: 'dev_token',
        signedIn: true,
        lastSyncedAt: Date.now(),
        lastError: null,
      }
      emit(next)
      return { status: 'connected', snapshot: next, synced: true, syncError: null }
    }),
    confirmAccountSwitch: vi.fn(async (): Promise<SignInOutcome> => {
      const next: SyncStatus = {
        ...current,
        mode: 'cloud',
        accountId: 'usr_bob',
        email: 'bob@example.com',
        provider: 'google',
        signedIn: true,
        lastSyncedAt: Date.now(),
        lastError: null,
      }
      emit(next)
      return { status: 'connected', snapshot: next, synced: true, syncError: null }
    }),
    cancelAccountSwitch: vi.fn(async () => {}),
    syncNow: vi.fn(async () => {
      const next: SyncStatus = { ...current, lastSyncedAt: Date.now(), pendingOutbox: 0, lastError: null }
      emit(next)
      return next
    }),
    refreshAccount: vi.fn(async () => current),
    startTrial: vi.fn(async () => {
      const next: SyncStatus = {
        ...current,
        subscriptionRequired: false,
        lastSyncedAt: Date.now(),
        lastError: null,
        entitlement: {
          state: 'trialing',
          syncEnabled: true,
          provider: 'trial',
          plan: 'trial_30d',
          expiresAt: Date.now() + 30 * 86_400_000,
          cancelAtPeriodEnd: false,
          canStartTrial: false,
          trialDays: 30,
          priceDisplay: '$5/year',
          canSubscribePolar: false,
          canManageBilling: false,
        },
      }
      emit(next)
      return next
    }),
    signOut: vi.fn(async () => {
      const next: SyncStatus = {
        ...current,
        mode: 'local',
        signedIn: false,
        lastError: null,
        entitlement: null,
      }
      emit(next)
      return next
    }),
    deleteAccount: vi.fn(async () => {
      const next: SyncStatus = {
        ...current,
        mode: 'local',
        serverUrl: null,
        accountId: null,
        email: null,
        provider: null,
        signedIn: false,
        lastSeq: 0,
        pendingOutbox: 0,
        lastSyncedAt: null,
        lastError: null,
      }
      emit(next)
      return next
    }),
    openPolarCheckout: vi.fn(async () => {}),
    openPolarPortal: vi.fn(async () => {}),
    openExternalUrl: vi.fn(async () => {}),
    subscribeStatus: (listener) => {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    subscribeRemoteApplied: () => () => {},
    ...overrides,
  }
}

test('presents local storage first and keeps per-deck export behind choose decks', async () => {
  const storage = freshStorage()
  await storage.createDeck('TypeScript', '🦀')
  await storage.createDeck('Spanish')
  renderSettings(storage)

  await expect.element(page.getByRole('heading', { name: 'Data & Storage' })).toBeVisible()
  await expect.element(page.getByText('Active')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Export all' })).toBeEnabled()
  await expect.element(page.getByText(`rem version ${packageInfo.version}`)).toBeVisible()
  await expect.element(page.getByLabelText('Select all decks')).not.toBeInTheDocument()

  await page.getByRole('button', { name: 'Choose decks' }).click()
  const exportBtn = page.getByRole('button', { name: 'Export selected' })
  await expect.element(exportBtn).toBeDisabled()
  expect(document.querySelector('.settings-deck-picker .deck-icon--emoji')?.textContent).toBe('🦀')
  expect(document.querySelector('.settings-deck-picker .deck-icon svg')).toBeTruthy()
  await page.getByLabelText('Select all decks').click()
  await expect.element(exportBtn).toBeEnabled()
})

test('importing a same-named deck warns, then replaces on confirm', async () => {
  const storage = freshStorage()
  await storage.createDeck('Spanish')
  renderSettings(storage)

  const incoming: DeckBackup[] = [
    {
      name: 'Spanish',
      createdAt: 1,
      schedulerKind: 'fsrs',
      settings: DEFAULT_DECK_SETTINGS,
      cards: [
        { front: 'hola', back: 'hello', createdAt: 1, updatedAt: 1, tags: [], suspended: false, lastAgainAt: null, scheduling: { kind: 'fsrs', stability: 0, difficulty: 0, reps: 0, lapses: 0, state: 0, step: 0, lastReview: null, due: 1 }, reviews: [] },
      ],
    },
  ]
  const file = new File([serializeBackup(incoming, 1000)], 'backup.json', { type: 'application/json' })

  await page.getByLabelText('Import backup file').upload(file)

  await expect.element(page.getByText('will be replaced', { exact: false })).toBeVisible()
  await page.getByRole('button', { name: 'Replace' }).click()
  await expect.element(page.getByText('Imported', { exact: false })).toBeVisible()
})

test('updates and persists card text size preference', async () => {
  const storage = freshStorage()
  renderSettings(storage)

  await page.getByRole('button', { name: 'Large' }).click()
  expect(document.documentElement.dataset.cardSize).toBe('large')
  expect(localStorage.getItem('rem-card-text-size')).toBe('large')

  await page.getByRole('button', { name: 'Medium' }).click()
  expect(document.documentElement.dataset.cardSize).toBeUndefined()
  expect(localStorage.getItem('rem-card-text-size')).toBe('standard')
})

test('updates and persists 3-way System / Light / Dark appearance in sync with sidebar toggle', async () => {
  localStorage.removeItem('rem-theme')
  try {
    const storage = freshStorage()
    renderSettings(storage)

    const appearanceGroup = page.getByRole('group', { name: 'Appearance' })
    await appearanceGroup.getByRole('button', { name: 'Dark' }).click()
    expect(document.documentElement.dataset.theme).toBe('dark')
    expect(localStorage.getItem('rem-theme')).toBe('dark')

    await appearanceGroup.getByRole('button', { name: 'Light' }).click()
    expect(document.documentElement.dataset.theme).toBe('light')
    expect(localStorage.getItem('rem-theme')).toBe('light')

    await appearanceGroup.getByRole('button', { name: 'System' }).click()
    expect(document.documentElement.dataset.themePref).toBe('system')
    expect(localStorage.getItem('rem-theme')).toBe('system')
  } finally {
    localStorage.removeItem('rem-theme')
    delete document.documentElement.dataset.theme
    delete document.documentElement.dataset.themePref
  }
})

test('defaults sidebar hover auto-expand to on and persists toggling', async () => {
  localStorage.removeItem('rem-sidebar-hover-expand')
  const storage = freshStorage()
  renderSettings(storage)

  const toggle = page.getByRole('switch', { name: /Auto-expand collapsed sidebar on hover/ })
  await expect.element(toggle).toBeChecked()

  await toggle.click()
  await expect.element(toggle).not.toBeChecked()
  expect(localStorage.getItem('rem-sidebar-hover-expand')).toBe('false')
})

test('defaults cloud sync to hosted rem Cloud without asking for a URL, with self-hosted option behind toggle', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient()
  renderSettings(storage, syncClient)

  // Local-only mode by default: no sidebar sync button.
  await expect.element(page.getByRole('button', { name: 'Cloud sync' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: /Cloud synced/ })).not.toBeInTheDocument()

  // Switch to Cloud sync -> goes straight to hosted OAuth without showing a server URL input.
  await page.getByRole('button', { name: 'Cloud sync' }).click()
  await expect.element(page.getByRole('button', { name: 'Sign in with Apple' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Sign in with Google' })).toBeVisible()
  await expect.element(page.getByLabelText('Custom sync server URL')).not.toBeInTheDocument()
  await expect.element(page.getByLabelText('Personal access token')).not.toBeInTheDocument()
  expect(syncClient.fetchProviders).toHaveBeenCalledWith(DEFAULT_CLOUD_SERVER_URL)

  // Custom server disclosure reveals URL + personal token setup and subtle docs link.
  await page.getByRole('button', { name: 'Use a custom server' }).click()
  const urlInput = page.getByLabelText('Custom sync server URL')
  await expect.element(urlInput).toBeVisible()
  await expect.element(page.getByRole('link', { name: 'Setup guide ↗' })).toBeVisible()
  await urlInput.fill('https://sync.example.com')
  await page.getByRole('button', { name: 'Continue' }).click()
  await expect.element(page.getByLabelText('Personal access token')).toBeVisible()
  await page.getByRole('button', { name: 'Use rem Cloud instead' }).click()

  // Sign in with Google on default hosted rem Cloud -> shows connected state and sidebar sync indicator.
  await page.getByRole('button', { name: 'Sign in with Google' }).click()
  expect(syncClient.signInOAuth).toHaveBeenCalledWith(DEFAULT_CLOUD_SERVER_URL, 'google')
  await expect.element(page.getByText('alice@example.com', { exact: false })).toBeVisible()
  await expect.element(page.getByText('rem Cloud · Last synced', { exact: false })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Sync now' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Cloud synced — click to sync now' })).toBeVisible()

  // Manual sync button calls syncNow.
  await page.getByRole('button', { name: 'Sync now' }).click()
  expect(syncClient.syncNow).toHaveBeenCalledTimes(1)

  // Delete cloud account requires explicit confirmation.
  await page.getByRole('button', { name: 'Delete cloud account…' }).click()
  await expect.element(page.getByRole('heading', { name: 'Delete cloud account?' })).toBeVisible()
  await page.getByRole('button', { name: 'Delete cloud account' }).click()
  expect(syncClient.deleteAccount).toHaveBeenCalledTimes(1)
  await expect.element(page.getByText('Cloud account and remote data deleted', { exact: false })).toBeVisible()
})

function makeEntitlement(overrides: Partial<EntitlementInfo> = {}): EntitlementInfo {
  return {
    state: 'none',
    syncEnabled: false,
    provider: null,
    plan: null,
    expiresAt: null,
    cancelAtPeriodEnd: false,
    canStartTrial: true,
    trialDays: 30,
    priceDisplay: '$5/year',
    canSubscribePolar: false,
    canManageBilling: false,
    ...overrides,
  }
}

test('shows activation choices in none state, starts 30-day trial, and keeps sign-out and delete visible', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient({
    mode: 'cloud',
    serverUrl: DEFAULT_CLOUD_SERVER_URL,
    accountId: 'usr_new',
    email: 'new@example.com',
    provider: 'google',
    signedIn: true,
    subscriptionRequired: true,
    entitlement: makeEntitlement({ state: 'none', canStartTrial: true }),
  })
  renderSettings(storage, syncClient)

  await expect.element(page.getByText('Not active')).toBeVisible()
  await expect.element(page.getByText('Activate rem Premium')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Start 30-day free trial' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Check access / Retry sync' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Sign out' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Delete cloud account…' })).toBeVisible()
  // No silent mode toggle when already signed in.
  await expect.element(page.getByRole('button', { name: 'Local only' })).not.toBeInTheDocument()
  // Sidebar indicator shows paused tooltip.
  await expect.element(page.getByRole('button', { name: 'rem Premium paused — open Settings' })).toBeVisible()

  await page.getByRole('button', { name: 'Start 30-day free trial' }).click()
  expect(syncClient.startTrial).toHaveBeenCalledTimes(1)
  await expect.element(page.getByText('Trial · 30d left')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Sync now' })).toBeVisible()
})

test('shows upgrade option in expired state without trial button', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient({
    mode: 'cloud',
    serverUrl: DEFAULT_CLOUD_SERVER_URL,
    accountId: 'usr_expired',
    email: 'alex@example.com',
    provider: 'google',
    signedIn: true,
    subscriptionRequired: true,
    entitlement: makeEntitlement({
      state: 'expired',
      syncEnabled: false,
      canStartTrial: false,
      canSubscribePolar: true,
    }),
  })
  renderSettings(storage, syncClient)

  await expect.element(page.getByText('Sync paused').first()).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Upgrade to Premium — $5/year' })).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Start 30-day free trial' })).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: 'Delete cloud account…' })).toBeVisible()
})

test('shows active Apple subscription without Polar upgrade and supports check-access retry in past_due', async () => {
  const storage = freshStorage()
  const appleClient = makeMockSyncClient({
    mode: 'cloud',
    serverUrl: DEFAULT_CLOUD_SERVER_URL,
    accountId: 'usr_apple',
    email: 'ios@example.com',
    provider: 'apple',
    signedIn: true,
    subscriptionRequired: false,
    lastSyncedAt: Date.now(),
    entitlement: makeEntitlement({
      state: 'active',
      syncEnabled: true,
      provider: 'apple',
      plan: 'premium_yearly',
      expiresAt: Date.now() + 200 * 86_400_000,
      canStartTrial: false,
      canSubscribePolar: false,
      canManageBilling: false,
    }),
  })
  renderSettings(storage, appleClient)

  await expect.element(page.getByText('Managed via Apple App Store', { exact: false })).toBeVisible()
  await expect.element(page.getByRole('button', { name: /Upgrade to Premium/ })).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: 'Manage billing ↗' })).not.toBeInTheDocument()

  const storage2 = freshStorage()
  const pastDueClient = makeMockSyncClient(
    {
      mode: 'cloud',
      serverUrl: DEFAULT_CLOUD_SERVER_URL,
      accountId: 'usr_past_due',
      email: 'billing@example.com',
      provider: 'google',
      signedIn: true,
      subscriptionRequired: true,
      entitlement: makeEntitlement({
        state: 'past_due',
        syncEnabled: false,
        provider: 'polar',
        canStartTrial: false,
        canManageBilling: true,
      }),
    },
    {
      refreshAccount: vi.fn(async () => ({
        ...pastDueClient.current,
        subscriptionRequired: false,
        entitlement: makeEntitlement({
          state: 'active',
          syncEnabled: true,
          provider: 'polar',
          canStartTrial: false,
          canManageBilling: true,
        }),
      })),
    },
  )
  renderSettings(storage2, pastDueClient)

  await expect.element(page.getByText('Payment issue').first()).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Manage billing ↗' })).toBeVisible()
  await page.getByRole('button', { name: 'Manage billing ↗' }).click()
  expect(pastDueClient.openPolarPortal).toHaveBeenCalledTimes(1)
  await page.getByRole('button', { name: 'Check access / Retry sync' }).click()
  expect(pastDueClient.refreshAccount).toHaveBeenCalledTimes(1)
  expect(pastDueClient.syncNow).toHaveBeenCalledTimes(1)
})

test('opens Polar checkout, auto-activates on window focus return, and opens billing portal for active Polar subscribers', async () => {
  const storage = freshStorage()
  let upgraded = false
  const polarClient = makeMockSyncClient(
    {
      mode: 'cloud',
      serverUrl: DEFAULT_CLOUD_SERVER_URL,
      accountId: 'usr_polar_ui',
      email: 'polar@example.com',
      provider: 'google',
      signedIn: true,
      subscriptionRequired: true,
      entitlement: makeEntitlement({
        state: 'none',
        syncEnabled: false,
        canStartTrial: true,
        canSubscribePolar: true,
        canManageBilling: false,
      }),
    },
    {
      openPolarCheckout: vi.fn(async () => {
        upgraded = true
      }),
      refreshAccount: vi.fn(async () => {
        if (!upgraded) return polarClient.current
        const activeStatus: SyncStatus = {
          ...polarClient.current,
          subscriptionRequired: false,
          lastSyncedAt: Date.now(),
          entitlement: makeEntitlement({
            state: 'active',
            syncEnabled: true,
            provider: 'polar',
            plan: 'premium_yearly',
            expiresAt: Date.now() + 365 * 86_400_000,
            canStartTrial: false,
            canSubscribePolar: false,
            canManageBilling: true,
          }),
        }
        polarClient.current = activeStatus
        return activeStatus
      }),
    },
  )

  renderSettings(storage, polarClient, undefined, true)

  await expect.element(page.getByRole('button', { name: 'Upgrade to Premium — $5/year' })).toBeVisible()
  await page.getByRole('button', { name: 'Upgrade to Premium — $5/year' }).click()
  expect(polarClient.openPolarCheckout).toHaveBeenCalledTimes(1)
  await expect
    .element(page.getByText('Opened Polar checkout in your browser', { exact: false }))
    .toBeVisible()

  // Simulate returning to the desktop app window after completing Polar checkout in browser.
  window.dispatchEvent(new Event('focus'))

  await expect.element(page.getByText('rem Premium is active and syncing.')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Manage billing ↗' })).toBeVisible()
  expect(polarClient.syncNow).toHaveBeenCalled()

  await page.getByRole('button', { name: 'Manage billing ↗' }).click()
  expect(polarClient.openPolarPortal).toHaveBeenCalledTimes(1)

  // Delete cloud account dialog informs Polar subscribers their web subscription is canceled.
  await page.getByRole('button', { name: 'Delete cloud account…' }).click()
  await expect
    .element(page.getByText('cancels your active rem Premium web subscription', { exact: false }))
    .toBeVisible()
})

test('prompts before switching a collection bound to another sync account', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient(
    {
      mode: 'local',
      serverUrl: 'https://sync.example.com',
      accountId: 'usr_alice',
      email: 'alice@example.com',
      signedIn: false,
    },
    {
      signInOAuth: vi.fn(async (): Promise<SignInOutcome> => ({
        status: 'accountMismatch',
        boundServerUrl: 'https://sync.example.com',
        boundAccountId: 'usr_alice',
        incomingServerUrl: 'https://sync.example.com',
        incomingAccountId: 'usr_bob',
        incomingEmail: 'bob@example.com',
        incomingProvider: 'google',
      })),
    },
  )
  renderSettings(storage, syncClient)

  await expect.element(page.getByText('Cloud sync is paused', { exact: false })).toBeVisible()
  await page.getByRole('button', { name: 'Cloud sync' }).click()
  await page.getByRole('button', { name: 'Continue' }).click()
  await page.getByRole('button', { name: 'Sign in with Google' }).click()

  await expect.element(page.getByRole('heading', { name: 'Switch cloud sync account?' })).toBeVisible()
  await page.getByRole('button', { name: 'Switch account' }).click()
  expect(syncClient.confirmAccountSwitch).toHaveBeenCalledTimes(1)
  await expect.element(page.getByText('bob@example.com', { exact: false })).toBeVisible()
})

function makeMockUpdaterClient(overrides: Partial<UpdaterClient> = {}): UpdaterClient {
  const defaultCli: CliStatus = {
    supported: true,
    bundledPath: '/Applications/rem.app/Contents/MacOS/rem',
    installedPath: null,
    managedByHomebrew: false,
    linkedToBundled: false,
    onPath: false,
  }
  return {
    supported: true,
    check: vi.fn(async () => null),
    relaunch: vi.fn(async () => {}),
    getCliStatus: vi.fn(async () => defaultCli),
    installCli: vi.fn(async () => ({
      ...defaultCli,
      installedPath: '/Users/alex/.local/bin/rem',
      linkedToBundled: true,
      onPath: true,
    })),
    ...overrides,
  }
}

test('checks for updates, downloads with progress, and prompts to restart', async () => {
  const storage = freshStorage()
  const downloadAndInstall = vi.fn(async (onProgress) => {
    onProgress?.({ downloaded: 50, total: 100 })
    onProgress?.({ downloaded: 100, total: 100 })
  })
  const pending: PendingUpdateHandle = {
    info: { version: '0.19.0', body: '- Bundled rem CLI\n- In-app updates' },
    downloadAndInstall,
  }
  const updaterClient = makeMockUpdaterClient({
    check: vi.fn(async () => pending),
  })
  renderSettings(storage, undefined, updaterClient)

  await expect.element(page.getByRole('heading', { name: 'App & Updates' })).toBeVisible()
  await page.getByRole('button', { name: 'Check for updates' }).click()

  await expect.element(page.getByText('Version v0.19.0 is available.')).toBeVisible()
  await expect.element(page.getByText('In-app updates', { exact: false })).toBeVisible()
  await page.getByRole('button', { name: 'Install v0.19.0' }).click()

  expect(downloadAndInstall).toHaveBeenCalledTimes(1)
  await expect.element(page.getByText('Restart to finish updating', { exact: false })).toBeVisible()
  await page.getByRole('button', { name: 'Restart to update' }).click()
  expect(updaterClient.relaunch).toHaveBeenCalledTimes(1)
})

test('reports up-to-date and links the bundled rem CLI in one click', async () => {
  const storage = freshStorage()
  const updaterClient = makeMockUpdaterClient()
  renderSettings(storage, undefined, updaterClient)

  await page.getByRole('button', { name: 'Check for updates' }).click()
  await expect.element(page.getByText(`You're up to date on v${packageInfo.version}.`)).toBeVisible()

  await page.getByRole('button', { name: 'Install rem CLI' }).click()
  expect(updaterClient.installCli).toHaveBeenCalledTimes(1)
  await expect
    .element(page.getByText('Linked at /Users/alex/.local/bin/rem. Updates automatically with rem.'))
    .toBeVisible()
})

test('hides Agent skills row when no local AI agents are detected', async () => {
  const storage = freshStorage()
  const updaterClient = makeMockUpdaterClient({
    getSkillsStatus: vi.fn(async () => ({
      supported: true,
      detectedAgents: [],
      skills: [
        { name: 'rem-card-capture', description: 'Capture', state: 'not-installed' as const },
        { name: 'rem-socratic-study', description: 'Study', state: 'not-installed' as const },
      ],
      allInstalled: false,
      needsUpdate: false,
    })),
  })
  renderSettings(storage, undefined, updaterClient)

  await expect.element(page.getByRole('heading', { name: 'App & Updates' })).toBeVisible()
  await expect.element(page.getByText('Agent skills')).not.toBeInTheDocument()
})

test('shows Agent skills row for detected agents and installs bundled skills in one click', async () => {
  const storage = freshStorage()
  const installSkills = vi.fn(async () => ({
    supported: true,
    detectedAgents: [
      {
        id: 'claude',
        name: 'Claude Code',
        skillsDir: '/Users/alex/.claude/skills',
        installedSkills: ['rem-card-capture', 'rem-socratic-study'],
        outdatedSkills: [],
        missingSkills: [],
      },
      {
        id: 'cursor',
        name: 'Cursor',
        skillsDir: '/Users/alex/.cursor/skills',
        installedSkills: ['rem-card-capture', 'rem-socratic-study'],
        outdatedSkills: [],
        missingSkills: [],
      },
    ],
    skills: [
      { name: 'rem-card-capture', description: 'Capture', state: 'up-to-date' as const },
      { name: 'rem-socratic-study', description: 'Study', state: 'up-to-date' as const },
    ],
    allInstalled: true,
    needsUpdate: false,
  }))
  const updaterClient = makeMockUpdaterClient({
    getSkillsStatus: vi.fn(async () => ({
      supported: true,
      detectedAgents: [
        {
          id: 'claude',
          name: 'Claude Code',
          skillsDir: '/Users/alex/.claude/skills',
          installedSkills: [],
          outdatedSkills: [],
          missingSkills: ['rem-card-capture', 'rem-socratic-study'],
        },
        {
          id: 'cursor',
          name: 'Cursor',
          skillsDir: '/Users/alex/.cursor/skills',
          installedSkills: [],
          outdatedSkills: [],
          missingSkills: ['rem-card-capture', 'rem-socratic-study'],
        },
      ],
      skills: [
        { name: 'rem-card-capture', description: 'Capture', state: 'not-installed' as const },
        { name: 'rem-socratic-study', description: 'Study', state: 'not-installed' as const },
      ],
      allInstalled: false,
      needsUpdate: false,
    })),
    installSkills,
  })
  renderSettings(storage, undefined, updaterClient)

  await expect
    .element(page.getByText('Install rem-card-capture and rem-socratic-study for Claude Code and Cursor.'))
    .toBeVisible()
  await page.getByRole('button', { name: 'Install skills' }).click()
  expect(installSkills).toHaveBeenCalledTimes(1)
  await expect
    .element(
      page.getByText('Installed rem-card-capture and rem-socratic-study for Claude Code and Cursor. Up to date with rem.'),
    )
    .toBeVisible()
})

test('offers Update skills when installed bundled skills are outdated', async () => {
  const storage = freshStorage()
  const updaterClient = makeMockUpdaterClient({
    getSkillsStatus: vi.fn(async () => ({
      supported: true,
      detectedAgents: [
        {
          id: 'claude',
          name: 'Claude Code',
          skillsDir: '/Users/alex/.claude/skills',
          installedSkills: ['rem-socratic-study'],
          outdatedSkills: ['rem-card-capture'],
          missingSkills: [],
        },
      ],
      skills: [
        { name: 'rem-card-capture', description: 'Capture', state: 'outdated' as const },
        { name: 'rem-socratic-study', description: 'Study', state: 'up-to-date' as const },
      ],
      allInstalled: true,
      needsUpdate: true,
    })),
  })
  renderSettings(storage, undefined, updaterClient)

  await expect
    .element(page.getByText(`Updated skills available in rem v${packageInfo.version} for Claude Code.`))
    .toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Update skills' })).toBeVisible()
})

test('defaults automatic updates to on and persists toggling', async () => {
  localStorage.removeItem('rem-auto-update')
  const storage = freshStorage()
  const updaterClient = makeMockUpdaterClient()
  renderSettings(storage, undefined, updaterClient)

  const toggle = page.getByRole('switch', { name: /Automatic updates/ })
  await expect.element(toggle).toBeChecked()

  await toggle.click()
  await expect.element(toggle).not.toBeChecked()
  expect(localStorage.getItem('rem-auto-update')).toBe('false')

  await toggle.click()
  await expect.element(toggle).toBeChecked()
  expect(localStorage.getItem('rem-auto-update')).toBe('true')
})

test('auto-downloads updates in the background and shows a sidebar restart prompt', async () => {
  localStorage.removeItem('rem-auto-update')
  const storage = freshStorage()
  const downloadAndInstall = vi.fn(async (onProgress) => {
    onProgress?.({ downloaded: 100, total: 100 })
  })
  const pending: PendingUpdateHandle = {
    info: { version: '0.27.0', body: '- Background auto-updates' },
    downloadAndInstall,
  }
  const updaterClient = makeMockUpdaterClient({
    check: vi.fn(async () => pending),
  })
  renderSettings(storage, undefined, updaterClient, false, {
    autoCheck: true,
    updaterStartupDelayMs: 10,
  })

  const sidebarPrompt = page.getByRole('button', {
    name: 'Update v0.27.0 ready — restart now',
  })
  await expect.element(sidebarPrompt).toBeVisible()
  expect(updaterClient.check).toHaveBeenCalledTimes(1)
  expect(downloadAndInstall).toHaveBeenCalledTimes(1)

  await sidebarPrompt.click()
  expect(updaterClient.relaunch).toHaveBeenCalledTimes(1)
})

test('skips automatic background update checks when automatic updates are disabled', async () => {
  localStorage.setItem('rem-auto-update', 'false')
  try {
    const storage = freshStorage()
    const downloadAndInstall = vi.fn(async () => {})
    const pending: PendingUpdateHandle = {
      info: { version: '0.27.0' },
      downloadAndInstall,
    }
    const updaterClient = makeMockUpdaterClient({
      check: vi.fn(async () => pending),
    })
    renderSettings(storage, undefined, updaterClient, false, {
      autoCheck: true,
      updaterStartupDelayMs: 10,
    })

    await expect.element(page.getByRole('switch', { name: /Automatic updates/ })).not.toBeChecked()
    await new Promise((r) => setTimeout(r, 60))
    expect(updaterClient.check).not.toHaveBeenCalled()
    expect(downloadAndInstall).not.toHaveBeenCalled()

    await page.getByRole('button', { name: 'Check for updates' }).click()
    await expect.element(page.getByRole('button', { name: 'Install v0.27.0' })).toBeVisible()
    expect(downloadAndInstall).not.toHaveBeenCalled()
  } finally {
    localStorage.removeItem('rem-auto-update')
  }
})

test('keeps Local only and Cloud sync toggle buttons on a single line when switching to Cloud sync', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient()
  renderSettings(storage, syncClient)

  const localBtn = page.getByRole('button', { name: 'Local only' })
  const cloudBtn = page.getByRole('button', { name: 'Cloud sync' })

  await cloudBtn.click()
  await expect.element(page.getByRole('button', { name: 'Sign in with Apple' })).toBeVisible()

  for (const locator of [localBtn, cloudBtn]) {
    const el = locator.element()
    const range = document.createRange()
    range.selectNodeContents(el)
    expect(range.getClientRects().length).toBe(1)
    expect(getComputedStyle(el).whiteSpace).toBe('nowrap')
  }
})

function makeMockReminderClient(
  overrides: Partial<ReminderClient> = {},
): ReminderClient {
  return {
    supported: true,
    notifyIfDue: vi.fn(async (_now: number, dueCount: number) => ({
      sent: dueCount > 0,
      dueCount,
    })),
    ...overrides,
  }
}

test('hides daily study reminder controls when reminder client is unsupported', async () => {
  const storage = freshStorage()
  const unsupportedClient = makeMockReminderClient({ supported: false })
  renderSettings(storage, undefined, undefined, false, {}, { reminderClient: unsupportedClient })

  await expect.element(page.getByRole('heading', { name: 'Reading & Interface' })).toBeVisible()
  await expect.element(page.getByRole('heading', { name: 'Reminders' })).not.toBeInTheDocument()
  await expect
    .element(page.getByRole('switch', { name: /Daily study reminder/ }))
    .not.toBeInTheDocument()
})

test('defaults daily study reminder to off, persists toggling/time, and ignores empty time input', async () => {
  localStorage.removeItem('rem-daily-reminder')
  localStorage.removeItem('rem-daily-reminder-last-sent')
  try {
    const storage = freshStorage()
    const reminderClient = makeMockReminderClient()
    renderSettings(storage, undefined, undefined, false, {}, { reminderClient })

    await expect.element(page.getByRole('heading', { name: 'Reminders' })).toBeVisible()
    const toggle = page.getByRole('switch', { name: /Daily study reminder/ })
    await expect.element(toggle).not.toBeChecked()
    await expect.element(page.getByLabelText('Reminder time')).not.toBeInTheDocument()

    await toggle.click()
    await expect.element(toggle).toBeChecked()
    const timeInput = page.getByLabelText('Reminder time')
    await expect.element(timeInput).toBeVisible()
    await expect.element(timeInput).toHaveValue('09:00')
    expect(JSON.parse(localStorage.getItem('rem-daily-reminder')!)).toEqual({
      enabled: true,
      time: '09:00',
    })

    await timeInput.fill('20:30')
    await expect.element(timeInput).toHaveValue('20:30')
    expect(JSON.parse(localStorage.getItem('rem-daily-reminder')!)).toEqual({
      enabled: true,
      time: '20:30',
    })

    // Clearing the time input does not snap back to 09:00.
    await timeInput.fill('')
    expect(JSON.parse(localStorage.getItem('rem-daily-reminder')!)).toEqual({
      enabled: true,
      time: '20:30',
    })

    await toggle.click()
    await expect.element(toggle).not.toBeChecked()
    await expect.element(page.getByLabelText('Reminder time')).not.toBeInTheDocument()
    expect(JSON.parse(localStorage.getItem('rem-daily-reminder')!)).toEqual({
      enabled: false,
      time: '20:30',
    })
  } finally {
    localStorage.removeItem('rem-daily-reminder')
    localStorage.removeItem('rem-daily-reminder-last-sent')
  }
})

test('displays daily reminder delivery errors in Settings and clears on preference change', async () => {
  localStorage.setItem('rem-daily-reminder', JSON.stringify({ enabled: true, time: '09:00' }))
  localStorage.removeItem('rem-daily-reminder-last-sent')
  try {
    const storage = freshStorage()
    const deck = await storage.createDeck('ReminderTest')
    await storage.createCard(deck.id, 'Front', 'Back')

    // Use a future day relative to now so the newly created card is guaranteed to be due.
    const tomorrow = new Date(Date.now() + 2 * 86_400_000)
    let currentMs = new Date(
      tomorrow.getFullYear(),
      tomorrow.getMonth(),
      tomorrow.getDate(),
      8,
      59,
      50,
      0,
    ).getTime()
    const reminderClient = makeMockReminderClient({
      notifyIfDue: vi.fn(async () => {
        throw new Error('Desktop notification permission denied.')
      }),
    })

    await renderSettings(
      storage,
      undefined,
      undefined,
      false,
      {},
      {
        reminderClient,
        autoReminder: true,
        reminderNow: () => currentMs,
        reminderCheckIntervalMs: 60_000,
      },
    )

    await expect.element(page.getByRole('heading', { name: 'Reminders' })).toBeVisible()

    // Advance injected wall clock past 09:00 and trigger a focus tick.
    currentMs = new Date(
      tomorrow.getFullYear(),
      tomorrow.getMonth(),
      tomorrow.getDate(),
      9,
      0,
      5,
      0,
    ).getTime()
    window.dispatchEvent(new Event('focus'))

    await expect
      .element(page.getByText('Desktop notification permission denied.'))
      .toBeVisible()

    // Changing the reminder time clears the error banner.
    await page.getByLabelText('Reminder time').fill('10:00')
    await expect
      .element(page.getByText('Desktop notification permission denied.'))
      .not.toBeInTheDocument()
  } finally {
    localStorage.removeItem('rem-daily-reminder')
    localStorage.removeItem('rem-daily-reminder-last-sent')
  }
})

test('shows one-click Reconnect with Apple banner instead of green trial copy when session expired', async () => {
  const storage = freshStorage()
  const syncClient = makeMockSyncClient({
    mode: 'cloud',
    signedIn: true,
    activity: 'error',
    needsReauth: true,
    serverUrl: 'https://rem-sync.shettyh.fyi',
    accountId: 'usr_apple_1',
    email: 'user@privaterelay.appleid.com',
    provider: 'apple',
    lastSyncedAt: Date.now() - 8 * 3_600_000,
    lastError: 'Your cloud session expired. Sign in again to reconnect.',
    entitlement: {
      state: 'trialing',
      syncEnabled: true,
      provider: 'trial',
      plan: 'trial_30d',
      expiresAt: Date.now() + 27 * 86_400_000,
      cancelAtPeriodEnd: false,
      canStartTrial: false,
      trialDays: 30,
      priceDisplay: '$5/year',
      canSubscribePolar: true,
      canManageBilling: false,
    },
  })

  await renderSettings(storage, syncClient)

  await expect.element(page.getByText('Sign in required')).toBeVisible()
  await expect.element(page.getByText('Session expired')).toBeVisible()
  await expect.element(page.getByText('Free trial active')).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: 'Sync now' })).not.toBeInTheDocument()

  const reconnectBtn = page.getByRole('button', { name: 'Reconnect with Apple' })
  await expect.element(reconnectBtn).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Retry' })).toBeVisible()
  await reconnectBtn.click()
  expect(syncClient.signInOAuth).toHaveBeenCalledWith('https://rem-sync.shettyh.fyi', 'apple')
})

test('recovers an expired session via Retry without OAuth and surfaces errors on failure', async () => {
  const storage = freshStorage()
  const recoverableClient = makeMockSyncClient(
    {
      mode: 'cloud',
      signedIn: true,
      activity: 'error',
      needsReauth: true,
      serverUrl: 'https://rem-sync.shettyh.fyi',
      accountId: 'usr_google_1',
      email: 'alice@example.com',
      provider: 'google',
      lastError: 'Your cloud session expired. Sign in again to reconnect.',
      entitlement: makeEntitlement({
        state: 'active',
        syncEnabled: true,
        provider: 'polar',
        canStartTrial: false,
        canManageBilling: true,
      }),
    },
    {
      refreshAccount: vi.fn(async () => {
        const next: SyncStatus = {
          ...recoverableClient.current,
          needsReauth: false,
          activity: 'idle',
          lastError: null,
        }
        recoverableClient.current = next
        return next
      }),
    },
  )

  await renderSettings(storage, recoverableClient)

  await expect.element(page.getByText('Session expired')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Reconnect with Google' })).toBeVisible()
  const retryBtn = page.getByRole('button', { name: 'Retry' })
  await expect.element(retryBtn).toBeVisible()

  await retryBtn.click()
  expect(recoverableClient.refreshAccount).toHaveBeenCalledTimes(1)
  expect(recoverableClient.syncNow).toHaveBeenCalledTimes(1)
  expect(recoverableClient.signInOAuth).not.toHaveBeenCalled()
  await expect.element(page.getByText('Session restored. Collection is up to date.')).toBeVisible()
  await expect.element(page.getByText('Session expired')).not.toBeInTheDocument()
  await expect.element(page.getByRole('button', { name: 'Sync now' })).toBeVisible()

  // When Retry fails, the error is shown cleanly without leaving the reauth banner.
  const storage2 = freshStorage()
  const failingClient = makeMockSyncClient(
    {
      mode: 'cloud',
      signedIn: true,
      activity: 'error',
      needsReauth: true,
      serverUrl: 'https://rem-sync.shettyh.fyi',
      accountId: 'usr_apple_2',
      email: 'user@privaterelay.appleid.com',
      provider: 'apple',
      lastError: 'Your cloud session expired. Sign in again to reconnect.',
      entitlement: makeEntitlement({
        state: 'active',
        syncEnabled: true,
        provider: 'apple',
        canStartTrial: false,
      }),
    },
    {
      refreshAccount: vi.fn(async () => {
        throw new Error('Could not reach sync server.')
      }),
    },
  )

  await renderSettings(storage2, failingClient)

  await expect.element(page.getByText('Session expired')).toBeVisible()
  await page.getByRole('button', { name: 'Retry' }).click()
  expect(failingClient.refreshAccount).toHaveBeenCalledTimes(1)
  expect(failingClient.syncNow).not.toHaveBeenCalled()
  expect(failingClient.signInOAuth).not.toHaveBeenCalled()
  await expect.element(page.getByText('Could not reach sync server.')).toBeVisible()
  await expect.element(page.getByRole('button', { name: 'Reconnect with Apple' })).toBeVisible()
})
