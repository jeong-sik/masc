import { compareKeeperGroupNames } from '../../lib/keeper-group'
import type { DashboardShellGroup } from '../../types/keeper-group'
import type { KeeperGroupName } from '../../lib/keeper-group'
/**
 * Pure Pulse domain models, compact human formatters,
 * attention aggregator, company fleet sparklines & multi-keeper handoff extractor.
 */

import type uPlot from 'uplot'
import { keeperOperatorAction, NO_MODEL_SETTINGS, NO_MODEL_SETTINGS_STEP } from '../../api/keeper-diagnostics'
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
import type { PendingApprovalItem, PendingAskItem } from '../../shell/shell-state'
import type {
  AttentionCause,
  PulseAttentionItem,
  PulseBoardPost,
  PulseFleetGroup,
  PulseHandoffItem,
  PulseKeeperCostRow,
  PulseKeeperRow,
  PulseKpiCard,
  PulseShellSnapshot,
} from './types'
import { ROUTE, entityPath, keeperPath } from '../../routes/paths'
import { TURN_SLOT_SECONDS } from '../keepers/turn-context'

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
    h === 'offline'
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

/** A Keeper a person has to look at. One whose next attempt clears its
 *  fault is still active: the fault is its provider's, shown there. */
export function isKeeperFailing(keeper: PulseKeeperRow): boolean {
  return keeper.attention.state === 'blocked'
}

const HERO_LABELS = { keepers: '실행 중인 Keeper', tasks: '24시간 동안 끝낸 Task', turns: '24시간 동안 돈 턴' } as const

/**
 * Builds the Hero Strip for `1 Pulse`: Keepers, Tasks and turns. The
 * runtime accounts and the day's cost are the Quotas line under it (RFC
 * quotas D10).
 */
export function buildPulseKpis(params: {
  readonly shell: Observed<PulseShellSnapshot>
  readonly keepers: Observed<readonly PulseKeeperRow[]>
  readonly costs: Observed<readonly PulseKeeperCostRow[]>
}): readonly PulseKpiCard[] {
  const { shell, keepers, costs } = params

  // 1. Keepers that run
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
    const configured = shell.kind === 'value' ? shell.data.configured_keepers : null
    const denom = configured !== null && configured > total ? configured : total
    const subParts: string[] = []
    if (failing > 0) subParts.push(`${failing} 주의 필요`)
    if (resting > 0) subParts.push(`${resting} 모델 휴식`)
    if (subParts.length === 0) subParts.push(`${total - active} 대기/정지`)
    if (keepers.refreshError) subParts.unshift(RETAINED_VALUE_NOTE)
    activeKpi = {
      id: 'active_keepers',
      label: HERO_LABELS.keepers,
      value: observedValue(`${active} / ${denom}`),
      exactTooltip: `실행 중 ${active} · 전체 ${total}${configured !== null ? ` · 설정 ${configured}` : ''}${failing > 0 ? ` · 주의 ${failing}` : ''}${resting > 0 ? ` · 모델 휴식 ${resting}` : ''}`,
      secondary: subParts.join(' · '),
      tone: keepers.refreshError || failing > 0 || resting > 0 ? 'warn' : active > 0 ? 'ok' : 'default',
      route: ROUTE.keepers,
    }
  } else if (keepers.kind === 'loading') {
    activeKpi = {
      id: 'active_keepers',
      label: HERO_LABELS.keepers,
      value: observedLoading(),
      exactTooltip: null,
      secondary: null,
      tone: 'default',
      route: ROUTE.keepers,
    }
  } else {
    activeKpi = {
      id: 'active_keepers',
      label: HERO_LABELS.keepers,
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
    const done = shell.data.scorecard.tasks_done_24h
    const awaiting = shell.data.scorecard.tasks_awaiting_verification
    if (done === null && awaiting === null) {
      tasksKpi = {
        id: 'tasks_24h',
        label: HERO_LABELS.tasks,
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
      if (rejected > 0) secParts.push(`반려 ${rejected}`)
      tasksKpi = {
        id: 'tasks_24h',
        label: HERO_LABELS.tasks,
        value: doneFmt !== null ? observedValue(doneFmt.short) : observedUnreported(),
        exactTooltip: doneFmt !== null
          ? `24h 완료 ${doneFmt.exact}건${awaitFmt ? ` · 검증 대기 ${awaitFmt.exact}건` : ''}${rejected > 0 ? ` · 24h 반려 ${rejected}건` : ''}`
          : (awaitFmt !== null ? `검증 대기 ${awaitFmt.exact}건${rejected > 0 ? ` · 24h 반려 ${rejected}건` : ''}` : null),
        secondary: secParts.join(' · '),
        tone: rejected > 0 ? 'bad' : awaiting !== null && awaiting > 0 ? 'warn' : done !== null && done > 0 ? 'ok' : 'default',
        route: ROUTE.workTasks,
      }
    }
  } else if (shell.kind === 'loading') {
    tasksKpi = {
      id: 'tasks_24h',
      label: HERO_LABELS.tasks,
      value: observedLoading(),
      exactTooltip: null,
      secondary: null,
      tone: 'default',
      route: ROUTE.workTasks,
    }
  } else {
    tasksKpi = {
      id: 'tasks_24h',
      label: HERO_LABELS.tasks,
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
  let unreadKeepers = 0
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
    unreadKeepers = costs.data.filter((c) => c.records_missing).length
  }

  const turnsKpi: PulseKpiCard = turnsTotal === null && (shell.kind === 'loading' || keepers.kind === 'loading')
    ? {
        id: 'turns_24h',
        label: HERO_LABELS.turns,
        value: observedLoading(),
        exactTooltip: null,
        secondary: null,
        tone: 'default',
        route: ROUTE.runtimeUsage,
      }
    : turnsTotal === null && shell.kind === 'failed' && keepers.kind === 'failed'
      ? {
          id: 'turns_24h',
          label: HERO_LABELS.turns,
          value: observedFailed(shell.error),
          exactTooltip: shell.error.message,
          secondary: '조회 실패',
          tone: 'bad',
          route: ROUTE.runtimeUsage,
        }
    : turnsTotal === null
      ? {
          id: 'turns_24h',
          label: HERO_LABELS.turns,
          value: observedAbsent(),
          exactTooltip: null,
          secondary: null,
          tone: 'default',
          route: ROUTE.runtimeUsage,
        }
      : (() => {
          const turnsFmt = formatCompactCount(turnsTotal)
          const tokFmt = totalTokens !== null ? formatCompactCount(totalTokens) : null
          // The turn count does not come from the costs answer; the token sum does.
          const tokNote = [
            costs.kind === 'value' && costs.refreshError ? ` (${RETAINED_VALUE_NOTE})` : '',
            unreadKeepers > 0 ? ` (못 읽은 기록이 있는 Keeper ${unreadKeepers}개)` : '',
          ].join('')
          return {
            id: 'turns_24h',
            label: HERO_LABELS.turns,
            value: observedValue(turnsFmt.short),
            exactTooltip: `24h 턴 ${turnsFmt.exact}${tokFmt ? ` · 24h 토큰 ${tokFmt.exact}${tokNote}` : ''}`,
            secondary: tokFmt ? `${tokFmt.short} tokens${tokNote}`
              : costs.kind === 'failed' ? '토큰 조회 실패'
              : `토큰 미보고${tokNote}`,
            tone: 'brass',
            route: ROUTE.runtimeUsage,
          }
        })()

  return [activeKpi, tasksKpi, turnsKpi]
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
  readonly approvals: readonly PendingApprovalItem[]
  readonly asks: readonly PendingAskItem[]
  readonly keepers: readonly PulseKeeperRow[]
}): readonly PulseAttentionItem[] {
  const { approvals, asks, keepers } = params
  const items: PulseAttentionItem[] = []

  for (const app of approvals) {
    const question = app.question || `call ${app.toolCallId}`
    items.push({
      id: `approval:${app.approvalId}`,
      kind: 'approval',
      severity: 'critical',
      keeper: app.keeper,
      title: `도구 승인 요청 · ${app.tool || 'tool'}`,
      detail: app.because ? `${question} · 보류 이유: ${app.because}` : question,
      sinceSec: app.askedAt,
      expiresAtSec:
        app.askedAt === null || app.timeoutSec === null
          ? null
          : app.askedAt + app.timeoutSec,
      cause: null,
      route: ROUTE.workInbox,
      raw: app,
    })
  }

  for (const ask of asks) {
    items.push({
      id: `ask:${ask.askId}`,
      kind: 'ask',
      severity: 'warn',
      keeper: ask.keeper,
      title: `Keeper 질문 (${ask.questionCount})`,
      detail: ask.prompt,
      sinceSec: ask.askedAt,
      expiresAtSec: null,
      cause: null,
      route: ROUTE.workInbox,
      raw: ask,
    })
  }

  // One row for all of them: what they wait for is the server's, not a Keeper's.
  const notLoaded = keepers.find((k) => k.runtime_path_rest?.status === 'not_loaded')
  if (notLoaded) {
    items.push({
      id: 'model-settings',
      kind: 'keeper_failure',
      severity: 'critical',
      keeper: null,
      title: '쓸 수 있는 모델 설정 없음',
      detail: `${NO_MODEL_SETTINGS} ${NO_MODEL_SETTINGS_STEP}`,
      sinceSec: null,
      expiresAtSec: null,
      cause: null,
      route: ROUTE.models,
      raw: notLoaded.runtime_path_rest,
    })
  }

  for (const k of keepers) {
    if (k.attention.state === 'blocked') {
      const streak = failingStreakLabel(k)
      const failSummary = k.attention.summary
      const actionableDisposition = keeperOperatorAction(k)?.label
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
        cause: null,
        route: keeperPath(k.name, 'chat'),
        raw: k,
      })
    } else if (isKeeperPathResting(k)) {
      const rest = k.runtime_path_rest!
      const detail = `모델 휴식 (${rest.runtime_id ?? k.runtime_id ?? '미확인'})${rest.release_at ? ` · 해제 ${rest.release_at}` : ''}${rest.release_basis ? ` · ${rest.release_basis}` : ''}`
      items.push({
        id: `keeper-rest:${k.name}`,
        kind: 'keeper_failure',
        severity: 'warn',
        keeper: k.name,
        title: `${k.name} · 모델 휴식`,
        detail,
        sinceSec: null,
        expiresAtSec: null,
        cause: null,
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

/** A queue entry: one row, or the rows that share a cause shown as one. */
export type AttentionEntry =
  | { readonly kind: 'row'; readonly item: PulseAttentionItem }
  | {
      readonly kind: 'cause'
      readonly cause: AttentionCause
      /** The first of `items`: the most urgent, as the queue is ordered. */
      readonly head: PulseAttentionItem
      readonly items: readonly PulseAttentionItem[]
    }

/** Folds the rows that share a cause into one entry, at the place of the
 *  first of them, so many rows with one cause read as one line. A cause with
 *  one row stays a row. The order of `items` is kept, so give it the rows
 *  as `orderAttentionRows` orders them: then an entry's head is its most
 *  urgent row. */
export function groupAttentionRows(items: readonly PulseAttentionItem[]): readonly AttentionEntry[] {
  const byCause = new Map<string, PulseAttentionItem[]>()
  for (const item of items) {
    if (item.cause === null) continue
    const members = byCause.get(item.cause.key)
    if (members) members.push(item)
    else byCause.set(item.cause.key, [item])
  }
  const entries: AttentionEntry[] = []
  const placed = new Set<string>()
  for (const item of items) {
    const members = item.cause === null ? undefined : byCause.get(item.cause.key)
    if (item.cause === null || members === undefined || members.length < 2) {
      entries.push({ kind: 'row', item })
    } else if (!placed.has(item.cause.key)) {
      placed.add(item.cause.key)
      entries.push({ kind: 'cause', cause: item.cause, head: item, items: members })
    }
  }
  return entries
}

/** How many rows the entries hold. */
export function attentionEntryRows(entries: readonly AttentionEntry[]): number {
  return entries.reduce((sum, entry) => sum + (entry.kind === 'row' ? 1 : entry.items.length), 0)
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
