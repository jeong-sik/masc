import { readFileSync } from 'node:fs'
const folder = process.argv[2], was = JSON.parse(readFileSync(`${folder}/was.json`)), is = JSON.parse(readFileSync(`${folder}/is.json`)), show = list => list.map(n => n.toFixed(1)).join(' ')
for (const width of Object.keys(was)) {
  const pairs = Object.entries(is[width] ?? {}).flatMap(([mark, b]) => { const a = was[width][mark]; return a ? [{ mark, a: [a.x, a.y, a.w, a.h], b }] : [] }).map(p => ({ ...p, off: Math.max(...(p.b[4] ? [0, 3] : [0, 2, 3]).map(i => Math.abs(p.a[i] - p.b[i]))), y: Math.abs(p.a[1] - p.b[1]) }))
  const share = (test, of = pairs) => Math.round((100 * of.filter(test).length) / (of.length || 1))
  console.log(`  ${width}: ${pairs.length} boxes, x·w·h within 1px ${share(p => p.off <= 1)}% within 2px ${share(p => p.off <= 2)}%, y within 2px ${share(p => p.y <= 2)}%`)
  for (const p of pairs.filter(p => p.off > 1).sort((a, b) => b.off - a.off).slice(0, width === '390' ? 16 : 5)) console.log(`      ${p.mark}  ${show(p.a)}  ->  ${show(p.b)}`)
}
