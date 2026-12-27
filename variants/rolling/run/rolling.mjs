// Draws a page of forty boxes that are layers of their own, again and again, and counts the pictures in which one of them
// has no words, the words that the engine takes for hidden, and the pictures that never come. See run.sh for the ways.
//   node run/rolling.mjs WAY.NUMBER SECONDS OUT
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const [name = 'as.1', seconds = '600', out = '.'] = process.argv.slice(2), way = name.split('.')[0]
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', way === 'as' ? 'src' : `src-${way}`, path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts')
const KINDS = {
  rolls: 'overflow-x:auto', 'rolls on white': 'overflow-x:auto;background:#fff', lifted: 'transform:translateZ(0)', 'will move': 'will-change:transform',
  turned: 'transform:rotate(1deg)', faded: 'opacity:.9;will-change:opacity', sticks: 'position:sticky;top:0',
}
const BOXES = 40, SCALES = [0.5, 0.5, 0.5, 1], LONGEST = 20_000, PAGES_OF_A_BROWSER = 10, KEPT = 3, LATE = Symbol('late')
const FRAMES = [{ width: 390, height: 844, fixed: false, dark: false }, { width: 1280, height: 900, fixed: false, dark: false }]
const pageOf = style => `<style>body{margin:0;background:#fff;color:#000} .own{${style};width:300px;margin:20px} .own p{width:${style.includes('overflow') ? 700 : 290}px;margin:0;font:700 24px/1.6 sans-serif} .plain{margin:20px;font:24px sans-serif}</style>${
  Array.from({ length: BOXES }, (_, i) => `<div class="own"><p>Words number ${i}</p></div><p class="plain">Plain ${i}</p>`).join('')}`
const PAGES = Object.entries(KINDS).map(([kind, style]) => ({ kind, html: compose({ html: pageOf(style), lang: 'en', css: '', parts: [], assets: new Map() }).drawn }))

async function within(ms, work) {
  let clock
  work.catch(() => undefined)
  try { return await Promise.race([work, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) }
}

/** How many of the places have next to no dark point in a picture. */
function without({ width, height, channels, data }, places, scale) {
  const WORDS = 20   // The shortest of these words have more than 100 dark points at half size.
  return places.filter(([x, y, w, h]) => {
    let dark = 0
    for (let row = Math.max(0, Math.round(y * scale)); row < Math.min(height, (y + h) * scale); row++) for (let col = Math.max(0, Math.round(x * scale)); col < Math.min(width, (x + w) * scale); col++) {
      const at = (row * width + col) * channels
      if (data[at] < 110 && data[at + 1] < 110 && data[at + 2] < 110) dark++
    }
    return dark < WORDS
  }).length
}

const program = await findBrowser(undefined), end = performance.now() + Number(seconds) * 1000
const lacking = new Map(), hidden = new Map(), took = [], count = (all, key) => { all.set(key, (all.get(key) ?? 0) + 1) }
let opened = 0, pictures = 0, lacked = 0, never = 0, wrong = 0, kept = 0, product = ''
while (performance.now() < end) {
  const eyes = await startBrowser(program)
  product = eyes.product
  let last = ''
  const seen = { ...eyes, async open() {
    const page = await eyes.open()
    return { ...page, async call(method, params) {
      const at = performance.now(), came = await page.call(method, params)
      if (method === 'Page.captureScreenshot') { took.push(performance.now() - at); last = String(came.data) }
      return came
    } }
  } }
  try {
    for (let nth = 0; nth < PAGES_OF_A_BROWSER && performance.now() < end; nth++) {
      const { kind, html } = PAGES[opened % PAGES.length], frame = FRAMES[Math.floor(opened / PAGES.length) % FRAMES.length], what = `${kind} at ${frame.width}`
      opened++
      let doing = 'opening'
      const one = (async () => {
        const drawing = await draw(seen, html)
        doing = 'seeing'
        const { lines } = await drawing.see(frame), gone = lines.filter(line => !line.shown).length
        if (gone) { count(hidden, what); console.log(`page ${opened}, ${what}: the engine takes ${gone} of ${lines.length} lines for hidden`) }
        const places = await drawing.run(() => [...document.querySelectorAll('.own, .plain')].map(e => { const { x, y, width, height } = e.getBoundingClientRect(); return [x, y, width, height] }))
        for (const [i, scale] of SCALES.entries()) {
          doing = `picture ${i + 1}, at ${scale}`
          const less = without(await drawing.pixels(undefined, scale), places, scale)
          pictures++
          if (!less) continue
          lacked++; count(lacking, `${what}, picture ${i + 1}`)
          if (kept < KEPT) { kept++; await writeFile(join(out, `${name}.lacks.${kept}.png`), Buffer.from(last, 'base64')) }
          console.log(`page ${opened}, ${what}, ${doing}: ${less} of ${places.length} places have no words`)
        }
        await drawing.close()
      })()
      if (await within(LONGEST, one.then(() => 'done', problem => { wrong++; console.log(`page ${opened}, ${what}, ${doing}: ${String(problem).slice(0, 300)}`) })) === LATE) {
        never++
        console.log(`NEVER: page ${opened}, the ${nth + 1}. of its browser, ${what}, ${doing}`)
        break
      }
    }
  } finally { await eyes.close() }
}
const at = part => (took.length ? Math.round(took.toSorted((a, b) => a - b)[Math.min(took.length - 1, Math.floor(took.length * part))]) : '-'), told = all => [...all].map(([key, n]) => `${key} ${n}`).join(', ') || 'none'
console.log(`lacking by kind: ${told(lacking)}`)
console.log(`taken for hidden by kind: ${told(hidden)}`)
console.log(`in short, ${name}: ${lacked} of ${pictures} pictures lack words, on ${[...hidden.values()].reduce((a, b) => a + b, 0)} of ${opened} pages the engine took words for hidden, ${never} pages waited for a picture that never came (${product}); ` +
  `ms for each of ${took.length} pictures ${at(0.5)}, slowest twentieth ${at(0.95)}, longest ${at(1)}${wrong ? `; ${wrong} went wrong otherwise` : ''}`)
