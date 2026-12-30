// Where Chromium has everything on the example pages that are built from parts, at three widths, to write code from without a browser.
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, extname, join } from 'node:path'
import { laidOn, phoneAmong } from '../src/carry/native.ts'
import type { Asset } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out, ...names] = process.argv.slice(2) as [string, ...string[]], PHONE = phoneAmong([])!
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })
for (const name of names) {
  const page = [`run/${name}.html`, `scripts/phone/${name}.html`, `scripts/planted/${name}.html`].find(file => existsSync(file))!, folder = page.slice(0, -extname(page).length), html = await readFile(page, 'utf8')
  const files = existsSync(folder) ? (await readdir(folder)).toSorted() : [], parts = await Promise.all(files.filter(file => extname(file) === '.html').map(async file => ({ name: basename(file, '.html'), html: await readFile(join(folder, file), 'utf8') })))
  const job = { html, lang: 'ko', foundation: undefined, parts, assets: new Map<string, Asset>(), frames: [] }
  await fetcher.bring(wantedBy([html, ...parts.map(part => part.html)], new Map()))
  const laid = await laidOn(PHONE, frame => hand.layout(job, frame)), made = await hand.make({ ...job, frames: [PHONE] })
  await writeFile(join(out, `${name}.json`), JSON.stringify({ name, html, lang: job.lang, parts, ...laid }))
  await writeFile(join(out, `${name}.390.webp`), made.shown[0]!.picture)
  console.log(name, parts.length, 'parts', JSON.stringify(laid.layout).length, 'letters of boxes')
}
await browser.close()
