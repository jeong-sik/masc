// compare.mjs PAGES_BEFORE TABLE_BEFORE OUT : which pages are read otherwise than before, what that does to the counts, and the line that each page gets.
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { isTold } from '../src/usual.ts'
const [pages, table, out] = process.argv.slice(2), read = file => JSON.parse(readFileSync(file, 'utf8'))
const before = read(pages).ai.pages, after = read(join(out, 'usual-pages.json')).ai.pages, was = new Map(before.map(p => [p.page, p]))
const less = (a, b) => a.filter(one => !b.includes(one))
let otherwise = 0
console.log(`${before.length} pages before, ${after.length} now, ${after.filter(p => was.has(p.page)).length} of the same name`)
for (const page of after) for (const at of ['narrow', 'wide']) {
  const old = was.get(page.page)?.[at]
  if (!old) { console.log(`${page.page} is new`); continue }
  const change = [['has', '+'], ['lacks', 'lacks +']].flatMap(([what, sign]) => [...less(page[at][what], old[what]).map(k => `${sign}${k}`), ...less(old[what], page[at][what]).map(k => `${sign.replace('+', '-')}${k}`)])
  if (change.length) { otherwise++; console.log(`  ${page.page} ${at}: ${change.join(', ')}`) }
}
console.log(`in short: ${otherwise} of ${after.length * 2} readings are otherwise than before`)
const old = read(table).features, now = read(join(out, 'usual.json')).features
for (const at of ['narrow', 'wide']) for (const [i, f] of now[at].entries()) {
  const o = old[at][i]
  if (o.ai.matched !== f.ai.matched || o.ai.eligible !== f.ai.eligible) console.log(`  ${at} ${f.id}: ${o.ai.matched} of ${o.ai.eligible} -> ${f.ai.matched} of ${f.ai.eligible}${isTold(o) === isTold(f) ? '' : isTold(f) ? ', told now' : ', told no more'}`)
}
console.log('== the line of each page')
let told = 0
for (const kind of ['plain', 'tasteful']) for (const file of readdirSync(join(out, kind)).filter(f => f.endsWith('.txt')).sort()) {
  const line = readFileSync(join(out, kind, file), 'utf8').split('\n').find(l => l.includes('what it shares with many pages'))
  if (line) told++
  console.log(`${file.slice(0, -4)}: ${line?.trim() ?? '-'}`)
}
console.log(`in short: ${told} pages get a line`)
