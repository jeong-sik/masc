// What this engine and the one in ./older find on the drafts of eight designs, and on eight small pages.
// Some findings are worded otherwise. All else has to be as it was: the same promises, and for each the same values in the same order.
//   node run/reports.mjs /tmp/out
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { orderOf } from '../src/order.ts'

// PROGRAM is for trying this script without a browser.
const { sources, start } = await import(process.env.PROGRAM ?? '../test/program.ts')
const [out = '/tmp/out'] = process.argv.slice(2), designs = JSON.parse(readFileSync(new URL('./drafts.json', import.meta.url), 'utf8'))
const lines = [], say = line => { lines.push(line); console.log(line) }
const ends = [], t = { after: end => { ends.push(end) }, signal: new AbortController().signal }

const DARK = '#26150d', PALE = '#fffaf0', TEXT = 'The lines of this text are long enough to run over the width of the box that holds them, more than once.'
/** Words in a box of their own, and the same words in the same box of another element. */
const both = (box, words, own = '') => [`<p style="${box};${own}">${words}</p>`, `<div style="${box}"><p style="margin:0;${own}">${words}</p></div>`]
const PAGES = {
  'words at the sides': both(`width:max-content;margin:0;padding:8px 0;border:1px solid ${DARK}`, 'Sixty loaves'),
  'words on the upper line': both(`width:max-content;margin:0;padding:1px 12px;border:1px solid ${DARK}`, 'FRESH BREAD', 'text-box:trim-both cap alphabetic'),
  'words that run out': both(`width:6em;margin:0;padding:1em;border:1px solid ${DARK}`, 'Words that run out of it', 'white-space:nowrap'),
  'a text that has grown past its box': both(`box-sizing:border-box;width:240px;height:64px;margin:0 0 80px;padding:0 12px;border:4px solid ${DARK}`, TEXT),
}
const sheetOf = body => `<style>body{margin:0;padding:20px;background:${PALE};color:${DARK};font:16px/1.5 sans-serif}</style>${body}`

async function engine(program) {
  const { hello, told, kept } = await start(t, program)
  await hello()
  const keep = pieces => Promise.all(pieces.map(async ({ name, text }) => ({ name, text: await kept.put(text) })))
  const decided = foundation => ({ foundation, order: orderOf(foundation.lines.filter(l => !l.sort.startsWith('keep')).map(({ key, needs }) => ({ name: key, needs }))).names })
  const found = async (draft, frames) => {
    try {
      await told({ ask: 'fonts', draft })
      return (await told({ ask: 'draw', draft, frames, brief: '' })).bounds
    } catch (problem) { return problem.message.split('\n')[0].slice(0, 200) }
  }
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
    page: async html => found({ lang: 'en', order: [], sheet: await kept.put(sheetOf(html)), parts: [], pictures: [] }, ['390']),
    /** What was found on each draft of a design, one after the other. */
    async design([first, ...edits]) {
      let draft = {
        lang: first.lang, pictures: [], sheet: await kept.put(first.page),
        parts: await keep(Object.entries(first.parts ?? {}).map(([name, text]) => ({ name, text }))), ...decided(await told({ ask: 'read', text: first.foundation })),
      }
      const all = [[first.n, await found(draft, first.frames)]]
      for (const { n, foundation, page = [] } of edits) {
        const made = await told({ ask: 'edit', sheet: draft.sheet, parts: draft.parts, edits: page })
        draft = { ...draft, sheet: await kept.put(made.sheet), parts: await keep(made.parts), ...decided(foundation ? await changed(draft.foundation, foundation) : draft.foundation) }
        all.push([n, await found(draft, first.frames)])
      }
      return all
    },
  }
}

const sums = { drawn: 0, 'not drawn': 0, promises: 0, findings: 0, 'worded otherwise': 0, 'other than worded': 0 }, texts = new Set()
/** The older sentence, if the new one only calls a box its own. */
const spelled = (now, was) => (now.match(/\be\d+(?:\/e\d+)*\b/g) ?? []).some(mark => now.replaceAll('its own box', mark) === was)
function hold(what, now, was) {
  if (typeof now === 'string' || typeof was === 'string') { sums['not drawn']++; if (now !== was) { sums['other than worded']++; say(`!! ${what}: ${JSON.stringify([was, now])}`) } return }
  sums.drawn++
  if (now.length !== was.length) { sums['other than worded']++; say(`!! ${what}: ${was.length} promises before, ${now.length} now`); return }
  now.forEach((bound, i) => {
    const old = was[i], rest = ({ text: _, readings: __, ...more }) => JSON.stringify(more)
    sums.promises++
    if (bound.text !== old.text && !texts.has(old.text)) { texts.add(old.text); say(`a promise\n   - ${old.text}\n   + ${bound.text}`) }
    if (rest(bound) !== rest(old) || bound.readings.length !== old.readings.length) { sums['other than worded']++; say(`!! ${what}: ${old.text}: ${old.readings.length} readings before, ${bound.readings.length} now`); return }
    bound.readings.forEach((reading, j) => {
      const { say: before, ...facts } = old.readings[j], { say: after, ...held } = reading
      sums.findings++
      if (JSON.stringify(facts) !== JSON.stringify(held)) { sums['other than worded']++; say(`!! ${what}: ${JSON.stringify([facts, held])}`) }
      if (before === after) return
      sums['worded otherwise']++
      const isWorded = spelled(after, before)
      if (!isWorded) sums['other than worded']++
      say(`${isWorded ? '' : '!! '}${what}\n   - ${before}\n   + ${after}`)
    })
  })
}

const [now, older] = [await engine(sources), await engine(fileURLToPath(new URL('./older/serve.ts', import.meta.url)))]
for (const [name, [own, others]] of Object.entries(PAGES)) for (const [whose, html] of [['its own box', own], ['the box of another', others]]) {
  const [a, b] = await Promise.all([now.page(html), older.page(html)])
  hold(`${name}, ${whose}`, a, b)
  // What keeps its name is shown as well: there the two have to say the same.
  if (whose !== 'its own box' && typeof a !== 'string') for (const { say: line } of a.flatMap(bound => bound.readings)) if (/ (?:touches the side|stands \S+ (?:from|over) the|sticks out|is crossed by a line) /.test(line)) say(`${name}, ${whose}\n     ${line}`)
}
for (const [name, drafts] of Object.entries(designs)) {
  const [a, b] = await Promise.all([now.design(drafts), older.design(drafts)])
  a.forEach(([n, found], i) => hold(`${name}/${n}`, found, b[i][1]))
}
say(JSON.stringify(sums))
writeFileSync(join(out, 'own.txt'), `${lines.join('\n')}\n`)
for (const end of ends) await end()
process.exitCode = sums['other than worded'] ? 1 : 0
