// Light that comes and goes. A page that flashes more than three times within a
// second can bring on a seizure (WCAG 2.3.1). When it could is reckoned from what
// moves, and whether it does is counted in pictures of that second.
import { luminance } from './colour.ts'
import type { Move } from './eyes/opening.ts'
import type { Pixels } from './eyes/png.ts'

// WCAG 2.2, 2.3.1 and "general flash and red flash thresholds". A red flash is not told apart here.
export const FLASHES = 3
const STEP = 0.1, DARK = 0.8
/** In px, a field of ten degrees as a usual screen shows it. A quarter of it may flash more often. */
const WIDE = 341, HIGH = 256
export const FIELD = `${WIDE}x${HIGH}px`, SMALL = Math.floor((WIDE * HIGH) / 4)

// No screen shows more rounds of anything in a second.
const A_SECOND = 1000, MOST_ROUNDS = 60
/** When it comes to each of its values, for one round and a second. After that all is as before. */
function stopsOf({ delay, duration, rounds, turns, stops, changes }: Move): number[] {
  const first = Math.max(0, Math.floor(-delay / duration)), last = Math.min(rounds ?? Infinity, first + Math.min(MOST_ROUNDS, Math.ceil(A_SECOND / duration)) + 1)
  const all = Array.from({ length: Math.max(0, Math.ceil(last - first)) }, (_, i) => first + i)
    .flatMap(round => stops.map(stop => delay + (round + (turns && round % 2 ? 1 - stop : stop)) * duration)).filter(ms => ms >= 0)
  // Between two rounds it jumps, unless one ends as the next one begins. A jump is two values at one instant.
  const jumps = !turns && (!changes.length || changes.some(({ values }) => values[0] !== values.at(-1)))
  return jumps ? all : [...new Set(all)]
}

/** A thing that changes often, and from when on it does so for a second. */
export interface Burst { readonly from: number; readonly what: Move }

/**
 * All that changes often enough for more flashes than there may be, each in the
 * second in which it does so most, and first what does it most. Things that never
 * end have one second for all of them, when the last has begun.
 */
export function bursts(moves: readonly Move[]): Burst[] {
  const found: (Burst & { readonly most: number; readonly isEndless: boolean })[] = []
  for (const all of Map.groupBy(moves.filter(m => m.when !== 'scroll' && m.duration > 0), m => m.at + m.part).values()) {
    const stops = all.flatMap(stopsOf).toSorted((a, b) => a - b), [what] = all
    let most = 2 * (FLASHES + 1), from: number | undefined
    for (let i = 0, end = 0; i < stops.length; i++) {
      while (end < stops.length && stops[end]! <= stops[i]! + A_SECOND) end++
      if (end - i > most) { most = end - i; from = stops[i] }
    }
    if (what && from !== undefined) found.push({ from, what, most, isEndless: all.every(m => m.rounds === null) })
  }
  const begun = found.reduce((late, { from, isEndless }) => (isEndless ? Math.max(late, from) : late), 0)
  return found.toSorted((a, b) => b.most - a.most).map(({ from, what, isEndless }) => ({ from: isEndless ? begun : from, what }))
}

/** A flash is a change of the light by a tenth of the lightest there is, and one back, where the darker side is dark enough. */
function flashesIn(lights: readonly number[]): number {
  let least = Infinity, most = -Infinity, up: boolean | undefined, changes = 0
  for (const light of lights) {
    least = Math.min(least, light)
    most = Math.max(most, light)
    if (up !== true && light - least >= STEP && least < DARK) { up = true; changes++; most = light }
    else if (up !== false && most - light >= STEP && light < DARK) { up = false; changes++; least = light }
  }
  return Math.floor(changes / 2)
}

export interface Flash {
  /** Within the second. */
  readonly times: number
  /** In px², of what flashes too often within one field of ten degrees. */
  readonly area: number
  /** The points that do, in px from the corner of the pictures. */
  readonly where: readonly { readonly x: number; readonly y: number }[]
}

/** Counts in the pictures of a second, each point of which stands for `cell` px in both directions. */
export function flashing(pictures: readonly Pixels[], cell: number): Flash | undefined {
  const { width, height } = pictures[0]!, known = new Map<number, number>()
  const light = ({ data, channels }: Pixels, point: number): number => {
    const at = point * channels, [r, g, b] = [data[at]!, data[at + 1]!, data[at + 2]!], key = (r << 16) | (g << 8) | b, is = known.get(key) ?? luminance([r / 255, g / 255, b / 255])
    known.set(key, is)
    return is
  }
  const times = Array.from({ length: width * height }, (_, point) => flashesIn(pictures.map(p => light(p, point)))), often = times.reduce((a, b) => Math.max(a, b), 0)
  if (often <= FLASHES) return undefined
  // How many of them lie above and to the left of each place. From four of these comes how many lie in a field.
  const before = new Uint32Array((width + 1) * (height + 1)), at = (x: number, y: number) => before[Math.min(y, height) * (width + 1) + Math.min(x, width)]!
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) before[(y + 1) * (width + 1) + x + 1] = Number(times[y * width + x]! > FLASHES) + at(x, y + 1) + at(x + 1, y) - at(x, y)
  const w = Math.ceil(WIDE / cell), h = Math.ceil(HIGH / cell)
  let most = 0
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) most = Math.max(most, at(x + w, y + h) - at(x, y + h) - at(x + w, y) + at(x, y))
  const where = times.flatMap((n, point) => (n > FLASHES ? [{ x: ((point % width) + 0.5) * cell, y: (Math.floor(point / width) + 0.5) * cell }] : []))
  return { times: often, area: most * cell * cell, where }
}
