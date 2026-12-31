// What somebody finds ticked on the page after each touch, in a browser: turns.json, for whoever touches the same things in an app.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

const html = await readFile('run/touched.html', 'utf8'), parts = await Promise.all((await readdir('run/touched')).map(async file => ({ name: basename(file, '.html'), html: await readFile(join('run/touched', file), 'utf8') })))
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, compose({ html, lang: 'ko', css: '', parts, assets: new Map() }).leaving(''))
await page.wants(frameOf('390'))
function ticked(touched: number) {
  const all = [...document.querySelectorAll<HTMLInputElement>('input[type="radio"], input[type="checkbox"]')]
  all[touched]?.click()
  return { labels: all.map(one => one.labels![0]!.textContent.trim()), on: all.map(one => one.checked) }
}
const begins = await page.run(ticked, -1), each = [...begins.labels.keys()], turns: { touch: string; on: readonly boolean[] }[] = []
for (const one of [...each, ...each.toReversed()]) turns.push({ touch: begins.labels[one]!, on: (await page.run(ticked, one)).on })
await writeFile(process.argv[2]!, JSON.stringify({ ...begins, turns }))
console.log(begins.labels.length, 'to tick,', turns.length, 'touches,', turns.filter(({ on }, i) => JSON.stringify(on) !== JSON.stringify((turns[i - 1] ?? begins).on)).length, 'of them change something')
await browser.close()
