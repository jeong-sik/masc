// Pieces of Dart. A widget is a value that is made with others, and is written
// once all of it is known: only then it shows which part of it never changes,
// and how many lines it takes.
import { camel, type Code, indented, number, STEP, typeFor, UNSEEN } from '../code.ts'

/** What is always the same, as it is written. What is only known while the app runs. Or what is made with others. */
export type Dart = string | { readonly live: string } | Made
/** `Row(…)`, or `[…]` where it has no name. */
export interface Made { readonly name: string; readonly given: readonly (readonly [name: string, value: Dart])[]; readonly isConst: boolean; /** What it holds stands in the list around it while that is so. */ readonly when?: string }
export const live = (code: string): Dart => ({ live: code })
const isLive = (value: Dart): boolean => typeof value !== 'string' && ('live' in value || !value.isConst)
export const isMade = (value: Dart | undefined, name: string): value is Made => typeof value === 'object' && 'name' in value && value.name === name

type Named = Readonly<Record<string, Dart | undefined | false>>
const givenIn = (first: readonly Dart[], named: Named): Made['given'] => [...first.map(value => ['', value] as const), ...Object.entries(named).flatMap(([name, value]) => (value === undefined || value === false ? [] : [[name, value] as const]))]
/** Widgets that Flutter makes anew every time. */
const ANEW: ReadonlySet<string> = new Set(['Container', 'ConstrainedBox', 'Semantics'])
/** It is made once and for all where that can be said of all that it is given. `first` has no names. */
export function made(name: string, named: Named, first: readonly Dart[] = []): Made { const given = givenIn(first, named); return { name, given, isConst: !ANEW.has(name) && !given.some(([, value]) => isLive(value)) } }
export const listed = (all: readonly Dart[]): Made => made('', {}, all)
/** Things in a list that are only there while that is so. Nothing else in it hears of them before: a widget that shows nothing would still have space beside it. */
export const shownWhile = (when: string, all: readonly Dart[]): Made => ({ ...listed(all), isConst: false, when })
/** What a component is given, among the things that stand there with it. */
export const spread = (name: string): Dart => ({ live: `...${name}` })
/** Things that stand in something together. */
export function several(all: readonly Dart[]): Dart { const [only, second] = all; return typeof only === 'object' && 'live' in only && only.live.startsWith('...') && second === undefined ? live(only.live.slice(3)) : listed(all) }
export const has = (one: Made, name: string): boolean => one.given.some(([its]) => its === name)

const endsOf = ({ name, when }: Made): readonly [string, string] => (name ? [`${name}(`, ')'] : [when === undefined ? '[' : `if (${when}) ...[`, ']'])
/** What is made once and for all says so, unless something around it does. */
const signOf = (value: Dart, around: boolean): string => (!around && typeof value === 'object' && 'given' in value && value.isConst ? 'const ' : '')
const lines = new WeakMap<Made, string>(), tall = new WeakMap<Made, number>()
function short(value: Dart): string {
  if (typeof value === 'string') return value
  if ('live' in value) return value.live
  const known = lines.get(value)
  if (known !== undefined) return known
  const [open, close] = endsOf(value), line = `${open}${value.given.map(([name, one]) => `${name && `${name}: `}${signOf(one, value.isConst)}${short(one)}`).join(', ')}${close}`
  lines.set(value, line)
  return line
}
/** The longest line that is written where it can as well be several. */
const WIDE = 80
/** About where things stand that somebody asks the height of. */
const DEEP = 16
/** About how many lines it takes. */
export function linesIn(value: Dart): number {
  if (typeof value !== 'object' || 'live' in value) return 1
  const known = tall.get(value)
  if (known !== undefined) return known
  const all = short(value).length <= WIDE - DEEP ? 1 : 2 + value.given.reduce((sum, [, one]) => sum + linesIn(one), 0)
  tall.set(value, all)
  return all
}
const isList = (value: Dart): value is Made => typeof value === 'object' && 'given' in value && !value.name && value.given.length > 0
/** Where the one list is that a call is given, if that has no name and no more than one thing stands after it. It can begin right behind the name of the call. */
function listIn({ name, given }: Made): number {
  const at = given.findIndex(([, one]) => isList(one))
  return name && at >= 0 && at >= given.length - 2 && !given[at]![0] && !given.slice(at + 1).some(([, one]) => isList(one)) ? at : -1
}
/** What the formatter of Dart takes for no reason to give something more lines. */
const SMALL = /^(?:-?\d+(?:\.\d+)?|true|false|null)$/
/** How many things with a name it is given, and how many are in those, how many lists it holds, and whether it takes several lines however short it is. */
interface Held { readonly own: number; readonly inner: number; readonly lists: number; readonly isTall: boolean }
const held = new WeakMap<Made, Held>()
/** The formatter of Dart counts these, and gives a line of its own to each thing in a call that has names in names, and in a list that has lists or names. */
function heldIn(value: Made): Held {
  const known = held.get(value)
  if (known) return known
  const all = value.given.flatMap(([name, one]) => (typeof one === 'object' && 'given' in one ? [{ name, one, its: heldIn(one) }] : [])), sum = (of: (its: Held) => number) => all.reduce((n, { its }) => n + of(its), 0)
  const own = value.name ? value.given.filter(([name, one]) => name && !(typeof one === 'string' && SMALL.test(one))).length : 0, inner = sum(its => its.own + its.inner), lists = sum(its => its.lists) + all.filter(({ one }) => isList(one)).length
  const isTall = all.some(({ name, one }) => stands(one, name !== '')) || (value.name ? own > 0 && inner > 0 && own + inner > 2 && listIn(value) < 0 : lists > 0), found = { own, inner, lists, isTall }
  held.set(value, found)
  return found
}
/** Whether it takes several lines however short it is, as something that is given by a name or without one. */
const stands = (value: Made, isNamed: boolean): boolean => heldIn(value).isTall || (isNamed && isList(value) && value.given.length > 1 && heldIn(value).inner > 0)

interface Beside { readonly before?: string; readonly after?: string; readonly isConst?: boolean; readonly isNamed?: boolean; readonly deep?: number }
/** The lines of a value that stands so far from the side, with what stands before it and after it. */
export function written(value: Dart, { before = '', after = '', isConst = false, isNamed = false, deep = 0 }: Beside = {}): string[] {
  const head = before + signOf(value, isConst), line = head + short(value) + after
  if (typeof value !== 'object' || 'live' in value || !value.given.length || (line.length + deep <= WIDE && !stands(value, isNamed))) return [line]
  const [open, close] = endsOf(value), at = listIn(value)
  if (at >= 0) {
    const sayOf = ([name, one]: Made['given'][number]) => `${name && `${name}: `}${signOf(one, value.isConst)}${short(one)}`, first = value.given.slice(0, at), last = value.given.slice(at + 1)
    const lines = written(value.given[at]![1], { before: head + open + first.map(one => `${sayOf(one)}, `).join(''), after: last.map(one => `, ${sayOf(one)}`).join('') + close + after, isConst: value.isConst, deep })
    const isShort = [lines[0]!, lines.at(-1)!].every(line => line.length + deep <= WIDE), isFlat = ![...first, ...last].some(([name, one]) => typeof one === 'object' && 'given' in one && stands(one, name !== ''))
    if (lines.length > 1 && isShort && isFlat) return lines
  }
  return [head + open, ...value.given.flatMap(([name, one]) => indented(written(one, { before: name && `${name}: `, after: ',', isConst: value.isConst, isNamed: name !== '', deep: deep + STEP.length }))), close + after]
}
/** `return …;` in a function that stands so far from the side. */
export const returned = (value: Dart, deep: number): Code => written(value, { before: 'return ', after: ';', deep })

const HEX = 16
export const quoted = (text: string): string => `'${text.replace(/[\\'$]/g, sign => `\\${sign}`).replaceAll('\n', '\\n').replace(UNSEEN, sign => `\\u{${sign.codePointAt(0)!.toString(HEX).toUpperCase()}}`)}'`
const NAME = /^\w+$/, GOES_ON = /^\w/
/** A string that has something else put into it. A name ends where no letter follows it. */
export const templated = (pieces: readonly (string | { readonly is: string })[]): string => `'${pieces.map((piece, i) => {
  if (typeof piece === 'string') return quoted(piece).slice(1, -1)
  const next = pieces[i + 1]
  return NAME.test(piece.is) && !(typeof next === 'string' && GOES_ON.test(next)) ? `$${piece.is}` : `\${${piece.is}}`
}).join('')}'`
/** Without a point where it needs none. */
export const px = number

/** Words that Dart keeps for itself, and what every widget has by that name already. */
const WORDS: ReadonlySet<string> = new Set('assert break build case catch class const context continue default do else enum extends false final finally for hashCode if in is key new null rethrow return runtimeType super switch this throw toString true try var void while with'.split(' '))
/** Dart takes no other letters for a name. */
const PLAIN = /^[A-Za-z]\w*$/
/** What an author called something, as the name of a value. None for one that Dart has no letters for. */
export const nameFor = (called: string): string | undefined => { const name = camel(called); return name === undefined || !PLAIN.test(name) ? undefined : WORDS.has(name) ? `${name}One` : name }
/** The same as the name of a widget. Those begin with a capital. */
export const widgetFor = (called: string): string | undefined => (camel(called) !== undefined && PLAIN.test(typeFor(called)) ? typeFor(called) : undefined)
/** Files and packages are called in small letters, with a line between the words. */
export const snaked = (name: string): string => name.replace(/(?<=[a-z\d])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/g, '_').replace(/[^A-Za-z\d]+/g, '_').toLowerCase()
/** What an app depends on. No app can depend on a package of its own name, and an app is often called as its design is. */
export const packageFor = (design: string): string => `${snaked(design)}_design`

/** The text of a file. */
export const filed = (code: Code): string => `${code.join('\n')}\n`
