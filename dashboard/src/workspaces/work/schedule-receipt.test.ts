// @vitest-environment jsdom

import { describe, expect, it } from 'vitest'
import { duplicateSchedule, observedSchedule, scheduleReceipt } from './schedule-receipt'
import { scheduleStatus } from './schedule-observation'
import { scheduleWriteTone } from './schedule-write'

const time = '2030-01-02T03:04:05.987Z'
const due = Math.floor(Date.parse(time) / 1000)
const message = { keeper_name: 'porter', message: 'Review', title: 'Brief', delivery: 'queue' }
const create = { ...message, schedule_id: 'brief', recurrence_kind: 'one_shot', due_at_iso: time }
const actor = { id: 'owner', kind: 'human_operator' } as const
const stored = {
  requested_by: actor, scheduled_by: actor,
  schedule_id: create.schedule_id, schedule_instance_id: 'v1', status: 'scheduled', prior_instance_ids: [],
  payload: { kind: 'masc.keeper_wake', body: message }, recurrence: { kind: 'one_shot' },
  requested_at: due - 65, created_at: due - 64, edited_at: null, expires_at: null,
  due_at: due, next_due_at: due, cancellation: null,
}
const prior = {
  scheduleId: 'brief', scheduleInstanceId: 'v1', repeat: { kind: 'one_shot' } as const,
  nextDueAt: new Date(due * 1000).toISOString(), dueAt: null, expiresAtUnix: null,
}
const edit = { ...message, schedule_id: 'brief', expected_schedule_instance_id: 'v1' }
const edited = { ...stored, edited_at: due - 30, schedule_instance_id: 'v2' }
const confirmed = (data: unknown) => ({ ok: true, data })

describe('schedule replies', () => {
  it('checks the operator’s exact Keeper, message, delivery and requested whole second', () => {
    const register = (row: unknown) => scheduleReceipt('create', null, create, confirmed(row), actor).ok
    expect(register(stored)).toBe(true)
    expect(scheduleReceipt('create', null, { ...create, message: '  Review\n' }, confirmed(stored), actor).ok).toBe(true)
    expect(scheduleReceipt('create', null, create, { ...confirmed(stored), error: 'unavailable' }, actor).ok).toBe(false)
    for (const changed of [
      { ...stored, requested_by: { ...actor, kind: 'automated_actor' } }, { ...stored, scheduled_by: { ...actor, id: 'other' } },
      {}, null, { ...stored, schedule_id: 'elsewhere' }, { ...stored, schedule_instance_id: '' }, edited,
      { ...stored, status: 'cancelled' }, { ...stored, cancellation: {} },
      { ...stored, next_due_at: due + 1 }, { ...stored, due_at: due + 1, next_due_at: due + 1 },
      { ...stored, recurrence: { kind: 'interval', interval_sec: 60 } },
    ]) expect(register(changed)).toBe(false)
    for (const difference of [{ message: 'Edited' }, { keeper_name: 'other' }, { delivery: 'patchbay' }, { title: null }]) {
      expect(register({ ...stored, payload: { ...stored.payload, body: { ...message, ...difference } } })).toBe(false)
    }
  })

  it('checks the first day on the requested calendar and reports a missing clock separately', () => {
    const first = Date.parse('2030-01-07T00:00:00Z') / 1000
    const daily = (zone: string, at: number) => scheduleReceipt('create', null, {
      ...message, schedule_id: 'brief', recurrence_kind: 'daily', recurrence_timezone: zone,
      recurrence_hour: 9, recurrence_minute: 0, recurrence_second: 0, recurrence_start_date: '2030-01-07',
    }, confirmed({ ...stored, due_at: at, next_due_at: at,
      recurrence: { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: zone } }), actor)
    expect(daily('KST', first).ok).toBe(true)
    expect(daily('KST', first - 86400).ok).toBe(false)
    const different = daily('Asia/Seoul', first + 3600)
    expect(different.ok && scheduleWriteTone(different.value)).toBe('warning')
    const other = daily('Missing/Zone', first)
    expect(other.ok && scheduleWriteTone(other.value)).toBe('warning')
  })

  it('accepts only the new instance and keeps expiry and recurrence on a content edit', () => {
    const update = (value: unknown) => scheduleReceipt('edit', prior, edit, confirmed(value)).ok
    expect(update(edited)).toBe(true)
    expect(update({ ...edited, schedule_instance_id: 'v1' })).toBe(false)
    expect(update({ ...edited, expires_at: due + 60 })).toBe(false)
    expect(update({ ...edited, due_at: due + 60, next_due_at: due + 60 })).toBe(false)
    expect(update({ ...edited, recurrence: { kind: 'interval', interval_sec: 900 } })).toBe(false)
    expect(scheduleReceipt('edit', prior, { ...edit, expected_schedule_instance_id: 'v0' }, confirmed(edited)).ok).toBe(false)
  })

  it('a run can advance the next time under the same version during a content edit', () => {
    const before = { ...prior, repeat: { kind: 'interval', seconds: 300 } as const }
    const advanced = (by: number) => scheduleReceipt('edit', before, edit, confirmed({
      ...edited, requested_at: due + 61, due_at: due + by, next_due_at: due + by,
      recurrence: { kind: 'interval', interval_sec: 300 },
    }))
    expect(advanced(300).ok).toBe(true)
    expect(advanced(1200).ok).toBe(true)
    expect(advanced(-300).ok).toBe(false)
    expect(advanced(301).ok).toBe(false)
    const at = Date.parse('2030-01-04T00:00:00Z') / 1000
    const calendar = { ...prior, repeat: { kind: 'cron', zone: 'KST', expression: '0 9 * * 1-5' } as const }
    const rescheduled = (next: number) => scheduleReceipt('edit', calendar, edit, confirmed({
      ...edited, due_at: next, next_due_at: next,
      recurrence: { kind: 'cron', timezone: 'KST', expression: calendar.repeat.expression },
    }))
    expect(rescheduled(at).ok).toBe(true)
    expect(rescheduled(at + 86400).ok).toBe(false)
  })

  it('matches Lane action objects structurally and preserves the order of their steps', () => {
    const lane = { installation_id: 'letter', action: { steps: [1, 2], to: 'team' } }
    const args = { ...lane, schedule_id: 'brief', expected_schedule_instance_id: 'v1' }
    const update = (body: unknown) => scheduleReceipt('edit', prior, args,
      confirmed({ ...edited, payload: { kind: 'masc.lane_act', body } })).ok
    expect(update({ ...lane, action: { to: 'team', steps: [1, 2] } })).toBe(true)
    expect(update({ ...lane, action: { to: 'team', steps: [2, 1] } })).toBe(false)
    expect(update({ ...lane, installation_id: 'other' })).toBe(false)
  })

  it('requires the same cancellation in the row and in the tool result', () => {
    const args = { schedule_id: 'brief', expected_schedule_instance_id: 'v1', reason: 'replaced' }
    const cancelled_by = { id: 'me', kind: 'human_operator' }
    const cancellation = { reason: args.reason, cancelled_by }
    const row = { ...stored, next_due_at: null, status: 'cancelled', cancelled_at: due - 15, cancellation }
    const cancel = (schedule: unknown) => scheduleReceipt('cancel', prior, args,
      confirmed({ status: 'ok', ...cancellation, schedule })).ok
    expect(cancel(row)).toBe(true)
    expect(cancel(stored)).toBe(false)
    expect(cancel({ ...row, schedule_instance_id: 'v2' })).toBe(false)
    expect(cancel({ ...row, cancellation: { ...cancellation, reason: 'different' } })).toBe(false)
    expect(cancel({ ...row, cancellation: { ...cancellation, cancelled_by: { ...cancelled_by, id: 'someone' } } })).toBe(false)
  })

  it('an unreadable reservation or a changed draft cannot recover the initial save', () => {
    const data = { status: 'error', error_kind: 'schedule_already_exists', schedule_id: 'brief' }
    expect(duplicateSchedule(create, { ok: false, data }, actor)?.ok).toBe(false)
    const reply = { ok: false, data: { ...data, existing_instance_id: 'v1', existing: stored } }
    const recovered = duplicateSchedule(create, reply, actor)
    expect(recovered?.ok && scheduleWriteTone(recovered.value)).toBe('info')
    expect(duplicateSchedule({ ...create, message: 'new' }, reply, actor)?.ok).toBe(false)
    expect(duplicateSchedule({ ...create, schedule_id: 'other' }, reply, actor)).toBeNull()
  })

  it('reports a later state of the same author and ID without accepting it as a creation receipt', () => {
    const completed = { ...stored, status: 'succeeded' }
    const read = (data: unknown) => observedSchedule(create, data, actor)
    const evidence = read(completed)
    expect(evidence.ok).toBe(false)
    if (!evidence.ok) expect(evidence.error).toContain(scheduleStatus('succeeded')[0])
    for (const unrelated of [{ schedule_id: 'other' }, { scheduled_by: { ...actor, id: 'other' } },
      { requested_by: { ...actor, kind: 'automated_actor' } }, { status: 'invented' }, { error: 'lost' }]) {
      const other = read({ ...completed, ...unrelated })
      expect(other.ok).toBe(false)
      if (!other.ok) expect(other.error).not.toContain(scheduleStatus('succeeded')[0])
    }
  })

  it('only recovers an existing operator request with a verified initial occurrence', () => {
    const args = { ...message, schedule_id: 'brief', recurrence_kind: 'daily', recurrence_timezone: 'Asia/Seoul',
      recurrence_hour: 9, recurrence_minute: 0, recurrence_second: 0 }
    const recover = (id: string, kind: string, at: number) => duplicateSchedule(args, { ok: false, data: {
      status: 'error', error_kind: 'schedule_already_exists', schedule_id: 'brief', existing_instance_id: 'v1',
      existing: { ...stored, requested_by: { id, kind }, due_at: at, next_due_at: at,
        recurrence: { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: 'Asia/Seoul' } },
    } }, actor)?.ok
    const next = Date.parse('2030-01-03T00:00:00Z') / 1000
    expect(recover('owner', 'human_operator', next)).toBe(true)
    expect(recover('other', 'human_operator', next)).toBe(false)
    expect(recover('owner', 'automated_actor', next)).toBe(false)
    expect(recover('owner', 'human_operator', next + 60)).toBe(false)
  })
})
