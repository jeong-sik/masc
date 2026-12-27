// What two engines say of the same edits, where pages are made of parts: the one that ./older holds, and this one.
// Both draw alike, so everything is drawn once, by this one. All that they say otherwise is written out.
//   node run/both.mjs /tmp/out COUNT
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { differ } from '../src/difference/differ.ts'
import { told } from '../src/difference/told.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { drafts } from './drafts.mjs'
import { differ as olderDiffer } from './older/src/difference/differ.ts'
import { told as olderTold } from './older/src/difference/told.ts'
import { edit as olderEdit } from './older/src/nodes.ts'

const [out = '/tmp/out', count = '40'] = process.argv.slice(2), lines = [], say = line => { lines.push(line); console.log(line) }
const browser = await startBrowser(await findBrowser(undefined)), hand = openHand(browser, openFonts('/tmp/fonts'))
const facts = async (html, texts, frames) => {
  const { shown, parts } = await hand.make({ html, lang: 'en', foundation: undefined, parts: Object.entries(texts).map(([name, html]) => ({ name, html })), assets: new Map(), frames: frames.map(f => readFrame(f)) })
  return shown.map(one => JSON.parse(JSON.stringify(remember(one, new Map(), parts.built))))
}
const TITLES = [['asked', 'asked'], ['followed', 'so'], ['unasked', 'NOT ASKED FOR']], ALIGNED = / (left|right|centre|top|bottom|middle|baseline)$/
const spent = { older: 0, now: 0 }, totals = { answers: 0, refused: 0, alike: 0, 'not asked for, older': 0, 'not asked for, now': 0 }

/** What an engine says, a line each, with whose it is. */
function answered(which, [ask, compare, sort], before, after, html, parts, edits) {
  const { value } = ask(html, Object.entries(parts).map(([name, text]) => ({ name, text })), edits), began = performance.now()
  const { changes, same } = compare(before, after, value.marks), sorted = sort(value.edited, changes)
  spent[which] += performance.now() - began
  totals[`not asked for, ${which}`] += sorted.unasked.filter(c => !ALIGNED.test(c.key)).length
  return { edited: value.edited.join(' '), lines: [...TITLES.flatMap(([key, title]) => sorted[key].map(c => `${title}: ${c.say.slice(0, 200)} [${c.key} <- ${c.because}]`)), ...same.map(line => `the same: ${line.slice(0, 200)}`)] }
}

async function compared(name, { html, parts, edits }, frames = ['390']) {
  const done = edit(html, Object.entries(parts).map(([part, text]) => ({ name: part, text })), edits)
  if (!done.ok) { totals.refused++; if (name.startsWith('#')) say(`\n${name}\n   refused: ${done.why}`); return }
  const before = await facts(html, parts, frames), after = await facts(done.value.sheet, Object.fromEntries(done.value.parts.map(p => [p.name, p.text])), frames)
  const older = answered('older', [olderEdit, olderDiffer, olderTold], before, after, html, parts, edits), now = answered('now', [edit, differ, told], before, after, html, parts, edits)
  totals.answers++
  const gone = older.lines.filter(l => !now.lines.includes(l)), come = now.lines.filter(l => !older.lines.includes(l))
  if (!gone.length && !come.length && older.edited === now.edited) { totals.alike++; if (name.startsWith('#')) say(`\n${name}\n   both say the same: ${now.lines.length} lines, not asked for ${now.lines.filter(l => l.startsWith('NOT')).length}`); return }
  say(`\n${name}\n   ${html}`)
  const used = new Set()
  for (let text = html + JSON.stringify(edits), had = -1; had < used.size;) { had = used.size; for (const [part, t] of Object.entries(parts)) if (!used.has(part) && text.includes(part)) { used.add(part); text += t } }
  for (const part of used) say(`   ${part}: ${parts[part]}`)
  for (const one of edits) say(`   edit ${JSON.stringify(one)}`)
  say(older.edited === now.edited ? `   edited ${now.edited}` : `   edited ${older.edited || 'nothing'}, and now ${now.edited || 'nothing'}`)
  for (const l of gone) say(`   - ${l}`)
  for (const l of come) say(`   + ${l}`)
  const left = now.lines.filter(l => l.startsWith('NOT') && !come.includes(l))
  for (const l of left) say(`     ${l}`)
}

const STYLE = '<style>body{margin:0;font:16px/1.5 sans-serif}main{padding:24px}.shelf{display:grid;grid-template-columns:1fr 1fr;gap:16px;list-style:none;padding:0}.loaf{background:#f4ead9;padding:16px;border-radius:12px}.row{display:flex;justify-content:space-between;gap:12px;border-bottom:1px solid #cbb}.price{color:#8a3b12}h2{font-size:28px}.note{color:#666;font-size:14px}</style>'
const SHOP = {
  html: `${STYLE}<main><h1>Slow bread</h1><div class="shelf"><loaf-card name="Rye" price="6.00"><p>Dark and sour</p></loaf-card><loaf-card name="Fig" price="7.50"><p>Sweet, on Fridays</p></loaf-card></div><open-hours title="Open"><p>Thursday to Sunday</p></open-hours><p>Order by phone</p><section class="loaf"><h3>Walnut</h3><p>Keeps for a week</p></section><loaf-line></loaf-line><footer>Since 1987</footer></main>`,
  parts: {
    'loaf-card': '<article class="loaf"><h3>{name}</h3><p class="price">{price=5.00}</p><slot></slot></article>',
    'loaf-row': '<div class="row"><b>{name}</b><span class="price">{price=5.00}</span><slot></slot></div>',
    // No element of its own is around what is given to it.
    'open-hours': '<h2>{title}</h2><slot></slot><p class="note">Closed on Monday</p>',
    'loaf-line': '<loaf-row name="Oat"><i>new</i></loaf-row>',
  },
}
const RYE = '<loaf-card name="Rye" price="6.00"><p>Dark and sour</p></loaf-card>', WALNUT = '<section class="loaf"><h3>Walnut</h3><p>Keeps for a week</p></section>'
const CASES = {
  'one card becomes a row': [{ old: RYE, new: RYE.replaceAll('loaf-card', 'loaf-row') }],
  'a section becomes a card': [{ old: WALNUT, new: '<loaf-card name="Walnut"><p>Keeps for a week</p></loaf-card>' }],
  'a card becomes a section': [{ old: RYE, new: WALNUT.replace('Walnut', 'Rye').replace('Keeps for a week', 'Dark and sour') }],
  'a part asks for a card in the place of a row': [{ in: 'loaf-line', old: '<loaf-row name="Oat"><i>new</i></loaf-row>', new: '<loaf-card name="Oat"><i>new</i></loaf-card>' }],
  'the line below goes into the hours': [{ move: 'e10', where: 'after', of: 'e9' }],
  'the words in the hours go out of them': [{ move: 'e9', where: 'after', of: 'e8' }],
  'the hours are closed before their words': [{ old: '<p>Thursday to Sunday</p></open-hours>', new: '</open-hours><p>Thursday to Sunday</p>' }],
  'the shelf is closed one card earlier': [{ old: '<loaf-card name="Fig" price="7.50"><p>Sweet, on Fridays</p></loaf-card></div>', new: '</div><loaf-card name="Fig" price="7.50"><p>Sweet, on Fridays</p></loaf-card>' }],
  'more room in every card': [{ old: '.loaf{background:#f4ead9;padding:16px', new: '.loaf{background:#f4ead9;padding:28px' }],
  'the cards show their price first': [{ in: 'loaf-card', old: '<h3>{name}</h3><p class="price">{price=5.00}</p>', new: '<p class="price">{price=5.00}</p><h3>{name}</h3>' }],
}
try {
  for (const [name, edits] of Object.entries(CASES)) await compared(`## ${name}`, { ...SHOP, edits }, ['390', '1440'])
  let seed = 700
  for (const kind of ['', 'nested', 'around', 'slots', 'beside', 'swaps', 'wraps']) {
    const next = drafts(kind, seed += 7), had = { ...totals }
    for (let i = 0; i < Number(count); i++) await compared(`${kind || 'plain'} ${i}`, next())
    say(`\n== ${kind || 'plain'}: ${Object.entries(totals).map(([name, n]) => `${name} ${n - had[name]}`).join(', ')}`)
  }
  say(`\n${JSON.stringify(totals)}`)
  say(`to compare and to sort, all of them: ${spent.older.toFixed(0)} ms before, ${spent.now.toFixed(0)} ms now`)
  // Many things in a part without an element around them.
  const rows = n => Array.from({ length: n }, (_, i) => `<p>row ${i}</p>`), page = all => `<main><day-lines>${all.join('')}</day-lines><p>end</p></main>`, parts = { 'day-lines': '<h2>Rows</h2><slot></slot><p>Until noon</p>' }
  for (const n of [500, 1000, 2000]) {
    const html = page(rows(n)), one = edit(html, [{ name: 'day-lines', text: parts['day-lines'] }], [{ move: `e${n + 2}`, where: 'before', of: 'e3' }]).value
    const [before, moved, turned] = [await facts(html, parts, ['390']), await facts(one.sheet, parts, ['390']), await facts(page(rows(n).reverse()), parts, ['390'])]
    // In a list that is turned round everything but one was moved.
    const marks = [['e1', 'e1'], ['e2', 'e2'], [`e${n + 3}`, `e${n + 3}`], ...Array.from({ length: n }, (_, i) => [`e${i + 3}`, `e${n + 2 - i}`])]
    for (const [what, after, by] of [['the last one put first', moved, one.marks], ['turned round', turned, marks]]) {
      const took = [olderDiffer, differ].map(compare => { const began = performance.now(), { changes } = compare(before, after, by); return `${(performance.now() - began).toFixed(0)} ms, ${changes.length} lines` })
      say(`${n} rows, ${what}: ${took[0]} before; ${took[1]} now`)
    }
  }
} finally { await browser.close(); writeFileSync(join(out, 'given.txt'), `${lines.join('\n')}\n`) }
