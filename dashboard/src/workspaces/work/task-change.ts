import { mutationOutbox, runOutboxMutation } from '../../core/mutation-outbox'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { matchesWorkspace, taskCall, taskErrorKind, taskWorkspaceKey } from './task-call'
import { readTaskInspection } from './task-inspection'
import { readWorkspacePrecondition, type ExpectedWorkspace, type TaskItem } from './types'

const changes = ['task_claim', 'task_start', 'task_release', 'task_cancel', 'task_link_goal'] as const
const actions = new Set<string>(changes)
const transition = 'masc_transition'

function pendingFor(taskId: string) {
  return mutationOutbox.reconcilingEntries.value.find(entry =>
    entry.domain === 'task' && entry.targetId === taskId && actions.has(entry.actionKind))
}

export function pendingTaskChange(taskId: string): boolean {
  return pendingFor(taskId) !== undefined
}

export function sameTaskState(current: TaskItem | null, selected: TaskItem): boolean {
  return current !== null && current.id === selected.id && current.status === selected.status
    && current.assignee === selected.assignee && current.goalId === selected.goalId
    && current.verificationId === selected.verificationId && current.createdAt === selected.createdAt
    && current.updatedAt === selected.updatedAt
}

export type DeletedTask = { id: string; requestedAt: string; cleanup: 'required' | 'verified' }
type Recheck = 'checked' | 'unconfirmed' | 'different_workspace' | 'stopped'

/** A list may come from a recovery copy. Compare the selected row or deletion
 * with the primary record. Dropping tracking across workspaces is a separate,
 * explicit choice and never evidence about the original write. */
export async function recheckTaskChange(
  selected: TaskItem | DeletedTask, stillSelected: () => boolean, stopTracking: () => boolean,
): Promise<Recheck> {
  const attempts = mutationOutbox.captureRead('task', changes)
  const entry = pendingFor(selected.id)
  const original = entry?.expectedRevision
  if (!entry || !original || !stillSelected()) return 'unconfirmed'
  const current = () => stillSelected() && pendingFor(selected.id) === entry
  const release = () => current() && attempts.release(changes, [selected.id], original) === 1
  const workspace = await readWorkspacePrecondition(undefined, { noStore: true })
  if (!workspace.ok || !current()) return 'unconfirmed'
  if (taskWorkspaceKey(workspace.value) !== original) {
    return stopTracking() && release() ? 'stopped' : 'different_workspace'
  }
  const result = await readTaskInspection(selected.id, { noStore: true })
  if (!result.ok || !current()) return 'unconfirmed'
  const observed = result.value
  const matches = 'requestedAt' in selected
    ? observed.observation === 'deletion_recorded' && observed.requestedAt === selected.requestedAt
      && observed.cleanup === selected.cleanup
    : observed.observation === 'backlog' && sameTaskState(observed.task, selected)
  if (!matches) return 'unconfirmed'
  const after = await readWorkspacePrecondition(undefined, { noStore: true })
  return after.ok && taskWorkspaceKey(after.value) === original && release() ? 'checked' : 'unconfirmed'
}

type Action = 'claim' | 'start' | 'release'
type Outcome = 'applied' | 'unchanged'

export function transitionTask(taskId: string, action: Action, workspace: ExpectedWorkspace): Promise<Result<Outcome, ApiError>> {
  const payload = { task_id: taskId, action, expected_workspace: workspace }
  return runOutboxMutation<Outcome>({
    domain: 'task', actionKind: `task_${action}`, targetId: taskId, payload,
    expectedRevision: taskWorkspaceKey(workspace),
    classifyError: error => taskErrorKind(transition, error),
  }, async () => {
    const reply = await taskCall(transition, payload)
    if (!reply.ok) return reply
    const { metadata, data } = reply.value
    const receipt = isRecord(metadata) ? metadata.task_transition : null
    if (typeof data !== 'string' || !data.trim() || !isRecord(receipt)
      || receipt.task_id !== taskId || receipt.action !== action || typeof receipt.noop !== 'boolean'
      || !matchesWorkspace(receipt.workspace, workspace) || 'error' in receipt || 'error_code' in receipt
      || 'effect_disposition' in receipt || 'failure_class' in receipt
      || ('ok' in receipt && receipt.ok !== true) || ('success' in receipt && receipt.success !== true)) {
      return err(decodeFailed('요청한 작업의 상태 변경 결과를 확인할 수 없습니다.'))
    }
    return ok(receipt.noop ? 'unchanged' as const : 'applied' as const)
  })
}
