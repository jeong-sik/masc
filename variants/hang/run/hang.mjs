// Where a drawing waits, and for how long, with each way to start the browser.
//
//   node run/hang.mjs [the sources of the engine] [how often]
import { execFileSync } from 'node:child_process'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
const engine = join(import.meta.dirname, '..', process.argv[2] ?? 'src'), rounds = Number(process.argv[3] ?? 6), from = path => import(pathToFileURL(join(engine, path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts'), { readFrame } = await from('frames.ts')
const LONGEST = 40_000
const PAGES = {
  poster: await readFile(new URL('./poster.html', import.meta.url), 'utf8'),
  plain: '<style>body{margin:40px;font:18px/1.6 serif}</style><h1>Slow bread</h1>' + '<p>Flour, water and salt, and a cold night in the cellar before the oven is lit.</p>'.repeat(12),
}
const sleep = ms => new Promise((_, no) => setTimeout(() => no(new Error('late')), ms).unref())
const program = await findBrowser(undefined)
let hung = 0
for (let round = 1; round <= rounds; round++) for (const [name, html] of Object.entries(PAGES)) {
  const open = new Map(), took = []
  let next = 0, began = performance.now()
  const watched = (what, work) => { const id = ++next, at = performance.now(); open.set(id, { what, at }); return work().finally(() => { const ms = performance.now() - at; open.delete(id); if (ms > 1500) took.push(`${what} ${Math.round(ms)}ms`) }) }
  const step = async (what, work) => { const at = performance.now(); try { return await Promise.race([work(), sleep(LONGEST)]) } finally { took.push(`${what} ${Math.round(performance.now() - at)}`) } }
  const eyes = await startBrowser(program), numbers = await eyes.programs().catch(() => [])
  const seen = { ...eyes, open: async () => { const page = await eyes.open(); return { ...page, run: (f, ...rest) => watched(`run ${f.name || f.toString().slice(0, 50)}`, () => page.run(f, ...rest)), call: (method, params) => watched(method, () => page.call(method, params)) } } }
  try {
    const drawing = await step('draw', () => draw(seen, compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).drawn))
    for (const size of ['1280', '390']) { await step(`see ${size}`, () => drawing.see(readFrame(size))); await step('pixels', () => drawing.pixels()) }
    console.log(`${round} ${name}: ${Math.round(performance.now() - began)}ms (${took.join(', ')})`)
  } catch (problem) {
    hung++
    console.log(`${round} ${name}: HANGS after ${Math.round(performance.now() - began)}ms: ${problem.message}; before it ${took.join(', ')}; it waits for ${[...open.values()].map(o => `${o.what} (${Math.round(performance.now() - o.at)}ms)`).join(', ')}`)
    try { console.log(execFileSync('ps', ['-o', 'pid,stat,%cpu,time,args', '-p', numbers.join(',')], { encoding: 'utf8' }).split('\n').map(l => l.slice(0, 170)).join('\n')) } catch (e) { console.log(e.message) }
  }
  await eyes.close()
}
console.log(`${hung} of ${rounds * 2} hung`)
