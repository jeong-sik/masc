// node run/css.ts OUT FOLDER: reads foundations off the style sheets of real design
// systems, that npm has put into FOLDER, and asks the browser of each value
// whether it is what the style sheet gives a page.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose } from '../src/compose.ts'
import { cssName, toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import type { Value } from '../src/expression.ts'
import { findBrowser } from '../src/find-browser.ts'
import { spelled } from '../src/lift/decisions.ts'
import { lift } from '../src/lift/lift.ts'
import { frameOf } from '../src/serve/draft.ts'
import { decided } from '../test/decided.ts'

const [out, folder] = process.argv.slice(2) as [string, string]
/** What a page has to wear for each, in the light and in the dark, said by hand. */
const SYSTEMS: readonly (readonly [name: string, file: string, light: string, dark?: string])[] = [
  ['mine', new URL('./tokens.css', import.meta.url).pathname, '', 'class="dark"'],
  ['open-props', 'open-props/open-props.min.css', '', ''],
  ['radix-blue', 'radix-ui-colors/blue.css', ''], ['radix-blue-dark', 'radix-ui-colors/blue-dark.css', 'class="dark"'],
  ['shoelace', 'shoelace-style-shoelace/dist/themes/light.css', ''], ['shoelace-dark', 'shoelace-style-shoelace/dist/themes/dark.css', 'class="sl-theme-dark"'],
  ['bootstrap', 'bootstrap/dist/css/bootstrap.css', '', 'data-bs-theme="dark"'], ['pico', 'picocss-pico/css/pico.css', '', 'data-theme="dark"'],
  ['polaris', 'shopify-polaris-tokens/dist/css/styles.css', '', 'class="p-theme-dark-experimental"'],
  ['primer', 'primer-primitives/dist/css/functional/themes/light.css', 'data-color-mode="light" data-light-theme="light"'],
  ['primer-type', 'primer-primitives/dist/css/functional/typography/typography.css', ''],
  ['salt', 'salt-ds-theme/css/theme.css', 'class="salt-theme" data-mode="light"', 'class="salt-theme" data-mode="dark"'],
]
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
  return properties.map((p, i) => plain(getComputedStyle(all[i]!).getPropertyValue(p)))
}
const NUMBER = /-?\d+(?:\.\d+)?(?:e-?\d+)?/g
/** One step of a colour, and less than a step of what a browser lays out in. */
const near = (a: string, b: string, p: string) => {
  const one = a.match(NUMBER) ?? [], two = b.match(NUMBER) ?? [], far = /color|shadow/.test(p) ? 1 : 0.02
  return a.replace(NUMBER, '#') === b.replace(NUMBER, '#') && one.every((n, i) => Math.abs(Number(n) - Number(two[i])) <= far)
}

const browser = await startBrowser((await findBrowser(undefined))!)
let failed = 0
for (const [name, file, light, dark] of SYSTEMS) {
  try {
    const css = await readFile(file.startsWith('/') ? file : join(folder, file), 'utf8'), began = performance.now()
    const { foundation, lost } = await lift('css', Buffer.from(css), name, 'en', browser), took = performance.now() - began
    await mkdir(join(out, 'css'), { recursive: true })
    await writeFile(join(out, 'css', `${name}.txt`), `${foundation}\n${lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n')}\n`)
    const { read, values } = decided(foundation), own = new Map([...css.matchAll(/--[\w-]+(?=\s*:)/g)].reverse().flatMap(([p]) => { const called = spelled(p); return called && values.has(called) ? [[called, p] as const] : [] }))
    const asked = [...own].map(([called, p]) => ({ called, p, is: property(values.get(called)!.light) }))
    const page = (style: string, wears: string, of: (a: (typeof asked)[number]) => string) => compose({ html: `<html ${wears}><head><style>${style}</style></head><body ${wears}><div style="font-size:16px">${asked.map(a => `<i style="${a.is}:var(${of(a)})"></i>`).join('')}</div></body></html>`, css: '', lang: 'en', parts: [], assets: new Map() }).drawn
    const frames = [['390', light], ['1440', light], ...(dark === undefined ? [] : [['1440 dark', dark] as const])] as const, wrong: string[] = []
    for (const [frame, wears] of frames) {
      const each: string[][] = []
      for (const html of [page(css, wears, a => a.p), page(toCss(read, values), '', a => cssName(a.called))]) {
        const drawing = await draw(browser, html)
        try { await drawing.see(frameOf(frame)); each.push(await drawing.run(worn, asked.map(a => a.is))) } finally { await drawing.close() }
      }
      asked.forEach((a, i) => { const [was = '', is = ''] = [each[0]![i], each[1]![i]]; if (!near(was, is, a.is)) wrong.push(`${frame} ${a.p}: ${was} is ${is}`) })
    }
    if (wrong.length) failed++
    console.log(`${wrong.length ? 'FAILED ' : ''}${name}: ${Math.round(took)} ms, ${values.size} names, ${asked.length} held against the style sheet on ${frames.length} screens, ${wrong.length} other than there`)
    for (const line of wrong.slice(0, 25)) console.log(`  ${line}`)
    for (const l of lost) console.log(`  - ${l.outcome}: ${l.what.slice(0, 260)}. ${l.say}`)
  } catch (problem) { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
console.log(`${failed} of ${SYSTEMS.length} style sheets failed`)
