/**
 * The 흐름 section of `Lanes → 목록`: one row per saved patch (`lanes-flows.ts`), each opening that patch on
 * the rack. A patch that is switched off wakes nobody, so it is folded under the rows that are on.
 */

import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import type { Rack } from '../runtime/addon-rack'
import type { GoalItem } from '../work/types'
import { buildFlowList, type FlowRow, type FlowStation } from './lanes-flows'
import type { LaneActivity } from './lanes-model'
import { addonAct, LampFace, ModuleLamps } from './module-lamps'
import type { PatchbaySnapshot } from './patchbay-model'
import { PATCH_STATUS_SEPARATOR } from './patchbay-rack-status'
import './lanes-flows.css'

/** What the list holds of the patch list. */
export type FlowRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  /** `refreshError` says a later read failed while the rows of this one stay drawn. */
  | { readonly kind: 'value'; readonly snapshot: PatchbaySnapshot; readonly refreshError: string | null }

export interface FlowSectionProps {
  readonly read: FlowRead
  readonly activityByKeeper: ReadonlyMap<string, LaneActivity> | null
  readonly rack: Rack | null
  readonly goals: readonly GoalItem[]
  /** Whether the switched-off patches are unfolded. The tab holds it, so a redraw of the board keeps it. */
  readonly offOpen: boolean
  readonly onOffOpenChange: (open: boolean) => void
  readonly onOpenPatch: (patchId: string) => void
  readonly onOpenPatchbay: () => void
}

const GATE_WORDS = { open: '열림', closed: '닫힘', dynamic: '조건부' } as const

function StationLamp(props: { readonly station: FlowStation }) {
  const { lamp } = props.station
  switch (lamp.kind) {
    case 'keeper':
      return lamp.listed
        ? html`<${ModuleLamps} activity=${lamp.activity} />`
        : html`<${LampFace} light="unseen" label="목록에 없음" err=${null} />`
    case 'group': {
      const inbox = lamp.inbox > 0 ? ` · 대기 ${lamp.inbox}` : ''
      return html`<${LampFace} light=${lamp.busy > 0 ? 'pulse' : 'dim'} label=${`턴 ${lamp.busy}/${lamp.members}${inbox}`} err=${null} />`
    }
    case 'missing_group':
      return html`<${LampFace} light="unseen" label="없음" err=${null} />`
    case 'addon': {
      if (lamp.lamp === 'unread') return html`<${LampFace} light="unseen" label="안 읽힘" err=${null} />`
      if (lamp.lamp === null) return html`<${LampFace} light="unseen" label="없음" err=${null} />`
      const act = addonAct(lamp.lamp)
      return html`<${LampFace} light=${act.light} label=${act.label} err=${act.fault === 'err' ? '문제' : null} />`
    }
    case 'join':
      return lamp.waiting > 0 ? html`<${LampFace} light="amber" label=${`${lamp.waiting}건`} err=${null} />` : null
    case 'gate':
      return html`<${LampFace}
        light=${lamp.state === 'open' ? 'lit' : lamp.state === 'closed' ? 'off' : 'dim'}
        label=${GATE_WORDS[lamp.state]}
        err=${null}
      />`
    case 'none':
      return null
  }
}

const OPEN_PATCH_HINT = '패치베이에서 이 패치 열기'

/**
 * The patch's name is the row's one button. Its pane stretches over the whole row, so a click anywhere opens
 * the patch, while the stages stay a list outside the button: a screen reader reads them, not one long name.
 * The pane also covers the pills, so the button's title carries why signals were blocked and how many cables
 * cannot ring.
 */
function FlowRowView(props: { readonly row: FlowRow; readonly onOpen: (patchId: string) => void }) {
  const { row } = props
  const { status } = row
  const title = [status.blocked, status.silent, OPEN_PATCH_HINT]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
  return html`
    <li className="ln-flow" data-testid=${`lanes-flow-${row.id}`} data-enabled=${row.enabled ? 'true' : 'false'}>
      <div className="ln-flow-main">
        <span className="ln-flow-head">
          <button
            type="button"
            className="ln-flow-open"
            title=${title}
            onClick=${() => props.onOpen(row.id)}
          >
            <span className="ln-flow-name">${row.name}</span>
          </button>
          ${row.kindLabel !== null && html`<span className="ln-pill">${row.kindLabel}</span>`}
          <span className="ln-flow-when" data-testid=${`lanes-flow-when-${row.id}`}>
            ${row.enabled ? '' : `${status.power} · `}${status.lastPass}${row.lastSubjectKey === null ? '' : ` · ${row.lastSubjectKey}`}
          </span>
          ${status.flowingCount > 0 && html`<span className="ln-pill tnum" data-tone="info">${status.flowing}</span>`}
          ${status.blockedCount > 0 && html`
            <span className="ln-pill tnum" data-tone="bad">차단 ${status.blockedCount}</span>
          `}
          ${status.silent !== null && html`<span className="ln-pill tnum" data-tone="warn">${status.silent}</span>`}
        </span>
        ${row.stages.length > 0 && html`
          <ol className="ln-flow-stages" role="list" aria-label=${`${row.name} 단계`}>
            ${row.stages.map((stage) => html`
              <li key=${stage.key} className="ln-flow-stage">
                ${stage.stations.map((station) => html`
                  <span key=${station.address} className="ln-flow-station">
                    <span className="ln-flow-station-name">${station.title}</span>
                    <${StationLamp} station=${station} />
                  </span>
                `)}
              </li>
            `)}
          </ol>
        `}
        ${row.missing.length > 0 && html`
          <span className="ln-flow-missing" data-testid=${`lanes-flow-missing-${row.id}`}>${row.missing.join(' · ')}</span>
        `}
      </div>
    </li>
  `
}

export function FlowSection(props: FlowSectionProps) {
  useNowSecondsTicker()
  const { read } = props
  const nowSec = Math.max(nowSecondsSignal.value, Date.now() / 1000)
  const list = read.kind === 'value'
    ? buildFlowList({
        snapshot: read.snapshot,
        activityByKeeper: props.activityByKeeper,
        rack: props.rack,
        goals: props.goals,
        nowSec,
      })
    : null

  return html`
    <section className="ln-flows" data-testid="lanes-flows" aria-label="흐름">
      <header className="ln-spotlight-head">
        <div className="ln-spotlight-title-wrap">
          <h2 className="ln-spotlight-title">흐름</h2>
          ${list !== null && html`<span className="ln-pill tnum" data-testid="lanes-flow-count">켜진 패치 ${list.on.length}</span>`}
        </div>
      </header>

      ${read.kind === 'loading' && html`<p className="ap-muted">패치를 읽는 중…</p>`}
      ${read.kind === 'failed' && html`
        <p className="ap-error" role="alert" data-testid="lanes-flows-failed">패치 목록을 읽지 못했어요: ${read.message}</p>
      `}
      ${read.kind === 'value' && read.refreshError !== null && html`
        <p className="ap-error sev-warn" role="status" data-testid="lanes-flows-stale">
          패치 목록을 다시 읽지 못했어요. 마지막으로 읽은 내용이에요: ${read.refreshError}
        </p>
      `}
      ${list !== null && list.firingsError !== null && html`
        <p className="ap-error sev-warn" role="status" data-testid="lanes-flows-firings">
          신호 기록을 읽지 못해 마지막 통과 시각이 빠졌을 수 있어요: ${list.firingsError}
        </p>
      `}

      ${list !== null && list.on.length === 0 && list.off.length === 0 && list.refused.length === 0 && html`
        <div className="ap-card ln-flows-empty" data-testid="lanes-flows-empty">
          <p className="ap-muted">저장된 패치가 없어요. 패치베이에서 패치를 저장하면 여기에 흐름으로 보여요.</p>
          <button type="button" className="btn-ghost" onClick=${props.onOpenPatchbay}>패치베이 열기</button>
        </div>
      `}

      ${list !== null && (list.on.length > 0 || list.refused.length > 0) && html`
        <ul className="ln-flow-list">
          ${list.on.map((row) => html`<${FlowRowView} key=${row.id} row=${row} onOpen=${props.onOpenPatch} />`)}
          ${list.refused.map((file) => html`
            <li key=${`refused:${file.idOrFile}`} className="ln-flow" data-refused="true" data-testid=${`lanes-flow-refused-${file.idOrFile}`}>
              <div className="ln-flow-main">
                <span className="ln-flow-head">
                  <span className="ln-fault-mark" aria-hidden="true">!</span>
                  <span className="ln-flow-name">${file.idOrFile}</span>
                  <span className="ln-flow-when">읽지 못함 · ${file.reason}</span>
                </span>
              </div>
            </li>
          `)}
        </ul>
      `}

      ${list !== null && list.off.length > 0 && html`
        <details
          className="ln-flows-off"
          data-testid="lanes-flows-off"
          open=${props.offOpen}
          onToggle=${(event: { readonly currentTarget: HTMLDetailsElement }) => props.onOffOpenChange(event.currentTarget.open)}
        >
          <summary>꺼진 패치 ${list.off.length}</summary>
          <ul className="ln-flow-list">
            ${list.off.map((row) => html`<${FlowRowView} key=${row.id} row=${row} onOpen=${props.onOpenPatch} />`)}
          </ul>
        </details>
      `}
    </section>
  `
}
