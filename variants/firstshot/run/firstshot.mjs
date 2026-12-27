// Opens a page, lays it out and asks for one picture, as the engine does, again and again. Tells how often that picture
// never comes, whether the page had shown anything by then, and what brings the picture after all. See run.sh for the ways.
//   node run/firstshot.mjs WAY.NUMBER SECONDS OUT
import { createHash } from 'node:crypto'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { gzipSync } from 'node:zlib'

const [name = 'as.1', seconds = '600', out = '.'] = process.argv.slice(2), way = name.split('.')[0]
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', way === 'traced' || way === 'free' ? `src-${way}` : 'src', path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts'), { readFrame } = await from('frames.ts')
/** Pictures come within a second, on a busy machine too. What was before a picture that does not come must still be in the trace. */
const LONGEST = way === 'traced' ? 3000 : 6000, FOR_A_REMEDY = 2500, PAGES_OF_A_BROWSER = 3, TOLD = 3, LATE = Symbol('late'), DONE = new Error('one picture is enough')
const line = '<p>Flour, water and salt, and a cold night in the cellar before the oven is lit.</p>', words = `<h1>Slow bread</h1>${line.repeat(8)}`
const PAGES = {
  still: `<style>body{margin:40px;font:18px/1.6 serif;background:#fdf6ec}</style>${words}`,
  blinks: `<style>@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
    #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p>Rye</p><div id="large"></div>`,
  // Layers of their own, also below the screen: what the flag was brought in for.
  scrolls: `<style>body{margin:30px;font:18px/1.6 serif} .box{height:260px;overflow:auto;border:1px solid;margin:0 0 30px} .own{will-change:transform;background:#e6eef5}</style>${`<div class="box">${words}</div><div class="own">${line}</div>`.repeat(5)}`,
}
const CASES = Object.keys(PAGES).flatMap(page => ['390', '1440'].map(frame => ({ page, frame, html: compose({ html: PAGES[page], lang: 'en', css: '', parts: [], assets: new Map() }).drawn })))

const sleep = ms => new Promise(done => { setTimeout(done, ms) })
async function within(ms, work) {
  let clock
  work.catch(() => undefined)
  try { return await Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) }
}
const until = async (ms, is) => { for (const end = performance.now() + ms; performance.now() < end && !is();) await sleep(5); return is() }
/** The clock of the traces of Chromium on Linux, in µs. */
const now = () => Number(process.hrtime.bigint() / 1000n)

/** A browser whose pages give one picture, and note when it was asked for and when it came. */
const watched = (eyes, notes) => ({ ...eyes, async open() {
  const page = await eyes.open()
  notes.page = page
  page.on('Page.lifecycleEvent', ({ name }) => { if (name === 'init') notes.heard = {}; notes.heard[name] ??= performance.now() })
  return { ...page, async call(method, params) {
    if (method !== 'Page.captureScreenshot') return page.call(method, params)
    if (notes.sent) throw DONE
    notes.hadPainted = notes.heard.firstPaint !== undefined
    notes.sent = performance.now(); notes.at = now(); notes.params = params
    for (;;) {
      try {
        const came = await page.call(method, params)
        notes.ms = performance.now() - notes.sent; notes.hash = createHash('sha256').update(String(came.data)).digest('hex').slice(0, 10)
        return came
      } catch (problem) {
        if (!String(problem).includes('Unable to capture')) throw problem
        notes.refused = (notes.refused ?? 0) + 1
        await sleep(20)
      }
    }
  } }
} })

const KEPT = /ForceRedraw|VisualProperties|EmbedSurface|SurfaceId|LocalSurface|DrawAndSwap|[Ss]wap skipped|[Dd]raw skipped|Size mismatch|No root|Root frame missing|Entire display|Empty aggregated|EarlyOut|SubmitCompositorFrame|RequestCopyOfOutput|Surface::|SurfaceDependency|FrameSinkBundle|DidNotProduce|Evict/
const CATEGORIES = ['cc', 'viz', 'renderer', 'renderer_host', 'content', 'navigation', 'benchmark', 'disabled-by-default-viz.surface_id_flow', 'disabled-by-default-viz.surface_lifetime', 'disabled-by-default-cc.debug.scheduler']
/** Notes what all processes of the browser do. What a page starts itself covers its own processes only. */
async function trace(eyes) {
  await eyes.send('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { recordMode: 'recordContinuously', traceBufferSizeInKb: 12_000, includedCategories: CATEGORIES } })
  return async (at, label, isTold) => {
    const near = [], who = new Map(), threads = new Map(), later = new Map()
    let events = 0
    const ended = new Promise(done => { eyes.listen('', 'Tracing.tracingComplete', done) })
    eyes.listen('', 'Tracing.dataCollected', ({ params }) => {
      for (const e of params.value) {
        events++
        if (e.ph === 'M') { if (e.name === 'process_name') who.set(e.pid, e.args.name); if (e.name === 'thread_name') threads.set(`${e.pid} ${e.tid}`, e.args.name) }
        else if (e.ts > at - 1_500_000 && e.ts < at + 500_000) near.push(e)
        else if (e.ts >= at + 500_000) later.set(e.name, (later.get(e.name) ?? 0) + 1)
      }
    })
    await eyes.send('Tracing.end', {}); await ended
    near.sort((a, b) => a.ts - b.ts)
    await writeFile(join(out, `trace.${name}.${label}.json.gz`), gzipSync(JSON.stringify({ at, who: [...who], threads: [...threads], near })))
    console.log(`  of ${events} events ${near.length} are near it; later than half a second after it: ${[...later].sort((a, b) => b[1] - a[1]).slice(0, 40).map(([n, c]) => `${n} ${c}`).join(', ') || 'none'}`)
    if (!isTold) return
    for (const e of near.filter(e => e.ph !== 'E' && KEPT.test(e.name) && e.ts > at - 400_000).slice(0, 220)) {
      console.log(`  ${((e.ts - at) / 1000).toFixed(1)}ms ${who.get(e.pid) ?? '?'} ${e.pid}/${threads.get(`${e.pid} ${e.tid}`) ?? e.tid} ${e.name}${e.dur ? ` ${(e.dur / 1000).toFixed(1)}ms` : ''} ${JSON.stringify(e.args ?? {}).slice(0, 260)}`)
    }
  }
}

const real = await findBrowser(undefined)
let program = real
if (way === 'surface') {
  program = join(out, `browser.${name}`)
  await writeFile(program, `#!/bin/sh\nexec "${real}" "$@" --enable-features=CDPScreenshotNewSurface\n`, { mode: 0o755 })
}
const end = performance.now() + Number(seconds) * 1000, hashes = new Map(), took = [], opening = [], tries = [], asked = new Map(), never = new Map()
const count = (all, key) => { all.set(key, (all.get(key) ?? 0) + 1) }
let opened = 0, late = 0, slow = 0, unpainted = 0, lateUnpainted = 0, browsers = 0, product = '', wrong = 0
while (performance.now() < end) {
  const eyes = await startBrowser(program)
  product = eyes.product; browsers++
  try {
    const tell = way === 'traced' && late < TOLD ? await trace(eyes) : undefined
    for (let nth = 1; nth <= PAGES_OF_A_BROWSER && performance.now() < end; nth++) {
      const one = CASES[opened % CASES.length], notes = { heard: {} }, begun = performance.now(), kinds = [`page ${nth}`, `${one.page} ${one.frame}`]
      opened++
      const seeing = (async () => {
        const drawing = await draw(watched(eyes, notes), one.html)
        opening.push(performance.now() - begun)
        try { await drawing.see(readFrame(one.frame)) } catch (problem) { if (problem !== DONE) throw problem } finally { await drawing.close() }
      })().then(() => 'came', problem => { wrong++; console.log(`${one.page} at ${one.frame}: ${String(problem).slice(0, 300)}`); return 'came' })
      const is = await within(LONGEST, seeing)
      if (notes.sent) { kinds.forEach(kind => count(asked, kind)); if (!notes.hadPainted) unpainted++ }
      if (is !== LATE) {
        if (notes.ms === undefined) continue
        took.push(notes.ms); if (notes.refused) tries.push(notes.refused)
        count(hashes, `${one.page} ${one.frame} ${notes.hash}`)
        continue
      }
      late++; kinds.forEach(kind => count(never, kind)); if (!notes.hadPainted) lateUnpainted++
      const { page, params, heard, sent } = notes, since = t => (t === undefined ? 'never' : `${Math.round(t - sent)}ms`), came = () => notes.ms !== undefined
      if (tell && sent) await within(60_000, tell(notes.at, String(late), late === 1)).catch(problem => console.log(`  no trace: ${problem}`))
      const says = async work => String(await within(2000, page.run(work)).catch(String))
      console.log(`LATE: page ${nth} of its browser, ${one.page} at ${one.frame}, ${sent ? JSON.stringify(params) : 'no picture was asked for yet'}. Against the asking: load ${since(heard.load)}, first paint ${since(heard.firstPaint)}, first content ${since(heard.firstContentfulPaint)}; the page tells ${await says(() => performance.getEntriesByType('paint').map(p => `${p.name} ${Math.round(p.startTime)}`).join(' ') || 'of no paint')}, it is ${await says(() => document.visibilityState)}, ${await says(() => `${innerWidth}x${innerHeight}`)}`)
      const { width, height } = readFrame(one.frame), sized = (w, h) => page.call('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1, mobile: false })
      for (const [what, remedy] of [
        ['waiting', async () => undefined],
        ['a change on the page', () => page.run(() => { document.documentElement.style.outline = '3px solid #123456' })],
        ['another picture', () => page.call('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: 40, height: 40, scale: 1 } })],
        ['another size and back', async () => { await sized(width + 9, height + 9); await sleep(300); await sized(width, height) }],
        ['its window to the front', () => page.call('Page.bringToFront')],
      ]) {
        const did = await within(FOR_A_REMEDY, remedy().then(() => 'done', problem => String(problem).slice(0, 120)))
        const has = await until(FOR_A_REMEDY, came)
        console.log(`  ${what} (${did === LATE ? 'no answer' : did}): the picture ${has ? 'comes' : 'does not come'}`)
        if (!has) continue
        if (what === 'waiting') { late--; slow++; kinds.forEach(kind => never.set(kind, never.get(kind) - 1)); if (!notes.hadPainted) lateUnpainted-- }
        break
      }
      const again = performance.now(), other = { heard: {} }
      await within(LONGEST, (async () => { const drawing = await draw(watched(eyes, other), one.html); await drawing.see(readFrame(one.frame)) })().catch(() => undefined))
      console.log(`  a new page: ${other.ms === undefined ? 'its picture does not come' : `its picture comes, ${Math.round(other.sent + other.ms - again)}ms after it was opened`}`)
      break
    }
  } catch (problem) { wrong++; console.log(`the browser: ${String(problem).slice(0, 300)}`) } finally { await eyes.close() }
}
const at = (all, part = 0.5) => (all.length ? Math.round(all.toSorted((a, b) => a - b)[Math.min(all.length - 1, Math.floor(all.length * part))]) : '-')
for (const [key, n] of [...hashes].sort()) console.log(`picture ${key}: ${n}`)
console.log(`in short, ${name}: ${late} of ${opened} first pictures never came, ${slow} were slow, in ${browsers} browsers (${product}); never came by kind: ${[...asked].sort().map(([kind, n]) => `${kind} ${never.get(kind) ?? 0} of ${n}`).join(', ')}; ` +
  `${unpainted} were asked for before the first paint was told, ${lateUnpainted} of these never came; ms for a picture ${at(took)}, slowest twentieth ${at(took, 0.95)}, longest ${at(took, 1)}; ms for the opening of a page ${at(opening)}, slowest twentieth ${at(opening, 0.95)}` +
  (way === 'surface' ? `; ${tries.length} were refused first, up to ${Math.max(0, ...tries)} times` : '') + (wrong ? `; ${wrong} went wrong otherwise` : ''))
