// Whether a part looks the same at two of its places, whatever it was given and
// however large it came out there.
import type { Node } from './screen.ts'

/** What only tells where something came to lie, how its words came out there, and what is in it to begin with. */
const LEFT_OUT = new Set(['at', 'called', 'wide', 'came', 'balanced', 'straight', 'value', 'on', 'use'])
/** What it says there, where it is made of what it was given, and how far it is, where it was given that. */
const SAID = new Set(['text', 'label', 'hint']), COUNTED = new Set(['done', 'of'])
/** Lengths, which a browser can round one way or the other. All others are shares, or counts. */
const LENGTHS = new Set(['top', 'right', 'bottom', 'left', 'width', 'height', 'px', 'and', 'gap', 'gapX', 'gapY', 'wraps', 'lead', 'least', 'corners'])
const NEAR = 0.6, EVEN = 0.005

type Some = Readonly<Record<string, unknown>>
const isSome = (one: unknown): one is Some => typeof one === 'object' && one !== null && !Array.isArray(one)
const isNode = (one: Some): boolean => 'look' in one && 'pad' in one
/** Ends as round as they can be are the same ones on something higher. Nobody sees those of something that has no width there. */
function endsOf(node: Some): unknown {
  const { look: { corners }, at } = node as unknown as Node, most = at ? Math.min(at.w, at.h) / 2 : Infinity
  return most <= 0 ? undefined : corners.every(corner => corner >= most - NEAR) ? 'round' : corners
}
const hasSameEnds = (a: unknown, b: unknown): boolean => a === undefined || b === undefined || same(a, b, 'corners')

function same(a: unknown, b: unknown, by: string): boolean {
  if (typeof a === 'number' && typeof b === 'number') return Math.abs(a - b) <= (LENGTHS.has(by) ? NEAR : EVEN)
  if (Array.isArray(a) && Array.isArray(b)) return a.length === b.length && a.every((one, i) => same(one, b[i], by))
  if (!isSome(a) || !isSome(b)) return a === b
  if (isNode(a) && isNode(b) && !hasSameEnds(endsOf(a), endsOf(b))) return false
  const both = (name: string) => name in a && name in b, isLook = both('corners') && both('shades')
  const isLeft = (name: string): boolean => LEFT_OUT.has(name) || (name === 'rows' && typeof a[name] === 'number') || (both('made') && SAID.has(name)) || (both('by') && COUNTED.has(name)) || (isLook && name === 'corners')
  return [...new Set([...Object.keys(a), ...Object.keys(b)])].every(name => isLeft(name) || same(a[name], b[name], name))
}
export const isAlike = (a: Node, b: Node): boolean => same(a, b, '')
