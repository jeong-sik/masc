import { SECONDS_PER_MINUTE } from '../../lib/format-time'
import type { ModelsMetricsPayload } from './types'

interface OutcomeCounts {
  readonly entry_count: number
  readonly success_count: number
  readonly error_count: number
}

const count = (n: number) => Number.isSafeInteger(n) && n >= 0

// Rested turns are neither success nor error. Ledger-only buckets can
// report spend with zero turns. Both are legitimate observations.
function validOutcomes(m: OutcomeCounts): boolean {
  return count(m.entry_count) && count(m.success_count) && count(m.error_count)
    && m.success_count <= m.entry_count - m.error_count
}

export function matchesModelWindow(
  data: ModelsMetricsPayload,
  expected: { readonly windowMinutes: number; readonly bucketMinutes: number },
): boolean {
  if (data.window_minutes !== expected.windowMinutes || data.bucket_minutes !== expected.bucketMinutes
    || !count(data.total_entries) || !count(data.total_error_entries)) return false
  const width = expected.bucketMinutes * SECONDS_PER_MINUTE
  let entries = data.total_entries
  let errors = data.total_error_entries
  for (const model of data.models) {
    if (!validOutcomes(model) || !model.buckets.length || typeof model.model_id !== 'string') return false
    entries -= model.entry_count
    errors -= model.error_count
    if (entries < 0 || errors < 0) return false
    let turns = model.entry_count
    let succeeded = model.success_count
    let failed = model.error_count
    let previous = -Infinity
    for (const bucket of model.buckets) {
      const t = bucket.ts_start
      if (!Number.isSafeInteger(t) || t % width !== 0 || t <= previous || !validOutcomes(bucket)) return false
      previous = t
      turns -= bucket.entry_count
      succeeded -= bucket.success_count
      failed -= bucket.error_count
      if (turns < 0 || succeeded < 0 || failed < 0) return false
    }
    if (turns !== 0 || succeeded !== 0 || failed !== 0) return false
  }
  return entries === 0 && errors === 0
}

interface AggregatedModelBucket {
  readonly ts: number
  /** Requests to models: a turn's last one and the ones it made before that. */
  readonly entries: number
  /** The sum over the models that reported a cost; null when none did. */
  readonly costUsd: number | null
  /** A model answered here without saying what it cost, so `costUsd` is short of the whole. */
  readonly costShort: boolean
  readonly cacheHitPct: number | null
  readonly cacheReportedSamples: number | null
  readonly cacheExpectedSamples: number | null
  readonly cacheSource: 'paired' | 'legacy_single_model' | 'unreported'
}

export function aggregateModelBuckets(payload: ModelsMetricsPayload | null): readonly AggregatedModelBucket[] {
  if (!payload) return []
  const map = new Map<number, {
    entries: number
    cost: number
    costReports: number
    costShort: boolean
    modelBuckets: number
    pairedInputTokens: number
    pairedCacheReadTokens: number
    pairedSamples: number
    expectedSamples: number
    legacyCacheRatios: number[]
  }>()
  for (const m of payload.models) {
    for (const b of m.buckets) {
      const cur = map.get(b.ts_start) ?? {
        entries: 0,
        cost: 0,
        costReports: 0,
        costShort: false,
        modelBuckets: 0,
        pairedInputTokens: 0,
        pairedCacheReadTokens: 0,
        pairedSamples: 0,
        expectedSamples: 0,
        legacyCacheRatios: [],
      }
      cur.modelBuckets += 1
      cur.entries += b.entry_count
      cur.expectedSamples += Math.max(0, b.success_count ?? b.entry_count)
      if (typeof b.total_cost_usd === 'number' && Number.isFinite(b.total_cost_usd)) {
        cur.cost += b.total_cost_usd
        cur.costReports += 1
      } else if (b.success_count > 0) {
        cur.costShort = true
      }
      if (b.cached_input) {
        cur.pairedInputTokens += b.cached_input.input_tokens
        cur.pairedCacheReadTokens += b.cached_input.cache_read_tokens
        cur.pairedSamples += b.cached_input.sample_count
      } else if (typeof b.cache_hit_ratio === 'number' && Number.isFinite(b.cache_hit_ratio)) {
        // A pre-paired wire can still give a rate for one model bucket.
        cur.legacyCacheRatios.push(Math.min(1, Math.max(0, b.cache_hit_ratio)) * 100)
      }
      map.set(b.ts_start, cur)
    }
  }
  return [...map.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([ts, agg]) => ({
      ts,
      entries: agg.entries,
      costUsd: agg.costReports > 0 ? agg.cost : null,
      costShort: agg.costShort,
      // Paired totals combine exactly across models, including partial
      // telemetry. Old wires lack those totals, so only a single model ratio
      // can be shown without inventing a cross-model weighting.
      cacheHitPct: agg.pairedInputTokens > 0
        ? Number((agg.pairedCacheReadTokens * 100 / agg.pairedInputTokens).toFixed(1))
        : agg.modelBuckets === 1 && agg.legacyCacheRatios.length === 1
          ? Number(agg.legacyCacheRatios[0]!.toFixed(1))
          : null,
      cacheReportedSamples: agg.pairedInputTokens > 0 ? agg.pairedSamples : null,
      cacheExpectedSamples: agg.pairedInputTokens > 0 ? agg.expectedSamples : null,
      cacheSource: agg.pairedInputTokens > 0
        ? 'paired'
        : agg.modelBuckets === 1 && agg.legacyCacheRatios.length === 1
          ? 'legacy_single_model'
          : 'unreported',
    }))
}

export function pairedCacheCoverage(models: ModelsMetricsPayload['models']) {
  let inputTokens = 0
  let cacheReadTokens = 0
  let reportedSamples = 0
  let expectedSamples = 0
  for (const model of models) {
    expectedSamples += Math.max(0, model.success_count ?? model.entry_count)
    const paired = model.cached_input
    if (!paired) continue
    inputTokens += paired.input_tokens
    cacheReadTokens += paired.cache_read_tokens
    reportedSamples += paired.sample_count
  }
  return {
    hitPct: inputTokens > 0 ? Math.min(100, (cacheReadTokens / inputTokens) * 100) : null,
    reportedSamples,
    expectedSamples,
  }
}

/** The window's cost, added up from the same buckets the chart draws. The
 *  server gives a model no total once one of its answers has no cost, and that
 *  would leave out the hours it did report. */
export function reportedCost(buckets: readonly AggregatedModelBucket[]) {
  const priced = buckets.filter((bucket) => bucket.costUsd !== null)
  return {
    usd: priced.length > 0 ? priced.reduce((sum, bucket) => sum + bucket.costUsd!, 0) : null,
    shortBuckets: buckets.filter((bucket) => bucket.costShort).length,
  }
}

export type UsageChartPoint = Pick<AggregatedModelBucket, 'ts' | 'entries' | 'costUsd' | 'cacheHitPct'>

/** Every bucket of the window, oldest first. The server leaves out the ones without a request, and a line drawn
 *  over the gap would show work where there was none: nothing asked and nothing spent is zero, with no hit rate. */
export function wholeWindow(
  buckets: readonly AggregatedModelBucket[],
  window: { readonly windowMinutes: number; readonly bucketMinutes: number },
  readAtSec: number,
): readonly UsageChartPoint[] {
  const width = window.bucketMinutes * SECONDS_PER_MINUTE
  const reported = new Map(buckets.map((bucket) => [bucket.ts, bucket]))
  const startOf = (sec: number) => Math.floor(sec / width) * width
  const starts = new Set(reported.keys())
  for (let ts = startOf(readAtSec - window.windowMinutes * SECONDS_PER_MINUTE); ts <= readAtSec; ts += width) starts.add(ts)
  return [...starts].sort((a, b) => a - b)
    .map((ts) => reported.get(ts) ?? { ts, entries: 0, costUsd: 0, cacheHitPct: null })
}

export function cacheBucketCoverageLabel(buckets: readonly AggregatedModelBucket[]): string {
  const pairedBuckets = buckets.filter((bucket) => bucket.cacheSource === 'paired')
  const legacyBuckets = buckets.filter((bucket) => bucket.cacheSource === 'legacy_single_model').length
  if (pairedBuckets.length > 0) {
    const reported = pairedBuckets.reduce((sum, bucket) => sum + (bucket.cacheReportedSamples ?? 0), 0)
    const expected = pairedBuckets.reduce((sum, bucket) => sum + (bucket.cacheExpectedSamples ?? 0), 0)
    return `샘플 ${reported}/${expected}${legacyBuckets > 0 ? ` · 샘플 수를 모르는 구간 ${legacyBuckets}개` : ''}`
  }
  if (legacyBuckets > 0) return `샘플 수를 모르는 구간 ${legacyBuckets}개`
  return '보고한 샘플 없음'
}
