import { describe, expect, it } from 'vitest'
import { observedLoading, observedValue, type Observed } from '../../core'
import { shownTurns } from './use-running-turns'

const failed: Observed<never> = {
  kind: 'failed',
  error: { kind: 'network', status: null, code: 'offline', message: 'listing read failed', retryable: true },
  retryable: true,
}

describe('the turns read the now tab shows', () => {
  it('shows a failed listing read instead of turns held back as loading', () => {
    expect(shownTurns(failed, observedLoading())).toBe(failed)
  })

  it('shows the turns whenever they are read, and their own state otherwise', () => {
    const turns = observedValue(new Map([['alpha', 1]]))
    expect(shownTurns(failed, turns)).toBe(turns)
    expect(shownTurns(observedValue({}), turns)).toBe(turns)
    const loading = observedLoading<Map<string, number>>()
    expect(shownTurns(observedLoading(), loading)).toBe(loading)
  })
})
