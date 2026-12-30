import { decodeCachedInput } from '../../lib/cached-input'
import { SECONDS_PER_MINUTE } from '../../lib/format-time'
import type { ModelsMetricsPayload } from './types'

type Outcomes = Pick<ModelsMetricsPayload['models'][number],
  'entry_count' | 'success_count' | 'error_count' | 'unobserved_outcome_count'>

function validOutcomes(row: Outcomes): boolean {
  return [row.entry_count, row.success_count, row.error_count, row.unobserved_outcome_count]
    .every(n => Number.isSafeInteger(n) && n >= 0)
    && row.success_count + row.error_count + row.unobserved_outcome_count <= row.entry_count
}

function measurementCount(row: Outcomes): number {
  return row.success_count + row.unobserved_outcome_count
}

function pairedPercentage(input: number, read: number): number | null {
  if (!Number.isSafeInteger(input) || !Number.isSafeInteger(read)
    || input <= 0 || read < 0 || read > input) return null
  return (read / input) * 100
}

export function matchesModelWindow(
  data: ModelsMetricsPayload,
  expected: { readonly windowMinutes: number; readonly bucketMinutes: number },
): boolean {
  if (data.window_minutes !== expected.windowMinutes || data.bucket_minutes !== expected.bucketMinutes) return false
  const width = expected.bucketMinutes * SECONDS_PER_MINUTE
  let entries = data.total_entries
  let errors = data.total_error_entries
  for (const model of data.models) {
    if (!validOutcomes(model) || !model.buckets.length) return false
    entries -= model.entry_count
    errors -= model.error_count
    if (entries < 0 || errors < 0) return false
    let turns = model.entry_count
    let succeeded = model.success_count
    let failed = model.error_count
    let unobserved = model.unobserved_outcome_count
    let previous = -Infinity
    for (const bucket of model.buckets) {
      const t = bucket.ts_start
      if (!validOutcomes(bucket) || t % width !== 0 || t <= previous) return false
      previous = t
      turns -= bucket.entry_count
      succeeded -= bucket.success_count
      failed -= bucket.error_count
      unobserved -= bucket.unobserved_outcome_count
      if (turns < 0 || succeeded < 0 || failed < 0 || unobserved < 0) return false
    }
    if (turns !== 0 || succeeded !== 0 || failed !== 0 || unobserved !== 0) return false
  }
  return entries === 0 && errors === 0
}

interface AggregatedModelBucket {
  readonly ts: number
  /** Requests to models: a turn's last one and the ones it made before that. */
  readonly entries: number
  /** The sum over the models that reported a cost; null when none did. */
  readonly costUsd: number | null
  /** A successful or ledger-only entry has no price, so `costUsd` is short of the whole. */
  readonly costShort: boolean
  readonly cacheHitPct: number | null
  readonly cacheReportedSamples: number
  readonly cacheExpectedSamples: number
}

export function aggregateModelBuckets(payload: ModelsMetricsPayload | null): readonly AggregatedModelBucket[] {
  if (!payload) return []
  const map = new Map<number, {
    entries: number
    cost: number
    costReports: number
    costShort: boolean
    pairedInputTokens: number
    pairedCacheReadTokens: number
    pairedSamples: number
    expectedSamples: number
  }>()
  for (const m of payload.models) {
    for (const b of m.buckets) {
      const cur = map.get(b.ts_start) ?? {
        entries: 0,
        cost: 0,
        costReports: 0,
        costShort: false,
        pairedInputTokens: 0,
        pairedCacheReadTokens: 0,
        pairedSamples: 0,
        expectedSamples: 0,
      }
      cur.entries += b.entry_count
      cur.expectedSamples += measurementCount(b)
      if (b.total_cost_usd !== null) {
        cur.cost += b.total_cost_usd
        cur.costReports += 1
      } else if (measurementCount(b) > 0) {
        cur.costShort = true
      }
      const paired = decodeCachedInput(b.cached_input)
      if (paired) {
        cur.pairedInputTokens += paired.input_tokens
        cur.pairedCacheReadTokens += paired.cache_read_tokens
        cur.pairedSamples += paired.sample_count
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
      // Paired totals combine exactly across models, including partial telemetry.
      cacheHitPct: pairedPercentage(agg.pairedInputTokens, agg.pairedCacheReadTokens),
      cacheReportedSamples: agg.pairedSamples,
      cacheExpectedSamples: agg.expectedSamples,
    }))
}

export function pairedCacheCoverage(models: ModelsMetricsPayload['models']) {
  let inputTokens = 0
  let cacheReadTokens = 0
  let reportedSamples = 0
  let expectedSamples = 0
  for (const model of models) {
    expectedSamples += measurementCount(model)
    const paired = decodeCachedInput(model.cached_input)
    if (!paired) continue
    inputTokens += paired.input_tokens
    cacheReadTokens += paired.cache_read_tokens
    reportedSamples += paired.sample_count
  }
  return {
    hitPct: pairedPercentage(inputTokens, cacheReadTokens),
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
  const reported = buckets.reduce((sum, bucket) => sum + bucket.cacheReportedSamples, 0)
  const expected = buckets.reduce((sum, bucket) => sum + bucket.cacheExpectedSamples, 0)
  return reported > 0 ? `샘플 ${reported}/${expected}` : '보고한 샘플 없음'
}
