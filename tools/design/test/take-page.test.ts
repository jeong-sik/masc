// The skill for Keepers has a script that saves a page that runs as one file
// that runs nothing. Here it is sent to a page as a Keeper sends it.
import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { readPng } from '../src/eyes/png.ts'
import { frameOf } from '../src/serve/draft.ts'
import { browser, drawing } from './program.ts'
import { visit } from './visit.ts'

const script = await readFile(new URL('../../../addons/design-studio/skills/design-studio/scripts/take-page.js', import.meta.url), 'utf8')

/** As long as what takes its place, so that the field shows as many dots. */
const TYPED = 'crust-44'
/** What the page knows and nobody else may: what it was given and shows nobody, and a password in sight and out of it. */
const SECRETS = ['token-of-the-page', 'token-of-a-field', 'token-of-a-link', 'token-of-a-note', 'token-of-an-attribute', 'token-of-a-header', 'token-of-a-handler', 'token-of-a-frame', TYPED, 'shown-crust-45']
const PAGE = `<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="csrf-token" content="token-of-the-page"><title>주문</title><style>
@layer base, parts;
:root { --paper: #f4ecdc; --ink: #2a2018; --line: #b89f78 }
@layer parts { .card { border: 2px solid var(--line); border-bottom: 9px solid var(--ink); padding: 24px; & h1 { color: var(--ink); font-size: 30px } } }
@layer base { body { margin: 0; background: var(--paper) } .card h1 { color: red } }
dialog::backdrop { background: rgb(40 20 0 / .5) } dialog:modal { border: 6px solid var(--line); border-radius: 20px }
.dark, .light { display: inline-block; width: 40px; height: 40px } .dark { background: var(--ink); background-image: none } .light { background: var(--line); background-image: none }
[data-tone=warm] { color: #713f12 } [wire\\:loading] { display: none } .note::before { content: attr(data-kind) }
</style></head><body><!-- token-of-a-note --><main class="card" data-tone="warm" data-page='{"key":"token-of-an-attribute"}' hx-headers='{"key":"token-of-a-header"}' onclick="pay('token-of-a-handler')"><h1>느린 빵집</h1><input id="who"><input id="pass" type="password"><canvas width="90" height="60"></canvas>
<img alt="오븐" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='40' height='30'%3E%3Cpath d='M4 28V9h32v19z' fill='%23a34f1b'/%3E%3C/svg%3E"><p class="note" data-kind="메모: ">껍질을 얇게</p><p wire:loading>보내는 중</p><i class="dark"></i><i class="light"></i><input type="submit"><iframe hidden srcdoc="token-of-a-frame"></iframe><a href="/bill?key=token-of-a-link">계산서</a><input type="hidden" value="token-of-a-field"><input id="again" name="password-again" style="visibility: hidden"><shelf-tag hidden></shelf-tag></main>
<dialog>이대로 주문할까요?</dialog><script>
const at = id => document.getElementById(id), pen = document.querySelector('canvas').getContext('2d'), sheet = new CSSStyleSheet()
at('who').value = '윤서'; at('pass').value = '${TYPED}'; at('again').value = 'shown-crust-45'
pen.fillStyle = '#935'; pen.fillRect(8, 8, 40, 44)
sheet.replaceSync('.note { background: var(--paper); background-image: none; border: 3px dotted var(--ink); border-left: 9px solid #935 }'); document.adoptedStyleSheets = [sheet]
customElements.define('shelf-tag', class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).textContent = '선반' } })
document.querySelector('dialog').showModal(); document.activeElement.blur()
</script></body></html>`

interface Answer { readonly bytes: number; readonly about: string }

test('a page that runs is saved as it looks, without its secrets, and nothing is asked for on the way', drawing, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-take-')), eyes = await startBrowser(browser!), asked: unknown[] = []
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  await writeFile(join(folder, 'order.html'), PAGE)
  const frame = frameOf('1440'), page = await visit(eyes, join(folder, 'order.html'), '1440')
  const { data } = await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width: frame.width, height: frame.height, scale: 1 } })
  const live = readPng(Buffer.from(String(data), 'base64'))

  // It leaves as a download. This browser keeps none, so it is caught before that.
  await page.run(() => {
    URL.createObjectURL = (file: Blob | MediaSource) => { Object.assign(globalThis, { saved: file }); return '#' }
    HTMLAnchorElement.prototype.click = () => undefined
  })
  page.on('Network.requestWillBeSent', ({ request }) => { asked.push(request) })
  await page.call('Network.enable')
  const { result, exceptionDetails } = await page.call('Runtime.evaluate', { expression: script, awaitPromise: true, returnByValue: true }) as { result?: { value?: Answer }; exceptionDetails?: unknown }
  assert.equal(exceptionDetails, undefined)
  const saved = await page.run(() => (globalThis as unknown as { saved: Blob }).saved.text()), { bytes, about } = result!.value!
  assert.deepEqual(asked, [])
  for (const secret of SECRETS) assert.ok(!`${saved}${about}`.includes(secret), `it gives away "${secret}"`)
  assert.equal(bytes, Buffer.byteLength(saved))
  for (const lost of [/what the shadow root of shelf-tag draws/, /what iframe draws/, /a name in a style sheet, with its value of now in its place/]) assert.match(about, lost)
  assert.ok(saved.includes(about), 'the file does not say what was left out')

  const again = await draw(eyes, compose({ html: saved, css: '', lang: 'ko', parts: [], assets: new Map() }).drawn)
  await again.see(frame)
  const drawn = await again.pixels()
  assert.deepEqual([drawn.width, drawn.height], [live.width, live.height])
  const isApart = (point: number) => [0, 1, 2].some(part => Math.abs(live.data[point * live.channels + part]! - drawn.data[point * drawn.channels + part]!) > 3)
  const apart = Array.from({ length: live.width * live.height }, (_, point) => point).filter(isApart)
  const places = apart.map(point => ({ x: point % live.width, y: Math.floor(point / live.width), point }))
  console.log('PIXEL_DIFF', JSON.stringify({
    count: apart.length,
    bounds: places.length ? {
      left: Math.min(...places.map(place => place.x)), right: Math.max(...places.map(place => place.x)),
      top: Math.min(...places.map(place => place.y)), bottom: Math.max(...places.map(place => place.y)),
    } : null,
    samples: places.filter((_, i) => i % Math.max(1, Math.floor(places.length / 20)) === 0).slice(0, 20).map(place => ({
      ...place,
      live: Array.from(live.data.slice(place.point * live.channels, place.point * live.channels + 4)),
      drawn: Array.from(drawn.data.slice(place.point * drawn.channels, place.point * drawn.channels + 4)),
    })),
  }))
  const bands: Record<number, { n: number; x0: number; x1: number }> = {}
  for (const { x, y } of places) {
    const b = Math.floor(y / 16) * 16, row = bands[b] ?? { n: 0, x0: 99999, x1: -1 }
    row.n++; row.x0 = Math.min(row.x0, x); row.x1 = Math.max(row.x1, x); bands[b] = row
  }
  console.log('PIXEL_BANDS', JSON.stringify(bands))
  const probe = () => {
    const sels = ['main', 'h1', '#who', '#pass', 'canvas', 'img', '.note', '.dark', '.light', 'input[type=submit]', 'a', 'dialog', 'div[style*="z-index"]']
    return sels.map(s => { const e = document.querySelector(s); if (!e) return [s, null]; const r = e.getBoundingClientRect(), c = getComputedStyle(e)
      return [s, { x: r.x, y: r.y, w: r.width, h: r.height, pos: c.position, disp: c.display, z: c.zIndex, col: c.color, bg: c.backgroundColor, border: c.border }] })
  }
  console.log('LIVE_RECTS', JSON.stringify(await page.run(probe)))
  console.log('DRAWN_RECTS', JSON.stringify(await again.run(probe)))
  assert.equal(apart.length, 0, 'it looks another way')
})
