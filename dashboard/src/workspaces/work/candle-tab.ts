/**
 * `2 Work > Candle & Scorecard` Tab (`candle-tab.ts`)
 *
 * - Wired to `GET /api/v1/candle/ledger?limit=100` (`apiGetV2`, `V2Envelope`), safely parsing
 *   decimal-string `supply.*_milli` & `decayed_milli` vs numeric `balance_milli` (`#36`).
 * - `UPlotChart` Decayed Supply vs Cumulative Issuance trend.
 * - Native `<progress class="wk-gauge">` half-life decay gauge (zero inline styles!).
 * - Keeper Candle Leaderboard (`DataTable` with `<KeeperBadge portrait={true} />`).
 * - Unattributed / Backlog-Fenced / Held-Window diagnostics & Goal Candle Hold/Release action
 *   (`GET /api/v1/dashboard/goals/candle`, `POST /api/v1/dashboard/goals/candle/hold/release`).
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import type uPlot from 'uplot'
import {
  activeWorkspaceId,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  sessionEpoch,
} from '../../core/auth'
import { markViewSynced } from '../../core/observer'
import { observedAbsent, observedValue, resourceCache } from '../../core/resource-cache'
import { apiGet, apiGetV2, apiMutate } from '../../core/transport'
import { formatRelativeTime } from '../../lib/format-time'
import { err, ok } from '../../lib/result'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { pushShellToast } from '../../shell/shell-state'
import {
  asNonEmptyString,
  buildCandleTrendSeries,
  decodeCandleLedger,
  formatMilliCandles,
  isRecord,
  readWorkspacePrecondition,
  type CandleBalanceRow,
  type CandleLedgerData,
  type ExpectedWorkspace,
  type WorkspaceViewProps,
} from './types'

const CANDLE_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '누적 발행 (Issued)', colorToken: '--info-fg', width: 1.75, unit: 'C' },
  { label: '감쇠 유통량 (Decayed)', colorToken: '--brass-1', width: 2, fillAlpha: 0.16, unit: 'C' },
]

interface GoalCandleObservation {
  readonly goalId: string
  readonly workspace: ExpectedWorkspace
  readonly workspaceId: string
  readonly epoch: number
  readonly data: Record<string, unknown>
}

export function CandleTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const canInspectGoalCandle = canAccessAdmin(session)
  const canReleaseHold = canInspectGoalCandle
  const [ledger, setLedger] = useState<CandleLedgerData | null>(null)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)

  const [inspectGoalId, setInspectGoalId] = useState(props.entityId ?? '')
  const [observation, setObservation] = useState<GoalCandleObservation | null>(null)
  const [goalCandleLoading, setGoalCandleLoading] = useState(false)
  const [goalCandleError, setGoalCandleError] = useState<string | null>(null)
  const [releaseBusy, setReleaseBusy] = useState<string | null>(null)
  const [releaseFeedback, setReleaseFeedback] = useState<{ kind: 'err'; message: string } | null>(null)
  const inspectAbortRef = useRef<AbortController | null>(null)

  const loadLedger = useCallback(async (reason: 'mount' | 'manual' = 'mount') => {
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setLoading(false)
      return
    }
    setLoading(true)
    setLoadError(null)
    const obs = await resourceCache.fetch<CandleLedgerData>(
      'work:candle:ledger',
      async (signal) => {
        const res = await apiGetV2<unknown>('/api/v1/candle/ledger?limit=100', { signal })
        if (!res.ok) return res
        const decoded = decodeCandleLedger(res.value)
        if (!decoded.ok) {
          return err({
            kind: 'decode',
            status: 200,
            code: 'candle_decode_error',
            message: decoded.error,
            retryable: false,
          })
        }
        return ok(decoded.value)
      },
      { ttlMs: 15_000, topics: ['candle', 'goals'], reason },
    )
    setLoading(false)
    if (obs.kind === 'value') {
      setLedger(obs.data)
      markViewSynced()
    } else if (obs.kind === 'failed') {
      setLoadError(obs.error.message)
    }
  }, [])

  useEffect(() => {
    void loadLedger('mount')
  }, [loadLedger])

  const inspectGoalCandle = useCallback(async (goalIdRaw: string) => {
    if (!canAccessAdmin(authSession.peek())) return
    const goalId = goalIdRaw.trim()
    if (!goalId) return
    inspectAbortRef.current?.abort()
    const controller = new AbortController()
    inspectAbortRef.current = controller
    const { signal } = controller
    const workspaceId = activeWorkspaceId.peek()
    const epoch = sessionEpoch.peek()

    setGoalCandleLoading(true)
    setGoalCandleError(null)
    setObservation(null)
    const wsRes = await readWorkspacePrecondition(signal)
    if (signal.aborted) return
    if (sessionEpoch.peek() !== epoch) {
      setGoalCandleLoading(false)
      return
    }
    if (!wsRes.ok) {
      setGoalCandleLoading(false)
      setGoalCandleError(wsRes.error.message)
      return
    }
    const workspace = { base_path: wsRes.value.base_path, masc_root: wsRes.value.masc_root }
    const params = new URLSearchParams({
      goal_id: goalId,
      expected_base_path: workspace.base_path,
      expected_masc_root: workspace.masc_root,
    })
    const res = await apiGet<Record<string, unknown>>(`/api/v1/dashboard/goals/candle?${params.toString()}`, { signal })
    if (signal.aborted) return
    setGoalCandleLoading(false)
    if (sessionEpoch.peek() !== epoch) return
    if (!res.ok) {
      setGoalCandleError(res.error.message)
    } else if (!isRecord(res.value) || res.value.goal_id !== goalId) {
      setGoalCandleError('요청한 Goal의 Candle 지급 상태를 확인할 수 없습니다.')
    } else {
      setObservation({ goalId, workspace, workspaceId, epoch, data: res.value })
    }
  }, [])

  useEffect(() => {
    if (props.entityId && canInspectGoalCandle) {
      setInspectGoalId(props.entityId)
      void inspectGoalCandle(props.entityId)
    } else if (!canInspectGoalCandle) {
      inspectAbortRef.current?.abort()
      setObservation(null)
      setGoalCandleLoading(false)
      setGoalCandleError(null)
    }
    return () => inspectAbortRef.current?.abort()
  }, [props.entityId, canInspectGoalCandle, inspectGoalCandle])

  const currentObservation = observation?.goalId === inspectGoalId.trim() ? observation : null
  const observedLedger = currentObservation?.data.ledger
  const payout = isRecord(observedLedger) && observedLedger.state === 'observed' ? observedLedger.payout : null
  const held = isRecord(payout) && payout.state === 'held' && payout.origin === 'stored' ? payout : null
  const heldRequestId = asNonEmptyString(held?.request_id)
  const heldVerificationId = asNonEmptyString(held?.verification_run_id)

  const handleReleaseHold = async (target: GoalCandleObservation, requestId: string, verificationRunId: string) => {
    if (!canAccessAdmin(authSession.peek())) return
    if (releaseBusy !== null || sessionEpoch.peek() !== target.epoch
        || activeWorkspaceId.peek() !== target.workspaceId || currentObservation !== target) return
    const { goalId } = target
    setReleaseBusy(goalId)
    setReleaseFeedback(null)
    const res = await apiMutate<Record<string, unknown>>(
      'POST',
      '/api/v1/dashboard/goals/candle/hold/release',
      {
        goal_id: goalId,
        expected_workspace: target.workspace,
        expected_hold: { request_id: requestId, verification_run_id: verificationRunId },
      },
    )
    setReleaseBusy(null)
    if (sessionEpoch.peek() !== target.epoch) return
    if (!res.ok || !isRecord(res.value) || res.value.outcome !== 'released' || res.value.goal_id !== goalId) {
      const detail = res.ok ? '서버가 보류 해제를 확인하지 않았습니다.' : res.error.message
      setReleaseFeedback({ kind: 'err', message: `보류 해제 실패 (${goalId}): ${detail}` })
      await inspectGoalCandle(goalId)
      return
    }
    setReleaseFeedback(null)
    pushShellToast(`Goal ${goalId} Candle 지급 보류 해제됨`, 'success')
    resourceCache.invalidateTopic('candle')
    await Promise.all([loadLedger('manual'), inspectGoalCandle(goalId)])
  }

  const chartData = useMemo<uPlot.AlignedData>(() => {
    if (!ledger) return [[], [], []]
    const series = buildCandleTrendSeries(ledger)
    return [series.timestamps, series.cumulativeIssued, series.decayedSupply]
  }, [ledger])

  const decayRatioPct = useMemo(() => {
    if (!ledger) return null
    const issued = ledger.supply.issuedMilli
    const circ = ledger.supply.circulatingMilli
    if (issued === null || circ === null || issued <= 0) return null
    return Math.max(0, Math.min(100, Math.round((circ / issued) * 100)))
  }, [ledger])

  const leaderboardColumns = useMemo<readonly DataTableColumn<CandleBalanceRow>[]>(() => [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (r) => r.keeper,
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} portrait=${true} size="sm" />`,
    },
    {
      id: 'decayed',
      header: '감쇠 잔액 (Candle)',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.decayedMilli ?? -1,
      observed: (r) => r.decayedMilli === null ? observedAbsent() : observedValue(r.decayedMilli),
      formatValue: (v) => formatMilliCandles(v),
    },
    {
      id: 'raw',
      header: '원장 잔액 (Candle)',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.balanceMilli,
      observed: (r) => observedValue(r.balanceMilli),
      formatValue: (v) => formatMilliCandles(v),
    },
    {
      id: 'owned',
      header: '보유 장신구',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.ownedItems.length,
      observed: (r) => observedValue(r.ownedItems.length),
    },
    {
      id: 'equipped',
      header: '장착 슬롯',
      cell: (r) => {
        const activeSlots = Object.entries(r.equipped)
          .filter(([, v]) => v !== null)
          .map(([k, v]) => `${k}:${v}`)
        return activeSlots.length > 0
          ? html`<span className="mono wk-sub-id">${activeSlots.join(', ')}</span>`
          : html`<span className="dtable-absent">없음</span>`
      },
    },
    {
      id: 'lastEvent',
      header: '최근 변동',
      accessor: (r) => formatRelativeTime(r.lastEventUnix),
    },
  ], [])

  const isMissingLedger = ledger?.ledgerState === 'missing'

  return html`
    <div className="wk-scroll-body">
      <div className="wk-toolbar">
        <div>
          <span className="wk-badge wk-badge--brass">Candle Economy</span>
          <span className="wk-caption-inline">
            Goal 완료 보상 화폐 · 초상화 장신구 전용
          </span>
        </div>
        <${RefreshButton} onRefresh=${() => loadLedger('manual')} />
      </div>

      ${loadError && html`<div className="wk-notice wk-notice--err" role="alert">${loadError}</div>`}
      ${ledger?.balanceError && html`<div className="wk-notice wk-notice--warn" role="alert">잔액 계산 오류: ${ledger.balanceError}</div>`}
      ${loading && !ledger && html`<span className="dtable-absent">Candle 원장 불러오는 중…</span>`}

      ${ledger && html`
        <div className="ov-kpis">
          <div className="ov-kpi">
            <div className="ov-kpi-k">유통량 (Circulating)</div>
            <div className="ov-kpi-v volt">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.circulatingMilli)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">누적 발행 (Issued)</div>
            <div className="ov-kpi-v">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.issuedMilli)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">소각량 (Burned)</div>
            <div className="ov-kpi-v">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.burnedMilli)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">참여 Keeper</div>
            <div className="ov-kpi-v">${isMissingLedger ? '없음' : String(ledger.supply.activeKeepers)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">원장 이벤트</div>
            <div className="ov-kpi-v">${String(ledger.totalEvents)}</div>
          </div>
        </div>

        <div className="wk-2col">
          <${UPlotChart}
            id="candle-supply-trend"
            title="Decayed Supply vs Cumulative Issuance"
            subtitle=${html`<span className="mono wk-sub-id">events: ${ledger.recentEvents.length}</span>`}
            data=${chartData}
            series=${CANDLE_SERIES}
            height=${210}
            emptyLabel="발행/감쇠 추이 이벤트가 아직 없습니다."
          />

          <section className="wk-section" aria-label="반감기 감쇠 정책">
            <div className="wk-section-head">
              <h3 className="wk-section-title">Half-Life Decay Policy</h3>
              <span className=${`wk-badge ${ledger.policy.configuration === 'enabled' ? 'wk-badge--brass' : 'wk-badge--idle'}`}>
                ${ledger.policy.configuration} · ${ledger.policy.pricingMode}
              </span>
            </div>
            ${ledger.policy.disabledReason && html`
              <div className="wk-notice wk-notice--warn">비활성 사유: ${ledger.policy.disabledReason}</div>
            `}
            <div className="wk-kv-grid">
              <div className="wk-kv">
                <span className="wk-kv-k">감쇠 모드</span>
                <span className="wk-kv-v">${ledger.policy.halfLifeMode}</span>
              </div>
              <div className="wk-kv">
                <span className="wk-kv-k">반감기</span>
                <span className="wk-kv-v tnum">
                  ${ledger.policy.halfLifeHours !== null
                    ? `${ledger.policy.halfLifeHours}h`
                    : ledger.policy.halfLifeSec !== null
                      ? `${Math.round(ledger.policy.halfLifeSec)}s`
                      : '없음'}
                </span>
              </div>
              <div className="wk-kv">
                <span className="wk-kv-k">잔존 비율 (Circulating / Issued)</span>
                <span className="wk-kv-v tnum">${decayRatioPct === null ? '없음' : `${decayRatioPct}%`}</span>
              </div>
            </div>
            <progress
              className="wk-gauge"
              value=${decayRatioPct ?? 0}
              max="100"
              aria-label="유통 잔존 게이지"
            />
          </section>
        </div>

        <section className="wk-section" aria-label="Keeper Candle 리더보드">
          <div className="wk-section-head">
            <h3 className="wk-section-title">Keeper Candle Leaderboard (<span className="tnum">${ledger.balances.length}</span>)</h3>
          </div>
          <${DataTable}
            data=${ledger.balances}
            columns=${leaderboardColumns}
            getRowId=${(r: CandleBalanceRow) => r.keeper}
            caption="Keeper별 Candle 원장 잔액 및 감쇠 잔액"
            emptyLabel="잔액이 기록된 Keeper가 없습니다."
          />
        </section>

        <details
          className="ap-disclosure"
          data-testid="candle-diagnostics-disclosure"
          aria-label="지급 진단 및 보류 해제"
          open=${(
            ledger.diagnostics.heldWindowsCount > 0
            || ledger.diagnostics.unattributedCount > 0
            || ledger.diagnostics.items.length > 0
            || Boolean(props.entityId)
            || currentObservation !== null
            || Boolean(goalCandleError)
            || Boolean(releaseFeedback)
          ) || undefined}
        >
          <summary className="ap-disclosure-trigger">
            <span>Unattributed / Backlog-Fenced Diagnostics & Hold Release</span>
            <span className="wk-sub-id tnum">
              Held ${ledger.diagnostics.heldWindowsCount} · Unattributed ${ledger.diagnostics.unattributedCount} ▸
            </span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="wk-chips">
              <span className="wk-badge wk-badge--warn tnum">Held Windows: ${ledger.diagnostics.heldWindowsCount}</span>
              <span className="wk-badge wk-badge--err tnum">Unattributed: ${ledger.diagnostics.unattributedCount}</span>
              <span className="wk-badge wk-badge--idle tnum">Backlog Fenced: ${ledger.diagnostics.backlogFencedCount}</span>
              <span className="wk-badge wk-badge--idle tnum">0-Task Goals: ${ledger.diagnostics.zeroLinkedTasksGoals}</span>
            </div>

            ${releaseFeedback && html`
              <div className="wk-notice wk-notice--err" role="alert">
                ${releaseFeedback.message}
              </div>
            `}

            ${canInspectGoalCandle
              ? html`
                  <div className="wk-row-wrap">
                    <input
                      type="text"
                      className="wk-input wk-flex-input"
                      placeholder="Goal ID로 지급 상태 조회…"
                      value=${inspectGoalId}
                      disabled=${releaseBusy !== null}
                      onInput=${(e: SyntheticEvent) => {
                        inspectAbortRef.current?.abort()
                        setInspectGoalId((e.target as HTMLInputElement).value)
                        setObservation(null)
                        setGoalCandleLoading(false)
                        setGoalCandleError(null)
                      }}
                      aria-label="Goal Candle 조회 ID"
                    />
                    <button
                      type="button"
                      className="btn-ghost"
                      style=${{ minWidth: '112px' }}
                      disabled=${goalCandleLoading || releaseBusy !== null || !inspectGoalId.trim()}
                      onClick=${() => void inspectGoalCandle(inspectGoalId)}
                    >
                      ${goalCandleLoading ? '조회 중…' : 'Goal 지급 관측'}
                    </button>
                  </div>
                `
              : html`
                  <div className="wk-notice wk-notice--info" data-testid="candle-goal-admin-locked" role="status">
                    Goal별 Candle 지급 진단 및 보류 해제는 관리자 세션 전용입니다.
                  </div>
                `}

            ${goalCandleError && html`<div className="wk-notice wk-notice--err" role="alert">${goalCandleError}</div>`}
            ${currentObservation && html`
              <${StructuredPayloadView}
                value=${currentObservation.data}
                label="Candle 관측 JSON"
                defaultCollapsed=${true}
                testId="candle-observation-payload"
              />
            `}

            ${currentObservation && heldRequestId && heldVerificationId && (canReleaseHold
              ? html`
                  <${TargetLockedAction}
                    target=${{
                      workspaceId: currentObservation.workspaceId,
                      keeper: '—',
                      requestId: heldRequestId,
                      revision: heldVerificationId,
                    }}
                    lockedEpoch=${currentObservation.epoch}
                    onRefresh=${() => void inspectGoalCandle(currentObservation.goalId)}
                  >
                    <p>Goal <code>${currentObservation.goalId}</code> · Candle 지급 보류 중</p>
                    <button
                      type="button"
                      className="wk-btn-warn"
                      style=${{ minWidth: '108px' }}
                      disabled=${releaseBusy !== null}
                      onClick=${() => void handleReleaseHold(currentObservation, heldRequestId, heldVerificationId)}
                    >
                      ${releaseBusy ? '해제 중…' : 'Hold Release'}
                    </button>
                  </${TargetLockedAction}>
                `
              : html`
                  <div className="wk-notice wk-notice--info" data-testid="candle-hold-admin-locked" role="status">
                    Candle 지급 보류 해제는 관리자 전용입니다.
                  </div>
                `)}

            ${ledger.diagnostics.items.length === 0
              ? html`<span className="dtable-absent">현재 진단 경고가 없습니다.</span>`
              : html`
                  <div className="wk-stack-2">
                    ${ledger.diagnostics.items.map((item) => html`
                      <div key=${`${item.goalId}-${item.kind}-${item.atUnix}`} className="wk-diag-row">
                        <div className="wk-diag-main">
                          <div className="wk-diag-title">
                            <span className=${`wk-badge ${item.kind === 'candidate_window_held' ? 'wk-badge--warn' : 'wk-badge--err'}`}>
                              ${item.kind}
                            </span>
                            <strong>${item.title ?? item.goalId}</strong>
                            <span className="mono wk-sub-id">${item.goalId}</span>
                          </div>
                          <div className="wk-diag-hint">
                            ${item.diagnosticHint || item.observation}
                          </div>
                        </div>
                        ${canInspectGoalCandle && html`
                          <div className="wk-actions">
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${releaseBusy !== null}
                              onClick=${() => {
                                setInspectGoalId(item.goalId)
                                void inspectGoalCandle(item.goalId)
                              }}
                            >
                              ${item.kind === 'candidate_window_held' ? '보류 확인' : '관측'}
                            </button>
                          </div>
                        `}
                      </div>
                    `)}
                  </div>
                `}
          </div>
        </details>
      `}
    </div>
  `
}
