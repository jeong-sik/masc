// Without --run-all-compositor-stages-before-draw one picture of a test lacked its last cell (run 52160514237): four
// pages in their states, laid beside each other. This does the same again and again, where every picture has to be the
// same as the one before, and keeps those that are not.
//   node run/often.ts WAY.WORK.NUMBER SECONDS OUT
// The ways:
//   none     without the flag, as the commit is
//   flag     with it, as before
//   two      without it, and two frames pass before each picture
//   long     without it, and Chromium waits for a late part of a frame for 600 frames instead of 4 (--deadline-to-synchronize-surfaces)
//   new      without it, and pictures the way that Playwright has them (CDPScreenshotNewSurface)
// The works:
//   sheet    four pictures laid beside each other in a page of its own, which is all that the browser has to do
//   cases    the question of the test: the page at rest and in three cases, and then the sheet of them
//   fold     a long page cut into columns
import { createHash } from 'node:crypto'
import { chmod, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { fold, sets } from '../src/board.ts'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openHand } from '../src/studio.ts'

const [name = 'none.sheet.1', seconds = '60', folder = '.'] = process.argv.slice(2), out = resolve(folder), [way = '', work = ''] = name.split('.')
const MORE: Readonly<Record<string, string>> = { none: '', two: '', flag: '--run-all-compositor-stages-before-draw', long: '--deadline-to-synchronize-surfaces=600', new: '--enable-features=CDPScreenshotNewSurface' }, more = MORE[way]
if (more === undefined) throw new Error(`there is no way called "${way}"`)
let program = await findBrowser(undefined)
if (!program) throw new Error('there is no browser')
if (more) { const file = `/tmp/often-${name}.sh`; await writeFile(file, `#!/bin/bash\nexec "${program}" "$@" ${more}\n`); await chmod(file, 0o755); program = file }

/** Scripts of a page are switched off, and with them its own calls for a frame. An animation begins with one. */
const twoFrames = (page: Page) => page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } })
interface Shot { readonly what: string; readonly hash: string; readonly data: Buffer; readonly ms: number }
let shots: Shot[] = []
/** All pictures without loss, so that they can be read here. The engine takes them for what it asked for, and a browser reads either. */
const watched = (one: Browser): Browser => ({ ...one, async open() {
  const page = await one.open()
  return { ...page, async call(method: string, params: Record<string, unknown> = {}) {
    if (method !== 'Page.captureScreenshot') return page.call(method, params)
    if (way === 'two') await twoFrames(page)
    const into = shots, began = performance.now(), { quality: _quality, ...asked } = params, came = await page.call(method, { ...asked, format: 'png', optimizeForSpeed: true }), { x, y, width, height, scale } = params['clip'] as { x: number; y: number; width: number; height: number; scale: number }
    const data = Buffer.from(String(came['data']), 'base64')
    into.push({ what: `${String(params['format'])} of ${Math.round(width)}x${Math.round(height)} at ${Math.round(x)},${Math.round(y)}, x${Math.round(scale * 100) / 100}`, hash: createHash('sha256').update(data).digest('hex').slice(0, 12), data, ms: performance.now() - began })
    return came
  } }
} })

/** Where two pictures differ, by how much, and what the second has there: the colours of the first and the last point that differ. */
function apart(a: Pixels, b: Pixels): string {
  if (a.width !== b.width || a.height !== b.height) return `${a.width}x${a.height} and ${b.width}x${b.height}`
  let points = 0, most = 0, left = Infinity, top = Infinity, right = 0, bottom = 0, last = 0
  const at = (p: Pixels, i: number) => [0, 1, 2].map(c => p.data[i * p.channels + c]).join(' ')
  for (let i = 0; i < a.width * a.height; i++) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (!by) continue
    const x = i % a.width, y = Math.floor(i / a.width)
    points++; last = i; most = Math.max(most, by); left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y)
  }
  return points ? `${points} of ${a.width * a.height} points, at most by ${most}, at x ${left}-${right}, y ${top}-${bottom}; there it was ${at(a, last)} and is ${at(b, last)}` : 'not a point, only other bytes'
}

// ---------------------------------------------------------------- the works

const PAGE = `<style>body { margin: 0 } button, ul { display: block; box-sizing: border-box; width: 300px; height: 100px; margin: 0; border: 0; padding: 0; outline: 0 }
    button { background: #888 } button:hover { background: #f00 } button:focus { background: #0a0 } ul { background: #fc0; color: #fc0; font-size: 12px } ul:empty { background: #00f }</style>
    <button aria-label="Order"></button><ul><li>Rye</li><li>Oats</li></ul>`
const FRAME = { width: 300, height: 200, fixed: true, dark: false }, OF_ONE_BROWSER = work === 'cases' ? 12 : 150, LONGEST = 60_000
/** A flat picture, made by the browser itself before the pictures are counted. */
async function flat(eyes: Browser, colours: readonly string[], width: number, height: number): Promise<Buffer> {
  const page = await eyes.open()
  await page.run((all: readonly string[]) => { document.body.style.cssText = 'margin:0'; for (const colour of all) { const part = document.createElement('div'); part.style.cssText = `height:${100 / all.length}vh;background:${colour}`; document.body.append(part) } }, colours)
  await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
  await twoFrames(page)
  const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: 86, clip: { x: 0, y: 0, width, height, scale: 1 } })
  await page.close()
  return Buffer.from(String(data), 'base64')
}
let cells: { readonly label: string; readonly picture: Buffer; readonly width: number; readonly height: number }[] = [], long: Buffer | undefined
async function prepare(eyes: Browser): Promise<void> {
  if (work === 'sheet' && !cells.length) for (const [label, colours] of [['at rest', ['#888', '#fc0']], ['hover', ['#f00', '#fc0']], ['empty', ['#888', '#00f']], ['focus', ['#0a0', '#fc0']]] as const) cells.push({ label, picture: await flat(eyes, colours, 300, 200), width: 300, height: 200 })
  if (work === 'fold') long ??= await flat(eyes, ['#888', '#f00', '#fc0', '#00f', '#0a0', '#a0a', '#0aa'], 1440, 7000)
}
const job = { html: PAGE, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [] }, NO_FONTS = { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) }
const once = async (eyes: Browser): Promise<unknown> => {
  switch (work) {
    case 'sheet': return sets(eyes, cells.map(cell => [cell]))
    case 'fold': return fold(eyes, { picture: long!, width: 1440, height: 7000 })
    case 'cases': return openHand(eyes, NO_FONTS).cases(job, FRAME, { cases: [{ state: 'hover' }, { stress: 'empty' }, { state: 'focus' }], at: undefined, scale: 1 })
    default: throw new Error(`there is no work called "${work}"`)
  }
}

// ---------------------------------------------------------------- again and again

const LATE = Symbol('late'), end = performance.now() + Number(seconds) * 1000, usual = new Map<string, Shot>(), took: number[] = []
let browsers = 0, rounds = 0, pictures = 0, odd = 0, oddRounds = 0, hung = 0, failed = 0, kept = 0, product = ''
while (performance.now() < end) {
  const eyes = await startBrowser(program)
  product = eyes.product; browsers++
  try {
    const working = (async () => {
      await prepare(eyes)
      const seen = watched(eyes)
      for (let i = 0; i < OF_ONE_BROWSER && performance.now() < end; i++) {
        shots = []
        await once(seen)
        rounds++
        let wrong = false
        for (const [n, shot] of shots.entries()) {
          const key = `${n}, ${shot.what}`, before = usual.get(key)
          pictures++; took.push(shot.ms)
          // The first one is what the others are held against. Where it is the wrong one, all others are odd, which is seen too.
          if (!before) { usual.set(key, shot); if (n === shots.length - 1) await writeFile(join(out, `${name}.usual.png`), shot.data); continue }
          if (before.hash === shot.hash) continue
          odd++; wrong = true
          if (kept < 6) { kept++; await writeFile(join(out, `${name}.odd.${kept}.png`), shot.data) }
          if (odd <= 14) console.log(`round ${rounds}, browser ${browsers}, its ${i + 1}: picture ${key}: ${apart(readPng(before.data), readPng(shot.data))}`)
        }
        if (wrong) oddRounds++
      }
    })()
    working.catch(() => undefined)
    let clock: NodeJS.Timeout | undefined, mark = -1
    // It hangs when no round ends for so long.
    const watching = new Promise<typeof LATE>(done => { clock = setInterval(() => { if (mark === rounds) done(LATE); mark = rounds }, LONGEST) })
    if (await Promise.race([working, watching]).finally(() => { clearInterval(clock) }) === LATE) { hung++; console.log(`HUNG: browser ${browsers}`) }
  } catch (problem) { failed++; if (failed < 6) console.log(`browser ${browsers}: ${String(problem).slice(0, 240)}`) } finally { await eyes.close() }
}
const at = (part: number) => Math.round(took.toSorted((a, b) => a - b)[Math.min(took.length - 1, Math.floor(took.length * part))] ?? 0)
console.log(`in short, ${name}: ${oddRounds} of ${rounds} rounds had a picture that was otherwise, ${odd} of ${pictures} pictures; ${hung} browsers hung, ${failed} failed, of ${browsers} (${product}); a picture took ${at(0.5)} ms, the slowest hundredth ${at(0.99)}`)
process.exit(0)
