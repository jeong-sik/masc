// A part of a page that somebody opens and closes by its title, as it was read
// either way.
import type { LayoutBox } from '../eyes/layout.ts'
import type { Sides } from './screen.ts'
import { padOf } from './sizes.ts'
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
/** What it keeps free inside. What that is more of while it is open is room below the last thing in it, where one stands there. */
export const padIn = ({ here, closed, rest }: Folding): Sides => padOf((rest.some(isStanding) ? closed : here).box.style)
