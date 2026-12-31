/**
 * Lazy `@rhwp/editor` HWP / HWPX Editing Modal (RFC 2 §5 L8).
 *
 * Loaded ONLY via dynamic `import('./hwp-editor-modal')` when a signed-in member
 * clicks 「HWP 편집」 on an HWP or HWPX `<DocumentPreviewCard>` (non-shared
 * source). Never statically imported from any eagerly loaded module.
 *
 * Every save exports fresh HWP/HWPX bytes and uploads them as a NEW attachment
 * (`POST /api/v1/attachments`), leaving the original attachment untouched.
 *
 * 100% SPEC.md OKLCH design tokens, 0 raw hex, 0 inline styles.
 */

import { html } from '../../lib/html'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { tCommon } from '../../lib/copy'
import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
} from 'react'
import type { RhwpEditor } from '@rhwp/editor'
import './hwp-editor-modal.css'
import {
  documentFormatOfFilename,
  documentFormatOfMime,
  downloadAttachment,
  fetchAttachmentBlob,
  uploadAttachment,
  type AttachmentRef,
} from '../../api/attachments'
import { formatAttachmentBytes } from '../../components/attachments/validation'
import { copyToClipboard } from '../../components/common/copyable-code'
import { authSession, canWriteWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { useBackdropPress } from '../../lib/backdrop-press'
import { isDismissEscape } from '../../lib/keyboard'
import { useFocusScope } from '../../lib/use-focus-scope'
import { describeHwpStudioUrlRejection, resolveSameOriginHwpStudioUrl } from './hwp-studio-config'

export type HwpEditFormat = 'hwp' | 'hwpx'

/** Posts an edited copy where the document came from. Rejects with why it could not. */
export type PublishEditedCopy = (copy: AttachmentRef, caption: string) => Promise<void>

export interface HwpEditorModalProps {
  readonly attachment: AttachmentRef
  readonly onClose: () => void
  /** Without it the edited copy is only stored. */
  readonly publishEdited?: PublishEditedCopy
  readonly onSaved?: (saved: AttachmentRef, caption: string) => void
  readonly studioUrl?: string
  readonly requestTimeoutMs?: number
  readonly handshakeTimeoutMs?: number
  readonly fetchImpl?: typeof fetch
}

type EditorLoadState =
  | { readonly kind: 'loading'; readonly stage: 'fetching' | 'connecting' | 'opening' }
  | { readonly kind: 'ready'; readonly pageCount: number }
  | { readonly kind: 'error'; readonly title: string; readonly detail: string }

type OriginPostState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'unavailable' }
  | { readonly kind: 'posting' }
  | { readonly kind: 'posted'; readonly caption: string }
  | { readonly kind: 'error'; readonly caption: string; readonly message: string }

export function resolveHwpEditFormat(attachment: Pick<AttachmentRef, 'mime_type' | 'filename'>): HwpEditFormat | null {
  const fmt = documentFormatOfMime(attachment.mime_type) ?? documentFormatOfFilename(attachment.filename)
  if (fmt === 'hwp' || fmt === 'hwpx') return fmt
  return null
}

export function buildEditedHwpFilename(
  attachment: Pick<AttachmentRef, 'filename' | 'attachment_id' | 'id'>,
  format: HwpEditFormat,
): string {
  const ext = `.${format}`
  const raw = attachment.filename?.trim()
  if (!raw) {
    const stem = (attachment.attachment_id || attachment.id || 'document').slice(0, 24)
    return `${stem}-edited${ext}`
  }
  const lower = raw.toLowerCase()
  const base = lower.endsWith('.hwpx')
    ? raw.slice(0, -5)
    : lower.endsWith('.hwp')
      ? raw.slice(0, -4)
      : raw
  const cleanBase = base.trim() || 'document'
  return `${cleanBase}-edited${ext}`
}

export function buildEditedHwpCaption(attachment: Pick<AttachmentRef, 'filename' | 'attachment_id' | 'id'>): string {
  const originalName = attachment.filename?.trim() || attachment.attachment_id || attachment.id
  return `${originalName} 편집본`
}

async function blobToUint8Array(blob: Blob): Promise<Uint8Array> {
  if (typeof blob.arrayBuffer === 'function') {
    return new Uint8Array(await blob.arrayBuffer())
  }
  return await new Promise<Uint8Array>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => {
      if (reader.result instanceof ArrayBuffer) {
        resolve(new Uint8Array(reader.result))
      } else {
        reject(new Error('첨부 바이트를 읽지 못했습니다.'))
      }
    }
    reader.onerror = () => reject(reader.error ?? new Error('첨부 바이트를 읽지 못했습니다.'))
    reader.readAsArrayBuffer(blob)
  })
}

function classifyEditorInitError(cause: unknown): { readonly title: string; readonly detail: string } {
  const detail = cause instanceof Error && cause.message.trim()
    ? cause.message.trim()
    : '알 수 없는 오류가 발생했습니다.'
  const lower = detail.toLowerCase()
  if (lower.includes('handshake') || lower.includes('timeout') || lower.includes('timed out')) {
    return {
      title: 'HWP 편집기 연결 시간이 초과되었습니다',
      detail,
    }
  }
  if (lower.includes('studio') || lower.includes('origin') || lower.includes('network') || lower.includes('failed to fetch')) {
    return {
      title: 'HWP 편집기 스튜디오에 연결할 수 없습니다',
      detail,
    }
  }
  return {
    title: 'HWP 편집기를 열지 못했습니다',
    detail,
  }
}

export function HwpEditorModal({
  attachment,
  onClose,
  publishEdited,
  onSaved,
  studioUrl,
  requestTimeoutMs,
  handshakeTimeoutMs,
  fetchImpl,
}: HwpEditorModalProps) {
  const titleId = useId()
  const editFormat: HwpEditFormat = resolveHwpEditFormat(attachment) ?? 'hwpx'
  const displayName = attachment.filename?.trim() || attachment.attachment_id
  const badgeLabel = editFormat.toUpperCase()
  const canEdit = canWriteWorkspaceContent(authSession.value)

  const [loadState, setLoadState] = useState<EditorLoadState>({ kind: 'loading', stage: 'fetching' })
  const [reloadSeq, setReloadSeq] = useState(0)
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)
  const [savedAttachment, setSavedAttachment] = useState<AttachmentRef | null>(null)
  const [originPostState, setOriginPostState] = useState<OriginPostState>({ kind: 'idle' })
  const [downloadingSaved, setDownloadingSaved] = useState(false)
  const [copiedSavedId, setCopiedSavedId] = useState(false)

  const dialogRef = useRef<HTMLDivElement | null>(null)
  const hostRef = useRef<HTMLDivElement | null>(null)
  const editorRef = useRef<RhwpEditor | null>(null)
  const mountedRef = useRef(true)
  const downloadSavedRef = useRef<AbortController | null>(null)
  const editorEpoch = useRef(sessionEpoch.peek())
  const savingRef = useRef(false)
  savingRef.current = saving
  const onCloseRef = useRef(onClose)
  onCloseRef.current = onClose

  // Keep the original destination of an export, but let it stop accepting
  // comments while the new attachment is being saved.
  const canPublish = useRef(false)
  useLayoutEffect(() => {
    canPublish.current = publishEdited !== undefined
    return () => { canPublish.current = false }
  }, [publishEdited])

  const isEditorSessionCurrent = useCallback(
    () => mountedRef.current && isEpochCurrent(editorEpoch.current) && canWriteWorkspaceContent(authSession.peek()),
    [],
  )

  const destroyEditorInstance = useCallback(() => {
    const inst = editorRef.current
    editorRef.current = null
    if (!inst) return
    try {
      inst.destroy()
    } catch {
      // Ignore cleanup errors on already-torn-down iframes.
    }
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      destroyEditorInstance()
    }
  }, [destroyEditorInstance])

  useEffect(() => {
    setDownloadingSaved(false)
    return () => {
      // The person asked for this file: let it finish saving. Dropping the ref
      // only stops the late answer from touching the next document's state.
      downloadSavedRef.current = null
    }
  }, [attachment.attachment_id, savedAttachment?.attachment_id, savedAttachment?.url])

  // Trap Tab focus inside dialog on mount and restore focus on close.
  useFocusScope({ containerRef: dialogRef, active: canEdit, initialFocus: 'container' })

  // Close on Escape (ignored while a save is in progress).
  useShortcutHandler(
    'modal',
    (event) => {
      if (!isDismissEscape(event)) return false
      event.preventDefault()
      if (!savingRef.current) onCloseRef.current()
      return true
    },
    {
      id: 'knowledge:hwp-editor-modal',
      enabled: canEdit,
      allowInEditable: true,
      excludeModalElement: () => dialogRef.current,
    },
  )

  // Close automatically when sessionEpoch changes (account/workspace switch).
  useEffect(() => {
    let lastEpoch = editorEpoch.current
    return sessionEpoch.subscribe((next) => {
      if (next !== lastEpoch) {
        lastEpoch = next
        const active = downloadSavedRef.current
        downloadSavedRef.current = null
        active?.abort()
        onCloseRef.current()
      }
    })
  }, [])

  // Lazily load `@rhwp/editor`, fetch original bytes, and mount document.
  useEffect(() => {
    const container = hostRef.current
    if (!canEdit || !container) return undefined

    destroyEditorInstance()
    setSaveError(null)

    const studioResolution = resolveSameOriginHwpStudioUrl(studioUrl)
    if (studioResolution.kind !== 'same_origin') {
      const notice = describeHwpStudioUrlRejection(studioResolution)
      setLoadState({
        kind: 'error',
        title: notice.title,
        detail: notice.detail,
      })
      return undefined
    }
    const verifiedStudioUrl = studioResolution.studioUrl

    let cancelled = false
    const abortCtrl = new AbortController()
    setLoadState({ kind: 'loading', stage: 'fetching' })

    void (async () => {
      try {
        const blobRes = await fetchAttachmentBlob(attachment.url, {
          signal: abortCtrl.signal,
          fetchImpl,
        })
        if (cancelled) return
        if (!blobRes.ok) {
          if (blobRes.error.kind === 'aborted') return
          setLoadState({
            kind: 'error',
            title: '원본 문서를 불러오지 못했습니다',
            detail: blobRes.error.message,
          })
          return
        }
        const rawBytes = await blobToUint8Array(blobRes.value.blob)
        if (cancelled) return

        setLoadState({ kind: 'loading', stage: 'connecting' })
        const { createEditor } = await import('@rhwp/editor')
        if (cancelled) return

        const editor = await createEditor(container, {
          studioUrl: verifiedStudioUrl,
          ...(requestTimeoutMs !== undefined ? { requestTimeoutMs } : {}),
          ...(handshakeTimeoutMs !== undefined ? { handshakeTimeoutMs } : {}),
        })
        if (cancelled) {
          try {
            editor.destroy()
          } catch {
            // Ignore cleanup failure after cancellation.
          }
          return
        }
        editorRef.current = editor

        setLoadState({ kind: 'loading', stage: 'opening' })
        const loaded = await editor.loadFile(rawBytes, displayName, { suppressDialogs: true })
        if (cancelled) {
          destroyEditorInstance()
          return
        }
        setLoadState({
          kind: 'ready',
          pageCount: typeof loaded?.pageCount === 'number' && loaded.pageCount > 0 ? loaded.pageCount : 1,
        })
      } catch (cause) {
        if (cancelled) return
        destroyEditorInstance()
        const classified = classifyEditorInitError(cause)
        setLoadState({ kind: 'error', title: classified.title, detail: classified.detail })
      }
    })()

    return () => {
      cancelled = true
      abortCtrl.abort()
      destroyEditorInstance()
    }
  }, [
    attachment.attachment_id,
    attachment.url,
    canEdit,
    displayName,
    destroyEditorInstance,
    fetchImpl,
    handshakeTimeoutMs,
    reloadSeq,
    requestTimeoutMs,
    studioUrl,
  ])

  const publishToOrigin = useCallback(
    async (copy: AttachmentRef, caption: string) => {
      if (!isEditorSessionCurrent()) return
      if (!publishEdited || !canPublish.current) {
        setOriginPostState(publishEdited ? { kind: 'unavailable' } : { kind: 'idle' })
        return
      }
      setOriginPostState({ kind: 'posting' })
      try {
        await publishEdited(copy, caption)
        if (!isEditorSessionCurrent()) return
        setOriginPostState({ kind: 'posted', caption })
        pushShellToast(`「${caption}」으로 새 첨부를 게시했습니다.`, 'success')
      } catch (cause) {
        if (!isEditorSessionCurrent()) return
        const message = cause instanceof Error ? cause.message : '원본 위치에 편집본을 게시하지 못했습니다.'
        setOriginPostState({ kind: 'error', caption, message })
        pushShellToast(message, 'warning')
      }
    },
    [isEditorSessionCurrent, publishEdited],
  )

  const handleSave = useCallback(async () => {
    const editor = editorRef.current
    if (!editor || loadState.kind !== 'ready' || saving || savingRef.current || !isEditorSessionCurrent()) return
    savingRef.current = true
    setSaving(true)
    setSaveError(null)
    setCopiedSavedId(false)
    try {
      const outBytes = editFormat === 'hwpx'
        ? await editor.exportHwpx()
        : await editor.exportHwp()
      if (!isEditorSessionCurrent()) return
      if (!(outBytes instanceof Uint8Array) || outBytes.byteLength === 0) {
        setSaveError('편집기가 빈 문서를 반환해 저장하지 못했습니다.')
        return
      }
      const editedName = buildEditedHwpFilename(attachment, editFormat)
      const ownedCopy = new Uint8Array(outBytes)
      const uploadFile = new File([ownedCopy], editedName, { type: 'application/octet-stream' })
      const uploaded = await uploadAttachment(uploadFile, {
        filename: editedName,
        mimeType: 'application/octet-stream',
        fetchImpl,
      })
      if (!isEditorSessionCurrent()) return
      if (!uploaded.ok) {
        setSaveError(`새 첨부 업로드 실패: ${uploaded.error.message}`)
        pushShellToast(uploaded.error.message, 'error')
        return
      }
      // Best-effort notifySaved ONLY after durable upload succeeds.
      await editor.notifySaved(editedName).catch(() => undefined)
      if (!isEditorSessionCurrent()) return

      const caption = buildEditedHwpCaption(attachment)
      setSavedAttachment(uploaded.value)
      pushShellToast(`새 첨부로 저장 완료 (${editedName}) — 원본은 그대로 유지됩니다.`, 'success')
      onSaved?.(uploaded.value, caption)
      await publishToOrigin(uploaded.value, caption)
    } catch (cause) {
      if (!isEditorSessionCurrent()) return
      const message = cause instanceof Error ? cause.message : '문서 내보내기에 실패했습니다.'
      setSaveError(`편집본 저장 실패: ${message}`)
      pushShellToast(message, 'error')
    } finally {
      savingRef.current = false
      if (mountedRef.current) setSaving(false)
    }
  }, [attachment, editFormat, fetchImpl, isEditorSessionCurrent, loadState.kind, onSaved, publishToOrigin, saving])

  const handleDownloadSaved = useCallback(async () => {
    if (!savedAttachment || downloadSavedRef.current !== null || !isEpochCurrent(editorEpoch.current)) return
    const controller = new AbortController()
    downloadSavedRef.current = controller
    setDownloadingSaved(true)
    try {
      const res = await downloadAttachment(savedAttachment, {
        signal: controller.signal,
        fetchImpl,
      })
      if (
        !mountedRef.current
        || !isEpochCurrent(editorEpoch.current)
        || controller.signal.aborted
        || downloadSavedRef.current !== controller
      ) return
      if (!res.ok && res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
        pushShellToast(res.error.message, 'error')
      }
    } catch (err) {
      if (
        !mountedRef.current
        || !isEpochCurrent(editorEpoch.current)
        || controller.signal.aborted
        || downloadSavedRef.current !== controller
      ) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        pushShellToast(err instanceof Error ? err.message : '편집본을 다운로드하지 못했습니다.', 'error')
      }
    } finally {
      if (downloadSavedRef.current === controller) {
        downloadSavedRef.current = null
        if (mountedRef.current && isEpochCurrent(editorEpoch.current) && !controller.signal.aborted) {
          setDownloadingSaved(false)
        }
      }
    }
  }, [fetchImpl, savedAttachment])

  const handleCopySavedId = useCallback(() => {
    if (!savedAttachment) return
    void copyToClipboard(savedAttachment.attachment_id).then((copied) => {
      if (!mountedRef.current) return
      if (copied) {
        setCopiedSavedId(true)
        pushShellToast('새 첨부 ID를 복사했습니다.', 'success')
      } else {
        pushShellToast(tCommon('clipboardUnsupported'), 'warning')
      }
    })
  }, [savedAttachment])

  const loadingMessage =
    loadState.kind !== 'loading'
      ? ''
      : loadState.stage === 'fetching'
        ? '원본 HWP 문서를 불러오는 중…'
        : loadState.stage === 'connecting'
          ? 'rhwp 편집기 스튜디오 연결 중…'
          : '문서를 편집기에 여는 중…'

  const backdrop = useBackdropPress(() => { if (!saving && !savingRef.current) onClose() })
  if (!canEdit) return null
  return html`
    <div
      className="hem-overlay"
      data-testid="hwp-editor-overlay"
      ...${backdrop}
    >
      <div
        className="hem-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby=${titleId}
        tabIndex=${-1}
        ref=${dialogRef}
        data-testid="hwp-editor-dialog"
      >
        <header className="hem-header">
          <div className="hem-title-group">
            <span className="hem-format-badge">${badgeLabel}</span>
            <h2 id=${titleId} className="hem-title" title=${displayName}>${displayName}</h2>
            ${loadState.kind === 'ready' && html`
              <span className="hem-page-meta" data-testid="hwp-editor-page-count">${loadState.pageCount}쪽</span>
            `}
          </div>
          <div className="hem-controls">
            <button
              type="button"
              className="hem-btn hem-btn--primary"
              disabled=${loadState.kind !== 'ready' || saving}
              data-testid="hwp-editor-save-btn"
              onClick=${() => void handleSave()}
            >
              ${saving ? '저장 중…' : '새 첨부로 저장'}
            </button>
            <button
              type="button"
              className="hem-btn"
              aria-label="HWP 편집기 닫기"
              data-testid="hwp-editor-close-btn"
              disabled=${saving}
              title=${saving ? '저장 완료 후 닫을 수 있습니다' : undefined}
              onClick=${() => {
                if (!saving && !savingRef.current) onClose()
              }}
            >
              닫기
            </button>
          </div>
        </header>

        ${(saveError || savedAttachment) && html`
          <div className="hem-status-bar">
            ${saveError && html`
              <div className="hem-banner hem-banner--err" data-testid="hwp-editor-save-error">
                <div className="hem-banner-copy" role="alert">
                  <div className="hem-banner-title">저장하지 못했습니다</div>
                  <div className="hem-banner-detail">${saveError}</div>
                </div>
                <div className="hem-banner-actions">
                  <button
                    type="button"
                    className="hem-btn"
                    disabled=${loadState.kind !== 'ready' || saving}
                    onClick=${() => void handleSave()}
                  >
                    다시 저장
                  </button>
                </div>
              </div>
            `}

            ${savedAttachment && html`
              <div className="hem-banner hem-banner--ok" role="status" data-testid="hwp-editor-saved-receipt">
                <div className="hem-banner-copy">
                  <div className="hem-banner-title">
                    새 첨부로 저장됨 (원본 유지) · ${savedAttachment.filename ?? buildEditedHwpFilename(attachment, editFormat)}
                  </div>
                  <div className="hem-banner-detail hem-mono">
                    ${savedAttachment.attachment_id} · ${formatAttachmentBytes(savedAttachment.bytes)}
                  </div>
                  ${originPostState.kind === 'unavailable' && html`
                    <div className="hem-banner-detail" data-testid="hwp-editor-origin-unavailable">
                      저장 중 원글에 댓글을 달 수 없게 되어 편집본을 게시하지 않았습니다.
                    </div>
                  `}
                  ${originPostState.kind === 'posting' && html`
                    <div className="hem-banner-detail">원본 위치에 편집본 게시 중…</div>
                  `}
                  ${originPostState.kind === 'posted' && html`
                    <div className="hem-banner-detail" data-testid="hwp-editor-origin-posted">
                      원본 위치에 「${originPostState.caption}」으로 게시되었습니다.
                    </div>
                  `}
                  ${originPostState.kind === 'error' && html`
                    <div className="hem-banner-detail" data-testid="hwp-editor-origin-post-error">
                      원본 위치 게시 실패: ${originPostState.message}
                    </div>
                  `}
                </div>
                <div className="hem-banner-actions">
                  <button
                    type="button"
                    className="hem-btn"
                    disabled=${downloadingSaved}
                    data-testid="hwp-editor-download-saved-btn"
                    onClick=${() => void handleDownloadSaved()}
                  >
                    ${downloadingSaved ? '다운로드 중…' : '편집본 다운로드'}
                  </button>
                  <button
                    type="button"
                    className="hem-btn"
                    data-testid="hwp-editor-copy-saved-id-btn"
                    onClick=${handleCopySavedId}
                  >
                    ${copiedSavedId ? 'ID 복사됨' : '첨부 ID 복사'}
                  </button>
                  ${publishEdited && originPostState.kind === 'error' && html`
                    <button
                      type="button"
                      className="hem-btn"
                      data-testid="hwp-editor-retry-post-btn"
                      onClick=${() => void publishToOrigin(savedAttachment, originPostState.caption)}
                    >
                      다시 게시
                    </button>
                  `}
                </div>
              </div>
            `}
          </div>
        `}

        <div className="hem-workspace">
          <div className="hem-canvas-host" ref=${hostRef} data-testid="hwp-editor-canvas-host" />

          ${loadState.kind === 'loading' && html`
            <div className="hem-state-overlay" role="status" data-testid="hwp-editor-loading">
              <div className="hem-state-card">
                <div className="hem-banner-title">${loadingMessage}</div>
                <div className="hem-banner-detail">
                  저장 시 원본 첨부는 변경되지 않고 새 ${badgeLabel} 첨부로 업로드됩니다.
                </div>
              </div>
            </div>
          `}

          ${loadState.kind === 'error' && html`
            <div className="hem-state-overlay" data-testid="hwp-editor-error">
              <div className="hem-state-card hem-state-card--err">
                <div role="alert">
                  <div className="hem-banner-title">${loadState.title}</div>
                  <div className="hem-banner-detail">${loadState.detail}</div>
                </div>
                <div className="hem-banner-actions">
                  <button
                    type="button"
                    className="hem-btn hem-btn--primary"
                    data-testid="hwp-editor-retry-btn"
                    onClick=${() => setReloadSeq((n) => n + 1)}
                  >
                    다시 시도
                  </button>
                  <button
                    type="button"
                    className="hem-btn"
                    disabled=${saving}
                    title=${saving ? '저장 완료 후 닫을 수 있습니다' : undefined}
                    onClick=${() => {
                      if (!saving && !savingRef.current) onClose()
                    }}
                  >
                    닫기
                  </button>
                </div>
              </div>
            </div>
          `}
        </div>

        <footer className="hem-footer">
          <span>원본 파일(<span className="hem-mono">${attachment.attachment_id}</span>)은 수정되지 않습니다.</span>
          <span>저장마다 새 ${badgeLabel} 첨부가 생성됩니다.</span>
        </footer>
      </div>
    </div>
  `
}
