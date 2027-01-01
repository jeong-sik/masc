import { compareKeeperGroupNames } from '../../lib/keeper-group'
import type { DashboardShellGroup } from '../../types/keeper-group'
import type { KeeperGroupName } from '../../lib/keeper-group'
/**
 * Pure Pulse domain models, compact human formatters,
 * attention aggregator, company fleet sparklines & multi-keeper handoff extractor.
 */

import type uPlot from 'uplot'
import { isKeeperPathResting, keeperOperatorAction, NO_MODEL_SETTINGS, NO_MODEL_SETTINGS_STEP } from '../../api/keeper-diagnostics'
import {
  observedAbsent,
  observedLoading,
  observedUnreported,
  observedValue,
  RETAINED_VALUE_NOTE,
  type Observed,
} from '../../core/resource-cache'
import type { TimeWindow } from '../../core/time-window'
import { isCount } from '../../lib/type-guards'
import { sampleNote } from '../../lib/keeper-cost-samples'
import { earliestFirst } from '../../lib/earliest-first'
import { activityOf, countActivity, keeperTurnSeen, runningCount, type KeeperActivity } from '../../lib/keeper-activity'
import { formatDuration, formatRelativeUntilSec } from '../../lib/format-time'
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
import { askTarget } from '../../api/keeper-ask-target'
import { ROUTE, entityPath, inboxItemPath, keeperPath } from '../../routes/paths'
import { formatDueAt } from '../keepers/keeper-status-sentence'
import { TURN_SLOT_SECONDS } from '../keepers/turn-context'
import type { KeeperTurnRead } from '../runtime/running-turns-view'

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
  if (!isCount(value)) return { short: '미확인', exact: '미확인' }
  const exact = value.toLocaleString('en-US')
  for (const [unit, suffix] of [[1_000_000_000, 'B'], [1_000_000, 'M'], [1_000, 'k']] as const) {
    if (value < unit) continue
    const n = value / unit
    return { short: trimTrailingZero(n.toFixed(n >= 100 ? 0 : 1)) + suffix, exact }
  }
  return { short: exact, exact }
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

/** Whether the Keeper may start a turn. It says nothing about running one now: that is its activity. */
export function isKeeperOn(keeper: PulseKeeperRow): boolean {
  return keeper.keepalive_running && !keeper.paused
}

/** What each listed Keeper does now, by the rule Lanes goes by. A turns read that holds no value says why instead. */
export function keeperActivities(
  keepers: readonly PulseKeeperRow[],
  turns: Observed<ReadonlyMap<string, KeeperTurnRead>>,
): Observed<ReadonlyMap<string, KeeperActivity>> {
  if (turns.kind !== 'value') return turns
  return {
    ...turns,
    data: new Map(keepers.map((k) => [k.name, activityOf({
      turn: keeperTurnSeen(turns.data.get(k.name), k.declared_only === true),
      stopped: k.paused,
      offline: !k.keepalive_running,
      resting: isKeeperPathResting(k),
    })])),
  }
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
  readonly activities: Observed<ReadonlyMap<string, KeeperActivity>>
  readonly costs: Observed<readonly PulseKeeperCostRow[]>
}): readonly PulseKpiCard[] {
  const { shell, keepers, activities, costs } = params

  // 1. Keepers that run a turn now
  let activeKpi: PulseKpiCard
  if (keepers.kind === 'value') {
    const total = keepers.data.length
    let on = 0
    let failing = 0
    let resting = 0
    for (const k of keepers.data) {
      if (isKeeperOn(k)) on += 1
      if (isKeeperFailing(k)) failing += 1
      else if (isKeeperPathResting(k)) resting += 1
    }
    const now = activities.kind === 'value' ? countActivity(activities.data.values()) : null
    const running = now === null ? null : runningCount(now.running, now.unread)
    const refreshFailed = keepers.refreshError !== undefined
      || (activities.kind === 'value' && activities.refreshError !== undefined)
    const configured = shell.kind === 'value' ? shell.data.configured_keepers : null
    const denom = configured !== null && configured > total ? configured : total
    const subParts = [`켜짐 ${on}`]
    if (failing > 0) subParts.push(`${failing} 주의 필요`)
    if (resting > 0) subParts.push(`${resting} 모델 휴식`)
    if (refreshFailed) subParts.unshift(RETAINED_VALUE_NOTE)
    activeKpi = {
      id: 'active_keepers',
      label: HERO_LABELS.keepers,
      value: activities.kind === 'value' ? observedValue(`${running} / ${denom}`) : activities,
      exactTooltip: [
        running !== null && `지금 턴이 도는 Keeper ${running}`,
        now !== null && now.unread > 0 && `턴을 읽지 못한 Keeper ${now.unread}`,
        `켜짐 ${on}`,
        `전체 ${total}`,
        configured !== null && `설정 ${configured}`,
        failing > 0 && `주의 ${failing}`,
        resting > 0 && `모델 휴식 ${resting}`,
      ].filter((part) => part !== false).join(' · '),
      secondary: subParts.join(' · '),
      tone: activities.kind === 'failed'
        ? 'bad'
        : refreshFailed || failing > 0 || resting > 0 || (now !== null && now.unread > 0)
          ? 'warn'
          : now !== null && now.running > 0 ? 'ok' : 'default',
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
      const rejected = shell.data.scorecard.verifications_rejected_24h
      const secParts: string[] = []
      secParts.push(awaitFmt !== null ? `검증 대기 ${awaitFmt.short}` : '검증 대기 미확인')
      if (rejected === null) secParts.push('반려 미확인')
      else if (rejected > 0) secParts.push(`반려 ${rejected}`)
      const rejectedNote = rejected !== null && rejected > 0 ? ` · 24h 반려 ${rejected}건` : ''
      tasksKpi = {
        id: 'tasks_24h',
        label: HERO_LABELS.tasks,
        value: doneFmt !== null ? observedValue(doneFmt.short) : observedUnreported(),
        exactTooltip: doneFmt !== null
          ? `24h 완료 ${doneFmt.exact}건${awaitFmt ? ` · 검증 대기 ${awaitFmt.exact}건` : ''}${rejectedNote}`
          : (awaitFmt !== null ? `검증 대기 ${awaitFmt.exact}건${rejectedNote}` : null),
        secondary: secParts.join(' · '),
        tone: rejected !== null && rejected > 0 ? 'bad'
          : awaiting !== null && awaiting > 0 ? 'warn'
            : rejected !== null && done !== null && done > 0 ? 'ok' : 'default',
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

  return [activeKpi, tasksKpi, turnKpi(shell, costs)]
}

function turnKpi(
  shell: Observed<PulseShellSnapshot>,
  costs: Observed<readonly PulseKeeperCostRow[]>,
): PulseKpiCard {
  const base: PulseKpiCard = {
    id: 'turns_24h', label: HERO_LABELS.turns, route: ROUTE.runtimeUsage,
    value: observedUnreported(), exactTooltip: null, secondary: null, tone: 'default',
  }
  if (shell.kind === 'failed') {
    return { ...base, value: shell, tone: 'bad', exactTooltip: shell.error.message, secondary: '조회 실패' }
  }
  if (shell.kind !== 'value') return { ...base, value: shell }
  const { turns_24h: total, turns_coverage: coverage } = shell.data.scorecard
  const retained = shell.refreshError ? ' · ' + RETAINED_VALUE_NOTE : ''
  if (coverage === null) {
    return { ...base, secondary: 'Keeper 목록 미확인' + retained }
  }
  const { targetKeepers, observedKeepers, completeKeepers, invalidDeclarations,
    latestKnownSince, observedTurns, asOf, windowStart } = coverage
  const scope = `Keeper ${observedKeepers}/${targetKeepers}명 관측`
  const notes = [
    scope,
    invalidDeclarations > 0 ? `설정 오류 ${invalidDeclarations}개` : '',
    observedKeepers + invalidDeclarations < targetKeepers
      ? `기록 없음 ${targetKeepers - observedKeepers - invalidDeclarations}명` : '',
    observedKeepers > completeKeepers ? `기간 부족 ${observedKeepers - completeKeepers}명` : '',
    latestKnownSince !== null ? `최단 관측 ${formatDuration(asOf - Math.max(windowStart, latestKnownSince))}` : '',
  ].filter(Boolean).join(' · ')
  if (observedTurns === null) {
    return { ...base, secondary: (targetKeepers === 0 ? '등록된 Keeper 없음' : scope) + retained, exactTooltip: notes + retained }
  }
  const turns = formatCompactCount(observedTurns)
  const value = { ...shell, data: turns.short }
  if (total === null) {
    return {
      ...base, value, label: '24시간 턴 · 부분 집계', tone: 'warn', secondary: scope + retained,
      exactTooltip: `관측된 턴 ${turns.exact} · ${notes}${retained}`,
    }
  }

  // The token subtotal has its own source and refresh state.
  const tokens = tokenReading(costs)
  return {
    ...base, value, tone: 'brass', secondary: tokens.short + retained,
    exactTooltip: `24h 턴 ${turns.exact} · ${notes}${retained} · ${tokens.exact}`,
  }
}

function tokenReading(costs: Observed<readonly PulseKeeperCostRow[]>): { short: string, exact: string } {
  if (costs.kind !== 'value') {
    const label = costs.kind === 'failed' ? '토큰 조회 실패'
      : costs.kind === 'loading' ? '토큰 조회 중' : '토큰 미확인'
    return { short: label, exact: label }
  }
  let total = 0, missing = 0
  const samples = { reported: 0, unreported: 0, unread: 0 }
  for (const row of costs.data) {
    if (row.total_tokens !== null) total += row.total_tokens
    samples.reported += row.tokens_samples.reported
    samples.unreported += row.tokens_samples.unreported
    samples.unread += row.tokens_samples.unread
    if (row.records_missing) missing += 1
  }
  const detail = sampleNote(samples)
  const note = [
    costs.refreshError ? ` (${RETAINED_VALUE_NOTE})` : '',
    detail ? ` (${detail})` : '',
    missing ? ` (못 읽은 기록이 있는 Keeper ${missing}개)` : '',
  ].join('')
  if (samples.reported === 0 || !Number.isSafeInteger(total)) {
    const label = (!Number.isSafeInteger(total) ? '토큰 합계 범위 초과'
      : samples.unread || missing ? '토큰 미확인'
      : samples.unreported ? '토큰 미보고' : '토큰 표본 없음') + note
    return { short: label, exact: label }
  }
  const tokens = formatCompactCount(total)
  return { short: `${tokens.short} tokens${note}`, exact: `24h 토큰 ${tokens.exact}${note}` }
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
      id: askTarget(ask),
      kind: 'ask',
      severity: 'warn',
      keeper: ask.keeper,
      title: `Keeper 질문 (${ask.questionCount})`,
      detail: ask.prompt,
      sinceSec: ask.askedAt,
      expiresAtSec: null,
      cause: null,
      route: inboxItemPath('keeper_ask', ask.askId, ask.keeper),
      raw: ask,
    })
  }

  // One row for all of them: what they wait for is the server's, not a Keeper's.
  const notLoaded = keepers.find((k) => k.runtime_path_rest?.status === 'not_loaded')
  if (notLoaded) {
    items.push({
      id: 'model-settings',
      kind: 'model_settings',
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
    if (k.boot_refusal !== null) {
      items.push({
        id: `keeper:${k.name}`,
        kind: 'keeper_failure',
        severity: 'critical',
        keeper: k.name,
        title: `${k.name} · 켜지 못함`,
        detail: k.boot_refusal,
        sinceSec: null,
        expiresAtSec: null,
        cause: null,
        route: keeperPath(k.name, 'chat'),
        raw: k,
      })
    } else if (k.attention.state === 'blocked') {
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
        severity: 'critical',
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
      const detail = `모델 휴식 (${rest.runtime_id ?? k.runtime_id ?? '미확인'})${rest.release_at ? ` · 해제 ${formatDueAt(rest.release_at)}` : ''}${rest.release_basis ? ` · ${rest.release_basis}` : ''}`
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
 * A point needs every group member to have reported the entire slot.
 * Retain the independently observed subtotal even when the trend has gaps.
 */
export function buildGroupSparklineData(
  keepers: readonly PulseKeeperRow[],
  _win: TimeWindow,
  nowSec: number,
  targetKeepers = keepers.length,
): {
  readonly aligned: uPlot.AlignedData
  readonly totalTurns: number | null
  readonly observedTurns: number | null
  readonly completeKeepers: number
  readonly okTurns: number
  readonly restedTurns: number
  readonly failedTurns: number
} {
  const bucketSeconds = TURN_SLOT_SECONDS
  const bucketCount = 48
  const currentBucket = Math.floor(nowSec / bucketSeconds) * bucketSeconds
  const startBucket = currentBucket - (bucketCount - 1) * bucketSeconds
  const histories = keepers.flatMap((k) => {
    const recent = k.recent_turns
    return recent && Number.isFinite(recent.known_since) && recent.known_since <= nowSec ? [recent] : []
  })
  const completeKeepers = histories.filter((h) => h.known_since <= startBucket).length
  const commonStart = histories.length > 0 && histories.length === targetKeepers
    ? histories.reduce((start, h) => Math.max(start, h.known_since), startBucket)
    : Infinity
  const xs = Array.from({ length: bucketCount }, (_, i) => startBucket + i * bucketSeconds)
  const ys = xs.map<number | null>((ts) => ts >= commonStart ? 0 : null)
  let okTurns = 0
  let restedTurns = 0
  let failedTurns = 0
  for (const recent of histories) {
    for (const slot of recent.slots) {
      const idx = (slot.starts_at - startBucket) / bucketSeconds
      if (!Number.isInteger(idx) || idx < 0 || idx >= bucketCount) continue
      const point = ys[idx]
      if (point != null) ys[idx] = point + slot.ok + slot.failed
      okTurns += slot.ok
      restedTurns += slot.rested
      failedTurns += slot.failed
    }
  }

  const observedTurns = histories.length > 0 ? okTurns + failedTurns : null
  const totalTurns = completeKeepers === targetKeepers && keepers.length === targetKeepers ? observedTurns : null
  return { aligned: [xs, ys], totalTurns, observedTurns, completeKeepers, okTurns, restedTurns, failedTurns }
}

export function buildCompanyFleetGroups(params: {
  readonly keepers: readonly PulseKeeperRow[]
  readonly shellGroups: readonly DashboardShellGroup[]
  readonly window: TimeWindow
  readonly nowSec: number
}): readonly PulseFleetGroup[] {
  const { keepers, shellGroups, window: win, nowSec } = params
  const groupByKeeper = new Map<string, KeeperGroupName>()
  const groupSize = new Map<KeeperGroupName, number>()
  for (const g of shellGroups) {
    groupSize.set(g.group, g.keeper_count)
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
    const targetKeepers = group === undefined ? sorted.length : (groupSize.get(group) ?? sorted.length)
    const { aligned, totalTurns, observedTurns, completeKeepers, okTurns, restedTurns, failedTurns } =
      buildGroupSparklineData(sorted, win, nowSec, targetKeepers)
    let onCount = 0
    let failingCount = 0
    let restingCount = 0
    for (let i = 0; i < sorted.length; i += 1) {
      const k = sorted[i]!
      if (isKeeperOn(k)) onCount += 1
      if (isKeeperFailing(k)) failingCount += 1
      else if (isKeeperPathResting(k)) restingCount += 1
    }
    groups.push({
      group,
      keepers: sorted,
      onCount,
      failingCount,
      restingCount,
      turnsInWindow: group === undefined ? null : totalTurns,
      observedTurns,
      completeKeepers,
      targetKeepers,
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
    // By who is on and not by who runs: turns begin and end all the time, and the groups would keep moving.
    if (b.onCount !== a.onCount) return b.onCount - a.onCount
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

  for (const post of posts) {
    if (results.length >= limit) break
    const targets = post.audience?.__typename === 'BoardAudienceTargets'
      ? post.audience.targets.filter((name) => name !== post.author)
      : []
    const kind: PulseHandoffItem['kind'] = post.predecessorCount > 0
      ? 'succession'
      : targets.length > 0
        ? 'handoff'
        : 'collab'

    if (kind === 'collab' && post.replyCount === 0 && !knownSet.has(post.author)) {
      continue
    }

    results.push({
      id: post.postId,
      fromKeeper: post.author,
      toKeepers: targets.slice(0, 3),
      kind,
      title: post.title,
      replyCount: post.replyCount,
      route: entityPath(ROUTE.knowledgeBoard, post.postId),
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
