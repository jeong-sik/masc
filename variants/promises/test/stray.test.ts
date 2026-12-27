import assert from 'node:assert/strict'
import { test } from 'node:test'
import { cssColour } from '../src/css.ts'
import type { Written } from '../src/eyes/styles.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { strays } from '../src/stray.ts'
import { settle } from '../src/values.ts'

const read = readFoundation(`foundation a
screen = 390px..1440px
colour
  ink = #000000
  paper = #f3eee4
  linen = #f3eee4
  shade = alpha(ink, 8%)
scale
  text.size = 16px..28px
  note.size = 13px
space
  gap = 24px
motion
  quick = 120ms
  fade = 120ms
  slow = 480ms`)
assert.ok(read.ok)
const order = orderOf(needs(read.value))
assert.ok(order.kind === 'ordered')
const settled = settle(read.value, order.names)
assert.ok(settled.ok)
const { values } = settled.value

const nearest = (one: Pick<Written, 'sort' | 'value' | 'pixels'>) => strays([{ property: 'p', at: 'h1', times: 1, ...one }], values)[0]!.nearest

test('a value is told to be the same as a name only when the name can take its place', () => {
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgb(0, 0, 0)' }), { names: ['ink'], same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(0, 0, 0, 0.08)' }), { names: ['shade'], same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(0, 0, 0, 0.3)' }), { names: ['ink'], share: 0.3, same: true })
  assert.deepEqual(nearest({ sort: 'size', value: '13px', pixels: 13 }), { names: ['note.size'], same: true })
  // The text is as large as this only on the narrowest screen.
  assert.deepEqual(nearest({ sort: 'size', value: '16px', pixels: 16 }), { names: ['note.size'], same: false })
  // A space is as wide as these letters are high.
  assert.deepEqual(nearest({ sort: 'size', value: '24px', pixels: 24 }), { names: ['text.size'], same: false })
  assert.equal(nearest({ sort: 'size', value: '1.5em' }), undefined)
  assert.deepEqual(nearest({ sort: 'time', value: '0.48s' }), { names: ['slow'], same: true })
})

test('names with the same value are all told, since only the author knows which one is meant', () => {
  assert.deepEqual(nearest({ sort: 'time', value: '0.12s' }), { names: ['quick', 'fade'], same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgb(243, 238, 228)' }), { names: ['paper', 'linen'], same: true })
})

test('the name of another colour is not told as the nearest', () => {
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgb(255, 255, 255)' }), { names: ['paper', 'linen'], same: false })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(255, 255, 255, 0.3)' }), { names: ['paper', 'linen'], share: 0.3, same: false })
  // Letters in this grey would be gone in the colour of the paper.
  assert.equal(nearest({ sort: 'colour', value: 'rgb(170, 170, 170)' }), undefined)
})

test('a name that is given its own value again, in a part that is shown as by night, is not told', () => {
  const night = (property: string, value: string): Written => ({ sort: 'colour', value, property, at: '.night', times: 1 }), ink = values.value.get('ink')?.light
  assert.ok(ink?.kind === 'colour')
  assert.deepEqual(strays([night('--ink', cssColour(ink.colour)), night('--paper', cssColour(ink.colour))], values.value).map(s => s.property), ['--paper'])
})

test('a page without a foundation has no names to use', () => {
  assert.deepEqual(strays([{ sort: 'colour', value: 'rgb(0, 0, 0)', property: 'color', at: 'h1', times: 1 }], new Map()), [])
})
