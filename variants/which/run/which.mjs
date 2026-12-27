// With --run-all-compositor-stages-before-draw the picture of an empty page never comes in one browser of six, and that of
// a draft in one of two thousand. Without that flag a box that scrolls loses its letters now and then (run 52160289360), so
// it has to stay. This looks for a way of starting the browser, or of opening a page, with which every picture comes.
//   node run/which.mjs WAY SECONDS [ROUND]
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const WAYS = {
  ours: {},
  // Other flags beside ours.
  'back to back': { flags: ['--disable-frame-rate-limit', '--disable-gpu-vsync'] },
  'gpu within': { flags: ['--in-process-gpu'] },
  'no gpu': { flags: ['--disable-gpu'] },
  'no gpu composing': { flags: ['--disable-gpu-compositing'] },
  deterministic: { flags: ['--disable-new-content-rendering-timeout', '--disable-threaded-animation', '--disable-threaded-scrolling', '--disable-checker-imaging', '--disable-image-animation-resync'] },
  'no paint holding': { off: ['PaintHolding'] },
  'no spare page': { off: ['SpareRendererForSitePerProcess', 'MultipleSpareRPHs', 'ProcessReuseOnPrerenderCOOPSwap'], flags: ['--disable-spare-renderer'] },
  'one site': { flags: ['--disable-site-isolation-trials'] },
  'a large window': { flags: ['--window-size=1440,900'] },
  'no throttling': { flags: ['--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows', '--disable-background-timer-throttling'] },
  // Other ways to open a page.
  'opened with a word': { target: { url: 'data:text/html,<p>Rye</p>' } },
  'one context': { target: { browserContextId: undefined } },
  'opened large': { target: { width: 1440, height: 900 } },
  'a window of its own': { target: { newWindow: true } },
  // Other things to do before the first picture.
  'brought to the front': { before: page => page.call('Page.bringToFront') },
  'two frames later': { before: page => page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } }) },
  'a second later': { before: () => sleep(1000) },
  'sized first': { before: page => page.call('Emulation.setDeviceMetricsOverride', { width: 600, height: 500, deviceScaleFactor: 1, mobile: false }) },
  'no first tab': { start: ['--no-startup-window'] },
}
const [name = 'ours', seconds = '75', round = '1'] = process.argv.slice(2), way = WAYS[name]
if (name === 'list') { console.log(Object.keys(WAYS).join('\n')); process.exit(0) }
if (!way) throw new Error(`there is no way called "${name}"`)
const sleep = ms => new Promise(done => { setTimeout(done, ms) }), LATE = Symbol('late'), LONGEST = 2500, PAGES = 3
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', 'src-any', path)).href)
const { OURS, startBrowser } = await from('eyes/browser.ts'), { findBrowser } = await from('find-browser.ts')
if (!OURS.includes('--run-all-compositor-stages-before-draw')) throw new Error('our flags are otherwise now')
const OFF = '--disable-features='
globalThis.eyesFlags = [...OURS.map(flag => (way.off && flag.startsWith(OFF) ? `${flag},${way.off.join(',')}` : flag)), ...(way.flags ?? [])]
globalThis.eyesTarget = way.target
globalThis.eyesStart = way.start
const within = (ms, work) => { let clock; work.catch(() => undefined); return Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]).finally(() => { clearTimeout(clock) }) }

const program = await findBrowser(undefined), end = performance.now() + Number(seconds) * 1000, late = Array(PAGES).fill(0), asked = Array(PAGES).fill(0), took = []
let browsers = 0, failed = 0, product = '', afterLate = [0, 0]
while (performance.now() < end) {
  const eyes = await startBrowser(program)
  product = eyes.product; browsers++
  let was = false
  for (let i = 0; i < PAGES; i++) {
    asked[i]++
    const began = performance.now(), came = await within(LONGEST + (name === 'a second later' ? 1000 : 0), (async () => { const page = await eyes.open(); if (way.before) await way.before(page); await page.call('Page.captureScreenshot') })()).catch(problem => { if (++failed < 4) console.log(`browser ${browsers}: ${String(problem).slice(0, 200)}`); return undefined })
    if (was) afterLate[came === LATE ? 0 : 1]++
    if (came === LATE) { late[i]++; was = true } else took.push(performance.now() - began)
  }
  await eyes.close()
}
const mid = Math.round(took.toSorted((a, b) => a - b)[Math.floor(took.length / 2)] ?? 0)
console.log(`in short, ${name} (${round}): late were ${late.map((n, i) => `${n} of ${asked[i]} ${['first', 'second', 'third'][i]} pages`).join(', ')}; ${failed} failed; ${mid} ms for one that came (${product}); after a late one in the same browser ${afterLate[0]} were late and ${afterLate[1]} came`)
// For run.sh: whether it is worth another round.
process.exit(late.some(n => n > 0) || failed > browsers / 4 ? 3 : 0)
