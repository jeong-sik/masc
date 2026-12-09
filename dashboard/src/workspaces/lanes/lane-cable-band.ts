/**
 * The patchbay band of a lane card in `Lanes -> 목록`: the cables that wake the lane, the cables that
 * leave it, and when each last fired. A lane no cable reaches says so and offers the way to the rack,
 * so every card shows where the list and the patchbay meet.
 *
 * A cable is drawn from what the server answered about it (`Query.patchbay`): its two jacks, its wake
 * mode, its last firing, and whether anything in the running server rings its source jack. The band
 * never reads a Keeper's wake reason to guess that a cable caused it.
 */

import { TimeAgo } from '../../components/common/time-ago'
import { html } from '../../lib/html'
import type { LaneCableDirection, LaneCableLink } from './lane-patch-reach'
import type { LaneCableFields, LanePatchLink } from './lanes-patch-links'
import { shortJackLabel, WAKE_OPTIONS, type PatchbayWakeMode } from './patchbay-model'

export type LaneCableRow = LaneCableLink<LanePatchLink, LaneCableFields>

/** The lane the far end of a cable belongs to, when exactly one lane holds it. */
export interface LaneCablePeerLane {
  readonly id: string
  readonly title: string
}

export interface LaneCableBandProps {
  readonly laneId: string
  readonly laneTitle: string
  readonly rows: readonly LaneCableRow[]
  /** Patch files the server refused: a lane with no row may still be reached by one of them. */
  readonly patchesPartlyRead: boolean
  readonly peerLaneOf: (row: LaneCableRow) => LaneCablePeerLane | null
  readonly onOpenPatch: (patchId: string) => void
  readonly onOpenPatchbay: () => void
  readonly onJumpToLane: (laneId: string) => void
}

const DIRECTION_LABEL: Readonly<Record<LaneCableDirection, string>> = {
  in: '깨움',
  out: '나감',
  within: '레인 안',
}

const DIRECTION_HINT: Readonly<Record<LaneCableDirection, string>> = {
  in: '이 레인의 Keeper 를 깨우는 케이블',
  out: '이 레인에서 일어난 일을 다른 곳으로 보내는 케이블',
  within: '이 레인 안에서 일어난 일이 이 레인의 Keeper 를 깨우는 케이블',
}

/** The band reads top to bottom as a flow: what wakes the lane first, then where its events go. */
const DIRECTION_ORDER: Readonly<Record<LaneCableDirection, number>> = { in: 0, within: 1, out: 2 }

/** The rows in the order the band lists them; rows of one direction keep the order the patches hold them in. */
export function laneCableRowsInFlowOrder(rows: readonly LaneCableRow[]): readonly LaneCableRow[] {
  return rows
    .map((row, index) => ({ row, index }))
    .sort((a, b) => DIRECTION_ORDER[a.row.direction] - DIRECTION_ORDER[b.row.direction] || a.index - b.index)
    .map(({ row }) => row)
}

function wakeLabel(mode: PatchbayWakeMode): string {
  return WAKE_OPTIONS.find((option) => option.mode === mode)?.label ?? mode
}

/** How many cables run each way, in the words of the band head. Cables within the lane wake it too. */
export function laneCableCounts(rows: readonly LaneCableRow[]): { readonly waking: number; readonly leaving: number } {
  let waking = 0
  let leaving = 0
  for (const row of rows) {
    if (row.direction === 'out') leaving += 1
    else waking += 1
  }
  return { waking, leaving }
}

/** The cable of the lane that fired last, or null when none of them has fired. */
export function laneLastFiredCable(rows: readonly LaneCableRow[]): LaneCableRow | null {
  let latest: LaneCableRow | null = null
  let latestAt = Number.NEGATIVE_INFINITY
  for (const row of rows) {
    const firedAt = row.cable.lastFiredAt
    if (typeof firedAt !== 'number' || !Number.isFinite(firedAt) || firedAt <= latestAt) continue
    latest = row
    latestAt = firedAt
  }
  return latest
}

/** The cables of a lane in one line, for a row too short for the band. Draws nothing for a lane no cable reaches. */
export function LaneCableSummary(props: { readonly laneId: string; readonly rows: readonly LaneCableRow[] }) {
  if (props.rows.length === 0) return null
  const counts = laneCableCounts(props.rows)
  const last = laneLastFiredCable(props.rows)
  return html`
    <span className="ln-cable-summary tnum" data-testid=${`lane-cable-summary-${props.laneId}`}>
      케이블 깨움 ${counts.waking} · 나감 ${counts.leaving}
      ${last !== null && html` · <${TimeAgo} timestamp=${last.cable.lastFiredAt} /> 울림`}
    </span>
  `
}

/** Why a cable cannot fire now, or null when nothing the server answered stops it. */
export function laneCableSilence(row: LaneCableRow): string | null {
  if (!row.patch.enabled) return '패치가 꺼져 있어요'
  if (row.cable.fromJackProduced === false) return '이 잭은 지금 울릴 수 없어요'
  return null
}

function renderLastFire(row: LaneCableRow) {
  const silence = laneCableSilence(row)
  const firedAt = row.cable.lastFiredAt
  const subject = row.cable.lastSubjectKey
  if (typeof firedAt === 'number' && Number.isFinite(firedAt)) {
    return html`
      <span className="ln-cable-last" data-fired="true">
        <${TimeAgo} timestamp=${firedAt} /> 울림${subject != null && subject !== '' ? html` · <span className="mono">${subject}</span>` : null}
        ${silence !== null && html`<span className="ln-cable-silence"> · ${silence}</span>`}
      </span>
    `
  }
  return html`
    <span className="ln-cable-last" data-fired="false">
      ${silence ?? '아직 울린 적 없어요'}
    </span>
  `
}

export function LaneCableBand(props: LaneCableBandProps) {
  const { rows } = props
  if (rows.length === 0) {
    return html`
      <section
        className="ln-cables ln-cables--empty"
        data-testid=${`lane-cables-${props.laneId}`}
        data-count="0"
        aria-label=${`${props.laneTitle} 패치베이 케이블`}
      >
        <span className="ln-cables-title">패치베이</span>
        <span className="ln-cables-none">
          ${props.patchesPartlyRead
            ? '읽은 패치에는 이 레인에 닿는 케이블이 없어요.'
            : '이 레인에 닿는 케이블이 없어요.'}
        </span>
        <button
          type="button"
          className="btn-ghost ln-wake-btn"
          data-testid=${`lane-cables-open-${props.laneId}`}
          title="패치베이에서 무엇이 일어나면 이 레인을 깨울지 정해요"
          onClick=${props.onOpenPatchbay}
        >
          패치베이에서 잇기
        </button>
      </section>
    `
  }
  const counts = laneCableCounts(rows)
  return html`
    <section
      className="ln-cables"
      data-testid=${`lane-cables-${props.laneId}`}
      data-count=${String(rows.length)}
      aria-label=${`${props.laneTitle} 패치베이 케이블`}
    >
      <div className="ln-cables-head">
        <span className="ln-cables-title">패치베이</span>
        <span className="ln-cables-count tnum">깨우는 케이블 ${counts.waking} · 나가는 케이블 ${counts.leaving}</span>
      </div>
      <ul className="ln-cables-list">
        ${laneCableRowsInFlowOrder(rows).map((row) => {
          const peerLane = props.peerLaneOf(row)
          const flow = `${shortJackLabel(row.cable.fromJack)} → ${shortJackLabel(row.cable.toJack)}`
          const patchName = row.patch.name || row.patch.id
          const silent = laneCableSilence(row) !== null
          return html`
            <li
              key=${`${row.patch.id}/${row.cable.id}`}
              className="ln-cable"
              data-testid=${`lane-cable-${props.laneId}-${row.patch.id}-${row.cable.id}`}
              data-direction=${row.direction}
              data-silent=${silent ? 'true' : 'false'}
            >
              <span className="ln-cable-dir" title=${DIRECTION_HINT[row.direction]}>${DIRECTION_LABEL[row.direction]}</span>
              <button
                type="button"
                className="ln-cable-flow"
                title=${`패치베이에서 「${patchName}」 패치 열기`}
                aria-label=${`${DIRECTION_LABEL[row.direction]} · ${flow} · ${patchName} 패치 · 패치베이에서 열기`}
                onClick=${() => props.onOpenPatch(row.patch.id)}
              >
                <span className="ln-cable-flow-text">${flow}</span>
                <span className="ln-cable-patch">${patchName}</span>
              </button>
              <span className="ln-cable-wake">${wakeLabel(row.cable.wake)}</span>
              ${renderLastFire(row)}
              ${peerLane !== null && html`
                <button
                  type="button"
                  className="ln-peer-jump"
                  data-testid=${`lane-cable-peer-${props.laneId}-${row.patch.id}-${row.cable.id}`}
                  aria-label=${`${peerLane.title} 레인으로 이동`}
                  title=${`${peerLane.title} 레인으로 이동`}
                  onClick=${() => props.onJumpToLane(peerLane.id)}
                >
                  ${peerLane.title} ↗
                </button>
              `}
            </li>
          `
        })}
      </ul>
    </section>
  `
}
