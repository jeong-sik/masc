/**
 * Pure turn economics and 7-day sustainable concurrent Keeper capacity model.
 *
 * All numbers derive strictly from observed ledger metrics (`Query.runtimeMetrics`,
 * `Query.keeperCosts` over 1440 minutes) and provider-reported quota windows
 * (`Query.runtimeAccounts`, `Query.providerUsageHistory`).
 *
 * Quota windows do NOT roll over unused percentage across resets: `computePoolEnvelope`
 * models each window cycle as a bounded interval `[start, end, amountPct]` clipped to
 * `[0, HORIZON_DAYS]` and computes the maximum feasible constant drain rate via binary
 * search with Earliest-Deadline-First (EDF) interval draining.
 */

import {
  formatDurationKo,
  utilizationToPct,
  windowDurationSec,
  type EnrichedQuotaScope,
} from './quota-scope-view'
import type { RuntimeCallMetricRow, RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import type { AccountQuotaRow, ProviderPoolRow } from './quotas-overview-model'
import { inputParts, tokenTotals } from './quotas-tokens-model'
import {
  canonicalizeCurrency,
  isWindowResetElapsed,
  modelGroupLimits,
  type KeeperCostsPayload,
  type ProviderUsageHistoryPoint,
  type ProviderUsageHistoryResponse,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
} from './types'

const SEC_PER_DAY = 86_400
const HORIZON_DAYS = 7
const MIN_CALIBRATION_PCT = 3
const MAX_HISTORY_DELTA_SEC = 36 * 3600
const MIN_ELAPSED_DAYS = 1 / 24
const MIN_ENUMERATED_CYCLE_DAYS = 1 / 24 // Avoid 10k+ events on sub-hour duration_minutes windows
const COMFORTABLE_HEADROOM_RATIO = 1.25
const EDF_BINARY_SEARCH_STEPS = 40
const TIME_EPS = 1e-9
const PRIORITY_STEADY = 1
const PRIORITY_CREDIT = 1
const PRIORITY_EXHAUSTED = 2
const PRIORITY_PRE_RESET = 3

// ── 1턴 평균 토큰 소모 ──

export type TurnEconomics =
  | { readonly kind: 'unavailable'; readonly reason: string }
  | { readonly kind: 'no_turns' }
  | {
      readonly kind: 'ready'
      readonly windowHours: number
      readonly turns: number
      readonly dailyTurns: number
      readonly readings: number
      readonly readingsPerTurn: number
      readonly avgInputPerTurn: number | null
      readonly avgOutputPerTurn: number | null
      readonly avgTotalPerTurn: number | null
      /** Per-turn cache/fresh input averages over rows reporting `total_input_tokens` (null when no paired cache data). */
      readonly avgCacheReadPerTurn: number | null
      readonly avgFreshInputPerTurn: number | null
      readonly avgUnsplitInputPerTurn: number | null
      readonly cacheHitPct: number | null
      readonly activeKeepers24h: number | null
      readonly turnsPerActiveKeeperDay: number | null
    }

export function computeTurnEconomics(
  metrics: RuntimeMetrics24hSnapshot | null,
  keeperCosts: KeeperCostsPayload | null,
): TurnEconomics {
  if (metrics === null) {
    return { kind: 'unavailable', reason: '24시간 호출 기록을 아직 읽지 않았습니다.' }
  }
  if (metrics.state !== 'ready') {
    return { kind: 'unavailable', reason: metrics.reason }
  }
  if (!Number.isFinite(metrics.windowMinutes) || metrics.windowMinutes <= 0) {
    return { kind: 'unavailable', reason: '호출 기록의 조회 창 길이가 유효하지 않습니다.' }
  }
  const totals = tokenTotals(metrics.runtimes)
  if (totals.turns <= 0) {
    return { kind: 'no_turns' }
  }

  const windowMinutes = metrics.windowMinutes
  const windowHours = windowMinutes / 60
  const windowDays = windowMinutes / 1440
  const dailyTurns = totals.turns / windowDays

  let inputTurns = 0
  let outputTurns = 0
  let hasPairedCache = false
  let cacheReadSum = 0
  let freshSum = 0
  let unsplitSum = 0
  for (const row of metrics.runtimes) {
    if (row.total_input_tokens !== null) {
      inputTurns += row.entry_count
      const parts = inputParts(row.total_input_tokens, row.cached_input)
      cacheReadSum += parts.cacheRead
      freshSum += parts.fresh
      unsplitSum += parts.unsplit
      if (row.cached_input !== null && !parts.inconsistent) hasPairedCache = true
    }
    if (row.total_output_tokens !== null) {
      outputTurns += row.entry_count
    }
  }

  const avgInputPerTurn = totals.input !== null && inputTurns > 0 ? totals.input / inputTurns : null
  const avgOutputPerTurn = totals.output !== null && outputTurns > 0 ? totals.output / outputTurns : null
  const avgTotalPerTurn =
    avgInputPerTurn !== null && avgOutputPerTurn !== null
      ? avgInputPerTurn + avgOutputPerTurn
      : avgInputPerTurn ?? avgOutputPerTurn

  // A Keeper with no turn counted and records that did not read may have been
  // active, so one such Keeper leaves the count unknown.
  const activeKeepers24h =
    keeperCosts === null
      || keeperCosts.keepers.some((k) => k.sample_count === 0 && k.records_read !== 'COMPLETE')
      ? null
      : keeperCosts.keepers.filter((k) => k.sample_count > 0).length
  const turnsPerActiveKeeperDay =
    activeKeepers24h !== null && activeKeepers24h > 0
      ? dailyTurns / activeKeepers24h
      : null

  return {
    kind: 'ready',
    windowHours,
    turns: totals.turns,
    dailyTurns,
    readings: totals.readings,
    readingsPerTurn: totals.readings / totals.turns,
    avgInputPerTurn,
    avgOutputPerTurn,
    avgTotalPerTurn,
    avgCacheReadPerTurn: avgInputPerTurn !== null && hasPairedCache ? cacheReadSum / inputTurns : null,
    avgFreshInputPerTurn: avgInputPerTurn !== null && hasPairedCache ? freshSum / inputTurns : null,
    avgUnsplitInputPerTurn: avgInputPerTurn !== null ? unsplitSum / inputTurns : null,
    cacheHitPct: totals.cacheHitPct,
    activeKeepers24h,
    turnsPerActiveKeeperDay,
  }
}

// ── 7일 최소 동시 가동 가능 Keeper ──

export type CalibrationSource =
  | 'bucket_overlap'
  | 'history_delta'
  | 'elapsed_burn'
  | 'unmetered'
  | 'credit_spend'
  | 'exhausted'
  | 'uncalibrated'

export interface PoolCapacityContribution {
  readonly poolId: string
  readonly title: string
  readonly calibration: CalibrationSource
  readonly safeDailyTurns: number | null
}

export type CapacityPosture = 'comfortable' | 'tight' | 'over_pace' | 'turns_only'

export type SevenDayKeeperCapacity =
  | { readonly kind: 'unavailable'; readonly reason: string }
  | { readonly kind: 'no_turns' }
  | {
      readonly kind: 'uncalibrated'
      readonly usablePoolCount: number
      readonly sevenDayWindowUnits: number
      readonly reason: string
    }
  | {
      readonly kind: 'ready'
      readonly safeDailyTurns: number
      readonly safeDailyTokens: number | null
      readonly currentDailyTurns: number
      readonly minConcurrentKeepers: number | null
      readonly activeKeepers24h: number | null
      readonly uncalibratedUsablePoolCount: number
      readonly posture: CapacityPosture
      readonly bottleneckSummary: string
      readonly pools: readonly PoolCapacityContribution[]
    }

interface SelectedWindow {
  readonly account: AccountQuotaRow
  readonly window: ProviderUsageWindow
  readonly durationSec: number
  readonly durationDays: number
  readonly usedPct: number
  readonly remNowPct: number
  readonly resetElapsed: boolean
  readonly availFromDays: number
}

interface SupplyInterval {
  readonly start: number
  readonly end: number
  readonly amount: number
}

function isFinitePositive(value: number | null | undefined): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
}

function historyKindOfWindowKind(kind: ProviderUsageWindowKind): string {
  switch (kind.kind) {
    case 'five_hour':
      return 'five_hour'
    case 'seven_day':
      return 'seven_day'
    case 'duration_minutes':
      return `duration_${kind.minutes}m`
    case 'own_limit':
    case 'provider_label':
      return `provider:${kind.label}`
  }
}

/** The server holds the account with no rest left: it does not come back on
 *  a clock (a missing or refused key, an undated refusal, a failure mark). */
function isHeldWithoutClock(account: AccountQuotaRow): boolean {
  const u = account.enriched.usability
  return u.kind === 'held_back' && u.standing.until === null
}

function selectPrimaryGatingWindow(
  account: AccountQuotaRow,
  nowUnix: number,
): SelectedWindow | null {
  if (isHeldWithoutClock(account)) return null

  const candidates: Array<{
    window: ProviderUsageWindow
    durationSec: number
    usedPct: number
    remNowPct: number
    resetElapsed: boolean
  }> = []

  const windows = account.enriched.scope.windows
  const groups = modelGroupLimits(windows, nowUnix)
  for (const w of windows) {
    if (groups && !groups.relevant.has(w)) continue
    if (w.role !== 'gates_model_calls') continue
    if (w.utilization.unit !== 'percent' && w.utilization.unit !== 'fraction') continue
    const durationSec = windowDurationSec(w.window)
    if (durationSec === null || durationSec <= 0) continue
    const elapsed = isWindowResetElapsed(w, nowUnix)
    if (groups && elapsed) continue
    const rawUsed = utilizationToPct(w.utilization)
    if (rawUsed === null && !elapsed) continue
    const usedPct = elapsed ? 0 : Math.max(0, Math.min(100, rawUsed ?? 0))
    const remNowPct = elapsed ? 100 : Math.max(0, 100 - usedPct)
    candidates.push({ window: w, durationSec, usedPct, remNowPct, resetElapsed: elapsed })
  }

  if (candidates.length === 0) return null

  // Hybrid credit/overage accounts whose gating windows are all spent remain usable via credit/overage:
  // let them fall through to the credit/unmetered branch instead of treating them as 0%.
  const unspent = candidates.filter((c) => c.remNowPct > 0)
  const usabilityKind = account.enriched.usability.kind
  if (
    account.isUsable
    && unspent.length === 0
    && (usabilityKind === 'usable_credit' || usabilityKind === 'usable_overage')
  ) {
    return null
  }

  // For usable per-model sources (e.g. antigravity.usage where one model family is spent while others
  // remain open), pick among the unspent gating windows.
  const activePool = account.isUsable && unspent.length > 0 ? unspent : candidates
  const multiDay = activePool.filter((c) => c.durationSec >= SEC_PER_DAY)
  const pool = multiDay.length > 0 ? multiDay : activePool
  pool.sort((a, b) => a.remNowPct - b.remNowPct || b.durationSec - a.durationSec)
  const picked = pool[0]!

  const availFromDays =
    !account.isUsable && isFinitePositive(account.soonestRecoveryAt) && account.soonestRecoveryAt > nowUnix
      ? (account.soonestRecoveryAt - nowUnix) / SEC_PER_DAY
      : !account.isUsable
        ? HORIZON_DAYS
        : 0

  return {
    account,
    window: picked.window,
    durationSec: picked.durationSec,
    durationDays: picked.durationSec / SEC_PER_DAY,
    usedPct: picked.usedPct,
    remNowPct: picked.remNowPct,
    resetElapsed: picked.resetElapsed,
    availFromDays,
  }
}

interface EnvelopeResult {
  readonly safePctPerDay: number
  readonly bottleneckKind: 'exhausted_now' | 'pre_reset' | 'steady_regen' | 'horizon_total'
  readonly bottleneckSec: number | null
}

/** Test whether constant rate `rate` (%/day) can be sustained continuously across `[0, HORIZON_DAYS]`
 *  using Earliest-Deadline-First draining over non-rolling supply intervals. */
function checkEdfFeasibility(
  rate: number,
  intervals: readonly SupplyInterval[],
  breakpoints: readonly number[],
  continuousSteadyRateAfter: number,
  continuousStartDay: number,
): { readonly feasible: boolean; readonly failDay: number | null } {
  const remaining = intervals.map((iv) => iv.amount)
  for (let i = 0; i < breakpoints.length - 1; i++) {
    const t0 = breakpoints[i]!
    const t1 = breakpoints[i + 1]!
    const dt = t1 - t0
    if (dt <= TIME_EPS) continue
    let need = rate * dt
    if (continuousSteadyRateAfter > 0 && t0 + TIME_EPS >= continuousStartDay) {
      need = Math.max(0, need - continuousSteadyRateAfter * dt)
    }
    if (need <= TIME_EPS) continue
    // Intervals are pre-sorted by ascending `end` (EDF order).
    for (let j = 0; j < intervals.length && need > TIME_EPS; j++) {
      const iv = intervals[j]!
      if (remaining[j]! <= TIME_EPS) continue
      if (iv.start <= t0 + TIME_EPS && iv.end + TIME_EPS >= t1) {
        const take = Math.min(remaining[j]!, need)
        remaining[j] = remaining[j]! - take
        need -= take
      }
    }
    if (need > 1e-6) {
      return { feasible: false, failDay: t1 }
    }
  }
  return { feasible: true, failDay: null }
}

/** Exact non-rolling constant-rate envelope for a cohort of windows sharing `durationDays`. */
export function computePoolEnvelope(
  selected: readonly SelectedWindow[],
  nowUnix: number,
): EnvelopeResult {
  let steadyPctPerDay = 0
  let cAtZero = 0
  let firstFutureStartDay: number | null = null
  const intervals: SupplyInterval[] = []
  let subHourSteadyRate = 0
  let subHourStartDay = HORIZON_DAYS

  for (const s of selected) {
    steadyPctPerDay += 100 / s.durationDays

    let firstResetDay: number | null = null
    if (s.resetElapsed) {
      firstResetDay = s.durationDays
    } else if (isFinitePositive(s.window.resets_at) && s.window.resets_at > nowUnix) {
      firstResetDay = (s.window.resets_at - nowUnix) / SEC_PER_DAY
    }

    // Current cycle interval: unspent quota EXPIRES at `currentEnd` (never rolls over).
    const currentEnd = firstResetDay !== null ? Math.min(HORIZON_DAYS, firstResetDay) : HORIZON_DAYS
    const currentStart = Math.max(0, s.availFromDays)
    if (currentStart + TIME_EPS < currentEnd && s.remNowPct > 0) {
      intervals.push({ start: currentStart, end: currentEnd, amount: s.remNowPct })
      if (currentStart <= TIME_EPS) cAtZero += s.remNowPct
      else if (firstFutureStartDay === null || currentStart < firstFutureStartDay) {
        firstFutureStartDay = currentStart
      }
    }

    // Future reset cycles clamped to `[max(t, availFromDays), min(HORIZON_DAYS, t + durationDays)]`.
    if (firstResetDay !== null && firstResetDay > 0 && firstResetDay < HORIZON_DAYS) {
      if (s.durationDays < MIN_ENUMERATED_CYCLE_DAYS) {
        // Sub-hour repeating cycle: avoid tens of thousands of tiny intervals.
        const activeFrom = Math.max(firstResetDay, s.availFromDays)
        if (activeFrom < HORIZON_DAYS) {
          subHourSteadyRate += 100 / s.durationDays
          subHourStartDay = Math.min(subHourStartDay, activeFrom)
          if (firstFutureStartDay === null || activeFrom < firstFutureStartDay) {
            firstFutureStartDay = activeFrom
          }
        }
      } else {
        for (let t = firstResetDay; t < HORIZON_DAYS - TIME_EPS; t += s.durationDays) {
          const ivStart = Math.max(t, s.availFromDays)
          const ivEnd = Math.min(HORIZON_DAYS, t + s.durationDays)
          if (ivStart + TIME_EPS < ivEnd) {
            intervals.push({ start: ivStart, end: ivEnd, amount: 100 })
            if (firstFutureStartDay === null || ivStart < firstFutureStartDay) {
              firstFutureStartDay = ivStart
            }
          }
        }
      }
    }
  }

  if (cAtZero <= TIME_EPS) {
    return {
      safePctPerDay: 0,
      bottleneckKind: 'exhausted_now',
      bottleneckSec: firstFutureStartDay !== null ? firstFutureStartDay * SEC_PER_DAY : null,
    }
  }

  // Sort intervals by ascending deadline `end` (EDF order).
  intervals.sort((a, b) => a.end - b.end || a.start - b.start)

  const pointSet = new Set<number>([0, HORIZON_DAYS])
  for (const iv of intervals) {
    pointSet.add(iv.start)
    pointSet.add(iv.end)
  }
  if (subHourSteadyRate > 0 && subHourStartDay < HORIZON_DAYS) {
    pointSet.add(subHourStartDay)
  }
  const rawPoints = [...pointSet].sort((a, b) => a - b)
  const breakpoints: number[] = []
  for (const pt of rawPoints) {
    const prev = breakpoints[breakpoints.length - 1]
    if (prev === undefined || pt - prev > 1e-7) breakpoints.push(pt)
  }

  // Fast path: if full steady-state regeneration rate is feasible, steady regen bounds the pool.
  const fullCheck = checkEdfFeasibility(steadyPctPerDay, intervals, breakpoints, subHourSteadyRate, subHourStartDay)
  if (fullCheck.feasible) {
    return {
      safePctPerDay: Math.max(0, steadyPctPerDay),
      bottleneckKind: 'steady_regen',
      bottleneckSec: null,
    }
  }

  let lo = 0
  let hi = steadyPctPerDay
  let failDay: number | null = fullCheck.failDay
  for (let step = 0; step < EDF_BINARY_SEARCH_STEPS; step++) {
    const mid = (lo + hi) / 2
    const check = checkEdfFeasibility(mid, intervals, breakpoints, subHourSteadyRate, subHourStartDay)
    if (check.feasible) {
      lo = mid
    } else {
      hi = mid
      failDay = check.failDay
    }
  }

  if (failDay !== null && failDay < HORIZON_DAYS - 1e-5) {
    return {
      safePctPerDay: Math.max(0, lo),
      bottleneckKind: 'pre_reset',
      bottleneckSec: failDay * SEC_PER_DAY,
    }
  }

  return {
    safePctPerDay: Math.max(0, lo),
    bottleneckKind: 'horizon_total',
    bottleneckSec: HORIZON_DAYS * SEC_PER_DAY,
  }
}

function sumRuntimeTurns(
  runtimeIds: readonly string[],
  metricById: ReadonlyMap<string, RuntimeCallMetricRow>,
): number {
  let sum = 0
  for (const id of runtimeIds) {
    const row = metricById.get(id)
    if (row !== undefined) sum += row.entry_count
  }
  return sum
}

function sumRuntimeCost(
  runtimeIds: readonly string[],
  metricById: ReadonlyMap<string, RuntimeCallMetricRow>,
): number | null {
  let sum: number | null = null
  for (const id of runtimeIds) {
    const row = metricById.get(id)
    if (row !== undefined && row.total_cost_usd !== null && Number.isFinite(row.total_cost_usd)) {
      sum = (sum ?? 0) + row.total_cost_usd
    }
  }
  return sum
}

/** Proportional turn count across buckets overlapping `[startSec, endSec]`. */
function sumBucketTurnsInRange(
  runtimeIds: readonly string[],
  metricById: ReadonlyMap<string, RuntimeCallMetricRow>,
  bucketSec: number,
  startSec: number,
  endSec: number,
): number {
  if (bucketSec <= 0 || endSec <= startSec) return 0
  let total = 0
  for (const rtId of runtimeIds) {
    const row = metricById.get(rtId)
    if (row === undefined) continue
    for (const bucket of row.buckets) {
      if (!Number.isFinite(bucket.ts_start)) continue
      const bStart = bucket.ts_start
      const bEnd = bStart + bucketSec
      const overlap = Math.min(bEnd, endSec) - Math.max(bStart, startSec)
      if (overlap > 0) {
        total += bucket.entry_count * (overlap / bucketSec)
      }
    }
  }
  return total
}

function calibrateTurnsPerPct(
  selected: readonly SelectedWindow[],
  metrics: Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }>,
  metricById: ReadonlyMap<string, RuntimeCallMetricRow>,
  historyPoints: readonly ProviderUsageHistoryPoint[],
): { readonly source: 'bucket_overlap' | 'history_delta' | 'elapsed_burn'; readonly turnsPerPct: number } | null {
  if (!Number.isFinite(metrics.windowMinutes) || metrics.windowMinutes <= 0) return null
  const windowSec = metrics.windowMinutes * 60
  const hasBuckets = metrics.bucketMinutes > 0 && Number.isFinite(metrics.observedAt) && metrics.observedAt > 0
  const bucketSec = hasBuckets ? metrics.bucketMinutes * 60 : 0
  const metricsStart = hasBuckets ? metrics.observedAt - windowSec : 0

  // Tier 1: Direct in-window hourly bucket overlap (strictly contained in metrics window,
  // with boundary buckets weighted proportionally to overlap).
  if (hasBuckets) {
    let matchedTurns = 0
    let matchedPct = 0
    for (const s of selected) {
      if (
        s.resetElapsed
        || s.usedPct < MIN_CALIBRATION_PCT
        || !isFinitePositive(s.window.resets_at)
        || !Number.isFinite(s.window.observed_at)
      ) {
        continue
      }
      const windowStart = s.window.resets_at - s.durationSec
      if (windowStart < metricsStart) continue
      const obsEnd = Math.min(s.window.observed_at, metrics.observedAt)
      const scopeTurns = sumBucketTurnsInRange(
        s.account.enriched.scope.runtime_ids,
        metricById,
        bucketSec,
        windowStart,
        obsEnd,
      )
      if (scopeTurns > 0) {
        matchedTurns += scopeTurns
        matchedPct += s.usedPct
      }
    }
    if (matchedTurns > 0 && matchedPct > 0) {
      return { source: 'bucket_overlap', turnsPerPct: matchedTurns / matchedPct }
    }
  }

  // Tier 2: Usage history delta on the same reset cycle within 36h.
  // Uses exact overlapping buckets when `[pt.observed_at, observed_at]` lies within metrics buckets.
  if (historyPoints.length > 0) {
    let deltaTurns = 0
    let deltaPctSum = 0
    for (const s of selected) {
      if (
        s.resetElapsed
        || !isFinitePositive(s.window.resets_at)
        || !Number.isFinite(s.window.observed_at)
      ) {
        continue
      }
      const kindKey = historyKindOfWindowKind(s.window.window)
      const scopeTurnsWindow = sumRuntimeTurns(s.account.enriched.scope.runtime_ids, metricById)
      if (scopeTurnsWindow <= 0) continue

      const priorCandidates = historyPoints
        .filter((pt) =>
          pt.scope_id === s.account.scopeId
          && pt.kind === kindKey
          && pt.limit_id === s.window.limit_id
          && pt.resets_at === s.window.resets_at
          && Number.isFinite(pt.observed_at)
          && pt.observed_at < s.window.observed_at
          && s.window.observed_at - pt.observed_at <= MAX_HISTORY_DELTA_SEC,
        )
        .sort((a, b) => b.observed_at - a.observed_at)

      for (const pt of priorCandidates) {
        const prevPct = utilizationToPct(pt.utilization)
        if (prevPct === null) continue
        const dPct = s.usedPct - prevPct
        const dSec = s.window.observed_at - pt.observed_at
        if (dPct >= MIN_CALIBRATION_PCT && dSec > 0) {
          const exactTurns =
            hasBuckets && pt.observed_at >= metricsStart && s.window.observed_at <= metrics.observedAt
              ? sumBucketTurnsInRange(
                  s.account.enriched.scope.runtime_ids,
                  metricById,
                  bucketSec,
                  pt.observed_at,
                  s.window.observed_at,
                )
              : scopeTurnsWindow * (dSec / windowSec)
          if (exactTurns > 0) {
            deltaTurns += exactTurns
            deltaPctSum += dPct
            break
          }
        }
      }
    }
    if (deltaTurns > 0 && deltaPctSum > 0) {
      return { source: 'history_delta', turnsPerPct: deltaTurns / deltaPctSum }
    }
  }

  // Tier 3: Elapsed window burn rate vs observed turns on the SAME active scopes only.
  // Never cross-divide one account's turns by another exhausted account's older cycle burn.
  const windowDays = windowSec / SEC_PER_DAY
  let activeBurnPctPerDay = 0
  let activeDailyTurns = 0
  for (const s of selected) {
    if (
      s.resetElapsed
      || s.usedPct <= 0
      || !isFinitePositive(s.window.resets_at)
      || !Number.isFinite(s.window.observed_at)
    ) {
      continue
    }
    const scopeTurns = sumRuntimeTurns(s.account.enriched.scope.runtime_ids, metricById)
    if (scopeTurns <= 0) continue
    const windowStart = s.window.resets_at - s.durationSec
    const elapsedSec = Math.min(s.durationSec, Math.max(0, s.window.observed_at - windowStart))
    if (elapsedSec <= 0) continue
    const elapsedDays = Math.max(elapsedSec / SEC_PER_DAY, MIN_ELAPSED_DAYS)
    activeBurnPctPerDay += s.usedPct / elapsedDays
    activeDailyTurns += scopeTurns / windowDays
  }
  if (activeDailyTurns > 0 && activeBurnPctPerDay > 0) {
    return { source: 'elapsed_burn', turnsPerPct: activeDailyTurns / activeBurnPctPerDay }
  }

  return null
}

function bottleneckNoteOf(poolTitle: string, env: EnvelopeResult): string {
  switch (env.bottleneckKind) {
    case 'exhausted_now':
      return env.bottleneckSec !== null
        ? `${poolTitle} 전체 소진 (${formatDurationKo(env.bottleneckSec)} 후 복구)`
        : `${poolTitle} 전체 소진`
    case 'pre_reset':
      return env.bottleneckSec !== null
        ? `${poolTitle} ${formatDurationKo(env.bottleneckSec)} 후 리셋 전 구간`
        : `${poolTitle} 리셋 전 구간`
    case 'steady_regen':
      return `${poolTitle} 7일 재생 한도`
    case 'horizon_total':
      return `${poolTitle} 현재 잔여 한도`
  }
}

/** Remaining USD for a single account: intersects org `credit_balance` with key `usd` cap
 *  (matching `classifyQuotaScope` — a key spend limit constrains org balance rather than adding to it). */
function accountRemainingUsd(acc: AccountQuotaRow, nowUnix: number): number | null {
  let orgBalance: number | null = null
  let keyCapRemaining: number | null = null
  for (const w of acc.enriched.scope.windows) {
    if (isWindowResetElapsed(w, nowUnix)) continue
    const u = w.utilization
    if (u.unit === 'credit_balance' && canonicalizeCurrency(u.currency) === 'USD') {
      orgBalance = (orgBalance ?? 0) + Math.max(0, u.remaining)
    } else if (u.unit === 'usd' && u.limit !== null && Number.isFinite(u.limit) && u.limit > 0) {
      const rem = Math.max(0, u.limit - u.value)
      keyCapRemaining = keyCapRemaining === null ? rem : Math.min(keyCapRemaining, rem)
    }
  }
  if (orgBalance !== null && keyCapRemaining !== null) {
    return Math.min(orgBalance, keyCapRemaining)
  }
  return orgBalance ?? keyCapRemaining
}

export function computeSevenDayCapacity(params: {
  readonly pools: readonly ProviderPoolRow[]
  readonly silentScopes?: readonly EnrichedQuotaScope[]
  readonly metrics: Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }> | null
  readonly history: ProviderUsageHistoryResponse | null
  readonly economics: TurnEconomics
  readonly nowUnix: number
}): SevenDayKeeperCapacity {
  const { pools, silentScopes = [], metrics, history, economics, nowUnix } = params

  if (metrics === null || economics.kind === 'unavailable') {
    return {
      kind: 'unavailable',
      reason: economics.kind === 'unavailable' ? economics.reason : '24시간 호출 기록이 없습니다.',
    }
  }
  if (!Number.isFinite(metrics.windowMinutes) || metrics.windowMinutes <= 0) {
    return { kind: 'unavailable', reason: '호출 기록의 조회 창 길이가 유효하지 않습니다.' }
  }
  if (economics.kind === 'no_turns') {
    return { kind: 'no_turns' }
  }

  const windowDays = metrics.windowMinutes / 1440
  const metricById = new Map(metrics.runtimes.map((row) => [row.runtime_id, row]))
  const historyPoints = history?.state === 'ready' ? history.points : []
  const contributions: PoolCapacityContribution[] = []
  let sevenDayWindowUnits = 0
  let totalSafeDailyTurns = 0
  let positiveCalibratedCount = 0
  let exhaustedPoolCount = 0
  let uncalibratedUsablePoolCount = 0
  let tightest: { readonly note: string; readonly priority: number; readonly sec: number } | null = null

  const considerBottleneck = (note: string, priority: number, sec: number | null) => {
    const cmpSec = sec ?? Number.POSITIVE_INFINITY
    if (
      tightest === null
      || priority > tightest.priority
      || (priority === tightest.priority && cmpSec < tightest.sec)
    ) {
      tightest = { note, priority, sec: cmpSec }
    }
  }

  for (const pool of pools) {
    const selected = pool.accounts
      .map((acc) => selectPrimaryGatingWindow(acc, nowUnix))
      .filter((s): s is SelectedWindow => s !== null)

    if (selected.length > 0) {
      for (const s of selected) {
        if (s.durationSec >= SEC_PER_DAY) sevenDayWindowUnits += s.remNowPct / 100
      }

      // Partition accounts by matching `durationSec` so 5h % and 7d % are NEVER added together.
      const byDuration = new Map<number, SelectedWindow[]>()
      for (const s of selected) {
        const list = byDuration.get(s.durationSec)
        if (list !== undefined) list.push(s)
        else byDuration.set(s.durationSec, [s])
      }

      let poolSafeTurns = 0
      let poolCalibrated = false
      let poolAllExhausted = true
      let poolSource: CalibrationSource = 'uncalibrated'

      for (const cohort of byDuration.values()) {
        const env = computePoolEnvelope(cohort, nowUnix)
        const note = bottleneckNoteOf(pool.title, env)
        if (env.safePctPerDay <= 0) {
          considerBottleneck(note, PRIORITY_EXHAUSTED, env.bottleneckSec)
          continue
        }
        poolAllExhausted = false
        const cal = calibrateTurnsPerPct(cohort, metrics, metricById, historyPoints)
        if (cal !== null) {
          poolSafeTurns += env.safePctPerDay * cal.turnsPerPct
          poolCalibrated = true
          poolSource = cal.source
          const prio = env.bottleneckKind === 'pre_reset' ? PRIORITY_PRE_RESET : PRIORITY_STEADY
          considerBottleneck(note, prio, env.bottleneckSec)
        }
      }

      if (poolAllExhausted) {
        exhaustedPoolCount += 1
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: 'exhausted',
          safeDailyTurns: 0,
        })
      } else if (poolCalibrated) {
        positiveCalibratedCount += 1
        totalSafeDailyTurns += poolSafeTurns
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: poolSource,
          safeDailyTurns: poolSafeTurns,
        })
      } else {
        uncalibratedUsablePoolCount += 1
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: 'uncalibrated',
          safeDailyTurns: null,
        })
      }
      continue
    }

    // Usable credit / USD / overage / unlimited pool without a `%` bottleneck window
    if (pool.status !== 'exhausted') {
      const poolRuntimeIds = new Set<string>()
      for (const acc of pool.accounts) {
        if (!acc.isUsable) continue
        for (const id of acc.enriched.scope.runtime_ids) poolRuntimeIds.add(id)
      }
      const rtList = [...poolRuntimeIds]
      const poolDailyTurns = sumRuntimeTurns(rtList, metricById) / windowDays
      if (poolDailyTurns <= 0) {
        if (pool.accounts.some((a) => a.status === 'reset_ready' || a.status === 'credit')) {
          uncalibratedUsablePoolCount += 1
          contributions.push({
            poolId: pool.poolId,
            title: pool.title,
            calibration: 'uncalibrated',
            safeDailyTurns: null,
          })
        }
        continue
      }

      let hasUnlimited = false
      let totalRemainingUsd: number | null = null
      for (const acc of pool.accounts) {
        if (!acc.isUsable) continue
        if (acc.enriched.scope.windows.some((w) => w.utilization.unit === 'credit_unlimited')) {
          hasUnlimited = true
        }
        const remUsd = accountRemainingUsd(acc, nowUnix)
        if (remUsd !== null) totalRemainingUsd = (totalRemainingUsd ?? 0) + remUsd
      }

      const rawCost = sumRuntimeCost(rtList, metricById)
      const dailyCost = rawCost !== null ? rawCost / windowDays : null
      if (hasUnlimited) {
        positiveCalibratedCount += 1
        totalSafeDailyTurns += poolDailyTurns
        considerBottleneck(`${pool.title} 무제한 크레딧`, PRIORITY_CREDIT, null)
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: 'unmetered',
          safeDailyTurns: poolDailyTurns,
        })
      } else if (totalRemainingUsd !== null && dailyCost !== null && dailyCost > 0) {
        // Exact 7-day sustainable daily turns from remaining USD at observed cost/turn (no 1x clamp).
        const safeTurns = poolDailyTurns * (totalRemainingUsd / (dailyCost * HORIZON_DAYS))
        positiveCalibratedCount += 1
        totalSafeDailyTurns += safeTurns
        considerBottleneck(`${pool.title} 크레딧 잔액 기준`, PRIORITY_CREDIT, null)
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: 'credit_spend',
          safeDailyTurns: safeTurns,
        })
      } else {
        uncalibratedUsablePoolCount += 1
        contributions.push({
          poolId: pool.poolId,
          title: pool.title,
          calibration: 'uncalibrated',
          safeDailyTurns: null,
        })
      }
    }
  }

  // Include active local-only scopes folded into `silent` (no remote quota limit).
  let localDailyTurns = 0
  for (const s of silentScopes) {
    if (!s.isLocalOnly || !s.isUsable) continue
    localDailyTurns += sumRuntimeTurns(s.scope.runtime_ids, metricById) / windowDays
  }
  if (localDailyTurns > 0) {
    positiveCalibratedCount += 1
    totalSafeDailyTurns += localDailyTurns
    considerBottleneck('로컬 모델 실행', PRIORITY_CREDIT, null)
    contributions.push({
      poolId: 'local:silent',
      title: '로컬 모델',
      calibration: 'unmetered',
      safeDailyTurns: localDailyTurns,
    })
  }

  // Do NOT report a fake `0` when some pool is exhausted while other usable pools are simply uncalibrated.
  if (positiveCalibratedCount === 0) {
    if (exhaustedPoolCount > 0 && uncalibratedUsablePoolCount === 0 && pools.every((p) => p.status === 'exhausted')) {
      return {
        kind: 'ready',
        safeDailyTurns: 0,
        safeDailyTokens: economics.avgTotalPerTurn !== null ? 0 : null,
        currentDailyTurns: economics.dailyTurns,
        minConcurrentKeepers: economics.activeKeepers24h !== null && economics.activeKeepers24h > 0 ? 0 : null,
        activeKeepers24h: economics.activeKeepers24h,
        uncalibratedUsablePoolCount: 0,
        posture: 'over_pace',
        bottleneckSummary: tightest !== null ? (tightest as { note: string }).note : '모든 한도 풀 소진',
        pools: contributions,
      }
    }
    return {
      kind: 'uncalibrated',
      usablePoolCount: pools.filter((p) => p.status !== 'exhausted').length,
      sevenDayWindowUnits,
      reason: '창 사용률 변화와 턴 기록이 겹치는 표본이 아직 없습니다.',
    }
  }

  const safeDailyTurns = Math.max(0, totalSafeDailyTurns)
  const currentDailyTurns = economics.dailyTurns
  const safeDailyTokens =
    economics.avgTotalPerTurn !== null ? safeDailyTurns * economics.avgTotalPerTurn : null

  // Multiply before dividing to avoid IEEE-754 off-by-one floor errors at exact parity (e.g. 29 / (29/7)).
  const minConcurrentKeepers =
    economics.activeKeepers24h !== null && economics.activeKeepers24h > 0 && currentDailyTurns > 0
      ? Math.floor((safeDailyTurns * economics.activeKeepers24h) / currentDailyTurns)
      : null

  let posture: CapacityPosture
  if (safeDailyTurns <= 0 && currentDailyTurns > 0) {
    posture = 'over_pace'
  } else if (minConcurrentKeepers === null) {
    posture = 'turns_only'
  } else if (safeDailyTurns < currentDailyTurns) {
    posture = 'over_pace'
  } else if (safeDailyTurns < currentDailyTurns * COMFORTABLE_HEADROOM_RATIO) {
    posture = 'tight'
  } else {
    posture = 'comfortable'
  }

  return {
    kind: 'ready',
    safeDailyTurns,
    safeDailyTokens,
    currentDailyTurns,
    minConcurrentKeepers,
    activeKeepers24h: economics.activeKeepers24h,
    uncalibratedUsablePoolCount,
    posture,
    bottleneckSummary: tightest !== null ? (tightest as { note: string }).note : '7일 재생 한도 기준',
    pools: contributions,
  }
}
