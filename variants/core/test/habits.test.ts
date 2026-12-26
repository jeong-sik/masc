// What a drawing has in common with pages that nobody asked to look like
// anything: read from the drawing, counted, and left out where it was chosen.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Habit, usualOf } from '../src/habits.ts'
import { drawing, start } from './program.ts'

const ROW = '<div class="row"><div>Rye</div><div>Fig</div><div>Oat</div></div>'
const LIKE_MANY = `<style>body{background:#f6f1e7;color:#2b2420;font:16px Arial} small{display:block;font-size:13px} h1{font:700 64px Georgia,serif}
  .row{display:flex;gap:16px;border-top:1px dashed #998} .row div{flex:1;height:120px;border-radius:12px;background:#fff}
  a{display:inline-block;background:#b5532c;color:#fff;border-radius:99px;padding:8px 20px}</style>
  <small>Since 2011</small><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p><a href="#">Order</a>${ROW}`
const OWN = `<style>body{background:#7fb3a6;color:#0d2622;font:16px Arial} h1{font:700 64px Arial;color:#0d2622}
  .row div{height:120px;border-top:2px solid #0d2622}</style><h1>Slow bread</h1><p>Three days a week, sixty loaves.</p>${ROW}`

test('what a page has in common with many is read from its drawing', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const habits = async (page: string) => (await told({ ask: 'draw', draft: await draft(page), frames: ['390', '1440'], brief: '' })).habits.map(h => h.key)
  assert.deepEqual(await habits(LIKE_MANY), ['cream', 'terracotta', 'serif', 'eyebrow', 'cards', 'round', 'dashed'])
  assert.deepEqual(await habits(OWN), [])
})

test('what is usual is counted, and what its author gave a reason for is not', () => {
  const pages = [['cream', 'serif'], ['cream'], ['cream', 'serif', 'emoji'], ['dark'], ['dark']], usual = { pages: 'models', narrow: [['dark']], wide: pages }
  const habits: Habit[] = [{ key: 'cream', say: 'a cream ground', by: 'paper' }, { key: 'serif', say: 'a serif' }, { key: 'emoji', say: 'emoji' }, { key: 'tilted', say: 'a tilt' }]
  const counted = (width: number, ...chosen: string[]) => { const found = usualOf(habits, width, name => chosen.includes(name), usual); return found && { ...found, habits: found.habits.map(h => [h.key, h.times]) } }
  assert.deepEqual(counted(1440), { habits: [['cream', 3], ['serif', 2]], together: 2, of: 5 })
  assert.deepEqual(counted(1440, 'paper'), { habits: [['serif', 2]], together: 2, of: 5 })
  assert.equal(counted(390), undefined)
})
