import { memo, useEffect, useRef, useState, type ReactNode } from 'react'
import { ArrowDownLeft, ArrowUpRight, Cable, Copy, FileCode2, MessageCircleQuestion, Settings2, ShieldCheck, Timer, Webhook } from 'lucide-react'
import { html } from '../../lib/html'
import { addonSettingsPath, entityPath, keeperToolsPath, patchbayPath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { KeeperBadge } from '../../components/keeper-badge'
import { IdentityMark } from '../../components/common/identity-mark'
import { isOperatorKeeper } from './keeper-access'
import type { IdentityConnectionState } from './keeper-identity-connections'
import { DecisionPanel } from './connector-decision-panel'
import { decisionStates } from './connector-decision-model'
import type { DecisionControls } from './connector-decision-read'
import { ACTIVITY_DETAIL_LABELS, fetchWebhookReceipt, type WebhookReceiptEvidence } from './external-activity'
import { receiptStatus, rowKeeper, type TimelineCall, type TimelineFilters, type TimelineOutcome, type TimelineRow } from './connector-timeline-model'
import { formatPayloadPreview, WebhookOutput } from './connector-webhook-output'
import { scopeIcons, scopeName } from './connector-timeline-facets'

export const outcomes = {
  ...decisionStates,
  succeeded: '완료', failed: '실패', deferred: '보류', unsettled: '미확정', malformed: '상태 확인 불가',
  signal: '마지막 신호', pending: 'Keeper 큐에 남음', attention: '전하지 않음',
} satisfies Record<TimelineOutcome, string>

export function ServiceMark({ id, label }: { id: string; label: string }) {
  if (id === 'masc-ask') return html`<${MessageCircleQuestion} size=${18} aria-hidden="true" />`
  if (id === 'masc-approval' || id === 'masc-gate') return html`<${ShieldCheck} size=${18} aria-hidden="true" />`
  if (id === 'patchbay') return html`<${Cable} size=${18} aria-hidden="true" />`
  return id === 'webhook' ? html`<${Webhook} size=${18} aria-hidden="true" />`
    : html`<${IdentityMark} providerId=${id} providerLabel=${label} />`
}

const clock = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })
type RenderResult = (row: TimelineCall) => ReactNode
const millis = new Intl.NumberFormat('ko-KR', { style: 'unit', unit: 'millisecond', maximumFractionDigits: 1 })
const seconds = new Intl.NumberFormat('ko-KR', { style: 'unit', unit: 'second', maximumFractionDigits: 2 })

// Mount the actual inspector only near the visible page. Once activated it
// remains mounted so scrolling past a table does not lose its sort or page.
const TimelineBody = memo(function TimelineBody({ row, renderResult }: {
  readonly row: TimelineCall
  readonly renderResult: RenderResult
}) {
  const node = useRef<HTMLDivElement>(null)
  const [seen, show] = useState(() => typeof IntersectionObserver !== 'function')
  useEffect(() => {
    if (seen || !node.current) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) show(true)
    }, { rootMargin: '420px 0px' })
    observer.observe(node.current)
    return () => observer.disconnect()
  }, [seen])
  return html`<div className="ct-content" ref=${node}>
    ${seen ? renderResult(row) : html`<button type="button" className="ct-reveal" onClick=${() => show(true)}>결과 보기</button>`}
  </div>`
})

const WebhookReceiptPanel = memo(function WebhookReceiptPanel({ receiptId }: { readonly receiptId: string }) {
  const [state, setState] = useState<
    | { readonly kind: 'loading' }
    | { readonly kind: 'loaded'; readonly data: WebhookReceiptEvidence }
    | { readonly kind: 'error'; readonly message: string }
  >({ kind: 'loading' })
  const [copied, setCopied] = useState(false)
  const copyTimerRef = useRef<number | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    setState({ kind: 'loading' })
    void fetchWebhookReceipt(receiptId, controller.signal).then(
      data => {
        if (!controller.signal.aborted && data !== null) setState({ kind: 'loaded', data })
      },
      err => {
        if (!controller.signal.aborted) {
          setState({ kind: 'error', message: err instanceof Error ? err.message : '원문을 불러오지 못했습니다.' })
        }
      },
    )
    return () => {
      controller.abort()
      if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current)
    }
  }, [receiptId])

  if (state.kind === 'loading') {
    return html`<div className="ct-receipt-body" role="status">서명된 Webhook 영수증 원문을 불러오는 중…</div>`
  }
  if (state.kind === 'error') {
    return html`<div className="ct-receipt-body ct-receipt-error" role="alert">${state.message}</div>`
  }
  const { data } = state
  const { full, preview } = formatPayloadPreview(data.payload)
  const copyPayload = () => {
    void navigator.clipboard?.writeText(full).then(
      () => {
        setCopied(true)
        if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current)
        copyTimerRef.current = window.setTimeout(() => setCopied(false), 1600)
      },
      () => {},
    )
  }
  return html`
    <div className="ct-receipt-body">
      <div className="ct-receipt-meta">
        <span>프로토콜 <code>${data.protocol}</code></span>
        <span>출력 포트 <code>out.${data.outputId}</code></span>
        <span>전달 ID <code>${data.deliveryId}</code></span>
        <span>SHA-256 <code>${data.bodySha256.slice(0, 12)}…</code></span>
        <button type="button" className="ct-receipt-copy" onClick=${copyPayload}>
          <${Copy} size=${13} aria-hidden="true" /> ${copied ? '복사됨' : 'JSON 복사'}
        </button>
      </div>
      <${WebhookOutput} evidence=${data} preview=${preview} className="ct-receipt-json" />
    </div>
  `
})

interface EventProps {
  row: TimelineRow
  services: ReadonlyMap<string, string>
  names?: ReadonlyMap<string, string>
  state?: IdentityConnectionState
  personal?: boolean
  compact: boolean
  decisions?: DecisionControls
  renderResult: RenderResult
  patch: (values: TimelineFilters) => void
  onKeeper?: (name: string) => void
  onService?: (row: TimelineCall) => void
  inKeeperColumn: boolean
  open: boolean
  toggle: (id: string) => void
}

export function TimelineEvent({ row, services, names, state, personal, compact, decisions, renderResult,
  patch, onKeeper, onService, inKeeperColumn, open, toggle }: EventProps) {
  const { connection, instant, outcome } = row
  const keeper = rowKeeper(row)
  const keeperLabel = keeper !== null ? names?.get(keeper) ?? keeper : null
  const receipt = row.flow === 'in' || row.flow === 'out' ? row.receipt : null
  const label = connection.providerLabel
  const settings = personal ? null : row.flow === 'tool' && isOperatorKeeper(row.source.ownership)
    ? keeperToolsPath(row.source.name, connection.providerId)
    : receipt && receipt.service !== 'webhook'
      ? settingsConnectorsPath({ connector: receipt.service, keeper: receipt.keeper }) : null
  const status = receipt ? receiptStatus[receipt.state] : row.flow === 'patch' ? row.status
    : row.flow === 'decision' ? outcomes[outcome] : '호출 ' + outcomes[outcome]
  const request = row.flow === 'decision' ? row.request : undefined
  const operation = row.operation
  return html`
    <article className="ct-row" tabIndex=${outcome === 'waiting' ? -1 : undefined} data-flow=${row.flow} data-outcome=${outcome} aria-label=${(row.flow === 'patch' ? row.patchId : keeperLabel ?? '공용') + ' · ' + label + (request ? ' · ' + request.connection.providerLabel : '') + ' · ' + operation}>
      <div className="ct-line">
        <time dateTime=${instant?.toISOString()} title=${instant?.toISOString()}>${instant ? clock.format(instant) : '—'}</time>
        <button type="button" className="ct-service" data-provider=${connection.providerId} aria-label=${label + '만 보기'}
          onClick=${() => patch({ services: [connection.providerId] })}>
          <${ServiceMark} id=${connection.providerId} label=${label} /><bdi>${label}</bdi>
        </button>
        ${request && html`<span className="ct-review-origin">
          <${ShieldCheck} size=${14} aria-hidden="true" />${request.connection.providerLabel}
        </span>`}
        <span className="ct-operation" title=${row.flow === 'tool' ? row.entry.tool : undefined}>
          ${receipt && html`<${row.flow === 'in' ? ArrowDownLeft : ArrowUpRight} size=${15} aria-hidden="true" />`}
          ${operation}
        </span>
        ${row.flow === 'patch' ? html`
          ${row.patchName !== row.patchId && html`<strong className="ct-patch-name"><bdi>${row.patchName}</bdi></strong>`}
        ` : keeper === null ? html`<span className="ct-scope">공용</span>` : !inKeeperColumn && html`
          <button type="button" className="ct-keeper" aria-label=${keeperLabel + ' Keeper만 보기'}
            onClick=${() => patch({ keepers: [keeper] })}>
            <${KeeperBadge} id=${keeper} name=${keeperLabel ?? undefined} portrait size="sm" variant="sigil" />
            <bdi>${keeperLabel}</bdi>
          </button>`}
        ${row.flow === 'tool' && state?.kind !== 'on' && html`<small>${state?.kind === 'off' ? '현재 꺼짐' : '연결 상태 미확인'}</small>`}
        ${row.scopes.map(scope => html`
          <button className="ct-ref" type="button" key=${scope.key} aria-label=${scopeName(scope, services) + ' 범위만 보기'}
            title=${scopeName(scope, services) + ' 범위만 보기'}
            onClick=${() => patch({ scopes: [scope.key] })}>
            ${scope.group !== 'binding' && html`<${scopeIcons[scope.group]} size=${14} aria-hidden="true" />`}
            <bdi>${scope.rowLabel ?? scope.label}</bdi>
          </button>`)}
        ${receipt?.label && receipt.service !== 'webhook' && html`
          <span className="ct-destination"><bdi>#${receipt.label}</bdi></span>`}
        ${row.flow === 'patch' && html`<bdi className="ct-destination">${row.cableId}</bdi>`}
        ${outcome !== 'signal' && html`<span className="ct-outcome" data-state=${outcome}>${status}</span>`}
        ${row.flow === 'patch' && html`<a className="ct-webhook-link ct-patch-open" href=${'#' + patchbayPath(row.patchId)}
          aria-label=${row.patchId + ' 패치 열기'}>패치 열기</a>`}
        ${receipt?.service === 'webhook' && receipt.detail && html`
          <span className="ct-detail" data-state=${outcome}>${ACTIVITY_DETAIL_LABELS[receipt.detail]}</span>
        `}
        ${receipt && receipt.http !== null && html`<code className="ct-http">HTTP ${receipt.http}</code>`}
        ${receipt?.service === 'webhook' && receipt.receiptId && html`
          <button
            type="button"
            className="ct-go ct-receipt-toggle"
            aria-expanded=${open}
            onClick=${() => toggle(row.id)}
          >
            <${FileCode2} size=${14} aria-hidden="true" />
            ${open ? '원문 닫기' : '원문 보기'}
          </button>
        `}
        ${!personal && receipt?.service === 'webhook' && html`
          <a className="ct-webhook-link" href=${'#' + addonSettingsPath(receipt.installation)}
            aria-label=${'Webhook 설정 · ' + receipt.installation + ' / ' + receipt.label}>Webhook 설정</a>
        `}
        ${row.flow === 'tool' && !row.summary && row.scopes.some(s => s.group === 'task') && row.entry.task_id && html`
          <a className="ct-webhook-link" href=${'#' + entityPath(ROUTE.workTasks, row.entry.task_id)}>Task 열기</a>`}
        ${row.flow === 'tool' && row.summary && html`<small>요약</small>`}
        ${row.flow === 'tool' && row.entry.duration_ms !== null && row.entry.duration_ms >= 0 && html`
          <small className="ct-runtime"><${Timer} size=${12} aria-hidden="true" />
            ${row.entry.duration_ms >= 1000 ? seconds.format(row.entry.duration_ms / 1000) : millis.format(row.entry.duration_ms)}
          </small>`}
        ${compact && row.flow === 'decision' && row.outcome !== 'waiting' && html`
          <button type="button" className="ct-go" aria-expanded=${open}
            onClick=${() => toggle(row.id)}>${open ? '결정 닫기' : '결정 보기'}</button>`}
        ${compact && row.flow === 'tool' && !row.summary && html`
          <button type="button" className="ct-go" aria-expanded=${open}
            onClick=${() => toggle(row.id)}>${open ? '결과 닫기' : '결과 보기'}</button>`}
        ${settings && html`<a className="ct-settings" href=${'#' + settings}
          aria-label=${label + ' · ' + keeper + (row.flow === 'tool' ? ' 도구 설정' : ' 메신저 설정')}
          title=${row.flow === 'tool' ? '도구 설정' : '메신저 설정'}>
          <${Settings2} size=${15} aria-hidden="true" />
        </a>`}
        ${onKeeper && keeper !== null && html`<button type="button" className="ct-go" onClick=${() => onKeeper(keeper)}>대화 열기</button>`}
        ${onService && row.flow === 'tool' && !row.summary && html`<button type="button" className="ct-go" onClick=${() => onService(row)}>서비스별 보기</button>`}
      </div>
      ${row.flow === 'decision' && decisions && (!compact || row.outcome === 'waiting' || open)
        && html`<${DecisionPanel} row=${row.request ?? row} controls=${decisions} />`}
      ${row.flow === 'patch' && !compact && html`
        <div className="ct-content ct-jacks">
          <small>현재 배선</small>
          <code><bdi>${row.from}</bdi></code> → <code><bdi>${row.to}</bdi></code>
        </div>`}
      ${row.flow === 'tool' && !row.summary && (!compact || open) && html`<${TimelineBody} row=${row} renderResult=${renderResult} />`}
      ${receipt?.service === 'webhook' && receipt.receiptId && open && html`
        <${WebhookReceiptPanel} key=${receipt.receiptId} receiptId=${receipt.receiptId} />
      `}
    </article>
  `
}
