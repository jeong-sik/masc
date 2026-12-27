// Whether every picture comes when Chromium's own mend for the deadlock is switched on, BypassOutdatedSurfaceActivation,
// while --run-all-compositor-stages-before-draw stays. Starts browser after browser and asks for pictures at once.
//   node run/bypass.mjs WAY.WORK.NUMBER SECONDS
//   main      without it, as before
//   mended    with it, as the commit is
//   empty     three empty pages of each browser, each asked as soon as it is open. One first page of six never came to be drawn
//   sheet     four pictures laid beside each other, 60 times in each browser, each time in a page of its own. One of 647 never came (run 52163474796)
//   draft     a draft that is laid out as the engine does it, at two widths
import { createHash } from 'node:crypto'
import { chmod, writeFile } from 'node:fs/promises'
import { sets } from '../src/board.ts'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'

const [name = 'mended.empty.1', seconds = '300'] = process.argv.slice(2), [way, work] = name.split('.'), BYPASS = 'BypassOutdatedSurfaceActivation'
let program = await findBrowser(undefined)
if (way === 'main') {
  // The same browser, told to leave the feature off. The last word counts, and what is switched off stays off.
  const file = `/tmp/bypass-${name}.sh`
  await writeFile(file, `#!/bin/bash\nall=()\nfor one in "$@"; do [ "$one" = "--enable-features=${BYPASS}" ] || all+=("$one"); done\nexec "${program}" "\${all[@]}"\n`)
  await chmod(file, 0o755)
  program = file
} else if (way !== 'mended') throw new Error(`there is no way called "${way}"`)
const LATE = Symbol('late'), LONGEST = 5000, IN_ONE = { empty: 3, sheet: 60, draft: 2 }[work]
if (!IN_ONE) throw new Error(`there is no work called "${work}"`)
const within = async (ms, doing) => { let clock; doing.catch(() => undefined); try { return await Promise.race([doing, new Promise(done => { clock = setTimeout(done, ms, LATE) })]) } finally { clearTimeout(clock) } }
const html = compose({ lang: 'en', css: '', parts: [], assets: new Map(), html: '<body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><p>Rye</p><p style="height:900px;background:#b5532a"></p><p>Oats</p>' }).drawn
let cells
async function flat(eyes, colours) {
  const page = await eyes.open()
  await page.run(all => { document.body.style.cssText = 'margin:0'; for (const colour of all) { const part = document.createElement('div'); part.style.cssText = `height:${100 / all.length}vh;background:${colour}`; document.body.append(part) } }, colours)
  await page.call('Emulation.setDeviceMetricsOverride', { width: 300, height: 200, deviceScaleFactor: 1, mobile: false })
  const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: 86, clip: { x: 0, y: 0, width: 300, height: 200, scale: 1 } })
  await page.close()
  return Buffer.from(String(data), 'base64')
}
const pictures = new Map(), took = [], end = performance.now() + Number(seconds) * 1000, late = [], noted = data => { const key = createHash('sha256').update(data).digest('hex').slice(0, 10); pictures.set(key, (pictures.get(key) ?? 0) + 1) }
const WORKS = {
  empty: async eyes => { const page = await eyes.open(), { data } = await page.call('Page.captureScreenshot', {}); noted(String(data)); await page.close() },
  sheet: async eyes => { const made = await sets(eyes, cells); noted(made.picture) },
  draft: async (eyes, i) => { const page = await draw(eyes, html); await page.see({ width: 390 + 400 * i, height: 500, fixed: false, dark: false }); noted(await page.picture()); await page.close() },
}
let browsers = 0, asked = 0, failed = 0, product = ''
while (performance.now() < end) {
  const eyes = await startBrowser(program)
  product = eyes.product; browsers++
  if (work === 'sheet' && !cells) cells = await Promise.all([['#888', '#fc0'], ['#f00', '#fc0'], ['#888', '#00f'], ['#0a0', '#fc0']].map(async (colours, i) => [{ label: `case ${i}`, picture: await flat(eyes, colours), width: 300, height: 200 }]))
  for (let i = 0; i < IN_ONE && performance.now() < end; i++) {
    const began = performance.now(), came = await within(LONGEST, WORKS[work](eyes, i)).catch(problem => { if (++failed < 5) console.log(`browser ${browsers}, its ${i + 1}: ${String(problem).slice(0, 200)}`) })
    asked++
    if (came === LATE) { late.push(i + 1); if (work !== 'empty') break } else took.push(performance.now() - began)
  }
  await eyes.close()
}
const at = part => Math.round(took.toSorted((a, b) => a - b)[Math.min(took.length - 1, Math.floor(took.length * part))] ?? 0)
console.log(`in short, ${name}: ${late.length} of ${asked} never came, in ${browsers} browsers (${product})${late.length ? `, being page ${late.slice(0, 40).join(', ')} of theirs` : ''}; ${failed} failed; ${at(0.5)} ms, the slowest hundredth ${at(0.99)}; pictures by their bytes: ${[...pictures].sort((a, b) => b[1] - a[1]).slice(0, 5).map(([key, n]) => `${key} ${n}`).join(', ')}`)
process.exit(0)
