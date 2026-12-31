import assert from 'node:assert/strict'
import type { Decided } from '../src/carry/decided.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { settle } from '../src/values.ts'

/** A foundation with all that it comes to. */
export function decided(source: string): Decided {
  const read = readFoundation(source)
  assert.ok(read.ok, JSON.stringify(read))
  const order = orderOf(needs(read.value))
  assert.ok(order.kind === 'ordered')
  const settled = settle(read.value, order.names)
  assert.ok(settled.ok, JSON.stringify(settled))
  assert.deepEqual(settled.value.read.unmeasurable, [])
  return settled.value
}
