// How long two engines take for the same drawings, in turns on one machine, so that both meet the same load.
//   node run/pace.ts OLD-ENGINE
import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { start } from '../test/program.ts'

const [old = ''] = process.argv.slice(2)
const ends: (() => unknown)[] = []
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
type Engine = Awaited<ReturnType<typeof start>>
type Draft = Awaited<ReturnType<Engine['draft']>>
const draw = ({ told }: Engine, draft: Draft) => told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
const cases = ({ told }: Engine, draft: Draft) => told({ ask: 'look', draft, frame: '390', scale: 1, cases: [{ state: 'hover' }, { state: 'focus' }, { stress: 'long' }] })
const WORK = [
  { page: 'tasteful-bakery', what: 'draw at 390 and 1440', work: draw, rounds: 5 },
  { page: 'tasteful-pricing', what: 'draw at 390 and 1440', work: draw, rounds: 5 },
  { page: 'tasteful-bakery', what: 'look at three cases', work: cases, rounds: 3 },
]
const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!
try {
  const both = { was: await start(t, resolve(old, 'serve.ts')), is: await start(t, resolve('serve.ts')) }
  for (const engine of Object.values(both)) { const { none } = await engine.hello(); if (none) throw new Error(none.say.join('\n')) }
  for (const { page, what, work, rounds } of WORK) {
    const html = readFileSync(join('scripts/planted', `${page}.html`), 'utf8'), drafts = { was: await both.was.draft(html), is: await both.is.draft(html) }
    // The first time starts a browser and reads the fonts.
    for (const who of ['was', 'is'] as const) { await both[who].told({ ask: 'fonts', draft: drafts[who] }); await work(both[who], drafts[who]) }
    const took = { was: [] as number[], is: [] as number[] }
    for (let round = 0; round < rounds; round++) for (const who of round % 2 ? ['is', 'was'] as const : ['was', 'is'] as const) {
      const began = performance.now()
      await work(both[who], drafts[who])
      took[who].push(performance.now() - began)
    }
    const was = middle(took.was), is = middle(took.is)
    console.log(`${page.padEnd(17)} ${what.padEnd(21)} before ${Math.round(was)} ms, after ${Math.round(is)} ms, ${((is / was - 1) * 100).toFixed(0)}%   [${took.was.map(Math.round).join(' ')}] [${took.is.map(Math.round).join(' ')}]`)
  }
} finally { for (const end of ends) await end() }
console.log(`in ${Math.round(performance.now() / 1000)} s`)
