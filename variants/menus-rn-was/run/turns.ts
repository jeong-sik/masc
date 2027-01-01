// What the page shows after each thing that somebody does on it with a finger, in a browser: turns.json, for whoever does the same in an app, and a picture of every menu while it is open.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

/** `over` touches the place of a box or of a title that something lies over. */
type Turn = readonly [what: 'press' | 'tick' | 'over' | 'scroll', at: string]
const TURNS: readonly Turn[] = [
  ['press', '메뉴'], ['over', '아침 배달'], ['over', '호밀빵 더 보기'], ['tick', '조용히 보기'], ['press', '메뉴'], ['press', '메뉴'], ['press', '메뉴'], ['tick', '아침 배달'],
  ['press', '호밀빵 더 보기'], ['over', '바게트 더 보기'], ['scroll', '호밀빵 더 보기'], ['press', '호밀빵 더 보기'], ['press', '바게트 더 보기'], ['press', '바게트 더 보기'],
  ['press', '치아바타 더 보기'], ['over', '봉투 빼기'], ['press', '치아바타 더 보기'], ['press', '지점'], ['press', '지점'], ['press', '정렬'], ['over', '식빵 고르기'], ['press', '정렬'], ['press', '크기'], ['press', '크기'],
  ['press', '식빵 고르기'], ['over', '옥수수빵 고르기'], ['press', '식빵 고르기'], ['press', '배달 안내'], ['tick', '배달 알림'], ['press', '배달 안내'], ['press', '배달 안내'], ['press', '배달 안내'], ['press', '몇 시에 여나요?'],
  ['press', '남은 빵 이야기'], ['tick', '나눔 알림'], ['press', '남은 빵 이야기'], ['press', '남은 빵 이야기'], ['press', '남은 빵 이야기'], ['press', '맡겨 둔 빵'], ['tick', '찾아갈 때 알림'], ['press', '맡겨 둔 빵'], ['press', '맡겨 둔 빵'], ['press', '오늘의 빵'], ['press', '오늘의 빵'],
]
const [told] = process.argv.slice(2), out = join(told!, '../menus')
const html = await readFile('run/pages/menus.html', 'utf8'), parts = await Promise.all((await readdir('run/parts/menus')).map(async file => ({ name: basename(file, '.html'), html: await readFile(join('run/parts/menus', file), 'utf8') })))
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, compose({ html, lang: 'ko', css: '', parts, assets: new Map() }).leaving(''))
await page.wants(frameOf('390'))
await page.see(frameOf('390'))
await mkdir(out, { recursive: true })
function after(what: string, at: string) {
  const nameOf = (one: Element) => one.getAttribute('aria-label') ?? one.textContent!.trim(), middle = (one: Element) => { const { x, y, width, height } = one.getBoundingClientRect(); return { x: x + width / 2, y: y + height / 2 } }
  const titles = [...document.querySelectorAll('summary')], ticks = [...document.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')], tickName = (one: Element) => nameOf(one.closest('label')!)
  const title = titles.find(one => nameOf(one) === at), tick = ticks.find(one => tickName(one) === at), aim = what === 'press' ? title : what === 'scroll' ? undefined : tick ?? title
  if (aim) {
    const { y } = middle(aim)
    if (y < 0 || y > innerHeight) aim.scrollIntoView({ block: 'center' })
    const is = middle(aim)
    let met = document.elementFromPoint(is.x, is.y)
    // A drawing cannot be clicked from here, and what it stands in can.
    while (met && !(met instanceof HTMLElement)) met = met.parentElement
    if (met && !met.closest('a')) met.click()
  }
  const isOpen = (one: Element) => (one.parentElement as HTMLDetailsElement).open
  const items = (one: Element) => [...one.parentElement!.querySelectorAll('a, button, p, input[type="checkbox"]')], called = (one: Element) => (one instanceof HTMLInputElement ? tickName(one) : nameOf(one))
  return {
    open: Object.fromEntries(titles.map(one => [nameOf(one), isOpen(one)])), ticks: Object.fromEntries(ticks.map(one => [tickName(one), one.checked])),
    items: Object.fromEntries(titles.map(one => [nameOf(one), items(one).map(called)])),
    lies: Object.fromEntries(titles.filter(isOpen).map(one => [nameOf(one), Object.fromEntries(items(one).map(item => { const a = middle(one), b = middle(item); return [called(item), { x: b.x - a.x, y: b.y - a.y, h: item.getBoundingClientRect().height }] }))])),
    boxes: Object.fromEntries(titles.filter(isOpen).flatMap(one => { const box = one.nextElementSibling; if (!box || getComputedStyle(box).position !== 'absolute') return []; const a = middle(one), { x, y, width, height } = box.getBoundingClientRect(); return [[nameOf(one), { left: a.x, x: x - a.x, y: y - a.y, w: width, h: height, round: parseFloat(getComputedStyle(box).borderTopLeftRadius) }]] })),
    y: Object.fromEntries(titles.map(one => [nameOf(one), middle(one).y + scrollY])), high: document.documentElement.scrollHeight, title: document.querySelector('h1')!.textContent,
  }
}
const begins = await page.run(after, '', ''), turns: unknown[] = [], drawn: Record<string, unknown> = {}, shown = new Set<string>()
for (const [what, at] of TURNS) {
  const { open, ticks, lies, boxes, y, high } = await page.run(after, what, at)
  turns.push({ what, at, open, ticks, lies, boxes })
  if (what === 'press' && open[at] && !shown.has(at)) {
    shown.add(at)
    await page.run(() => scrollTo(0, 0))
    const top = Math.max(0, Math.round(y[at]!) - 90)
    drawn[`open${shown.size}`] = { at, y: y[at]! - top, ...boxes[at] }
    await writeFile(join(out, `page.open${shown.size}.webp`), await page.picture({ x: 0, y: top, width: 390, height: Math.min(400, high - top) }, 2))
  }
}
await writeFile(told!, JSON.stringify({ ...begins, turns, drawn, shown: [...shown] }, null, 1))
console.log(turns.length, 'turns;', JSON.stringify(begins.open), JSON.stringify(begins.lies))
await browser.close()
