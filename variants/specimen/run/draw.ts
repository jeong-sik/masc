// Draws every design of the specimen for every foundation with one browser, and
// keeps the pictures, what the tool tells of each, and them beside each other.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { type Cell, side } from '../src/board.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { openHand } from '../src/studio.ts'
import { tell } from '../src/tell.ts'
import { verdictOf } from '../src/verdict.ts'
import { wantedBy } from '../src/wanted.ts'
import { factsOf } from './facts.ts'
import { hearth } from './hearth.ts'
import { letter } from './letter.ts'
import { givenAt } from './list.ts'
import type { Asked } from './set.ts'
import { strata } from './strata.ts'

const designs = { strata, hearth, letter }, out = process.argv[2]!, only = process.argv[3]?.split(',')
/** Words of the brief for some, as a Keeper would hand them over. */
const handed: Record<string, readonly string[]> = {
  'hut-words': ['세 팀이 아직 안 왔어요', '돌이네, 능선길로 오는 중. 해가 지고 20분 지났습니다'],
  'wheel-words': ['펑크 15분', '끌고 오시면 바로 봐 드려요. 굴다리 끝, 파란 셔터'],
}
const program = await findBrowser(undefined)
if (!program) throw new Error('no browser')
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), browser = await startBrowser(program), summary: string[] = []
try {
  const hand = openHand(browser, fonts), boards = new Map<string, Cell[]>()
  const all = givenAt(new URL('./foundations', import.meta.url).pathname).flatMap(g => [{ ...g, as: g.name, words: [] as readonly string[] }, ...Object.entries(handed).flatMap(([as, words]) => (as === `${g.name}-words` ? [{ ...g, as, words }] : []))])
  for (const given of all.filter(g => !only || only.includes(g.as))) for (const [design, make] of Object.entries(designs)) {
    const began = performance.now(), facts = factsOf(given.foundation, given.values), asked: Asked = { lang: 'ko', words: given.words }, folder = join(out, given.as)
    mkdirSync(folder, { recursive: true })
    try {
      const html = make(facts, asked), frames = ['390', '1440', ...(facts.night ? ['1440 dark'] : [])].map(f => readFrame(f)!)
      writeFileSync(join(folder, `${design}.html`), html)
      await fetcher.bring(wantedBy([html], given.values))
      const made = await hand.make({ html, lang: 'ko', foundation: { read: given.foundation, values: given.values }, parts: [], assets: new Map(), frames }), told = tell(made)
      for (const { seen, picture } of made.shown) {
        const frame = nameOf(seen.frame).replace(' ', '-')
        writeFileSync(join(folder, `${design}.${frame}.webp`), picture)
        const cell: Cell = { label: `${given.as}, ${design}`, picture, width: seen.whole.width, height: seen.whole.height }
        for (const board of [`${given.as}.${frame}`, `${design}.${frame}`]) boards.set(board, [...(boards.get(board) ?? []), cell])
      }
      writeFileSync(join(folder, `${design}.txt`), told)
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.slice(0, 3).map(r => `    ${b.sort === 'house' ? '' : `[own] keep ${b.text}: `}${r.say}`) : [] })
      summary.push(`${given.as} ${design}: ${made.shown.map(s => `${nameOf(s.seen.frame)} ${s.seen.whole.height}px`).join(', ')}; ${broken.length} broken; ${Math.round(performance.now() - began)}ms; ${made.habits.map(h => h.key).join(' ')}`, ...broken, ...made.unnamed.map(n => `    no value: ${n}`))
    } catch (problem) { summary.push(`${given.as} ${design}: FAILED ${problem instanceof Error ? problem.stack : String(problem)}`) }
    console.log(summary.slice(-8).join('\n'))
  }
  mkdirSync(join(out, 'boards'), { recursive: true })
  const MOST = 5
  for (const [name, cells] of boards) for (let i = 0; i < cells.length; i += MOST) writeFileSync(join(out, 'boards', `${name}${cells.length > MOST ? `.${i / MOST + 1}` : ''}.webp`), (await side(browser, cells.slice(i, i + MOST))).picture)
} finally {
  await browser.close()
  writeFileSync(join(out, 'summary.txt'), `${summary.join('\n')}\n`)
}
