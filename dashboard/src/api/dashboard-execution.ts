// MASC Dashboard — Bridged execution trust & publication diagnostics fetchers.

import { authSession, resolveWorkspaceUrl } from '../core/auth'
import { apiGet } from '../core/transport'
import { get, type AbortableRequestOptions } from './core'
import type { TelemetryFreshnessMetadata } from './dashboard-shared'
import type { DashboardExecutionResponse } from '../types'

async function readBridgedExecutionJson<T>(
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

/** The projection a ready `execution_snapshot` alert names, as the server
 *  announced it. The server never computes on this read. */
export function fetchDashboardExecutionPublication(
  opts?: AbortableRequestOptions,
): Promise<DashboardExecutionResponse> {
  return readBridgedExecutionJson<DashboardExecutionResponse>('/api/v1/dashboard/execution/publication', opts)
}

export type DashboardExecutionTrustKeeper = Record<string, unknown> & {
  name?: string
  agent_name?: string | null
  keeper_id?: string | null
  phase?: string | null
  pipeline_stage?: string | null
  status?: string | null
  trace_id?: string | null
  trust?: unknown
}

export type DashboardExecutionTrustResponse = TelemetryFreshnessMetadata & {
  generated_at?: string
  total: number
  keepers: DashboardExecutionTrustKeeper[]
}

export function fetchDashboardExecutionTrust(
  opts?: AbortableRequestOptions,
): Promise<DashboardExecutionTrustResponse> {
  return readBridgedExecutionJson<DashboardExecutionTrustResponse>('/api/v1/dashboard/execution-trust', opts)
}
