// Fields of which one is on at a time, such as the radios of one name.
import { naming } from './code.ts'
import { type Field, heldBy, type Node, nodesIn, type Screen, turned, withEach } from './screen.ts'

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

/** What code has to know of the groups on a screen, to keep once for each which of them is on. */
export interface Choices {
  /** The one that is on to begin with, if one is. */
  readonly first: (among: string) => string
  /** Whether it has some of a group, and others stand elsewhere. */
  readonly isTorn: (node: Node) => boolean
  /** The groups that these nodes have together, and none of them alone. */
  readonly across: (nodes: readonly Node[]) => readonly string[]
  /** Those that this node has as a whole, and nothing that it holds. A component is one thing, whatever stands in it. */
  readonly begunIn: (node: Node) => readonly string[]
}
export function choicesOf(screen: Screen): Choices {
  const all = groupsIn([screen.body, ...screen.under.map(one => one.node), ...screen.over.map(one => one.node)]), within = (nodes: readonly Node[]) => (all.size ? [...groupsIn(nodes)] : [])
  const wholeIn = (nodes: readonly Node[]) => within(nodes).flatMap(([among, some]) => (some.length === all.get(among)?.length ? [among] : []))
  const across: Choices['across'] = nodes => { const alone = new Set(nodes.flatMap(node => wholeIn([node]))); return wholeIn(nodes).filter(among => !alone.has(among)) }
  return {
    across,
    first: among => all.get(among)?.find(one => one.on)?.value ?? '',
    begunIn: node => (node.is === 'field' || node.use?.is !== undefined ? wholeIn([node]) : across(heldBy(node))),
    isTorn: node => within([node]).some(([among, some]) => some.length !== all.get(among)?.length),
  }
}
