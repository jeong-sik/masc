import { createContext, useCallback, useContext, useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type MouseEvent as ReactMouseEvent, type ReactNode, type SyntheticEvent } from 'react'
import { PageFrame } from '../../components/common/page-frame'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { useFocusScope } from '../../lib/use-focus-scope'
import { callOperator, currentAdmin } from './addon-operator'
import { MAX_PREVIEW_BASE64, previewSchema, type Progress, type WorkshopDelivery, type WorkshopRun } from './addon-workshop-model'
import type { QuestionTarget } from './addon-workshop-request'
import { isServingWorker } from './types'
import { isRecord } from '../../lib/type-guards'

const checks = { pending: '대기', passed: '통과', failed: '수정 필요', unknown: '미확인' }
const uploads = { pending: '대기', uploaded: '전송 완료', not_submitted: '미제출', unconfirmed: '미확인', disabled: '꺼짐' }
const publication = { published: '공개 확인', unconfirmed: '미확인', none: '게시 전' }
const messages = {
  stale: '미리볼 페이지가 바뀌었습니다. 최신 진행 상황을 확인하세요.',
  invalid: '요청한 페이지와 일치하는지 확인할 수 없습니다.',
  large: '페이지가 커서 한 번에 미리볼 수 없습니다.',
  unavailable: '저장된 페이지를 열 수 없습니다. Add-on 연결과 관리자 권한을 확인하세요.',
}

interface Selection { run: string; revision: string; worker: string; views?: number }
type Result = { document: string } | keyof typeof messages
const Open = createContext<((run: string, revision: string, views?: number, opener?: HTMLElement | null) => void) | null>(null)

export function WorkshopDeliverySteps({ delivery, failed, closed }: { delivery: WorkshopDelivery; failed: boolean; closed: boolean }) {
  const { page, gate, review, upload } = delivery
  const bytes = upload === 'uploaded' ? delivery.previewBytes : undefined
  const transfer = failed && upload === 'uploaded' ? '결과 전송 완료' : uploads[upload]
  const check = (state: WorkshopDelivery['gate']) => closed && state === 'pending' ? '미실시' : checks[state]
  const publicationLabel = upload === 'disabled' || upload === 'not_submitted' ? '해당 없음' : publication[delivery.publication]
  return html`
    <dl className="lw-outcomes" aria-label="페이지와 서버 기록">
      <div><dt>페이지</dt><dd data-tone=${page && 'ok'}>${page ? '제작됨' : closed ? '제작본 없음' : '제작 전'}</dd></div>
      <div><dt>자동 검사</dt><dd data-tone=${gate}>${check(gate)}</dd></div>
      <div><dt>완성본 검수</dt><dd data-tone=${review}>${check(review)}</dd></div>
      <div><dt>업로드</dt><dd data-tone=${upload}>
        ${bytes === undefined ? transfer : html`<span>미리보기 전송</span><br /><small>${bytes.toLocaleString('ko-KR')}바이트</small>`}
      </dd></div>
      <div><dt>게시</dt><dd data-tone=${delivery.publication}>${publicationLabel}</dd></div>
    </dl>
  `
}

export function OriginalPreview({ progress, run }: { progress: Progress; run: string }) {
  const open = useContext(Open)
  const { preview, views } = progress
  return open && preview ? html`<button className="lw-link" type="button" aria-haspopup="dialog"
    onClick=${(event: ReactMouseEvent<HTMLButtonElement>) => open(run, preview, views, event.currentTarget)}>원안 미리보기</button>` : null
}

export function WorkshopLinks({ progress, run }: { progress: Progress; run: string | null }) {
  const open = useContext(Open)
  const { preview, delivery, href } = progress
  const read = run && preview && open
    ? (event: ReactMouseEvent<HTMLButtonElement>) => open(run, preview, progress.views, event.currentTarget)
    : null
  if (!read && !delivery?.job && !delivery?.serviceRun && !href) return null
  return html`<div className="lw-links">
    ${read && html`<button type="button" className="btn-primary" aria-haspopup="dialog" onClick=${read}>
      전체 페이지 미리보기${progress.views && progress.views > 1 && html`<span className="lw-view-count">그림 ${progress.views}개</span>`}
    </button>`}
    ${href && html`<a className="lw-link" href=${href} target="_blank" rel="noopener noreferrer">
      공개 페이지 열기 · ${new URL(href).hostname} ↗
    </a>`}
    ${delivery?.serviceRun && html`<a className="lw-link" href=${delivery.serviceRun} target="_blank" rel="noopener noreferrer">
      서버 실행 기록 ↗
    </a>`}
    ${delivery?.job && html`<a className="lw-link" href=${delivery.job} target="_blank" rel="noopener noreferrer">
      서버 작업 기록 · ${new URL(delivery.job).hostname} ↗
    </a>`}
  </div>`
}

async function readPreview(target: QuestionTarget, { run, revision, views }: Selection, index: number, signal: AbortSignal): Promise<Result> {
  const { instance, epoch } = target
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  const response = await callOperator(epoch, signal, address, { mode: 'invoke', arguments: {
    tool: 'workshop_preview_v1', arguments: { operation: 'read', run, expected_revision: revision, ...(views !== undefined && { view: index }) },
  } })
  if (!response || !isRecord(response.result)) return 'unavailable'
  const r = response.result
  if (response.status === 'failed_before_effect') {
    if (r.code === 'stale_preview') return 'stale'
    if (r.code === 'preview_too_large') return 'large'
  }
  if (response.status !== 'confirmed') return 'unavailable'
  if (views === undefined ? r.view !== undefined || r.view_count !== undefined : r.view !== index || r.view_count !== views) return 'invalid'
  if (r.schema !== previewSchema || r.run !== run || r.revision !== revision || r.encoding !== 'base64'
    || typeof r.data !== 'string' || !r.data || typeof r.sha256 !== 'string' || !crypto.subtle) return 'invalid'
  if (r.data.length > MAX_PREVIEW_BASE64) return 'large'
  try {
    const chars = atob(r.data)
    if (btoa(chars) !== r.data) return 'invalid'
    const bytes = new Uint8Array(chars.length)
    for (let i = 0; i < chars.length; i++) bytes[i] = chars.charCodeAt(i)
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
    if (Array.from(hash, n => n.toString(16).padStart(2, '0')).join('') !== r.sha256) return 'invalid'
    if (signal.aborted || !currentAdmin(epoch)) return 'unavailable'
    const page = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    return page.trim() ? { document: page } : 'invalid'
  } catch { return 'invalid' }
}

function PageDialog({ target, selection, close: unmount, focusAfter }: {
  target: QuestionTarget
  selection: Selection
  close: () => void
  focusAfter: () => HTMLElement | null
}) {
  const dialog = useRef<HTMLDialogElement>(null)
  const focusAfterRef = useRef(focusAfter)
  focusAfterRef.current = focusAfter
  const [result, setResult] = useState<Result | null>(null)
  const [phone, setPhone] = useState(false)
  const [index, setIndex] = useState(0)
  const allowed = useCallback(() => currentAdmin(target.epoch), [target.epoch])
  const failed = useCallback(() => setResult('unavailable'), [])
  useFocusScope({ containerRef: dialog, active: true, initialFocus: 'container', restoreFocus: false })
  useLayoutEffect(() => {
    const box = dialog.current!
    box.showModal()
    return () => {
      box.close()
      const opener = focusAfterRef.current()
      if (document.activeElement === document.body && opener?.isConnected) {
        opener.focus({ preventScroll: true })
      }
    }
  }, [])
  useLayoutEffect(() => {
    setResult(null)
    const controller = new AbortController()
    const finish = (value: Result) => {
      if (!controller.signal.aborted && currentAdmin(target.epoch)) setResult(value)
    }
    void readPreview(target, selection, index, controller.signal).then(finish, () => finish('unavailable'))
    return () => controller.abort()
  }, [selection, index])
  const close = () => {
    dialog.current?.close()
    const opener = focusAfterRef.current()
    if (opener?.isConnected) opener.focus({ preventScroll: true })
    unmount()
  }
  const onKeyDown = (event: ReactKeyboardEvent<HTMLDialogElement>) => {
    if (!isDismissEscape(event)) return
    event.stopPropagation()
    event.preventDefault()
    if (!event.repeat) close()
  }
  return html`
    <dialog className="lw-preview" role="dialog" aria-modal="true" aria-label="페이지 미리보기"
      tabIndex=${-1} ref=${dialog} onKeyDown=${onKeyDown}
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); close() }}>
      <div className="lw-preview-head">
        <b>전체 페이지 미리보기</b>
        ${selection.views && selection.views > 1 && html`
          <nav className="lw-plates" aria-label="그림 이동">
            <button type="button" className="btn-ghost" onClick=${() => setIndex(index - 1)} disabled=${index === 0}>이전 그림</button>
            <span aria-live="polite">${index + 1} / ${selection.views}</span>
            <button type="button" className="btn-ghost" onClick=${() => setIndex(index + 1)} disabled=${index + 1 === selection.views}>다음 그림</button>
          </nav>`}
        ${result && typeof result !== 'string' && html`
          <button type="button" className="btn-ghost lw-phone" aria-pressed=${phone}
            onClick=${() => setPhone(!phone)}>모바일 크기</button>`}
        <button type="button" className="btn-ghost" onClick=${close}>닫기</button>
      </div>
      ${!result ? html`<p role="status">저장된 페이지를 여는 중입니다…</p>`
        : typeof result === 'string' ? html`<div className="lw-preview-error">
          <p role="alert">${messages[result]}</p>
          <button type="button" className="btn-ghost" onClick=${() => { close(); target.refresh() }}>진행 상황 새로고침</button>
        </div>`
        : html`<${PageFrame} page=${result.document} title="전체 페이지 미리보기" allowed=${allowed} failed=${failed}
          className=${phone ? 'lw-preview-frame lw-preview-frame--phone' : 'lw-preview-frame'} />`}
    </dialog>
  `
}

// A new observation can move the run between the featured card and history.
// Keep the modal across that move only while the same private page is present.
export function WorkshopPreviews({ target, runs, current, progress, children }: {
  target: QuestionTarget; runs: readonly WorkshopRun[]; current: string | null; progress: Progress | null; children: ReactNode
}) {
  const [selection, select] = useState<Selection | null>(null)
  const openerRef = useRef<HTMLElement | null>(null)
  const { epoch, instance } = target
  const admin = sessionEpoch.value === epoch && canManageWorkspaceContent(authSession.value) && currentAdmin(epoch) && isServingWorker(instance)
  const open = admin
    ? (run: string, revision: string, views?: number, opener?: HTMLElement | null) => {
        openerRef.current = opener ?? (document.activeElement instanceof HTMLElement ? document.activeElement : null)
        select({ run, revision, views, worker: instance.run_id })
      }
    : null
  const visible = selection?.run === current ? progress : runs.find(r => r.id === selection?.run)?.progress
  const valid = admin && selection && selection.worker === instance.run_id && selection.revision === visible?.preview && selection.views === visible.views
  useLayoutEffect(() => { if (selection && !valid) select(null) }, [selection, valid])
  return html`<${Open.Provider} value=${open}>
    ${children}
    ${valid && html`<${PageDialog} key=${JSON.stringify(selection)} target=${target} selection=${selection}
      close=${() => select(null)} focusAfter=${() => openerRef.current} />`}
  <//>`
}
