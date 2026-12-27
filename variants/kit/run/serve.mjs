// node run/serve.mjs OUT: the same through the line of the add-on: what is answered to a drawing of the parts, to a look at one of them, to a
// question about its markup and to a place that somebody points at.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { start } from '../test/program.ts'
import { part, say, SET, setIn, short } from './common.mjs'

const out = process.argv[2], after = []
await mkdir(out, { recursive: true })
const { ask, told, kept, drawn, hello } = await start({ after: work => { after.push(work) }, signal: new AbortController().signal })
const { product } = { product: short(await hello()) }
say(product)
const set = await setIn('look-a', 'odd'), text = await readFile(join(SET, 'look-a.txt'), 'utf8'), foundation = await told({ ask: 'read', text })
const parts = await Promise.all(set.parts.map(async p => ({ name: p.name, text: await kept.put(p.html) }))), order = [...set.foundation.values.keys()]
const draft = { lang: 'ko', foundation, order, sheet: await kept.put(set.page), parts, pictures: [] }
let sheet
await part('draw', async () => {
  const began = performance.now(), made = await told({ ask: 'draw', draft, frames: ['parts', '390'], brief: '' })
  sheet = made.frames[0]
  say(`  ${Math.round(performance.now() - began)} ms; ${made.frames.map(f => `${f.frame} ${f.width}x${f.height}`).join(', ')}`)
  for (const [name, sha] of Object.entries({ outline: sheet.outline, facts: sheet.facts, picture: sheet.picture })) say(`  ${name}: ${(await drawn.get(sha)).length} bytes`)
  await writeFile(join(out, 'outline.txt'), await drawn.get(sheet.outline))
  for (const line of made.notes) say(`  note: ${line}`)
  for (const line of made.lacking) say(`  lacking: ${line}`)
  for (const b of made.bounds.filter(b => b.sort !== 'house')) say(`  ${b.text}: ${b.readings.map(r => r.say).slice(0, 2).join(' | ')}`)
})
const answered = async question => { const answer = await ask(question); return 'no' in answer ? `NO ${answer.no.why}: ${answer.no.say.join(' ')}` : answer.ok }
await part('look', async () => {
  const look = { ask: 'look', draft, frame: 'parts', scale: 1 }
  for (const more of [{}, { at: 'act-button' }, { at: 'act-button:2:hover' }, { at: 'e5@pick-one:open' }, { at: 'e12' }, { at: 'act-button:checked' }, { at: 'act-button', state: 'hover' }, { frame: '390', at: 'act-button' }]) {
    const answer = await answered({ ...look, ...more })
    say(`  ${short(more)}: ${typeof answer === 'string' ? answer : `${answer.width}x${answer.height}; ${answer.say.join('; ')}`}`)
  }
})
await part('element', async () => {
  for (const mark of ['act-button:2:hover', 'act-button:hover/e2', 'e5@pick-one:open', 'check-box:3', 'check-box:9', 'day-fold/e2']) say(`  ${mark}: ${short(await answered({ ask: 'element', sheet: draft.sheet, parts, mark })).slice(0, 300)}`)
})
await part('place', async () => {
  const facts = JSON.parse((await drawn.get(sheet.facts)).toString('utf8'))
  for (const mark of ['act-button:2:hover', 'e5@pick-one:open', 'text-field:focus/e3']) {
    const n = facts.nodes.find(one => one.mark === mark)
    say(`  the middle of ${mark}: ${n ? short(await answered({ ask: 'place', facts: sheet.facts, x: n.x + n.w / 2, y: n.y + n.h / 2 })) : 'is not in the facts'}`)
  }
})
await part('no page yet', async () => {
  const made = await told({ ask: 'draw', draft: { ...draft, sheet: await kept.put('\n') }, frames: ['parts'], brief: '' })
  for (const line of [...made.notes, ...made.lacking]) say(`  ${line}`)
})
for (const work of after) await work()
process.exit(0)
