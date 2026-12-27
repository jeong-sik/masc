/**
 * Who stands where. Those who work, or whose work piles up, stand on the floor; the others sleep under the moon that
 * feeds them, or in the crypt.
 *
 * Places are made once and held. A Keeper that starts a turn takes a free place on the floor, and one that ends it goes
 * out where it stands. Everything is sorted again only when a flow comes that has to hang, when the stage has another size, or, at
 * most once in ten minutes, when too many on the floor sleep.
 */

import type { StageSize } from '../look'
import type { Measure } from '../kit/words'
import { randomOf } from '../kit/seeds'
import { byWork } from '../kit/places'
import type { FlowScene, SceneFlow, SceneKeeper } from '../scene'
import { busiestOf, vaultOf, type Vault } from './arches'
import { cryptOf, redrawn, type Crypt } from './crypt'
import { clamp, homesOf, isWide, needsFloor, reachesOf, runs, sum } from './people'

export interface Seat {
  readonly place: 'floor' | 'gallery' | 'crypt'
  readonly x: number
  readonly y: number
  readonly w: number
}

/** The heights of the hall, from the top. */
export interface Lines {
  readonly s: number
  /** Below the questions. */
  readonly band: number
  readonly moon: number
  /** The ledge the sleepers stand on, or null when nobody sleeps upstairs. */
  readonly gallery: number | null
  /** Where the flames have to end. */
  readonly ceiling: number
  /** The edge of the floor, from which the cloths hang. */
  readonly lip: number
  /** The longest cloth. */
  readonly drop: number
  /** The foot of the names. */
  readonly face: number
  readonly crypt: number
}

export interface Hall {
  readonly key: string
  readonly width: number
  readonly height: number
  readonly lines: Lines
  readonly vault: Vault
  readonly crypt: Crypt | null
  /** The floor first, then the gallery, then the crypt. Those of the floor get their places from `floorOf`. */
  readonly seats: readonly Seat[]
  readonly floor: number
  /** How many wide places the floor can hold. */
  readonly mostWide: number
  readonly sortedAt: number
}

export interface Held {
  readonly hall: Hall
  /** Who has the seat of the same number. */
  readonly at: readonly (string | null)[]
  /** Since when those on the floor do nothing. */
  readonly out: ReadonlyMap<string, number>
  readonly wide: ReadonlySet<string>
}

const SIDE = 16
const SPARE = 2
/** How strongly those nobody feeds are drawn to their family, beside the pixels of wax that draw the others. */
const KIN = 0.3
/** Two empty places side by side look like a gap. */
const HOLE = 1e6
/** So few Keepers all stand on the floor, whether they work or sleep. */
const FEW = 14
const TIDY_EVERY_SEC = 600
/** Who sleeps on the floor for this long gives the place to one who starts. */
const LINGER_SEC = 120

const WIDE_W = 150
/** In a lower hall the letters would hang over the gallery. There everybody who sleeps lies in the crypt. */
const HIGH_FOR_GALLERY = 660

const scaleOf = (height: number): number => clamp(0.74, height / 950, 1.25)
const bandOf = (s: number, asks: boolean): number => asks ? 8 + Math.max(124, 158 * s) : 6

function linesOf(size: Pick<StageSize, 'width' | 'height'>, asks: boolean, crypt: number, gallery: boolean): Lines {
  const s = scaleOf(size.height), names = Math.max(40, 48 * s), drop = 112 * s
  const face = crypt - 9 * s, lip = face - names - drop - 2, ledge = gallery ? lip - 270 * s : null
  return { s, band: bandOf(s, asks), moon: 0, gallery: ledge, ceiling: ledge === null ? 0 : ledge + 14 + Math.max(56, 68 * s), lip, drop, face, crypt }
}

/** `kept` is the floor as it stands, when only the vault above it is made anew. */
function sorted(scene: FlowScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, wide: ReadonlySet<string>, key: string, kept: readonly (string | null)[] | null, measure: Measure): Held {
  const { width, height } = size, { keepers } = scene, flows = scene.flows ?? [], asks = (scene.asks?.length ?? 0) > 0
  const usable = width - 2 * SIDE, homes = homesOf(flows), s = scaleOf(height)
  const standing = keepers.filter(needsFloor).sort(byWork)
  const mostWide = Math.floor(width / 330), least = clamp(56, width * 0.04, 72)
  const wides = Math.min(mostWide, standing.filter((k) => isWide(k, wide.has(k.name))).length)
  const cap = wides + Math.max(1, Math.floor((usable - wides * WIDE_W * clamp(0.8, width / 1670, 1.1)) / least))

  const everybody = keepers.length <= Math.min(cap, FEW)
  const fill = everybody ? keepers.length : clamp(standing.length, Math.round(cap * 0.5), cap)
  const others = keepers.filter((k) => !needsFloor(k)).sort((a, b) => sum((b.turns ?? []).map((n) => n ?? 0)) - sum((a.turns ?? []).map((n) => n ?? 0)) || a.name.localeCompare(b.name))
  const chosen = kept === null ? [...standing.slice(0, cap), ...others.slice(0, Math.max(0, fill - standing.length))] : keepers.filter((k) => kept.includes(k.name)), onFloor = new Set(chosen.map((k) => k.name))
  const spare = everybody ? 0 : Math.min(SPARE, cap - chosen.length)
  const sleepers = keepers.filter((k) => !onFloor.has(k.name)).map((k) => k.name)

  const busiest = busiestOf(flows)
  // One letter in a day is no sun: the busiest moon grows with what it brought.
  const r = Math.min(width * 0.084, height * (sleepers.length > 0 ? 0.14 : 0.17)) * clamp(0.62, (busiest / 400) ** 0.14, 1)
  const vault = vaultOf({ flows, onFloor, sleepers: new Set(height < HIGH_FOR_GALLERY ? [] : sleepers), left: SIDE - 8, right: width - SIDE + 8, r, seat: { from: 62 * clamp(0.8, width / 1670, 1.1), to: 44 } }, measure)
  const upstairs = new Set(vault.seats.map((seat) => seat.sleeper)), groupOf = new Map(keepers.map((k) => [k.name, k.group ?? '']))
  // In the crypt those a small moon feeds stand next to it, and the others after them.
  const fed = new Map(vault.below.flatMap((f) => reachesOf(f).filter(runs).map((r) => [r.keeper, r.n ?? 1] as const)))
  const crypt = cryptOf({
    flows: vault.below, width, bottom: height, s,
    sleepers: sleepers.filter((name) => !upstairs.has(name)).sort((a, b) => (fed.get(b) ?? 0) - (fed.get(a) ?? 0) || (groupOf.get(a) ?? '').localeCompare(groupOf.get(b) ?? '') || a.localeCompare(b)),
  }, measure)
  const lines = { ...linesOf(size, asks, crypt?.top ?? height - 2, vault.seats.length > 0), moon: vault.r }

  // Everybody would like to stand below the wax that comes to them.
  const wishes = new Map<string, { readonly x: number; readonly w: number }>()
  for (const { keeper, x, w } of vault.channels) if (w > (wishes.get(keeper)?.w ?? 0)) wishes.set(keeper, { x, w })
  const middle = new Map(vault.arches.flatMap((a) => a.flows.map((id) => [id, (a.x0 + a.x1) / 2] as const)))
  const guestOf = (k: SceneKeeper): Guest => {
    const fed = wishes.get(k.name)
    if (fed !== undefined) return { name: k.name, wish: fed.x, pull: fed.w }
    const mate = k.group === null ? undefined : chosen.find((other) => other.group === k.group && wishes.has(other.name))
    return { name: k.name, wish: middle.get(homes.get(k.name)?.id ?? '') ?? wishes.get(mate?.name ?? '')?.x ?? width * randomOf(k.name)(), pull: KIN }
  }
  const byName = new Map(keepers.map((k) => [k.name, k])), floor = kept ?? rowOf(chosen.map(guestOf), spare, { width, lines }, (row) => widesOf(row, byName, wide, mostWide))

  const seats: Seat[] = [
    ...floor.map((): Seat => ({ place: 'floor', x: 0, y: lines.lip, w: 0 })),
    ...vault.seats.map((seat): Seat => ({ place: 'gallery', x: seat.x, y: lines.gallery ?? 0, w: seat.w })),
    ...(crypt?.seats ?? []).map((seat): Seat => ({ place: 'crypt', x: seat.x, y: seat.y, w: seat.w })),
  ]
  return {
    hall: { key, width, height, lines, vault, crypt, seats, floor: floor.length, mostWide, sortedAt: unix },
    at: [...floor, ...vault.seats.map((seat) => seat.sleeper), ...(crypt?.seats ?? []).map((seat) => seat.sleeper)],
    out: new Map(), wide: widesOf(floor, byName, wide, mostWide),
  }
}

interface Guest { readonly name: string; /** Where it would like to stand. */ readonly wish: number; readonly pull: number }

/**
 * Who stands beside whom, so that wax falls straight down to its own candle and behind no other. Two change places as
 * long as that brings the wax nearer, and the empty places go where nobody minds.
 */
function rowOf(guests: readonly Guest[], spare: number, hall: { readonly width: number; readonly lines: Lines }, wideIn: (row: readonly (string | null)[]) => ReadonlySet<string>): (string | null)[] {
  const row: (Guest | null)[] = [...guests].sort((a, b) => a.wish - b.wish || a.name.localeCompare(b.name)), names = () => row.map((guest) => guest?.name ?? null)
  for (let i = 0; i < spare; i++) row.splice(Math.round((row.length + 1) * (i === 0 ? 0.36 : 0.68)), 0, null)
  const wide = wideIn(names()), isWideAt = (i: number) => wide.has(row[i]?.name ?? '')
  const places = () => floorOf({ ...hall, floor: row.length }, wide, names()).map((seat) => seat.x)
  let xs = places()
  const farOff = () => { let far = 0; for (let i = 0; i < row.length; i++) { const guest = row[i] ?? null; far += guest !== null ? guest.pull * ((xs[i] ?? 0) - guest.wish) ** 2 : row[i + 1] === null ? HOLE : 0 } return far }
  // The places move only when a wide one and a narrow one change.
  const swap = (i: number, j: number) => { const moves = isWideAt(i) !== isWideAt(j), a = row[i] ?? null; row[i] = row[j] ?? null; row[j] = a; if (moves) xs = places() }
  let least = farOff(), better = true
  for (let round = 0; better && round < 10; round++) {
    better = false
    for (let i = 0; i < row.length; i++) for (let j = i + 1; j < row.length; j++) {
      swap(i, j)
      const now = farOff()
      if (now < least - 1) { least = now; better = true } else swap(i, j)
    }
  }
  return names()
}

function widesOf(floor: readonly (string | null)[], known: ReadonlyMap<string, SceneKeeper>, was: ReadonlySet<string>, most: number): ReadonlySet<string> {
  const heavy = floor.flatMap((name) => { const k = known.get(name ?? ''); return k !== undefined && isWide(k, was.has(k.name)) ? [k] : [] })
  return new Set(heavy.sort((a, b) => Number(was.has(b.name)) - Number(was.has(a.name)) || byWork(a, b)).slice(0, most).map((k) => k.name))
}

/** A flow that comes without a delivery moves nobody, and none does that goes, but the one in the middle. Null when the hall has to be sorted again. */
function rehung({ hall }: Held, flows: readonly SceneFlow[], key: string): Hall | null {
  const { vault, crypt } = hall, there = new Map(flows.map((f) => [f.id, f])), upstairs = vault.moons.map((m) => m.flow)
  if (crypt === null || vault.below.length === 0 || !there.has(vault.main ?? '')) return null
  const known = new Set([...upstairs, ...vault.below.map((f) => f.id)]), fresh = flows.filter((f) => !known.has(f.id))
  if (fresh.some((f) => f.delivered !== 0)) return null
  const next = redrawn(crypt, there, fresh, hall)
  if (next === null) return null
  const arches = vault.arches.map((a) => { const left = a.flows.filter((id) => there.has(id)); return { ...a, flows: left, title: left.length > 1 ? a.title : null } })
  return { ...hall, key, crypt: next, vault: { ...vault, arches, moons: vault.moons.filter((m) => there.has(m.flow)), channels: vault.channels.filter((c) => there.has(c.flow)), below: [...vault.below.filter((f) => there.has(f.id)), ...fresh] } }
}

/** `before` is the last answer. `steady` says that a hand holds something: nobody is sorted now. */
export function hallOf(scene: FlowScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, before: Held | null, measure: Measure, steady = false): Held {
  const key = JSON.stringify([size.width, size.height, (scene.flows ?? []).map((f) => f.id).sort()])
  const again = () => sorted(scene, size, unix, before?.wide ?? new Set(), key, null, measure)
  if (before === null || before.hall.width !== size.width || before.hall.height !== size.height) return again()
  // A flow that comes or goes moves the arches, and not those who work below them. The first flows find a hall without wax.
  const same = before.hall.key === key ? before.hall : rehung(before, scene.flows ?? [], key)
  const held = same !== null ? { ...before, hall: same } : before.hall.vault.main === null ? again() : { ...sorted(scene, size, unix, before.wide, key, before.at.slice(0, before.hall.floor), measure), out: before.out }

  const { lines } = held.hall, hall = { ...held.hall, lines: { ...lines, band: bandOf(lines.s, (scene.asks?.length ?? 0) > 0) } }, known = new Map(scene.keepers.map((k) => [k.name, k]))
  const at = held.at.map((name) => name !== null && known.has(name) ? name : null), out = new Map<string, number>()
  for (const name of at.slice(0, hall.floor)) { const k = known.get(name ?? ''); if (k !== undefined && !needsFloor(k)) out.set(k.name, held.out.get(k.name) ?? unix) }
  const has = new Map(at.flatMap((name, i) => name === null ? [] : [[name, i] as const]))
  const xs = floorOf(hall, held.wide, at).map((seat) => seat.x)
  const nearest = (from: number, may: (i: number) => boolean): number | null => {
    let best: number | null = null
    for (let i = 0; i < hall.floor; i++) if (may(i) && (best === null || Math.abs((xs[i] ?? 0) - from) < Math.abs((xs[best] ?? 0) - from))) best = i
    return best
  }
  for (const k of scene.keepers) {
    const seat = has.get(k.name)
    if (!needsFloor(k) || (seat !== undefined && seat < hall.floor)) continue
    const from = seat === undefined ? hall.width / 2 : hall.seats[seat]?.x ?? 0
    const asleep = (i: number) => { const since = out.get(at[i] ?? ''); return since !== undefined && unix - since >= LINGER_SEC }
    const place = nearest(from, (i) => at[i] === null) ?? nearest(from, asleep)
    if (place === null) continue
    // They change places, so that nobody else has to move.
    const sleeper = at[place] ?? null
    at[place] = k.name
    if (seat !== undefined) at[seat] = sleeper
    if (sleeper !== null) out.delete(sleeper)
    has.set(k.name, place)
  }
  const seated = new Set(at)
  for (const k of scene.keepers) {
    if (seated.has(k.name)) continue
    const free = at.lastIndexOf(null)
    if (free < 0) return again()
    at[free] = k.name
  }
  const asleep = out.size, longAgo = unix - hall.sortedAt >= TIDY_EVERY_SEC
  const strays = scene.keepers.filter((k) => needsFloor(k) && (at.indexOf(k.name) >= hall.floor)).length
  if (longAgo && !steady && (hall.vault.arches.some((a) => a.flows.length === 0) || (scene.keepers.length > hall.floor && (asleep * 3 > hall.floor || (strays > 0 && asleep > 0))))) return again()
  return { hall, at, out, wide: widesOf(at.slice(0, hall.floor), known, held.wide, hall.mostWide) }
}

/** The places on the floor: wide ones for those with much waiting, and an even share of the rest for the others. */
export function floorOf(hall: { readonly width: number; readonly floor: number; readonly lines: Lines }, wide: ReadonlySet<string>, at: readonly (string | null)[]): readonly Seat[] {
  const usable = hall.width - 2 * SIDE, isBig = (i: number) => wide.has(at[i] ?? ''), count = hall.floor
  const bigs = Array.from({ length: count }, (_, i) => i).filter(isBig).length, rest = count - bigs
  const most = Math.max(112, Math.min(290, 1500 / Math.max(1, count))), least = usable * 0.034
  const big = Math.min(rest === 0 ? usable / Math.max(1, bigs) : (usable - rest * least) / Math.max(1, bigs), Math.max(WIDE_W * clamp(0.8, hall.width / 1670, 1.1), Math.min(most * 1.25, 340)))
  const small = rest === 0 ? 0 : Math.min(most, (usable - bigs * big) / rest)
  let x = (hall.width - bigs * big - rest * small) / 2
  return Array.from({ length: count }, (_, i): Seat => { const w = isBig(i) ? big : small; x += w; return { place: 'floor', x: x - w / 2, y: hall.lines.lip, w } })
}
