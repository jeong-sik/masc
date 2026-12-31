// What the styles of a draft ask of its parts in vain. The element of a part is
// not on the page, which has what the part draws there, and the style of a part
// stands in it once, for all the places of that part.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { HOLE } from './built.ts'
import { declarations, type Term, termsOf } from './syntax.ts'
import { attributeOf, isElement, isText, nodesOf } from './tree.ts'

export interface Vain {
  /** The element that has the name of a part, or what a place gives for a hole. */
  readonly asks: 'element' | 'hole'
  readonly name: string
  /** The part whose style it is, or nothing for a style of the sheet. */
  readonly of: string | undefined
}

/** The pseudo-classes that take selectors. Any other takes names of another kind. */
const TAKE_SELECTORS = new Set(['is', 'where', 'not', 'has', 'nth-child', 'nth-last-child'])

/** The names of elements in a selector, in small letters. */
function elementsOf(selector: string): string[] {
  const found: string[] = [], left: (readonly Term[])[] = [termsOf(selector)]
  for (let terms = left.pop(); terms; terms = left.pop()) terms.forEach((term, i, all) => {
    const before = all[i - 1], isPart = before?.kind === 'mark' && before.to === term.from && /[.:]/.test(before.text)
    if (term.kind === 'call' && TAKE_SELECTORS.has(term.name)) left.push(term.inside)
    // After a dot it is a class, and after a colon a state.
    else if (term.kind === 'word' && !isPart) found.push(term.text.toLowerCase())
  })
  return found
}

/** What the styles of a page ask of these parts, which stand on it. */
export function vainIn(page: Tree.Document, parts: readonly string[]): readonly Vain[] {
  const found = new Map<string, Vain>(), note = (one: Vain) => { found.set(JSON.stringify(one), one) }
  for (const node of nodesOf(page)) {
    if (!isElement(node) || node.tagName !== 'style') continue
    const css = node.childNodes.map(c => (isText(c) ? c.value : '')).join(''), of = attributeOf(node, 'data-part-style'), named = parts.filter(name => css.toLowerCase().includes(name))
    if (named.length) for (const name of new Set([...new Set(declarations(css, 'sheet').flatMap(d => d.selectors))].flatMap(elementsOf))) if (named.includes(name)) note({ asks: 'element', name, of })
    if (of !== undefined) for (const [, name = ''] of css.replace(/\/\*[^]*?\*\//g, ' ').matchAll(HOLE)) note({ asks: 'hole', name, of })
  }
  return [...found.values()]
}
