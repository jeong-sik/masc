import { html } from 'htm/preact'
import { render } from 'preact'
import { describe, expect, it } from 'vitest'
import lookup from '../../api/fixtures/scheduled-automation-lookup-found.json'
import { decodeScheduleDetail, decodeScheduleFailures, decodeSchedulesResponse, schedulePagePath, scheduleRunFailure } from './schedule-observation'
import { ScheduleRunHistory, ScheduleScopeSummary } from './schedule-view'

describe('schedule observations', () => {
  const scheduleId = lookup.schedule_id
  const instanceId = lookup.request.schedule_instance_id

  it('keeps earlier definitions separate and excludes cancelled deliveries from failures', () => {
    const wake = lookup.wakes[0]!
    const earlier = {
      ...wake, schedule_instance_id: 'previous-instance', status: 'failed',
      settlement_kind: 'cancelled_schedule', keeper_reaction_evidence: null,
    }
    const detail = decodeScheduleDetail({ ...lookup, prior_wakes: [earlier] }, scheduleId, instanceId)
    expect(detail.request.createdAt).toBe('1970-01-01T00:01:41.000Z')
    expect(detail.wakes).toHaveLength(1)
    expect(detail.priorWakes).toHaveLength(1)
    expect(scheduleRunFailure(detail.priorWakes[0]!)).toBeNull()
    expect(() => decodeScheduleDetail({ ...lookup, prior_wakes: [{ ...earlier, schedule_id: 'other' }] },
      scheduleId, instanceId)).toThrow('이전 회차의 예약 식별자가 일치하지 않습니다.')
  })

  it('keeps each attempt attached to its own turn record', () => {
    const wake = lookup.wakes[0]!
    const detail = decodeScheduleDetail({
      ...lookup,
      wakes: [
        {
          ...wake, attempt_id: 'recent', keeper_reaction_evidence: {
            projection_status: 'matched_turn_started',
            turn_started_recorded_at_iso: '1970-01-01T00:03:24Z',
          },
        },
        {
          ...wake, attempt_id: 'older', keeper_reaction_evidence: {
            projection_status: 'matched_consumed_ack',
            turn_finished_disposition: 'completed',
            event_queue_ack_recorded_at_iso: '1970-01-01T00:03:20Z',
          },
        },
      ],
    }, scheduleId, instanceId)
    expect(detail.wakes.map(run => [run.attemptId, run.reaction?.status, run.reaction?.ackAt])).toEqual([
      ['recent', 'matched_turn_started', null],
      ['older', 'matched_consumed_ack', '1970-01-01T00:03:20.000Z'],
    ])
  })

  it('distinguishes retained terminal dispositions and explains quarantined reactions', () => {
    const wake = lookup.wakes[0]!
    const detail = decodeScheduleDetail({
      ...lookup,
      wakes: [
        {
          ...wake, attempt_id: 'cancelled', status: 'failed', settlement_kind: 'cancelled_schedule',
          error: 'cancelled schedule settles its in-flight wake',
        },
        {
          ...wake, attempt_id: 'orphaned', status: 'failed', settlement_kind: 'orphaned_attempt',
          error: 'schedule left running; wake disposed at store sweep',
        },
        {
          ...wake, attempt_id: 'interrupted', status: 'failed', settlement_kind: 'process_interrupted',
          error: 'process interrupted',
        },
        {
          ...wake, attempt_id: 'quarantined', keeper_reaction_evidence: {
            projection_status: 'quarantined', reason: 'reaction ledger row quarantined',
            turn_finished_disposition: 'completed', turn_finished_recorded_at: 206,
          },
        },
      ],
    }, scheduleId, instanceId)
    const page = decodeSchedulesResponse({
      status: 'ok', requests: [lookup.request], wake_counts: { succeeded: 1, failed: 3 },
    })
    if (page.state !== 'available') throw new Error(page.reason)
    const container = document.createElement('div')
    try {
      render(html`<div>
        <${ScheduleScopeSummary} page=${page} />
        <${ScheduleRunHistory} row=${detail.request} detail=${detail} />
      </div>`, container)
      const mixed = [...container.querySelectorAll('dt')].find(label => label.textContent === '보존된 실패·취소·정리')
      expect.soft(mixed?.parentElement?.querySelector('dd')?.textContent).toBe('3')
      const [cancelled, orphaned, interrupted, quarantined] = container.querySelectorAll('.wk-schedule-run')
      expect.soft(cancelled?.querySelector('p.wk-notice--err')).toBeNull()
      expect.soft(orphaned?.querySelector('p.wk-notice--err')).toBeNull()
      expect.soft(interrupted?.querySelector('p.wk-notice--err')?.textContent).toBe('process interrupted')
      expect.soft(quarantined?.querySelector('p.wk-notice--warn')?.textContent).toBe('reaction ledger row quarantined')
      expect(quarantined?.querySelector('.wk-schedule-timeline')?.textContent).not.toContain('턴 완료')
    } finally {
      render(null, container)
    }
  })

  it('refuses a schedule ID reused by another instance or a foreign attempt', () => {
    expect(() => decodeScheduleDetail(lookup, scheduleId, 'old-instance')).toThrow()
    expect(() => decodeScheduleDetail({
      ...lookup,
      wakes: [{ ...lookup.wakes[0], schedule_instance_id: 'foreign-instance' }],
    }, scheduleId, instanceId)).toThrow()
  })

  it('projects the newest failed dispatch with its schedule id and error sentence', () => {
    const failed = {
      ...lookup.request,
      schedule_id: 'operator-quiz-0830',
      schedule_instance_id: 'quiz-instance',
      payload_summary: 'Operator quiz',
      payload_target: 'lane:operator-quiz',
      last_wake: {
        ...lookup.request.last_wake,
        schedule_id: 'operator-quiz-0830',
        schedule_instance_id: 'quiz-instance',
        status: 'failed',
        error: 'lane_act declaration_missing',
        finished_at_iso: '2026-12-03T08:30:00Z',
      },
    }
    const cancelled = {
      ...failed,
      schedule_id: 'cancelled-quiz',
      last_wake: { ...failed.last_wake, settlement_kind: 'cancelled_schedule' },
    }
    const cancelledAfterFailure = {
      ...failed,
      schedule_id: 'cancelled-after-failure',
      status: 'cancelled',
    }
    const succeeded = {
      ...failed,
      schedule_id: 'successful-quiz',
      last_wake: { ...failed.last_wake, status: 'succeeded', error: null },
    }
    expect(decodeScheduleFailures({
      status: 'ok', schedule_store_known: true,
      requests: [failed, cancelled, cancelledAfterFailure, succeeded],
    })).toEqual([{
      scheduleId: 'operator-quiz-0830',
      scheduleInstanceId: 'quiz-instance',
      attemptId: lookup.request.last_wake.attempt_id,
      summary: 'Operator quiz',
      target: 'lane:operator-quiz',
      error: 'lane_act declaration_missing',
      failedAt: '2026-12-03T08:30:00.000Z',
      failureLabel: '전달 실패',
    }])
    expect(() => decodeScheduleFailures({ status: 'error', requests: [] })).toThrow('예약 원장을 읽지 못했습니다.')
  })

  it('keeps the Keeper selector bound to its opaque page cursor', () => {
    const path = new URL(schedulePagePath(false, 'release-reporter', 'next+/='), 'https://example.test')
    expect(Object.fromEntries(path.searchParams)).toEqual({
      active_only: 'false', payload_target: 'keeper:release-reporter', cursor: 'next+/=',
    })
    expect(decodeSchedulesResponse({ status: 'invalid_cursor', cursor_error: 'cursor mismatch', requests: [] }))
      .toEqual({ state: 'unavailable', reason: 'cursor mismatch' })
  })
})
