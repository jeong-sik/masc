import { expect, it } from 'vitest'
import { phaseReceipt, phaseRequest } from './goal-transition'

const id = 'goal-a'
const running = { id, phase: 'Executing', resumePhase: null } as const
const reason = '고객에게 확인했습니다'
const drop = { action: 'drop', note: reason } as const
const dropped = { id, phase: 'dropped', last_review_note: reason }

function reply(action: string, goal: Record<string, unknown>, fields: Record<string, unknown> = {}) {
  return { ok: true, message: JSON.stringify({ status: 'ok', goal_id: id, action, goal, ...fields }) }
}

it('requires the recorded reason for a changed Goal and distinguishes repeated drops', () => {
  expect(phaseRequest('drop', '   ')).toBeNull()
  expect(phaseRequest('drop', `  ${reason} `)).toEqual(drop)
  expect(phaseReceipt(reply('drop', dropped, { noop: false }), running, drop)).toBe('applied')
  expect(phaseReceipt(reply('drop', dropped, { noop: true }), running, drop)).toBe('unchanged')
  expect(phaseReceipt(reply('drop', { id, phase: 'dropped' }, { noop: false }), running, drop)).toBe('unconfirmed')
})

it('refuses ambiguous deliveries, unrelated replies and a phase that did not change', () => {
  const success = reply('drop', dropped, { noop: false })
  const duplicate = { ok: true, message: `{"action":"block",${success.message.slice(1)}` }
  for (const value of [
    null, { ok: true }, { ...success, ok: false }, duplicate,
    reply('drop', dropped), reply('drop', dropped, { noop: 'false' }),
    reply('drop', dropped, { noop: false, goal_id: 'other' }),
    reply('drop', { ...dropped, id: 'other' }, { noop: false }),
    reply('drop', { ...dropped, phase: 'executing' }, { noop: false }),
    reply('drop', { ...dropped, resume_phase: 'executing' }, { noop: false }),
    reply('reopen', dropped, { noop: false }),
  ]) expect(phaseReceipt(value, running, drop)).toBe('unconfirmed')
})

it('checks the stage to restore on a pause or block and on return', () => {
  const saved = { id, phase: 'blocked', resume_phase: 'executing' }
  const block = { action: 'block' } as const
  expect(phaseReceipt(reply('block', saved, { noop: false }), running, block)).toBe('applied')
  const wrong = { ...saved, resume_phase: 'verifying' }
  expect(phaseReceipt(reply('block', wrong, { noop: false }), running, block)).toBe('unconfirmed')
  const blocked = { id, phase: 'Blocked', resumePhase: 'Executing' } as const
  const paused = { id, phase: 'Paused', resumePhase: 'Executing' } as const
  const executing = { id, phase: 'executing' }
  expect(phaseReceipt(reply('unblock', executing, { noop: false }), blocked, { action: 'unblock' })).toBe('applied')
  expect(phaseReceipt(reply('resume', executing, { noop: false }), paused, { action: 'resume' })).toBe('applied')
  expect(phaseReceipt(reply('resume', dropped, { noop: false }), paused, { action: 'resume' })).toBe('unconfirmed')
})

it('requires an explicit transition result for reopening even when the Goal is executing', () => {
  const before = { id, phase: 'Completed', resumePhase: null } as const
  const request = { action: 'reopen' } as const
  const goal = { id, phase: 'executing' }
  expect(phaseReceipt(reply('reopen', goal, { noop: false }), before, request)).toBe('applied')
  expect(phaseReceipt(reply('reopen', goal, { noop: true }), before, request)).toBe('unchanged')
  for (const invalid of [{}, { noop: null }, { noop: 0 }, { noop: 'false' }]) {
    expect(phaseReceipt(reply('reopen', goal, invalid), before, request)).toBe('unconfirmed')
  }
  expect(phaseReceipt(reply('reopen', dropped, { noop: false }), before, request)).toBe('unconfirmed')
  expect(phaseReceipt(reply('reopen', goal, { noop: false }), before, { ...request, note: reason })).toBe('unconfirmed')
})
