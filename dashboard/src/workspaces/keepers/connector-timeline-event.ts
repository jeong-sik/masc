import { memo, Suspense, useEffect, useRef, useState, type ReactNode } from 'react'
import { ArrowDownLeft, ArrowUpRight, BellRing, Cable, CircleCheck, CircleDashed, CircleMinus, CircleX, Clock3, FileCode2, FormInput, MessageCircle, MessageCircleQuestion, Paperclip, Settings2, ShieldCheck, Timer, Webhook } from 'lucide-react'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { addonSettingsPath, connectorTimelinePath, entityPath, keeperToolsPath, patchbayPath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { KeeperBadge } from '../../components/keeper-badge'
import { IdentityMark } from '../../components/common/identity-mark'
import { isOperatorKeeper } from './keeper-access'
import type { IdentityConnectionState } from './keeper-identity-connections'
import { DecisionPanel } from './connector-decision-panel'
import { clock, outcomes } from './connector-timeline-labels'
import type { DecisionControls } from './connector-decision-read'
import { ACTIVITY_DETAIL_LABELS, receiptDelivery, receiptStatus, type ChatFile, type ChatMessage } from './external-activity'
import { formatBytes } from '../knowledge/types'
import { rowKeeper, type TimelineCall, type TimelineFilters, type TimelineOutcome, type TimelineRow } from './connector-timeline-model'
import { WebhookReceiptRow, type useDeliverySummaries } from './connector-webhook-receipt'
import { scopeIcons, scopeName } from './connector-timeline-facets'
import { UploadDetails } from './connector-upload-details'
import { MessageSource } from './connector-message-source'
import { MessageBody } from './connector-message-body'
import { Clamped } from './connector-clamp'
import { TimelineStamp } from './connector-timeline-selection'

const outcomeIcon = {
  waiting: Clock3, judging: CircleDashed, queued: Clock3, answered: CircleCheck, approved: CircleCheck,
  succeeded: CircleCheck, failed: CircleX, malformed: CircleX, rejected: CircleX, expired: Clock3,
  withdrawn: CircleMinus, interrupted: CircleMinus, deferred: Clock3, unsettled: CircleDashed,
  pending: Clock3, attention: CircleMinus, observed: BellRing,
} satisfies Record<Exclude<TimelineOutcome, 'signal'>, typeof Clock3>

const cableHistory = createPreloadableLazy(() => import('./connector-cable-history').then(m => m.ConnectorCableHistory))

export function ServiceMark({ id, label }: { id: string; label: string }) {
  if (id === 'masc-ask') return html`<${MessageCircleQuestion} size=${18} aria-hidden="true" />`
  if (id === 'masc-approval' || id === 'masc-gate') return html`<${ShieldCheck} size=${18} aria-hidden="true" />`
  if (id === 'patchbay') return html`<${Cable} size=${18} aria-hidden="true" />`
  return id === 'webhook' ? html`<${Webhook} size=${18} aria-hidden="true" />`
    : html`<${IdentityMark} providerId=${id} providerLabel=${label} />`
}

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
  onTurn?: () => void
  inKeeperColumn: boolean
  selected?: boolean
  cited?: boolean
  cursor?: boolean
  remember: ReturnType<typeof useDeliverySummaries>['remember']
  byOccurrence: boolean
  open: boolean
  toggle: (id: string) => void
}

// A row has room for a short line of files; the rest are counted.
const shownFiles = 4

function FileChip({ file }: { file: ChatFile }) {
  const size = file.bytes === null ? null : formatBytes(file.bytes)
  return html`<li className="ct-file" title=${file.mediaType ?? undefined}>
    <${Paperclip} size=${12} aria-hidden="true" />
    <bdi>${file.name ?? '이름 없는 파일'}</bdi>${size && html` <small>${size}</small>`}
  </li>`
}

function BotThreadHelp() {
  return html`<p>반복 대화를 막기 위해 이 스레드에서는 추가 봇 요청을 받지 않습니다. 사람이 직접 멘션하거나 봇이 새 스레드에서 요청할 수 있습니다.</p>`
}

// What the sender said, or why the row cannot show it. The whole message is in
// the Keeper's conversation, which the row already opens. An outgoing row's
// sender is its Keeper. A post and an inbound message list their files.
// A row with no message never recorded where its text lives: it was kept
// before rows named their record, or its sender kept no record.
export function MessageLine({ message, sender, compact, open, toggle, showAuthor = true }: {
  message: ChatMessage | undefined; sender: string | null; compact: boolean; open: boolean; toggle: () => void; showAuthor?: boolean
}) {
  if (message === undefined) {
    return html`<p className="ct-message" data-empty="true">본문을 남기지 않은 기록</p>`
  }
  if (message.status !== 'shown') {
    return html`<p className="ct-message" data-empty="true">${message.status === 'missing' ? '원본 기록 없음' : '미리보기 없음'}</p>`
  }
  // An operator's reply went out on the Keeper's account, so the Keeper is
  // not its writer.
  const author = showAuthor ? (message.writer === 'operator' ? '운영자' : message.author ?? sender) : null
  const rich = !!(message.blocks?.length || message.media?.length || message.unavailableMedia?.length)
  // Provider metadata and retained media have different identities.
  // Two files with the same name, type and length can have different bytes.
  const files = message.files ?? []
  const rest = files.length - shownFiles
  const replies = message.botThreadReplies
  return html`
    ${replies && html`
      <details className="ct-bot-request">
        <summary>스레드 첫 봇 요청 접수 · ${replies.length > 1 ? `연결된 답장 기록 ${replies.length}건`
          : replies[0] === undefined ? '답장 발송 여부 미확인' : receiptStatus[replies[0]]}</summary>
        ${replies.length > 1 && html`<p>${Array.from(new Set(replies),
          state => `${receiptStatus[state]} ${replies.filter(value => value === state).length}건`).join(' · ')}</p>`}
        <p>${replies.length === 0
          ? '이번에 조회한 페이지에 이 요청의 답장 기록이 없습니다. 다시 요청하기 전에 발신 기록을 확인하세요.'
          : '이 요청에 연결된 답장의 전송 결과입니다. 파일별 결과는 발신 기록에서 확인하세요.'}</p>
        <${BotThreadHelp} />
      </details>`}
    ${rich ? html`<${MessageBody} message=${message} author=${author} compact=${compact} open=${open} toggle=${toggle} />`
      : message.text ? html`
      <${Clamped} as="p" className="ct-message">
        ${author && html`<strong title=${message.authorId ?? undefined}><bdi>${author}</bdi></strong> `}
        <bdi>${message.text}${message.truncated && '…'}</bdi>
      <//>` : (files.length === 0 || author) && html`
      <p className="ct-message" data-empty="true">
        ${author && html`<strong title=${message.authorId ?? undefined}><bdi>${author}</bdi></strong> `}
        ${files.length === 0 && '본문 없음'}
      </p>`}
    ${files.length > 0 && (message.media?.length || message.unavailableMedia?.length ? html`
      <details className="ct-record-files">
        <summary>전송 기록의 첨부 파일 ${files.length}개</summary>
        <ul className="ct-files">
          ${files.map((file, i) => html`<${FileChip} key=${i} file=${file} />`)}
        </ul>
      </details>` : html`
      <ul className="ct-files" aria-label=${'첨부 파일 ' + files.length + '개'}>
        ${files.slice(0, shownFiles).map((file, index) => html`<${FileChip} key=${index} file=${file} />`)}
        ${rest > 0 && html`<li className="ct-file" data-more="true">외 ${rest}개</li>`}
      </ul>`)}`
}

export function eventStatus(row: TimelineRow) {
  if (row.flow === 'in' || row.flow === 'out') return receiptDelivery(row.receipt).headline
  if (row.flow === 'patch') return row.status
  return row.flow === 'decision' || row.flow === 'change' ? outcomes[row.outcome] : '호출 ' + outcomes[row.outcome]
}

export function TimelineEvent({ row, services, names, state, personal, compact, decisions, renderResult, selected, cursor, cited,
  patch, onKeeper, onService, onTurn, inKeeperColumn, byOccurrence, remember, open, toggle }: EventProps) {
  const { connection, instant, outcome } = row
  const keeper = rowKeeper(row)
  const keeperLabel = keeper !== null ? names?.get(keeper) ?? keeper : null
  const receipt = row.flow === 'in' || row.flow === 'out' ? row.receipt : null
  const label = connection.providerLabel
  const receiptTime = receipt && instant && byOccurrence && instant.getTime() !== new Date(receipt.ts * 1000).getTime()
    ? new Date(receipt.ts * 1000) : null
  const settings = personal ? null : row.flow === 'tool' && isOperatorKeeper(row.source.ownership)
    ? keeperToolsPath(row.source.name, connection.providerId)
    : row.flow === 'change' ? keeperToolsPath(row.keeper, row.connection.providerId)
    : receipt?.service === 'webhook' ? addonSettingsPath(receipt.installation)
      : receipt ? settingsConnectorsPath({ connector: receipt.service, keeper: receipt.keeper }) : null
  const settingsTitle = row.flow === 'tool' || row.flow === 'change' ? '도구 설정' : receipt?.service === 'webhook' ? '웹훅 설정' : '메신저 설정'
  const status = eventStatus(row)
  const request = row.flow === 'decision' && row.request?.connection.providerId !== connection.providerId
    ? row.request : undefined
  const resolution = row.flow === 'decision' && row.decision.kind === 'ask' ? row.decision.item.resolution : undefined
  const withdrawal = resolution?.__typename === 'KeeperAskWithdrawn' ? resolution.reason : ''
  const Outcome = outcome !== 'signal' && outcomeIcon[outcome]
  const operation = row.operation
  const labelOverride = row.flow === 'decision' ? row.operationLabel : undefined
  const actor = row.flow === 'patch' ? row.patchId : keeperLabel ?? '공용'
  const chat = onKeeper && keeper !== null && html`<button type="button" className="ct-go ct-chat"
    title=${actor + ' 대화 열기'} aria-label="대화 열기" aria-description=${actor} onClick=${() => onKeeper(keeper)}>
    <${MessageCircle} size=${15} aria-hidden="true" /><span>대화 열기</span>
  </button>`
  const eventLabel = [actor, label, request?.connection.providerLabel, operation, labelOverride]
    .filter(Boolean).join(' · ')
  return html`
    <article className="ct-row" data-cited=${cited || undefined} tabIndex=${outcome === 'waiting' || cited ? -1 : undefined} aria-current=${selected ? 'location' : undefined}
      data-kbd-cursor=${cursor || undefined} data-flow=${row.flow} data-outcome=${outcome} aria-label=${eventLabel}>
      <div className="ct-line">
        <${TimelineStamp} rows=${[row]}>
          <time dateTime=${instant?.toISOString()} title=${instant?.toISOString()}>
            ${receipt && instant && !selected
              ? html`<a className="ct-receipt-link"
                  href=${'#' + connectorTimelinePath({ kind: 'receipt', id: receipt.id }, personal)}
                  title=${receiptTime ? '수신 시각 기준 · ' + receiptTime.toLocaleString('ko-KR') : '이 기록부터 수발신 보기'}
                  aria-label=${receiptTime ? `${label} · 수신 시각 ${clock.format(receiptTime)} 기준으로 이 기록 보기`
                    : `${label} · ${clock.format(instant)}부터 수발신 보기`}>${clock.format(instant)}</a>`
              : instant ? clock.format(instant) : '—'}
          </time>
        <//>
        ${selected && html`<span className="ct-selected-label">선택한 기록</span>`}
        <button type="button" className="ct-service" data-provider=${connection.providerId} aria-label=${label + '만 보기'}
          onClick=${() => patch({ services: [connection.providerId] })}>
          <${ServiceMark} id=${connection.providerId} label=${label} /><bdi>${label}</bdi>
        </button>
        ${request && html`<span className="ct-review-origin" title=${request.connection.providerLabel}>
          <${request.source === 'inputs' ? FormInput : ShieldCheck} size=${14} aria-hidden="true" />${request.connection.providerLabel}
        </span>`}
        <span className="ct-operation" title=${row.flow === 'tool' ? row.entry.tool : labelOverride ? operation : undefined}>
          ${receipt && html`<${row.flow === 'in' ? ArrowDownLeft : ArrowUpRight} size=${15} aria-hidden="true" />`}
          ${labelOverride ?? operation}
        </span>
        ${Outcome && html`<div className="ct-status">
          <span className="ct-outcome" data-state=${outcome}>
            <${Outcome} size=${14} aria-hidden="true" />${status}
          </span>
          ${settings && html`<a className="ct-settings" href=${'#' + settings}
            aria-label=${receipt?.service === 'webhook'
              ? '웹훅 설정 · ' + receipt.installation + ' / ' + receipt.label
              : label + ' · ' + keeper + ' ' + settingsTitle}
            title=${settingsTitle}>
            <${Settings2} size=${15} aria-hidden="true" />
          </a>`}
          ${row.flow === 'decision' && chat}
        </div>`}
        <div className="ct-event-sub">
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
            <button className="ct-ref" type="button" key=${scope.key} data-scope=${scope.group} aria-label=${scopeName(scope, services) + ' 범위만 보기'}
              title=${scopeName(scope, services) + ' 범위만 보기'}
              onClick=${() => patch({ scopes: [scope.key] })}>
              ${scope.group !== 'binding' && html`<${scopeIcons[scope.group]} size=${14} aria-hidden="true" />`}
              <bdi>${scope.rowLabel ?? scope.label}</bdi>
            </button>`)}
          ${receipt?.label && receipt.service !== 'webhook' && html`
            <span className="ct-destination"><bdi>#${receipt.label}</bdi></span>`}
          ${row.flow === 'patch' && html`<bdi className="ct-destination">${row.cableId}</bdi>`}
          ${row.flow === 'patch' && !personal && html`
            <button type="button" className="ct-go" aria-expanded=${open}
              aria-label=${[row.patchName, row.cableId, row.outcome === 'attention' ? row.status : row.operation, '통과 기록'].join(' · ')}
              onClick=${() => toggle(row.id)}>통과 기록</button>`}
          ${row.flow === 'change' && html`<small className="ct-change-seq" title="이 구독에서 받은 순서">MCP · #${row.seq}</small>`}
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
              ${open ? '내용 닫기' : '내용 보기'}
            </button>
          `}
          ${row.flow === 'tool' && !row.summary && row.scopes.some(s => s.group === 'task') && row.entry.task_id && html`
            <a className="ct-webhook-link" data-scope="task" href=${'#' + entityPath(ROUTE.workTasks, row.entry.task_id)}>Task 열기</a>`}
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
          ${onTurn && html`<button type="button" className="ct-go" onClick=${onTurn}>같은 턴의 호출 보기</button>`}
          ${row.flow !== 'decision' && chat}
          ${onService && row.flow === 'tool' && !row.summary && html`<button type="button" className="ct-go" onClick=${() => onService(row)}>서비스별 보기</button>`}
        </div>
      </div>
      ${receipt && receipt.service !== 'webhook' && html`
        ${receipt.kind === 'message' && receipt.reservedBotTs ? html`
          <details className="ct-bot-request">
            <summary>이 스레드는 이미 봇 요청을 받았습니다 · Slack 시각 <bdi>${receipt.reservedBotTs}</bdi></summary>
            <p>추가 멘션을 수신하고 새 작업은 시작하지 않았습니다. 원문과 첨부는 저장하지 않습니다.</p>
            <${BotThreadHelp} />
          </details>` : html`
          <${MessageLine} message=${receipt.message} sender=${row.flow === 'out' ? keeperLabel : null}
            compact=${compact} open=${open} toggle=${() => toggle(row.id)} />`}
        ${(receipt.kind === 'reply' || receipt.kind === 'post') && receipt.uploads
          && html`<${UploadDetails} report=${receipt.uploads} service=${receipt.service} />`}
        <${MessageSource} receipt=${receipt} personal=${personal === true} />`}
      ${withdrawal && html`<${Clamped} as="p" className="ct-message">철회 사유 · <bdi>${withdrawal}</bdi><//>`}
      ${row.flow === 'decision' && decisions && (!compact || row.outcome === 'waiting' || open)
        && html`<${DecisionPanel} row=${row.request ?? row} controls=${decisions} />`}
      ${row.flow === 'patch' && (!compact || open) && html`
        <div className="ct-content ct-jacks">
          <small>현재 배선</small>
          <code><bdi>${row.from}</bdi></code> → <code><bdi>${row.to}</bdi></code>
        </div>`}
      ${row.flow === 'patch' && !personal && open && html`
        <${ErrorBoundary} label="케이블 통과 기록" severity="recoverable">
          <${Suspense} fallback=${html`<span className="ct-content" role="status">통과 기록을 여는 중…</span>`}>
            <${cableHistory.Component} key=${row.id} row=${row} />
          <//>
        <//>`}
      ${row.flow === 'tool' && !row.summary && (!compact || open) && html`<${TimelineBody} row=${row} renderResult=${renderResult} />`}
      ${receipt?.kind === 'webhook_in' && receipt.receiptId && html`
        <${WebhookReceiptRow} key=${receipt.receiptId} receipt=${receipt} surface="timeline" remember=${remember}
          byOccurrence=${byOccurrence} expanded=${open} />`}
    </article>
  `
}
