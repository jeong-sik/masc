/** The crypt: small flows with those who sleep around them, everybody else, and the flows that rest. */

import type { SceneFlow } from '../scene'
import { tailStart } from '../kit/words'
import { homesOf } from './people'

export interface CryptSeat { readonly x: number; readonly y: number; readonly w: number; readonly sleeper: string | null }
/** `named` stands among the sleepers, with its name below. `listed` has its name beside it, `bead` has none. */
export interface CryptMoon { readonly flow: string; readonly x: number; readonly y: number; readonly w: number; readonly h: number; readonly as: 'named' | 'listed' | 'bead' }

export interface Crypt {
  readonly top: number
  readonly seats: readonly CryptSeat[]
  readonly moons: readonly CryptMoon[]
  /** Whether there is room for the names of the sleepers. */
  readonly names: boolean
  /** The size of a candle, as pixels for one unit of its portrait. */
  readonly k: number
}

const MOON_W = 58, NAMED_W = 50, FACE_W = 34, COUNT_W = 78, LIST_W = 112, LIST_H = 24, BEAD = 25
/** Places nobody has yet, so that who comes or falls asleep moves nobody. */
const SPARE = 2

export interface CryptWish {
  readonly flows: readonly SceneFlow[]
  /** In the order in which they stand beside their moon. */
  readonly sleepers: readonly string[]
  readonly width: number
  readonly bottom: number
  readonly s: number
}

/** The room a name takes in two lines of small letters. */
const nameWidth = (name: string): number => { const at = tailStart(name); return 7 + 6.2 * Math.max(at, 1.15 * (name.length - at)) }

export function cryptOf({ flows, sleepers, width, bottom, s }: CryptWish): Crypt | null {
  if (flows.length === 0 && sleepers.length === 0) return null
  const left = sleepers.length === 0 ? 16 : COUNT_W, right = width - 14, count = sleepers.length + SPARE
  const awake = flows.filter((f) => f.delivered !== 0), resting = flows.filter((f) => f.delivered === 0)
  const tall = Math.round(88 * Math.max(s, 0.94)), lines = Math.floor((tall - 10) / LIST_H)
  const listsFit = (n: number) => n <= lines * 2, drawerWidth = (n: number, listed: boolean) => n === 0 ? 0 : listed ? Math.ceil(n / lines) * LIST_W + 8 : Math.ceil(n / 3) * BEAD + 8

  // One row, each small moon before those it feeds. The names of the flows that rest go first, then those of the sleepers.
  for (const [least, listed] of [[NAMED_W, true], [NAMED_W, false], [FACE_W, true], [FACE_W, false]] as const) {
    const room = right - left - drawerWidth(resting.length, listed) - awake.length * MOON_W
    if ((listed && !listsFit(resting.length)) || room / count < least) continue
    const names = least === NAMED_W, top = bottom - tall, feet = top + (names ? tall * 0.54 : tall - 7)
    const wishes = sleepers.map((name) => names ? Math.max(44, nameWidth(name)) : FACE_W), asked = wishes.reduce((a, b) => a + b, 0) + SPARE * 44, extra = Math.max(0, Math.min(30, (room - asked) / count)), tight = Math.min(1, room / asked)
    const homes = homesOf(awake), seats: CryptSeat[] = [], moons: CryptMoon[] = [], seated = new Set<string>()
    let x = left
    const sit = (sleeper: string | null, wish: number) => { const w = wish * tight + extra; seats.push({ x: x + w / 2, y: feet, w, sleeper }); x += w }
    const row = sleepers.map((name, i) => ({ name, wish: wishes[i] ?? FACE_W }))
    for (const flow of awake) {
      moons.push({ flow: flow.id, x: x + MOON_W / 2, y: top + tall * 0.54 - 17, w: MOON_W, h: 34, as: 'named' })
      x += MOON_W
      for (const { name, wish } of row) if (homes.get(name) === flow) { seated.add(name); sit(name, wish) }
    }
    for (const { name, wish } of row) if (!seated.has(name)) sit(name, wish)
    for (let i = 0; i < SPARE; i++) sit(null, names ? 44 : FACE_W)
    return { top, seats, moons: [...moons, ...drawer(resting, right, top, tall, lines, listed)], names, k: names ? Math.min(43, tall * 0.52) : Math.min(room / count * 1.28, tall * 0.62) }
  }

  const all = [...awake, ...resting], room = right - left - drawerWidth(all.length, listsFit(all.length)), rows = [1, 2, 3, 4].find((n) => room / Math.ceil(count / n) >= (n === 1 ? 34 : n === 2 ? 30 : 25)) ?? 4
  const inRow = Math.ceil(count / rows), pitch = Math.min(room / inRow, 74), rowH = rows === 1 ? 68 * Math.max(s, 0.94) : Math.min(46, pitch * 1.45), high = Math.max(rows * rowH + 14, tall), top = bottom - high
  const step = (high - 8) / rows
  const seats = Array.from({ length: count }, (_, i): CryptSeat => ({ x: left + (i % inRow + 0.5) * pitch, y: top + (Math.floor(i / inRow) + 1) * step - 3, w: pitch, sleeper: sleepers[i] ?? null }))
  return { top, seats, moons: drawer(all, right, top, high, Math.floor((high - 10) / LIST_H), listsFit(all.length)), names: false, k: Math.min(pitch * 1.28, step * 0.92) }
}

/** The same crypt after flows went, and with `fresh` among those that rest. Null when they find no room beside the sleepers. */
export function redrawn(crypt: Crypt, there: ReadonlyMap<string, SceneFlow>, fresh: readonly SceneFlow[], { width, height }: { readonly width: number; readonly height: number }): Crypt | null {
  const kept = crypt.moons.filter((m) => there.has(m.flow)), named = kept.filter((m) => m.as === 'named'), beads = kept.some((m) => m.as === 'bead')
  const rest = [...kept.flatMap((m) => m.as === 'named' ? [] : there.get(m.flow) ?? []), ...fresh], edge = Math.max(0, ...crypt.seats.map((seat) => seat.x + seat.w / 2))
  const tall = height - crypt.top, lines = Math.floor((tall - 10) / LIST_H)
  for (const listed of beads || rest.length > lines * 2 ? [false] : [true, false]) {
    const moons = drawer(rest, width - 14, crypt.top, tall, lines, listed)
    if (moons.every((m) => m.x - 10 >= edge)) return { ...crypt, moons: [...named, ...moons] }
  }
  return null
}

function drawer(flows: readonly SceneFlow[], right: number, top: number, tall: number, lines: number, listed: boolean): CryptMoon[] {
  if (listed) {
    const columns = Math.ceil(flows.length / lines), rows = Math.ceil(flows.length / Math.max(1, columns))
    return flows.map((flow, i) => ({ flow: flow.id, x: right - (columns - Math.floor(i / rows)) * LIST_W + 10, y: top + tall / 2 + (i % rows - (rows - 1) / 2) * LIST_H + 2, w: LIST_W - 6, h: LIST_H, as: 'listed' }))
  }
  const columns = Math.ceil(flows.length / 3)
  return flows.map((flow, i) => ({ flow: flow.id, x: right - (columns - i % columns - 0.5) * BEAD, y: top + tall / 2 + (Math.floor(i / columns) - 1) * Math.min(BEAD, (tall - 8) / 3) + 2, w: BEAD, h: BEAD, as: 'bead' }))
}
