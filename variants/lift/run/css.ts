// node run/css.ts OUT FOLDER: reads foundations off the style sheets of real design
// systems, that npm has put into FOLDER, and asks the browser of each value
// whether it is what the style sheet gives a page.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { spelled } from '../src/lift/decisions.ts'
import { lift } from '../src/lift/lift.ts'
import { account, ended, heldAgainst } from './held.ts'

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

const browser = await startBrowser((await findBrowser(undefined))!)
const failed = new Set<string>()
await mkdir(join(out, 'css'), { recursive: true })
for (const [name, file, light, dark] of SYSTEMS) {
  try {
    const css = await readFile(file.startsWith('/') ? file : join(folder, file), 'utf8'), began = performance.now()
    const { foundation = '', say, lost } = await lift('css', Buffer.from(css), name, 'en', browser), took = performance.now() - began
    await writeFile(join(out, 'css', `${name}.txt`), `${foundation}\n${lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n')}\n`)
    const size = await account(join(out, 'css', `${name}.told.txt`), say)
    const own = new Map([...css.matchAll(/--[\w-]+(?=\s*:)/g)].reverse().flatMap(([p]) => { const called = spelled(p); return called ? [[called, p] as const] : [] }))
    const screens = [{ frame: '390', css, wears: light }, { frame: '1440', css, wears: light }, ...(dark === undefined ? [] : [{ frame: '1440 dark', css, wears: dark }])]
    const { names, held, wrong } = await heldAgainst(browser, foundation, own, screens)
    if (wrong.length || !held) failed.add(name)
    console.log(`${wrong.length || !held ? 'FAILED ' : ''}${name}: ${Math.round(took)} ms, ${size}, ${names} names, ${held} held against the style sheet on ${screens.length} screens, ${wrong.length} other than there`)
    for (const line of wrong.slice(0, 25)) console.log(`  ${line}`)
    for (const l of lost) console.log(`  - ${l.outcome}: ${l.what.slice(0, 260)}. ${l.say}`)
  } catch (problem) { failed.add(name); console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
ended(failed.size, SYSTEMS.length, 'style sheets failed')
