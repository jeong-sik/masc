/** Water that runs from a mountain to the Keepers its flow reached. It passes behind them, through the gaps of their rows. */

import { hashOf } from '../kit/seeds'
import { directKeeper, receiverKey, type SceneFlow, type SceneLost, type SceneReceiver, type SceneWaiting } from '../scene'
import { clamp, eased, lerp, smoothLine, type Line, type Point } from './brush'
import { shapeOf, type Candle } from './candle'
import type { Peak, Room } from './ridge'
import { FLAME_H, SMOKE, type Lot, type Shape, type Stand } from './shore'

/** A flow that brought nothing in the day lies on the shore. */
export interface Stone { readonly flow: SceneFlow; readonly x: number; readonly y: number; readonly w: number; readonly name: string | null }

/** Where the paper is torn: the newest event of the line came as far as this. */
export interface Tear { readonly x: number; readonly y: number; /** Which way the water ran. */ readonly turn: number; /** How far along the stream. */ readonly at: number; readonly lost: SceneLost }
export interface Stream {
  readonly key: string
  readonly flow: string
  /** `SceneEnd.key`. Empty while the line is being laid, and where it reaches nobody. */
  readonly end: string
  /** Everybody it is meant for, and the one it is drawn to. */
  readonly keepers: readonly string[]
  readonly to: string
  readonly tint: number
  readonly width: number
  readonly points: readonly Point[]
  readonly line: Line
  /** Only the queue at the pictured Keeper's own address. */
  readonly waiting: SceneWaiting | null
  readonly tear: Tear | null
  /** Nothing runs here: the flow is switched off, or it brought nothing in the day. */
  readonly dry: boolean
  /** Water that is easy to follow. Where there is too much of it, only the widest: the rest is a breath until somebody asks for it. */
  readonly main: boolean
}

/** The area of a stream grows with what runs in it. */
const widthFor = (n: number | null, k: number) => clamp(0.86 * Math.sqrt(n ?? 1) * k, 1.9, 30 * k)
/** All streams together are at most so wide, in parts of the sheet: beyond that nobody could tell them apart. */
const FLOOD = 0.3
/** So many streams can be told apart. */
const MOST_MAIN = 36
/** A tear in a thread of water would not be seen. */
const TORN_WIDTH = 5
/** A width is drawn anew when it is this much out. */
const steps = (w: number) => Math.exp(Math.round(Math.log(w) * 9) / 9)
/** The largest pool of work before a Keeper: it has to lie beside the candle and not on it. */
export const poolRoom = (lot: Lot, a: number): number => lot.row === 'boat' ? 4 : lot.row === 'bank' ? 7 : clamp(lot.heavy ? 22 : (lot.w / 2 - a * lot.u) * 0.62, 6, 22)

// A group stream can end near a face without that face owning its queued work.
const personalQueue = (r: SceneReceiver, to: Stand) => directKeeper(r.end) === to.keeper.name ? r.waiting : null

const runs = (r: SceneReceiver) => r.delivered === null || r.delivered > 0 || (r.waiting?.count ?? 0) > 0 || r.lost !== null

export function streamsOf(peaks: readonly Peak[], stands: ReadonlyMap<string, Stand>, shape: Shape, room: Room, candle: (keeper: string) => Candle | null, stones: readonly Stone[], laying: readonly { readonly flow: string; readonly keeper: string }[], covered: (x: number, y: number) => boolean): readonly Stream[] {
  const { foot, k } = room, streams: Stream[] = [], landed = new Map<string, number>()
  const all = peaks.flatMap((p) => p.flow.receivers).reduce((sum, r) => sum + (runs(r) ? widthFor(r.delivered, k) : 0), 0), thin = Math.min(1, steps(Math.max(0.01, room.w * FLOOD / Math.max(1, all))))
  const widthOf = (r: SceneReceiver) => Math.max(r.lost === null ? 1.7 : TORN_WIDTH * k, steps(widthFor(r.delivered, k) * thin))
  const places = [...shape.bank, ...shape.lots], afloat = shape.boats.map((b) => ({ x: b.x + b.w / 2, half: b.w / 2 + 14, y: b.y }))
  /** The gap in the row at `y` nearest to `want`. Empty places count too, so that no water moves when somebody comes. */
  const between = (y: number, want: number, width: number): number => {
    const taken = places.filter((lot) => lot.foot === y).map(({ x, w, u }) => ({ x, half: Math.max(Math.min(w / 2 - 1, 21 * u + width / 2 + 3), w / 2 - width / 2 - 9) })).concat(afloat.filter((b) => Math.abs(b.y - y) < 12)), free = (x: number) => taken.every((t) => Math.abs(t.x - x) >= t.half - 0.5)
    return [want, ...taken.flatMap((t) => [t.x - t.half, t.x + t.half])].filter(free).reduce((best, x) => Math.abs(x - want) < Math.abs(best - want) ? x : best, Infinity)
  }
  /** A line that brought nothing yet: a few drops that flew from there to here, so that whoever has just laid it sees where it leads. */
  const spill = (flow: SceneFlow, r: SceneReceiver, to: Stand, x: number, y: number) => {
    const { lot, keeper } = to, { a, h } = shapeOf(candle(keeper.name), keeper.activity), side = lot.x < x ? 1 : -1, top = lot.row === 'bank' || lot.row === 'boat'
    const end = top ? { x: lot.x + side * 4 * lot.u, y: lot.foot - (h + 5) * lot.u } : { x: lot.x + side * (a + 4) * lot.u, y: lot.foot - h * lot.u * 0.6 }
    add(flow, { main: false, key: receiverKey(flow.id, r.end.key), end: r.end.key, keepers: r.end.keepers, to: keeper.name, width: 1.7, waiting: personalQueue(r, to) }, [[x, y, 1], [lerp(x, end.x, 0.5), Math.min(y, end.y) + Math.abs(end.y - y) * 0.36, 1], [end.x, end.y, 1]], null)
  }
  // Where arms of many flows run beside each other, each flow has a height of its own.
  const crossing = peaks.filter((p) => p.flow.receivers.length > 0).length > 16
  const add = (flow: SceneFlow, one: Pick<Stream, 'key' | 'end' | 'keepers' | 'to' | 'width' | 'waiting' | 'main'>, points: readonly Point[], lost: SceneLost | null) => {
    const soft = eased(smoothLine(points, 12), 24 + one.width * 1.7), line = smoothLine(soft, 6)
    streams.push({ ...one, flow: flow.id, tint: flow.tint, dry: !flow.on || !one.main, points: soft, line, tear: lost === null ? null : tearOf(line, lost, covered) })
  }
  /** The member of a group nearest to the water stands for it. */
  const nearest = (r: SceneReceiver, x: number): Stand | undefined => {
    const here = r.end.keepers.flatMap((name) => stands.get(name) ?? []), shore = here.filter((s) => s.lot.row !== 'boat')
    return (shore.length > 0 ? shore : here).sort((a, b) => Math.abs(a.lot.x - x) - Math.abs(b.lot.x - x))[0]
  }
  for (const [turn, peak] of peaks.entries()) {
    const ends = peak.flow.receivers.flatMap((r) => {
      const to = nearest(r, peak.x)
      if (to !== undefined && !runs(r)) { spill(peak.flow, r, to, clamp(to.lot.x, peak.x - peak.w * 0.3, peak.x + peak.w * 0.3), foot - 4); return [] }
      return to === undefined ? [] : [{ receiver: r, to, off: Math.abs(to.lot.x - peak.x) }]
    }).sort((a, b) => a.off - b.off)
    const near = ends.filter(({ to }) => to.lot.row === 'bank' || to.lot.row === 'boat').reverse(), room_ = 46 * k, thick = near.reduce((sum, e) => sum + widthOf(e.receiver) * 0.62 + 2, 0), pack = Math.min(1, room_ / Math.max(1, thick))
    let depth = 0
    for (const [i, { receiver, to }] of [...near, ...ends.filter((e) => !near.includes(e))].entries()) {
      // The number of a heavy one stands at its right, so its water comes down at the left, over the smoke if it has to.
      const { lot } = to, { a, h } = shapeOf(candle(to.keeper.name), to.keeper.activity), side = lot.heavy ? -1 : Math.sign(peak.x - lot.x) || 1, others = landed.get(to.keeper.name) ?? 0, width = widthOf(receiver), points: Point[] = [], high = Math.min(peak.h * 0.42, 80 * k)
      const waiting = personalQueue(receiver, to)
      landed.set(to.keeper.name, others + 1)
      if (lot.row === 'bank' || lot.row === 'boat') {
        // Arms lie side by side: the one that goes farthest leaves highest.
        const reach = Math.abs(peak.x - lot.x), y = foot + (crossing ? ((turn * 0.618) % 1) * 40 * k : depth * pack - 4 * k) + width * 0.3, x = peak.x - side * Math.min(peak.w * 0.09, reach * 0.3) * (1 - i / near.length)
        depth += width * 0.62 + 2
        points.push([x, foot - high, 0.5], [x, Math.min(y, foot) - 16 * k, 0.9])
        if (reach > 60 * k) points.push([x - side * 26 * k, y, 1], [peak.x - side * reach * 0.6, y + 4 * k, 1])
        points.push([lot.x + side * Math.min(26 * lot.u, reach * 0.3), y + 8 * k, 1], [lot.x + side * 3 * lot.u, lot.foot - h * lot.u - (lot.row === 'boat' ? 2 : 6), 0.9])
      } else {
        const pool = (waiting?.count ?? 0) > 0 ? poolRoom(lot, a) * 0.8 : 3 * lot.u
        const end = { x: lot.x + side * ((a + 2) * lot.u + pool), y: lot.foot - h * lot.u * (0.8 - (others % 4) * 0.2) }, bends: Point[] = [], own = (hashOf(receiverKey(peak.flow.id, receiver.end.key)) % 5 - 2) * 3
        let spring = peak.x
        for (const row of shape.rows) {
          if (row.foot >= lot.foot - 8) continue
          const t = clamp((row.foot - foot) / Math.max(1, end.y - foot)), want = peak.x + (end.x - peak.x) * t ** 1.25
          const x = between(row.foot, want, width) + own
          if (bends.length === 0) spring = clamp(x, peak.x - peak.w * 0.24, peak.x + peak.w * 0.24)
          // It turns only below the names.
          bends.push([x, row.head + 10, 1], [x, row.foot + row.under * 0.7, 0.98])
        }
        points.push([spring, foot - high, 0.5], [spring, foot - 8 * k, 0.9], ...bends, ...(Math.sign(peak.x - lot.x) === side ? [[end.x + side * 16 * lot.u, end.y - 26 * lot.u, 0.95]] as const : [[lot.x, lot.foot - (h + FLAME_H) * lot.u - SMOKE - 26, 1], [end.x + side * 10 * lot.u, end.y - 36 * lot.u, 0.95]] as const), [end.x, end.y, 0.85])
      }
      add(peak.flow, { main: true, key: receiverKey(peak.flow.id, receiver.end.key), end: receiver.end.key, keepers: receiver.end.keepers, to: to.keeper.name, width, waiting }, points, receiver.lost)
    }
    // An event that was meant for somebody who stands nowhere gets lost right under the mountain.
    const { lost } = peak.flow
    if (lost !== null && !ends.some((e) => e.receiver.lost !== null)) add(peak.flow, { main: true, key: JSON.stringify([peak.flow.id, null]), end: '', keepers: [], to: '', width: TORN_WIDTH * k, waiting: null }, [[peak.x, foot - 30 * k, 0.5], [peak.x, foot, 1], [peak.x + 4, foot + 34 * k, 0.8]], lost)
    for (const { flow, keeper } of laying) {
      const to = stands.get(keeper)
      if (flow !== peak.flow.id || to === undefined) continue
      const { lot } = to, middle = (foot + lot.foot) / 2
      add(peak.flow, { main: true, key: JSON.stringify([flow, null, keeper]), end: '', keepers: [keeper], to: keeper, width: 6 * k, waiting: null }, [[peak.x, foot - 10 * k, 0.4], [peak.x + (lot.x - peak.x) * 0.2, middle - 40 * k], [lot.x, lot.foot - 40 * lot.u, 0.9]], null)
    }
  }
  for (const { flow, x, y } of stones) for (const r of flow.receivers) { const to = nearest(r, x); if (to !== undefined) spill(flow, r, to, x + 10, y - 9) }
  if (streams.filter((s) => s.main).length <= MOST_MAIN) return streams
  const widest = new Set(streams.filter((s) => s.main).sort((a, b) => Number(b.tear !== null) - Number(a.tear !== null) || b.width - a.width || (a.key < b.key ? -1 : 1)).slice(0, MOST_MAIN))
  return streams.map((s) => !s.main || widest.has(s) ? s : { ...s, width: s.width * 0.7, main: false })
}

/** As far down as it can be seen: no tear lies behind a candle or a name. */
function tearOf({ points, along, length }: Line, lost: SceneLost, covered: (x: number, y: number) => boolean): Tear | null {
  const indexAt = (part: number) => Math.max(1, along.findIndex((s) => s >= length * part))
  const at = [0.66, 0.74, 0.58, 0.5, 0.82, 0.42, 0.34, 0.88].map(indexAt).find((i) => { const p = points[i]; return p !== undefined && !covered(p[0], p[1]) }) ?? indexAt(0.6)
  const p = points[at], before = points[Math.max(0, at - 6)], after = points[Math.min(points.length - 1, at + 6)]
  return p === undefined || before === undefined || after === undefined ? null : { x: p[0], y: p[1], turn: Math.atan2(after[1] - before[1], after[0] - before[0]), at: along[at] ?? 0, lost }
}

/** The part of a stream between two places on it. */
export const partOf = ({ line }: Stream, from: number, to: number): readonly Point[] => line.points.filter((_, i) => { const s = line.along[i] ?? 0; return s >= from && s <= to }).filter((_, i, all) => i % 4 === 0 || i === all.length - 1)

/** Where on a stream a point lies: how far off its middle and how far along, 0 to 1. Null when it is not near. */
export function onStream({ line, width }: Stream, x: number, y: number): { readonly off: number; readonly at: number } | null {
  let off = Infinity, at = 0
  for (const [i, p] of line.points.entries()) { const d = Math.hypot(p[0] - x, p[1] - y); if (d < off) { off = d; at = (line.along[i] ?? 0) / Math.max(1, line.length) } }
  return off <= Math.max(12, width / 2 + 5) ? { off, at } : null
}

/** What waits before a Keeper: how many rows, since when, and where the stream that left the most of them ends. */
export interface Left { readonly keeper: string; readonly count: number; readonly oldestAt: number | null; /** A running turn took some of them. */ readonly taken: boolean; readonly stream: Stream }
export function leftOf(streams: readonly Stream[]): readonly Left[] {
  const by = new Map<string, Left>()
  for (const stream of streams) {
    const { waiting, to } = stream
    if (waiting === null || waiting.count === 0) continue
    const was = by.get(to), taken = (waiting.takenBy?.length ?? 0) > 0
    // What nobody came for is said before what somebody works on already.
    if (was === undefined || (was.taken && !taken)) by.set(to, { keeper: to, count: waiting.count, oldestAt: waiting.oldestAt, taken, stream })
    else if (taken && !was.taken) continue
    else by.set(to, { ...was, count: was.count + waiting.count, oldestAt: was.oldestAt === null ? waiting.oldestAt : Math.min(was.oldestAt, waiting.oldestAt ?? Infinity) })
  }
  return [...by.values()]
}
