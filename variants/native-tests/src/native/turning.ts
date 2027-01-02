// The title of something that opens and closes, where some of it is another
// thing once that is the other way: a plus that becomes a minus, or an arrow
// that turns around.
import { isAlike } from './alike.ts'
import { EMPTY, heldBy, HUGS, isStack, type Node, nodesIn, PLAINLY, withEach } from './screen.ts'
import { isOpening } from './seen.ts'

type When = NonNullable<Node['instead']>['while']
/** Nothing at all. */
export const BLANK: Node = { ...PLAINLY, width: HUGS, height: HUGS, ...EMPTY }
const without = (node: Node): Node => withEach(node, () => BLANK)
/** Whether the row or the column around it sees no difference between them. */
const sitsAlike = (a: Node, b: Node): boolean => a.width.is === b.width.is && a.height.is === b.height.is && a.self === b.self && isAlike({ ...BLANK, pushes: a.pushes }, { ...BLANK, pushes: b.pushes })
/** A part of the design stands at each of its places once, and that is here. */
const withoutUse = (node: Node): Node => { const { use, ...all } = withEach(node, withoutUse); return all as Node }

function turnedIn(here: Node, there: Node, when: When): Node | undefined {
  if (isAlike(here, there)) return here
  const mine = heldBy(here), its = heldBy(there)
  // What a part of the design draws is one thing, and so is what opens by itself.
  if (!here.use && !(isStack(here) && here.folds) && mine.length === its.length && isAlike(without(here), without(there))) {
    const made = new Map(mine.map((kid, i) => [kid, turnedIn(kid, its[i]!, when)]))
    if ([...made.values()].every(kid => kid !== undefined)) return withEach(here, kid => made.get(kid)!)
  }
  return sitsAlike(here, there) ? { ...here, instead: { while: when, node: withoutUse(there) } } : undefined
}
/** `here` with what stands in the place of things in it while it is as `there`, each of them as small as can be. None where somebody does something in them that one of both would not know of. */
export function turning(here: Node, there: Node, when: When): Node | undefined {
  const made = turnedIn(here, there, when) ?? { ...here, instead: { while: when, node: withoutUse(there) } }
  const isKeeping = (node: Node): boolean => nodesIn(node).some(one => one.is === 'field' || isOpening(one) || (isStack(one) && one.folds !== undefined))
  return nodesIn(made).some(one => one.instead && isKeeping(one)) ? undefined : made
}
/** What `write` makes of it while what is around it is open, and while that is closed. None where nothing else can stand in its place. */
export function eitherOf<T>(node: Node, write: (node: Node) => T): readonly [open: T, closed: T] | undefined {
  const { instead, ...only } = node
  if (!instead) return undefined
  const here = write(only as Node), there = write(instead.node)
  return instead.while === 'open' ? [there, here] : [here, there]
}
/** Whether some of it is another thing once something around it opens or closes. */
export const isTurning = (node: Node): boolean => node.instead !== undefined || heldBy(node).some(kid => !(isStack(node) && node.folds && kid === node.kids[0]) && isTurning(kid))
