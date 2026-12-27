// The props of a part: which name each attribute and slot gets, and what it takes.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { isElement, nodesOf } from '../../tree.ts'
import { type Kind, type Known, known, typedTag } from './attributes.ts'
import type { Lists } from './lists.ts'
import { attributesOf, type Components, type Hole, isWords, partAt, piecesOf } from './part.ts'

export interface Prop {
  readonly name: string
  readonly kind: Kind
  readonly type: string
  /** Its words when it is not given, if they are the same wherever it stands. */
  readonly otherwise: string | undefined
}
export interface Props {
  readonly given: ReadonlyMap<string, Prop>
  readonly slots: ReadonlyMap<string, string>
  /** By the slots that stand in a list: the prop that says which of the options there is chosen. */
  readonly chosen: ReadonlyMap<string, string>
}

// Words that cannot name a variable, and those that React keeps for itself.
const KEPT = new Set(('arguments await break case catch class const continue debugger default delete do else enum eval export extends false finally for function if implements import in ' +
  'instanceof interface let new null package private protected public return static super switch this throw true try typeof undefined var void while with yield children key ref').split(' '))
const inCapitals = (name: string) => name.replace(/[^a-z\d]+(\w?)/gi, (_, c: string) => c.toUpperCase())
/** A name in code that nothing else has. It can be the name of a file too, and many disks take Card and card for one. */
export function nameIn(taken: Set<string>, words: string, first: 'small' | 'capital'): string {
  const joined = inCapitals(words), start = joined.charAt(0), fit = (first === 'small' ? start.toLowerCase() : start.toUpperCase()) + joined.slice(1)
  let name = /^[a-z]/i.test(fit) && !KEPT.has(fit) ? fit : `${fit}_`.replace(/^(?=\d|_)/, first === 'small' ? 'a' : 'A')
  while (taken.has(name.toLowerCase())) name += '_'
  taken.add(name.toLowerCase())
  return name
}

/** What React calls an attribute here. A value that is written out is only where a field starts from. */
export function takenBy(element: Tree.Element, attribute: string): Known | undefined {
  const found = known(element.tagName, attribute)
  if (element.tagName !== 'input' || !found) return found
  return found.name === 'value' ? { ...found, name: 'defaultValue' } : found.name === 'checked' ? { ...found, name: 'defaultChecked' } : found
}

const WORDS = { kind: 'words', type: 'string' } as const
function typeOf(element: Tree.Element, attribute: string): Pick<Prop, 'kind' | 'type'> {
  const taken = takenBy(element, attribute)
  switch (taken?.kind) {
    case undefined: case 'words': return WORDS
    case 'switch': return { kind: 'switch', type: 'boolean' }
    case 'number': return { kind: 'number', type: 'number' }
    case 'style': return { kind: 'style', type: 'CSSProperties' }
    case 'choice': return { kind: 'choice', type: `ComponentProps<'${typedTag(element.tagName) ?? 'div'}'>['${taken.name}']` }
  }
}

export const isNumber = (words: string): boolean => /^-?\d+(\.\d+)?$/.test(words)

/** Reads the props of a part. Those of the parts that it is built from decide what it hands on to them. */
export function openProps(components: Components, lists: Lists | undefined): (name: string) => Props {
  const read = new Map<string, Props>()
  const propsOf = (name: string): Props => {
    const before = read.get(name)
    if (before) return before
    const component = components.get(name)!, uses = new Map<string, (Pick<Prop, 'kind' | 'type'> & Pick<Hole, 'otherwise'>)[]>()
    const use = (text: string, alone: Pick<Prop, 'kind' | 'type'>) => {
      const pieces = piecesOf(text, component)
      for (const piece of pieces) if (typeof piece !== 'string') uses.set(piece.name, [...uses.get(piece.name) ?? [], { ...(pieces.length === 1 ? alone : WORDS), otherwise: piece.otherwise }])
    }
    for (const node of nodesOf(component.tree)) {
      if (isWords(node)) use(node.value, WORDS)
      else if (isElement(node)) for (const { name: attribute, value } of attributesOf(node)) {
        const part = partAt(components, node), inner = part && propsOf(part.name).given.get(attribute)
        // An attribute that another part has no word for does nothing there.
        if (inner || !part) use(value, inner ?? typeOf(node, attribute))
      }
    }
    const taken = new Set<string>()
    const given = new Map([...uses].map(([hole, all]) => {
      const { kind, type, otherwise } = all[0]!, same = all.every(u => u.otherwise === otherwise), fits = same && all.every(u => u.type === type) && (kind !== 'number' || otherwise === undefined || isNumber(otherwise))
      const name = hole === 'class' ? 'className' : hole === 'for' ? 'htmlFor' : hole
      return [hole, { name: nameIn(taken, name, 'small'), ...(fits ? { kind, type } : WORDS), otherwise: same ? otherwise : undefined }]
    }))
    const slots = new Map([...component.slots].map(slot => [slot, slot ? nameIn(taken, slot, 'small') : 'children']))
    const props: Props = { given, slots, chosen: new Map([...lists?.slotsOf(name) ?? []].map(slot => [slot, nameIn(taken, `${slot} default-value`, 'small')])) }
    read.set(name, props)
    return props
  }
  return propsOf
}
