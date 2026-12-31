/**
 * Editing an `.xlsx` attachment in the editor at another host.
 *
 * Loaded only by a dynamic import when a member presses 「엑셀 편집」. The
 * editor's own page runs in a frame of its origin: this window sends it the
 * configuration masc signed and listens to nothing but that frame. The file
 * itself never passes through here. The editor's server saves it with masc,
 * and this window reads what became of each save.
 */

import { useCallback, useEffect, useEffectEvent, useId, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { html } from '../../lib/html'
import './hwp-editor-modal.css'
import { downloadAttachment, type AttachmentRef } from '../../api/attachments'
import {
  fetchOfficeEditNews,
  startOfficeEdit,
  trySave,
  type OfficeEdit,
  type OfficeEditNews,
  type OfficeSave,
  type SaveLosses,
} from '../../api/office-editor'
import { formatAttachmentBytes } from '../../components/attachments/validation'
import { authSession, canWriteWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { formatDateTimeKo } from '../../lib/format-time'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { isDismissEscape } from '../../lib/keyboard'
import { isRecord } from '../../lib/type-guards'
import { useFocusScope } from '../../lib/use-focus-scope'
import { pushShellToast } from '../../shell/shell-state'
import { ExcelSaveLosses } from './excel-save-losses'
import type { PublishEditedCopy } from './hwp-editor-modal'

/** masc's page beside the editor's `api.js` (`assets/excel-editor/masc.html`). */
const EDITOR_PAGE = '/web-apps/apps/api/documents/masc.html'
const EDITOR_WAIT_MS = 20_000
const SAVES_EVERY_MS = 2_000

type EditorState =
  /** The editor saves the file as it is, to see what a save loses. */
  | { readonly kind: 'trying' }
  /** Nothing opens until the person accepts what a save loses, or that nobody could tell. */
  | { readonly kind: 'warned'; readonly losses: SaveLosses }
  | { readonly kind: 'untried'; readonly detail: string }
  | { readonly kind: 'starting' }
  /** `slow`: the editor answered and has yet to show the file. */
  | { readonly kind: 'opening'; readonly slow: boolean }
  /** `trouble` is what the editor last complained of. */
  | { readonly kind: 'open'; readonly trouble: string | null }
  | { readonly kind: 'failed'; readonly title: string; readonly detail: string }
  /** The frame stays until the editor has sent every change and masc says how often it has closed so far. */
  | { readonly kind: 'leaving'; readonly trouble: string | null }
  /** The frame is gone; masc has yet to hear the editor close once more than `before`. */
  | { readonly kind: 'closing'; readonly before: number }
  | { readonly kind: 'closed' }

type OriginPost =
  | { readonly kind: 'none' }
  | { readonly kind: 'posting' }
  | { readonly kind: 'posted' }
  | { readonly kind: 'failed'; readonly detail: string }

export interface ExcelEditorModalProps {
  readonly attachment: AttachmentRef
  readonly onClose: () => void
  /** Without it the edited copy is only stored. */
  readonly publishEdited?: PublishEditedCopy
  readonly fetchImpl?: typeof fetch
}

const NO_NEWS: OfficeEditNews = { beingEdited: true, closings: 0, saves: [] }

/** The newest content masc has, and why it has no newer one. */
function kept(saves: readonly OfficeSave[]): {
  readonly copy: { readonly file: AttachmentRef; readonly editedAt: number } | null
  readonly missing: string | null
} {
  const newest = saves.filter(({ outcome }) => outcome.kind !== 'failed').at(-1)
  const last = saves.at(-1)
  return {
    copy: newest?.outcome.kind === 'saved' ? { file: newest.outcome.copy, editedAt: newest.editedAt } : null,
    // Saving the same content twice may fail once: nothing is missing then.
    missing: last?.outcome.kind === 'failed' && last.editedAt !== newest?.editedAt ? last.outcome.detail : null,
  }
}

const NOT_STARTED = '엑셀 편집을 시작하지 못했습니다'

const describeEditorError = (detail: unknown): string =>
  isRecord(detail) && typeof detail.errorDescription === 'string'
    ? detail.errorDescription
    : '편집기가 이유를 알려 주지 않았습니다.'

export function ExcelEditorModal({ attachment, onClose, publishEdited, fetchImpl }: ExcelEditorModalProps) {
  const titleId = useId()
  const name = attachment.filename?.trim() || attachment.attachment_id
  const canEdit = canWriteWorkspaceContent(authSession.value)
  const [state, setState] = useState<EditorState>({ kind: 'trying' })
  const [accepted, setAccepted] = useState(false)
  const [edit, setEdit] = useState<OfficeEdit | null>(null)
  const [attempt, setAttempt] = useState(0)
  const [changed, setChanged] = useState(false)
  /** The last change is still in the frame, so it is lost if the frame goes now. */
  const [unsent, setUnsent] = useState(false)
  const [news, setNews] = useState(NO_NEWS)
  const [newsError, setNewsError] = useState<string | null>(null)
  const [post, setPost] = useState<OriginPost>({ kind: 'none' })
  const [epoch] = useState(() => sessionEpoch.peek())
  const dialog = useRef<HTMLDivElement>(null)
  const frame = useRef<HTMLIFrameElement>(null)
  const { sha256 } = attachment
  const { copy, missing } = useMemo(() => kept(news.saves), [news])
  const framed = edit !== null && (state.kind === 'opening' || state.kind === 'open' || state.kind === 'leaving')

  const close = useEffectEvent(onClose)
  const publisher = useRef(publishEdited)
  useLayoutEffect(() => { publisher.current = publishEdited }, [publishEdited])
  const isCurrent = useCallback(() =>
    dialog.current !== null && isEpochCurrent(epoch) && canWriteWorkspaceContent(authSession.peek()), [epoch])
  const publish = useCallback(async (edited: AttachmentRef) => {
    const send = publisher.current
    if (!send || !isCurrent()) return
    setPost({ kind: 'posting' })
    try {
      await send(edited, `${name} 편집본`)
      if (isCurrent()) setPost({ kind: 'posted' })
    } catch (cause) {
      if (!isCurrent()) return
      const detail = cause instanceof Error ? cause.message : '원글에 편집본을 올리지 못했습니다.'
      setPost({ kind: 'failed', detail })
    }
  }, [isCurrent, name])

  // An edit belongs to the account that opened it.
  useEffect(() => sessionEpoch.subscribe((now) => { if (now !== epoch) close() }), [epoch])

  const accept = useCallback(() => {
    setAccepted(true)
    setState({ kind: 'starting' })
  }, [])

  useEffect(() => {
    if (!canEdit || accepted) return undefined
    const controller = new AbortController()
    void trySave({ sha256 }, { signal: controller.signal, fetchImpl }).then((tried) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      if (!tried.ok) {
        setState({ kind: 'failed', title: NOT_STARTED, detail: tried.error.message })
        return
      }
      if (tried.value.kind === 'unknown') {
        setState({ kind: 'untried', detail: tried.value.detail })
        return
      }
      const { losses } = tried.value
      if (losses.features.length === 0 && losses.gone.length === 0) accept()
      else setState({ kind: 'warned', losses })
    })
    return () => controller.abort()
  }, [accept, accepted, attempt, canEdit, epoch, fetchImpl, sha256])

  useEffect(() => {
    if (!canEdit || !accepted) return undefined
    const controller = new AbortController()
    void startOfficeEdit({ sha256 }, { signal: controller.signal, fetchImpl }).then((started) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      if (started.ok) {
        setEdit(started.value)
        setState({ kind: 'opening', slow: false })
      } else {
        setState({ kind: 'failed', title: NOT_STARTED, detail: started.error.message })
      }
    })
    return () => controller.abort()
  }, [accepted, attempt, canEdit, epoch, fetchImpl, sha256])

  // Only the frame of the editor's origin is heard, and only it gets the configuration.
  // Listening starts before the frame can load.
  useLayoutEffect(() => {
    if (!edit || !framed) return undefined
    let timer = window.setTimeout(() => {
      setState({
        kind: 'failed',
        title: '엑셀 편집기가 응답하지 않습니다',
        detail: `${edit.editor} 의 편집기가 켜져 있는지 확인해 주세요.`,
      })
    }, EDITOR_WAIT_MS)
    const hear = ({ source, origin, data }: MessageEvent<unknown>) => {
      const target = frame.current?.contentWindow
      if (!target || source !== target || origin !== edit.editor || !isRecord(data)) return
      switch (data.kind) {
        case 'waiting':
          window.clearTimeout(timer)
          target.postMessage({ kind: 'open', config: edit.configuration }, edit.editor)
          // A large file takes its time, so this one says so and gives up nothing.
          timer = window.setTimeout(() => {
            setState((now) => now.kind === 'opening' ? { kind: 'opening', slow: true } : now)
          }, EDITOR_WAIT_MS)
          return
        case 'ready':
          window.clearTimeout(timer)
          setState((now) => now.kind === 'opening' ? { kind: 'open', trouble: null } : now)
          return
        case 'changed':
          if (typeof data.detail !== 'boolean') return
          setUnsent(data.detail)
          if (data.detail) setChanged(true)
          return
        case 'error':
          setState((now) => {
            const detail = describeEditorError(data.detail)
            if (now.kind === 'opening') return { kind: 'failed', title: '편집기가 파일을 열지 못했습니다', detail }
            return now.kind === 'open' || now.kind === 'leaving' ? { ...now, trouble: detail } : now
          })
          return
        default:
          return
      }
    }
    // The policy of this page lets in the editor that was set up when the page was loaded.
    const refuse = ({ effectiveDirective, blockedURI }: SecurityPolicyViolationEvent) => {
      if (effectiveDirective !== 'frame-src' || !URL.canParse(blockedURI)) return
      if (new URL(blockedURI).origin !== edit.editor) return
      window.clearTimeout(timer)
      setState({
        kind: 'failed',
        title: '화면을 새로 고친 뒤 다시 열어 주세요',
        detail: '이 화면을 연 뒤에 엑셀 편집기 주소가 바뀌어서 브라우저가 새 주소를 막았습니다.',
      })
    }
    window.addEventListener('message', hear)
    document.addEventListener('securitypolicyviolation', refuse)
    return () => {
      window.clearTimeout(timer)
      window.removeEventListener('message', hear)
      document.removeEventListener('securitypolicyviolation', refuse)
    }
  }, [edit, framed])

  const leaving = state.kind === 'leaving'
  const sent = leaving && !unsent
  const before = state.kind === 'closing' ? state.before : null
  const closing = leaving || before !== null
  const closingFailed = before !== null && !news.beingEdited && missing !== null
  const ended = useEffectEvent((edited: AttachmentRef | null) => {
    setState({ kind: 'closed' })
    if (edited) void publish(edited)
    else onClose()
  })

  // The editor tells masc about a save, not this window, so ask masc.
  useEffect(() => {
    if (!edit || !changed || !(closing || state.kind === 'open')) return undefined
    const controller = new AbortController()
    let timer = 0
    const read = async () => {
      const answer = await fetchOfficeEditNews(edit, { signal: controller.signal, fetchImpl })
      if (controller.signal.aborted || !isCurrent()) return
      setNewsError(answer.ok ? null : answer.error.message)
      if (answer.ok) {
        setNews(answer.value)
        const { beingEdited, closings, saves } = answer.value
        if (sent) {
          setState({ kind: 'closing', before: closings })
          return
        }
        // masc may still tell of a connection lost earlier, so only one more
        // closing is the last. Its save comes again when masc could not take it.
        const now = kept(saves)
        if (before !== null && closings > before && !beingEdited && now.missing === null) {
          ended(now.copy?.file ?? null)
          return
        }
      }
      timer = window.setTimeout(() => void read(), SAVES_EVERY_MS)
    }
    void read()
    return () => {
      controller.abort()
      window.clearTimeout(timer)
    }
  }, [before, changed, closing, edit, fetchImpl, isCurrent, sent, state.kind])

  const leave = () => {
    if (post.kind === 'posting') return
    if (changed && state.kind === 'open') setState({ kind: 'leaving', trouble: state.trouble })
    else onClose()
  }
  useShortcutHandler(
    'modal',
    (event) => {
      if (!isDismissEscape(event)) return false
      event.preventDefault()
      leave()
      return true
    },
    {
      id: 'knowledge:excel-editor-modal',
      enabled: canEdit,
      allowInEditable: true,
      excludeModalElement: () => dialog.current,
    },
  )
  useFocusScope({ containerRef: dialog, active: canEdit, initialFocus: 'container' })

  if (!canEdit) return null

  const slow = state.kind === 'opening' && state.slow
  const trouble = state.kind === 'open' || state.kind === 'leaving' ? state.trouble : null
  const retry = () => {
    setEdit(null)
    setChanged(false)
    setUnsent(false)
    setNews(NO_NEWS)
    setNewsError(null)
    setState({ kind: accepted ? 'starting' : 'trying' })
    setAttempt((n) => n + 1)
  }
  const download = async (edited: AttachmentRef) => {
    const done = await downloadAttachment(edited, { fetchImpl })
    if (!done.ok) pushShellToast(done.error.message, 'error')
  }

  return html`
    <div className="hem-overlay" data-testid="excel-editor-overlay">
      <div
        className="hem-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby=${titleId}
        tabIndex=${-1}
        ref=${dialog}
        data-testid="excel-editor-dialog"
      >
        <header className="hem-header">
          <div className="hem-title-group">
            <span className="hem-format-badge">XLSX</span>
            <h2 id=${titleId} className="hem-title" title=${name}>${name}</h2>
          </div>
          <div className="hem-controls">
            <button type="button" className="hem-btn hem-btn--primary" data-testid="excel-editor-close-btn" disabled=${post.kind === 'posting'} onClick=${leave}>
              ${post.kind === 'posting' ? '원글에 올리는 중…'
                : state.kind === 'open' && changed ? '저장하고 닫기' : closing ? '기다리지 않고 닫기' : '닫기'}
            </button>
          </div>
        </header>

        ${(copy || missing !== null || newsError || trouble !== null) && html`
          <div className="hem-status-bar">
            ${trouble !== null && html`
              <div className="hem-banner hem-banner--err" role="alert" data-testid="excel-editor-trouble">
                <div className="hem-banner-copy">
                  <div className="hem-banner-title">편집기가 문제를 알렸습니다</div>
                  <div className="hem-banner-detail">${trouble}</div>
                </div>
              </div>
            `}
            ${missing !== null && html`
              <div className="hem-banner hem-banner--err" role="alert" data-testid="excel-editor-save-error">
                <div className="hem-banner-copy">
                  <div className="hem-banner-title">저장하지 못했습니다</div>
                  <div className="hem-banner-detail">${missing}</div>
                </div>
              </div>
            `}
            ${newsError && html`
              <div className="hem-banner hem-banner--err" role="alert">
                <div className="hem-banner-copy">
                  <div className="hem-banner-title">저장됐는지 확인하지 못했습니다. 다시 확인하고 있습니다</div>
                  <div className="hem-banner-detail">${newsError}</div>
                </div>
              </div>
            `}
            ${copy && html`
              <div className="hem-banner hem-banner--ok" role="status" data-testid="excel-editor-saved">
                <div className="hem-banner-copy">
                  <div className="hem-banner-title">새 첨부로 저장됨 · ${copy.file.filename ?? copy.file.attachment_id}</div>
                  <div className="hem-banner-detail">
                    ${formatDateTimeKo(copy.editedAt, true)}까지 고친 내용 · ${formatAttachmentBytes(copy.file.bytes)}
                    ${post.kind === 'posting' ? ' · 원글에 올리는 중…' : post.kind === 'posted' ? ' · 원글에 올렸습니다' : ''}
                  </div>
                  ${post.kind === 'failed' && html`<div className="hem-banner-detail">원글에 올리지 못했습니다: ${post.detail}</div>`}
                </div>
                <div className="hem-banner-actions">
                  <button type="button" className="hem-btn" onClick=${() => void download(copy.file)}>편집본 다운로드</button>
                  ${post.kind === 'failed' && html`
                    <button type="button" className="hem-btn" onClick=${() => void publish(copy.file)}>다시 올리기</button>
                  `}
                </div>
              </div>
            `}
          </div>
        `}

        <div className="hem-workspace">
          <div className="hem-canvas-host">
            ${framed && html`
              <iframe
                key=${edit.ticket}
                ref=${frame}
                title=${`${name} 편집기`}
                src=${edit.editor + EDITOR_PAGE}
                sandbox="allow-scripts allow-same-origin"
                referrerPolicy="no-referrer"
                inert=${leaving}
                data-testid="excel-editor-frame"
              ></iframe>
            `}
          </div>
          ${state.kind === 'trying' && html`
            <div className="hem-state-overlay" role="status">
              <div className="hem-state-card">
                <div className="hem-banner-title">저장하면 달라지는 것이 있는지 확인하는 중…</div>
                <div className="hem-banner-actions">
                  <button type="button" className="hem-btn" data-testid="excel-editor-skip-trial" onClick=${accept}>확인하지 않고 편집</button>
                </div>
              </div>
            </div>
          `}
          ${(state.kind === 'warned' || state.kind === 'untried') && html`
            <div className="hem-state-overlay" data-testid="excel-editor-warning">
              <div className="hem-state-card">
                <div role="alert">
                  <div className="hem-banner-title">
                    ${state.kind === 'warned' ? '저장하면 이 파일에서 사라지거나 바뀌는 것이 있습니다' : '저장하면 무엇이 달라지는지 확인하지 못했습니다'}
                  </div>
                  ${state.kind === 'untried' && html`<div className="hem-banner-detail">${state.detail}</div>`}
                </div>
                ${state.kind === 'warned' && html`<${ExcelSaveLosses} losses=${state.losses} />`}
                <div className="hem-banner-actions">
                  <button type="button" className="hem-btn hem-btn--primary" data-testid="excel-editor-accept" onClick=${accept}>그래도 편집</button>
                </div>
              </div>
            </div>
          `}
          ${(state.kind === 'starting' || state.kind === 'opening') && html`
            <div className="hem-state-overlay" role="status">
              <div className="hem-state-card">
                <div className="hem-banner-title">엑셀 편집기를 여는 중…</div>
                ${slow && html`
                  <div className="hem-banner-detail">오래 걸리고 있습니다. 큰 파일이면 더 기다려 주세요.</div>
                  <div className="hem-banner-actions">
                    <button type="button" className="hem-btn" onClick=${retry}>다시 시도</button>
                  </div>
                `}
              </div>
            </div>
          `}
          ${(closing || state.kind === 'closed') && html`
            <div className="hem-state-overlay" role="status" data-testid="excel-editor-closing">
              <div className="hem-state-card">
                <div className="hem-banner-title">
                  ${!closing ? '편집을 마쳤습니다' : closingFailed ? '마지막 저장을 다시 기다리는 중…' : '저장을 마치는 중…'}
                </div>
                ${closing && closingFailed && html`
                  <div className="hem-banner-detail">
                    ${copy ? '마지막으로 고친 내용은 아직 저장되지 않았습니다. 위의 편집본은 그 전 내용입니다.' : '고친 내용이 아직 저장되지 않았습니다.'}
                  </div>
                `}
                ${leaving && unsent && html`
                  <div className="hem-banner-detail">지금 닫으면 마지막에 고친 내용이 사라집니다.</div>
                `}
                ${closing && !(leaving && unsent) && !closingFailed && publishEdited && html`
                  <div className="hem-banner-detail">지금 닫으면 새 첨부는 저장되지만 원글에는 올라가지 않습니다.</div>
                `}
              </div>
            </div>
          `}
          ${state.kind === 'failed' && html`
            <div className="hem-state-overlay" data-testid="excel-editor-error">
              <div className="hem-state-card hem-state-card--err">
                <div role="alert">
                  <div className="hem-banner-title">${state.title}</div>
                  <div className="hem-banner-detail">${state.detail}</div>
                </div>
                <div className="hem-banner-actions">
                  <button type="button" className="hem-btn hem-btn--primary" onClick=${retry}>다시 시도</button>
                </div>
              </div>
            </div>
          `}
        </div>

        <footer className="hem-footer">
          <span>원본은 바뀌지 않습니다. 저장하면 새 첨부가 생깁니다.</span>
          <span>입력 중인 칸은 Enter를 누른 뒤 닫아 주세요.</span>
        </footer>
      </div>
    </div>
  `
}
