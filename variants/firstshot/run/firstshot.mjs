// Starts a browser, opens a page, lays it out and asks for one picture, as the engine does, again and again. Tells how
// often that picture never comes, and what was known of the page by then. See run.sh for the ways.
//   node run/firstshot.mjs WAY.NAME SECONDS OUT
import { createHash } from 'node:crypto'
import { readdir, readFile, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { gzipSync } from 'node:zlib'

const [name = 'warm.1', seconds = '600', out = '.'] = process.argv.slice(2), way = name.split('.')[0]
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', `src-${way}`, path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts')
/** Pictures come within a second, on a busy machine too. An empty page that is not drawn takes 5 s before the page is opened at all. */
const LONGEST = way === 'warm' ? 14_000 : 6000, FOR_A_REMEDY = 2500, KEPT_TRACES = 4, LATE = Symbol('late'), DONE = new Error('one picture is enough')
/** The page whose picture never came: it moves, and is 2 px longer than its window. */
const html = compose({ lang: 'en', css: '', parts: [], assets: new Map(), html: `<style>@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
    #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p>Rye</p><div id="large"></div>` }).drawn
const FRAMES = [600, 800].map(width => ({ width, height: 500, fixed: false, dark: false }))

const sleep = ms => new Promise(done => { setTimeout(done, ms) })
async function within(ms, work) {
  let clock
  work.catch(() => undefined)
  try { return await Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) }
}
const until = async (ms, is) => { for (const end = performance.now() + ms; performance.now() < end && !is();) await sleep(5); return is() }

/** A browser whose pages give one picture, and note when it was asked for and when it came. */
const watched = (eyes, notes) => ({ ...eyes, async open() {
  const page = await eyes.open()
  notes.page = page; notes.opened = performance.now()
  page.on('Page.lifecycleEvent', ({ name }) => { if (name === 'init') notes.heard = {}; notes.heard[name] ??= performance.now() })
  return { ...page, async call(method, params) {
    if (method !== 'Page.captureScreenshot') return page.call(method, params)
    if (notes.sent) throw DONE
    notes.hadPainted = notes.heard.firstPaint !== undefined
    notes.sent = performance.now(); notes.clock = Number(process.hrtime.bigint() / 1000n); notes.params = params
    const came = await page.call(method, params)
    notes.ms = performance.now() - notes.sent; notes.hash = createHash('sha256').update(String(came.data)).digest('hex').slice(0, 10)
    return came
  } }
} })
/** What Chromium noted of its first seconds. It writes that down by itself when these are over. */
async function keepTrace(label, notes) {
  const folder = (await readdir(tmpdir())).find(n => n.startsWith(`design-eyes-${process.pid}-`)), file = join(tmpdir(), String(folder), 'trace.json')
  let size = -1
  for (let i = 0; i < 40; i++) { const now = await stat(file).then(s => s.size, () => -1); if (now > 0 && now === size) break; size = now; await sleep(1000) }
  if (size <= 0) { console.log('  there is no trace of it'); return }
  await writeFile(join(out, `trace.${name}.${label}.json.gz`), gzipSync(await readFile(file)))
  console.log(`  its trace has ${Math.round(size / 1024)} KB; the picture was asked for at ${notes.clock} on its clock`)
}

let empties = 0
console.error = (...said) => { if (String(said[0]).includes('did not draw its first page')) empties++; else console.log('  the engine says:', ...said) }
const program = await findBrowser(undefined), end = performance.now() + Number(seconds) * 1000, hashes = new Map(), took = [], opening = [], starting = []
const count = (all, key) => { all.set(key, (all.get(key) ?? 0) + 1) }
let browsers = 0, late = 0, slow = 0, unpainted = 0, lateUnpainted = 0, wrong = 0, product = ''
while (performance.now() < end) {
  const before = performance.now(), eyes = await startBrowser(program), begun = performance.now(), frame = FRAMES[browsers % FRAMES.length], notes = { heard: {} }
  starting.push(begun - before)
  product = eyes.product; browsers++
  try {
    const seeing = (async () => {
      const drawing = await draw(watched(eyes, notes), html)
      opening.push(performance.now() - begun)
      try { await drawing.see(frame) } catch (problem) { if (problem !== DONE) throw problem } finally { await drawing.close() }
    })().then(() => 'came', problem => { wrong++; console.log(`browser ${browsers} at ${frame.width}: ${String(problem).slice(0, 300)}`); return 'came' })
    const is = await within(LONGEST, seeing)
    if (notes.sent && !notes.hadPainted) unpainted++
    if (is !== LATE) {
      if (notes.ms !== undefined) { took.push(notes.ms); count(hashes, `${frame.width} ${notes.hash}`) }
      // One that came as it should, to hold the others against.
      if (way === 'traced' && browsers === 1) await keepTrace('good', notes)
      continue
    }
    late++; if (!notes.hadPainted) lateUnpainted++
    const { page, params, heard, sent = performance.now() } = notes, since = t => (t === undefined ? 'never' : `${Math.round(t - sent)}ms`), came = () => notes.ms !== undefined
    const says = async work => String(await within(2000, page.run(work)).catch(String))
    console.log(`LATE: browser ${browsers} at ${frame.width}, ${notes.sent ? JSON.stringify(params) : 'no picture was asked for yet'}. Against the asking: start ${since(before)}, version ${since(begun)}, page opened ${since(notes.opened)}, load ${since(heard.load)}, first paint ${since(heard.firstPaint)}; ${page ? `the page says ${await says(() => [document.visibilityState, `${innerWidth}x${innerHeight}`, ...performance.getEntriesByType('paint').map(p => `${p.name} at ${Math.round(p.startTime)}ms`)].join(', '))}` : 'there is no page'}`)
    if (way === 'traced' && late <= KEPT_TRACES) await keepTrace(late, notes)
    if (!page) continue
    for (const [what, remedy] of [
      ['waiting', async () => undefined],
      ['a change on the page', () => page.run(() => { document.documentElement.style.outline = '3px solid #123456' })],
      ['another picture', () => page.call('Page.captureScreenshot')],
    ]) {
      const did = await within(FOR_A_REMEDY, remedy().then(() => 'done', problem => String(problem).slice(0, 120))), has = await until(FOR_A_REMEDY, came)
      console.log(`  ${what} (${did === LATE ? 'no answer' : did}): the picture ${has ? 'comes' : 'does not come'}`)
      if (!has) continue
      if (what === 'waiting') { late--; slow++; if (!notes.hadPainted) lateUnpainted-- }
      break
    }
    const again = performance.now(), other = { heard: {} }
    await within(LONGEST, (async () => { const drawing = await draw(watched(eyes, other), html); await drawing.see(frame) })().catch(() => undefined))
    console.log(`  a new page: ${other.ms === undefined ? 'its picture does not come' : `its picture comes, ${Math.round(other.sent + other.ms - again)}ms after it was asked for`}`)
    const closing = performance.now()
    console.log(`  the page that was never drawn: ${await within(5000, page.close()) === LATE ? 'cannot be closed' : `is closed after ${Math.round(performance.now() - closing)}ms`}`)
  } catch (problem) { wrong++; console.log(`browser ${browsers}: ${String(problem).slice(0, 300)}`) } finally { await eyes.close() }
}
const at = (all, part = 0.5) => (all.length ? Math.round(all.toSorted((a, b) => a - b)[Math.min(all.length - 1, Math.floor(all.length * part))]) : '-')
for (const [key, n] of [...hashes].sort()) console.log(`picture ${key}: ${n}`)
console.log(`in short, ${name}: ${late} of ${browsers} first pictures never came, ${slow} were slow (${product})${way === 'warm' ? `; the empty page was not drawn ${empties} times` : ''}\n` +
  `  ${unpainted} were asked for before the first paint was told, ${lateUnpainted} of these never came; ms until a browser runs ${at(starting)}, until its page is laid out ${at(opening)} (slowest twentieth ${at(opening, 0.95)}), for a picture ${at(took)} (longest ${at(took, 1)})${wrong ? `; ${wrong} went wrong otherwise` : ''}`)
process.exit(0)
