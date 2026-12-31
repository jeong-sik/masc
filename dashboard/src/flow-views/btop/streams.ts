/** The ways of light: from the number of a flow to each Keeper it reached. */

import type { Traffic } from '../kit/garland'
import type { Rect } from './flow-rows'

export interface Face { readonly x: number; readonly y: number; readonly r: number }

/** What a line has to know of the place it leads to. */
export interface Goal {
  readonly keeper: string
  readonly face: Face
  readonly place: Rect
  /** Stands at the edge of the wall, so that a line comes to it from the left. */
  readonly near: boolean
  /** Every face before it in its row belongs to the same flow: the light passes behind them. */
  readonly passes: boolean
  /** The rows before it stand so close that a line between them would run through their words. */
  readonly behind: boolean
  /** It sleeps under the flows: the line turns back to it. */
  readonly under: boolean
}

/**
 * How a line looks while nothing is pointed at: a stream of light, a line of dots over which nothing came yet, or
 * nothing at all.
 */
export type Shows = 'light' | 'dots' | 'nothing'

export interface SourceEnd {
  readonly end: string
  readonly goal: Goal
  readonly count: number | null
  readonly shows: Shows
  /** What is known of the day there, also where the line does not show. */
  readonly traffic: Traffic
  readonly waiting: number
  /** A running turn of the Keeper has some of what waits. */
  readonly taken: boolean
  /** The newest event did not get there. */
  readonly lost: boolean
}

export interface Source {
  readonly flow: string
  readonly tint: number
  readonly x: number
  readonly y: number
  /** How tall its light may leave. */
  readonly tall: number
  readonly ends: readonly SourceEnd[]
}

/** Where light spills out of a line. */
export interface Spill { readonly flow: string; readonly tint: number; readonly x: number; readonly y: number }

export type Point = readonly [x: number, y: number, along: number]

export interface Thread {
  readonly flow: string
  readonly tint: number
  readonly end: string
  readonly keeper: string
  readonly points: readonly Point[]
  readonly length: number
  /** Null when this thread has no individual delivery count. */
  readonly load: number | null
  readonly shows: Shows
  readonly traffic: Traffic
  /** From the left into the face, or from above. */
  readonly from: 'left' | 'top'
  readonly face: Face
  readonly waiting: number
  readonly taken: boolean
  /** Lines of other flows end at the same face. */
  readonly crowded: boolean
  /** Where it goes out while nothing is pointed at. It goes on behind words. */
  readonly until: number | null
  /** How far the light comes on a line that lost its newest event. */
  readonly breaksAt: number | null
}

const STEP = 4
const LANE = 2.3
const LANES = 4
/** The busiest flow has about this many threads. */
const MOST_THREADS = 20
/** A broken line ends soon after it left, before others cross it: this far across the free room before the faces. */
const BREAK = 0.3

class Way {
  private readonly made: [number, number][]
  constructor(x: number, y: number) { this.made = [[x, y]] }
  private get last(): readonly [number, number] { return this.made.at(-1) ?? [0, 0] }
  /** Swings over to another height. */
  curve(x1: number, y1: number): this {
    const [x0, y0] = this.last, d = (x1 - x0) / 2, n = Math.max(12, Math.ceil(Math.hypot(x1 - x0, y1 - y0) / STEP))
    for (let i = 1; i <= n; i++) {
      const t = i / n, u = 1 - t
      this.made.push([u ** 3 * x0 + 3 * u * u * t * (x0 + d) + 3 * u * t * t * (x1 - d) + t ** 3 * x1, u ** 3 * y0 + 3 * u * u * t * y0 + 3 * u * t * t * y1 + t ** 3 * y1])
    }
    return this
  }
  line(x1: number, y1: number): this {
    const [x0, y0] = this.last, n = Math.max(1, Math.ceil(Math.hypot(x1 - x0, y1 - y0) / STEP))
    for (let i = 1; i <= n; i++) this.made.push([x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n])
    return this
  }
  bend(x1: number, y1: number): this {
    const [x0, y0] = this.last
    for (let i = 1; i <= 10; i++) { const t = i / 10, u = 1 - t; this.made.push([u * u * x0 + 2 * u * t * x1 + t * t * x1, u * u * y0 + 2 * u * t * y0 + t * t * y1]) }
    return this
  }
  get points(): readonly Point[] {
    let along = 0
    return this.made.map(([x, y], i) => {
      const before = this.made[i - 1]
      if (before !== undefined) along += Math.hypot(x - before[0], y - before[1])
      return [x, y, along]
    })
  }
}

/** A line that goes straight to a point, for the one in the hand. */
export const wayTo = (x0: number, y0: number, x1: number, y1: number): readonly Point[] => (x1 > x0 + 30 ? new Way(x0, y0).curve(x1, y1) : new Way(x0, y0).line(x1, y1)).points

/** From top to bottom in the order in which they part, so that no thread crosses another of its flow. */
function inOneSheaf<T extends { readonly goal: Goal }>(threads: readonly T[], y: number): readonly T[] {
  const heightOf = ({ near, passes, under, face, place }: Goal) => under ? Infinity : near || passes ? face.y : place.y
  const along = threads.filter(({ goal }) => goal.passes).sort((a, b) => a.goal.face.x - b.goal.face.x), others = threads.filter(({ goal }) => !goal.passes).sort((a, b) => heightOf(a.goal) - heightOf(b.goal) || b.goal.face.x - a.goal.face.x)
  const middle = along[0] === undefined ? y : heightOf(along[0].goal)
  // Those that pass behind faces: the first Keepers on the way take the outer threads.
  const outer = along.filter((_, i) => i % 2 === 0), inner = along.filter((_, i) => i % 2 === 1)
  return [...others.filter(({ goal }) => heightOf(goal) < middle), ...outer, ...inner.reverse(), ...others.filter(({ goal }) => heightOf(goal) >= middle)]
}

export function threadsOf(sources: readonly Source[], edge: number): readonly Thread[] {
  const per = Math.max(1, Math.max(0, ...sources.map((s) => s.ends.reduce((sum, e) => sum + (e.count ?? 0), 0))) / MOST_THREADS)
  // Lines of several flows that end at one face from the left do not lie on each other.
  const comers = new Map<string, string[]>()
  for (const s of sources) for (const { goal, shows } of s.ends) if (goal.near && shows === 'light') comers.set(goal.keeper, [...(comers.get(goal.keeper) ?? []), s.flow])

  return sources.flatMap((source, rank) => {
    const { flow, tint, x, y, tall } = source
    const threads = inOneSheaf(source.ends.flatMap(({ count, ...rest }) => {
      const n = rest.shows === 'light' && count !== null ? Math.max(1, Math.round(count / per)) : 1
      return Array.from({ length: n }, () => ({ ...rest, load: count === null ? null : count / n }))
    }), y)
    const n = threads.length, wide = n > 1 ? Math.min(tall * 0.76 / (n - 1), 3.8) : 0
    // Those that go furthest take the top lane, so that no line crosses another where it turns down.
    const above = [...new Set(threads.filter(({ goal }) => !goal.near && !goal.passes && !goal.under).map(({ goal }) => goal))].sort((a, b) => b.face.x - a.face.x)
    return threads.map(({ end, goal, load, shows, traffic, waiting, taken, lost }, i): Thread => {
      const off = i - (n - 1) / 2, way = new Way(x, y + off * wide), { face, place } = goal
      let from: Thread['from'] = 'left'
      if (goal.passes) { const slim = Math.min(2.4, face.r * 1.75 / Math.max(1, n - 1)); way.curve(edge - 4, face.y + off * slim).line(face.x, face.y + off * slim) }
      else if (goal.under) {
        const down = x + 26 + rank % LANES * 5, foot = place.y - 3 - rank % LANES * LANE
        from = 'top'
        way.bend(down, y + off * wide + 14).line(down, foot - 7).line(down - 7, foot).line(face.x + 10, foot).bend(face.x, face.y - face.r * 0.9)
      } else if (goal.near) {
        const all = comers.get(goal.keeper) ?? [], at = all.indexOf(flow), apart = all.length > 1 ? (at - (all.length - 1) / 2) * Math.min(14, face.r * 1.3 / (all.length - 1)) : 0
        way.curve(face.x - face.r * 0.9, face.y + (all.length > 1 ? apart : Math.max(-0.7 * face.r, Math.min(0.7 * face.r, off * wide * 0.8))))
      } else {
        const lane = place.y - 3 - ((above.indexOf(goal) + rank) % LANES) * LANE
        from = 'top'
        way.curve(edge - 4, lane)
        if (face.x - 16 > edge) way.line(face.x - 16, lane)
        way.bend(face.x, face.y - face.r * 0.9)
      }
      const points = way.points, broken = lost ? points.find(([px]) => px >= x + (edge - x) * BREAK) : undefined
      return { flow, tint, end, keeper: goal.keeper, points, length: points.at(-1)?.[2] ?? 0, load, shows, traffic, from, face, waiting, taken, breaksAt: broken?.[2] ?? null, crowded: (comers.get(goal.keeper)?.length ?? 0) > 1, until: goal.behind ? edge - 6 : null }
    })
  })
}

/** The short line that the row of a flow has when its newest event was lost. It leads nowhere. */
export interface Stub extends Spill { readonly points: readonly Point[] }

export function stubOf({ flow, tint, x, y }: Spill, edge: number): Stub {
  const to = { x: x + (edge - x) * BREAK, y: y + 6 }
  return { flow, tint, ...to, points: new Way(x, y).curve(to.x, to.y).points }
}

/**
 * Where light spills now: once for each line that lost its newest event and is out. While none of a flow is, because the
 * Keeper is asleep or nobody stands at the end, the flow has its short line for that.
 */
export function spillsOf(lost: readonly Stub[], threads: readonly Thread[], isOut: (thread: Thread) => boolean): { readonly spills: readonly Spill[]; readonly stubs: readonly Stub[] } {
  const spills: Spill[] = [], stubs: Stub[] = []
  for (const stub of lost) {
    const { flow, tint } = stub, ends = new Map<string, Thread[]>()
    for (const t of threads) if (t.flow === flow && t.breaksAt !== null && isOut(t)) ends.set(t.keeper, [...(ends.get(t.keeper) ?? []), t])
    for (const lines of ends.values()) { const t = lines[lines.length >> 1]; if (t !== undefined) { const at = alongAt(t.points, t.breaksAt ?? 0); spills.push({ flow, tint, x: at.x, y: at.y }) } }
    if (ends.size === 0) stubs.push(stub)
  }
  return { spills: [...spills, ...stubs], stubs }
}

/** Where a thing is that has come this far. */
export function alongAt(points: readonly Point[], along: number): { readonly x: number; readonly y: number; readonly angle: number } {
  let low = 0, high = points.length - 1
  while (high - low > 1) { const middle = (low + high) >> 1; if ((points[middle]?.[2] ?? 0) <= along) low = middle; else high = middle }
  const a = points[low] ?? [0, 0, 0], b = points[high] ?? a, u = Math.min(1, Math.max(0, (along - a[2]) / Math.max(1e-6, b[2] - a[2])))
  return { x: a[0] + (b[0] - a[0]) * u, y: a[1] + (b[1] - a[1]) * u, angle: Math.atan2(b[1] - a[1], b[0] - a[0]) }
}
