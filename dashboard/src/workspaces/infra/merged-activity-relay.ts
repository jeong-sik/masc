/**
 * GraphQL Relay reader for `Query.mergedActivityConnection`.
 */

import { graphql } from 'relay-runtime'
import type {
  MergedActivityRelayQuery,
  MergedActivitySource as RelayMergedActivitySource,
} from '../../__generated__/MergedActivityRelayQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { expectWireRecord } from '../../lib/wire-decode'

export type MergedActivitySource = Exclude<RelayMergedActivitySource, '%future added value'>
export type MergedActivitySeverity = 'DEBUG' | 'INFO' | 'WARN' | 'ERROR'

export interface MergedActivityEntry {
  readonly entryId: string
  readonly source: MergedActivitySource
  readonly severity: MergedActivitySeverity
  readonly observedAt: number
  readonly keeper: string | null
  readonly title: string
  readonly detailCode: string | null
  readonly correlationId: string | null
  readonly routeHref: string | null
  readonly fields: Record<string, unknown>
}

export interface MergedActivitySnapshot {
  readonly generatedAt: number
  readonly totalLoaded: number
  readonly entries: readonly MergedActivityEntry[]
  readonly hasNextPage: boolean
  readonly endCursor: string | null
  readonly sourceCounts: readonly { readonly source: MergedActivitySource; readonly count: number }[]
  readonly degradedSources: readonly string[]
}

const mergedActivityRelayQuery = graphql`
  query MergedActivityRelayQuery(
    $first: Int
    $after: String
    $sources: [MergedActivitySource!]
    $keeper: String
    $search: String
  ) {
    mergedActivityConnection(
      first: $first
      after: $after
      sources: $sources
      keeper: $keeper
      search: $search
    ) {
      generatedAt
      totalLoaded
      edges {
        cursor
        node {
          entryId
          source
          severity
          observedAt
          keeper
          title
          detailCode
          correlationId
          routeHref
          fieldsJson
        }
      }
      pageInfo {
        hasNextPage
        endCursor
      }
      sourceCounts {
        source
        count
      }
      degradedSources
    }
  }
`

function assertSource(raw: string): MergedActivitySource {
  switch (raw) {
    case 'CONNECTOR':
    case 'FORK_WALK':
    case 'PATCHBAY_ADDON':
    case 'HITL':
    case 'SYSTEM_LOG':
      return raw
    default:
      throw new Error(`알 수 없는 통합 활동 소스: ${raw}`)
  }
}

function assertSeverity(raw: string): MergedActivitySeverity {
  switch (raw) {
    case 'DEBUG':
    case 'INFO':
    case 'WARN':
    case 'ERROR':
      return raw
    default:
      throw new Error(`알 수 없는 통합 활동 심각도: ${raw}`)
  }
}

export interface FetchMergedActivityArgs {
  readonly first?: number
  readonly after?: string | null
  readonly sources?: readonly MergedActivitySource[] | null
  readonly keeper?: string | null
  readonly search?: string | null
}

export async function fetchMergedActivityRelay(
  args: FetchMergedActivityArgs,
  opts: FetchRelayQueryOptions,
): Promise<Result<MergedActivitySnapshot, ApiError>> {
  const res = await fetchRelaySnapshot<MergedActivityRelayQuery>(
    mergedActivityRelayQuery,
    {
      first: args.first ?? 80,
      after: args.after ?? null,
      sources: args.sources && args.sources.length > 0 ? [...args.sources] : null,
      keeper: args.keeper && args.keeper.trim() !== '' ? args.keeper.trim() : null,
      search: args.search && args.search.trim() !== '' ? args.search.trim() : null,
    },
    opts,
  )
  if (!res.ok) return res
  try {
    const conn = res.value.mergedActivityConnection
    if (conn == null) {
      throw new Error('mergedActivityConnection 응답 필드가 없습니다. 서버 버전을 확인해 주세요.')
    }
    const entries: MergedActivityEntry[] = conn.edges.map((edge, idx) => {
      const node = edge.node
      let parsed: unknown = {}
      try {
        parsed = JSON.parse(node.fieldsJson) as unknown
      } catch {
        throw new Error(`mergedActivityConnection.edges[${idx}].node.fieldsJson JSON을 해석할 수 없습니다.`)
      }
      return {
        entryId: node.entryId,
        source: assertSource(node.source),
        severity: assertSeverity(node.severity),
        observedAt: node.observedAt,
        keeper: node.keeper ?? null,
        title: node.title,
        detailCode: node.detailCode ?? null,
        correlationId: node.correlationId ?? null,
        routeHref: node.routeHref ?? null,
        fields: expectWireRecord(parsed, `mergedActivityConnection.edges[${idx}].node.fields`),
      }
    })
    return ok({
      generatedAt: conn.generatedAt,
      totalLoaded: conn.totalLoaded,
      entries,
      hasNextPage: conn.pageInfo.hasNextPage,
      endCursor: conn.pageInfo.endCursor ?? null,
      sourceCounts: conn.sourceCounts.map((sc) => ({
        source: assertSource(sc.source),
        count: sc.count,
      })),
      degradedSources: [...conn.degradedSources],
    })
  } catch (error) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: error instanceof Error ? error.message : '통합 활동 원장을 해석할 수 없습니다.',
      retryable: false,
    })
  }
}
