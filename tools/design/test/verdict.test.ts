import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFoundation } from '../src/foundation.ts'
import { inSteps } from '../src/promises.ts'
import { verdictOf } from '../src/verdict.ts'

const frame = { width: 390, height: 844, fixed: false, dark: false }
const promise = (line: string) => { const read = readFoundation(`foundation a\nkeep ${line}`); assert.ok(read.ok); return read.value.promises[0]! }
const verdict = (line: string, ...values: number[]) => { const p = promise(line); return verdictOf({ promise: p, readings: values.map(v => ({ frame, steps: inSteps(p, v) })) }).kind }

test('a promise is held one digit finer than it is written', () => {
  assert.equal(verdict('smallest >= 12px', 11.96), 'kept')
  assert.equal(verdict('smallest >= 12px', 11.9), 'broken')
  assert.equal(verdict('lead in 1.5..1.7', 1.496, 1.704), 'kept')
  assert.equal(verdict('lead in 1.5..1.7', 1.6, 1.72), 'broken')
})

test('a promise with nothing to measure is neither kept nor broken', () => {
  assert.equal(verdict('line in 30..42'), 'unmeasured')
})

test('a share of the picture is written in percent', () => {
  const read = readFoundation('foundation a\ncolour\n  ink = #000000\nkeep area(ink) <= 0.3')
  assert.ok(!read.ok && read.problems[0]!.why.includes('in %'))
})
