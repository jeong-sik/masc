import { describe, expect, it } from 'vitest'
import type { ApiError } from '../../core/transport'
import { scheduleCancelFailure } from './schedule-cancel-failure'

function response(withdrawal: unknown, scheduleId = 'schedule-one'): ApiError {
  return {
    kind: 'validation', status: 400, code: null, retryable: false, message: 'server refusal',
    body: {
      ok: false, message: 'server refusal',
      data: { status: 'error', schedule_id: scheduleId, error_kind: 'queued_wake_withdrawal_failed', withdrawal },
    },
  }
}

describe('schedule cancellation failure', () => {
  it('retains a legacy or incompatible refusal message', () => {
    const mismatch = response({ stage: 'discover', reason: 'withdrawal_failed', keeper_name: 'wrong' })
    const foreign = response({ stage: 'withdraw', reason: 'withdrawal_failed', keeper_name: 'wrong' }, 'schedule-two')
    expect(scheduleCancelFailure(mismatch, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure(foreign, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure({ ...mismatch, body: undefined }, 'schedule-one')).toBe('server refusal')
  })
})
