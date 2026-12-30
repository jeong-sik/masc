/**
 * The tokens part of Quotas (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free D7): each hour's input
 * as cache reads, the rest of the input whose rows reported cache reads, and
 * input it cannot divide; the day's totals; and the runtimes ranked by
 * input. Every function here is pure.
 */

import { decodeCachedInput } from '../../lib/cached-input'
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
  if (input === null || paired === null) return { cacheRead: 0, fresh: 0, unsplit: total, inconsistent: false }
  // masc reports every input with its cache reads inside it (RFC
  // runtime-and-infra-screens §2.3). A pair whose cache read exceeds its
  // input, or whose input exceeds the
  // bucket's, cannot be divided either; its input stays whole and is counted.
  if (validPair(paired, input) === null) {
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
  /** `null` when turns ran and none of them reported the count. */
  readonly input: number | null
  /** At least one runtime with turns reported no input count for this hour. */
  readonly inputMissing: boolean
  readonly cacheRead: number
  readonly fresh: number
  readonly unsplit: number
  /** `null` when turns ran and none of them reported the count. */
  readonly output: number | null
  /** Output is reported independently of input. */
  readonly outputMissing: boolean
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
      input: null as number | null,
      inputMissing: false,
      cacheRead: 0,
      fresh: 0,
      unsplit: 0,
      output: null as number | null,
      outputMissing: false,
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
      // A bucket says whether any reading reported a count. It cannot tell
      // which turns within the same runtime reported it.
      if (bucket.entry_count > 0) {
        hour.inputMissing ||= bucket.input_tokens === null
        hour.outputMissing ||= bucket.output_tokens === null
      }
      hour.input = sumOrNull([hour.input, bucket.input_tokens])
      hour.cacheRead += parts.cacheRead
      hour.fresh += parts.fresh
      hour.unsplit += parts.unsplit
      hour.output = sumOrNull([hour.output, bucket.output_tokens])
      hour.turns += bucket.entry_count
      if (parts.inconsistent) hour.undividedRuntimes += 1
    }
  }
  // An hour without a turn used nothing, and that is known.
  for (const hour of hours) {
    if (hour.turns > 0) continue
    hour.input ??= 0
    hour.output ??= 0
  }
  return { kind: 'hours', bucketMinutes: metrics.bucketMinutes, hours, outside }
}

function sumOrNull(values: readonly (number | null)[]): number | null {
  let total: number | null = null
  for (const value of values) if (value !== null) total = (total ?? 0) + value
  return total
}

function validPair(pair: PairedCacheInput | null, input: number | null): PairedCacheInput | null {
  const value = decodeCachedInput(pair)
  if (value === null) return null
  if (input !== null && (!Number.isSafeInteger(input) || value.input_tokens > input)) return null
  return value
}

function cacheHitPct(row: RuntimeCallMetricRow): number | null {
  const pair = validPair(row.cached_input, row.total_input_tokens)
  return pair === null ? null : (pair.cache_read_tokens / pair.input_tokens) * 100
}

/** What the rows cost, added up hour by hour: an hour of a runtime that does
 *  not say what it cost leaves out that hour, not the runtime's whole day.
 *  null when no hour said. It counts what each turn's answer cost; the cost
 *  chart on Usage also counts the requests a turn made before that answer. */
export function reportedCostUsd(rows: readonly RuntimeCallMetricRow[]): number | null {
  return sumOrNull(rows.flatMap((row) => row.buckets.map((bucket) => bucket.total_cost_usd)))
}

export interface TokenTotals {
  /** null when no row reported the count. */
  readonly input: number | null
  readonly output: number | null
  /** Mean input tokens per turn (`null` when input is unreported or turns === 0). */
  readonly avgInputPerTurn: number | null
}

export function tokenTotals(rows: readonly RuntimeCallMetricRow[]): TokenTotals {
  const input = sumOrNull(rows.map((row) => row.total_input_tokens))
  let inputTurns = 0
  for (const row of rows) {
    if (row.total_input_tokens !== null) inputTurns += row.entry_count
  }
  return {
    input,
    output: sumOrNull(rows.map((row) => row.total_output_tokens)),
    avgInputPerTurn: input !== null && inputTurns > 0 ? input / inputTurns : null,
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
    cacheHitPct: cacheHitPct(row),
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
