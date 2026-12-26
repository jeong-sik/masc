import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Written } from '../src/eyes/styles.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { strays } from '../src/stray.ts'
import { settle } from '../src/values.ts'

const read = readFoundation(`foundation a
screen = 390px..1440px
colour
  ink = #000000
  shade = alpha(ink, 8%)
scale
  text.size = 16px..28px
  note.size = 13px
space
  gap = 24px
motion
  quick = 120ms`)
assert.ok(read.ok)
const order = orderOf(needs(read.value))
assert.ok(order.kind === 'ordered')
const values = settle(read.value, order.names)
assert.ok(values.ok)

const nearest = (one: Pick<Written, 'sort' | 'value' | 'pixels'>) => strays([{ property: 'p', at: 'h1', times: 1, ...one }], values.value)[0]!.nearest

test('a value is told to be the same as a name only when the name can take its place', () => {
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgb(0, 0, 0)' }), { name: 'ink', same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(0, 0, 0, 0.08)' }), { name: 'shade', same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(0, 0, 0, 0.3)' }), { name: 'ink', share: 0.3, same: true })
  assert.deepEqual(nearest({ sort: 'colour', value: 'rgba(255, 255, 255, 0.3)' }), { name: 'ink', share: 0.3, same: false })
  assert.deepEqual(nearest({ sort: 'size', value: '13px', pixels: 13 }), { name: 'note.size', same: true })
  // The text is as large as this only on the narrowest screen.
  assert.deepEqual(nearest({ sort: 'size', value: '16px', pixels: 16 }), { name: 'note.size', same: false })
  // A space is as wide as these letters are high.
  assert.deepEqual(nearest({ sort: 'size', value: '24px', pixels: 24 }), { name: 'text.size', same: false })
  assert.equal(nearest({ sort: 'size', value: '1.5em' }), undefined)
  assert.deepEqual(nearest({ sort: 'time', value: '0.12s' }), { name: 'quick', same: true })
})
