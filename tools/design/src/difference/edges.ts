// What of an element is seen to stand in line with others: the sides of a box
// that is drawn, or the words as far as they are set to a side.
import type { Lined } from '../remember.ts'
import type { Laid, One, Thing } from './laid.ts'

export type Along = 'x' | 'y'
export type Side = 'left' | 'right' | 'centre' | 'top' | 'bottom' | 'middle' | 'baseline'
/** Edges as near as this are in one line, and those as far as that are seen not to be. In px. */
export const ALIGNED = 0.5, SEEN = 1.5

export interface Edges {
  readonly sides: Partial<Record<Side, number>>
  /** From where to where it reaches along the axis. */
  readonly begin: number
  readonly end: number
  /** And on the other one. */
  readonly from: number
  readonly to: number
}

const SHOWN = /^(background-color|background-image|border|box-shadow|outline)/
export const PICTURES: ReadonlySet<string> = new Set(['svg', 'img', 'picture', 'video', 'canvas'])
/** A browser draws these itself, and no style tells of it. */
const TICKS = /^(checkbox|radio|range)$/i, BARS = new Set(['progress', 'meter'])
/** Somebody sees where it begins and ends. */
export const bounded = ({ tag, look, dress }: One): boolean =>
  PICTURES.has(tag) || BARS.has(tag) || (tag === 'input' && TICKS.test(look.attributes['type'] ?? '')) || Object.keys(dress.style).some(p => SHOWN.test(p))

/** What of a line stays where it is when its words grow. */
export type Anchor = 'left' | 'right' | 'centre'
export const anchorOf = ({ align }: Lined): Anchor => (/center$/.test(align) ? 'centre' : /(right|end)$/.test(align) ? 'right' : 'left')

export function edgesOf(one: One, along: Along): Edges | undefined {
  const { node, lined, look } = one
  if (!node) return undefined
  const { x, y, w, h } = node, wide = { from: x, to: x + w }, high = { from: y, to: y + h }
  if (bounded(one)) return along === 'x'
    ? { ...high, begin: x, end: x + w, sides: { left: x, right: x + w, centre: x + w / 2 } }
    : { ...wide, begin: y, end: y + h, sides: { top: y, bottom: y + h, middle: y + h / 2 } }
  if (!node.words || !lined || lined.vertical) return undefined
  if (along === 'y') {
    const sides = { ...(look.line ? { baseline: look.line[2] } : {}), ...(lined.chars.length === 1 ? { middle: y + h / 2 } : {}) }
    return { from: lined.x, to: lined.right, begin: y, end: y + h, sides }
  }
  const anchor = anchorOf(lined), sides = anchor === 'centre' ? { centre: (lined.x + lined.right) / 2 } : anchor === 'right' ? { right: lined.right } : { left: lined.x }
  return { ...high, begin: lined.x, end: lined.right, sides }
}

/** An element that has edges in both drawings. */
export interface Kept { readonly thing: Thing; readonly was: Edges; readonly is: Edges }

export const kept = (things: readonly Thing[], along: Along): Kept[] => things.flatMap(thing => {
  const was = thing.was && edgesOf(thing.was, along), is = thing.is && edgesOf(thing.is, along)
  return was && is ? [{ thing, was, is }] : []
})

/** Two that were in line, or in one column. */
export interface Broken {
  readonly side: Side
  /** The one that left. */
  readonly a: Thing
  /** The one that stayed. */
  readonly b: Thing
  /** Whether that one lies elsewhere now, too. */
  readonly both: boolean
  readonly far: number
  /** How many went with it. */
  readonly more: number
  readonly beyond?: true
}

export interface Chains {
  /** Itself and all that hold it, the nearest first. */
  of(thing: Thing): readonly Thing[]
  /** From each of two up to what holds both. */
  apart(a: Thing, b: Thing): readonly [readonly Thing[], readonly Thing[]]
}

export function chains({ boxes: { holder } }: Laid): Chains {
  const known = new Map<Thing, readonly Thing[]>()
  const of = (t: Thing): readonly Thing[] => {
    const found = known.get(t)
    if (found) return found
    const all = [t]
    for (let h = holder(t); h; h = holder(h)) all.push(h)
    known.set(t, all)
    return all
  }
  return {
    of,
    apart(a, b) {
      const one = of(a), other = of(b)
      let shared = 0
      while (shared < Math.min(one.length, other.length) && one.at(-1 - shared) === other.at(-1 - shared)) shared++
      return [one.slice(0, one.length - shared), other.slice(0, other.length - shared)]
    },
  }
}
