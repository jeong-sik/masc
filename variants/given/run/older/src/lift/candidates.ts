// Which colours of a picture could be the paper, the ink and the accent of a
// design, and where each of them is seen. It measures what covers even areas,
// what stands on these in small pieces, as letters do, and what is most vivid.
// What a colour is for, a picture does not say.
import { type Colour, contrast, fromRgb, toHex } from '../colour.ts'
import type { Pixels } from '../eyes/png.ts'
import { apart, kindsIn, type Lab, marksIn, NONE, withoutEdges } from './kinds.ts'

/** A colour where it is seen, in points of the picture. */
export interface Spot { readonly colour: Colour; readonly hex: string; readonly x: number; readonly y: number }
export interface Candidates {
  /** Each with its share of the picture and of its border, from 0 to 1. */
  readonly papers: readonly (Spot & { readonly covers: number; readonly border: number })[]
  readonly inks: readonly (Spot & { readonly on: string; readonly contrast: number })[]
  readonly accents: readonly (Spot & { readonly covers: number })[]
}

const MOST = 3, INKS = 2
/** The least that counts, of all points: of a ground, of what stands on one, and of an accent. */
const GROUND = 0.02, MARKS = 0.0002, SPECK = 0.00005
/** Letters are not longer than this in one direction at least, of the longer side of the picture. */
const PIECE = 0.05
/** What can be read, and what is more than a grey. */
const READABLE = 3, COLOURED = 0.05

/** Two colours that are worth showing beside each other. */
const OTHER = 0.15
/** The first of these, without those that are like one before them. */
const unlike = <T extends { readonly lab: Lab }>(all: readonly T[], most: number): T[] =>
  all.reduce<T[]>((kept, one) => (kept.length < most && kept.every(k => apart(k.lab, one.lab) >= OTHER) ? [...kept, one] : kept), [])

const sum = (counts: Uint32Array): number => counts.reduce((n, count) => n + count, 0)
/** The squares along the longer side in which is counted where there is most of something. */
const CELLS = 32

export function candidates(pixels: Pixels): Candidates {
  const { width, height, channels, data } = pixels, made = kindsIn(pixels), { kinds, points } = made, clear = withoutEdges(made, width), all = width * height
  const side = Math.ceil(Math.max(width, height) / CELLS), across = Math.ceil(width / side), cells = across * Math.ceil(height / side)
  const cellAt = (x: number, y: number) => Math.floor(y / side) * across + Math.floor(x / side), byCell = () => kinds.map(() => new Uint32Array(cells))
  /** Whether the points around it are of its kind, too. */
  const isEven = (x: number, y: number) => {
    const at = y * width + x, kind = points[at]
    return x > 0 && y > 0 && x < width - 1 && y < height - 1 && points[at - 1] === kind && points[at + 1] === kind && points[at - width] === kind && points[at + width] === kind
  }

  const covers = byCell(), even = byCell(), border = new Uint32Array(NONE + 1), rim = Math.ceil(side / 2)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const kind = points[y * width + x]!, cell = cellAt(x, y)
    if (x < rim || y < rim || x >= width - rim || y >= height - rim) border[kind]!++
    if (kind === NONE) continue
    covers[kind]![cell]!++
    if (isEven(x, y)) even[kind]![cell]!++
  }
  /** How much of a kind there is in a cell and in those around it. */
  const near = (kind: number, cell: number) => {
    let n = 0
    for (let column = Math.max(0, (cell % across) - 1); column <= Math.min(across - 1, (cell % across) + 1); column++) for (let row = -1; row <= 1; row++) n += covers[kind]![(Math.floor(cell / across) + row) * across + column] ?? 0
    return n
  }

  /** A colour in the cell that has most of it, from within its areas if it has any there, and a point of it near the middle. */
  const seen = (kind: number, counts: Uint32Array, among = points): Spot => {
    const cell = counts.indexOf(Math.max(...counts)), left = (cell % across) * side, top = Math.floor(cell / across) * side, own: (readonly [x: number, y: number])[] = []
    for (let y = top; y < Math.min(height, top + side); y++) for (let x = left; x < Math.min(width, left + side); x++) if (among[y * width + x] === kind) own.push([x, y])
    const inner = own.filter(([x, y]) => isEven(x, y)), shown = inner.length ? inner : own, off = ([x, y]: readonly [x: number, y: number]) => Math.hypot(x - left - side / 2, y - top - side / 2)
    // In whole steps, so that its contrast is that of the hex which stands beside it.
    const mean = (channel: number) => Math.round(shown.reduce((n, [x, y]) => n + data[(y * width + x) * channels + channel]!, 0) / shown.length) / 255
    const colour = fromRgb([mean(0), mean(1), mean(2)]), [x, y] = shown.reduce((a, b) => (off(b) < off(a) ? b : a))
    return { colour, hex: toHex(colour), x, y }
  }

  const found = kinds.map((lab, kind) => ({ lab, kind, even: sum(even[kind]!) / all, covers: sum(covers[kind]!) / all })).sort((a, b) => b.even - a.even)
  // Of a picture that has no even area at all, the first of its colours is the ground.
  const grounds = unlike(found.filter((one, i) => i === 0 || one.even >= GROUND), MOST).map(one => ({
    kind: one.kind, covers: one.covers, border: border[one.kind]! / sum(border), marks: byCell(), ...seen(one.kind, (one.even ? even : covers)[one.kind]!),
  }))
  const marksOn = new Map(grounds.map(({ kind, marks }) => [kind, marks]))
  marksIn(clear, width, Math.max(width, height) * PIECE, (ground, kind, long, middle) => {
    const counts = marksOn.get(ground)?.[kind]
    if (counts) counts[cellAt(middle % width, Math.floor(middle / width))]! += long
  })

  return {
    papers: grounds,
    inks: grounds.flatMap(ground => ground.marks.flatMap((marks, kind) => {
      // A gap between letters stands between two pieces of them, too. But around it there is more of its own colour than of theirs.
      const counts = marks.map((n, cell) => (n && near(ground.kind, cell) > near(kind, cell) ? n : 0)), much = sum(counts) / all
      if (much < MARKS) return []
      const spot = seen(kind, counts, clear), reads = contrast(spot.colour, ground.colour)
      return reads >= READABLE ? [{ ...spot, on: ground.hex, contrast: reads, much }] : []
    }).sort((a, b) => b.much * (b.contrast - 1) - a.much * (a.contrast - 1)).slice(0, INKS)),
    // Of areas alone. Thin letters on a screenshot can have fringes that are more vivid than any accent, as those of Windows do.
    accents: unlike(
      found.filter(({ kind, even }) => even >= SPECK && kind !== grounds[0]?.kind).map(({ lab, kind, covers }) => ({ lab, covers, ...seen(kind, even[kind]!) }))
        .filter(({ colour }) => colour.c >= COLOURED).sort((a, b) => b.colour.c - a.colour.c), MOST),
  }
}
