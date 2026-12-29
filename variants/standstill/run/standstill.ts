// Starts browser after browser, has each draw one small page at two widths, and counts those where the browser comes to
// a standstill: it answers nothing any more while something that was asked is still open. A slow machine is no standstill.
//   node run/standstill.ts ENGINE NAME SECONDS TRACE-FILE
import { existsSync, readFileSync, rmSync, statSync } from 'node:fs'
import { resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { start } from '../test/program.ts'

const [engine = '', name = '', seconds = '240', trace = ''] = process.argv.slice(2), SILENT = 45_000
const PAGE = `<!doctype html><style>@keyframes fade { 50% { opacity: .4 } } body { margin: 40px; font: 18px/1.5 sans-serif } b { animation: fade 150ms steps(1) infinite }
  @media (min-width: 700px) { main { columns: 2 } } @media (min-width: 1000px) { main { columns: 3 } }</style><main><h1>Bread</h1><p>Rye, wheat and barley, baked <b>at night</b>.</p><p>Open from seven.</p></main>`
/** What was asked and not answered, and for how long. */
const open = () => {
  const asked = new Map<number, [string, number]>()
  for (const line of readFileSync(trace, 'utf8').trim().split('\n')) { const [id, what, at] = JSON.parse(line) as [number, string, number]; if (what) asked.set(id, [what, at]); else asked.delete(id) }
  return [...asked.values()].map(([what, at]) => `${what}, ${Math.round((Date.now() - at) / 1000)} s`)
}
const begun = performance.now(), took: number[] = []
let still = 0, other = 0
while (performance.now() - begun < Number(seconds) * 1000) {
  rmSync(trace, { force: true })
  const ends: (() => unknown)[] = [], given = new AbortController()
  const t = { after: (end: () => unknown) => { ends.push(end) }, signal: given.signal } as unknown as TestContext
  const { told, draft, hello, pid } = await start(t, resolve(engine, 'serve.ts'), { ...process.env, TRACE: trace })
  const { none } = await hello()
  if (none) throw new Error(none.say.join('\n'))
  const from = performance.now()
  let answer: string | undefined
  void told({ ask: 'draw', draft: await draft(PAGE), frames: ['390', '1440'], brief: '' }).then(() => { answer = 'came' }, (problem: unknown) => { answer = String(problem) })
  while (answer === undefined) {
    await pause(50)
    if (existsSync(trace) && Date.now() - statSync(trace).mtimeMs > SILENT) break
  }
  if (answer === 'came') took.push(performance.now() - from)
  else if (answer === undefined) { still++; console.log(`STANDSTILL ${name}, browser ${took.length + still + other}: nothing was answered for ${SILENT / 1000} s; open: ${open().join(' | ')}`); process.kill(pid) }
  else { other++; console.log(`STANDSTILL ${name}, browser ${took.length + still + other}: ${answer.slice(0, 200)}`) }
  for (const end of ends) await end()
  if (other > 2 && !took.length) throw new Error('no drawing came at all, so nothing is measured')
}
took.sort((a, b) => a - b)
console.log(`STANDSTILL ${name}: ${still} of ${took.length + still + other} browsers stood still${other ? `, ${other} ended otherwise` : ''}; the others took ${Math.round(took[Math.floor(took.length / 2)] ?? 0)} ms in the middle, ${Math.round(took.at(-1) ?? 0)} ms at most`)
