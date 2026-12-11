import { keeperGroupLabel } from '../../lib/keeper-group'
/**
 * Workspace 1: `1 Pulse` (`/pulse`)
 *
 * - 4-KPI Hero Strip (`Active Keepers`, `Tasks Done/24h & Verify`, `Turns/24h`,
 *   `Spend/24h ($0 Sub / $0 Exhausted / ? Unreported)`), zero orphan 7th card,
 *   zero empty `0.000 Candle` box.
 * - Attention Queue Card (pending Approvals / Keeper Asks / Channel Gate /
 *   Goal confirmations / awaiting verifications / Failed Keepers).
 * - Company Fleet 24h Sparklines (`uPlot` synced to global `timeWindow` + 28–36px portrait avatars).
 * - Lightweight Multi-Keeper Team Handoff & Succession Strip (zero Cytoscape).
 * - Active Goals + World Memory / Candle Pulse Digest linking into `/work/*` and `/knowledge/*`.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { goalPhaseSemanticTone, parseCanonicalGoalPhase } from '../../lib/goal-phase-tone'
import { contextSeverityTone } from '../../api/keeper-diagnostics'
import {
  formatObserved,
  resourceCache,
  type Observed,
} from '../../core/resource-cache'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import {
  timeWindow,
  type TimeWindow,
} from '../../core/time-window'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { useLateRead } from '../../core/late-read'
import { KeeperBadge } from '../../components/keeper-badge'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { ShellIcon, type ShellIconName } from '../../shell/icons'
import type { WorkspaceViewProps } from '../types'
import { OperatorBroadcast } from './operator-broadcast'
import { PulseObservabilityPanel } from './pulse-observability-panel'
import { loadPulseBundle, PULSE_OBSERVER_TOPICS, PULSE_TASK_LOOP_TOPICS, readPulseBundle } from './pulse-data'
import { formatUsd } from '../runtime/types'
import { buildPulseRuntimeUsage } from './pulse-runtime-usage'
import { PulseQuotasLine, type PulseOperatorReads } from './pulse-quotas-line'
import {
  canReadOperatorAccounts,
  OPERATOR_ACCOUNTS_ADMIN_ONLY,
} from '../runtime/operator-accounts-read'
import {
  ATTENTION_PREVIEW_ROWS,
  AttentionClock,
  attentionRowsHidden,
  attentionRowsShown,
} from './pulse-attention-clock'
import {
  buildUnansweredRejectionRows,
  UNANSWERED_REJECTIONS_LABEL,
  unansweredRejectionCount,
} from './pulse-unanswered-rejections'
import { PulseTaskLoopCard } from './pulse-task-loop'
import { readTaskLoopAfterChange, refreshTaskLoop } from './pulse-task-loop-reads'
import {
  buildWaitingDecisionRows,
  waitingDecisionSourceNotes,
  waitingElsewhereCount,
  waitingElsewhereNote,
} from './pulse-waiting-decisions'
import {
  effectiveHitlSourceStatus,
  hitlLoading,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pendingVerifications,
  refreshPendingHitl,
} from '../../shell/shell-state'
import {
  attentionDetailLine,
  buildAttentionQueue,
  buildCompanyFleetGroups,
  buildPulseKpis,
  buildTeamHandoffPulse,
  formatCompactCount,
  formatMilliCandle,
  isKeeperActive,
  isKeeperFailing,
  isKeeperPathResting,
  observeKeeperContextPct,
  orderAttentionRows,
} from './pulse-model'
import type {
  PulseAttentionItem,
  PulseGoalSummary,
  PulseKeeperRow,
  PulseKpiCard,
} from './types'
import './pulse.css'
import { ROUTE, entityPath, keeperPath } from '../../routes/paths'

const KPI_ICONS: Record<PulseKpiCard['id'], ShellIconName> = {
  active_keepers: 'keepers',
  tasks_24h: 'work',
  turns_24h: 'pulse',
  spend_24h: 'runtime',
}

function PulseReadWarning({ observation, late }: { observation: Observed<unknown>; late: boolean }) {
  const error = observation.kind === 'value' ? observation.refreshError : undefined
  const visible = late || error !== undefined
  const failedLabel = '갱신 실패'
  return html`
    <span
      className="pulse-pill pulse-read-warning"
      data-tone="warn"
      data-stale=${visible ? 'true' : 'false'}
      data-width-label=${failedLabel}
      aria-hidden=${visible ? undefined : 'true'}
      title=${error?.message}
    ><span>${error ? failedLabel : '지연됨'}</span></span>
  `
}

const SPARKLINE_SERIES: readonly UPlotSeriesSpec[] = [
  {
    label: 'Turns',
    colorToken: '--brass-1',
    width: 1.75,
    fillAlpha: 0.16,
  },
]

function isPulseKeeperRow(v: unknown): v is PulseKeeperRow {
  return typeof v === 'object' && v !== null && typeof (v as { name?: unknown }).name === 'string'
}

function renderPulseKeeperErrorDetail(row: PulseKeeperRow) {
  const laneFailures = row.runtime_lane_failures ?? []
  const hasBlocker = row.runtime_blocker_summary != null
  const hasPathRest = row.runtime_path_rest != null
  const hasIssue = row.directory_issue != null
  const hasLane = laneFailures.length > 0
  const hasLast = row.last_failure != null
  const hasAny = hasBlocker || hasPathRest || hasIssue || hasLane || hasLast
  return html`
    <div className="pulse-keeper-error">
      <div className="pulse-kv-grid">
        <div className="pulse-kv">
          <span className="pulse-kv-k">Keeper</span>
          <span className="pulse-kv-v">${row.name}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">health / phase</span>
          <span className="pulse-kv-v">${row.health} / ${row.phase}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">status</span>
          <span className="pulse-kv-v">${row.status}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">runtime</span>
          <span className="pulse-kv-v">${row.runtime_id}</span>
        </div>
      </div>
      ${hasAny
        ? html`
          <div className="pulse-keeper-error-body">
            ${row.runtime_blocker_summary && html`
              <div className="pulse-keeper-error-row">
                <strong>차단 사유</strong>: ${row.runtime_blocker_summary}
                ${row.runtime_blocker_signature ? html` <span className="mono">(${row.runtime_blocker_signature})</span>` : null}
                ${row.runtime_blocker_class ? html` <span className="mono">[${row.runtime_blocker_class}]</span>` : null}
              </div>
            `}
            ${row.runtime_path_rest && html`
              <div className="pulse-keeper-error-row">
                <strong>경로 휴식</strong>: ${row.runtime_path_rest.runtime_id ?? row.runtime_id}
                ${row.runtime_path_rest.release_at ? ` · 해제 ${row.runtime_path_rest.release_at}` : ''}
                ${row.runtime_path_rest.release_basis ? ` (${row.runtime_path_rest.release_basis})` : ''}
              </div>
            `}
            ${row.directory_issue && html`
              <div className="pulse-keeper-error-row"><strong>설정 오류</strong>: ${row.directory_issue}</div>
            `}
            ${row.last_failure && html`
              <div className="pulse-keeper-error-row">
                <strong>최근 실패</strong>: ${row.last_failure.cause}
                ${row.last_failure.at_unix != null ? html` <span className="mono">(@${row.last_failure.at_unix})</span>` : null}
              </div>
            `}
            ${hasLane && html`
              <div className="pulse-keeper-error-row">
                <strong>폴백 시도</strong>:
                <div className="pulse-keeper-lane-list">
                  ${laneFailures.map((f, idx) => html`
                    <div className="pulse-keeper-lane" key=${`${f.runtime_id ?? 'lane'}:${f.attempt ?? idx}:${f.summary}`}>
                      <div>
                        <span className="mono">${f.runtime_id ?? 'lane'}${f.fault_kind ? `[${f.fault_kind}]` : ''}${f.dispatch ? ` · ${f.dispatch}` : ''}${f.attempt != null ? ` · attempt ${f.attempt}` : ''}</span>
                      </div>
                      <div>${f.summary}</div>
                      ${f.failure_kind || f.failure_detail || f.provider || f.network_kind
                        ? html`
                          <div className="pulse-keeper-lane-meta">
                            ${f.failure_kind ? html`<span>kind:${f.failure_kind}</span>` : null}
                            ${f.provider ? html`<span>provider:${f.provider}</span>` : null}
                            ${f.network_kind ? html`<span>network:${f.network_kind}</span>` : null}
                            ${f.failure_detail ? html`<span className="mono">${f.failure_detail}</span>` : null}
                          </div>
                        `
                        : null}
                    </div>
                  `)}
                </div>
              </div>
            `}
            ${(row.operator_disposition && row.operator_disposition !== 'pass') || row.next_action
              ? html`
                <div className="pulse-keeper-error-row">
                  ${(row.operator_disposition && row.operator_disposition !== 'pass')
                    ? html`<span><strong>조치</strong>: ${row.operator_disposition}${row.operator_disposition_reason ? ` (${row.operator_disposition_reason})` : ''}</span>`
                    : null}
                  ${row.next_action ? html`<span><strong>다음 단계</strong>: ${row.next_action}</span>` : null}
                </div>
              `
              : null}
          </div>
        `
        : html`<div className="pulse-empty">표시할 오류 상세 없음 (summary/signature/lane/last_failure 모두 없음)</div>`}
    </div>
  `
}

function goalPhaseTone(phase: string): 'ok' | 'warn' | 'bad' | 'info' | 'brass' | 'default' {
  const canonical = parseCanonicalGoalPhase(phase)
  if (canonical === null) return 'default'
  switch (goalPhaseSemanticTone(canonical)) {
    case 'ok': return 'ok'
    case 'info': return 'info'
    case 'stalled': return 'brass'
    case 'warn': return 'warn'
    case 'err': return 'bad'
    case 'idle': return 'default'
  }
}

function keeperCtxTone(obs: Observed<number>): 'ok' | 'warn' | 'bad' | 'default' {
  if (obs.kind !== 'value') return 'default'
  const tone = contextSeverityTone(obs.data)
  return tone === 'absent' ? 'default' : tone
}

export function PulseWorkspace(props: WorkspaceViewProps) {
  const win: TimeWindow = timeWindow.value
  const epoch = sessionEpoch.value
  const bundle = readPulseBundle(win)
  // A re-read marks each source stale for as long as it is out; "지연됨" is
  // for a source that stays that way.
  const late = {
    approvals: useLateRead(bundle.approvals),
    asks: useLateRead(bundle.asks),
    keepers: useLateRead(bundle.keepers),
    board: useLateRead(bundle.board),
    goals: useLateRead(bundle.goals),
    runtimeResolved: useLateRead(bundle.runtimeResolved),
    runtimeAccounts: useLateRead(bundle.runtimeAccounts),
  }
  const [observedAtSec, setObservedAtSec] = useState<number>(() => Math.floor(Date.now() / 1000))
  const [openSparklines, setOpenSparklines] = useState<ReadonlySet<string | null | undefined>>(() => new Set())
  const [attentionExpanded, setAttentionExpanded] = useState(false)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const refresh = useCallback(async (
    reason: 'mount' | 'route' | 'sse' | 'manual',
    sseTopics?: ReadonlySet<string>,
  ) => {
    const startEpoch = currentSessionEpoch()
    const refreshWindow = timeWindow.peek()
    const reads: Promise<unknown>[] = [loadPulseBundle(refreshWindow, reason)]
    // The verification loop card reads when it mounts or shows another
    // window. Here a press reads, and so does a Task change or a stream that
    // was cut, so the button ends with the card's read too.
    if (canAccessMemberWorkspace(authSession.peek())) {
      if (reason === 'manual') {
        reads.push(refreshTaskLoop(refreshWindow, 'manual'))
      } else if (
        reason === 'sse'
        && (sseTopics === undefined || Array.from(sseTopics).some((topic) => PULSE_TASK_LOOP_TOPICS.has(topic)))
      ) {
        reads.push(readTaskLoopAfterChange(refreshWindow))
      }
    }
    await Promise.all(reads)
    if (!mountedRef.current || currentSessionEpoch() !== startEpoch || timeWindow.peek() !== refreshWindow) return
    setObservedAtSec(Math.floor(Date.now() / 1000))
    markViewSynced()
  }, [])

  // The button reads everything the screen shows. The shell's queues are
  // otherwise read on the shell's own events, so one whose read failed would
  // stay failed here until such an event came.
  const refreshAll = useCallback(async () => {
    await Promise.all([
      refresh('manual'),
      refreshPendingHitl(undefined, { sources: ['gate', 'planning', 'verification'] }),
    ])
  }, [refresh])

  useEffect(() => {
    void refresh('mount')
  }, [win, epoch, refresh])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingTopics = new Set<string>()
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      let relevant = false
      for (let i = 0; i < topics.length; i++) {
        const topic = topics[i]!
        if (PULSE_OBSERVER_TOPICS.has(topic)) {
          relevant = true
          pendingTopics.add(topic)
        }
      }
      if (!relevant) return
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        const firedTopics = pendingTopics
        pendingTopics = new Set<string>()
        void refresh('sse', firedTopics)
      }, 450)
    })
    const unsubReconnect = subscribeObserverReconnect(() => {
      void refresh('sse')
    })
    const unsubResync = subscribeObserverResync(() => {
      resourceCache.invalidateAll()
      void refresh('sse')
    })
    return () => {
      unsub()
      unsubReconnect()
      unsubResync()
      if (timer) clearTimeout(timer)
    }
  }, [refresh])

  const nowSec = observedAtSec

  const kpis = useMemo(
    () =>
      buildPulseKpis({
        shell: bundle.shell,
        keepers: bundle.keepers,
        costs: bundle.costs,
        usage: bundle.usage,
        window: win,
        nowSec,
      }),
    [bundle.shell, bundle.keepers, bundle.costs, bundle.usage, win, nowSec],
  )

  const keepersList: readonly PulseKeeperRow[] = bundle.keepers.kind === 'value' ? bundle.keepers.data : []
  const knownKeeperSet = useMemo(() => new Set(keepersList.map((k) => k.name)), [keepersList])

  // The shell reads these three for the quick peek and the Inbox; the queue
  // lists them beside its own sources. Only the refresh button asks the shell
  // to read them again.
  const waitingGates = pendingGateApprovals.value
  const waitingGoalConfirmations = pendingGoalConfirmations.value
  const waitingVerifications = pendingVerifications.value
  const waitingDecisionNotes = waitingDecisionSourceNotes({
    status: effectiveHitlSourceStatus.value,
    reading: hitlLoading.value,
    held: {
      gate: waitingGates.length,
      planning: waitingGoalConfirmations.length,
      verification: waitingVerifications.length,
    },
  })

  const attentionElsewhere = useMemo(
    () => waitingElsewhereNote({ gates: waitingGates, verifications: waitingVerifications }),
    [waitingGates, waitingVerifications],
  )
  const attentionElsewhereTotal = useMemo(
    () => waitingElsewhereCount({ gates: waitingGates, verifications: waitingVerifications }),
    [waitingGates, waitingVerifications],
  )

  const attentionItems = useMemo<readonly PulseAttentionItem[]>(
    () =>
      orderAttentionRows([
        ...buildAttentionQueue({
          approvals: bundle.approvals.kind === 'value' ? bundle.approvals.data : [],
          asks: bundle.asks.kind === 'value' ? bundle.asks.data : [],
          keepers: keepersList,
        }),
        ...buildWaitingDecisionRows({
          gates: waitingGates,
          goalConfirmations: waitingGoalConfirmations,
          verifications: waitingVerifications,
        }),
        ...buildUnansweredRejectionRows(bundle.shell.kind === 'value' ? bundle.shell.data.scorecard : null),
      ]),
    [bundle.approvals, bundle.asks, bundle.shell, keepersList, waitingGates, waitingGoalConfirmations, waitingVerifications],
  )

  const fleetGroups = useMemo(
    () =>
      buildCompanyFleetGroups({
        keepers: keepersList,
        shellGroups: bundle.shell.kind === 'value' ? bundle.shell.data.groups : [],
        window: win,
        nowSec,
      }),
    [keepersList, bundle.shell, win, nowSec],
  )

  const handoffs = useMemo(
    () =>
      buildTeamHandoffPulse(
        bundle.board.kind === 'value' ? bundle.board.data : [],
        keepersList,
        8,
      ),
    [bundle.board, keepersList],
  )

  const goalsSnapshot = bundle.goals.kind === 'value' ? bundle.goals.data : null
  const activeGoals = useMemo<readonly PulseGoalSummary[]>(() => {
    if (goalsSnapshot === null || goalsSnapshot.state !== 'ready') return []
    return goalsSnapshot.goals
      .filter((g) => {
        // A goal without a phase is not known to be finished, so it stays listed.
        const p = g.phase?.toLowerCase() ?? null
        return p !== 'completed' && p !== 'dropped'
      })
      .slice(0, 6)
  }, [goalsSnapshot])

  const candleDigest = bundle.candle.kind === 'value' ? bundle.candle.data : null
  const showCandleBalance =
    candleDigest !== null
    && candleDigest.policy_configuration === 'enabled'
    && (candleDigest.total_events > 0 || candleDigest.circulating_milli !== '0')

  const attentionErrors: string[] = []
  if (bundle.approvals.kind === 'failed') attentionErrors.push(`도구 승인 조회 실패: ${bundle.approvals.error.message}`)
  if (bundle.asks.kind === 'failed') attentionErrors.push(`Keeper 질문 조회 실패: ${bundle.asks.error.message}`)
  if (bundle.keepers.kind === 'failed') {
    attentionErrors.push(`Keeper 상태 조회 실패: ${bundle.keepers.error.message}`)
  } else if (bundle.keepers.kind === 'value' && bundle.keepers.refreshError) {
    attentionErrors.push(`Keeper 상태 갱신 실패: ${bundle.keepers.refreshError.message}`)
  }
  if (bundle.shell.kind === 'failed') attentionErrors.push(`${UNANSWERED_REJECTIONS_LABEL} 조회 실패: ${bundle.shell.error.message}`)
  attentionErrors.push(...waitingDecisionNotes.errors)
  const attentionUnchecked: string[] = []
  if (bundle.approvals.kind === 'absent' || bundle.approvals.kind === 'unreported') {
    attentionUnchecked.push('도구 승인 (미확인)')
  }
  if (bundle.asks.kind === 'absent' || bundle.asks.kind === 'unreported') {
    attentionUnchecked.push('Keeper 질문 (미확인)')
  }
  if (bundle.keepers.kind === 'absent' || bundle.keepers.kind === 'unreported') {
    attentionUnchecked.push('Keeper 상태 (미확인)')
  }
  // The scorecard carries the count. A scorecard that was not read, or was
  // read and names no count, leaves the rejections unchecked.
  if (
    bundle.shell.kind === 'absent' || bundle.shell.kind === 'unreported'
    || (bundle.shell.kind === 'value' && unansweredRejectionCount(bundle.shell.data.scorecard) === null)
  ) {
    attentionUnchecked.push(`${UNANSWERED_REJECTIONS_LABEL} (미확인)`)
  }
  attentionUnchecked.push(...waitingDecisionNotes.unchecked)
  const attentionLoading =
    bundle.approvals.kind === 'loading' || bundle.asks.kind === 'loading' || bundle.keepers.kind === 'loading'
    || bundle.shell.kind === 'loading' || waitingDecisionNotes.loading
  const attentionStale = late.approvals || late.asks || late.keepers
  // A row that reports a state and asks nobody for a decision does not turn
  // the pill to a warning on its own.
  const attentionAsksSomeone = attentionItems.some((item) => item.severity !== 'info')
  const attentionPillTone: 'bad' | 'warn' | 'info' | 'ok' =
    attentionErrors.length > 0
      ? 'bad'
      : attentionAsksSomeone || attentionUnchecked.length > 0
        ? 'warn'
        : attentionItems.length > 0 || attentionLoading
          ? 'info'
          : 'ok'
  const attentionPillText =
    attentionErrors.length > 0
      ? '조회 오류'
      : attentionUnchecked.length > 0
        ? (attentionItems.length > 0 ? `${attentionItems.length}건 · 일부 미확인` : '일부 미확인')
        : attentionLoading && attentionItems.length === 0
          ? '확인 중'
          : `${attentionItems.length}건`

  // Only a session that is not Admin sees who may read the accounts; a 403 to
  // an Admin session is a failed read with its error.
  const accountsAdminOnly = !canReadOperatorAccounts(authSession.value)
  const quotasOperator = useMemo<PulseOperatorReads | null>(
    () =>
      accountsAdminOnly
        ? null
        : { accounts: bundle.runtimeAccounts, resolved: bundle.runtimeResolved, metrics: bundle.runtimeMetrics24h },
    [accountsAdminOnly, bundle.runtimeAccounts, bundle.runtimeResolved, bundle.runtimeMetrics24h],
  )
  const runtimeUsage = useMemo(() => {
    if (bundle.runtimeAccounts.kind !== 'value' || bundle.runtimeResolved.kind !== 'value') return null
    return buildPulseRuntimeUsage({
      accounts: bundle.runtimeAccounts.data,
      resolved: bundle.runtimeResolved.data,
      metrics24h: bundle.runtimeMetrics24h.kind === 'value' ? bundle.runtimeMetrics24h.data : null,
      nowSec,
    })
  }, [bundle.runtimeAccounts, bundle.runtimeResolved, bundle.runtimeMetrics24h, nowSec])

  const renderRuntimeUsageBody = () => {
    if (accountsAdminOnly) {
      return html`<div className="pulse-empty" data-testid="pulse-runtime-usage-admin-only">${OPERATOR_ACCOUNTS_ADMIN_ONLY}</div>`
    }
    if (bundle.runtimeResolved.kind === 'loading' || bundle.runtimeAccounts.kind === 'loading') {
      return html`<div className="pulse-empty">사용 가능한 런타임 현황 불러오는 중…</div>`
    }
    if (bundle.runtimeResolved.kind === 'failed') {
      return html`<div className="ap-error" role="alert">런타임 현황 조회 실패: ${bundle.runtimeResolved.error.message}</div>`
    }
    if (bundle.runtimeAccounts.kind === 'failed') {
      return html`<div className="ap-error" role="alert">운영자 계정 조회 실패: ${bundle.runtimeAccounts.error.message}</div>`
    }
    if (runtimeUsage === null) {
      const unread = bundle.runtimeAccounts.kind === 'value' ? bundle.runtimeResolved : bundle.runtimeAccounts
      return html`<div className="pulse-empty">${formatObserved(unread)}</div>`
    }
    if (runtimeUsage.items.length === 0) {
      return html`
        <div className="pulse-empty">
          ${runtimeUsage.hiddenUnusableCount > 0
            ? `현재 바로 사용할 수 있는 런타임이 없습니다 (사용 불가 ${runtimeUsage.hiddenUnusableCount}개 숨김 — Runtime Quotas에서 확인).`
            : '등록된 런타임 사용량 스코프가 없습니다.'}
        </div>
      `
    }
    const renderRuntimeTile = (rt: (typeof runtimeUsage.items)[number]) => html`
      <button
        key=${rt.key}
        type="button"
        className="pulse-rt-tile"
        data-testid=${`pulse-rt-tile-${rt.providerId}`}
        title=${`${rt.name} · ${rt.primaryBadge} · ${rt.detailText}`}
        onClick=${() => props.onNavigate(ROUTE.runtimeQuotas)}
      >
        <div className="pulse-rt-head">
          <span className="pulse-rt-name">${rt.name}</span>
          <span className="pulse-pill" data-tone=${rt.tone}>${rt.primaryBadge}</span>
        </div>
        ${rt.usagePct !== null && html`
          <progress
            className="pulse-rt-bar"
            data-tone=${rt.barTone}
            max="100"
            value=${rt.usagePct}
          />
        `}
        <span className="pulse-rt-meta">${rt.detailText}</span>
      </button>
    `
    const measuredItems = runtimeUsage.items.filter((rt) => rt.primaryBadge !== '잔액 미확인')
    const unmeasuredItems = runtimeUsage.items.filter((rt) => rt.primaryBadge === '잔액 미확인')
    if (measuredItems.length > 0 && unmeasuredItems.length > 2) {
      return html`
        <div className="pulse-rt-grid">
          ${measuredItems.map(renderRuntimeTile)}
        </div>
        <details className="ap-disclosure pulse-rt-unmeasured" data-testid="pulse-rt-unmeasured-disclosure">
          <summary className="ap-disclosure-trigger">
            <span>잔액 미확인 런타임 ${unmeasuredItems.length}개 보기</span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="pulse-rt-grid">
              ${unmeasuredItems.map(renderRuntimeTile)}
            </div>
          </div>
        </details>
      `
    }
    return html`
      <div className="pulse-rt-grid">
        ${runtimeUsage.items.map(renderRuntimeTile)}
      </div>
    `
  }

  const worldMemory = bundle.worldMemory.kind === 'value' ? bundle.worldMemory.data : null

  return html`
    <div className="pulse-root" data-workspace="pulse">
      <header className="pulse-header">
        <h1>Fleet Pulse</h1>
        <div className="pulse-header-meta">
          <${OperatorBroadcast} />
          <${RefreshButton} onRefresh=${refreshAll} />
        </div>
      </header>

      <!-- 4-KPI Hero Strip -->
      <section className="pulse-kpis" aria-label="핵심 지표">
        ${kpis.map((kpi) => {
          const text = formatObserved(kpi.value)
          const isAbsent = kpi.value.kind === 'absent' || kpi.value.kind === 'unreported'
          return html`
            <button
              key=${kpi.id}
              type="button"
              className="pulse-kpi"
              data-kpi-id=${kpi.id}
              title=${kpi.exactTooltip ?? text}
              onClick=${() => props.onNavigate(kpi.route)}
            >
              <span className="pulse-kpi-top">
                <span className="pulse-kpi-icon"><${ShellIcon} name=${KPI_ICONS[kpi.id]} /></span>
                <${ShellIcon} name="chevron" size=${14} className="pulse-kpi-chevron" />
              </span>
              <span className="pulse-kpi-label">${kpi.label}</span>
              <span
                className="pulse-kpi-value tnum"
                data-tone=${kpi.tone}
                data-absent=${isAbsent ? 'true' : 'false'}
              >
                ${text}
              </span>
              ${kpi.secondary !== null && html`<span className="pulse-kpi-sub">${kpi.secondary}</span>`}
            </button>
          `
        })}
      </section>

      <${PulseQuotasLine} operator=${quotasOperator} onNavigate=${props.onNavigate} />

      <div className="pulse-grid">
        <div className="pulse-col">
          <!-- Company Fleet 24h Sparklines -->
          <section className="pulse-card" aria-label="회사별 Keeper 플릿">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>Company Fleet · 24h Activity</h2>
                <${PulseReadWarning} observation=${bundle.keepers} late=${late.keepers} />
              </div>
              <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.keepers)}>
                전체 Keeper →
              </button>
            </div>
            ${bundle.keepers.kind === 'loading'
              ? html`<div className="pulse-empty">플릿 상태 불러오는 중…</div>`
              : bundle.keepers.kind === 'failed'
                ? html`<div className="ap-error" role="alert">플릿 조회 실패: ${bundle.keepers.error.message}</div>`
                : bundle.keepers.kind === 'absent' || bundle.keepers.kind === 'unreported'
                  ? html`<div className="pulse-empty">${formatObserved(bundle.keepers)}</div>`
                  : fleetGroups.length === 0
                    ? html`<div className="pulse-empty">등록된 Keeper 없음</div>`
                    : html`
                      <div className="pulse-fleet-groups">
                        ${fleetGroups.map((group) => {
                          const turnFmt = formatCompactCount(group.turnsInWindow)
                          const okTurns = group.okTurnsInWindow ?? group.turnsInWindow
                          const restedTurns = group.restedTurnsInWindow ?? 0
                          const failedTurns = group.failedTurnsInWindow ?? 0
                          const restingCount = group.restingCount ?? 0
                          const groupLabel = keeperGroupLabel(group.group)
                          const groupKey = group.group === undefined ? 'unknown'
                            : group.group === null ? 'unassigned' : `named-${group.group}`
                          return html`
                            <article key=${groupKey} className="pulse-fleet-group">
                              <div className="pulse-fleet-group-head">
                                <span className="pulse-fleet-group-name">${groupLabel}</span>
                                <div className="pulse-header-meta">
                                  <span className="pulse-pill" data-tone=${group.activeCount > 0 ? 'ok' : 'default'}>
                                    ${group.activeCount}/${group.keepers.length} active
                                  </span>
                                  ${group.failingCount > 0 && html`
                                    <span className="pulse-pill" data-tone="bad">
                                      ⚠ ${group.failingCount} fault
                                    </span>
                                  `}
                                  ${restingCount > 0 && html`
                                    <span className="pulse-pill" data-tone="warn">
                                      ⏸ ${restingCount} rest
                                    </span>
                                  `}
                                  ${failedTurns > 0 && html`
                                    <span className="pulse-pill" data-tone="bad" title=${`성공 ${okTurns} · 휴식 ${restedTurns} · 실패 ${failedTurns}`}>
                                      ✕ ${formatCompactCount(failedTurns).short} fail
                                    </span>
                                  `}
                                  <span
                                    className="pulse-pill"
                                    data-tone="brass"
                                    title=${`24h 턴 총 ${turnFmt.exact} (성공 ${okTurns} · 휴식 ${restedTurns} · 실패 ${failedTurns})`}
                                  >
                                    ${turnFmt.short} turns/24h
                                  </span>
                                  <button
                                    type="button"
                                    className="btn-ghost btn-compact"
                                    data-testid="pulse-sparkline-disclosure"
                                    aria-label=${`${groupLabel} 24시간 턴 추이`}
                                    aria-expanded=${openSparklines.has(group.group) ? 'true' : 'false'}
                                    onClick=${() => {
                                      setOpenSparklines((prev) => {
                                        const next = new Set(prev)
                                        if (next.has(group.group)) next.delete(group.group)
                                        else next.add(group.group)
                                        return next
                                      })
                                    }}
                                  >
                                    추이 ${openSparklines.has(group.group) ? '▾' : '▸'}
                                  </button>
                                </div>
                              </div>

                              <div className="pulse-keeper-grid">
                                ${group.keepers.map((k) => {
                                  const ctxObs = observeKeeperContextPct(k)
                                  const isEstimated = k.context_ratio == null && k.context_provenance === 'estimated' && k.estimated_context_ratio != null
                                  const ctxText = ctxObs.kind === 'value'
                                    ? `${isEstimated ? '~' : ''}${ctxObs.data}%`
                                    : formatObserved(ctxObs, (v) => `${v}%`)
                                  const ctxTitle = k.context_tokens != null && k.context_max != null
                                    ? `${k.context_tokens.toLocaleString('en-US')} / ${k.context_max.toLocaleString('en-US')} tok`
                                    : isEstimated
                                      ? `추정 컨텍스트 (~${ctxObs.kind === 'value' ? ctxObs.data : '?'}%)`
                                      : k.context_unavailable_reason
                                        ? `컨텍스트 미측정 (${k.context_unavailable_reason})`
                                        : 'Context 비율'
                                  const active = isKeeperActive(k)
                                  const failing = isKeeperFailing(k)
                                  const resting = !failing && isKeeperPathResting(k)
                                  const tileSub = k.attention.state === 'blocked'
                                    ? `⚠ ${k.attention.summary}`
                                    : resting
                                      ? `⏸ 휴식${k.runtime_path_rest?.runtime_id ? ` · ${k.runtime_path_rest.runtime_id}` : ''}`
                                      : k.paused
                                        ? 'paused'
                                        : k.phase
                                  return html`
                                    <button
                                      key=${k.name}
                                      type="button"
                                      className="pulse-keeper-tile"
                                      title=${tileSub}
                                      onClick=${() => props.onNavigate(keeperPath(k.name, 'chat'))}
                                    >
                                      <div className="pulse-keeper-tile-left">
                                        <${KeeperBadge}
                                          id=${k.name}
                                          size="md"
                                          variant="sigil"
                                          portrait=${true}
                                          beat=${active}
                                        />
                                        <div className="pulse-keeper-tile-meta">
                                          <span className="pulse-keeper-tile-name">${k.name}</span>
                                          <span className="pulse-keeper-tile-sub">
                                            ${tileSub}
                                          </span>
                                        </div>
                                      </div>
                                      <span
                                        className="pulse-pill"
                                        data-ctx="true"
                                        data-tone=${keeperCtxTone(ctxObs)}
                                        title=${ctxTitle}
                                      >
                                        Ctx ${ctxText}
                                      </span>
                                    </button>
                                  `
                                })}
                              </div>

                              ${openSparklines.has(group.group) && html`
                                <div className="pulse-spark-wrap">
                                  <${UPlotChart}
                                    id=${`pulse-spark-${groupKey}`}
                                    title=${`${groupLabel} · 24h 턴 추이`}
                                    data=${group.sparklineData}
                                    series=${SPARKLINE_SERIES}
                                    height=${92}
                                    syncCrosshair=${true}
                                    emptyLabel="해당 구간 턴 기록 없음"
                                  />
                                </div>
                              `}
                            </article>
                          `
                        })}
                      </div>
                    `}
          </section>

          <!-- Multi-Keeper Team Handoff & Succession Strip (Zero Cytoscape) -->
          <section className="pulse-card" aria-label="팀 핸드오프 및 협업 펄스">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>Team Handoff & Succession Pulse</h2>
                <${PulseReadWarning} observation=${bundle.board} late=${late.board} />
              </div>
              <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.knowledgeBoard)}>
                Board 열기 →
              </button>
            </div>
            ${bundle.board.kind === 'loading'
              ? html`<div className="pulse-empty">Board 신호 불러오는 중…</div>`
              : bundle.board.kind === 'failed'
                ? html`<div className="ap-error" role="alert">Board 조회 실패: ${bundle.board.error.message}</div>`
                : handoffs.length === 0
                  ? html`<div className="pulse-empty">최근 다중 Keeper 핸드오프/승계 신호 없음</div>`
                  : html`
                  <div className="pulse-handoff-list">
                    ${handoffs.map((h) => html`
                      <button
                        key=${h.id}
                        type="button"
                        className="pulse-handoff-row"
                        onClick=${() => props.onNavigate(h.route)}
                      >
                        <${KeeperBadge} id=${h.fromKeeper} size="sm" portrait=${knownKeeperSet.has(h.fromKeeper)} />
                        ${h.toKeepers.length > 0 && html`
                          <span className="pulse-handoff-arrow" aria-hidden="true">
                            ${h.kind === 'succession' ? '⇒' : '→'}
                          </span>
                          ${h.toKeepers.map((target) => html`
                            <${KeeperBadge} key=${target} id=${target} size="sm" portrait=${knownKeeperSet.has(target)} />
                          `)}
                        `}
                        <span className="pulse-handoff-title">${h.title}</span>
                        <span className="pulse-pill" data-tone=${h.kind === 'succession' ? 'brass' : 'info'}>
                          ${h.kind === 'succession' ? 'Succession' : h.kind === 'handoff' ? 'Handoff' : `${h.replyCount} replies`}
                        </span>
                      </button>
                    `)}
                  </div>
                `}
          </section>
        </div>

        <div className="pulse-col">
          <!-- Attention Queue Card -->
          <section className="pulse-card" aria-label="주의 필요 대기열">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>Attention Queue</h2>
                <span className="pulse-pill" data-tone="warn" data-stale=${attentionStale ? 'true' : 'false'} aria-hidden=${attentionStale ? undefined : 'true'}>지연됨</span>
              </div>
              <div className="pulse-header-meta">
                ${attentionElsewhere !== null && html`
                  <span
                    className="pulse-pill"
                    data-attention-elsewhere="true"
                    title=${attentionElsewhere}
                    aria-label=${attentionElsewhere}
                  >
                    판정 대기 ${attentionElsewhereTotal}건
                  </span>
                `}
                <span className="pulse-pill" data-tone=${attentionPillTone}>
                  ${attentionPillText}
                </span>
                <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workInbox)}>
                  Inbox →
                </button>
              </div>
            </div>
            ${attentionErrors.length > 0 && html`
              <div className="ap-error" role="alert">${attentionErrors.join(' · ')}</div>
            `}
            ${attentionUnchecked.length > 0 && html`
              <div className="pulse-empty" role="note" data-attention-unchecked="true">
                미확인 소스: ${attentionUnchecked.join(' · ')}
              </div>
            `}
            ${attentionLoading && attentionItems.length === 0
              ? html`<div className="pulse-empty">대기열 불러오는 중…</div>`
              : attentionItems.length === 0
                ? (attentionErrors.length > 0
                    ? html`<div className="pulse-empty">일부 소스 조회 실패로 대기열을 확정할 수 없습니다.</div>`
                    : attentionUnchecked.length > 0
                      ? html`<div className="pulse-empty">확인된 대기 항목 없음 (일부 소스 미확인).</div>`
                      : html`<div className="pulse-empty" data-testid="pulse-attn-empty">처리가 필요한 대기 항목이 없습니다.</div>`)
                : html`
                  <div className="pulse-attn-list">
                    ${attentionRowsShown(attentionItems, attentionExpanded).map((item) => html`
                      <div key=${item.id} className="pulse-attn-row" data-sev=${item.severity}>
                        <div className="pulse-attn-main">
                          <span className="pulse-attn-title" title=${item.title}>
                            ${item.severity === 'critical' ? '⚠ ' : ''}${item.title}
                          </span>
                          <span className="pulse-attn-detail" title=${attentionDetailLine(item)}>${attentionDetailLine(item)}</span>
                        </div>
                        <div className="pulse-attn-actions">
                          <${AttentionClock}
                            item=${item}
                            ageTitle=${item.kind === 'goal_confirmation' ? '시간은 마지막 변경부터' : undefined}
                          />
                          <button
                            type="button"
                            className="btn-ghost"
                            onClick=${() => {
                              const row = item.raw
                              if (item.kind === 'keeper_failure' && isPulseKeeperRow(row)) {
                                props.onInspect({
                                  title: item.title,
                                  subtitle: item.keeper ?? undefined,
                                  kind: item.kind,
                                  data: row,
                                  render: () => renderPulseKeeperErrorDetail(row),
                                })
                              } else {
                                props.onInspect({
                                  title: item.title,
                                  subtitle: item.keeper ?? undefined,
                                  kind: item.kind,
                                  data: row,
                                })
                              }
                            }}
                          >
                            미리보기
                          </button>
                          <button
                            type="button"
                            className="btn-primary"
                            onClick=${() => props.onNavigate(item.route)}
                          >
                            이동
                          </button>
                        </div>
                      </div>
                    `)}
                  </div>
                  ${attentionRowsHidden(attentionItems.length) > 0 && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="pulse-attn-more"
                      aria-expanded=${attentionExpanded}
                      onClick=${() => setAttentionExpanded((open) => !open)}
                    >
                      ${attentionExpanded
                        ? `급한 ${ATTENTION_PREVIEW_ROWS}건만 보기`
                        : `외 ${attentionRowsHidden(attentionItems.length)}건 모두 보기`}
                    </button>
                  `}
                `}
          </section>

          <!-- Active Goals -->
          <section className="pulse-card" aria-label="진행 중인 Goals">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>Active Goals</h2>
                <${PulseReadWarning} observation=${bundle.goals} late=${late.goals} />
              </div>
              <div className="pulse-header-meta">
                ${goalsSnapshot?.state === 'approval_queue_unavailable' && html`
                  <span className="pulse-pill" data-tone="bad">승인 대기열 읽기 실패</span>
                `}
                ${goalsSnapshot?.state === 'ready' && goalsSnapshot.pending_approval_total !== null && html`
                  <span className="pulse-pill" data-tone=${goalsSnapshot.pending_approval_total > 0 ? 'warn' : 'default'}>
                    승인 대기 ${goalsSnapshot.pending_approval_total}
                  </span>
                `}
                <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workGoals)}>
                  Goals →
                </button>
              </div>
            </div>
            ${bundle.goals.kind === 'loading'
              ? html`<div className="pulse-empty">Goal 목록 불러오는 중…</div>`
              : bundle.goals.kind === 'failed'
                ? html`<div className="ap-error" role="alert">Goal 조회 실패: ${bundle.goals.error.message}</div>`
                : goalsSnapshot?.state === 'approval_queue_unavailable'
                  ? html`<div className="ap-error" role="alert">승인 대기열을 읽지 못해 Goal 목록과 승인 수를 확인할 수 없습니다: ${goalsSnapshot.title} (${goalsSnapshot.detail})</div>`
                : goalsSnapshot === null
                  ? html`<div className="pulse-empty">${formatObserved(bundle.goals)}</div>`
                : activeGoals.length === 0
                  ? html`<div className="pulse-empty">활성 Goal 없음</div>`
                  : html`
                    <div className="pulse-goal-list">
                      ${activeGoals.map((g) => html`
                        <button
                          key=${g.id}
                          type="button"
                          className="pulse-goal-row"
                          onClick=${() => props.onNavigate(entityPath(ROUTE.workGoals, g.id))}
                        >
                          <span className="pulse-goal-title" title=${g.title}>${g.title}</span>
                          <div className="pulse-goal-badges">
                            <span className="pulse-pill" data-tone=${g.phase === null ? 'default' : goalPhaseTone(g.phase)} title=${g.phase ?? '서버가 phase 를 보내지 않음'}>
                              ${g.phase ?? 'phase 미확인'}
                            </span>
                            <span className="pulse-pill">
                              ${g.task_done_count}/${g.task_count}
                            </span>
                            ${g.pending_approval_count > 0 && html`
                              <span className="pulse-pill" data-tone="warn" title=${g.sub_goal_count > 0 ? `하위 Goal ${g.sub_goal_count}개 포함` : '이 Goal 의 승인 대기'}>
                                승인 ${g.pending_approval_count}
                              </span>
                            `}
                            ${g.awaiting_verification_count > 0 && html`
                              <span className="pulse-pill" data-tone="warn">
                                검증 ${g.awaiting_verification_count}
                              </span>
                            `}
                          </div>
                        </button>
                      `)}
                    </div>
                  `}
          </section>

          <${PulseTaskLoopCard} win=${win} onNavigate=${props.onNavigate} />

          <!-- World Memory & Candle Pulse Digest (flat cards, no nested h2 or double padding) -->
          ${(() => {
            const worldMemoryCard = html`
              <section className="pulse-card" aria-label="World Memory">
                <div className="pulse-card-head">
                  <h2>World Memory</h2>
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.knowledgeMemory)}>
                    Memory →
                  </button>
                </div>
                ${bundle.worldMemory.kind === 'failed'
                  ? html`<div className="ap-error" role="alert">World Memory 조회 실패: ${bundle.worldMemory.error.message}</div>`
                  : worldMemory === null
                    ? html`<div className="pulse-empty">${formatObserved(bundle.worldMemory)}</div>`
                    : html`
                      <div className="pulse-kv-grid">
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">Claims</span>
                          <span className="pulse-kv-v">${formatCompactCount(worldMemory.claims_count).short}</span>
                        </div>
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">Facts</span>
                          <span className="pulse-kv-v">${formatCompactCount(worldMemory.facts_count).short}</span>
                        </div>
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">Conflicts</span>
                          <span className="pulse-kv-v">${worldMemory.conflicts_count}</span>
                        </div>
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">Wiki Pages</span>
                          <span className="pulse-kv-v">
                            ${worldMemory.wiki_count !== null ? worldMemory.wiki_count : '없음'}
                          </span>
                        </div>
                      </div>
                    `}
              </section>
            `

            if (showCandleBalance && candleDigest !== null) {
              return html`
                <div className="pulse-digest-grid" aria-label="World Memory 및 Candle 요약">
                  ${worldMemoryCard}
                  <section className="pulse-card" data-accent="brass" aria-label="Candle Economy">
                    <div className="pulse-card-head">
                      <h2>Candle Economy</h2>
                      <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workCandle)}>
                        Candle →
                      </button>
                    </div>
                    <div className="pulse-kv-grid">
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">Circulating</span>
                        <span className="pulse-kv-v">
                          ${formatObserved(formatMilliCandle(candleDigest.circulating_milli))} C
                        </span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">Holders</span>
                        <span className="pulse-kv-v">${candleDigest.active_keepers}</span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">Events</span>
                        <span className="pulse-kv-v">${candleDigest.total_events}</span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">Half-life</span>
                        <span className="pulse-kv-v">
                          ${candleDigest.half_life_hours !== null ? `${candleDigest.half_life_hours}h` : '없음'}
                        </span>
                      </div>
                    </div>
                  </section>
                </div>
              `
            }

            if (bundle.candle.kind !== 'failed') {
              return worldMemoryCard
            }

            return html`
              ${worldMemoryCard}
              <details
                className="ap-disclosure pulse-candle-disclosure"
                data-testid="pulse-candle-disclosure"
                aria-label="Candle Economy"
              >
                <summary className="ap-disclosure-trigger">
                  <span>Candle Economy · 조회 실패</span>
                  <span aria-hidden="true">▸</span>
                </summary>
                <div className="ap-disclosure-body">
                  <div className="pulse-card-head">
                    <div className="ap-error" role="alert">Candle 조회 실패: ${bundle.candle.error.message}</div>
                    <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workCandle)}>
                      Candle →
                    </button>
                  </div>
                </div>
              </details>
            `
          })()}
          <${PulseObservabilityPanel} onInspect=${props.onInspect} />
        </div>
      </div>

      <!-- Compact 1-line Available Runtimes disclosure placed below Fleet & Attention -->
      <details
        className="ap-disclosure pulse-runtime-disclosure"
        data-testid="pulse-runtime-usage"
        aria-label="사용 가능한 런타임 사용량 및 잔액"
        open=${(bundle.runtimeResolved.kind === 'failed' || (!accountsAdminOnly && bundle.runtimeAccounts.kind === 'failed')) || undefined}
      >
        <summary className="ap-disclosure-trigger">
          <span className="pulse-card-title-group">
            <span>Available Runtimes</span>
            <${PulseReadWarning} observation=${bundle.runtimeResolved} late=${late.runtimeResolved} />
            ${!accountsAdminOnly && html`
              <${PulseReadWarning} observation=${bundle.runtimeAccounts} late=${late.runtimeAccounts} />
            `}
          </span>
          <span className="pulse-header-meta">
            ${runtimeUsage !== null && html`
              <span className="pulse-pill" data-tone=${runtimeUsage.usableCount > 0 ? 'ok' : 'warn'}>
                사용 가능 ${runtimeUsage.usableCount}
              </span>
              ${runtimeUsage.creditTotalEntries.map((entry) => html`
                <span key=${entry.currency} className="pulse-pill" data-tone="info">
                  ${entry.formatted}
                </span>
              `)}
              ${runtimeUsage.runtimeCalls24h !== null && html`
                <span className="pulse-pill">
                  호출 ${runtimeUsage.runtimeCalls24h}${runtimeUsage.runtimeCostUsd24h === null ? '' : ` · ${formatUsd(runtimeUsage.runtimeCostUsd24h)}`}
                </span>
              `}
              ${runtimeUsage.hiddenUnusableCount > 0 && html`
                <span className="pulse-pill" data-testid="pulse-runtime-hidden-count">
                  숨김 ${runtimeUsage.hiddenUnusableCount}
                </span>
              `}
            `}
            <span aria-hidden="true">▸</span>
          </span>
        </summary>
        <div className="ap-disclosure-body">
          <div className="pulse-card-head">
            <span aria-hidden="true"></span>
            <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.runtimeQuotas)}>
              Runtime Quotas →
            </button>
          </div>
          ${renderRuntimeUsageBody()}
        </div>
      </details>
    </div>
  `
}

export default PulseWorkspace
