/**
 * Shared Upload-First `<AttachmentComposer>` used by both Keeper Chat and Board.
 *
 * - File picker (`ATTACHMENT_INPUT_ACCEPT`: images, 9-format PDF/HWP/Office documents,
 *   text files, audio/MIDI, and video), clipboard paste (`onPaste`), and drag-and-drop (`onDrop`
 *   with visual drag-over highlight).
 * - Immediate upload to `POST /api/v1/attachments` with upload progress, retry on error,
 *   and thumbnail preview chip tray (`<img>` or format badge + dimensions + filename + size + remove `×`).
 */

import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import {
  type ReactNode,
  useCallback,
  useEffect,
  useRef,
  useState,
  type ClipboardEvent as ReactClipboardEvent,
  type DragEvent as ReactDragEvent,
  type SyntheticEvent,
} from 'react'
import {
  uploadAttachment,
  type AttachmentKind,
  type AttachmentRef,
} from '../../api/attachments'
import { resolveWorkspaceUrl } from '../../core/auth'
import { randomUuid } from '../../lib/uuid'
import {
  ATTACHMENT_INPUT_ACCEPT,
  MAX_COMPOSER_ATTACHMENTS,
  audioFormatBadge,
  classifyAttachmentKind,
  createLocalPreviewUrl,
  documentFormatBadge,
  extractTransferFiles,
  formatAttachmentBytes,
  readImageDimensions,
  resolveAttachmentMimeType,
  revokeLocalPreviewUrl,
  validateAttachmentFile,
  videoFormatBadge,
} from './validation'

export interface ComposerAttachmentItem {
  readonly localId: string
  /** Null for a file that this page did not pick: the server has it already. */
  readonly file: File | null
  readonly filename: string
  readonly mimeType: string
  readonly kind: AttachmentKind
  readonly bytes: AttachmentRef['bytes']
  readonly width: number | null
  readonly height: number | null
  readonly previewUrl: string | null
  readonly status: 'uploading' | 'ready' | 'error'
  readonly progress: number
  readonly error: string | null
  readonly ref: AttachmentRef | null
}

type PickedAttachmentItem = ComposerAttachmentItem & { readonly file: File }

const isPicked = (item: ComposerAttachmentItem): item is PickedAttachmentItem => item.file !== null

/** A file of a message that comes back from the server. */
export function uploadedItem(ref: AttachmentRef): ComposerAttachmentItem {
  return {
    localId: randomUuid(),
    file: null,
    filename: ref.filename ?? ref.attachment_id,
    mimeType: ref.mime_type,
    kind: ref.kind,
    bytes: ref.bytes,
    width: ref.width ?? null,
    height: ref.height ?? null,
    previewUrl: ref.kind === 'image' ? resolveWorkspaceUrl(ref.url) : null,
    status: 'ready',
    progress: 100,
    error: null,
    ref,
  }
}

export function readyAttachmentsOf(items: readonly ComposerAttachmentItem[]): readonly AttachmentRef[] {
  const out: AttachmentRef[] = []
  for (const item of items) {
    if (item.status === 'ready' && item.ref) out.push(item.ref)
  }
  return out
}

export function hasUploadingAttachments(items: readonly ComposerAttachmentItem[]): boolean {
  return items.some((item) => item.status === 'uploading')
}

function uploadFailed(item: ComposerAttachmentItem): boolean {
  return item.status === 'error'
}

export function hasFailedAttachments(items: readonly ComposerAttachmentItem[]): boolean {
  return items.some(uploadFailed)
}

/** Buttons and keyboard submission wait on the same live files. */
export function attachmentsBlockSend(items: readonly ComposerAttachmentItem[]): boolean {
  return hasUploadingAttachments(items) || hasFailedAttachments(items)
}

export function revokeComposerPreviews(items: readonly ComposerAttachmentItem[]): void {
  for (const item of items) {
    revokeLocalPreviewUrl(item.previewUrl)
  }
}

export interface AttachmentComposerProps {
  readonly items: readonly ComposerAttachmentItem[]
  /** One user action can add several files. Progress, retries and completion
   * change those files without starting another draft. */
  readonly onFilesAdded?: () => void
  readonly onChange: (updater: (prev: readonly ComposerAttachmentItem[]) => readonly ComposerAttachmentItem[]) => void
  readonly disabled?: boolean
  readonly maxItems?: number
  readonly accept?: string
  readonly showTrigger?: boolean
  readonly triggerLabel?: string
  readonly pickerRef?: { current: (() => void) | null }
  readonly className?: string
  /** A rejected file with no chip. Failures with a chip are owned by that item
   * so retrying or removing it cannot leave a stale error in the parent. */
  readonly onError?: (message: string) => void
  readonly uploadImpl?: typeof uploadAttachment
  readonly children?: ReactNode
}

export function AttachmentComposer({
  items,
  onFilesAdded,
  onChange,
  disabled = false,
  maxItems = MAX_COMPOSER_ATTACHMENTS,
  accept = ATTACHMENT_INPUT_ACCEPT,
  showTrigger = true,
  triggerLabel = '첨부',
  pickerRef,
  className,
  onError,
  uploadImpl = uploadAttachment,
  children,
}: AttachmentComposerProps) {
  const fileInputRef = useRef<HTMLInputElement>(null)
  const trayRef = useRef<HTMLDivElement>(null)
  const triggerBtnRef = useRef<HTMLButtonElement>(null)
  const pendingFocusAfterRemoveRef = useRef<{ readonly nextId: string | null } | null>(null)
  const dragDepthRef = useRef(0)
  const [dragOver, setDragOver] = useState(false)
  const mountedRef = useRef(true)
  const itemsRef = useRef(items)
  itemsRef.current = items
  const onChangeRef = useRef(onChange)
  onChangeRef.current = onChange
  const controllersRef = useRef<Map<string, AbortController>>(new Map())
  const failures = items.filter(uploadFailed)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      const abortedIds = new Set(controllersRef.current.keys())
      for (const ctrl of controllersRef.current.values()) {
        ctrl.abort('unmounted')
      }
      controllersRef.current.clear()
      if (abortedIds.size > 0) {
        onChangeRef.current((prev) =>
          prev.map((cur) =>
            abortedIds.has(cur.localId) && cur.status === 'uploading'
              ? { ...cur, status: 'error', progress: 0, error: '업로드가 중단되었습니다. 다시 시도하거나 제거하세요.' }
              : cur,
          ),
        )
      }
    }
  }, [])

  useEffect(() => {
    if (!disabled) return
    dragDepthRef.current = 0
    setDragOver(false)
  }, [disabled])

  const openPicker = useCallback(() => {
    if (disabled) return
    fileInputRef.current?.click()
  }, [disabled])

  useEffect(() => {
    if (!pickerRef) return
    pickerRef.current = openPicker
    return () => {
      if (pickerRef.current === openPicker) pickerRef.current = null
    }
  }, [pickerRef, openPicker])

  useEffect(() => {
    const pending = pendingFocusAfterRemoveRef.current
    if (!pending) return
    pendingFocusAfterRemoveRef.current = null
    if (pending.nextId !== null) {
      const buttons = trayRef.current?.querySelectorAll<HTMLButtonElement>('.att-chip-remove')
      const match = buttons
        ? Array.from(buttons).find((btn) => btn.dataset.attachmentId === pending.nextId)
        : undefined
      const target = match ?? buttons?.[0] ?? null
      if (target?.isConnected) {
        target.focus()
        return
      }
    }
    if (triggerBtnRef.current?.isConnected && !triggerBtnRef.current.disabled) {
      triggerBtnRef.current.focus()
    }
  }, [items])

  const handleRemove = useCallback((localId: string, restoreFocus = false) => {
    if (restoreFocus) {
      const current = itemsRef.current
      const idx = current.findIndex((x) => x.localId === localId)
      const remaining = current.filter((x) => x.localId !== localId)
      const nextItem = idx >= 0
        ? (remaining[idx] ?? remaining[idx - 1] ?? null)
        : (remaining[0] ?? null)
      pendingFocusAfterRemoveRef.current = { nextId: nextItem?.localId ?? null }
    }
    controllersRef.current.get(localId)?.abort('removed')
    controllersRef.current.delete(localId)
    onChange((prev) => {
      const target = prev.find((x) => x.localId === localId)
      if (target) revokeLocalPreviewUrl(target.previewUrl)
      return prev.filter((x) => x.localId !== localId)
    })
  }, [onChange])

  const startUpload = useCallback((item: PickedAttachmentItem) => {
    controllersRef.current.get(item.localId)?.abort('retry')
    const ctrl = new AbortController()
    controllersRef.current.set(item.localId, ctrl)

    void uploadImpl(item.file, {
      filename: item.filename,
      mimeType: item.mimeType,
      signal: ctrl.signal,
      onProgress: (pct) => {
        if (!mountedRef.current || ctrl.signal.aborted) return
        onChange((prev) =>
          prev.map((cur) => (cur.localId === item.localId ? { ...cur, progress: pct } : cur)),
        )
      },
    }).then((res) => {
      if (controllersRef.current.get(item.localId) === ctrl) {
        controllersRef.current.delete(item.localId)
      }
      if (!mountedRef.current || ctrl.signal.aborted) return
      if (!res.ok) {
        // A file over the server's limit never goes through, so it does not stay to hold the message back.
        if (res.error.code === 'payload_too_large') {
          handleRemove(item.localId)
          onError?.(`${item.filename} 업로드 실패: ${res.error.message}`)
        } else {
          onChange((prev) =>
            prev.map((cur) =>
              cur.localId === item.localId
                ? { ...cur, status: 'error', progress: 0, error: res.error.message, ref: null }
                : cur,
            ),
          )
        }
        return
      }
      const ref = res.value
      onChange((prev) =>
        prev.map((cur) =>
          cur.localId === item.localId
            ? {
                ...cur,
                status: 'ready',
                progress: 100,
                error: null,
                ref,
                width: ref.width ?? cur.width,
                height: ref.height ?? cur.height,
                bytes: ref.bytes ?? cur.bytes,
              }
            : cur,
        ),
      )
    })
  }, [handleRemove, onChange, onError, uploadImpl])

  const enqueueFiles = useCallback((rawFiles: readonly File[]) => {
    if (disabled || rawFiles.length === 0) return
    const remaining = Math.max(0, maxItems - itemsRef.current.length)
    if (remaining === 0) {
      onError?.(`첨부 파일은 최대 ${maxItems}개까지 추가할 수 있습니다.`)
      return
    }
    const accepted: PickedAttachmentItem[] = []
    const errors: string[] = []
    const slice = rawFiles.slice(0, remaining)
    if (rawFiles.length > remaining) {
      errors.push(`최대 ${maxItems}개까지만 첨부할 수 있어 일부 파일이 제외되었습니다.`)
    }
    for (const file of slice) {
      const validationError = validateAttachmentFile(file)
      if (validationError) {
        errors.push(validationError)
        continue
      }
      const mimeType = resolveAttachmentMimeType(file)
      const kind = classifyAttachmentKind(mimeType)
      const localId = `draft-${randomUuid()}`
      const filename = file.name || `clipboard-${localId.slice(-6)}.${mimeType.split('/')[1] ?? 'bin'}`
      const previewUrl = createLocalPreviewUrl(file, mimeType)
      const draft: PickedAttachmentItem = {
        localId,
        file,
        filename,
        mimeType,
        kind,
        bytes: file.size,
        width: null,
        height: null,
        previewUrl,
        status: 'uploading',
        progress: 5,
        error: null,
        ref: null,
      }
      accepted.push(draft)
    }

    if (errors.length > 0) {
      onError?.(errors.join(' · '))
    }
    if (accepted.length === 0) return

    onFilesAdded?.()
    onChange((prev) => [...prev, ...accepted])

    for (const item of accepted) {
      if (item.kind === 'image') {
        void readImageDimensions(item.file).then((dims) => {
          if (!mountedRef.current || !dims) return
          onChange((prev) =>
            prev.map((cur) =>
              cur.localId === item.localId
                ? { ...cur, width: cur.width ?? dims.width, height: cur.height ?? dims.height }
                : cur,
            ),
          )
        })
      }
      startUpload(item)
    }
  }, [disabled, maxItems, onChange, onError, onFilesAdded, startUpload])

  const handleRetry = useCallback((item: PickedAttachmentItem) => {
    if (disabled) return
    onChange((prev) =>
      prev.map((cur) =>
        cur.localId === item.localId
          ? { ...cur, status: 'uploading', progress: 5, error: null }
          : cur,
      ),
    )
    startUpload(item)
  }, [disabled, onChange, startUpload])

  const handleFileInputChange = (e: SyntheticEvent) => {
    const input = e.currentTarget as HTMLInputElement
    const files = input.files ? Array.from(input.files) : []
    input.value = ''
    enqueueFiles(files)
  }

  const handlePaste = (e: ReactClipboardEvent) => {
    if (disabled) return
    const files = extractTransferFiles(e.clipboardData)
    if (files.length === 0) return
    // Only prevent default when clipboard carries files/images (preserve text paste).
    e.preventDefault()
    enqueueFiles(files)
  }

  const isFileDrag = (e: ReactDragEvent): boolean => {
    const types = Array.from(e.dataTransfer?.types ?? [])
    return types.length === 0 || types.includes('Files')
  }

  const handleDragEnter = (e: ReactDragEvent) => {
    if (!isFileDrag(e)) return
    e.preventDefault()
    if (disabled) {
      if (e.dataTransfer) e.dataTransfer.dropEffect = 'none'
      return
    }
    dragDepthRef.current += 1
    setDragOver(true)
  }

  const handleDragOver = (e: ReactDragEvent) => {
    if (!isFileDrag(e)) return
    e.preventDefault()
    if (disabled) {
      if (e.dataTransfer) e.dataTransfer.dropEffect = 'none'
      if (dragOver) setDragOver(false)
      return
    }
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy'
    if (!dragOver) setDragOver(true)
  }

  const handleDragLeave = (e: ReactDragEvent) => {
    if (!isFileDrag(e)) return
    e.preventDefault()
    dragDepthRef.current = Math.max(0, dragDepthRef.current - 1)
    if (dragDepthRef.current === 0) setDragOver(false)
  }

  const handleDrop = (e: ReactDragEvent) => {
    if (!isFileDrag(e)) return
    e.preventDefault()
    dragDepthRef.current = 0
    setDragOver(false)
    if (disabled) return
    const files = extractTransferFiles(e.dataTransfer)
    enqueueFiles(files)
  }

  const wrapperClass = ['att-composer-zone', className].filter(Boolean).join(' ')

  return html`
    <div
      className=${wrapperClass}
      data-testid="attachment-composer"
      data-drag-over=${dragOver ? 'true' : 'false'}
      onPaste=${handlePaste}
      onDragEnter=${handleDragEnter}
      onDragOver=${handleDragOver}
      onDragLeave=${handleDragLeave}
      onDrop=${handleDrop}
    >
      <div className="sr-only" aria-live="polite" aria-atomic="true">
        ${hasUploadingAttachments(items) ? '첨부 파일을 업로드하고 있습니다. 완료된 뒤 전송할 수 있습니다.' : ''}
      </div>
      ${dragOver && html`
        <div className="att-drop-overlay" role="status" data-testid="attachment-drop-overlay">
          여기에 이미지 · 비디오 · 오디오 · MIDI · 문서(PDF·HWP·Office) 파일을 놓아 첨부하세요
        </div>
      `}

      ${items.length > 0 && html`
        <div ref=${trayRef} className="att-chip-tray" role="list" aria-label="첨부 파일 목록" data-testid="attachment-chip-tray">
          ${items.map((item) => {
            const dims = item.width && item.height ? `${item.width}×${item.height}` : null
            const size = formatAttachmentBytes(item.bytes)
            const metaLine = [dims, size].filter(Boolean).join(' · ')
            const kindBadge = item.kind === 'audio'
              ? audioFormatBadge(item.mimeType, item.filename)
              : item.kind === 'video'
                ? videoFormatBadge(item.mimeType, item.filename)
                : item.kind === 'document'
                  ? documentFormatBadge(item.mimeType, item.filename)
                  : 'FILE'
            return html`
              <div
                key=${item.localId}
                role="listitem"
                className="att-chip"
                data-status=${item.status}
                data-kind=${item.kind}
                data-testid="attachment-chip"
              >
                ${item.kind === 'image' && item.previewUrl
                  ? html`<img className="att-chip-thumb" src=${item.previewUrl} alt=${item.filename} />`
                  : html`<span className="att-chip-icon mono" aria-hidden="true">${kindBadge}</span>`}
                <div className="att-chip-body">
                  <div className="att-chip-name" title=${item.filename}>${item.filename}</div>
                  <div className="att-chip-meta mono">
                    ${item.status === 'uploading'
                      ? `업로드 중… ${item.progress}%`
                      : uploadFailed(item)
                        ? '업로드 실패'
                        : metaLine || item.mimeType}
                  </div>
                </div>
                ${uploadFailed(item) && isPicked(item) && html`
                  <button
                    type="button"
                    className="btn-ghost btn-compact"
                    aria-label=${`${item.filename} 재시도`}
                    onClick=${() => handleRetry(item)}
                  >
                    재시도
                  </button>
                `}
                <button
                  type="button"
                  className="att-chip-remove"
                  data-attachment-id=${item.localId}
                  aria-label=${`${item.filename} 첨부 제거`}
                  onKeyDown=${preventRepeatedEnter}
                  onClick=${() => handleRemove(item.localId, true)}
                >
                  ×
                </button>
              </div>
            `
          })}
        </div>
      `}

      ${failures.length > 0 && html`
        <div className="ap-error" role="alert" data-testid="attachment-error-blocker" style=${{ overflowWrap: 'anywhere' }}>
          ${failures.map(item => html`
            <div key=${item.localId}>${item.filename} · ${item.error ?? '업로드 실패'}</div>
          `)}
          업로드에 실패한 첨부 파일을 재시도하거나 제거한 뒤 전송하세요.
        </div>
      `}

      ${children}

      <input
        ref=${fileInputRef}
        type="file"
        multiple
        accept=${accept}
        hidden
        aria-label="첨부 파일 선택"
        data-testid="attachment-file-input"
        disabled=${disabled}
        onChange=${handleFileInputChange}
      />

      ${showTrigger && html`
        <div className="att-composer-bar">
          <button
            ref=${triggerBtnRef}
            type="button"
            className="btn-ghost btn-compact"
            disabled=${disabled || items.length >= maxItems}
            onClick=${openPicker}
          >
            📎 ${triggerLabel}
          </button>
          <span className="att-composer-hint">이미지 붙여넣기(⌘V) · 드래그 앤 드롭 지원</span>
        </div>
      `}
    </div>
  `
}
