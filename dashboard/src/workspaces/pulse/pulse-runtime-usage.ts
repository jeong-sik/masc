/**
 * Pure projection of usable runtimes, usage, and balances for Fleet Pulse.
 * Reuses the Runtime Quotas classifier and usability rules as a single SSOT.
 * The accounts come from the Admin read GET /api/v1/runtime/accounts, joined
 * to the runtime document by runtime id.
 */

import {
  apiUnreportedBadgeLabel,
  compareDefaultQuotaScopeOrder,
  countQuotaFilters,
  enrichQuotaScopes,
  summarizeCreditBalanceEntries,
  summarizeRuntimeCalls,
  type CurrencyBalanceTotal,
  type EnrichedQuotaScope,
  type RuntimeMetrics24hSnapshot,
} from '../runtime/quota-scope-view'
import {
  formatCreditBalance,
  formatResetCountdown,
  isWindowResetElapsed,
  windowKindLabel,
  type ProviderUsageWindow,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
} from '../runtime/types'

export type PulseRuntimeTone = 'ok' | 'info' | 'warn' | 'brass' | 'default'

export interface PulseRuntimeUsageItem {
  readonly key: string
  readonly providerId: string
  readonly name: string
  readonly group: 'credits' | 'healthy_sub' | 'api_ready'
  readonly primaryBadge: string
  readonly tone: PulseRuntimeTone
  readonly usagePct: number | null
  readonly barTone: 'ok' | 'warn' | 'bad'
  readonly detailText: string
}

export interface PulseRuntimeUsageSummary {
  readonly items: readonly PulseRuntimeUsageItem[]
  readonly totalScopes: number
  readonly usableCount: number
  readonly hiddenUnusableCount: number
  readonly creditTotals: readonly string[]
  readonly creditTotalEntries: readonly CurrencyBalanceTotal[]
  readonly runtimeCalls24h: number | null
  readonly runtimeCostUsd24h: number | null
}

function highestActiveGatingSubWindow(
  windows: readonly ProviderUsageWindow[],
  nowSec: number,
): { readonly window: ProviderUsageWindow; readonly pct: number } | null {
  let best: { readonly window: ProviderUsageWindow; readonly pct: number } | null = null
  for (const w of windows) {
    if (w.role !== 'gates_model_calls') continue
    if (isWindowResetElapsed(w, nowSec)) continue
    const u = w.utilization
    let pct: number | null = null
    if (u.unit === 'fraction' && Number.isFinite(u.value)) {
      pct = Math.round(Math.min(100, Math.max(0, u.value * 100)))
    } else if (u.unit === 'percent' && Number.isFinite(u.value)) {
      pct = Math.round(Math.min(100, Math.max(0, u.value)))
    }
    if (pct !== null && (best === null || pct > best.pct)) {
      best = { window: w, pct }
    }
  }
  return best
}

function summarizeItemDetail(item: EnrichedQuotaScope, nowSec: number): string {
  const parts: string[] = []

  // Extra balances in secondary currencies beyond the primary badge (e.g., DeepSeek CNY + USD)
  const primaryCurrency = item.classification.kind === 'amount' ? item.classification.currency : null
  const extraBalances = primaryCurrency !== null
    ? item.creditBalances.filter((b) => b.currency !== primaryCurrency)
    : item.creditBalances
  if (extraBalances.length > 0) {
    parts.push(...extraBalances.map((b) => b.label))
  }

  // Highest-utilization active gating subscription window (skipping elapsed resets & aux windows)
  const subWin = highestActiveGatingSubWindow(item.scope.windows, nowSec)
  if (subWin !== null) {
    parts.push(`${windowKindLabel(subWin.window.window)} ${subWin.pct}%`)
  }

  if (item.soonestResetSec !== null) {
    parts.push(`리셋 ${formatResetCountdown(item.soonestResetSec, nowSec)}`)
  }

  if (parts.length > 0) return parts.join(' · ')
  switch (item.apiUnreportedKind) {
    case 'local_runtime':
      return '로컬 모델 호출 가능'
    case 'balance_unreported':
      return '조회된 잔액 없음'
    case 'client_managed':
      return '클라이언트 로그인 · 첫 호출 후 표시'
    case 'person_scoped':
      return '개인 계정별 자격 증명'
    case 'spend_only':
      return '누적 사용량만 보고'
    case null:
      break
  }
  if (item.creditBalances.length > 0) return '크레딧 잔액 사용 가능'
  return '사용 가능'
}

function toPulseItem(item: EnrichedQuotaScope, nowSec: number): PulseRuntimeUsageItem | null {
  if (item.group === 'unusable') return null

  const hasCreditUnlimited = item.scope.windows.some((w) => w.utilization.unit === 'credit_unlimited')

  let primaryBadge: string
  let tone: PulseRuntimeTone
  let usagePct: number | null = null

  if (item.group === 'credits') {
    if (item.classification.kind === 'overage') {
      primaryBadge = item.classification.badge
      tone = 'brass'
      usagePct = null
    } else if (item.classification.kind === 'amount') {
      primaryBadge =
        item.classification.total !== null && item.classification.total > 0
          ? formatCreditBalance(
              item.classification.amount,
              item.classification.total,
              item.classification.currency,
            )
          : item.classification.badge
      tone = 'info'
      usagePct =
        item.classification.total !== null && item.classification.total > 0
          ? Math.round(
              Math.min(
                100,
                Math.max(
                  0,
                  ((item.classification.total - item.classification.amount) / item.classification.total) * 100,
                ),
              ),
            )
          : null
    } else {
      primaryBadge = item.classification.badge
      tone = 'info'
      usagePct = null
    }
  } else if (item.group === 'healthy_sub') {
    if (hasCreditUnlimited) {
      primaryBadge = '무제한 크레딧'
      tone = 'ok'
      usagePct = null
    } else if (item.maxPct !== null) {
      primaryBadge = `${Math.round(item.maxPct)}% 사용`
      tone = item.maxPct >= 90 ? 'warn' : 'ok'
      usagePct = Math.round(item.maxPct)
    } else if (item.creditFlags.length > 0) {
      primaryBadge = item.creditFlags[0]!
      tone = 'ok'
      usagePct = null
    } else {
      primaryBadge = item.classification.badge
      tone = 'ok'
      usagePct = null
    }
  } else if (item.classification.kind === 'spend') {
    primaryBadge = item.classification.badge
    tone = 'default'
    usagePct = null
  } else if (item.apiUnreportedKind !== null) {
    primaryBadge = apiUnreportedBadgeLabel(item.apiUnreportedKind)
    tone = item.apiUnreportedKind === 'local_runtime' ? 'ok' : 'default'
    usagePct = null
  } else {
    primaryBadge = item.classification.badge
    tone = 'default'
    usagePct = null
  }

  const barTone: 'ok' | 'warn' | 'bad' =
    usagePct !== null && usagePct >= 95
      ? 'bad'
      : usagePct !== null && usagePct >= 75
        ? 'warn'
        : 'ok'

  return {
    key: item.key,
    providerId: item.primaryProviderId,
    name: item.displayName,
    group: item.group,
    primaryBadge,
    tone,
    usagePct,
    barTone,
    detailText: summarizeItemDetail(item, nowSec),
  }
}

export function buildPulseRuntimeUsage(params: {
  readonly accounts: RuntimeAccountsPayload
  readonly resolved: RuntimeResolvedPayload
  readonly metrics24h: RuntimeMetrics24hSnapshot | null
  readonly nowSec: number
}): PulseRuntimeUsageSummary {
  const { accounts, resolved, metrics24h, nowSec } = params
  const scopes = accounts.provider_usage_windows
  const enriched = enrichQuotaScopes({
    scopes,
    accountEmails: new Map(),
    runtimes: resolved.runtimes,
    lanes: resolved.lanes,
    assignments: resolved.assignments,
    history: null,
    nowUnix: nowSec,
  })
  const counts = countQuotaFilters(enriched)
  const creditTotalEntries = summarizeCreditBalanceEntries(enriched)
  const creditTotals = creditTotalEntries.map((entry) => entry.formatted)
  const items = [...enriched]
    .filter((item) => item.isUsable)
    .sort(compareDefaultQuotaScopeOrder)
    .map((item) => toPulseItem(item, nowSec))
    .filter((item): item is PulseRuntimeUsageItem => item !== null)
  const calls24h = summarizeRuntimeCalls(metrics24h)

  return {
    items,
    totalScopes: scopes.length,
    usableCount: counts.usable,
    hiddenUnusableCount: counts.unusable,
    creditTotals,
    creditTotalEntries,
    runtimeCalls24h: calls24h?.calls ?? null,
    runtimeCostUsd24h: calls24h?.costUsd ?? null,
  }
}
