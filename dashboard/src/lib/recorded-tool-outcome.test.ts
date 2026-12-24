import { describe, expect, it } from 'vitest'
import { recordedToolOutcome } from './recorded-tool-outcome'

describe('recordedToolOutcome', () => {
  it('lets a present disposition decide, whatever the wire says', () => {
    expect(recordedToolOutcome({ disposition: 'completed', wire_outcome: 'error' })).toBe('succeeded')
    expect(recordedToolOutcome({ disposition: 'failed', wire_outcome: 'ok' })).toBe('failed')
    expect(recordedToolOutcome({ disposition: 'deferred', wire_outcome: 'ok' })).toBe('deferred')
    expect(recordedToolOutcome({ disposition: 'invented', wire_outcome: 'ok' })).toBe('malformed')
    expect(recordedToolOutcome({ disposition: null, wire_outcome: 'ok' })).toBe('malformed')
  })

  it('falls back to the wire outcome only when there is no disposition', () => {
    expect(recordedToolOutcome({ wire_outcome: 'ok' })).toBe('succeeded')
    expect(recordedToolOutcome({ wire_outcome: 'error' })).toBe('failed')
    expect(recordedToolOutcome({ wire_outcome: 'unknown' })).toBe('unsettled')
    expect(recordedToolOutcome({ wire_outcome: 'invented' })).toBe('malformed')
  })

  it('grants no outcome to a leftover boolean or to a row with neither field', () => {
    expect(recordedToolOutcome({ success: true })).toBe('unsettled')
    expect(recordedToolOutcome({ success: false })).toBe('unsettled')
    expect(recordedToolOutcome({})).toBe('unsettled')
  })
})
