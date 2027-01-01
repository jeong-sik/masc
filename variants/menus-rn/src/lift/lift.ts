// Reads a foundation off something that was made elsewhere, and tells all that
// it did not take along.
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Answers, Lift } from '../protocol.ts'
import { answerOf, type Lifted } from './account.ts'
import { fromCss } from './css.ts'
import { fromDesignMd } from './design-md.ts'
import { fromPage } from './page.ts'
import { coloursOf } from './picture.ts'
import { fromTailwind, holdsTheme } from './tailwind.ts'
import { fromTokens } from './tokens.ts'

export type From = Lift['from']

function textOf(bytes: Uint8Array): string {
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes) }
  catch { return refuse('this is no text in UTF-8, so nothing was read; save it in UTF-8 and import it again') }
}

function readAs(from: Exclude<From, 'picture'>, text: string, name: string, lang: string, browser: Browser): Promise<Lifted> {
  switch (from) {
    case 'page': return fromPage(text, name, lang, browser)
    // A style sheet for Tailwind is CSS to whoever has it, and has its values in a theme.
    case 'css': return (holdsTheme(text) ? fromTailwind : fromCss)(text, name, lang, browser)
    case 'tokens': return fromTokens(text, name, browser)
    case 'tailwind': return fromTailwind(text, name, lang, browser)
    case 'design.md': return fromDesignMd(text, name, browser)
  }
}

export async function lift(from: From, bytes: Uint8Array, name: string, lang: string, browser: Browser): Promise<Answers['lift']> {
  // A picture shows no names, and does not say what its colours are for. Nothing of it is a foundation yet.
  if (from === 'picture') return { say: await coloursOf(bytes, browser), lost: [] }
  return answerOf(await readAs(from, textOf(bytes), name, lang, browser))
}
