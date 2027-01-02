// A part of a page that somebody opens and closes by its title, as it was read
// either way.
import type { LayoutBox } from '../eyes/layout.ts'
import type { Sides } from './screen.ts'
import { edgeWidths, px } from './styles.ts'
import { isFree, isWords, type Kid } from './words.ts'

/** What opens and closes a part, and whether that is closed here. */
export const titleOf = ({ kids }: LayoutBox): LayoutBox | undefined => kids.find((kid): kid is LayoutBox => !isWords(kid) && kid.tag === 'summary'), isShut = ({ attributes }: LayoutBox): boolean => attributes['open'] === undefined
/** Whether it stands among the others, and not only between them. */
export const isStanding = (kid: Kid): boolean => (isWords(kid) ? kid.text.trim() !== '' : !isFree(kid))

export interface Titled { readonly box: LayoutBox; readonly title: LayoutBox }
/** `rest` is all that the title opens, which lies as it does then. Where nobody read the part the other way, or it has no title then, that is as it is `here`. */
export interface Folding { readonly here: Titled; readonly there: Titled; readonly open: Titled; readonly closed: Titled; readonly rest: readonly Kid[] }
export function foldingOf(box: LayoutBox): Folding | undefined {
  const title = box.tag === 'details' ? titleOf(box) : undefined, { otherwise } = box, other = otherwise && titleOf(otherwise)
  if (!title) return undefined
  const here = { box, title }, there = other ? { box: otherwise, title: other } : here, [open, closed] = isShut(box) ? [there, here] : [here, there]
  return { here, there, open, closed, rest: open.box.kids.filter(kid => kid !== open.title) }
}
const each = (sideOf: (side: keyof Sides) => number): Sides => ({ top: sideOf('top'), right: sideOf('right'), bottom: sideOf('bottom'), left: sideOf('left') })
/** What it keeps free inside while it is as `one`. An app draws the edges that it has here either way, and nothing lies on these. */
const freeIn = ({ here }: Folding, { box: { style } }: Titled): Sides => { const edges = edgeWidths(here.box.style); return each(side => edges[side] + px(style[`padding-${side}`])) }
/** What it keeps free inside either way. */
export function padIn(folding: Folding): Sides { const open = freeIn(folding, folding.open), closed = freeIn(folding, folding.closed); return each(side => Math.min(open[side], closed[side])) }
/** What it keeps free beside that while it is as `one`, which is room around the things in it. */
export function moreIn(folding: Folding, one: Titled): Sides { const free = freeIn(folding, one), pad = padIn(folding); return each(side => free[side] - pad[side]) }
