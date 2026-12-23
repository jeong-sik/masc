import { describe, expect, it } from 'vitest'
import { GoalSourceUnavailableError } from './dashboard-goals'
import { goalStoreReasonLabel, goalStoreResetStepLabel } from '../lib/goal-store-unavailable-labels'

describe('Goal store unavailable', () => {
  it('names the file and the field in the error a screen shows', () => {
    const unavailable = {
      kind: 'unavailable',
      reason: 'schema_rejected',
      field: 'criterion_revision',
      file: '/srv/masc/.masc/goals.json',
      mirror: { status: 'mirror_decodes', goalCount: 97 },
      resetStep: 'repair_field',
    } as const
    const err = new GoalSourceUnavailableError(unavailable)
    expect(err.unavailable).toEqual(unavailable)
    expect(err.message).toContain('/srv/masc/.masc/goals.json')
    expect(err.message).toContain('criterion_revision')
  })

  it.each([
    ['', '이름이 빈 필드 · 정확한 위치 미확인'],
    ['$', '문서 최상위 또는 이름이 $인 필드'],
    ['goals', 'goals'],
    [' ', '"\\u{20}"'],
    ['\n', '"\\u{a}"'],
    ['\u200b', '"\\u{200b}"'],
  ])('renders a readable, noncommittal location for %j', (field, rendered) => {
    expect(goalStoreReasonLabel('schema_rejected', field)).toContain(rendered)
    expect(goalStoreResetStepLabel('repair_field', field)).toContain(rendered)
  })

  it('renders path inspection without recommending a reset', () => {
    const message = goalStoreResetStepLabel('inspect_path', null)
    expect(message).toContain('파일 경로')
    expect(message).not.toContain('reset')
  })
})
