/**
 * The patchbay band of a lane card in `Lanes -> 목록`: the cables that wake the lane, the cables that
 * leave it, and when each last fired. A lane no cable reaches draws no band: its card offers the way to
 * the rack among its own buttons.
 *
 * A cable is drawn from what the server answered about it (`Query.patchbay`): its two jacks, its wake
 * mode, what narrows its firing, its last firing, and whether anything in the running server rings its
 * source jack. The band never reads a Keeper's wake reason to guess that a cable caused it.
 */

import { TimeAgo } from '../../components/common/time-ago'
import { html } from '../../lib/html'
import { cableReceiverOf, type LaneCableDirection, type LaneCableLink } from './lane-patch-reach'
import { laneCableConditions } from './lane-cable-conditions'
import { laneCableGoalSource } from './lane-cable-goal'
import type { LaneCableFields, LanePatchLink } from './lanes-patch-links'
import { shortJackLabel, SILENT_JACK_REASON, WAKE_OPTIONS, type PatchbayWakeMode } from './patchbay-model'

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
  /** The server could not read what the cables last fired for, so a cable without a firing is not called unfired. */
  readonly firingsUnread: boolean
  readonly peerLaneOf: (row: LaneCableRow) => LaneCablePeerLane | null
  /** The title of a Goal the list holds, or null for a Goal it does not hold. */
  readonly goalTitleOf: (goalId: string) => string | null
  readonly onOpenPatch: (patchId: string) => void
  readonly onJumpToLane: (laneId: string) => void
}

/** What a cable does for the lane it reaches. */
export type LaneCableEffect = 'wakes' | 'tells' | 'enters' | 'leaves'

/**
 * What the cable does for the lane: it leaves the lane, wakes a Keeper or group of it, tells one without
 * waking it (a carry cable rides the receiver's next turn), or enters an Add-on module of it.
 */
export function laneCableEffect(row: LaneCableRow): LaneCableEffect {
  if (row.direction === 'out') return 'leaves'
  if (row.receiver === null) return 'enters'
  switch (row.cable.wake) {
    case 'CARRY':
      return 'tells'
    case 'NOW':
    case 'AT_TICK':
      return 'wakes'
  }
}

const EFFECT_LABEL: Readonly<Record<LaneCableEffect, string>> = {
  wakes: '깨움',
  tells: '알림',
  enters: '들어옴',
  leaves: '나감',
}

const EFFECT_HINT: Readonly<Record<LaneCableEffect, string>> = {
  wakes: '이 흐름의 Keeper 를 깨우는 케이블',
  tells: '이 흐름의 Keeper 를 깨우지 않고 다음 턴에 알리는 케이블',
  enters: '이 흐름의 Add-on 으로 들어오는 케이블',
  leaves: '이 흐름에서 일어난 일을 다른 곳으로 보내는 케이블',
}

/** The band reads top to bottom as a flow: what comes into the lane first, then where its events go. */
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

/** Why a cable cannot fire now, or null when nothing the server answered stops it. */
export function laneCableSilence(row: LaneCableRow): string | null {
  if (!row.patch.enabled) return '패치가 꺼져 있어요'
  if (row.cable.fromJackProduced === false) return SILENT_JACK_REASON
  return null
}

export interface LaneCableCounts {
  readonly waking: number
  readonly telling: number
  readonly entering: number
  readonly leaving: number
  readonly silent: number
}

/**
 * How many cables do each thing for the lane. A cable that cannot fire now is counted as silent and
 * nowhere else, so "wakes" counts only cables that can wake.
 */
export function laneCableCounts(rows: readonly LaneCableRow[]): LaneCableCounts {
  const counts = { waking: 0, telling: 0, entering: 0, leaving: 0, silent: 0 }
  for (const row of rows) {
    if (laneCableSilence(row) !== null) {
      counts.silent += 1
      continue
    }
    switch (laneCableEffect(row)) {
      case 'wakes':
        counts.waking += 1
        break
      case 'tells':
        counts.telling += 1
        break
      case 'enters':
        counts.entering += 1
        break
      case 'leaves':
        counts.leaving += 1
        break
    }
  }
  return counts
}

/** The counts in the words the band and the quiet row print, leaving out what the lane has none of. */
export function laneCableCountParts(counts: LaneCableCounts): readonly string[] {
  const parts: (readonly [string, number])[] = [
    [EFFECT_LABEL.wakes, counts.waking],
    [EFFECT_LABEL.tells, counts.telling],
    [EFFECT_LABEL.enters, counts.entering],
    [EFFECT_LABEL.leaves, counts.leaving],
    ['못 울림', counts.silent],
  ]
  return parts.filter(([, count]) => count > 0).map(([label, count]) => `${label} ${count}`)
}

/** What a cable last fired for. The server keeps the subject of a firing and may hold no time for it. */
export interface LaneCableFiring {
  readonly at: number | null
  readonly subject: string | null
}

/** The last firing the server answered for the cable, or null when it answered none. */
export function laneCableFiring(cable: Pick<LaneCableFields, 'lastFiredAt' | 'lastSubjectKey'>): LaneCableFiring | null {
  const at = typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt) ? cable.lastFiredAt : null
  const subject = typeof cable.lastSubjectKey === 'string' && cable.lastSubjectKey.trim() !== '' ? cable.lastSubjectKey.trim() : null
  return at === null && subject === null ? null : { at, subject }
}

/** The cable of the lane that fired last and when, or null when no firing of them holds a time. */
export function laneLastFiredCable(rows: readonly LaneCableRow[]): { readonly row: LaneCableRow; readonly at: number } | null {
  let latest: { readonly row: LaneCableRow; readonly at: number } | null = null
  for (const row of rows) {
    const at = laneCableFiring(row.cable)?.at ?? null
    if (at === null || (latest !== null && at <= latest.at)) continue
    latest = { row, at }
  }
  return latest
}

/**
 * What a Keeper's trigger slot says of the cables that can wake it, or null when none can. A cable that
 * names the Keeper is told apart from one that names its group, where the engine picks who wakes. A cable
 * that cannot fire now and one that only tells are left to the band, which lists every cable.
 */
export function keeperCableInputLabel(
  rows: readonly LaneCableRow[],
  keeper: { readonly name: string; readonly group: string | null },
): string | null {
  let own = 0
  let throughGroup = 0
  for (const row of rows) {
    if (laneCableSilence(row) !== null || laneCableEffect(row) !== 'wakes') continue
    const receiver = cableReceiverOf(row, keeper)
    if (receiver === 'keeper') own += 1
    else if (receiver === 'group') throughGroup += 1
  }
  const parts = [
    ...(own > 0 ? [`케이블 ${own}개가 깨워요`] : []),
    ...(throughGroup > 0 ? [`그룹으로 오는 케이블 ${throughGroup}개`] : []),
  ]
  return parts.length === 0 ? null : parts.join(' · ')
}

/** The cables of a lane in one line, for a row too short for the band. Draws nothing for a lane no cable reaches. */
export function LaneCableSummary(props: { readonly laneId: string; readonly rows: readonly LaneCableRow[] }) {
  if (props.rows.length === 0) return null
  const parts = laneCableCountParts(laneCableCounts(props.rows))
  const last = laneLastFiredCable(props.rows)
  return html`
    <span className="ln-cable-summary tnum" data-testid=${`lane-cable-summary-${props.laneId}`}>
      케이블 ${parts.join(' · ')}
      ${last !== null && html` · <${TimeAgo} timestamp=${last.at} /> 울림`}
    </span>
  `
}

/**
 * The last firing of a row's cable. A firing of a Goal's own jack is about that Goal, which the row
 * already names (`namedGoalId`), so its id is not written a second time as the subject.
 */
function renderLastFire(row: LaneCableRow, firingsUnread: boolean, namedGoalId: string | null) {
  const silence = laneCableSilence(row)
  const firing = laneCableFiring(row.cable)
  if (firing !== null) {
    const subject = firing.subject === namedGoalId ? null : firing.subject
    return html`
      <span className="ln-cable-last" data-fired="true">
        ${firing.at !== null ? html`<${TimeAgo} timestamp=${firing.at} /> 울림` : '울림'}${subject !== null
          ? html` · <span className="mono">${subject}</span>`
          : null}
        ${silence !== null && html`<span className="ln-cable-silence"> · ${silence}</span>`}
      </span>
    `
  }
  if (silence !== null) return html`<span className="ln-cable-last" data-fired="false">${silence}</span>`
  // Without the firing record a cable that answers no firing may still have fired; the band head says so once.
  if (firingsUnread) return null
  return html`<span className="ln-cable-last" data-fired="false">아직 울린 적 없어요</span>`
}

export function LaneCableBand(props: LaneCableBandProps) {
  const { rows } = props
  if (rows.length === 0) return null
  return html`
    <section
      className="ln-cables"
      data-testid=${`lane-cables-${props.laneId}`}
      data-count=${String(rows.length)}
      aria-label=${`${props.laneTitle} 패치베이 케이블`}
    >
      <div className="ln-cables-head">
        <span className="ln-cables-title">패치베이</span>
        <span className="ln-cables-count tnum">${laneCableCountParts(laneCableCounts(rows)).join(' · ')}</span>
        ${props.firingsUnread && html`
          <span className="ln-cables-note" data-testid=${`lane-cables-firings-unread-${props.laneId}`}>
            울림 기록을 읽지 못해 마지막 울림을 다 표시하지 못했어요
          </span>
        `}
      </div>
      <ul className="ln-cables-list">
        ${laneCableRowsInFlowOrder(rows).map((row) => {
          const peerLane = props.peerLaneOf(row)
          const goalSource = laneCableGoalSource(row.cable, props.goalTitleOf)
          const toText = shortJackLabel(row.cable.toJack)
          const fromText = goalSource !== null
            ? `목표 「${goalSource.name}」 · ${goalSource.event}`
            : shortJackLabel(row.cable.fromJack)
          const flow = `${fromText} → ${toText}`
          // The row writes a Goal by its title, which two Goals can share and the row can cut short. The
          // hover says the title whole and the id beside it; a Goal known only by its id has just the id.
          const goalHover = goalSource === null || goalSource.name === goalSource.goalId
            ? goalSource?.name
            : `${goalSource.name} · ${goalSource.goalId}`
          const patchName = row.patch.name || row.patch.id
          const effect = laneCableEffect(row)
          const silent = laneCableSilence(row) !== null
          const conditions = laneCableConditions(row.cable, props.goalTitleOf)
          return html`
            <li
              key=${`${row.patch.id}/${row.cable.id}`}
              className="ln-cable"
              data-testid=${`lane-cable-${props.laneId}-${row.patch.id}/${row.cable.id}`}
              data-direction=${row.direction}
              data-effect=${effect}
              data-silent=${silent ? 'true' : 'false'}
            >
              <span className="ln-cable-dir" title=${EFFECT_HINT[effect]}>${EFFECT_LABEL[effect]}</span>
              <button
                type="button"
                className="ln-cable-flow"
                title=${`패치베이에서 「${patchName}」 패치 열기`}
                aria-label=${`${EFFECT_LABEL[effect]} · ${flow} · ${patchName} 패치 · 패치베이에서 열기`}
                onClick=${() => props.onOpenPatch(row.patch.id)}
              >
                <span className="ln-cable-flow-text">
                  ${goalSource !== null
                    ? html`목표 <span className="ln-cable-goal" title=${goalHover}>${goalSource.name}</span> · ${goalSource.event} → ${toText}`
                    : flow}
                </span>
                <span className="ln-cable-patch">${patchName}</span>
              </button>
              <span className="ln-cable-wake">${wakeLabel(row.cable.wake)}</span>
              ${conditions.length > 0 && html`
                <span className="ln-cable-conds" data-testid=${`lane-cable-conds-${props.laneId}-${row.patch.id}/${row.cable.id}`}>
                  ${conditions.map((condition) => html`
                    <span
                      key=${condition.kind}
                      className="ln-cable-cond"
                      data-kind=${condition.kind}
                      title=${`${condition.label} (${condition.setting})`}
                    >${condition.label}</span>
                  `)}
                </span>
              `}
              ${renderLastFire(row, props.firingsUnread, goalSource !== null ? goalSource.goalId : null)}
              ${peerLane !== null && html`
                <span className="ln-cable-peer">
                  <button
                    type="button"
                    className="ln-peer-jump"
                    data-testid=${`lane-cable-peer-${props.laneId}-${row.patch.id}/${row.cable.id}`}
                    aria-label=${`${peerLane.title} 카드로 이동`}
                    title=${`${peerLane.title} 카드로 이동`}
                    onClick=${() => props.onJumpToLane(peerLane.id)}
                  >
                    ${peerLane.title} ↗
                  </button>
                </span>
              `}
            </li>
          `
        })}
      </ul>
    </section>
  `
}
