// Pages made of parts, changed by edits nobody chose. Nothing but the edits happened, so nothing may be told as not asked for.
import { differ } from '../src/difference/differ.ts'
import { told } from '../src/difference/told.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
const browser = await startBrowser(await findBrowser(undefined)), hand = openHand(browser, openFonts('/tmp/fonts'))
const facts = async (html, texts) => { const { shown, parts } = await hand.make({ html, lang: 'en', foundation: undefined, parts: Object.entries(texts).map(([name, html]) => ({ name, html })), assets: new Map(), frames: [readFrame('390')] }); return JSON.parse(JSON.stringify(remember(shown[0], new Map(), parts.built))) }
async function answer(html, edits, { parts }) {
  const done = edit(html, Object.entries(parts).map(([name, text]) => ({ name, text })), edits)
  if (!done.ok) return { refused: done.why }
  const { sheet, parts: texts, marks, edited } = done.value, { changes, same } = differ([await facts(html, parts)], [await facts(sheet, Object.fromEntries(texts.map(p => [p.name, p.text])))], marks)
  return { edited, changes, same, ...told(edited, changes) }
}
let seed = Number(process.argv[2] ?? 1)
const roll = () => { seed = seed + 0x6d2b79f5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }
const pick = all => all[Math.floor(roll() * all.length)], many = n => Math.floor(roll() * n)
const WORDS = 'slow bread rye walnut fig oven crust morning evening shelf lamp harbour boat swim night water paper glaze clay kiln'.split(' '), say = n => Array.from({ length: n }, () => pick(WORDS)).join(' ')
const nested = process.argv[4] === 'nested'
const partsOf = () => ({
  'day-card': `<article><h3>{day=${say(1)}}</h3><p>${say(3)}</p><slot></slot><small>${say(2)}</small></article>`,
  'price-tag': `<p><b>${say(1)}</b> {sum=5.00}</p>`,
  'long-note': nested ? `<div><price-tag sum="1.00"></price-tag><p>${say(4)}</p><slot name="end"></slot></div>` : `<div><h4>${say(2)}</h4><p>${say(4)}</p><slot name="end"></slot></div>`,
})
const block = () => pick([
  () => `<p>${say(4)}</p>`, () => `<h2>${say(2)}</h2>`, () => `<day-card day="${say(1)}"></day-card>`, () => `<day-card><p>${say(3)}</p></day-card>`,
  () => `<price-tag sum="${1 + many(9)}.00"></price-tag>`, () => `<long-note><i slot="end">${say(2)}</i></long-note>`, () => `<section><h2>${say(2)}</h2><p>${say(3)}</p><price-tag></price-tag></section>`,
])()
const marksOf = html => [...html.replace(/<!--.*?-->/g, '').matchAll(/<([a-z][\w-]*)/g)].map((m, i) => ({ mark: `e${i + 1}`, tag: m[1] }))
const sheetEdit = html => {
  const all = marksOf(html).slice(1).filter(e => !['i', 'b'].includes(e.tag)), e = pick(all), o = pick(all), kind = many(4)
  if (kind === 0) return { remove: e.mark }
  if (kind === 1) return e === o ? { remove: e.mark } : { move: e.mark, where: pick(['before', 'after']), of: o.mark }
  if (kind === 2) return { put: block(), where: pick(['before', 'after']), of: o.mark }
  const m = pick([...html.matchAll(/>([a-z ]{3,})</g)])
  return m && html.split(m[0]).length === 2 ? { old: m[0], new: `>${say(1 + many(12))}<` } : { remove: e.mark }
}
const partEdit = (name, text) => {
  const all = marksOf(text).slice(1).filter(e => e.tag !== 'slot'), e = pick(all), kind = many(4), at = m => `${name}/${m}`
  if (!e || kind === 3) { const m = pick([...text.matchAll(/>([a-z ]{3,})</g)]); return m ? { in: name, old: m[0], new: `>${say(1 + many(12))}<` } : { in: name, old: '5.00', new: '6.00' } }
  if (kind === 0) return { remove: at(e.mark) }
  if (kind === 1) return { put: `<p>${say(3)}</p>`, where: 'before', of: at(e.mark) }
  const o = pick(all)
  return o === e ? { remove: at(e.mark) } : { move: at(e.mark), where: 'before', of: at(o.mark) }
}
const tally = {}, examples = {}
let answers = 0, refused = 0
for (let i = 0; i < Number(process.argv[3] ?? 100); i++) {
  const parts = partsOf(), html = `<main>${Array.from({ length: 3 + many(5) }, block).join('')}</main>`, edits = []
  for (let k = 1 + many(2); k--;) edits.push(sheetEdit(html))
  for (let k = many(3); k--;) { const name = pick(Object.keys(parts)); edits.push(partEdit(name, parts[name])) }
  let a
  try { a = await answer(html, edits, { parts }) } catch (e) { tally.threw = (tally.threw ?? 0) + 1; examples.threw ??= `${e.stack.slice(0, 300)} ${html} ${JSON.stringify(edits)}`; continue }
  if (a.refused) { refused++; continue }
  answers++
  const loose = a.unasked.filter(c => !/ (left|right|centre|top|bottom|middle|baseline|pixels)$/.test(c.key))
  if (!loose.length) continue
  // The first one that hangs on nothing began it.
  const first = loose.find(c => !c.because.length) ?? loose[0], kind = first.say.replace(/"[^"]*"/g, '""').replace(/e\d+(\/e\d+)*/g, 'e').replace(/\d+(\.\d+)?/g, 'n').slice(0, 60)
  tally[kind] = (tally[kind] ?? 0) + 1
  const size = html.length + JSON.stringify(edits).length
  if (!examples[kind] || examples[kind].size > size) examples[kind] = { size, html, parts, edits, edited: a.edited, loose: loose.slice(0, 3).map(c => `${c.say.slice(0, 120)} [${c.key} <- ${c.because}]`) }
}
console.log(`${answers} answers, ${refused} refused`, tally)
for (const [kind, e] of Object.entries(examples)) console.log(kind, typeof e === 'string' ? e : JSON.stringify(e, (k, v) => (k === 'size' ? undefined : v), 1).slice(0, 1500))
await browser.close()
