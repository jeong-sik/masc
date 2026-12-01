import { describe, expect, it } from 'vitest'

import { decodeAskAnswerRefusal, isRecordedAskAnswer } from './keeper-asks'

describe('Keeper Ask receipts', () => {
  it('requires confirmation of a recorded answer for the submitted Ask', () => {
    expect(isRecordedAskAnswer({ ask_id: 'a1', recorded: true }, 'a1')).toBe(true)
    expect(isRecordedAskAnswer({ ask_id: 'a2', recorded: true }, 'a1')).toBe(false)
    expect(isRecordedAskAnswer({ ask_id: 'a1', recorded: false }, 'a1')).toBe(false)
    expect(isRecordedAskAnswer({}, 'a1')).toBe(false)
  })

  it.each([
    [409, 'answered', true],
    [409, 'withdrawn', false],
    [500, 'recording_unconfirmed', true],
    [503, 'keeper_shutting_down', false],
  ])('reads HTTP %i explicit %s for the submitted Ask', (status, state, recorded) => {
    expect(decodeAskAnswerRefusal(status, { ask_id: 'a1', state, recorded }, 'a1')).toBe(state)
    expect(decodeAskAnswerRefusal(status, { ask_id: 'a2', state, recorded }, 'a1')).toBeNull()
  })

  it('does not decide what happened from a generic conflict or mismatched state', () => {
    expect(decodeAskAnswerRefusal(409, { error: 'conflict' }, 'a1')).toBeNull()
    expect(decodeAskAnswerRefusal(409, { ask_id: 'a1', state: 'withdrawn', recorded: true }, 'a1')).toBeNull()
    expect(decodeAskAnswerRefusal(500, { ask_id: 'a1', state: 'keeper_shutting_down', recorded: false }, 'a1')).toBeNull()
  })
})
