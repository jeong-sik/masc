// The strokes of a drawing as lines and bends between points, for a toolkit
// that has no word for the shapes, the turns and the dashes of SVG.
import type { Area } from '../eyes/layout.ts'

/** What a point becomes: `[a, b, c, d, x, y]` as SVG writes it. */
export type Matrix = readonly [number, number, number, number, number, number]
export const STAYS: Matrix = [1, 0, 0, 1, 0, 0]
/** First the second one, then the first. */
export const by = ([a, b, c, d, x, y]: Matrix, [e, f, g, h, i, j]: Matrix): Matrix => [a * e + c * f, b * e + d * f, a * g + c * h, b * g + d * h, a * i + c * j + x, b * i + d * j + y]
export interface Point { readonly x: number; readonly y: number }
export const movedBy = ([a, b, c, d, x, y]: Matrix, at: Point): Point => ({ x: a * at.x + c * at.y + x, y: b * at.x + d * at.y + y })
/** How much larger things get, where that is the same to all sides. */
export const growsBy = ([a, b, c, d]: Matrix): number => Math.sqrt(Math.abs(a * d - b * c))

/** To a point, by way of the others. `M` begins, and `Z` goes back to where that was. */
export interface Step { readonly is: 'M' | 'L' | 'Q' | 'C' | 'Z'; readonly points: readonly Point[] }

const RADIANS = Math.PI / 180, NUMBER = /[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/iy, BETWEEN = /[\s,]*/y, LETTER = /[a-z]/iy
/** An arc from a point to another as bends, each of a quarter of the way around at most. */
function arc(from: Point, rx: number, ry: number, turn: number, large: boolean, sweep: boolean, to: Point): readonly Step[] {
  if (from.x === to.x && from.y === to.y) return []
  if (!rx || !ry) return [{ is: 'L', points: [to] }]
  const [sin, cos] = [Math.sin(turn * RADIANS), Math.cos(turn * RADIANS)], [dx, dy] = [(from.x - to.x) / 2, (from.y - to.y) / 2], x = cos * dx + sin * dy, y = cos * dy - sin * dx
  // Radii that do not reach are made to.
  const short = Math.max(1, Math.sqrt((x / rx) ** 2 + (y / ry) ** 2)), [a, b] = [Math.abs(rx) * short, Math.abs(ry) * short]
  const far = (large === sweep ? -1 : 1) * Math.sqrt(Math.max(0, (a * b) ** 2 / ((a * y) ** 2 + (b * x) ** 2) - 1)), cx = (far * a * y) / b, cy = (-far * b * x) / a
  const start = Math.atan2((y - cy) / b, (x - cx) / a), end = Math.atan2((-y - cy) / b, (-x - cx) / a), round = 2 * Math.PI
  const all = sweep ? (end - start + round) % round || round : -((start - end + round) % round || round), many = Math.max(1, Math.ceil(Math.abs(all) / (Math.PI / 2) - 1e-6)), each = all / many, reach = (4 / 3) * Math.tan(each / 4)
  const place: Matrix = [cos * a, sin * a, -sin * b, cos * b, cos * cx - sin * cy + (from.x + to.x) / 2, sin * cx + cos * cy + (from.y + to.y) / 2]
  return Array.from({ length: many }, (_, i) => {
    const [p, q] = [start + i * each, start + (i + 1) * each]
    return { is: 'C', points: [{ x: Math.cos(p) - reach * Math.sin(p), y: Math.sin(p) + reach * Math.cos(p) }, { x: Math.cos(q) + reach * Math.sin(q), y: Math.sin(q) - reach * Math.cos(q) }, { x: Math.cos(q), y: Math.sin(q) }].map((one, k) => (k === 2 && i === many - 1 ? to : movedBy(place, one))) }
  })
}

/** How many numbers each letter of a path takes. */
const TAKES: Readonly<Record<string, number>> = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, T: 2, A: 7, Z: 0 }
/** The steps of a path. One that is broken off somewhere has those before that, as in a browser. */
export function stepsOf(path: string): readonly Step[] {
  const steps: Step[] = []
  let at = 0, letter = '', here: Point = { x: 0, y: 0 }, begun = here, bend: Point | undefined, bent = ''
  const read = (what: RegExp): string | undefined => { what.lastIndex = at; const [found] = what.exec(path) ?? []; if (found !== undefined) at += found.length; return found }
  /** The flags of an arc need nothing between them. */
  const flag = (): number | undefined => { read(BETWEEN); const one = path[at]; if (one !== '0' && one !== '1') return undefined; at++; return Number(one) }
  const next = (): number | undefined => { read(BETWEEN); const one = read(NUMBER); return one === undefined ? undefined : Number(one) }
  for (let first = true; ; first = false) {
    read(BETWEEN)
    const own = read(LETTER)
    if (own === undefined && (first || at >= path.length || /z/i.test(letter))) return steps
    // More numbers go on as before, and after a beginning as lines.
    letter = own ?? (letter === 'M' ? 'L' : letter === 'm' ? 'l' : letter)
    const big = letter.toUpperCase(), takes = TAKES[big], all: number[] = []
    if (takes === undefined || (first && big !== 'M')) return steps
    for (let i = 0; i < takes; i++) { const one = big === 'A' && (i === 3 || i === 4) ? flag() : next(); if (one === undefined) return steps; all.push(one) }
    const from = letter === big ? { x: 0, y: 0 } : here, point = (i: number): Point => ({ x: from.x + all[i]!, y: from.y + all[i + 1]! }), before = here
    /** What bends a line that goes on smoothly. */
    const mirrored = (like: string): Point => (bend && like.includes(bent) ? { x: 2 * before.x - bend.x, y: 2 * before.y - bend.y } : before)
    const go = (is: Step['is'], ...points: readonly Point[]) => { steps.push({ is, points }); here = points.at(-1) ?? begun; bend = points.length > 1 ? points.at(-2) : undefined }
    switch (big) {
      case 'M': go('M', point(0)); begun = here; break
      case 'L': go('L', point(0)); break
      case 'H': go('L', { x: from.x + all[0]!, y: here.y }); break
      case 'V': go('L', { x: here.x, y: from.y + all[0]! }); break
      case 'C': go('C', point(0), point(2), point(4)); break
      case 'S': go('C', mirrored('CS'), point(0), point(2)); break
      case 'Q': go('Q', point(0), point(2)); break
      case 'T': go('Q', mirrored('QT'), point(0)); break
      case 'A': { const to = point(5); steps.push(...arc(here, all[0]!, all[1]!, all[2]!, all[3] === 1, all[4] === 1, to)); here = to; bend = undefined; break }
      case 'Z': go('Z'); break
    }
    bent = big
  }
}

export const movedSteps = (steps: readonly Step[], to: Matrix): readonly Step[] => steps.map(({ is, points }) => ({ is, points: points.map(point => movedBy(to, point)) }))
const said = (n: number): string => String(Math.round(n * 1000) / 1000 || 0)
export const writtenPath = (steps: readonly Step[]): string => steps.map(({ is, points }) => is + points.map(({ x, y }) => `${said(x)} ${said(y)}`).join(' ')).join('')

/** A point of a bend, so far on the way from 0 to 1. */
function onBend(all: readonly Point[], far: number): Point {
  let left = all
  while (left.length > 1) left = left.slice(1).map((to, i) => ({ x: left[i]!.x + (to.x - left[i]!.x) * far, y: left[i]!.y + (to.y - left[i]!.y) * far }))
  return left[0]!
}
/** So many short lines are a bend to every eye. */
const PIECES = 24
/** Every stroke as points with straight lines between them. */
function flat(steps: readonly Step[]): readonly (readonly Point[])[] {
  const all: Point[][] = []
  for (const { is, points } of steps) {
    const line = all.at(-1), here = line?.at(-1)
    if (is === 'M' || !line || !here) { all.push([...points]); continue }
    if (is === 'L') line.push(...points)
    else if (is === 'Z') { line.push(line[0]!); all.push([line[0]!]) }
    else line.push(...Array.from({ length: PIECES }, (_, i) => onBend([here, ...points], (i + 1) / PIECES)))
  }
  return all.filter(line => line.length > 1)
}
/** The room that the strokes take, without how wide they are. */
export function roomOf(steps: readonly Step[]): Area {
  let [left, top, right, bottom] = [Infinity, Infinity, -Infinity, -Infinity]
  // A path can have more points than a function takes arguments.
  for (const line of flat(steps)) for (const { x, y } of line) { left = Math.min(left, x); top = Math.min(top, y); right = Math.max(right, x); bottom = Math.max(bottom, y) }
  return left <= right ? { x: left, y: top, w: right - left, h: bottom - top } : { x: 0, y: 0, w: 0, h: 0 }
}
const longOf = (line: readonly Point[]): number => line.reduce((sum, to, i) => (i ? sum + Math.hypot(to.x - line[i - 1]!.x, to.y - line[i - 1]!.y) : 0), 0)
/** How long all of the strokes are together. */
export const lengthOf = (steps: readonly Step[]): number => flat(steps).reduce((sum, line) => sum + longOf(line), 0)
/** The pieces that are left of strokes that are dashed: so far drawn, so far not, and again. None where that would be more steps than `most`. */
export function dashedSteps(steps: readonly Step[], dashes: readonly number[], begins: number, most: number): readonly Step[] | undefined {
  const pattern = dashes.length % 2 ? [...dashes, ...dashes] : dashes, whole = pattern.reduce((a, b) => a + b, 0), made: Step[] = []
  if (!(whole > 0) || pattern.some(n => n < 0)) return steps
  for (const line of flat(steps)) {
    // So little of a dash can be left at either end of a line only because of how lengths are written and reckoned. It would be a dot, where ends are round.
    const long = longOf(line), hair = Number.isFinite(long) ? long / 1e4 : 0
    let i = 0, left = ((begins % whole) + whole) % whole, rest = long, isOn = false
    while (left > 0 && left >= pattern[i]!) { left -= pattern[i]!; i = (i + 1) % pattern.length }
    left = pattern[i]! - left
    if (left <= hair && pattern[i]! > hair) { i = (i + 1) % pattern.length; left = pattern[i]! }
    for (const [k, to] of line.entries()) {
      if (!k) continue
      let from = line[k - 1]!
      for (let far = Math.hypot(to.x - from.x, to.y - from.y); far > 0;) {
        const goes = Math.min(left, far), end = { x: from.x + ((to.x - from.x) * goes) / far, y: from.y + ((to.y - from.y) * goes) / far }
        const isSeen: boolean = i % 2 === 0 && (isOn || rest > hair)
        if (isSeen) { if (!isOn) made.push({ is: 'M', points: [from] }); made.push({ is: 'L', points: [end] }) }
        // Counted here, since the pattern begins anew on every stroke. It also ends a stroke without an end.
        if (made.length > most) return undefined
        isOn = isSeen
        from = end; far -= goes; left -= goes; rest -= goes
        if (left <= 0) { i = (i + 1) % pattern.length; left = pattern[i]!; isOn = false }
      }
    }
  }
  return made
}
