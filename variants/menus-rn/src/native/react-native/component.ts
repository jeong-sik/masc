// A component in React Native: what it takes, and how somebody uses it.
import { capped, type Code, indented, remark } from '../code.ts'
import { ACTION } from '../parts.ts'
import type { Component, FieldKind, Gift, Made, Taken, Use } from '../screen.ts'
import { element, templated, quoted, returned, told, worded } from './code.ts'

/** What it is called there. What stands in it without a name is its children. */
const propOf = (taken: Taken): string => ('main' in taken && taken.main ? 'children' : taken.is === 'action' ? pressOf(taken.name) : taken.name)
const pressOf = (action: string): string => (action === ACTION ? 'onPress' : `on${capped(action)}`)
const isTicked = (of: FieldKind): boolean => of === 'check' || of === 'one of'
/** What hears of something else in a field. */
export const changeOf = (state: string, takes: readonly Taken[]): string => `onChange${takes.filter(one => one.is === 'state').length > 1 ? capped(state) : ''}`
/** What opens a list, which nothing here does by itself. */
export const openOf = (state: string, takes: readonly Taken[]): string => `onPress${takes.filter(one => one.is === 'action' || (one.is === 'state' && one.of === 'choice')).length > 1 ? capped(state) : ''}`

/** A component passes on what it has, and that can be nothing. */
const PRESS = '(() => void) | undefined'
interface Prop { readonly name: string; readonly type: string; readonly otherwise?: string; /** Nobody has to give it. */ readonly isFree?: true }
function propsOf(taken: Taken, takes: readonly Taken[]): readonly Prop[] {
  const name = propOf(taken)
  switch (taken.is) {
    case 'words': return [{ name, type: 'string', ...(taken.otherwise === undefined ? {} : { otherwise: quoted(taken.otherwise) }) }]
    case 'number': return [{ name, type: 'number', ...(taken.otherwise === undefined ? {} : { otherwise: String(taken.otherwise) }) }]
    case 'nodes': return [{ name, type: 'ReactNode' }]
    case 'action': return [{ name, type: PRESS, isFree: true }]
    case 'state': {
      if (taken.of === 'range') return [{ name, type: 'number' }]
      if (taken.of === 'choice') return [{ name, type: 'string' }, { name: openOf(taken.name, takes), type: PRESS, isFree: true }]
      const type = isTicked(taken.of) ? 'boolean' : 'string'
      return [{ name, type }, { name: changeOf(taken.name, takes), type: `(${name}: ${type}) => void` }]
    }
  }
}
/** What it says comes first, then what is in it, then what it does, and last what stands in it. */
const rankOf = (taken: Taken): number => (propOf(taken) === 'children' ? 3 : taken.is === 'action' ? 2 : taken.is === 'state' ? 1 : 0)
const LATE = 2
const inOrder = (all: readonly Taken[]): readonly Taken[] => all.toSorted((a, b) => rankOf(a) - rankOf(b))

/** The code of a component, what it keeps itself, and the kind of style that its outer view takes. */
export interface Drawn { readonly component: Component; readonly states: Code; readonly code: Code; readonly wears: 'ViewStyle' | 'TextStyle' | 'ImageStyle' }
const WIDE = 100
/** All the ways that a part looks. Those that take the same say so once. */
export function functionsOf(all: readonly Drawn[], tells: boolean): Code {
  const known = new Map<string, string>()
  return all.flatMap((one, i) => [...(i ? [''] : []), ...functionOf(one, tells, known)])
}
function functionOf({ component: { name, part, about, takes }, states, code, wears }: Drawn, tells: boolean, known: Map<string, string>): Code {
  const all = inOrder(takes), of = (some: readonly Taken[]) => some.flatMap(one => propsOf(one, takes))
  const props: readonly Prop[] = [...of(all.filter(one => rankOf(one) < LATE)), { name: 'style', type: `StyleProp<${wears}>`, isFree: true }, ...(tells ? [{ name: 'testID', type: 'string' }] : []), ...of(all.filter(one => rankOf(one) >= LATE))]
  const taken = props.map(one => (one.otherwise === undefined ? one.name : `${one.name} = ${one.otherwise}`))
  const typed = props.map(one => `readonly ${one.name}${one.isFree || one.otherwise !== undefined ? '?' : ''}: ${one.type}`), key = typed.join(), type = known.get(key) ?? `${name}Props`, isNew = !known.has(key), head = `export function ${name}({ ${taken.join(', ')} }: ${type}) {`
  known.set(key, type)
  return [
    ...(isNew ? [`export interface ${type} {`, ...indented(typed), '}'] : []),
    ...remark(about, part),
    ...(head.length <= WIDE ? [head] : [`export function ${name}({`, ...indented(taken.map(one => `${one},`)), `}: ${type}) {`]), ...indented([...states, ...returned(code)]), '}',
  ]
}

/** Words as the code has them, which in a component are made of what it is given. */
export interface Says { readonly shown: (text: string, made?: Made) => string; /** With its `=`. */ readonly given: (name: string, text: string, made?: Made) => string; readonly named: (takes: string) => string }
export function sayingBy(takes: readonly Taken[]): Says {
  const props = new Map(takes.map(one => [one.name, propOf(one)])), named = (name: string) => props.get(name) ?? name
  const valueOf = (made: Made): string => { const [first, more] = made; return typeof first === 'object' && more === undefined ? named(first.takes) : templated(made.map(piece => (typeof piece === 'string' ? piece : { is: named(piece.takes) }))) }
  return {
    named,
    shown: (text, made) => {
      if (!made) return worded(text)
      const plain = made.map(piece => (typeof piece === 'string' ? piece : 'x')).join('')
      return worded(plain) === plain ? made.map(piece => (typeof piece === 'string' ? piece : `{${named(piece.takes)}}`)).join('') : `{${valueOf(made)}}`
    },
    given: (name, text, made) => `${name}=${made ? `{${valueOf(made)}}` : told(text)}`,
  }
}

/** What is around one place of a component. */
export interface Calls {
  readonly use: Use
  readonly says: Says
  /** What the component around it takes. */
  readonly takes: readonly Taken[]
  readonly style: string | undefined
  readonly test: string | false
  /** What keeps what somebody types or chooses there, and what changes that. */
  readonly keeps: (gift: Extract<Gift, { is: 'state' }>, of: FieldKind) => { readonly now: string; readonly change: string }
  readonly shows: (slot: string, gift: Extract<Gift, { is: 'nodes' }>) => Code
}
export function callOf({ name, takes: all }: Component, { use: { gives = {} }, says, takes, style, test, keeps, shows }: Calls): Code {
  const early: (string | Code)[] = [], late: (string | Code)[] = []
  let held: Code = []
  for (const taken of inOrder(all)) {
    const gift = gives[taken.name], prop = propOf(taken)
    if (gift?.is === 'words' && taken.is === 'words') { if (prop === 'children') held = [says.shown(gift.text, gift.made)]; else if (gift.made || gift.text !== taken.otherwise) early.push(says.given(prop, gift.text, gift.made)) }
    if (gift?.is === 'number' && taken.is === 'number' && (gift.by || gift.number !== taken.otherwise)) early.push(`${prop}={${gift.by ? says.named(gift.by.takes) : gift.number}}`)
    if (gift?.is === 'state' && taken.is === 'state') {
      if (taken.of === 'range') early.push(`${prop}={${gift.keeps ?? (Number(gift.text) || 0)}}`)
      else if (taken.of === 'choice') early.push(gift.keeps === undefined ? says.given(prop, gift.text) : `${prop}={${gift.keeps}}`, ...(gift.keeps === undefined ? [] : [`${openOf(taken.name, all)}={${openOf(gift.keeps, takes)}}`]))
      else { const { now, change } = keeps(gift, taken.of); early.push(`${prop}={${now}}`, `${changeOf(taken.name, all)}={${change}}`) }
    }
    if (gift?.is === 'action') late.push(`${prop}={${pressOf(gift.does)}}`)
    if (gift?.is === 'nodes') {
      const code = shows(taken.name, gift), one = gift.nodes.length === 1 && code[0]?.startsWith('<') ? code : element('', [], code)
      if (prop === 'children') held = code
      else late.push(one.length > 1 ? [`${prop}={`, ...indented(one), '}'] : `${prop}={${one[0]}}`)
    }
  }
  return element(name, [...early, style, test, ...late], held)
}
