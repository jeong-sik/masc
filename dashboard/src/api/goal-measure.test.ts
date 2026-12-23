import { describe, expect, it } from 'vitest'
import { goalMeasureText } from './goal-measure'
import { countMeasure, doneWhenMeasure } from './fixtures/goal-criterion'

describe('Goal measure reader', () => {
  it('writes a target whole, not rounded to six digits', () => {
    expect(goalMeasureText({ kind: 'quantity', unit: 'bytes', direction: 'at_most', target: 1048576 })).toBe('≤ 1048576 bytes')
    expect(goalMeasureText({ kind: 'quantity', unit: 'ratio', direction: 'at_least', target: 0.1234567 })).toBe('≥ 0.1234567 ratio')
    expect(goalMeasureText(countMeasure)).toBe('3 services')
    expect(goalMeasureText(doneWhenMeasure)).toBe('the fixture ships')
  })
})
