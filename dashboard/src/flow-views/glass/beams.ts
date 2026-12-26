/** Where the light of each pane goes: straight to who rests beside the window, in a curve to who works. */

import { branchKey, directKeeper, receiverKey, type SceneFlow, type SceneReceiver } from '../scene'
import { isTaken, roomForLight, standBeside, type HeldStands, type Stand } from './beside'
import type { Row } from './seats'
import { lightUnit, lightWidth, THREAD } from './scales'
import type { WindowPlan } from './window'
import type { Measure } from '../kit/words'

/**
 * - `whole`: what it brought is counted.
 * - `mist`: nobody knows whether it brought anything.
 * - `broken`: the newest event did not arrive.
 * - `laying`: a hand laid it, and the server has not answered.
 */
export type BeamState = 'whole' | 'mist' | 'broken' | 'laying'

/** Light from (x0, y0) that runs flat to `bend`, curves until `level`, and runs flat again to (x1, y1). */
export interface Beam {
  /** One line has one key while both its ends stay. */
  readonly key: string
  readonly flow: string
  readonly tint: number
  readonly keepers: readonly string[]
  /** `SceneEnd.key` of the receiver it leads to. Null for a thread to a member of a group, and for a line in the hand. */
  readonly end: string | null
  readonly x0: number
  readonly y0: number
  readonly bend: number
  readonly level: number
  readonly x1: number
  readonly y1: number
  /** Half its height at both ends. */
  readonly h0: number
  readonly h1: number
  /** What went along it in the last day. Null when that is not known. */
  readonly day: number | null
  readonly strength: number
  /** Where many arrive together each ends dimmer, or the end would be nothing but white. */
  readonly dusk: number
  /** It leads to somebody who has no place here, and shows only when asked for. */
  readonly hint: boolean
  readonly state: BeamState
  /** It does not come out of the window, so it has to begin softly. */
  readonly thread: boolean
}

/** A receiver that stands beside the window: it rests, or it is no single Keeper. */
export interface Sleeper extends Stand { readonly flow: string; readonly tint: number }

/** What flows left at a Keeper with a row. */
export interface Left {
  readonly keeper: string
  readonly flows: readonly string[]
  /** The flow whose row waits longest, its tint, and the end of its line here. */
  readonly flow: string
  readonly tint: number
  readonly end: string
  readonly count: number
  readonly oldestAt: number | null
  /** Whether its turn works on some of that. Null when that is not known. */
  readonly taken: boolean | null
  /** The newest event of one of the flows did not arrive. */
  readonly lost: boolean
  /** Null in the second column, where the words have to stand in the row itself. */
  readonly at: { readonly x: number; readonly y: number } | null
}

/** Receivers beside the window that have no room of their own. */
export interface Folded { readonly flow: string; readonly count: number; readonly x: number; readonly y: number }

export interface Light { readonly beams: readonly Beam[]; readonly sleepers: readonly Sleeper[]; readonly left: readonly Left[]; readonly folded: readonly Folded[] }

export interface HeldLight { readonly unit: number; readonly stands: ReadonlyMap<string, HeldStands> }

/** Where light for a Keeper without a row ends. */
export type PlaceOf = (keeper: string) => { readonly x: number; readonly y: number } | null

/** The curve needs at least this much width. */
export const CURVE = 210

/** Where the light leaves the window at this height: its upper part is an arch. */
export function edgeAt(plan: WindowPlan, y: number): number {
  const up = plan.y + plan.shoulder - y
  if (up <= 0) return plan.x + plan.w - 2
  const r = (plan.shoulder ** 2 + (plan.w / 2) ** 2) / plan.w
  return plan.x + plan.w - r + Math.sqrt(Math.max(0, r * r - up * up)) - 3
}

/** Height of the middle of a beam at `x`, and half its thickness. The shader draws the same curve. */
export function beamAt(beam: Beam, x: number): { readonly y: number; readonly h: number } {
  const t = Math.min(1, Math.max(0, (x - beam.bend) / Math.max(1, beam.level - beam.bend)))
  const s = t * t * t * (t * (t * 6 - 15) + 10)
  return { y: beam.y0 + (beam.y1 - beam.y0) * s, h: beam.h0 + (beam.h1 - beam.h0) * t * t * (3 - 2 * t) }
}

/** Light ends behind the face, so that its end is never seen. */
export const endOf = (row: Row): number => row.x + (row.keeper === null ? 8 : row.face * 0.3)

/** Light for the second column runs level before it reaches the first, and passes between two of its rows. */
const levelBefore = (row: Row): number => row.second ? row.x - row.w - 44 : endOf(row)

const stateOf = ({ lost, delivered }: SceneReceiver): BeamState => lost !== null ? 'broken' : delivered === null ? 'mist' : 'whole'
/** A line that brought nothing stays faint. It is there: whoever laid it sees it. */
const strengthOf = ({ delivered }: SceneReceiver, whole: number): number => delivered === 0 ? 0.42 : delivered === null ? 0.7 : whole

export function routeLight(plan: WindowPlan, rows: readonly Row[], placeOf: PlaceOf, keepersFrom: number, held: HeldLight | null, measure: Measure): { readonly light: Light; readonly held: HeldLight } {
  const rowOf = new Map<string, Row>()
  for (const row of rows) for (const name of row.keeper === null ? row.choir : [row.keeper]) rowOf.set(name, row)
  const beams: Beam[] = [], sleepers: Sleeper[] = [], folded: Folded[] = [], stands = new Map<string, HeldStands>()
  const left = new Map<string, { flows: string[]; flow: string; tint: number; end: string; count: number; oldestAt: number | null; taken: boolean | null; lost: boolean; row: Row }>()
  const arriving = new Map<Row, number>()

  /** The row of the one Keeper this receiver is. A group has a place of its own, and threads to its members. */
  const rowFor = ({ end }: SceneReceiver) => {
    const name = directKeeper(end)
    return name === undefined ? undefined : rowOf.get(name)
  }

  const shining = plan.panes.filter(({ flow }) => flow.on)
  const unit = lightUnit(shining.flatMap((pane) => pane.flow.receivers.map(({ delivered }) => ({ delivered, room: roomForLight(pane) }))), held?.unit ?? null)

  const arrive = (flow: SceneFlow, receiver: SceneReceiver, row: Row, y0: number, widest: number, whole = 1) => {
    const day = receiver.delivered, keeper = receiver.end.keepers[0] ?? '', h0 = Math.min(widest, lightWidth(day, unit) / 2)
    beams.push({
      key: receiverKey(flow.id, receiver.end.key), flow: flow.id, tint: flow.tint, keepers: [keeper], end: receiver.end.key, x0: edgeAt(plan, y0 - h0), y0, bend: 0, level: levelBefore(row), x1: endOf(row), y1: row.cy, thread: false, dusk: 1, hint: false,
      h0, h1: Math.min(row.second ? 2.6 : row.face * 0.42, h0), day, strength: strengthOf(receiver, whole), state: stateOf(receiver),
    })
    if (day !== 0) arriving.set(row, (arriving.get(row) ?? 0) + 1)
    const { waiting, lost } = receiver, count = waiting?.count ?? 0
    if (row.keeper === null || (count === 0 && lost === null)) return
    const taken = count === 0 ? false : waiting?.takenBy === null ? null : isTaken(waiting), entry = left.get(keeper)
    if (entry === undefined) { left.set(keeper, { flows: [flow.id], flow: flow.id, tint: flow.tint, end: receiver.end.key, count, oldestAt: waiting?.oldestAt ?? null, taken, lost: lost !== null, row }); return }
    entry.flows.push(flow.id)
    entry.count += count
    entry.lost ||= lost !== null
    entry.taken = entry.taken === true || taken === true ? true : entry.taken === null || taken === null ? null : false
    const oldestAt = waiting?.oldestAt ?? null
    if (oldestAt !== null && (entry.oldestAt === null || oldestAt < entry.oldestAt)) { Object.assign(entry, { oldestAt, flow: flow.id, tint: flow.tint, end: receiver.end.key }) }
  }
  /** A line whose receiver has no place beside its pane still leads to somebody. */
  const lead = (flow: SceneFlow, receiver: SceneReceiver, y0: number, x0: number) => {
    const keeper = directKeeper(receiver.end), to = keeper === undefined ? null : placeOf(keeper)
    if (keeper === undefined || to === null) return
    beams.push({
      key: receiverKey(flow.id, receiver.end.key), flow: flow.id, tint: flow.tint, keepers: [keeper], end: receiver.end.key, x0, y0, bend: x0 + 20, level: Math.max(x0 + 30, to.x - 24), x1: Math.max(x0 + 36, to.x), y1: to.y,
      h0: THREAD / 2, h1: THREAD / 2, day: receiver.delivered, strength: 1, dusk: 1, hint: true, state: stateOf(receiver), thread: x0 > plan.x + plan.w + 4,
    })
  }

  /** How far to the right names stand beside each pane, so that no curve starts before it is past them. */
  const taken: { readonly y0: number; readonly y1: number; readonly x: number }[] = []
  const x0 = plan.x + plan.w + (plan.w > 270 ? 62 : 40), width = keepersFrom - CURVE - x0
  for (const pane of shining) {
    const { flow } = pane, { id, tint, receivers } = flow, top = plan.y + pane.y
    const works = new Set(receivers.filter((r) => rowFor(r) !== undefined))
    const beside = standBeside(pane, top, works, unit, x0, width, held?.stands.get(id), measure)
    stands.set(id, beside.held)
    for (const { receiver, y } of beside.lanes) {
      const row = rowFor(receiver)
      if (row !== undefined) arrive(flow, receiver, row, y, pane.h / 2)
    }
    for (const stand of beside.stands) {
      const { receiver, x, y, step, size } = stand, { keepers, key } = receiver.end
      sleepers.push({ ...stand, flow: id, tint })
      const h0 = lightWidth(receiver.delivered, unit) / 2, from = edgeAt(plan, y - Math.min(h0, step / 2))
      beams.push({
        key: receiverKey(id, key), flow: id, tint, keepers, end: key, x0: from, y0: y, bend: from, level: x + 2, x1: x + 4, y1: y, day: receiver.delivered, thread: false, dusk: 1, hint: false,
        h0, h1: Math.min(size * 0.42, h0), strength: strengthOf(receiver, Math.min(0.9, step / Math.max(1, 2 * h0))), state: stateOf(receiver),
      })
      // Membership threads carry no claim about who received past deliveries.
      if (receiver.end.kind === 'group') for (const keeper of keepers) {
        const row = rowOf.get(keeper), out = x + stand.width + 8
        if (row !== undefined) beams.push({ key: branchKey(id, key, keeper), flow: id, tint, keepers: [keeper], end: null, x0: out, y0: y, bend: out + 12, level: levelBefore(row), x1: endOf(row), y1: row.cy, thread: true, h0: 1, h1: 1.4, day: 0, strength: 0.55, dusk: 1, hint: false, state: 'whole' })
      }
    }
    for (const receiver of beside.folded) lead(flow, receiver, beside.foldedAt.y, beside.foldedAt.x + 50)
    if (beside.stands.length === 0 && beside.folded.length === 0) continue
    if (beside.folded.length > 0) folded.push({ flow: id, count: beside.folded.length, x: beside.foldedAt.x, y: beside.foldedAt.y })
    taken.push({ y0: top, y1: top + pane.h, x: beside.right })
  }
  for (const { flow, x, y, w, h } of plan.foot?.quarries ?? []) {
    if (!flow.on) continue
    const from = plan.y + (plan.foot?.y ?? 0) + y + h / 2
    for (const receiver of flow.receivers) {
      const row = rowFor(receiver)
      if (row !== undefined) arrive(flow, receiver, row, from, 2, 0.45)
      else lead(flow, receiver, from, Math.max(plan.x + x + w, edgeAt(plan, from)))
    }
  }

  const latest = keepersFrom - CURVE, crowd = new Map([...arriving].map(([row, n]) => [row.cy, Math.max(1, row.keeper === null ? n * 3 : row.second ? n * 0.8 : Math.sqrt(n / 2))]))
  const light: Light = {
    beams: beams.map((beam) => {
      if (beam.bend !== 0) return beam
      const low = Math.min(beam.y0, beam.y1), high = Math.max(beam.y0, beam.y1)
      const past = taken.filter((t) => t.y1 > low && t.y0 < high).reduce((x, t) => Math.max(x, t.x), plan.x + plan.w + 40)
      return { ...beam, bend: Math.min(latest, past), dusk: 1 / (crowd.get(beam.y1) ?? 1) }
    }),
    sleepers, folded,
    left: [...left].map(([keeper, { row, ...rest }]) => ({ keeper, ...rest, at: row.second ? null : { x: row.x - 8, y: row.cy } })),
  }
  return { light, held: { unit, stands } }
}
