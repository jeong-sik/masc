/** The whole picture as places: what stands where, what is under a point, and what box a thing has. */

import type { Ground, Grip } from '../kit/hand'
import type { Measure } from '../kit/words'
import type { Box, StageSize, Thing } from '../look'
import { trafficOf } from '../kit/garland'
import { directKeeper, type FlowScene, type SceneKeeper } from '../scene'
import { crewOf, crewOfFew, fitCrew, type Crew } from './crew'
import { flowColumn, type FlowColumn, type Rect } from './flow-rows'
import { AXIS, headOf, type Head } from './head'
import { PANELS_MOST, panelsIn, upperOf } from './panels'
import { flowsOf, inOrder, reachOf, weigh, type Reach } from './reach'
import { skylineOf, type Skyline } from './skyline'
import { spillsOf, threadsOf, type Face, type Goal, type Shows, type Source, type SourceEnd, type Thread } from './streams'
import { numberFont } from './type'
import { bedsOf, EMPTY_WALL, shapeOf, wallOf, type Wall } from './wall'

export type SeatKind = 'panel' | 'big' | 'cell' | 'rest' | 'bed'

export interface Seat extends Rect {
  readonly keeper: string
  readonly kind: SeatKind
  readonly face: Face
  /** There is room for its name. */
  readonly named: boolean
}

export interface Plan {
  readonly width: number
  readonly height: number
  readonly side: number
  readonly head: Head
  readonly skyline: Skyline | null
  readonly column: FlowColumn
  readonly wall: Wall
  readonly seats: readonly Seat[]
  /** Free places among the gauges, for who starts to work next. */
  readonly free: readonly Rect[]
  readonly threads: readonly Thread[]
  /** Lines that lost their newest event break off here. */
  readonly spills: ReturnType<typeof spillsOf>['spills']
  readonly stubs: ReturnType<typeof spillsOf>['stubs']
  readonly reach: ReadonlyMap<string, readonly Reach[]>
  /** Flows that the reader may not change. */
  readonly locked: ReadonlySet<string>
}

export interface Held {
  readonly shape: string
  readonly crew: Crew
  readonly wall: Wall
  readonly weights: ReadonlyMap<string, number>
  readonly perDelivery: number | null
  readonly laidAt: number
  /** Somebody works and found no place among the gauges. The clock alone will lay the wall out anew. */
  readonly full: boolean
}

/** The wall is laid out anew for one more Keeper at work, but not more often than this. */
const LAID_FOR_SEC = 30
/** The dark places of a wall that waits for its first Keeper. */
const NOBODY = 21

const clamp = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))

function faceIn(kind: SeatKind, r: Rect, dorm: boolean): Face {
  switch (kind) {
    case 'panel': { const high = upperOf(r), size = Math.min(high - 6, r.w * 0.36, 240); return { x: r.x + size / 2, y: r.y + high / 2, r: size / 2 } }
    case 'big': { const size = Math.min(r.h - 14, r.w * 0.36, 250); return { x: r.x + size / 2, y: r.y + r.h / 2, r: size / 2 } }
    case 'cell': { const size = Math.min(r.h - (r.h > 40 ? 8 : 3), 60); return { x: r.x + size / 2, y: r.y + r.h / 2, r: size / 2 } }
    case 'rest': { const size = clamp(28, r.h - 35, r.h > 120 ? 140 : 60); return { x: r.x + r.w / 2, y: r.y + size / 2, r: size / 2 } }
    case 'bed': { const size = dorm ? r.w > 84 ? Math.min(r.w * 0.76, r.h - 26) : Math.min(r.w, r.h) * 0.9 : r.w; return { x: r.x + r.w / 2, y: r.y + size / 2, r: size / 2 } }
  }
}

/** Beside a face with its name there is nothing to press. */
function closer(place: Rect, face: Face, keeper: string, measure: Measure): Rect {
  const w = Math.min(place.w, Math.max(84, face.r * 2 + 8, measure(keeper, numberFont(12, 400)) + 14))
  return { ...place, x: face.x - w / 2, w }
}

function seatsOf(crew: Crew, wall: Wall, measure: Measure): readonly Seat[] {
  const at = (kind: SeatKind, names: readonly (string | null)[], places: readonly Rect[]) => places.flatMap((place, i): Seat[] => {
    const keeper = names[i] ?? null
    if (keeper === null) return []
    const face = faceIn(kind, place, wall.dorm), named = kind !== 'bed' || (wall.dorm && place.w > 84)
    return [{ ...(kind === 'rest' ? closer(place, face, keeper, measure) : place), keeper, kind, face, named }]
  })
  return [...at(wall.panels ? 'panel' : 'big', crew.big, wall.big), ...at('cell', crew.cells.at, wall.cells), ...at('rest', crew.first, wall.first), ...at('rest', crew.others, wall.others), ...at('bed', crew.asleep, wall.asleep)]
}

/** With more of them no line leaves the words under the rows. */
const MANY_FLOWS = 24

function sourcesOf(column: FlowColumn, seats: readonly Seat[], reach: Plan['reach'], edge: number, columnRight: number): readonly Source[] {
  const seat = new Map(seats.map((s) => [s.keeper, s])), many = column.rows.length + column.chips.length > MANY_FLOWS
  const rows = new Map<number, Seat[]>()
  for (const s of seats) if (s.kind === 'rest') rows.set(s.y, [...(rows.get(s.y) ?? []), s])
  const goalFor = (s: Seat, flow: string): Goal => {
    const before = s.kind === 'rest' ? (rows.get(s.y) ?? []).filter((o) => o.x <= s.x) : []
    const passes = before.length > 0 && before.every((o) => (reach.get(o.keeper) ?? []).find((r) => !r.silent)?.flow.id === flow), under = s.x < columnRight
    return { keeper: s.keeper, face: s.face, place: s, near: !under && s.kind !== 'bed' && s.kind !== 'rest' && s.x - edge < 4, passes, under, behind: (s.kind === 'cell' && s.x - edge >= 4 && s.h < 58) || (s.kind === 'bed' && !under) }
  }
  return [...column.rows, ...column.chips].map((place): Source => {
    const { flow } = place, chip = !('graph' in place)
    const ends = flow.receivers.flatMap(({ end, delivered, waiting, lost }) => end.keepers.flatMap((keeper): SourceEnd[] => {
      const to = seat.get(keeper), personal = directKeeper(end) === keeper
      if (to === undefined) return []
      const shows: Shows = !flow.on || (chip && delivered !== 0) || (many && (chip || to.kind === 'bed')) ? 'nothing' : delivered === 0 ? 'dots' : 'light'
      return [{ end: end.key, goal: goalFor(to, flow.id), count: personal ? delivered : null, shows, traffic: trafficOf(flow, [{ stop: { receiver: { delivered } } }]),
        waiting: personal ? waiting?.count ?? 0 : 0, taken: personal && waiting?.takenBy?.includes(keeper) === true, lost: lost !== null }]
    }))
    return { flow: flow.id, tint: flow.tint, x: columnRight + 10, y: place.y + place.h / 2, tall: chip ? 0 : place.h, ends }
  })
}

const noPlace = (crew: Crew, wall: Wall) => crew.cells.at.slice(wall.cells.length).some((name) => name !== null)

export function planOf(scene: FlowScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, held: Held | null, measure: Measure): { readonly plan: Plan; readonly held: Held } {
  const { width, height } = size, side = width >= 1500 ? 28 : 20, flows = flowsOf(scene)
  const head = headOf(scene, size, side, measure)
  const columnW = flows.length === 0 ? 0 : clamp(340, width * 0.274, 457), gap = flows.length === 0 ? 0 : clamp(90, width * 0.078, 130)
  const edge = side + columnW + gap, top = head.floor + AXIS + 6, bottom = height - 10
  const area = { x: edge, y: top, w: width - side - edge, h: bottom - top }

  const weights = weigh(flows, held?.weights ?? new Map()), order = inOrder(flows, weights), reach = reachOf(order)
  const beds = (crew: Crew): Rect => {
    const wide = flows.length === 0 ? width - 2 * side : edge - side - 26, h = clamp(26, Math.ceil(crew.asleep.length * 24 / wide) * 27, 82)
    return { x: side, y: bottom - h, w: wide, h }
  }

  const few = scene.keepers.length > 0 && scene.keepers.length <= PANELS_MOST
  const build = (): { readonly crew: Crew; readonly wall: Wall } => {
    if (few) {
      // The line to a second panel in a row passes over the first.
      const lines = { ...area, y: area.y + 12, h: area.h - 12 }
      const crew = crewOfFew(scene.keepers, reach, order, unix, held !== null && held.wall.panels ? { ...held.crew, big: held.crew.big.filter((name) => name !== null) } : null)
      return { crew, wall: { ...EMPTY_WALL, area, big: panelsIn(lines, crew.big.length, flows.length === 0), panels: true } }
    }
    const all = crewOf(scene.keepers, reach, order, unix, null, null), names = (line: readonly (string | null)[]) => line.flatMap((name) => name ?? [])
    // One free place beside the resting ones, for the next who comes to rest.
    const spare = (line: readonly string[]) => line.length === 0 ? line : [...line, '']
    const wants = { big: all.big.filter((name) => name !== null).length, cells: scene.keepers.length === 0 ? NOBODY : names(all.cells.at).length === 0 ? 0 : all.cells.at.length, first: spare(names(all.first)), others: spare(names(all.others)), asleep: names(all.asleep).length }
    const roomFor = flows.length === 0 && wants.asleep > 0 ? { ...area, h: area.h - 34 } : area
    const shape = shapeOf(roomFor, wants, measure), room = { cells: shape.columns * shape.rows, first: shape.first, others: shape.otherRows.reduce((a, b) => a + b, 0) }
    const crew = fitCrew(all, scene.keepers, reach, room)
    return { crew, wall: wallOf(roomFor, beds(crew), { ...wants, asleep: names(crew.asleep).length === 0 ? 0 : crew.asleep.length }, shape, crew.first, crew.others, measure) }
  }
  const shape = JSON.stringify([width, height, head.floor, flows.length === 0, few ? scene.keepers.length : 0])
  let next: { readonly crew: Crew; readonly wall: Wall } | null = null
  if (few && held !== null && held.shape === shape) next = { crew: crewOfFew(scene.keepers, reach, order, unix, held.crew), wall: held.wall }
  else if (held !== null && held.shape === shape) {
    const { wall } = held, room = { cells: wall.cells.length, first: wall.first.length, others: wall.others.length }
    const crew = crewOf(scene.keepers, reach, order, unix, held.crew, room)
    // Anew when somebody at work found no place among the gauges, when nobody is big any more or more are than there are places for, and when the wall has thinned out.
    const full = unix - held.laidAt >= LAID_FOR_SEC && noPlace(crew, wall), otherBig = crew.big.slice(wall.big.length).some((name) => name !== null) || (wall.big.length > 0 && crew.big.every((name) => name === null))
    const noBed = (wall.asleep.length === 0 || (wall.dorm && crew.asleep.length > wall.asleep.length)) && crew.asleep.some((name) => name !== null)
    const tidied = crew.cells.sortedAt !== held.crew.cells.sortedAt
    if (!full && !otherBig && !noBed && !tidied) next = { crew, wall: crew.asleep.length > wall.asleep.length && wall.asleep.length > 0 && !wall.dorm ? { ...wall, asleep: bedsOf(beds(crew), crew.asleep.length) } : wall }
  }
  const { crew, wall } = next ?? build()

  const foot = wall.dorm || crew.asleep.length === 0 || flows.length === 0 ? 0 : beds(crew).h + 8
  const column = flowColumn(order, weights, { x: side, y: top, w: columnW, h: bottom - top - foot }, measure)
  const seats = seatsOf(crew, wall, measure), threads = threadsOf(sourcesOf(column, seats, reach, edge, side + columnW), edge)
  const lost = column.rows.flatMap(({ flow, y, h }) => flow.lost === null ? [] : [{ flow: flow.id, tint: flow.tint, x: side + columnW + 10, y: y + h / 2 }])
  const sky = head.skyline === null ? null : skylineOf(flows, head.skyline.columns, head.skyline.room, held?.perDelivery ?? null)
  const taken = new Set(seats.map((s) => `${s.x},${s.y}`))
  return {
    plan: { width, height, side, head, skyline: sky, column, wall, seats, free: wall.cells.filter((c) => !taken.has(`${c.x},${c.y}`)), threads, ...spillsOf(lost, threads, edge), reach, locked: new Set(flows.flatMap((f) => f.canChange ? [] : [f.id])) },
    held: { shape, crew, wall, weights, perDelivery: sky?.perDelivery ?? null, laidAt: next === null || held === null ? unix : held.laidAt, full: noPlace(crew, wall) },
  }
}

const within = (r: Rect, x: number, y: number, more = 0) => x >= r.x - more && x < r.x + r.w + more && y >= r.y - more && y < r.y + r.h + more

function lastUnder<R extends Rect>(places: readonly R[], x: number, y: number): R | null {
  for (let i = places.length - 1; i >= 0; i--) { const place = places[i]; if (place !== undefined && within(place, x, y)) return place }
  return null
}

function seatAt(plan: Plan, x: number, y: number): Seat | null {
  // Beds lie over each other: the last one that covers the point is on top.
  return lastUnder(plan.seats, x, y)
}

export function keeperAt(plan: Plan, x: number, y: number): string | null { return seatAt(plan, x, y)?.keeper ?? null }

const flowPlaceAt = (plan: Plan, x: number, y: number) =>
  plan.column.rows.find((r) => within({ ...r, w: r.w + 12 }, x, y)) ?? plan.column.chips.find((c) => within(c, x, y, 1)) ?? null

function threadAt(plan: Plan, x: number, y: number): { readonly thread: Thread; readonly left: number } | null {
  let best: { readonly thread: Thread; readonly left: number } | null = null, nearest = 6
  for (const thread of plan.threads) {
    if (thread.shows === 'nothing') continue
    for (const [px, py, along] of thread.points) {
      if (thread.until !== null && px > thread.until) break
      const off = Math.hypot(px - x, py - y)
      if (off < nearest) { nearest = off; best = { thread, left: thread.length - along } }
    }
  }
  return best
}

export function thingAt(plan: Plan, x: number, y: number): Thing | null {
  const ask = lastUnder(plan.head.asks, x, y)
  if (ask !== null) return { kind: 'ask', id: ask.ask.id }
  const seat = seatAt(plan, x, y)
  if (seat !== null) return { kind: 'keeper', id: seat.keeper }
  const flow = flowPlaceAt(plan, x, y)?.flow.id ?? threadAt(plan, x, y)?.thread.flow
  return flow === undefined ? null : { kind: 'flow', id: flow }
}

/** The last piece of a line can be pulled out of the face it leads to. */
const END_PX = 34

/** The lines of a flow that the reader may not change cannot be taken in the hand. */
function gripAt(plan: Plan, x: number, y: number): Grip | null {
  const flow = flowPlaceAt(plan, x, y)?.flow
  if (flow !== undefined) return flow.canChange ? { kind: 'flow', id: flow.id } : null
  if (seatAt(plan, x, y) !== null) return null
  const under = threadAt(plan, x, y)
  if (under === null || plan.locked.has(under.thread.flow)) return null
  return under.left < END_PX ? { kind: 'end', flow: under.thread.flow, end: under.thread.end } : { kind: 'flow', id: under.thread.flow }
}

export function groundOf(plan: Plan, keepers: readonly SceneKeeper[]): Ground {
  return {
    thingAt: (x, y) => thingAt(plan, x, y),
    gripAt: (x, y) => gripAt(plan, x, y),
    keeperAt: (x, y) => keeperAt(plan, x, y),
    keepers: keepers.map((k) => k.name),
  }
}

const box = (r: Rect): Box => ({ x: r.x, y: r.y, width: r.w, height: r.h })

export function boxOf(plan: Plan, thing: Thing): Box | null {
  switch (thing.kind) {
    case 'ask': { const at = plan.head.asks.find((a) => a.ask.id === thing.id); return at === undefined ? null : box(at) }
    case 'flow': { const at = plan.column.rows.find((r) => r.flow.id === thing.id) ?? plan.column.chips.find((c) => c.flow.id === thing.id); return at === undefined ? null : box(at) }
    case 'keeper': { const at = plan.seats.find((s) => s.keeper === thing.id); return at === undefined ? null : box(at) }
  }
}

/** The half hour of the skyline under the hand. */
export function slotAt(plan: Plan, x: number, y: number): number | null {
  const { skyline, floor } = plan.head
  if (skyline === null || plan.skyline === null || y > floor + AXIS || y < floor - 60) return null
  const slot = Math.floor((x - skyline.x) / skyline.pitch)
  return slot >= 0 && slot < plan.skyline.slots.length ? slot : null
}
