// Whether a picture that is asked for never comes, and what still answers then. The pictures are taken as the look for
// light that flashes takes them, and those of a wide screen as every question does.
//   node run/stuck.mjs SOURCES SECONDS
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const [sources = 'src', seconds = '600'] = process.argv.slice(2), from = path => import(pathToFileURL(join(import.meta.dirname, '..', sources, path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { stopAt } = await from('eyes/opening.ts'), { findBrowser } = await from('find-browser.ts')
const PHONE = { width: 600, height: 500, fixed: false, dark: false }, DESK = { width: 1280, height: 900, fixed: false, dark: false }
/** Pictures come in less than a second. */
const LONGEST = 30_000, AN_ANSWER = 5_000, PICTURES = 60, SHARE = 1 / 8, LAST = 8
const LATE = Symbol('late')
const PAGE = `<style>@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
  #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p>Rye</p><div id="large"></div>`
const drawn = compose({ html: PAGE, lang: 'en', css: '', parts: [], assets: new Map() }).drawn

async function within(ms, work) {
  let clock
  work.catch(() => undefined)
  try { return await Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) }
}

/** Which parts of a browser answer, and which do not. */
async function whoAnswers(eyes, drawing) {
  const clip = { x: 0, y: 0, width: 40, height: 40, scale: 1 }, said = []
  for (const [who, ask] of [
    ['the browser', () => eyes.programs()],
    ['the page', () => drawing.call('Runtime.evaluate', { expression: '1 + 1', returnByValue: true })],
    ['its layout', () => drawing.call('Runtime.evaluate', { expression: 'document.body.getBoundingClientRect().height', returnByValue: true })],
    ['another picture of it', () => drawing.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip })],
    ['a picture of its screen alone', () => drawing.call('Page.captureScreenshot', { format: 'png' })],
    ['a picture of a new page', async () => { const other = await draw(eyes, drawn); await other.see(PHONE); await other.pixels() }],
  ]) {
    const at = performance.now(), came = await within(AN_ANSWER, ask().then(() => 'answers', problem => `refuses (${problem.message})`))
    said.push(`${who} ${came === LATE ? 'does NOT answer' : `${came} after ${Math.round(performance.now() - at)}ms`}`)
  }
  return said.join('; ')
}

const program = await findBrowser(undefined), end = performance.now() + Number(seconds) * 1000
let pictures = 0, stuck = 0, slowest = 0, isFirst = true
while (performance.now() < end) {
  const eyes = await startBrowser(program), open = new Map(), past = []
  let next = 0
  const watched = (what, work) => {
    const id = ++next, at = performance.now(), one = { what, at, ms: undefined }
    open.set(id, one); past.push(one); if (past.length > LAST) past.shift()
    return work().finally(() => { one.ms = performance.now() - at; open.delete(id) })
  }
  const seen = { ...eyes, open: async () => {
    const page = await eyes.open()
    return { ...page, run: (f, ...rest) => watched(`run ${f.name || String(f).slice(0, 60)}`, () => page.run(f, ...rest)), call: (method, params) => watched(`${method} ${JSON.stringify(params ?? {}).slice(0, 170)}`, () => page.call(method, params)) }
  } }
  const drawing = await draw(seen, drawn)
  let doing = ''
  const step = async (what, work) => {
    doing = what
    const at = performance.now()
    if (await within(LONGEST, work()) === LATE) return false
    slowest = Math.max(slowest, performance.now() - at)
    return true
  }
  const round = async () => {
    for (const frame of [PHONE, DESK]) {
      if (!await step(`see ${frame.width}`, () => drawing.see(frame))) return false
      for (let i = 0; i <= PICTURES; i++) {
        if (!await step(`the clock at ${i} of ${PICTURES}, ${frame.width}`, () => drawing.run(stopAt, (i * 1000) / PICTURES, true))) return false
        if (!await step(`picture ${i} at ${frame.width}`, () => drawing.pixels({ x: 0, y: 0, width: frame.width, height: 500 }, SHARE))) return false
        pictures++
      }
    }
    return true
  }
  try {
    if (isFirst) { await drawing.see(PHONE); console.log(`${eyes.product}, when all is well: ${await whoAnswers(eyes, drawing)}`); isFirst = false }
    if (!await round()) {
      stuck++
      const waits = () => [...open.values()].map(o => `${o.what} (${Math.round(performance.now() - o.at)}ms)`).join(', ') || 'nothing'
      console.log(`STUCK after ${pictures} pictures, at ${doing}. It waits for ${waits()}`)
      console.log(`  before it: ${past.map(p => `${p.what} ${p.ms === undefined ? 'open' : `${Math.round(p.ms)}ms`}`).join(' | ')}`)
      console.log(`  ${await whoAnswers(eyes, drawing)}`)
      console.log(`  after that it waits for ${waits()}`)
    }
  } finally { await eyes.close() }
}
console.log(`${sources}: ${stuck} stuck, ${pictures} pictures came, the slowest step took ${Math.round(slowest)}ms`)
