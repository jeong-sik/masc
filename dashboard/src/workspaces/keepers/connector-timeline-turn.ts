import type { ReactNode } from 'react'
import { ChevronRight, Repeat2 } from 'lucide-react'
import { html } from '../../lib/html'
import { KeeperBadge } from '../../components/keeper-badge'
import { clock, ServiceMark } from './connector-timeline-event'
import type { TimelineCall } from './connector-timeline-model'
import type { TurnGroup } from './connector-timeline-turns'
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
