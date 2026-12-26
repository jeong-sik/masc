// Opens the page where somebody chooses between two pictures, with grey pictures in their places, and does what that person would do.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'

const out = resolve(process.argv[2]!), here = resolve('run')
await mkdir(out, { recursive: true })
const chunk = (type: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(type), data]), size = Buffer.alloc(4), sum = Buffer.alloc(4); size.writeUInt32BE(data.length); sum.writeUInt32BE(crc32(body)); return Buffer.concat([size, body, sum]) }
const png = (w: number, h: number, light: boolean) => {
  const head = Buffer.alloc(13); head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head.set([8, 0, 0, 0, 0], 8)
  const rows = Buffer.alloc((w + 1) * h); for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) rows[y * (w + 1) + 1 + x] = ((x + y) >> 6) % 2 ? (light ? 210 : 120) : (light ? 190 : 100)
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))])
}
for (const line of (await readFile(join(here, 'sizes.txt'), 'utf8')).trim().split('\n')) { const [name, w, h] = line.split(' '); await writeFile(join(here, name!), png(Number(w), Number(h), name!.includes('-left-'))) }

const browser = await startBrowser((await findBrowser(undefined))!)
try {
  for (const [width, height] of [[1440, 900], [390, 844]] as const) {
    const page = await browser.open(), wrong: unknown[] = []
    await page.call('Emulation.setScriptExecutionDisabled', { value: false })
    await page.call('Page.enable'); await page.call('Runtime.enable')
    page.on('Runtime.exceptionThrown', p => wrong.push((p as { exceptionDetails: { exception?: { description?: string } } }).exceptionDetails.exception?.description))
    await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
    const loaded = page.once('Page.loadEventFired')
    await page.call('Page.navigate', { url: `file://${join(here, 'index.html')}` })
    await loaded
    const ask = async (expression: string) => (await page.call('Runtime.evaluate', { expression, returnByValue: true }) as { result: { value: unknown } }).result.value
    const shoot = async (name: string, all: boolean) => { const tall = Number(await ask('document.documentElement.scrollHeight')); const { data } = await page.call('Page.captureScreenshot', { format: 'jpeg', quality: 70, ...(all ? { captureBeyondViewport: true, clip: { x: 0, y: 0, width, height: tall, scale: 0.5 } } : {}) }); await writeFile(join(out, `${width}-${name}.jpg`), Buffer.from(String(data), 'base64')) }
    const state = `JSON.stringify({ pressed: [...document.querySelectorAll('.pick')].map(p => p.getAttribute('aria-pressed')).join(' '), say: document.querySelector('footer p').textContent, closed: document.querySelector('.open').disabled, who: [...document.querySelectorAll('.who')].map(w => w.textContent).join('|'), wide: document.documentElement.scrollWidth, kept: localStorage.getItem('pairs-2026-12-26') })`
    console.log(width, 'at first', await ask(state)); await shoot('first', true)
    const click = async (selector: string) => {
      await ask(`document.querySelector(${JSON.stringify(selector)}).scrollIntoView({ block: 'center' })`)
      const at = JSON.parse(String(await ask(`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return JSON.stringify([r.x + r.width / 2, ${selector === '.open'} ? r.y + r.height / 2 : Math.min(${height} - 120, Math.max(20, r.y + r.height / 2))]) })()`))) as [number, number]
      for (const type of ['mousePressed', 'mouseReleased']) await page.call('Input.dispatchMouseEvent', { type, x: at[0], y: at[1], button: 'left', clickCount: 1 })
    }
    for (const [name, side] of [['wheel', 'left'], ['night', 'right'], ['laundry', 'right']]) await click(`[data-name=${name}] [data-side=${side}] .pick`)
    console.log(width, 'three chosen', await ask(state)); await new Promise(r => setTimeout(r, 600)); await shoot('three', false)
    await click('[data-name=laundry] [data-side=right] .pick'); console.log(width, 'the third taken back', await ask(state))
    await click('[data-name=laundry] [data-side=left] .pick'); await click('[data-name=hut] [data-side=left] .pick')
    console.log(width, 'all four', await ask(state)); await click('.open'); await new Promise(r => setTimeout(r, 600))
    console.log(width, 'shown', await ask(state)); await shoot('shown', true)
    console.log(width, 'what went wrong:', JSON.stringify(wrong))
    await page.close()
  }
} finally { await browser.close() }
