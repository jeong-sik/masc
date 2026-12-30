// Where every view lies on the phone, beside where Chromium has it.
import { existsSync, readFileSync } from 'node:fs'
const folder = process.argv[2], show = list => list.map(n => n.toFixed(1)).join(' ')
if (!existsSync(`${folder}/is.json`)) { console.log('  nothing came back'); process.exit() }
const read = file => JSON.parse(readFileSync(`${folder}/${file}`)), was = read('was.json'), is = read('is.json'), words = new Set(read('words.json'))
// A line of words is on the page as wide as what is around it, and here often only as wide as its letters: these begin, end or have their middle at the same place.
// So does one whose end nobody sees: `unseen` is 1 across, 2 down, and 3 for both.
const off = (a, [x, , w, h, unseen], isWords) => { const [left, middle, right] = [a.x - x, a.x + a.w / 2 - x - w / 2, a.x + a.w - x - w].map(Math.abs); return Math.max(unseen & 2 ? 0 : Math.abs(a.h - h), isWords || unseen & 1 ? Math.min(left, middle, right) : Math.max(left, Math.abs(a.w - w))) }
for (const width of Object.keys(was)) {
  const pairs = Object.entries(is[width] ?? {}).flatMap(([mark, one]) => { const a = was[width][mark]; return a ? [{ mark, a: [a.x, a.y, a.w, a.h], b: one, off: off(a, one, words.has(mark)), y: Math.abs(a.y - one[1]) }] : [] })
  const share = test => Math.round((100 * pairs.filter(test).length) / (pairs.length || 1))
  console.log(`  ${width}: ${pairs.length} boxes, within 1px ${share(p => p.off <= 1)}% within 2px ${share(p => p.off <= 2)}%, down within 2px ${share(p => p.y <= 2)}%`)
  for (const p of pairs.filter(p => p.off > 1).sort((a, b) => b.off - a.off).slice(0, width === '390' ? 24 : 6)) console.log(`      ${p.mark}${words.has(p.mark) ? ' words' : ''}  ${show(p.a)}  ->  ${show(p.b)}`)
}
