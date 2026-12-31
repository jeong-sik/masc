// A length in `rem` follows the html of the site that it comes to stand in, and
// that can have another size. What goes into a site of somebody else has it in
// pixels, as large as it was drawn.
import { plain } from '../css.ts'
import { deep, termsOf } from '../syntax.ts'

/** How large html is where nobody says it. */
export const USUAL = 16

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
