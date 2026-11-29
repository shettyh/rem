import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import type { ApkgImportPreview } from '../domain/models'
import { formatApkgImportSummary } from '../features/decks/useDeckImport'
import {
  defaultFileOpenClient,
  type FileOpenClient,
  type OpenedApkgFile,
} from './FileOpenClient'
import { useStorage } from './StorageContext'

export type ActiveOpenedApkg =
  | { file: OpenedApkgFile; status: 'loading' }
  | { file: OpenedApkgFile; status: 'preview'; preview: ApkgImportPreview }
  | { file: OpenedApkgFile; status: 'importing'; preview: ApkgImportPreview }
  | { file: OpenedApkgFile; status: 'error'; error: string }

export interface FileOpenContextValue {
  supported: boolean
  active: ActiveOpenedApkg | null
  notice: string | null
  confirmImport: () => Promise<void>
  dismissActive: () => Promise<void>
  clearNotice: () => void
}

const FileOpenContext = createContext<FileOpenContextValue | null>(null)

function formatOpenError(err: unknown, fallback: string): string {
  if (err instanceof Error && err.message.trim()) return err.message
  if (typeof err === 'string' && err.trim()) return err
  return fallback
}

export function FileOpenProvider({
  children,
  client = defaultFileOpenClient,
}: {
  children: ReactNode
  client?: FileOpenClient
}) {
  const storage = useStorage()
  const [queue, setQueue] = useState<OpenedApkgFile[]>([])
  const [active, setActive] = useState<ActiveOpenedApkg | null>(null)
  const [notice, setNotice] = useState<string | null>(null)

  const seenIdsRef = useRef<Set<string>>(new Set())
  const activeRef = useRef<ActiveOpenedApkg | null>(null)
  const mountedRef = useRef(true)
  const busyRef = useRef(false)

  activeRef.current = active

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const enqueueFiles = useCallback((files: OpenedApkgFile[]) => {
    const fresh: OpenedApkgFile[] = []
    for (const file of files) {
      if (!file.id || seenIdsRef.current.has(file.id)) continue
      seenIdsRef.current.add(file.id)
      fresh.push(file)
    }
    if (fresh.length === 0) return
    setQueue((prev) => [...prev, ...fresh])
  }, [])

  // Subscribe to warm-start events first, then signal readiness to receive any cold-start files.
  useEffect(() => {
    if (!client.supported) return
    let cancelled = false
    let unlisten: (() => void) | null = null

    async function connect() {
      try {
        const stop = await client.subscribeOpened((file) => {
          if (!cancelled) enqueueFiles([file])
        })
        if (cancelled) {
          stop()
          return
        }
        unlisten = stop
        const pending = await client.markReady()
        if (!cancelled && pending.length > 0) {
          enqueueFiles(pending)
        }
      } catch {
        // Non-fatal: desktop OS handoff stays inactive if IPC is unavailable.
      }
    }

    void connect()
    return () => {
      cancelled = true
      unlisten?.()
    }
  }, [client, enqueueFiles])

  const headId = queue[0]?.id ?? null
  const headFileName = queue[0]?.fileName ?? null

  // Drive preview for the head of the queue; only re-runs when queue[0] changes.
  useEffect(() => {
    if (!client.supported || !headId || !headFileName) {
      setActive(null)
      return
    }
    const head: OpenedApkgFile = { id: headId, fileName: headFileName }
    let cancelled = false
    setActive({ file: head, status: 'loading' })

    void client
      .previewOpenedApkg(head.id)
      .then((preview) => {
        if (cancelled || !mountedRef.current) return
        if (preview.totalCards === 0 && preview.added.length === 0 && preview.replaced.length === 0) {
          const detail = preview.warnings.length > 0 ? ` (${preview.warnings[0]})` : ''
          setActive({
            file: head,
            status: 'error',
            error: `No importable cards were found in ${head.fileName}.${detail}`,
          })
          return
        }
        setActive({ file: head, status: 'preview', preview })
      })
      .catch((err) => {
        if (cancelled || !mountedRef.current) return
        setActive({
          file: head,
          status: 'error',
          error: formatOpenError(err, `Could not read ${head.fileName}.`),
        })
      })

    return () => {
      cancelled = true
    }
  }, [client, headId, headFileName])

  const finishCurrent = useCallback((id: string) => {
    if (activeRef.current?.file.id === id) {
      activeRef.current = null
    }
    setQueue((prev) => prev.filter((item) => item.id !== id))
    setActive((prev) => (prev?.file.id === id ? null : prev))
  }, [])

  const confirmImport = useCallback(async () => {
    const current = activeRef.current
    if (!current || current.status !== 'preview' || busyRef.current) return
    busyRef.current = true
    const importingState: ActiveOpenedApkg = {
      file: current.file,
      status: 'importing',
      preview: current.preview,
    }
    activeRef.current = importingState
    setActive(importingState)
    try {
      const result = await client.importOpenedApkg(current.file.id)
      storage.notifyExternalChange?.()
      if (!mountedRef.current) return
      setNotice(formatApkgImportSummary(result))
      finishCurrent(current.file.id)
    } catch (err) {
      if (!mountedRef.current) return
      setActive((prev) =>
        prev?.file.id === current.file.id
          ? {
              file: current.file,
              status: 'error',
              error: formatOpenError(err, `Could not import ${current.file.fileName}.`),
            }
          : prev,
      )
    } finally {
      busyRef.current = false
    }
  }, [client, finishCurrent, storage])

  const dismissActive = useCallback(async () => {
    const current = activeRef.current
    if (!current || current.status === 'importing' || busyRef.current) return
    finishCurrent(current.file.id)
    try {
      await client.dismissOpenedApkg(current.file.id)
    } catch {
      // Best-effort cleanup of the native handle.
    }
  }, [client, finishCurrent])

  const clearNotice = useCallback(() => {
    setNotice(null)
  }, [])

  const value = useMemo<FileOpenContextValue>(
    () => ({
      supported: client.supported,
      active,
      notice,
      confirmImport,
      dismissActive,
      clearNotice,
    }),
    [active, clearNotice, client.supported, confirmImport, dismissActive, notice],
  )

  return <FileOpenContext.Provider value={value}>{children}</FileOpenContext.Provider>
}

export function useFileOpenOptional(): FileOpenContextValue | null {
  return useContext(FileOpenContext)
}
