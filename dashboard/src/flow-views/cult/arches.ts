/**
 * The vault: which flows hang in it as moons, which of them share an arch, and who sleeps under them.
 *
 * An arch is a district. The heaviest stands in the middle. What does not fit goes down to the crypt.
 */

import { onlySource, type SceneFlow } from '../scene'
import { carriedBy, mostCarried } from '../kit/garland'
import type { Measure } from '../kit/words'
import { roomForName } from './fonts'
import { clamp, homesOf, reachesOf, runs, sum, type Reach } from './people'

/** A moon at least this large has horns, and a ring that shows the day. */
export const HORNED = 38
/** Air around and between moons and places. */
const AIR = 8
const MOST_MOONS = 12
/** A flow below this share of the busiest one hangs in the vault only when it feeds somebody on the floor. */
const LEAST_SHARE = 0.02
const LEAST_R = 14
/** The moons of a day on which nothing came: all alike, dark and horned. */
export const NEW_MOON = 29

export interface MoonPlace { readonly flow: string; readonly x: number; readonly room: number }
/** A way for wax through the row of sleepers, down to somebody on the floor. */
export interface Channel { readonly flow: string; readonly keeper: string; readonly x: number; /** How much wax. */ readonly w: number }
export interface GallerySeat { readonly x: number; readonly w: number; readonly sleeper: string }
export interface Arch {
  readonly flows: readonly string[]
  readonly title: string | null
  readonly x0: number
  readonly x1: number
  /** Whether anybody can sleep under it. Without them it stands on the floor. */
  readonly seated: boolean
}
export interface Vault {
  /** The flow that hangs in the middle. */
  readonly main: string | null
  /** The radius of the busiest moon. */
  readonly r: number
  readonly arches: readonly Arch[]
  readonly moons: readonly MoonPlace[]
  readonly channels: readonly Channel[]
  readonly seats: readonly GallerySeat[]
  /** The flows that found no room. */
  readonly below: readonly SceneFlow[]
}

/** What came through the busiest of them, as far as it could be read: at least 1, or 0 when it is known that nothing came
 * through any. */
export const busiestOf = (flows: readonly SceneFlow[]): number => flows.every((f) => f.delivered === 0) ? 0 : mostCarried(flows)

/** Area is deliveries, as many as could be read. A flow of which nothing could be read is a small moon. */
export function radiusOf(flow: Pick<SceneFlow, 'delivered' | 'receivers'>, r: number, busiest: number): number {
  if (busiest === 0) return NEW_MOON
  const carried = carriedBy(flow)
  return Math.max(flow.delivered === 0 ? LEAST_R + 6 : LEAST_R, flow.delivered === null && carried === 0 ? r * 0.2 : r * Math.sqrt(carried / busiest))
}

/** The width of a run of wax. */
export const wide = (n: number | null, r: number, busiest: number): number => Math.max(4.5, n === null ? 5 : n === 0 ? 0 : 0.88 * r * (n / busiest) ** 0.6)

interface District { readonly flows: SceneFlow[]; readonly title: string | null }

/** Flows of one source stand together, and so does a flow with the one most of its deliveries share their home with. */
export function districtsOf(flows: readonly SceneFlow[]): District[] {
  const homes = homesOf(flows), districts: (District & { readonly source: string | null })[] = []
  for (const flow of flows) {
    const source = onlySource(flow), reaches = reachesOf(flow), all = sum(reaches.map((r) => r.n ?? 0))
    const joins = districts.find((d) => (source !== undefined && d.source === source.key)
      || (all > 0 && sum(reaches.filter((r) => d.flows.some((f) => f === homes.get(r.keeper))).map((r) => r.n ?? 0)) * 2 > all))
    if (joins === undefined) districts.push({ flows: [flow], source: source?.key ?? null, title: source === undefined || source.kind === 'keeper' ? null : source.title })
    else joins.flows.push(flow)
  }
  return districts
}

interface Item { readonly w: number; readonly n: number; readonly sleeper: string | null; readonly channel: Reach | null }

/** The most in the middle, the least outside: wax that spreads out of one moon does not cross itself. */
function centred(items: readonly Item[]): Item[] {
  const row: Item[] = []
  for (const [i, item] of [...items].sort((a, b) => b.n - a.n).entries()) { if (i % 2 === 0) row.push(item); else row.unshift(item) }
  return row
}

export interface VaultWish {
  readonly flows: readonly SceneFlow[]
  readonly onFloor: ReadonlySet<string>
  /** Who may sleep upstairs. */
  readonly sleepers: ReadonlySet<string>
  readonly left: number
  readonly right: number
  readonly r: number
  /** The width of a sleeper, from what it would like to what it can bear. */
  readonly seat: { readonly from: number; readonly to: number }
}

export function vaultOf({ flows, onFloor, sleepers, left, right, r: most, seat }: VaultWish, measure: Measure): Vault {
  // The busiest comes first and always hangs, so those that hang are measured by the same flow as all of them.
  const busiest = busiestOf(flows), known = [...flows].sort((a, b) => carriedBy(b) - carriedBy(a)), brought = known.filter((f) => f.delivered !== 0)
  const feedsFloor = (f: SceneFlow) => reachesOf(f).some((r) => runs(r) && onFloor.has(r.keeper))
  let up = brought.filter((f) => (f.delivered ?? busiest) >= busiest * LEAST_SHARE || feedsFloor(f)).slice(0, MOST_MOONS)
  // On a quiet day the others hang there too, dark, and nothing is left to look for elsewhere.
  if (brought.length <= 3 && flows.length <= MOST_MOONS + 6) up = known
  let r = most
  const room = right - left

  // Reuse the measurements across the different layouts considered below.
  const widths = new Map([...sleepers].map(name => [name, roomForName(name, 'gallery', measure)]))
  for (let pitch = seat.from, fewer = 0, tries = 0; ; tries++) {
    const roomFor = (name: string) => clamp(seat.to, widths.get(name) ?? seat.to, Math.max(seat.to, pitch))
    const homes = homesOf(up)
    const wants = districtsOf(up).map((district) => {
      const people = new Set<string>(), byFlow = new Map<SceneFlow, Item[]>(district.flows.map((f) => [f, []]))
      for (const flow of district.flows) for (const reach of reachesOf(flow)) {
        const home = homes.get(reach.keeper)
        if (onFloor.has(reach.keeper)) { if (runs(reach) && home !== undefined && district.flows.includes(home)) byFlow.get(flow)?.push({ w: wide(reach.n, r, busiest) + 12, n: reach.n ?? 0, sleeper: null, channel: reach }) }
        else if (sleepers.has(reach.keeper) && home === flow && !people.has(reach.keeper)) { people.add(reach.keeper); byFlow.get(flow)?.push({ w: Math.max(roomFor(reach.keeper), wide(reach.n, r, busiest) + 6), n: reach.n ?? 0, sleeper: reach.keeper, channel: null }) }
      }
      for (const name of sleepers) {
        const home = homes.get(name)
        if (home !== undefined && district.flows.includes(home) && !people.has(name)) { people.add(name); byFlow.get(home)?.push({ w: roomFor(name), n: 0, sleeper: name, channel: null }) }
      }
      const moonWidths = district.flows.map((f) => { const own = radiusOf(f, r, busiest); return own >= HORNED ? own * 2.44 : Math.max(2 * own + 16, 58) })
      return { ...district, moonWidths, byFlow, seated: people.size > 0 }
    })
    // The fullest arches send their least fed sleepers down first.
    for (let i = 0; i < fewer; i++) {
      const fullest = wants.reduce<(typeof wants)[number] | null>((best, w) => { const n = seatCount(w.byFlow); return n > 0 && (best === null || n > seatCount(best.byFlow)) ? w : best }, null)
      const items = fullest === null ? [] : [...fullest.byFlow.values()].flat().filter((item) => item.sleeper !== null), least = items.reduce<Item | null>((a, b) => a === null || b.n <= a.n ? b : a, null)
      if (fullest === null || least === null) break
      for (const [flow, list] of fullest.byFlow) fullest.byFlow.set(flow, list.filter((item) => item !== least))
    }
    const arches = wants.map((w) => {
      const seated = seatCount(w.byFlow) > 0, seatsW = seated ? sum([...w.byFlow.values()].flat().map((i) => i.w)) : 0, moonsW = sum(w.moonWidths)
      return { ...w, seated, seatsW, moonsW, w: Math.max(seatsW, moonsW) + AIR }
    })
    const width = sum(arches.map((a) => a.w))
    if (width > room && tries < 400) {
      const seats = sum(arches.map((a) => seatCount(a.byFlow)))
      if (pitch > seat.to + 6) pitch -= 2
      else if (r > most * 0.88) r *= 0.97
      else if (pitch > seat.to) pitch -= 2
      else if (r > most * 0.72) r *= 0.96
      else if (seats > arches.length * 3) fewer++
      else if (up.length > 1) up = up.slice(0, -1)
      else fewer++
      continue
    }
    return built(arches, { left, room: Math.max(room, width), width, r, flows, up })
  }
}

const seatCount = (byFlow: ReadonlyMap<SceneFlow, readonly Item[]>): number => sum([...byFlow.values()].map((items) => items.filter((i) => i.sleeper !== null).length))

interface Sized { readonly flows: readonly SceneFlow[]; readonly title: string | null; readonly byFlow: ReadonlyMap<SceneFlow, readonly Item[]>; readonly moonWidths: readonly number[]; readonly moonsW: number; readonly seatsW: number; readonly w: number; readonly seated: boolean }

function built(sized: readonly Sized[], { left, room, width, r, flows, up }: { left: number; room: number; width: number; r: number; flows: readonly SceneFlow[]; up: readonly SceneFlow[] }): Vault {
  // The heaviest hangs in the middle, and the others go to the side that has less.
  const [main, ...others] = sized, before: Sized[] = [], after: Sized[] = [], widthOf = (list: readonly Sized[]) => sum(list.map((a) => a.w))
  for (const arch of others) { if (widthOf(before) <= widthOf(after)) before.unshift(arch); else after.push(arch) }
  const spare = room - width, order = main === undefined ? [] : [...before, main, ...after], own = main === undefined ? 0 : Math.min(spare, main.w * 0.12)
  const moreLeft = main === undefined ? 0 : clamp(0, (room - main.w - own) / 2 - widthOf(before), spare - own)
  const airOf = (arch: Sized) => arch === main ? own : Math.min(arch.w * 0.6 + 40, before.includes(arch) ? moreLeft / before.length : (spare - own - moreLeft) / after.length)
  const arches: Arch[] = [], moons: MoonPlace[] = [], channels: Channel[] = [], seats: GallerySeat[] = []
  let x = left + moreLeft - sum(before.map(airOf))
  for (const arch of order) {
    const x0 = x, w = arch.w + airOf(arch)
    x += w
    // The first is the heaviest. It hangs in the middle, and the small ones left and right of it.
    const hung: { readonly flow: SceneFlow; readonly w: number }[] = []
    const side = new Map<string, boolean>()
    for (const [i, flow] of arch.flows.entries()) {
      // Two that feed the same Keeper hang on the same side, so that their wax does not cross the others'.
      const item = { flow, w: arch.moonWidths[i] ?? 0 }, feeds = reachesOf(flow).reduce<Reach | null>((best, r) => best === null || (r.n ?? 0) > (best.n ?? 0) ? r : best, null)?.keeper ?? '', left = i > 0 && (side.get(feeds) ?? i % 2 === 1)
      if (left) hung.unshift(item); else hung.push(item)
      if (i > 0) side.set(feeds, left)
    }
    const air = Math.min(46, (w - arch.moonsW) / (hung.length + 1))
    let mx = x0 + (w - arch.moonsW - air * (hung.length - 1)) / 2
    for (const { flow, w: own } of hung) { moons.push({ flow: flow.id, x: mx + own / 2, room: own + Math.min(air, 40) }); mx += own + air }
    const items = hung.flatMap(({ flow }) => centred(arch.byFlow.get(flow) ?? [])), spread = arch.seated ? Math.min(26, (w - AIR - arch.seatsW) / items.length) : 0
    let sx = x0 + (w - arch.seatsW - spread * items.length) / 2
    for (const item of items) {
      const middle = sx + (item.w + spread) / 2
      if (arch.seated) sx += item.w + spread
      if (item.channel !== null) channels.push({ flow: item.channel.flow.id, keeper: item.channel.keeper, x: arch.seated ? middle : (moons.find((m) => m.flow === item.channel?.flow.id)?.x ?? middle), w: item.w })
      else if (item.sleeper !== null) seats.push({ x: middle, w: item.w + spread, sleeper: item.sleeper })
    }
    arches.push({ flows: arch.flows.map((f) => f.id), title: arch.flows.length > 1 ? arch.title : null, x0: x0 + AIR / 2, x1: x - AIR / 2, seated: arch.seated })
  }
  const hanging = new Set(up.map((f) => f.id))
  return { main: main?.flows[0]?.id ?? null, r, arches, moons, channels, seats, below: flows.filter((f) => !hanging.has(f.id)) }
}
