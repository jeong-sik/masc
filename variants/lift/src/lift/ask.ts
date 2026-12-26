// What is asked of the browser about pieces of CSS. It knows every unit,
// function and space of colours, and it is the one that draws.
import type { Browser } from '../eyes/browser.ts'
import { USUAL_SCREEN } from '../values.ts'
import type { Statement } from './places.ts'
import { termsOf } from './syntax.ts'

/** The kinds of value that a text is tried as, each with one that nobody writes. */
const KINDS = {
  colour: ['<color>', 'oklab(0 9 9)'], number: ['<number>', '-98765'], length: ['<length>', '-98765px'],
  share: ['<percentage>', '-98765%'], time: ['<time>', '-98765s'],
} as const
/** What a text comes to as each kind of value that it is: a length in px, a time in seconds, a colour in OKLab. */
export type Come = Readonly<Partial<Record<keyof typeof KINDS, string>>>
export const kinds = Object.keys(KINDS)
/** By the text of any term, what the browser says of it. */
export type Comes = (text: string) => Come

/** A text, and each part of it where it has several. */
export const withParts = (text: string): string[] => { const terms = termsOf(text); return terms.length > 1 ? [text, ...terms.map(t => text.slice(t.from, t.to))] : [text] }
export function comesFrom(texts: readonly string[], come: readonly Come[]): Comes {
  const known = new Map(texts.map((text, i) => [text, come[i]] as const))
  return text => { const is = known.get(text); if (!is) throw new Error(`the browser was not asked about ${text}`); return is }
}

/** Which of these declarations the browser takes. It passes over the others, as if they were not there. */
export async function taken(browser: Browser, said: readonly Statement[]): Promise<boolean[]> {
  const page = await browser.open()
  try {
    return await page.run((all: readonly (readonly [string, string])[]) => all.map(([property, value]) => CSS.supports(property, value)),
      said.map(({ region, declaration: { property, value } }) => [property, region.text.slice(value.from, value.to)] as const))
  } finally { await page.close() }
}

/** The custom properties that `ask` tries a text with. */
export const tries: readonly PropertyDefinition[] = Object.entries(KINDS).map(([kind, [syntax, initialValue]]) => ({ name: `--come-${kind}`, syntax, initialValue, inherits: false }))
/** Tells the browser of custom properties, once for a page. Runs inside it. */
export function register(all: readonly PropertyDefinition[]): void { for (const one of all) CSS.registerProperty(one) }

/** What each of these texts comes to in the page as it is laid out now. Runs inside the page, and leaves it as it was. */
export function ask(texts: readonly string[], kinds: readonly string[]): Come[] {
  const host = document.createElement('div'), e = document.createElement('i')
  // The styles of the page do not reach in here.
  host.style.setProperty('display', 'none', 'important')
  host.attachShadow({ mode: 'open' }).append(e)
  document.body.append(host)
  const s = getComputedStyle(e), nothing = kinds.map(kind => s.getPropertyValue(`--come-${kind}`))
  const come = texts.map(text => {
    e.removeAttribute('style')
    // In OKLab a grey keeps the little colour that it has. OKLCH would call its hue none.
    for (const kind of kinds) e.style.setProperty(`--come-${kind}`, kind === 'colour' ? `oklab(from ${text} l a b / alpha)` : text)
    return Object.fromEntries(kinds.flatMap((kind, i) => { const is = s.getPropertyValue(`--come-${kind}`); return is === nothing[i] ? [] : [[kind, is] as const] }))
  })
  host.remove()
  return come
}

/** What these texts and their parts come to where there is no page around them, by the width of the screen. */
export async function askedAt(browser: Browser, texts: readonly string[], widths: readonly number[]): Promise<(width: number) => Comes> {
  const all = [...new Set(texts.flatMap(withParts))], page = await browser.open(), at = new Map<number, Comes>()
  try {
    await page.run(register, tries)
    for (const width of widths) {
      await page.call('Emulation.setDeviceMetricsOverride', { width, height: width, deviceScaleFactor: 1, mobile: false })
      at.set(width, comesFrom(all, await page.run(ask, all, kinds)))
    }
  } finally { await page.close() }
  return width => { const comes = at.get(width); if (!comes) throw new Error(`the browser was not asked at ${width}px`); return comes }
}
/** The same for texts that no width changes. */
export const askedAlone = async (browser: Browser, texts: readonly string[]): Promise<Comes> => (await askedAt(browser, texts, [USUAL_SCREEN.wide]))(USUAL_SCREEN.wide)
