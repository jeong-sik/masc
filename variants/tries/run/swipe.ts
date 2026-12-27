// Does a push to the side over the window of a draft bring the next draft? On the board nothing moved for Chromium.
// Each line changes one thing. The board's stage begins at 390, and at 0 there is the other draft.
//
//   node run/swipe.ts
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { build } from 'esbuild'
import { findBrowser } from '../src/find-browser.ts'
// @ts-ignore It is taken out of its package a moment before.
import { chromium, firefox, webkit } from './playwright-core/index.mjs'

const HERE = import.meta.dirname, BOARD = join(HERE, 'board/src/workspaces/design-board')
const say = (line: string) => process.stdout.write(`${line}\n`)
const { outputFiles: [bundle] } = await build({ entryPoints: [join(HERE, 'stage.ts')], bundle: true, format: 'iife', write: false, target: 'es2024' })
const rules = (await Promise.all(['design-stage.css', 'design-try.css'].map(name => readFile(join(BOARD, name), 'utf8')))).join('\n')
const WIDTH = 390, HEIGHT = 553
const pageWith = (body: string) => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>
  * { box-sizing: border-box; margin: 0 } body { font: 16px/1.5 sans-serif; background: #fff } main { display: grid; gap: 12px; justify-items: start; padding: 24px }
  button, input { min-height: 44px; padding: 0 20px; border: 2px solid; font: inherit }</style></head><body><main>
  <button>하나</button> <button>둘</button> <input id="name"> <button>셋</button> <button>넷</button> <button>다섯</button></main>${body}</body></html>`
const LONG = pageWith('<div style="height: 1800px; background: linear-gradient(#fff, #999)"></div>'), SHORT = pageWith('')

interface Way { readonly html: string; readonly more: string; readonly sandbox: string | null; readonly isPicture: boolean; readonly isLate?: boolean }
const PAGE: Way = { html: LONG, more: '', sandbox: 'allow-same-origin allow-forms', isPicture: false }
type Point = readonly [number, number]
/** `push` waits for what comes of it, and `drag` goes on at once. */
type Hands = { readonly push: (from: Point, to: Point, steps?: number, pause?: number) => Promise<string>; readonly drag: (from: Point, to: Point, steps?: number, pause?: number) => Promise<void>; readonly tap: (words?: string) => Promise<void> }
const OVER: Point = [78, 276], ASIDE: Point = [351, 276]

const program = await findBrowser(undefined)

// A finger: only Chromium takes one from outside.
const finger: readonly (readonly [string, Way, (hands: Hands) => Promise<string>])[] = [
  ['a picture', { ...PAGE, isPicture: true }, ({ push }) => push(OVER, ASIDE)],
  ['the page', PAGE, ({ push }) => push(OVER, ASIDE)],
  ['the page, a finger in small steps', PAGE, ({ push }) => push(OVER, ASIDE, 20, 16)],
  ['the page, from a place with nothing on it', PAGE, ({ push }) => push([78, 520], [351, 520])],
  ['the page, after it was scrolled', PAGE, async ({ push }) => { const first = await push([195, 387], [195, 166]); return `${first}, then ${await push(OVER, ASIDE)}` }],
  ['the page, after a tap into its field', PAGE, async ({ push, tap }) => { await tap(); return push(OVER, ASIDE) }],
  ['the page, after both', PAGE, async ({ push, tap }) => { await push([195, 387], [195, 166]); await tap(); return push(OVER, ASIDE) }],
  ['the page, after a tap and a rest of a second', PAGE, async ({ push, tap }) => { await tap(); await new Promise(resolve => setTimeout(resolve, 1000)); return push(OVER, ASIDE) }],
  ['the page, at once after it was scrolled', PAGE, async ({ push, drag }) => { await drag([195, 387], [195, 166]); return push(OVER, ASIDE) }],
  ['the page, at once after a scroll, a tap and words, as on the board', PAGE, async ({ push, drag, tap }) => { await drag([195, 387], [195, 166]); await tap('보리'); return push(OVER, ASIDE) }],
  ['the page, where the other one opens when it comes', { ...PAGE, isLate: true }, ({ push }) => push(OVER, ASIDE)],
  ['the same in small steps', { ...PAGE, isLate: true }, ({ push }) => push(OVER, ASIDE, 20, 16)],
  ['the same at once after a scroll, a tap and words', { ...PAGE, isLate: true }, async ({ push, drag, tap }) => { await drag([195, 387], [195, 166]); await tap('보리'); return push(OVER, ASIDE) }],
  ['a page that is not longer than its window', { ...PAGE, html: SHORT }, ({ push }) => push(OVER, ASIDE)],
  ['the page without a sandbox', { ...PAGE, sandbox: null }, ({ push }) => push(OVER, ASIDE)],
  ['the page, on a stage that does not snap', { ...PAGE, more: '.db-stage[data-one] { scroll-snap-type: none }' }, ({ push }) => push(OVER, ASIDE)],
  ['the page, on a stage that holds nothing back', { ...PAGE, more: '.db-stage { overscroll-behavior: auto }' }, ({ push }) => push(OVER, ASIDE)],
  ['the page, on a sheet that does not stick', { ...PAGE, more: '.db-sheet { position: relative; clip-path: none }' }, ({ push }) => push(OVER, ASIDE)],
  ['the page in a box that is not a scroller', { ...PAGE, more: '.db-tried { overflow: clip }' }, ({ push }) => push(OVER, ASIDE)],
  ['the page, both of the last two', { ...PAGE, more: '.db-sheet { position: relative; clip-path: none } .db-tried { overflow: clip }' }, ({ push }) => push(OVER, ASIDE)],
  ['the page with overscroll-behavior: auto written on it', { ...PAGE, html: LONG.replace('* {', 'html, body { overscroll-behavior: auto } * {') }, ({ push }) => push(OVER, ASIDE)],
  ['below the window', PAGE, ({ push }) => push([20, 600], [330, 600])],
]

async function set(context: any, way: Way): Promise<any> {
  const page = await context.newPage()
  page.on('pageerror', (e: unknown) => say(`  ${String(e).slice(0, 200)}`))
  await page.setContent('<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>body { margin: 0 }</style></head><body></body></html>')
  await page.addScriptTag({ content: Buffer.from(bundle!.contents).toString('utf8') })
  const first = await page.evaluate((job: unknown) => (window as any).lay(job), { html: way.html, rules: `${rules}\n${way.more}`, width: WIDTH, height: HEIGHT, sandbox: way.sandbox, isPicture: way.isPicture, isLate: way.isLate === true })
  if (first.left !== WIDTH) say(`  it began at ${JSON.stringify(first)}`)
  return page
}
const told = async (page: any): Promise<string> => {
  await page.waitForTimeout(900)
  const { left, top, row, wide, track } = await page.evaluate(() => (window as any).now())
  return `${left === 0 ? 'THE NEXT ONE' : left === WIDTH ? 'the same one' : `at ${left}`} (row ${row}, down ${top}, ${wide} wide, was at ${track.slice(0, 12).join(' ') || 'no other place'})`
}

{
  const browser = await chromium.launch(program ? { executablePath: program } : {})
  try {
    for (const [name, way, act] of finger) {
      const viewport = { width: WIDTH, height: 844 }, context = await browser.newContext({ viewport, screen: viewport, isMobile: true, hasTouch: true, reducedMotion: 'reduce' })
      try {
        const page = await set(context, way)
        const drag: Hands['drag'] = async (from, to, steps = 4, pause = 0) => {
          const hand = await context.newCDPSession(page), touch = (type: string, ...touchPoints: { x: number; y: number }[]) => hand.send('Input.dispatchTouchEvent', { type, touchPoints })
          const at = (share: number) => ({ x: from[0] + (to[0] - from[0]) * share, y: from[1] + (to[1] - from[1]) * share })
          await touch('touchStart', at(0))
          for (let i = 1; i <= steps; i++) { await touch('touchMove', at(i / steps)); if (pause > 0) await page.waitForTimeout(pause) }
          await page.waitForTimeout(100)
          await touch('touchEnd')
          await hand.detach()
        }
        const push: Hands['push'] = async (...way) => { await drag(...way); return told(page) }
        const tap = async (words = 'mina') => {
          const { x, y } = await page.evaluate(() => { const view = document.querySelector<HTMLIFrameElement>('.db-pane:nth-of-type(2) iframe')!.contentWindow!, field = view.document.getElementById('name')!; view.scrollTo(0, 0); const box = field.getBoundingClientRect(); return { x: box.left + 30, y: box.top + box.height / 2 } })
          await page.touchscreen.tap(x, y)
          await page.keyboard.type(words)
        }
        say(`FINGER ${name}: ${await act({ push, drag, tap })}`)
      } catch (problem) { say(`FINGER ${name}: FAILED ${String(problem).split('\n')[0]!.slice(0, 200)}`) }
      await context.close()
    }
  } finally { await browser.close() }
}

// Two fingers on a trackpad are a wheel for the page.
for (const [kind, launch] of [
  ['chrome', () => chromium.launch(program ? { executablePath: program } : {})], ['firefox', () => firefox.launch()], ['webkit', () => webkit.launch()],
] as const) {
  try {
    const browser = await launch()
    try {
      for (const [name, way] of [['a picture', { ...PAGE, isPicture: true }], ['the page', PAGE], ['a page that is not longer than its window', { ...PAGE, html: SHORT }], ['the page without a sandbox', { ...PAGE, sandbox: null }]] as const) {
        const context = await browser.newContext({ viewport: { width: WIDTH, height: 844 } })
        try {
          const page = await set(context, way)
          await page.mouse.move(...OVER)
          for (let i = 0; i < 6; i++) { await page.mouse.wheel(-60, 0); await page.waitForTimeout(16) }
          say(`WHEEL ${kind}, ${name}: ${await told(page)}`)
        } catch (problem) { say(`WHEEL ${kind}, ${name}: FAILED ${String(problem).split('\n')[0]!.slice(0, 200)}`) }
        await context.close()
      }
    } finally { await browser.close() }
  } catch (problem) { say(`WHEEL ${kind}: ${String(problem).split('\n')[0]}`) }
}
