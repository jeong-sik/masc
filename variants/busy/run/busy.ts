// Whether light that blinks is seen as it is while a machine is busy. Several of these run at once, each with a browser
// of its own. They look at the page of the test for flashes as the studio does, again and again, and tell each picture
// that is another than most pictures of the same instant: what it shows from top to bottom, and what the others do.
// "before" takes the pictures as they were taken until now, with a last row that lies only half on the page.
//   node run/busy.ts WAY NUMBER OUT
import { writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openHand } from '../src/studio.ts'

const [name = '', number = '0', folder = '.'] = process.argv.slice(2), out = resolve(folder), isBefore = name === 'before', HALF_A_ROW = 4
if (!isBefore && name !== 'now') throw new Error(`there is no way called "${name}"`)

interface Shot { readonly data: Buffer; readonly ms: number }
const SHARE = 1 / 8
let shots: Shot[] = [], isFirst = true

const eyes = await startBrowser((await findBrowser(undefined))!)
const watched: Browser = {
  ...eyes,
  async open() {
    // The second page of a round is the one that puts its pictures side by side.
    const page = await eyes.open(), isLooked = isFirst
    isFirst = false
    return {
      ...page,
      async call(method: string, params: Record<string, unknown> = {}) {
        const clip = params['clip'] as { height: number; scale: number } | undefined
        if (method !== 'Page.captureScreenshot' || !isLooked || clip?.scale !== SHARE) return page.call(method, params)
        const began = performance.now(), came = await page.call(method, isBefore ? { ...params, clip: { ...clip, height: clip.height + HALF_A_ROW } } : params)
        shots.push({ data: Buffer.from(String(came['data']), 'base64'), ms: performance.now() - began })
        return came
      },
    }
  },
}

/** The colours from top to bottom through the middle of a picture, each with the rows that have it. */
function rowsOf({ data, channels, width, height }: Pixels): string {
  const said: string[] = []
  let last = '', from = 0
  for (let y = 0; y <= height; y++) {
    const at = (y * width + Math.floor(width / 2)) * channels, colour = y < height ? [...data.subarray(at, at + 3)].map(c => c.toString(16).padStart(2, '0')).join('') : ''
    if (colour === last) continue
    if (last) said.push(`${from}-${y - 1} ${last}`)
    last = colour; from = y
  }
  return said.join(', ')
}

const styles = `@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
  #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }`
const pageOf = (below: number) => `<style>${styles}</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p style="margin-bottom: ${below}px">Rye</p><div id="large"></div>`
const hand = openHand(watched, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) }), ROUNDS = [0, 0, 2000, 0, 0, 2000, 0, 0, 2000], LONGEST = 300_000
const seen: { readonly below: number; readonly times: readonly number[]; readonly shots: readonly Shot[] }[] = []
try {
  for (const below of ROUNDS) {
    // What was seen until then is told in any case.
    if (performance.now() > LONGEST) break
    shots = []; isFirst = true
    const came = await hand.after({ html: pageOf(below), lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [] }, { width: 600, height: 500, fixed: false, dark: false }, { moments: [0], at: undefined, scale: 1 })
    if (!('moves' in came)) throw new Error('nothing moved')
    seen.push({ below, times: came.lights.flashes.map(f => f.times), shots })
  }
} finally { await eyes.close() }

let wrong = 0
for (const [round, { below, times, shots }] of seen.entries()) {
  const all = seen.filter(s => s.below === below), said: string[] = []
  for (const [i, { data, ms }] of shots.entries()) {
    const others = all.flatMap(s => s.shots[i]?.data ?? []), alike = (one: Buffer) => others.filter(o => o.equals(one)).length, usual = others.reduce((a, b) => (alike(b) > alike(a) ? b : a))
    if (data.equals(usual)) continue
    wrong++
    said.push(`    picture ${i} (${Math.round(((i % 61) * 1000) / 60)}ms, taken in ${Math.round(ms)} ms, ${alike(usual)} of ${others.length} are otherwise): ${rowsOf(readPng(data))}\n      and not ${rowsOf(readPng(usual))}`)
    const file = join(out, `${name}.${number}.${round}.${i}`)
    await writeFile(`${file}.png`, data); await writeFile(`${file}.usual.png`, usual)
  }
  console.log(`  ${name} ${number}, round ${round}, ${below}px below: ${times.join(' and ')} flashes, ${Math.round(shots.reduce((sum, s) => sum + s.ms, 0) / shots.length)} ms a picture${said.length ? `, ${said.length} WRONG\n${said.join('\n')}` : ''}`)
}
console.log(`${name} ${number}: ${wrong} wrong of ${seen.reduce((sum, s) => sum + s.shots.length, 0)} pictures, ${seen.filter(s => s.times.some(t => t !== 5) || s.times.length !== 1).length} of ${seen.length} rounds counted wrong, ${process.platform}, ${eyes.product}`)
