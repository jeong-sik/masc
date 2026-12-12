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
 * - `per_request`: single-request cache hit (`cache_read / input`).
 * - `turn_total`: weighted cache hit across the requests of one official-client
 *   turn (`sum(cache_read) / sum(input)`). Clearly labelled as turn-total scope.
 * - `conversation_cumulative` and `unavailable`: always `null` (never fabricated).
 */

import type uPlot from 'uplot'
import type { TurnRecordEntry, TurnRecordRow } from '../../api/dashboard-turn-records'

export type TurnCacheHitScope = 'per_request' | 'turn_total'
export type TurnCacheHitSeriesScopeKind = TurnCacheHitScope | 'mixed' | null

export interface TurnCacheHitMetric {
  readonly hitPct: number
  readonly scope: TurnCacheHitScope
  readonly cacheRead: number
  readonly cacheCreate: number | null
  readonly inputTokens: number
  readonly outputTokens: number | null
  readonly latencyMs: number | null
}

/** Shared `resourceCache` key for a Keeper's recent `/turn-records` window. */
export function keeperTurnRecordsCacheKey(keeper: string, limit: number): string {
  return `keeper:${keeper}:prompt-turn-records:${limit}`
}

function finiteNonNegative(v: number | undefined | null): number | null {
  return typeof v === 'number' && Number.isFinite(v) && v >= 0 ? v : null
}

/** A reported zero input can still be partitioned, but cannot give a percentage. */
export function measuredCacheCounts(record: TurnRecordEntry) {
  if (record.input_provenance !== 'measured_request') return null
  if (record.usage_scope !== 'per_request' && record.usage_scope !== 'turn_total') {
    return null
  }
  const inputTokens = finiteNonNegative(record.input_tokens)
  const cacheRead = finiteNonNegative(record.cache_read_input_tokens)
  if (inputTokens === null || cacheRead === null || cacheRead > inputTokens) return null
  const cacheCreate = finiteNonNegative(record.cache_creation_input_tokens)
  if (record.cache_creation_input_tokens != null && cacheCreate === null) return null
  if (cacheCreate !== null && cacheCreate > inputTokens - cacheRead) return null

  return {
    hitPct: inputTokens > 0 ? Math.round((cacheRead / inputTokens) * 100) : null,
    scope: record.usage_scope,
    cacheRead,
    cacheCreate,
    inputTokens,
  }
}

export function computeTurnCacheHit(record: TurnRecordEntry | null | undefined): TurnCacheHitMetric | null {
  if (!record) return null
  const counts = measuredCacheCounts(record)
  if (counts === null || counts.hitPct === null) return null
  return {
    ...counts,
    hitPct: counts.hitPct,
    outputTokens: finiteNonNegative(record.output_tokens),
    latencyMs: finiteNonNegative(record.request_latency_ms),
  }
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
  return metric.scope === 'turn_total' ? `Cache ${metric.hitPct}% · 턴` : `Cache ${metric.hitPct}%`
}

export function formatTurnCacheHitTooltip(metric: TurnCacheHitMetric): string {
  const scopeLabel = metric.scope === 'per_request' ? '단일 요청 기준' : '턴 합산 기준'
  const parts = [
    `프롬프트 캐시 히트 ${metric.hitPct}% (${scopeLabel})`,
    `Read ${metric.cacheRead.toLocaleString('en-US')} / Input ${metric.inputTokens.toLocaleString('en-US')}`,
  ]
  if (metric.cacheCreate !== null) {
    parts.push(`Write ${metric.cacheCreate.toLocaleString('en-US')}`)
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
  const ordered = records
    .filter((r) => Number.isFinite(r.ts) && r.ts > 0)
    .sort((a, b) => (a.ts !== b.ts ? a.ts - b.ts : a.absolute_turn - b.absolute_turn))
    .slice(-60)

  const xs: number[] = []
  const ys: (number | null)[] = []
  let weightedRead = 0
  let weightedInput = 0
  let sampleCount = 0
  let hasPerRequest = false
  let hasTurnTotal = false
  let prevX = -Infinity

  for (const r of ordered) {
    const x = r.ts <= prevX ? prevX + 0.001 : r.ts
    prevX = x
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
  const avgHitPct = weightedInput > 0
    ? Math.min(100, Math.max(0, Math.round((weightedRead / weightedInput) * 100)))
    : null
  return { data: [xs, ys], avgHitPct, sampleCount, scopeKind }
}
