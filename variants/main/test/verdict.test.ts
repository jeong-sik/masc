import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFoundation } from '../src/foundation.ts'
import { inParts, onItsSide, written } from '../src/share.ts'
import { verdictOf } from '../src/verdict.ts'
import { drawing, start } from './program.ts'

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

test('a number that was reckoned does not become the bound that it stays below', () => {
  assert.deepEqual(inParts(4.4999997, 1_000_000), [4_499_999, 1_000_000])
  // 1.15 * 100 is not 115 in floating point.
  assert.deepEqual(inParts(1.15, 100), [115, 100])
})

test('a number that was measured stays on its side of the bounds that an author wrote', () => {
  const kind = (value: number, low: number, high: number) =>
    verdictOf({ ...(Number.isFinite(low) ? { low: written(low) } : {}), ...(Number.isFinite(high) ? { high: written(high) } : {}) }, [{ value: onItsSide(value, 100, low, high), say: '' }]).kind
  for (const [value, low, high] of [[12.0004, -Infinity, 12.0004], [12.0004, 12.0004, 12.0004], [12.0004, 12.0003, 12.0005], [1.15, 1.15, 1.15], [0, 0, 0]] as const) assert.equal(kind(value, low, high), 'kept', `${value} in ${low}..${high}`)
  for (const [value, low, high] of [[12.0004, -Infinity, 12], [12.0004, 12, 12], [12.0004, 12.0005, Infinity], [4.4999997, 4.5, Infinity]] as const) assert.equal(kind(value, low, high), 'broken', `${value} in ${low}..${high}`)
})

test('a promise about a size that the browser gives is not kept by a hair too much', drawing, async t => {
  const { told, hello, draft } = await start(t)
  await hello()
  const page = await draft('<style>p{height:60px;border-radius:12.0004px;background:#eee}</style><p>글</p>')
  const kind = async (promise: string) => {
    const foundation = await told({ ask: 'read', text: `foundation a\nkeep ${promise}` })
    const { bounds } = await told({ ask: 'draw', draft: { ...page, foundation }, frames: ['390'], brief: '' }), bound = bounds.find(b => b.text === promise)!
    return verdictOf(bound, bound.readings).kind
  }
  assert.deepEqual([await kind('radius <= 12px'), await kind('radius = 12px'), await kind('radius <= 12.0004px'), await kind('radius = 12.0004px')], ['broken', 'broken', 'kept', 'kept'])
})

test('a bound is taken as it is written, or refused where it could not be compared', () => {
  assert.deepEqual([written(4.5), written(12), written(0.05), written(1.125), written(0.0000001)], [[45, 10], [12, 1], [5, 100], [1125, 1000], [1, 10_000_000]])
  for (const [bound, taken] of [['0.0000001%', true], ['0.00000001%', false], ['3000000000%', false]] as const) assert.equal(readFoundation(`foundation a\nkeep area(ink) <= ${bound}`).ok, taken, bound)
})

test('a share of the picture is written in percent', () => {
  const read = readFoundation('foundation a\ncolour\n  ink = #000000\nkeep area(ink) <= 0.3')
  assert.ok(!read.ok && read.problems[0]!.why.includes('in %'))
})
