import { classifyOutboxApiError, runOutboxMutation } from '../core/mutation-outbox'
import { apiMutate } from '../core/transport'
import { scheduleTarget } from '../lib/schedule-target'
import { isCount, isNonBlank, isRecord } from '../lib/type-guards'

export type SchedulePruneScope =
  | { readonly kind: 'all_terminal' }
  | { readonly kind: 'selected'; readonly scheduleId: string; readonly instanceId: string }

export interface DashboardSchedulePruneResponse {
  readonly pruned_count: number
  readonly pruned_wake_count: number
}

export async function pruneSchedules(scope: SchedulePruneScope): Promise<DashboardSchedulePruneResponse> {
  let query: URLSearchParams
  if (scope.kind === 'all_terminal') {
    query = new URLSearchParams({ scope: scope.kind })
  } else if (scope.kind === 'selected' && isNonBlank(scope.scheduleId) && isNonBlank(scope.instanceId)) {
    query = new URLSearchParams({ schedule_id: scope.scheduleId, schedule_instance_id: scope.instanceId })
  } else {
    throw new Error('삭제 대상의 예약 번호와 버전을 다시 확인하세요.')
  }
  const result = await runOutboxMutation<unknown>(
    {
      domain: 'schedule',
      actionKind: 'schedule_prune',
      targetId: scope.kind === 'selected' ? scheduleTarget(scope.scheduleId, scope.instanceId) : 'all_terminal',
      expectedRevision: scope.kind === 'selected' ? scope.instanceId : null,
      payload: scope,
      // The same 400 can report invalid selectors or a failed ledger
      // publication. Even the latter may have replaced the stored state.
      classifyError: error => error.status === 400 || classifyOutboxApiError(error) === 'reconciling'
        ? 'reconciling' : 'rejected',
      classifySuccess: (receipt) => {
        if (
          !isRecord(receipt) || receipt.ok !== true || receipt.scope !== scope.kind
          || receipt.error != null || receipt.error_code != null
          || (receipt.success !== undefined && receipt.success !== true)
          || !isCount(receipt.pruned_count) || !isCount(receipt.pruned_wake_count)
        ) {
          return {
            kind: 'reconciling',
            error: {
              kind: 'decode',
              status: 200,
              code: 'invalid_prune_receipt',
              message: '이력 정리 결과를 확인할 수 없습니다.',
              retryable: false,
            },
          }
        }
        if (scope.kind === 'selected') {
          if (
            receipt.schedule_id !== scope.scheduleId || receipt.schedule_instance_id !== scope.instanceId
            || receipt.pruned_count > 1 || (receipt.pruned_count === 0 && receipt.pruned_wake_count !== 0)
          ) {
            return {
              kind: 'reconciling',
              error: {
                kind: 'decode',
                status: 200,
                code: 'mismatched_prune_receipt',
                message: '선택한 예약과 삭제 결과가 일치하지 않습니다. 이력을 다시 확인하세요.',
                retryable: false,
              },
            }
          }
        } else if (receipt.schedule_id !== undefined || receipt.schedule_instance_id !== undefined) {
          return {
            kind: 'reconciling',
            error: {
              kind: 'decode',
              status: 200,
              code: 'invalid_prune_receipt',
              message: '전체 이력 정리 결과를 확인할 수 없습니다.',
              retryable: false,
            },
          }
        }
        return 'confirmed'
      },
    },
    () => apiMutate<unknown>('POST', '/api/v1/dashboard/schedule/prune?' + query, {}, {
      decode(raw, status) {
        if (status !== 200) throw new Error('이력 정리의 완료를 확인하지 못했습니다.')
        return raw
      },
    }),
  )
  if (!result.ok) throw new Error(result.error.message)
  const receipt = result.value as { pruned_count: number; pruned_wake_count: number }
  return { pruned_count: receipt.pruned_count, pruned_wake_count: receipt.pruned_wake_count }
}
