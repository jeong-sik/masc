// Draws every design of the specimen for every foundation with one browser, and
// some foundations beside each other. Keeps the pictures, what the tool tells
// of each, and them on boards.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { type Cell, side } from '../src/board.ts'
import type { Decided } from '../src/carry/decided.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { beside, DESIGNS, judged, specimen } from '../src/specimen.ts'
import { openHand } from '../src/studio.ts'
import { lackingIn, tell } from '../src/tell.ts'
import { verdictOf } from '../src/verdict.ts'
import { wantedBy } from '../src/wanted.ts'
import { givenAt } from './list.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(',')
/** Words of the brief for some, as a Keeper would hand them over. */
const handed: Record<string, readonly string[]> = {
  hut: ['세 팀이 아직 안 왔어요', '돌이네, 능선길로 오는 중. 해가 지고 20분 지났습니다'],
  wheel: ['펑크 15분', '끌고 오시면 바로 봐 드려요. 굴다리 끝, 파란 셔터'],
  catppuccin: ['Three words at most', 'And a sentence that follows them'],
}
const BREAD = ['화요일은 통밀빵', '새벽 네 시에 굽고 여섯 시에 문을 열어요']
const together: readonly (readonly [names: readonly string[], words: readonly string[]])[] = [
  [['hut', 'laundry'], []], [['wheel', 'hut'], handed['hut']!], [['f1', 'f3', 'f4'], BREAD], [['night', 'forty'], []],
  [['catppuccin', 'radix-blue'], []], [['only-type', 'only-space'], []], [['polaris', 'apple-hig'], []],
]

interface Work { readonly folder: string; readonly name: string; readonly html: () => string; readonly one: Decided | undefined; readonly isDark: boolean }
const given = givenAt(new URL('./foundations', import.meta.url).pathname), at = (name: string) => { const one = given.get(name); if (!one) throw new Error(`no foundation ${name}`); return one }
const isDark = ({ values }: Decided) => values.values().some(v => v.dark !== undefined)
const works: Work[] = [
  ...[...given].flatMap(([name, one]) => [{ folder: name, words: [] as readonly string[] }, ...(handed[name] ? [{ folder: `${name}-words`, words: handed[name] }] : [])]
    .flatMap(({ folder, words }) => DESIGNS.map((design): Work => ({ folder, name: design, html: () => specimen(one, { lang: 'ko', words }, design), one, isDark: isDark(one) })))),
  ...together.map(([names, words]): Work => ({ folder: 'beside', name: names.join('+'), html: () => beside(names.map(at), { lang: 'ko', words }), one: undefined, isDark: names.some(n => isDark(at(n))) })),
]

const program = await findBrowser(undefined)
if (!program) throw new Error('no browser')
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), browser = await startBrowser(program), summary: string[] = []
const keep = () => { writeFileSync(join(out, 'summary.txt'), `${summary.join('\n')}\n`) }
try {
  const hand = openHand(browser, fonts), boards = new Map<string, Cell[]>()
  for (const { folder, name, html: make, one, isDark } of works.filter(w => !only || only.includes(w.folder))) {
    const began = performance.now(), into = join(out, folder)
    mkdirSync(into, { recursive: true })
    try {
      const html = make(), frames = ['390', '1440', ...(isDark ? ['1440 dark'] : [])].map(f => readFrame(f)!)
      writeFileSync(join(into, `${name}.html`), html)
      await fetcher.bring(wantedBy([html], one?.values ?? new Map()))
      const made = await hand.make({ html, lang: 'ko', foundation: one && { ...one, read: judged(one.read) }, parts: [], assets: new Map(), frames })
      for (const { seen, picture, glance } of made.shown) {
        const frame = nameOf(seen.frame).replace(' ', '-')
        writeFileSync(join(into, `${name}.${frame}.webp`), picture)
        writeFileSync(join(into, `${name}.${frame}.glance.webp`), glance)
        const cell: Cell = { label: `${folder}, ${name}`, picture, width: seen.whole.width, height: seen.whole.height }
        for (const board of one ? [`${folder}.${frame}`, `${name}.${frame}`] : [`beside.${frame}`]) boards.set(board, [...(boards.get(board) ?? []), cell])
      }
      writeFileSync(join(into, `${name}.txt`), tell(made))
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => `    ${b.sort === 'house' ? '' : `[own] keep ${b.text}: `}${r.say}`) : [] })
      const lacks = [...lackingIn(made), ...made.stray.map(s => `written out: ${s.property}: ${s.value} (${s.at})`), ...(made.unused.length ? [`used nowhere: ${made.unused.join(', ')}`] : [])]
      summary.push(`${folder} ${name}: ${made.shown.map(s => `${nameOf(s.seen.frame)} ${s.seen.whole.height}px`).join(', ')}; ${broken.length} broken; ${Math.round(performance.now() - began)}ms; ${made.habits.map(h => h.key).join(' ')}`, ...broken, ...lacks.map(l => `    ${l}`))
    } catch (problem) { summary.push(`${folder} ${name}: FAILED ${problem instanceof Error ? problem.stack : String(problem)}`) }
    console.log(summary.at(-1)); keep()
  }
  mkdirSync(join(out, 'boards'), { recursive: true })
  const MOST = 5
  for (const [name, cells] of boards) for (let i = 0; i < cells.length; i += MOST) writeFileSync(join(out, 'boards', `${name}${cells.length > MOST ? `.${i / MOST + 1}` : ''}.webp`), (await side(browser, cells.slice(i, i + MOST))).picture)
} finally {
  await browser.close()
  keep()
}
