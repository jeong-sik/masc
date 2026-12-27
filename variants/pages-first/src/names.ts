// The names a sheet uses, held against the names its foundation decides. A
// sheet that uses only names its foundation has can wear another foundation
// with the same names.
import { cssName } from './css.ts'
import { type Foundation, needsOf, SCREEN } from './foundation.ts'

// A name can have letters of any script, such as --바탕. One is read from its
// beginning alone: a long line of dashes would be read again from each of them.
const USED = /var\(\s*(--[\w\u0080-\uffff-]+)/g
const SET = /(?<![\w\u0080-\uffff-])(--[\w\u0080-\uffff-]+)\s*:/g

const every = (text: string, pattern: RegExp) => new Set([...text.matchAll(pattern)].map(m => m[1]!))
/** The custom properties that a text asks for. */
export const usedIn = (text: string): ReadonlySet<string> => every(text, USED)

/** The custom properties that nothing gives a value: neither a line of the foundation nor the sheet, and none of `given`, which this program puts there. */
export function unnamed(sheet: string, foundation: Foundation | undefined, given: readonly string[] = []): string[] {
  const decided = new Set([...given, ...foundation?.definitions.map(d => cssName(d.name)) ?? []]), own = every(sheet, SET)
  return [...usedIn(sheet)].filter(name => !decided.has(name) && !own.has(name))
}

/** The names that are decided and that nothing uses: no style of the page, no other name and no promise. In another foundation they would change nothing. */
export function unused(page: string, { definitions, promises }: Foundation): string[] {
  const styled = usedIn(page), needed = new Set([SCREEN, ...definitions.flatMap(needsOf), ...promises.flatMap(needsOf)])
  return definitions.map(d => d.name).filter(name => !styled.has(cssName(name)) && !needed.has(name))
}
