/**
 * Pulse quota standing: which provider usage windows refuse calls now.
 * Pure functions; the caller passes `nowSec`.
 */

import type { Observed } from '../../core/resource-cache'
import { formatRelativeUntilSec } from '../../lib/format-time'
import { isUtilizationSpent } from '../../lib/quota-window'
import type {
  PulseProviderUsagePoint,
  PulseProviderUsageSnapshot,
  PulseQuotaSummary,
  PulseQuotaWindowStanding,
} from './types'

/**
 * Whether one window reading still refuses calls at `nowSec`. A spent reading
 * without `resets_at` is spent as of its report and its return time is unknown.
 * A spent reading whose `resets_at` has passed has reset — unless the reading
 * was taken at or after that reset (`observed_at >= resets_at`), which still
 * refuses with an unknown return time (server gating_reading).
 */
export function quotaWindowStanding(point: PulseProviderUsagePoint, nowSec: number): PulseQuotaWindowStanding {
  const spent = isUtilizationSpent(point.utilization)
  if (spent === null) return { kind: 'no_limit' }
  if (!spent) return { kind: 'room_left' }
  if (point.resets_at === null) return { kind: 'spent_reset_unknown', observedAt: point.observed_at }
  return point.resets_at > nowSec
    ? { kind: 'exhausted', resetsAt: point.resets_at }
    : point.observed_at >= point.resets_at
      // The reading was taken at or after its own reset and still said spent:
      // it refuses with an unknown return time (server gating_reading).
      ? { kind: 'spent_reset_unknown', observedAt: point.observed_at }
      : { kind: 'reset_since_report', resetsAt: point.resets_at }
}

function quotaWindowKey(point: PulseProviderUsagePoint): string {
  const limitPart = point.limit_id === null ? 'null' : `${point.limit_id.length}:${point.limit_id}`
  return `${point.scope_id.length}:${point.scope_id}|${point.source.length}:${point.source}|${point.kind.length}:${point.kind}|${limitPart}`
}

/**
 * The history holds one reading per window per UTC day, so a window spent on
 * an earlier day appears beside today's reading. Only each window's latest
 * reading speaks for now, and a later report of the same scope that stated no
 * window at all means the provider no longer states it.
 */
export function latestQuotaReadings(
  snapshot: Extract<PulseProviderUsageSnapshot, { state: 'available' }>,
): readonly PulseProviderUsagePoint[] {
  const latest = new Map<string, PulseProviderUsagePoint>()
  const latestDeepseekReport = new Map<string, number>()
  for (const pt of snapshot.points) {
    const key = quotaWindowKey(pt)
    const held = latest.get(key)
    if (!held || pt.observed_at > held.observed_at) latest.set(key, pt)
    if (pt.source === 'deepseek.balance') {
      const reported = latestDeepseekReport.get(pt.scope_id)
      if (reported === undefined || pt.observed_at > reported) {
        latestDeepseekReport.set(pt.scope_id, pt.observed_at)
      }
    }
  }
  const emptySince = new Map<string, number>()
  for (const row of snapshot.reported_no_windows) {
    const held = emptySince.get(row.scope_id)
    if (held === undefined || row.observed_at > held) emptySince.set(row.scope_id, row.observed_at)
  }
  return [...latest.values()].filter((pt) => {
    // A DeepSeek report replaces the complete set of currencies at once.
    if (pt.source === 'deepseek.balance' && pt.observed_at !== latestDeepseekReport.get(pt.scope_id)) {
      return false
    }
    const empty = emptySince.get(pt.scope_id)
    return empty === undefined || empty <= pt.observed_at
  })
}

export function summarizeQuotaWindows(
  usage: Observed<PulseProviderUsageSnapshot>,
  nowSec: number,
): PulseQuotaSummary {
  let exhausted = 0
  let nextReturnAt: number | null = null
  let spentResetUnknown = 0
  let subscription = 0
  if (usage.kind === 'value' && usage.data.state === 'available') {
    const latest = latestQuotaReadings(usage.data)
    // Multi-currency DeepSeek balance scopes are callable whenever ANY currency has
    // positive balance (backend Every_window_must_be_spent). Do not count a $0/CNY 0
    // secondary currency row as spent when the same scope still has positive credit.
    const positiveDeepseekScopes = new Set<string>()
    for (const pt of latest) {
      if (
        pt.source === 'deepseek.balance'
        && pt.utilization.unit === 'credit_balance'
        && pt.utilization.remaining > 0
      ) {
        positiveDeepseekScopes.add(pt.scope_id)
      }
    }
    for (const pt of latest) {
      if (pt.source === 'deepseek.balance' && positiveDeepseekScopes.has(pt.scope_id)) {
        continue
      }
      const standing = quotaWindowStanding(pt, nowSec)
      const unit = pt.utilization.unit
      switch (standing.kind) {
        case 'exhausted':
          exhausted += 1
          nextReturnAt = nextReturnAt === null ? standing.resetsAt : Math.min(nextReturnAt, standing.resetsAt)
          break
        case 'spent_reset_unknown':
          spentResetUnknown += 1
          break
        case 'room_left':
        case 'reset_since_report':
          if (unit === 'fraction' || unit === 'percent' || unit === 'credit_unlimited') subscription += 1
          break
        case 'no_limit':
          break
      }
    }
  }
  return { exhausted, nextReturnAt, spentResetUnknown, subscription }
}

/** "한도 소진 2 · 3시간 후 복귀 · 소진(복귀 시각 미확인) 1" — empty when no window is spent. */
export function formatQuotaSpentNote(quota: PulseQuotaSummary, nowSec: number): string {
  const parts: string[] = []
  if (quota.exhausted > 0) {
    parts.push(`한도 소진 ${quota.exhausted}`)
    if (quota.nextReturnAt !== null) parts.push(`${formatRelativeUntilSec(quota.nextReturnAt - nowSec)} 복귀`)
  }
  if (quota.spentResetUnknown > 0) parts.push(`소진(복귀 시각 미확인) ${quota.spentResetUnknown}`)
  return parts.join(' · ')
}
