import { describe, expect, it } from 'vitest'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import lookup from '../../api/fixtures/scheduled-automation-lookup-found.json'
import {
  decodeScheduleFailures, runStatus, schedulePagePath,
  scheduleRepeatLabel, type ScheduleLabel, type ScheduleRepeat, type ScheduleRun,
} from './schedule-observation'
import { parseQueueStatus, parseReactionStatus } from './schedule-status'

describe('scheduleRepeatLabel', () => {
  const label = (repeat: ScheduleRepeat | null, recurrence: string | null = 'server words') =>
    scheduleRepeatLabel({ repeat, recurrence })

  it('reads an interval in its largest whole unit and a daily time without zero seconds', () => {
    expect([60, 1800, 7200, 86_400, 90].map((seconds) => label({ kind: 'interval', seconds })))
      .toEqual(['1분마다', '30분마다', '2시간마다', '1일마다', '90초마다'])
    expect(label({ kind: 'daily', hour: 9, minute: 5, second: 0, zone: '+13:45' })).toBe('매일 09:05 +13:45')
    expect(label({ kind: 'daily', hour: 21, minute: 30, second: 15, zone: '+13:45' })).toBe('매일 21:30:15 +13:45')
  })

  it('says nothing for a one-shot and keeps the server words for a rule it could not read', () => {
    expect(label({ kind: 'one_shot' })).toBeNull()
    expect(label(null)).toBe('server words')
    expect(label(null, null)).toBe('반복 규칙 미확인')
  })
})

describe('schedule observations', () => {
  it('projects the newest failed dispatch with its schedule id and error sentence', () => {
    const failed = {
      schedule_id: 'operator-quiz-0830',
      schedule_instance_id: 'quiz-instance',
      status: 'scheduled',
      payload_summary: 'Operator quiz',
      payload_target: 'lane:operator-quiz',
      last_wake: {
        attempt_id: lookup.request.last_wake.attempt_id,
        status: 'failed',
        settlement_kind: 'retryable_failure',
        error: 'lane_act declaration_missing',
        finished_at_iso: '2026-12-03T08:30:00Z',
      },
      keeper_reaction_evidence: null,
    }
    const envelope = { schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true }
    for (const bad of [
      { status: 'cancelled' }, { status: 'future' }, { last_wake: {} },
      { last_wake: { status: 'succeeded' } }, { last_wake: { status: 'unexpected' } },
      { last_wake: { ...failed.last_wake, settlement_kind: 'cancelled_schedule' } },
      { last_wake: { ...failed.last_wake, settlement_kind: 'orphaned_attempt' } },
    ]) {
      const invalid = { ...failed, schedule_id: 'invalid', ...bad }
      expect(() => decodeScheduleFailures({ ...envelope, requests: [failed, invalid] })).toThrow()
    }
    expect(decodeScheduleFailures({ ...envelope, requests: [{ ...failed, last_wake: { status: 'failed' } }] }))
      .toMatchObject([{ attemptId: null, failedAt: null, failureLabel: { ko: '전달 실패', en: 'Delivery failed' }, error: null }])
    expect(decodeScheduleFailures({ ...envelope, requests: [failed] })).toEqual([{
      scheduleId: 'operator-quiz-0830',
      scheduleInstanceId: 'quiz-instance',
      attemptId: lookup.request.last_wake.attempt_id,
      summary: 'Operator quiz',
      target: 'lane:operator-quiz',
      error: 'lane_act declaration_missing',
      failedAt: '2026-12-03T08:30:00.000Z',
      failureLabel: { ko: '전달 실패', en: 'Delivery failed' },
    }])
    const [interrupted] = decodeScheduleFailures({ ...envelope, requests: [{
      ...failed, last_wake: { status: 'running', settlement_kind: 'process_interrupted' },
    }] })
    expect(interrupted).toMatchObject({ error: null, failureLabel: { ko: '전달 중단', en: 'Delivery interrupted' } })
    const [afterDelivery] = decodeScheduleFailures({ ...envelope, requests: [{
      ...failed,
      last_wake: { status: 'succeeded', finished_at: 1200 },
      keeper_reaction_evidence: {
        projection_status: 'matched_consumed_ack', turn_finished_disposition: 'failed', turn_finished_recorded_at: 1235,
      },
    }] })
    expect(afterDelivery).toMatchObject({
      error: null, failedAt: new Date(1_235_000).toISOString(),
      failureLabel: { ko: 'Keeper 턴 실패', en: 'Keeper turn failed' },
    })
    expect(() => decodeScheduleFailures({ ...envelope, requests: [{ ...failed, schedule_instance_id: null }] })).toThrow()
    expect(() => decodeScheduleFailures({ status: 'error', requests: [] })).toThrow('예약 원장을 읽지 못했습니다.')
  })

  it('distinguishes a complete empty Inbox from a page, an unreadable store or an incomplete row', () => {
    const empty = { schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true, requests: [] }
    expect(decodeScheduleFailures(empty)).toEqual([])
    expect(() => decodeScheduleFailures({ ...empty, schema: 'masc.dashboard.scheduled_automation.v1' })).toThrow()
    expect(() => decodeScheduleFailures({ ...empty, next_cursor: 'more' })).toThrow()
    expect(() => decodeScheduleFailures({ ...empty, truncated: true })).toThrow()
    expect(() => decodeScheduleFailures({ ...empty, schedule_store_read_error: 'read failed' })).toThrow('read failed')
    expect(() => decodeScheduleFailures({ ...empty, requests: [{ schedule_id: 'lost' }] })).toThrow()
    expect(() => decodeScheduleFailures({
      status: 'unknown', schedule_store_known: false, schedule_store_read_error: 'ledger unavailable',
    })).toThrow('ledger unavailable')
  })

  it('keeps the Keeper selector bound to its opaque page cursor', () => {
    const path = new URL(schedulePagePath(false, 'release-reporter', 'next+/='), 'https://example.test')
    expect(Object.fromEntries(path.searchParams)).toEqual({
      active_only: 'false', payload_target: 'keeper:release-reporter', cursor: 'next+/=',
    })
  })
})

describe('schedule run status labels', () => {
  const SUCCESS_LABEL = '전달 성공 · 턴 확인 전'
  const baseRun: ScheduleRun = {
    attemptId: lookup.request.last_wake.attempt_id,
    status: 'succeeded',
    settlement: null,
    dueAt: '1970-01-01T00:03:20.000Z',
    dispatchStartedAt: '1970-01-01T00:03:22.000Z',
    dispatchFinishedAt: '1970-01-01T00:03:23.000Z',
    receipt: null,
    reaction: null,
    error: null,
  }

  function reactionWith(rawStatus: unknown): NonNullable<ScheduleRun['reaction']> {
    return {
      status: parseReactionStatus(rawStatus),
      turnStartedAt: null,
      turnFinishedAt: null,
      ackAt: null,
      cancelledAt: null,
      outcome: null,
      reason: null,
    }
  }

  // A succeeded wake whose evidence carries the given projection statuses.
  function labelFor(reaction: string | null, queue: string | null): ScheduleLabel {
    const run: ScheduleRun = {
      ...baseRun,
      reaction: reaction === null ? null : reactionWith(reaction),
    }
    return runStatus(run, queue === null ? null : parseQueueStatus(queue))
  }

  it('keeps the same evidence, tone and unknown values when the language changes', () => {
    const previous = userPrefs.peek().language
    const dispose = initUserPrefs()
    try {
      updateUserPrefs({ language: 'en' })
      expect(labelFor('read_error', 'matched_terminal_completed')).toEqual(['Queue item processed', 'ok'])
      expect(labelFor('matched_turn_started', 'read_error')).toEqual(['Turn started', 'info'])
      expect(labelFor('read_error', 'not_found')).toEqual(['Could not read the reaction record', 'warn'])
      expect(labelFor(null, 'future_queue_value')).toEqual(['Unknown queue status · future_queue_value', 'warn'])
      expect(labelFor('not_found', 'not_found')).toEqual(['Delivered · turn unconfirmed', 'info'])

      updateUserPrefs({ language: 'ko' })
      expect(labelFor('read_error', 'matched_terminal_completed')).toEqual(['대기열 처리 확인', 'ok'])
      expect(labelFor(null, 'future_queue_value')).toEqual(['알 수 없는 대기열 상태 · future_queue_value', 'warn'])
    } finally {
      updateUserPrefs({ language: previous })
      dispose()
    }
  })

  it('gives each reaction problem its own label instead of the success label', () => {
    const expected: ReadonlyArray<readonly [string, ScheduleLabel]> = [
      ['quarantined', ['반응 기록 해석 실패', 'warn']],
      ['read_error', ['반응 기록 조회 실패', 'warn']],
      ['missing_stimulus_id', ['반응 추적 불가 · ID 없음', 'warn']],
      ['invalid_stimulus_id', ['반응 추적 불가 · ID 오류', 'warn']],
      ['unrecognized_receipt', ['전달 영수증 해석 실패', 'warn']],
    ]
    for (const [status, label] of expected) {
      expect.soft(labelFor(status, null), status).toEqual(label)
      expect.soft(labelFor(status, 'not_found'), status).toEqual(label)
      expect.soft(labelFor(status, 'read_error'), status).toEqual(label)
    }
  })

  it('shows results from either axis before problems', () => {
    // A receipt older than stimulus_id: the server writes these two together.
    expect(labelFor('missing_stimulus_id', 'unrecognized_receipt')).toEqual(labelFor('missing_stimulus_id', null))
    expect(labelFor('missing_stimulus_id', 'unrecognized_receipt')[1]).toBe('warn')
    expect(labelFor('read_error', 'matched_terminal_completed')).toEqual(labelFor(null, 'matched_terminal_completed'))
    expect(labelFor('read_error', 'matched_terminal_completed')[1]).toBe('ok')
    expect(labelFor('quarantined', 'matched_pending')).toEqual(labelFor(null, 'matched_pending'))
    expect(labelFor('conflicting_terminal_evidence', 'matched_pending')).toEqual(labelFor('conflicting_terminal_evidence', null))
    expect(labelFor('quarantined', null)).not.toEqual(labelFor(null, 'matched_pending'))
    expect(labelFor('conflicting_terminal_evidence', null)).not.toEqual(labelFor(null, 'matched_pending'))
  })

  it('keeps reaction tones distinct and falls through on matched_stimulus and not_found', () => {
    const turnStarted = labelFor('matched_turn_started', null)
    const cancelled = labelFor('matched_terminal_cancelled', null)
    const consumedAck = labelFor('matched_consumed_ack', null)
    expect(turnStarted[1]).toBe('info')
    expect(turnStarted[0]).not.toBe(SUCCESS_LABEL)
    expect(cancelled[1]).toBe('idle')
    expect(cancelled[0]).not.toBe(SUCCESS_LABEL)
    expect(consumedAck[1]).toBe('info')
    expect(consumedAck[0]).not.toBe(SUCCESS_LABEL)
    expect(labelFor('matched_stimulus', null)).toEqual([SUCCESS_LABEL, 'info'])
    expect(labelFor('not_found', null)).toEqual([SUCCESS_LABEL, 'info'])
    expect(labelFor('matched_stimulus', 'matched_pending')).toEqual(labelFor(null, 'matched_pending'))
    expect(labelFor('not_found', 'evidence_invalid')).toEqual(labelFor(null, 'evidence_invalid'))
  })

  it('gives each queue value its semantic tone when there is no reaction', () => {
    const expected: ReadonlyArray<readonly [string, string]> = [
      ['matched_pending', 'warn'],
      ['matched_terminal_completed', 'ok'],
      ['matched_terminal_cancelled', 'idle'],
      ['withdrawn_at_cancel', 'idle'],
      ['retained_terminal_wake', 'idle'],
      ['terminal_projection_pending', 'info'],
      ['transfer_projection_pending', 'info'],
      ['evidence_invalid', 'warn'],
      ['read_error', 'warn'],
      ['unrecognized_receipt', 'warn'],
      ['not_found', 'info'],
    ]
    for (const [status, tone] of expected) {
      const [label, gotTone] = labelFor(null, status)
      expect.soft(label.length, status).toBeGreaterThan(0)
      expect.soft(gotTone, status).toBe(tone)
      if (status === 'not_found') {
        expect.soft(label, status).toBe(SUCCESS_LABEL)
      } else {
        expect.soft(label, status).not.toBe(SUCCESS_LABEL)
      }
    }
    expect(labelFor(null, null)).toEqual([SUCCESS_LABEL, 'info'])
  })

  it('shows the raw text of a spelling it does not know on each axis', () => {
    expect(labelFor('future_reaction_value', null)[0]).toContain('future_reaction_value')
    expect(labelFor('future_reaction_value', null)[1]).toBe('warn')
    expect(labelFor('future_reaction_value', 'not_found')[0]).toContain('future_reaction_value')
    expect(labelFor('future_reaction_value', 'matched_pending')[1]).toBe('warn')
    expect(labelFor(null, 'future_queue_value')[0]).toContain('future_queue_value')
    expect(labelFor(null, 'future_queue_value')[1]).toBe('warn')
  })

  it('says the status text is missing when the evidence object has none', () => {
    const noReactionText: ScheduleRun = { ...baseRun, reaction: reactionWith(undefined) }
    expect(noReactionText.reaction?.status).toEqual({ kind: 'unknown', raw: null })
    expect(runStatus(noReactionText, null))
      .toEqual(['알 수 없는 반응 상태 · 값 없음', 'warn'])
    const emptyQueueStatus = parseQueueStatus('')
    expect(emptyQueueStatus).toEqual({ kind: 'unknown', raw: null })
    expect(runStatus(baseRun, emptyQueueStatus))
      .toEqual(['알 수 없는 대기열 상태 · 값 없음', 'warn'])
  })

  it('puts a failed dispatch before the evidence axes', () => {
    const run: ScheduleRun = {
      ...baseRun,
      status: 'failed',
      reaction: reactionWith('quarantined'),
    }
    expect(runStatus(run, parseQueueStatus('read_error'))).toEqual(['전달 실패', 'err'])
  })
})
