// Whether it saves time to have the browser start no programs that wait for pages which never come. Two engines draw the
// same pages in turns on one machine: the one in run/old as it is, and this one with the flag.
import { readFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { join, resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { isDeepStrictEqual } from 'node:util'
import { start } from '../test/program.ts'

const ends: (() => unknown)[] = []
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
type Engine = Awaited<ReturnType<typeof start>>
const draw = async ({ told, draft }: Engine, html: string) => told({ ask: 'draw', draft: await draft(html), frames: ['390', '1440'], brief: '' })
const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!
try {
  const both = { was: await start(t, resolve('run/old/serve.ts')), is: await start(t, resolve('serve.ts')) }
  for (const engine of Object.values(both)) { const { none } = await engine.hello(); if (none) throw new Error(none.say.join('\n')) }
  for (const [page, rounds] of [['tasteful-bakery', 6], ['tasteful-pricing', 5]] as const) {
    const html = readFileSync(join('scripts/planted', `${page}.html`), 'utf8'), took = { was: [] as number[], is: [] as number[] }
    const alike = isDeepStrictEqual(await draw(both.was, html), await draw(both.is, html))
    for (let round = 0; round < rounds; round++) for (const who of round % 2 ? ['is', 'was'] as const : ['was', 'is'] as const) { const from = performance.now(); await draw(both[who], html); took[who].push(Math.round(performance.now() - from)) }
    const was = middle(took.was), is = middle(took.is)
    console.log(`SPARE ${availableParallelism()} processors, ${page}: ${alike ? 'ALIKE' : 'OTHERWISE'}, before ${was} ms, after ${is} ms, ${((is / was - 1) * 100).toFixed(0)}%   [${took.was.join(' ')}] [${took.is.join(' ')}]`)
  }
} finally { for (const end of ends) await end() }
