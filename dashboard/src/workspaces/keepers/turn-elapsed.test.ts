import { describe, expect, it } from 'vitest'
import { observedValue, type Observed } from '../../core/resource-cache'
import { keeperTurnsObservation } from './turn-elapsed'

describe('keeperTurnsObservation', () => {
  it('keeps counting while a read waits for the next one, so the time does not jump back to the last read', () => {
    expect(keeperTurnsObservation(observedValue({}, 1_000, true))).toEqual({ observedAt: 1_000, live: true })
    expect(keeperTurnsObservation(observedValue({}, 1_000, false))).toEqual({ observedAt: 1_000, live: true })
  })

  it('stops the time at the last read once a refresh has failed', () => {
    const kept: Observed<unknown> = { kind: 'value', data: {}, stale: true, updatedAt: 1_000, refreshError: { kind: 'network', status: null, code: null, message: 'down', retryable: true } }
    expect(keeperTurnsObservation(kept)).toEqual({ observedAt: 1_000, live: false })
  })

  it('has no time to show without a value', () => {
    expect(keeperTurnsObservation({ kind: 'loading' })).toBeNull()
  })
})
