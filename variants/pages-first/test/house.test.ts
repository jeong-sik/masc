// What every drawing promises, read from all the sizes of a draft together.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Measured } from '../src/eyes/checks.ts'
import { readFrame } from '../src/frames.ts'
import { house } from '../src/house.ts'

const SIZES = ['390', '768', '1440']

/** What is told of an element that runs this far past the edge at each size, and which sizes are named. */
const told = (...past: readonly number[]) => {
  const readings = house(past.map((by, i) => ({ frame: readFrame(SIZES[i]!)!, measured: [{ check: 'spill', value: [by, 1], say: 'past the edge', like: 'e1' } satisfies Measured] }))).flatMap(b => b.readings)
  return readings.map(({ value, say }) => ({ value, at: SIZES.filter(size => say.includes(size)) }))
}

test('a fault is told once, by the worst of it, with the sizes where it is one', () => {
  assert.deepEqual(told(0, 30, 0), [{ value: [30, 1], at: ['768'] }])
  assert.deepEqual(told(20, 0, 30), [{ value: [30, 1], at: ['390', '1440'] }])
  // Where it is at every size, none has to be named.
  assert.deepEqual(told(30, 20, 40), [{ value: [40, 1], at: [] }])
})

test('a fault on some of several pages says on which, unless its place says so', () => {
  const said = (at: (page: string) => string, past: Readonly<Record<string, number>>) => house(Object.entries(past).map(([frame, by]) => {
    const [page = '', size = ''] = frame.split(' '), place = at(page)
    return { frame: { ...readFrame(size)!, page }, measured: [{ check: 'spill', value: [by, 1], say: 'past the edge', at: place, like: place } satisfies Measured] }
  })).flatMap(b => b.readings.filter(({ value: [by] }) => by > 0).map(r => r.say))
  // A header stands on all of them, and what is on the page menu nowhere else.
  assert.deepEqual(said(() => 'e1', { 'home 390': 9, 'home 1440': 9, 'menu 390': 0, 'menu 1440': 0 }), ['home: past the edge'])
  assert.deepEqual(said(() => 'e1', { 'home 390': 9, 'home 1440': 0, 'menu 390': 9, 'menu 1440': 0 }), ['390: past the edge'])
  assert.deepEqual(said(page => `${page}:e1`, { 'home 390': 0, 'home 1440': 0, 'menu 390': 9, 'menu 1440': 9 }), ['past the edge'])
  assert.deepEqual(said(page => `${page}:e1`, { 'home 390': 0, 'home 1440': 0, 'menu 390': 9, 'menu 1440': 0 }), ['390: past the edge'])
})
