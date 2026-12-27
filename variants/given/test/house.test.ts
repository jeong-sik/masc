// What every drawing promises, read from all the sizes of a draft together.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Measured } from '../src/eyes/checks.ts'
import { readFrame } from '../src/frames.ts'
import { house } from '../src/house.ts'

const SIZES = ['390', '768', '1440']

/** What is told of an element that runs this far past the edge at each size, and which sizes are named. */
const told = (...past: readonly number[]) => {
  const readings = house(past.map((by, i) => ({ frame: readFrame(SIZES[i]!)!, nodes: [], measured: [{ check: 'spill', value: [by, 1], say: 'past the edge', like: 'e1' } satisfies Measured] }))).flatMap(b => b.readings)
  return readings.map(({ value, say }) => ({ value, at: SIZES.filter(size => say.includes(size)) }))
}

test('a fault is told once, by the worst of it, with the sizes where it is one', () => {
  assert.deepEqual(told(0, 30, 0), [{ value: [30, 1], at: ['768'] }])
  assert.deepEqual(told(20, 0, 30), [{ value: [30, 1], at: ['390', '1440'] }])
  // Where it is at every size, none has to be named.
  assert.deepEqual(told(30, 20, 40), [{ value: [40, 1], at: [] }])
})

test('a fault says where its element lies, at the sizes where it is one', () => {
  // The words of e2 are pale at 390 and at 1440, where they stand elsewhere. Those of e3 are so on purpose, and those of e4 have no place.
  const pale = (at: string, contrast: number, meant?: string): Measured => ({ check: 'contrast', value: [contrast, 1], say: `${at} is pale`, at, ...(meant === undefined ? {} : { meant }) })
  const seen = [[390, 3], [768, 7], [1440, 2]].map(([width = 0, contrast = 0]) => ({
    frame: readFrame(String(width))!, nodes: ['e2', 'e3'].map((mark, i) => ({ mark, x: width / 10, y: 100 * i, w: 50, h: 20 })),
    measured: [pale('e2', contrast), pale('e3', 2, 'a watermark'), pale('e4', 2)],
  }))
  const readings = house(seen).find(b => b.check === 'contrast')!.readings, spotsOf = (mark: string) => readings.find(r => r.say.includes(mark))!.spots
  assert.deepEqual(spotsOf('e2'), [{ frame: '390', x: 39, y: 0, width: 50, height: 20 }, { frame: '1440', x: 144, y: 0, width: 50, height: 20 }])
  assert.deepEqual([spotsOf('e3'), spotsOf('e4')], [undefined, undefined])
})
