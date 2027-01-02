// Pieces of TypeScript with elements in it, as React Native writes them.
import { camel, type Code, indented, UNSEEN } from '../code.ts'

/** Code that stands in a style as it is, such as the name of a colour. */
export class Said { readonly code: string; constructor(code: string) { this.code = code } }
/** Code that goes with what a component is given, so that no sheet can hold it. */
export class Live extends Said {}
export type Value = string | number | Said | readonly Value[] | { readonly [key: string]: Value }
export type Style = Readonly<Record<string, Value>>

/** Words of TypeScript, with those that a module keeps for itself, and what a file of ours calls its styles and what it takes from others. */
export const WORDS: ReadonlySet<string> = new Set('arguments await break case catch class const continue debugger default delete do else enum eval export extends false finally for function if implements import in instanceof interface let new null package private protected public return static super switch this throw true try typeof undefined var void while with yield require styles useSafeAreaInsets useState'.split(' '))
export const nameFor = (called: string): string | undefined => { const name = camel(called); return name !== undefined && WORDS.has(name) ? `${name}View` : name }
/** What a part cannot be called, because React Native has it, or a file that goes with every screen. */
export const NAMES: ReadonlySet<string> = new Set('Array Children Choice Folds Image ImageStyle KeyboardAvoidingView Math Modal Number Object Platform Pressable ReactNode ScrollView StatusBar String StyleProp StyleSheet SvgXml Switch Text TextInput TextProps TextStyle Tick Tiles View ViewProps ViewStyle Words'.split(' '))
/** What the files of a design give each other. No value in a view has one of these names. */
export const SHARED = ['colors', 'drawings', 'fonts', 'share'] as const

const spelled = (text: string): string => text.replaceAll('\n', '\\n').replace(UNSEEN, space => `\\u{${space.codePointAt(0)!.toString(16)}}`)
export const quoted = (text: string): string => `'${spelled(text.replace(/[\\']/g, '\\$&'))}'`
/** A string that has something else put into it. */
export const templated = (pieces: readonly (string | { readonly is: string })[]): string => `\`${pieces.map(piece => (typeof piece === 'string' ? spelled(piece.replace(/[\\`]|\$(?=\{)/g, '\\$&')) : `\${${piece.is}}`)).join('')}\``
const isName = (key: string) => /^[\p{L}_$][\p{L}\p{Nd}_$]*$/u.test(key)
export function valued(value: Value): string {
  if (value instanceof Said) return value.code
  // The part of a ratio that a hundredth leaves out is a few points of a wide view.
  if (typeof value === 'number') { const fine = Math.abs(value) < 10 ? 10000 : 100; return String(Math.round(value * fine) / fine || 0) }
  if (typeof value === 'string') return quoted(value)
  return Array.isArray(value) ? `[${value.map(valued).join(', ')}]` : `{ ${Object.entries(value).map(([key, one]) => `${isName(key) ? key : quoted(key)}: ${valued(one)}`).join(', ')} }`
}

/** Words between two elements. What means something there, or would be left out at the end of a line, is written as a string. */
export const worded = (text: string): string => (/[{}<>&\n]|^\s|\s$|\s{2}/.test(text) || text.search(UNSEEN) >= 0 ? `{${quoted(text)}}` : text)
/** What is given to an element as text. */
export const told = (text: string): string => (/["\\\n&]/.test(text) || text.search(UNSEEN) >= 0 ? `{${quoted(text)}}` : `"${text}"`)
export const giving = (name: string, value: Value): string => `${name}=${typeof value === 'string' ? told(value) : `{${valued(value)}}`}`
const SHORT = 100
/** An element with what stands in it: in one line where that is short. */
export function element(name: string, given: readonly (string | Code | false | undefined)[], held: Code = []): Code {
  const all = given.filter(one => one !== undefined && one !== false), head = [name, ...all].join(' '), [only, second] = held
  // Each thing that it is given has a line of its own where they are long together.
  const isLong = all.some(one => typeof one !== 'string') || (all.length > 1 && head.length > SHORT), opened = isLong ? [`<${name}`, ...indented(all.flat())] : undefined
  if (!held.length) return opened ? [...opened, '/>'] : [`<${head} />`]
  if (!opened && only !== undefined && second === undefined && !only.startsWith('<') && head.length + only.length < SHORT) return [`<${head}>${only}</${name}>`]
  return [...(opened ? [...opened, '>'] : [`<${head}>`]), ...indented(held), `</${name}>`]
}
/** One of two elements, by what `when` says. */
export function either(when: string, [is, isNot]: readonly [Code, Code]): Code {
  const line = `${when} ? ${is[0]} : ${isNot[0]}`
  return is.length === 1 && isNot.length === 1 && line.length <= SHORT ? [line] : [`${when} ? (`, ...indented(is), ') : (', ...indented(isNot), ')']
}
/** A value among the things that stand in an element. */
export const held = (value: Code): Code => value.map((line, i) => `${i ? '' : '{'}${line}${i < value.length - 1 ? '' : '}'}`)
/** What is given to an element as a function that makes one of what it is told. */
export function making(name: string, told: string, value: Code): string | Code {
  const [only = '', second] = value, head = `${name}={${told} =>`
  if (second === undefined) return `${head} ${only}}`
  return only.startsWith('<') ? [`${head} (`, ...indented(value), ')}'] : [head, ...indented(value), '}']
}
/** What a view gives back. */
export const returned = (code: Code): Code => (code.length === 1 ? [`return ${code[0]}`] : ['return (', ...indented(code), ')'])
