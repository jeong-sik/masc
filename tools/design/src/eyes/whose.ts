// Whose box or whose letters are seen at a place, so that what is told of a
// line can name what hides it.
import { distance, fromHex, toRgb } from '../colour.ts'
import type { Sight } from './checks.ts'
import type { Blot, Lettered } from './ink.ts'
import type { Placed } from './nodes.ts'

export const ALMOST = 0.02     // In OKLab: nobody sees where one ends and the other begins.
export const alike = (one: string, other: string): boolean => distance(toRgb(fromHex(one)!), toRgb(fromHex(other)!)) < ALMOST

type Around = Pick<Sight, 'facts' | 'nodes' | 'lines'>
const UNKNOWN = 'something'
const isIn = ({ x, y, w, h }: Lettered['ink'], [a, b]: Blot['at']) => a >= x && a <= x + w && b >= y && b <= y + h
/** Nobody knows which colours these have at a place. */
const isPicture = ({ tag, behind }: Placed) => !!behind || /^(?:img|svg|video|canvas)$/.test(tag)
/** By its mark, and the first of its words if it has some. */
const named = ({ mark }: Placed, lines: Around['lines']): string => {
  const words = lines.find(l => l.shown && (l.at === mark || l.by === mark))
  return words ? `${mark} "${words.text}"` : mark
}

/** The box of `mark`, told of words at `at`. An element that is named twice reads as two. */
export const boxOf = (mark: string, at: string): string => (mark === at ? 'its own box' : mark)

/** The mark of the element that words stand in, and those of all that hold it. */
export function holdersOf(by: string, nodes: readonly Placed[]): Set<string> {
  const within = new Map(nodes.map(n => [n.mark, n.within])), holders = new Set<string>()
  // One mark can stand at several places of a page, and then two can hold each other.
  for (let mark = by.split(' > ')[0]; mark !== undefined && !holders.has(mark); mark = within.get(mark)) holders.add(mark)
  return holders
}

/** What lies over a line. What a style puts before an element or after it has no name. */
export function thingOver({ at, by, over: blot }: Pick<Lettered, 'at' | 'by' | 'over'>, { nodes, lines }: Pick<Around, 'nodes' | 'lines'>): string {
  if (!blot) return UNKNOWN
  if (blot.inked) {
    const other = lines.findLast(l => l.at !== at && isIn(l.ink, blot.at) && alike(l.shows, blot.colour))
    return other ? `${other.at} "${other.text}"` : UNKNOWN
  }
  const holders = holdersOf(by, nodes), [own] = holders
  // Later things lie over earlier ones, unless a style says otherwise: then their colour tells.
  const here = nodes.filter(n => !holders.has(n.mark) && isIn(n, blot.at)), later = nodes.slice(nodes.findIndex(n => n.mark === own))
  const found = here.findLast(n => n.fill && alike(n.fill, blot.colour)) ?? here.findLast(n => isPicture(n) && later.includes(n))
  return found ? named(found, lines) : UNKNOWN
}

/** What lies behind a line in the colour of its letters. */
export function thingUnder(blot: Blot, { facts, nodes, lines }: Around): string {
  const here = nodes.filter(n => isIn(n, blot.at)), found = here.findLast(n => n.fill && alike(n.fill, blot.colour)) ?? here.findLast(isPicture)
  return found ? named(found, lines) : alike(facts.page, blot.colour) ? 'the page' : UNKNOWN
}
