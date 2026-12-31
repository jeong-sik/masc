import { runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, type ApiError } from '../../core/transport'
import { mayBeDecided } from '../../api/keeper-tool-approvals'
import { expectWireRecord } from '../../lib/wire-decode'
import type { ExpectedWorkspace } from './types'

type Verdict = 'approve' | 'reject'
type Cancellation = 'cancelled' | 'already_cancelled'

/** Server_routes_http_routes_verification returns the target that committed.
 * A successful HTTP status alone cannot identify the submission. */
function taskReceipt(raw: unknown, taskId: string) {
  const row = expectWireRecord(raw, 'Task')
  if (row.ok !== true || 'error' in row || 'error_code' in row || row.task_id !== taskId) {
    throw new Error('요청한 작업의 결과를 확인할 수 없습니다.')
  }
  return row
}

export function submitVerdict(
  taskId: string, verificationId: string, verdict: Verdict, reason: string,
) {
  const body = {
    task_id: taskId, verification_id: verificationId, verdict,
    ...(verdict === 'reject' && { reason }),
  }
  return runOutboxMutation(
    {
      domain: 'task',
      actionKind: 'verification_verdict',
      targetId: `${taskId}:${verificationId}`,
      payload: body,
    },
    () =>
      apiMutate('POST', '/api/v1/verification/verdict', body, {
        decode(raw) {
          const row = taskReceipt(raw, taskId)
          if (row.verification_id !== verificationId || row.verdict !== verdict || row.noop !== false) {
            throw new Error('읽은 제출본에 해당 판정이 기록됐는지 확인할 수 없습니다.')
          }
          return verdict
        },
      }),
  )
}

export function cancelTask(taskId: string, reason: string, workspace: ExpectedWorkspace) {
  const body = { task_id: taskId, expected_workspace: workspace, ...(reason && { reason }) }
  return runOutboxMutation(
    {
      domain: 'task',
      actionKind: 'task_cancel',
      targetId: taskId,
      payload: body,
    },
    () =>
      apiMutate<Cancellation>('POST', '/api/v1/dashboard/tasks/cancel', body, {
        decode(raw) {
          const row = taskReceipt(raw, taskId)
          if (row.action !== 'cancel' || typeof row.noop !== 'boolean') {
            throw new Error('작업 취소 결과를 확인할 수 없습니다.')
          }
          return row.noop ? 'already_cancelled' : 'cancelled'
        },
      }),
  )
}

export function linkGoal(taskId: string, goalId: string, workspace: ExpectedWorkspace) {
  const body = { goal_id: goalId, expected_workspace: workspace }
  return runOutboxMutation(
    {
      domain: 'task',
      actionKind: 'task_link_goal',
      targetId: taskId,
      payload: body,
    },
    () =>
      apiMutate('POST', `/api/v1/tasks/${encodeURIComponent(taskId)}/link-goal`, body, {
        decode(raw) {
          const row = taskReceipt(raw, taskId)
          if (row.goal_id !== goalId) throw new Error('연결된 목표가 요청과 다릅니다.')
          return goalId
        },
      }),
  )
}

/** A refresh can establish the latest state without replaying the operation. */
export function taskWriteFailure(action: string, error: ApiError) {
  const uncertain = mayBeDecided(error) || error.status === 408
  return {
    reread: uncertain || error.status === 409,
    message: uncertain
      ? `${action} 결과를 확인하지 못했습니다. 다시 보내기 전에 현재 상태를 확인하세요.`
      : `${action} 실패 · ${error.message}`,
  }
}
