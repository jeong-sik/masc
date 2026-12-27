// What a drawing has in common with pages that nobody asked to look like
// anything: read from the drawing, counted, and left out where it was chosen.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Habit, usualOf } from '../src/habits.ts'
import { drawing, start } from './program.ts'

const ROW = '<div class="row"><div>Rye</div><div>Fig</div><div>Oat</div></div>'
const LIKE_MANY = `<style>body{background:#f6f1e7;color:#2b2420;font:16px Arial} small{display:block;font-size:13px} h1{font:700 64px Georgia,serif;margin:12px 0}
  .row{display:flex;gap:16px;border-top:1px dashed #998} .row div{flex:1;height:120px;border-radius:12px;background:#fff}
  a{display:inline-block;background:#b5532c;color:#fff;border-radius:99px;padding:8px 20px;rotate:-2deg}</style>
  <small>Since 2011</small><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p><a href="#">Order</a>${ROW}`
const OWN = `<style>body{background:#7fb3a6;color:#0d2622;font:16px Arial} h1{font:700 64px Arial;color:#0d2622}
  .row div{height:120px;border-top:2px solid #0d2622}</style><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p>${ROW}`

test('what a page has in common with many is read from its drawing', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const drawn = async (page: string) => told({ ask: 'draw', draft: await draft(page), frames: ['390', '1440'], brief: '' }), { habits, usual } = await drawn(LIKE_MANY)
  assert.deepEqual(habits.map(h => h.key), ['cream', 'terracotta', 'serif', 'eyebrow', 'cards', 'round', 'dashed', 'tilted'])
  assert.deepEqual((await drawn(OWN)).habits, [])
  // Its author is told where: the line above the title, the title, and the link that is turned.
  const marks = (text: string) => [...new Set(text.match(/\be\d+\b/g))].sort()
  assert.deepEqual(marks(usual!), ['e1', 'e2', 'e4'])
  assert.match(usual!, /\b1440\b/)
  // What is counted among other designs has no place in this one.
  assert.deepEqual(marks(habits.map(h => h.say).join(' ')), [])
})

test('what is usual is counted beside the pages of people, and what its author gave a reason for is not', () => {
  const wide = [['cream', 'serif', 'cards'], ['cream', 'cards'], ['cream', 'serif', 'emoji', 'cards'], ['dark', 'dashed'], ['dark'], ['dark'], ['dark'], ['dark'], ['dark'], ['dark']]
  const usual = { models: { narrow: [['dark']], wide }, people: { of: 10, narrow: { cream: 0 }, wide: { cream: 0, serif: 1, emoji: 0, cards: 2, tilted: 0 } } }
  const habits: Habit[] = [{ key: 'cream', say: 'a cream ground', by: 'paper' }, { key: 'serif', say: 'a serif' }, { key: 'emoji', say: 'emoji' }, { key: 'cards', say: 'cards' }, { key: 'dashed', say: 'dashes' }, { key: 'tilted', say: 'a tilt' }]
  const counted = (width: number, ...chosen: string[]) => { const found = usualOf(habits, { width, height: 900, fixed: false, dark: false }, name => chosen.includes(name), usual); return found && [found.habits.map(h => [h.key, h.models, h.people]), found.together, found.of] }
  // One page of ten has emoji, which is seldom. Cards are not twice as usual as with people, and nobody looked for dashes there.
  assert.deepEqual(counted(1440), [[['cream', 3, 0], ['serif', 2, 1]], 2, { models: 10, people: 10 }])
  assert.deepEqual(counted(1440, 'paper'), [[['serif', 2, 1]], 2, { models: 10, people: 10 }])
  assert.equal(counted(390), undefined)
})
