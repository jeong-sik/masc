// A component in Kotlin: what it takes, and how somebody uses it.
import { capped, type Code, indented, remark } from '../code.ts'
import { ACTION } from '../parts.ts'
import type { Component, FieldKind, Gift, Made, Taken, Use } from '../screen.ts'
import { type Given, made, quoted, templated } from './code.ts'

/** The place that a component stands at, for a test. */
export const TOLD = 'told'
export const tapOf = (action: string): string => (action === ACTION ? 'onClick' : `on${capped(action)}`)
/** Of a tick there is whether it is on, and what hears of a change. What people write, and where they move a slider, is kept in a state that goes from hand to hand. */
export const isTick = (of: FieldKind): boolean => of === 'check' || of === 'one of'
/** So there is of a list what is chosen. */
export const isHeard = (of: FieldKind): boolean => isTick(of) || of === 'choice'
export const changeOf = (state: string, takes: readonly Taken[]): string => `onChange${takes.filter(one => one.is === 'state' && isHeard(one.of)).length > 1 ? capped(state) : ''}`

/** A Double says so by its point. */
const decimal = (n: number): string => (Number.isInteger(n) ? `${n}.0` : String(n))
/** What is around the things that a component shows inside, by the name of where. None where nothing there says how they are set. */
export type Scopes = ReadonlyMap<string, string | undefined>
interface Param { readonly name: string; readonly type: string; readonly otherwise?: string }
function paramsOf(taken: Taken, takes: readonly Taken[], scopes: Scopes): readonly Param[] {
  const { name } = taken
  switch (taken.is) {
    case 'words': return [{ name, type: 'String', ...(taken.otherwise === undefined ? {} : { otherwise: quoted(taken.otherwise) }) }]
    case 'number': return [{ name, type: taken.whole ? 'Int' : 'Double', ...(taken.otherwise === undefined ? {} : { otherwise: taken.whole ? String(taken.otherwise) : decimal(taken.otherwise) }) }]
    case 'state': return isHeard(taken.of) ? (type => [{ name, type }, { name: changeOf(name, takes), type: `(${type}) -> Unit` }])(isTick(taken.of) ? 'Boolean' : 'String') : [{ name, type: taken.of === 'range' ? 'SliderState' : 'TextFieldState' }]
    case 'action': return [{ name: tapOf(name), type: '() -> Unit', otherwise: '{}' }]
    case 'nodes': { const scope = scopes.get(name); return [{ name, type: `@Composable ${scope === undefined ? '' : `${scope}.`}() -> Unit` }] }
  }
}
/** What everybody has to give comes first, then the modifier, then what can be left out. What stands in it can be written after the call, so it is last. */
function rankOf(taken: Taken): number {
  switch (taken.is) {
    case 'words': case 'number': return taken.is === 'words' && taken.main ? 0 : taken.otherwise === undefined ? 1 : 4
    case 'state': return 2
    case 'nodes': return taken.main ? 6 : 3
    case 'action': return 5
  }
}
const LATE = 4
const inOrder = (all: readonly Taken[]): readonly Taken[] => all.toSorted((a, b) => rankOf(a) - rankOf(b))

export interface Drawn { readonly component: Component; readonly code: Code; readonly scopes: Scopes }
const WIDE = 100
export function functionOf({ component: { name, part, about, takes }, code, scopes }: Drawn, tells: boolean): Code {
  const all = inOrder(takes), of = (some: readonly Taken[]) => some.flatMap(one => paramsOf(one, takes, scopes))
  const params: readonly Param[] = [...of(all.filter(one => rankOf(one) < LATE)), { name: 'modifier', type: 'Modifier', otherwise: 'Modifier' }, ...(tells ? [{ name: TOLD, type: 'String', otherwise: '""' }] : []), ...of(all.filter(one => rankOf(one) >= LATE))]
  const said = params.map(one => `${one.name}: ${one.type}${one.otherwise === undefined ? '' : ` = ${one.otherwise}`}`), line = `fun ${name}(${said.join(', ')}) {`
  return [...remark(about, part), '@Composable', ...(line.length <= WIDE ? [line] : [`fun ${name}(`, ...indented(said.map(one => `${one},`)), ') {']), ...indented(code), '}']
}

/** Words as Kotlin has them: a string, or in a component what it is made of. */
export type Says = (text: string, made?: Made) => string
const isWhole = (name: string, takes: readonly Taken[]): boolean => takes.some(one => one.is === 'number' && one.name === name && one.whole)
/** `takes` are what that component is given. */
export const sayingBy = (takes: readonly Taken[]): Says => (text, made) => {
  const [only, more] = made ?? [], isNumber = (name: string) => takes.some(one => one.is === 'number' && one.name === name)
  if (!made) return quoted(text)
  if (typeof only === 'object' && more === undefined && !isNumber(only.takes)) return only.takes
  return templated(made.map(piece => (typeof piece === 'string' ? piece : { is: isNumber(piece.takes) && !isWhole(piece.takes, takes) ? `plain(${piece.takes})` : piece.takes })))
}

/** Where something is that somebody writes or chooses, with the lines that make it. */
export interface Kept { readonly before: Code; readonly now: string; /** What hears of a change, for a tick. */ readonly change?: string }
/** What is around one place of a component. */
export interface Calls {
  readonly use: Use
  readonly says: Says
  /** What the component around it takes. */
  readonly takes: readonly Taken[]
  readonly told: string | undefined
  readonly keeps: (gift: Extract<Gift, { is: 'state' }>, taken: Extract<Taken, { is: 'state' }>) => Kept
  readonly shows: (slot: string, gift: Extract<Gift, { is: 'nodes' }>) => Code
}
export function callOf({ name, takes: all }: Component, { use: { gives = {} }, says, takes, told, keeps, shows }: Calls): (modifier: Given) => Code {
  const early: Given[] = [], late: Given[] = [], before: string[] = []
  let held: Code | undefined
  for (const taken of inOrder(all)) {
    const gift = gives[taken.name], label = `${taken.name} =`, given = rankOf(taken) < LATE ? early : late
    if (gift?.is === 'words' && taken.is === 'words' && (gift.made || gift.text !== taken.otherwise)) given.push(`${taken.main ? '' : `${label} `}${says(gift.text, gift.made)}`)
    if (gift?.is === 'number' && taken.is === 'number' && (gift.by || gift.number !== taken.otherwise)) given.push(`${label} ${gift.by ? `${gift.by.takes}${!taken.whole && isWhole(gift.by.takes, takes) ? '.toDouble()' : ''}` : taken.whole ? gift.number : decimal(gift.number)}`)
    if (gift?.is === 'state' && taken.is === 'state') {
      const its = keeps(gift, taken)
      before.push(...its.before)
      given.push(`${label} ${its.now}`, its.change !== undefined && `${changeOf(taken.name, all)} = ${its.change}`)
    }
    if (gift?.is === 'action') given.push(`${tapOf(taken.name)} = ${tapOf(gift.does)}`)
    if (gift?.is === 'nodes' && taken.is === 'nodes') { const code = shows(taken.name, gift); if (taken.main) held = code; else given.push({ head: label, held: code }) }
  }
  return modifier => [...before, ...made(name, [...early, modifier, told !== undefined && `${TOLD} = ${told}`, ...late], held)]
}
