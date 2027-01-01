// What a touch goes through, to what lies behind it.
import { heldBy, type Node, nodesIn, withEach } from './screen.ts'
import { isLinked, isOpening, isPressed } from './seen.ts'
import type { Miss } from './styles.ts'

type Through = Node['through']

/** What no element of the page is there for does as the one that it is in. */
const ownOf = (node: Node, around: Through): Through => node.through ?? (node.mark === undefined ? around : undefined)
/** Whether nothing that it holds here takes a touch either. A link among its words does. */
function isWhole(node: Node, around: Through): boolean {
  const own = ownOf(node, around), held = heldBy(node)
  return own === 'all' || (own === 'itself' && (held.length > 0 || (node.mark === undefined && !isLinked(node))) && held.every(one => isWhole(one, own)))
}
const unsaid = ({ through, ...node }: Node): Node => withEach(node as Node, unsaid)

/** Every element says it for itself, since what it holds on the page can stand anywhere in the tree. Here one that does so with all that it holds says it for each of them. */
export function lettingThrough(node: Node, around?: Through): Node {
  const own = ownOf(node, around), isAll = isWhole(node, around), { through, ...bare } = node
  return withEach((own ? { ...bare, through: isAll ? 'all' : 'itself' } : bare) as Node, kid => (isAll ? unsaid(kid) : lettingThrough(kid, own)))
}

/** In SwiftUI and in Flutter a view does so with all that it holds or not at all. So what it `wears` takes the touch where something on it has to. */
export function tellWorn({ through }: Node, wears: boolean, miss: Miss): void {
  if (through === 'itself' && wears) miss('a background that lets a touch through', 'It takes the touch here, since something on it can be touched.', 'approximated')
}
/** Nothing in Compose keeps a touch from what hears of it and gives it to what lies behind. */
export function tellPressed(node: Node, miss: Miss): void {
  if (node.through === 'all' && nodesIn(node).some(one => one.is === 'field' || isPressed(one) || isLinked(one) || isOpening(one))) miss('a button or a field that lets a touch through', 'Somebody can press it all the same.')
}
