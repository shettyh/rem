import { afterEach, describe, expect, it, vi } from 'vitest'
import { defaultUpdaterClient, TauriUpdaterClient, type DownloadProgress } from './UpdaterClient'

const mockCheck = vi.fn()

vi.mock('@tauri-apps/plugin-updater', () => ({
  check: (...args: unknown[]) => mockCheck(...args),
}))

describe('UpdaterClient', () => {
  const originalUserAgent = navigator.userAgent

  afterEach(() => {
    mockCheck.mockReset()
    Object.defineProperty(navigator, 'userAgent', {
      value: originalUserAgent,
      configurable: true,
    })
  })

  it('provides safe no-op fallbacks on UnsupportedUpdaterClient outside Tauri', async () => {
    expect(defaultUpdaterClient.supported).toBe(false)
    expect(await defaultUpdaterClient.check()).toBeNull()
    await expect(defaultUpdaterClient.relaunch()).resolves.toBeUndefined()
    expect((await defaultUpdaterClient.getCliStatus()).supported).toBe(false)
    expect((await defaultUpdaterClient.installCli()).supported).toBe(false)
    expect((await defaultUpdaterClient.getSkillsStatus?.())?.supported).toBe(false)
    expect((await defaultUpdaterClient.installSkills?.())?.supported).toBe(false)
  })

  it('delegates CLI, skills, and relaunch commands through invoke', async () => {
    const invokeSpy = vi.fn(async (cmd: string) => ({ cmd }))
    const client = new TauriUpdaterClient(invokeSpy as never)

    await client.relaunch()
    await client.getCliStatus()
    await client.installCli()
    await client.getSkillsStatus()
    await client.installSkills()

    expect(invokeSpy.mock.calls.map((c) => c[0])).toEqual([
      'app_relaunch',
      'cli_status',
      'cli_install',
      'skills_status',
      'skills_install',
    ])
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
        cb({ event: 'Progress', data: { chunkLength: 60 } })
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
      { downloaded: 100, total: 100 },
      { downloaded: 100, total: 100 },
    ])
    expect(await handle!.finishInstall?.()).toBe(false)
    // close() swallows backend errors cleanly
    await expect(handle!.close?.()).resolves.toBeUndefined()
  })

  it('defers install() until finishInstall() on Windows and handles unknown contentLength', async () => {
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
    // Second call is idempotent
    expect(await handle!.finishInstall?.()).toBe(false)

    // No update available returns null
    mockCheck.mockResolvedValueOnce(null)
    expect(await client.check()).toBeNull()
  })
})
