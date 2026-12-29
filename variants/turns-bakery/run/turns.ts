// How long several engines take for one drawing, in turns on one machine, each round in another order.
//   node run/turns.ts PAGE ROUNDS NAME=FOLDER …
import { readFileSync } from 'node:fs'
import { availableParallelism, loadavg } from 'node:os'
import { join, resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { start } from '../test/program.ts'

const [page = '', rounds = '6', ...given] = process.argv.slice(2), ends: (() => unknown)[] = []
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
const part = (all: readonly number[], share: number) => Math.round(all.toSorted((a, b) => a - b)[Math.floor((all.length - 1) * share)]!)
try {
  const html = readFileSync(join('scripts/planted', `${page}.html`), 'utf8')
  const all = await Promise.all(given.map(async one => {
    const [name = '', folder = ''] = one.split('='), { hello, told, draft } = await start(t, resolve(folder, 'serve.ts')), { none } = await hello()
    if (none) throw new Error(none.say.join('\n'))
    const its = await draft(html)
    return { name, took: [] as number[], draw: () => told({ ask: 'draw', draft: its, frames: ['390', '1440'], brief: '' }) }
  }))
  for (const { draw } of all) await draw()
  for (let round = 0; round < Number(rounds); round++) for (let i = 0; i < all.length; i++) {
    const { took, draw } = all[(i + round) % all.length]!, began = performance.now()
    await draw()
    took.push(performance.now() - began)
  }
  const first = part(all[0]!.took, 0.5), against = (took: readonly number[]) => took.map((ms, round) => ms / all[0]!.took[round]!).toSorted((a, b) => a - b)[Math.floor((took.length - 1) / 2)]!
  for (const { name, took } of all) console.log(`TURNS ${process.platform} ${availableParallelism()} ${page} ${name.padEnd(6)} middle ${part(took, 0.5)} ms (${Math.round((part(took, 0.5) / first - 1) * 100)}%), in the same round ${Math.round((against(took) - 1) * 100)}%, fastest ${part(took, 0)}, quarter ${part(took, 0.25)}   [${took.map(Math.round).join(' ')}]`)
  console.log(`TURNS load ${loadavg().map(n => n.toFixed(1)).join(' ')}, ${Math.round(performance.now() / 1000)} s in all`)
} finally { for (const end of ends) await end() }
