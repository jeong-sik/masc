import { keeperGroupLabel } from '../../lib/keeper-group'
/**
 * Workspace 1: `1 Pulse` (`/pulse`)
 *
 * - Hero Strip (Keepers at work, Tasks done and turns in 24 hours),
 *   zero empty `0.000 Candle` box.
 * - Quotas line (open turns, usable and blocked accounts, 24h cost) under the
 *   strip, counted as 「지금 실행」 counts them (RFC quotas D10).
 * - Attention Queue Card (pending Approvals / Keeper Asks / Channel Gate /
 *   Goal confirmations / awaiting verifications / Failed Keepers).
 * - Company Fleet 24h Sparklines (`uPlot` synced to global `timeWindow` + 28–36px portrait avatars).
 * - Lightweight Multi-Keeper Team Handoff & Succession Strip (zero Cytoscape).
 * - Active Goals + World Memory / Candle Pulse Digest linking into `/work/*` and `/knowledge/*`.
 */

import { html } from '../../lib/html'
import { GOAL_PHASE_COPY, NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { Suspense, useCallback, useEffect, useId, useMemo, useRef, useState } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { goalPhaseSemanticTone, parseCanonicalGoalPhase } from '../../lib/goal-phase-tone'
import { formatRelativeTime, formatTimestampKo, unixSecondsToDate } from '../../lib/format-time'
import { contextSeverityTone, EFFECT_REVIEW, EFFECT_REVIEW_STEP, formatMilliCandleObserved, isKeeperPathResting, keeperOperatorAction } from '../../api/keeper-diagnostics'
import { formatObserved, observedAbsent, observedLoading, resourceCache, type Observed } from '../../core/resource-cache'
import { followReads } from '../../core/observer-notice'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
} from '../../core/observer'
import {
  timeWindow,
  type TimeWindow,
} from '../../core/time-window'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, sessionEpoch, type AuthSession } from '../../core/auth'
import { READ_LATE_AFTER_MS, useLateRead, useStayedTrue } from '../../core/late-read'
import { KeeperBadge } from '../../components/keeper-badge'
import { prefersReducedMotion } from '../../components/common/pan-zoom'
import { ReadAgain } from '../../components/common/read-state'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { ShellIcon, type ShellIconName } from '../../shell/icons'
import type { WorkspaceViewProps } from '../types'
import { OperatorBroadcast } from './operator-broadcast'
import {
  loadPulseBundle,
  loadPulseKeepersAfterChange,
  loadPulseSourcesAfterChange,
  PULSE_CACHE_KEYS,
  PULSE_KEEPER_READS,
  PULSE_NOTICE_DELAY_MS,
  PULSE_OBSERVER_TOPICS,
  PULSE_SOURCE_KEYS,
  PULSE_SOURCE_READS,
  PULSE_TASK_LOOP_TOPICS,
  readPulseBundle,
  type PulseLoadBundle,
} from './pulse-data'
import { PulseQuotasLine, type PulseOperatorReads } from './pulse-quotas-line'
import { ownPulseTabReads } from './pulse-route-reads'
import { countActivity, runningCount } from '../../lib/keeper-activity'
import { loadKeeperRoster } from '../keepers/keeper-roster-read'
import { useOpenTurns } from '../runtime/use-running-turns'
import { canReadOperatorAccounts } from '../runtime/operator-accounts-read'
import {
  ATTENTION_PREVIEW_ROWS,
  AttentionClock,
  attentionRowsShown,
} from './pulse-attention-clock'
import {
  buildUnansweredRejectionRows,
  UNANSWERED_REJECTIONS_LABEL,
  unansweredRejectionCount,
} from './pulse-unanswered-rejections'
import { KeeperForksFleetStrip } from '../keepers/keeper-forks-fleet-strip'
import { formatDueAt } from '../keepers/keeper-status-sentence'
import { keeperPhaseLabel } from '../keepers/keeper-health'
import { PulseTaskLoopCard } from './pulse-task-loop'
import { PulseFailedTurnsPanel } from './pulse-failed-turns'
import { readTaskLoopAfterChange, refreshTaskLoop, taskLoopReadOf } from './pulse-task-loop-reads'
import {
  buildWaitingDecisionRows,
  waitingDecisionSourceNotes,
  waitingElsewhereCount,
  waitingElsewhereNote,
} from './pulse-waiting-decisions'
import {
  effectiveHitlSourceStatus,
  hitlLoading,
  pendingAddonAsks,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pendingVerifications,
  readPendingHitlNow,
} from '../../shell/shell-state'
import {
  attentionDetailLine,
  buildAttentionQueue,
  buildCompanyFleetGroups,
  buildPulseKpis,
  buildTeamHandoffPulse,
  formatCompactCount,
  isKeeperFailing,
  keeperActivities,
  attentionEntryRows,
  groupAttentionRows,
  observeKeeperContextPct,
  orderAttentionRows,
} from './pulse-model'
import type {
  PulseReliabilityScorecardProps,
  ReliabilitySafetyObservation,
} from './pulse-reliability-scorecard'
import type {
  PulseAttentionItem,
  PulseGoalSummary,
  PulseKeeperRow,
  PulseKpiCard,
} from './types'
import './pulse.css'
import './pulse-ux.css'
import { ROUTE, entityPath, keeperPath } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'

const KPI_ICONS: Record<PulseKpiCard['id'], ShellIconName> = {
  active_keepers: 'keepers',
  tasks_24h: 'work',
  turns_24h: 'pulse',
}

const pulseReliabilityScorecard = createPreloadableLazy<PulseReliabilityScorecardProps>(
  async () => (await import('./pulse-reliability-scorecard')).PulseReliabilityScorecard,
)

function pulseScorecardSessionKey(session: AuthSession, epoch: number): string {
  if (session.kind === 'signed_in') {
    return `${epoch}:signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}`
  }
  return `${epoch}:${session.kind}`
}

function PulseReliabilityScorecardStrip({ initialOpen }: { readonly initialOpen: boolean }) {
  const panelId = useId()
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canRead = canAccessMemberWorkspace(session)
  const sessionKey = pulseScorecardSessionKey(session, epoch)
  const [isOpen, setIsOpen] = useState(initialOpen)
  const [observedSafety, setObservedSafety] = useState<{
    readonly sessionKey: string
    readonly observation: ReliabilitySafetyObservation
  } | null>(null)
  const activeSessionKeyRef = useRef(sessionKey)
  activeSessionKeyRef.current = sessionKey

  useEffect(() => {
    if (initialOpen) setIsOpen(true)
  }, [initialOpen])

  useEffect(() => {
    // Drop cached safety badges immediately whenever account, permission, or sessionEpoch changes.
    setObservedSafety(null)
  }, [sessionKey, canRead])

  const handleSafetyObserved = useCallback((observation: ReliabilitySafetyObservation | null) => {
    const key = activeSessionKeyRef.current
    if (observation === null) {
      setObservedSafety(null)
      return
    }
    setObservedSafety({ sessionKey: key, observation })
  }, [])

  const activeSafety = canRead && observedSafety !== null && observedSafety.sessionKey === sessionKey
    ? observedSafety.observation
    : null
  const officialViolations = activeSafety !== null && (activeSafety.officialExternalViolations ?? 0) > 0
    ? activeSafety.officialExternalViolations!
    : 0
  const smokeViolations = activeSafety !== null && (activeSafety.internalSmokeViolations ?? 0) > 0
    ? activeSafety.internalSmokeViolations!
    : 0

  const preload = () => { void pulseReliabilityScorecard.preload().catch(() => {}) }
  return html`
    <section
      className="ap-disclosure"
      data-testid="pulse-reliability-scorecard-strip"
      aria-label="신뢰성 점수표"
    >
      <button
        type="button"
        className="ap-disclosure-trigger"
        data-testid="pulse-reliability-scorecard-toggle"
        aria-expanded=${isOpen ? 'true' : 'false'}
        aria-controls=${panelId}
        onPointerEnter=${preload}
        onFocus=${preload}
        onClick=${() => setIsOpen((open) => !open)}
      >
        <span>신뢰성 점수표</span>
        ${officialViolations > 0 && html`
          <span
            className="pulse-pill"
            data-tone="bad"
            data-testid="pulse-reliability-collapsed-official-violation"
          >
            공식 외부 안전 위반 ${officialViolations}건
          </span>
        `}
        ${smokeViolations > 0 && html`
          <span
            className="pulse-pill"
            data-tone="bad"
            data-testid="pulse-reliability-collapsed-smoke-violation"
          >
            내부 스모크 안전 위반 ${smokeViolations}건
          </span>
        `}
      </button>
      <div id=${panelId} hidden=${!isOpen}>
        ${isOpen && html`
          <div className="ap-disclosure-body">
            <${ErrorBoundary}
              label="신뢰성 점수표"
              fallback=${() => html`
                <div className="ap-error" role="alert">신뢰성 점수표 화면을 불러오지 못했습니다.</div>
              `}
            >
              <${Suspense} fallback=${html`<div className="pulse-empty" role="status">신뢰성 점수표 불러오는 중…</div>`}>
                <${pulseReliabilityScorecard.Component} onSafetyObserved=${handleSafetyObserved} />
              <//>
            <//>
          </div>
        `}
      </div>
    </section>
  `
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
    label: '턴',
    colorToken: '--brass-1',
    width: 1.75,
    fillAlpha: 0.16,
  },
]

function formatLastFailureTime(atUnix: number): { readonly label: string; readonly title: string } {
  if (!Number.isFinite(atUnix)) {
    return { label: '시각 미확인', title: String(atUnix) }
  }
  return {
    label: `${formatRelativeTime(atUnix)} · ${formatTimestampKo(atUnix)}`,
    title: `${unixSecondsToDate(atUnix).toISOString()} (@${atUnix})`,
  }
}

function renderPulseKeeperErrorDetail(row: PulseKeeperRow) {
  const laneFailures = row.runtime_lane_failures ?? []
  const hasBlocker = row.runtime_blocker_summary != null
  const rest = row.runtime_path_rest?.status === 'resting' ? row.runtime_path_rest : null
  const hasIssue = row.directory_issue != null
  const hasBootRefusal = row.boot_refusal !== null
  const hasLane = laneFailures.length > 0
  const hasLast = row.last_failure != null
  const action = keeperOperatorAction(row)
  const next = action?.kind === EFFECT_REVIEW ? EFFECT_REVIEW_STEP : row.next_action
  const hasAction = action !== null || next != null
  const hasAny = hasBootRefusal || hasBlocker || rest !== null || hasIssue || hasLane || hasLast || hasAction
  const hasRawDiag =
    row.runtime_blocker_signature != null
    || laneFailures.some((f) =>
      f.failure_kind != null
      || f.provider != null
      || f.network_kind != null
      || f.failure_detail != null
      || f.fault_kind != null
      || f.dispatch != null)
  const lastFailureTime = row.last_failure?.at_unix != null
    ? formatLastFailureTime(row.last_failure.at_unix)
    : null
  return html`
    <div className="pulse-keeper-error">
      <div className="pulse-kv-grid">
        <div className="pulse-kv">
          <span className="pulse-kv-k">Keeper</span>
          <span className="pulse-kv-v">${row.name}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">상태 / 단계</span>
          <span className="pulse-kv-v">${row.health} / ${row.phase}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">진행 상태</span>
          <span className="pulse-kv-v">${row.status}</span>
        </div>
        <div className="pulse-kv">
          <span className="pulse-kv-k">모델 순서 / 모델</span>
          <span className="pulse-kv-v">${row.runtime_id ?? '미확인'}</span>
        </div>
      </div>
      ${hasAny
        ? html`
          <div className="pulse-keeper-error-body">
            ${row.boot_refusal && html`
              <div className="pulse-keeper-error-row"><strong>켜지 못한 까닭</strong>: ${row.boot_refusal}</div>
            `}
            ${row.runtime_blocker_summary && html`
              <div className="pulse-keeper-error-row">
                <strong>차단 사유</strong>: ${row.runtime_blocker_summary}
              </div>
            `}
            ${hasAction && html`
              <div className="pulse-keeper-error-row pulse-keeper-error-next">
                ${action
                  ? html`<span><strong>조치</strong> ${action.label}${action.reason ? ` (${action.reason})` : ''}</span>`
                  : null}
                ${next ? html`<span><strong>다음 단계</strong> ${next}</span>` : null}
              </div>
            `}
            ${rest && html`
              <div className="pulse-keeper-error-row">
                <strong>모델 휴식</strong>: ${rest.runtime_id ?? row.runtime_id ?? '미확인'}
                ${rest.release_at ? ` · 해제 ${formatDueAt(rest.release_at)}` : ''}
                ${rest.release_basis ? ` (${rest.release_basis})` : ''}
              </div>
            `}
            ${row.directory_issue && html`
              <div className="pulse-keeper-error-row"><strong>설정 오류</strong>: ${row.directory_issue}</div>
            `}
            ${row.last_failure && html`
              <div className="pulse-keeper-error-row">
                <strong>최근 실패</strong>: ${row.last_failure.cause}
                ${lastFailureTime !== null
                  ? html` <span title=${lastFailureTime.title}>(${lastFailureTime.label})</span>`
                  : null}
              </div>
            `}
            ${hasLane && html`
              <div className="pulse-keeper-error-row">
                <strong>부른 모델별 오류</strong>:
                <div className="pulse-keeper-lane-list">
                  ${laneFailures.map((f, idx) => html`
                    <div className="pulse-keeper-lane" key=${`${f.runtime_id ?? 'lane'}:${f.attempt ?? idx}:${f.summary}`}>
                      <div>
                        <span className="mono">${f.runtime_id ?? '순서'}${f.attempt != null ? ` · ${f.attempt + 1}번째` : ''}</span>
                      </div>
                      <div>${f.summary}</div>
                    </div>
                  `)}
                </div>
              </div>
            `}
            ${hasRawDiag && html`
              <details className="pulse-raw-diag" data-testid="pulse-raw-diagnostics">
                <summary className="pulse-raw-diag-summary">원시 진단 보기</summary>
                <div className="pulse-raw-diag-body">
                  ${row.runtime_blocker_signature != null && html`
                    <div className="pulse-raw-diag-row mono">signature: ${row.runtime_blocker_signature}</div>
                  `}
                  ${laneFailures.map((f, idx) => {
                    const hasLaneMeta =
                      f.failure_kind != null
                      || f.provider != null
                      || f.network_kind != null
                      || f.failure_detail != null
                      || f.fault_kind != null
                      || f.dispatch != null
                    if (!hasLaneMeta) return null
                    return html`
                      <div className="pulse-raw-diag-row mono" key=${`raw-${f.runtime_id ?? 'lane'}:${f.attempt ?? idx}:${f.summary}`}>
                        <span>${f.runtime_id ?? 'order'}${f.attempt != null ? ` · attempt ${f.attempt}` : ''}</span>
                        ${f.fault_kind ? html`<span>fault:${f.fault_kind}</span>` : null}
                        ${f.dispatch ? html`<span>dispatch:${f.dispatch}</span>` : null}
                        ${f.failure_kind ? html`<span>kind:${f.failure_kind}</span>` : null}
                        ${f.provider ? html`<span>provider:${f.provider}</span>` : null}
                        ${f.network_kind ? html`<span>network:${f.network_kind}</span>` : null}
                        ${f.failure_detail ? html`<span>${f.failure_detail}</span>` : null}
                      </div>
                    `
                  })}
                </div>
              </details>
            `}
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
  const bundle = readPulseBundle()
  const canRead = canAccessMemberWorkspace(authSession.value)
  const loopKey = taskLoopReadOf(win).key
  const openTurns = useOpenTurns()
  const sources: Readonly<Record<keyof PulseLoadBundle | 'openTurns' | 'taskLoop', Observed<unknown>>> = {
    ...bundle,
    openTurns: canRead ? openTurns : observedAbsent(),
    taskLoop: canRead ? resourceCache.observe<unknown>(loopKey).value : observedAbsent(),
  }
  // Time each source separately. Two short consecutive reads must not
  // add up to a late read. The header covers the same set as the timers.
  const late = {
    shell: useLateRead(sources.shell),
    keepers: useLateRead(sources.keepers),
    openTurns: useLateRead(sources.openTurns),
    board: useLateRead(sources.board),
    goals: useLateRead(sources.goals),
    costs: useLateRead(sources.costs),
    runtimeAccounts: useLateRead(sources.runtimeAccounts),
    runtimeResolved: useLateRead(sources.runtimeResolved),
    runtimeMetrics24h: useLateRead(sources.runtimeMetrics24h),
    worldMemory: useLateRead(sources.worldMemory),
    candle: useLateRead(sources.candle),
    taskLoop: useLateRead(sources.taskLoop, loopKey),
  } satisfies Record<keyof typeof sources, boolean>
  const [observedAtSec, setObservedAtSec] = useState<number>(() => Math.floor(Date.now() / 1000))
  const [openSparklines, setOpenSparklines] = useState<ReadonlySet<string | null | undefined>>(() => new Set())
  const [openFailedTurns, setOpenFailedTurns] = useState<ReadonlySet<string | null | undefined>>(() => new Set())
  const [attentionExpanded, setAttentionExpanded] = useState(false)
  const [openCauses, setOpenCauses] = useState<ReadonlySet<string>>(() => new Set())
  const mountedRef = useRef(true)
  const attentionCardRef = useRef<HTMLElement>(null)

  useEffect(() => {
    mountedRef.current = true
    const release = ownPulseTabReads()
    return () => {
      release()
      mountedRef.current = false
    }
  }, [])

  const refresh = useCallback(async (
    reason: 'mount' | 'route' | 'sse' | 'manual',
    sseTopics?: ReadonlySet<string>,
  ) => {
    const startEpoch = currentSessionEpoch()
    const refreshWindow = timeWindow.peek()
    // A notice or a resumed stream reads the sources it may have changed. The Keeper rows follow
    // their own notice (below), unless their last read failed.
    const reads: Promise<unknown>[] = [reason === 'sse' ? loadPulseSourcesAfterChange() : loadPulseBundle(reason)]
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
      loadKeeperRoster('manual'),
      readPendingHitlNow(),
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
      }, PULSE_NOTICE_DELAY_MS)
    })
    const unsubReconnect = subscribeObserverReconnect(() => {
      void refresh('sse')
    })
    return () => {
      unsub()
      unsubReconnect()
      if (timer) clearTimeout(timer)
    }
  }, [refresh])

  // The Keeper rows read on their own notice, and once when the stream may have missed one.
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const readKeepers = () => {
      const startEpoch = currentSessionEpoch()
      void loadPulseKeepersAfterChange().then(() => {
        if (!mountedRef.current || currentSessionEpoch() !== startEpoch) return
        setObservedAtSec(Math.floor(Date.now() / 1000))
        markViewSynced()
      })
    }
    const stopFollowing = followReads(PULSE_KEEPER_READS, (_due, cause) => {
      if (cause === 'maybe_behind') {
        readKeepers()
        return
      }
      // A name this build does not have marks no cached answer.
      resourceCache.invalidateKey(PULSE_CACHE_KEYS.keepers)
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        readKeepers()
      }, PULSE_NOTICE_DELAY_MS)
    })
    return () => {
      stopFollowing()
      if (timer) clearTimeout(timer)
    }
  }, [])

  // The Shell and the runtime document read on their own notices. A resumed stream reads them above.
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const stopFollowing = followReads(PULSE_SOURCE_READS, (due, cause) => {
      if (cause === 'maybe_behind') return
      // A name this build does not have marks no cached answer.
      for (const read of PULSE_SOURCE_READS) {
        if (due.includes(read)) resourceCache.invalidateKey(PULSE_SOURCE_KEYS[read])
      }
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        // No string topic fired, so the task loop card is not read.
        void refresh('sse', new Set())
      }, PULSE_NOTICE_DELAY_MS)
    })
    return () => {
      stopFollowing()
      if (timer) clearTimeout(timer)
    }
  }, [refresh])

  const nowSec = observedAtSec

  const activities = useMemo(
    () => keeperActivities(bundle.keepers.kind === 'value' ? bundle.keepers.data : [], openTurns),
    [bundle.keepers, openTurns],
  )
  const activityByKeeper = activities.kind === 'value' ? activities.data : null

  const kpis = useMemo(
    () =>
      buildPulseKpis({
        shell: bundle.shell,
        keepers: bundle.keepers,
        activities,
        costs: bundle.costs,
      }),
    [bundle.shell, bundle.keepers, activities, bundle.costs],
  )

  const keepersList: readonly PulseKeeperRow[] = bundle.keepers.kind === 'value' ? bundle.keepers.data : []
  const knownKeeperSet = useMemo(() => new Set(keepersList.map((k) => k.name)), [keepersList])

  // The shell reads these six for the quick peek and the Inbox; the queue
  // lists them beside its own sources. Only the refresh button asks the shell
  // to read them again.
  const waitingApprovals = pendingApprovals.value
  const waitingAsks = pendingAsks.value
  const waitingAddonAsks = pendingAddonAsks.value
  const waitingGates = pendingGateApprovals.value
  const waitingGoalConfirmations = pendingGoalConfirmations.value
  const waitingVerifications = pendingVerifications.value
  const waitingDecisionNotes = waitingDecisionSourceNotes({
    status: effectiveHitlSourceStatus.value,
    reading: hitlLoading.value,
    held: {
      approvals: waitingApprovals.length,
      asks: waitingAsks.length,
      addon_asks: waitingAddonAsks.length,
      gate: waitingGates.length,
      planning: waitingGoalConfirmations.length,
      verification: waitingVerifications.length,
    },
  })
  // A first read that is out is loading, not late: there are no rows yet.
  const waitingLate = useStayedTrue(hitlLoading.value && !waitingDecisionNotes.loading, READ_LATE_AFTER_MS)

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
          approvals: waitingApprovals,
          asks: waitingAsks,
          keepers: keepersList,
        }),
        ...buildWaitingDecisionRows({
          addonAsks: waitingAddonAsks,
          gates: waitingGates,
          goalConfirmations: waitingGoalConfirmations,
          verifications: waitingVerifications,
        }),
        ...buildUnansweredRejectionRows(bundle.shell.kind === 'value' ? bundle.shell.data.scorecard : null),
      ]),
    [bundle.shell, keepersList, waitingApprovals, waitingAsks, waitingAddonAsks, waitingGates, waitingGoalConfirmations, waitingVerifications],
  )
  const attentionEntries = useMemo(() => groupAttentionRows(attentionItems), [attentionItems])
  // A cause group that leaves the queue is forgotten while rendering, so one
  // that comes back later starts closed like any new group.
  const shownCauses = new Set(attentionEntries.flatMap((entry) => entry.kind === 'cause' ? [entry.cause.key] : []))
  if ([...openCauses].some((key) => !shownCauses.has(key))) {
    setOpenCauses((cur) => new Set([...cur].filter((key) => shownCauses.has(key))))
  }
  // The pill counts rows, so the preview button counts rows too, not entries.
  const attentionPreviewRows = attentionEntryRows(attentionEntries.slice(0, ATTENTION_PREVIEW_ROWS))
  const attentionHiddenRows = attentionItems.length - attentionPreviewRows

  const fleetGroups = useMemo(
    () =>
      buildCompanyFleetGroups({
        keepers: keepersList,
        shellGroups: bundle.shell.kind === 'value' ? bundle.shell.data.groups ?? [] : [],
        window: win,
        nowSec,
      }),
    [keepersList, bundle.shell, win, nowSec],
  )
  // A group whose chip is gone forgets its open list while rendering, so its
  // next failure shows the chip closed and reads nothing until it is opened.
  const groupsWithFailures = new Set(
    fleetGroups.filter((group) => (group.failedTurnsInWindow ?? 0) > 0).map((group) => group.group),
  )
  if ([...openFailedTurns].some((group) => !groupsWithFailures.has(group))) {
    setOpenFailedTurns((cur) => new Set([...cur].filter((group) => groupsWithFailures.has(group))))
  }

  const handoffs = useMemo(
    () =>
      buildTeamHandoffPulse(
        bundle.board.kind === 'value' ? bundle.board.data.posts : [],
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
  if (bundle.keepers.kind === 'failed') {
    attentionErrors.push(`Keeper 상태 조회 실패: ${bundle.keepers.error.message}`)
  } else if (bundle.keepers.kind === 'value' && bundle.keepers.refreshError) {
    attentionErrors.push(`Keeper 상태 갱신 실패: ${bundle.keepers.refreshError.message}`)
  }
  if (bundle.shell.kind === 'failed') attentionErrors.push(`${UNANSWERED_REJECTIONS_LABEL} 조회 실패: ${bundle.shell.error.message}`)
  attentionErrors.push(...waitingDecisionNotes.errors)
  const attentionUnchecked: string[] = []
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
    bundle.keepers.kind === 'loading' || bundle.shell.kind === 'loading' || waitingDecisionNotes.loading
  const attentionStale = late.keepers || waitingLate
  const renderAttentionRow = (item: PulseAttentionItem) => html`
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
            if (item.kind === 'keeper_failure') {
              props.onInspect({
                title: item.title,
                subtitle: item.keeper ?? undefined,
                kind: item.kind,
                itemId: item.id,
                data: item.raw,
                render: () => renderPulseKeeperErrorDetail(item.raw),
              })
            } else {
              props.onInspect({
                title: item.title,
                subtitle: item.keeper ?? undefined,
                kind: item.kind,
                itemId: item.id,
                data: item.raw,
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
  `

  // A row that reports a state and asks nobody for a decision does not turn
  // the pill to a warning on its own.
  const attentionCriticalCount = attentionItems.filter((item) => item.severity === 'critical').length
  const attentionAsksSomeone = attentionItems.some((item) => item.severity !== 'info')
  const attentionSummaryTone: 'bad' | 'warn' | 'info' =
    attentionCriticalCount > 0 ? 'bad' : attentionAsksSomeone ? 'warn' : 'info'
  const jumpToAttention = useCallback(() => {
    const el = attentionCardRef.current
    if (!el) return
    if (typeof el.scrollIntoView === 'function') {
      el.scrollIntoView({ behavior: prefersReducedMotion() ? 'auto' : 'smooth', block: 'start' })
    }
    el.focus({ preventScroll: true })
  }, [])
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
  const worldMemory = bundle.worldMemory.kind === 'value' ? bundle.worldMemory.data : null

  // Each part says in its own place what it could not read. One button in the header reads them all again.
  const reads = canRead
    ? [
        ...Object.values(sources),
        ...Object.values(effectiveHitlSourceStatus.value).filter((source) => source.kind === 'failed'),
        ...(waitingDecisionNotes.loading ? [observedLoading()] : []),
      ]
    : []

  return html`
    <div className="pulse-root" data-workspace="pulse">
      <header className="pulse-header">
        <h1>${resolveCopy(NAV_SUBTAB_COPY.pulse)}</h1>
        <div className="pulse-header-meta">
          <${OperatorBroadcast} />
          <${ReadAgain}
            reads=${reads}
            late=${canRead && (waitingLate || Object.values(late).some(Boolean))}
            onReread=${refreshAll}
          />
        </div>
      </header>

      <!-- Hero Strip -->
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

      ${quotasOperator !== null && html`
        <${PulseQuotasLine} operator=${quotasOperator} onNavigate=${props.onNavigate} />
      `}

      ${attentionItems.length > 0 && html`
        <section
          className="pulse-attn-summary"
          data-tone=${attentionSummaryTone}
          data-testid="pulse-attn-summary"
          role="region"
          aria-label="조치 필요 요약"
        >
          <div className="pulse-attn-summary-main">
            <span className="pulse-pill" data-tone=${attentionSummaryTone}>
              ${attentionCriticalCount > 0 ? `긴급 ${attentionCriticalCount}건` : attentionAsksSomeone ? '주의' : '안내'}
            </span>
            <span className="pulse-attn-summary-text">
              조치 필요 항목 ${attentionItems.length}건이 대기 중입니다.
            </span>
          </div>
          <div className="pulse-attn-summary-actions">
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${jumpToAttention}
            >
              주의할 일 보기
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${() => props.onNavigate(ROUTE.workInbox)}
            >
              ${resolveCopy(NAV_SUBTAB_COPY.inbox)} →
            </button>
          </div>
        </section>
      `}

      <div className="pulse-grid">
        <div className="pulse-col">
          <!-- Company Fleet 24h Sparklines -->
          <section className="pulse-card" aria-label="그룹별 24시간 활동">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>그룹별 24시간 활동</h2>
                ${bundle.shell.kind === 'value' && bundle.shell.data.groups === null && html`
                  <span className="pulse-pill" data-tone="warn">Keeper 설정 조회 실패</span>
                `}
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
                        ${fleetGroups.map((group, groupIndex) => {
                          const turnFmt = group.observedTurns === null ? null : formatCompactCount(group.observedTurns)
                          const partial = group.turnsInWindow === null
                          const scope = group.group === undefined ? '그룹 미확인'
                            : `전체 기간 관측 ${group.completeKeepers}/${group.targetKeepers}명`
                          const okTurns = group.okTurnsInWindow
                          const restedTurns = group.restedTurnsInWindow
                          const failedTurns = group.failedTurnsInWindow
                          const restingCount = group.restingCount ?? 0
                          const now = activityByKeeper === null ? null : countActivity(
                            group.keepers.map((k) => activityByKeeper.get(k.name) ?? 'unobserved'),
                          )
                          const groupLabel = keeperGroupLabel(group.group)
                          const groupKey = group.group === undefined ? 'unknown'
                            : group.group === null ? 'unassigned' : `named-${group.group}`
                          return html`
                            <article key=${groupKey} className="pulse-fleet-group">
                              <div className="pulse-fleet-group-head">
                                <span className="pulse-fleet-group-name">${groupLabel}</span>
                                <div className="pulse-header-meta">
                                  <span
                                    className="pulse-pill"
                                    data-testid="pulse-group-running"
                                    data-tone=${now !== null && now.running > 0 ? 'ok' : 'default'}
                                    title=${`켜짐 ${group.onCount}명`}
                                  >
                                    ${group.keepers.length}명 중 ${now === null ? '—' : runningCount(now.running, now.unread)}명 실행
                                  </span>
                                  ${group.failingCount > 0 && html`
                                    <span className="pulse-pill" data-tone="bad">
                                      ⚠ 실패 ${group.failingCount}명
                                    </span>
                                  `}
                                  ${restingCount > 0 && html`
                                    <span className="pulse-pill" data-tone="warn">
                                      ⏸ 쉼 ${restingCount}명
                                    </span>
                                  `}
                                  ${failedTurns > 0 && html`
                                    <button
                                      type="button"
                                      className="pulse-pill pulse-pill-button"
                                      data-tone="bad"
                                      data-testid="pulse-failed-turns-chip"
                                      title=${`${scope} · 성공 ${okTurns} · 휴식 ${restedTurns} · 실패 ${failedTurns}`}
                                      aria-label=${`${groupLabel} 실패 턴 ${failedTurns}`}
                                      aria-controls=${`pulse-failed-turns-${groupIndex}`}
                                      aria-expanded=${openFailedTurns.has(group.group) ? 'true' : 'false'}
                                      onClick=${() => {
                                        setOpenFailedTurns((prev) => {
                                          const next = new Set(prev)
                                          if (next.has(group.group)) next.delete(group.group)
                                          else next.add(group.group)
                                          return next
                                        })
                                      }}
                                    >
                                      ✕ 실패 턴 ${formatCompactCount(failedTurns).short}
                                    </button>
                                  `}
                                  <span
                                    className="pulse-pill"
                                    data-tone=${partial ? 'warn' : 'brass'}
                                    title=${turnFmt ? `${scope} · 관측 ${turnFmt.exact}턴 (성공 ${okTurns} · 실패 ${failedTurns}) · 휴식 ${restedTurns}회 제외` : scope}
                                  >
                                    ${turnFmt ? `${partial ? '부분 집계' : '24시간'} ${turnFmt.short}턴` : '턴 미보고'}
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
                                    추이 ${openSparklines.has(group.group) ? '▴' : '▾'}
                                  </button>
                                </div>
                              </div>

                              ${failedTurns > 0 && openFailedTurns.has(group.group) && html`
                                <${PulseFailedTurnsPanel}
                                  keepers=${group.keepers.map((k) => k.name)}
                                  id=${`pulse-failed-turns-${groupIndex}`}
                                />
                              `}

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
                                  const failing = isKeeperFailing(k)
                                  const resting = !failing && isKeeperPathResting(k)
                                  const tileSub = k.attention.state === 'blocked'
                                    ? `⚠ ${k.attention.summary}`
                                    : resting
                                      ? `⏸ 휴식${k.runtime_path_rest?.runtime_id ? ` · ${k.runtime_path_rest.runtime_id}` : ''}`
                                      : keeperPhaseLabel(k.paused ? 'paused' : k.phase)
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
                                          beat=${activityByKeeper?.get(k.name) === 'turning'}
                                        />
                                        <div className="pulse-keeper-tile-meta">
                                          <span className="pulse-keeper-tile-name" title=${k.name}>${k.name}</span>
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
                                  ${partial && html`<p>${scope} · 모든 구성원의 기록이 있는 구간만 표시합니다.</p>`}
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
          <section className="pulse-card" aria-label="Keeper 인계">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>Keeper 인계</h2>
                <${PulseReadWarning} observation=${bundle.board} late=${late.board} />
              </div>
              <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.knowledgeBoard)}>
                Board 열기 →
              </button>
            </div>
            ${bundle.board.kind === 'value' && bundle.board.data.unread !== null && html`
              <div className="ap-error sev-warn" role="status">${bundle.board.data.unread}</div>
            `}
            ${bundle.board.kind === 'loading'
              ? html`<div className="pulse-empty">Board 신호 불러오는 중…</div>`
              : bundle.board.kind === 'failed'
                ? html`<div className="ap-error" role="alert">Board 조회 실패: ${bundle.board.error.message}</div>`
                : handoffs.length === 0
                  ? html`<div className="pulse-empty">최근 인계 신호 없음</div>`
                  : html`
                  <div className="pulse-handoff-list">
                    ${handoffs.map((h) => html`
                      <button
                        key=${h.id}
                        type="button"
                        className="pulse-handoff-row"
                        onClick=${() => props.onNavigate(h.route)}
                      >
                        <${KeeperBadge} id=${h.fromKeeper} portrait=${knownKeeperSet.has(h.fromKeeper)} />
                        ${h.toKeepers.length > 0 && html`
                          <span className="pulse-handoff-arrow" aria-hidden="true">
                            ${h.kind === 'succession' ? '⇒' : '→'}
                          </span>
                          ${h.toKeepers.map((target) => html`
                            <${KeeperBadge} key=${target} id=${target} portrait=${knownKeeperSet.has(target)} />
                          `)}
                        `}
                        <span className="pulse-handoff-title" title=${h.title}>${h.title}</span>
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
          <section
            ref=${attentionCardRef}
            id="pulse-attention-queue"
            tabIndex=${-1}
            className="pulse-card pulse-attn-target"
            aria-label="주의할 일"
          >
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>주의할 일</h2>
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
                  ${resolveCopy(NAV_SUBTAB_COPY.inbox)} →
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
                    ${attentionRowsShown(attentionEntries, attentionExpanded).map((entry) => {
                      if (entry.kind === 'row') return renderAttentionRow(entry.item)
                      const open = openCauses.has(entry.cause.key)
                      return html`
                        <div key=${`cause:${entry.cause.key}`} className="pulse-attn-cause">
                          <div className="pulse-attn-row" data-sev=${entry.head.severity}>
                            <div className="pulse-attn-main">
                              <span className="pulse-attn-title" title=${entry.cause.label}>
                                ${entry.head.severity === 'critical' ? '⚠ ' : ''}${entry.cause.label}
                              </span>
                              <span className="pulse-attn-detail">${entry.items.length}건</span>
                            </div>
                            <div className="pulse-attn-actions">
                              <${AttentionClock} item=${entry.head} />
                              <button
                                type="button"
                                className="btn-ghost"
                                aria-expanded=${open}
                                onClick=${() => setOpenCauses((cur) => {
                                  const next = new Set(cur)
                                  if (next.has(entry.cause.key)) next.delete(entry.cause.key)
                                  else next.add(entry.cause.key)
                                  return next
                                })}
                              >
                                ${open ? '접기' : '펼치기'}
                              </button>
                            </div>
                          </div>
                          ${open && entry.items.map(renderAttentionRow)}
                        </div>
                      `
                    })}
                  </div>
                  ${attentionHiddenRows > 0 && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="pulse-attn-more"
                      aria-expanded=${attentionExpanded}
                      onClick=${() => setAttentionExpanded((open) => !open)}
                    >
                      ${attentionExpanded
                        ? `급한 ${attentionPreviewRows}건만 보기`
                        : `외 ${attentionHiddenRows}건 모두 보기`}
                    </button>
                  `}
                `}
          </section>

          <!-- Active Goals -->
          <section className="pulse-card" aria-label="진행 중인 Goal">
            <div className="pulse-card-head">
              <div className="pulse-card-title-group">
                <h2>진행 중인 Goal</h2>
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
                  ${openScreenLabel(ROUTE.workGoals)} →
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
                            <span className="pulse-pill" data-tone=${g.phase === null ? 'default' : goalPhaseTone(g.phase)} title=${g.phase === null ? '서버가 단계를 보내지 않았습니다' : (parseCanonicalGoalPhase(g.phase) ? GOAL_PHASE_COPY[parseCanonicalGoalPhase(g.phase)!].ko : g.phase)}>
                              ${g.phase === null ? '단계 미확인' : (parseCanonicalGoalPhase(g.phase) ? GOAL_PHASE_COPY[parseCanonicalGoalPhase(g.phase)!].ko : g.phase)}
                            </span>
                            ${g.task_counts.kind === 'counted'
                              ? html`<span className="pulse-pill">${g.task_counts.done}/${g.task_counts.total}</span>`
                              : html`<span className="pulse-pill" data-tone="warn" title=${g.task_counts.detail}>Task 집계 실패</span>`}
                            ${g.task_counts.kind === 'counted' && g.task_counts.keeper_names === null && html`
                              <span className="pulse-pill" data-tone="warn" title="이 Goal의 작업에 참여한 Keeper를 확인하지 못했습니다.">참여 Keeper 미확인</span>
                            `}
                            ${g.pending_approval_count > 0 && html`
                              <span className="pulse-pill" data-tone="warn" title="이 Goal의 승인 대기">
                                승인 ${g.pending_approval_count}
                              </span>
                            `}
                            ${g.task_counts.kind === 'counted' && g.task_counts.awaiting_verification > 0 && html`
                              <span className="pulse-pill" data-tone="warn">
                                검증 ${g.task_counts.awaiting_verification}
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
              <section className="pulse-card" aria-label=${resolveCopy(NAV_SUBTAB_COPY.memory)}>
                <div className="pulse-card-head">
                  <h2>${resolveCopy(NAV_SUBTAB_COPY.memory)}</h2>
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.knowledgeMemory)}>
                    ${openScreenLabel(ROUTE.knowledgeMemory)} →
                  </button>
                </div>
                ${bundle.worldMemory.kind === 'failed'
                  ? html`<div className="ap-error" role="alert">공유 기억 조회 실패: ${bundle.worldMemory.error.message}</div>`
                  : worldMemory === null
                    ? html`<div className="pulse-empty">${formatObserved(bundle.worldMemory)}</div>`
                    : html`
                      <div className="pulse-kv-grid">
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">주장</span>
                          <span className="pulse-kv-v">${formatCompactCount(worldMemory.claims).short}</span>
                        </div>
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">충돌</span>
                          <span className="pulse-kv-v">${worldMemory.conflicts}</span>
                        </div>
                        <div className="pulse-kv">
                          <span className="pulse-kv-k">Wiki 페이지</span>
                          <span className="pulse-kv-v">
                            ${worldMemory.wikiPages ?? '없음'}
                          </span>
                        </div>
                      </div>
                    `}
              </section>
            `

            if (showCandleBalance && candleDigest !== null) {
              return html`
                <div className="pulse-digest-grid" aria-label="공유 기억 및 Candle 요약">
                  ${worldMemoryCard}
                  <section className="pulse-card" data-accent="brass" aria-label="Candle">
                    <div className="pulse-card-head">
                      <h2>Candle</h2>
                      <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workCandle)}>
                        Candle →
                      </button>
                    </div>
                    <div className="pulse-kv-grid">
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">유통량</span>
                        <span className="pulse-kv-v">
                          ${formatObserved(formatMilliCandleObserved(candleDigest.circulating_milli))} C
                        </span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">참여 Keeper</span>
                        <span className="pulse-kv-v">${candleDigest.active_keepers}</span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">원장 이벤트</span>
                        <span className="pulse-kv-v">${candleDigest.total_events}</span>
                      </div>
                      <div className="pulse-kv">
                        <span className="pulse-kv-k">반감기</span>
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
                aria-label="Candle"
              >
                <summary className="ap-disclosure-trigger">
                  <span>Candle · 조회 실패</span>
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
        </div>
      </div>

      <${PulseReliabilityScorecardStrip} initialOpen=${props.route?.query?.section === 'reliability'} />

      <${KeeperForksFleetStrip} />
    </div>
  `
}

export default PulseWorkspace
