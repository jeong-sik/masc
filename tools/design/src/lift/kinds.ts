// The points of a picture by kinds of colour: shades that are one colour to
// whoever looks at it are one kind.
import { BINS, binOf, tally } from '../eyes/palette.ts'
import type { Pixels } from '../eyes/png.ts'

export type Lab = readonly [number, number, number]
/** How far two colours are apart. Shades of one thing differ in lightness first, so hue and chroma count double. */
export const apart = (a: Lab, b: Lab): number => Math.hypot(a[0] - b[0], 2 * (a[1] - b[1]), 2 * (a[2] - b[2]))

const SHADES = 0.12
/** In the place of a kind: a point that lets its ground through, and one on the edge between two areas. All of sRGB has fewer than 200 kinds. */
export const NONE = 255
const EDGE = 254
/** Of a point that lets more than half of its ground through, that is what is seen. */
const HALF = 128
const byte = (v: number) => Math.round(v * 255)

export interface Kinds {
  /** The colour that each began with, which is its most frequent one. */
  readonly kinds: readonly Lab[]
  /** For every point of the picture the number of its kind. */
  readonly points: Uint8Array
}

export function kindsIn({ width, height, channels, data }: Pixels): Kinds {
  const all = width * height, isThere = (point: number) => channels === 3 || data[point * channels + 3]! >= HALF
  const there = new Uint8Array(all * 3)
  let end = 0
  for (let p = 0; p < all; p++) if (isThere(p)) for (let i = 0; i < 3; i++) there[end++] = data[p * channels + i]!

  const kinds: Lab[] = [], kindOf = new Uint8Array(BINS).fill(NONE)
  for (const { rgb: [r, g, b], lab } of tally({ width: end / 3, height: 1, channels: 3, data: there }).bins) {
    let kind = NONE, least = SHADES
    kinds.forEach((one, i) => { const far = apart(one, lab); if (far < least) { least = far; kind = i } })
    if (kind === NONE && kinds.length < EDGE) kind = kinds.push(lab) - 1
    // The mean of the colours in a bin is in that bin, too.
    kindOf[binOf(byte(r), byte(g), byte(b))] = kind
  }

  const points = new Uint8Array(all)
  for (let p = 0, at = 0; p < all; p++, at += channels) points[p] = isThere(p) ? kindOf[binOf(data[at]!, data[at + 1]!, data[at + 2]!)]! : NONE
  return { kinds, points }
}

interface Run { readonly kind: number; /** Its first and its last point. */ readonly from: number; to: number; long: number }
/** The runs of one kind in every row and in every column, without what was found to be an edge. `step` leads from one point to the next. */
function* lines(points: Uint8Array, width: number): Generator<{ readonly step: number; readonly runs: readonly Run[] }> {
  const height = points.length / width
  for (const [step, length, others] of [[1, width, height], [width, height, width]] as const) for (let line = 0; line < others; line++) {
    const runs: Run[] = []
    for (let i = 0, at = step === 1 ? line * width : line; i < length; i++, at += step) {
      const kind = points[at]!, last = runs.at(-1)
      if (last?.kind === kind) { last.to = at; last.long++ } else runs.push({ kind, from: at, to: at, long: 1 })
    }
    yield { step, runs: runs.filter(run => run.kind !== EDGE) }
  }
}

/** Points across an edge, at most. */
const THIN = 2
/** Takes out what is as thin as that and lies between two areas of other kinds, where `isEdge` holds. */
function thinned(points: Uint8Array, width: number, isEdge: (before: number, kind: number, after: number) => boolean): Uint8Array {
  const left = points.slice()
  for (const { step, runs } of lines(points, width)) runs.forEach(({ kind, from, to, long }, i) => {
    const before = runs[i - 1]?.kind, after = runs[i + 1]?.kind
    if (long <= THIN && before !== undefined && after !== undefined && before !== after && isEdge(before, kind, after)) for (let at = from; at <= to; at += step) left[at] = EDGE
  })
  return left
}
/**
 * The same points without the edges between areas. A soft edge has colours in between, and they go first. The thin strokes of a
 * letter then stand on one ground, and stay. What still lies between two others is the seam that sharpening leaves along an edge.
 */
export function withoutEdges({ kinds, points }: Kinds, width: number): Uint8Array {
  const isBetween = (before: number, kind: number, after: number) => {
    const a = kinds[before], is = kinds[kind], b = kinds[after]
    return a !== undefined && is !== undefined && b !== undefined && Math.max(apart(a, is), apart(is, b)) < apart(a, b)
  }
  return thinned(thinned(points, width, isBetween), width, () => true)
}

/** Tells of whatever stands between two pieces of the same ground, in a row or in a column: how long it is, and the point in its middle. */
export function marksIn(clear: Uint8Array, width: number, longest: number, tell: (ground: number, kind: number, long: number, middle: number) => void): void {
  for (const { step, runs } of lines(clear, width)) runs.forEach(({ kind, from, long }, i) => {
    const ground = runs[i - 1]?.kind
    if (ground !== undefined && ground === runs[i + 1]?.kind && ground !== kind && long <= longest) tell(ground, kind, long, from + (long >> 1) * step)
  })
}
