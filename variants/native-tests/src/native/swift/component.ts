// A component in Swift: what it takes, and how somebody uses it.
import { block, type Code, indented, typeFor } from '../code.ts'
import type { Component, FieldKind, Gift, Made, Taken, Use } from '../screen.ts'
import { quoted } from './code.ts'

export interface Views { readonly name: string; readonly code: Code }
/** The code of a component: its view, those that it needs a name for, and what it keeps by itself. */
export interface Drawn { readonly component: Component; readonly body: Code; readonly views: readonly Views[]; readonly states: readonly string[] }

const HELD: Readonly<Record<FieldKind, string>> = { 'text': 'String', 'long text': 'String', 'password': 'String', 'choice': 'String', 'other': 'String', 'check': 'Bool', 'one of': 'Bool', 'range': 'Double' }
/** What whoever uses a component calls the room that it fills. */
export const FILLS_BY = { width: 'isWide', height: 'isTall' } as const
/** The place that a component stands at, for a test. */
export const TOLD = 'told'
/** The type of what a component shows inside. */
const kindOf = ({ name, main }: Extract<Taken, { is: 'nodes' }>): string => (main ? 'Content' : `${typeFor(name)}Content`)

/** How it is kept, how somebody gives it, and what makes the one of the other. */
interface Param { readonly kept: string; readonly asks: string; readonly sets: string }
function paramOf(taken: Taken): Param {
  const { name } = taken, sets = `self.${name} = ${name}`
  switch (taken.is) {
    case 'words': return { kept: `private let ${name}: String`, asks: `${taken.main ? '_ ' : ''}${name}: String${taken.otherwise === undefined ? '' : ` = ${quoted(taken.otherwise)}`}`, sets }
    case 'number': { const type = taken.whole ? 'Int' : 'Double'; return { kept: `private let ${name}: ${type}`, asks: `${name}: ${type}${taken.otherwise === undefined ? '' : ` = ${taken.otherwise}`}`, sets } }
    case 'state': return { kept: `@Binding private var ${name}: ${HELD[taken.of]}`, asks: `${name}: Binding<${HELD[taken.of]}>`, sets: `_${name} = ${name}` }
    case 'action': return { kept: `private let ${name}: () -> Void`, asks: `${name}: @escaping () -> Void = {}`, sets }
    case 'nodes': return { kept: `private let ${name}: ${kindOf(taken)}`, asks: `@ViewBuilder ${name}: () -> ${kindOf(taken)}`, sets: `${sets}()` }
  }
}
/** What stands in it without a name comes first, then what else it says and has in it, then what it does, and last what it shows inside: that can be written after the call. */
const rankOf = (taken: Taken): number => (taken.is === 'nodes' ? 4 : taken.is === 'action' ? 3 : taken.is === 'state' ? 2 : taken.is === 'words' && taken.main ? 0 : 1)
const LATE = 3
const inOrder = (all: readonly Taken[]): readonly Taken[] => all.toSorted((a, b) => rankOf(a) - rankOf(b))

const WIDE = 120
/** `name(…)`, in one line or in one for each thing that is given. */
const calling = (name: string, given: readonly string[], end = ''): string[] => { const line = `${name}(${given.join(', ')})${end}`; return line.length <= WIDE ? [line] : [`${name}(`, ...indented(given.map((one, i) => (i < given.length - 1 ? `${one},` : one))), `)${end}`] }

/** The views that only the one around them knows. */
export const privately = (views: readonly Views[]): Code => views.toReversed().flatMap(({ name, code }) => ['', ...block(`private var ${name}: some View`, code)])

export function structOf({ component: { name, part, about, takes, fills }, body, views, states }: Drawn, tells: boolean): Code {
  const all = inOrder(takes), slots = all.filter(one => one.is === 'nodes'), generic = slots.length ? `<${slots.map(one => `${kindOf(one)}: View`).join(', ')}>` : ''
  const own: readonly Param[] = [
    ...all.filter(one => rankOf(one) < LATE).map(paramOf), ...fills.map(side => ({ kept: `private let ${FILLS_BY[side]}: Bool`, asks: `${FILLS_BY[side]}: Bool = false`, sets: `self.${FILLS_BY[side]} = ${FILLS_BY[side]}` })),
    ...(tells ? [{ kept: `private let ${TOLD}: String`, asks: `${TOLD}: String = ""`, sets: `self.${TOLD} = ${TOLD}` }] : []), ...all.filter(one => rankOf(one) >= LATE).map(paramOf),
  ]
  const keeps = [...own.map(one => one.kept), ...states], said = about.length ? about.flatMap(text => text.split('\n').map(line => `/// ${line.trim()}`.trimEnd())) : [`/// \`${part}\` of the design.`]
  return [...said, ...block(`public struct ${name}${generic}: View`, [
    ...keeps, ...(keeps.length ? [''] : []), ...(own.length ? [...calling('public init', own.map(one => one.asks), ' {'), ...indented(own.map(one => one.sets)), '}', ''] : ['public init() {}', '']),
    ...block('public var body: some View', body), ...privately(views),
  ])]
}

/** Words as Swift has them: a string, or in a component what it is made of. `takes` are what that component is given. */
export function wordsBy(takes: readonly Taken[]): (text: string, made?: Made) => string {
  const numbers = new Map(takes.flatMap(one => (one.is === 'number' ? [[one.name, one.whole] as const] : [])))
  return (text, made) => {
    const [only, more] = made ?? []
    if (!made) return quoted(text)
    if (typeof only === 'object' && more === undefined && !numbers.has(only.takes)) return only.takes
    return `"${made.map(one => (typeof one === 'string' ? quoted(one).slice(1, -1) : `\\(${numbers.get(one.takes) === false ? `String(plain: ${one.takes})` : one.takes})`)).join('')}"`
  }
}
/** A number that a component is given, where it can be a fraction. */
export const doubleOf = (name: string, takes: readonly Taken[]): string => (takes.some(one => one.is === 'number' && one.name === name && one.whole) ? `Double(${name})` : name)

/** What is around one place of a component. */
export interface Calls {
  readonly use: Use
  /** What the component around it takes. */
  readonly takes: readonly Taken[]
  /** The sides of its room that it fills there, where it does not do so by itself. */
  readonly fills: readonly ('width' | 'height')[]
  /** A name for what somebody types or chooses there. */
  readonly keeps: (gift: Extract<Gift, { is: 'state' }>, of: FieldKind) => string
  readonly shows: (slot: string, gift: Extract<Gift, { is: 'nodes' }>) => Code
  readonly told: string | undefined
}
export function callOf({ name, takes: all }: Component, { use: { gives = {} }, takes, fills, keeps, shows, told }: Calls): Code {
  const say = wordsBy(takes), args: string[] = [], late: string[] = [], slots: { readonly name: string; readonly code: Code }[] = []
  for (const taken of inOrder(all)) {
    const gift = gives[taken.name], label = `${taken.name}: `
    if (gift?.is === 'words' && taken.is === 'words' && (gift.made || gift.text !== taken.otherwise)) args.push(`${taken.main ? '' : label}${say(gift.text, gift.made)}`)
    if (gift?.is === 'number' && taken.is === 'number' && (gift.by || gift.number !== taken.otherwise)) args.push(`${label}${!gift.by ? gift.number : taken.whole ? gift.by.takes : doubleOf(gift.by.takes, takes)}`)
    if (gift?.is === 'state' && taken.is === 'state') args.push(`${label}$${gift.keeps ?? keeps(gift, taken.of)}`)
    if (gift?.is === 'action') late.push(`${label}${gift.does}`)
    if (gift?.is === 'nodes') slots.push({ name: taken.name, code: shows(taken.name, gift) })
  }
  args.push(...fills.map(side => `${FILLS_BY[side]}: true`), ...(told === undefined ? [] : [`${TOLD}: ${told}`]), ...late)
  const [first, ...more] = slots, head = first && !args.length ? [name] : calling(name, args)
  return first ? [...head.slice(0, -1), `${head.at(-1)} {`, ...indented(first.code), ...more.flatMap(slot => [`} ${slot.name}: {`, ...indented(slot.code)]), '}'] : head
}
