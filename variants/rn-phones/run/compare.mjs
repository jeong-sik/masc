// Where every view lies on the phone, beside where Chromium has it. A phone may begin the page under its own bar.
import { existsSync, readFileSync } from 'node:fs'
const folder = process.argv[2], show = list => list.map(n => n.toFixed(1)).join(' ')
if (!existsSync(`${folder}/is.json`)) { console.log('  nothing came back'); process.exit() }
const was = JSON.parse(readFileSync(`${folder}/was.json`)), is = JSON.parse(readFileSync(`${folder}/is.json`))
for (const width of Object.keys(was)) {
  const marks = Object.keys(is[width] ?? {}).filter(mark => was[width][mark]), first = marks[0], down = first ? is[width][first][1] - was[width][first].y : 0
  const pairs = marks.map(mark => { const a = was[width][mark], [x, y, w, h] = is[width][mark]; return { mark, a: [a.x, a.y, a.w, a.h], b: [x, y - down, w, h] } }).map(p => ({ ...p, off: Math.max(...[0, 2, 3].map(i => Math.abs(p.a[i] - p.b[i]))), y: Math.abs(p.a[1] - p.b[1]) }))
  const share = test => Math.round((100 * pairs.filter(test).length) / (pairs.length || 1))
  console.log(`  ${width}: ${pairs.length} boxes, x·w·h within 1px ${share(p => p.off <= 1)}% within 2px ${share(p => p.off <= 2)}%, y within 2px ${share(p => p.y <= 2)}%, begins ${down.toFixed(1)} down`)
  for (const p of pairs.filter(p => p.off > 1).sort((a, b) => b.off - a.off).slice(0, width === '390' ? 24 : 4)) console.log(`      ${p.mark}  ${show(p.a)}  ->  ${show(p.b)}`)
}
