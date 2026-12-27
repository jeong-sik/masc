// What is named as lying over a text, read from places that are written down here.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Hex } from '../src/colour.ts'
import type { Placed } from '../src/eyes/nodes.ts'
import { thingOver } from '../src/eyes/whose.ts'

const thing = (mark: string, within: string | undefined, fill?: Hex): Placed => ({
  mark, tag: 'div', within, x: 0, y: 0, w: 100, h: 100, words: '', reads: '', rows: 0, size: 16, weight: 400, family: 'Any',
  ink: '#000000', outlined: undefined, fill, behind: undefined, shows: undefined,
})

test('what lies over a text is named, and not what holds it, also where two elements hold each other', () => {
  const RED = '#b3261e', over = { at: [5, 5], colour: RED, inked: false } as const, named = (...nodes: readonly Placed[]) => thingOver({ at: 'e1', by: 'e1', over }, { nodes, lines: [] })
  assert.equal(named(thing('e1', 'e2'), thing('e2', 'e1', RED), thing('e3', undefined, RED)), 'e3')
  assert.equal(named(thing('e1', 'e2'), thing('e2', 'e1', RED)), 'something')
})
