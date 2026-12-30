// Starts browser after browser, has each read the layout of one small page at three widths at once, and counts those that never end.
//   node run/stall.ts ENGINE NAME SECONDS TRACE-FILE
import { readFileSync, rmSync } from 'node:fs'
import { resolve } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { findBrowser } from '../src/find-browser.ts'

const [engine = '', name = '', seconds = '600', trace = ''] = process.argv.slice(2), NEVER = 25_000
process.env['TRACE'] = trace
const { startBrowser } = await import(resolve(engine, 'src/eyes/browser.ts')) as typeof import('../src/eyes/browser.ts')
const { openHand } = await import(resolve(engine, 'src/studio.ts')) as typeof import('../src/studio.ts')
const { frameOf } = await import(resolve(engine, 'src/serve/draft.ts')) as typeof import('../src/serve/draft.ts')
const program = await findBrowser(undefined)
if (!program) throw new Error('there is no browser')
const PAGES = [
  '<style>.fired { filter: url(#clay) }</style><svg viewBox="0 0 40 20" width="80" height="40"><filter id="clay" x="0" y="0" width="1" height="1"><feFlood flood-color="#b06c34"/></filter><path filter="url(#clay)" d="M0 0H10V20H0z"/><path class="fired" d="M30 0H40V20H30z"/></svg>',
  '<p><a href="#">Loaves</a> <s style="text-decoration-color: #b06c34">4,500</s> 4,000</p><ul><li>Rye</li><li>Wheat</li></ul>',
]
const jobOf = (html: string) => ({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] })
/** What was asked and not answered, and for how long. */
const open = () => {
  const asked = new Map<number, [string, number]>()
  for (const line of readFileSync(trace, 'utf8').trim().split('\n')) { const [id, what, at] = JSON.parse(line) as [number, string, number]; if (what) asked.set(id, [what, at]); else asked.delete(id) }
  return [...asked.values()].map(([what, at]) => `${what}, ${Math.round((Date.now() - at) / 1000)} s`)
}
const begun = performance.now(), took: number[] = []
let never = 0
while (performance.now() - begun < Number(seconds) * 1000) {
  rmSync(trace, { force: true })
  const eyes = await startBrowser(program), hand = openHand(eyes, { wear: async () => ({ cuts: [], unfetched: [], lacking: [], unheld: [] }) }), from = performance.now()
  const came = Promise.all(['360', '390', '440'].map((width, i) => hand.layout(jobOf(PAGES[(i + took.length) % PAGES.length]!), frameOf(width)))).then(() => 'came', (problem: unknown) => String(problem))
  const what = await Promise.race([came, pause(NEVER, 'never', { ref: false })])
  if (what === 'came') took.push(performance.now() - from)
  else { never++; console.log(`STALL ${name}, browser ${took.length + never}: ${what}; open: ${open().join(' | ')}`) }
  await eyes.close()
}
took.sort((a, b) => a - b)
console.log(`STALL ${name}: ${never} of ${took.length + never} browsers never answered; median ${Math.round(took[Math.floor(took.length / 2)] ?? 0)} ms, longest ${Math.round(took.at(-1) ?? 0)} ms`)
