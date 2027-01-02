// What anybody sees of the room that something takes. The code for a toolkit
// says no more of that room than this.
import { type Across, type Bounds, type Field, isBare, type Node, nodesIn, type Screen, type Size, waysOf, type Words } from './screen.ts'

export const isFill = (size: Size): size is Extract<Size, { is: 'fill' }> => size.is === 'fill'
export const kidsOf = (node: Node): readonly Node[] => (node.is === 'row' || node.is === 'column' ? node.kids : node.is === 'grid' ? node.cells.map(cell => cell.node) : [])
export const isEmpty = (node: Node): boolean => (node.is === 'row' || node.is === 'column' || node.is === 'grid') && !kidsOf(node).length
export const isPressed = ({ means }: Node): boolean => means.button === true || means.link !== undefined
/** Some of its words lead somewhere, or all of them. */
export const isLinked = (node: Node): node is Words => node.is === 'words' && node.runs.some(run => run.to !== undefined)
/** Somebody can go somewhere by pressing it, or some of its words. */
export const leads = (node: Node): boolean => node.means.link !== undefined || isLinked(node)
/** A list that opens where somebody touches it, and shows what they chose. */
export type Choice = Field & { readonly kind: 'choice' }
export const isChoice = (node: Node): node is Choice => node.is === 'field' && node.kind === 'choice'
/** What a list shows: the words that somebody chose of it, which the code keeps under that name. */
export const chosenIn = (list: Choice, name: string): Words => ({
  ...list, is: 'words', runs: [{ text: list.value || ' ', type: list.type, ...(list.also ? { also: list.also } : {}), made: [{ takes: name }] }],
  align: 'start', rows: 1, wide: 0, straight: true, mostRows: 1, byWord: false, down: 'center',
})
/** A page has a list as wide as the longest that it offers, and letters that a phone has in the place of those of the page can need more. */
export const leastOf = (node: Node): Bounds => (isChoice(node) && node.width.is === 'hug' && node.at ? { ...node.least, width: Math.max(node.at.w, node.least.width ?? 0) } : node.least)
/** What shows words that somebody writes or chooses. One that is ticked or dragged has a font as well, and shows no letter of it. */
export const isLettered = (node: Node): node is Field => node.is === 'field' && node.kind !== 'check' && node.kind !== 'one of' && node.kind !== 'range'
/** What somebody writes in, with a keyboard. */
export const isWritten = (node: Node): node is Field => isLettered(node) && !isChoice(node)
/** Whether somebody writes in what stays on the screen while the page moves, so that it has to keep off the keyboard as well. */
export const isHeldWritten = ({ under, over }: Screen): boolean => [...under, ...over].some(({ held, node }) => held && nodesIn(node).some(isWritten))
/** Where something stands at the beginning of what holds it. */
export const begins = (at: Across): boolean => at === 'start' || at === 'stretch'

/** Whether words in it stand on a line. What has none stands on that line with its lower edge. */
export const hasLine = (node: Node): boolean => node.is === 'words' || node.is === 'slot' || (node.is === 'field' ? isLettered(node) : kidsOf(node).some(hasLine))

/** Whether it shows where it ends by itself, whatever it holds. */
export const isOutlined = (node: Node): boolean => !isBare(node.look) || node.over.length > 0 || node.under.length > 0 || isPressed(node)
/**
 * Whether something that it holds can stand over its own edges, however deep in there that is. A page draws those under all that a box holds.
 * What goes into a slot can be anything, and what is cut off at the edges ends there.
 */
export const isCovered = (node: Node): boolean => !node.look.cuts && (node.is === 'slot' || node.over.length > 0 || kidsOf(node).flatMap(waysOf).some(kid => Object.values(kid.apart).some(by => by < 0) || isCovered(kid)))
/** Whether something opens on it, over what is around it. */
export const isOpening = ({ over }: Node): boolean => over.some(one => one.opens)
const holdsOpening = (node: Node): boolean => nodesIn(node).some(isOpening)
/** How high it is drawn over those that come after it, since something in it opens there. Of some that do, each can lie over the next, down to 0 for the last of all. */
export function liftOf(kids: readonly Node[], i: number): number | undefined {
  const one = kids[i]
  if (!one || !holdsOpening(one)) return undefined
  const lift = kids.slice(i, -1).filter(holdsOpening).length
  return lift || kids.slice(0, i).some(holdsOpening) ? lift : undefined
}
/** Whether anybody sees how high it is, where that is more than what it holds takes. */
export function isHighSeen(node: Node): boolean {
  if (isOutlined(node)) return true
  switch (node.is) {
    case 'words': return node.down !== undefined
    case 'column': return node.along !== 'start' || node.kids.some(kid => kid.pushes.top || kid.pushes.bottom || (isFill(kid.height) && isHighSeen(kid)))
    case 'row': return node.kids.some(kid => { const at = kid.self ?? node.across; return at === 'center' || at === 'end' || (isFill(kid.height) && isHighSeen(kid)) })
    case 'grid': case 'picture': case 'drawing': case 'field': case 'slot': return true
  }
}
