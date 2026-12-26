import assert from 'node:assert/strict'
import { type Foundation, needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { settle, type Values } from '../src/values.ts'

/** A foundation with all that it comes to. */
export function decided(source: string): { readonly read: Foundation; readonly values: Values } {
  const read = readFoundation(source)
  assert.ok(read.ok, JSON.stringify(read))
  const order = orderOf(needs(read.value))
  assert.ok(order.kind === 'ordered')
  const values = settle(read.value, order.names)
  assert.ok(values.ok, JSON.stringify(values))
  return { read: read.value, values: values.value }
}
