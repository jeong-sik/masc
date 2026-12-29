// What a refusal tells of a text that an edit names and that is not there, or
// is there more than once. Whoever hears no more than that has to read the
// whole page again, although often a single value has become another one.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { compared, quoted } from './difference/say.ts'
import { few } from './few.ts'
import { spelled } from './spelled.ts'
import { declarations } from './syntax.ts'
import { isStyles, nodesOf } from './tree.ts'
import type { Values } from './values.ts'

interface Span { readonly from: number; readonly to: number }

/** Of a text that a refusal repeats. */
const MOST = 60
/** Letters of a text times letters of what is looked for in it. An edit can name a text of any length, and this many take less than a fifth of a second. */
const MOST_COMPARED = 2e7
/** Of the letters of a text. Two tags or two rules that have nothing to do with each other are often half the same, by the way they are written. */
const MOST_OFF = 1 / 3

const ESCAPES: Readonly<Record<string, string>> = { '\n': '\\n', '\r': '\\r', '\t': '\\t' }
const escaped = (sign: string) => ESCAPES[sign] ?? sign.split('').map(unit => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`).join('')
/** A text with the signs that do not show as a call can have them written: two texts that are apart by these alone would read the same. */
export const said = (text: string, most = MOST): string => quoted(text, most).replace(/[^\S ]|\p{DI}/gu, escaped)

/** What a letter that is the same takes off, so that of two stretches with as many changes the one with more of the text is taken. All of them together count less than one change. */
const SAME = 2 ** -25
/** A tag, or a sign that is written by its name, such as `&nbsp;`. */
const UNSEEN = /<[a-z/!][^>]*>|&#?\w+;/gi

/**
 * The stretch of a text that becomes `sought` with the fewest letters changed,
 * put in or left out. Whoever reads a page sees neither its space nor its tags,
 * so to pass over these counts nothing.
 */
function stretch(text: string, sought: string): Span & { readonly off: number; readonly isAlone: boolean } {
  const most = sought.length, weigh = (of: string) => Uint8Array.from({ length: of.length }, (_, i) => (/\s/.test(of[i]!) ? 0 : 1)), weights = weigh(text), wanted = weigh(sought)
  const letters = Uint16Array.from({ length: most }, (_, i) => sought.charCodeAt(i)), unseen = new Map([...text.matchAll(UNSEEN)].map(({ index, 0: all }) => [index, index + all.length]))
  // For each beginning of `sought`: what the best stretch costs that ends here, and where it begins. The same from before the tag that is open.
  const costs = new Float64Array(most + 1), begins = new Uint32Array(most + 1), before = { costs: new Float64Array(most + 1), begins: new Uint32Array(most + 1) }
  for (let i = 1; i <= most; i++) costs[i] = costs[i - 1]! + wanted[i - 1]!
  let best = { from: 0, to: 0, off: Infinity, cost: Infinity }, isAlone = true, ends: number | undefined
  for (let at = 0; at < text.length; at++) {
    if (unseen.has(at)) { ends = unseen.get(at); before.costs.set(costs); before.begins.set(begins) }
    const letter = text.charCodeAt(at), weight = weights[at]!
    let cost = costs[0]!, begin = begins[0]!
    begins[0] = at + 1
    for (let i = 1; i <= most; i++) {
      const changed = cost + (letters[i - 1] === letter ? -SAME : 1), passed = costs[i]! + weight, left = costs[i - 1]! + wanted[i - 1]!, least = Math.min(changed, passed, left)
      const from = least === changed ? begin : least === passed ? begins[i]! : begins[i - 1]!
      cost = costs[i]!; begin = begins[i]!
      costs[i] = least; begins[i] = from
    }
    if (at + 1 === ends) for (let i = 1; i <= most; i++) if (before.costs[i]! < costs[i]!) { costs[i] = before.costs[i]!; begins[i] = before.begins[i]! }
    const found = { from: begins[most]!, to: at + 1, off: Math.ceil(costs[most]!), cost: costs[most]! }
    if (found.off < best.off) isAlone = true
    else if (found.off === best.off && found.from >= best.to) {
      const one = text.slice(best.from, best.to), other = text.slice(found.from, found.to)
      // The same text can go on over a tag here, since that counts nothing.
      if (!one.startsWith(other) && !other.startsWith(one)) isAlone = false
    }
    if (found.cost < best.cost) best = found
  }
  return { ...best, isAlone }
}

/**
 * What stands in a text where it is most like `old`, and both where they part,
 * as they are told. Nothing where another text is as near, such as one more
 * padding: neither of them is what somebody remembers.
 *
 * With the values of its names, a text that has them where `old` has the values
 * comes before any that is like it by its letters. It is told to its end, since
 * the next edit has to name all of it.
 */
export function nearest(source: string, old: string, values?: Values): { readonly text: string; readonly has: string; readonly asks: string } | undefined {
  const [same, another] = values ? spelled(source, old, values) : []
  if (another !== undefined) return undefined
  if (same !== undefined) return { text: same, has: said(same, Infinity), asks: said(old) }
  const sought = old.trim().slice(0, MOST_COMPARED / source.length), { from, to, off, isAlone } = stretch(source, sought)
  if (off >= MOST_OFF * sought.replace(/\s/g, '').length || (off && !isAlone)) return undefined
  // The space before it was asked for as well.
  const start = Math.max(source.slice(0, from).trimEnd().length, from - old.length + old.trimStart().length), text = source.slice(start, to)
  // Where it ends earlier or with another letter, they part in what comes next too, and that is another text at each place.
  const goesOn = old.startsWith(text) || source[to - 1] !== old.trimEnd().at(-1)
  if (goesOn && source.includes(text, from + 1)) return undefined
  const [has, asks] = compared(goesOn ? source.slice(start, to + MOST) : text, old, MOST)
  return { text, has: said(has), asks: said(asks) }
}

interface Marked extends Span { readonly mark: string }
interface Text { readonly source: string; readonly tree: Tree.Node; readonly left: readonly Marked[] }

/** Where a text stands, as the next edit can name it: `, in e4 and e9`, or by the rule of a style sheet. That it is in the element that was named goes without saying. */
export function places({ source, tree, left }: Text, held: string, named?: Marked): string {
  const rules = [...nodesOf(tree)].filter(isStyles).flatMap(({ sourceCodeLocation: at }) => (at ? declarations(source.slice(at.startOffset, at.endOffset), 'sheet').map(d => ({ from: at.startOffset + d.from, to: at.startOffset + d.to, mark: [...d.within, ...d.selectors].join(' ') })) : []))
  const { from: first, to: last } = named ?? { from: 0, to: source.length }, all = new Set<string>()
  for (let from = source.indexOf(held, first); from >= 0 && from + held.length <= last; from = source.indexOf(held, from + 1)) {
    const to = from + held.length, [inner] = left.filter(e => e.from <= from && e.to >= to).sort((a, b) => a.to - a.from - (b.to - b.from))
    const holder = inner ?? rules.find(r => r.from < to && r.to > from)
    if (holder && holder.mark !== named?.mark) all.add(holder.mark)
  }
  return all.size ? `, in ${few([...all])}` : ''
}
