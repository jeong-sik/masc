// Light that comes and goes. A page that flashes more than three times within a
// second can bring on a seizure (WCAG 2.2 2.3.1, General & Red Flash). When it
// could is reckoned from what moves, and whether it does is counted in pictures
// of that second.
import type { A11yCheck, A11yWindow } from './a11y.ts'
import { luminance, RED_DELTA, redFlashSample, type RedSample } from './colour.ts'
import type { Move } from './eyes/opening.ts'
import type { Pixels } from './eyes/png.ts'

// WCAG 2.2, 2.3.1: General Flash and Red Flash thresholds.
export const WCAG_FLASH_RULE = 'WCAG 2.2 2.3.1'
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

/** A general flash is an opposing pair of luminance changes >= 0.1 where the darker state is < 0.8. */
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

/**
 * A WCAG 2.3.1 red flash is an opposing pair of transitions involving saturated
 * red (`R / (R + G + B) >= 0.8`) where `Δ(max(0, (R - G - B) * 320)) > 20`.
 */
function redFlashesIn(samples: readonly RedSample[]): number {
  let least = Infinity, leastSat = false, most = -Infinity, mostSat = false, up: boolean | undefined, changes = 0
  for (const { value, saturated } of samples) {
    if (value < least) { least = value; leastSat = saturated }
    else if (value === least) leastSat ||= saturated
    if (value > most) { most = value; mostSat = saturated }
    else if (value === most) mostSat ||= saturated
    if (up !== true && value - least > RED_DELTA && (saturated || leastSat)) {
      up = true; changes++; most = value; mostSat = saturated
    } else if (up !== false && most - value > RED_DELTA && (saturated || mostSat)) {
      up = false; changes++; least = value; leastSat = saturated
    }
  }
  return Math.floor(changes / 2)
}

export type FlashKind = 'general' | 'red' | 'both'

export interface Flash {
  /** Peak flash count (general or saturated red) within the observed 1s window. */
  readonly times: number
  /** General luminance flash count within the observed 1s window. */
  readonly generalTimes: number
  /** Saturated red flash count within the observed 1s window. */
  readonly redTimes: number
  /** Which WCAG 2.3.1 flash threshold was exceeded. */
  readonly kind: FlashKind
  /** In px², combined area exceeding >3/s within any 10-degree field. */
  readonly area: number
  /** In px², area exceeding >3 general flashes/s within any 10-degree field. */
  readonly generalArea: number
  /** In px², area exceeding >3 red flashes/s within any 10-degree field. */
  readonly redArea: number
  /** The points that flash too often (general or red), in px from the corner of the pictures. */
  readonly where: readonly { readonly x: number; readonly y: number }[]
  /** Rule version identifier. */
  readonly rule: string
  /** Applied WCAG 2.3.1 thresholds (flashes per second and safe area in px²). */
  readonly threshold: { readonly flashes: number; readonly area: number }
  /** Observed 1-second window in ms. */
  readonly window: A11yWindow
}

/** Largest count of flagged cells inside any 10-degree field (`WIDE x HIGH`). */
function maxFieldArea(flagged: readonly boolean[], width: number, height: number, cell: number): number {
  const before = new Uint32Array((width + 1) * (height + 1))
  const at = (x: number, y: number) => before[Math.min(y, height) * (width + 1) + Math.min(x, width)]!
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      before[(y + 1) * (width + 1) + x + 1] = Number(flagged[y * width + x]!) + at(x, y + 1) + at(x + 1, y) - at(x, y)
    }
  }
  const w = Math.ceil(WIDE / cell), h = Math.ceil(HIGH / cell)
  let most = 0
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      most = Math.max(most, at(x + w, y + h) - at(x, y + h) - at(x + w, y) + at(x, y))
    }
  }
  return most * cell * cell
}

/** Counts general and saturated red flashes in pictures of a 1-second window (`fromMs..fromMs+1000`). */
export function flashing(pictures: readonly Pixels[], cell: number, fromMs = 0): Flash | undefined {
  if (pictures.length < 2 || !Number.isFinite(cell) || cell <= 0 || !Number.isFinite(fromMs)) return undefined
  const first = pictures[0]!, { width, height } = first
  if (width <= 0 || height <= 0) return undefined
  if (pictures.some(p => p.width !== width || p.height !== height || p.channels < 3 || p.data.length < width * height * p.channels)) return undefined

  const knownLight = new Map<number, number>(), knownRed = new Map<number, RedSample>()
  const sampleAt = ({ data, channels }: Pixels, point: number): { readonly light: number; readonly red: RedSample } => {
    const at = point * channels, r = data[at]!, g = data[at + 1]!, b = data[at + 2]!
    const key = (r << 16) | (g << 8) | b
    let light = knownLight.get(key), red = knownRed.get(key)
    if (light === undefined || red === undefined) {
      const rgb = [r / 255, g / 255, b / 255] as const
      light = luminance(rgb)
      red = redFlashSample(rgb)
      knownLight.set(key, light)
      knownRed.set(key, red)
    }
    return { light, red }
  }

  const total = width * height
  const gTimes = new Array<number>(total), rTimes = new Array<number>(total)
  let maxGeneral = 0, maxRed = 0
  const lights = new Array<number>(pictures.length), reds = new Array<RedSample>(pictures.length)
  for (let point = 0; point < total; point++) {
    for (let i = 0; i < pictures.length; i++) {
      const s = sampleAt(pictures[i]!, point)
      lights[i] = s.light
      reds[i] = s.red
    }
    const g = flashesIn(lights), r = redFlashesIn(reds)
    gTimes[point] = g
    rTimes[point] = r
    if (g > maxGeneral) maxGeneral = g
    if (r > maxRed) maxRed = r
  }

  const often = Math.max(maxGeneral, maxRed)
  if (often <= FLASHES) return undefined

  const gFlags = gTimes.map(n => n > FLASHES)
  const rFlags = rTimes.map(n => n > FLASHES)
  const anyFlags = gFlags.map((g, i) => g || rFlags[i]!)
  const generalArea = maxGeneral > FLASHES ? maxFieldArea(gFlags, width, height, cell) : 0
  const redArea = maxRed > FLASHES ? maxFieldArea(rFlags, width, height, cell) : 0
  const area = maxGeneral > FLASHES && maxRed > FLASHES ? maxFieldArea(anyFlags, width, height, cell) : Math.max(generalArea, redArea)
  const kind: FlashKind = maxGeneral > FLASHES && maxRed > FLASHES ? 'both' : maxRed > FLASHES ? 'red' : 'general'
  const where = anyFlags.flatMap((hit, point) => (hit ? [{ x: ((point % width) + 0.5) * cell, y: (Math.floor(point / width) + 0.5) * cell }] : []))
  const window: A11yWindow = { from_ms: fromMs, to_ms: fromMs + A_SECOND }
  return {
    times: often, generalTimes: maxGeneral, redTimes: maxRed, kind,
    area, generalArea, redArea, where,
    rule: kind === 'red' ? `${WCAG_FLASH_RULE} (Red Flash)` : kind === 'both' ? `${WCAG_FLASH_RULE} (General & Red Flash)` : `${WCAG_FLASH_RULE} (General Flash)`,
    threshold: { flashes: FLASHES, area: SMALL },
    window,
  }
}

/** Structured WCAG 2.3.1 General & Red Flash evaluation. Unmeasurable inputs are never reported as pass. */
export function evaluateFlash(pictures: readonly Pixels[], cell: number, fromMs = 0, at?: string): A11yCheck {
  const place = at === undefined ? {} : { at }
  const window: A11yWindow = { from_ms: Number.isFinite(fromMs) ? fromMs : 0, to_ms: (Number.isFinite(fromMs) ? fromMs : 0) + A_SECOND }
  const first = pictures[0]
  if (
    pictures.length < 2
    || !first
    || first.width <= 0
    || first.height <= 0
    || !Number.isFinite(cell)
    || cell <= 0
    || !Number.isFinite(fromMs)
    || pictures.some(p => p.width !== first.width || p.height !== first.height || p.channels < 3 || p.data.length < first.width * first.height * p.channels)
  ) {
    return {
      id: 'flash',
      rule: WCAG_FLASH_RULE,
      status: 'unmeasurable',
      threshold: FLASHES,
      window,
      ...place,
      say: `flash check unmeasurable for window ${window.from_ms}..${window.to_ms}ms (${WCAG_FLASH_RULE})`,
    }
  }
  const flash = flashing(pictures, cell, fromMs)
  if (!flash) {
    return {
      id: 'flash',
      rule: WCAG_FLASH_RULE,
      status: 'pass',
      threshold: FLASHES,
      measured: 0,
      window,
      ...place,
      say: `no general or red flash above ${FLASHES}/s in ${window.from_ms}..${window.to_ms}ms (${WCAG_FLASH_RULE})`,
    }
  }
  const safe = flash.area <= SMALL
  return {
    id: flash.kind === 'red' ? 'flash.red' : 'flash',
    rule: flash.rule,
    status: safe ? 'pass' : 'fail',
    threshold: FLASHES,
    measured: flash.times,
    window: flash.window,
    ...place,
    say: `${flash.times} ${flash.kind === 'red' ? 'red' : flash.kind === 'both' ? 'general+red' : 'general'} flashes in ${flash.window.from_ms}..${flash.window.to_ms}ms over ${flash.area}px² (limit ${FLASHES}/s, safe area <= ${SMALL}px²) (${flash.rule})`,
  }
}
