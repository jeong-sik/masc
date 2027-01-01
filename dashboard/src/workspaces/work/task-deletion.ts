/** The workspace commits task removal before cleaning up links, Keepers and
 *  backlog copies. A partial cleanup is a committed deletion with work left. */
import { digestPayload, mutationOutbox, runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import type { ExpectedWorkspace } from './types'

export interface TaskDeletion {
  readonly status: 'deleted' | 'already_absent' | 'cleanup_failed'
  readonly unfinished: readonly string[]
}

function deletionReceipt(taskId: string, expected: ExpectedWorkspace) {
  return (raw: unknown, httpStatus: number): TaskDeletion => {
    if (httpStatus !== 200 || !isRecord(raw) || 'error' in raw || 'error_code' in raw
      || raw.task_id !== taskId || raw.task_deleted !== true
      || !isRecord(raw.workspace) || raw.workspace.base_path !== expected.base_path
      || raw.workspace.masc_root !== expected.masc_root
      || !Array.isArray(raw.errors) || !raw.errors.every(isNonBlank)) {
      throw new Error('선택한 작업공간의 Task 삭제 응답을 확인하지 못했습니다.')
    }
    const { status, errors } = raw
    if ((status === 'deleted' || status === 'already_absent') && raw.ok === true && errors.length === 0) {
      return { status, unfinished: [] }
    }
    if (status === 'cleanup_failed' && raw.ok === false && errors.length > 0) {
      return { status, unfinished: errors }
    }
    throw new Error('Task 삭제와 뒤처리 결과가 일치하지 않습니다.')
  }
}

export function deleteTask(
  taskId: string, workspace: ExpectedWorkspace,
  options?: { readonly confirmRetry?: boolean },
): Promise<Result<TaskDeletion, ApiError>> {
  const payload = { task_id: taskId, expected_workspace: workspace }
  // Approval to finish deletion does not settle a prior cancellation or Goal edit.
  const confirmRetry = options?.confirmRetry === true && mutationOutbox.reconcilingEntries.peek().some(entry =>
    entry.domain === 'task' && entry.actionKind === 'task_delete' && entry.targetId === taskId
    && entry.payloadDigest === digestPayload(payload))
  return runOutboxMutation(
    {
      domain: 'task', actionKind: 'task_delete', targetId: taskId, payload, confirmRetry,
      // A refusal answers only this retry. It cannot settle the original
      // removal, even when its domain cleanup appears in the backlog.
      ...(confirmRetry ? { classifyError: () => 'reconciling' as const } : {}),
    },
    () => apiMutate('POST', '/api/v1/dashboard/tasks/delete', payload, { decode: deletionReceipt(taskId, workspace) }),
  )
}
