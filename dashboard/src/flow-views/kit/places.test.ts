import { describe, expect, it } from 'vitest'
import { keeper, NOW, working } from './scenes.test-fixture'
import { hold, needsQueueSpace, placesOf } from './places'
import { MUCH_BACKLOG } from '../scene'

it('uses a reported queue for emphasis and releases its space when the report disappears', () => {
  const almost = keeper('quiet', { backlog: MUCH_BACKLOG - 1 })
  expect(needsQueueSpace(working('busy'))).toBe(false)
  expect(needsQueueSpace(keeper('idle', { backlog: MUCH_BACKLOG }))).toBe(true)
  expect(needsQueueSpace(almost)).toBe(false)
  expect(needsQueueSpace(almost, true)).toBe(true)
  expect(needsQueueSpace({ ...almost, backlog: null }, true)).toBe(false)
  expect(needsQueueSpace(null)).toBe(false)
})

const five = (names: readonly string[]) => ['a', 'b', 'c', 'd', 'e'].map((name) => names.includes(name) ? working(name) : keeper(name))

describe('placesOf', () => {
  it('leaves everybody where they are when somebody ends a turn, and gives the place back later', () => {
    const first = placesOf(five(['a', 'b', 'c']), NOW, null)
    const soon = placesOf(five(['b', 'c']), NOW + 10, first)
    expect(soon.at).toEqual(first.at)
    const late = placesOf(five(['b', 'c']), NOW + 200, soon)
    expect(late.at.indexOf('b')).toBe(first.at.indexOf('b'))
    expect(late.at.indexOf('c')).toBe(first.at.indexOf('c'))
    expect(late.at).not.toContain('a')
  })

  it('counts the time from the end of the last work', () => {
    const first = placesOf(five(['a']), NOW, null)
    const rests = placesOf(five([]), NOW + 100, first), again = placesOf(five(['a']), NOW + 200, rests)
    expect(placesOf(five([]), NOW + 300, again).at).toContain('a')
  })

  it('gives who comes a free place and makes one when none is free', () => {
    const first = placesOf(five(['a', 'b']), NOW, null)
    const all = placesOf(five(['a', 'b', 'c', 'd', 'e']), NOW + 10, first)
    for (const name of ['a', 'b']) expect(all.at.indexOf(name)).toBe(first.at.indexOf(name))
    expect(all.at.filter((name) => name !== null).sort()).toEqual(['a', 'b', 'c', 'd', 'e'])
  })

  it('does not take work growing for a reason to move', () => {
    const first = placesOf([working('a', 9), working('b', 1)], NOW, null)
    expect(first.at.slice(0, 2)).toEqual(['a', 'b'])
    expect(placesOf([working('a', 0), working('b', 90)], NOW + 5, first).at).toEqual(first.at)
  })

  it('sorts again once most places are empty, but not while a hand holds something', () => {
    const many = Array.from({ length: 12 }, (_, i) => `k${i}`), left = many.slice(8).map((name) => working(name))
    const first = placesOf(many.map((name) => working(name)), NOW, null)
    const thin = placesOf(left, NOW + 300, placesOf(left, NOW + 100, first))
    expect(thin.at.length).toBe(first.at.length)
    expect(placesOf(left, NOW + 700, thin, { steady: true }).at).toEqual(thin.at)
    expect(placesOf(left, NOW + 700, thin).at.length).toBeLessThan(first.at.length)
  })
})

it('hold puts who comes nearest to the wish', () => {
  expect(hold(['a', null, 'b', null, null], ['a', 'b', 'c'], (name) => name === 'c' ? 4 : null)).toEqual(['a', null, 'b', null, 'c'])
})
