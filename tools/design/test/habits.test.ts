// What a page shares with many that models drew: read from its drawing, held
// against what was counted, and left out where it was chosen.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import table from '../data/usual.json' with { type: 'json' }
import lines from '../scripts/usual-pages.json' with { type: 'json' }
import { startBrowser } from '../src/eyes/browser.ts'
import { readFrame } from '../src/frames.ts'
import { HABITS, habitsOf } from '../src/habits.ts'
import { openHand } from '../src/studio.ts'
import { counted, isTold, type Sample, sayUsual, type Shared } from '../src/usual.ts'
import { browser as program, drawing, start } from './program.ts'

const sample = lines as unknown as Sample

const ROW = '<div class="row"><div>Rye</div><div>Fig</div><div>Oat</div></div>'
const LIKE_MANY = `<style>body{background:#f6f1e7;color:#2b2420;font:16px Arial} small{display:block;font-size:13px} h1{font:700 64px Georgia,serif;margin:12px 0}
  .row{display:flex;gap:16px;border-top:1px dashed #998} .row div{flex:1;height:120px;border-radius:12px;background:#fff}
  a{display:inline-block;background:#b5532c;color:#fff;border-radius:99px;padding:8px 20px;rotate:-2deg}</style>
  <small>Since 2011</small><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p><a href="#">Order</a>${ROW}`
const OWN = `<style>body{background:#7fb3a6;color:#0d2622;font:16px Arial} h1{font:700 64px Arial;color:#0d2622}
  .row div{height:120px;border-top:2px solid #0d2622}</style><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p>${ROW}`
const DECIDED = `foundation slow-bread
colour
  paper = #f6f1e7
type
  title.face = "Georgia", serif`

test('a drawing says what it shares with many that models drew, and not what is as usual with people or was chosen', { ...drawing, timeout: 240_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const lineOf = (notes: readonly string[]) => notes.find(note => note.startsWith('what it shares')) ?? ''
  /** The habits that are told, and the marks of what has them. */
  const toldOf = async (page: string, text?: string) => {
    const made = { ...await draft(page), ...(text === undefined ? {} : { foundation: await told({ ask: 'read', text }), order: ['paper', 'title.face'] }) }
    const { notes } = await told({ ask: 'draw', draft: made, frames: ['390', '1440 dark', '1440'], brief: '' }), line = lineOf(notes)
    return [HABITS.filter(({ what }) => line.includes(what)).map(({ key }) => key), [...new Set(line.match(/\be\d+\b/g))].sort(), /\bat 1440: /.test(line)]
  }
  // It has equal boxes in a row, round corners and a dashed line as well. The line above the title, the title and the link that is turned have a place.
  assert.deepEqual(await toldOf(LIKE_MANY), [['cream', 'terracotta', 'serif', 'eyebrow', 'tilted'], ['e1', 'e2', 'e4'], true])
  assert.deepEqual(await toldOf(OWN), [[], [], false])
  assert.deepEqual(await toldOf(LIKE_MANY, DECIDED.replace('#f6f1e7', '#f6f1e7 because the bags are of this paper')), [['terracotta', 'serif', 'eyebrow', 'tilted'], ['e1', 'e2', 'e4'], true])
  // Without a page only what is decided can be told, and nobody wrote the elements that show it.
  assert.deepEqual(await toldOf(' ', DECIDED), [['cream', 'serif'], [], true])
  // Of several pages it says which of them have it, by a mark on each or else by its name.
  const { notes } = await told({ ask: 'draw', draft: await draft(`<section data-page="home">${LIKE_MANY}</section><section data-page="menu">${OWN}</section>`), frames: ['1440'], brief: '' })
  for (const says of [/ at 1440: /, /a cream ground \(home; /, /in a serif \(home:e3; /]) assert.match(lineOf(notes), says)
})

// The words are short and each box says how large it is, so another font changes nothing here.
test('what a page has, and what it has nothing of, is read from its drawing', { skip: !program, timeout: 240_000 }, async () => {
  const browser = await startBrowser(program!)
  try {
    const hand = openHand(browser, { wear: async () => ({ cuts: [], unfetched: [], lacking: [], unheld: [] }) }), frames = ['390', '1440'].map(name => readFrame(name)!)
    const readOf = async (html: string) => {
      const { shown } = await hand.make({ html, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames })
      return shown.map(({ seen }) => { const { has, lacks } = habitsOf(seen); return { has: has.map(({ key }) => key), lacks } })
    }
    const many = { has: ['cream', 'terracotta', 'serif', 'eyebrow', 'cards', 'round', 'dashed', 'tilted'], lacks: ['no_picture', 'too_few_labels', 'too_few_numbers', 'too_few_sections', 'too_few_small_words'] }
    assert.deepEqual(await readOf(LIKE_MANY), [many, many])
    const own = { has: [], lacks: ['no_accent', 'no_picture', 'too_few_cards', 'too_few_labels', 'too_few_numbers', 'too_few_sections', 'too_few_small_words'] }
    assert.deepEqual(await readOf(OWN), [own, own])
  } finally { await browser.close() }
})

test('the table of habits is what its pages come to', () => { assert.deepEqual(table, counted(sample)) })

test('a page that cannot have a habit is counted neither way, and left out once, for the first reason', () => {
  const row = (has: readonly string[], ...lacks: readonly string[]) => ({ has, lacks }), groupOf = (not_read: readonly string[], ...rows: readonly ReturnType<typeof row>[]) => ({ about: '', not_read, pages: rows.map((row, i) => ({ page: `${i}`, narrow: row, wide: row })) })
  const { features: { wide } } = counted({ measured_at: '2026-01-01', sample_list_version: 'small', models: [], ai: groupOf([], row(['word']), row([]), row([], 'no_accent', 'no_title'), row([], 'no_accent')), human: groupOf(['word'], row([]), row([])) })
  const { ai, human } = wide.find(({ id }) => id === 'word')!
  assert.deepEqual(ai, { matched: 1, eligible: 2, excluded: 2, excluded_by_reason: { no_title: 1, no_accent: 1 } })
  assert.deepEqual(human, { matched: 0, eligible: 0, excluded: 2, excluded_by_reason: { not_read: 2 } })
})

const count = (matched: number, eligible: number) => ({ matched, eligible, excluded: 0, excluded_by_reason: {} })

test('one page of five and twice as often as with people is enough, and what nobody can know is not told', () => {
  const isEnough = (ai: readonly [number, number], human: readonly [number, number]) => isTold({ ai: count(...ai), human: count(...human) })
  assert.deepEqual([isEnough([1, 5], [0, 5]), isEnough([1, 6], [0, 5])], [true, false])
  assert.deepEqual([isEnough([4, 10], [2, 10]), isEnough([4, 10], [3, 10])], [true, false])
  assert.deepEqual([isEnough([4, 10], [0, 0]), isEnough([0, 0], [0, 5])], [false, false])
})

test('the line gives both counts of each habit, and says after half a year how old they are', () => {
  const habits: Shared['habits'] = [{ key: 'cream', what: 'a cream ground', ai: count(3, 10), human: count(1, 9), instead: 'white' }, { key: 'serif', what: 'a serif', at: 'e2', ai: count(2, 8), human: count(0, 9), instead: undefined }]
  const on = (day: string) => sayUsual({ habits, frame: '1440' }, new Date(day), { measured_at: '2026-01-01' })
  assert.equal(on('2026-06-30'), 'what it shares with many pages that models drew, at 1440: a cream ground (3 of 10; with people 1 of 9, more often white), a serif (e2; 2 of 8; with people 0 of 9)')
  assert.match(on('2026-07-01'), /; counted on 2026-01-01\b/)
})
