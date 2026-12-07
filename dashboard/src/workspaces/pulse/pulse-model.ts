import { compareKeeperGroupNames } from '../../lib/keeper-group'
import type { DashboardShellGroup } from '../../types/dashboard-execution'
import type { KeeperGroupName } from '../../lib/keeper-group'
/**
 * Pure Pulse domain models, compact human formatters, spend classifier,
 * attention aggregator, company fleet sparklines & multi-keeper handoff extractor.
 */

import type uPlot from 'uplot'
import { formatMilliCandleObserved, isKeeperHealthFailing } from '../../api/keeper-diagnostics'
import {
  observedAbsent,
  observedFailed,
  observedLoading,
  observedUnreported,
  observedValue,
  RETAINED_VALUE_NOTE,
  type Observed,
} from '../../core/resource-cache'
import type { TimeWindow } from '../../core/time-window'
import { earliestFirst } from '../../lib/earliest-first'
import { formatRelativeUntilSec } from '../../lib/format-time'
import { formatQuotaSpentNote, summarizeQuotaWindows } from './pulse-quota'
import type {
  PulseApprovalItem,
  PulseAskItem,
  PulseAttentionItem,
  PulseBoardPost,
  PulseFleetGroup,
  PulseHandoffItem,
  PulseKeeperCostRow,
  PulseKeeperRow,
  PulseKpiCard,
  PulseProviderUsageSnapshot,
  PulseShellSnapshot,
  SpendClassification,
} from './types'
import { ROUTE, entityPath, keeperPath } from '../../routes/paths'

const TURN_SLOT_SECONDS = 1800
const HANDOFF_MENTION_RE = /@([a-zA-Z0-9_-]{2,48})/g

export interface CompactNumber {
  readonly short: string
  readonly exact: string
}

/**
 * Formats counts in compact human notation (`63.2M`, `400k`, `1.2k`, `0`)
 * alongside the exact comma-separated string for hover tooltips.
 * Zero always formats as `"0"`, NEVER `"없음"`.
 */
export function formatCompactCount(value: number): CompactNumber {
  if (!Number.isFinite(value)) {
    return { short: '0', exact: '0' }
  }
  const exact = Math.round(value).toLocaleString('en-US')
  const abs = Math.abs(value)
  const sign = value < 0 ? '-' : ''
  if (abs >= 1_000_000_000) {
    const n = abs / 1_000_000_000
    return { short: `${sign}${trimTrailingZero(n.toFixed(n >= 100 ? 0 : 1))}B`, exact }
  }
  if (abs >= 1_000_000) {
    const n = abs / 1_000_000
    return { short: `${sign}${trimTrailingZero(n.toFixed(n >= 100 ? 0 : 1))}M`, exact }
  }
  if (abs >= 1_000) {
    const n = abs / 1_000
    return { short: `${sign}${trimTrailingZero(n.toFixed(n >= 100 ? 0 : 1))}k`, exact }
  }
  return { short: `${sign}${Math.round(abs)}`, exact }
}

function trimTrailingZero(text: string): string {
  return text.endsWith('.0') ? text.slice(0, -2) : text
}

export function formatCompactUsd(usd: number): string {
  if (!Number.isFinite(usd)) return '$0.00'
  const abs = Math.abs(usd)
  const sign = usd < 0 ? '-' : ''
  if (abs >= 1_000) {
    return `${sign}$${trimTrailingZero((abs / 1_000).toFixed(1))}k`
  }
  if (abs >= 100) {
    return `${sign}$${abs.toFixed(1)}`
  }
  return `${sign}$${abs.toFixed(2)}`
}

/**
 * Formats integer or arbitrary-precision decimal-string milli-Candle values
 * (per #36 wire schema where `supply.*_milli` & `decayed_milli` are decimal strings).
 * Returns `Observed<string>` so missing data is `"없음"` and `"0"` is `"0.000"`.
 */
export function formatMilliCandle(raw: string | number | null | undefined): Observed<string> {
  return formatMilliCandleObserved(raw)
}

/**
 * Returns `Observed<number>` percentage (0..100) for a keeper's context ratio.
 * Keeps `0%` strictly distinct from `"없음"`.
 */
export function observeKeeperContextPct(keeper: PulseKeeperRow): Observed<number> {
  if (typeof keeper.context_ratio === 'number' && Number.isFinite(keeper.context_ratio)) {
    const pct = Math.max(0, Math.min(100, Math.round(keeper.context_ratio * 100)))
    return observedValue(pct)
  }
  if (
    keeper.context_provenance === 'estimated'
    && typeof keeper.estimated_context_ratio === 'number'
    && Number.isFinite(keeper.estimated_context_ratio)
  ) {
    const pct = Math.max(0, Math.min(100, Math.round(keeper.estimated_context_ratio * 100)))
    return observedValue(pct)
  }
  if (keeper.context_unavailable_reason) {
    return observedAbsent(keeper.context_unavailable_reason)
  }
  return observedAbsent()
}

export function isKeeperPathResting(keeper: PulseKeeperRow): boolean {
  if (keeper.runtime_path_rest?.status !== 'resting') return false
  if (keeper.paused || !keeper.keepalive_running) return false
  const h = keeper.health.toLowerCase()
  const p = keeper.phase.toLowerCase()
  return h !== 'offline' && p !== 'offline' && p !== 'stopped' && p !== 'paused'
}

export function isKeeperActive(keeper: PulseKeeperRow): boolean {
  if (keeper.paused || isKeeperFailing(keeper) || isKeeperPathResting(keeper)) return false
  const h = keeper.health.toLowerCase()
  const p = keeper.phase.toLowerCase()
  const s = keeper.status.toLowerCase()
  if (
    h === 'failing'
    || h === 'failed'
    || h === 'offline'
    || p === 'stopped'
    || p === 'paused'
    || p === 'offline'
    || p === 'crashed'
  ) {
    return false
  }
  return keeper.keepalive_running
    || h === 'healthy'
    || h === 'working'
    || h === 'idle'
    || s === 'running'
    || s === 'active'
}

export function isKeeperFailing(keeper: PulseKeeperRow): boolean {
  return isKeeperHealthFailing(keeper)
}

/**
 * Classifies 24h/window spend honestly into:
 * - reported USD (with the quota summary and unreported sample count)
 * - `$0 Sub` (subscription-covered lanes where cost_usd is null/0)
 * - `$0 Exhausted` (a provider window is spent and its reset is still ahead)
 * - `? Unreported` (telemetry absent/unreported)
 * - `absent` (no spend samples in window)
 */
export function classifySpendStatus(
  costs: Observed<readonly PulseKeeperCostRow[]>,
  usage: Observed<PulseProviderUsageSnapshot>,
  shellCostUsd: number | null,
  nowSec: number,
): SpendClassification {
  const quota = summarizeQuotaWindows(usage, nowSec)

  if (costs.kind === 'value') {
    const rows = costs.data
    let totalUsd = 0
    let reportedSamples = 0
    let unreportedSamples = 0

    for (const row of rows) {
      reportedSamples += row.cost_reported_samples
      unreportedSamples += row.cost_unreported_samples
      if (row.total_cost_usd !== null) {
        totalUsd += row.total_cost_usd
      }
    }

    if (reportedSamples > 0 && totalUsd > 0) {
      return { kind: 'reported', usd: totalUsd, quota, unreportedCount: unreportedSamples }
    }
    if (quota.exhausted > 0 && totalUsd === 0) {
      return { kind: 'exhausted_zero', quota }
    }
    if ((quota.subscription > 0 || unreportedSamples > 0) && totalUsd === 0) {
      return quota.subscription > 0
        ? { kind: 'subscription_zero', quota }
        : { kind: 'unreported', reason: `${unreportedSamples}건 비용 미보고 (구독/로컬 레인)` }
    }
    if (reportedSamples > 0) {
      return { kind: 'reported', usd: 0, quota, unreportedCount: unreportedSamples }
    }
    if (rows.length === 0 && shellCostUsd === null) {
      return { kind: 'absent' }
    }
  }

  if (shellCostUsd !== null && Number.isFinite(shellCostUsd)) {
    if (shellCostUsd === 0 && quota.exhausted > 0) {
      return { kind: 'exhausted_zero', quota }
    }
    if (shellCostUsd === 0 && quota.subscription > 0) {
      return { kind: 'subscription_zero', quota }
    }
    return { kind: 'reported', usd: shellCostUsd, quota, unreportedCount: 0 }
  }

  if (usage.kind === 'value' && usage.data.state === 'unavailable') {
    return { kind: 'unreported', reason: usage.data.reason }
  }

  return { kind: 'unreported', reason: '비용 원장 미보고' }
}

/**
 * Builds the exact 4-KPI Hero Strip for `1 Pulse`.
 * Never adds an orphan 7th card or empty `0.000 Candle` box.
 */
export function buildPulseKpis(params: {
  readonly shell: Observed<PulseShellSnapshot>
  readonly keepers: Observed<readonly PulseKeeperRow[]>
  readonly costs: Observed<readonly PulseKeeperCostRow[]>
  readonly usage: Observed<PulseProviderUsageSnapshot>
  readonly window: TimeWindow
  readonly nowSec: number
}): readonly PulseKpiCard[] {
  const { shell, keepers, costs, usage, window: win, nowSec } = params

  // 1. Active Keepers
  let activeKpi: PulseKpiCard
  if (keepers.kind === 'value') {
    const total = keepers.data.length
    let active = 0
    let failing = 0
    let resting = 0
    for (let i = 0; i < total; i++) {
      const k = keepers.data[i]!
      if (isKeeperFailing(k)) {
        failing += 1
      } else if (isKeeperPathResting(k)) {
        resting += 1
      } else if (isKeeperActive(k)) {
        active += 1
      }
    }
    const configured = shell.kind === 'value' ? shell.data.counts.configured_keepers : null
    const denom = configured !== null && configured > total ? configured : total
    const subParts: string[] = []
    if (failing > 0) subParts.push(`${failing} 주의 필요`)
    if (resting > 0) subParts.push(`${resting} 경로 휴식`)
    if (subParts.length === 0) subParts.push(`${total - active} 대기/정지`)
    if (keepers.refreshError) subParts.unshift(RETAINED_VALUE_NOTE)
    activeKpi = {
      id: 'active_keepers',
      label: 'Active Keepers',
      value: observedValue(`${active} / ${denom}`),
      exactTooltip: `실행 중 ${active} · 전체 ${total}${configured !== null ? ` · 설정 ${configured}` : ''}${failing > 0 ? ` · 주의 ${failing}` : ''}${resting > 0 ? ` · 경로 휴식 ${resting}` : ''}`,
      secondary: subParts.join(' · '),
      tone: keepers.refreshError || failing > 0 || resting > 0 ? 'warn' : active > 0 ? 'ok' : 'default',
      route: ROUTE.keepers,
    }
  } else if (keepers.kind === 'loading') {
    activeKpi = {
      id: 'active_keepers',
      label: 'Active Keepers',
      value: observedLoading(),
      exactTooltip: null,
      secondary: null,
      tone: 'default',
      route: ROUTE.keepers,
    }
  } else {
    activeKpi = {
      id: 'active_keepers',
      label: 'Active Keepers',
      value: keepers.kind === 'failed' ? keepers : observedAbsent(),
      exactTooltip: null,
      secondary: null,
      tone: keepers.kind === 'failed' ? 'bad' : 'default',
      route: ROUTE.keepers,
    }
  }

  // 2. Tasks Done/24h & Awaiting Verify
  let tasksKpi: PulseKpiCard
  if (shell.kind === 'value') {
    const done = shell.data.scorecard.tasks_done_24h ?? shell.data.counts.tasks_done_24h
    const awaiting = shell.data.scorecard.tasks_awaiting_verification
    if (done === null && awaiting === null) {
      tasksKpi = {
        id: 'tasks_24h',
        label: 'Tasks Done / Verify',
        value: observedUnreported(),
        exactTooltip: null,
        secondary: null,
        tone: 'default',
        route: ROUTE.workTasks,
      }
    } else {
      const doneFmt = done !== null ? formatCompactCount(done) : null
      const awaitFmt = awaiting !== null ? formatCompactCount(awaiting) : null
      const rejected = shell.data.scorecard.verifications_rejected_24h ?? 0
      const secParts: string[] = []
      secParts.push(awaitFmt !== null ? `검증 대기 ${awaitFmt.short}` : '검증 대기 미확인')
      if (rejected > 0) secParts.push(`거절 ${rejected}`)
      tasksKpi = {
        id: 'tasks_24h',
        label: 'Tasks Done/24h & Verify',
        value: doneFmt !== null ? observedValue(doneFmt.short) : observedUnreported(),
        exactTooltip: doneFmt !== null
          ? `24h 완료 ${doneFmt.exact}건${awaitFmt ? ` · 검증 대기 ${awaitFmt.exact}건` : ''}${rejected > 0 ? ` · 24h 거절 ${rejected}건` : ''}`
          : (awaitFmt !== null ? `검증 대기 ${awaitFmt.exact}건${rejected > 0 ? ` · 24h 거절 ${rejected}건` : ''}` : null),
        secondary: secParts.join(' · '),
        tone: rejected > 0 ? 'bad' : awaiting !== null && awaiting > 0 ? 'warn' : done !== null && done > 0 ? 'ok' : 'default',
        route: ROUTE.workTasks,
      }
    }
  } else if (shell.kind === 'loading') {
    tasksKpi = {
      id: 'tasks_24h',
      label: 'Tasks Done/24h & Verify',
      value: observedLoading(),
      exactTooltip: null,
      secondary: null,
      tone: 'default',
      route: ROUTE.workTasks,
    }
  } else {
    tasksKpi = {
      id: 'tasks_24h',
      label: 'Tasks Done/24h & Verify',
      value: shell.kind === 'failed' ? shell : observedAbsent(),
      exactTooltip: null,
      secondary: null,
      tone: shell.kind === 'failed' ? 'bad' : 'default',
      route: ROUTE.workTasks,
    }
  }

  // 3. Turns / 24h (honestly scoped to 24h — server scorecard & recent_turns cap at 86400s)
  let turnsTotal: number | null = null
  let totalTokens: number | null = null
  if (shell.kind === 'value' && shell.data.scorecard.turns_24h !== null) {
    turnsTotal = shell.data.scorecard.turns_24h
  } else if (keepers.kind === 'value') {
    let sum = 0
    let anyPulse = false
    for (const k of keepers.data) {
      if (k.recent_turns) {
        anyPulse = true
        for (const slot of k.recent_turns.slots) {
          sum += slot.ok + slot.rested + slot.failed
        }
      }
    }
    if (anyPulse) turnsTotal = sum
  }
  if (costs.kind === 'value') {
    let tokSum = 0
    let anyTok = false
    for (const c of costs.data) {
      if (c.total_tokens !== null) {
        tokSum += c.total_tokens
        anyTok = true
      }
    }
    if (anyTok) totalTokens = tokSum
  }

  const turnsKpi: PulseKpiCard = turnsTotal === null && (shell.kind === 'loading' || keepers.kind === 'loading')
    ? {
        id: 'turns_24h',
        label: 'Turns / 24h',
        value: observedLoading(),
        exactTooltip: null,
        secondary: null,
        tone: 'default',
        route: ROUTE.runtimeEfficiency,
      }
    : turnsTotal === null && shell.kind === 'failed' && keepers.kind === 'failed'
      ? {
          id: 'turns_24h',
          label: 'Turns / 24h',
          value: observedFailed(shell.error),
          exactTooltip: shell.error.message,
          secondary: '조회 실패',
          tone: 'bad',
          route: ROUTE.runtimeEfficiency,
        }
    : turnsTotal === null
      ? {
          id: 'turns_24h',
          label: 'Turns / 24h',
          value: observedAbsent(),
          exactTooltip: null,
          secondary: null,
          tone: 'default',
          route: ROUTE.runtimeEfficiency,
        }
      : (() => {
          const turnsFmt = formatCompactCount(turnsTotal)
          const tokFmt = totalTokens !== null ? formatCompactCount(totalTokens) : null
          // The turn count does not come from the costs answer; the token sum does.
          const tokNote = costs.kind === 'value' && costs.refreshError ? ` (${RETAINED_VALUE_NOTE})` : ''
          return {
            id: 'turns_24h',
            label: 'Turns / 24h',
            value: observedValue(turnsFmt.short),
            exactTooltip: `24h 턴 ${turnsFmt.exact}${tokFmt ? ` · 24h 토큰 ${tokFmt.exact}${tokNote}` : ''}`,
            secondary: tokFmt ? `${tokFmt.short} tokens${tokNote}`
              : costs.kind === 'failed' ? '토큰 조회 실패'
              : `토큰 미보고${tokNote}`,
            tone: 'brass',
            route: ROUTE.runtimeEfficiency,
          }
        })()

  // 4. Spend / 24h ($0 Sub / $0 Exhausted / ? Unreported aware; keeper-costs caps at 1440m)
  const shellCost = shell.kind === 'value' ? shell.data.scorecard.cost_24h_usd : null
  const cls = classifySpendStatus(costs, usage, shellCost, nowSec)
  const scopeNote = win === '24h' ? '' : ` (비용 24h · 쿼터 ${win === '7d' ? '7d' : '14d'})`
  let spendKpi: PulseKpiCard
  if ((cls.kind === 'absent' || cls.kind === 'unreported')
      && (costs.kind === 'loading' || shell.kind === 'loading' || usage.kind === 'loading')) {
    spendKpi = {
      id: 'spend_24h',
      label: 'Spend / 24h',
      value: observedLoading(),
      exactTooltip: null,
      secondary: null,
      tone: 'default',
      route: ROUTE.runtimeQuotas,
    }
  } else if (costs.kind === 'failed' && cls.kind === 'unreported') {
    // No other source gave a figure. A costs read that failed is not spend nobody reported.
    spendKpi = {
      id: 'spend_24h',
      label: 'Spend / 24h',
      value: observedFailed(costs.error),
      exactTooltip: usage.kind === 'value' && usage.data.state === 'unavailable'
        ? `${costs.error.message} · ${usage.data.reason}`
        : costs.error.message,
      secondary: `조회 실패${scopeNote}`,
      tone: 'bad',
      route: ROUTE.runtimeQuotas,
    }
  } else {
    switch (cls.kind) {
      case 'reported': {
        const spentNote = formatQuotaSpentNote(cls.quota, nowSec)
        spendKpi = {
          id: 'spend_24h',
          label: 'Spend / 24h',
          value: observedValue(formatCompactUsd(cls.usd)),
          exactTooltip: `24h 정확한 비용 $${cls.usd.toFixed(4)} · 구독 레인 ${cls.quota.subscription} · 미보고 ${cls.unreportedCount}${spentNote ? ` · ${spentNote}` : ''}${scopeNote}`,
          secondary: spentNote
            ? `${spentNote}${scopeNote}`
            : cls.quota.subscription > 0
              ? `구독 ${cls.quota.subscription} 병행${scopeNote}`
              : cls.unreportedCount > 0
                ? `? 미보고 ${cls.unreportedCount} 포함${scopeNote}`
                : `API 과금 측정${scopeNote}`,
          tone: spentNote ? 'warn' : 'default',
          route: ROUTE.runtimeQuotas,
        }
        break
      }
      case 'subscription_zero': {
        const spentNote = formatQuotaSpentNote(cls.quota, nowSec)
        spendKpi = {
          id: 'spend_24h',
          label: 'Spend / 24h',
          value: observedValue('$0 Sub'),
          exactTooltip: `구독 플랜 레인 ${cls.quota.subscription}개 활성 (24h API 직접 과금 $0.00)${spentNote ? ` · ${spentNote}` : ''}${scopeNote}`,
          secondary: spentNote
            ? `구독 ${cls.quota.subscription} · ${spentNote}${scopeNote}`
            : `구독 플랜 ${cls.quota.subscription}개 활성${scopeNote}`,
          tone: spentNote ? 'warn' : 'ok',
          route: ROUTE.runtimeQuotas,
        }
        break
      }
      case 'exhausted_zero': {
        const spentNote = formatQuotaSpentNote(cls.quota, nowSec)
        spendKpi = {
          id: 'spend_24h',
          label: 'Spend / 24h',
          value: observedValue('$0 Exhausted'),
          exactTooltip: `${spentNote}${scopeNote}`,
          secondary: `${spentNote}${scopeNote}`,
          tone: 'bad',
          route: ROUTE.runtimeQuotas,
        }
        break
      }
      case 'unreported':
        spendKpi = {
          id: 'spend_24h',
          label: 'Spend / 24h',
          value: observedUnreported(cls.reason),
          exactTooltip: `${cls.reason}${scopeNote}`,
          secondary: `? Unreported${scopeNote}`,
          tone: 'default',
          route: ROUTE.runtimeQuotas,
        }
        break
      case 'absent':
        spendKpi = {
          id: 'spend_24h',
          label: 'Spend / 24h',
          value: observedAbsent(),
          exactTooltip: `24h 비용 기록 없음${scopeNote}`,
          secondary: `24h 기록 없음${scopeNote}`,
          tone: 'default',
          route: ROUTE.runtimeQuotas,
        }
        break
    }
    // The last costs answer decided what this card shows, and the refresh after it failed.
    if (costs.kind === 'value' && costs.refreshError) {
      const failedDetail = `${RETAINED_VALUE_NOTE}: ${costs.refreshError.message}`
      spendKpi = {
        ...spendKpi,
        exactTooltip: spendKpi.exactTooltip ? `${failedDetail} · ${spendKpi.exactTooltip}` : failedDetail,
        secondary: spendKpi.secondary ? `${RETAINED_VALUE_NOTE} · ${spendKpi.secondary}` : RETAINED_VALUE_NOTE,
        tone: spendKpi.tone === 'bad' ? 'bad' : 'warn',
      }
    }
  }

  return [activeKpi, tasksKpi, turnsKpi, spendKpi]
}

/** What a failing Keeper's row says ahead of the cause: how many turns in a
 *  row have failed. A streak restored when the Keeper was registered again
 *  has a count and no start; the row's age is then not how long the Keeper
 *  has been failing, and the label says the start is not known. `null` when
 *  the server sent no streak. */
export function failingStreakLabel(keeper: Pick<PulseKeeperRow, 'turn_failure_streak'>): string | null {
  const streak = keeper.turn_failure_streak ?? null
  if (streak === null) return null
  return streak.since === null
    ? `연속 실패 ${streak.count}회 (시작 시각 모름)`
    : `연속 실패 ${streak.count}회`
}

export function buildAttentionQueue(params: {
  readonly approvals: readonly PulseApprovalItem[]
  readonly asks: readonly PulseAskItem[]
  readonly keepers: readonly PulseKeeperRow[]
}): readonly PulseAttentionItem[] {
  const { approvals, asks, keepers } = params
  const items: PulseAttentionItem[] = []

  for (const app of approvals) {
    const question = app.question || `call ${app.tool_call_id}`
    items.push({
      id: `approval:${app.approval_id}`,
      kind: 'approval',
      severity: 'critical',
      keeper: app.keeper,
      title: `도구 승인 요청 · ${app.tool || 'tool'}`,
      detail: app.because ? `${question} · 보류 이유: ${app.because}` : question,
      sinceSec: app.asked_at,
      expiresAtSec: app.asked_at !== null && app.timeout_sec !== null ? app.asked_at + app.timeout_sec : null,
      route: ROUTE.workInbox,
      raw: app,
    })
  }

  for (const ask of asks) {
    items.push({
      id: `ask:${ask.ask_id}`,
      kind: 'ask',
      severity: 'warn',
      keeper: ask.keeper,
      title: `Keeper 질문 (${ask.question_count})`,
      detail: ask.summary,
      sinceSec: ask.created_at,
      expiresAtSec: null,
      route: ROUTE.workInbox,
      raw: ask,
    })
  }

  for (const k of keepers) {
    if (isKeeperFailing(k)) {
      const streak = failingStreakLabel(k)
      const failSummary = k.directory_issue
        ?? k.runtime_blocker_summary
        ?? (k.runtime_lane_failures && k.runtime_lane_failures.length > 0
          ? (() => {
              const first = k.runtime_lane_failures[0]!
              const base = `${first.runtime_id ?? 'lane'}: ${first.summary}`
              return k.runtime_lane_failures.length > 1
                ? `${base} (+${k.runtime_lane_failures.length - 1} 폴백)`
                : base
            })()
          : null)
        ?? (k.last_failure ? `최근 실패: ${k.last_failure.cause}` : `상태: ${k.health}`)
      const actionableDisposition =
        k.operator_disposition && k.operator_disposition !== 'pass'
          ? k.operator_disposition
          : null
      const cause = streak === null ? failSummary : `${streak} · ${failSummary}`
      const detail = actionableDisposition
        ? `${cause} · 조치: ${actionableDisposition}`
        : cause
      items.push({
        id: `keeper:${k.name}`,
        kind: 'keeper_failure',
        severity: k.health.toLowerCase() === 'degraded' ? 'warn' : 'critical',
        keeper: k.name,
        title: `${k.name} · ${k.directory_issue ? '설정 오류' : k.health}`,
        detail,
        sinceSec: k.failing_since ?? k.last_failure?.at_unix ?? null,
        expiresAtSec: null,
        route: keeperPath(k.name, 'chat'),
        raw: k,
      })
    } else if (isKeeperPathResting(k)) {
      const rest = k.runtime_path_rest!
      const detail = `경로 휴식 (${rest.runtime_id ?? k.runtime_id})${rest.release_at ? ` · 해제 ${rest.release_at}` : ''}${rest.release_basis ? ` · ${rest.release_basis}` : ''}`
      items.push({
        id: `keeper-rest:${k.name}`,
        kind: 'keeper_failure',
        severity: 'warn',
        keeper: k.name,
        title: `${k.name} · 경로 휴식`,
        detail,
        sinceSec: null,
        expiresAtSec: null,
        route: keeperPath(k.name, 'chat'),
        raw: k,
      })
    }
  }

  return orderAttentionRows(items)
}

/** A row's second line: the Keeper it is about, when it names one, and its detail. */
export function attentionDetailLine(item: Pick<PulseAttentionItem, 'keeper' | 'detail'>): string {
  return item.keeper === null ? item.detail : `${item.keeper} · ${item.detail}`
}

const ATTENTION_SEVERITY_RANK: Record<PulseAttentionItem['severity'], number> = { critical: 0, warn: 1, info: 2 }

/** Most severe first. Within a severity a row with a deadline comes before
 *  one without, nearest deadline first: a held tool call lapses, and a row
 *  that can sit for hours must not push it out of the rows the closed queue
 *  shows. The rows without a deadline follow, earliest first, and a row with
 *  no time comes after those. The sort by severity is stable. */
export function orderAttentionRows(items: readonly PulseAttentionItem[]): readonly PulseAttentionItem[] {
  const withDeadline = items.filter((item) => item.expiresAtSec !== null)
  const withoutDeadline = items.filter((item) => item.expiresAtSec === null)
  return [
    ...earliestFirst(withDeadline, (item) => item.expiresAtSec),
    ...earliestFirst(withoutDeadline, (item) => item.sinceSec),
  ].sort((a, b) => ATTENTION_SEVERITY_RANK[a.severity] - ATTENTION_SEVERITY_RANK[b.severity])
}

/**
 * Builds wall-time anchored 24h `uPlot.AlignedData` (48 half-hour slots) for a group of Keepers.
 * Server `recent_turns.slots` is strictly a 24h rolling pulse (`window_seconds = 86400`),
 * and slots prior to `known_since` emit `null` (unobserved gap, NEVER fabricated `0`).
 */
export function buildGroupSparklineData(
  keepers: readonly PulseKeeperRow[],
  _win: TimeWindow,
  nowSec: number,
): {
  readonly aligned: uPlot.AlignedData
  readonly totalTurns: number
  readonly okTurns: number
  readonly restedTurns: number
  readonly failedTurns: number
} {
  const bucketSeconds = TURN_SLOT_SECONDS
  const bucketCount = 48
  const currentBucket = Math.floor(nowSec / bucketSeconds) * bucketSeconds
  const startBucket = currentBucket - (bucketCount - 1) * bucketSeconds

  let earliestKnownSince: number | null = null
  for (const k of keepers) {
    if (!k.recent_turns) continue
    const ks = k.recent_turns.known_since
    if (earliestKnownSince === null || ks < earliestKnownSince) {
      earliestKnownSince = ks
    }
  }

  const xs = new Array<number>(bucketCount)
  const ys = new Array<number | null>(bucketCount)

  for (let i = 0; i < bucketCount; i += 1) {
    const ts = startBucket + i * bucketSeconds
    xs[i] = ts
    // Emit `null` (gap) before `known_since` or when no keeper reported a turn pulse
    const observed = earliestKnownSince !== null && ts + bucketSeconds > earliestKnownSince
    ys[i] = observed ? 0 : null
  }

  let totalTurns = 0
  let okTurns = 0
  let restedTurns = 0
  let failedTurns = 0
  for (let ki = 0; ki < keepers.length; ki += 1) {
    const recent = keepers[ki]!.recent_turns
    if (!recent) continue
    const slots = recent.slots
    for (let si = 0; si < slots.length; si += 1) {
      const slot = slots[si]!
      const idx = Math.floor((slot.starts_at - startBucket) / bucketSeconds)
      if (!(idx >= 0 && idx < bucketCount)) continue
      const count = slot.ok + slot.rested + slot.failed
      ys[idx] = (ys[idx] ?? 0) + count
      totalTurns += count
      okTurns += slot.ok
      restedTurns += slot.rested
      failedTurns += slot.failed
    }
  }

  return { aligned: [xs, ys], totalTurns, okTurns, restedTurns, failedTurns }
}

export function buildCompanyFleetGroups(params: {
  readonly keepers: readonly PulseKeeperRow[]
  readonly shellGroups: readonly DashboardShellGroup[]
  readonly window: TimeWindow
  readonly nowSec: number
}): readonly PulseFleetGroup[] {
  const { keepers, shellGroups, window: win, nowSec } = params
  const groupByKeeper = new Map<string, KeeperGroupName>()
  for (const g of shellGroups) {
    for (const name of g.keepers) {
      groupByKeeper.set(name, g.group)
    }
  }

  const buckets = new Map<KeeperGroupName | undefined, PulseKeeperRow[]>()
  for (const k of keepers) {
    const group = groupByKeeper.get(k.name)
    const list = buckets.get(group) ?? []
    list.push(k)
    buckets.set(group, list)
  }

  const groups: PulseFleetGroup[] = []
  for (const [group, list] of buckets.entries()) {
    const sorted = [...list].sort((a, b) => a.name.localeCompare(b.name))
    const { aligned, totalTurns, okTurns, restedTurns, failedTurns } = buildGroupSparklineData(sorted, win, nowSec)
    let activeCount = 0
    let failingCount = 0
    let restingCount = 0
    for (let i = 0; i < sorted.length; i += 1) {
      const k = sorted[i]!
      if (isKeeperFailing(k)) {
        failingCount += 1
      } else if (isKeeperPathResting(k)) {
        restingCount += 1
      } else if (isKeeperActive(k)) {
        activeCount += 1
      }
    }
    groups.push({
      group,
      keepers: sorted,
      activeCount,
      failingCount,
      restingCount,
      turnsInWindow: totalTurns,
      okTurnsInWindow: okTurns,
      restedTurnsInWindow: restedTurns,
      failedTurnsInWindow: failedTurns,
      sparklineData: aligned,
      window: '24h',
    })
  }

  return groups.sort((a, b) => {
    if (typeof a.group !== 'string' || typeof b.group !== 'string') {
      return compareKeeperGroupNames(a.group, b.group)
    }
    if (b.activeCount !== a.activeCount) return b.activeCount - a.activeCount
    return a.group.localeCompare(b.group)
  })
}

/**
 * Extracts lightweight multi-keeper collaboration / handoff / succession entries
 * from recent Board posts — zero Cytoscape overhead.
 */
export function buildTeamHandoffPulse(
  posts: readonly PulseBoardPost[],
  knownKeepers: readonly PulseKeeperRow[],
  limit = 8,
): readonly PulseHandoffItem[] {
  const knownSet = new Set(knownKeepers.map(k => k.name))
  const results: PulseHandoffItem[] = []

  const scanMentions = (text: string, author: string, out: Set<string>): void => {
    if (text.indexOf('@') === -1) return
    HANDOFF_MENTION_RE.lastIndex = 0
    let match: RegExpExecArray | null
    while ((match = HANDOFF_MENTION_RE.exec(text)) !== null) {
      const candidate = match[1]
      if (candidate && candidate !== author && (knownSet.size === 0 || knownSet.has(candidate))) {
        out.add(candidate)
      }
    }
  }

  for (const post of posts) {
    if (results.length >= limit) break
    const extractedMentions = new Set<string>()
    for (const m of post.mentions) {
      if (m && m !== post.author) extractedMentions.add(m)
    }
    scanMentions(post.title, post.author, extractedMentions)
    scanMentions(post.body, post.author, extractedMentions)
    const targets = [...extractedMentions]
    const isSuccession = post.succession_parent_id !== null
    const kind: PulseHandoffItem['kind'] = isSuccession
      ? 'succession'
      : targets.length > 0
        ? 'handoff'
        : 'collab'

    if (kind === 'collab' && post.reply_count === 0 && !knownSet.has(post.author)) {
      continue
    }

    results.push({
      id: post.id,
      fromKeeper: post.author,
      toKeepers: targets.slice(0, 3),
      kind,
      title: post.title || post.body.slice(0, 72),
      hearth: post.hearth,
      replyCount: post.reply_count,
      createdAt: post.created_at,
      route: entityPath(ROUTE.knowledgeBoard, post.id),
    })
  }

  return results
}

/** When a held tool call times out: "3분 후 만료", or "만료 시각 지남" once past. */
export function formatApprovalExpiry(expiresInSec: number): string {
  return expiresInSec > 0 ? `${formatRelativeUntilSec(expiresInSec)} 만료` : '만료 시각 지남'
}

export function formatRelativeAge(ageSec: number | null): string {
  if (ageSec === null || !Number.isFinite(ageSec)) return '없음'
  if (ageSec < 60) return `${Math.max(0, Math.round(ageSec))}s`
  if (ageSec < 3600) return `${Math.floor(ageSec / 60)}m`
  if (ageSec < 86400) return `${Math.floor(ageSec / 3600)}h`
  return `${Math.floor(ageSec / 86400)}d`
}
