// What the page shows after each thing that somebody does on it with a finger, in a browser: turns.json, for whoever does the same in an app.
import { readFile, writeFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'

type Turn = readonly [what: 'touch' | 'open' | 'middle', at: string]
const TURNS: readonly Turn[] = [
  ['touch', '덮인 것'], ['touch', '목록 뒤'], ['touch', '칸 뒤'], ['open', '더 보기'], ['touch', '안에 든 것'], ['open', '메뉴'], ['touch', '메뉴 안'], ['open', '메뉴'],
  ['touch', '왼쪽 뒤'], ['middle', '왼쪽 뒤'], ['touch', '오른쪽 뒤'], ['touch', '알림'], ['open', '더 보기'], ['open', '더 보기'],
]
const browser = await startBrowser((await findBrowser(undefined))!), page = await draw(browser, compose({ html: await readFile('run/pages/touches.html', 'utf8'), lang: 'ko', css: '', parts: [], assets: new Map() }).leaving(''))
await page.wants(frameOf('390'))
/** A finger reaches whatever is foremost where it lands, and a browser says what that is. */
function after(what: string, at: string) {
  const nameOf = (one: HTMLInputElement) => one.getAttribute('aria-label') ?? one.labels![0]!.textContent!.trim()
  const ticks = [...document.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')], one = what === 'open' ? document.querySelector(`summary[aria-label="${at}"]`) : ticks.find(tick => nameOf(tick) === at)
  if (one) {
    const { x, y, width, height } = one.getBoundingClientRect(), reached = document.elementFromPoint(what === 'middle' ? innerWidth / 2 : x + width / 2, y + height / 2) as HTMLElement | null
    reached?.click()
  }
  return { ticks: Object.fromEntries(ticks.map(tick => [nameOf(tick), tick.checkVisibility() ? `${tick.checked}` : 'NO BOX'])), title: document.querySelector('h1')!.textContent }
}
const begins = await page.run(after, '', ''), turns: unknown[] = []
for (const [what, at] of TURNS) { const { ticks } = await page.run(after, what, at); turns.push({ what, at, ticks }) }
await writeFile(process.argv[2]!, JSON.stringify({ ...begins, turns }, null, 1))
console.log(turns.length, 'turns;', JSON.stringify(begins))
await browser.close()
