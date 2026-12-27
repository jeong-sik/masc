import { describe, expect, it } from 'vitest'
import { parseFlowTints, tintFlows } from './flow-tints'
import { FLOW_TINTS } from '../../../flow-views/scene'

const NONE = new Map<string, number>()
const ids = (count: number, prefix = 'f') => Array.from({ length: count }, (_, i) => `${prefix}${i}`)

describe('tintFlows', () => {
  it('keeps each colour while flows come and go, and gives a free one to the next flow', () => {
    const three = tintFlows(NONE, ['a', 'b', 'c'])
    expect([...three.values()]).toEqual([0, 1, 2])
    const without = tintFlows(three, ['c', 'a'])
    expect(without).toEqual(new Map([['a', 0], ['c', 2]]))
    expect(tintFlows(without, ['new', 'c', 'a']).get('new')).toBe(1)
  })

  it('answers the same map for the same flows in any order', () => {
    const tints = tintFlows(NONE, ['a', 'b'])
    expect(tintFlows(tints, ['b', 'a'])).toBe(tints)
  })

  it('shares the colours evenly once all are taken, a colour given back first', () => {
    const many = tintFlows(NONE, ids(FLOW_TINTS * 2 + 3))
    const uses = Array.from({ length: FLOW_TINTS }, (_, tint) => [...many.values()].filter((one) => one === tint).length)
    expect(Math.max(...uses) - Math.min(...uses)).toBe(1)

    const full = tintFlows(NONE, ids(FLOW_TINTS))
    const swapped = [...ids(FLOW_TINTS).filter((id) => id !== 'f5'), 'x', 'y']
    expect(tintFlows(full, swapped).get('x')).toBe(5)
    expect(tintFlows(full, swapped).get('y')).toBe(0)
  })
})

describe('parseFlowTints', () => {
  it('drops what names no colour', () => {
    expect(parseFlowTints(JSON.stringify({ a: 3, b: FLOW_TINTS, c: -1, d: 1.5, e: '2' }))).toEqual(new Map([['a', 3]]))
    expect(parseFlowTints('[1,2]').size).toBe(0)
  })
})
