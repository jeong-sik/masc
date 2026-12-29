import assert from 'node:assert/strict'
import { test } from 'node:test'
import { cross, write } from '../src/cross.ts'
import { type Foundation, needs, readFoundation } from '../src/foundation.ts'
import { settle } from '../src/values.ts'
import { orderOf } from '../src/order.ts'

const read = (source: string): Foundation => { const f = readFoundation(source); assert.ok(f.ok, JSON.stringify(f)); return f.value }
const valuesOf = (foundation: Foundation) => {
  const order = orderOf(needs(foundation))
  assert.ok(order.kind === 'ordered', JSON.stringify(order))
  const settled = settle(foundation, order.names)
  assert.ok(settled.ok, JSON.stringify(settled))
  return settled.value.values
}

const clay = read(`foundation clay
colour
  paper = #ffffff
  ink = #101010
  seal = #aa2200
scale
  text.size = 16px
  title.size = text.size * 3
space
  gap = text.size * 2
keep contrast(ink, paper) >= 7
keep sizes <= 5`)

const night = read(`foundation night
colour
  char = #201008
  ember = #ff9920
  paper = mix(char, ember, 5%)  because 불빛이 조금 묻은 숯
  ink = #f4eee0
scale
  step = 4px
  text.size = step * 5
keep contrast(ink, paper) >= 9
keep sizes <= 3`)

test('a facet is taken whole, with the names its lines are made of, and the design keeps its own promises', () => {
  const { foundation: both, stays } = cross('both', clay, [{ facet: 'colour', from: night }]), values = valuesOf(both)
  assert.deepEqual(both.definitions.filter(d => d.facet === 'colour').map(d => d.name).sort(), ['char', 'ember', 'ink', 'paper', 'seal'])
  assert.deepEqual(values.get('text.size')!.light, { kind: 'number', unit: 'px', narrow: 16, wide: 16 })
  // The seal is a colour of its own, so nothing tells it to change.
  assert.deepEqual(stays, ['seal', 'text.size', 'title.size', 'gap'])
  assert.deepEqual(both.promises.map(p => p.text).sort(), ['contrast(ink, paper) >= 7', 'sizes <= 5'])
})

test('what is not taken follows what is: a gap made from the text size follows the new text size', () => {
  const { foundation, stays } = cross('both', clay, [{ facet: 'scale', from: night }]), values = valuesOf(foundation)
  assert.deepEqual(stays, ['paper', 'ink', 'seal'])
  assert.deepEqual(values.get('gap')!.light, { kind: 'number', unit: 'px', narrow: 40, wide: 40 })
  assert.deepEqual(values.get('title.size')!.light, { kind: 'number', unit: 'px', narrow: 60, wide: 60 })
})

test('names that need each other are crossed like any others, and the order of the names tells of them', () => {
  const { foundation, stays } = cross('both', read('foundation knot\nscale\n  one = two\n  two = one\nspace\n  gap = 8px'), [{ facet: 'colour', from: night }])
  assert.deepEqual([stays, orderOf(needs(foundation)).kind], [['one', 'two', 'gap'], 'circle'])
})

test('a foundation that was written out reads back as the same decisions', () => {
  const both = cross('both', clay, [{ facet: 'colour', from: night }]).foundation, again = read(write(both))
  const plain = (f: Foundation) => ({
    definitions: f.definitions.map(({ name, facet, text, because }) => ({ name, facet, text, because })).sort((a, b) => a.name.localeCompare(b.name)),
    promises: f.promises.map(({ text, because }) => ({ text, because })),
  })
  assert.deepEqual(plain(again), plain(both))
  assert.deepEqual([...valuesOf(again)].sort(), [...valuesOf(both)].sort())
})
