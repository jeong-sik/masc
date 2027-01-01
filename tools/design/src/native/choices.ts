// Fields of which one is on at a time, such as the radios of one name.
import { naming } from './code.ts'
import { type Field, heldBy, isStack, type Node, nodesIn, type Screen, turned, type Use, withEach } from './screen.ts'
import { isOpening } from './seen.ts'

type Choice = Field & { readonly among: string }
type Groups = ReadonlyMap<string, readonly Choice[]>
const groupsIn = (nodes: readonly Node[]): Groups => Map.groupBy(nodes.flatMap(nodesIn).filter((node): node is Choice => node.is === 'field' && node.among !== undefined), one => one.among)

/** What tells each of them from the others: what its page has for it, or what stands beside it, or else its place among them. */
const namesOf = (group: readonly Choice[]): readonly string[] =>
  [group.map(one => one.value), group.map(one => one.means.label ?? '')].find(all => all.every(Boolean) && new Set(all).size === all.length) ?? group.map((_, i) => String(i + 1))

/** The screen with a name for each group that no other has, and in it one for each field. What stays while the page moves is a view by itself, and does not know what the page keeps: `torn` hears of those that such a view has apart from the others. */
export function choosing(screen: Screen, torn: (one: Field) => void): Screen {
  const free = [...screen.under, ...screen.over], views = [[screen.body, ...free.filter(one => !one.held).map(one => one.node)], ...free.filter(one => one.held).map(one => [one.node])]
  const once = naming(), known = new Set<string>(), named = new Map<Node, Choice>()
  for (const [key, group] of views.flatMap(view => [...groupsIn(view)])) {
    // It comes with the number of its form.
    const among = once(key.slice(key.indexOf(' ') + 1)), names = namesOf(group)
    if (known.has(key)) group.forEach(torn)
    known.add(key)
    group.forEach((one, i) => named.set(one, { ...one, among, value: names[i]! }))
  }
  const turn = (node: Node): Node => withEach(named.get(node) ?? node, turn)
  return turned(screen, turn)
}

/** Whether something in it keeps what somebody does with it. */
const isKeeping = (node: Node): boolean => nodesIn(node).some(one => one.is === 'field' || isOpening(one))

/** What code has to know of the groups on a screen, to keep once for each which of them is on. */
export interface Choices {
  /** The one that is on to begin with, if one is. */
  readonly first: (among: string) => string
  /** Whether it has some of a group, and others stand elsewhere. */
  readonly isTorn: (node: Node) => boolean
  /** Whether it is in something that somebody can close, and needs what is around that. Any button in what opens over the page can close it, as long as it stands where that is kept. In a part that folds it is what keeps something: a function of its own would lose that whenever the part closes. */
  readonly isClosable: (node: Node) => boolean
  /** The groups that these nodes have together, and none of them alone. */
  readonly across: (nodes: readonly Node[]) => readonly string[]
  /** Those that this node has as a whole, and nothing that it holds. A component holds what it is given at this place. All else in it is one thing. */
  readonly begunIn: (node: Node) => readonly string[]
}
export function choicesOf(screen: Screen): Choices {
  const nodes = [screen.body, ...screen.under.map(one => one.node), ...screen.over.map(one => one.node)], all = groupsIn(nodes)
  const closable = new Set(nodes.flatMap(nodesIn).flatMap(one => [...(isStack(one) && one.folds ? heldBy(one).flatMap(nodesIn).filter(isKeeping) : []), ...one.over.flatMap(free => (free.opens ? nodesIn(free.node) : []))]).map(({ mark }) => mark))
  // What only the tree has around something is no element of the page.
  const isClosable = (node: Node): boolean => (node.mark === undefined ? heldBy(node).some(isClosable) : closable.has(node.mark))
  const within = (nodes: readonly Node[]) => (all.size ? [...groupsIn(nodes)] : [])
  const wholeIn = (nodes: readonly Node[]) => within(nodes).flatMap(([among, some]) => (some.length === all.get(among)?.length ? [among] : []))
  /** Those that these have as a whole, and none of `held` by itself. */
  const begun = (nodes: readonly Node[], held: readonly Node[]) => { const alone = new Set(held.flatMap(node => wholeIn([node]))); return wholeIn(nodes).filter(among => !alone.has(among)) }
  const givenTo = ({ gives = {} }: Use) => Object.values(gives).flatMap(gift => (gift.is === 'nodes' ? gift.nodes : []))
  return {
    across: nodes => begun(nodes, nodes),
    first: among => all.get(among)?.find(one => one.on)?.value ?? '',
    begunIn: node => begun([node], node.use?.is === undefined ? heldBy(node) : givenTo(node.use)),
    isTorn: node => within([node]).some(([among, some]) => some.length !== all.get(among)?.length),
    isClosable,
  }
}
