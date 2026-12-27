// Holds a page whose photographs may come later against the same page whose photographs are read in time, drawing by
// drawing. Both have to look the same. Pictures are matched by what was asked for, since a picture that seems to be
// lacking something is looked at once more from close by. The small picture of a long page, which is made of its large one,
// comes out in two ways on macOS whatever the flags are (run 52160514237), so it is counted for itself.
//   node run/beside.mjs ROUND...
import { existsSync, readdirSync, readFileSync } from 'node:fs'
const HERE = '/tmp/same', TRUTH = 'inTime', FIRST = 'flag.1'
const notesOf = round => new Map(readdirSync(`${HERE}/${round}`).filter(f => f.endsWith('.jsonl')).flatMap(f => readFileSync(`${HERE}/${round}/${f}`, 'utf8').split('\n').filter(Boolean).map(row => { const note = JSON.parse(row); return [note.key, note] })))
const numbered = shots => { const seen = new Map(); return new Map(shots.map(({ what, hash }) => { const n = (seen.get(what) ?? 0) + 1; seen.set(what, n); return [`${what} #${n}`, hash] })) }
const said = (round, key) => { for (const r of [round, FIRST]) { const f = `${HERE}/${r}/${key}.json`; if (existsSync(f)) return JSON.parse(readFileSync(f, 'utf8')) } return undefined }
/** What was measured of a page, each as one line. */
const measured = made => (made?.shown ?? []).flatMap(({ seen }) => (seen?.measured ?? []).map(m => `${seen.frame.width}: ${JSON.stringify(m)}`))
const totals = new Map()
for (const round of process.argv.slice(2)) {
  if (!existsSync(`${HERE}/${round}`)) continue
  const notes = notesOf(round), way = round.split('.')[0]
  for (const page of ['later', 'unsaid']) for (const asked of ['make', 'close', 'hover', 'long']) {
    const one = notes.get(`${page}.${asked}`), truth = notes.get(`${TRUTH}.${asked}`)
    if (!one || !truth) { console.log(`${round} ${page}.${asked}: not drawn`); continue }
    const a = numbered(truth.shots), b = numbered(one.shots), other = [...a].filter(([what, hash]) => b.has(what) && b.get(what) !== hash).map(([what]) => what), more = [...b.keys()].filter(what => !a.has(what)), gone = [...a.keys()].filter(what => !b.has(what))
    const shown = other.filter(what => /^webp .* x[12] #/.test(what)), read = other.filter(what => what.startsWith('png')), t = totals.get(`${way} ${page}`) ?? { questions: 0, wrong: 0, shown: 0, read: 0, folded: 0 }
    t.questions++; if (more.length || gone.length) t.wrong++; if (read.length) t.read++; if (shown.length) t.shown++; if (other.length > read.length + shown.length) t.folded++
    totals.set(`${way} ${page}`, t)
    if (other.length || more.length || gone.length) console.log(`${round} ${page}.${asked}: ${other.length} of ${a.size} pictures look otherwise${shown.length ? `, also the one that is given out (${shown.join('; ')})` : ''}${more.length ? `; ${more.length} more were taken` : ''}${gone.length ? `; ${gone.length} were not taken` : ''}`)
    if (asked !== 'make') continue
    const was = new Set(measured(said(round, `${TRUTH}.make`))), is = new Set(measured(said(round, `${page}.make`))), wrong = [...is].filter(m => !was.has(m)), left = [...was].filter(m => !is.has(m))
    if (wrong.length || left.length) { console.log(`  measured otherwise: ${wrong.length} told, ${left.length} not told`); for (const m of wrong.slice(0, 4)) console.log(`    told: ${m.slice(0, 260)}`); for (const m of left.slice(0, 2)) console.log(`    not told: ${m.slice(0, 260)}`) }
  }
}
console.log('--- in short, against the page whose photographs are read in time')
for (const [what, t] of totals) console.log(`${what}: of ${t.questions} questions ${t.read} with other pictures to read from, ${t.wrong} with more or fewer of them, ${t.shown} with another picture to give out, ${t.folded} with another small one`)
