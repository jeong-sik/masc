// What is counted of a drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { countsOf } from '../src/eyes/counts.ts'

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

test('a drawing without words has no smallest letters', () => {
  assert.equal(countsOf(NOTHING, [], { height: 800, fixed: false }).smallest, null)
})
