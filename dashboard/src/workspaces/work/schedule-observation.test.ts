import { describe, expect, it } from 'vitest'
import lookup from '../../api/fixtures/scheduled-automation-lookup-found.json'
import { decodeScheduleDetail, decodeSchedulesResponse, schedulePagePath } from './schedule-observation'

describe('schedule observations', () => {
  const scheduleId = lookup.schedule_id
  const instanceId = lookup.request.schedule_instance_id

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

  it('refuses a schedule ID reused by another instance or a foreign attempt', () => {
    expect(() => decodeScheduleDetail(lookup, scheduleId, 'old-instance')).toThrow()
    expect(() => decodeScheduleDetail({
      ...lookup,
      wakes: [{ ...lookup.wakes[0], schedule_instance_id: 'foreign-instance' }],
    }, scheduleId, instanceId)).toThrow()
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
