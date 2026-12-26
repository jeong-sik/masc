import { expect, it } from 'vitest'
import { FLOW_TINTS } from '../scene'
import type { Oklch } from '../kit/colour'
import { tintOf } from './tints'

const all = Array.from({ length: FLOW_TINTS }, (_, i) => tintOf(i))
const distance = ([l, c, h]: Oklch, [m, d, k]: Oklch) => {
  const a = h * Math.PI / 180, b = k * Math.PI / 180
  return Math.hypot(l - m, c * Math.cos(a) - d * Math.cos(b), c * Math.sin(a) - d * Math.sin(b))
}

it('tells any two flows apart by their glass and by their light', () => {
  for (const [i, one] of all.entries()) for (const other of all.slice(0, i)) {
    expect(distance(one.light, other.light)).toBeGreaterThan(0.1)
    expect(distance(one.glass, other.glass)).toBeGreaterThan(0.1)
  }
})

it('refuses a tint that no scene can name', () => { expect(() => tintOf(FLOW_TINTS)).toThrow(RangeError) })
