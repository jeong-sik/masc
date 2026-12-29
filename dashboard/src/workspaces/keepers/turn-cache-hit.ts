/**
 * Per-turn prompt cache hit ratio helpers shared across Keeper Chat,
 * Prompt Time Machine, and Debug Companion.
 *
 * Kept independent from `keeper-debug-companion.ts` so `KeeperChatTab`
 * never eagerly pulls the lazy debug companion chunk.
 *
 * Honesty contract (`lib/types/runtime_usage_scope.mli`):
 * - Only measured input can be paired with cache counters. Estimates, held
 *   context and records predating input provenance have no proven denominator.
 * - `per_request`: the last reported request (`cache_read / input`).
 * - `turn_total`: weighted cache hit across the requests of one official-client
 *   turn (`sum(cache_read) / sum(input)`). Clearly labelled as turn-total scope.
 * - `conversation_cumulative` and `unavailable`: always `null` (never fabricated).
 */

import type uPlot from 'uplot'
import type { TurnRecordEntry, TurnRecordRow } from '../../api/dashboard-turn-records'
import { isCount } from '../../lib/type-guards'
import { formatSharePercent } from '../../lib/format-metrics'
import { turnChartWindow } from './turn-chart-window'

export type TurnCacheHitScope = 'per_request' | 'turn_total'
export type TurnCacheHitSeriesScopeKind = TurnCacheHitScope | 'mixed' | null

export interface TurnCacheHitMetric {
  readonly hitPct: number
  readonly scope: TurnCacheHitScope
  readonly cacheRead: number
  readonly cacheCreate: number | null
  readonly uncachedInput: number | null
  readonly inputTokens: number
  readonly outputTokens: number | null
  readonly latencyMs: number | null
}

/** Shared `resourceCache` key for a Keeper's recent `/turn-records` window. */
export function keeperTurnRecordsCacheKey(keeper: string, limit: number): string {
  return `keeper:${keeper}:prompt-turn-records:${limit}`
}

export function cacheReadPercent(read: number, input: number): number | null {
  if (!isCount(input) || input === 0 || !isCount(read) || read > input) return null
  return (read / input) * 100
}

/** Input already includes reads and writes. Neither output nor block bytes
 * belong in this denominator. A measured empty input still has counts. */
export function cacheInputCounts(record: {
  readonly input_tokens?: number | null
  readonly cache_read_input_tokens?: number | null
  readonly cache_creation_input_tokens?: number | null
}) {
  const inputTokens = record.input_tokens
  const cacheRead = record.cache_read_input_tokens
  const cacheCreate = record.cache_creation_input_tokens ?? null
  if (!isCount(inputTokens) || !isCount(cacheRead) || cacheRead > inputTokens) return null
  if (cacheCreate !== null && (!isCount(cacheCreate) || cacheCreate > inputTokens - cacheRead)) return null

  return {
    cacheRead,
    cacheCreate,
    uncachedInput: cacheCreate === null ? null : inputTokens - cacheRead - cacheCreate,
    inputTokens,
  }
}

export function measuredCacheCounts(record: TurnRecordEntry | null | undefined) {
  if (record?.input_provenance !== 'measured_request') return null
  const scope = record.usage_scope
  if (scope !== 'per_request' && scope !== 'turn_total') return null
  const counts = cacheInputCounts(record)
  if (!counts) return null
  return {
    scope,
    ...counts,
    outputTokens: isCount(record.output_tokens) ? record.output_tokens : null,
    latencyMs: isCount(record.request_latency_ms) ? record.request_latency_ms : null,
  } satisfies Omit<TurnCacheHitMetric, 'hitPct'>
}

export function computeTurnCacheHit(record: TurnRecordEntry | null | undefined): TurnCacheHitMetric | null {
  const measured = measuredCacheCounts(record)
  if (!measured) return null
  const hitPct = cacheReadPercent(measured.cacheRead, measured.inputTokens)
  return hitPct === null ? null : { ...measured, hitPct }
}

export function turnCacheHitPillTone(hitPct: number): 'ok' | 'info' | 'warn' {
  if (hitPct >= 70) return 'ok'
  if (hitPct >= 30) return 'info'
  return 'warn'
}

export function turnCacheHitPromptBadgeTone(hitPct: number): 'added' | 'info' | 'changed' {
  if (hitPct >= 70) return 'added'
  if (hitPct >= 30) return 'info'
  return 'changed'
}

/** Short inline pill label distinguishing `turn_total` from `per_request`. */
export function formatTurnCacheHitChipLabel(metric: TurnCacheHitMetric): string {
  return `Cache ${formatSharePercent(metric.hitPct)} · ${metric.scope === 'turn_total' ? '턴' : '마지막 요청'}`
}

export function formatTurnCacheHitTooltip(metric: TurnCacheHitMetric): string {
  const scopeLabel = metric.scope === 'per_request' ? '마지막 보고 요청' : '클라이언트 턴 합계'
  const parts = [
    `프롬프트 캐시 읽기 ${formatSharePercent(metric.hitPct)} (${scopeLabel})`,
    `Read ${metric.cacheRead.toLocaleString('en-US')} / Input ${metric.inputTokens.toLocaleString('en-US')}`,
  ]
  if (metric.cacheCreate !== null) {
    parts.push(`Write ${metric.cacheCreate.toLocaleString('en-US')}`)
  }
  if (metric.uncachedInput !== null) {
    parts.push(`Uncached ${metric.uncachedInput.toLocaleString('en-US')}`)
  }
  if (metric.outputTokens !== null) {
    parts.push(`Out ${metric.outputTokens.toLocaleString('en-US')}`)
  }
  if (metric.latencyMs !== null) {
    parts.push(`${Math.round(metric.latencyMs)}ms`)
  }
  return parts.join(' · ')
}

export function indexTurnCacheHitsByRef(rows: readonly TurnRecordRow[]): ReadonlyMap<string, TurnCacheHitMetric> {
  const map = new Map<string, TurnCacheHitMetric>()
  for (const row of rows) {
    const ref = row.record.turn_ref
    if (!ref) continue
    const metric = computeTurnCacheHit(row.record)
    if (metric) map.set(ref, metric)
  }
  return map
}

/**
 * Builds 60-turn `uPlot.AlignedData` for Per-Turn Cache Hit % (`0..100`).
 * Orders chronologically by timestamp (post-reset safe) and enforces strictly
 * ascending x values for uPlot. `avgHitPct` always sums cache-read and
 * inclusive-input tokens before dividing, including mixed request/turn scopes.
 * `scopeKind` still records whether the source scopes were mixed.
 */
export function buildTurnCacheHitSeries(records: readonly TurnRecordEntry[]): {
  readonly data: uPlot.AlignedData
  readonly avgHitPct: number | null
  readonly sampleCount: number
  readonly scopeKind: TurnCacheHitSeriesScopeKind
} {
  const xs: number[] = []
  const ys: (number | null)[] = []
  let weightedRead = 0
  let weightedInput = 0
  let sampleCount = 0
  let hasPerRequest = false
  let hasTurnTotal = false

  for (const { x, record: r } of turnChartWindow(records)) {
    const hit = computeTurnCacheHit(r)
    xs.push(x)
    ys.push(hit ? hit.hitPct : null)
    if (hit) {
      weightedRead += hit.cacheRead
      weightedInput += hit.inputTokens
      sampleCount += 1
      if (hit.scope === 'per_request') hasPerRequest = true
      else hasTurnTotal = true
    }
  }

  if (sampleCount === 0) {
    return { data: [[], []], avgHitPct: null, sampleCount: 0, scopeKind: null }
  }
  const scopeKind: TurnCacheHitSeriesScopeKind =
    hasPerRequest && hasTurnTotal
      ? 'mixed'
      : hasPerRequest
        ? 'per_request'
        : 'turn_total'
  const avgHitPct = cacheReadPercent(weightedRead, weightedInput)
  return { data: [xs, ys], avgHitPct, sampleCount, scopeKind }
}
