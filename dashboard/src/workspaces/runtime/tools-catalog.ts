import type { ToolsTabDashboardToolsQuery$data } from '../../__generated__/ToolsTabDashboardToolsQuery.graphql'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { toolFailurePercent, validToolCounts, validToolLatency } from '../../lib/tool-series'
import { parseToolBoundary, type ToolBoundary } from './tool-boundary-badge'

export const TOOLS_CATALOG_KEY = 'runtime:dashboard-tools'

export interface DashboardToolRow {
  readonly name: string
  readonly backend: string
  readonly description: string | null
  readonly calls: number | null
  readonly failure_count: number | null
  readonly deferred_count: number | null
  readonly failure_rate: number | null
  readonly duration_observed_count: number | null
  readonly p95_ms: number | null
  readonly domain: string | null
  readonly family: string | null
  readonly boundary: ToolBoundary
}

export interface DashboardToolsCatalog {
  readonly rows: readonly DashboardToolRow[]
  readonly isWarming: boolean
}

export const EMPTY_DASHBOARD_TOOLS_CATALOG: DashboardToolsCatalog = {
  rows: [],
  isWarming: false,
}

function invalid(message: string): Result<DashboardToolsCatalog, ApiError> {
  return err({ kind: 'decode', status: 200, code: 'invalid_dashboard_tools', message, retryable: false })
}

export function mapDashboardToolsCatalog(
  data: ToolsTabDashboardToolsQuery$data['dashboardTools'] | null | undefined,
): Result<DashboardToolsCatalog, ApiError> {
  if (!data) return invalid('도구 카탈로그 응답이 비어 있습니다.')
  switch (data.__typename) {
    case 'DashboardToolsWarming':
      return ok({ rows: [], isWarming: true })
    case 'DashboardToolsReady': {
      const tools = data.tools
      if (!Array.isArray(tools)) return invalid('도구 목록을 읽을 수 없습니다.')
      const rows: DashboardToolRow[] = []
      const names = new Set<string>()
      for (const item of data.tools) {
        if (typeof item?.name !== 'string' || !item.name.trim() || names.has(item.name)
          || typeof item.backendToolName !== 'string' || !item.backendToolName.trim()) {
          return invalid('도구 이름이 중복되었거나 실행 도구가 지정되지 않았습니다.')
        }
        if (typeof item.description !== 'string'
          || (item.domain !== null && typeof item.domain !== 'string')
          || (item.family !== null && typeof item.family !== 'string')
          || item.usage === undefined) return invalid('도구의 필수 필드를 읽을 수 없습니다.')
        const { name, backendToolName: backend, usage } = item
        names.add(name)
        const counts = usage === null ? null : {
          call_count: usage.callCount,
          failure_count: usage.failureCount,
          deferred_count: usage.deferredCount,
        }
        if (counts && (!validToolCounts(counts)
          || !validToolLatency(counts.call_count, usage?.durationObservedCount, usage?.p95Ms))) {
          return invalid(`${name} 도구의 호출 수와 지연 시간 표본이 일치하지 않습니다.`)
        }
        let boundary: ToolBoundary
        try {
          boundary = parseToolBoundary(item.boundary)
        } catch (error) {
          return invalid(error instanceof Error ? error.message : '알 수 없는 도구 경계입니다.')
        }
        rows.push({
          name, backend, boundary,
          description: item.description || null,
          domain: item.domain,
          family: item.family,
          calls: counts?.call_count ?? null,
          failure_count: counts?.failure_count ?? null,
          deferred_count: counts?.deferred_count ?? null,
          failure_rate: counts ? toolFailurePercent(counts) : null,
          duration_observed_count: usage?.durationObservedCount ?? null,
          p95_ms: usage?.p95Ms ?? null,
        })
      }
      return ok({ rows, isWarming: false })
    }
    default: {
      const unknown: '%other' = data.__typename
      return invalid(`도구 카탈로그 응답 형식을 알 수 없습니다 (${String(unknown)}).`)
    }
  }
}
