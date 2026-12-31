/**
 * 9-Format Document Preview Card & Lazy Vertical Page Viewer Modal
 * (RFC workspace-documents-arrive-as-pages-and-text §3.6).
 *
 * Renders server-produced page PNGs (`/api/v1/attachments/<id>/pages/<n>`)
 * with IntersectionObserver lazy loading, PDF/original download actions,
 * extracted text drawer (for non-PDF formats), and clear installation guidance
 * when the document renderer image is missing (`masc document-renderer-setup`).
 *
 * Zero browser-side Office/HWP/PDF rendering libraries.
 */

import { html } from '../../lib/html'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { isDismissEscape } from '../../lib/keyboard'
import {
  type ComponentType,
  type RefObject,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from 'react'
import './document-page-viewer.css'
import type { DraftImportResult, PublishedArtifactSummary } from '../../api/artifact-drafts'
import {
  DOCUMENT_RENDERER_MISSING_MESSAGE,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  documentFormatOfFilename,
  documentFormatOfMime,
  downloadAttachment,
  downloadDocumentRenditionPdf,
  fetchDocumentPageBlob,
  fetchDocumentRendition,
  fetchDocumentText,
  type AttachmentRef,
  type DocumentRefusal,
  type DocumentRendition,
  type DocumentRenditionOutcome,
  type DocumentUnavailable,
} from '../../api/attachments'
import {
  documentFormatBadge,
  formatAttachmentBytes,
} from '../../components/attachments/validation'
import { DocumentAttachmentCopyButtons, documentAttachmentMeta } from '../../components/attachments/document-attachment-controls'
import { copyToClipboard } from '../../components/common/copyable-code'
import {
  authSession,
  canManageWorkspaceContent,
  canWriteWorkspaceContent,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { useBackdropPress } from '../../lib/backdrop-press'
import { tCommon } from '../../lib/copy'
import { useFocusScope } from '../../lib/use-focus-scope'
import { usePinVirtualRow } from '../../components/primitives/virtual-row-pin'
import { navigate } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import {
  DocumentPageViewerHost,
  activeDocumentViewer,
  closeDocumentPageViewer,
  openDocumentPageViewer,
} from './document-page-viewer-state'
import { ExcelEditButton } from './excel-edit-button'
import type { HwpEditorModalProps, PublishEditedCopy } from './hwp-editor-modal'
import { describeHwpStudioUrlRejection, resolveSameOriginHwpStudioUrl } from './hwp-studio-config'
import { ROUTE, entityPath } from '../../routes/paths'

export {
  DocumentPageViewerHost,
  activeDocumentViewer,
  closeDocumentPageViewer,
  openDocumentPageViewer,
}

const CARD_THUMB_MAX_PX = 320
const PAGE_VIEWER_MAX_PX = 1280
const MAX_CONCURRENT_PAGE_FETCHES = 2
const PAGE_CACHE_WINDOW_RADIUS = 6
const PAGE_PREFETCH_ROOT_MARGIN = '320px 0px'
const ACTIVE_PAGE_THRESHOLDS = [0, 0.05, 0.15, 0.25, 0.35, 0.5, 0.65, 0.75, 0.85, 0.95, 1]

function useInViewOnce<T extends HTMLElement>(rootMargin = '200px'): [RefObject<T | null>, boolean] {
  const ref = useRef<T>(null)
  const [inView, setInView] = useState(() => typeof IntersectionObserver === 'undefined')

  useEffect(() => {
    const el = ref.current
    if (!el || inView) return undefined
    if (typeof IntersectionObserver === 'undefined') {
      setInView(true)
      return undefined
    }
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) {
          setInView(true)
        }
      },
      { rootMargin },
    )
    observer.observe(el)
    return () => observer.disconnect()
  }, [inView, rootMargin])

  return [ref, inView]
}

interface PageFetchLimiter {
  acquire(signal: AbortSignal): Promise<() => void>
}

function createPageFetchLimiter(maxConcurrent: number): PageFetchLimiter {
  let active = 0
  const queue: Array<{
    readonly signal: AbortSignal
    readonly resolve: (release: () => void) => void
    readonly reject: (err: Error) => void
    readonly onAbort: () => void
  }> = []

  const pump = (): void => {
    while (active < maxConcurrent && queue.length > 0) {
      const next = queue.shift()!
      next.signal.removeEventListener('abort', next.onAbort)
      if (next.signal.aborted) continue
      active += 1
      let released = false
      const release = (): void => {
        if (released) return
        released = true
        active = Math.max(0, active - 1)
        pump()
      }
      next.resolve(release)
    }
  }

  return {
    acquire(signal: AbortSignal): Promise<() => void> {
      if (signal.aborted) {
        return Promise.reject(new Error('Aborted'))
      }
      return new Promise((resolve, reject) => {
        const entry = {
          signal,
          resolve,
          reject,
          onAbort: () => {
            const idx = queue.indexOf(entry)
            if (idx >= 0) queue.splice(idx, 1)
            reject(new Error('Aborted'))
          },
        }
        signal.addEventListener('abort', entry.onAbort, { once: true })
        queue.push(entry)
        pump()
      })
    },
  }
}

function refusalMessage(refusal: DocumentRefusal): { readonly title: string; readonly detail: string } {
  switch (refusal.kind) {
    case 'corrupt':
      return {
        title: '문서를 렌더링할 수 없습니다',
        detail: refusal.evidence.trim() || '파일이 손상되었거나 지원하지 않는 구조입니다.',
      }
    case 'empty_document':
      return {
        title: '빈 문서입니다',
        detail: '표시할 페이지가 없습니다.',
      }
    case 'output_too_large':
      return {
        title: '변환 결과가 허용 크기를 초과했습니다',
        detail: `렌더링 결과(${formatAttachmentBytes(refusal.bytes)})가 최대 한도를 넘어 표시할 수 없습니다.`,
      }
  }
}

function unavailableMessage(unavailable: DocumentUnavailable): { readonly title: string; readonly detail: string } {
  switch (unavailable.kind) {
    case 'image_missing':
      return {
        title: DOCUMENT_RENDERER_MISSING_MESSAGE,
        detail: '호스트에서 아래 명령을 실행한 뒤 다시 시도해 주세요.',
      }
    case 'engine_unreachable':
      return {
        title: '컨테이너 엔진에 연결할 수 없습니다',
        detail: unavailable.detail,
      }
    case 'spawn_failed':
      return {
        title: '문서 변환기를 실행하지 못했습니다',
        detail: unavailable.detail,
      }
    case 'timed_out':
      return {
        title: '문서 변환 시간이 초과되었습니다',
        detail: '잠시 후 다시 시도하거나 원본 파일을 다운로드해 주세요.',
      }
    case 'output_invalid':
      return {
        title: '문서 변환 출력 검증에 실패했습니다',
        detail: unavailable.detail,
      }
    case 'cancelled':
      return {
        title: '문서 변환이 취소되었습니다',
        detail: '다시 시도할 수 있습니다.',
      }
  }
}

function isPageLandscape(rendition: DocumentRendition, pageNumber: number): boolean {
  if (rendition.pages.kind === 'from_pdf') {
    const box = rendition.pages.boxes.find((b) => b.index === pageNumber)
    return box ? box.width_pt > box.height_pt : false
  }
  const img = rendition.pages.images.find((p) => p.index === pageNumber)
  return img ? img.width_px > img.height_px : false
}

function safeRevokeObjectUrl(url: string | null | undefined): void {
  if (!url || !url.startsWith('blob:')) return
  try {
    URL.revokeObjectURL(url)
  } catch {
    // Ignore revoke failures on already-released URLs.
  }
}

function entryVisibleOverlap(entry: IntersectionObserverEntry): number {
  if (!entry.isIntersecting) return 0
  const rectHeight = entry.intersectionRect?.height
  if (typeof rectHeight === 'number' && Number.isFinite(rectHeight) && rectHeight > 0) {
    return rectHeight
  }
  const ratio = entry.intersectionRatio
  if (typeof ratio === 'number' && Number.isFinite(ratio) && ratio > 0) {
    return ratio
  }
  // Minimal synthetic observer entries in tests may omit rect/ratio when isIntersecting is true.
  return rectHeight === undefined && ratio === undefined ? 1 : 0
}

function pickActivePage(overlaps: ReadonlyMap<number, number>): number | null {
  let bestPage: number | null = null
  let bestOverlap = 0
  for (const [page, overlap] of overlaps) {
    if (overlap <= 0) continue
    if (
      bestPage === null
      || overlap > bestOverlap
      || (overlap === bestOverlap && page < bestPage)
    ) {
      bestPage = page
      bestOverlap = overlap
    }
  }
  return bestPage
}

function updateVisiblePageWindow(
  prev: ReadonlySet<number>,
  center: number,
  pinnedA: ReadonlySet<number>,
  pinnedB: ReadonlyMap<number, number>,
  additions: readonly number[],
): ReadonlySet<number> {
  const next = new Set<number>()
  for (const p of prev) {
    if (
      pinnedA.has(p)
      || pinnedB.has(p)
      || Math.abs(p - center) <= PAGE_CACHE_WINDOW_RADIUS
    ) {
      next.add(p)
    }
  }
  for (const p of additions) {
    next.add(p)
  }
  if (next.size === prev.size) {
    for (const p of next) {
      if (!prev.has(p)) return next
    }
    return prev
  }
  return next
}

interface SetupCommandBoxProps {
  readonly command: string
}

function SetupCommandBox({ command }: SetupCommandBoxProps) {
  const [copied, setCopied] = useState(false)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (timerRef.current !== null) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
    }
  }, [])

  const handleCopy = useCallback(() => {
    void copyToClipboard(command).then((ok) => {
      if (!mountedRef.current) return
      if (!ok) {
        pushShellToast(tCommon('clipboardUnsupported'), 'warning')
        return
      }
      setCopied(true)
      if (timerRef.current !== null) clearTimeout(timerRef.current)
      timerRef.current = setTimeout(() => {
        timerRef.current = null
        setCopied(false)
      }, 1800)
    })
  }, [command])

  return html`
    <div className="dpv-command-row">
      <code className="dpv-command-code">${command}</code>
      <button type="button" className="dpv-btn" aria-live="polite" onClick=${handleCopy}>
        ${copied ? '복사됨' : '명령 복사'}
      </button>
    </div>
  `
}

/* -------------------------------------------------------------------------- */
/* <DocumentPreviewCard>                                                      */
/* -------------------------------------------------------------------------- */

export interface DocumentPreviewCardProps {
  readonly attachment: AttachmentRef
  readonly onOpenViewer?: (attachment: AttachmentRef) => void
  readonly onImportedDraft?: (result: Extract<DraftImportResult, { readonly status: 'imported' }>) => void
  readonly publishEdited?: PublishEditedCopy
  readonly onHwpSaved?: (saved: AttachmentRef, caption: string) => void
  readonly hwpStudioUrl?: string
  readonly fetchImpl?: typeof fetch
}

type CardRenditionState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'outcome'; readonly outcome: DocumentRenditionOutcome }
  | { readonly kind: 'error'; readonly message: string }

type CardImportNotice =
  | null
  | { readonly kind: 'draft_open_failed'; readonly artifact: PublishedArtifactSummary; readonly message: string }
  | { readonly kind: 'image_missing'; readonly message: string; readonly setupCommand: string }
  | { readonly kind: 'error'; readonly message: string }

function defaultImportTitleForAttachment(attachment: AttachmentRef): string | undefined {
  const raw = attachment.filename?.trim()
  if (!raw) return undefined
  const dot = raw.lastIndexOf('.')
  const stem = dot > 0 ? raw.slice(0, dot).trim() : raw
  return stem || raw
}

export function DocumentPreviewCard({
  attachment,
  onOpenViewer,
  onImportedDraft,
  publishEdited,
  onHwpSaved,
  hwpStudioUrl,
  fetchImpl,
}: DocumentPreviewCardProps) {
  const importAttachmentId = attachment.attachment_id || attachment.id
  const session = authSession.value
  const canPreview = !isSharedWorkspaceReadOnly(session)
  const canImportToDraft = canManageWorkspaceContent(session)
  const docFormat = documentFormatOfMime(attachment.mime_type) ?? documentFormatOfFilename(attachment.filename)
  const isHwpEditable = (docFormat === 'hwp' || docFormat === 'hwpx') && canWriteWorkspaceContent(session)
  const isExcelEditable = docFormat === 'xlsx' && canWriteWorkspaceContent(session)

  const [hostRef, inView] = useInViewOnce<HTMLElement>()
  const [state, setState] = useState<CardRenditionState>(() =>
    canPreview && inView ? { kind: 'loading' } : { kind: 'idle' },
  )
  const [thumbUrl, setThumbUrl] = useState<string | null>(null)
  const [reloadSeq, setReloadSeq] = useState(0)
  const [downloadError, setDownloadError] = useState<string | null>(null)
  const [downloadingOrig, setDownloadingOrig] = useState(false)
  const [importingDraft, setImportingDraft] = useState(false)
  const [importNotice, setImportNotice] = useState<CardImportNotice>(null)
  const [hwpEditorOpen, setHwpEditorOpen] = useState(false)
  usePinVirtualRow(hwpEditorOpen)
  const [hwpEditorLoading, setHwpEditorLoading] = useState(false)
  const [hwpEditorError, setHwpEditorError] = useState<string | null>(null)
  const [hwpStudioNotice, setHwpStudioNotice] = useState<{ readonly title: string; readonly detail: string } | null>(null)
  const [resolvedHwpStudioUrl, setResolvedHwpStudioUrl] = useState<string | null>(null)
  const [HwpModalComp, setHwpModalComp] = useState<ComponentType<HwpEditorModalProps> | null>(null)
  const [epoch, setEpoch] = useState(() => sessionEpoch.peek())
  const mountedRef = useRef(true)
  const draftImportRef = useRef<AbortController | null>(null)
  const downloadOrigRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setDownloadingOrig(false)
    setDownloadError(null)
    return () => {
      // The person asked for this file: let it finish saving. Dropping the ref
      // only stops the late answer from touching the next document's state.
      downloadOrigRef.current = null
    }
  }, [attachment.attachment_id, attachment.url, epoch])

  // Retire the previous attachment's import as soon as the card is replaced.
  useLayoutEffect(() => {
    const retireImport = () => {
      const activeImport = draftImportRef.current
      draftImportRef.current = null
      activeImport?.abort()
    }
    const unsubscribe = sessionEpoch.subscribe((next) => {
      retireImport()
      setEpoch(next)
      setImportingDraft(false)
      setImportNotice(null)
    })
    return () => {
      unsubscribe()
      retireImport()
    }
  }, [importAttachmentId])

  useEffect(() => {
    if (!isHwpEditable && hwpEditorOpen) {
      setHwpEditorOpen(false)
    }
  }, [isHwpEditable, hwpEditorOpen])

  useEffect(() => {
    if (!canPreview || !inView) {
      setState({ kind: 'idle' })
      setThumbUrl((prev) => {
        safeRevokeObjectUrl(prev)
        return null
      })
      return undefined
    }
    const controller = new AbortController()
    let activeThumbUrl: string | null = null
    setState({ kind: 'loading' })
    setThumbUrl((prev) => {
      safeRevokeObjectUrl(prev)
      return null
    })

    void (async () => {
      const res = await fetchDocumentRendition(attachment, {
        signal: controller.signal,
        fetchImpl,
      })
      if (controller.signal.aborted) return
      if (!res.ok) {
        if (res.error.kind === 'aborted') return
        setState({ kind: 'error', message: res.error.message })
        return
      }
      setState({ kind: 'outcome', outcome: res.value })

      if (res.value.status === 'rendered') {
        const pageRes = await fetchDocumentPageBlob(attachment, 1, {
          maxPx: CARD_THUMB_MAX_PX,
          signal: controller.signal,
          fetchImpl,
        })
        if (controller.signal.aborted) return
        if (pageRes.ok && typeof URL !== 'undefined' && typeof URL.createObjectURL === 'function') {
          activeThumbUrl = URL.createObjectURL(pageRes.value.blob)
          setThumbUrl(activeThumbUrl)
        }
      }
    })()

    return () => {
      controller.abort()
      safeRevokeObjectUrl(activeThumbUrl)
    }
  }, [attachment.attachment_id, attachment.url, canPreview, inView, epoch, reloadSeq, fetchImpl])

  const badge = documentFormatBadge(attachment.mime_type, attachment.filename)
  const displayName = attachment.filename?.trim() || attachment.attachment_id

  const handleOpen = useCallback(() => {
    if (isSharedWorkspaceReadOnly(authSession.peek())) return
    if (onOpenViewer) onOpenViewer(attachment)
    else openDocumentPageViewer(attachment)
  }, [attachment, onOpenViewer])

  const handleDownloadOriginal = useCallback(async () => {
    if (downloadOrigRef.current !== null) return
    const controller = new AbortController()
    downloadOrigRef.current = controller
    setDownloadError(null)
    setDownloadingOrig(true)
    try {
      const res = await downloadAttachment(attachment, {
        signal: controller.signal,
        fetchImpl,
      })
      if (!mountedRef.current || controller.signal.aborted || downloadOrigRef.current !== controller) return
      if (!res.ok && res.error.kind !== 'aborted') {
        setDownloadError(res.error.message)
      }
    } catch (err) {
      if (!mountedRef.current || controller.signal.aborted || downloadOrigRef.current !== controller) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setDownloadError(err instanceof Error ? err.message : '파일을 다운로드하지 못했습니다.')
      }
    } finally {
      if (downloadOrigRef.current === controller) {
        downloadOrigRef.current = null
        if (mountedRef.current && !controller.signal.aborted) {
          setDownloadingOrig(false)
        }
      }
    }
  }, [attachment, fetchImpl])

  const handleImportToDraft = useCallback(async () => {
    const canImport = () => {
      const currentSession = authSession.peek()
      return isEpochCurrent(epoch) && canManageWorkspaceContent(currentSession)
    }
    if (draftImportRef.current !== null || !canImport()) return

    const controller = new AbortController()
    draftImportRef.current = controller
    const ownsImport = () => draftImportRef.current === controller && canImport()
    setImportingDraft(true)
    setImportNotice(null)
    try {
      const { importDocumentToArtifactDraft } = await import('../../api/artifact-drafts')
      if (!ownsImport()) return
      const res = await importDocumentToArtifactDraft(
        {
          attachment_id: importAttachmentId,
          title: defaultImportTitleForAttachment(attachment),
        },
        { fetchImpl, signal: controller.signal },
      )
      if (!ownsImport()) return
      if (!res.ok) {
        setImportNotice({ kind: 'error', message: res.error.message })
        pushShellToast(res.error.message, 'error')
        return
      }
      const outcome = res.value
      switch (outcome.status) {
        case 'imported':
          pushShellToast(`「${outcome.artifact.title}」 초안으로 가져왔습니다.`, 'success')
          if (onImportedDraft) {
            onImportedDraft(outcome)
          } else {
            navigate(`${entityPath(ROUTE.knowledgeArtifacts, outcome.artifact.id)}?open_draft=1`)
          }
          break
        case 'draft_open_failed':
          setImportNotice({ kind: 'draft_open_failed', artifact: outcome.artifact, message: outcome.message })
          break
        case 'image_missing':
          setImportNotice({
            kind: 'image_missing',
            message: outcome.message || DOCUMENT_RENDERER_MISSING_MESSAGE,
            setupCommand: outcome.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND,
          })
          pushShellToast(outcome.message || DOCUMENT_RENDERER_MISSING_MESSAGE, 'warning')
          break
        case 'attachment_not_found':
        case 'unsupported_import_format':
        case 'empty_document':
        case 'document_refused':
        case 'renderer_unavailable':
          setImportNotice({ kind: 'error', message: outcome.message })
          pushShellToast(outcome.message, 'error')
          break
      }
    } catch (err) {
      if (!ownsImport()) return
      const message = err instanceof Error && err.message ? err.message : '초안 가져오기에 실패했습니다.'
      setImportNotice({ kind: 'error', message })
      pushShellToast(message, 'error')
    } finally {
      if (draftImportRef.current === controller) {
        draftImportRef.current = null
        if (isEpochCurrent(epoch)) setImportingDraft(false)
      }
    }
  }, [attachment, epoch, fetchImpl, importAttachmentId, onImportedDraft])

  const handleOpenHwpEditor = useCallback(() => {
    const curSession = authSession.peek()
    if (!canWriteWorkspaceContent(curSession)) return
    const resolution = resolveSameOriginHwpStudioUrl(hwpStudioUrl)
    if (resolution.kind !== 'same_origin') {
      setHwpEditorOpen(false)
      setHwpEditorError(null)
      setHwpStudioNotice(describeHwpStudioUrlRejection(resolution))
      return
    }
    setHwpStudioNotice(null)
    setHwpEditorError(null)
    setResolvedHwpStudioUrl(resolution.studioUrl)
    if (HwpModalComp) {
      setHwpEditorOpen(true)
      return
    }
    setHwpEditorLoading(true)
    void import('./hwp-editor-modal')
      .then((mod) => {
        if (!mountedRef.current) return
        setHwpModalComp(() => mod.HwpEditorModal)
        setHwpEditorLoading(false)
        if (isEpochCurrent(epoch) && canWriteWorkspaceContent(authSession.peek())) setHwpEditorOpen(true)
      })
      .catch((cause) => {
        if (!mountedRef.current) return
        setHwpEditorLoading(false)
        setHwpEditorError(
          cause instanceof Error ? cause.message : 'HWP 편집기 모듈을 불러오지 못했습니다.',
        )
      })
  }, [HwpModalComp, epoch, hwpStudioUrl])

  const rendered = canPreview && state.kind === 'outcome' && state.outcome.status === 'rendered'
    ? state.outcome.rendition
    : null
  const refused = canPreview && state.kind === 'outcome' && state.outcome.status === 'refused'
    ? state.outcome.refusal
    : null
  const unavailable = canPreview && state.kind === 'outcome' && state.outcome.status === 'unavailable'
    ? state.outcome.unavailable
    : null
  const canOpenViewer = canPreview && (rendered !== null || state.kind === 'idle')

  return html`
    <article
      ref=${hostRef}
      className="dpv-card"
      data-testid="document-preview-card"
      data-attachment-id=${attachment.attachment_id}
    >
      <div className="dpv-card-main">
        <button
          type="button"
          className="dpv-card-thumb-btn"
          aria-label=${canPreview ? `${displayName} 페이지 보기` : displayName}
          disabled=${!canOpenViewer}
          onClick=${handleOpen}
        >
          ${canPreview && thumbUrl
            ? html`<img className="dpv-card-thumb-img" src=${thumbUrl} alt=${`${displayName} 1쪽 미리보기`} loading="lazy" decoding="async" />`
            : html`<span>${canPreview && state.kind === 'loading' ? '…' : badge}</span>`}
        </button>

        <div className="dpv-card-body">
          <div className="dpv-card-header">
            <span className="dpv-format-badge">${badge}</span>
            <span className="dpv-card-filename" title=${displayName}>${displayName}</span>
          </div>

          <div className="dpv-card-meta">
            <span>${documentAttachmentMeta(attachment)}</span>
            ${rendered && html`<span>${rendered.page_count}쪽</span>`}
            ${canPreview && state.kind === 'idle' && html`<span>화면에 보이면 미리보기 준비…</span>`}
            ${canPreview && state.kind === 'loading' && html`<span>문서 미리보기 준비 중…</span>`}
          </div>

          <div className="dpv-card-actions">
            ${canOpenViewer && html`
              <button type="button" className="dpv-btn dpv-btn--primary" onClick=${handleOpen}>
                페이지 보기
              </button>
            `}
            ${canImportToDraft && importNotice?.kind !== 'draft_open_failed' && html`
              <button
                type="button"
                className="dpv-btn"
                data-testid="dpv-import-draft-btn"
                disabled=${importingDraft}
                onClick=${() => void handleImportToDraft()}
              >
                ${importingDraft ? '가져오는 중…' : '초안으로 가져오기'}
              </button>
            `}
            ${isHwpEditable && html`
              <button
                type="button"
                className="dpv-btn"
                data-testid="dpv-edit-hwp-btn"
                disabled=${hwpEditorLoading}
                onClick=${handleOpenHwpEditor}
              >
                ${hwpEditorLoading ? '편집기 불러오는 중…' : 'HWP 편집'}
              </button>
            `}
            ${isExcelEditable && inView && html`
              <${ExcelEditButton} attachment=${attachment} publishEdited=${publishEdited} fetchImpl=${fetchImpl} />
            `}
            <button
              type="button"
              className="dpv-btn"
              disabled=${downloadingOrig}
              onClick=${() => void handleDownloadOriginal()}
            >
              ${downloadingOrig ? '다운로드 중…' : '원본 다운로드'}
            </button>
            <${DocumentAttachmentCopyButtons} attachment=${attachment} buttonClass="dpv-btn" />
            ${canPreview && (state.kind === 'error' || (unavailable && unavailable.kind !== 'image_missing')) && html`
              <button
                type="button"
                className="dpv-btn"
                onClick=${() => setReloadSeq((n) => n + 1)}
              >
                다시 시도
              </button>
            `}
          </div>
        </div>
      </div>

      ${unavailable && unavailable.kind === 'image_missing' && html`
        <div className="dpv-banner dpv-banner--warn" role="status" data-testid="document-renderer-missing">
          <div className="dpv-banner-title">${DOCUMENT_RENDERER_MISSING_MESSAGE}</div>
          <div className="dpv-banner-detail">설치 후 다시 열면 페이지 미리보기와 PDF 변환을 사용할 수 있습니다.</div>
          <${SetupCommandBox} command=${unavailable.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND} />
        </div>
      `}

      ${unavailable && unavailable.kind !== 'image_missing' && html`
        <div className="dpv-banner dpv-banner--err" role="alert">
          <div className="dpv-banner-title">${unavailableMessage(unavailable).title}</div>
          <div className="dpv-banner-detail">${unavailableMessage(unavailable).detail}</div>
        </div>
      `}

      ${refused && html`
        <div className="dpv-banner dpv-banner--err" role="alert" data-testid="document-refused-banner">
          <div className="dpv-banner-title">${refusalMessage(refused).title}</div>
          <div className="dpv-banner-detail">${refusalMessage(refused).detail}</div>
        </div>
      `}

      ${canPreview && state.kind === 'error' && html`
        <div className="dpv-banner dpv-banner--err" role="alert">
          <div className="dpv-banner-title">문서 변환 상태를 불러오지 못했습니다</div>
          <div className="dpv-banner-detail">${state.message}</div>
        </div>
      `}

      ${canImportToDraft && importNotice?.kind === 'draft_open_failed' && html`
        <div className="dpv-banner dpv-banner--warn" role="status">
          <div className="dpv-banner-title">문서는 발행됐지만 초안을 열지 못했습니다</div>
          <div className="dpv-banner-detail">${importNotice.message}</div>
          <button
            type="button"
            className="dpv-btn"
            onClick=${() => navigate(`${entityPath(ROUTE.knowledgeArtifacts, importNotice.artifact.id)}?open_draft=1`)}
          >발행된 문서에서 초안 열기</button>
        </div>
      `}

      ${canImportToDraft && importNotice?.kind === 'image_missing' && html`
        <div className="dpv-banner dpv-banner--warn" role="status" data-testid="dpv-import-error">
          <div className="dpv-banner-title">${importNotice.message}</div>
          <${SetupCommandBox} command=${importNotice.setupCommand} />
        </div>
      `}

      ${canImportToDraft && importNotice?.kind === 'error' && html`
        <div className="dpv-banner dpv-banner--err" role="alert" data-testid="dpv-import-error">
          <div className="dpv-banner-title">초안으로 가져오지 못했습니다</div>
          <div className="dpv-banner-detail">${importNotice.message}</div>
        </div>
      `}

      ${isHwpEditable && hwpStudioNotice && html`
        <div className="dpv-banner dpv-banner--warn" role="status" data-testid="hwp-studio-unconfigured-notice">
          <div className="dpv-banner-title">${hwpStudioNotice.title}</div>
          <div className="dpv-banner-detail">${hwpStudioNotice.detail}</div>
        </div>
      `}

      ${isHwpEditable && hwpEditorError && html`
        <div className="dpv-banner dpv-banner--err" role="alert" data-testid="dpv-hwp-editor-error">
          <div className="dpv-banner-detail">${hwpEditorError}</div>
        </div>
      `}

      ${downloadError && html`
        <div className="dpv-banner dpv-banner--err" role="alert">
          <div className="dpv-banner-detail">${downloadError}</div>
        </div>
      `}

      ${hwpEditorOpen && HwpModalComp && isHwpEditable && resolvedHwpStudioUrl && html`
        <${HwpModalComp}
          attachment=${attachment}
          publishEdited=${publishEdited}
          onSaved=${onHwpSaved}
          studioUrl=${resolvedHwpStudioUrl}
          fetchImpl=${fetchImpl}
          onClose=${() => setHwpEditorOpen(false)}
        />
      `}
    </article>
  `
}

/* -------------------------------------------------------------------------- */
/* <DocumentPageSlot>: Lazy page image loader inside the modal                */
/* -------------------------------------------------------------------------- */

interface DocumentPageSlotProps {
  readonly attachment: AttachmentRef
  readonly rendition: DocumentRendition
  readonly pageNumber: number
  readonly visible: boolean
  readonly epoch: number
  readonly limiter: PageFetchLimiter
  readonly fetchImpl?: typeof fetch
  readonly slotRef: (el: HTMLElement | null) => void
}

type PageLoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly url: string }
  | { readonly kind: 'error'; readonly message: string }

function DocumentPageSlot({
  attachment,
  rendition,
  pageNumber,
  visible,
  epoch,
  limiter,
  fetchImpl,
  slotRef,
}: DocumentPageSlotProps) {
  const [loadState, setLoadState] = useState<PageLoadState>({ kind: 'idle' })
  const [retrySeq, setRetrySeq] = useState(0)

  useEffect(() => {
    if (!visible) {
      setLoadState({ kind: 'idle' })
      return undefined
    }
    const controller = new AbortController()
    let activeUrl: string | null = null
    setLoadState({ kind: 'loading' })

    void (async () => {
      let release: (() => void) | null = null
      try {
        release = await limiter.acquire(controller.signal)
        if (controller.signal.aborted) return
        const res = await fetchDocumentPageBlob(attachment, pageNumber, {
          maxPx: PAGE_VIEWER_MAX_PX,
          signal: controller.signal,
          fetchImpl,
        })
        if (controller.signal.aborted) return
        if (!res.ok) {
          if (res.error.kind === 'aborted') return
          setLoadState({ kind: 'error', message: res.error.message })
          return
        }
        if (typeof URL !== 'undefined' && typeof URL.createObjectURL === 'function') {
          activeUrl = URL.createObjectURL(res.value.blob)
          setLoadState({ kind: 'ready', url: activeUrl })
        } else {
          setLoadState({ kind: 'error', message: '브라우저가 이미지 객체 URL을 지원하지 않습니다.' })
        }
      } catch {
        // Aborted while waiting for a concurrency slot.
      } finally {
        release?.()
      }
    })()

    return () => {
      controller.abort()
      safeRevokeObjectUrl(activeUrl)
    }
  }, [attachment.attachment_id, attachment.url, pageNumber, visible, epoch, limiter, retrySeq, fetchImpl])

  const landscape = isPageLandscape(rendition, pageNumber)
  const frameClass = landscape
    ? 'dpv-page-frame dpv-page-frame--landscape'
    : 'dpv-page-frame dpv-page-frame--portrait'

  return html`
    <section
      className="dpv-page-slot"
      data-page=${String(pageNumber)}
      data-testid=${`document-page-slot-${pageNumber}`}
      ref=${slotRef}
    >
      <div className="dpv-page-label">${pageNumber} / ${rendition.page_count}쪽</div>
      <div className=${frameClass}>
        ${loadState.kind === 'ready' && html`
          <img
            className="dpv-page-img"
            src=${loadState.url}
            alt=${`${attachment.filename ?? '문서'} ${pageNumber}쪽`}
            decoding="async"
          />
        `}
        ${loadState.kind === 'loading' && html`
          <div className="dpv-page-placeholder">${pageNumber}쪽 불러오는 중…</div>
        `}
        ${loadState.kind === 'idle' && html`
          <div className="dpv-page-placeholder">${pageNumber}쪽 대기 중</div>
        `}
        ${loadState.kind === 'error' && html`
          <div className="dpv-page-placeholder">
            <span role="alert">${pageNumber}쪽을 불러오지 못했습니다: ${loadState.message}</span>
            <button type="button" className="dpv-btn" onClick=${() => setRetrySeq((n) => n + 1)}>
              다시 불러오기
            </button>
          </div>
        `}
      </div>
    </section>
  `
}

/* -------------------------------------------------------------------------- */
/* <DocumentPageViewerModal>                                                  */
/* -------------------------------------------------------------------------- */

export interface DocumentPageViewerModalProps {
  readonly attachment: AttachmentRef
  readonly onClose: () => void
  readonly fetchImpl?: typeof fetch
}

type ModalTextState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly markdown: string }
  | { readonly kind: 'error'; readonly message: string }

export function DocumentPageViewerModal({
  attachment,
  onClose,
  fetchImpl,
}: DocumentPageViewerModalProps) {
  const canPreview = !isSharedWorkspaceReadOnly(authSession.value)
  const [state, setState] = useState<CardRenditionState>({ kind: 'loading' })
  const [reloadSeq, setReloadSeq] = useState(0)
  const [currentPage, setCurrentPage] = useState(1)
  const [visiblePages, setVisiblePages] = useState<ReadonlySet<number>>(() => new Set([1]))
  const [showText, setShowText] = useState(false)
  const [textState, setTextState] = useState<ModalTextState>({ kind: 'idle' })
  const [textReloadSeq, setTextReloadSeq] = useState(0)
  const [actionError, setActionError] = useState<string | null>(null)
  const [downloadingOrig, setDownloadingOrig] = useState(false)
  const [downloadingPdf, setDownloadingPdf] = useState(false)
  const [epoch, setEpoch] = useState(() => sessionEpoch.peek())

  const mountedRef = useRef(true)
  const downloadOrigRef = useRef<AbortController | null>(null)
  const downloadPdfRef = useRef<AbortController | null>(null)
  const dialogRef = useRef<HTMLDivElement | null>(null)
  const backdrop = useBackdropPress(onClose)
  const viewportRef = useRef<HTMLDivElement | null>(null)
  const slotElementsRef = useRef<Map<number, HTMLElement>>(new Map())
  const prefetchPagesRef = useRef<Set<number>>(new Set([1]))
  const visibleOverlapRef = useRef<Map<number, number>>(new Map())
  const currentPageRef = useRef<number>(1)
  const textLoadedKeyRef = useRef<string | null>(null)
  const limiterRef = useRef<PageFetchLimiter | null>(null)
  if (limiterRef.current === null) {
    limiterRef.current = createPageFetchLimiter(MAX_CONCURRENT_PAGE_FETCHES)
  }

  useEffect(() => sessionEpoch.subscribe((next) => setEpoch(next)), [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setDownloadingOrig(false)
    setDownloadingPdf(false)
    setActionError(null)
    return () => {
      // The person asked for this file: let it finish saving. Dropping the ref
      // only stops the late answer from touching the next document's state.
      downloadOrigRef.current = null
      downloadPdfRef.current = null
    }
  }, [attachment.attachment_id, attachment.url, epoch])

  useFocusScope({ containerRef: dialogRef, active: true, initialFocus: 'container' })

  useShortcutHandler(
    'modal',
    (event) => {
      if (!isDismissEscape(event)) return false
      event.preventDefault()
      onClose()
      return true
    },
    {
      id: 'knowledge:document-page-viewer',
      allowInEditable: true,
      excludeModalElement: () => dialogRef.current,
    },
  )

  useEffect(() => {
    if (!canPreview) return undefined
    const controller = new AbortController()
    setState({ kind: 'loading' })
    currentPageRef.current = 1
    setCurrentPage(1)
    setVisiblePages(new Set([1]))
    setShowText(false)
    textLoadedKeyRef.current = null
    setTextState({ kind: 'idle' })
    setActionError(null)

    void fetchDocumentRendition(attachment, {
      signal: controller.signal,
      fetchImpl,
    }).then((res) => {
      if (controller.signal.aborted) return
      if (!res.ok) {
        if (res.error.kind === 'aborted') return
        setState({ kind: 'error', message: res.error.message })
        return
      }
      setState({ kind: 'outcome', outcome: res.value })
    })

    return () => controller.abort()
  }, [attachment.attachment_id, attachment.url, canPreview, epoch, reloadSeq, fetchImpl])

  const rendered = canPreview && state.kind === 'outcome' && state.outcome.status === 'rendered'
    ? state.outcome.rendition
    : null
  const refused = canPreview && state.kind === 'outcome' && state.outcome.status === 'refused'
    ? state.outcome.refusal
    : null
  const unavailable = canPreview && state.kind === 'outcome' && state.outcome.status === 'unavailable'
    ? state.outcome.unavailable
    : null

  // Decouple prefetch lazy-loading (320px margin) from active-page tracking (0px viewport overlap)
  // so pages still inside the prefetch margin never pull currentPage backward.
  useEffect(() => {
    if (!rendered) return
    prefetchPagesRef.current = new Set([1])
    visibleOverlapRef.current = new Map()
    if (typeof IntersectionObserver === 'undefined') {
      const initial = new Set<number>()
      for (let i = 1; i <= rendered.page_count; i += 1) initial.add(i)
      setVisiblePages(initial)
      return
    }
    const readPageNumber = (target: Element): number | null => {
      const raw = target.getAttribute('data-page')
      const num = raw ? Number(raw) : NaN
      return Number.isInteger(num) && num >= 1 ? num : null
    }
    const prefetchObserver = new IntersectionObserver(
      (entries) => {
        const newlyPrefetched: number[] = []
        for (const entry of entries) {
          const num = readPageNumber(entry.target)
          if (num === null) continue
          if (entry.isIntersecting) {
            prefetchPagesRef.current.add(num)
            newlyPrefetched.push(num)
          } else {
            prefetchPagesRef.current.delete(num)
          }
        }
        if (newlyPrefetched.length > 0) {
          setVisiblePages((prev) =>
            updateVisiblePageWindow(
              prev,
              currentPageRef.current,
              prefetchPagesRef.current,
              visibleOverlapRef.current,
              newlyPrefetched,
            ),
          )
        }
      },
      {
        root: viewportRef.current,
        rootMargin: PAGE_PREFETCH_ROOT_MARGIN,
        threshold: 0.05,
      },
    )
    const activePageObserver = new IntersectionObserver(
      (entries) => {
        const newlyActive: number[] = []
        for (const entry of entries) {
          const num = readPageNumber(entry.target)
          if (num === null) continue
          const overlap = entryVisibleOverlap(entry)
          if (overlap > 0) {
            visibleOverlapRef.current.set(num, overlap)
            newlyActive.push(num)
          } else {
            visibleOverlapRef.current.delete(num)
          }
        }
        const activePage = pickActivePage(visibleOverlapRef.current)
        if (activePage !== null) {
          currentPageRef.current = activePage
          setCurrentPage(activePage)
        }
        if (newlyActive.length > 0 || activePage !== null) {
          const center = activePage ?? currentPageRef.current
          setVisiblePages((prev) =>
            updateVisiblePageWindow(
              prev,
              center,
              prefetchPagesRef.current,
              visibleOverlapRef.current,
              newlyActive,
            ),
          )
        }
      },
      {
        root: viewportRef.current,
        rootMargin: '0px',
        threshold: ACTIVE_PAGE_THRESHOLDS,
      },
    )

    for (const el of slotElementsRef.current.values()) {
      prefetchObserver.observe(el)
      activePageObserver.observe(el)
    }

    return () => {
      prefetchObserver.disconnect()
      activePageObserver.disconnect()
    }
  }, [rendered])

  // Load extracted Markdown text lazily when toggled open (non-PDF documents only).
  useEffect(() => {
    if (!showText || !rendered || rendered.text.kind !== 'extracted') {
      return
    }
    const loadKey = `${attachment.attachment_id}:${epoch}:${reloadSeq}:${textReloadSeq}`
    if (textLoadedKeyRef.current === loadKey) {
      return
    }
    const controller = new AbortController()
    setTextState({ kind: 'loading' })
    void fetchDocumentText(attachment, { signal: controller.signal, fetchImpl }).then((res) => {
      if (controller.signal.aborted) return
      if (!res.ok) {
        if (res.error.kind === 'aborted') return
        setTextState({ kind: 'error', message: res.error.message })
        return
      }
      textLoadedKeyRef.current = loadKey
      setTextState({ kind: 'ready', markdown: res.value })
    })
    return () => controller.abort()
  }, [showText, rendered, attachment.attachment_id, attachment.url, epoch, reloadSeq, textReloadSeq, fetchImpl])

  const jumpToPage = useCallback(
    (targetPage: number) => {
      if (!rendered) return
      const clamped = Math.max(1, Math.min(rendered.page_count, targetPage))
      currentPageRef.current = clamped
      setCurrentPage(clamped)
      setVisiblePages((prev) => {
        const next = new Set<number>()
        for (const p of prev) {
          if (Math.abs(p - clamped) <= PAGE_CACHE_WINDOW_RADIUS) next.add(p)
        }
        next.add(clamped)
        return next
      })
      const el = slotElementsRef.current.get(clamped)
      if (el && typeof el.scrollIntoView === 'function') {
        el.scrollIntoView({
          behavior: 'auto',
          block: 'start',
        })
      }
    },
    [rendered],
  )

  const handleDownloadOriginal = useCallback(async () => {
    if (downloadOrigRef.current !== null) return
    const controller = new AbortController()
    downloadOrigRef.current = controller
    setActionError(null)
    setDownloadingOrig(true)
    try {
      const res = await downloadAttachment(attachment, {
        signal: controller.signal,
        fetchImpl,
      })
      if (!mountedRef.current || controller.signal.aborted || downloadOrigRef.current !== controller) return
      if (!res.ok && res.error.kind !== 'aborted') {
        setActionError(res.error.message)
      }
    } catch (err) {
      if (!mountedRef.current || controller.signal.aborted || downloadOrigRef.current !== controller) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setActionError(err instanceof Error ? err.message : '파일을 다운로드하지 못했습니다.')
      }
    } finally {
      if (downloadOrigRef.current === controller) {
        downloadOrigRef.current = null
        if (mountedRef.current && !controller.signal.aborted) {
          setDownloadingOrig(false)
        }
      }
    }
  }, [attachment, fetchImpl])

  const handleDownloadPdf = useCallback(async () => {
    if (isSharedWorkspaceReadOnly(authSession.peek())) return
    if (downloadPdfRef.current !== null) return
    const controller = new AbortController()
    downloadPdfRef.current = controller
    setActionError(null)
    setDownloadingPdf(true)
    try {
      const res = await downloadDocumentRenditionPdf(attachment, {
        signal: controller.signal,
        fetchImpl,
      })
      if (!mountedRef.current || controller.signal.aborted || downloadPdfRef.current !== controller) return
      if (!res.ok && res.error.kind !== 'aborted') {
        setActionError(res.error.message)
      }
    } catch (err) {
      if (!mountedRef.current || controller.signal.aborted || downloadPdfRef.current !== controller) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setActionError(err instanceof Error ? err.message : 'PDF를 다운로드하지 못했습니다.')
      }
    } finally {
      if (downloadPdfRef.current === controller) {
        downloadPdfRef.current = null
        if (mountedRef.current && !controller.signal.aborted) {
          setDownloadingPdf(false)
        }
      }
    }
  }, [attachment, fetchImpl])

  const badge = documentFormatBadge(attachment.mime_type, attachment.filename)
  const displayName = attachment.filename?.trim() || attachment.attachment_id
  const hasExtractedText = rendered !== null && rendered.text.kind === 'extracted'

  const pageNumbers = rendered
    ? Array.from({ length: rendered.page_count }, (_, idx) => idx + 1)
    : []

  return html`
    <div
      className="dpv-overlay"
      data-testid="document-page-viewer-overlay"
      ...${backdrop}
    >
      <div
        className="dpv-dialog"
        role="dialog"
        aria-modal="true"
        aria-label=${`${displayName} 문서 페이지 보기`}
        tabIndex=${-1}
        ref=${dialogRef}
        data-testid="document-page-viewer-dialog"
      >
        <header className="dpv-modal-header">
          <div className="dpv-modal-title-group">
            <span className="dpv-format-badge">${badge}</span>
            <h2 className="dpv-modal-title" title=${displayName}>${displayName}</h2>
          </div>

          <div className="dpv-modal-controls">
            ${rendered && html`
              <div className="dpv-page-nav" aria-label="페이지 이동">
                <button
                  type="button"
                  className="dpv-btn"
                  disabled=${currentPage <= 1}
                  onClick=${() => jumpToPage(currentPageRef.current - 1)}
                >
                  이전
                </button>
                <span className="dpv-page-counter" data-testid="dpv-page-counter">
                  ${currentPage} / ${rendered.page_count}쪽
                </span>
                <button
                  type="button"
                  className="dpv-btn"
                  disabled=${currentPage >= rendered.page_count}
                  onClick=${() => jumpToPage(currentPageRef.current + 1)}
                >
                  다음
                </button>
              </div>
            `}

            ${hasExtractedText && html`
              <button
                type="button"
                className=${showText ? 'dpv-btn dpv-btn--active' : 'dpv-btn'}
                aria-pressed=${showText}
                onClick=${() => setShowText((v) => !v)}
              >
                추출 텍스트
              </button>
            `}

            ${rendered && html`
              <button
                type="button"
                className="dpv-btn"
                disabled=${downloadingPdf}
                onClick=${() => void handleDownloadPdf()}
              >
                ${downloadingPdf ? 'PDF 준비 중…' : 'PDF 다운로드'}
              </button>
            `}

            <button
              type="button"
              className="dpv-btn"
              disabled=${downloadingOrig}
              onClick=${() => void handleDownloadOriginal()}
            >
              ${downloadingOrig ? '다운로드 중…' : '원본 다운로드'}
            </button>

            <button
              type="button"
              className="dpv-btn"
              aria-label="페이지 보기 닫기"
              onClick=${onClose}
            >
              닫기
            </button>
          </div>
        </header>

        ${actionError && html`
          <div className="dpv-modal-status-bar">
            <div className="dpv-banner dpv-banner--err" role="alert">
              <div className="dpv-banner-detail">${actionError}</div>
            </div>
          </div>
        `}

        <div className="dpv-modal-workspace">
          ${!canPreview && html`
            <div className="dpv-empty-center">
              <p>공유 문서는 원본을 내려받아 볼 수 있습니다.</p>
            </div>
          `}
          ${canPreview && state.kind === 'loading' && html`
            <div className="dpv-empty-center">
              <div className="dpv-page-placeholder">문서 페이지를 준비하는 중입니다…</div>
            </div>
          `}

          ${unavailable && unavailable.kind === 'image_missing' && html`
            <div className="dpv-empty-center">
              <div className="dpv-banner dpv-banner--warn" role="status" data-testid="document-renderer-missing">
                <div className="dpv-banner-title">${DOCUMENT_RENDERER_MISSING_MESSAGE}</div>
                <div className="dpv-banner-detail">호스트에서 아래 명령으로 문서 변환기 이미지를 설치해 주세요.</div>
                <${SetupCommandBox} command=${unavailable.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND} />
              </div>
            </div>
          `}

          ${unavailable && unavailable.kind !== 'image_missing' && html`
            <div className="dpv-empty-center">
              <div className="dpv-banner dpv-banner--err">
                <div role="alert">
                  <div className="dpv-banner-title">${unavailableMessage(unavailable).title}</div>
                  <div className="dpv-banner-detail">${unavailableMessage(unavailable).detail}</div>
                </div>
                <div>
                  <button type="button" className="dpv-btn" onClick=${() => setReloadSeq((n) => n + 1)}>
                    다시 시도
                  </button>
                </div>
              </div>
            </div>
          `}

          ${refused && html`
            <div className="dpv-empty-center">
              <div className="dpv-banner dpv-banner--err" role="alert">
                <div className="dpv-banner-title">${refusalMessage(refused).title}</div>
                <div className="dpv-banner-detail">${refusalMessage(refused).detail}</div>
              </div>
            </div>
          `}

          ${canPreview && state.kind === 'error' && html`
            <div className="dpv-empty-center">
              <div className="dpv-banner dpv-banner--err">
                <div role="alert">
                  <div className="dpv-banner-title">문서를 열 수 없습니다</div>
                  <div className="dpv-banner-detail">${state.message}</div>
                </div>
                <div>
                  <button type="button" className="dpv-btn" onClick=${() => setReloadSeq((n) => n + 1)}>
                    다시 시도
                  </button>
                </div>
              </div>
            </div>
          `}

          ${rendered && html`
            <div className="dpv-pages-viewport" ref=${viewportRef}>
              ${pageNumbers.map(
                (pageNum) => html`
                  <${DocumentPageSlot}
                    key=${`${attachment.attachment_id}:${pageNum}`}
                    attachment=${attachment}
                    rendition=${rendered}
                    pageNumber=${pageNum}
                    visible=${visiblePages.has(pageNum)}
                    epoch=${epoch}
                    limiter=${limiterRef.current!}
                    fetchImpl=${fetchImpl}
                    slotRef=${(el: HTMLElement | null) => {
                      if (el) slotElementsRef.current.set(pageNum, el)
                      else slotElementsRef.current.delete(pageNum)
                    }}
                  />
                `,
              )}
            </div>
          `}

          ${showText && hasExtractedText && html`
            <aside className="dpv-text-drawer" aria-label="추출 텍스트" data-testid="dpv-text-drawer">
              <div className="dpv-text-drawer-header">추출 텍스트 (Markdown)</div>
              ${textState.kind === 'loading' && html`
                <div className="dpv-page-placeholder">추출 텍스트 불러오는 중…</div>
              `}
              ${textState.kind === 'error' && html`
                <div className="dpv-page-placeholder">
                  <span role="alert">${textState.message}</span>
                  <button type="button" className="dpv-btn" onClick=${() => setTextReloadSeq((n) => n + 1)}>
                    다시 불러오기
                  </button>
                </div>
              `}
              ${textState.kind === 'ready' && html`
                <pre className="dpv-text-drawer-body">${textState.markdown}</pre>
              `}
            </aside>
          `}
        </div>
      </div>
    </div>
  `
}
