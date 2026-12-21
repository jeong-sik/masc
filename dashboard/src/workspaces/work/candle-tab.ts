/**
 * `2 Work > Candle & Scorecard` Tab (`candle-tab.ts`)
 *
 * - Wired to Relay `Query.candleLedger(limit: 100)` (`CandleTabLedgerQuery`), safely
 *   preserving 64-bit decimal-string `supply.*Milli`, `balanceMilli`, and `decayedMilli`.
 * - `UPlotChart` Decayed Supply vs Cumulative Issuance trend.
 * - Native `<progress class="wk-gauge">` half-life decay gauge (zero inline styles!).
 * - Keeper Candle Leaderboard (`DataTable` with `<KeeperBadge portrait={true} />`).
 * - Unattributed / Backlog-Fenced / Held-Window diagnostics & Goal Candle Hold/Release action
 *   (Relay `Query.goalCandle`, `POST /api/v1/dashboard/goals/candle/hold/release`).
 */

import { html } from '../../lib/html'
import {
  Fragment,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import type uPlot from 'uplot'
import {
  fetchCandleTabLedger,
  fetchGoalCandleObservation,
  type GoalCandleHeldIdentity,
} from '../../api/candle-relay'
import {
  activeWorkspaceId,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  sessionEpoch,
} from '../../core/auth'
import { markViewSynced } from '../../core/observer'
import { noticeNamesFor } from '../../core/observer-notice'
import { observedAbsent, observedValue, resourceCache } from '../../core/resource-cache'
import { apiMutate } from '../../core/transport'
import { formatRelativeTime } from '../../lib/format-time'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { keeperPath } from '../../routes/paths'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { pushShellToast } from '../../shell/shell-state'
import {
  buildCandleTrendSeries,
  formatMilliCandles,
  isRecord,
  readWorkspacePrecondition,
  type CandleBalanceRow,
  type CandleLedgerData,
  type ExpectedWorkspace,
  type WorkspaceViewProps,
} from './types'

const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'
const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]')) {
    return null
  }
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  if (event.code === 'KeyJ' || event.key === 'j' || event.key === 'ArrowDown') return 1
  if (event.code === 'KeyK' || event.key === 'k' || event.key === 'ArrowUp') return -1
  if (event.key === 'Enter') {
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}

export function humanPolicyConfigLabel(cfg: string): string {
  switch (cfg) {
    case 'enabled': return '활성'
    case 'disabled': return '비활성'
    case 'off': return '꺼짐'
    default: return cfg
  }
}

export function humanPricingModeLabel(mode: string): string {
  switch (mode) {
    case 'dynamic': return '동적 가격'
    case 'supply_scaled': return '공급 연동'
    case 'fixed':
    case 'static': return '고정 가격'
    case 'disabled': return '비활성'
    case 'off': return '꺼짐'
    default: return mode
  }
}

export function humanHalfLifeModeLabel(mode: string): string {
  switch (mode) {
    case 'exponential':
    case 'decay': return '지수 감쇠'
    case 'linear': return '선형 감쇠'
    case 'none':
    case 'disabled':
    case 'off': return '감쇠 없음'
    default: return mode
  }
}

export function humanDiagnosticKindLabel(kind: string): string {
  switch (kind) {
    case 'candidate_window_held': return '지급 보류'
    case 'unattributed':
    case 'unattributed_window': return '귀속 미상'
    case 'backlog_fenced': return '백로그 격리'
    default: return kind
  }
}

export function humanSlotLabel(slot: string): string {
  switch (slot) {
    case 'face': return '얼굴'
    case 'neck': return '목'
    case 'head': return '머리'
    case 'hand': return '손'
    case 'base': return '기본'
    case 'back': return '배경'
    default: return slot
  }
}

const CANDLE_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '누적 발행 (Issued)', colorToken: '--info-fg', width: 1.75, unit: 'C' },
  { label: '감쇠 유통량 (Decayed)', colorToken: '--brass-1', width: 2, fillAlpha: 0.16, unit: 'C' },
]

interface GoalCandleObservation {
  readonly goalId: string
  readonly workspace: ExpectedWorkspace
  readonly workspaceId: string
  readonly epoch: number
  readonly held: GoalCandleHeldIdentity | null
  readonly data: Record<string, unknown>
}

// GraphQL carries integer milli balances beyond Number.MAX_SAFE_INTEGER.
// Keep the same precision for sorting that the cell formatter displays.
function balanceSortValue(raw: string, amount: number): number | bigint {
  return !Number.isSafeInteger(amount) && /^-?\d+$/.test(raw) ? BigInt(raw) : amount
}

/** The ledger page's cache topics: the notices that name `Query.candleLedger`, and the name a hold release
 *  invalidates (`candle`). */
const ledgerTopics: readonly string[] = ['candle', ...noticeNamesFor(['candle_ledger'])]

export function CandleTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const canInspectGoalCandle = canAccessAdmin(session)
  const canReleaseHold = canInspectGoalCandle
  const [ledger, setLedger] = useState<CandleLedgerData | null>(null)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const [selectedKeeper, setSelectedKeeper] = useState<string | null>(null)

  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  const tableWrapRef = useRef<HTMLDivElement>(null)
  const sortedBalancesRef = useRef<readonly CandleBalanceRow[]>([])
  const focusRowAfterNavRef = useRef<string | null>(null)
  const onNavigateRef = useRef(props.onNavigate)
  onNavigateRef.current = props.onNavigate

  const handleSortedRowsChange = useCallback((rows: readonly CandleBalanceRow[]) => {
    sortedBalancesRef.current = rows
  }, [])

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
      async (signal) => fetchCandleTabLedger(100, signal),
      { ttlMs: 15_000, topics: ledgerTopics, reason },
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
    const res = await fetchGoalCandleObservation({
      goalId,
      expectedBasePath: workspace.base_path,
      expectedMascRoot: workspace.masc_root,
      signal,
    })
    if (signal.aborted) return
    setGoalCandleLoading(false)
    if (sessionEpoch.peek() !== epoch) return
    if (!res.ok) {
      setGoalCandleError(res.error.message)
    } else {
      setObservation({
        goalId,
        workspace,
        workspaceId,
        epoch,
        held: res.value.held,
        data: res.value.data,
      })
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
  const heldRequestId = currentObservation?.held?.requestId ?? null
  const heldVerificationId = currentObservation?.held?.verificationRunId ?? null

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

  const filteredBalances = useMemo(() => {
    const balances = ledger?.balances ?? []
    const needle = query.trim().toLowerCase()
    if (needle === '') return balances
    return balances.filter((row) => {
      if (row.keeper.toLowerCase().includes(needle)) return true
      if (row.ownedItems.some((item) => item.toLowerCase().includes(needle))) return true
      return Object.entries(row.equipped).some(([slot, item]) => {
        if (item === null) return false
        return (
          slot.toLowerCase().includes(needle)
          || humanSlotLabel(slot).toLowerCase().includes(needle)
          || item.toLowerCase().includes(needle)
        )
      })
    })
  }, [ledger, query])

  useEffect(() => {
    if (!ledger || filteredBalances.length === 0) {
      sortedBalancesRef.current = []
    }
  }, [ledger, filteredBalances.length])

  const effectiveSelectedKeeper = useMemo(() => {
    if (selectedKeeper === null) return null
    return filteredBalances.some((row) => row.keeper === selectedKeeper) ? selectedKeeper : null
  }, [filteredBalances, selectedKeeper])

  useEffect(() => {
    if (selectedKeeper !== null && effectiveSelectedKeeper === null) {
      setSelectedKeeper(null)
    }
  }, [selectedKeeper, effectiveSelectedKeeper])

  useEffect(() => {
    if (effectiveSelectedKeeper === null || focusRowAfterNavRef.current !== effectiveSelectedKeeper) return
    focusRowAfterNavRef.current = null
    const rowEl = tableWrapRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
    if (rowEl) {
      rowEl.scrollIntoView?.({ block: 'nearest' })
      rowEl.focus()
    }
  }, [effectiveSelectedKeeper])

  useEffect(() => {
    if (typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null || filteredBalances.length === 0) return
      if (action === 'enter') {
        if (effectiveSelectedKeeper === null) return
        event.preventDefault()
        onNavigateRef.current(keeperPath(effectiveSelectedKeeper, 'portrait-candle'))
        return
      }
      const activeRows = sortedBalancesRef.current.length === filteredBalances.length
        ? sortedBalancesRef.current
        : filteredBalances
      const currentIdx = effectiveSelectedKeeper === null
        ? -1
        : activeRows.findIndex((row) => row.keeper === effectiveSelectedKeeper)
      const nextIdx = currentIdx < 0
        ? 0
        : Math.max(0, Math.min(activeRows.length - 1, currentIdx + action))
      const nextRow = activeRows[nextIdx]
      if (!nextRow) return
      event.preventDefault()
      focusRowAfterNavRef.current = nextRow.keeper
      setSelectedKeeper(nextRow.keeper)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [filteredBalances, effectiveSelectedKeeper])

  const handleRowClick = useCallback((row: CandleBalanceRow) => {
    setSelectedKeeper(row.keeper)
    onNavigateRef.current(keeperPath(row.keeper, 'portrait-candle'))
  }, [])

  const leaderboardColumns = useMemo<readonly DataTableColumn<CandleBalanceRow>[]>(() => [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (r) => r.keeper,
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} portrait=${true} />`,
    },
    {
      id: 'decayed',
      header: '감쇠 잔액 (Candle)',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.decayedMilli === null ? -1 : balanceSortValue(r.decayedMilliRaw, r.decayedMilli),
      observed: (r) => r.decayedMilli === null ? observedAbsent() : observedValue(r.decayedMilliRaw),
      formatValue: (v) => formatMilliCandles(v),
    },
    {
      id: 'raw',
      header: '원장 잔액 (Candle)',
      numeric: true,
      sortable: true,
      sortValue: (r) => balanceSortValue(r.balanceMilliRaw, r.balanceMilli),
      observed: (r) => observedValue(r.balanceMilliRaw),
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
          .filter((entry): entry is [string, string] => entry[1] !== null)
        return activeSlots.length > 0
          ? html`<span className="mono wk-sub-id">
              ${activeSlots.map(([k, v], idx) => html`<${Fragment} key=${k}>${idx > 0 ? ', ' : ''}<span title=${`${k}:${v}`}>${humanSlotLabel(k)}: ${v}</span></${Fragment}>`)}
            </span>`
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
    <div ref=${rootRef} className="wk-scroll-body" data-testid="work-candle-tab">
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
            <div className="ov-kpi-v volt">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.circulatingMilliRaw)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">누적 발행 (Issued)</div>
            <div className="ov-kpi-v">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.issuedMilliRaw)}</div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">소각량 (Burned)</div>
            <div className="ov-kpi-v">${isMissingLedger ? '없음' : formatMilliCandles(ledger.supply.burnedMilliRaw)}</div>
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
            title="감쇠 유통량 vs 누적 발행 (Supply Trend)"
            subtitle=${html`<span className="mono wk-sub-id">이벤트 ${ledger.recentEvents.length}건</span>`}
            data=${chartData}
            series=${CANDLE_SERIES}
            height=${210}
            emptyLabel="발행/감쇠 추이 이벤트가 아직 없습니다."
          />

          <section className="wk-section" aria-label="반감기 감쇠 정책">
            <div className="wk-section-head">
              <h3 className="wk-section-title">반감기 감쇠 정책</h3>
              <span
                className=${`wk-badge ${ledger.policy.configuration === 'enabled' ? 'wk-badge--brass' : 'wk-badge--idle'}`}
                title=${`${ledger.policy.configuration} · ${ledger.policy.pricingMode}`}
              >
                ${humanPolicyConfigLabel(ledger.policy.configuration)} · ${humanPricingModeLabel(ledger.policy.pricingMode)}
              </span>
            </div>
            ${ledger.policy.disabledReason && html`
              <div className="wk-notice wk-notice--warn">비활성 사유: ${ledger.policy.disabledReason}</div>
            `}
            <div className="wk-kv-grid">
              <div className="wk-kv">
                <span className="wk-kv-k">감쇠 모드</span>
                <span className="wk-kv-v" title=${ledger.policy.halfLifeMode}>
                  ${humanHalfLifeModeLabel(ledger.policy.halfLifeMode)}
                </span>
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
            <h3 className="wk-section-title">Keeper Candle 리더보드 (<span className="tnum">${ledger.balances.length}</span>)</h3>
          </div>
          <div className="wk-row-wrap">
            <input
              type="search"
              className="wk-input"
              data-shortcut-search="true"
              aria-label="Keeper 리더보드 검색"
              placeholder="Keeper 이름 또는 장착 장신구 검색…"
              value=${query}
              onInput=${(e: SyntheticEvent) => {
                setQuery((e.currentTarget as HTMLInputElement).value)
              }}
              onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                if (e.key === 'Escape' && !isImeComposing(e) && query !== '') {
                  e.preventDefault()
                  e.stopPropagation()
                  setQuery('')
                }
              }}
              style=${{ flex: '0 1 20rem', minWidth: 0 }}
            />
            ${query.trim() !== '' && html`
              <span className="wk-sub-id tnum">${filteredBalances.length} / ${ledger.balances.length}</span>
            `}
          </div>
          <div ref=${tableWrapRef}>
            <${DataTable}
              data=${filteredBalances}
              columns=${leaderboardColumns}
              getRowId=${(r: CandleBalanceRow) => r.keeper}
              selectedRowId=${effectiveSelectedKeeper}
              onRowClick=${handleRowClick}
              onSortedRowsChange=${handleSortedRowsChange}
              caption="Keeper별 Candle 원장 잔액 및 감쇠 잔액"
              emptyLabel=${query.trim() !== '' ? '검색 조건에 맞는 Keeper가 없습니다.' : '잔액이 기록된 Keeper가 없습니다.'}
            />
          </div>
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
            <span>미귀속 · 백로그 격리 진단 및 보류 해제</span>
            <span className="wk-sub-id tnum">
              보류 ${ledger.diagnostics.heldWindowsCount} · 미귀속 ${ledger.diagnostics.unattributedCount} ▸
            </span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="wk-chips">
              <span className=${`wk-badge ${ledger.diagnostics.heldWindowsCount > 0 ? 'wk-badge--warn' : 'wk-badge--idle'} tnum`}>
                보류 창: ${ledger.diagnostics.heldWindowsCount}
              </span>
              <span className=${`wk-badge ${ledger.diagnostics.unattributedCount > 0 ? 'wk-badge--err' : 'wk-badge--idle'} tnum`}>
                미귀속: ${ledger.diagnostics.unattributedCount}
              </span>
              <span className=${`wk-badge ${ledger.diagnostics.backlogFencedCount > 0 ? 'wk-badge--warn' : 'wk-badge--idle'} tnum`}>
                백로그 격리: ${ledger.diagnostics.backlogFencedCount}
              </span>
              <span className="wk-badge wk-badge--idle tnum">
                무작업 Goal: ${ledger.diagnostics.zeroLinkedTasksGoals}
              </span>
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
                      onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                        if (
                          e.key === 'Enter'
                          && !isImeComposing(e)
                          && inspectGoalId.trim() !== ''
                          && !goalCandleLoading
                          && releaseBusy === null
                        ) {
                          e.preventDefault()
                          void inspectGoalCandle(inspectGoalId)
                        }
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
                            <span
                              className=${`wk-badge ${item.kind === 'candidate_window_held' ? 'wk-badge--warn' : 'wk-badge--err'}`}
                              title=${item.kind}
                            >
                              ${humanDiagnosticKindLabel(item.kind)}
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
