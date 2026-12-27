// Starts browser after browser, and asks the first page of each for one picture. With --run-all-compositor-stages-before-draw
// that picture never came for one draft in some 1,700 browsers, and for one empty page in six (run 52156555945).
//   node run/starts.mjs WAY.NAME SECONDS
//   none, flag               a draft that is laid out as the engine does it, without and with the flag
//   none-empty, flag-empty   an empty page, asked as soon as it is open
import { createHash } from 'node:crypto'
import { chmod, writeFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'

const [name = 'none.1', seconds = '600'] = process.argv.slice(2), way = name.split('.')[0], empty = way.endsWith('-empty')
if (!['none', 'flag', 'none-empty', 'flag-empty'].includes(way)) throw new Error(`there is no way called "${way}"`)
let program = await findBrowser(undefined)
if (way.startsWith('flag')) {
  const file = `/tmp/starts-${name}.sh`
  await writeFile(file, `#!/bin/bash\nexec "${program}" "$@" --run-all-compositor-stages-before-draw\n`)
  await chmod(file, 0o755)
  program = file
}
/** Pictures come within a second, on a busy machine too. */
const LONGEST = 8000, LATE = Symbol('late'), DONE = new Error('one picture is enough')
/** The page whose picture never came in the tests: it moves, and is longer than its window. */
const html = compose({ lang: 'en', css: '', parts: [], assets: new Map(), html: `<style>@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
    #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p>Rye</p><div id="large"></div>` }).drawn
const FRAMES = [600, 800].map(width => ({ width, height: 500, fixed: false, dark: false }))
async function within(ms, work) {
  let clock
  work.catch(() => undefined)
  try { return await Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) }
}

const pictures = new Map(), took = [], end = performance.now() + Number(seconds) * 1000
let browsers = 0, late = 0, wrong = 0, product = ''
/** Notes the one picture that is asked for, and ends the drawing with it. */
const shot = async (page, params, size) => {
  const began = performance.now(), { data } = await page.call('Page.captureScreenshot', params), key = `${size} ${createHash('sha256').update(String(data)).digest('hex').slice(0, 10)}`
  took.push(performance.now() - began); pictures.set(key, (pictures.get(key) ?? 0) + 1)
}
while (performance.now() < end) {
  const eyes = await startBrowser(program), frame = FRAMES[browsers % FRAMES.length]
  product = eyes.product; browsers++
  let first
  const working = (async () => {
    if (empty) { first = await eyes.open(); await shot(first, {}, 'empty'); return }
    const watched = { ...eyes, async open() {
      const page = await eyes.open()
      first ??= page
      return { ...page, async call(method, params) { if (method !== 'Page.captureScreenshot') return page.call(method, params); await shot(page, params, `at ${frame.width}`); throw DONE } }
    } }
    const drawing = await draw(watched, html)
    await drawing.see(frame).catch(problem => { if (problem !== DONE) throw problem })
  })().catch(problem => { wrong++; console.log(`browser ${browsers}: ${String(problem).slice(0, 200)}`) })
  if (await within(LONGEST, working) === LATE) {
    late++
    const answers = first ? await within(2000, first.run(() => `${document.readyState} ${innerWidth}x${innerHeight}`)) : 'no page yet'
    console.log(`LATE: browser ${browsers}; its page ${answers === LATE ? 'does not answer' : `answers: ${String(answers)}`}`)
  }
  await eyes.close()
}
const at = part => Math.round(took.toSorted((a, b) => a - b)[Math.min(took.length - 1, Math.floor(took.length * part))] ?? 0)
console.log(`in short, ${name}: ${late} of ${browsers} first pictures never came, ${wrong} failed otherwise (${product}); a picture took ${at(0.5)} ms, the slowest hundredth ${at(0.99)}, the slowest ${at(1)}; pictures by their bytes: ${[...pictures].sort((a, b) => b[1] - a[1]).slice(0, 6).map(([key, n]) => `${key} ${n}`).join(', ')}`)
process.exit(0)
