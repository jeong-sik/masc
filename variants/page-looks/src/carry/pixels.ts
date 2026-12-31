// A length in `rem` follows the html of the site that it comes to stand in, and
// that can have another size. What goes into a site of somebody else has it in
// pixels, as large as it was drawn.
import { plain } from '../css.ts'
import { declarations, deep, type Term, termsOf } from '../syntax.ts'

/** How large html is where nobody says it, and the units that say it without anything around. */
const USUAL = 16
const UNITS: Readonly<Record<string, number>> = { 'px': 1, '%': USUAL / 100, 'em': USUAL, 'rem': USUAL }
/** A selector that is about html itself. */
const ROOT = /^\s*(?:html|:root)(?![\w-])[^\s>+~]*\s*$/i

const sizeOf = (terms: readonly Term[]): number | undefined => {
  const size = terms.find(term => term.kind === 'number' && term.unit in UNITS)
  return size?.kind === 'number' ? size.value * UNITS[size.unit]! : undefined
}
/** How large `1rem` is in a page with these styles, or nothing where that is not one size on every screen. */
export function remIn(css: string): number | undefined {
  const said = declarations(css, 'sheet').filter(({ property, selectors }) => /^font(?:-size)?$/.test(property) && selectors.length === 1 && selectors[0]!.split(',').some(one => ROOT.test(one)))
  const sizes = said.map(({ terms, within }) => (within.length ? undefined : sizeOf(terms)))
  return sizes.length ? (sizes.includes(undefined) ? undefined : sizes.at(-1)) : USUAL
}

/** Styles with every `rem` in pixels. What a media query asks follows the browser, whatever the page says, so that stays. */
export function inPixels(source: string, rem: number): string {
  let text = '', at = 0, isAsking = false
  for (const term of deep(termsOf(source))) {
    if (term.kind === 'word' && /^@media$/i.test(term.text)) isAsking = true
    else if (term.kind === 'block' && term.open === '{') isAsking = false
    else if (!isAsking && term.kind === 'number' && term.unit === 'rem') { text += `${source.slice(at, term.from)}${plain(term.value * rem)}px`; at = term.to }
  }
  return text + source.slice(at)
}
