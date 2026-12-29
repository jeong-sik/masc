// Whether widths can be looked at beside each other: in one page after another, in several pages of one browser, or in
// several browsers. The same four looks each time, and the browsers run already.
import { readFileSync } from 'node:fs'
import { cpus } from 'node:os'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import { browser } from '../test/program.ts'

const html = compose({ html: readFileSync('scripts/planted/tasteful-pricing.html', 'utf8'), lang: 'ko', css: '', parts: [], assets: new Map() } as unknown as Parameters<typeof compose>[0]).drawn
const FRAMES = ['1440', '390', '1024', '768'].map(w => readFrame(w)!), ROUNDS = 5
const look = async (one: Browser, frames: typeof FRAMES) => {
  const drawing = await draw(one, html)
  try { for (const frame of frames) await drawing.see(frame) } finally { await drawing.close() }
}
const all = await Promise.all(FRAMES.map(() => startBrowser(browser!))), [first, second] = all
const ways: Record<string, () => Promise<unknown>> = {
  'one page, one after the other': () => look(first!, FRAMES),
  'two pages of one browser': () => Promise.all([look(first!, FRAMES.slice(0, 2)), look(first!, FRAMES.slice(2))]),
  'four pages of one browser': () => Promise.all(FRAMES.map(f => look(first!, [f]))),
  'two browsers': () => Promise.all([look(first!, FRAMES.slice(0, 2)), look(second!, FRAMES.slice(2))]),
  'four browsers': () => Promise.all(FRAMES.map((f, i) => look(all[i]!, [f]))),
}
console.log(`BESIDE ${cpus().length} processors`)
try {
  for (const work of Object.values(ways)) await work()
  const took = new Map(Object.keys(ways).map(name => [name, [] as number[]]))
  for (let round = 0; round < ROUNDS; round++) for (const [name, work] of Object.entries(ways)) { const from = performance.now(); await work(); took.get(name)!.push(performance.now() - from) }
  for (const [name, all] of took) console.log(`BESIDE ${name.padEnd(30)} ${Math.round(all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!)} ms   [${all.map(Math.round).join(' ')}]`)
  const from = performance.now(), fresh = await startBrowser(browser!)
  console.log(`BESIDE a browser starts in ${Math.round(performance.now() - from)} ms`)
  await fresh.close()
} finally { await Promise.all(all.map(b => b.close())) }
