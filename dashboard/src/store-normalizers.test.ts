import { describe, expect, it } from 'vitest'
import { parseStoredHandoff } from './store-normalizers'

describe('parseStoredHandoff', () => {
  it('distinguishes absent, readable, and unreadable handoffs', () => {
    expect(parseStoredHandoff(null)).toEqual({ kind: 'absent' })
    expect(parseStoredHandoff(undefined)).toEqual({ kind: 'absent' })
    expect(parseStoredHandoff('bad')).toEqual({ kind: 'unreadable' })
    expect(parseStoredHandoff({ summary: 42 })).toEqual({ kind: 'unreadable' })
    expect(parseStoredHandoff({ evidence_refs: [1] })).toEqual({ kind: 'unreadable' })
    expect(parseStoredHandoff({ summary: 'done', next_step: 'verify', evidence_refs: ['ref-1'] })).toEqual({
      kind: 'readable',
      context: {
        summary: 'done',
        reason: null,
        next_step: 'verify',
        failure_mode: null,
        evidence_refs: ['ref-1'],
        updated_at: null,
        updated_by: null,
      },
    })
  })
})
