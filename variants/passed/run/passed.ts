// Whether any picture lacks the words of a box. Without --run-all-compositor-stages-before-draw the picture that is given
// out lacked those of nine boxes once (run 52160289360, macOS, in a browser of its own). So each drawing here gets a
// browser of its own, and every picture that the engine takes is held against the same one of the first round.
//   node run/passed.ts WAY.NUMBER SECONDS OUT
//   first    with that flag alone: one round, whose pictures all others are held against
//   main     with that flag alone, as before
//   mended   with it and with BypassOutdatedSurfaceActivation, as the commit is
//   none     without both, to see that this finds what is lacking
import { chmod, mkdir, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Job, openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { PAGES } from './pages.ts'

const [name = 'first.1', seconds = '60', folder = '.'] = process.argv.slice(2), out = resolve(folder), way = name.split('.')[0]!, FIRST = '/tmp/passed-first'
const BYPASS = '--enable-features=BypassOutdatedSurfaceActivation', STAGES = '--run-all-compositor-stages-before-draw'
const LEFT_OUT: Readonly<Record<string, readonly string[]>> = { first: [BYPASS], main: [BYPASS], mended: [], none: [BYPASS, STAGES] }, left = LEFT_OUT[way]
if (!left) throw new Error(`there is no way called "${way}"`)
await mkdir(FIRST, { recursive: true })
const real = await findBrowser(undefined), program = `/tmp/passed-${name}.sh`
await writeFile(program, `#!/bin/bash
all=()
for one in "$@"; do
  for out in ${left.length ? left.map(flag => `"${flag}"`).join(' ') : '""'}; do [ "$one" = "$out" ] && continue 2; done
  all+=("$one")
done
exec "${real}" "\${all[@]}"
`)
await chmod(program, 0o755)

interface Shot { readonly what: string; readonly data: Buffer }
let shots: Shot[] = []
/** All of them without loss, so that they can be read here. */
const watched = (eyes: Browser): Browser => ({ ...eyes, async open() {
  const page = await eyes.open()
  return { ...page, async call(method: string, params: Record<string, unknown> = {}) {
    if (method !== 'Page.captureScreenshot') return page.call(method, params)
    const into = shots, { quality: _quality, ...asked } = params, came = await page.call(method, { ...asked, format: 'png', optimizeForSpeed: true }), { x, y, width, height, scale } = params['clip'] as { x: number; y: number; width: number; height: number; scale: number }
    into.push({ what: `${String(params['format'])} of ${Math.round(width)}x${Math.round(height)} at ${Math.round(x)},${Math.round(y)}, x${Math.round(scale * 100) / 100}`, data: Buffer.from(String(came['data']), 'base64') })
    return came
  } }
} })

const CELL = 32, CLEARLY = 60, OF_A_CELL = 50, SO_MANY = 5
/** The fields of a picture where more than a line of points is clearly otherwise. A box without its words has some forty of them. */
function fieldsApart(a: Pixels, b: Pixels): { readonly fields: number; readonly at: string } | undefined {
  if (a.width !== b.width || a.height !== b.height) return { fields: Infinity, at: `${a.width}x${a.height} and ${b.width}x${b.height}` }
  const wide = Math.ceil(a.width / CELL), counts = new Uint16Array(wide * Math.ceil(a.height / CELL))
  for (let y = 0; y < a.height; y++) for (let x = 0; x < a.width; x++) {
    const i = y * a.width + x
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (by > CLEARLY) counts[Math.floor(y / CELL) * wide + Math.floor(x / CELL)]!++
  }
  const found = [...counts].flatMap((n, i) => (n > OF_A_CELL ? [i] : []))
  if (found.length < SO_MANY) return undefined
  const xs = found.map(i => i % wide), ys = found.map(i => Math.floor(i / wide))
  return { fields: found.length, at: `x ${Math.min(...xs) * CELL}-${(Math.max(...xs) + 1) * CELL}, y ${Math.min(...ys) * CELL}-${(Math.max(...ys) + 1) * CELL}` }
}

const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), jobs = new Map<string, Job>()
for (const [page, html] of Object.entries(PAGES)) {
  const text = html()
  await fetcher.bring(wantedBy([text], new Map()))
  jobs.set(page, { html: text, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: ['390', '1440'].map(frameOf) })
}
/** The page with many boxes comes every second time. */
const ORDER = [...jobs.keys()].filter(page => page !== 'boxes').flatMap(page => ['boxes', page])

const LATE = Symbol('late'), LONGEST = 120_000, KEPT = 6, about = new Map<string, { drawn: number; lacking: number; pictures: number; ms: number[] }>(), end = performance.now() + Number(seconds) * 1000
let hung = 0, failed = 0, kept = 0, product = ''
for (let i = 0; way === 'first' ? i < jobs.size : performance.now() < end; i++) {
  const page = way === 'first' ? [...jobs.keys()][i]! : ORDER[i % ORDER.length]!, job = jobs.get(page)!, eyes = await startBrowser(program), count = about.get(page) ?? { drawn: 0, lacking: 0, pictures: 0, ms: [] }, began = performance.now()
  about.set(page, count); product = eyes.product; shots = []
  let clock: NodeJS.Timeout | undefined
  const work = openHand(watched(eyes), fonts).make(job)
  work.catch(() => undefined)
  try {
    if (await Promise.race([work, new Promise<typeof LATE>(done => { clock = setTimeout(done, LONGEST, LATE) })]) === LATE) { hung++; console.log(`HUNG: ${page}, after ${shots.length} pictures`); continue }
    count.drawn++; count.pictures += shots.length; count.ms.push(performance.now() - began)
    let lacks = false
    for (const [n, shot] of shots.entries()) {
      const file = join(FIRST, `${page}.${n}`)
      if (way === 'first') { await writeFile(`${file}.png`, shot.data); await writeFile(`${file}.txt`, shot.what); continue }
      const what = await readFile(`${file}.txt`, 'utf8').catch(() => 'no such picture')
      if (what !== shot.what) { console.log(`${page} ${count.drawn}: picture ${n} is ${shot.what}, and was ${what}`); continue }
      const before = await readFile(`${file}.png`), other = before.equals(shot.data) ? undefined : fieldsApart(readPng(before), readPng(shot.data))
      if (!other) continue
      lacks = true
      console.log(`${page} ${count.drawn}: picture ${n}, ${shot.what}: ${other.fields} fields are otherwise, ${other.at}`)
      if (kept < KEPT && shot.data.length + before.length < 8_000_000) { kept++; await writeFile(join(out, `${name}.${page}.${count.drawn}.${n}.png`), shot.data); await writeFile(join(out, `first.${page}.${n}.png`), before) }
    }
    if (lacks) count.lacking++
  } catch (problem) { failed++; if (failed < 5) console.log(`${page}: ${String(problem).slice(0, 240)}`) } finally { clearTimeout(clock); await eyes.close() }
}
const middle = (all: readonly number[]) => Math.round(all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)] ?? 0)
console.log(`in short, ${name}: ${[...about].map(([page, c]) => `${page} ${c.lacking} of ${c.drawn} drawings lacked something (${c.pictures} pictures, ${middle(c.ms)} ms)`).join('; ')}; ${hung} hung, ${failed} failed (${product})`)
process.exit(0)
