// What the page shows after each title that somebody presses on it, in a browser: turns.json, for whoever does the same in an app, and a picture of that title each time.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

const TITLES = ['메뉴', '몇 시에 여나요?', '맡아 두나요?', '오는 길', '지켜 주세요', '남은 빵', '쉬는 날', '배달', '주문', '포장', '묶음', '낱개', '단골', '오늘의 빵']
/** Every one goes to and fro twice, and the one that holds another stays open while that is pressed. */
const TURNS = TITLES.flatMap(at => (at === '묶음' ? [at, at, at] : at === '낱개' ? [at, at, at, at, '묶음'] : [at, at, at, at])), ABOVE = 60, BELOW = 130
const [told] = process.argv.slice(2), out = join(told!, '../titles')
const html = await readFile('run/pages/titles.html', 'utf8'), parts = await Promise.all((await readdir('run/parts/titles')).map(async file => ({ name: basename(file, '.html'), html: await readFile(join('run/parts/titles', file), 'utf8') })))
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, compose({ html, lang: 'ko', css: '', parts, assets: new Map() }).leaving(''))
await page.wants(frameOf('390'))
await page.see(frameOf('390'))
await mkdir(out, { recursive: true })
function after(at: string) {
  const titles = [...document.querySelectorAll('summary')], nameOf = (one: Element) => one.getAttribute('aria-label') ?? one.querySelector('b')?.textContent ?? one.textContent!.trim(), middle = (one: Element) => { const { x, y, width, height } = one.getBoundingClientRect(); return { x: x + width / 2, y: y + height / 2 } }
  titles.find(one => nameOf(one) === at)?.click()
  const isOpen = (one: Element) => (one.parentElement as HTMLDetailsElement).open, items = (one: Element) => [...one.parentElement!.querySelectorAll('p')], next = (one: Element) => { const it = one.parentElement!.nextElementSibling; return it?.matches('.next') ? [it] : [] }
  const isSeen = (one: Element) => one.checkVisibility({ contentVisibilityAuto: true }) && !one.parentElement!.closest('details:not([open])')
  return {
    open: Object.fromEntries(titles.map(one => [nameOf(one), isOpen(one)])), ticks: {}, items: Object.fromEntries(titles.map(one => [nameOf(one), items(one).filter(item => item.closest('details') === one.parentElement).map(item => item.textContent!)])),
    lies: Object.fromEntries(titles.map(one => [nameOf(one), Object.fromEntries([...items(one).filter(isSeen), ...next(one)].map(item => { const a = middle(one), b = middle(item); return [item.textContent!, { x: b.x - a.x, y: b.y - a.y, h: item.getBoundingClientRect().height }] }))])),
    next: Object.fromEntries(titles.map(one => [nameOf(one), next(one).map(item => item.textContent!)])), y: Object.fromEntries(titles.map(one => [nameOf(one), middle(one).y + scrollY])), high: document.documentElement.scrollHeight, title: document.querySelector('h1')!.textContent,
  }
}
const begins = await page.run(after, ''), turns: unknown[] = []
for (const [i, at] of TURNS.entries()) {
  const { open, ticks, lies, y, high } = await page.run(after, at)
  // What turns around has come to its end.
  await new Promise(done => setTimeout(done, 300))
  await page.run(() => scrollTo(0, 0))
  const top = Math.max(0, Math.round(y[at]!) - ABOVE), from = y[at]! - top
  await writeFile(join(out, `page.t${i}.webp`), await page.picture({ x: 0, y: top, width: 390, height: Math.min(ABOVE + BELOW, high - top) }, 3))
  turns.push({ what: 'press', at, open, ticks, lies, from, picture: `t${i}` })
}
await writeFile(told!, JSON.stringify({ ...begins, turns, shown: [] }, null, 1))
console.log(turns.length, 'turns;', JSON.stringify(begins.open), JSON.stringify(begins.lies))
await browser.close()
