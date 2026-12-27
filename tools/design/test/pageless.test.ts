// A draft without a page, as the add-on asks for it: what its foundation
// decides stands in every drawing of it, and nobody takes that for a page.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Draft } from '../src/protocol.ts'
import { decided } from './decided.ts'
import { drawing, start } from './program.ts'

const BREAD = `foundation slow-bread "Bread that takes a night"
keep contrast(ink, paper) >= 7
keep sizes <= 4
colour
  paper = #f3ead7
  ink = #2b1d14`
const ONE_MORE = `${BREAD}\n  ember = #b3401a   because the oven is seen from the street`

test('a draft without a page shows what is decided, and a line more is in the next drawing', { ...drawing, timeout: 240_000 }, async t => {
  const { ask, told, hello, kept, drawn } = await start(t)
  await hello()
  const sheet = await kept.put(' \n'), read = async (name: string) => (await drawn.get(name))!.toString('utf8')
  const draftOf = async (text: string): Promise<Draft> => ({ lang: 'en', foundation: await told({ ask: 'read', text }), order: [...decided(text).values.keys()], sheet, parts: [], pictures: [] })
  const draw = async (draft: Draft, frame = '390') => { const made = await told({ ask: 'draw', draft, frames: [frame], brief: '' }); return { made, shown: made.frames[0]! } }
  const next = await draftOf(ONE_MORE), before = await draw(await draftOf(BREAD)), after = await draw(next)
  const line = (await read(after.shown.outline)).split('\n').find(l => l.includes('ember'))
  assert.doesNotMatch(await read(before.shown.outline), /ember/)
  assert.ok(line)
  // What a page promises is not held against a drawing that is none.
  const readings = after.made.bounds.filter(b => b.sort !== 'house').map(b => [b.text, b.readings.length])
  assert.deepEqual(readings, [['contrast(ink, paper) >= 7', 1], ['sizes <= 4', 0]])

  // Whoever looks closer looks at the same drawing.
  const mark = /\be\d+\b/.exec(line)![0], look = (at?: string) => told({ ask: 'look', draft: next, frame: '390', scale: 1, ...(at === undefined ? {} : { at }) })
  assert.ok((await look(mark)).width > 0)
  assert.ok((await look()).say.join().includes(`${after.shown.width}x${after.shown.height}px`))

  // Its elements are nobody's to change, and its lines are.
  const same = await told({ ask: 'edit', sheet, parts: [], edits: [] })
  assert.deepEqual([same.marks, same.edited], [[], []])
  const refused = [await ask({ ask: 'edit', sheet, parts: [], edits: [{ remove: mark }] }), await ask({ ask: 'element', sheet, parts: [], mark })]
  assert.deepEqual(refused.map(a => 'no' in a && a.no.why), ['not_applied', 'no_place'])
  const { changes, same: still } = await told({ ask: 'differ', before: [before.shown.facts], after: [after.shown.facts], marks: same.marks })
  assert.deepEqual([changes.map(c => c.key), still], [['ember'], []])
  const page = await draw({ ...next, sheet: await kept.put('<main><h1>Slow bread</h1></main>') })
  assert.deepEqual((await told({ ask: 'differ', before: [after.shown.facts], after: [page.shown.facts] })).changes.map(c => c.key), ['<page>'])

  const goesOut = async (draft: Draft, { made: { page }, shown: { frame, picture, facts } }: typeof after) => {
    const { files } = await told({ ask: 'carry', draft, page, pictures: [{ frame, picture, facts }], name: 'slow-bread', version: '1.0.0', story: [] })
    return files.map(f => f.name).filter(name => name.endsWith('.html'))
  }
  assert.deepEqual(await goesOut(next, after), ['slow-bread/specimen.html'])
  // Its parts can be drawn before there is a page, and go out as they were seen.
  const set: Draft = { ...next, parts: [{ name: 'act-button', text: await kept.put('<button type="button">Order</button>') }] }
  assert.deepEqual(await goesOut(set, await draw(set, 'parts')), ['slow-bread/parts.html', 'slow-bread/parts/act-button.html', 'slow-bread/specimen.html'])
})
