import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFoundation } from '../src/foundation.ts'
import { written } from '../src/share.ts'
import { verdictOf } from '../src/verdict.ts'

test('numbers are compared as they were counted, and nothing is rounded', () => {
  const reading = (parts: number, whole: number) => ({ value: [parts, whole] as const, say: '' })
  const kind = (bound: Parameters<typeof verdictOf>[0], ...readings: ReturnType<typeof reading>[]) => verdictOf(bound, readings).kind
  assert.equal(kind({ low: [45, 10] }, reading(4_500_000, 1_000_000)), 'kept')
  assert.equal(kind({ low: [45, 10] }, reading(4_499_999, 1_000_000)), 'broken')
  // One pixel of two billion, which a number with a point no longer tells apart from the bound.
  assert.equal(kind({ high: [5, 100] }, reading(107_374_182, 2_147_483_640)), 'kept')
  assert.equal(kind({ high: [5, 100] }, reading(107_374_183, 2_147_483_640)), 'broken')
  assert.equal(kind({ low: [30, 1], high: [42, 1] }), 'unmeasured')
})

test('a bound is taken as it is written', () => {
  assert.deepEqual([written(4.5), written(12), written(0.05), written(1.125)], [[45, 10], [12, 1], [5, 100], [1125, 1000]])
})

test('a share of the picture is written in percent', () => {
  const read = readFoundation('foundation a\ncolour\n  ink = #000000\nkeep area(ink) <= 0.3')
  assert.ok(!read.ok && read.problems[0]!.why.includes('in %'))
})
