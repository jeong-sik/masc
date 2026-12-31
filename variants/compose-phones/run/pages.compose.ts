// Writes the example pages as modules of an Android app, the way a release has them, with where Chromium has everything at three widths.
import { existsSync } from 'node:fs'
import { appendFile, mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, dirname, extname, join } from 'node:path'
import { componentsOf } from '../src/carry/components/part.ts'
import { laidOn, nativeOf, phoneAmong } from '../src/carry/native.ts'
import { handed, SVG } from '../src/carry/pictures.ts'
import { type Asset, dataUrl } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox } from '../src/eyes/layout.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { nodesOf, type Screen } from '../src/native/screen.ts'
import { SCREEN_JSON } from '../src/native/tree.ts'
import { OTHER_WIDTHS } from '../src/native/widths.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out, ...names] = process.argv.slice(2) as [string, ...string[]], PHONE = phoneAmong([])!
const TYPES: Readonly<Record<string, string>> = { '.jpg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp', '.avif': 'image/avif', '.svg': SVG }
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
type Areas = Readonly<Record<string, Area>>
const areasIn = ({ mark, at, style, kids }: LayoutBox): Areas => (['transform', 'rotate', 'scale', 'translate'].some(move => style[move] !== undefined) ? {} : Object.assign(mark && at ? { [mark]: at } : {}, ...kids.map(kid => (isWords(kid) ? {} : areasIn(kid)))))
const put = async (file: string, data: string | Buffer) => { await mkdir(dirname(file), { recursive: true }); await writeFile(file, data) }
for (const name of names) {
  const page = [`run/${name}.html`, `scripts/phone/${name}.html`, `scripts/planted/${name}.html`].find(file => existsSync(file))!, folder = page.slice(0, -extname(page).length), html = await readFile(page, 'utf8'), to = join(out, name)
  const beside = existsSync(folder) ? (await readdir(folder)).toSorted() : [], isPart = (file: string) => extname(file) === '.html', parts = await Promise.all(beside.filter(isPart).map(async file => ({ name: basename(file, '.html'), html: await readFile(join(folder, file), 'utf8') })))
  const assets = new Map<string, Asset>(await Promise.all(beside.filter(file => !isPart(file)).map(async file => [file, { name: file, type: TYPES[extname(file)]!, data: await readFile(join(folder, file)) }] as const)))
  const job = { html, lang: 'ko', foundation: undefined, parts, assets, frames: [] }
  await fetcher.bring(wantedBy([html, ...parts.map(part => part.html)], new Map()))
  const laid = await laidOn(PHONE, frame => hand.layout(job, frame)), was = Object.fromEntries([PHONE.width, ...OTHER_WIDTHS].map((width, n) => [width, areasIn([laid.layout, ...laid.others][n]!)]))
  const { files, lost } = await nativeOf({
    name, phone: { ...laid, fonts: withCustomFound(fonts, []) }, source: { sheet: html, lang: job.lang, parts, components: componentsOf(parts, html).components }, values: undefined, tells: true,
    pictures: new Map([...assets.values()].map(({ name: file, type, data }) => [dataUrl(type, data), file])),
    svgs: new Map([...assets.values()].flatMap(one => (one.type === SVG ? [[one.name, handed(one.name, one).data.toString()] as const] : []))),
  })
  for (const { name: file, data } of assets.values()) await put(join(to, 'pictures', file), data)
  for (const [file, data] of files) if (/^(?:compose|fonts|pictures)\/|^build\.gradle\.kts$/.test(file)) await put(join(to, file), data)
  // What every view says of where it is goes to one place, which no release has.
  const pack = /^package (.+)$/m.exec(String(files.get('compose/DesignViews.kt')))![1]!
  await put(join(to, 'compose', 'Tells.kt'), `package ${pack}\n\nimport androidx.compose.ui.Modifier\nimport design.check.told\n\ninternal fun Modifier.tells(mark: String, wide: Boolean = true, high: Boolean = true): Modifier = told(mark, wide, high)\n`)
  await appendFile(join(to, 'build.gradle.kts'), '\ndependencies { implementation(project(":check")) }\n')
  await put(join(to, 'was.json'), JSON.stringify(was))
  await put(join(to, 'screen.json'), files.get(SCREEN_JSON)!)
  await put(join(to, 'words.json'), JSON.stringify(nodesOf(JSON.parse(String(files.get(SCREEN_JSON))) as Screen).flatMap(node => (node.is === 'words' && node.mark ? [node.mark] : []))))
  await put(join(to, 'lost.txt'), lost.filter(one => !/^(?:swift|react-native)\//.test(one.in)).map(({ in: file, what, outcome, say }) => `${file}: ${what}: ${outcome}. ${say}\n`).join(''))
  await put(join(to, 'was.390.webp'), (await hand.make({ ...job, frames: [PHONE] })).shown[0]!.picture)
  console.log(name, [...files].filter(([file]) => file.startsWith('compose/')).map(([file, text]) => `${file.slice(8)} ${String(text).split('\n').length}`).join(', '))
}
await browser.close()
