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
  it('names the directory in a discovery refusal without presenting it as a Keeper', () => {
    const error = response({ stage: 'discover', reason: 'invalid_keeper_directory', directory_entry: 'not a keeper' })
    expect(scheduleCancelFailure(error, 'schedule-one')).toContain('디렉터리 ‘not a keeper’')
  })

  it('explains the named queue at the stage that refused the cancellation', () => {
    const read = scheduleCancelFailure(response({ stage: 'inspect', reason: 'queue_unreadable', keeper_name: 'queue-reader' }), 'schedule-one')
    const verify = scheduleCancelFailure(response({ stage: 'verify', reason: 'queue_unreadable', keeper_name: 'queue-reader' }), 'schedule-one')
    const withdraw = scheduleCancelFailure(response({ stage: 'withdraw', reason: 'withdrawal_failed', keeper_name: 'queue-writer' }), 'schedule-one')
    expect(read).toContain('queue-reader')
    expect(verify).toContain('queue-reader')
    expect(withdraw).toContain('queue-writer')
    expect(new Set([read, verify, withdraw]).size).toBe(3)
    for (const s of [read, verify, withdraw]) {
      expect(s).not.toContain('server refusal')
    }
  })

  it('retains a legacy or incompatible refusal message', () => {
    const mismatch = response({ stage: 'discover', reason: 'withdrawal_failed', keeper_name: 'wrong' })
    const foreign = response({ stage: 'withdraw', reason: 'withdrawal_failed', keeper_name: 'wrong' }, 'schedule-two')
    expect(scheduleCancelFailure(mismatch, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure(foreign, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure({ ...mismatch, body: undefined }, 'schedule-one')).toBe('server refusal')
  })
})
