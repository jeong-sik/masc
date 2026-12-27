/** The whole picture as places: what stands where, under a point, and in which box. */

import type { Candle } from '../candle'
import type { Ground, Grip } from '../kit/hand'
import { askOnPile, placeOnPile, type Pile } from '../kit/pile'
import type { Measure } from '../kit/words'
import type { Box, StageSize, Thing } from '../look'
import { directKeeper, turnSeconds, type FlowScene, type SceneAsk, type SceneKeeper } from '../scene'
import { fontAt } from './fonts'
import { floorOf, hallOf, type Hall, type Held, type Seat } from './hall'
import { isLocked, woundsOf, type Wound } from './marks'
import { moonsOf, type Moon } from './moons'
import { clamp } from './people'
import { runsOf, type Run, type Standing } from './runs'
import { bodyOf, burntBy, type Mood } from '../kit/candles/sprites'
import { eclipseOf } from './stone'

export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

/** What of the waiting work one flow left. */
export interface Share { readonly flow: string; readonly tint: number; readonly count: number; readonly oldestAt: number | null; /** The turn of this Keeper took some of it. */ readonly taken: boolean; readonly side: -1 | 1 }

/** The cloth below a candle. Its area is the waiting work. */
export interface Cloth { /** Whether a word beside the number has room. */ readonly said: boolean; readonly w: number; readonly h: number; readonly number: string; readonly size: number; readonly shares: readonly Share[] }

export interface Soul extends Standing {
  readonly keeper: SceneKeeper
  /** Pixels for one unit of its portrait. */
  readonly k: number
  readonly mood: Mood
  readonly burnt: number
  /** Null while no turn runs. `full` is how long the turn has lasted, 1 at an hour and a half. */
  readonly flame: { readonly h: number; readonly w: number; readonly full: number } | null
  readonly wide: boolean
  readonly cloth: Cloth | null
  readonly box: Rect
}

export interface Letter extends Rect { readonly ask: SceneAsk; readonly folded: boolean }

export interface Plan {
  readonly hall: Hall
  readonly width: number
  readonly height: number
  readonly moons: readonly Moon[]
  readonly souls: readonly Soul[]
  /** Places nobody has now. */
  readonly free: readonly Seat[]
  readonly runs: readonly Run[]
  /** Where the newest event of a flow was lost. */
  readonly wounds: readonly Wound[]
  readonly letters: readonly Letter[]
  /** Questions that found no room, folded on one sheet. */
  readonly more: Pile | null
}

const FULL_SEC = 5400
/** A full candle and flame together, in portrait units. */
const CANDLE_HEIGHT = 1.36
const MIN_PORTRAIT = 24
const FOOT_OFFSET = 12
const MIN_CLOTH = 29
/** What a tag on a small cloth covers of it. */
export const TAG = 9

/** How large the two lines of a name on the floor are. */
export const nameSizes = (seat: Seat, wide: boolean, s: number): { readonly head: number; readonly tail: number } => {
  const tail = clamp(15, wide ? 28 * s : seat.w * 0.22, 28)
  return { tail, head: Math.max(12, tail * 0.62) }
}

/** The crypt grows upwards. Take the space for portraits out of the hanging
 * cloths before laying out the floor. Keep the original hall in Held, so the
 * cloths regain their length when the questions or moons change. */
function fitFloor(hall: Hall, moons: readonly Moon[]): Hall {
  const { lines } = hall
  if (lines.gallery !== null || hall.floor === 0) return hall
  const dark = moons.length === 0 ? eclipseOf(hall) : null
  const bottom = Math.max(lines.band + 6, dark === null ? 0 : dark.y + dark.r + 12,
    ...moons.filter(m => m.as === 'vault').map(m => m.y + m.r * 1.2))
  const lip = bottom + CANDLE_HEIGHT * MIN_PORTRAIT + FOOT_OFFSET * lines.s
  const shift = clamp(0, lip - lines.lip, lines.drop - MIN_CLOTH)
  return shift === 0 ? hall : { ...hall, lines: { ...lines, lip: lines.lip + shift, drop: lines.drop - shift } }
}

export function planOf(scene: FlowScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, held: Held | null, measure: Measure, candleOf: (keeper: string) => Candle | null, steady = false): { readonly plan: Plan; readonly held: Held } {
  const next = hallOf(scene, size, unix, held, measure, steady), { at } = next
  const moons = moonsOf(next.hall, scene.flows ?? [], measure), hall = fitFloor(next.hall, moons), { lines } = hall
  const floor = floorOf(hall, next.wide, at), known = new Map(scene.keepers.map((k) => [k.name, k]))
  const seats = [...floor, ...hall.seats.slice(hall.floor)], overhead = hall.seats.filter((seat) => seat.place === 'gallery')
  // The cloths share one scale, so that the longest still ends above the names.
  const most = Math.max(1, ...at.slice(0, hall.floor).map((name) => known.get(name ?? '')?.backlog ?? 0)), widest = Math.max(1, ...floor.map((seat) => seat.w)) - 14
  const heads = nameSizes({ place: 'floor', x: 0, y: 0, w: widest }, true, lines.s), wideDrop = Math.min(lines.drop, lines.face - lines.lip - (heads.head + heads.tail) * 1.12 - 6), roomy = clamp(1, (widest / 84) ** 2, 4)
  const unit = Math.min(585 * lines.s * lines.s * (next.wide.size > 0 ? 1 : roomy), widest * wideDrop / most)
  const shares = sharesOf(scene), dark = moons.length === 0 ? eclipseOf(size) : null

  const free: Seat[] = [], souls: Soul[] = []
  for (const [i, seat] of seats.entries()) {
    const keeper = known.get(at[i] ?? '')
    if (keeper === undefined) { free.push(seat); continue }
    const candle = candleOf(keeper.name), turns = keeper.activity === 'turning'
    const duration = turnSeconds(keeper, unix)
    const full = !turns ? 0 : duration === null ? 0.04 : clamp(0.02, Math.sqrt(duration / FULL_SEC), 1), burnt = burntBy(full)
    const mood: Mood = keeper.activity === 'unobserved' ? 'ghost' : turns ? 'awake' : seat.place === 'floor' ? 'out' : seat.place
    if (seat.place === 'floor') {
      const wide = next.wide.has(keeper.name), left = seat.x - seat.w / 2, right = seat.x + seat.w / 2
      const near = seat.w * 0.22, under = moons.filter((m) => m.as === 'vault' && m.x + m.r > left && m.x - m.r < right)
      const above = lines.gallery === null ? Math.max(lines.band + 6, dark !== null && left < dark.x + dark.r && right > dark.x - dark.r ? dark.y + dark.r + 12 : 0, ...under.map((m) => m.y + m.r * 1.2)) : overhead.some((s) => s.x + s.w / 2 > seat.x - near && s.x - s.w / 2 < seat.x + near) ? lines.ceiling : lines.gallery - 6
      const foot = lines.lip - FOOT_OFFSET * lines.s, sky = Math.max(MIN_PORTRAIT * CANDLE_HEIGHT, foot - above)
      const k = Math.min(seat.w <= 104 ? seat.w * 1.28 : 133 + (seat.w - 104) * 0.8, sky / CANDLE_HEIGHT, lines.gallery === null ? 330 : (foot - lines.ceiling) * 0.95)
      const body = bodyOf(candle, k, burnt), low = k * 0.4, high = Math.max(low, Math.min(k * 1.15, sky - body.tall - (full > 0.4 || wide ? 0 : 19)))
      const flame = turns ? { h: low + (high - low) * full, w: k * (0.28 + 0.36 * full), full } : null
      const top = foot - body.tall, cloth = clothOf(keeper, seat, wide, wide ? wideDrop : lines.drop, unit, shares.get(keeper.name) ?? [], measure)
      souls.push({ name: keeper.name, keeper, seat, foot, half: body.half, top, k, mood, burnt, flame, wide, cloth, box: { x: left, y: foot - 2 * 0.4 * k, w: seat.w, h: lines.face - foot + 2 * 0.4 * k } })
      continue
    }
    const inGallery = seat.place === 'gallery', own = inGallery ? Math.min(74 * lines.s, seat.w * 1.28) : hall.crypt?.k ?? 40, k = turns ? own * 0.86 : own, foot = seat.y - (inGallery ? 2 : 0)
    const body = bodyOf(candle, k, burnt), flame = turns ? { h: k * (0.34 + 0.42 * full), w: k * (0.24 + 0.2 * full), full } : null
    const named = inGallery ? lines.ceiling : hall.crypt?.names === true ? lines.crypt + (hall.height - lines.crypt) - 3 : foot + 4
    souls.push({ name: keeper.name, keeper, seat, foot, half: body.half, top: foot - body.tall, k, mood, burnt, flame, wide: false, cloth: null, box: { x: seat.x - seat.w / 2, y: foot - own * 0.8, w: seat.w, h: Math.max(12, named - foot + own * 0.8) } })
  }
  const runs = runsOf(hall, moons, new Map(souls.map((s) => [s.name, s])), free, unix)
  const sided = souls.map((soul) => soul.cloth === null || soul.cloth.shares.length === 0 ? soul : { ...soul, cloth: { ...soul.cloth, shares: soul.cloth.shares.map((share) => ({ ...share, side: runs.find((r) => r.flow === share.flow && r.keeper === soul.name)?.side ?? share.side })) } })
  return { plan: { hall, width: size.width, height: size.height, moons, souls: sided, free, runs, wounds: woundsOf(moons, runs), ...lettersOf(scene.asks ?? [], hall, moons) }, held: next }
}

/** Rows that lines left with a Keeper. What waits for a whole group is nobody's own. */
function sharesOf(scene: FlowScene): ReadonlyMap<string, Share[]> {
  const shares = new Map<string, Share[]>()
  for (const flow of scene.flows ?? []) for (const { end, waiting } of flow.receivers) {
    const name = directKeeper(end)
    if (name === undefined || waiting === null || waiting.count === 0) continue
    shares.set(name, [...(shares.get(name) ?? []), { flow: flow.id, tint: flow.tint, count: waiting.count, oldestAt: waiting.oldestAt, taken: waiting.takenBy?.includes(name) ?? false, side: -1 }])
  }
  return shares
}

function clothOf(keeper: SceneKeeper, seat: Seat, wide: boolean, drop: number, unit: number, shares: readonly Share[], measure: Measure): Cloth | null {
  const { backlog } = keeper
  if (backlog === null || backlog === 0) return null
  const area = unit * backlog, room = seat.w - (wide ? 14 : 8), number = String(backlog), per = measure(number, fontAt('number')(100)) / 100
  const w = clamp(Math.max(24, 17 * per + 10), wide ? Math.max(area / drop, 60) : Math.sqrt(area), room), tag = shares.length > 0 && !wide ? TAG : 0, h = Math.min(drop, Math.max(MIN_CLOTH, area / w) + 2 * tag)
  const said = wide && h >= 80
  return { said, w, h, number, size: Math.max(16, Math.min((said ? h - 17 : h - tag) * (wide ? 0.94 : 0.74), (w - 8) / per)), shares }
}

const FOLDED = 46, MOST_COLUMNS = 5
/** The least room for a letter that is held open. */
const OPEN_W = 280

/** The first are held open beside the heaviest moon. The others wait folded behind the first of them, away from the moon. */
function lettersOf(asks: readonly SceneAsk[], hall: Hall, moons: readonly Moon[]): { readonly letters: readonly Letter[]; readonly more: Pile | null } {
  if (asks.length === 0) return { letters: [], more: null }
  const { lines, width } = hall, top = 8, h = lines.band - 10, countW = 176 * clamp(0.86, lines.s, 1.1)
  const heavy = moons.find((m) => m.flow.id === hall.vault.main) ?? null
  const reach = heavy === null ? 0 : heavy.r * 1.24 + 8, middle = heavy?.x ?? width / 2
  const sides = heavy === null ? [{ from: 14, to: width - countW }] : [{ from: 14, to: middle - reach }, { from: middle + reach, to: width - countW }]
  const roomy = sides.filter((side) => side.to - side.from >= OPEN_W), only = roomy.length === 1 ? roomy[0] : undefined
  const spaces = roomy.length === 0 ? [{ from: 14, to: width - countW }] : only !== undefined && asks.length > 1 && only.to - only.from >= 640 ? halves(only) : roomy
  const rest = asks.slice(spaces.length), rows = Math.max(1, Math.floor(h / FOLDED)), free = (spaces[0]?.to ?? 0) - (spaces[0]?.from ?? 0) - OPEN_W
  const columns = Math.min(Math.ceil(rest.length / rows), clamp(1, Math.floor(free / FOLDED), MOST_COLUMNS)), places = columns * rows
  const open = spaces.flatMap((space, i): Letter[] => {
    const ask = asks[i], packed = i === 0 ? columns * FOLDED : 0, w = Math.min(560, space.to - space.from - packed)
    // Both lean on the moon.
    return ask === undefined ? [] : [{ ask, folded: false, x: heavy !== null && space.to <= middle ? space.to - w : space.from + (heavy === null ? packed : 0), y: top, w, h }]
  })
  const first = open[0], after = heavy !== null && first !== undefined && first.x > middle
  const place = (i: number): Rect => {
    const column = Math.floor(i / rows), x = first === undefined ? 14 : after ? first.x + first.w + column * FOLDED + 4 : first.x - (column + 1) * FOLDED
    return { x, y: top + (i % rows) * (h / rows), w: FOLDED - 4, h: h / rows - 3 }
  }
  // Where there are more than places, the last place is for all that are left.
  const single = rest.length > places ? places - 1 : rest.length
  return {
    letters: [...open, ...rest.slice(0, single).map((ask, i): Letter => ({ ask, folded: true, ...place(i) }))],
    more: rest.length > single ? { ...place(single), asks: rest.slice(single).map((ask) => ask.id) } : null,
  }
}

const halves = ({ from, to }: { readonly from: number; readonly to: number }) => [{ from, to: (from + to) / 2 - 5 }, { from: (from + to) / 2 + 5, to }]

const within = (r: Rect, x: number, y: number) => x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h

export function soulAt(plan: Plan, x: number, y: number): Soul | null {
  return plan.souls.find((s) => within(s.box, x, y) || (Math.abs(x - s.seat.x) < s.half + 5 && y > s.top - (s.flame?.h ?? 8) * 0.8 && y < s.foot + 6)) ?? null
}

export const rectOfMoon = (m: Moon): Rect => m.as === 'listed' ? { x: m.x - 11, y: m.y - 12, w: 106, h: 24 } : { x: m.x - m.r, y: m.y - m.r, w: 2 * m.r, h: 2 * m.r }

export function moonAt(plan: Plan, x: number, y: number): Moon | null {
  const on = plan.moons.find((m) => m.as === 'listed' ? within(rectOfMoon(m), x, y) : Math.hypot(x - m.x, y - m.y) < m.r + 4)
  return on ?? plan.moons.find((m) => m.name !== null && !m.name.inside && m.name.align === 'middle' && Math.abs(x - m.x) < 46 && y >= m.name.top - 1 && y < m.name.top + m.name.lines.length * m.name.size * 1.14 + 1) ?? null
}

function runAt(plan: Plan, x: number, y: number, shows: (run: Run) => boolean): Run | null {
  let best: Run | null = null, nearest = 8
  for (const run of plan.runs) if (shows(run)) for (const p of run.points) { const off = Math.hypot(x - p.x, y - p.y) - run.w / 2; if (off < nearest) { nearest = off; best = run } }
  return best
}

/** The end of a run can be taken from this near. */
const END_PX = 15

export function endAt(plan: Plan, x: number, y: number, shows: (run: Run) => boolean): Run | null {
  let best: Run | null = null, nearest = END_PX
  for (const run of plan.runs) {
    const end = run.points.at(-1)
    if (end === undefined || !shows(run)) continue
    const off = Math.max(0, Math.hypot(x - end.x, (y - end.y + 6) * 0.8) - run.w / 2)
    if (off < nearest) { nearest = off; best = run }
  }
  return best
}

/** `shows` says which runs can be seen now: those that lead far show only while they are lit. */
export function groundOf(plan: Plan, scene: FlowScene, shows: (run: Run) => boolean): Ground {
  const locked = new Set(scene.flows?.filter(isLocked).map((f) => f.id)), free = (run: Run) => shows(run) && !locked.has(run.flow)
  const gripAt = (x: number, y: number): Grip | null => {
    if (plan.letters.some((l) => within(l, x, y)) || (plan.more !== null && within(plan.more, x, y))) return null
    const moon = moonAt(plan, x, y)
    if (moon !== null) return locked.has(moon.flow.id) ? null : { kind: 'flow', id: moon.flow.id }
    const end = endAt(plan, x, y, free)
    if (end !== null) return { kind: 'end', flow: end.flow, end: end.end }
    const run = soulAt(plan, x, y) === null ? runAt(plan, x, y, free) : null
    return run === null ? null : { kind: 'flow', id: run.flow }
  }
  return {
    gripAt,
    thingAt(x, y): Thing | null {
      const ask = plan.letters.find((l) => within(l, x, y))?.ask.id ?? (plan.more === null ? null : askOnPile(plan.more, x, y))
      if (ask !== null) return { kind: 'ask', id: ask }
      const moon = moonAt(plan, x, y)
      if (moon !== null) return { kind: 'flow', id: moon.flow.id }
      const soul = soulAt(plan, x, y)
      if (soul !== null) return { kind: 'keeper', id: soul.name }
      const run = runAt(plan, x, y, shows)
      return run === null ? null : { kind: 'flow', id: run.flow }
    },
    keeperAt: (x, y) => soulAt(plan, x, y)?.name ?? null,
    keepers: scene.keepers.map((k) => k.name),
  }
}

export function boxOf(plan: Plan, thing: Thing): Box | null {
  const piled = thing.kind === 'ask' && plan.more !== null ? placeOnPile(plan.more, thing.id) : null
  if (piled !== null) return piled
  const found = thing.kind === 'ask' ? plan.letters.find((l) => l.ask.id === thing.id)
    : thing.kind === 'keeper' ? plan.souls.find((s) => s.name === thing.id)?.box
      : plan.moons.filter((m) => m.flow.id === thing.id).map(rectOfMoon)[0]
  return found === undefined ? null : { x: found.x, y: found.y, width: found.w, height: found.h }
}
