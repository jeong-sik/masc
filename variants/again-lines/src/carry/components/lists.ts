// Which option of a list is chosen. A page says that on the option, and React on
// the list, which takes the value of the option.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { slotOf } from '../../built.ts'
import { attributeOf, isElement, isPlain, isText, nodesOf } from '../../tree.ts'
import { type Component, type Components, partAt } from './part.ts'

type Inside = readonly Tree.ChildNode[]
interface Option extends Tree.Element { tagName: 'option' }
const isOption = (node: Tree.Node): node is Option => isPlain(node) && node.tagName === 'option'
const isChosen = (option: Tree.Element) => attributeOf(option, 'selected') !== undefined

/** What an option is known by: its value, or else its words without the space around them. */
export const valueOf = (option: Tree.Element): string =>
  attributeOf(option, 'value') ?? option.childNodes.map(n => (isText(n) ? n.value : '')).join('').replace(/[ \t\n\r\f]+/g, ' ').replace(/^ | $/g, '')

/** Where something goes that is given to a part: the name of a slot. */
export const goesTo = (node: Tree.ChildNode): string => (isElement(node) ? attributeOf(node, 'slot') ?? '' : '')

/** The options of a list that are chosen and the slots that can be given some, in their order. The last one counts. */
export const choosersIn = (inside: Inside, component: Component): readonly Tree.Element[] => inside.flatMap(node => {
  if (!isElement(node)) return []
  const slot = slotOf(node)
  if (slot !== undefined && component.slots.has(slot)) return [node]
  return isOption(node) ? [node].filter(isChosen) : choosersIn(node.childNodes, component)
})

export interface Lists {
  /** The slots of a part that stand in a list. */
  readonly slotsOf: (name: string) => ReadonlySet<string>
  /** What stands in the lists that an element makes: a select makes one, under no name, and a part one of what goes to each such slot. */
  readonly at: (element: Tree.Element) => ReadonlyMap<string, Inside>
}

/**
 * The lists of a design. There are none where React would choose another option
 * than the page does, and then each option says itself whether it is chosen. React
 * goes by that too, only with a warning to whoever builds the site.
 */
export function openLists(components: Components): Lists | undefined {
  const known = new Map<string, ReadonlySet<string>>()
  const listsIn = ({ tree }: Component): readonly Inside[] => [...nodesOf(tree)].filter(isElement).flatMap(e => [...at(e).values()])
  const slotsOf = (name: string): ReadonlySet<string> => {
    const component = components.get(name)!, slots = known.get(name) ?? new Set(listsIn(component).flatMap(inside => choosersIn(inside, component)).flatMap(one => slotOf(one) ?? []))
    known.set(name, slots)
    return slots
  }
  const at = (element: Tree.Element): ReadonlyMap<string, Inside> => {
    const part = partAt(components, element)
    if (part) return new Map([...slotsOf(part.name)].map(slot => [slot, element.childNodes.filter(child => goesTo(child) === slot)]))
    // Where several can be chosen, React takes more than one word.
    return new Map(isPlain(element) && element.tagName === 'select' && attributeOf(element, 'multiple') === undefined ? [['', element.childNodes]] : [])
  }
  const all = [...components.values()], told = new Set(all.flatMap(component => listsIn(component).flatMap(inside => {
    const options = inside.flatMap(n => [...nodesOf(n)]).filter(isOption)
    // React chooses the first one that is known by the word it is told.
    return choosersIn(inside, component).filter(one => (attributeOf(one, 'value') !== undefined || one.childNodes.every(isText)) && options.find(o => valueOf(o) === valueOf(one)) === one)
  })))
  return all.every(({ tree }) => [...nodesOf(tree)].every(n => !isOption(n) || !isChosen(n) || told.has(n))) ? { slotsOf, at } : undefined
}
