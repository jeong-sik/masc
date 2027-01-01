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

export function pendingTaskChange(taskId: string): boolean {
  return mutationOutbox.reconcilingEntries.value.some(entry =>
    entry.domain === 'task' && entry.targetId === taskId && actions.has(entry.actionKind))
}

export function sameTaskState(current: TaskItem | null, selected: TaskItem): boolean {
  return current !== null && current.id === selected.id && current.status === selected.status
    && current.assignee === selected.assignee && current.goalId === selected.goalId
    && current.verificationId === selected.verificationId && current.createdAt === selected.createdAt
    && current.updatedAt === selected.updatedAt
}

/** The list may come from a recovery copy. Only a fresh primary inspection
 * of the displayed Task allows the operator to decide what to send next. */
export async function recheckTaskChange(selected: TaskItem, stillSelected: () => boolean): Promise<boolean> {
  const attempts = mutationOutbox.captureRead('task', changes)
  if (!attempts.pending || !pendingTaskChange(selected.id) || !stillSelected()) return false
  const workspace = await readWorkspacePrecondition()
  if (!workspace.ok || !stillSelected()) return false
  const result = await readTaskInspection(selected.id, { noStore: true })
  if (!stillSelected() || !result.ok || result.value.observation !== 'backlog'
    || !sameTaskState(result.value.task, selected)) return false
  return attempts.release(changes, [selected.id], taskWorkspaceKey(workspace.value)) === 1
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
      || ('ok' in receipt && receipt.ok !== true) || ('success' in receipt && receipt.success !== true)) {
      return err(decodeFailed('요청한 작업의 상태 변경 결과를 확인할 수 없습니다.'))
    }
    return ok(receipt.noop ? 'unchanged' as const : 'applied' as const)
  })
}
