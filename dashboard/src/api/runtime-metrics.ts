// MASC Dashboard — the calls of every runtime over the last 24 hours.
//
// Backend: lib/graphql_runtime_metrics.ml (Query.runtimeMetrics)
//
// Pulse and Usage draw the same answer, so there is one document, one
// decoder and, in operator-accounts-read.ts, one cache entry. The counts are
// non-null in the schema and pass as they come. An unknown variant or cause
// fails the read instead of drawing a day without calls.

import { graphql } from 'relay-runtime'
import type {
  RuntimeMetricsReadQuery,
  RuntimeMetricsReadQuery$data,
} from '../__generated__/RuntimeMetricsReadQuery.graphql'
import { fetchRelayQuery, type FetchRelayQueryOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { decodeFailed } from '../core/transport'

const runtimeMetricsReadQuery = graphql`
  query RuntimeMetricsReadQuery {
    runtimeMetrics {
      __typename
      ... on RuntimeMetricsReady {
        observedAt
        windowMinutes
        bucketMinutes
        attributedEntries
        attributedReadings
        unattributedEntries
        runtimes {
          runtimeId
          entryCount
          readingCount
          errorCount
          totalInputTokens
          totalOutputTokens
          cachedInput {
            inputTokens
            cacheReadTokens
            sampleCount
          }
          p50LatencyMs
          p95LatencyMs
          buckets {
            tsStart
            entryCount
            errorCount
            totalCostUsd
            inputTokens
            outputTokens
            cacheReadTokens
            cachedInput {
              inputTokens
              cacheReadTokens
              sampleCount
            }
          }
        }
      }
      ... on RuntimeMetricsUnavailable {
        cause
      }
    }
  }
`

/** The input and cache reads of the rows that reported both: a cache hit
 *  ratio is `cache_read_tokens / input_tokens` over these pairs only
 *  (`cached_input` on the wire). */
export interface PairedCacheInput {
  readonly input_tokens: number
  readonly cache_read_tokens: number
  readonly sample_count: number
}

/** One bucket of a runtime's history: the turns that ended in it and the
 *  readings that settled in it. Token sums are null when no row in the
 *  bucket reported that count. */
export interface RuntimeMetricBucket {
  readonly ts_start: number
  readonly entry_count: number
  readonly error_count: number
  /** null when a turn in the bucket did not say what it cost. */
  readonly total_cost_usd: number | null
  readonly input_tokens: number | null
  readonly output_tokens: number | null
  readonly cache_read_tokens: number | null
  readonly cached_input: PairedCacheInput | null
}

export interface RuntimeCallMetricRow {
  readonly runtime_id: string
  /** Turns. A turn's requests are its readings. */
  readonly entry_count: number
  readonly reading_count: number
  readonly error_count: number
  readonly total_input_tokens: number | null
  readonly total_output_tokens: number | null
  readonly cached_input: PairedCacheInput | null
  readonly p50_latency_ms: number | null
  readonly p95_latency_ms: number | null
  readonly buckets: readonly RuntimeMetricBucket[]
}

export type RuntimeMetrics24hSnapshot =
  | {
      readonly state: 'ready'
      readonly windowMinutes: number
      /** 0 when the server sent no buckets. */
      readonly bucketMinutes: number
      readonly observedAt: number
      readonly attributedEntries: number
      readonly attributedReadings: number
      readonly unattributedEntries: number
      readonly runtimes: readonly RuntimeCallMetricRow[]
    }
  | {
      readonly state: 'unavailable'
      readonly reason: string
    }

type Wire = RuntimeMetricsReadQuery$data['runtimeMetrics']
type WireRuntime = Extract<Wire, { readonly __typename: 'RuntimeMetricsReady' }>['runtimes'][number]
type WireCachedInput = WireRuntime['cachedInput']

function undecodable(message: string): Result<never, ApiError> {
  return err(decodeFailed(`Query.runtimeMetrics: ${message}`, 'invalid_runtime_metrics'))
}

function cachedInput(wire: WireCachedInput): PairedCacheInput | null {
  if (wire == null) return null
  return {
    input_tokens: wire.inputTokens,
    cache_read_tokens: wire.cacheReadTokens,
    sample_count: wire.sampleCount,
  }
}

function runtimeRow(wire: WireRuntime): RuntimeCallMetricRow {
  return {
    runtime_id: wire.runtimeId,
    entry_count: wire.entryCount,
    reading_count: wire.readingCount,
    error_count: wire.errorCount,
    total_input_tokens: wire.totalInputTokens ?? null,
    total_output_tokens: wire.totalOutputTokens ?? null,
    cached_input: cachedInput(wire.cachedInput),
    p50_latency_ms: wire.p50LatencyMs ?? null,
    p95_latency_ms: wire.p95LatencyMs ?? null,
    buckets: wire.buckets.map((bucket) => ({
      ts_start: bucket.tsStart,
      entry_count: bucket.entryCount,
      error_count: bucket.errorCount,
      total_cost_usd: bucket.totalCostUsd ?? null,
      input_tokens: bucket.inputTokens ?? null,
      output_tokens: bucket.outputTokens ?? null,
      cache_read_tokens: bucket.cacheReadTokens ?? null,
      cached_input: cachedInput(bucket.cachedInput),
    })),
  }
}

export function decodeRuntimeMetrics(wire: Wire): Result<RuntimeMetrics24hSnapshot, ApiError> {
  switch (wire.__typename) {
    case 'RuntimeMetricsReady':
      return ok({
        state: 'ready',
        windowMinutes: wire.windowMinutes,
        bucketMinutes: wire.bucketMinutes,
        observedAt: wire.observedAt,
        attributedEntries: wire.attributedEntries,
        attributedReadings: wire.attributedReadings,
        unattributedEntries: wire.unattributedEntries,
        runtimes: wire.runtimes.map(runtimeRow),
      })
    case 'RuntimeMetricsUnavailable':
      switch (wire.cause) {
        case 'DIRECTORY_UNAVAILABLE':
          return ok({ state: 'unavailable', reason: 'directory_unavailable' })
        case 'FILES_UNREADABLE':
          return ok({ state: 'unavailable', reason: 'files_unreadable' })
        case 'ROWS_INVALID':
          return ok({ state: 'unavailable', reason: 'rows_invalid' })
        default: {
          const cause: '%future added value' = wire.cause
          return undecodable(`알 수 없는 사유입니다(${cause}).`)
        }
      }
    default: {
      const variant: '%other' = wire.__typename
      return undecodable(`알 수 없는 응답입니다(${variant}).`)
    }
  }
}

export async function fetchRuntimeMetrics(
  options: FetchRelayQueryOptions,
): Promise<Result<RuntimeMetrics24hSnapshot, ApiError>> {
  const res = await fetchRelayQuery<RuntimeMetricsReadQuery>(runtimeMetricsReadQuery, {}, options)
  return res.ok ? decodeRuntimeMetrics(res.value.runtimeMetrics) : res
}
