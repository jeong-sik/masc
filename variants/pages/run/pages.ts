// How long a drawing takes, how much memory it holds and of what kind, when so many of its pages are open at once.
import { execFile } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { availableParallelism, platform } from 'node:os'
import { resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { start } from '../test/program.ts'

const MANY = platform() === 'darwin' ? ['1', '2', '3'] : ['1', '2', '3', '4'], PAGES = ['tasteful-pricing', 'plain-essay'], ROUNDS = 3
const ends: (() => unknown)[] = [], run = promisify(execFile)
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
type Engine = Awaited<ReturnType<typeof start>>
const draw = async ({ told, draft }: Engine, html: string) => told({ ask: 'draw', draft: await draft(html), frames: ['390', '1440'], brief: '' })
const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!
const timed = async (work: () => Promise<unknown>) => { const from = performance.now(); await work(); return Math.round(performance.now() - from) }

/** What all programs hold that this one started, in MB, by what they are. As limits.ts weighs them, what two share counts twice. On Linux also as it counts once. */
async function weigh(root: number): Promise<ReadonlyMap<string, number>> {
  const { stdout } = await run('ps', ['-axww', '-o', 'pid=,ppid=,rss=,command='], { maxBuffer: 1e8 })
  const rows = stdout.trim().split('\n').map(row => { const [pid, parent, held, ...words] = row.trim().split(/\s+/); return { pid: Number(pid), parent: Number(parent), held: Number(held) / 1024, words: words.join(' ') } })
  const theirs = new Set([root]), all = new Map<string, number>(), add = (what: string, held: number) => { all.set(what, (all.get(what) ?? 0) + held) }
  for (let before = 0; before !== theirs.size;) { before = theirs.size; for (const { pid, parent } of rows) if (theirs.has(parent)) theirs.add(pid) }
  for (const { pid, held, words } of rows) {
    if (!theirs.has(pid) || pid === root) continue
    const kind = /--type=([\w-]+)/.exec(words)?.[1] ?? 'browser'
    add('all', held); add(kind, held)
    if (kind === 'renderer') add('renderers', 1)
    if (platform() === 'linux') try { add('counted once', Number(/^Pss:\s+(\d+)/m.exec(readFileSync(`/proc/${pid}/smaps_rollup`, 'utf8'))?.[1] ?? 0) / 1024) } catch { /* It has ended. */ }
  }
  return all
}
async function peak(engine: Engine, work: () => Promise<unknown>): Promise<string> {
  let on = true
  const most = new Map<string, number>()
  const watching = (async () => { while (on) { for (const [what, held] of await weigh(engine.pid)) most.set(what, Math.max(most.get(what) ?? 0, held)); await pause(30) } })()
  await work()
  on = false
  await watching
  return [...most].filter(([, held]) => held >= 1).sort((a, b) => b[1] - a[1]).map(([what, held]) => `${what} ${Math.round(held)}`).join(', ')
}

console.log(`PAGES ${availableParallelism()} processors`)
try {
  const engines = new Map<string, Engine>()
  for (const n of MANY) { const one = await start(t, resolve(`run/n${n}/serve.ts`)); const { none } = await one.hello(); if (none) throw new Error(none.say.join('\n')); engines.set(n, one) }
  for (const page of PAGES) {
    const html = readFileSync(`scripts/planted/${page}.html`, 'utf8'), took = new Map(MANY.map(n => [n, [] as number[]]))
    for (const engine of engines.values()) await draw(engine, html)
    for (let round = 0; round < ROUNDS; round++) for (const [n, engine] of round % 2 ? [...engines].reverse() : [...engines]) took.get(n)!.push(await timed(() => draw(engine, html)))
    for (const [n, engine] of engines) console.log(`PAGES ${page}: ${n} at once ${String(middle(took.get(n)!)).padStart(5)} ms   [${took.get(n)!.join(' ')}]   at most MB: ${await peak(engine, () => draw(engine, html))}`)
  }
} finally { for (const end of ends) await end() }
console.log(`PAGES in ${Math.round(performance.now() / 1000)} s`)
