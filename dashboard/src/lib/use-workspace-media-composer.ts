/**
 * Shared Preact hook for authenticated inline Markdown image & document upload
 * authoring across live Dashboard Markdown editors (`WikiTab`, `ArtifactsTab`, `TasksTab`).
 *
 * Delegates binary transport directly to `uploadAttachment` (`POST /api/v1/attachments`),
 * maintains a per-file multi-upload queue (`pending | uploading | done | error`) with
 * retry/cancel/clear controls, and inserts canonical Markdown at the cursor while
 * owning clipboard paste, drag-and-drop, file picker upload, client-side raster/SVG
 * pre-validation, and synchronous `draftKey`/`disabled` abort fences.
 */

import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type RefObject,
  type DragEvent as ReactDragEvent,
  type ClipboardEvent as ReactClipboardEvent,
  type SyntheticEvent,
} from 'react'
import { uploadAttachment, type AttachmentRef } from '../api/attachments'
import {
  DEFAULT_MAX_ATTACHMENT_BYTES,
  extractTransferFiles,
  resolveAttachmentMimeType,
} from '../components/attachments/validation'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { WORKSPACE_RASTER_MIMES, parseWorkspaceRasterMime } from './keeper-media'
import { pushShellToast } from '../shell/shell-state'

export const WORKSPACE_MEDIA_ACCEPT = WORKSPACE_RASTER_MIMES.join(',')

const WORKSPACE_DOCUMENT_EXTENSIONS = [
  '.pdf',
  '.docx',
  '.pptx',
  '.xlsx',
  '.hwp',
  '.hwpx',
  '.md',
  '.txt',
  '.csv',
] as const

const WORKSPACE_DOCUMENT_MIMES: ReadonlySet<string> = new Set([
  'application/pdf',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/x-hwp',
  'application/haansofthwp',
  'application/vnd.hancom.hwp',
  'application/vnd.hancom.hwpx',
  'text/markdown',
  'text/plain',
  'text/csv',
])

export const WORKSPACE_DOCUMENT_MEDIA_ACCEPT = [
  ...WORKSPACE_RASTER_MIMES,
  ...WORKSPACE_DOCUMENT_EXTENSIONS,
].join(',')

export type UploadQueueItemStatus = 'pending' | 'uploading' | 'done' | 'error'

export interface UploadQueueItem {
  readonly id: string
  readonly filename: string
  readonly mime: string
  readonly bytes: number
  readonly status: UploadQueueItemStatus
  readonly error?: string
  readonly attachment?: AttachmentRef
}

export interface WorkspaceMediaUploadProgress {
  readonly current: number
  readonly total: number
}

export interface UseWorkspaceMediaComposerOptions {
  readonly value: string
  readonly onChange: (nextValue: string) => void
  readonly draftKey: string
  readonly disabled?: boolean
  readonly acceptDocuments?: boolean
  readonly onUploadedAttachment?: (att: AttachmentRef, file: File) => void | Promise<void>
  readonly textareaRef?: RefObject<HTMLTextAreaElement | null>
}

export interface WorkspaceMediaComposerController {
  readonly textareaRef: RefObject<HTMLTextAreaElement | null>
  readonly fileInputRef: RefObject<HTMLInputElement | null>
  readonly dragActive: boolean
  readonly uploadProgress: WorkspaceMediaUploadProgress | null
  readonly uploadQueue: readonly UploadQueueItem[]
  readonly uploading: boolean
  readonly uploadError: string | null
  readonly syncSelection: () => void
  readonly insertSnippet: (snippet: string) => void
  readonly replaceRange: (start: number, end: number, replacement: string) => void
  readonly handleUploadFiles: (files: readonly File[]) => Promise<void>
  readonly handlePaste: (event: ReactClipboardEvent) => void
  readonly handleDragEnter: (event: ReactDragEvent) => void
  readonly handleDragOver: (event: ReactDragEvent) => void
  readonly handleDragLeave: () => void
  readonly handleDrop: (event: ReactDragEvent) => void
  readonly handleFileInputChange: (event: SyntheticEvent) => void
  readonly openFilePicker: () => void
  readonly cancelUpload: () => void
  readonly retryFailedUploads: () => Promise<void>
  readonly clearUploadQueue: () => void
  readonly reset: () => void
}

export function dataTransferHasFiles(transfer: DataTransfer | null | undefined): boolean {
  if (!transfer) return false
  if (transfer.types && Array.from(transfer.types).includes('Files')) return true
  if (transfer.files && transfer.files.length > 0) return true
  if (transfer.items) {
    for (let i = 0; i < transfer.items.length; i += 1) {
      if (transfer.items[i]?.kind === 'file') return true
    }
  }
  return false
}

function extractInlineUploadFiles(
  transfer: DataTransfer | null | undefined,
  options: { readonly imagesOnly: boolean },
): File[] {
  const all = extractTransferFiles(transfer)
  if (!options.imagesOnly) return all
  return all.filter((file) => {
    const mime = resolveAttachmentMimeType(file)
    return mime.startsWith('image/') || /\.(png|jpe?g|gif|webp|svg)$/i.test(file.name)
  })
}

export function deriveImageAltText(filename: string | null | undefined): string {
  const base = (filename ?? '').trim().replace(/^.*[\\/]/, '')
  const stem = base.replace(/\.[a-z0-9]+$/i, '')
  const cleaned = stem.replace(/[\r\n[\]]+/g, ' ').trim()
  return cleaned || 'image'
}

export function formatUploadedImageMarkdown(att: AttachmentRef, alt?: string): string {
  const label = (alt ?? deriveImageAltText(att.filename)).replace(/[\r\n[\]]+/g, ' ').trim() || 'image'
  return `![${label}](${att.url})`
}

export function formatUploadedAttachmentMarkdown(att: AttachmentRef, file: File): string {
  if (att.kind === 'image' || att.mime_type.startsWith('image/')) {
    return formatUploadedImageMarkdown(att, deriveImageAltText(file.name))
  }
  const label = (file.name || att.filename || 'attachment').replace(/[\r\n[\]]+/g, ' ').trim() || 'attachment'
  return `[${label}](${att.url})`
}

export function insertTextAtSelection(
  source: string,
  selectionStart: number,
  selectionEnd: number,
  snippet: string,
): { readonly value: string; readonly cursor: number } {
  const safeStart = Math.max(0, Math.min(selectionStart, source.length))
  const safeEnd = Math.max(safeStart, Math.min(selectionEnd, source.length))
  const value = `${source.slice(0, safeStart)}${snippet}${source.slice(safeEnd)}`
  return { value, cursor: safeStart + snippet.length }
}

function isAllowedDocumentFile(file: File, resolvedMime: string): boolean {
  const lowerName = file.name.trim().toLowerCase()
  if (WORKSPACE_DOCUMENT_MIMES.has(resolvedMime)) return true
  return WORKSPACE_DOCUMENT_EXTENSIONS.some((ext) => lowerName.endsWith(ext))
}

function validateInlineUploadFile(
  file: File,
  acceptDocuments: boolean,
): { readonly ok: true; readonly mime: string; readonly isImage: boolean } | { readonly ok: false; readonly message: string } {
  const resolved = resolveAttachmentMimeType(file)
  const lowerName = file.name.trim().toLowerCase()
  if (resolved === 'image/svg+xml' || lowerName.endsWith('.svg')) {
    return {
      ok: false,
      message: 'SVG 이미지는 보안상 업로드할 수 없습니다. PNG, JPEG, GIF, WebP 또는 mermaid 코드 블록을 사용하세요.',
    }
  }
  if (
    resolved === 'text/html'
    || resolved === 'application/javascript'
    || resolved === 'text/javascript'
    || lowerName.endsWith('.html')
    || lowerName.endsWith('.htm')
    || lowerName.endsWith('.js')
  ) {
    return {
      ok: false,
      message: `보안상 업로드할 수 없는 파일 형식입니다: ${file.name || resolved}`,
    }
  }
  const rasterMime = parseWorkspaceRasterMime(resolved)
  const allowedDoc = acceptDocuments && isAllowedDocumentFile(file, resolved)
  if (!rasterMime && !allowedDoc) {
    return {
      ok: false,
      message: acceptDocuments
        ? `지원하지 않는 파일 형식입니다: ${resolved || file.name || '알 수 없음'} (이미지 및 PDF/DOCX/PPTX/XLSX/HWP/MD/TXT만 허용)`
        : `지원하지 않는 이미지 형식입니다: ${resolved || file.name || '알 수 없음'} (PNG, JPEG, GIF, WebP만 허용)`,
    }
  }
  if (file.size <= 0) {
    return { ok: false, message: `빈 파일은 업로드할 수 없습니다: ${file.name || '파일'}` }
  }
  if (file.size > DEFAULT_MAX_ATTACHMENT_BYTES) {
    const limitMb = Math.round(DEFAULT_MAX_ATTACHMENT_BYTES / (1024 * 1024))
    return { ok: false, message: `파일 크기 초과 (최대 ${limitMb}MB): ${file.name}` }
  }
  return {
    ok: true,
    mime: rasterMime ?? (resolved || 'application/octet-stream'),
    isImage: rasterMime !== null,
  }
}

export function useWorkspaceMediaComposer({
  value,
  onChange,
  draftKey,
  disabled = false,
  acceptDocuments = false,
  onUploadedAttachment,
  textareaRef: externalTextareaRef,
}: UseWorkspaceMediaComposerOptions): WorkspaceMediaComposerController {
  const internalTextareaRef = useRef<HTMLTextAreaElement>(null)
  const textareaRef = externalTextareaRef ?? internalTextareaRef
  const fileInputRef = useRef<HTMLInputElement>(null)

  const [dragActive, setDragActive] = useState(false)
  const [uploadProgress, setUploadProgress] = useState<WorkspaceMediaUploadProgress | null>(null)
  const [uploadQueue, setUploadQueue] = useState<readonly UploadQueueItem[]>([])
  const [uploadError, setUploadError] = useState<string | null>(null)

  const mountedRef = useRef(true)
  const uploadAbortRef = useRef<AbortController | null>(null)
  const uploadingRef = useRef(false)
  const dragDepthRef = useRef(0)
  const queueSeqRef = useRef(0)
  const failedFilesRef = useRef<Map<string, File>>(new Map())
  const selectionRef = useRef<{ start: number; end: number }>({
    start: value.length,
    end: value.length,
  })
  const pendingCursorRef = useRef<number | null>(null)

  const valueRef = useRef(value)
  valueRef.current = value
  const onChangeRef = useRef(onChange)
  onChangeRef.current = onChange
  const disabledRef = useRef(disabled)
  disabledRef.current = disabled
  const acceptDocumentsRef = useRef(acceptDocuments)
  acceptDocumentsRef.current = acceptDocuments
  const onUploadedAttachmentRef = useRef(onUploadedAttachment)
  onUploadedAttachmentRef.current = onUploadedAttachment
  const draftKeyRef = useRef(draftKey)
  draftKeyRef.current = draftKey
  const prevDraftKeyRef = useRef(draftKey)

  const reset = useCallback(() => {
    uploadAbortRef.current?.abort()
    uploadAbortRef.current = null
    uploadingRef.current = false
    dragDepthRef.current = 0
    pendingCursorRef.current = null
    failedFilesRef.current.clear()
    if (mountedRef.current) {
      setDragActive(false)
      setUploadProgress(null)
      setUploadQueue([])
      setUploadError(null)
    }
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      uploadAbortRef.current?.abort()
      uploadAbortRef.current = null
      uploadingRef.current = false
    }
  }, [])

  // Abort and clear upload state synchronously on DOM commit whenever the edited draft target changes.
  useLayoutEffect(() => {
    if (prevDraftKeyRef.current === draftKey) return
    prevDraftKeyRef.current = draftKey
    reset()
    selectionRef.current = { start: valueRef.current.length, end: valueRef.current.length }
  }, [draftKey, reset])

  // Abort in-flight uploads synchronously if editing permissions become disabled.
  useLayoutEffect(() => {
    if (disabled && uploadingRef.current) {
      reset()
    }
  }, [disabled, reset])

  useLayoutEffect(() => {
    const pos = pendingCursorRef.current
    if (pos === null) return
    pendingCursorRef.current = null
    const target = textareaRef.current
    if (target && mountedRef.current) {
      target.focus()
      target.setSelectionRange(pos, pos)
      selectionRef.current = { start: pos, end: pos }
    }
  }, [value, textareaRef])

  const syncSelection = useCallback(() => {
    const el = textareaRef.current
    if (!el) return
    selectionRef.current = {
      start: el.selectionStart ?? el.value.length,
      end: el.selectionEnd ?? el.value.length,
    }
  }, [textareaRef])

  const insertSnippet = useCallback((snippet: string) => {
    const el = textareaRef.current
    const currentText = valueRef.current
    // The textarea knows where the caret is while it has focus, except between an
    // insert and the render that shows it: until then the textarea still holds the
    // text and caret from before, and the place that insert left is the one to use.
    const caretInTextarea = el && typeof document !== 'undefined' && document.activeElement === el
      && pendingCursorRef.current === null
    const start = caretInTextarea
      ? (el.selectionStart ?? currentText.length)
      : Math.min(selectionRef.current.start, currentText.length)
    const end = caretInTextarea
      ? (el.selectionEnd ?? currentText.length)
      : Math.min(selectionRef.current.end, currentText.length)
    const { value: nextText, cursor: nextCursor } = insertTextAtSelection(currentText, start, end, snippet)
    valueRef.current = nextText
    selectionRef.current = { start: nextCursor, end: nextCursor }
    pendingCursorRef.current = nextCursor
    onChangeRef.current(nextText)
  }, [textareaRef])

  const replaceRange = useCallback((start: number, end: number, replacement: string) => {
    const currentText = valueRef.current
    const safeStart = Math.max(0, Math.min(start, currentText.length))
    const safeEnd = Math.max(safeStart, Math.min(end, currentText.length))
    const { value: nextText, cursor: nextCursor } = insertTextAtSelection(
      currentText,
      safeStart,
      safeEnd,
      replacement,
    )
    valueRef.current = nextText
    selectionRef.current = { start: nextCursor, end: nextCursor }
    pendingCursorRef.current = nextCursor
    onChangeRef.current(nextText)
  }, [])

  const updateQueueItem = useCallback((id: string, patch: Partial<UploadQueueItem>) => {
    if (!mountedRef.current) return
    setUploadQueue((prev) => prev.map((item) => (item.id === id ? { ...item, ...patch } : item)))
  }, [])

  const handleUploadFiles = useCallback(async (files: readonly File[]) => {
    if (disabledRef.current || files.length === 0) return
    if (uploadingRef.current) {
      pushShellToast('업로드가 진행 중입니다. 완료 후 다시 시도하세요.', 'info')
      return
    }
    const startEpoch = currentSessionEpoch()
    const startDraftKey = draftKeyRef.current
    const ctrl = new AbortController()
    uploadAbortRef.current = ctrl
    uploadingRef.current = true
    setUploadError(null)

    const queuedEntries = files.map((file) => {
      const id = `uq-${++queueSeqRef.current}`
      const item: UploadQueueItem = {
        id,
        filename: file.name || 'file',
        mime: resolveAttachmentMimeType(file) || 'application/octet-stream',
        bytes: file.size,
        status: 'pending',
      }
      return { id, file, item }
    })
    setUploadQueue(queuedEntries.map((e) => e.item))

    let uploadedCount = 0
    try {
      for (let i = 0; i < queuedEntries.length; i += 1) {
        if (
          ctrl.signal.aborted
          || !mountedRef.current
          || !isEpochCurrent(startEpoch)
          || draftKeyRef.current !== startDraftKey
        ) {
          break
        }
        setUploadProgress({ current: i + 1, total: queuedEntries.length })
        const entry = queuedEntries[i]!
        const validated = validateInlineUploadFile(entry.file, acceptDocumentsRef.current)
        if (!validated.ok) {
          updateQueueItem(entry.id, { status: 'error', error: validated.message })
          setUploadError(validated.message)
          pushShellToast(validated.message, 'error')
          continue
        }
        updateQueueItem(entry.id, { status: 'uploading', mime: validated.mime })
        const res = await uploadAttachment(entry.file, {
          mimeType: validated.mime,
          filename: entry.file.name,
          signal: ctrl.signal,
        })
        if (
          ctrl.signal.aborted
          || !mountedRef.current
          || !isEpochCurrent(startEpoch)
          || draftKeyRef.current !== startDraftKey
        ) {
          break
        }
        if (res.ok) {
          failedFilesRef.current.delete(entry.id)
          updateQueueItem(entry.id, { status: 'done', attachment: res.value })
          if (onUploadedAttachmentRef.current) {
            await onUploadedAttachmentRef.current(res.value, entry.file)
          } else {
            const prefix = uploadedCount > 0 ? '\n' : ''
            const markdown = `${prefix}${
              validated.isImage
                ? formatUploadedImageMarkdown(res.value, deriveImageAltText(entry.file.name))
                : formatUploadedAttachmentMarkdown(res.value, entry.file)
            }`
            insertSnippet(markdown)
          }
          uploadedCount += 1
        } else {
          if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') break
          failedFilesRef.current.set(entry.id, entry.file)
          updateQueueItem(entry.id, { status: 'error', error: res.error.message })
          setUploadError(res.error.message)
          pushShellToast(res.error.message, 'error')
        }
      }
    } finally {
      if (uploadAbortRef.current === ctrl) {
        uploadAbortRef.current = null
        uploadingRef.current = false
        if (mountedRef.current) {
          setUploadProgress(null)
        }
      }
      if (
        uploadedCount > 0
        && mountedRef.current
        && !ctrl.signal.aborted
        && isEpochCurrent(startEpoch)
        && draftKeyRef.current === startDraftKey
      ) {
        pushShellToast(
          uploadedCount === 1
            ? (acceptDocumentsRef.current ? '파일을 업로드해 본문에 삽입했습니다.' : '이미지를 업로드해 본문에 삽입했습니다.')
            : (acceptDocumentsRef.current ? `파일 ${uploadedCount}개를 업로드해 본문에 삽입했습니다.` : `이미지 ${uploadedCount}개를 업로드해 본문에 삽입했습니다.`),
          'success',
        )
      }
    }
  }, [insertSnippet, updateQueueItem])

  const retryFailedUploads = useCallback(async () => {
    const files = Array.from(failedFilesRef.current.values())
    if (files.length === 0) return
    failedFilesRef.current.clear()
    await handleUploadFiles(files)
  }, [handleUploadFiles])

  const clearUploadQueue = useCallback(() => {
    if (uploadingRef.current) return
    failedFilesRef.current.clear()
    setUploadQueue([])
    setUploadError(null)
  }, [])

  const handlePaste = useCallback((event: ReactClipboardEvent) => {
    if (disabledRef.current) return
    const files = extractInlineUploadFiles(event.clipboardData, { imagesOnly: !acceptDocumentsRef.current })
    if (files.length === 0) return
    event.preventDefault()
    void handleUploadFiles(files)
  }, [handleUploadFiles])

  const handleDragEnter = useCallback((event: ReactDragEvent) => {
    if (disabledRef.current || !dataTransferHasFiles(event.dataTransfer)) return
    event.preventDefault()
    dragDepthRef.current += 1
    setDragActive(true)
  }, [])

  const handleDragOver = useCallback((event: ReactDragEvent) => {
    if (disabledRef.current || !dataTransferHasFiles(event.dataTransfer)) return
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy'
    setDragActive(true)
  }, [])

  const handleDragLeave = useCallback(() => {
    if (dragDepthRef.current > 0) {
      dragDepthRef.current -= 1
      if (dragDepthRef.current === 0) setDragActive(false)
    }
  }, [])

  const handleDrop = useCallback((event: ReactDragEvent) => {
    dragDepthRef.current = 0
    setDragActive(false)
    if (disabledRef.current) return
    const files = extractInlineUploadFiles(event.dataTransfer, { imagesOnly: false })
    if (files.length === 0) return
    event.preventDefault()
    void handleUploadFiles(files)
  }, [handleUploadFiles])

  const handleFileInputChange = useCallback((event: SyntheticEvent) => {
    const input = event.target as HTMLInputElement
    const picked = input.files ? Array.from(input.files) : []
    input.value = ''
    if (picked.length > 0) void handleUploadFiles(picked)
  }, [handleUploadFiles])

  const openFilePicker = useCallback(() => {
    if (disabledRef.current || uploadingRef.current) return
    fileInputRef.current?.click()
  }, [])

  const cancelUpload = useCallback(() => {
    uploadAbortRef.current?.abort()
  }, [])

  return {
    textareaRef,
    fileInputRef,
    dragActive,
    uploadProgress,
    uploadQueue,
    uploading: uploadProgress !== null,
    uploadError,
    syncSelection,
    insertSnippet,
    replaceRange,
    handleUploadFiles,
    handlePaste,
    handleDragEnter,
    handleDragOver,
    handleDragLeave,
    handleDrop,
    handleFileInputChange,
    openFilePicker,
    cancelUpload,
    retryFailedUploads,
    clearUploadQueue,
    reset,
  }
}
