/**
 * The 흐름 section of `Lanes → 목록`: one row per saved patch (`lanes-flows.ts`), each opening that patch on
 * the rack. A row draws one line for each track of the patch (the modules its cables join) and one line for
 * the modules no cable touches. A patch that is switched off wakes nobody, so it is folded under the rows
 * that are on.
 */

import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import type { Rack } from '../runtime/addon-rack'
import type { FlowArrival, FlowCableGroup, FlowSideKind } from './lanes-flow-hops'
import { buildFlowList, type FlowList, type FlowRow, type FlowStation } from './lanes-flows'
import type { LaneActivity, LanesGoal } from './lanes-model'
import { addonAct, LampFace, ModuleLamps } from './module-lamps'
import { FoldedDiagram, PatchDiagram } from './patchbay-diagram-view'
import { patchOwnerLabel, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { QUEUED_ROWS_TEXT, queuedElsewhereText } from '../../components/patchbay/patchbay-queued-rows'
import { unreadQueuesText } from '../../lib/patchbay-delivery'
import { PATCH_STATUS_SEPARATOR } from './patchbay-rack-status'
import { refusedReasonLabel } from '../../lib/patchbay-refused-reason'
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
  readonly goals: readonly LanesGoal[]
  /** Whether the switched-off patches are unfolded. The tab holds it, so a redraw of the board keeps it. */
  readonly offOpen: boolean
  readonly onOffOpenChange: (open: boolean) => void
  readonly onOpenPatch: (patchId: string) => void
  /** Opens the Keeper a row's module stands for, by the Keeper's name. */
  readonly onOpenKeeper: (name: string) => void
  readonly onOpenPatchbay: () => void
  /** Pre-computed / filtered flow list when controlled by `WorkflowsTabBoard`. */
  readonly flowList?: FlowList | null
  readonly totalOnCount?: number
  readonly totalOffCount?: number
  readonly totalRefusedCount?: number
  readonly filterActive?: boolean
  readonly onClearFilter?: () => void
  /** Active `KeyJ`/`KeyK` keyboard navigation key (`flow:<id>`). */
  readonly activeNavKey?: string | null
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
      // The server calls a member busy while its turn runs or an event it received waits in its queue, and
      // stopped while a wake cannot reach it.
      const stopped = lamp.stopped > 0 ? ` · 멈춤 ${lamp.stopped}` : ''
      return html`<${LampFace} light=${lamp.busy > 0 ? 'pulse' : 'dim'} label=${`바쁨 ${lamp.busy}/${lamp.members}${stopped}`} err=${null} />`
    }
    case 'missing_group':
      return html`<${LampFace} light="unseen" label="없음" err=${null} />`
    case 'addon': {
      if (lamp.lamp === 'unread') return html`<${LampFace} light="unseen" label="안 읽힘" err=${null} />`
      if (lamp.lamp === null) return html`<${LampFace} light="unseen" label="없음" err=${null} />`
      const act = addonAct(lamp.lamp)
      return html`<${LampFace} light=${act.light} label=${act.label} err=${act.fault === 'err' ? '문제' : null} />`
    }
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

/**
 * The arrow in front of a stage, drawn from the cables that reach it from the stage before. It carries the
 * rack's word for what those cables are doing, or when a signal last passed cables that hold history and
 * nothing else. A patch that is switched off passes no signal, so its arrow carries no word. Two stages no
 * cable joins get a divider, not an arrow.
 */
function StageArrival(props: { readonly arrival: FlowArrival }) {
  const { arrival } = props
  switch (arrival.kind) {
    case 'first':
      return null
    case 'unlinked':
      return html`<span className="ln-flow-gap"><span className="sr-only">앞 단계와 잇는 케이블 없음</span></span>`
    case 'linked':
      if (arrival.signal === null) {
        return html`
          <span className="ln-flow-hop" data-state="off">
            <span className="sr-only">앞 단계에서 오는 케이블 ${arrival.cableCount}개</span>
            <span className="ln-flow-hop-shaft" data-end="true" aria-hidden="true"></span>
          </span>
        `
      }
      return html`
        <span className="ln-flow-hop" data-state=${arrival.signal.state}>
          <span className="ln-flow-hop-shaft" aria-hidden="true"></span>
          <span className="sr-only">앞 단계에서 오는 케이블 ${arrival.cableCount}개 · </span>
          <span className="ln-flow-hop-word">${arrival.signal.word}</span>
          <span className="ln-flow-hop-shaft" data-end="true" aria-hidden="true"></span>
        </span>
      `
  }
}

const OPEN_KEEPER_HINT = 'Keeper 대화 열기'

/**
 * One module of a row: its name, its lamp, and the wakes still in its queue. A Keeper the roster holds is a
 * button that opens that Keeper; a click anywhere else in the row opens the patch. A Keeper the roster was
 * read without has nothing to open, so it stays a label, as a group, an Add-on and a utility do.
 */
function StationBox(props: { readonly station: FlowStation; readonly onOpenKeeper: (name: string) => void }) {
  const { station } = props
  const { lamp } = station
  const parts = html`
    <span className="ln-flow-station-name">${station.title}</span>
    <${StationLamp} station=${station} />
    ${station.queued !== null && html`
      <span className="ln-flow-queued tnum" title=${QUEUED_ROWS_TEXT.hint}>${station.queued.word}</span>
    `}
  `
  if (lamp.kind === 'keeper' && lamp.listed) {
    return html`
      <button
        type="button"
        className="ln-flow-station"
        title=${OPEN_KEEPER_HINT}
        onClick=${() => props.onOpenKeeper(lamp.name)}
      >${parts}</button>
    `
  }
  return html`<span className="ln-flow-station">${parts}</span>`
}

/** Where a cable that joins no two neighbouring stages of its track runs. */
const SIDE_WORDS: Readonly<Record<FlowSideKind, string>> = {
  back: '되돌아가는 케이블',
  within: '같은 단계 케이블',
  skips: '건너뛰는 케이블',
}

/** The cables the layout does not place: they are on no track. */
const UNPLACED_CABLES_WORD = '배치에 없는 케이블'

/** How many cables a group holds and, on a patch that is on, what they are doing. */
function cableGroupText(word: string, group: FlowCableGroup): string {
  return `${word} ${group.cableCount}${group.signal === null ? '' : ` · ${group.signal.word}`}`
}

/**
 * A list's name, with which line of the row it belongs to when the row draws more than one. In words: a screen
 * reader may read "1/3" as a fraction.
 */
function trackLabel(label: string, index: number, trackCount: number): string {
  return trackCount === 1 ? label : `${label}, ${trackCount}줄 중 ${index + 1}번째`
}

const OPEN_PATCH_HINT = 'Patchbay에서 이 패치 열기'

/**
 * The patch's name is the row's button. Its pane stretches over the whole row, so a click anywhere opens
 * the patch, while the stages stay a list outside the button: a screen reader reads them, not one long name.
 * The pane also covers the pills, so the button's title carries how many cables cannot ring and, on a patch that
 * is on, why signals were blocked. Two things are drawn over the pane: a Keeper's station, which opens the
 * Keeper, and the folded flowchart, which opens, pans and zooms in place.
 */
function FlowRowView(props: {
  readonly row: FlowRow
  /** The patch the row reads, drawn as a flowchart when its fold opens. */
  readonly patch: PatchbayPatch | undefined
  readonly groupNameById: ReadonlyMap<string, string>
  readonly onOpen: (patchId: string) => void
  readonly onOpenKeeper: (name: string) => void
  readonly navKey?: string
  readonly kbdActive?: boolean
}) {
  const { row, patch } = props
  const { status } = row
  // A switched-off patch handles no event, so its row names no signal passing, none held and no delivery it
  // did not make, as its arrows draw it off. A jack nothing rings is wiring, true whether the patch is on or
  // off, so that count stays.
  const passing = row.enabled ? status.flowing : null
  const undelivered = row.enabled ? status.undelivered : null
  const held = row.enabled ? status.blocked : null
  const heldCount = row.enabled ? status.blockedCount : 0
  const title = [undelivered, held, status.silent, OPEN_PATCH_HINT]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
  return html`
    <li
      className="ln-flow"
      data-testid=${`lanes-flow-${row.id}`}
      data-enabled=${row.enabled ? 'true' : 'false'}
      data-lanes-nav-key=${props.navKey}
      data-kbd-cursor=${props.kbdActive ? 'true' : undefined}
    >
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
          ${patch?.access?.owner && html`<span className="ln-pill">${patchOwnerLabel(patch.access)}</span>`}
          <span className="ln-flow-when" data-testid=${`lanes-flow-when-${row.id}`}>
            ${row.enabled ? '' : `${status.power} · `}${status.lastPass}${row.lastSubjectKey === null ? '' : ` · ${row.lastSubjectKey}`}
          </span>
          ${passing !== null && html`<span className="ln-pill tnum" data-tone="info">${passing}</span>`}
          ${undelivered !== null && html`<span className="ln-pill tnum" data-tone="warn">${undelivered}</span>`}
          ${heldCount > 0 && html`
            <span className="ln-pill tnum" data-tone="bad">차단 ${heldCount}</span>
          `}
          ${status.silent !== null && html`<span className="ln-pill tnum" data-tone="warn">${status.silent}</span>`}
        </span>
        ${row.tracks.map((track, index) => html`
          <div key=${track.key} className="ln-flow-track">
            <ol
              className="ln-flow-stages"
              role="list"
              aria-label=${trackLabel(`${row.name} 단계`, index, row.tracks.length)}
            >
              ${track.stages.map((stage) => html`
                <li key=${stage.key} className="ln-flow-stage">
                  <${StageArrival} arrival=${stage.arrival} />
                  ${stage.stations.map((station) => html`
                    <${StationBox} key=${station.address} station=${station} onOpenKeeper=${props.onOpenKeeper} />
                  `)}
                </li>
              `)}
            </ol>
            ${track.sides.length > 0 && html`
              <ul
                className="ln-flow-sides"
                role="list"
                aria-label=${trackLabel(`${row.name} 단계를 잇지 않는 케이블`, index, row.tracks.length)}
              >
                ${track.sides.map((side) => html`
                  <li
                    key=${side.kind}
                    className="ln-flow-side"
                    data-kind=${side.kind}
                    data-state=${side.signal === null ? 'off' : side.signal.state}
                  >
                    ${cableGroupText(SIDE_WORDS[side.kind], side)}
                  </li>
                `)}
              </ul>
            `}
          </div>
        `)}
        ${row.loose.length > 0 && html`
          <ul
            className="ln-flow-stages"
            role="list"
            aria-label=${`${row.name} 케이블이 닿지 않는 모듈`}
            data-testid=${`lanes-flow-loose-${row.id}`}
          >
            ${row.loose.map((station) => html`
              <li key=${station.address} className="ln-flow-stage">
                <${StationBox} station=${station} onOpenKeeper=${props.onOpenKeeper} />
              </li>
            `)}
          </ul>
        `}
        ${row.unplaced !== null && html`
          <span
            className="ln-flow-side"
            data-kind="unplaced"
            data-state=${row.unplaced.signal === null ? 'off' : row.unplaced.signal.state}
            data-testid=${`lanes-flow-unplaced-${row.id}`}
          >${cableGroupText(UNPLACED_CABLES_WORD, row.unplaced)}</span>
        `}
        ${row.missing.length > 0 && html`
          <span className="ln-flow-missing" data-testid=${`lanes-flow-missing-${row.id}`}>${row.missing.join(' · ')}</span>
        `}
        ${row.queuedElsewhere !== null && html`
          <span
            className="ln-flow-queued tnum"
            title=${QUEUED_ROWS_TEXT.hint}
            data-testid=${`lanes-flow-queued-elsewhere-${row.id}`}
          >${queuedElsewhereText(row.queuedElsewhere.word)}</span>
        `}
        ${patch !== undefined && html`
          <${FoldedDiagram}
            name=${row.name}
            className="ln-flow-diagram"
            testId=${`lanes-flow-diagram-${row.id}`}
            draw=${() => html`<${PatchDiagram} patch=${patch} layout=${patch.layout} groupNameById=${props.groupNameById} />`}
          />
        `}
      </div>
    </li>
  `
}

export function FlowSection(props: FlowSectionProps) {
  useNowSecondsTicker()
  const { read } = props
  const nowSec = Math.max(nowSecondsSignal.value, Date.now() / 1000)
  const patchById = new Map(read.kind === 'value' ? read.snapshot.patches.map((p) => [p.id, p]) : [])
  const groupNameById = new Map(read.kind === 'value' ? read.snapshot.groups.map((g) => [g.id, g.name]) : [])
  const list = props.flowList !== undefined
    ? props.flowList
    : read.kind === 'value'
      ? buildFlowList({
          snapshot: read.snapshot,
          activityByKeeper: props.activityByKeeper,
          rack: props.rack,
          goals: props.goals,
          nowSec,
        })
      : null
  const filterActive = props.filterActive === true
  const totalOn = props.totalOnCount ?? (list?.on.length ?? 0)
  const totalOff = props.totalOffCount ?? (list?.off.length ?? 0)
  const totalRefused = props.totalRefusedCount ?? (list?.refused.length ?? 0)
  const totalAny = totalOn + totalOff + totalRefused
  const visibleAny = list === null ? 0 : list.on.length + list.off.length + list.refused.length

  return html`
    <section className="ln-flows" data-testid="lanes-flows" aria-label="흐름">
      <header className="ln-spotlight-head">
        <div className="ln-spotlight-title-wrap">
          <h2 className="ln-spotlight-title">흐름</h2>
          ${list !== null && html`
            <span className="ln-pill tnum" data-testid="lanes-flow-count">
              ${filterActive ? `켜진 패치 ${list.on.length} / ${totalOn}` : `켜진 패치 ${list.on.length}`}
            </span>
          `}
        </div>
      </header>

      ${read.kind === 'loading' && html`<p className="ap-muted">패치를 읽는 중…</p>`}
      ${read.kind === 'failed' && html`
        <p className="ap-error" role="alert" data-testid="lanes-flows-failed">패치 목록을 읽지 못했습니다: ${read.message}</p>
      `}
      ${read.kind === 'value' && read.refreshError !== null && html`
        <p className="ap-error sev-warn" role="status" data-testid="lanes-flows-stale">
          패치 목록을 다시 읽지 못했습니다. 마지막으로 읽은 내용입니다: ${read.refreshError}
        </p>
      `}
      ${list !== null && list.passageReadError !== null && html`
        <p className="ap-error sev-warn" role="status" data-testid="lanes-flows-passages-failed">
          통과 기록을 읽지 못해 마지막 통과 시각과 대기열에 남은 사건이 빠졌을 수 있습니다: ${list.passageReadError}
        </p>
      `}
      ${list !== null && list.unreadQueues.length > 0 && html`
        <p className="ap-error sev-warn" role="status" data-testid="lanes-flows-queued-unread">
          ${unreadQueuesText(list.unreadQueues)}
        </p>
      `}

      ${list !== null && totalAny === 0 && html`
        <div className="ap-card ln-flows-empty" data-testid="lanes-flows-empty">
          <p className="ap-muted">저장된 패치가 없습니다. Patchbay에서 패치를 저장하면 여기에 흐름으로 표시됩니다.</p>
          <button type="button" className="btn-ghost" onClick=${props.onOpenPatchbay}>Patchbay 열기</button>
        </div>
      `}

      ${list !== null && filterActive && totalAny > 0 && visibleAny === 0 && html`
        <p className="ap-muted" data-testid="lanes-flows-no-match">조건에 맞는 흐름이 없습니다.</p>
        ${props.onClearFilter && html`
          <button
            type="button"
            className="btn-ghost"
            data-testid="lanes-flows-reset-filter"
            onClick=${props.onClearFilter}
          >검색어 지우기</button>
        `}
      `}

      ${list !== null && (list.on.length > 0 || list.refused.length > 0) && html`
        <ul className="ln-flow-list">
          ${list.on.map((row) => {
            const navKey = `flow:${row.id}`
            return html`<${FlowRowView}
              key=${row.id}
              row=${row}
              patch=${patchById.get(row.id)}
              groupNameById=${groupNameById}
              onOpen=${props.onOpenPatch}
              onOpenKeeper=${props.onOpenKeeper}
              navKey=${navKey}
              kbdActive=${props.activeNavKey === navKey}
            />`
          })}
          ${list.refused.map((file) => html`
            <li key=${`refused:${file.idOrFile}`} className="ln-flow" data-refused="true" data-testid=${`lanes-flow-refused-${file.idOrFile}`}>
              <div className="ln-flow-main">
                <span className="ln-flow-head">
                  <span className="ln-fault-mark" aria-hidden="true">!</span>
                  <span className="ln-flow-name">${file.idOrFile}</span>
                  <span className="ln-flow-when" title=${file.detail ?? undefined}>읽지 못함 · ${refusedReasonLabel(file.reason)}</span>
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
          open=${props.offOpen || filterActive}
          onToggle=${(event: { readonly currentTarget: HTMLDetailsElement }) => {
            if (!filterActive) props.onOffOpenChange(event.currentTarget.open)
          }}
        >
          <summary>${filterActive ? `꺼진 패치 ${list.off.length} / ${totalOff}` : `꺼진 패치 ${list.off.length}`}</summary>
          <ul className="ln-flow-list">
            ${list.off.map((row) => html`<${FlowRowView}
            key=${row.id}
            row=${row}
            patch=${patchById.get(row.id)}
            groupNameById=${groupNameById}
            onOpen=${props.onOpenPatch}
            onOpenKeeper=${props.onOpenKeeper}
          />`)}
          </ul>
        </details>
      `}
    </section>
  `
}
