import { describe, expect, it } from 'vitest'
import { readStudyReceipt } from './study-control'
import { editRuns, whenEditArguments } from '../work/schedule-when'
import { starterPlan, storedPlan, studyAction, studyTime } from './study-plan'

describe('study modes', () => {
  it('keeps the installation clock in the request when the browser cannot preview that region', () => {
    const now = Date.UTC(2026, 11, 27)
    const zone = 'Example/Server_City'
    const edit = studyTime(now, zone)
    expect(editRuns(edit, now, 1).preview).toBeNull()
    expect(whenEditArguments(edit, now)).toMatchObject({
      ok: true, value: { recurrence_kind: 'cron', recurrence_timezone: zone },
    })
  })

  it('leaves actions with other semantics in the general editor', () => {
    expect(storedPlan({ kind: 'export' })).toBeNull()
    expect(storedPlan({ kind: 'compose', questions: 2, custom: 1 })).toBeNull()
    expect(storedPlan({ kind: 'compose', questions: 2, mode: 'later' })).toBeNull()
    expect(storedPlan({ kind: 'compose', questions: 2, mode: 'review', initial_window_hours: 1 })).toBeNull()
    expect(storedPlan({ kind: 'compose', questions: 2 })).toEqual({ mode: 'mixed', questions: '2', windowHours: '' })
    expect(studyAction({ ...starterPlan, questions: '1.5' }).ok).toBe(false)
    expect(studyAction({ ...starterPlan, windowHours: '0' }).ok).toBe(false)
    expect(studyAction({ ...starterPlan, mode: 'review' })).toEqual({ ok: true, value: {
      kind: 'compose', questions: 3, mode: 'review',
    } })
  })

  it('distinguishes a queued request, no eligible review, an opened round and the wrong receipt', () => {
    const action = { kind: 'compose', questions: 2, mode: 'review' }
    const request = { id: 'r', instance: 'worker', incarnation: 'v', action }
    const body = { request_id: 'r', instance_id: 'worker', incarnation: 'v', action, state: 'confirmed', result: { review: 'empty' } }
    expect(readStudyReceipt({ ...body, state: 'queued', result: null }, request)).toEqual({ kind: 'pending' })
    expect(readStudyReceipt(body, request)).toEqual({ kind: 'empty' })
    expect(readStudyReceipt({ ...body, state: 'outcome_unknown', result: null }, request)).toEqual({ kind: 'outcome_unknown' })
    for (const patch of [{ instance_id: 'other' }, { incarnation: 'old' }, { request_id: 'r2' },
      { action: { ...action, mode: 'mixed' } }, { result: null }]) {
      expect(readStudyReceipt({ ...body, ...patch }, request)).toEqual({ kind: 'unknown' })
    }
    expect(readStudyReceipt({ ...body, result: { session_id: 's', review: 'asked' } }, request))
      .toEqual({ kind: 'started', session: 's' })
    expect(readStudyReceipt({ ...body, state: 'failed_before_effect', detail: 'outcome reported by the package', result: { reason: 'disabled', request_id: request.id } }, request))
      .toEqual({ kind: 'failed', detail: 'disabled' })
  })
})
