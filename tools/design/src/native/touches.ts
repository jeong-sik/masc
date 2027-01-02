// What a touch goes through, to what lies behind it.
import { eitherWay, heldBy, type Node, nodesIn, withEach } from './screen.ts'
import { isLinked, isOpening, isPressed } from './seen.ts'
import type { Miss } from './styles.ts'

type Through = NonNullable<Node['through']>

/** Whether a touch goes on from it to what lies behind it. */
export const isThrough = ({ through }: Pick<Node, 'through'>): boolean => through === 'all' || through === 'itself'
/** Whether nothing that it holds here takes a touch either. A link among its words does. */
function isWhole(node: Node, around: Through): boolean {
  const own = node.through ?? around, held = heldBy(node)
  return own === 'all' || (own === 'itself' && (held.length > 0 || (node.mark === undefined && !isLinked(node))) && held.every(one => isWhole(one, own)))
}
const unsaid = ({ through, ...node }: Node): Node => withEach(node as Node, unsaid)

/** Every box of the page says it for itself, since what it holds there can stand anywhere in the tree. What the tree made itself does as what it is in. Here one that lets a touch through with all that it holds says it for each of them, and what takes the touch says so only in one that does not. */
export const lettingThrough = (node: Node, around: Through = 'nothing'): Node => eitherWay(node, one => {
  const own = one.through ?? around, isAll = isWhole(one, around), { through, ...bare } = one
  return withEach((own === 'nothing' && around === 'nothing' ? bare : { ...bare, through: isAll ? 'all' : own }) as Node, kid => (isAll ? unsaid(kid) : lettingThrough(kid, own)))
})

/** In SwiftUI and in Flutter a view does so with all that it holds or not at all. So what it `wears` takes the touch where something on it has to. */
export function tellWorn({ through }: Node, wears: boolean, miss: Miss): void {
  if (through === 'itself' && wears) miss('a background that lets a touch through', 'It takes the touch here, since something on it can be touched.', 'approximated')
}
/** Nothing in Compose keeps a touch from what hears of it and gives it to what lies behind. */
export function tellPressed(node: Node, miss: Miss): void {
  if (node.through === 'all' && nodesIn(node).some(one => one.is === 'field' || isPressed(one) || isOpening(one))) miss('a button or a field that lets a touch through', 'Somebody can press it all the same.')
}
