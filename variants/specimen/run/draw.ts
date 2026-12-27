// Draws the specimen of every foundation with one browser, as a Keeper gets
// it. Keeps the pictures, what the tool tells of each, and them on boards.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { type Cell, side } from '../src/board.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { pageFor } from '../src/specimen.ts'
import { openHand } from '../src/studio.ts'
import { lackingIn, tell } from '../src/tell.ts'
import { verdictOf } from '../src/verdict.ts'
import { wantedBy } from '../src/wanted.ts'
import { givenAt } from './list.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(','), given = givenAt(new URL('./foundations', import.meta.url).pathname)
const program = await findBrowser(undefined)
if (!program) throw new Error('no browser')
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), browser = await startBrowser(program), summary: string[] = []
const keep = () => { writeFileSync(join(out, 'summary.txt'), `${summary.join('\n')}\n`) }
try {
  const hand = openHand(browser, fonts), boards = new Map<string, Cell[]>()
  for (const [name, one] of given) {
    if (only && !only.includes(name)) continue
    const began = performance.now(), into = join(out, name), isDark = [...one.values.values()].some(v => v.dark !== undefined)
    mkdirSync(into, { recursive: true })
    try {
      const page = pageFor({ html: '' }, one, 'ko'), frames = ['390', '768', '900', '1440', ...(isDark ? ['390 dark', '1440 dark'] : [])].map(f => readFrame(f)!)
      writeFileSync(join(into, 'sheet.html'), page.html)
      await fetcher.bring(wantedBy([page.html], one.values))
      const made = await hand.make({ ...page, lang: 'ko', foundation: one, parts: [], assets: new Map(), frames }), took = Math.round(performance.now() - began)
      writeFileSync(join(into, 'page.html'), made.page)
      writeFileSync(join(into, 'told.txt'), `${tell(made)}\n`)
      for (const { seen, picture, glance } of made.shown) {
        const frame = nameOf(seen.frame).replace(' ', '-')
        writeFileSync(join(into, `${frame}.webp`), picture)
        writeFileSync(join(into, `${frame}.glance.webp`), glance)
        boards.set(frame, [...(boards.get(frame) ?? []), { label: name, picture, width: seen.whole.width, height: seen.whole.height }])
      }
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => `${b.sort === 'house' ? '' : `[own] keep ${b.text}: `}${r.say}`) : [] })
      // Letters of two lines that share any ink, however little. The rules of the house allow up to 1% of a line.
      const touching = made.shown.flatMap(({ seen: { frame, facts: { lines, meetings } } }) => meetings.flatMap(({ upper, lower, part }) => {
        const a = lines[upper], b = lines[lower]
        return a && b && (a.block !== b.block || a.row !== b.row) ? [`  touching at ${nameOf(frame)}, ${(part * 100).toFixed(1)}%: "${a.text}" / "${b.text}"`] : []
      }))
      summary.push(`${name}: ${made.shown.map(s => `${nameOf(s.seen.frame)} ${s.seen.whole.height}px`).join(', ')}; ${broken.length} broken; ${took}ms; ${made.habits.map(h => h.key).join(' ')}`, ...[...broken, ...lackingIn(made), ...made.crowded.map(c => `note: ${c}`)].map(l => `    ${l}`))
      summary.push(...touching)
    } catch (problem) { summary.push(`${name}: FAILED ${problem instanceof Error ? problem.stack : String(problem)}`) }
    console.log(summary.at(-1)); keep()
  }
  mkdirSync(join(out, 'boards'), { recursive: true })
  const MOST = 5
  for (const [name, cells] of boards) for (let i = 0; i < cells.length; i += MOST) writeFileSync(join(out, 'boards', `${name}${cells.length > MOST ? `.${i / MOST + 1}` : ''}.webp`), (await side(browser, cells.slice(i, i + MOST))).picture)
} finally {
  await browser.close()
  keep()
}
