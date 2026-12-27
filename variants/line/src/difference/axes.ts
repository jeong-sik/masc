// The two axes along which a page is laid out: which declarations can move or
// stretch something on each of them, and how far something went.
import type { Such } from './causes.ts'
import type { Thing } from './laid.ts'

/** Less than this is not seen, in px. */
export const STILL = 0.5
/** Two shifts that are the same one, but for the rounding of pixels. */
export const SAME = 0.75

export interface Axis {
  readonly at: 'x' | 'y'
  readonly size: 'w' | 'h'
  /** Declarations that move or stretch something on it. */
  readonly laying: Such
}

const begins = (...all: readonly string[]) => new RegExp(`^(${all.join('|')})`)
/** These cannot move anything, or do so by the letters and lines that are told themselves. */
const PAINT = begins(
  '--', 'color', 'background', 'opacity', 'filter', 'backdrop', 'mix-blend', 'outline', 'fill', 'stroke', 'stop', 'accent', 'clip', 'mask', 'object-', 'quotes', 'caret',
  '.*-color$', '.*-?(shadow|image|radius)$', '(?!border).*-style$', 'text-(decoration|emphasis|underline)', '-webkit-(?!line-clamp|box)',
  'visibility', 'z-index', 'cursor', 'pointer', 'user-select', 'scroll', 'touch', 'transition', 'will-change',
)
const LETTERS = begins('font', 'line-height', 'letter-spacing', 'word-', 'text-(?!decoration|emphasis|underline|shadow)', 'white-space', 'writing-mode', 'hyphens', 'line-break', 'overflow-wrap')
const UPRIGHT = begins('(min-|max-)?height', '(padding|margin|border)-(top|bottom)', 'top', 'bottom', 'row-gap', 'grid-(template|auto)-rows', 'grid-row', 'vertical-align')
const LEVEL = begins('(min-|max-)?width', '(padding|margin|border)-(left|right)', 'left', 'right', 'column-gap', 'grid-(template|auto)-columns', 'grid-column')
export const X: Axis = { at: 'x', size: 'w', laying: d => d === 'text-align' || !(PAINT.test(d) || LETTERS.test(d) || UPRIGHT.test(d)) }
export const Y: Axis = { at: 'y', size: 'h', laying: d => !(PAINT.test(d) || LETTERS.test(d) || LEVEL.test(d)) }
/** Whatever stands in a zoomed element is set larger with it. */
export const lettered: Such = d => d === 'zoom' || LETTERS.test(d)
/** Declarations that can move the edges of what they stand on, by its letters, too. */
export const movable: Readonly<Record<'x' | 'y', Such>> = { x: d => X.laying(d) || lettered(d), y: d => Y.laying(d) || lettered(d) }

export type Side = 'was' | 'is'
export const SIDES: readonly Side[] = ['was', 'is']

/** How much further to the right or down it begins, or how much longer it is. */
export const by = (t: Thing | undefined, side: 'x' | 'y' | 'w' | 'h'): number => (t?.was?.node && t.is?.node ? t.is.node[side] - t.was.node[side] : 0)
export const times = (t: Thing | undefined, side: 'w' | 'h'): number => (t?.was?.node && t.is?.node ? t.is.node[side] / t.was.node[side] : 1)
export const start = (o: Thing, side: Side, { at }: Axis): number => o[side]?.node?.[at] ?? NaN
export const end = (o: Thing, side: Side, { at, size }: Axis): number => { const n = o[side]?.node; return n ? n[at] + n[size] : NaN }

/** Those that end lowest, before or now. */
export function lowest(all: readonly Thing[]): Thing[] {
  const found = new Set<Thing>()
  for (const side of SIDES) {
    const low = all.reduce((most, t) => Math.max(most, t[side]?.node ? end(t, side, Y) : -Infinity), -Infinity)
    for (const t of all) if (end(t, side, Y) >= low - 1) found.add(t)
  }
  return [...found]
}
