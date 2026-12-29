// Draws a small page again and again and counts the drawings that never come, with the browser started as it is and
// without the flag that mends a standstill of its windows. A browser draws a few pages and makes room for a new one.
//   node run/stall.ts ENGINE NAME SECONDS
import { resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { start } from '../test/program.ts'

const [engine = '', name = '', seconds = '200'] = process.argv.slice(2)
/** A drawing of this page takes a second or two, and some seconds on a busy machine. */
const NEVER = 45_000, OF_ONE_BROWSER = 5
const PAGE = `<!doctype html><style>@keyframes fade { 50% { opacity: .4 } } body { margin: 40px; font: 18px/1.5 sans-serif } b { animation: fade 150ms steps(1) infinite }
  @media (min-width: 700px) { main { columns: 2 } } @media (min-width: 1000px) { main { columns: 3 } }</style><main><h1>Bread</h1><p>Rye, wheat and barley, baked <b>at night</b>.</p><p>Open from seven.</p></main>`
const begun = performance.now(), took: number[] = []
let never = 0, browsers = 0
while (performance.now() - begun < Number(seconds) * 1000) {
  const ends: (() => unknown)[] = [], given = new AbortController()
  const t = { after: (end: () => unknown) => { ends.push(end) }, signal: given.signal } as unknown as TestContext
  const { told, draft, hello, pid } = await start(t, resolve(engine, 'serve.ts'))
  await hello()
  browsers++
  let isGone = false
  for (let i = 0; i < OF_ONE_BROWSER && !isGone; i++) {
    const from = performance.now(), came = told({ ask: 'draw', draft: await draft(PAGE.replace('Bread', `Bread ${browsers}.${i}`)), frames: ['390', '1440'], brief: '' }).then(() => 'came', (problem: unknown) => String(problem))
    const what = await Promise.race([came, pause(NEVER, 'never', { ref: false })])
    if (what === 'came') { took.push(performance.now() - from); continue }
    isGone = true
    if (what === 'never') never++
    console.log(`STALL ${name}: drawing ${i + 1} of browser ${browsers}: ${what}`)
    process.kill(pid)
  }
  for (const end of ends) await end()
}
took.sort((a, b) => a - b)
console.log(`STALL ${name}: ${never} never came of ${took.length + never} drawings by ${browsers} browsers; median ${Math.round(took[Math.floor(took.length / 2)] ?? 0)} ms, longest ${Math.round(took.at(-1) ?? 0)} ms`)
