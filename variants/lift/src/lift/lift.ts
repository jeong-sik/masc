// Reads a foundation off something that was made elsewhere, and tells all that
// it did not take along.
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Answers, Lift } from '../protocol.ts'
import { fromCss } from './css.ts'
import { fromPage } from './page.ts'

export type From = Lift['from']

function textOf(bytes: Uint8Array): string {
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes) }
  catch { return refuse('this is no text in UTF-8, so nothing was read; save it in UTF-8 and import it again') }
}

export async function lift(from: From, bytes: Uint8Array, name: string, lang: string, browser: Browser): Promise<Answers['lift']> {
  switch (from) {
    case 'page': return fromPage(textOf(bytes), name, lang, browser)
    case 'css': return fromCss(textOf(bytes), name, lang, browser)
    case 'tokens': case 'tailwind': case 'design.md': case 'picture': return refuse(`this program does not read ${from} yet; it reads a page or css`)
  }
}
