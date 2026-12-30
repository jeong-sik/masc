import { expect, it } from 'vitest'
import { phaseReceipt, phaseRequest } from './goal-transition'

const id = 'goal-a'
const running = { id, phase: 'Executing', resumePhase: null } as const
const reason = '고객에게 확인했습니다'
const drop = { action: 'drop', note: reason } as const
const dropped = { id, phase: 'dropped', last_review_note: reason }

function reply(action: string, goal: Record<string, unknown>, fields: Record<string, unknown> = {}) {
  const data = { status: 'ok', goal_id: id, action, goal, effect_delivery: { status: 'delivered' }, ...fields }
  return { ok: true, message: JSON.stringify(data), result: { tool_name: 'masc_goal_transition', disposition: 'completed', data } }
}

it('requires the recorded reason for a changed Goal and distinguishes repeated drops', () => {
  expect(phaseRequest('drop', '   ')).toBeNull()
  expect(phaseRequest('drop', `  ${reason} `)).toEqual(drop)
  expect(phaseReceipt(reply('drop', dropped, { noop: false }), running, drop)).toEqual({ change: 'applied', delivery: 'delivered' })
  expect(phaseReceipt(reply('drop', dropped, { noop: true }), running, drop)).toEqual({ change: 'unchanged', delivery: 'delivered' })
  expect(phaseReceipt(reply('drop', { id, phase: 'dropped' }, { noop: false }), running, drop)).toBeNull()
})

it('refuses ambiguous deliveries, unrelated replies and a phase that did not change', () => {
  const success = reply('drop', dropped, { noop: false })
  const withResult = (fields: Record<string, unknown>) => ({ ...success, result: { ...success.result, ...fields } })
  for (const value of [
    null, { ok: true, message: success.message }, { ...success, ok: false }, { ...success, error: 'failed' },
    withResult({ disposition: 'deferred' }), withResult({ failure_class: 'conflict' }),
    withResult({ tool_name: 'masc_goal_create' }), withResult({ effect_disposition: 'effect_outcome_unknown' }),
    reply('drop', dropped, { noop: false, phase: 'executing' }),
    reply('drop', dropped), reply('drop', dropped, { noop: 'false' }),
    reply('drop', dropped, { noop: false, goal_id: 'other' }),
    reply('drop', { ...dropped, id: 'other' }, { noop: false }),
    reply('drop', { ...dropped, phase: 'executing' }, { noop: false }),
    reply('drop', { ...dropped, resume_phase: 'executing' }, { noop: false }),
    reply('reopen', dropped, { noop: false }),
  ]) expect(phaseReceipt(value, running, drop)).toBeNull()
})

it('distinguishes a recorded delivery retry from a missing or contradictory outcome', () => {
  const check = (effect_delivery: unknown, noop = false) =>
    phaseReceipt(reply('drop', dropped, { noop, phase: 'dropped', effect_delivery }), running, drop)
  const retry = { status: 'deferred', durable_retry: true, detail: 'outbox retained' }
  expect(check(retry)).toEqual({ change: 'applied', delivery: 'deferred' })
  expect(check(retry, true)).toEqual({ change: 'unchanged', delivery: 'deferred' })
  for (const delivery of [undefined, null, {}, { ...retry, detail: ' ' }, { ...retry, durable_retry: false },
    { ...retry, status: 'delivered' }, { status: 'queued' }]) expect(check(delivery)).toBeNull()
})

it('checks the stage to restore on a pause or block and on return', () => {
  const saved = { id, phase: 'blocked', resume_phase: 'executing' }
  const block = { action: 'block' } as const
  expect(phaseReceipt(reply('block', saved, { noop: false }), running, block)).toEqual({ change: 'applied', delivery: 'delivered' })
  const suspended = { state: 'blocked', resume_phase: 'executing' }
  expect(phaseReceipt(reply('block', saved, { noop: false, phase: suspended }), running, block))
    .toEqual({ change: 'applied', delivery: 'delivered' })
  expect(phaseReceipt(reply('block', saved, { noop: false, phase: { ...suspended, resume_phase: 'verifying' } }), running, block))
    .toBeNull()
  const wrong = { ...saved, resume_phase: 'verifying' }
  expect(phaseReceipt(reply('block', wrong, { noop: false }), running, block)).toBeNull()
  const blocked = { id, phase: 'Blocked', resumePhase: 'Executing' } as const
  const paused = { id, phase: 'Paused', resumePhase: 'Executing' } as const
  const executing = { id, phase: 'executing' }
  expect(phaseReceipt(reply('unblock', executing, { noop: false }), blocked, { action: 'unblock' })).toEqual({ change: 'applied', delivery: 'delivered' })
  expect(phaseReceipt(reply('resume', executing, { noop: false }), paused, { action: 'resume' })).toEqual({ change: 'applied', delivery: 'delivered' })
  expect(phaseReceipt(reply('resume', dropped, { noop: false }), paused, { action: 'resume' })).toBeNull()
})

it('requires an explicit transition result for reopening even when the Goal is executing', () => {
  const before = { id, phase: 'Completed', resumePhase: null } as const
  const request = { action: 'reopen' } as const
  const goal = { id, phase: 'executing' }
  expect(phaseReceipt(reply('reopen', goal, { noop: false }), before, request)).toEqual({ change: 'applied', delivery: 'delivered' })
  expect(phaseReceipt(reply('reopen', goal, { noop: true }), before, request)).toEqual({ change: 'unchanged', delivery: 'delivered' })
  for (const invalid of [{}, { noop: null }, { noop: 0 }, { noop: 'false' }]) {
    expect(phaseReceipt(reply('reopen', goal, invalid), before, request)).toBeNull()
  }
  expect(phaseReceipt(reply('reopen', dropped, { noop: false }), before, request)).toBeNull()
  expect(phaseReceipt(reply('reopen', goal, { noop: false }), before, { ...request, note: reason })).toBeNull()
})
