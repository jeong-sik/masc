// Where the time of one drawing goes: in the browser, by what it was asked for, and beside it.
//   node run/where.ts TRACE-FILE PROFILE-FOLDER
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { TestContext } from 'node:test'
import { sources, start } from '../test/program.ts'

const [trace = '', profile = ''] = process.argv.slice(2), ROUNDS = 5, clock = () => performance.timeOrigin + performance.now()
const ends: (() => unknown)[] = []
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
const windows: { page: string; from: number; to: number }[] = []
try {
  const engine = await start(t, sources, { ...process.env, TRACE: trace, NODE_OPTIONS: `--cpu-prof --cpu-prof-dir=${profile}` })
  await engine.hello()
  for (const page of ['tasteful-bakery', 'tasteful-pricing', 'plain-essay']) {
    const draft = await engine.draft(readFileSync(join('scripts/planted', `${page}.html`), 'utf8')), draw = () => engine.told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
    await engine.told({ ask: 'fonts', draft })
    await draw()
    for (let round = 0; round < ROUNDS; round++) { const from = clock(); await draw(); windows.push({ page, from, to: clock() }) }
  }
} finally { for (const end of ends) await end() }

const calls = readFileSync(trace, 'utf8').trim().split('\n').map(line => JSON.parse(line) as [string, number, number])
for (const page of new Set(windows.map(w => w.page))) {
  const mine = windows.filter(w => w.page === page).toSorted((a, b) => (a.to - a.from) - (b.to - b.from)), { from, to } = mine[Math.floor(mine.length / 2)]!
  const inside = calls.filter(([, began, ended]) => began >= from && ended <= to).toSorted((a, b) => a[1] - b[1])
  let busy = 0, until = from
  for (const [, began, ended] of inside) { busy += Math.max(0, ended - Math.max(began, until)); until = Math.max(until, ended) }
  const by = new Map<string, { times: number; ms: number }>()
  for (const [what, began, ended] of inside) { const one = by.get(what) ?? { times: 0, ms: 0 }; by.set(what, { times: one.times + 1, ms: one.ms + ended - began }) }
  const widths = by.get('Emulation.setDeviceMetricsOverride')?.times ?? 0
  console.log(`WHERE ${page}: ${Math.round(to - from)} ms, of which the browser is waited for ${Math.round(busy)} ms and this program works alone ${Math.round(to - from - busy)} ms; laid out ${widths} times`)
  for (const [what, { times, ms }] of [...by].toSorted((a, b) => b[1].ms - a[1].ms).slice(0, 16)) console.log(`WHERE   ${String(Math.round(ms)).padStart(6)} ms  ${String(times).padStart(4)}×  ${what}`)
}
