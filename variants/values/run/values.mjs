// Pages that were brought in, asked for the texts that they had before: a rule, a declaration or a tag with its values, where the names of a foundation are now.
//   node run/values.mjs /tmp/out
// It fails where an edit is made that should be refused, and where a text that is told is not in the page or cannot be sent in its place.
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

// SRC is for trying this script outside of the engine.
const src = process.env.SRC ?? '../src/', from = name => import(`${src}${name}`)
const { edit, elements } = await from('nodes.ts'), { nearest } = await from('near.ts'), { declarations } = await from('syntax.ts'), { readLines, valuesIn } = await from('serve/lines.ts'), { edited } = await from('serve/edits.ts'), { needs, readFoundation } = await from('foundation.ts'), { orderOf } = await from('order.ts')
const [out = '/tmp/out'] = process.argv.slice(2), at = name => new URL(name, import.meta.url)
const lines = [], say = line => { lines.push(line); console.log(line) }

const pages = readdirSync(at('./pages')).sort().map(name => {
  const read = file => readFileSync(at(`./pages/${name}/${file}`), 'utf8'), foundation = read('foundation.txt'), known = readFoundation(foundation)
  if (!known.ok) throw new Error(`${name}: ${JSON.stringify(known.problems)}`)
  // As the worker sends it: the lines, and the names in their order.
  return { name, was: read('was.html'), is: read('is.html'), values: valuesIn(readLines(foundation), orderOf(needs(known.value)).names) }
})

/** Every rule that holds declarations, with where it stands. The import moves none of them. */
function rulesOf(source) {
  const rules = [], seen = new Map()
  for (const m of source.matchAll(/<style[^>]*>([^]*?)<\/style>/g)) {
    const base = m.index + m[0].indexOf('>') + 1, css = m[1]
    let last
    for (const d of declarations(css, 'sheet')) {
      const path = [...d.within, ...d.selectors].join(' | '), open = css.lastIndexOf('{', d.from)
      if (!last || last.open !== open) {
        const start = Math.max(css.lastIndexOf('}', open - 1), css.lastIndexOf('{', open - 1), css.lastIndexOf('*/', open) + 1, css.lastIndexOf(';', open - 1)) + 1, begins = start + /^\s*/.exec(css.slice(start))[0].length, close = css.indexOf('}', d.to - 1), n = seen.get(path) ?? 0
        seen.set(path, n + 1)
        last = { open, key: `${path} #${n}`, from: base + begins, to: base + (close < 0 ? css.length : close + 1), all: [] }
        rules.push(last)
      }
      last.all.push({ from: base + d.from, to: base + d.to })
    }
  }
  return rules
}
/** A rule as somebody types it anew. */
function anew(rule) {
  const m = /^([^{}]+)\{([^{}]*)\}$/.exec(rule)
  if (!m) return []
  const all = m[2].split(/;(?![^(]*\))/).map(d => d.trim()).filter(Boolean).map(d => [d.slice(0, d.indexOf(':')).trim(), d.slice(d.indexOf(':') + 1).trim()])
  return [['a rule typed over lines', `${m[1].trim()} {\n${all.map(([p, v]) => `  ${p}: ${v};\n`).join('')}}`], ['a rule typed in one line', `${m[1].trim()}{${all.map(([p, v]) => `${p}:${v}`).join(';')}}`]]
}
function* asked({ was, is }) {
  const now = new Map(rulesOf(is).map(r => [r.key, r])), once = (begin, end) => { const old = was.slice(begin, end).trim(); return old.length > 3 && old.length < 900 && was.split(old).length === 2 ? old : undefined }
  for (const r of rulesOf(was)) {
    const other = now.get(r.key)
    if (!other || other.all.length !== r.all.length || r.key.startsWith(':root')) continue
    const rule = once(r.from, r.to)
    if (rule) for (const [kind, old] of [['a whole rule', rule], ...anew(rule)]) yield { kind, old, place: other }
    for (const [i, d] of r.all.entries()) {
      const one = once(d.from, d.to), first = i && i % 3 === 0 && once(r.from, d.to)
      if (one) yield { kind: 'one declaration', old: one, place: other.all[i] }
      if (first) yield { kind: 'the first lines of a rule', old: first, place: { from: other.from, to: other.all[i].to } }
    }
  }
  const [a, b] = [elements(was), elements(is)]
  if (a.length === b.length) for (const [i, e] of a.entries()) {
    const tag = e.inside && e.tag !== 'svg' && / style="/.test(was.slice(e.from, e.inside.from)) && once(e.from, e.inside.from)
    if (tag) yield { kind: 'a tag with styles', old: tag, place: b[i] }
  }
}

const sums = {}, spent = { 'by letters': [], 'by values too': [] }, faults = { 'made, and not refused': 0, 'told, and not there': 0, 'told, and refused again': 0 }, shown = []
let stands = 0
for (const page of pages) for (const { kind, old, place } of asked(page)) {
  if (page.is.includes(old)) { stands++; continue }
  if (edit(page.is, [], [{ old, new: 'x' }], page.values).ok) faults['made, and not refused']++
  const row = sums[kind] ??= { refused: 0 }, whole = sums['all of them'] ??= { refused: 0 }, answers = {}
  row.refused++; whole.refused++
  for (const [way, values] of [['by letters', undefined], ['by values too', page.values]]) {
    const began = process.cpuUsage(), near = nearest(page.is, old, values), used = process.cpuUsage(began)
    spent[way].push((used.user + used.system) / 1000)
    let how = 'nothing'
    if (near) { how = 'another place'; for (let i = page.is.indexOf(near.text); i >= 0; i = page.is.indexOf(near.text, i + 1)) if (i < place.to && i + near.text.length > place.from) how = 'the right place' }
    answers[way] = how
    for (const sum of [row, whole]) sum[`${way}: ${how}`] = (sum[`${way}: ${how}`] ?? 0) + 1
    if (!near || way === 'by letters') continue
    if (!page.is.includes(near.text)) faults['told, and not there']++
    // Whoever sends it back as it was told, where it stands once, is not refused for the text of it.
    else if (page.is.split(near.text).length === 2 && !edit(page.is, [], [{ old: near.text, new: near.text }], page.values).ok) faults['told, and refused again']++
  }
  if (answers['by letters'] !== 'the right place' && answers['by values too'] === 'the right place' && old.length < 90) shown.push({ page, old })
}

say('== some that were told nothing, or of another place, and are now')
const answered = (page, old, values) => { try { edited(page.is, [], [{ old, new: '' }], values); return '(made)' } catch (no) { return no.say.join(' ') } }
for (const { page, old } of shown.filter((_, i) => i % Math.ceil(shown.length / 24) === 0)) { say(`   ${page.name}`); say(`   - ${answered(page, old, undefined)}`); say(`   + ${answered(page, old, page.values)}`) }
say(`== ${pages.length} pages; ${stands} texts still stand in them, and these were refused`)
for (const [kind, sum] of Object.entries(sums)) say(`   ${kind}: ${JSON.stringify(sum)}`)
const middle = all => { const by = all.toSorted((a, b) => a - b); return { middle: by[by.length >> 1], 'nine of ten': by[Math.floor(by.length * 0.9)], most: by.at(-1) } }
for (const [way, all] of Object.entries(spent)) say(`== ms of the processor for one refusal, ${way}: ${JSON.stringify(middle(all))}`)
let long = ''
const { is, values } = pages[0]
while (long.length < 1e6) long += is
for (const [what, source, old] of [['a page of a million letters', long, '.no { margin: 7px }'], ['as many that are all alike, asked for half of them', '<br>'.repeat(25e4), `${'<br>'.repeat(125e3)}x`]]) { const began = process.cpuUsage(); nearest(source, old, values); say(`== ${what}: ${Math.round(process.cpuUsage(began).user / 1000)} ms`) }
say(`== ${JSON.stringify(faults)}`)
writeFileSync(join(out, 'values.txt'), `${lines.join('\n')}\n`)
process.exitCode = Object.values(faults).some(Boolean) ? 1 : 0
