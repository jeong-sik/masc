/**
 * Where the cables hang.
 *
 * Each flow has one trunk to every band it feeds. It hangs between rack and board by its own weight, runs along the
 * channel over the keys, and gets thinner after each key that has taken its share.
 */

import { amount, type Measure } from '../kit/words'
import { branchKey, directKeeper, type FlowScene, type SceneFlow } from '../scene'
import type { Board, Cell, Channel, Stud } from './board'
import { GAP } from './board'
import type { Rack } from './rack'
import { clamp, FIGURES, type Rect } from './type'

export type Point = readonly [x: number, y: number]

export interface Lead {
  readonly flow: string
  readonly end: string
  readonly keeper: string
  /** Null when it is not known, or when it went to a group and not to this member. */
  readonly n: number | null
  /** Absent when there is no room, or nothing to say. */
  readonly tag: Tag | null
  readonly x: number
  readonly y: number
  readonly r: number
  readonly w: number
  readonly drop: readonly Point[]
  /** From the mouth of the channel along the lane to where the lead leaves it. */
  readonly lane: number
  /** There are too many: its plug is seen, and the cable while a hand asks for it. */
  readonly quiet: boolean
  /** Nothing went through it. It hangs there all the same, thin and pale. */
  readonly idle: boolean
  /** The newest event broke off here. */
  readonly torn: boolean
}

export interface Trunk {
  readonly flow: string
  readonly tint: number
  readonly on: boolean
  /** A hand laid it and the server has not answered yet. */
  readonly laying: boolean
  readonly quiet: boolean
  readonly idle: boolean
  readonly w: number
  readonly start: Point
  readonly end: Point
  /** From the jack along the slot between two modules to the edge of the rack. */
  readonly head: readonly Point[]
  readonly mouth: number
  /** The lowest point of its bow. */
  readonly bottom: number
  /** Pieces along the channel, each with its own thickness. */
  readonly taper: readonly { readonly from: number; readonly to: number; readonly w: number }[]
  readonly leads: readonly Lead[]
}

export interface Cables { readonly trunks: readonly Trunk[]; readonly floor: number }

const THINNEST = 3.4
const THICKEST = 25
/** Of a cable nothing went through, against the thinnest other one. */
const IDLE = 0.6
/** Deliveries at which a cable is as thick as it gets, when nobody has more. */
const FULL = 2600
/** The width of a stage on which cables are as thick as that. */
const WIDE = 1670

export type Thickness = (delivered: number) => number

/** Cables of one channel lie over each other a little where there are many. */
const BUNDLED = 1.35

const thickness = (thin: number, k: number): Thickness => (n) => thin + k * Math.sqrt(Math.max(0, n))

/** How thick a cable is that has all the room it needs. */
export function thicknessFor(scene: FlowScene, width: number): Thickness {
  const most = Math.max(FULL, ...(scene.flows ?? []).map((f) => f.delivered ?? 0)), scale = clamp(0.7, width / WIDE, 1.1)
  return thickness(THINNEST * scale, (THICKEST - THINNEST) * scale / Math.sqrt(most))
}

/** So thick that the cables of every channel fit in it, and the same amount has the same thickness everywhere on the machine. */
function fitting(wished: Thickness, channels: readonly { readonly room: number; readonly amounts: readonly number[] }[]): Thickness {
  const wide = wished(0), full = wished(1) - wide
  const thin = Math.min(wide, ...channels.map(({ room, amounts }) => (room / Math.max(1, amounts.length) - LEAST_GAP) * 0.7))
  const k = Math.min(full, ...channels.map(({ room, amounts }) => (room * BUNDLED - amounts.length * (thin + LEAST_GAP)) / Math.max(1, amounts.reduce((all, n) => all + Math.sqrt(n), 0))))
  return thickness(Math.max(1.2, thin), Math.max(0, k))
}

/** A chain of length `long` between two points, hanging under its own weight. */
export function hang(a: Point, b: Point, long: number, n = 40): Point[] {
  const h = Math.max(1, b[0] - a[0]), v = a[1] - b[1], s = Math.sqrt(Math.max(long * long - v * v, h * h * 1.0002)) / h
  let z = s < 3 ? Math.sqrt(6 * (s - 1)) : Math.log(2 * s) + Math.log(Math.log(2 * s))
  for (let i = 0; i < 30; i++) { const step = (Math.sinh(z) - s * z) / (Math.cosh(z) - s); z -= step; if (Math.abs(step) < 1e-7) break }
  const c = h / (2 * z), x0 = h / 2 - c * Math.asinh(v / (2 * c * Math.sinh(z))), y0 = c * Math.cosh(-x0 / c)
  return Array.from({ length: n + 1 }, (_, i): Point => { const x = h * i / n; return [a[0] + x, a[1] - (c * Math.cosh((x - x0) / c) - y0)] })
}

const lowest = (path: readonly Point[]): number => path.reduce((low, [, y]) => Math.max(low, y), -Infinity)

/** The chain between two points whose bow comes down to `bottom`. */
export function hangTo(a: Point, b: Point, bottom: number): Point[] {
  const far = Math.hypot(b[0] - a[0], b[1] - a[1])
  let low = far * 1.002, high = far + 2 * Math.max(20, bottom - Math.min(a[1], b[1])) + 40
  for (let i = 0; i < 18; i++) { const long = (low + high) / 2; if (lowest(hang(a, b, long, 24)) < bottom) low = long; else high = long }
  return hang(a, b, (low + high) / 2)
}

/** Rounds every corner of a line of points. */
export function soften(path: readonly Point[], radius: number): Point[] {
  const [first] = path, last = path.at(-1)
  if (first === undefined || last === undefined || path.length < 3) return [...path]
  const out: Point[] = [first]
  for (let i = 1; i < path.length - 1; i++) {
    const a = path[i - 1] ?? first, b = path[i] ?? first, c = path[i + 1] ?? last
    const la = Math.hypot(a[0] - b[0], a[1] - b[1]), lc = Math.hypot(c[0] - b[0], c[1] - b[1]), r = Math.min(radius, la / 2, lc / 2)
    if (r < 1) { out.push(b); continue }
    const s: Point = [b[0] + (a[0] - b[0]) * r / la, b[1] + (a[1] - b[1]) * r / la], e: Point = [b[0] + (c[0] - b[0]) * r / lc, b[1] + (c[1] - b[1]) * r / lc]
    for (let k = 0; k <= 6; k++) { const u = k / 6, w = 1 - u; out.push([w * w * s[0] + 2 * w * u * b[0] + u * u * e[0], w * w * s[1] + 2 * w * u * b[1] + u * u * e[1]]) }
  }
  out.push(last)
  return out
}

/** The trunk from its jack to the mouth of the channel. `sway` moves its bow up and down while it swings. */
export function trunkPath(trunk: Trunk, floor: number, sway = 0): Point[] {
  const deep = trunk.bottom - Math.max(trunk.start[1], trunk.end[1])
  const bow = hangTo(trunk.start, trunk.end, Math.min(floor, trunk.bottom + deep * sway))
  return soften([...trunk.head, ...bow, [trunk.mouth, trunk.end[1]]], 16)
}

/** The lines there are, and which of them came since the flows were first read: those are seen before anything has gone through them. */
export interface SeenLines { readonly known: ReadonlySet<string> | null; readonly fresh: ReadonlySet<string> }
export const NO_LINES: SeenLines = { known: null, fresh: new Set() }

/** While the flows cannot be read nothing is said about their lines. */
export function freshLines(before: SeenLines, flows: readonly SceneFlow[] | null): SeenLines {
  if (flows === null) return before
  const known = new Set(flows.flatMap((f) => f.receivers.flatMap((r) => r.end.keepers.map((name) => branchKey(f.id, r.end.key, name))))), { known: were, fresh } = before
  return { known, fresh: were === null ? fresh : new Set([...known].filter(line => fresh.has(line) || !were.has(line))) }
}

interface Need { readonly flow: SceneFlow; readonly end: string; readonly keeper: string; readonly n: number | null; readonly laying: boolean; readonly idle: boolean; readonly torn: boolean; readonly at: Rect; readonly cell: Cell | null }

function needsOf(scene: FlowScene, flow: SceneFlow, cells: ReadonlyMap<string, Cell>, studs: ReadonlyMap<string, Stud>): Map<number, Need[]> {
  const byBand = new Map<number, Need[]>()
  const add = (end: string, keeper: string, n: number | null, more: Pick<Need, 'laying' | 'idle' | 'torn'>) => {
    const cell = cells.get(keeper) ?? null, at = cell ?? studs.get(keeper)
    if (at === undefined) return
    const band = cell?.band ?? -1
    byBand.set(band, [...byBand.get(band) ?? [], { flow, end, keeper, n, ...more, at, cell }])
  }
  for (const { end, delivered, lost } of flow.receivers) for (const keeper of end.keepers) add(end.key, keeper, directKeeper(end) === keeper ? delivered : null, { laying: false, idle: delivered === 0 && lost === null, torn: lost !== null })
  for (const line of scene.laying) if (line.flow === flow.id && !flow.receivers.some((r) => r.end.keepers.includes(line.keeper))) add('', line.keeper, null, { laying: true, idle: false, torn: false })
  return byBand
}

const MOST_TRUNKS = 24
const MOST_ON_SHELF = 6
const PLUG = 13
/** On a key lower than this the plugs sit on its edge, for the face needs the room. */
export const LOW_KEY = 86
/** Reserve the full line of figures even on a key with several plugs.
 * The top of the smallest key has 10px left, including its clearance. */
export const FIGURE_ROW = 14
export const plugRow = (h: number) => h < LOW_KEY ? clamp(0, h - FIGURE_ROW, 14) : 21
const smallPlugs = (h: number) => h < 14 + FIGURE_ROW + 4
const plugY = (h: number) => h < LOW_KEY ? 4 : 10
const LEAST_GAP = 0.8
export const TAG_FONT = `700 13px ${FIGURES}`
const TAG_HEIGHT = 17
const TAG_PADDING = 5
const UNDER_PLUG = 3
const TORN = '못 받음'

interface Tag extends Rect { readonly text: string }
interface PlugPosition { readonly x: number; readonly y: number; readonly tag: Tag | null }

/** Use the same measured rectangle for the label, its click target and the room left for the name. */
function plugsOn(at: Rect, cell: Cell | null, plugs: readonly { size: number; text: string | null }[], measure: Measure): PlugPosition[] {
  if (cell === null) return plugs.map(() => ({ x: at.x + at.w / 2, y: at.y + 1, tag: null }))
  const room = at.w - 5, bare = plugs.reduce((sum, p) => sum + p.size + 2, 0)
  const squeeze = Math.min(1, room / Math.max(1, bare))
  let left = smallPlugs(at.h) ? 0 : room - bare
  const labels = new Map<number, { text: string; w: number }>()
  if (left > 0) {
    const measured = plugs.flatMap(({ text }, i) => text === null ? [] : [{
      i, text, w: Math.ceil(measure(text, TAG_FONT)) + TAG_PADDING * 2,
    }])
    for (const { i, text, w } of measured.sort((a, b) => b.w - a.w)) {
      if (w - UNDER_PLUG > left) continue
      labels.set(i, { text, w })
      left -= w - UNDER_PLUG
    }
  }
  let start = at.x + 4
  const y = at.y + plugY(at.h)
  return plugs.map(({ size }, i) => {
    const label = labels.get(i), x = start + size / 2
    const tag = label ? { ...label, x: start + size - UNDER_PLUG, y: y - TAG_HEIGHT / 2, h: TAG_HEIGHT } : null
    start = tag === null ? start + (size + 2) * squeeze : tag.x + tag.w + 2
    return { x, y, tag }
  })
}

export function cablesOf(scene: FlowScene, rack: Rack, board: Board, boardLeft: number, floor: number, clockFoot: number, fresh: ReadonlySet<string>, wished: Thickness, measure: Measure): Cables {
  const cells = new Map(board.cells.flatMap((c) => c.keeper === null ? [] : [[c.keeper, c] as const])), studs = new Map(board.studs.map((s) => [s.keeper, s]))
  const runs = rack.modules.flatMap((module) => [...needsOf(scene, module.flow, cells, studs)].map(([band, needs]) => ({ module, band, needs, amount: throughAll(module.flow, needs), idle: needs.every((n) => n.idle) })))
  // More cables than an eye can follow: the busiest hang there, and the others show themselves when a hand asks for them.
  const often = (r: typeof runs[number]) => r.needs.some((n) => n.laying || n.torn || fresh.has(branchKey(n.flow.id, n.end, n.keeper))) ? Infinity : r.amount + (r.module.flow.delivered ?? 0) / 1e6
  const seen = (list: typeof runs, most: number) => [...list].sort((a, b) => often(b) - often(a)).filter((r, i) => i < most || often(r) === Infinity)
  const shown = new Set([...seen(runs.filter((r) => r.band >= 0), MOST_TRUNKS), ...seen(runs.filter((r) => r.band < 0), MOST_ON_SHELF)])
  const shelf = board.channels.findIndex((c) => c.shelf), inChannel = (i: number) => runs.filter((r) => (r.band < 0 ? shelf : r.band) === i)
  const thick = fitting(wished, board.channels.map((channel, i) => ({ room: channel.h - 6, amounts: inChannel(i).filter((r) => shown.has(r)).map((r) => r.amount) })))
  const widthOf = (amount: number, idle: boolean) => idle ? thick(0) * IDLE : thick(amount), trunks: Trunk[] = []

  board.channels.forEach((channel: Channel, i) => {
    const far = (needs: readonly Need[]) => Math.max(...needs.map((n) => n.at.x + (n.cell?.lower === true ? -GAP : 0)))
    // The one that goes farthest runs on top, so that those who leave earlier do not cross it.
    const inside = inChannel(i).sort((a, b) => far(b.needs) - far(a.needs)), here = inside.filter((r) => shown.has(r))
    const sum = here.reduce((all, r) => all + widthOf(r.amount, r.idle), 0), gap = Math.min(3, (channel.h - 5 - sum) / Math.max(1, here.length - 1))
    let y = channel.y + (channel.h - sum - gap * Math.max(0, here.length - 1)) / 2
    const lanes = inside.map((run) => {
      const w = widthOf(run.amount, run.idle)
      if (!shown.has(run)) return { ...run, w: Math.min(w, thick(0)), lane: channel.y + channel.h / 2, quiet: true }
      const lane = y + w / 2
      y += w + gap
      return { ...run, w, lane, quiet: false }
    })
    // On one key the cable of the lowest lane plugs in first, and those that are not seen last.
    const byKeeper = new Map<string, { readonly need: Need; readonly run: number; readonly size: number; readonly w: number; readonly quiet: boolean }[]>()
    for (let n = lanes.length - 1; n >= 0; n--) {
      const run = lanes[n]
      for (const need of run?.needs ?? []) {
        const w = widthOf(need.n ?? 0, need.idle), quiet = run?.quiet === true
        const usual = need.cell === null ? clamp(7, w + 5, 11) : quiet || need.idle ? 9 : clamp(PLUG, w + 5, 20)
        const h = need.at.h
        const size = need.cell && smallPlugs(h) ? Math.min(usual, 2 * Math.max(1, plugRow(h) - plugY(h) - 1)) : usual
        byKeeper.set(need.keeper, [...byKeeper.get(need.keeper) ?? [], { need, run: n, size, w, quiet }])
      }
    }
    const leads = lanes.map((): Lead[] => [])
    for (const all of byKeeper.values()) {
      const list = [...all].sort((a, b) => Number(a.quiet || a.need.idle) - Number(b.quiet || b.need.idle)), at = list[0]?.need.at ?? channel, cell = list[0]?.need.cell ?? null
      const places = plugsOn(at, cell, list.map(({ need, quiet, size }) => ({
        size, text: need.torn ? TORN : quiet || need.n === null || need.n === 0 ? null : amount(need.n),
      })), measure)
      list.forEach(({ need, run, size, w, quiet }, k) => {
        const place = places[k], lane = lanes[run]?.lane ?? channel.y
        if (place === undefined) return
        const gutter = at.x - (cell === null ? 1.5 : GAP / 2), below = cell === null ? at.y > channel.y + channel.h + at.h : cell.lower
        const drop: Point[] = below ? [[gutter - 8, lane], [gutter, lane], [gutter, place.y], [place.x, place.y]] : [[place.x - 7 - w / 2, lane], [place.x, lane], [place.x, place.y]]
        leads[run]?.push({ flow: need.flow.id, end: need.end, keeper: need.keeper, n: need.n, tag: place.tag, x: place.x, y: place.y, r: size / 2, w, drop: soften(drop, 7 + w / 3), lane: below ? gutter : place.x, quiet, idle: need.idle, torn: need.torn })
      })
    }
    lanes.forEach(({ module, w, lane, needs, amount, quiet, idle }, n) => {
      const sorted = [...leads[n] ?? []].sort((a, b) => a.lane - b.lane), mouth = Math.max(channel.x + 2, (sorted[0]?.lane ?? channel.x) - 10)
      const { jack, slot } = module, start: Point = slot === null ? [jack.x, jack.y] : [rack.x + rack.w - 4, slot]
      let left = amount, x = mouth
      const taper = sorted.map((lead) => { const piece = { from: x, to: lead.lane, w: Math.min(w, widthOf(left, idle)) }; left = Math.max(0, left - (lead.n ?? 0)); x = lead.lane; return piece })
      trunks.push({
        flow: module.flow.id, tint: module.flow.tint, on: module.flow.on, laying: needs.every((q) => q.laying), quiet, idle, w, start, end: [boardLeft + 5, lane],
        head: slot === null ? [] : [[jack.x, jack.y], [jack.x, slot]], mouth, bottom: 0, taper, leads: sorted,
      })
    })
  })
  return { trunks: spread(trunks, floor, clockFoot), floor }
}

/** What went to all these Keepers. A line to a group says how much went to all of it: its trunk is as thick as that. */
function throughAll(flow: SceneFlow, needs: readonly Need[]): number {
  const ends = new Set(needs.map((n) => n.end))
  return flow.receivers.reduce((all, r) => ends.has(r.end.key) ? all + (r.delivered ?? 0) : all, 0)
}

/** The bows open like a fan: each hangs a little lower than the one whose ends are above its own. */
function spread(trunks: readonly Trunk[], floor: number, clockFoot: number): readonly Trunk[] {
  const order = trunks.flatMap((t, i) => t.quiet ? [] : [{ i, key: Math.max(t.end[1], t.start[1]) + t.end[1] * 0.01 }]).sort((a, b) => a.key - b.key)
  const bottoms = new Map<number, number>()
  let above = clockFoot
  for (const { i } of order) {
    const t = trunks[i]
    if (t === undefined) continue
    const wish = Math.max(t.start[1], t.end[1]) + Math.abs(t.end[0] - t.start[0]) * 0.3
    above = Math.max(wish, above + t.w / 2 + 5)
    bottoms.set(i, above + t.w / 2)
    above += t.w / 2
  }
  // Too deep for the desk: the whole fan closes a little, and the lowest still clears its own plugs.
  const deepest = Math.max(floor, ...bottoms.values()), top = clockFoot
  const press = (y: number) => deepest <= floor || y <= top ? y : top + (y - top) * (floor - top) / (deepest - top)
  return trunks.map((t, i) => ({ ...t, bottom: clamp(Math.max(t.start[1], t.end[1]) + 10, press(bottoms.get(i) ?? floor), Math.max(floor, Math.max(t.start[1], t.end[1]) + 11)) }))
}

export interface Track { readonly path: readonly Point[]; readonly at: readonly number[]; readonly long: number }

/** The whole way of one delivery: down the trunk, along the channel, into the plug. */
export function trackOf(lead: Lead, path: readonly Point[]): Track {
  const whole = [...path, ...lead.drop], at = [0]
  for (let i = 1; i < whole.length; i++) { const a = whole[i - 1] ?? [0, 0], b = whole[i] ?? a; at.push((at[i - 1] ?? 0) + Math.hypot(b[0] - a[0], b[1] - a[1])) }
  return { path: whole, at, long: at.at(-1) ?? 0 }
}

export function pointAt({ path, at }: Track, d: number): Point {
  let a = 0, b = path.length - 1
  while (b - a > 1) { const m = (a + b) >> 1; if ((at[m] ?? 0) <= d) a = m; else b = m }
  const p = path[a] ?? [0, 0], q = path[b] ?? p, u = clamp(0, (d - (at[a] ?? 0)) / Math.max(1e-6, (at[b] ?? 0) - (at[a] ?? 0)), 1)
  return [p[0] + (q[0] - p[0]) * u, p[1] + (q[1] - p[1]) * u]
}

/** How far a point is from a line of points. */
export function awayFrom(path: readonly Point[], x: number, y: number): number {
  let best = Infinity
  for (let i = 1; i < path.length; i++) {
    const a = path[i - 1] ?? [0, 0], b = path[i] ?? a, dx = b[0] - a[0], dy = b[1] - a[1], u = clamp(0, ((x - a[0]) * dx + (y - a[1]) * dy) / Math.max(1e-6, dx * dx + dy * dy), 1)
    best = Math.min(best, Math.hypot(a[0] + dx * u - x, a[1] + dy * u - y))
  }
  return best
}
