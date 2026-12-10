import { describe, expect, it } from 'vitest'
import { observedValue } from '../../core/resource-cache'
import { keeperTurnsObservation } from './turn-elapsed'

describe('keeperTurnsObservation', () => {
  it('counts on from the last read while a re-read is pending, so the time does not jump back', () => {
    expect(keeperTurnsObservation(observedValue({}, 1_000, true))).toEqual({ observedAt: 1_000 })
    expect(keeperTurnsObservation(observedValue({}, 1_000, false))).toEqual({ observedAt: 1_000 })
  })

  it('has no time to show without a value', () => {
    expect(keeperTurnsObservation({ kind: 'loading' })).toBeNull()
  })
})
