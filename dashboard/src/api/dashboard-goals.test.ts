import { describe, expect, it } from 'vitest'
import {
  GoalSourceUnavailableError,
  GoalStoreEnvelopeError,
  goalSourceUnavailable,
} from './dashboard-goals'
import { goalStoreReasonLabel, goalStoreResetStepLabel } from '../lib/goal-store-unavailable-labels'
import {
  GOAL_STORE_MIRROR_STATUSES,
  GOAL_STORE_RESET_STEPS,
  GOAL_STORE_UNAVAILABLE_REASONS,
} from '../types/goal-store-unavailable'

const schemaRejectedEnvelope = {
  ok: false,
  error_code: 'goal_store_unavailable',
  reason: 'schema_rejected',
  field: 'criterion_revision',
  file: '/srv/masc/.masc/goals.json',
  mirror: { status: 'mirror_decodes', goal_count: 97 },
  reset_step: 'repair_field',
}

const schemaRejectedUnion = {
  kind: 'unavailable',
  reason: 'schema_rejected',
  field: 'criterion_revision',
  file: '/srv/masc/.masc/goals.json',
  mirror: { status: 'mirror_decodes', goalCount: 97 },
  resetStep: 'repair_field',
} as const

describe('goalSourceUnavailable', () => {
  it('parses the full envelope into the closed union and formats GoalSourceUnavailableError', () => {
    expect(goalSourceUnavailable(schemaRejectedEnvelope)).toEqual(schemaRejectedUnion)
    const err = new GoalSourceUnavailableError(schemaRejectedUnion)
    expect(err.unavailable).toEqual(schemaRejectedUnion)
    expect(err.message).toContain('/srv/masc/.masc/goals.json')
    expect(err.message).toContain('criterion_revision')
  })

  it.each(['$', 'goals'])('accepts %s as a containing location for an empty member name', field => {
    expect(goalSourceUnavailable({ ...schemaRejectedEnvelope, field })).toEqual({ ...schemaRejectedUnion, field })
  })

  it.each([
    ['', '이름이 빈 필드 · 정확한 위치 미확인'],
    ['$', '문서 최상위 또는 이름이 $인 필드'],
    ['goals', 'goals'],
    [' ', '"\\u{20}"'],
    ['\n', '"\\u{a}"'],
    ['\u200b', '"\\u{200b}"'],
  ])('renders a readable, noncommittal location for %j', (field, rendered) => {
    const parsed = goalSourceUnavailable({ ...schemaRejectedEnvelope, field })
    expect(parsed?.kind).toBe('unavailable')
    if (parsed?.kind !== 'unavailable') throw new Error('missing unavailable envelope')
    expect(goalStoreReasonLabel(parsed.reason, parsed.field)).toContain(rendered)
    expect(goalStoreResetStepLabel(parsed.resetStep, parsed.field)).toContain(rendered)
  })

  it('returns null for a snapshot and for an unrelated failure', () => {
    expect(goalSourceUnavailable({ ok: true, goals: [] })).toBeNull()
    expect(goalSourceUnavailable({ ok: false, error_code: 'internal_error', error: 'boom' })).toBeNull()
    expect(goalSourceUnavailable(null)).toBeNull()
  })

  it.each(GOAL_STORE_UNAVAILABLE_REASONS)('accepts reason %s exactly as the server spells it', reason => {
    const field = reason === 'schema_rejected' ? 'criterion_revision' : null
    const parsed = goalSourceUnavailable({ ...schemaRejectedEnvelope, reason, field })
    expect(parsed).toEqual({ ...schemaRejectedUnion, reason, field })
  })

  it.each(GOAL_STORE_MIRROR_STATUSES)('accepts mirror status %s', status => {
    const goal_count = status === 'mirror_decodes' ? 3 : null
    const parsed = goalSourceUnavailable({ ...schemaRejectedEnvelope, mirror: { status, goal_count } })
    expect(parsed).toEqual({ ...schemaRejectedUnion, mirror: { status, goalCount: goal_count } })
  })

  it.each(GOAL_STORE_RESET_STEPS)('accepts reset step %s', reset_step => {
    const parsed = goalSourceUnavailable({ ...schemaRejectedEnvelope, reset_step })
    expect(parsed).toEqual({ ...schemaRejectedUnion, resetStep: reset_step })
  })

  it('renders path inspection without recommending a reset', () => {
    const message = goalStoreResetStepLabel('inspect_path', null)
    expect(message).toContain('파일 경로')
    expect(message).not.toContain('reset')
  })

  it.each([
    ['unknown reason', { reason: 'corrupt', field: null }, 'unknown reason "corrupt"'],
    ['unknown mirror status', { mirror: { status: 'mirror_stale', goal_count: null } }, 'unknown mirror status "mirror_stale"'],
    ['unknown reset step', { reset_step: 'reboot' }, 'unknown reset_step "reboot"'],
    ['schema_rejected without a field', { field: null }, 'schema_rejected names no field'],
    ['schema_rejected with a non-string field', { field: 3 }, 'schema_rejected names no field'],
    ['not_json carrying a field', { reason: 'not_json' }, 'not_json carries a field'],
    ['mirror_decodes without a count', { mirror: { status: 'mirror_decodes', goal_count: null } }, 'mirror_decodes carries no goal_count'],
    ['a rendered error line added to the envelope', { error: 'goals.json: criterion_revision is missing' }, 'expected 7 members, got 8'],
    ['an empty file', { file: '' }, 'file is not a path'],
  ] as const)('refuses %s', (_name, patch, detail) => {
    expect(() => goalSourceUnavailable({ ...schemaRejectedEnvelope, ...patch })).toThrow(GoalStoreEnvelopeError)
    expect(() => goalSourceUnavailable({ ...schemaRejectedEnvelope, ...patch })).toThrow(detail)
  })

  it('refuses a schema envelope missing the field member', () => {
    const { field: _field, ...withoutField } = schemaRejectedEnvelope
    expect(() => goalSourceUnavailable(withoutField)).toThrow(GoalStoreEnvelopeError)
  })

  it('parses the Goal–Task link registry failure into its own constructor', () => {
    expect(goalSourceUnavailable({
      ok: false,
      error_code: 'goal_task_links_unavailable',
      error: 'goal_task_links: primary registry is missing',
    })).toEqual({ kind: 'links_unavailable', detail: 'goal_task_links: primary registry is missing' })
    expect(() => goalSourceUnavailable({ ok: false, error_code: 'goal_task_links_unavailable' }))
      .toThrow(GoalStoreEnvelopeError)
  })
})
