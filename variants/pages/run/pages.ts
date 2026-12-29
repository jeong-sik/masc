// How long a drawing takes, how much memory it holds and whether it comes out alike when so many of its pages are open at once.
import { execFile } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { isDeepStrictEqual, promisify } from 'node:util'
import { start } from '../test/program.ts'

const MANY = ['1', '2', '3', '4', '6'], PAGES = ['tasteful-pricing', 'tasteful-bakery'], ROUNDS = 4, OFTEN = 14
const ends: (() => unknown)[] = [], run = promisify(execFile)
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
type Engine = Awaited<ReturnType<typeof start>>
const draw = async ({ told, draft }: Engine, html: string) => told({ ask: 'draw', draft: await draft(html), frames: ['390', '1440'], brief: '' })
const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!
const timed = async (work: () => Promise<unknown>) => { const from = performance.now(); await work(); return Math.round(performance.now() - from) }

/** What all programs hold that this one started, in MB, as limits.ts weighs them. */
async function weigh(root: number): Promise<number> {
  const { stdout } = await run('ps', ['-axo', 'pid=,ppid=,rss=']), rows = stdout.trim().split('\n').map(row => row.trim().split(/\s+/).map(Number) as [number, number, number])
  const theirs = new Set([root])
  for (let before = 0; before !== theirs.size;) { before = theirs.size; for (const [pid, parent] of rows) if (theirs.has(parent)) theirs.add(pid) }
  return rows.reduce((sum, [pid, , held]) => sum + (theirs.has(pid) && pid !== root ? held / 1024 : 0), 0)
}
async function peak(engine: Engine, work: () => Promise<unknown>): Promise<number> {
  let most = 0, on = true
  const watching = (async () => { while (on) { most = Math.max(most, await weigh(engine.pid)); await pause(40) } })()
  await work()
  on = false
  await watching
  return Math.round(most)
}

console.log(`PAGES ${availableParallelism()} processors`)
try {
  const engines = new Map<string, Engine>()
  for (const n of MANY) { const one = await start(t, resolve(`run/n${n}/serve.ts`)); const { none } = await one.hello(); if (none) throw new Error(none.say.join('\n')); engines.set(n, one) }
  for (const page of PAGES) {
    const html = readFileSync(`scripts/planted/${page}.html`, 'utf8'), took = new Map(MANY.map(n => [n, [] as number[]])), first = await draw(engines.get('1')!, html)
    for (const [n, engine] of engines) { const same = isDeepStrictEqual(await draw(engine, html), first); console.log(`PAGES ${page}: with ${n} at once it comes out ${same ? 'ALIKE' : 'OTHERWISE'}`) }
    for (let round = 0; round < ROUNDS; round++) for (const [n, engine] of round % 2 ? [...engines].reverse() : [...engines]) took.get(n)!.push(await timed(() => draw(engine, html)))
    for (const [n, engine] of engines) console.log(`PAGES ${page}: ${n} at once ${String(middle(took.get(n)!)).padStart(5)} ms   [${took.get(n)!.join(' ')}]   at most ${await peak(engine, () => draw(engine, html))} MB`)
  }
  // Whether one waits now and then for something that does not come.
  const html = readFileSync('scripts/planted/tasteful-bakery.html', 'utf8')
  for (const n of ['2', '4']) { const all: number[] = []; for (let i = 0; i < OFTEN; i++) all.push(await timed(() => draw(engines.get(n)!, html))); console.log(`PAGES often, ${n} at once: median ${middle(all)} ms, longest ${Math.max(...all)} ms   [${all.join(' ')}]`) }
} finally { for (const end of ends) await end() }
console.log(`PAGES in ${Math.round(performance.now() / 1000)} s`)
