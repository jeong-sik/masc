// Where a finger lands on the links of a page and just beside them, and where each leads, as a browser says: turns.json, for whoever does the same in an app.
// `line` has the words of a link that has the line for itself, for a touch beside them on it, and `small` those of one that is so narrow that Android takes a touch beside it for it.
import { readFile, writeFile } from 'node:fs/promises'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

// The page of the release has the fonts of the design inside, as the app has. Without them every word stands elsewhere.
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, await readFile('/tmp/released/links/page.html', 'utf8'))
await page.wants(frameOf('390'))
function points(beside: number, least: number) {
  const title = document.querySelector('h1')!, all: unknown[] = []
  const put = (what: string, x: number, y: number, line = '', small = '') => {
    const found = document.elementFromPoint(x, y)?.closest('a[href]'), link = found?.getAttribute('aria-disabled') === 'true' ? null : found
    all.push({ what, x, y, to: link?.getAttribute('href') ?? '', words: link?.textContent ?? '', line, small })
  }
  for (const link of document.querySelectorAll('a[href]')) {
    const lines = [...link.getClientRects()].filter(one => one.width > 1), name = link.textContent!, first = lines[0]!, last = lines.at(-1)!, isNear = (one: DOMRect) => lines.length === 1 && one.width + 2 * beside < least
    let block = link.parentElement!
    while (getComputedStyle(block).display.startsWith('inline')) block = block.parentElement!
    lines.forEach((one, i) => put(`${name}${lines.length > 1 ? `, line ${i + 1}` : ''}`, one.x + one.width / 2, one.y + one.height / 2))
    if (first.x - beside > 0) put(`before ${name}`, first.x - beside, first.y + first.height / 2, '', isNear(first) ? name : '')
    if (last.right + beside < innerWidth) put(`after ${name}`, last.right + beside, last.y + last.height / 2, block.textContent === name ? name : '', isNear(last) ? name : '')
  }
  return { title: title.textContent, above: title.getBoundingClientRect().y, high: document.documentElement.scrollHeight, turns: all }
}
const told = await page.run(points, 12, 48)
await writeFile(process.argv[2]!, JSON.stringify(told, null, 1))
console.log(told.turns.length, 'turns;', told.high, 'px high')
await browser.close()
process.exit(0)
