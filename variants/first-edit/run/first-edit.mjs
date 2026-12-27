// What the engine answers when a page of masc's own dashboard, with the data of its tests, is imported and
// then edited for the first time. Everything is left in OUT as it came, so that the way of a Keeper through
// it can be counted afterwards.
//   node run/first-edit.mjs /tmp/out
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { orderOf } from '../src/order.ts'

// PROGRAM is for trying this script without a browser.
const { sources, start } = await import(process.env.PROGRAM ?? '../test/program.ts')
const [out = '/tmp/out'] = process.argv.slice(2), here = new URL('./pages/', import.meta.url)
const ends = [], t = { after: end => { ends.push(end) }, signal: new AbortController().signal }
const FRAMES = ['390', '1440'], MOST_SAID = 200
const { hello, told, ask, kept, drawn } = await start(t, sources)
await hello()

const decided = foundation => ({ foundation, order: orderOf(foundation.lines.filter(l => !l.sort.startsWith('keep')).map(({ key, needs }) => ({ name: key, needs }))).names })
async function changed(foundation, text) {
  let all = foundation.lines
  const { changes } = await told({ ask: 'changes', text, known: all.map(({ key, sort }) => ({ key, sort })) })
  for (const change of changes) {
    if ('drop' in change) { all = all.filter(l => l.key !== change.drop); continue }
    const at = all.findIndex(l => l.key === change.set.key), last = all.findLastIndex(l => l.sort === change.set.sort)
    all = at < 0 ? all.toSpliced(last < 0 ? all.length : last + 1, 0, change.set) : all.with(at, change.set)
  }
  return { ...foundation, lines: all }
}
const text = async (store, name) => (await store.get(name)).toString('utf8')
/** Draws a draft and leaves all that came of it in this folder. */
async function draw(folder, draft, withFacts) {
  mkdirSync(folder, { recursive: true })
  await told({ ask: 'fonts', draft })
  const began = performance.now(), made = await told({ ask: 'draw', draft, frames: FRAMES, brief: '' })
  for (const { frame, outline, glance, facts } of made.frames) {
    writeFileSync(join(folder, `outline-${frame}.txt`), await text(drawn, outline))
    writeFileSync(join(folder, `glance-${frame}.webp`), await drawn.get(glance))
    if (withFacts) writeFileSync(join(folder, `facts-${frame}.json`), await drawn.get(facts))
  }
  writeFileSync(join(folder, 'draw.json'), JSON.stringify({ ...made, took: Math.round(performance.now() - began) }))
  return made
}

/** The text of a rule from its selector to the end of one of its declarations, and the same with another value there. */
function valueIn(sheet, selector, property, value) {
  const at = sheet.search(new RegExp(`(?<=[}\\n;])\\s*${selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*\\{[^}]*?(?<![\\w-])${property}:`)), from = at + /^\s*/.exec(sheet.slice(at))[0].length
  if (at < 0) throw new Error(`no ${property} in ${selector}`)
  const colon = sheet.indexOf(`${property}:`, sheet.indexOf('{', from)) + property.length + 1, end = colon + /^[^;}]*/.exec(sheet.slice(colon))[0].length
  return { old: sheet.slice(from, end), new: `${sheet.slice(from, colon)} ${value}`, at: from }
}
const GREEN = 150
/** The same colour as it stands in the foundation, turned to green. */
const turned = (foundation, names) => names.map(name => `${name} = ${/oklch\([^)]*\)/.exec(foundation.lines.find(l => l.key === name).text)[0].replace(/ [\d.]+\)$/, ` ${GREEN})`)}`).join('\n')
/** What somebody asks for first, in several ways of going about it. */
const WALKS = {
  schedules: (sheet, foundation) => ({
    'words': { page: [{ old: '+ 새 예약', new: '+ 예약 만들기' }] },
    'words that stand three times': { page: [{ old: '알림', new: '소식' }] },
    'accent, by its name': { lines: turned(foundation, ['theme-accent']) },
    'accent, by what the page shows in blue': { lines: turned(foundation, ['focus', 'info', 'info-fg', 'cta-bg', 'cta-bg-hover']) },
    'one kind of button': { lines: 'button-primary-bg = oklch(0.85 0.14 150)' },
    'cards of the list, by the rule': { page: [valueIn(sheet, '.wk-schedule-list-item', 'padding', '0 var(--sp-4) var(--sp-4)')] },
    'cards of the numbers, by the rule': { page: [valueIn(sheet, '.wk-schedule-metrics', 'gap', 'var(--sp-4)')] },
    'cards, by the name of the space': { lines: 'sp-2 = 16px * density-scale' },
  }),
  lanes: (sheet, foundation) => ({
    'words': { page: [{ old: 'Patchbay 열기', new: 'Patchbay 시작' }] },
    'accent, by its name': { lines: turned(foundation, ['theme-accent']) },
    'accent, by what the page shows in blue': { lines: turned(foundation, ['focus', 'info', 'info-fg']) },
    'cards, by the rule': { page: [valueIn(sheet, '.ln-spotlight-grid', 'gap', 'var(--sp-4)')] },
    'cards, by the name of the space': { lines: 'sp-2 = 16px * density-scale' },
  }),
}

let failed = 0
for (const name of readdirSync(here).filter(file => file.endsWith('.html')).map(file => file.slice(0, -'.html'.length))) {
  const folder = join(out, name)
  mkdirSync(folder, { recursive: true })
  const bytes = readFileSync(new URL(`${name}.html`, here)), began = performance.now()
  const lifted = await told({ ask: 'lift', from: 'page', bytes: await kept.put(bytes), name: 'masc-screen', lang: 'ko' })
  writeFileSync(join(folder, 'lift.json'), JSON.stringify({ ...lifted, sheet: undefined, took: Math.round(performance.now() - began) }))
  writeFileSync(join(folder, 'lifted.html'), lifted.sheet)
  writeFileSync(join(folder, 'foundation.txt'), lifted.foundation)
  const draft = { lang: 'ko', pictures: [], parts: [], sheet: await kept.put(lifted.sheet), ...decided(await told({ ask: 'read', text: lifted.foundation })) }
  writeFileSync(join(folder, 'read.json'), JSON.stringify(draft.foundation))
  const first = await draw(folder, draft, true)
  console.log(`${name}: ${bytes.length} bytes, lifted to ${Buffer.byteLength(lifted.sheet)} with ${draft.order.length} names, drawn at ${first.frames.map(f => `${f.frame} (${f.width}x${f.height})`).join(' and ')}`)
  for (const [walk, { page = [], lines }] of Object.entries(WALKS[name]?.(lifted.sheet, draft.foundation) ?? {})) {
    const into = join(folder, walk.replace(/[^a-z]+/g, '-')), edits = page.map(({ at: _, ...edit }) => edit)
    mkdirSync(into, { recursive: true })
    writeFileSync(join(into, 'asked.json'), JSON.stringify({ page: edits, lines, at: page.map(({ at }) => at) }))
    try {
      const made = await ask({ ask: 'edit', sheet: draft.sheet, parts: [], edits })
      if ('no' in made) { writeFileSync(join(into, 'refused.json'), JSON.stringify(made.no)); console.log(`   ${walk}: refused: ${made.no.say.join(' | ').slice(0, MOST_SAID)}`); continue }
      const foundation = lines ? await changed(draft.foundation, lines) : draft.foundation
      const next = { ...draft, sheet: await kept.put(made.ok.sheet), ...decided(foundation) }, after = await draw(into, next, false)
      const difference = await told({ ask: 'differ', before: first.frames.map(f => f.facts), after: after.frames.map(f => f.facts), marks: made.ok.marks })
      const textOf = (of, key) => of.lines.find(l => l.key === key)?.text, names = next.order.filter(key => textOf(draft.foundation, key) !== textOf(foundation, key))
      writeFileSync(join(into, 'differ.json'), JSON.stringify({ ...difference, edited: [...names, ...made.ok.edited] }))
      console.log(`   ${walk}: ${difference.changes.length} lines of difference`)
    } catch (problem) { failed++; console.log(`   ${walk}: FAILED: ${problem.message.split('\n')[0].slice(0, MOST_SAID)}`) }
  }
}
for (const end of ends) await end()
process.exitCode = failed ? 1 : 0
