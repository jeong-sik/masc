// Reads a foundation off something that was made elsewhere, and tells all that
// it did not take along.
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Answers, Lift } from '../protocol.ts'
import { fromCss } from './css.ts'
import { fromDesignMd } from './design-md.ts'
import { fromPage } from './page.ts'
import { fromTailwind, holdsTheme } from './tailwind.ts'
import { fromTokens } from './tokens.ts'

export type From = Lift['from']

function textOf(bytes: Uint8Array): string {
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes) }
  catch { return refuse('this is no text in UTF-8, so nothing was read; save it in UTF-8 and import it again') }
}

export async function lift(from: From, bytes: Uint8Array, name: string, lang: string, browser: Browser): Promise<Answers['lift']> {
  switch (from) {
    case 'page': return fromPage(textOf(bytes), name, lang, browser)
    // A style sheet for Tailwind is CSS to whoever has it, and has its values in a theme.
    case 'css': { const text = textOf(bytes); return (holdsTheme(text) ? fromTailwind : fromCss)(text, name, lang, browser) }
    case 'tokens': return fromTokens(textOf(bytes), name, browser)
    case 'tailwind': return fromTailwind(textOf(bytes), name, lang, browser)
    case 'design.md': return fromDesignMd(textOf(bytes), name, browser)
    case 'picture': return refuse(`this program does not read ${from} yet; it reads a page, css, tokens, tailwind or design.md`)
  }
}
