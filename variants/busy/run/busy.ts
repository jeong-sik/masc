// Whether light that blinks is seen as it is while a machine is busy. Several of these run at once, each with a browser
// of its own that is started in one of several ways. They look at the page of the test for flashes as the studio does,
// again and again, and tell each picture that is another than most pictures of the same instant: what it shows from top
// to bottom, and what the others do. Two of them keep what the browser did around such a picture.
//   node run/busy.ts WAY NUMBER OUT
import { chmod, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { gzipSync } from 'node:zlib'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openHand } from '../src/studio.ts'

interface Way {
  /** Whether a layer that is out of sight counts as drawn. */
  readonly slim: boolean
  /** The size that a picture asks for is set before it, and two frames of that are drawn. */
  readonly still?: true
  /** What lies on the first screen is taken without making the window larger. */
  readonly inView?: true
}
const WAYS: Readonly<Record<string, Way>> = { 'as-it-is': { slim: true }, 'no-slimming': { slim: false }, still: { slim: true, still: true }, 'in-view': { slim: true, inView: true }, 'once-more': { slim: true } }
const [name = '', number = '0', folder = '.'] = process.argv.slice(2), way = WAYS[name], out = resolve(folder), isTraced = Number(number) < 2
if (!way) throw new Error(`there is no way called "${name}"`)

const program = join(out, `${name}.${number}.sh`)
await writeFile(program, `#!/bin/bash
args=()
for one in "$@"; do
  case "$one" in --disable-features=*) one="\${one//,CCSlimming/}"; args+=("$one${way.slim ? '' : ',CCSlimming'}") ;; *) args+=("$one") ;; esac
done
exec "${await findBrowser(undefined)}" "\${args[@]}"
`)
await chmod(program, 0o755)

interface Event { readonly name: string; readonly ph: string; readonly ts: number; readonly pid: number }
/** One picture out of a second, and the how manyth picture of its page it is. */
interface Shot { readonly nth: number; readonly data: Buffer; readonly ms: number }
const SHARE = 1 / 8, CATEGORIES = ['cc', 'benchmark', 'renderer', 'renderer_host', 'viz', 'content', 'disabled-by-default-cc.debug', 'disabled-by-default-viz.surface_id_flow']
let shots: Shot[] = [], events: Event[] = [], isFirst = true

const eyes = await startBrowser(program)
const watched: Browser = {
  ...eyes,
  async open() {
    const page = await eyes.open(), own = isTraced && isFirst
    let metrics: Record<string, unknown> = {}, nth = 0
    // The second page of a round is the one that puts its pictures side by side.
    const isLooked = isFirst
    isFirst = false
    if (own) {
      page.on('Tracing.dataCollected', ({ value }) => { for (const e of value as Event[]) events.push(e) })
      await page.call('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { recordMode: 'recordContinuously', includedCategories: CATEGORIES, excludedCategories: ['*'] } })
    }
    return {
      ...page,
      async call(method: string, params: Record<string, unknown> = {}) {
        if (method === 'Emulation.setDeviceMetricsOverride') metrics = params
        if (method !== 'Page.captureScreenshot' || !isLooked) return page.call(method, params)
        const clip = params['clip'] as { y: number; height: number; scale: number }
        if (way.still) {
          await page.call('Emulation.setDeviceMetricsOverride', { ...metrics, viewport: clip })
          await page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } })
        }
        const began = performance.now(), fits = clip.y === 0 && clip.height <= Number(metrics['height'])
        const came = await page.call(method, way.inView && fits ? { ...params, captureBeyondViewport: false } : params)
        if (clip.scale === SHARE) shots.push({ nth, data: Buffer.from(String(came['data']), 'base64'), ms: performance.now() - began })
        nth++
        return came
      },
      async close() {
        if (own) { const done = page.once('Tracing.tracingComplete'); await page.call('Tracing.end'); await done }
        await page.close()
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
const seen: { readonly below: number; readonly times: readonly number[]; readonly shots: readonly Shot[]; readonly events: readonly Event[] }[] = []
try {
  for (const below of ROUNDS) {
    // What was seen until then is told in any case.
    if (performance.now() > LONGEST) break
    shots = []; events = []; isFirst = true
    const came = await hand.after({ html: pageOf(below), lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [] }, { width: 600, height: 500, fixed: false, dark: false }, { moments: [0], at: undefined, scale: 1 })
    if (!('moves' in came)) throw new Error('nothing moved')
    seen.push({ below, times: came.lights.flashes.map(f => f.times), shots, events })
  }
} finally { await eyes.close() }

let wrong = 0, kept = 0
for (const [round, { below, times, shots, events }] of seen.entries()) {
  const all = seen.filter(s => s.below === below), said: string[] = [], redraws = events.filter(e => e.name === 'WidgetBase::ForceRedraw').sort((a, b) => a.ts - b.ts)
  for (const [i, { nth, data, ms }] of shots.entries()) {
    const others = all.flatMap(s => s.shots[i]?.data ?? []), alike = (one: Buffer) => others.filter(o => o.equals(one)).length, usual = others.reduce((a, b) => (alike(b) > alike(a) ? b : a))
    if (data.equals(usual)) continue
    wrong++
    said.push(`    picture ${i} (${Math.round(((i % 61) * 1000) / 60)}ms, taken in ${Math.round(ms)} ms, ${alike(usual)} of ${others.length} are otherwise): ${rowsOf(readPng(data))}\n      and not ${rowsOf(readPng(usual))}`)
    const file = join(out, `${name}.${number}.${round}.${i}`)
    await writeFile(`${file}.png`, data); await writeFile(`${file}.usual.png`, usual)
    const from = redraws[nth - 1]?.ts, to = redraws[nth + 1]?.ts
    if (from !== undefined && to !== undefined && kept++ < 4) await writeFile(`${file}.json.gz`, gzipSync(JSON.stringify(events.filter(e => (e.ts >= from && e.ts <= to) || e.ph === 'M'))))
  }
  console.log(`  ${name} ${number}, round ${round}, ${below}px below: ${times.join(' and ')} flashes, ${Math.round(shots.reduce((sum, s) => sum + s.ms, 0) / shots.length)} ms a picture${said.length ? `, ${said.length} WRONG\n${said.join('\n')}` : ''}`)
}
console.log(`${name} ${number}: ${wrong} wrong of ${seen.reduce((sum, s) => sum + s.shots.length, 0)} pictures, ${seen.filter(s => s.times.some(t => t !== 5) || s.times.length !== 1).length} of ${seen.length} rounds counted wrong, ${process.platform}, ${eyes.product}`)
