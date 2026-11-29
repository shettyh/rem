import { invoke, isTauri } from '@tauri-apps/api/core'
import { listen } from '@tauri-apps/api/event'
import type { ApkgImportPreview, ApkgImportResult } from '../domain/models'

export const OPEN_APKG_EVENT = 'rem://open-apkg'

export interface OpenedApkgFile {
  id: string
  fileName: string
}

export interface FileOpenClient {
  readonly supported: boolean
  /** Signal frontend readiness and fetch any cold-start OS-opened `.apkg`/`.colpkg` files. */
  markReady(): Promise<OpenedApkgFile[]>
  /** Subscribe to warm-start OS file-open events. Returns an unsubscribe handle. */
  subscribeOpened(listener: (file: OpenedApkgFile) => void): Promise<() => void> | (() => void)
  previewOpenedApkg(id: string, now?: number): Promise<ApkgImportPreview>
  importOpenedApkg(id: string, now?: number): Promise<ApkgImportResult>
  dismissOpenedApkg(id: string): Promise<void>
}

export class TauriFileOpenClient implements FileOpenClient {
  readonly supported = true

  markReady(): Promise<OpenedApkgFile[]> {
    return invoke<OpenedApkgFile[]>('file_open_ready')
  }

  async subscribeOpened(listener: (file: OpenedApkgFile) => void): Promise<() => void> {
    const unlisten = await listen<OpenedApkgFile>(OPEN_APKG_EVENT, (event) => {
      listener(event.payload)
    })
    return unlisten
  }

  previewOpenedApkg(id: string, now = Date.now()): Promise<ApkgImportPreview> {
    return invoke<ApkgImportPreview>('file_open_preview_apkg', { id, now })
  }

  importOpenedApkg(id: string, now = Date.now()): Promise<ApkgImportResult> {
    return invoke<ApkgImportResult>('file_open_import_apkg', { id, now })
  }

  dismissOpenedApkg(id: string): Promise<void> {
    return invoke<void>('file_open_dismiss', { id })
  }
}

export class UnsupportedFileOpenClient implements FileOpenClient {
  readonly supported = false

  async markReady(): Promise<OpenedApkgFile[]> {
    return []
  }

  subscribeOpened(): () => void {
    return () => {}
  }

  async previewOpenedApkg(): Promise<ApkgImportPreview> {
    throw new Error('OS file-open handoff is only available in the desktop app.')
  }

  async importOpenedApkg(): Promise<ApkgImportResult> {
    throw new Error('OS file-open handoff is only available in the desktop app.')
  }

  async dismissOpenedApkg(): Promise<void> {}
}

export const defaultFileOpenClient: FileOpenClient = isTauri()
  ? new TauriFileOpenClient()
  : new UnsupportedFileOpenClient()
