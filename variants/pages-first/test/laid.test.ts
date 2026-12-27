// What holds what in a drawing, read from facts that are written down here.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { laid } from '../src/difference/laid.ts'
import type { Remembered } from '../src/remember.ts'

/** A drawing of elements without a box, each with the mark of the one that it stands in. */
const drawing = (within: Readonly<Record<string, string>>): Remembered => ({
  frame: { width: 390, height: 844, fixed: false, dark: false }, among: [], width: 390, height: 844, long: 844, names: {}, nodes: [], lined: {}, many: { sizes: 0, weights: 0, faces: 0 }, prints: { columns: 13, tiles: '' }, built: { places: {}, parts: {} },
  worn: {
    rules: [], dresses: [{ style: {}, rules: [] }], text: '', shared: [],
    looks: Object.fromEntries(Object.entries(within).map(([mark, holder]) => [mark, { dress: 0, attributes: {}, bare: { tag: 'div', within: holder, words: '' } }])),
  },
})

test('the way to what holds an element ends, also where one holds what it stands in', () => {
  const { things, text: { holder } } = laid(drawing({}), drawing({ e1: 'e3', e2: 'e1', e3: 'e2', e4: 'e3' }), { to: new Map() })
  const ways = things.map(thing => {
    const way = [thing.mark]
    for (let t = holder(thing); t && way.length <= things.length; t = holder(t)) way.push(t.mark)
    return way.join(' in ')
  })
  assert.deepEqual(ways, ['e1 in e3 in e2', 'e2', 'e3 in e2', 'e4 in e3 in e2'])
})
