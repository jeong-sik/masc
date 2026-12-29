// Asks two engines for the same drawings and holds what they answer against each other: every answer, and by their
// names the bytes of every picture, outline and record. Where the two differ, each is asked once more, so that what one
// engine does otherwise from one time to the next is told apart from what the change does.
//   node run/both.ts OLD-ENGINE SHARD OF
import { readdirSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import type { TestContext } from 'node:test'
import { isDeepStrictEqual } from 'node:util'
import { start } from '../test/program.ts'

const [old = '', share = '0', of = '1'] = process.argv.slice(2), PAGES = 'scripts/planted', FRAMES = ['390', '1440']
const ends: (() => unknown)[] = []
const t = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
type Engine = Awaited<ReturnType<typeof start>>

async function open(program: string): Promise<Engine> {
  const engine = await start(t, program), { none } = await engine.hello()
  if (none) throw new Error(none.say.join('\n'))
  return engine
}

/** A page, its cases, and the same page after an edit, with what came out otherwise. */
async function all({ ask, told, draft }: Engine, html: string) {
  const edited = html.replace(/font-size:\s*(\d+)px/, (_, size: string) => `font-size:${Number(size) + 3}px`)
  if (edited === html) throw new Error('there is nothing to edit')
  const before = await draft(html), after = await draft(edited)
  const asked = async (question: Parameters<Engine['ask']>[0]) => { const { id: _, ...answer } = await ask(question); return answer }
  const fonts = await told({ ask: 'fonts', draft: before })
  const drawn = await told({ ask: 'draw', draft: before, frames: FRAMES, brief: '' })
  const alone = await told({ ask: 'draw', draft: before, frames: ['390'], brief: '' }), turned = await told({ ask: 'draw', draft: before, frames: ['1440', '390'], brief: '' })
  const cases = await asked({ ask: 'look', draft: before, frame: '390', scale: 1, cases: [{ state: 'hover' }, { state: 'focus' }, { stress: 'long' }] })
  const hover = await asked({ ask: 'look', draft: before, frame: '1440', scale: 1, state: 'hover' })
  const again = await told({ ask: 'draw', draft: after, frames: FRAMES, brief: '' })
  const changes = await told({ ask: 'differ', before: drawn.frames.map(f => f.facts), after: again.frames.map(f => f.facts) })
  return { fonts, drawn, alone, turned, cases, hover, again, changes }
}

interface Other { readonly at: string; readonly was: unknown; readonly is: unknown }
function others(was: unknown, is: unknown, at = ''): Other[] {
  if (isDeepStrictEqual(was, is)) return []
  if (typeof was !== 'object' || typeof is !== 'object' || !was || !is) return [{ at, was, is }]
  const one = was as Record<string, unknown>, two = is as Record<string, unknown>
  return [...new Set([...Object.keys(one), ...Object.keys(two)])].flatMap(key => others(one[key], two[key], `${at}/${key}`))
}
const short = (value: unknown) => (JSON.stringify(value) ?? 'nothing').slice(0, 160)

const pages = readdirSync(PAGES).filter(f => f.endsWith('.html')).sort().filter((_, i) => i % Number(of) === Number(share))
let alike = 0, unsteady = 0, changed = 0
try {
  const [was, is] = await Promise.all([open(resolve(old, 'serve.ts')), open(resolve('serve.ts'))])
  for (const file of pages) {
    const html = readFileSync(join(PAGES, file), 'utf8'), [a, b] = await Promise.all([all(was, html), all(is, html)]), found = others(a, b)
    // A question that both refuse, or an edit that nothing shows, would be alike too.
    if (!a.changes.changes.length || 'no' in a.cases) throw new Error(`${file} asks for too little: ${short(a.changes)} ${short(a.cases)}`)
    if (!found.length) {
      alike++
      console.log(`ALIKE ${file}: ${a.drawn.bounds.flatMap(bound => bound.readings).length} readings, ${a.changes.changes.length} changes after the edit, hover ${'no' in a.hover ? 'refused' : 'drawn'}, missing fonts ${a.fonts.missing.length}`)
      continue
    }
    const [aAgain, bAgain] = await Promise.all([all(was, html), all(is, html)]), moves = new Set([...others(a, aAgain), ...others(b, bAgain)].map(o => o.at)), steady = found.filter(o => !moves.has(o.at))
    if (!steady.length) { unsteady++; console.log(`UNSTEADY ${file}: ${found.map(o => o.at).join(', ')}, and an engine differs there from itself too`); continue }
    changed++
    for (const { at, was: one, is: two } of steady) {
      console.log(`OTHERWISE ${file} ${at}: ${short(one)} | ${short(two)}`)
      if (!/\/facts$/.test(at)) continue
      const [first, second] = await Promise.all([was.drawn.get(String(one)), is.drawn.get(String(two))])
      for (const o of others(JSON.parse(first!.toString('utf8')), JSON.parse(second!.toString('utf8'))).slice(0, 6)) console.log(`  ${o.at}: ${short(o.was)} | ${short(o.is)}`)
    }
  }
} finally { for (const end of ends) await end() }
console.log(`share ${share}: ${pages.length} pages, ${alike} alike, ${unsteady} unsteady by themselves, ${changed} otherwise, in ${Math.round(performance.now() / 1000)} s`)
if (changed || alike + unsteady !== pages.length) process.exitCode = 1
