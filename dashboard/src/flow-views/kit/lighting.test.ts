import { expect, it } from 'vitest'
import type { Pull } from './hand'
import { lightingOf } from './lighting'
import { flow, keeper, NOW, scene } from './scenes.test-fixture'

const ask = (id: string, of: string) => ({ id, keeper: of, askedAt: NOW, text: 'yes or no?', questionCount: 1, canAnswer: true })
const of = scene([keeper('a'), keeper('b'), keeper('c')], [flow('x', 0, [['a', 5], ['b', 5]]), flow('y', 1, [['c', 5]])], { asks: [ask('q', 'a'), ask('r', 'a')] })
const pull = (more: Partial<Pull>): Pull => ({ grip: { kind: 'flow', id: 'x' }, takes: new Set(['c']), over: null, refusal: null, x: 0, y: 0, ...more })

it('lights everything while nothing is pointed at', () => {
  const light = lightingOf(of, null, null)
  expect([light.whole, light.flow('y'), light.keeper('c')]).toEqual([true, true, true])
})

it('a flow lights itself and those it reaches', () => {
  const light = lightingOf(of, { kind: 'flow', id: 'x' }, null)
  expect([light.flow('x'), light.flow('y'), light.keeper('b'), light.keeper('c')]).toEqual([true, false, true, false])
})

it('a Keeper lights the lines that end at it, and not the others of the same flow', () => {
  const light = lightingOf(of, { kind: 'keeper', id: 'a' }, null)
  expect([light.line('x', ['a']), light.line('x', ['b']), light.line('y', ['c'])]).toEqual([true, false, false])
})

it('a Keeper lights the line that is being laid to it', () => {
  const light = lightingOf({ ...of, laying: [{ flow: 'y', keeper: 'a' }] }, { kind: 'keeper', id: 'a' }, null)
  expect([light.flow('y'), light.line('y', ['a']), light.line('y', ['c'])]).toEqual([true, true, false])
})

it('a question lights its Keeper and leaves the other questions dark', () => {
  const light = lightingOf(of, { kind: 'ask', id: 'q' }, null), [q, r] = of.asks ?? []
  expect([light.keeper('a'), light.keeper('b'), q && light.ask(q), r && light.ask(r)]).toEqual([true, false, true, false])
})

it('a line in the hand lights who can take it, and names the one it would lead to only when that one can', () => {
  expect(lightingOf(of, null, pull({ over: 'c' })).near).toBe('c')
  const light = lightingOf(of, null, pull({ over: 'a', refusal: 'no' }))
  expect([light.near, light.keeper('a'), light.keeper('c')]).toEqual([null, false, true])
})
