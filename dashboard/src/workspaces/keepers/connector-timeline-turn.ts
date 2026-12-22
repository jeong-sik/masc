import { useId, type ReactNode } from 'react'
import { ChevronRight, Repeat2 } from 'lucide-react'
import { html } from '../../lib/html'
import { KeeperBadge } from '../../components/keeper-badge'
import { clock, ServiceMark } from './connector-timeline-event'
import { receiptStatus, type TimelineCall, type TimelineReceipt } from './connector-timeline-model'
import type { ChatGroup, TurnGroup } from './connector-timeline-turns'
import './connector-timeline-turn.css'

interface Operation {
  readonly key: string
  readonly providerId: string
  readonly service: string
  readonly operation: string
  readonly count: number
}

function operations(rows: readonly TimelineCall[]): Operation[] {
  const byKey = new Map<string, Operation>()
  for (const row of rows) {
    const key = JSON.stringify([row.connection.providerId, row.operation])
    const seen = byKey.get(key)
    byKey.set(key, seen ? { ...seen, count: seen.count + 1 }
      : { key, providerId: row.connection.providerId, service: row.connection.providerLabel, operation: row.operation, count: 1 })
  }
  return [...byKey.values()]
}

/** One Keeper turn's connector calls behind a single line: what it called and
 *  how often, how many repeat an earlier turn's call, and how many failed.
 *  The counts are of the calls this list shows; a filter or a page boundary
 *  can leave some of the turn's calls out, so the line says 「보이는 호출」. */
export function TurnRow({ group, names, repeats, open, toggle, children }: {
  readonly group: TurnGroup
  readonly names?: ReadonlyMap<string, string>
  readonly repeats: ReadonlyMap<string, number>
  readonly open: boolean
  readonly toggle: () => void
  readonly children: ReactNode
}) {
  const first = group.rows[0]
  const keeper = names?.get(group.keeper) ?? group.keeper
  const repeated = group.rows.filter(row => repeats.has(row.id))
  const earlier = repeated.length > 0 ? repeats.get(repeated[0]!.id) : undefined
  const failed = group.rows.filter(row => row.outcome === 'failed').length
  const callsId = group.id + ':calls'
  return html`<div role="group" className="ct-turn" data-open=${open} aria-label=${`${keeper} · 턴 #${group.turn} · 보이는 호출 ${group.rows.length}건`}>
    <div className="ct-row ct-turn-head" data-flow="tool">
      <div className="ct-line">
        <time dateTime=${first.instant?.toISOString()}>${first.instant ? clock.format(first.instant) : '—'}</time>
        <button type="button" className="ct-turn-toggle" aria-expanded=${open} aria-controls=${open ? callsId : undefined}
          onClick=${toggle}>
          <${ChevronRight} size=${15} aria-hidden="true" />
          <${KeeperBadge} id=${group.keeper} name=${keeper} portrait size="sm" variant="sigil" />
          <bdi>${keeper}</bdi>
          <span className="ct-turn-count">턴 #${group.turn} · 보이는 호출 ${group.rows.length}건</span>
        </button>
        <ul className="ct-turn-ops" aria-label="부른 도구">
          ${operations(group.rows).map(op => html`<li key=${op.key}>
            <${ServiceMark} id=${op.providerId} label=${op.service} /><bdi>${op.operation}</bdi>
            ${op.count > 1 && html`<span>×${op.count}</span>`}
          </li>`)}
        </ul>
        ${repeated.length > 0 && html`<small className="ct-turn-repeat"
          title="같은 도구에 같은 입력을 보낸 호출입니다. 서버가 기록한 입력 지문으로 비교합니다.">
          <${Repeat2} size=${14} aria-hidden="true" />
          턴 #${earlier} 반복 ${repeated.length === group.rows.length ? '· 전부' : repeated.length + '건'}
        </small>`}
        ${failed > 0 && html`<small className="ct-turn-failed">실패 ${failed}건</small>`}
      </div>
    </div>
    ${open && html`<div id=${callsId} className="ct-turn-calls">${children}</div>`}
  </div>`
}

// Keep the first message in the selected sort order visible. Expanding never makes a reader leave
// this stream, and does not issue a second read of a private channel.
export function ConversationRow({ group, open, toggle, render }: {
  group: ChatGroup; open: boolean; toggle: () => void; render: (row: TimelineReceipt) => ReactNode
}) {
  const id = useId()
  const [current, ...others] = group.rows
  const unconfirmed = others.filter(row => row.receipt.state === 'unconfirmed').length
  const notSent = others.filter(row => row.receipt.state === 'not_sent').length
  const fileIssues = others.filter(({ receipt }) => (receipt.kind === 'reply' || receipt.kind === 'post')
    && (receipt.uploadsUnreadable || (receipt.uploads && receipt.uploads.counts.confirmed < receipt.uploads.total))).length
  const scope = group.scope === 'thread' ? '스레드' : '대화'
  const label = open ? scope + ' 접기' : '이 ' + scope + '의 다른 메시지 ' + others.length + '건'
  const uncertain = !open && unconfirmed > 0 ? receiptStatus.unconfirmed + ' ' + unconfirmed + '건' : null
  const failed = !open && notSent > 0 ? receiptStatus.not_sent + ' ' + notSent + '건' : null
  const files = !open && fileIssues > 0 ? '첨부 확인 필요 ' + fileIssues + '건' : null
  return html`<section className="ct-conversation" aria-label=${scope + ' ' + group.rows.length + '건'}>
    ${render(current)}
    <button type="button" className="ct-conversation-toggle" aria-controls=${id} aria-expanded=${open}
      aria-label=${[label, uncertain, failed, files].filter(Boolean).join(' ')} onClick=${toggle}>
      <${ChevronRight} size=${14} aria-hidden="true" />
      ${label}
      ${uncertain && html`<span className="ct-outcome" data-state="unsettled">${uncertain}</span>`}
      ${failed && html`<span className="ct-outcome" data-state="failed">${failed}</span>`}
      ${files && html`<span className="ct-outcome" data-state="unsettled">${files}</span>`}
    </button>
    <div className="ct-conversation-history" hidden=${!open} id=${id}>
      ${open && others.map(row => render(row))}
    </div>
  </section>`
}
