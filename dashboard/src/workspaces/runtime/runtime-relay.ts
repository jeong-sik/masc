/**
 * Typed mappers from Relay-generated GraphQL runtime types (`Query.mcpClients`,
 * `Query.cacheStats`) into Runtime workspace domain types.
 *
 * Every wire shape is validated at compile time by `relay-compiler` against
 * `schema.graphql`, and enum/union mappers fail closed on unexpected values.
 */

import type { CacheStatsPayload, McpClientRow } from './types'

export type MappedAgentStatus = 'active' | 'busy' | 'listening' | 'inactive'
export type MappedMcpClientSource = 'agent_record' | 'workspace_state' | 'keeper_registry'

export interface McpClientsSnapshotView {
  readonly generatedAt: string
  readonly clients: readonly McpClientRow[]
  readonly readFailures: readonly string[]
}

export interface RelayMcpClientShape {
  readonly id: string
  readonly name: string
  readonly agentType: string
  readonly keeperName: string | null | undefined
  readonly keeperId: string | null | undefined
  readonly status: string
  readonly source: string
  readonly currentTask: string | null | undefined
  readonly sessionBoundAt: string | null | undefined
  readonly lastSeen: string | null | undefined
  readonly capabilities: readonly string[]
}

export interface RelayMcpClientsSnapshotShape {
  readonly generatedAt: string
  readonly readFailures: readonly string[]
  readonly clients: readonly RelayMcpClientShape[]
}

export type RelayCacheEntryShape =
  | {
      readonly __typename: 'DashboardCacheReadyEntry'
      readonly key: string
      readonly state: string
      readonly ttlRemainingMs: number
      readonly staleRemainingMs: number
    }
  | {
      readonly __typename: 'DashboardCacheComputingEntry'
      readonly key: string
      readonly computingForMs: number
      readonly hasStaleFallback: boolean
    }
  | {
      readonly __typename: string
    }

export interface RelayCacheStatsShape {
  readonly entries: number
  readonly fresh: number
  readonly stale: number
  readonly expired: number
  readonly computing: number
  readonly maxEntries: number
  readonly hitsTotal: number
  readonly missesTotal: number
  readonly hitRatio: number
  readonly timeoutCircuitOpen: number
  readonly timeoutCircuitTracked: number
  readonly entriesTruncatedTo: number
  readonly entryDetails: readonly RelayCacheEntryShape[]
}

export function mapRelayAgentStatus(status: string): MappedAgentStatus {
  switch (status) {
    case 'ACTIVE':
      return 'active'
    case 'BUSY':
      return 'busy'
    case 'LISTENING':
      return 'listening'
    case 'INACTIVE':
      return 'inactive'
    default:
      throw new Error(`알 수 없는 AgentStatus 값: ${status}`)
  }
}

export function mapRelayMcpClientSource(source: string): MappedMcpClientSource {
  switch (source) {
    case 'AGENT_RECORD':
      return 'agent_record'
    case 'WORKSPACE_STATE':
      return 'workspace_state'
    case 'KEEPER_REGISTRY':
      return 'keeper_registry'
    default:
      throw new Error(`알 수 없는 McpClientSource 값: ${source}`)
  }
}

export function mapRelayMcpClientsSnapshot(
  raw: RelayMcpClientsSnapshotShape,
): McpClientsSnapshotView {
  const clients: McpClientRow[] = raw.clients.map((row) => {
    // Validate closed-sum source enum even when the compact table does not render a column for it.
    mapRelayMcpClientSource(row.source)
    return {
      name: row.name,
      agent_type: row.agentType,
      keeper_name: row.keeperName ?? null,
      status: mapRelayAgentStatus(row.status),
      current_task: row.currentTask ?? null,
      last_seen: row.lastSeen ?? null,
      capabilities: row.capabilities,
    }
  })
  return {
    generatedAt: raw.generatedAt,
    clients,
    readFailures: raw.readFailures,
  }
}

export function mapRelayCacheReadyState(state: string): 'fresh' | 'stale' | 'expired' {
  switch (state) {
    case 'FRESH':
      return 'fresh'
    case 'STALE':
      return 'stale'
    case 'EXPIRED':
      return 'expired'
    default:
      throw new Error(`알 수 없는 DashboardCacheReadyState 값: ${state}`)
  }
}

export function mapRelayCacheStats(raw: RelayCacheStatsShape): CacheStatsPayload {
  const entryDetails = raw.entryDetails.map((entry) => {
    if (entry.__typename === 'DashboardCacheReadyEntry' && 'state' in entry) {
      return {
        key: entry.key,
        kind: mapRelayCacheReadyState(entry.state),
        ttl_remaining_ms: entry.ttlRemainingMs,
        stale_remaining_ms: entry.staleRemainingMs,
      }
    }
    if (entry.__typename === 'DashboardCacheComputingEntry' && 'computingForMs' in entry) {
      return {
        key: entry.key,
        kind: 'computing' as const,
        computing_for_ms: entry.computingForMs,
        has_stale_fallback: entry.hasStaleFallback,
      }
    }
    throw new Error(`알 수 없는 DashboardCacheEntry union 분기: ${entry.__typename}`)
  })
  return {
    entries: raw.entries,
    fresh: raw.fresh,
    stale: raw.stale,
    expired: raw.expired,
    ready_fresh: raw.fresh,
    ready_stale: raw.stale,
    computing: raw.computing,
    max_entries: raw.maxEntries,
    hits_total: raw.hitsTotal,
    misses_total: raw.missesTotal,
    hit_ratio: raw.hitRatio,
    timeout_circuit_open: raw.timeoutCircuitOpen,
    timeout_circuit_tracked: raw.timeoutCircuitTracked,
    entries_truncated_to: raw.entriesTruncatedTo,
    entry_details: entryDetails,
  }
}
