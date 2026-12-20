import { failureClasses, type FailureClass } from './tool-failure'
import { isJsonRecord } from './wire-decode'
import { timeWindowSeconds, type TimeWindow } from '../core/time-window'
import { SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from './format-time'

export interface ToolCallCounts {
  readonly call_count: number
  readonly failure_count: number
  readonly deferred_count: number
}

export interface ToolMetricStat extends ToolCallCounts {
  readonly failure_classes: Readonly<Record<FailureClass, number>>
  readonly failure_unclassified_count: number
  readonly total_ms: number
  readonly p50_ms: number | null
  readonly p95_ms: number | null
  readonly max_ms: number | null
}

export interface ToolMetricsSeriesPayload {
  readonly generated_at: number
  readonly window: {
    readonly since: number
    readonly until: number
    readonly bucket: 'hour' | 'day'
    readonly bucket_seconds: number
    readonly utc_offset_min: number
  }
  readonly tool: string | null
  readonly total: ToolMetricStat
  readonly buckets: readonly ({ readonly start: number } & ToolCallCounts)[]
}

export function toolSeriesWindow(win: TimeWindow, utcOffsetMin: number) {
  const bucket = win === '24h' ? 'hour' : 'day'
  return {
    bucket,
    bucketSeconds: bucket === 'hour' ? SECONDS_PER_HOUR : SECONDS_PER_DAY,
    sinceHours: timeWindowSeconds(win) / SECONDS_PER_HOUR,
    utcOffsetMin,
  } as const
}

export type ToolSeriesWindow = ReturnType<typeof toolSeriesWindow>

function count(n: unknown): n is number {
  return typeof n === 'number' && Number.isSafeInteger(n) && n >= 0
}

export function validToolCounts(c: unknown): c is ToolCallCounts {
  return isJsonRecord(c) && count(c.call_count) && count(c.deferred_count) && count(c.failure_count)
    && c.failure_count <= c.call_count - c.deferred_count
}

export function toolFailurePercent(c: ToolCallCounts): number | null {
  const settled = c.call_count - c.deferred_count
  return settled > 0 && validToolCounts(c) ? (c.failure_count / settled) * 100 : null
}

function duration(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
}

/** Counts every invocation. Only measured calls contribute to the percentile. */
export function validToolLatency(calls: number, measured: unknown, p95: unknown): boolean {
  return count(measured) && measured <= calls && (measured === 0 ? p95 === null : duration(p95))
}

export function validToolStat(s: unknown): s is ToolMetricStat {
  if (!isJsonRecord(s) || !validToolCounts(s)) return false
  const { failure_classes: fc, p50_ms: p50, p95_ms: p95, max_ms: peak, total_ms: total } = s
  if (!isJsonRecord(fc) || !duration(total)) return false
  let left = s.failure_count
  for (const name of failureClasses) {
    const n = fc[name]
    if (!count(n) || n > left) return false
    left -= n
  }
  if (left !== s.failure_unclassified_count) return false
  if (s.call_count === 0) return total === 0 && p50 === null && p95 === null && peak === null
  return duration(p50) && duration(p95) && duration(peak)
    && p50 <= p95 && p95 <= peak && peak <= total
}

/** The server returns one row per intersecting bucket, including idle ones.
 * The first and last buckets may be partial. The right edge is exclusive. */
export function matchesToolSeries(
  request: ToolSeriesWindow,
  series: unknown,
): series is ToolMetricsSeriesPayload {
  if (!isJsonRecord(series)) return false
  const { window: w, buckets, total, generated_at } = series
  if (series.tool !== null || !isJsonRecord(w) || !duration(generated_at)
    || w.until !== generated_at || w.since !== w.until - request.sinceHours * SECONDS_PER_HOUR
    || w.bucket !== request.bucket || w.bucket_seconds !== request.bucketSeconds
    || w.utc_offset_min !== request.utcOffsetMin || !Array.isArray(buckets) || !buckets.length
    || !validToolStat(total)) return false

  let { call_count: calls, deferred_count: pending, failure_count: failed } = total
  const offset = w.utc_offset_min * SECONDS_PER_MINUTE
  const width = request.bucketSeconds
  let start = Math.floor((Math.floor(w.since) + offset) / width) * width - offset
  for (const b of buckets) {
    if (!isJsonRecord(b) || b.start !== start || start >= w.until || !validToolCounts(b)) return false
    calls -= b.call_count
    pending -= b.deferred_count
    failed -= b.failure_count
    if (calls < 0 || pending < 0 || failed < 0) return false
    start += width
  }
  return start >= w.until && calls === 0 && pending === 0 && failed === 0
}
