// node run/themes.ts OUT FOLDER: lets Tailwind itself make a style sheet of each
// of these themes, and asks the browser whether the foundation that was read off
// the theme says the same.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { spelled } from '../src/lift/decisions.ts'
import { lift } from '../src/lift/lift.ts'
import { readName } from '../src/lift/tailwind.ts'
import { account, ended, heldAgainst } from './held.ts'

const [out, folder] = process.argv.slice(2) as [string, string], here = new URL('.', import.meta.url).pathname
const FUMADOCS = 'fumadocs-ui/css', HERO = 'heroui-styles/dist/themes'
/** Files that make a theme together, in their order, and what a page wears for the dark. */
const THEMES: readonly (readonly [name: string, files: readonly string[], dark?: string])[] = [
  ['mine', [join(here, 'theme.css')], 'class="dark"'],
  ['tailwind', ['tailwindcss/theme.css']],
  ['fumadocs-ocean', [`${FUMADOCS}/lib/base.css`, `${FUMADOCS}/lib/default-colors.css`, `${FUMADOCS}/ocean.css`], 'class="dark"'],
  ['fumadocs-catppuccin', [`${FUMADOCS}/lib/base.css`, `${FUMADOCS}/lib/default-colors.css`, `${FUMADOCS}/catppuccin.css`], 'class="dark"'],
  ['flowbite', ['tailwindcss/theme.css', 'flowbite/src/themes/default.css'], 'class="dark"'],
  ['heroui', [`${HERO}/default/variables.css`, `${HERO}/shared/theme.css`], 'class="dark"'],
]
interface Tailwind { compile(css: string, options: object): Promise<{ build(classes: readonly string[]): string }> }
const { compile } = await import(pathToFileURL(join(folder, 'tailwindcss/dist/lib.mjs')).href) as Tailwind
/** Static themes have all their variables in the style sheet, and not only those that a class uses. Classes of files that are not here cannot be applied, and give no variable. Tailwind itself is there, since a theme goes into its layers. */
const compiled = async (source: string) => (await compile(source.replace(/@theme\b/g, '@theme static').replace(/@apply[^;}]*;?/g, ''), {
  base: folder, loadStylesheet: async (path: string, base: string) => ({ path, base, content: path === 'tailwindcss' ? await readFile(join(folder, 'tailwindcss/index.css'), 'utf8') : '' }), loadModule: async (path: string, base: string) => ({ path, base, module: () => {} }),
})).build([])

const browser = await startBrowser((await findBrowser(undefined))!)
const failed = new Set<string>()
await mkdir(join(out, 'themes'), { recursive: true })
for (const [name, files, dark] of THEMES) {
  try {
    const source = (await Promise.all(files.map(file => readFile(file.startsWith('/') ? file : join(folder, file), 'utf8')))).join('\n'), css = await compiled(source), began = performance.now()
    const { foundation = '', say, lost } = await lift('css', Buffer.from(source), name, 'en', browser), took = performance.now() - began
    await writeFile(join(out, 'themes', `${name}.css`), css)
    await writeFile(join(out, 'themes', `${name}.txt`), `${foundation}\n${lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n')}\n`)
    const size = await account(join(out, 'themes', `${name}.told.txt`), say)
    const own = new Map([...css.matchAll(/--[\w-]+(?=\s*:)/g)].flatMap(([p]) => [readName(p)?.name, spelled(p)].flatMap(called => (called ? [[called, p] as const] : []))))
    const screens = [{ frame: '390', css, wears: '' }, { frame: '1440', css, wears: '' }, ...(dark === undefined ? [] : [{ frame: '1440 dark', css, wears: dark }])]
    const { names, held, wrong } = await heldAgainst(browser, foundation, own, screens)
    if (wrong.length || !held) failed.add(name)
    console.log(`${wrong.length || !held ? 'FAILED ' : ''}${name}: ${Math.round(took)} ms, ${size}, ${names} names, ${held} held against what Tailwind made on ${screens.length} screens, ${wrong.length} other than there`)
    for (const line of wrong.slice(0, 200)) console.log(`  ${line}`)
    for (const l of lost) console.log(`  - ${l.outcome}: ${l.what.slice(0, 260)}. ${l.say}`)
  } catch (problem) { failed.add(name); console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
ended(failed.size, THEMES.length, 'themes failed')
