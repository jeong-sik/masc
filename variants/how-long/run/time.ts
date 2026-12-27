// Draws the eleven right pages with the engine as it is and as it was before,
// by turns, so that whatever else the machine does meets both of them alike.
import { readdir, readFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { paintLetters, showLetters } from '../src/eyes/ink.ts'
import { draw, type Drawing } from '../src/eyes/look.ts'
import { strikesIn } from '../src/eyes/struck.ts'
import { findBrowser } from '../src/find-browser.ts'
import { draw as drawBefore } from './before/src/eyes/look.ts'

const PAGES = new URL('../scripts/planted/', import.meta.url), FRAMES = [[390, 844], [1440, 900]] as const, ROUNDS = 5, HALF = 0.5
const median = (all: readonly number[]) => all.toSorted((a, b) => a - b)[all.length >> 1] ?? 0, sum = (all: readonly number[]) => all.reduce((a, b) => a + b, 0)
const line = (align: string) => `<p style="position:relative;text-align:${align};margin:20px"><b>A line runs through these words</b><i style="position:absolute;left:-12px;right:-12px;top:50%;border-top:1px solid #777"></i></p>`
/** Two such places, one at each end of the page and at each side of it: the picture that is taken again is then nearly as large as the page. */
const crossed = (html: string) => html.replace(/<body[^>]*>/i, tag => tag + line('left')).replace(/<\/body>|$/i, end => line('right') + end)

let pictures = 0
const program = await findBrowser(undefined), real = await startBrowser(program!)
/** Counts the pictures that are taken. */
const browser: Browser = { ...real, open: async () => { const page = await real.open(); return { ...page, call: (method, params) => { if (method === 'Page.captureScreenshot') pictures++; return page.call(method, params) } } } }

interface Took { readonly ms: number; readonly pictures: number }
async function took(drawing: Drawing, width: number, height: number): Promise<Took & { readonly told: number }> {
  const were = pictures, started = performance.now(), seen = await drawing.see({ width, height, fixed: false, dark: false })
  return { ms: performance.now() - started, pictures: pictures - were, told: seen.measured.filter(m => String(m.check) === 'struck' && m.value[0] / m.value[1] > 3).length }
}
interface Row { readonly name: string; readonly before: number; readonly after: number; readonly more: number; readonly told: number; readonly search: number }
async function compare(name: string, html: string): Promise<Row[]> {
  const made = compose({ html, lang: 'ko', css: '', parts: [], assets: new Map() }).drawn, old = await drawBefore(browser, made) as unknown as Drawing, now = await draw(browser, made), rows: Row[] = []
  for (const [width, height] of FRAMES) {
    await took(old, width, height); await took(now, width, height)   // Nothing is warm the first time.
    const was: Took[] = [], is: (Took & { readonly told: number })[] = []
    for (let i = 0; i < ROUNDS; i++) for (const one of i % 2 ? [now, old] : [old, now]) { const t = await took(one, width, height); if (one === old) was.push(t); else is.push(t) }
    const seen = await now.see({ width, height, fixed: false, dark: false })
    await now.run(paintLetters, 'transparent', false)
    const bare = await now.pixels(undefined, HALF), search: number[] = []
    await now.run(showLetters)
    for (let i = 0; i < ROUNDS; i++) { const started = performance.now(); strikesIn(seen.facts.lines, bare, HALF); search.push(performance.now() - started) }
    rows.push({ name: `${name} ${width}`, before: median(was.map(t => t.ms)), after: median(is.map(t => t.ms)), more: median(is.map(t => t.pictures)) - median(was.map(t => t.pictures)), told: is[0]!.told, search: median(search) })
  }
  await old.close(); await now.close()
  return rows
}
const say = (what: string, rows: readonly Row[]) => {
  console.log(`\n${what}\n${'page'.padEnd(26)}  before   after    more  pictures more  told  search alone`)
  for (const r of rows) console.log(`${r.name.padEnd(26)} ${`${r.before.toFixed(0)} ms`.padStart(8)} ${`${r.after.toFixed(0)} ms`.padStart(8)} ${`${(r.after - r.before).toFixed(1)}`.padStart(7)} ${String(r.more).padStart(9)} ${String(r.told).padStart(10)} ${r.search.toFixed(2).padStart(10)} ms`)
  const before = sum(rows.map(r => r.before)) / rows.length, after = sum(rows.map(r => r.after)) / rows.length
  console.log(`on average a drawing takes ${after.toFixed(0)} ms, and took ${before.toFixed(0)}: ${(after - before).toFixed(1)} ms more, ${((after / before - 1) * 100).toFixed(1)}%. The middle one of the ${rows.length} takes ${median(rows.map(r => r.after - r.before)).toFixed(1)} ms more. The search alone takes ${(sum(rows.map(r => r.search)) / rows.length).toFixed(2)} ms. Another picture is taken of ${rows.filter(r => r.more > 0).length}`)
}
try {
  const files = (await readdir(PAGES)).filter(f => f.endsWith('.html')).toSorted(), plain: Row[] = [], struck: Row[] = []
  console.log(`${process.platform} ${process.arch}, ${real.product}; the middle of ${ROUNDS} drawings by each engine, by turns`)
  for (const file of files) {
    const html = await readFile(new URL(file, PAGES), 'utf8'), name = file.replace('.html', '')
    plain.push(...await compare(name, html)); struck.push(...await compare(name, crossed(html)))
    console.log(`${name} is done`)
  }
  say('the pages as they are', plain); say('with a line through the first and through the last words of each page', struck)
} finally { await real.close() }
