// The names a sheet uses, held against the names its foundation decides. A
// sheet that uses only names its foundation has can wear another foundation
// with the same names.
import { cssName } from './css.ts'
import type { Foundation } from './foundation.ts'

// A name can have letters of any script, such as --바탕. One is read from its
// beginning alone: a long line of dashes would be read again from each of them.
const USED = /var\(\s*(--[\w\u0080-\uffff-]+)/g
const SET = /(?<![\w\u0080-\uffff-])(--[\w\u0080-\uffff-]+)\s*:/g

const every = (text: string, pattern: RegExp) => new Set([...text.matchAll(pattern)].map(m => m[1]!))

/** The custom properties that nothing gives a value: neither a line of the foundation nor the sheet. */
export function unnamed(sheet: string, foundation: Foundation | undefined): string[] {
  const decided = new Set(foundation?.definitions.map(d => cssName(d.name))), own = every(sheet, SET)
  return [...every(sheet, USED)].filter(name => !decided.has(name) && !own.has(name))
}
