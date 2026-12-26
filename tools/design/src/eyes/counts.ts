// How much of everything a drawing uses. A promise of the foundation is held
// against these.
import type { Measure } from '../foundation.ts'
import { lengthOf } from '../frames.ts'
import type { Frame } from './look.ts'
import type { Facts } from './page.ts'
import type { Patch } from './palette.ts'

export interface Counts {
  readonly sizes: readonly number[]
  readonly weights: readonly number[]
  readonly faces: readonly string[]
  /** The middle of each family of hues, in degrees. */
  readonly hues: readonly number[]
  readonly radius: number
  readonly shadows: number
  readonly smallest: number
  /** Characters in a line of running text; null when there is none. */
  readonly line: number | null
  readonly lead: number | null
  readonly edges: readonly number[]
  readonly boxes: number
  readonly nest: number
  readonly motion: number
  /** The height of the page, in screens. */
  readonly screens: number
  /** The size that most characters are set in, and the largest one. */
  readonly body: number
  readonly title: number
}

const middle = (list: readonly number[]): number | null => (list.length ? list.toSorted((a, b) => a - b)[list.length >> 1]! : null)
const heaviest = <K>(pairs: Iterable<readonly [K, number]>): [K, number][] => {
  const sums = new Map<K, number>()
  for (const [key, weight] of pairs) sums.set(key, (sums.get(key) ?? 0) + weight)
  return [...sums].sort((a, b) => b[1] - a[1])
}

const RUNNING_ROWS = 3, RUNNING_CHARS = 60
const COLOURED = 0.04, NOTICED = 0.002, ONE_HUE = 25
const SAME_EDGE = 1.5, MOST_LINES = 0.9
const FRAME_W = 120, FRAME_H = 48

const isFrame = (b: Facts['boxes'][number]): boolean =>
  b.w > FRAME_W && b.h > FRAME_H && (b.shadow || b.border.filter(Boolean).length >= 3 || (b.fill !== null && b.radius > 0))

export function countsOf(facts: Pick<Facts, 'height' | 'lines' | 'blocks' | 'boxes' | 'moves'>, palette: readonly Patch[], frame: Pick<Frame, 'height' | 'fixed'>): Counts {
  const lines = facts.lines.filter(l => l.chars > 1)
  const running = facts.blocks.filter(b => b.rows.length >= RUNNING_ROWS && !b.vertical && b.rows.reduce((n, r) => n + r.chars, 0) >= RUNNING_CHARS)
  const sizes = heaviest(lines.map(l => [Math.round(l.size * 2) / 2, l.chars] as const))

  const hues: { at: number; weight: number }[] = []
  for (const { colour, share } of palette) {
    if (colour.c < COLOURED || share < NOTICED) continue
    const near = hues.find(h => Math.abs(((h.at - colour.h + 540) % 360) - 180) < ONE_HUE)
    if (near) near.weight += share
    else hues.push({ at: colour.h, weight: share })
  }

  // The fewest left edges that nine lines of ten start from.
  const starts = facts.blocks.filter(b => !b.vertical && b.align !== 'center').flatMap(b => b.rows.map(r => r.x)).sort((a, b) => a - b)
  const groups: { at: number; n: number }[] = []
  for (const x of starts) { const last = groups.at(-1); if (last && x - last.at <= SAME_EDGE) last.n++; else groups.push({ at: x, n: 1 }) }
  const edges: number[] = []
  let held = 0
  for (const g of groups.toSorted((a, b) => b.n - a.n)) { if (held >= starts.length * MOST_LINES) break; edges.push(Math.round(g.at)); held += g.n }

  const frames = facts.boxes.filter(isFrame)
  const corners = facts.boxes.filter(b => !(Math.abs(b.w - b.h) < 2 && b.radius >= b.w / 2 - 1)).map(b => b.radius)
  return {
    sizes: sizes.map(([size]) => size).sort((a, b) => b - a),
    weights: [...new Set(lines.map(l => l.weight))].sort((a, b) => a - b),
    faces: heaviest(lines.map(l => [l.family, l.chars] as const)).map(([family]) => family),
    hues: hues.sort((a, b) => b.weight - a.weight).map(h => Math.round(h.at)),
    radius: Math.max(0, ...corners),
    shadows: facts.boxes.filter(b => b.shadow).length,
    smallest: lines.length ? Math.min(...lines.map(l => l.size)) : 0,
    line: middle(running.map(b => { const full = b.rows.slice(0, -1); return Math.round(full.reduce((n, r) => n + r.chars, 0) / full.length) })),
    lead: middle(running.flatMap(b => (b.lead === null ? [] : [b.lead]))),
    edges: edges.sort((a, b) => a - b),
    boxes: frames.length,
    nest: Math.max(0, ...frames.map(b => b.depth + 1)),
    motion: Math.max(0, ...facts.moves),
    screens: Math.round((lengthOf(frame, facts.height) / frame.height) * 100) / 100,
    body: sizes[0]?.[0] ?? 0,
    title: Math.max(0, ...lines.map(l => l.size)),
  }
}

/** The one number of a measure that is read from the drawing alone. */
export function measured(counts: Counts, measure: Exclude<Measure, 'contrast' | 'area'>): number | null {
  switch (measure) {
    case 'sizes': return counts.sizes.length
    case 'weights': return counts.weights.length
    case 'faces': return counts.faces.length
    case 'hues': return counts.hues.length
    case 'edges': return counts.edges.length
    case 'radius': return counts.radius
    case 'shadows': return counts.shadows
    case 'smallest': return counts.smallest
    case 'line': return counts.line
    case 'lead': return counts.lead
    case 'boxes': return counts.boxes
    case 'nest': return counts.nest
    case 'motion': return counts.motion
    case 'screens': return counts.screens
  }
}
