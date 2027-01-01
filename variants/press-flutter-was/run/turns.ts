// What the page shows after each thing that somebody does on it with a finger, in a browser: turns.json, for whoever does the same in an app.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

type Turn = readonly [what: string, at: string, offer?: string]
const TURNS: readonly Turn[] = [
  ['choose', '빵', '호밀빵'], ['choose', '받는 때', '저녁'], ['choose', '굽는 정도', '바싹'], ['choose', '포장', '상자'], ['choose', '배달', '집'], ['choose', '빵', '크루아상'], ['choose', '받는 때', '아침'],
  ['touch', '잘라 주세요'], ['touch', '버터'], ['touch', '딸기잼'], ['touch', '버터'], ['bar', '담기'], ['touch', '알림'], ['write', '찾기'],
]
const html = await readFile('run/pages/lists.html', 'utf8'), parts = await Promise.all((await readdir('run/parts/lists')).map(async file => ({ name: basename(file, '.html'), html: await readFile(join('run/parts/lists', file), 'utf8') })))
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, compose({ html, lang: 'ko', css: '', parts, assets: new Map() }).leaving(''))
await page.wants(frameOf('390'))
/** A finger reaches whatever is foremost where it lands, and a browser says what that is. */
function after(what: string, at: string, offer: string) {
  const nameOf = (one: HTMLSelectElement | HTMLInputElement) => one.getAttribute('aria-label') ?? [...one.labels![0]!.childNodes].filter(node => node.nodeType === 3).map(node => node.textContent).join('').trim()
  const middle = (one: Element) => { const { x, y, width, height } = one.getBoundingClientRect(); return { x: x + width / 2, y: y + height / 2 } }, reached = (one: Element) => { const { x, y } = middle(one); return document.elementFromPoint(x, y) as HTMLElement | null }
  const lists = [...document.querySelectorAll('select')], ticks = [...document.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')], sign = document.querySelector('.find svg')!
  const list = lists.find(one => nameOf(one) === at), tick = ticks.find(one => nameOf(one) === at)
  if (what === 'choose' && list && reached(list) === list && !list.disabled) list.selectedIndex = [...list.options].findIndex(one => one.label === offer)
  if (what === 'touch' && tick) reached(tick)?.click()
  if (what === 'write') reached(sign)?.focus()
  // The middle of a bar has nothing of its own, and something of the page lies behind it.
  if (what === 'bar') (document.elementFromPoint(innerWidth / 2, middle([...document.querySelectorAll('button')].find(one => one.textContent === at)!).y) as HTMLElement | null)?.click()
  return {
    lists: Object.fromEntries(lists.map(one => [nameOf(one), one.selectedOptions[0]!.label])), ticks: Object.fromEntries(ticks.map(one => [nameOf(one), one.checked])), writes: document.activeElement?.getAttribute('aria-label') ?? '',
    offers: Object.fromEntries(lists.map(one => [nameOf(one), [...one.options].map(one => one.label)])), title: document.querySelector('h1')!.textContent, above: document.querySelector('h1')!.getBoundingClientRect().y, sign: middle(sign),
  }
}
const begins = await page.run(after, '', '', ''), turns: unknown[] = []
for (const [what, at, offer = ''] of TURNS) { const { lists, ticks, writes } = await page.run(after, what, at, offer); turns.push({ what, at, offer, lists, ticks, writes }) }
await writeFile(process.argv[2]!, JSON.stringify({ ...begins, turns }, null, 1))
console.log(turns.length, 'turns;', JSON.stringify(begins))
await browser.close()
