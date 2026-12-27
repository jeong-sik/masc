// What is counted of a drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { countsOf } from '../src/eyes/counts.ts'
import { readFoundation } from '../src/foundation.ts'
import { hold } from '../src/promises.ts'

const NOTHING = { height: 0, lines: [], blocks: [], boxes: [], pressed: [], moves: [] }, PHONE = { width: 390, height: 844, fixed: false, dark: false }

test('a page is as many screens long as it goes on, however much of it was drawn', () => {
  const screens = (page: number, fixed = false) => countsOf({ ...NOTHING, height: page }, [], { width: 390, height: 800, fixed }).screens
  assert.equal(screens(40_000), 50)
  assert.equal(screens(300), 1)
  // What runs out of a poster does not make it longer.
  assert.equal(screens(1000, true), 1)
  // A page that is a little longer than its screen is not as long as it.
  assert.ok(screens(803) > 1)
})

test('a promise about the smallest letters tells what is written in them', () => {
  const line = (by: string, block: number, text: string, size: number) => ({ by, block, text, size, chars: text.length })
  const said = (least: string, ...lines: readonly ReturnType<typeof line>[]) => {
    const read = readFoundation(`foundation a\nscale\n  text.size = 16px\nkeep smallest >= ${least}`)
    assert.ok(read.ok)
    const drawn = { frame: PHONE, tally: { total: 0, bins: [] }, counts: { ...countsOf(NOTHING, [], PHONE), smallest: 12 }, facts: { lines, pressed: [] } }
    return hold(read.value.promises, new Map(), [drawn])[0]!.readings[0]!.say
  }
  const kept = said('10px', line('e1', 0, '느린빵', 40), line('e2', 1, '빨래방에서 하는 영화제', 12), line('e2', 1, '토요일 저녁', 12), line('e3', 2, '→', 6), line('e4', 3, '문의 02-123', 12))
  assert.deepEqual(['느린빵', '빨래방에서 하는 영화제', 'e2', '→', '문의 02-123', 'e4'].filter(words => kept.includes(words)), ['빨래방에서 하는 영화제', 'e2', '문의 02-123', 'e4'])
  // Whoever mends it needs all that is too small, and not only the smallest. The texts of an svg share one address.
  const broken = said('15px', line('e5', 0, 'Hobby', 14.6), line('e9 > text', 1, 'Free', 12), line('e9 > text', 2, '$49', 12), line('e9 > text', 3, '$79', 12), line('e7', 4, 'What a page costs', 16))
  assert.deepEqual(['"Free"', 'e9 > text', 'one of 3', '"Hobby"', 'e5', '14.6px', 'e7'].filter(words => broken.includes(words)), ['"Free"', 'e9 > text', 'one of 3', '"Hobby"', 'e5', '14.6px'])
})

test('a drawing without words has no smallest letters', () => {
  assert.equal(countsOf(NOTHING, [], PHONE).smallest, null)
})
