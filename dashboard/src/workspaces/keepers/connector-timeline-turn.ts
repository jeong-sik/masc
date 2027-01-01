import { Fragment, useId, useMemo, type ReactNode } from 'react'
import { ChevronRight, Repeat2, Users } from 'lucide-react'
import { html } from '../../lib/html'
import { KeeperBadge } from '../../components/keeper-badge'
import { ServiceMark } from './connector-timeline-event'
import { clock } from './connector-timeline-labels'
import type { ApprovalGroup, TurnGroup, WebhookGroup } from './connector-timeline-turns'
import { TimelineStamp } from './connector-timeline-selection'
import { operations, windowSummary, type Operation, type TimeWindow, type WindowColumns } from './connector-timeline-windows'
import './connector-timeline-turn.css'

/** One Keeper turn's connector calls behind a single line: what it called and
 *  how often, how many repeat an earlier turn's call, and how many failed.
 *  The counts are of the calls this list shows; a filter or a server read limit
 *  can leave some of the turn's calls out, so the line says 「보이는 호출」. */
export function TurnRow({ group, names, repeats, open, toggle, children }: {
  readonly group: TurnGroup
  readonly names?: ReadonlyMap<string, string>
  readonly repeats: ReadonlyMap<string, number>
  readonly open: boolean
  readonly toggle: () => void
  readonly children: ReactNode
}) {
  const keeper = names?.get(group.keeper) ?? group.keeper
  const repeated = group.rows.filter(row => repeats.has(row.id))
  const earlier = repeated.length > 0 ? repeats.get(repeated[0]!.id) : undefined
  const failed = group.rows.filter(row => row.outcome === 'failed').length
  const callsId = group.id + ':calls'
  return html`<div role="group" className="ct-turn" data-open=${open} aria-label=${`${keeper} · 턴 #${group.turn} · 보이는 호출 ${group.rows.length}건`}>
    <div className="ct-row ct-turn-head" data-flow="tool">
      <div className="ct-line">
        <${TimelineStamp} rows=${group.rows} />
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

// A folded line has room for a few portraits and fewer names; the rest are counted.
const shownPortraits = 4
const shownNames = 2
const times = ({ operation, count }: Operation) => operation + ' ' + count.toLocaleString()
const columnCount = ({ services, others }: WindowColumns) => ({ '--ct-window-columns': services.length + Number(others) })

/** The names of the columns the folded lines count in. Each line says them
 *  again to a screen reader, and shows their marks where the columns do not fit. */
export function WindowHead({ columns }: { readonly columns: WindowColumns }) {
  return html`<div className="ct-window-head" aria-hidden="true" style=${columnCount(columns)}>
    <span>시간</span>
    ${columns.services.map(({ providerId, service }) => html`<span key=${providerId} className="ct-window-count">
      <${ServiceMark} id=${providerId} label=${service} /><bdi>${service}</bdi></span>`)}
    ${columns.others && html`<span className="ct-window-count">그 외</span>`}
    <span>Keeper</span>
  </div>`
}

function WindowCount({ service, count, children }: { readonly service: string; readonly count: number; readonly children?: ReactNode }) {
  return count === 0 ? html`<span className="ct-window-count" data-empty="true" aria-hidden="true">–</span>`
    : html`<span className="ct-window-count" title=${service}>${children}<span className="sr-only">${service} </span><b>${count.toLocaleString()}</b></span>`
}

/** One stretch of the clock behind a single line: how many records went through
 *  each service, who acted, and how many calls failed or questions still wait.
 *  Opened, it first says what each Keeper did; the lines themselves follow. */
export function WindowRow({ span, columns, names, open, toggle }: {
  readonly span: TimeWindow; readonly columns: WindowColumns; readonly names?: ReadonlyMap<string, string>
  readonly open: boolean; readonly toggle: () => void
}) {
  const { counts, others, keepers, failed, waiting } = useMemo(() => windowSummary(span, columns), [span, columns])
  const nameOf = (keeper: string | null) => keeper === null ? '공용' : names?.get(keeper) ?? keeper
  const portrait = (keeper: string | null) => keeper === null
    ? html`<span className="ct-window-shared" role="img" aria-label="공용"><${Users} size=${14} aria-hidden="true" /></span>`
    : html`<${KeeperBadge} id=${keeper} name=${nameOf(keeper)} portrait size="sm" variant="sigil" />`
  const unnamed = keepers.length - shownNames
  return html`<${Fragment}>
    <button type="button" className="ct-window" aria-expanded=${open} onClick=${toggle} style=${columnCount(columns)}>
      <span className="ct-window-range"><${ChevronRight} size=${16} aria-hidden="true" />${span.range}</span>
      <span className="ct-window-counts">
        ${columns.services.map(({ providerId, service }, i) => html`<${WindowCount} key=${providerId} service=${service} count=${counts[i] ?? 0}>
          <${ServiceMark} id=${providerId} label=${service} /><//>`)}
        ${columns.others && html`<${WindowCount} service="그 외" count=${others}><span className="ct-window-others" aria-hidden="true">그 외</span><//>`}
      </span>
      <span className="ct-window-keepers" title=${keepers.map(({ keeper }) => nameOf(keeper)).join(', ')}>
        ${keepers.slice(0, shownPortraits).map(({ keeper }) => html`<${Fragment} key=${keeper ?? ''}>${portrait(keeper)}<//>`)}
        ${keepers.length > shownPortraits && html`<span className="ct-window-rest">
          <span aria-hidden="true">+${keepers.length - shownPortraits}</span><span className="sr-only">Keeper ${keepers.length - shownPortraits}명 더</span></span>`}
        <span className="ct-window-names">${keepers.slice(0, shownNames).map(({ keeper }) => nameOf(keeper)).join(', ')}</span>
        ${unnamed > 0 && html`<span className="ct-window-unnamed">외 ${unnamed}</span>`}
      </span>
      <span className="ct-window-state">
        ${failed > 0 && html`<span data-state="failed">실패 ${failed.toLocaleString()}</span>`}
        ${waiting > 0 && html`<span data-state="waiting">응답 대기 ${waiting.toLocaleString()}</span>`}
        <span>${span.rows.length.toLocaleString()}건</span>
      </span>
    </button>
    ${open && html`<ul className="ct-window-did" aria-label="Keeper별로 한 일">
      ${keepers.map(({ keeper, did }) => html`<li key=${keeper ?? ''}>
        <strong>${portrait(keeper)}<bdi>${nameOf(keeper)}</bdi></strong>
        <span>${did.map(([first, ...more]) => first && html`<span key=${first.providerId} title=${first.service}>
          <${ServiceMark} id=${first.providerId} label=${first.service} />${[first, ...more].map(times).join(', ')}</span>`)}</span>
      </li>`)}
    </ul>`}
  <//>`
}

export function ActivityGroupRow({ group, names, open, toggle, children }: {
  group: ApprovalGroup | WebhookGroup; names?: ReadonlyMap<string, string>; open: boolean; toggle: () => void; children: ReactNode
}) {
  const detailsId = useId()
  const first = group.rows[0]
  const hook = group.kind === 'webhooks' ? group.rows[0].receipt : null
  const keeperId = group.kind === 'approvals' ? group.rows[0].keeper : group.rows[0].receipt.keeper
  const keeper = keeperId ? names?.get(keeperId) ?? keeperId : '공용'
  const times = [first.instant!, group.rows.at(-1)!.instant!].sort((a, b) => a.getTime() - b.getTime())
  const range = times.map(at => clock.format(at)).join(' – ')
  const label = (hook ? '웹훅 수신 ' : '자동 승인 ') + group.rows.length.toLocaleString() + '건'
  const action = group.kind === 'approvals' ? group.rows[0].operationLabel ?? group.rows[0].operation
    : [hook?.installation, hook?.label, hook?.delivery?.githubEvent ?? hook?.delivery?.cloudEvent?.type]
      .filter(Boolean).join(' / ')
  return html`<section className=${hook ? 'ct-turn ct-webhooks' : 'ct-turn ct-approvals'} data-open=${open}
    aria-label=${[keeper, label, hook && action].filter(Boolean).join(' · ')}>
    <div className="ct-approval-head">
      <${TimelineStamp} rows=${group.rows}>
        <span className="ct-approval-clock">${range}</span>
      <//>
      <button className="ct-turn-toggle" type="button" aria-expanded=${open} aria-controls=${open ? detailsId : undefined}
        onClick=${toggle}>
        <${ChevronRight} size=${16} aria-hidden="true" />
        <strong>${label}</strong>
        <span className="ct-approval-tool" data-provider=${first.connection.providerId}>
          <${ServiceMark} id=${first.connection.providerId} label=${first.connection.providerLabel} />
          <bdi>${hook ? action : first.connection.providerLabel + ' · ' + action}</bdi>
        </span>
        ${hook?.kept && html`<span className="ct-kept">넘기지 않음</span>`}
        <span className="ct-approval-keeper">
          ${keeperId && html`<${KeeperBadge} id=${keeperId} name=${keeper} portrait size="sm" variant="sigil" />`}
          <bdi>${keeper}</bdi>
        </span>
      </button>
    </div>
    ${open && html`<div className="ct-approval-items" id=${detailsId}>${children}</div>`}
  </section>`
}
