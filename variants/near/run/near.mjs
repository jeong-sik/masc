// What a refused edit is told by this engine and by the one in ./older, and how often what stands there instead is the right place.
//   node run/near.mjs /tmp/out
// It fails where it tells of a text that is not there, where both of its quotes read the same, and where it finds something near words of another design.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

// SRC is for trying this script outside of the engine.
const src = process.env.SRC ?? '../src/', { edit, elements } = await import(`${src}nodes.ts`), { nearest } = await import(`${src}near.ts`), before = await import('./older/src/nodes.ts')
const [out = '/tmp/out'] = process.argv.slice(2), at = name => new URL(name, import.meta.url), file = name => readFileSync(at(name), 'utf8')
const lines = [], say = line => { lines.push(line); console.log(line) }

say('== as it was, and as it is')
const island = file('./island/page.html'), parts = ['boat-row', 'desk-sign'].map(name => ({ name, text: file(`./island/${name}.html`) }))
for (const one of [
  { old: '편지는 하루 세 번', new: '편지는 하루 두 번' }, { old: '편지가 나갑니다', new: '편지 배가 뜹니다' }, { old: '배가 안 뜨면\u2028편지도', new: '편지도' },
  { old: '.note { color: var(--ink-soft); font-size: 14px }', new: '' }, { old: '.lead {\n  max-inline-size: 18em;\n  font-size: var(--head-size);\n}', new: '' },
  { in: 'e4', old: '등대가 그려진 우표', new: '우표' }, { old: '우체통', new: '우편함' }, { old: '<time>{at}</time>', new: '<time>{at}에</time>' },
]) for (const [sign, engine] of [['-', before.edit], ['+', edit]]) { const r = engine(island, parts, [one]); say(`   ${sign} ${r.ok ? '(made)' : r.why}`) }

// The edits of eight designs. Each is sent once more to the draft that has it already, so what it replaced is not there, and where it stood is known.
const gone = [], last = new Map(); let whole = 0
for (const [design, [first, ...calls]] of Object.entries(JSON.parse(file('./drafts.json')))) {
  let page = first.page
  for (const { n, page: edits = [] } of calls) {
    const made = edit(page, [], edits)
    if (!made.ok) throw new Error(`${design}/${n}: ${made.why}`)
    for (const [i, one] of edits.entries()) {
      if (!('old' in one)) continue
      const now = made.value.sheet, other = edit(page, [], edits.with(i, { ...one, new: one.old }))
      whole++
      if (!other.ok || now.includes(one.old)) continue
      const without = other.value.sheet
      let from = 0, end = 0
      while (from < now.length && now[from] === without[from]) from++
      while (end < now.length - from && now.at(-1 - end) === without.at(-1 - end)) end++
      gone.push({ name: `${design}/${n}#${i + 1}`, source: now, old: one.old, from, to: now.length - end })
    }
    page = made.value.sheet
  }
  last.set(design, page)
}

/** Texts of the last drafts as somebody can remember them wrongly. */
const wrongly = { 'words with a tag between them': [], 'a rule on one line': [], 'a rule on many lines': [], 'other quotes in a tag': [], 'one number': [] }
const rules = source => [...source.matchAll(/(?<=[}\n]\s*)[.#a-z][^{}@]*\{[^{}]*\}/g)]
for (const source of last.values()) {
  const add = (what, old, from, to) => { if (!source.includes(old)) wrongly[what].push({ source, old, from, to }) }
  for (const e of elements(source)) {
    if (!e.inside || e.tag === 'svg') continue
    const inner = source.slice(e.inside.from, e.inside.to), read = inner.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim(), tag = source.slice(e.from, e.inside.from)
    if (/<(b|em|strong|br|span|i|a)\b/.test(inner) && !/<(div|p|ul|li|section|h\d|table|svg|header|main)\b/.test(inner) && read) add('words with a tag between them', read, e.inside.from, e.inside.to)
    if (tag.includes('="')) add('other quotes in a tag', tag.replaceAll('"', "'"), e.from, e.inside.from)
  }
  for (const { 0: rule, index } of rules(source)) {
    const to = index + rule.length
    add('a rule on one line', rule.replace(/\s+/g, ' '), index, to)
    add('a rule on many lines', rule.replace(/\{ ?/, '{\n  ').replace(/; (?=\S)/g, ';\n  ').replace(/ ?\}/, '\n}'), index, to)
    if (/\d(?=px)/.test(rule)) add('one number', rule.replace(/\d+(?=px)/, n => String(Number(n) + 12)), index, to)
  }
}

const faults = { 'told, and not there': 0, 'both quotes the same': 0, 'near words of another design': 0 }
let slowest = 0
const ask = (source, old) => {
  const began = process.cpuUsage(), near = nearest(source, old)
  slowest = Math.max(slowest, process.cpuUsage(began).user / 1000)
  if (near && !source.includes(near.text)) faults['told, and not there']++
  if (near && near.has === near.asks) faults['both quotes the same']++
  return near
}
say(`== edits that were sent once more, and texts that are remembered wrongly: the right place, another one, nothing told`)
for (const [what, all] of [[`${gone.length} of ${whole} edits, sent once more`, gone], ...Object.entries(wrongly)]) {
  let right = 0, other = 0
  for (const { source, old, from, to } of all) {
    const near = ask(source, old)
    if (!near) continue
    // An answer names every place where that text stands.
    let is = false
    for (let i = source.indexOf(near.text); i >= 0; i = source.indexOf(near.text, i + 1)) if (i <= to + 1 && i + near.text.length >= from - 1) is = true
    is ? right++ : other++
  }
  say(`   ${what}: ${right}, ${other}, ${all.length - right - other}`)
}

say('== texts of the other designs, asked for in the page of one')
const foreign = { words: [0, 0], tags: [0, 0], rules: [0, 0] }
for (const [a, from] of last) for (const [b, source] of last) {
  if (a === b) continue
  const all = elements(from).filter(e => e.inside && e.tag !== 'svg').map(e => from.slice(e.inside.from, e.inside.to))
  const texts = { words: all.filter(t => !t.includes('<') && t.trim().length > 7), tags: elements(from).filter(e => e.to - e.from < 160).map(e => from.slice(e.from, e.to)), rules: rules(from).map(m => m[0]).filter(t => t.length < 200) }
  for (const [kind, some] of Object.entries(texts)) for (const old of some) if (!source.includes(old)) { foreign[kind][0]++; if (ask(source, old)) foreign[kind][1]++ }
}
faults['near words of another design'] = foreign.words[1]
for (const [kind, [asked, told]] of Object.entries(foreign)) say(`   ${kind}: ${asked} asked for, something near is told for ${told}`)

say('== some that were sent once more')
for (const { name, source, old } of gone.filter((_, i) => i % 7 === 0)) { const r = edit(source, [], [{ old, new: '' }]); say(`   ${name}: ${r.ok ? '(made)' : r.why}`) }

let long = ''
while (long.length < 4e5) for (const page of last.values()) long += page
const began = process.cpuUsage()
nearest(long, `${long.slice(1e5, 1.2e5).replace(/\d/g, '7')}?`)
say(`== ${JSON.stringify({ ...faults, 'slowest, in ms of the processor': Math.round(slowest), 'a page of 400 KB asked for 20 KB': Math.round(process.cpuUsage(began).user / 1000) })}`)
writeFileSync(join(out, 'near.txt'), `${lines.join('\n')}\n`)
process.exitCode = Object.values(faults).some(Boolean) ? 1 : 0
