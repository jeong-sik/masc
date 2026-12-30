import { useId } from 'react'
import { ChevronDown, MessageCircle, Settings2 } from 'lucide-react'
import { html } from '../../lib/html'
import { KeeperBadge } from '../../components/keeper-badge'
import { connectorTimelinePath, settingsConnectorsPath } from '../../routes/paths'
import { MessageLine, ServiceMark } from './connector-timeline-event'
import { clock } from './connector-timeline-labels'
import { MessageSource } from './connector-message-source'
import { UploadDetails } from './connector-upload-details'
import { scopeIcons, scopeName } from './connector-timeline-facets'
import { receiptActions, receiptDelivery, receiptStatus } from './external-activity'
import type { TimelineFilters } from './connector-timeline-model'
import type { ChatGroup, ChatReceiptRow } from './connector-timeline-turns'
import { TimelinePick, TimelineStamp } from './connector-timeline-selection'
import './connector-conversation-card.css'

const minuteClock = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter(undefined, { granularity: 'grapheme' }) : null

function speakerInitial(name: string): string {
  const clean = name.trim().replace(/^@/, '').normalize('NFC')
  const first = segmenter?.segment(clean)[Symbol.iterator]().next().value?.segment ?? Array.from(clean)[0] ?? '?'
  return /^[a-z]$/.test(first) ? first.toUpperCase() : first
}

function speakerTint(name: string): number {
  let hash = 0
  for (let i = 0; i < name.length; i++) hash = (hash * 31 + name.charCodeAt(i)) >>> 0
  return hash % 5
}

function speakerOf(row: ChatReceiptRow, keeperLabel: string): {
  readonly name: string
  readonly authorId: string | null
  readonly isOperator: boolean
} {
  const message = row.receipt.message
  if (message?.status === 'shown') {
    if (message.writer === 'operator') return { name: '운영자', authorId: message.authorId, isOperator: true }
    return {
      name: message.author ?? (row.flow === 'out' ? keeperLabel : '참여자'),
      authorId: message.authorId,
      isOperator: false,
    }
  }
  return { name: row.flow === 'out' ? keeperLabel : '참여자', authorId: null, isOperator: false }
}

function deliveryRole(row: ChatReceiptRow, operator: boolean): string | null {
  switch (row.receipt.kind) {
    case 'post': return operator ? '운영자 발신' : 'Keeper 발신'
    case 'reply': return operator ? '운영자 답장' : 'Keeper 답장'
    case 'message':
    case 'ambient': return null
  }
}

interface SpeakerBurst {
  readonly key: string
  readonly speaker: string
  readonly authorId: string | null
  readonly flow: 'in' | 'out'
  readonly isOperator: boolean
  readonly roleLabel: string | null
  readonly issue: 'failed' | 'unsettled' | undefined
  readonly rows: [ChatReceiptRow, ...ChatReceiptRow[]]
}

function groupBursts(rows: readonly ChatReceiptRow[], keeperLabel: string): SpeakerBurst[] {
  const grouped: Omit<SpeakerBurst, 'roleLabel' | 'issue'>[] = []
  for (const row of rows) {
    const { name, authorId, isOperator } = speakerOf(row, keeperLabel)
    const burstKey = JSON.stringify([row.flow, isOperator, authorId, name])
    const last = grouped[grouped.length - 1]
    if (last && last.key === burstKey) {
      last.rows.push(row)
    } else {
      grouped.push({ key: burstKey, speaker: name, authorId, flow: row.flow, isOperator, rows: [row] })
    }
  }
  return grouped.map(burst => {
    const [first] = burst.rows
    const roleLabel = burst.rows.every(row => row.receipt.kind === first.receipt.kind)
      ? deliveryRole(first, burst.isOperator) : null
    const issue = burst.rows.some(row => row.outcome === 'failed') ? 'failed'
      : burst.rows.some(row => row.outcome !== 'succeeded') ? 'unsettled'
      : undefined
    return { ...burst, roleLabel, issue }
  })
}

function timeSpan(rows: readonly ChatReceiptRow[]): string | null {
  let earliest: Date | null = null
  let latest: Date | null = null
  for (const row of rows) {
    if (!row.instant) continue
    if (!earliest || row.instant.getTime() < earliest.getTime()) earliest = row.instant
    if (!latest || row.instant.getTime() > latest.getTime()) latest = row.instant
  }
  if (!earliest || !latest) return null
  const start = minuteClock.format(earliest)
  const end = minuteClock.format(latest)
  return start === end ? start : `${start}–${end}`
}

function groupActionLabel(group: ChatGroup): string {
  if (group.scope === 'thread') return '스레드'
  if (group.rows.every(row => row.receipt.kind === 'ambient')) return receiptActions.ambient
  return '대화'
}

export interface ConversationCardProps {
  readonly group: ChatGroup
  readonly services: ReadonlyMap<string, string>
  readonly names?: ReadonlyMap<string, string>
  readonly personal?: boolean
  readonly compact: boolean
  readonly byOccurrence: boolean
  readonly newestFirst: boolean
  readonly citedId?: string | null
  readonly open: boolean
  readonly toggle: () => void
  readonly rowOpen: (row: ChatReceiptRow) => boolean
  readonly onToggleRow: (row: ChatReceiptRow) => void
  readonly patch: (values: TimelineFilters) => void
  readonly onKeeper?: (name: string) => void
}

/** Displays a Discord, Slack, Telegram, or iMessage conversation with 3-tier hierarchy:
 *  1) shared platform/channel/thread header, 2) consecutive speaker bursts, and
 *  3) compact message lines. Collapsed shows the leading row in the timeline sort order;
 *  expanded reads chronologically (oldest top, newest bottom) like chat threads. */
export function ConversationCard({
  group, services, names, personal, compact, byOccurrence, newestFirst, citedId,
  open, toggle, rowOpen, onToggleRow, patch, onKeeper,
}: ConversationCardProps) {
  const surfaceId = useId()
  const [current, ...others] = group.rows
  const { connection, receipt } = current
  const service = connection.providerId
  const serviceLabel = connection.providerLabel
  const keeper = receipt.keeper
  const keeperLabel = names?.get(keeper) ?? keeper
  const channelLabel = group.rows.find(row => row.receipt.label)?.receipt.label ?? null
  const scopeWord = group.scope === 'thread' ? '스레드' : '대화'
  const actionLabel = groupActionLabel(group)
  const span = timeSpan(group.rows)
  const incoming = group.rows.filter(row => row.flow === 'in').length
  const outgoing = group.rows.length - incoming

  const unconfirmed = others.filter(row => row.receipt.state === 'unconfirmed').length
  const notSent = others.filter(row => row.receipt.state === 'not_sent').length
  const fileIssues = others.filter(({ receipt: r }) => receiptDelivery(r).hasFileIssues).length
  const label = open ? scopeWord + ' 접기' : '이 ' + scopeWord + '의 다른 메시지 ' + others.length + '건'
  const uncertain = !open && unconfirmed > 0 ? receiptStatus.unconfirmed + ' ' + unconfirmed + '건' : null
  const failed = !open && notSent > 0 ? receiptStatus.not_sent + ' ' + notSent + '건' : null
  const files = !open && fileIssues > 0 ? '첨부 확인 필요 ' + fileIssues + '건' : null

  const visibleRows = open
    ? (newestFirst ? [...group.rows].reverse() : group.rows)
    : [current]
  const bursts = groupBursts(visibleRows, keeperLabel)

  const leadSpeaker = speakerOf(current, keeperLabel).name
  const otherSpeakers = !open
    ? [...new Set(others.map(row => speakerOf(row, keeperLabel).name).filter(name => name !== leadSpeaker))]
    : []

  const settingsHref = personal ? null : settingsConnectorsPath({ connector: receipt.service, keeper })

  return html`
    <section className="ct-conversation" data-service=${receipt.service} data-context=${group.scope}
      data-open=${open} aria-label=${scopeWord + ' ' + group.rows.length + '건'}>
      <header className="ct-conv-head">
        <${TimelineStamp} rows=${group.rows} />
        <button type="button" className="ct-conv-svc" data-provider=${service}
          aria-label=${serviceLabel + '만 보기'} onClick=${() => patch({ services: [service] })}>
          <${ServiceMark} id=${service} label=${serviceLabel} />
          <bdi>${serviceLabel}</bdi>
        </button>
        ${channelLabel && html`
          <span className="ct-conv-sep" aria-hidden="true">/</span>
          <span className="ct-conv-channel" title=${`#${channelLabel}`}><bdi>#${channelLabel}</bdi></span>
        `}
        <span className="ct-conv-scope" data-scope=${group.scope}>${actionLabel}</span>
        <button type="button" className="ct-keeper" aria-label=${keeperLabel + ' Keeper만 보기'}
          onClick=${() => patch({ keepers: [keeper] })}>
          <${KeeperBadge} id=${keeper} name=${keeperLabel} portrait size="sm" variant="sigil" />
          <bdi>${keeperLabel}</bdi>
        </button>
        ${current.scopes.map(scope => html`
          <button className="ct-ref" type="button" key=${scope.key} data-scope=${scope.group}
            aria-label=${scopeName(scope, services) + ' 범위만 보기'}
            title=${scopeName(scope, services) + ' 범위만 보기'}
            onClick=${() => patch({ scopes: [scope.key] })}>
            ${scope.group !== 'binding' && html`<${scopeIcons[scope.group]} size=${13} aria-hidden="true" />`}
            <bdi>${scope.rowLabel ?? scope.label}</bdi>
          </button>
        `)}
        <div className="ct-conv-meta">
          <span className="ct-conv-count">표시 ${group.rows.length}건</span>
          ${incoming > 0 && outgoing > 0 && html`<span>수신 ${incoming} · 발신 ${outgoing}</span>`}
          ${span && html`<span className="ct-conv-span">${span}</span>`}
          ${onKeeper && html`
            <button type="button" className="ct-conv-action" title=${keeperLabel + ' 대화 열기'}
              aria-label="대화 열기" aria-description=${keeperLabel} onClick=${() => onKeeper(keeper)}>
              <${MessageCircle} size=${14} aria-hidden="true" />
            </button>
          `}
          ${settingsHref && html`
            <a className="ct-settings ct-conv-action" href=${'#' + settingsHref}
              aria-label=${serviceLabel + ' · ' + keeper + ' 메신저 설정'} title="메신저 설정">
              <${Settings2} size=${14} aria-hidden="true" />
            </a>
          `}
        </div>
      </header>
      <div className="ct-conv-card">
        <div className="ct-chat-surface" id=${surfaceId}>
          ${bursts.map((burst, burstIndex) => html`
            <div key=${burst.key + ':' + burstIndex} className="ct-burst"
              data-flow=${burst.flow} data-issue=${burst.issue}>
              <span className="ct-chat-avatar" data-tint=${speakerTint(burst.speaker)} aria-hidden="true">
                ${speakerInitial(burst.speaker)}
              </span>
              <div className="ct-burst-lines">
                ${burst.rows.map((row, index) => {
                  const r = row.receipt
                  const delivery = receiptDelivery(r)
                  const rowRole = burst.roleLabel === null ? deliveryRole(row, burst.isOperator) : null
                  const showStatus = row.flow === 'out' || row.outcome !== 'succeeded'
                  const receiptTime = row.instant && byOccurrence && row.instant.getTime() !== new Date(r.ts * 1000).getTime()
                    ? new Date(r.ts * 1000) : null
                  return html`
                    <article key=${row.id} className="ct-chat-msg" data-cited=${row.id === citedId || undefined}
                      tabIndex=${row.id === citedId ? -1 : undefined}
                      data-flow=${row.flow} data-outcome=${row.outcome}
                      data-tagged=${index === 0 || showStatus || undefined}>
                      ${open && html`<${TimelinePick} rows=${[row]} />`}
                      ${(index === 0 || showStatus) && html`
                        <div className="ct-chat-msg-tags">
                          ${index === 0 && html`<strong className="ct-burst-speaker" title=${burst.authorId ?? undefined}><bdi>${burst.speaker}</bdi></strong>`}
                          ${index === 0 && burst.roleLabel && html`<span className="ct-burst-role">${burst.roleLabel}</span>`}
                          ${rowRole && html`<span className="ct-burst-role">${rowRole}</span>`}
                          ${showStatus && html`<span className="ct-outcome" data-state=${row.outcome}>${delivery.headline}</span>`}
                        </div>
                      `}
                      ${row.instant
                        ? html`<a className="ct-receipt-link ct-chat-ts"
                            href=${'#' + connectorTimelinePath({ kind: 'receipt', id: r.id }, personal)}
                            title=${receiptTime ? '수신 시각 기준 · ' + receiptTime.toLocaleString('ko-KR') : '이 기록부터 수발신 보기'}
                            aria-label=${receiptTime
                              ? `${serviceLabel} · 수신 시각 ${clock.format(receiptTime)} 기준으로 이 기록 보기`
                              : `${serviceLabel} · ${clock.format(row.instant)}부터 수발신 보기`}>${clock.format(row.instant)}</a>`
                        : html`<time className="ct-chat-ts">—</time>`}
                      <${MessageLine}
                        message=${r.message}
                        sender=${row.flow === 'out' ? keeperLabel : null}
                        compact=${compact}
                        open=${rowOpen(row)}
                        toggle=${() => onToggleRow(row)}
                        showAuthor=${false}
                      />
                      ${(r.kind === 'reply' || r.kind === 'post') && r.uploads && html`
                        <${UploadDetails} report=${r.uploads} service=${r.service} />
                      `}
                      <${MessageSource} receipt=${r} personal=${personal === true} />
                    </article>
                  `
                })}
              </div>
            </div>
          `)}
        </div>

        <footer className="ct-conv-foot">
          <button type="button" className="ct-conversation-toggle" aria-controls=${surfaceId} aria-expanded=${open}
            aria-label=${[label, uncertain, failed, files].filter(Boolean).join(' ')} onClick=${toggle}>
            <${ChevronDown} size=${14} aria-hidden="true" />
            <span>${label}</span>
            ${uncertain && html`<span className="ct-outcome" data-state="unsettled">${uncertain}</span>`}
            ${failed && html`<span className="ct-outcome" data-state="failed">${failed}</span>`}
            ${files && html`<span className="ct-outcome" data-state="unsettled">${files}</span>`}
          </button>
          ${otherSpeakers.length > 0 && html`
            <span className="ct-conv-people" aria-hidden="true">
              <span className="ct-mini-avatars">
                ${otherSpeakers.slice(0, 3).map(name => html`
                  <span key=${name} className="ct-chat-avatar" data-tint=${speakerTint(name)}>${speakerInitial(name)}</span>
                `)}
              </span>
              <span className="ct-conv-names" title=${`외 ${otherSpeakers.join(', ')}`}>외 ${otherSpeakers.join(', ')}</span>
            </span>
          `}
          ${open && html`<span className="ct-conv-order">시간순</span>`}
        </footer>
      </div>
    </section>
  `
}
