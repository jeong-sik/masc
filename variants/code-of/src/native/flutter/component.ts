// A component in Dart: what it takes, how it is written as a widget, and how
// somebody uses it.
import { capped, type Code, indented, naming } from '../code.ts'
import { ACTION } from '../parts.ts'
import type { Component, FieldKind, Gift, Made as Pieces, Taken, Use } from '../screen.ts'
import { type Dart, listed, live, type Made, made, nameFor, px, quoted, returned, templated } from './code.ts'

/** The place that a component stands at, for a test. */
export const TOLD = 'told'
/** Whoever has one of these says what it shows, and hears what somebody makes of that. What people write is in a controller that goes from hand to hand. */
export const isShown = (of: FieldKind): boolean => of === 'check' || of === 'one of' || of === 'range' || of === 'choice'
const shownAs = (of: FieldKind): string => (of === 'range' ? 'double' : of === 'choice' ? 'String' : 'bool')

/** What the files of a design give each other. A component that called something of its own so could not ask for that any more. */
const SHARED: ReadonlySet<string> = new Set(['percent', 'plain', 'share'])
const ownFor = (called: string): string | undefined => { const name = nameFor(called); return name !== undefined && SHARED.has(name) ? `${name}One` : name }
/** What a component calls something that it is given, and what hears of a change of that. */
export interface Calling { readonly its: string; readonly change?: string }
/** The names by which Dart knows what a component takes. An author can use letters that no name has there, so some get one that such things usually have. */
export function callingsOf(takes: readonly Taken[]): ReadonlyMap<string, Calling> {
  const once = naming(), states = takes.flatMap(one => (one.is === 'state' ? [one] : [])), shown = states.filter(one => isShown(one.of)).length, isOneText = states.length - shown === 1
  return new Map(takes.map(one => {
    const own = ownFor(one.name), called = (wanted: string, change?: string): readonly [string, Calling] => [one.name, { its: once(wanted), ...(change ? { change: once(change) } : {}) }]
    switch (one.is) {
      case 'words': return called(own ?? 'text')
      case 'number': return called(own ?? 'value')
      case 'nodes': return called(one.main ? 'children' : own ?? 'children')
      case 'action': return called(one.name === ACTION ? 'onPressed' : `on${capped(own ?? 'pressed')}`)
      case 'state': {
        if (!isShown(one.of)) return called(isOneText || own === undefined ? 'controller' : `${own}Controller`)
        const its = own ?? (one.of === 'range' || one.of === 'choice' ? 'value' : 'isOn')
        return called(its, shown > 1 ? `on${capped(its)}Changed` : 'onChanged')
      }
    }
  }))
}

/** `isFirst` has no name where somebody gives it. Without `otherwise` everybody has to give it, unless it `isFree`. */
export interface Param { readonly name: string; readonly type: string; readonly otherwise?: string; readonly isFirst?: true; readonly isFree?: true }
function paramsOf(taken: Taken, { its: name, change }: Calling): readonly Param[] {
  switch (taken.is) {
    case 'words': return [{ name, type: 'String', ...(taken.main ? { isFirst: true as const } : {}), ...(taken.otherwise === undefined ? {} : { otherwise: quoted(taken.otherwise) }) }]
    case 'number': return [{ name, type: taken.whole ? 'int' : 'double', ...(taken.otherwise === undefined ? {} : { otherwise: String(taken.otherwise) }) }]
    case 'nodes': return [{ name, type: 'List<Widget>', otherwise: 'const []' }]
    case 'action': return [{ name, type: 'VoidCallback?', isFree: true }]
    case 'state': return isShown(taken.of) ? (type => [{ name, type }, { name: change!, type: `ValueChanged<${type}>` }])(shownAs(taken.of)) : [{ name, type: 'TextEditingController' }]
  }
}
/** What has no name comes first, then what everybody has to give, then what can be left out, and last what stands in it. */
function rankOf(taken: Taken): number {
  switch (taken.is) {
    case 'words': return taken.main ? 0 : taken.otherwise === undefined ? 1 : 3
    case 'number': return taken.otherwise === undefined ? 1 : 3
    case 'state': return 2
    case 'action': return 4
    case 'nodes': return taken.main ? 6 : 5
  }
}
const inOrder = (all: readonly Taken[]): readonly Taken[] => all.toSorted((a, b) => rankOf(a) - rankOf(b))

/** Something that a widget keeps while the app runs, and what lets go of it in the end. */
export interface Kept { readonly line: string; readonly letsGo?: string }
/** A class of widgets. One that keeps something has a State for that. */
export interface Widget { readonly name: string; readonly about?: Code; readonly params?: readonly Param[]; readonly body: Dart; readonly kept: readonly Kept[] }

const WIDE = 80
const saidIn = ({ name, otherwise, isFirst, isFree }: Param): string => `${isFirst || isFree || otherwise !== undefined ? '' : 'required '}this.${name}${otherwise === undefined ? '' : ` = ${otherwise}`}`
/** `const Card(this.text, {super.key, this.onPressed});` Nobody outside of its file has a key for one that begins with a line. */
function constructorOf(name: string, params: readonly Param[]): Code {
  const first = params.filter(one => one.isFirst).map(saidIn), more = [...(name.startsWith('_') ? [] : ['super.key']), ...params.filter(one => !one.isFirst).map(saidIn)]
  const line = `const ${name}(${[...first, ...(more.length ? [`{${more.join(', ')}}`] : [])].join(', ')});`
  if (line.length + 2 <= WIDE) return [line]
  return [first.length ? `const ${name}(` : `const ${name}({`, ...indented([...first.slice(0, -1).map(one => `${one},`), ...first.slice(-1).map(one => `${one}, {`), ...more.map(one => `${one},`)]), '});']
}
export function classOf({ name, about = [], params = [], body, kept }: Widget): Code {
  const head = [...constructorOf(name, params), ...(params.length ? ['', ...params.map(one => `final ${one.type} ${one.name};`)] : [])]
  const build = ['@override', 'Widget build(BuildContext context) {', ...indented(returned(body, 4)), '}']
  if (!kept.length) return [...about, `class ${name} extends StatelessWidget {`, ...indented([...head, '', ...build]), '}']
  const state = `${name.startsWith('_') ? name : `_${name}`}State`, ends = kept.flatMap(({ letsGo }) => (letsGo === undefined ? [] : [letsGo]))
  return [
    ...about, `class ${name} extends StatefulWidget {`, ...indented([...head, '', '@override', `State<${name}> createState() => ${state}();`]), '}', '',
    `class ${state} extends State<${name}> {`, ...indented([...kept.map(one => one.line), '', ...(ends.length ? ['@override', 'void dispose() {', ...indented([...ends, 'super.dispose();']), '}', ''] : []), ...build]), '}',
  ]
}

const CODE_OR_SIGN = /`[^`]*`|</g
/** What the author of a part says of it. A page of documentation would take what stands in angles for one of its own tags. */
const remarkOf = ({ about, part }: Component): Code => { const all = about.flatMap(text => text.split('\n').map(line => line.trim())); return (all.length ? all : [`\`${part}\` of the design.`]).map(line => `/// ${line.replace(CODE_OR_SIGN, found => (found === '<' ? '\\<' : found))}`.trimEnd()) }
export interface Drawn { readonly component: Component; readonly body: Dart; readonly kept: readonly Kept[] }
/** A component as a widget that others can use. */
export function widgetOf({ component, body, kept }: Drawn, tells: boolean): Code {
  const { name, takes } = component, callings = callingsOf(takes)
  return classOf({ name, about: remarkOf(component), params: [...inOrder(takes).flatMap(one => paramsOf(one, callings.get(one.name)!)), ...(tells ? [{ name: TOLD, type: 'String', otherwise: `''` }] : [])], body, kept })
}

/** Words as Dart has them: a string, or in a component what it is made of. */
export type Says = (text: string, made?: Pieces) => Dart
/** What a component is given, by the names that its author has for it. */
export interface Takes { readonly takes: readonly Taken[]; readonly callings: ReadonlyMap<string, Calling> }
export const nameIn = ({ callings }: Takes, name: string): string => callings.get(name)?.its ?? name
export const sayingBy = (own: Takes): Says => (text, pieces) => {
  if (!pieces) return quoted(text)
  const numberOf = (name: string) => own.takes.flatMap(one => (one.is === 'number' && one.name === name ? [one] : []))[0]
  const [only, more] = pieces
  if (typeof only === 'object' && more === undefined && !numberOf(only.takes)) return live(nameIn(own, only.takes))
  return live(templated(pieces.map(piece => (typeof piece === 'string' ? piece : { is: numberOf(piece.takes)?.whole === false ? `plain(${nameIn(own, piece.takes)})` : nameIn(own, piece.takes) }))))
}

/** Where something is that somebody writes or chooses, and what hears of a change. `Says` knows it by that name. */
export interface Now { readonly now: Dart; readonly change?: Dart; readonly name: string }
/** What is around one place of a component. */
export interface Calls {
  readonly use: Use
  readonly says: Says
  /** What the component around it takes. */
  readonly own: Takes
  readonly told: Dart | undefined
  readonly keeps: (gift: Extract<Gift, { is: 'state' }>, taken: Extract<Taken, { is: 'state' }>) => Now
  readonly shows: (slot: string, gift: Extract<Gift, { is: 'nodes' }>) => readonly Dart[]
}
export function callOf({ name, takes }: Component, { use: { gives = {} }, says, own, told, keeps, shows }: Calls): Made {
  const callings = callingsOf(takes), first: Dart[] = [], named: Record<string, Dart> = {}
  for (const taken of inOrder(takes)) {
    const gift = gives[taken.name], { its, change } = callings.get(taken.name)!
    if (gift?.is === 'words' && taken.is === 'words') { if (taken.main) first.push(says(gift.text, gift.made)); else if (gift.made || gift.text !== taken.otherwise) named[its] = says(gift.text, gift.made) }
    if (gift?.is === 'number' && taken.is === 'number' && (gift.by || gift.number !== taken.otherwise)) {
      const given = own.takes.find(one => one.name === gift.by?.takes), isWhole = given?.is === 'number' && given.whole
      named[its] = gift.by ? live(`${nameIn(own, gift.by.takes)}${!taken.whole && isWhole ? '.toDouble()' : ''}`) : taken.whole ? String(gift.number) : px(gift.number)
    }
    if (gift?.is === 'state' && taken.is === 'state') { const { now, change: hears } = keeps(gift, taken); named[its] = now; if (change && hears) named[change] = hears }
    if (gift?.is === 'action') named[its] = live(nameIn(own, gift.does))
    if (gift?.is === 'nodes' && gift.nodes.length) named[its] = listed(shows(taken.name, gift))
  }
  const { children, ...others } = named
  return made(name, { ...others, [TOLD]: told, children }, first)
}
