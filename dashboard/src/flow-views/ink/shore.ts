/**
 * Where the Keepers stand: the ones with work on the shore, nearest and largest those before whom most has piled up.
 * Sleepers whom water reaches stand on the far bank, all others lie in boats. Whoever has a place keeps it.
 */

import { byWork, hold, needsQueueSpace, whoStays } from '../kit/places'
import { directKeeper, type SceneFlow, type SceneKeeper } from '../scene'
import { clamp } from './brush'
import type { Peak, Room } from './ridge'

const MOST_HEAVY = 3
/** Work that puts a Keeper in the front row. */
const LOADED = 10
const SPARE = 3
/** Everybody is given a new place at most this often: only when too many came, and never while one of them could be read. */
const TIDY_EVERY_SEC = 600
const CREW = 16
/** How far apart they sit: as wide as a place that is easy to press. */
const PITCH = 24
/** Berths left free, for the next who fall asleep. */
const BERTHS = 4

export interface Lot {
  readonly row: 'near' | 'mid' | 'bank' | 'boat'
  readonly x: number
  readonly foot: number
  /** Pixels for one unit of a candle. */
  readonly u: number
  readonly w: number
  /** There is room under it for a name on two lines. */
  readonly tall: boolean
  /** From its middle to its right end. */
  readonly reach: number
  /** Where the row behind it ends: smoke does not climb higher. */
  readonly sky: number
  /** Room for a large number beside it. */
  readonly heavy: boolean
}
export interface Boat { readonly x: number; readonly y: number; readonly w: number; readonly pitch: number; readonly crew: number }
/** `under` is how far the words below a row reach. */
export interface Shape { readonly rows: readonly { readonly foot: number; readonly head: number; readonly under: number; readonly gaps: readonly number[] }[]; readonly lots: readonly Lot[]; readonly bank: readonly Lot[]; readonly boats: readonly Boat[]; readonly seats: readonly Lot[] }
export interface HeldShore {
  readonly shape: Shape
  readonly at: readonly (string | null)[]
  readonly bank: readonly (string | null)[]
  readonly aboard: readonly (string | null)[]
  readonly ended: ReadonlyMap<string, number>
  readonly names: string
  readonly shapedAt: number
}
export interface Stand { readonly keeper: SceneKeeper; readonly lot: Lot }

/** Under a candle: a name on two lines, and what waits. In a tight row the name has one. */
const LABELS = 75, LABELS_BACK = 61, LABELS_LOW = 52, LABELS_BANK = 44, TWO_LINES = 64
/** For names on two lines the candles may be so much smaller. */
const FOR_NAMES = 0.84
/** The least smoke, and over it how long the turn has lasted. */
export const SMOKE = 32, FLAME_H = 26
const FACE_H = 46

/** The number beside a candle of this size is so high. */
export const heavyNumber = (u: number): number => 72 * u
export const candleW = (u: number): number => 40 * u

/** `front` are all who have work, the ones with a heavy number first, then those who should stand near. */
function shapeFor(room: Room, needs: { readonly front: readonly SceneKeeper[]; readonly heavy: number; readonly bank: number; readonly aboard: number }, from_: (one: SceneKeeper) => number): Shape {
  const { w: W, h: H, k, foot } = room, margin = Math.max(14, 26 * k), wide = W - 2 * margin
  const few = clamp(9 / Math.max(1, needs.bank + needs.front.length), 1, 1.9), pitchB = Math.max(60, 72 * k) * few, bankU = Math.max(0.72, 0.88 * k) * few, bankN = needs.bank === 0 ? 0 : Math.min(Math.floor(wide / pitchB), needs.bank + SPARE)
  const bankY = foot + Math.max(72, 86 * k) * (few * 0.6 + 0.4), from = needs.bank === 0 ? foot + 8 * k : bankY + LABELS_BANK, places = needs.front.length - needs.heavy + SPARE, near = H - 24 - LABELS
  // With hardly anybody ashore the boats are what there is to see.
  const calm = needs.front.length + needs.bank <= 8, crews = Array.from({ length: Math.ceil(needs.aboard / CREW) }, (_, i) => Math.max(4, Math.min(CREW, needs.aboard - i * CREW))), many = crews.length > 2, pitch = calm && crews.length > 0 ? clamp((wide / crews.length - 74) / (CREW / 2), PITCH, 44) : PITCH
  const boatW = (crew: number) => Math.ceil(crew / 2) * pitch + 34, moored = many ? 0 : crews.reduce((sum, crew) => sum + boatW(crew) + 16, 0)

  let t = 1.12, nearN = 0, mids = 0, fits = false
  const lake = many ? calm ? clamp((near - from) * 0.66, 110, 380) : Math.max(76, 84 * k) : 0, sizes = (at: number) => { const uN = 2.2 * k * at, uM = 1.5 * k * at, least = clamp(104 * at, 62, 96); return { uN, uM, wl: Math.max(least, 60 * uN), wm: Math.max(least, 60 * uM), front: wide - needs.heavy * heavyW(uN) } }
  // As large as everybody still has room, and nobody larger than one looks good.
  const largest = Math.max(1.12, Math.min(2.1, 1.12 * few)), tryWith = (labels: number, least: number) => { for (t = largest; t > least; t -= 0.04) {
    const { uN, uM, wl, wm, front } = sizes(t), most = Math.floor(front / wl), per = Math.floor(wide / wm), berths = Math.ceil(moored / wm)
    // A few are one group, with the boats at its ends.
    mids = front - moored >= places * wl ? 0 : Math.max(moored > 0 ? 1 : 0, Math.ceil((places + berths - Math.max(0, most)) / per))
    const back = mids * wide - moored
    // Both rows as loose as each other.
    nearN = mids === 0 ? places : Math.round(clamp(places * front / (front + back * wl / wm), Math.max(0, places + berths - mids * per), Math.max(0, most)))
    if (front >= 0 && nearN <= most && mids * rowH(uM, labels) <= near - (FACE_H + FLAME_H) * uN - SMOKE - from - lake) { fits = true; return }
  } }
  tryWith(LABELS_LOW, 0.34)
  const loose = t
  if (fits) { fits = false; tryWith(LABELS_BACK, loose * FOR_NAMES); if (!fits) tryWith(LABELS_LOW, 0.34) }
  // Without a far bank there is more room: then all sleepers lie in boats.
  if (!fits && needs.bank > 0) return shapeFor(room, { ...needs, bank: 0, aboard: needs.aboard + needs.bank }, from_)
  const { uN, uM, wl } = sizes(t), per = Math.floor(wide / sizes(t).wm)
  const top = near - (FACE_H + FLAME_H) * uN - SMOKE, spread = mids === 0 ? 0 : (top - from - lake) / mids, bodies = (FACE_H + FLAME_H) * uM + SMOKE
  // Names take a second line where the rows turned out loose enough.
  const tall = wide / per >= TWO_LINES && spread >= bodies + LABELS_BACK, under = tall ? LABELS_BACK : LABELS_LOW, slack = (spread - bodies - under) * 0.4

  const lots: Lot[] = [], boats: Boat[] = [], rows: { foot: number; head: number; under: number; gaps: readonly number[] }[] = []
  /** Boats lie at both ends of the row that is farthest away. Answers what they leave free of it. */
  const moor = (y: number, [first, second]: readonly number[]): readonly [number, number] => {
    const w1 = first === undefined ? 0 : boatW(first), w2 = second === undefined ? 0 : boatW(second)
    if (first !== undefined) boats.push({ x: margin, y: y - 2 * k, w: w1, pitch, crew: first })
    if (second !== undefined) boats.push({ x: W - margin - w2, y: y - 2 * k, w: w2, pitch, crew: second })
    return [margin + (w1 > 0 ? w1 + 16 : 0), W - margin - (w2 > 0 ? w2 + 16 : 0)]
  }
  const row = (y: number, u: number, name: Lot['row'], places: readonly { readonly w: number; readonly heavy: boolean }[], x0: number, x1: number, sky: number, into: Lot[]) => {
    const sum = places.reduce((a, p) => a + p.w, 0), gap = Math.max(0, x1 - x0 - sum) / Math.max(1, places.length), gaps = [x0 - 4]
    let x = x0
    for (const { w, heavy } of places) {
      const left = heavy ? candleW(u) * 1.36 : w / 2
      into.push({ row: name, x: x + gap / 2 + left, reach: w - left, foot: y, u, sky, tall: name === 'near' || (name === 'mid' && tall), w: heavy ? w : w + Math.min(gap, 40), heavy })
      x += w + gap
      gaps.push(x)
    }
    rows.push({ foot: y, head: y - (FACE_H + 8) * u, under: name === 'bank' ? LABELS_BANK : name === 'near' ? LABELS : under, gaps })
  }
  const bank: Lot[] = []
  if (bankN > 0) row(bankY, bankU, 'bank', Array.from({ length: bankN }, () => ({ w: pitchB, heavy: false })), margin, W - margin, foot, bank)

  if (many) for (const [i, crew] of crews.entries()) { const step = wide / crews.length, w = Math.min(boatW(crew), step - 6); boats.push({ x: margin + step * (i + 0.5) - w / 2, y: from + lake * (calm ? 0.84 : 0.72), w, pitch: (w - 34) / Math.ceil(crew / 2), crew }) }
  for (let r = 0; r < mids; r++) {
    const y = from + lake + spread * (r + 1) - under - slack, [x0, x1] = moor(y, r === 0 && !many ? crews : [])
    const wm = wide / per, free = Math.floor((x1 - x0) / wm), left = places - nearN - lots.length
    const count = r === mids - 1 ? Math.min(free, Math.max(1, left)) : Math.min(free, Math.ceil(left / (mids - r)))
    row(y, uM, 'mid', Array.from({ length: Math.max(0, count) }, () => ({ w: wm, heavy: false })), x0, x1, r === 0 ? from + lake : y - spread + under, lots)
  }
  // From left to right as their water comes down, so that streams do not cross.
  const front = needs.front.slice(0, needs.heavy + nearN).map((one, i) => ({ heavy: i < needs.heavy, x: from_(one) })).sort((a, b) => a.x - b.x), spare = Array.from({ length: Math.max(0, nearN + needs.heavy - front.length) }, () => ({ heavy: false }))
  const [x0, x1] = moor(near, mids === 0 && !many ? crews : [])
  row(near, uN, 'near', [...front, ...spare].map(({ heavy }) => ({ w: heavy ? heavyW(uN) : wl, heavy })), x0, x1, mids === 0 ? from + lake : top - slack, lots)
  const seats = boats.flatMap((b) => Array.from({ length: b.crew }, (_, i): Lot => {
    const rank = Math.ceil(b.crew / 2), back = i >= rank, j = i % rank, x = 15 + (j + (back ? 0.75 : 0.35)) * b.pitch, rail = 4 - 36 * (x / b.w - 0.5) ** 2
    return { row: 'boat', x: b.x + x, foot: b.y + (rail + (back ? -10 : 7)) * (b.pitch / 24), u: b.pitch / 41, sky: 0, tall: false, w: b.pitch, reach: b.pitch / 2, heavy: false }
  }))
  return { rows, lots, bank, boats, seats }
}
const heavyW = (u: number) => candleW(u) * 1.98 + heavyNumber(u) * 1.45 + 20
const rowH = (u: number, labels: number) => (FACE_H + FLAME_H) * u + SMOKE + labels

interface Spring {
  /** Deliveries to this person. Null for a group or unobserved traffic. */
  readonly n: number | null
  readonly x: number
}

/** The busiest personal stream sets the place. A group can stand near its
 * mountain when there is no known personal count to position the Keeper by. */
export function springsOf(flows: readonly SceneFlow[], peaks: readonly Peak[]): ReadonlyMap<string, Spring> {
  const at = new Map(peaks.map((p) => [p.flow.id, p.x])), best = new Map<string, Spring>()
  for (const flow of flows) for (const { end, delivered } of flow.receivers) {
    const x = at.get(flow.id)
    if (x === undefined || delivered === 0) continue
    const direct = directKeeper(end)
    for (const name of end.keepers) {
      const n = name === direct ? delivered : null
      const prior = best.get(name)
      if (!prior || (n !== null && (prior.n === null || n >= prior.n))) best.set(name, { n, x })
    }
  }
  return best
}

/** Prefer the requested row, then the place closest to the spring. */
export function nearestLot(places: readonly Pick<Lot, 'x' | 'row' | 'heavy'>[], x: number, row: Lot['row'] | null): number | null {
  let best: number | null = null, distance = Infinity, inRow = false
  for (const [i, lot] of places.entries()) {
    if (lot.heavy) continue
    const matches = row === null || lot.row === row
    const gap = Math.abs(lot.x - x)
    if (best === null || (matches && !inRow) || (matches === inRow && gap < distance)) {
      best = i
      distance = gap
      inRow = matches
    }
  }
  return best
}

export function shoreOf(keepers: readonly SceneKeeper[], springs: ReadonlyMap<string, Spring>, room: Room, unix: number, before: HeldShore | null): HeldShore {
  const { here, ended } = whoStays(keepers, before?.at.filter((n) => n !== null) ?? [], before?.ended ?? new Map(), unix)
  const present = new Set(here.map((p) => p.name)), known = new Map(keepers.map((one) => [one.name, one])), backlog = (name: string) => known.get(name)?.backlog ?? 0
  const heavyNow = new Set(before?.at.filter((name, i) => name !== null && before.shape.lots[i]?.heavy === true))
  const heavy = here.filter((p) => needsQueueSpace(p, heavyNow.has(p.name))).sort((a, b) => Number(heavyNow.has(b.name)) - Number(heavyNow.has(a.name)) || byWork(a, b)).slice(0, MOST_HEAVY).map((p) => p.name)
  const sleepers = keepers.filter((p) => !present.has(p.name)), watered = sleepers.filter((p) => springs.has(p.name)).sort((a, b) => (springs.get(b.name)?.n ?? 0) - (springs.get(a.name)?.n ?? 0) || a.name.localeCompare(b.name))

  const names = keepers.map((one) => one.name).sort().join('\n'), sleeping = keepers.length - here.length
  const lots = before?.shape.lots ?? [], heavyRoom = lots.filter((l) => l.heavy).length, wanted = heavy.length
  const fits = before !== null && wanted <= heavyRoom && here.length - wanted <= lots.length - heavyRoom && sleeping - Math.min(watered.length, before.shape.bank.length) <= before.shape.seats.length
  const keeps = before !== null && (fits || (before.names === names && unix - before.shapedAt < TIDY_EVERY_SEC))
  const middle = room.w / 2, xOf = (name: string) => springs.get(name)?.x ?? middle, dry = (one: SceneKeeper) => Number(!springs.has(one.name)), loaded = (one: SceneKeeper) => Number((one.backlog ?? 0) >= LOADED)
  const byWater = [...heavy].sort((a, b) => xOf(a) - xOf(b)), comers = () => here.filter((p) => !heavy.includes(p.name)).sort((a, b) => loaded(b) - loaded(a) || dry(a) - dry(b) || byWork(a, b))
  const shape = keeps && before !== null ? before.shape : shapeFor(room, {
    front: [...heavy.flatMap((name) => known.get(name) ?? []), ...comers()], heavy: heavy.length, bank: watered.length,
    aboard: sleeping === 0 ? 0 : Math.max(0, sleeping - Math.min(watered.length, Math.floor((room.w - 52 * room.k) / Math.max(60, 72 * room.k)) - SPARE)) + BERTHS,
  }, (one) => xOf(one.name))
  const same = before?.shape === shape ? before : null
  // A number finds no large place while the others keep theirs: then it stands small.
  if (same !== null) heavy.splice(heavyRoom)
  const nearest = (places: readonly Lot[], name: string, row: Lot['row'] | null) =>
    nearestLot(places, xOf(name), row)
  const heavyAt = shape.lots.flatMap((l, i) => l.heavy ? [i] : []), lightAt = shape.lots.flatMap((l, i) => l.heavy ? [] : [i]), pick = (at: readonly number[], from: readonly (string | null)[] | undefined) => at.map((i) => from?.[i] ?? null)
  const heavies = hold(pick(heavyAt, same?.at), heavy, (name) => byWater.indexOf(name)), lightLots = lightAt.flatMap((i) => shape.lots[i] ?? [])
  const fronts = lightLots.filter((l) => l.row === 'near').length, seated = new Set(same?.at ?? []), order = comers().sort((a, b) => Number(seated.has(b.name)) - Number(seated.has(a.name))).map((p) => p.name)
  const lights = hold(pick(lightAt, same?.at), order, (name) => nearest(lightLots, name, backlog(name) >= LOADED || (same === null && order.indexOf(name) < fronts) || fronts === lightLots.length ? 'near' : 'mid'))
  const at: (string | null)[] = shape.lots.map(() => null)
  for (const [i, place] of heavyAt.entries()) at[place] = heavies[i] ?? null
  for (const [i, place] of lightAt.entries()) at[place] = lights[i] ?? null
  // Who found no place on the shore, because there are too many, goes aboard with the flame lit.
  const ashore = new Set(at), standing = new Set(same?.bank ?? []), aboardNow = new Set(same?.aboard ?? [])
  const waiting = here.filter((p) => !ashore.has(p.name) && standing.has(p.name)), onBank = (same === null ? watered : [...waiting, ...watered].filter((p) => standing.has(p.name) || !aboardNow.has(p.name)).sort((a, b) => Number(standing.has(b.name)) - Number(standing.has(a.name)))).slice(0, shape.bank.length)
  const bank = hold(same?.bank ?? shape.bank.map(() => null), onBank.map((p) => p.name), (name) => nearest(shape.bank, name, null)).slice(0, shape.bank.length)
  const banked = new Set(bank)
  const aboard = hold(same?.aboard ?? shape.seats.map(() => null), keepers.map((p) => p.name).filter((name) => !ashore.has(name) && !banked.has(name))).slice(0, shape.seats.length)
  // Whoever is aboard is not put on the bank, so the boats can be full while the bank has room. Then everybody is given a new place.
  const boarded = new Set(aboard)
  if (before !== null && keepers.some(({ name }) => !ashore.has(name) && !banked.has(name) && !boarded.has(name))) return shoreOf(keepers, springs, room, unix, null)
  return { shape, at, bank, aboard, ended, names, shapedAt: same?.shapedAt ?? unix }
}

export function standsOf(shore: HeldShore, keepers: readonly SceneKeeper[]): readonly Stand[] {
  const known = new Map(keepers.map((k) => [k.name, k]))
  const from = (names: readonly (string | null)[], lots: readonly Lot[]) => names.flatMap((name, i): Stand[] => { const keeper = name === null ? undefined : known.get(name), lot = lots[i]; return keeper === undefined || lot === undefined ? [] : [{ keeper, lot }] })
  return [...from(shore.bank, shore.shape.bank), ...from(shore.aboard, shore.shape.seats), ...from(shore.at, shore.shape.lots)]
}
