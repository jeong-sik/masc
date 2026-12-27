// Holds a foundation against a style sheet in the browser: whether each name
// looks the same in both.
import { writeFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { cssName, toCss } from '../src/css.ts'
import type { Browser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import type { Value } from '../src/expression.ts'
import { frameOf } from '../src/serve/draft.ts'
import { decided } from '../test/decided.ts'

const property = (value: Value): string => {
  switch (value.kind) {
    case 'colour': return 'background-color'
    case 'face': return 'font-family'
    case 'curve': return 'transition-timing-function'
    case 'shadow': return 'box-shadow'
    case 'number': return value.unit === '' ? 'flex-grow' : value.unit === 'ms' ? 'transition-duration' : value.unit === 'deg' ? 'rotate' : value.unit === '%' ? 'font-size' : 'margin-left'
  }
}
/** What these elements wear. Each colour is told by what it makes of white and of black. Runs inside the page. */
function worn(properties: readonly string[]): string[] {
  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const over = (under: string, css: string) => { for (const c of [under, css]) { cell.fillStyle = c; cell.fillRect(0, 0, 1, 1) } return [...cell.getImageData(0, 0, 1, 1).data].slice(0, 3).join(' ') }
  const plain = (text: string) => text.replace(/\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)/g, css => `${over('#fff', css)} ${over('#000', css)}`)
  const all = document.querySelectorAll('i')
  /** The curves that CSS has a word for, and the kinds of font, which some write in quotes and a foundation cannot. */
  const curves: Readonly<Record<string, string>> = { linear: '0, 0, 1, 1', ease: '0.25, 0.1, 0.25, 1', 'ease-in': '0.42, 0, 1, 1', 'ease-out': '0, 0, 0.58, 1', 'ease-in-out': '0.42, 0, 0.58, 1' }
  const same = (text: string) => (curves[text] ? `cubic-bezier(${curves[text]})` : text.replace(/"(serif|sans-serif|monospace|system-ui)"/g, '$1'))
  return properties.map((p, i) => same(plain(getComputedStyle(all[i]!).getPropertyValue(p))))
}
const NUMBER = /-?\d+(?:\.\d+)?(?:e-?\d+)?/g
/** One step of a colour, and less than a step of what a browser lays out in. */
const near = (a: string, b: string, p: string) => {
  const one = a.match(NUMBER) ?? [], two = b.match(NUMBER) ?? [], far = /color|shadow/.test(p) ? 1 : 0.02
  return a.replace(NUMBER, '#') === b.replace(NUMBER, '#') && one.every((n, i) => Math.abs(Number(n) - Number(two[i])) <= far)
}

/** An answer to a Keeper has room for 12,000 bytes, and tells of more than this. */
const MOST = 8_000
/** Keeps what is told of a lift in one answer, and says how long that is. */
export async function account(path: string, say: readonly string[]): Promise<string> {
  const text = say.join('\n'), bytes = Buffer.byteLength(text)
  await writeFile(path, `${text}\n`)
  if (bytes > MOST) throw new Error(`what is told of it has ${bytes} bytes`)
  return `${bytes} bytes told`
}

/** The last word of a script. It ends with 1 when something failed, and when there was nothing to look at: that is no proof of anything. */
export function ended(failed: number, all: number, what: string): void {
  console.log(`${failed} of ${all} ${what}`)
  if (failed || !all) process.exitCode = 1
}

export interface Screen { readonly frame: string; /** A style sheet, and what a page has to wear for it. */ readonly css: string; readonly wears: string }
/** `names` leads from a name of the foundation to the custom property of the style sheets. */
export async function heldAgainst(browser: Browser, foundation: string, names: ReadonlyMap<string, string>, screens: readonly Screen[]): Promise<{ readonly names: number; readonly held: number; readonly wrong: readonly string[] }> {
  const { read, values } = decided(foundation), wrong: string[] = []
  const asked = [...names].flatMap(([called, p]) => { const value = values.get(called)?.light; return value ? [{ called, p, is: property(value) }] : [] })
  const page = (style: string, wears: string, of: (a: (typeof asked)[number]) => string) => compose({ html: `<html ${wears}><head><style>${style}</style></head><body ${wears}><div style="font-size:16px">${asked.map(a => `<i style="${a.is}:var(${of(a)})"></i>`).join('')}</div></body></html>`, css: '', lang: 'en', parts: [], assets: new Map() }).drawn
  for (const { frame, css, wears } of screens) {
    const each: string[][] = []
    for (const html of [page(css, wears, a => a.p), page(toCss(read, values), '', a => cssName(a.called))]) {
      const drawing = await draw(browser, html)
      try { await drawing.see(frameOf(frame)); each.push(await drawing.run(worn, asked.map(a => a.is))) } finally { await drawing.close() }
    }
    asked.forEach((a, i) => { const [was = '', is = ''] = [each[0]![i], each[1]![i]]; if (!near(was, is, a.is)) wrong.push(`${frame} ${a.p} (${a.called}): ${was} is ${is}`) })
  }
  return { names: values.size, held: asked.length, wrong }
}
