// The points of a picture by kinds of colour. Shades that are one colour to
// whoever looks at it are one kind. A colour that somebody painted an area with
// is one by itself too, so that a card is not taken for the page that it lies on.
import { type Rgb, toOklab } from '../colour.ts'
import { BINS, binOf, tally } from '../eyes/palette.ts'
import type { Pixels } from '../eyes/png.ts'

export type Lab = readonly [number, number, number]
/** How far two colours are apart. Shades of one thing differ in lightness first, so hue and chroma count double. */
export const apart = (a: Lab, b: Lab): number => Math.hypot(a[0] - b[0], 2 * (a[1] - b[1]), 2 * (a[2] - b[2]))

const SHADES = 0.12
/** What looks like a painted colour. */
const ALIKE = 0.035
/** The least share of a picture that a painted colour has, which is that of a button on a page, and how many of them are looked at. */
const PAINTED = 0.002, MOST = 50
/** In narrower pieces a colour is one of those that make a grain. */
const WIDE = 4
/** Nearer than this to each other are the steps of a gradient, and what a loss of quality makes of one colour. */
const BESIDE = 0.01
/** In the place of a kind: a point that lets its ground through, and one on the edge between two areas. All of sRGB has fewer than 200 kinds of shades, so that with the painted ones the numbers below these are enough. */
export const NONE = 255
const EDGE = 254
/** Of a point that lets more than half of its ground through, that is what is seen. */
const HALF = 128
const byte = (v: number) => Math.round(v * 255)

export interface Kinds {
  /** The colours that are painted, and after them the one that each kind of shades began with, which is its most frequent. */
  readonly kinds: readonly Lab[]
  readonly painted: readonly Rgb[]
  /** For every point of the picture the number of its kind of shades. */
  readonly shades: Uint8Array
  /** The same, with the number of a painted colour wherever a point looks like it. */
  readonly areas: Uint8Array
}

/** A colour in one number, which is never 0. */
const bitsOf = (r: number, g: number, b: number) => 1 << 24 | r << 16 | g << 8 | b
const rgbOf = (bits: number): Rgb => [(bits >> 16 & 255) / 255, (bits >> 8 & 255) / 255, (bits & 255) / 255]

/** The colours that whole areas have to the last bit, the widest first. The steps of a gradient are such areas too, but each has others beside it that are nearly as wide. */
function paintedIn(bits: Uint32Array, width: number): readonly number[] {
  const counts = new Map<number, number>(), height = bits.length / width
  // Of every row the pieces whose points have the same colour on all four sides.
  for (let y = 1; y < height - 1; y++) for (let x = 1, p = y * width + 1, long = 0; x < width; x++, p++) {
    const is = bits[p]!
    if (x < width - 1 && is === bits[p - 1] && is === bits[p + 1] && is === bits[p - width] && is === bits[p + width]) { long++; continue }
    if (long >= WIDE) counts.set(bits[p - 1]!, (counts.get(bits[p - 1]!) ?? 0) + long)
    long = 0
  }
  counts.delete(0)
  const least = bits.length * PAINTED, wide = [...counts].filter(([, n]) => n * 2 >= least).map(([is, n]) => ({ is, n, lab: toOklab(rgbOf(is)) }))
  return wide.filter(one => one.n >= least && wide.every(other => other === one || other.n * 2 <= one.n || apart(other.lab, one.lab) >= BESIDE)).sort((a, b) => b.n - a.n).slice(0, MOST).map(one => one.is)
}

/** Which of these is the nearest, and nearer than this. */
function nearest(all: readonly Lab[], to: Lab, within: number): number | undefined {
  let found: number | undefined, least = within
  all.forEach((one, i) => { const far = apart(one, to); if (far < least) { least = far; found = i } })
  return found
}

export function kindsIn({ width, height, channels, data }: Pixels): Kinds {
  const all = width * height, there = new Uint8Array(all * 3), bits = new Uint32Array(all)
  let end = 0
  for (let p = 0, at = 0; p < all; p++, at += channels) if (channels === 3 || data[at + 3]! >= HALF) {
    bits[p] = bitsOf(data[at]!, data[at + 1]!, data[at + 2]!)
    for (let i = 0; i < 3; i++) there[end++] = data[at + i]!
  }

  const own = paintedIn(bits, width), painted = own.map(rgbOf), flat = painted.map(toOklab), first: Lab[] = []
  const shadeOf = new Uint8Array(BINS).fill(NONE), areaOf = shadeOf.slice()
  for (const { rgb: [r, g, b], lab } of tally({ width: end / 3, height: 1, channels: 3, data: there }).bins) {
    // The mean of the colours in a bin is in that bin, too.
    const bin = binOf(byte(r), byte(g), byte(b)), shade = nearest(first, lab, flat.length + first.length < EDGE ? SHADES : Infinity) ?? first.push(lab) - 1
    shadeOf[bin] = flat.length + shade
    areaOf[bin] = nearest(flat, lab, ALIKE) ?? shadeOf[bin]!
  }

  const shades = new Uint8Array(all).fill(NONE), areas = shades.slice(), paintedAs = new Map(own.map((is, kind) => [is, kind]))
  for (let p = 0, at = 0; p < all; p++, at += channels) if (bits[p]) {
    const bin = binOf(data[at]!, data[at + 1]!, data[at + 2]!)
    shades[p] = shadeOf[bin]!
    // A white card on a page that is nearly white can be in one bin with it.
    areas[p] = paintedAs.get(bits[p]!) ?? areaOf[bin]!
  }
  return { kinds: [...flat, ...first], painted, shades, areas }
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
export function withoutEdges({ kinds, shades }: Kinds, width: number): Uint8Array {
  const isBetween = (before: number, kind: number, after: number) => {
    const a = kinds[before], is = kinds[kind], b = kinds[after]
    return a !== undefined && is !== undefined && b !== undefined && Math.max(apart(a, is), apart(is, b)) < apart(a, b)
  }
  return thinned(thinned(shades, width, isBetween), width, () => true)
}

/** What stands between two pieces of the same shade, in a row or in a column: how long it is, and the point in its middle. */
export interface Mark { readonly kind: number; readonly between: number; /** The area that these pieces are of. */ readonly on: number; readonly long: number; readonly middle: number }

export function* marksIn(clear: Uint8Array, { areas, painted }: Kinds, width: number, longest: number): Generator<Mark> {
  for (const { step, runs } of lines(clear, width)) {
    // Between letters that a loss of quality has blurred nothing looks like the area that they are on. It is the last one that was seen before them.
    const last = new Map<number, number>()
    for (const [i, { kind, from, to, long }] of runs.entries()) {
      for (let at = to, is = NONE, wide = 0; at >= from; at -= step) {
        wide = areas[at] === is ? wide + 1 : 1
        is = areas[at]!
        if (wide >= WIDE && is < painted.length) { last.set(kind, is); break }
      }
      const between = runs[i - 1]?.kind
      if (between !== undefined && between === runs[i + 1]?.kind && between !== kind && long <= longest) yield { kind, between, on: last.get(between) ?? between, long, middle: from + (long >> 1) * step }
    }
  }
}
