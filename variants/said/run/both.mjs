// What this engine says of the edits that eight designs went through, and what the one in ./older says of them.
// Each draws for itself, as inside the add-on. A line with + is new, and one with - only the older one says.
//   node run/both.mjs /tmp/out
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { told as sorted } from '../src/difference/told.ts'
import { orderOf } from '../src/order.ts'

// PROGRAM is for trying this script without a browser.
const { sources, start } = await import(process.env.PROGRAM ?? '../test/program.ts')
const [out = '/tmp/out'] = process.argv.slice(2), designs = JSON.parse(readFileSync(new URL('./drafts.json', import.meta.url), 'utf8'))
const lines = [], say = line => { lines.push(line); console.log(line) }
const ends = [], t = { after: end => { ends.push(end) }, signal: new AbortController().signal }

/** An engine, and beside it what the add-on does with the lines of a foundation. */
async function engine(program) {
  const { hello, told, kept } = await start(t, program)
  await hello()
  const keep = pieces => Promise.all(pieces.map(async ({ name, text }) => ({ name, text: await kept.put(text) })))
  const decided = foundation => ({ foundation, order: orderOf(foundation.lines.filter(l => !l.sort.startsWith('keep')).map(({ key, needs }) => ({ name: key, needs }))).names })
  const draw = async (draft, frames) => {
    await told({ ask: 'fonts', draft })
    return (await told({ ask: 'draw', draft, frames, brief: '' })).frames.map(f => f.facts)
  }
  /** One that cannot be drawn is a draft all the same. */
  const drawn = (draft, frames) => draw(draft, frames).catch(problem => { say(`   not drawn: ${problem.message.split('\n')[0].slice(0, 200)}`); return undefined })
  const changed = async (foundation, text) => {
    let all = foundation.lines
    const { changes } = await told({ ask: 'changes', text, known: all.map(({ key, sort }) => ({ key, sort })) })
    for (const change of changes) {
      if ('drop' in change) { all = all.filter(l => l.key !== change.drop); continue }
      const at = all.findIndex(l => l.key === change.set.key), last = all.findLastIndex(l => l.sort === change.set.sort)
      all = at < 0 ? all.toSpliced(last < 0 ? all.length : last + 1, 0, change.set) : all.with(at, change.set)
    }
    return { ...foundation, lines: all }
  }
  return {
    async first({ foundation, page, parts = {}, lang, frames }) {
      const draft = { lang, pictures: [], sheet: await kept.put(page), parts: await keep(Object.entries(parts).map(([name, text]) => ({ name, text }))), ...decided(await told({ ask: 'read', text: foundation })) }
      return { draft, frames, facts: await drawn(draft, frames) }
    },
    async next({ draft, frames, facts }, { foundation, page = [] }) {
      const made = await told({ ask: 'edit', sheet: draft.sheet, parts: draft.parts, edits: page })
      const next = { ...draft, sheet: await kept.put(made.sheet), parts: await keep(made.parts), ...decided(foundation ? await changed(draft.foundation, foundation) : draft.foundation) }
      const textOf = ({ foundation: { lines: all } }, name) => all.find(l => l.key === name)?.text, names = [...new Set([...draft.order, ...next.order])].filter(name => textOf(draft, name) !== textOf(next, name))
      const now = await drawn(next, frames), state = { draft: next, frames, facts: now }
      if (!facts || !now) return { state, said: [] }
      const { changes, same } = await told({ ask: 'differ', before: facts, after: now, marks: made.marks }), { asked, followed, unasked } = sorted([...names, ...made.edited], changes)
      return { state, said: [...[['NOT ASKED FOR', unasked], ['so', followed], ['you changed', asked]].flatMap(([title, all]) => all.map(c => `${title}: ${c.say}`)), ...same.map(line => `the same: ${line}`)] }
    },
  }
}

const [now, older] = [await engine(sources), await engine(fileURLToPath(new URL('./older/serve.ts', import.meta.url)))], unasked = { now: 0, older: 0 }
for (const [name, [first, ...edits]] of Object.entries(designs)) {
  let [a, b] = await Promise.all([now, older].map(one => one.first(first)))
  for (const edit of edits) {
    say(`\n== ${name}/${edit.n}`)
    try {
      const [x, y] = await Promise.all([now.next(a, edit), older.next(b, edit)])
      a = x.state
      b = y.state
      for (const line of x.said) say(`   ${y.said.includes(line) ? ' ' : '+'} ${line}`)
      for (const line of y.said) if (!x.said.includes(line)) say(`   - ${line}`)
      unasked.now += x.said.filter(l => l.startsWith('NOT')).length
      unasked.older += y.said.filter(l => l.startsWith('NOT')).length
    } catch (problem) { say(`   ${problem.message.split('\n').slice(0, 3).join(' | ').slice(0, 400)}`); break }
  }
}
say(`\nnot asked for: ${unasked.older} lines before, ${unasked.now} now`)
writeFileSync(join(out, 'said.txt'), `${lines.join('\n')}\n`)
for (const end of ends) await end()
