import { authSession, resolveWorkspaceUrl } from '../core/auth'
import { apiMutate } from '../core/transport'
import { post } from './core'

// Schedule-only mutation boundary. Gate/HITL transport lives in dashboard-gate.ts.

export interface DashboardSchedulePruneResponse {
  ok: true
  pruned_count: number
}

export async function pruneSchedules(selection?: {
  readonly scheduleId: string
  readonly instanceId: string
}): Promise<DashboardSchedulePruneResponse> {
  const query = selection ? '?' + new URLSearchParams({
    schedule_id: selection.scheduleId, schedule_instance_id: selection.instanceId,
  }) : ''
  const path = '/api/v1/dashboard/schedule/prune' + query
  const response = authSession.peek().kind === 'multi_account_signed_in'
    ? await apiMutate<DashboardSchedulePruneResponse>('POST', path, {}).then(result => {
        if (!result.ok) throw new Error(result.error.message)
        return result.value
      })
    : await post<DashboardSchedulePruneResponse>(resolveWorkspaceUrl(path), {})
  if (response?.ok !== true || !Number.isSafeInteger(response.pruned_count) || response.pruned_count < 0) {
    throw new Error('이력 정리 결과를 확인할 수 없습니다.')
  }
  return response
}
