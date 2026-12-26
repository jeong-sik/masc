// What is counted of a drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { countsOf } from '../src/eyes/counts.ts'
import { readFoundation } from '../src/foundation.ts'
import { hold } from '../src/promises.ts'

const NOTHING = { height: 0, lines: [], blocks: [], boxes: [], moves: [] }

test('a page is as many screens long as it goes on, however much of it was drawn', () => {
  const screens = (page: number, fixed = false) => countsOf({ ...NOTHING, height: page }, [], { height: 800, fixed }).screens
  assert.equal(screens(40_000), 50)
  assert.equal(screens(300), 1)
  // What runs out of a poster does not make it longer.
  assert.equal(screens(1000, true), 1)
  // A page that is a little longer than its screen is not as long as it.
  assert.ok(screens(803) > 1)
})

test('a promise about the smallest letters tells what is written in them', () => {
  const read = readFoundation('foundation a\nscale\n  text.size = 16px\nkeep smallest >= 10px'), line = (by: string, text: string, size: number) => ({ by, text, size, chars: text.length })
  assert.ok(read.ok)
  const lines = [line('e1', '느린빵', 40), line('e2', '빨래방에서 하는 영화제', 12), line('e2', '토요일 저녁', 12), line('e3', '→', 6), line('e4', '문의 02-123', 12)]
  const drawn = { frame: { width: 390, height: 844, fixed: false, dark: false }, tally: { total: 0, bins: [] }, counts: { ...countsOf(NOTHING, [], { height: 844, fixed: false }), smallest: 12 }, facts: { lines } }
  const said = hold(read.value.promises, new Map(), [drawn])[0]!.readings[0]!.say
  assert.deepEqual(['느린빵', '빨래방에서 하는 영화제', 'e2', '→', '문의 02-123', 'e4'].filter(words => said.includes(words)), ['빨래방에서 하는 영화제', 'e2', '문의 02-123', 'e4'])
})

test('a drawing without words has no smallest letters', () => {
  assert.equal(countsOf(NOTHING, [], { height: 800, fixed: false }).smallest, null)
})
