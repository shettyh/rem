import { afterEach, describe, expect, it, vi } from 'vitest'
import { TauriUpdaterClient, type DownloadProgress } from './UpdaterClient'

const mockCheck = vi.fn()

vi.mock('@tauri-apps/plugin-updater', () => ({
  check: (...args: unknown[]) => mockCheck(...args),
}))

describe('TauriUpdaterClient', () => {
  const originalUserAgentDescriptor = Object.getOwnPropertyDescriptor(navigator, 'userAgent')

  afterEach(() => {
    mockCheck.mockReset()
    if (originalUserAgentDescriptor) {
      Object.defineProperty(navigator, 'userAgent', originalUserAgentDescriptor)
    } else {
      delete (navigator as { userAgent?: string }).userAgent
    }
  })

  it('tracks download progress and uses downloadAndInstall on macOS/Linux', async () => {
    Object.defineProperty(navigator, 'userAgent', {
      value: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      configurable: true,
    })

    const fakeUpdate = {
      version: '1.5.0',
      date: '2026-12-06',
      body: 'Release notes',
      downloadAndInstall: vi.fn(async (cb: (ev: unknown) => void) => {
        cb({ event: 'Started', data: { contentLength: 100 } })
        cb({ event: 'Progress', data: { chunkLength: 40 } })
        cb({ event: 'Progress', data: { chunkLength: 50 } })
        cb({ event: 'Finished' })
      }),
      download: vi.fn(),
      install: vi.fn(),
      close: vi.fn(async () => {
        throw new Error('already closed')
      }),
    }
    mockCheck.mockResolvedValueOnce(fakeUpdate)

    const client = new TauriUpdaterClient(vi.fn() as never)
    const handle = await client.check()
    expect(handle?.info).toEqual({ version: '1.5.0', date: '2026-12-06', body: 'Release notes' })

    const events: DownloadProgress[] = []
    await handle!.downloadAndInstall((p) => events.push(p))
    expect(fakeUpdate.downloadAndInstall).toHaveBeenCalledTimes(1)
    expect(fakeUpdate.download).not.toHaveBeenCalled()
    expect(events).toEqual([
      { downloaded: 0, total: 100 },
      { downloaded: 40, total: 100 },
      { downloaded: 90, total: 100 },
      { downloaded: 100, total: 100 },
    ])
    expect(await handle!.finishInstall?.()).toBe(false)
    expect(fakeUpdate.install).not.toHaveBeenCalled()
    // close() swallows backend errors cleanly
    await expect(handle!.close?.()).resolves.toBeUndefined()
  })

  it('defers install() until finishInstall() on Windows, handles unknown contentLength, and guards download failures', async () => {
    Object.defineProperty(navigator, 'userAgent', {
      value: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)',
      configurable: true,
    })

    const fakeUpdate = {
      version: '1.5.0',
      downloadAndInstall: vi.fn(),
      download: vi.fn(async (cb: (ev: unknown) => void) => {
        cb({ event: 'Started', data: {} })
        cb({ event: 'Progress', data: { chunkLength: 25 } })
        cb({ event: 'Finished' })
      }),
      install: vi.fn(async () => {}),
      close: vi.fn(async () => {}),
    }
    mockCheck.mockResolvedValueOnce(fakeUpdate)

    const client = new TauriUpdaterClient(vi.fn() as never)
    const handle = await client.check()
    expect(handle).not.toBeNull()

    // Calling finishInstall() before downloadAndInstall() is a no-op
    expect(await handle!.finishInstall?.()).toBe(false)
    expect(fakeUpdate.install).not.toHaveBeenCalled()

    const events: DownloadProgress[] = []
    await handle!.downloadAndInstall((p) => events.push(p))
    expect(fakeUpdate.download).toHaveBeenCalledTimes(1)
    expect(fakeUpdate.downloadAndInstall).not.toHaveBeenCalled()
    expect(events).toEqual([
      { downloaded: 0, total: null },
      { downloaded: 25, total: null },
      { downloaded: 25, total: null },
    ])

    expect(await handle!.finishInstall?.()).toBe(true)
    expect(fakeUpdate.install).toHaveBeenCalledWith({ restartAfterInstall: true })
    // Second call is idempotent and does not invoke install() again
    expect(await handle!.finishInstall?.()).toBe(false)
    expect(fakeUpdate.install).toHaveBeenCalledTimes(1)

    // A rejected update.download() must leave downloadedOnWindows = false
    const failingUpdate = {
      version: '1.5.1',
      downloadAndInstall: vi.fn(),
      download: vi.fn(async () => {
        throw new Error('download interrupted')
      }),
      install: vi.fn(async () => {}),
      close: vi.fn(async () => {}),
    }
    mockCheck.mockResolvedValueOnce(failingUpdate)
    const failingHandle = await client.check()
    await expect(failingHandle!.downloadAndInstall()).rejects.toThrow('download interrupted')
    expect(await failingHandle!.finishInstall?.()).toBe(false)
    expect(failingUpdate.install).not.toHaveBeenCalled()

    // No update available returns null
    mockCheck.mockResolvedValueOnce(null)
    expect(await client.check()).toBeNull()
  })
})
