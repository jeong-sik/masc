// Pages made of parts: somebody edits the sheet, and somebody else a part at the same time. Whatever the one of them
// makes come out otherwise alone has to be told as theirs when both are drawn. d22.mjs SEED COUNT MODE
import { differ, edit, facts, inFrame, paired } from './model.mjs'
let seed = Number(process.argv[2] ?? 1)
const roll = () => { seed = seed + 0x6d2b79f5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }
const pick = all => all[Math.floor(roll() * all.length)], many = n => Math.floor(roll() * n)
const WORDS = 'slow bread rye walnut fig oven crust morning evening shelf lamp harbour boat swim night water paper glaze clay kiln'.split(' '), say = n => Array.from({ length: n }, () => pick(WORDS)).join(' ')
const nested = process.argv[4] === 'nested', beside = process.argv[4] === 'beside', swaps = process.argv[4] === 'swaps', puts = process.argv[4] === 'wraps', slots = process.argv[4] === 'slots' || beside || swaps || puts, around = process.argv[4] === 'around' || slots
const partsOf = () => ({
  'day-card': `<article><h3>{day=${say(1)}}</h3><p>${say(3)}</p><slot></slot><small>${say(2)}</small></article>`,
  'price-tag': `<p><b>${say(1)}</b> {sum=5.00}</p>`,
  'long-note': nested ? `<div><price-tag sum="1.00"></price-tag><p>${say(4)}</p><slot name="end"></slot></div>` : `<div><h4>${say(2)}</h4><p>${say(4)}</p><slot name="end"></slot></div>`,
})
// Parts that begin with another part, or are nothing but one, or begin with several elements.
const wrapping = () => ({
  'day-card': `<article><h3>{day=${say(1)}}</h3><p>${say(3)}</p><slot></slot><small>${say(2)}</small></article>`,
  'price-tag': `<p><b>${say(1)}</b> {sum=5.00}</p>`,
  'just-slot': '<slot></slot>',
  'rye-card': `<day-card day="{day}"><p>${say(3)}</p><p title="{day}">${say(2)} {sum}</p><slot></slot></day-card>`,
  'two-cards': `<h4>${say(2)}</h4><day-card day="${say(1)}"><i>${say(2)}</i></day-card><price-tag sum="{sum=2.00}"></price-tag>`,
  'deep-card': `<rye-card day="{day=${say(1)}}" sum="3.00"><p>${say(3)}</p></rye-card>`,
  'long-note': `<just-slot><p>${say(4)}</p><price-tag sum="1.00"></price-tag></just-slot>`,
})
const filling = () => ({
  'day-card': `<article><h3>{day=${say(1)}}</h3><slot><p>${say(3)}</p></slot><small>${say(2)}</small><footer><slot name="end">${say(2)}</slot></footer></article>`,
  'price-tag': `<div><slot>${say(2)}</slot> {sum=5.00}</div>`,
  'just-slot': `<slot><p>${say(3)}</p></slot>`,
  'rye-card': `<day-card day="{day}"><p>${say(3)}</p><slot></slot><b slot="end">{sum=1.00}</b></day-card>`,
  'two-cards': `<dt>${say(2)}</dt><dd><slot name="end"><i>${say(2)}</i></slot></dd><price-tag sum="{sum=2.00}"><slot>${say(1)}</slot></price-tag>`,
  'deep-card': `<div><slot name="top"><h4>${say(2)}</h4></slot><rye-card day="{day=${say(1)}}"><slot><p>${say(3)}</p></slot></rye-card></div>`,
  'long-note': `<just-slot><slot></slot></just-slot>`,
})
const standing = () => ({
  'day-card': `<h3>{day=${say(1)}}</h3><slot></slot><small>${say(2)}</small>`,
  'price-tag': `<div><slot>${say(2)}</slot> {sum=5.00}</div>`,
  'rye-card': `<day-card day="{day}"><p>${say(3)}</p><slot></slot></day-card><footer><slot name="end">${say(2)}</slot></footer>`,
  'two-cards': `<dt>${say(2)}</dt><slot name="end"><i>${say(2)}</i></slot><price-tag sum="{sum=2.00}"><slot>${say(1)}</slot></price-tag>`,
  'deep-card': `<slot name="top"><h4>${say(2)}</h4></slot><rye-card day="{day=${say(1)}}"><slot><p>${say(3)}</p></slot></rye-card>`,
})
const inner = () => pick(['', '', () => say(2), () => `<p>${say(3)}</p>`, () => `<b slot="end">${say(2)}</b>`, () => `<p>${say(2)}</p><b slot="end">${say(1)}</b>`, () => `<h5 slot="top">${say(2)}</h5>`])
const full = () => { const i = inner(); return typeof i === 'string' ? i : i() }
// Bare words in a part that is nothing but a slot stand in what holds the part.
const marked = () => { const f = full(); return f.startsWith('<') ? f : '' }
const besides = () => pick([
  () => `<p>${say(4)}</p>`, () => `<day-card day="${say(1)}">${marked()}</day-card>`, () => `<day-card>${marked()}</day-card>`, () => `<price-tag sum="${1 + many(9)}.00">${full()}</price-tag>`, () => `<rye-card day="${say(1)}">${marked()}</rye-card>`,
  () => `<two-cards>${full()}</two-cards>`, () => `<deep-card day="${say(1)}">${marked()}</deep-card>`, () => `<section><h2>${say(2)}</h2><day-card>${marked()}</day-card></section>`,
])()
const fills = () => pick([
  () => `<p>${say(4)}</p>`, () => `<day-card day="${say(1)}">${full()}</day-card>`, () => `<day-card>${full()}</day-card>`, () => `<price-tag sum="${1 + many(9)}.00">${full()}</price-tag>`, () => `<rye-card day="${say(1)}">${full()}</rye-card>`,
  () => `<two-cards>${full()}</two-cards>`, () => `<deep-card day="${say(1)}">${full()}</deep-card>`, () => `<long-note>${marked()}</long-note>`, () => `<section><h2>${say(2)}</h2><just-slot>${marked()}</just-slot></section>`,
])()
const wraps = () => beside ? besides() : slots ? fills() : pick([
  () => `<p>${say(4)}</p>`, () => `<day-card day="${say(1)}"><p>${say(2)}</p></day-card>`, () => `<rye-card day="${say(1)}" sum="${1 + many(9)}.00"></rye-card>`, () => `<rye-card day="${say(1)}"><b>${say(2)}</b></rye-card>`,
  () => `<two-cards sum="${1 + many(9)}.00"></two-cards>`, () => `<deep-card day="${say(1)}"></deep-card>`, () => '<long-note></long-note>', () => `<section><h2>${say(2)}</h2><deep-card></deep-card></section>`,
])()
const block = () => around ? wraps() : pick([
  () => `<p>${say(4)}</p>`, () => `<h2>${say(2)}</h2>`, () => `<day-card day="${say(1)}"></day-card>`, () => `<day-card><p>${say(3)}</p></day-card>`,
  () => `<price-tag sum="${1 + many(9)}.00"></price-tag>`, () => `<long-note><i slot="end">${say(2)}</i></long-note>`, () => `<section><h2>${say(2)}</h2><p>${say(3)}</p><price-tag></price-tag></section>`,
])()
const marksOf = html => [...html.replace(/<!--.*?-->/g, '').matchAll(/<([a-z][\w-]*)/g)].map((m, i) => ({ mark: `e${i + 1}`, tag: m[1] }))
// Another part, or a plain element, in the place of one, with the same things in it.
const NAMES = ['day-card', 'price-tag', 'rye-card', 'two-cards', 'deep-card', 'section', 'div']
const swapIn = text => {
  const all = [...text.matchAll(/<(day-card|price-tag|rye-card|two-cards|deep-card|section|div|p)( [^>]*)?>((?:(?!<\/?[a-z]+-|<\/?(?:p|section|div)\b).)*|(?:(?!<\/?[a-z]+-).)*)<\/\1>/g)].filter(m => text.split(m[0]).length === 2), c = pick(all)
  if (!c) return undefined
  const other = pick(NAMES.filter(n => n !== c[1]))
  return { old: c[0], new: `<${other}${c[0].slice(1 + c[1].length, -c[1].length - 1)}${other}>` }
}
// Something is put around what was there, or taken from around it. What names a slot has to be given to the part itself.
const wrapIn = text => {
  const once = all => pick([...all].filter(m => text.split(m[0]).length === 2)), held = once(text.matchAll(/<(div|section|two-cards|day-card)>((?:(?!<\/?(?:div|section|two-cards|day-card)\b).)+)<\/\1>/g))
  if (held && many(2) && !/ slot=/.test(held[2])) return { old: held[0], new: held[2] }
  const one = once(text.matchAll(/<(p|i|h2|h4|small|day-card|price-tag|rye-card|slot)( (?!slot=)[^>]*)?>((?:(?!<\/?\1\b).)*)<\/\1>/g)), by = pick(['div', 'div', 'section', 'day-card'])
  return one && { old: one[0], new: `<${by}>${one[0]}</${by}>` }
}
const sheetEdit = html => {
  if (puts && many(2)) { const one = wrapIn(html); if (one) return one }
  if (swaps && many(2)) { const one = swapIn(html); if (one) return one }
  const all = marksOf(html).slice(1).filter(e => !['i', 'b'].includes(e.tag)), e = pick(all), o = pick(all), kind = many(around ? 6 : 4)
  if (kind > 3) { const m = pick([...html.matchAll(/ (day|sum)="[^"]*"/g)]); return m && html.split(m[0]).length === 2 ? { old: m[0], new: ` ${m[1]}="${m[1] === 'day' ? say(1 + many(3)) : `${1 + many(90)}.00`}"` } : { remove: e.mark } }
  if (slots && kind < 3 && many(2)) {
    // Something is put into a part or taken out of it, or another part stands there.
    const cards = [...html.matchAll(/<(day-card|price-tag|rye-card|two-cards|deep-card|long-note|just-slot)( [^>]*)?>((?:(?!<\/?[a-z]+-).)*)<\/\1>/g)].filter(m => html.split(m[0]).length === 2), c = pick(cards)
    if (c) { const other = many(4) ? c[1] : pick(['day-card', 'price-tag', 'rye-card', 'deep-card']); return { old: c[0], new: `<${other}${c[2] ?? ''}>${/note|slot/.test(other) || beside ? marked() : full()}</${other}>` } }
  }
  if (kind === 0) return { remove: e.mark }
  if (kind === 1) return e === o ? { remove: e.mark } : { move: e.mark, where: pick(['before', 'after']), of: o.mark }
  if (kind === 2) return { put: block(), where: pick(['before', 'after']), of: o.mark }
  const m = pick([...html.matchAll(/>([a-z ]{3,})</g)])
  return m && html.split(m[0]).length === 2 ? { old: m[0], new: `>${say(1 + many(12))}<` } : { remove: e.mark }
}
const partEdit = (name, text) => {
  if (puts && many(2)) { const one = wrapIn(text); if (one && !/<(?!price)[a-z]+-/.test(one.new) && !one.new.includes(`<${name}`)) return { in: name, ...one } }
  // Only what does not ask for the part itself again.
  if (swaps && many(2)) { const one = swapIn(text); if (one && !/<[a-z]+-/.test(one.new) || one && one.new.startsWith('<price-tag') && name !== 'price-tag') return { in: name, ...one } }
  if (slots && many(3) === 0) {
    const all = marksOf(text), of = pick(all.filter(e => e.tag === 'slot')), to = pick(all.filter(e => !e.tag.includes('-') && e.tag !== 'slot'))
    if (of) return many(2) || !to ? { remove: `${name}/${of.mark}` } : { move: `${name}/${of.mark}`, where: pick(['before', 'after', 'last']), of: `${name}/${to.mark}` }
  }
  const all = marksOf(text).slice(around ? 0 : 1).filter(e => e.tag !== 'slot'), e = pick(all), kind = many(4), at = m => `${name}/${m}`
  if (!e || kind === 3) { const m = pick([...text.matchAll(/>([a-z ]{3,})</g)]); return m ? { in: name, old: m[0], new: `>${say(1 + many(12))}<` } : { in: name, old: text.includes('5.00') ? '5.00' : '<slot>', new: text.includes('5.00') ? '6.00' : '<slot>' } }
  // Nothing says that a part was changed when no element of it is left.
  if (e.mark === 'e1' && name === 'price-tag' && kind < 3) return { in: name, old: '{sum=5.00}', new: '{sum=6.00}' }
  if (kind === 0) return { remove: at(e.mark) }
  if (kind === 1) return { put: `<p>${say(3)}</p>`, where: 'before', of: at(e.mark) }
  const o = pick(all)
  return o === e ? { remove: at(e.mark) } : { move: at(e.mark), where: 'before', of: at(o.mark) }
}

const tally = {}, examples = {}
let answers = 0, refused = 0, seen = { sheet: 0, part: 0 }, unsure = 0
const listOf = parts => Object.entries(parts).map(([name, text]) => ({ name, text }))
/** What was written otherwise, by the element that it is about, with who it leads back to. */
const wrote = (before, after, marks) => {
  const { findings, trace } = inFrame(before, after, paired([before], [after], marks), new Set())
  return findings.filter(f => (f.kind === 'wrote' || f.kind === 'words') && f.thing && (f.what.text || f.what.always)).map(f => {
    // What stands in a place that is new, or asks for another part now, came with that place, whoever wrote it in the part.
    const t = f.thing, [first, ...steps] = (t.is ?? t.was).mark.split('/'), id = t.was ? `${t.was.mark} ${t.is ? 'other' : 'gone'}` : `new ${t.is.tag} ${t.is.node?.words ?? ''} in ${steps.length && marks.some(([then, now]) => now === first && before.built.places[then]?.part === after.built.places[now]?.part) ? 'part' : first}`
    return { id, say: `${t.mark} ${f.what.always ?? ''} ${f.what.text}`, text: `${f.what.always ?? ''} ${t.was && t.is ? f.what.text : ''}`, to: [...new Set([f.key, ...trace(f.key).roots, ...trace(f.key).because])], roots: [...trace(f.key).roots] }
  })
}
for (let i = 0; i < Number(process.argv[3] ?? 100); i++) {
  const parts = beside ? standing() : slots ? filling() : around ? wrapping() : partsOf(), html = `<main>${Array.from({ length: 3 + many(5) }, block).join('')}</main>`
  const name = pick(Object.keys(parts)), ours = [sheetEdit(html)], theirs = [partEdit(name, parts[name])]
  const [a, b, both] = [ours, theirs, [...ours, ...theirs]].map(edits => edit(html, listOf(parts), edits))
  if (!a.ok || !b.ok || !both.ok) { refused++; continue }
  answers++
  const drawn = v => facts(v.value.sheet, { parts: { ...parts, ...Object.fromEntries(v.value.parts.map(p => [p.name, p.text])) } }), before = facts(html, { parts })
  let mine, other, all
  try { [mine, other, all] = [a, b, both].map(v => wrote(before, drawn(v), v.value.marks)) } catch (e) { tally.threw = (tally.threw ?? 0) + 1; examples.threw ??= e.stack.slice(0, 400); continue }
  const edited = new Set(a.value.edited), has = (list, f) => list.some(o => o.id === f.id && o.text === f.text)
  for (const f of all) {
    const [byUs, byThem] = [has(mine, f), has(other, f)]
    if (byUs === byThem) { unsure++; continue }
    seen[byUs ? 'sheet' : 'part']++
    const told = f.to.some(k => edited.has(k)) ? 'sheet' : 'part'
    if (told === (byUs ? 'sheet' : 'part')) continue
    const kind = `${byUs ? 'ours told as theirs' : 'theirs told as ours'}: ${f.text.replace(/"[^"]*"/g, '""').replace(/\d+(\.\d+)?/g, 'n').slice(0, 50)}`
    tally[kind] = (tally[kind] ?? 0) + 1
    const size = html.length + JSON.stringify([ours, theirs]).length
    if (!examples[kind] || examples[kind].size > size) examples[kind] = { size, html, parts, edits: [...ours, ...theirs], edited: a.value.edited, loose: [`${f.say.slice(0, 160)} [${f.to}]`] }
  }
}
console.log(`${answers} answers, ${refused} refused, ${seen.sheet} of the sheet and ${seen.part} of the part, ${unsure} of both or neither`, tally)
for (const [kind, e] of Object.entries(examples)) {
  if (typeof e === 'string') { console.log(kind, e); continue }
  console.log(`\n** ${kind}\n   ${e.html}`)
  const text = e.html + JSON.stringify(e.edits), used = new Set(); let more = text
  for (let before = -1; before < used.size;) { before = used.size; for (const [name, t] of Object.entries(e.parts)) if (!used.has(name) && more.includes(name)) { used.add(name); more += t } }
  for (const name of used) console.log(`   ${name}: ${e.parts[name]}`)
  for (const x of e.edits) console.log(`   edit ${JSON.stringify(x)}`)
  console.log(`   edited ${e.edited.join(' ')}`)
  for (const l of e.loose) console.log(`   LOOSE ${l}`)
}
