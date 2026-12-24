/**
 * The tokens part of Quotas (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free D7): each hour's input
 * as cache reads, the rest of the input whose rows reported cache reads, and
 * input it cannot divide; the day's totals; and the runtimes ranked by
 * input. Every function here is pure.
 */

import type { PairedCacheInput, RuntimeCallMetricRow, RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'

/** Input tokens in three parts: cache reads, the rest of the input whose
 *  rows reported cache reads, and input whose rows did not. */
export interface InputParts {
  readonly cacheRead: number
  readonly fresh: number
  readonly unsplit: number
  /** The cache reads could not divide the input, so all of it is unsplit. */
  readonly inconsistent: boolean
}

/** How one bucket's input divides. The rows that reported their cache reads
 *  divide into cache read and the rest of their input. The input of rows
 *  that did not report one cannot be divided and stays whole. */
export function inputParts(input: number | null, paired: PairedCacheInput | null): InputParts {
  const total = input ?? 0
  if (paired === null) return { cacheRead: 0, fresh: 0, unsplit: total, inconsistent: false }
  // masc reports every input with its cache reads inside it (RFC
  // runtime-and-infra-screens §2.3). A pair whose cache read exceeds its
  // input, or whose input exceeds the
  // bucket's, cannot be divided either; its input stays whole and is counted.
  if (paired.cache_read_tokens > paired.input_tokens || paired.input_tokens > total) {
    return { cacheRead: 0, fresh: 0, unsplit: total, inconsistent: true }
  }
  return {
    cacheRead: paired.cache_read_tokens,
    fresh: paired.input_tokens - paired.cache_read_tokens,
    unsplit: total - paired.input_tokens,
    inconsistent: false,
  }
}

export interface HourTokens {
  readonly startSec: number
  /** Minutes of this hour inside the window: the full hour except at the
   *  window's two ends. */
  readonly minutes: number
  readonly cacheRead: number
  readonly fresh: number
  readonly unsplit: number
  readonly output: number
  readonly turns: number
  /** Runtimes whose cache reads could not divide this hour's input. */
  readonly undividedRuntimes: number
}

type ReadyMetrics = Extract<RuntimeMetrics24hSnapshot, { readonly state: 'ready' }>

export type HourlyTokens =
  | {
      readonly kind: 'hours'
      readonly bucketMinutes: number
      readonly hours: readonly HourTokens[]
      /** Buckets that fall outside the window's hours. */
      readonly outside: number
    }
  | { readonly kind: 'no_buckets' }

export function hourlyTokens(metrics: ReadyMetrics): HourlyTokens {
  if (metrics.bucketMinutes <= 0 || metrics.observedAt <= 0) return { kind: 'no_buckets' }
  const bucketSec = metrics.bucketMinutes * 60
  const end = metrics.observedAt
  const start = end - metrics.windowMinutes * 60
  const firstStart = Math.floor(start / bucketSec) * bucketSec
  const lastStart = Math.floor(end / bucketSec) * bucketSec
  const count = Math.round((lastStart - firstStart) / bucketSec) + 1
  const hours = Array.from({ length: count }, (_, index) => {
    const startSec = firstStart + index * bucketSec
    const covered = Math.min(startSec + bucketSec, end) - Math.max(startSec, start)
    return {
      startSec,
      minutes: Math.max(0, covered / 60),
      cacheRead: 0,
      fresh: 0,
      unsplit: 0,
      output: 0,
      turns: 0,
      undividedRuntimes: 0,
    }
  })
  let outside = 0
  for (const row of metrics.runtimes) {
    for (const bucket of row.buckets) {
      const index = (bucket.ts_start - firstStart) / bucketSec
      const hour = Number.isInteger(index) ? hours[index] : undefined
      if (hour === undefined) {
        outside += 1
        continue
      }
      const parts = inputParts(bucket.input_tokens, bucket.cached_input)
      hour.cacheRead += parts.cacheRead
      hour.fresh += parts.fresh
      hour.unsplit += parts.unsplit
      hour.output += bucket.output_tokens ?? 0
      hour.turns += bucket.entry_count
      if (parts.inconsistent) hour.undividedRuntimes += 1
    }
  }
  return { kind: 'hours', bucketMinutes: metrics.bucketMinutes, hours, outside }
}

export function hourInput(hour: HourTokens): number {
  return hour.cacheRead + hour.fresh + hour.unsplit
}

function sumOrNull(values: readonly (number | null)[]): number | null {
  let total: number | null = null
  for (const value of values) if (value !== null) total = (total ?? 0) + value
  return total
}

function cacheHitPct(pairs: readonly (PairedCacheInput | null)[]): number | null {
  let input = 0
  let cacheRead = 0
  for (const pair of pairs) {
    if (pair === null) continue
    input += pair.input_tokens
    cacheRead += pair.cache_read_tokens
  }
  return input > 0 ? (cacheRead / input) * 100 : null
}

export interface TokenTotals {
  /** null when no row reported the count. */
  readonly input: number | null
  readonly output: number | null
  /** Cache reads over input, among rows that reported both. */
  readonly cacheHitPct: number | null
  readonly turns: number
  readonly readings: number
  /** Mean input tokens per turn (`null` when input is unreported or turns === 0). */
  readonly avgInputPerTurn: number | null
  /** USD the rows reported; null when no row reported a cost. The usage tab
   *  and Pulse's line both show this sum (D10). */
  readonly costUsd: number | null
}

export function tokenTotals(rows: readonly RuntimeCallMetricRow[]): TokenTotals {
  const input = sumOrNull(rows.map((row) => row.total_input_tokens))
  const turns = rows.reduce((sum, row) => sum + row.entry_count, 0)
  let inputTurns = 0
  for (const row of rows) {
    if (row.total_input_tokens !== null) inputTurns += row.entry_count
  }
  return {
    input,
    output: sumOrNull(rows.map((row) => row.total_output_tokens)),
    cacheHitPct: cacheHitPct(rows.map((row) => row.cached_input)),
    turns,
    readings: rows.reduce((sum, row) => sum + row.reading_count, 0),
    avgInputPerTurn: input !== null && inputTurns > 0 ? input / inputTurns : null,
    costUsd: sumOrNull(rows.map((row) => row.total_cost_usd)),
  }
}

export interface RuntimeTokenRow {
  readonly runtimeId: string
  readonly input: number | null
  readonly parts: InputParts
  readonly output: number | null
  readonly turns: number
  readonly readings: number
  readonly errors: number
  readonly cacheHitPct: number | null
  readonly avgInputPerTurn: number | null
}

export interface RuntimeTokenRanks {
  readonly top: readonly RuntimeTokenRow[]
  readonly rest: readonly RuntimeTokenRow[]
  /** The largest input of all rows: the common scale of the bars. */
  readonly maxInput: number
}

/** How many runtimes the token list shows before it folds the rest. */
export const RUNTIME_RANK_LIMIT = 8

export function rankRuntimesByInput(
  rows: readonly RuntimeCallMetricRow[],
  limit: number = RUNTIME_RANK_LIMIT,
): RuntimeTokenRanks {
  const ranked: RuntimeTokenRow[] = rows.map((row) => ({
    runtimeId: row.runtime_id,
    input: row.total_input_tokens,
    parts: inputParts(row.total_input_tokens, row.cached_input),
    output: row.total_output_tokens,
    turns: row.entry_count,
    readings: row.reading_count,
    errors: row.error_count,
    cacheHitPct: cacheHitPct([row.cached_input]),
    avgInputPerTurn:
      row.total_input_tokens !== null && row.entry_count > 0
        ? row.total_input_tokens / row.entry_count
        : null,
  }))
  // A runtime that reported no input sorts after every one that did.
  ranked.sort((a, b) =>
    (b.input ?? -1) - (a.input ?? -1)
    || b.turns - a.turns
    || a.runtimeId.localeCompare(b.runtimeId))
  return {
    top: ranked.slice(0, limit),
    rest: ranked.slice(limit),
    maxInput: ranked.reduce((max, row) => Math.max(max, row.input ?? 0), 0),
  }
}
