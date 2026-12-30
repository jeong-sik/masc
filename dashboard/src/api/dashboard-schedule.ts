import { apiMutate } from '../core/transport'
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
  const result = await apiMutate<unknown>('POST', '/api/v1/dashboard/schedule/prune?' + query, {})
  if (!result.ok) throw new Error(result.error.message)
  const receipt = result.value
  if (!isRecord(receipt) || receipt.ok !== true || receipt.scope !== scope.kind
    || receipt.error != null || receipt.error_code != null
    || (receipt.success !== undefined && receipt.success !== true)
    || !isCount(receipt.pruned_count) || !isCount(receipt.pruned_wake_count)) {
    throw new Error('이력 정리 결과를 확인할 수 없습니다.')
  }
  if (scope.kind === 'selected') {
    if (receipt.schedule_id !== scope.scheduleId || receipt.schedule_instance_id !== scope.instanceId
        || receipt.pruned_count > 1 || (receipt.pruned_count === 0 && receipt.pruned_wake_count !== 0)) {
      throw new Error('선택한 예약과 삭제 결과가 일치하지 않습니다. 이력을 다시 확인하세요.')
    }
  } else if (receipt.schedule_id !== undefined || receipt.schedule_instance_id !== undefined) {
    throw new Error('전체 이력 정리 결과를 확인할 수 없습니다.')
  }
  return { pruned_count: receipt.pruned_count, pruned_wake_count: receipt.pruned_wake_count }
}
