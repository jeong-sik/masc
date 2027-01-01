import { runOutboxMutation } from '../../core/mutation-outbox'
import { decodeFailed } from '../../core/transport'
import { sameJson } from '../../lib/json-equality'
import { err, ok } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { expectedGoal, type EditableGoal } from './goal-editor-fields'
import { confirmedGoalCall } from './goal-tool-write'
import type { ExpectedWorkspace } from './types'

export type GoalFields = Pick<EditableGoal, 'title' | 'measure' | 'procedure' | 'priority'> & { due_date: string | null }
type Save =
  | { id: string; create: GoalFields }
  | { goal: EditableGoal; changes: Partial<GoalFields> }

export type GoalEventStatus = 'recorded' | 'deferred' | 'unknown'

// Event delivery follows the Goal commit. A missing audit receipt is not
// evidence that the write should be repeated.
function eventStatus(rows: unknown, action: 'created' | 'updated'): GoalEventStatus {
  if (!Array.isArray(rows) || rows[0]?.event_type !== 'goal_' + action) return 'unknown'
  const ids = new Set<string>()
  let delayed = false
  for (const row of rows) {
    if (!isRecord(row) || !isNonBlank(row.event_type) || !isNonBlank(row.event_id)
      || ids.has(row.event_id)) return 'unknown'
    ids.add(row.event_id)
    if (row.status === 'recorded' && !('error' in row) && !('durable_retry' in row)) continue
    if (row.status !== 'failed' || row.durable_retry !== true || !isNonBlank(row.error)) return 'unknown'
    delayed = true
  }
  return delayed ? 'deferred' : 'recorded'
}

export function sameSavedFields(saved: Record<string, unknown>, expected: GoalFields): boolean {
  return saved.title === expected.title && saved.procedure === expected.procedure
    && sameJson(saved.measure, expected.measure) && saved.priority === expected.priority
    && saved.due_date === expected.due_date && isNonBlank(saved.criterion_revision)
}

export function saveGoal(input: Save, workspace: ExpectedWorkspace) {
  const prior = 'goal' in input ? input.goal : null
  const id = 'goal' in input ? input.goal.id : input.id
  const action = prior ? 'updated' : 'created'
  const expected: GoalFields = 'create' in input ? input.create : {
    title: input.goal.title, procedure: input.goal.procedure, measure: input.goal.measure,
    priority: input.goal.priority, due_date: input.goal.dueDate, ...input.changes,
  }
  const payload = {
    id, expected_workspace: workspace,
    ...('create' in input ? { if_absent: true, ...input.create }
      : { expected_goal: expectedGoal(input.goal), ...input.changes }),
  }
  const criterionChanged = 'changes' in input
    && ('title' in input.changes || 'measure' in input.changes || 'procedure' in input.changes)
  return runOutboxMutation<{ title: string; events: GoalEventStatus }>({
    domain: 'goal', actionKind: prior ? 'goal_update' : 'goal_create', targetId: id,
    expectedRevision: prior?.criterionRevision ?? null, payload,
  }, async () => {
    const result = await confirmedGoalCall('masc_goal_upsert', payload)
    if (!result.ok) return result
    const receipt = result.value.data
    const saved = isRecord(receipt) ? receipt.goal : null
    if (!isRecord(receipt) || receipt.status !== 'ok' || receipt.goal_id !== id || receipt.action !== action
      || 'error' in receipt || 'error_code' in receipt || ('ok' in receipt && receipt.ok !== true)
      || ('success' in receipt && receipt.success !== true)
      || !isRecord(saved) || saved.id !== id || !sameSavedFields(saved, expected)
      || (prior && (saved.criterion_revision !== prior.criterionRevision) !== criterionChanged)) {
      return err(decodeFailed('저장 결과를 확인할 수 없습니다. 목표 목록에서 변경 내용을 확인해 주세요.'))
    }
    return ok({ title: expected.title, events: eventStatus(receipt.event_recordings, action) })
  })
}
