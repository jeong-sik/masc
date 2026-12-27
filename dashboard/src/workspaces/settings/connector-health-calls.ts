import { graphql } from 'relay-runtime'
import type { ConnectorHealthCallsQuery, ConnectorHealthCallsQuery$data } from '../../__generated__/ConnectorHealthCallsQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { matchedService } from '../keepers/connector-timeline-model'
import { connectorTemplate } from '../keepers/connector-results'
import type { IdentityConnection } from '../keepers/keeper-identity-connections'

// One selected Keeper only. Never fetch call arguments, returned content,
// execution ids or conversation text to show a health indicator.
const healthQuery = graphql`
  query ConnectorHealthCallsQuery($keeper: String!, $limit: Int!) {
    keeperToolCalls(keeper: $keeper, limit: $limit) {
      keeper
      health
      calls {
        ts
        tool
        definitionSource
        outcome
        failureClass
      }
    }
  }
`

export const historyLimit = 50
type HistoryPage = ConnectorHealthCallsQuery$data['keeperToolCalls']
type Call = HistoryPage['calls'][number]
type Observation = { at: Date; operation: string; issue?: string }

export type CallSummary = {
  success?: Observation
  failure?: Observation
  stale: boolean
}

function cause(value: Call['failureClass']) {
  switch (value) {
    case 'DEPENDENCY_UNAVAILABLE': return '외부 서비스 사용 불가'
    case 'POLICY_REJECTION': return '실행 정책에서 거부'
    case 'RUNTIME_FAILURE': return '실행 오류'
    case 'WORKFLOW_REJECTION': return '워크플로에서 거부'
    case 'OPERATOR_CANCELLED': return '운영자가 취소'
    default: return '실패 사유 미기록'
  }
}

export function recentCalls(
  page: HistoryPage, keeper: string, service: string, connections: readonly IdentityConnection[],
): CallSummary | null {
  if (!page || page.keeper !== keeper || !Array.isArray(page.calls)) return null
  const result: CallSummary = { stale: page.health !== 'ok' && page.health !== 'empty' }
  for (const call of page.calls) {
    if (typeof call?.tool !== 'string' || typeof call.ts !== 'number') return null
    // A shipped local definition may have a similar prefix. Only match names
    // against the Keeper's full set of connections, as the timeline does.
    if (call.definitionSource || matchedService({ connections }, call.tool)?.providerId !== service
      || !call.tool.slice(service.length + 1).trim()) continue
    const at = new Date(call.ts * 1000)
    if (!Number.isFinite(at.getTime()) || call.ts <= 0) continue
    const template = connectorTemplate(call.tool)
    const operation = template?.service === service ? template.operation : '도구 호출'
    if (call.outcome === 'SUCCEEDED' && (!result.success || at > result.success.at)) {
      result.success = { at, operation }
    } else if (call.outcome === 'FAILED' && (!result.failure || at > result.failure.at)) {
      result.failure = { at, operation, issue: cause(call.failureClass) }
    }
  }
  return result
}

export async function readRecentCalls(
  keeper: string, service: string, connections: readonly IdentityConnection[], signal: AbortSignal,
): Promise<Result<CallSummary, ApiError>> {
  const result = await fetchRelaySnapshot<ConnectorHealthCallsQuery>(
    healthQuery, { keeper, limit: historyLimit }, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
  if (!result.ok) return result
  const calls = recentCalls(result.value.keeperToolCalls, keeper, service, connections)
  return calls ? ok(calls) : err(decodeFailed(`${keeper}: the recorded calls could not be read`))
}
