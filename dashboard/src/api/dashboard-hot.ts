import { authSession, resolveWorkspaceUrl } from '../core/auth'
import { apiGet } from '../core/transport'
import { get, type AbortableRequestOptions } from './core'
import type { DashboardBootstrapResponse } from '../types'

async function readBridgedDashboardJson<T>(
  path: string,
  opts?: AbortableRequestOptions,
): Promise<T> {
  if (authSession.peek().kind !== 'multi_account_signed_in') {
    return get<T>(resolveWorkspaceUrl(path), { signal: opts?.signal })
  }
  const result = await apiGet<T>(path, { signal: opts?.signal })
  if (!result.ok) throw new Error(result.error.message)
  return result.value
}

export function fetchDashboardBootstrap(
  opts?: AbortableRequestOptions,
): Promise<DashboardBootstrapResponse> {
  return readBridgedDashboardJson<DashboardBootstrapResponse>('/api/v1/dashboard/bootstrap', opts)
}
