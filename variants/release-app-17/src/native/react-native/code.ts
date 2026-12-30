// Pieces of TypeScript with elements in it, as React Native writes them.
import { camel, type Code, indented, UNSEEN } from '../code.ts'

/** Code that stands in a style as it is, such as the name of a colour. */
export class Said { readonly code: string; constructor(code: string) { this.code = code } }
export type Value = string | number | Said | readonly Value[] | { readonly [key: string]: Value }
export type Style = Readonly<Record<string, Value>>

const RESERVED = new Set('await break case catch class const continue debugger default delete do else enum export extends false finally for function if import in instanceof let new null package return static super switch this throw true try typeof var void while with yield styles'.split(' '))
export const nameFor = (called: string): string | undefined => { const name = camel(called); return name !== undefined && RESERVED.has(name) ? `${name}View` : name }

export const quoted = (text: string): string => `'${text.replaceAll('\\', '\\\\').replaceAll("'", "\\'").replaceAll('\n', '\\n').replace(UNSEEN, space => `\\u${space.codePointAt(0)!.toString(16).padStart(4, '0')}`)}'`
const isName = (key: string) => /^[\p{L}_$][\p{L}\p{N}_$]*$/u.test(key)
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
const SHORT = 100
/** An element with what stands in it: in one line where that is short. */
export function element(name: string, given: readonly (string | false | undefined)[], held: Code = []): Code {
  const head = [name, ...given.filter(Boolean)].join(' '), [only, second] = held
  if (!held.length) return [`<${head} />`]
  if (only !== undefined && second === undefined && !only.startsWith('<') && head.length + only.length < SHORT) return [`<${head}>${only}</${name}>`]
  return [`<${head}>`, ...indented(held), `</${name}>`]
}
