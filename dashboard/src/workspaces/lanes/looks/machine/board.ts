/**
 * Which key of the board belongs to which Keeper.
 *
 * The board is made for who is there when it is first laid out: a very full queue gets four lots, who works a wide key,
 * who only received something a narrow one, and each stands in the band under the channel its cables run in. After
 * that the keys keep their size. A turn that starts or ends changes who is lit and moves nobody.
 */

import { hold, whoStays } from '../kit/places'
import { MUCH_BACKLOG, isPresent, type LanesScene, type SceneFlow, type SceneKeeper } from '../scene'
import type { Thickness } from './cables'
import { clamp, type Rect } from './type'

/** What a key was made for. `big` is two lots high and has a large dial. */
type Make = 'big' | 'wide' | 'slim'
interface Slot { readonly make: Make; readonly keeper: string | null }
interface Column { readonly weight: number; readonly slots: readonly Slot[] }
interface Band { readonly rows: 1 | 2; readonly columns: readonly Column[]; readonly channel: number }

export interface Cell extends Rect {
  readonly band: number
  readonly big: boolean
  /** In the lower half of its band: cables reach it through the gap beside it. */
  readonly lower: boolean
  readonly keeper: string | null
}
/** A Keeper without a key: a stud on the shelf. */
export interface Stud extends Rect { readonly keeper: string }
export interface Channel extends Rect { readonly shelf: boolean }

export interface Board {
  readonly cells: readonly Cell[]
  readonly studs: readonly Stud[]
  readonly channels: readonly Channel[]
  /** The holes of the shelf, `step` apart, whether or not a stud sits in them. */
  readonly shelf: Rect & { readonly step: number; readonly line: number; readonly size: number }
}

export interface HeldBoard {
  readonly bands: readonly Band[]
  readonly shelf: { readonly size: number; readonly across: number; readonly room: number; readonly channel: number }
  readonly lot: number
  readonly tallest: number
  /** By the cells of all bands, in order. */
  readonly seats: readonly (string | null)[]
  readonly studs: readonly (string | null)[]
  readonly ended: ReadonlyMap<string, number>
  readonly laidAt: number
  /** Keys that nobody at work and nobody who received something had when it was laid out. */
  readonly idle: number
}

export const GAP = 6
const MIN_KEY_HEIGHT = 24
const SPARE = 3
const STEPS = { from: 190, to: 46, by: 4 }
/** So much room, words and channels included, counts for one key when it is decided who gets one. */
const KEY_ROOM = 86 * 82
/** Of the keys that find room, so many are given away before who only received something goes to the shelf. */
const COMFORT = 0.8
/** A lot is a little higher than wide when both are scarce: words need less room than faces. */
const SHAPE = 0.98
const TIDY_EVERY_SEC = 600
/** Of the height of the board, for all channels together. */
const CHANNELS = 0.17
const LEAST_CHANNEL = 15
/** So many times higher than wide a lot may get. */
const TALLEST = 1.35
/** Where keys are narrow, height is all there is to give them. */
const TALLEST_CROWDED = 1.7
/** Where keys are few, each of them is a picture. */
const TALLEST_FEW = 2.3
/** So many who work on the shelf get the keys of resting Keepers at once, or a new board. */
const MOST_ON_SHELF = 4
const WEIGHT: Readonly<Record<Make, number>> = { big: 2.6, wide: 1.5, slim: 0.9 }
/** Of two narrow keys one above the other: they are wider than high, for a face and a whole name. */
const PAIR = 1.15
/** Height of a band in lots. A key that stands alone in its band is a little higher than one of two. */
const unitsOf = (rows: 1 | 2): number => rows === 1 ? 1.22 : 2

interface Want { readonly name: string; readonly here: boolean; readonly brought: number }
interface District { readonly fed: readonly Want[]; readonly unfed: readonly Want[] }

const isHot = (k: SceneKeeper): boolean => (k.backlog ?? 0) >= MUCH_BACKLOG

/** What each flow brought each Keeper. A line to a group says nothing about one member, so each counts as reached. */
export function broughtBy(flow: SceneFlow): ReadonlyMap<string, number> {
  const brought = new Map<string, number>()
  for (const { end, delivered } of flow.receivers) {
    for (const name of end.keepers) if ((delivered ?? 0) > 0) brought.set(name, (brought.get(name) ?? 0) + (delivered ?? 0) / end.keepers.length)
  }
  return brought
}

/** Keepers by the flow that brought them the most, in the order of the rack. Who got nothing stands with its group. */
function districtsOf(scene: LanesScene, flows: readonly SceneFlow[], wanted: ReadonlyMap<string, Want>): readonly District[] {
  const reached = flows.map(broughtBy), home = new Map<string, number>()
  for (const name of wanted.keys()) {
    let best = -1, most = 0
    reached.forEach((brought, i) => { const n = brought.get(name) ?? 0; if (n > most) { best = i; most = n } })
    if (best >= 0) home.set(name, best)
  }
  const groupOf = new Map(scene.keepers.map((k) => [k.name, k.group])), districts: { fed: Want[]; unfed: Want[] }[] = []
  const byGroup = new Map<string, Want[]>(), alone: Want[] = []
  flows.forEach((_, i) => {
    const fed = [...wanted.values()].filter((w) => home.get(w.name) === i).sort((a, b) => (reached[i]?.get(b.name) ?? 0) - (reached[i]?.get(a.name) ?? 0))
    if (fed.length > 0) districts.push({ fed, unfed: [] })
  })
  for (const want of wanted.values()) {
    if (home.has(want.name)) continue
    const group = groupOf.get(want.name) ?? null
    const near = group === null ? undefined : districts.find((d) => d.fed.some((w) => groupOf.get(w.name) === group))
    if (near !== undefined) near.unfed.push(want)
    else if (group === null) alone.push(want)
    else byGroup.set(group, [...byGroup.get(group) ?? [], want])
  }
  return [...districts, ...[...byGroup.values()].sort((a, b) => b.length - a.length).map((unfed) => ({ fed: [], unfed })), { fed: [], unfed: alone }].filter((d) => d.fed.length + d.unfed.length > 0)
}

interface Part { readonly rows: 1 | 2; readonly columns: readonly Column[]; readonly weight: number }

/** The keys of one district side by side, or two and two one above the other. */
function columnsOf({ fed, unfed }: District, big: ReadonlySet<string>, crowded: boolean, rows: 1 | 2): Part {
  const slot = (w: Want): Slot => ({ make: big.has(w.name) ? 'big' : w.here && !crowded ? 'wide' : 'slim', keeper: w.name })
  const column = (...slots: Slot[]): Column => ({ slots, weight: Math.max(slots.length === 2 && !crowded ? PAIR : 0, ...slots.map((s) => crowded && s.make === 'slim' ? 1 : WEIGHT[s.make])) })
  const small = (list: readonly Want[]) => list.filter((w) => !big.has(w.name)), above = small(fed), below = small(unfed)
  const columns = [...fed, ...unfed].filter((w) => big.has(w.name)).map((w) => column(slot(w)))
  while (above.length > 0 || below.length > 0) {
    const top = above.shift() ?? below.shift()
    if (top === undefined) break
    const next = crowded ? 0 : top.here ? -1 : above.findIndex((w) => !w.here), under = rows === 1 ? undefined : below.shift() ?? (next < 0 ? undefined : above.splice(next, 1)[0])
    columns.push(under === undefined ? column(slot(top)) : column(slot(top), slot(under)))
  }
  return { rows, columns, weight: columns.reduce((all, c) => all + c.weight, 0) }
}

/** A district that fills most of a band by itself, and has nothing two lots high, lies there in one row. */
function partsFor(districts: readonly District[], big: ReadonlySet<string>, crowded: boolean, across: number): readonly Part[] {
  const parts = districts.map((d) => {
    const flat = columnsOf(d, big, crowded, 1), low = !crowded && d.unfed.length < 2 && ![...d.fed, ...d.unfed].some((w) => big.has(w.name))
    return low && flat.weight > across * 0.6 ? flat : columnsOf(d, big, crowded, 2)
  })
  // Two that stand alone in neighbouring districts share a column.
  const lone = ({ rows, columns }: Part) => rows === 1 ? -1 : columns.findIndex(({ slots: [only, more] }) => more === undefined && only?.make === 'slim')
  return parts.reduce<readonly Part[]>((done, part) => {
    const last = done.at(-1), i = last === undefined ? -1 : lone(last), j = lone(part), above = last?.columns[i], below = part.columns[j]
    if (last === undefined || above === undefined || below === undefined) return [...done, part]
    const columns = last.columns.map((column, at) => at === i ? { weight: PAIR, slots: [...above.slots, ...below.slots] } : column)
    return [...done.slice(0, -1), { ...last, columns, weight: last.weight + PAIR - above.weight }, { ...part, columns: part.columns.filter((column) => column !== below), weight: part.weight - below.weight }]
  }, []).filter((part) => part.columns.length > 0)
}

interface Row { rows: 1 | 2; readonly columns: Column[]; weight: number }

/** Districts go into bands one after another, so that the cables hang beside each other as the flows stand in the rack. */
function packed(parts: readonly Part[], most: number): Row[] {
  const bands: Row[] = []
  for (const { rows, columns, weight } of parts) {
    let band = bands.at(-1)
    if (band !== undefined && band.weight + Math.min(weight, most) > most) band = undefined
    for (const column of columns) {
      if (band === undefined || band.weight + column.weight > most) { band = { rows: 1, columns: [], weight: 0 }; bands.push(band) }
      if (rows === 2) band.rows = 2
      band.columns.push(column)
      band.weight += column.weight
    }
  }
  return bands
}

/** The same number of bands, none much fuller than the others. */
function evened(parts: readonly Part[], most: number): Row[] {
  let best = packed(parts, most)
  const height = (bands: readonly Row[]) => bands.reduce((all, b) => all + unitsOf(b.rows), 0), high = height(best)
  for (let limit = most * 0.96; limit > most * 0.6; limit *= 0.96) { const next = packed(parts, limit); if (height(next) > high) break; best = next }
  return best
}

const blank = (rows: 1 | 2): Column => ({ weight: rows === 2 ? 1 : WEIGHT.slim, slots: rows === 2 ? [{ make: 'slim', keeper: null }, { make: 'slim', keeper: null }] : [{ make: 'slim', keeper: null }] })

/** Free keys, so that the next who come move nobody, and bands that would stretch their keys too far get more of them. */
function filled(bands: readonly Row[], across: number): void {
  let free = 0
  for (const band of bands) {
    while (band.weight + WEIGHT.slim <= across * 0.8) { const more = blank(band.rows); band.columns.push(more); band.weight += more.weight; free += more.slots.length }
  }
  for (const band of [...bands].sort((a, b) => a.weight - b.weight)) {
    if (free >= SPARE) break
    const more = blank(band.rows)
    band.columns.push(more)
    band.weight += more.weight
    free += more.slots.length
  }
}

/** The height that every cable of one channel asks for. */
function channelFor(names: ReadonlySet<string>, flows: readonly SceneFlow[], thick: Thickness): number {
  let sum = 0
  for (const flow of flows) {
    const inside = flow.receivers.filter((r) => r.end.keepers.some((name) => names.has(name)))
    if (inside.length > 0) sum += thick(inside.reduce((all, r) => all + (r.delivered ?? 0), 0)) + 1.5
  }
  return sum + 8
}

/** What each channel gets: all it asks for, or its share of what there is. */
function shared(wishes: readonly number[], most: number): readonly number[] {
  const whole = wishes.reduce((all, w) => all + w, 0), part = Math.min(1, most / whole)
  return wishes.map((w) => Math.max(LEAST_CHANNEL, w * part))
}

function layOut(scene: LanesScene, flows: readonly SceneFlow[], region: Rect, unix: number, thick: Thickness): HeldBoard {
  const brought = new Map<string, number>()
  for (const flow of flows) for (const [name, n] of broughtBy(flow)) brought.set(name, (brought.get(name) ?? 0) + n)
  const here = scene.keepers.filter(isPresent), most = Math.floor(region.w * region.h * 0.84 / KEY_ROOM)
  const fed = scene.keepers.filter((k) => !isPresent(k) && brought.has(k.name)).sort((a, b) => (brought.get(b.name) ?? 0) - (brought.get(a.name) ?? 0))
  const active = [...here, ...fed.slice(0, Math.max(0, Math.floor(most * COMFORT) - here.length))], ended = (k: SceneKeeper) => k.turns?.reduce<number>((all, n) => all + (n ?? 0), 0) ?? 0
  // Who rests has a key too while the board has room: all of them when nobody works, else those with the most turns today.
  const idle = scene.keepers.filter((k) => !isPresent(k) && !brought.has(k.name)).sort((a, b) => ended(b) - ended(a))
  const keys = [...active, ...idle.slice(0, Math.max(0, Math.floor(active.length === 0 ? most * 0.9 : most * 0.5) - active.length))]
  const crowded = keys.length > most * 0.72, few = keys.length <= 8
  // The fullest queues stay large even when everybody works, unless the keys are too narrow for it.
  const leastBig = keys.length <= most ? 2 : 0
  const spareLots = few ? 3 : Math.floor((most * 0.96 - keys.length) / 3)
  const big = new Set(here.filter((k) => (few && here.length <= 3) || isHot(k)).sort((a, b) => (b.backlog ?? 0) - (a.backlog ?? 0)).slice(0, clamp(leastBig, spareLots, 4)).map((k) => k.name))
  const wanted = new Map(keys.map((k): [string, Want] => [k.name, { name: k.name, here: isPresent(k), brought: brought.get(k.name) ?? 0 }]))
  const districts = districtsOf(scene, flows, wanted)

  const resting = scene.keepers.length - keys.length, studs = resting + 2
  const shelf = (() => {
    for (let size = resting === 0 ? 24 : 34; size > 22; size--) {
      const across = Math.floor((region.w + 2) / (size + 3)), rows = Math.ceil(studs / across)
      if (rows === 1 || rows * (size + 3) <= region.h * 0.12) return { size, across, rows }
    }
    const across = Math.floor((region.w + 2) / 24)
    return { size: 22, across, rows: Math.ceil(studs / across) }
  })()
  const named = new Set(keys.map((k) => k.name)), onShelf = new Set(scene.keepers.filter((k) => !named.has(k.name)).map((k) => k.name))
  const shelfWish = Math.min(28, channelFor(onShelf, flows, thick)), shelfHeight = shelf.rows * (shelf.size + 3) + 4

  // Where room is scarce, no key stays alone in a column because its neighbour belongs to another flow.
  const together = crowded ? [{ fed: districts.flatMap((d) => d.fed), unfed: districts.flatMap((d) => d.unfed) }] : districts
  const tallest = crowded ? TALLEST_CROWDED : few ? TALLEST_FEW : TALLEST
  const tryLot = (lot: number) => {
    const across = region.w / lot, bands = evened(partsFor(together, big, crowded, across), across)
    if (bands.length === 0) bands.push({ rows: 1, columns: [], weight: 0 })
    filled(bands, across)
    const channels = [...shared([shelfWish, ...bands.map((b) => channelFor(new Set(b.columns.flatMap((c) => c.slots.flatMap((s) => s.keeper ?? []))), flows, thick))], region.h * CHANNELS)]
    const rows = () => bands.reduce((all, b) => all + b.rows, 0)
    const units = () => bands.reduce((all, b) => all + unitsOf(b.rows), 0)
    const high = () => (region.h - shelfHeight - channels.reduce((all, c) => all + c, 0) - bands.length * (GAP + 3) - rows() * GAP) / units()
    // Little to show: the rest of the board has keys nobody uses yet.
    while (!crowded && high() > lot * tallest) { const band: Row = { rows: 1, columns: [], weight: 0 }; bands.push(band); filled([band], across); channels.push(LEAST_CHANNEL) }
    const narrowest = Math.min(...bands.map((b) => region.w / b.weight))
    const [onTheShelf = LEAST_CHANNEL, ...above] = channels
    return { shelf: onTheShelf, lot: narrowest, good: Math.min(narrowest, high() * SHAPE), bands: bands.map((b, i): Band => ({ rows: b.rows, columns: b.columns, channel: above[i] ?? LEAST_CHANNEL })) }
  }
  let found = tryLot(STEPS.from)
  for (let lot = STEPS.from - STEPS.by; lot >= STEPS.to; lot -= STEPS.by) { const next = tryLot(lot); if (next.good > found.good * 1.01) found = next }

  const order = new Map(flows.flatMap((f, i) => f.receivers.flatMap((r) => r.end.keepers.map((name): [string, number] => [name, i]))).reverse())
  const rest = [...onShelf].sort((a, b) => (order.get(a) ?? Infinity) - (order.get(b) ?? Infinity) || a.localeCompare(b))
  return {
    bands: found.bands, lot: found.lot, tallest, shelf: { size: shelf.size, across: shelf.across, room: shelf.across * shelf.rows, channel: found.shelf },
    seats: found.bands.flatMap((b) => b.columns.flatMap((c) => c.slots.map((s) => s.keeper))), studs: rest, ended: new Map(), laidAt: unix,
    idle: keys.length - active.length + found.bands.flatMap((b) => b.columns.flatMap((c) => c.slots)).filter((s) => s.keeper === null).length,
  }
}

/** Who sits where now, on the board as it was laid out. Null when it has to be laid out anew. */
function seated(held: HeldBoard, scene: LanesScene, flows: readonly SceneFlow[], unix: number, steady: boolean): HeldBoard | null {
  const { here, ended } = whoStays(scene.keepers, held.seats.filter((s) => s !== null), held.ended, unix)
  const known = new Set(scene.keepers.map((k) => k.name)), active = new Set([...here.map((k) => k.name), ...flows.flatMap((f) => [...broughtBy(f).keys()])])
  // Whose work is over rests on its key, until others need it.
  let kept = held.seats.map((name) => name !== null && known.has(name) ? name : null)
  const waiting = here.map((k) => k.name).filter((name) => !kept.includes(name)), due = !steady && unix - held.laidAt >= TIDY_EVERY_SEC
  if (due && isUntidy(held, kept, active, scene.keepers)) return null
  if (due || (!steady && waiting.length >= MOST_ON_SHELF)) {
    let more = waiting.length - kept.filter((name) => name === null).length
    kept = kept.map((name) => name !== null && !active.has(name) && more-- > 0 ? null : name)
  }
  const free = kept.filter((name) => name === null).length
  if (!steady && waiting.length - free >= MOST_ON_SHELF) return null
  const seats = hold(kept, [...kept.filter((name) => name !== null), ...waiting.slice(0, free)])
  const studs = hold(held.studs, scene.keepers.map((k) => k.name).filter((name) => !seats.includes(name)))
  return studs.length > held.shelf.room ? null : { ...held, seats, studs, ended }
}

/** Somebody with a very full queue has a small key while a large one stands idle, or a third more keys do nothing than at first. */
function isUntidy(held: HeldBoard, seats: readonly (string | null)[], active: ReadonlySet<string>, keepers: readonly SceneKeeper[]): boolean {
  const big = held.bands.flatMap((b) => b.columns.flatMap((c) => c.slots.map((s) => s.make === 'big')))
  const hot = new Set(keepers.filter(isHot).map((k) => k.name)), inBig = seats.filter((_, i) => big[i])
  const small = seats.some((name, i) => name !== null && !big[i] && hot.has(name)), free = inBig.some((name) => name === null || !hot.has(name))
  const idle = seats.filter((name) => name === null || !active.has(name)).length
  return (small && free) || (inBig.length === 0 && hot.size > 0) || (idle - held.idle) * 3 > seats.length
}

export function boardOf(scene: LanesScene, flows: readonly SceneFlow[], region: Rect, unix: number, before: HeldBoard | null, thick: Thickness, steady: boolean): { readonly board: Board; readonly held: HeldBoard } {
  const held = (before === null ? null : seated(before, scene, flows, unix, steady)) ?? layOut(scene, flows, region, unix, thick)
  const { bands, shelf } = held, rows = bands.reduce((all, b) => all + b.rows, 0), units = bands.reduce((all, b) => all + unitsOf(b.rows), 0), lines = Math.ceil(shelf.room / shelf.across)
  const frame = bands.reduce((all, b) => all + b.channel + GAP + 3, 0) + shelf.channel + 4 + lines * (shelf.size + 3)
  // Spend the vertical gaps before shrinking a key below its hit area.
  const gap = clamp(0, (region.h - frame - MIN_KEY_HEIGHT * units) / Math.max(1, rows), GAP)
  const fixed = frame + rows * gap
  const high = Math.min(held.lot * held.tallest, (region.h - fixed) / units), channels: Channel[] = [], cells: Cell[] = []
  // What is left over goes to the channels, where the cables like it.
  const loose = Math.max(0, region.h - fixed - high * units) / (bands.length + 1)
  let y = region.y, seat = 0
  bands.forEach((band, i) => {
    channels.push({ x: region.x, y, w: region.w, h: band.channel + loose, shelf: false })
    const top = y + band.channel + loose + 3, tall = unitsOf(band.rows) * high + (band.rows - 1) * gap
    const sum = band.columns.reduce((all, c) => all + c.weight, 0), room = region.w - GAP * (band.columns.length - 1)
    let x = region.x
    for (const column of band.columns) {
      const w = room * column.weight / sum, h = column.slots.length === 2 ? high : tall
      column.slots.forEach((slot, n) => {
        cells.push({ x, y: top + n * (high + gap), w, h, band: i, big: slot.make === 'big', lower: n > 0, keeper: held.seats[seat] ?? null })
        seat++
      })
      x += w + GAP
    }
    y = top + tall + GAP + gap
  })
  channels.push({ x: region.x, y, w: region.w, h: shelf.channel + loose, shelf: true })
  y += shelf.channel + loose + 4
  const step = region.w / shelf.across
  const studs = held.studs.flatMap((keeper, i): Stud[] => keeper === null ? [] : [{
    keeper, w: shelf.size, h: shelf.size,
    x: region.x + (i % shelf.across) * step + (step - shelf.size) / 2, y: y + Math.floor(i / shelf.across) * (shelf.size + 3),
  }])
  return { board: { cells, studs, channels, shelf: { x: region.x, y, w: region.w, h: lines * (shelf.size + 3), step, line: shelf.size + 3, size: shelf.size } }, held }
}
