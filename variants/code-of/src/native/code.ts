// Pieces of code in any language, a line each.
export type Code = readonly string[]

export const STEP = '  '
export const indented = (code: Code): string[] => code.map(line => (line ? STEP + line : line))
/** `HStack {`, what stands in it, and its end. */
export const block = (head: string, held: Code, end = '}'): string[] => [`${head} {`, ...indented(held), end]

/** One of two, by what `when` says. */
export const either = (when: string, [is, isNot]: readonly [Code, Code]): string[] => [`if ${when} {`, ...indented(is), '} else {', ...indented(isNot), '}']

/** Letters that look like a usual space, or like nothing, and those that a string cannot hold as they are. Code has them by their numbers. */
export const UNSEEN = /[^\P{C}\n]|[^\P{Z} ]/gu
export const number = (n: number): string => String(Math.round(n * 100) / 100 || 0)
/** A part of a whole, of which a hundredth is a few points of a wide view. */
export const fine = (n: number): string => String(Math.round(n * 10000) / 10000 || 0)
export const thousandth = (n: number): string => String(Math.round(n * 1000) / 1000 || 0)
/** `padding(.leading, 4)`, without what says nothing. */
export const call = (name: string, given: readonly (string | false | undefined)[]): string => `${name}(${given.filter(Boolean).join(', ')})`

/** What an author called something, as a name that begins small, without what no language has in one, such as a raised 2. None for one that has no letter in it. */
export function camel(called: string): string | undefined {
  const words = called.normalize('NFC').split(/[^\p{L}\p{Nd}]+/u).filter(Boolean), [first = '', ...more] = words
  const name = (first[0] ?? '').toLowerCase() + first.slice(1) + more.map(w => w[0]!.toUpperCase() + w.slice(1)).join('')
  return /^\p{L}/u.test(name) ? name : undefined
}
/** No code begins a name with a digit, so one that does has a word before it. */
export const typeFor = (called: string): string => { const name = camel(called) ?? camel(`design ${called}`)!; return capped(name) }
export const capped = (name: string): string => name[0]!.toUpperCase() + name.slice(1)
/** What the code calls whether something is open, after the name of that. */
export const openedAs = (name: string | undefined): string => (name === undefined ? 'isOpen' : `is${capped(name)}Open`)
/** The same with nothing but plain letters. A release has no others in the name of a file, and Dart has none in any name. */
export const plainly = (name: string): string => name.replace(/[^ -~]+/g, '')
/** What stands above a component in a language that has remarks between signs: what its author says of it. */
export function remark(about: readonly string[], part: string): Code {
  // Kotlin takes the beginning of a remark inside of another for one more, which nothing ends.
  const [only = `\`${part}\` of the design.`, ...more] = about.flatMap(text => text.replaceAll('/*', '/ *').replaceAll('*/', '* /').split('\n').map(line => line.trim()))
  return more.length ? ['/**', ...[only, ...more].map(line => ` * ${line}`.trimEnd()), ' */'] : [`/** ${only} */`]
}
/** Gives every name once, and a number to those that come again. Many disks take Loaf and loaf for one file. */
export function naming(): (wanted: string) => string {
  const taken = new Set<string>()
  return wanted => {
    let name = wanted
    for (let n = 2; taken.has(name.toLowerCase()); n++) name = `${wanted}${n}`
    taken.add(name.toLowerCase())
    return name
  }
}

/** What the weights of a font are called. */
export const WEIGHTS: readonly (readonly [weight: number, name: string])[] = [[100, 'Thin'], [200, 'ExtraLight'], [300, 'Light'], [400, 'Regular'], [500, 'Medium'], [600, 'SemiBold'], [700, 'Bold'], [800, 'ExtraBold'], [900, 'Black']]
export const weightName = (weight: number): string => WEIGHTS.toSorted(([a], [b]) => Math.abs(a - weight) - Math.abs(b - weight))[0]![1]
