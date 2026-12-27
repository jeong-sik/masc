// Asks an empty page for its picture, in browser after browser, and tells how often none ever comes. Asked as soon as the
// page is open, that was one in three on a machine with nothing else to do (run 52149746690, our flags), so what is to
// blame shows within minutes. The page of a drawing, which is loaded first, hangs once in thousands of browsers.
//   node run/blank.mjs FLAGS SECONDS OUT [WAIT]     WAIT: ms between the opening and the question
//   bare      our flags
//   free      without --run-all-compositor-stages-before-draw
//   surface   our flags, and pictures the way that Playwright has them (CDPScreenshotNewSurface)
//   both      that way, and without the flag
//   plain     no flags but those without which nothing runs
//   traced    our flags, and Chromium notes what it does from its start on
//   without:N our flags but for the one that is Nth in the list, which `list` prints
import { readFile, rm, stat, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { gzipSync } from 'node:zlib'

const [flags = 'bare', seconds = '80', out = '.', wait = '0'] = process.argv.slice(2), way = Number(wait) ? `${flags}, ${wait} ms later` : flags
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', 'src-any', path)).href)
const { OURS, startBrowser } = await from('eyes/browser.ts'), { findBrowser } = await from('find-browser.ts')
const STAGES = '--run-all-compositor-stages-before-draw', SURFACE = '--enable-features=CDPScreenshotNewSurface', TRACE = '/tmp/blank-trace.json', MOST_TRACES = 3
const NOTED = 'cc,viz,gpu,content,browser,startup,navigation,renderer_host,renderer,benchmark,ui,disabled-by-default-viz.surface_id_flow,disabled-by-default-viz.surface_lifetime,disabled-by-default-cc.debug.scheduler'
const TRACED = [`--trace-startup=${NOTED}`, '--trace-startup-duration=12', '--trace-startup-format=json', `--trace-startup-file=${TRACE}`]
if (flags === 'list') { OURS.forEach((flag, i) => { console.log(`${i} ${flag}`) }); process.exit(0) }
if (!OURS.includes(STAGES)) throw new Error('our flags are otherwise now')
const free = OURS.filter(flag => flag !== STAGES), left = /^without:(\d+)$/.exec(flags)?.[1]
const used = left === undefined ? { bare: OURS, free, surface: [...OURS, SURFACE], both: [...free, SURFACE], plain: ['--headless', '--remote-debugging-pipe', '--no-first-run'], traced: [...OURS, ...TRACED] }[flags] : OURS.filter((_, i) => i !== Number(left))
if (!used) throw new Error(`nobody knows ${flags}`)
globalThis.eyesFlags = used

const LATE = Symbol('late'), LONGEST = 2000, FOR_A_REMEDY = 1500, MOST_CURED = 5, sleep = ms => new Promise(done => { setTimeout(done, ms) })
const within = (ms, work) => { let clock; return Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]).finally(() => { clearTimeout(clock) }) }
const shot = page => page.call('Page.captureScreenshot').then(() => 'came', problem => (/Unable to capture/.test(String(problem)) ? 'refused' : `failed (${String(problem).slice(0, 100)})`))
const REMEDIES = [
  ['more time', async () => undefined],
  ['a change on the page', page => page.run(() => { document.documentElement.style.background = '#123456' })],
  ['another picture', page => page.call('Page.captureScreenshot')],
  ['another page in its place', page => page.call('Page.navigate', { url: 'data:text/html,<p>Rye</p>' })],
]
let cured = 0
/** What became of the first picture of a page, and what brought it after all. */
async function asked(eyes) {
  const page = await eyes.open()
  if (Number(wait)) await sleep(Number(wait))
  const began = performance.now(), first = shot(page)
  let is = await within(LONGEST, first)
  if (is === 'refused') {
    for (let tries = 1; tries < 40 && is === 'refused'; tries++) { await sleep(25); is = await within(LONGEST, shot(page)) }
    return { is: 'refused', then: is === LATE ? 'never came then' : `${is} then`, ms: performance.now() - began }
  }
  if (is !== LATE) return { is, ms: performance.now() - began }
  if (++cured > MOST_CURED) return { is: 'late' }
  const stands = await within(LONGEST, page.run(() => `${document.URL} ${document.readyState} ${innerWidth}x${innerHeight} ${document.visibilityState}`).catch(String))
  console.log(`  a late one: ${stands === LATE ? 'its page does not answer either' : stands}`)
  for (const [what, remedy] of REMEDIES) {
    remedy(page).catch(() => undefined)
    if (await within(FOR_A_REMEDY, first) !== LATE) return { is: 'late', then: `came after ${what}` }
  }
  return { is: 'late', then: 'never came' }
}
let traces = 0, good = false
async function keepTrace(what) {
  let size = -1
  for (let i = 0; i < 30; i++) { const now = await stat(TRACE).then(s => s.size, () => -1); if (now > 0 && now === size) break; size = now; await sleep(1000) }
  if (size > 0) { await writeFile(join(out, `trace.${what}.json.gz`), gzipSync(await readFile(TRACE))); console.log(`  the trace ${what} has ${Math.round(size / 1024)} KB`) }
}

const program = await findBrowser(undefined), end = performance.now() + Number(seconds) * 1000, seen = [new Map(), new Map()], took = [], count = (all, key) => { all.set(key, (all.get(key) ?? 0) + 1) }
let browsers = 0, product = ''
while (performance.now() < end) {
  await rm(TRACE, { force: true })
  const eyes = await startBrowser(program)
  product = eyes.product; browsers++
  try {
    for (const all of flags === 'traced' ? seen.slice(0, 1) : seen) {
      const { is, then, ms } = await asked(eyes)
      count(all, then ? `${is}, ${then}` : is)
      if (is === 'came') took.push(ms)
      if (flags === 'traced' && is === 'late' && traces < MOST_TRACES) await keepTrace(`late.${++traces}`)
      if (flags === 'traced' && is === 'came' && !good) { good = true; await keepTrace('good') }
    }
  } catch (problem) { console.log(`browser ${browsers}: ${String(problem).slice(0, 200)}`) } finally { await eyes.close() }
}
const late = seen.map(all => [...all].reduce((sum, [key, n]) => sum + (key.startsWith('late') ? n : 0), 0)), told = all => [...all].sort((a, b) => b[1] - a[1]).map(([key, n]) => `${key} ${n}`).join('; ')
console.log(`in short, ${way}: ${late[0]} first pages and ${late[1]} second ones of ${browsers} browsers were late (${product}), ${Math.round(took.toSorted((a, b) => a - b)[Math.floor(took.length / 2)] ?? 0)} ms for one that came`)
console.log(`  first pages: ${told(seen[0])}\n  second pages: ${told(seen[1])}`)
// For run.sh: whether pages are late in this way at all.
process.exit(late[0] + late[1] > browsers * 0.02 ? 3 : 0)
