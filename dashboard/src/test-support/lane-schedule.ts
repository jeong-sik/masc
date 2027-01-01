import { makeSignedInSession } from './auth-session'

/** REST rows returned by the schedule tools, including the original
 * operator, current instance and committed timing used by the UI. The
 * test supplies the server clock and calendar occurrence independently. */
export function storedLane(
  body: Record<string, unknown>, instance: string, operator: string,
  requestedAt: number, dueAt: number, recurrence: Record<string, unknown>,
) {
  const seconds = Math.floor(dueAt / 1000)
  return {
    schedule_id: body.schedule_id, schedule_instance_id: instance, status: 'scheduled',
    requested_by: { id: operator, kind: 'human_operator' },
    scheduled_by: { id: operator, kind: 'human_operator' },
    requested_at: requestedAt / 1000, requested_at_iso: new Date(requestedAt).toISOString(),
    created_at: requestedAt / 1000, edited_at: body.expected_schedule_instance_id ? requestedAt / 1000 : null,
    cancellation: null, prior_instance_ids: [], expires_at: body.expires_at_unix ?? null,
    due_at: seconds, next_due_at: seconds, due_at_iso: new Date(seconds * 1000).toISOString(),
    next_due_at_iso: new Date(seconds * 1000).toISOString(), recurrence, recurrence_kind: recurrence.kind,
    payload_target: 'lane:' + body.installation_id, payload: { kind: 'masc.lane_act',
      body: { installation_id: body.installation_id, action: body.action } },
  }
}

export function studyReceipt(body: Record<string, unknown>) {
  return storedLane(body, 'new-study', makeSignedInSession().accountId, Date.parse('2026-12-27T23:59:00Z'),
    Date.parse('2026-12-28T00:00:00Z'), { kind: 'cron', expression: '0 9 * * 1-5', timezone: 'Asia/Seoul' })
}

export function cancelledLane(body: Record<string, unknown>, operator: string, at: number) {
  const cancelled_by = { id: operator, kind: 'human_operator' }
  const cancellation = { cancelled_by, reason: body.reason }
  return {
    status: 'ok', ...cancellation, schedule: {
      schedule_id: body.schedule_id, schedule_instance_id: body.expected_schedule_instance_id,
      status: 'cancelled', next_due_at: null, cancelled_at: at / 1000, cancellation,
      requested_by: cancelled_by,
    },
  }
}
