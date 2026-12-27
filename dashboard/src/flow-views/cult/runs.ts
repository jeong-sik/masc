/** The wax that runs from a moon to the candles it reaches, as sampled lines. */

import { branchKey } from '../scene'
import { hashOf } from '../kit/seeds'
import { busiestOf, wide } from './arches'
import type { Hall, Seat } from './hall'
import type { Moon } from './moons'
import { reachesOf, runs as brings, sum } from './people'

/** Wax that came down this lately still flows. */
const WET_SEC = 900

export interface Sample { readonly x: number; readonly y: number; /** Across the run. */ readonly nx: number; readonly ny: number; /** From its start. */ readonly l: number }

export interface Run {
  readonly id: string
  readonly flow: string
  readonly tint: number
  readonly on: boolean
  /** `SceneEnd.key` of the receiver. */
  readonly end: string
  readonly keeper: string
  readonly w: number
  /** Something came through it a short while ago. */
  readonly wet: boolean
  /** It leads out of its own arch, or into the crypt, and shows only when it is asked for. */
  readonly far: boolean
  readonly points: readonly Sample[]
  readonly long: number
  readonly seed: number
  /** Where it widens out of its moon. */
  readonly root: number
  /** On which side of its candle it reaches the floor. */
  readonly side: -1 | 1
  /** Nothing came through it today: a thread of beads. */
  readonly dry: boolean
  /** The middle of the gap where its newest event broke off. */
  readonly torn: Sample | null
}

type Point = readonly [number, number]

const SAMPLES = 40
/** Wax along the ground of the crypt. */
const TRAIL_W = 6, DRY_W = 3
/** The gap in a torn run. */
const GAP = 44

export function sampled(path: readonly Point[]): readonly Sample[] {
  let l = 0
  return path.map(([x, y], i) => {
    const [ax, ay] = path[Math.max(0, i - 1)] ?? [x, y], [bx, by] = path[Math.min(path.length - 1, i + 1)] ?? [x, y], d = Math.hypot(bx - ax, by - ay) || 1
    if (i > 0) l += Math.hypot(x - ax, y - ay)
    return { x, y, nx: -(by - ay) / d, ny: (bx - ax) / d, l }
  })
}

export const curve = (a: Point, b: Point, c: Point, d: Point, n = SAMPLES): Point[] => Array.from({ length: n + 1 }, (_, i) => {
  const t = i / n, u = 1 - t, at = (k: 0 | 1) => u * u * u * a[k] + 3 * u * u * t * b[k] + 3 * u * t * t * c[k] + t * t * t * d[k]
  return [at(0), at(1)] as const
})

/** Falls from `a` to `b` and arrives upright. */
const fall = (a: Point, b: Point, spread: number, n?: number) => curve(a, [a[0] + spread, a[1] + (b[1] - a[1]) * 0.42], [b[0], b[1] - (b[1] - a[1]) * 0.56], b, n)

export interface Standing { readonly name: string; readonly seat: Seat; /** Where wax reaches it: the foot of a candle on a ledge, or its top in the crypt. */ readonly foot: number; readonly half: number; readonly top: number }

/** Where a run can be seen to tear: below its own moon, away from the others, and above the heads of those who sleep. */
function openAir(points: readonly Sample[], own: Moon, heads: number | null, hanging: readonly Moon[]): Sample | null {
  if (heads === null) return null
  const from = own.y + own.r, middle = (from + heads) / 2, others = hanging.filter((m) => m !== own)
  const badness = (p: Sample) => Math.abs(p.y - middle) + 6 * Math.max(0, ...others.map((m) => m.r + 30 - Math.hypot(p.x - m.x, p.y - m.y)))
  return points.reduce<Sample | null>((best, p) => p.y < from || p.y > heads || (best !== null && badness(best) <= badness(p)) ? best : p, null)
}

export function runsOf(hall: Hall, moons: readonly Moon[], standing: ReadonlyMap<string, Standing>, emptySeats: readonly Seat[], unix: number): readonly Run[] {
  const { vault, lines } = hall, hanging = moons.filter((m) => m.as === 'vault'), busiest = busiestOf(hanging.map((m) => m.flow))
  const plans = moons.flatMap((moon) => reachesOf(moon.flow).flatMap((reach) => {
    const to = standing.get(reach.keeper)
    if (to === undefined) return []
    const dry = !brings(reach)
    const arch = vault.arches.find((a) => a.flows.includes(moon.flow.id)), under = arch !== undefined && to.seat.x > arch.x0 && to.seat.x < arch.x1
    const gap = vault.channels.find((c) => c.flow === moon.flow.id && c.keeper === reach.keeper)?.x
      // Who woke up left a gap in the row of sleepers, and the wax follows through it.
      ?? emptySeats.filter((seat) => seat.place === 'gallery' && arch !== undefined && seat.x > arch.x0 && seat.x < arch.x1).sort((a, b) => Math.abs(a.x - to.seat.x) - Math.abs(b.x - to.seat.x))[0]?.x
      ?? (arch !== undefined && !arch.seated ? moon.x : null)
    const trail = !dry && moon.as === 'named' && to.seat.place === 'crypt' && moon.x < to.seat.x && !moons.some((m) => m.as === 'named' && m.x > moon.x && m.x < to.seat.x)
    const far = trail ? false : moon.as !== 'vault' || to.seat.place === 'crypt' || (to.seat.place === 'gallery' && !under) || (to.seat.place === 'floor' && (gap === null || (dry && arch?.seated === true)))
    const { lastAt = null, lost = null } = moon.flow.receivers.find((r) => r.end.key === reach.end) ?? {}
    return [{ moon, reach, to, far, trail, gap: to.seat.place === 'gallery' ? to.seat.x : gap ?? moon.x, dry, lost: lost !== null, w: dry ? DRY_W : far ? 5 : trail ? TRAIL_W : wide(reach.n, vault.r, busiest), wet: moon.flow.on && !dry && lost === null && lastAt !== null && unix - lastAt < WET_SEC }]
  }))
  const feeds = new Map<string, typeof plans>()
  for (const plan of plans) if (!plan.far && plan.to.seat.place === 'floor') feeds.set(plan.reach.keeper, [...(feeds.get(plan.reach.keeper) ?? []), plan])

  return plans.map((plan): Run => {
    const { moon, reach, to, far, trail, gap, w, wet, dry, lost } = plan, { x, y, r } = moon, id = branchKey(moon.flow.id, reach.end, reach.keeper)
    const mine = plans.filter((p) => p.moon === moon && !p.far).sort((a, b) => a.gap - b.gap || a.to.seat.x - b.to.seat.x)
    const all = sum(mine.map((p) => p.w)), room = Math.min(1, r * 1.8 / Math.max(1, all)), before = sum(mine.slice(0, mine.indexOf(plan)).map((p) => p.w))
    const off = far ? 0 : (-all / 2 + before + w / 2) * room, start: Point = [x + off, y + Math.sqrt(Math.max(0, r * r - off * off)) * 0.55], spread = off / r * r * 0.72
    let side: -1 | 1 = 1, path: Point[]
    if (trail) {
      // Out of the side of its moon, down before the first sleeper, and along the ground behind their feet.
      const ground = to.foot - 4, turn = x + 42
      path = [...curve([x + r * 0.4, y], [x + 38, y], [x + 22, ground], [turn, ground], 14), ...Array.from({ length: 12 }, (_, i): Point => [turn + (Math.max(turn + 1, to.seat.x) - turn) * (i + 1) / 12, ground])]
    } else if (to.seat.place === 'floor') {
      const others = [...(feeds.get(reach.keeper) ?? [])].sort((a, b) => a.gap - b.gap), at = others.indexOf(plan)
      side = others.length === 1 || at < 0 ? (gap <= to.seat.x ? -1 : 1) : at * 2 < others.length ? -1 : 1
      const inner = Math.min(to.half + w * 0.3, to.seat.w / 2 - w / 2 - 1), end: Point = [to.seat.x + side * (far ? 0 : inner - (others.length > 2 ? (at % 2) * w * 0.8 : 0)), far ? to.top : lines.lip + 4]
      if (far || lines.gallery === null) path = fall(start, end, spread)
      else {
        // Straight through the row of sleepers and their names, and only then to its candle.
        const ledge = Math.min(lines.gallery - 34 * lines.s, (start[1] + lines.gallery) / 2 + 20), below = Math.min(lines.ceiling + 2, end[1] - 40)
        path = [...fall(start, [gap, ledge], spread, 16), ...[1, 2, 3].map((i): Point => [gap, ledge + (below - ledge) * i / 3]), ...curve([gap, below], [gap, below + (end[1] - below) * 0.55], [end[0], below + (end[1] - below) * 0.3], end, 20).slice(1)]
      }
    } else path = to.seat.place === 'gallery' ? fall(start, [to.seat.x, far ? to.top : to.foot], spread) : fall(start, [to.seat.x, to.top], spread)
    const points = sampled(path), long = points.at(-1)?.l ?? 0
    const torn = lost ? openAir(points, moon, far || trail || lines.gallery === null ? null : lines.gallery - 90 * lines.s, hanging) ?? pointOn({ points }, long * 0.5) : null
    return { id, flow: moon.flow.id, tint: moon.flow.tint, on: moon.flow.on, end: reach.end, keeper: reach.keeper, w, wet, far, points, long, seed: hashOf(id) % 1000 / 1000, root: far || trail || dry ? 0 : r * 0.9 + 20, side, dry, torn }
  })
}

/** Half the width of a run at a sample: wide where it leaves the moon, and never quite even. */
export function halfAt(run: Run, l: number): number {
  const near = run.root === 0 ? 0 : Math.max(0, 1 - l / run.root)
  const wave = Math.sin(l / (34 + run.w * 0.5) + run.seed * 40) * 0.07 + Math.sin(l / (13 + run.w * 0.3) + run.seed * 90) * 0.035
  // It comes out thick, thins as it falls and gathers again where it stops.
  const fallen = run.long === 0 ? 0 : Math.min(1, Math.max(0, l / run.long)), waist = 0.17 * Math.sin(Math.PI * Math.min(1, fallen * 1.12)), slow = 0.08 * Math.sin(l / (64 + run.w) + run.seed * 23)
  // Lumps on their way down, as wax runs.
  const gap = 74 + run.w * 1.1, off = ((l + run.seed * gap) % gap - gap / 2) / (10 + run.w * 0.3), lump = run.root === 0 ? 0 : (1.3 + run.w * 0.07) * Math.exp(-off * off)
  // Where it is torn its ends are round.
  const from = run.torn === null ? Infinity : Math.abs(l - run.torn.l) - Math.min(GAP, run.long * 0.4) / 2, end = from >= run.w ? 1 : Math.sqrt(Math.max(0.04, from / run.w))
  return (run.w / 2 * (1 + wave + slow - waist) + lump + run.w * 0.24 * near * near) * end
}

/** The parts of a run on both sides of the gap where it is torn. */
export function piecesOf(run: Run): readonly [upper: readonly Sample[], lower: readonly Sample[]] {
  if (run.torn === null) return [run.points, []]
  const half = Math.min(GAP, run.long * 0.4) / 2, from = run.torn.l - half, to = run.torn.l + half
  return [[...run.points.filter((p) => p.l < from), pointOn(run, from)], [pointOn(run, to), ...run.points.filter((p) => p.l > to)]]
}

export function pointOn(run: Pick<Run, 'points'>, l: number): Sample {
  const { points } = run, found = points.findIndex((p) => p.l >= l), i = found < 0 ? points.length - 1 : Math.max(1, found), a = points[i - 1], b = points[i] ?? points.at(-1)
  if (a === undefined || b === undefined) throw new Error('a run without points')
  const t = b.l === a.l ? 0 : Math.min(1, Math.max(0, (l - a.l) / (b.l - a.l)))
  return { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, nx: b.nx, ny: b.ny, l }
}
