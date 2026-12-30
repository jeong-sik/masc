// Pieces of Swift, a line each.
export type Code = readonly string[]

export const STEP = '  '
export const indented = (code: Code): string[] => code.map(line => (line ? STEP + line : line))
/** `HStack {`, what stands in it, and its end. */
export const block = (head: string, held: Code): string[] => [`${head} {`, ...indented(held), '}']
/** What is done to a view stands below it: under its own end, or one step in where it ends in its first line. */
export function changed(view: Code, changes: Code): string[] {
  if (!changes.length) return [...view]
  return [...view, ...(view.length > 1 && /^[})]/.test(view.at(-1)!) ? changes : indented(changes))]
}

export const number = (n: number): string => String(Math.round(n * 100) / 100 || 0)
export const quoted = (text: string): string => `"${text.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n')}"`
/** `padding(.leading, 4)`, without what says nothing. */
export const call = (name: string, given: readonly (string | false | undefined)[]): string => `${name}(${given.filter(Boolean).join(', ')})`

const RESERVED = new Set(('as break case catch class continue default defer do else enum extension fallthrough false for func guard if import in init inout is let nil operator private protocol public repeat rethrows return self static struct subscript super switch throw throws true try typealias var where while'
  + ' body').split(' '))
/** What an author called something, as a name in Swift. None for one that has no letter in it. */
export function nameFor(called: string): string | undefined {
  const words = called.normalize('NFC').split(/[^\p{L}\p{N}]+/u).filter(Boolean), [first = '', ...more] = words
  const name = (first[0] ?? '').toLowerCase() + first.slice(1) + more.map(w => w[0]!.toUpperCase() + w.slice(1)).join('')
  return !/^\p{L}/u.test(name) ? undefined : RESERVED.has(name) ? `${name}View` : name
}
export const typeFor = (called: string): string => { const name = nameFor(called) ?? 'design'; return name[0]!.toUpperCase() + name.slice(1) }
/** Gives every name once, and a number to those that come again. */
export function naming(): (wanted: string) => string {
  const taken = new Map<string, number>()
  return wanted => { const many = (taken.get(wanted) ?? 0) + 1; taken.set(wanted, many); return many === 1 ? wanted : `${wanted}${many}` }
}
