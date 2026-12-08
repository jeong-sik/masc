/**
 * Runtime L1 Tab 2: Efficiency & Cache
 *
 * - 4-Panel Synchronized UPlotChart Feedback-Loop Suite (shared `masc-telemetry` crosshair,
 *   synced to global `timeWindow` 24h | 7d | 30d):
 *   1. Prompt Cache Hit % & Savings (GraphQL Query.cacheStats via Relay + /api/v1/models/metrics)
 *   2. Token Velocity vs Spend (dual series; live SSE via acquireViewStream('runtime-efficiency')
 *      ONLY when timeWindow === '24h'; snapshot on 7d | 30d per #26 SRE #3!)
 *   3. 429 / Quota Cooldown Pressure (debounced ResourceCache snapshot invalidated by Observer SSE —
 *      NEVER opens a 2nd concurrent view-scoped SSE!). The operator accounts' usage history is
 *      an Admin read (operator-accounts-read.ts); other sessions see one line in the panel.
 *   4. Tool Error Rate & Exact-Output Pass % (linked 1-click to /runtime/tools & /runtime/lanes)
 * - Virtualized DataTable of Keeper Spend & Prompt Cache Outcomes (/api/v1/dashboard/keeper-costs
 *   joined with /api/v1/keeper-efficiency).
 */

import { html } from '../../lib/html'
import {
  Component,
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MutableRefObject,
  type ReactNode,
} from 'react'
import {
  RelayEnvironmentProvider,
  loadQuery,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { fetchQuery, graphql, type Environment } from 'relay-runtime'
import type { EfficiencyTabCacheStatsQuery } from '../../__generated__/EfficiencyTabCacheStatsQuery.graphql'
import type { EfficiencyTabCacheStats_stats$key } from '../../__generated__/EfficiencyTabCacheStats_stats.graphql'
import type { EfficiencyTabCacheEntryRow_entry$key } from '../../__generated__/EfficiencyTabCacheEntryRow_entry.graphql'
import type uPlot from 'uplot'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { getRelayEnvironment } from '../../core/relay-environment'
import {
  acquireViewStream,
  apiGet,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  extractObserverTopics,
  formatObserved,
  isEpochCurrent,
  markViewSynced,
  observedAbsent,
  observedFailed,
  observedLoading,
  observedUnreported,
  observedValue,
  observerSseInstanceId,
  resourceCache,
  RETAINED_VALUE_NOTE,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
  timeWindowProviderDays,
  type Observed,
  type TimeWindow,
} from '../../core'
import { DataTable, RefreshButton, UPlotChart, type DataTableColumn, type UPlotSeriesSpec } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import {
  buildUsageHistoryChartData,
} from './quotas-tab'
import {
  canReadOperatorAccounts,
  loadProviderUsageHistory,
  OPERATOR_ACCOUNTS_ADMIN_ONLY,
  readProviderUsageHistory,
} from './operator-accounts-read'
import {
  decodeKeeperCostsPayload,
  decodeKeeperEfficiencyPayload,
  decodeModelsMetricsPayload,
  decodeToolMetricsSeriesPayload,
  formatCompactNumber,
  formatMs,
  formatPercent,
  formatUsd,
  loadLaneRunsPage,
  localUtcOffsetMin,
  openViewSseStream,
  snapshotUnavailableReason,
  toObservedNumber,
  type KeeperCostsPayload,
  type KeeperEfficiencyPayload,
  type ModelsMetricsPayload,
  type ToolMetricsSeriesPayload,
  type WorkspaceViewProps,
} from './types'
import type { LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { laneRunPassReading } from './lane-run-view'
import { aggregateModelBuckets, cacheBucketCoverageLabel, modelCostCoverage, pairedCacheCoverage } from './efficiency-model'
import { ROUTE } from '../../routes/paths'

const efficiencyTabCacheStatsQuery = graphql`
  query EfficiencyTabCacheStatsQuery {
    cacheStats {
      ...EfficiencyTabCacheStats_stats
    }
  }
`

const efficiencyTabCacheStatsFragment = graphql`
  fragment EfficiencyTabCacheStats_stats on DashboardCacheStats {
    entries
    fresh
    stale
    expired
    computing
    maxEntries
    hitsTotal
    missesTotal
    hitRatio
    timeoutCircuitOpen
    timeoutCircuitTracked
    entriesTruncatedTo
    entryDetails {
      __typename
      ... on DashboardCacheReadyEntry {
        key
      }
      ... on DashboardCacheComputingEntry {
        key
      }
      ...EfficiencyTabCacheEntryRow_entry
    }
  }
`

const efficiencyTabCacheEntryRowFragment = graphql`
  fragment EfficiencyTabCacheEntryRow_entry on DashboardCacheEntry {
    __typename
    ... on DashboardCacheReadyEntry {
      key
      state
      ttlRemainingMs
      staleRemainingMs
    }
    ... on DashboardCacheComputingEntry {
      key
      computingForMs
      hasStaleFallback
    }
  }
`

const preloadedCacheStatsByEnvironment = new WeakMap<
  Environment,
  PreloadedQuery<EfficiencyTabCacheStatsQuery>
>()

/**
 * Starts (or reuses) the Relay `loadQuery` for `Query.cacheStats` on the active
 * epoch's `Environment`. Keyed by `Environment` identity in a `WeakMap` so
 * `sessionEpoch` changes and `resetRelayEnvironmentForTest()` drop stale refs.
 */
export function preloadEfficiencyCacheStats(
  environment: Environment = getRelayEnvironment(),
  options: { readonly force?: boolean } = {},
): PreloadedQuery<EfficiencyTabCacheStatsQuery> {
  const existing = preloadedCacheStatsByEnvironment.get(environment)
  if (!options.force && existing && !existing.isDisposed) {
    return existing
  }
  if (existing && !existing.isDisposed) {
    existing.dispose()
  }
  const next = loadQuery<EfficiencyTabCacheStatsQuery>(
    environment,
    efficiencyTabCacheStatsQuery,
    {},
    {
      fetchPolicy: 'network-only',
      networkCacheConfig: {
        metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      },
    },
  )
  preloadedCacheStatsByEnvironment.set(environment, next)
  return next
}

export function disposePreloadedEfficiencyCacheStats(
  environment: Environment = getRelayEnvironment(),
): void {
  const existing = preloadedCacheStatsByEnvironment.get(environment)
  if (existing) {
    preloadedCacheStatsByEnvironment.delete(environment)
    if (!existing.isDisposed) {
      existing.dispose()
    }
  }
}

interface CacheStatsHeaderSummary {
  readonly hitRatio: number
  readonly entries: number
  readonly maxEntries: number
  readonly fresh: number
}

function mapCacheReadyState(state: string): 'fresh' | 'stale' | 'expired' {
  switch (state) {
    case 'FRESH':
      return 'fresh'
    case 'STALE':
      return 'stale'
    case 'EXPIRED':
      return 'expired'
    default:
      throw new Error(`알 수 없는 DashboardCacheReadyState 값: ${state}`)
  }
}

interface CacheStatsErrorBoundaryProps {
  readonly onError: (reason: string) => void
  readonly children: ReactNode
}

interface CacheStatsErrorBoundaryState {
  readonly errorReason: string | null
}

class CacheStatsErrorBoundary extends Component<
  CacheStatsErrorBoundaryProps,
  CacheStatsErrorBoundaryState
> {
  override state: CacheStatsErrorBoundaryState = { errorReason: null }

  static getDerivedStateFromError(error: unknown): CacheStatsErrorBoundaryState {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '캐시 통계 조회 실패'
    return { errorReason: reason }
  }

  override componentDidCatch(error: unknown) {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '캐시 통계 조회 실패'
    this.props.onError(reason)
  }

  override render() {
    if (this.state.errorReason !== null) {
      return html`
        <div className="ap-error" role="alert" data-testid="efficiency-cache-stats-error">
          대시보드 캐시 통계 조회 실패: ${this.state.errorReason}
        </div>
      `
    }
    return this.props.children
  }
}

function EfficiencyTabCacheEntryRow(props: {
  readonly entryRef: EfficiencyTabCacheEntryRow_entry$key
}) {
  const entry = useFragment(efficiencyTabCacheEntryRowFragment, props.entryRef)
  if (entry.__typename === 'DashboardCacheReadyEntry') {
    const state = mapCacheReadyState(entry.state)
    return html`
      <tr data-testid="efficiency-cache-entry-row" data-cache-key=${entry.key}>
        <td className="mono">${entry.key}</td>
        <td>${state}</td>
        <td className="dtable-num mono tnum">TTL ${formatMs(entry.ttlRemainingMs)} · Stale ${formatMs(entry.staleRemainingMs)}</td>
      </tr>
    `
  }
  if (entry.__typename === 'DashboardCacheComputingEntry') {
    return html`
      <tr data-testid="efficiency-cache-entry-row" data-cache-key=${entry.key}>
        <td className="mono">${entry.key}</td>
        <td>computing</td>
        <td className="dtable-num mono tnum">
          ${formatMs(entry.computingForMs)}${entry.hasStaleFallback ? ' · stale 폴백' : ''}
        </td>
      </tr>
    `
  }
  throw new Error(`알 수 없는 DashboardCacheEntry union 분기: ${entry.__typename}`)
}

function EfficiencyTabCacheStatsBody(props: {
  readonly statsRef: EfficiencyTabCacheStats_stats$key
  readonly refreshError: string | null
  readonly refreshing: boolean
  readonly onRefresh: () => void
  readonly onSummary: (summary: CacheStatsHeaderSummary) => void
}) {
  const stats = useFragment(efficiencyTabCacheStatsFragment, props.statsRef)

  const { onSummary } = props
  useLayoutEffect(() => {
    onSummary({
      hitRatio: stats.hitRatio,
      entries: stats.entries,
      maxEntries: stats.maxEntries,
      fresh: stats.fresh,
    })
  }, [onSummary, stats.hitRatio, stats.entries, stats.maxEntries, stats.fresh])

  return html`
    <section className="wka-card" data-testid="efficiency-cache-stats" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <span className="mono tnum" data-testid="efficiency-cache-stats-summary" style=${{ fontSize: 'var(--fs-12)' }}>
          API 캐시 적중 ${(stats.hitRatio * 100).toFixed(1)}% · 항목 ${stats.entries}/${stats.maxEntries}
          (신선 ${stats.fresh} · stale ${stats.stale} · 만료 ${stats.expired} · 계산 중 ${stats.computing})
          · 적중 ${stats.hitsTotal} / 미스 ${stats.missesTotal}
        </span>
        <button
          type="button"
          className="btn-ghost btn-compact"
          data-testid="efficiency-cache-stats-refresh-btn"
          disabled=${props.refreshing}
          onClick=${props.onRefresh}
        >
          ${props.refreshing ? '캐시 새로고침 중…' : '캐시 새로고침'}
        </button>
      </div>
      ${props.refreshError !== null && html`
        <div className="ap-error" role="status" data-testid="efficiency-cache-stats-refresh-error">
          캐시 통계 새로고침 실패: ${props.refreshError}
        </div>
      `}
      ${stats.entryDetails.length > 0 && html`
        <details className="ap-disclosure" data-testid="efficiency-cache-entries-details" open>
          <summary className="ap-disclosure-trigger">
            <span>캐시 항목 상세 (${stats.entryDetails.length}개 표시 · 상한 ${stats.entriesTruncatedTo})</span>
            <span aria-hidden="true">▸</span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="dtable-scroll ap-scroll-shadow" style=${{ maxHeight: '240px' }}>
              <table className="dtable" aria-label="대시보드 캐시 항목" data-testid="efficiency-cache-entries-table">
                <thead>
                  <tr>
                    <th scope="col">키</th>
                    <th scope="col">상태</th>
                    <th scope="col" className="dtable-num">잔여 / 소요</th>
                  </tr>
                </thead>
                <tbody>
                  ${stats.entryDetails.map((entry, idx) => {
                    const rowKey = 'key' in entry && typeof entry.key === 'string'
                      ? `${entry.__typename}:${entry.key}`
                      : `${entry.__typename}:${idx}`
                    return html`<${EfficiencyTabCacheEntryRow} key=${rowKey} entryRef=${entry} />`
                  })}
                </tbody>
              </table>
            </div>
          </div>
        </details>
      `}
    </section>
  `
}

function EfficiencyTabCacheStatsReader(props: {
  readonly queryRef: PreloadedQuery<EfficiencyTabCacheStatsQuery>
  readonly refreshError: string | null
  readonly refreshing: boolean
  readonly onRefresh: () => void
  readonly onSummary: (summary: CacheStatsHeaderSummary) => void
  readonly onAnswered: (queryRef: PreloadedQuery<EfficiencyTabCacheStatsQuery>) => void
}) {
  const data = usePreloadedQuery<EfficiencyTabCacheStatsQuery>(
    efficiencyTabCacheStatsQuery,
    props.queryRef,
  )
  const { onAnswered, queryRef } = props
  useEffect(() => {
    onAnswered(queryRef)
  }, [onAnswered, queryRef])
  return html`
    <${EfficiencyTabCacheStatsBody}
      statsRef=${data.cacheStats}
      refreshError=${props.refreshError}
      refreshing=${props.refreshing}
      onRefresh=${props.onRefresh}
      onSummary=${props.onSummary}
    />
  `
}

function EfficiencyCacheStatsLoadingFallback() {
  return html`
    <div className="wka-card dtable-absent" data-testid="efficiency-cache-stats-loading">
      캐시 통계 불러오는 중…
    </div>
  `
}

type CacheStatsRefreshMode = 'manual' | 'observer'

function EfficiencyCacheStatsSection(props: {
  readonly refreshHandleRef: MutableRefObject<((mode?: CacheStatsRefreshMode) => void) | null>
  readonly onSummary: (summary: CacheStatsHeaderSummary | null) => void
}) {
  const epoch = sessionEpoch.value
  const env = getRelayEnvironment()

  const [refreshState, setRefreshState] = useState<{
    readonly env: Environment
    readonly refreshing: boolean
    readonly error: string | null
  }>(() => ({ env, refreshing: false, error: null }))
  const [boundaryState, setBoundaryState] = useState<{
    readonly env: Environment
    readonly failed: boolean
  }>(() => ({ env, failed: false }))
  const [boundaryVersion, setBoundaryVersion] = useState(0)
  const [activeQuery, setActiveQuery] = useState<{
    readonly env: Environment
    readonly ref: PreloadedQuery<EfficiencyTabCacheStatsQuery>
  } | null>(() => {
    const existing = preloadedCacheStatsByEnvironment.get(env)
    return existing && !existing.isDisposed ? { env, ref: existing } : null
  })

  const mountedRef = useRef(true)
  const refreshSubRef = useRef<{ unsubscribe: () => void } | null>(null)
  const refreshingRef = useRef(false)
  // The read that has answered or failed. While the current read differs from
  // it, that read is still in flight. Comparing refs does not depend on whether
  // the child's effects or this component's mount effect run first.
  const settledQueryRef = useRef<PreloadedQuery<EfficiencyTabCacheStatsQuery> | null>(null)
  const pendingRefreshRef = useRef(false)
  const boundaryFailedRef = useRef(false)
  const currentQueryRef = useRef<PreloadedQuery<EfficiencyTabCacheStatsQuery> | null>(
    activeQuery?.ref ?? null,
  )

  const effectiveRefreshing = refreshState.env === env ? refreshState.refreshing : false
  const effectiveRefreshError = refreshState.env === env ? refreshState.error : null
  const effectiveBoundaryFailed = boundaryState.env === env ? boundaryState.failed : false
  boundaryFailedRef.current = effectiveBoundaryFailed

  const effectiveQueryRef: PreloadedQuery<EfficiencyTabCacheStatsQuery> | null = (() => {
    if (activeQuery && activeQuery.env === env && !activeQuery.ref.isDisposed) {
      return activeQuery.ref
    }
    const existing = preloadedCacheStatsByEnvironment.get(env)
    return existing && !existing.isDisposed ? existing : null
  })()

  useEffect(() => {
    mountedRef.current = true
    refreshingRef.current = false
    pendingRefreshRef.current = false
    boundaryFailedRef.current = false
    setRefreshState({ env, refreshing: false, error: null })
    setBoundaryState({ env, failed: false })
    const existing = preloadedCacheStatsByEnvironment.get(env)
    const ref = existing && !existing.isDisposed
      ? existing
      : preloadEfficiencyCacheStats(env)
    currentQueryRef.current = ref
    setActiveQuery({ env, ref })
    return () => {
      mountedRef.current = false
      refreshingRef.current = false
      pendingRefreshRef.current = false
      refreshSubRef.current?.unsubscribe()
      refreshSubRef.current = null
      const cached = preloadedCacheStatsByEnvironment.get(env)
      if (cached) {
        preloadedCacheStatsByEnvironment.delete(env)
        if (!cached.isDisposed) {
          cached.dispose()
        }
      }
      const current = currentQueryRef.current
      currentQueryRef.current = null
      if (current && !current.isDisposed) {
        current.dispose()
      }
    }
  }, [env])

  const startRefreshFetch = useCallback((targetEnv: Environment) => {
    refreshSubRef.current?.unsubscribe()
    refreshSubRef.current = null
    const startEpoch = currentSessionEpoch()
    refreshingRef.current = true
    setRefreshState({ env: targetEnv, refreshing: true, error: null })

    const settle = (errorReason: string | null) => {
      refreshSubRef.current = null
      refreshingRef.current = false
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (pendingRefreshRef.current) {
        pendingRefreshRef.current = false
        queueMicrotask(() => {
          if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
          startRefreshFetch(getRelayEnvironment())
        })
        return
      }
      setRefreshState({ env: targetEnv, refreshing: false, error: errorReason })
    }

    const observable = fetchQuery<EfficiencyTabCacheStatsQuery>(
      targetEnv,
      efficiencyTabCacheStatsQuery,
      {},
      {
        fetchPolicy: 'network-only',
        networkCacheConfig: {
          force: true,
          metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
        },
      },
    )
    refreshSubRef.current = observable.subscribe({
      error: (err: unknown) => {
        const reason = err instanceof Error && err.message.trim().length > 0
          ? err.message
          : '캐시 통계 조회 실패'
        settle(reason)
      },
      complete: () => {
        settle(null)
      },
    })
  }, [])

  const handleRefresh = useCallback((mode: CacheStatsRefreshMode = 'manual') => {
    const targetEnv = getRelayEnvironment()

    if (boundaryFailedRef.current || currentQueryRef.current === null || currentQueryRef.current.isDisposed) {
      pendingRefreshRef.current = false
      refreshingRef.current = false
      boundaryFailedRef.current = false
      setRefreshState({ env: targetEnv, refreshing: false, error: null })
      setBoundaryState({ env: targetEnv, failed: false })
      const nextRef = preloadEfficiencyCacheStats(targetEnv, { force: true })
      currentQueryRef.current = nextRef
      setActiveQuery({ env: targetEnv, ref: nextRef })
      setBoundaryVersion((v) => v + 1)
      return
    }

    if (currentQueryRef.current !== settledQueryRef.current) {
      pendingRefreshRef.current = true
      return
    }

    if (refreshingRef.current) {
      if (mode === 'observer') {
        pendingRefreshRef.current = true
        return
      }
      pendingRefreshRef.current = false
    }

    startRefreshFetch(targetEnv)
  }, [startRefreshFetch])

  const { onSummary } = props
  const handleBoundaryError = useCallback(() => {
    settledQueryRef.current = currentQueryRef.current
    boundaryFailedRef.current = true
    if (pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      queueMicrotask(() => {
        if (!mountedRef.current) return
        handleRefresh('observer')
      })
      return
    }
    setBoundaryState({ env, failed: true })
    onSummary(null)
  }, [env, handleRefresh, onSummary])

  const handleSummary = useCallback((summary: CacheStatsHeaderSummary) => {
    boundaryFailedRef.current = false
    setBoundaryState((prev) => (prev.env === env && !prev.failed ? prev : { env, failed: false }))
    onSummary(summary)
  }, [env, onSummary])

  const handleAnswered = useCallback((answered: PreloadedQuery<EfficiencyTabCacheStatsQuery>) => {
    const firstAnswer = settledQueryRef.current !== answered
    settledQueryRef.current = answered
    if (firstAnswer && pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      queueMicrotask(() => {
        if (!mountedRef.current) return
        handleRefresh('observer')
      })
    }
  }, [handleRefresh])

  useEffect(() => {
    props.refreshHandleRef.current = handleRefresh
    return () => {
      if (props.refreshHandleRef.current === handleRefresh) {
        props.refreshHandleRef.current = null
      }
    }
  }, [handleRefresh, props.refreshHandleRef])

  const handleManualRefresh = useCallback(() => {
    handleRefresh('manual')
  }, [handleRefresh])

  return html`
    <${RelayEnvironmentProvider} environment=${env}>
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
        ${effectiveBoundaryFailed && html`
          <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
            <button
              type="button"
              className="btn-ghost btn-compact"
              data-testid="efficiency-cache-stats-retry-btn"
              onClick=${handleManualRefresh}
            >
              캐시 다시 시도
            </button>
          </div>
        `}
        <${CacheStatsErrorBoundary}
          key=${`${epoch}:${boundaryVersion}`}
          onError=${handleBoundaryError}
        >
          <${Suspense} fallback=${html`<${EfficiencyCacheStatsLoadingFallback} />`}>
            ${effectiveQueryRef !== null
              ? html`
                  <${EfficiencyTabCacheStatsReader}
                    queryRef=${effectiveQueryRef}
                    refreshError=${effectiveRefreshError}
                    refreshing=${effectiveRefreshing}
                    onRefresh=${handleManualRefresh}
                    onSummary=${handleSummary}
                    onAnswered=${handleAnswered}
                  />
                `
              : html`<${EfficiencyCacheStatsLoadingFallback} />`}
          <//>
        <//>
      </div>
    <//>
  `
}

function windowToModelsParams(win: TimeWindow): { windowMinutes: number; bucketMinutes: number; sinceHours: number; bucket: 'hour' | 'day' } {
  switch (win) {
    case '24h': return { windowMinutes: 1440, bucketMinutes: 60, sinceHours: 24, bucket: 'hour' }
    case '7d': return { windowMinutes: 10_080, bucketMinutes: 360, sinceHours: 168, bucket: 'day' }
    case '30d': return { windowMinutes: 10_080, bucketMinutes: 720, sinceHours: 720, bucket: 'day' }
  }
}

const CACHE_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '프롬프트 캐시 적중률 (%)', colorToken: '--ok-fg', width: 2, fillAlpha: 0.16, unit: '%' },
]

const VELOCITY_SPEND_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '처리량 (요청/버킷)', colorToken: '--info-fg', width: 2, fillAlpha: 0.12 },
  { label: '보고 비용 ($ × 100 센트)', colorToken: '--brass-1', width: 2, unit: '¢' },
]

const COOLDOWN_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '피크 할당량 사용률 (%)', colorToken: '--warn-fg', width: 2, fillAlpha: 0.14, unit: '%' },
  { label: '429 / 소진 카운트', colorToken: '--err-fg', width: 1.75, dash: [4, 3] },
]

const TOOL_EXACT_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '도구 오류율 (%)', colorToken: '--err-fg', width: 2, fillAlpha: 0.12, unit: '%' },
  { label: '도구 호출량 (÷10)', colorToken: '--info-fg', width: 1.5, dash: [3, 3] },
]

interface JoinedKeeperSpendRow {
  readonly keeper: string
  readonly turns: Observed<number>
  readonly totalTokens: Observed<number>
  readonly cacheHitPct: Observed<number>
  readonly spendUsd: Observed<number>
  readonly toolCalls: Observed<number>
  readonly toolErrors: Observed<number>
  readonly p95LatencyMs: Observed<number>
}

export function EfficiencyTab(props: WorkspaceViewProps) {
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const adminLocked = !canAccessAdmin(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const params = windowToModelsParams(win)
  const providerDays = timeWindowProviderDays(win)

  const [liveMetrics, setLiveMetrics] = useState<ModelsMetricsPayload | null>(null)
  const [streamLive, setStreamLive] = useState(false)
  const [streamError, setStreamError] = useState<string | null>(null)
  const [streamDecodeError, setStreamDecodeError] = useState<string | null>(null)
  const [cacheSummaryState, setCacheSummaryState] = useState<{
    readonly epoch: number
    readonly summary: CacheStatsHeaderSummary | null
  }>(() => ({ epoch, summary: null }))
  const cacheSummary = canReadMember && cacheSummaryState.epoch === epoch ? cacheSummaryState.summary : null
  const cacheStatsRefreshRef = useRef<((mode?: CacheStatsRefreshMode) => void) | null>(null)
  const debounceTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const utcOffsetMin = localUtcOffsetMin()

  const modelsKey = `runtime:models-metrics:${win}`
  const toolSeriesKey = `runtime:tool-series-snap:${win}`
  const exactRunsKey = 'runtime:exact-runs-snap'
  const costsKey = 'runtime:keeper-costs:24h'
  const effKey = 'runtime:keeper-efficiency'

  const modelsObs = resourceCache.observe<ModelsMetricsPayload>(modelsKey).value
  const historyObs = readProviderUsageHistory(providerDays)
  const historyAdminOnly = !canReadOperatorAccounts(session)
  const toolSeriesObs = resourceCache.observe<ToolMetricsSeriesPayload>(toolSeriesKey).value
  const exactObs = resourceCache.observe<LaneRunsResponse>(exactRunsKey).value
  const costsObs = resourceCache.observe<KeeperCostsPayload>(costsKey).value
  const effObs = resourceCache.observe<KeeperEfficiencyPayload>(effKey).value

  const loadSnapshots = (
    reason: 'mount' | 'sse' | 'manual' = 'mount',
    sseTopics?: ReadonlySet<string>,
  ) => {
    const curSession = authSession.peek()
    if (!canAccessMemberWorkspace(curSession)) return Promise.resolve()

    const startEpoch = epoch
    if (reason === 'manual') {
      cacheStatsRefreshRef.current?.('manual')
    } else if (reason === 'sse') {
      const cacheStatsTopics = new Set(['cache_stats', 'model_metrics', 'telemetry', 'dataset_invalidation'])
      const shouldRefreshCacheStats =
        sseTopics === undefined
        || Array.from(sseTopics).some((topic) => cacheStatsTopics.has(topic))
      if (shouldRefreshCacheStats) {
        cacheStatsRefreshRef.current?.('observer')
      }
    }
    const jobs: Promise<unknown>[] = [
      resourceCache.fetch<ModelsMetricsPayload>(
        modelsKey,
        (signal) => apiGet<ModelsMetricsPayload>(
          `/api/v1/models/metrics?window=${params.windowMinutes}&bucket_min=${params.bucketMinutes}`,
          { signal, decode: decodeModelsMetricsPayload },
        ),
        { ttlMs: 20_000, topics: ['model_metrics', 'telemetry'], reason },
      ),
      resourceCache.fetch<ToolMetricsSeriesPayload>(
        toolSeriesKey,
        (signal) => apiGet<ToolMetricsSeriesPayload>(
          `/api/v1/tool-metrics/series?since_hours=${params.sinceHours}&bucket=${params.bucket}&utc_offset_min=${utcOffsetMin}`,
          { signal, decode: decodeToolMetricsSeriesPayload },
        ),
        { ttlMs: 20_000, topics: ['tool_metrics', 'telemetry'], reason },
      ),
      // Server enforces keeper_costs_max_window_minutes = 1440 (rejects >1440 with HTTP 400)
      resourceCache.fetch<KeeperCostsPayload>(
        costsKey,
        (signal) => apiGet<KeeperCostsPayload>('/api/v1/dashboard/keeper-costs?window=1440', {
          signal,
          decode: decodeKeeperCostsPayload,
        }),
        { ttlMs: 20_000, topics: ['keeper_costs', 'model_metrics', 'keeper_turn_complete', 'cost'], reason, retainOnRetryableError: true },
      ),
      resourceCache.fetch<KeeperEfficiencyPayload>(
        effKey,
        (signal) => apiGet<KeeperEfficiencyPayload>('/api/v1/keeper-efficiency', {
          signal,
          decode: decodeKeeperEfficiencyPayload,
        }),
        { ttlMs: 60_000, topics: ['keeper_efficiency', 'model_metrics', 'keeper_turn_complete', 'cost'], reason },
      ),
    ]
    if (canAccessAdmin(curSession)) {
      jobs.push(
        loadProviderUsageHistory(providerDays, reason),
        resourceCache.fetch<LaneRunsResponse>(
          exactRunsKey,
          (signal) => loadLaneRunsPage({ limit: 50 }, signal),
          { ttlMs: 20_000, topics: ['exact_lane_runs', 'verification_requests'], reason },
        ),
      )
    }
    return Promise.all(jobs).then(() => {
      if (isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  // Initial + window-change snapshots
  useEffect(() => {
    setLiveMetrics(null)
    setStreamError(null)
    void loadSnapshots('mount')
  }, [win, epoch, session.kind, canReadMember, adminLocked])

  // Strict 2+1 SSE invariant (#26 SRE #3):
  // Acquire single view-scoped SSE ONLY on '24h' once observer x-masc-sse-instance-id is populated.
  useEffect(() => {
    setStreamDecodeError(null)
    if (win !== '24h' || !sseInstanceId) {
      setStreamLive(false)
      return
    }
    const handle = acquireViewStream('runtime-efficiency', (signal) => {
      openViewSseStream(
        '/api/v1/models/metrics/stream?window=1440&bucket_min=60',
        signal,
        (frame) => {
          if (frame.data && typeof frame.data === 'object') {
            const payload = frame.data as Record<string, unknown>
            if (typeof payload.error === 'string' && payload.error.trim().length > 0) {
              setStreamLive(false)
              setStreamError(payload.error.trim())
              return
            }
            if ('models' in payload) {
              try {
                const decoded = decodeModelsMetricsPayload(frame.data)
                setLiveMetrics(decoded)
                setStreamError(null)
                setStreamDecodeError(null)
                setStreamLive(true)
              } catch (error) {
                setStreamDecodeError(error instanceof Error ? error.message : String(error))
              }
            }
          }
        },
        (status, detail) => {
          setStreamLive(status === 'open')
          if (status === 'error' && detail) setStreamError(detail)
        },
      )
    })
    return () => {
      handle.release()
    }
  }, [win, sseInstanceId, epoch])

  // Observer SSE debounced invalidation for secondary bands (Panel 3 & Panel 4) — ZERO 2nd view SSE
  useEffect(() => {
    const watchedTopics = new Set([
      'cache_stats',
      'provider_usage',
      'tool_metrics',
      'exact_lane_runs',
      'model_metrics',
      'telemetry',
      'runtime_resolved',
      'keeper_turn_complete',
      'keeper_turns',
      'dataset_invalidation',
    ])
    let pendingTopics = new Set<string>()
    const unsub = subscribeObserverFrames((frame) => {
      const matched = extractObserverTopics(frame).filter((topic) => watchedTopics.has(topic))
      if (matched.length > 0) {
        for (const topic of matched) pendingTopics.add(topic)
        if (debounceTimerRef.current !== null) clearTimeout(debounceTimerRef.current)
        debounceTimerRef.current = setTimeout(() => {
          const topics = pendingTopics
          pendingTopics = new Set<string>()
          void loadSnapshots('sse', topics)
        }, 600)
      }
    })
    const recover = () => {
      if (isEpochCurrent(epoch)) void loadSnapshots('sse')
    }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      unsub()
      unsubReconnect()
      unsubResync()
      if (debounceTimerRef.current !== null) clearTimeout(debounceTimerRef.current)
    }
  }, [win, epoch, session.kind, canReadMember, adminLocked])

  const effectiveModels = !canReadMember
    ? null
    : (win === '24h' && sseInstanceId && liveMetrics)
      ? liveMetrics
      : (modelsObs.kind === 'value' ? modelsObs.data : null)
  const live = canReadMember && win === '24h' && sseInstanceId !== null && streamLive
  const snapshotError = canReadMember
    ? (streamError ?? (!effectiveModels ? snapshotUnavailableReason(modelsObs) : null))
    : null
  const modelsWindowLabel = win === '30d' ? '7d 상한' : win
  const seriesSource = !canReadMember ? '○ MEMBER ONLY'
    : live ? '● LIVE SSE (models/metrics/stream)'
    : streamError ? `○ STREAM ERROR (${streamError})`
    : snapshotError ? '○ UNAVAILABLE'
    : modelsObs.kind === 'loading' && !effectiveModels ? '◐ LOADING'
    : `○ SNAPSHOT (${modelsWindowLabel})`


  const buckets = useMemo(() => aggregateModelBuckets(effectiveModels), [effectiveModels])
  const cacheBucketCoverage = useMemo(() => cacheBucketCoverageLabel(buckets), [buckets])

  const cacheChartData = useMemo<uPlot.AlignedData>(() => {
    if (buckets.length === 0) return [[], []]
    return [
      buckets.map((b) => b.ts),
      buckets.map((b) => b.cacheHitPct),
    ]
  }, [buckets])

  const velocitySpendChartData = useMemo<uPlot.AlignedData>(() => {
    if (buckets.length === 0) return [[], [], []]
    return [
      buckets.map((b) => b.ts),
      buckets.map((b) => b.entries),
      buckets.map((b) => b.costUsd === null ? null : Number((b.costUsd * 100).toFixed(2))),
    ]
  }, [buckets])

  const cooldownChartData = useMemo<uPlot.AlignedData>(() => {
    if (historyObs.kind !== 'value' || historyObs.data.state === 'unavailable') return [[], [], []]
    const full = buildUsageHistoryChartData(historyObs.data.points)
    return [full[0], full[2] ?? [], full[3] ?? []]
  }, [historyObs])

  const toolChartData = useMemo<uPlot.AlignedData>(() => {
    if (toolSeriesObs.kind !== 'value') return [[], [], []]
    const ts: number[] = []
    const errRate: (number | null)[] = []
    const callsScaled: number[] = []
    for (const b of toolSeriesObs.data.buckets ?? []) {
      ts.push(b.start)
      const settled = Math.max(0, b.call_count - (b.deferred_count ?? 0))
      const rate = settled > 0 ? Number(((b.failure_count / settled) * 100).toFixed(1)) : null
      errRate.push(rate)
      callsScaled.push(Number((b.call_count / 10).toFixed(1)))
    }
    return [ts, errRate, callsScaled]
  }, [toolSeriesObs])

  // KPI calculations (honest Observed<T>)
  const kpis = useMemo(() => {
    const cacheCoverage = pairedCacheCoverage(effectiveModels?.models ?? [])
    const costCoverage = modelCostCoverage(effectiveModels?.models ?? [])
    const cacheHitObs: Observed<number> = cacheCoverage.hitPct !== null
      ? observedValue(cacheCoverage.hitPct)
      : !effectiveModels && modelsObs.kind === 'failed'
        ? observedFailed(modelsObs.error)
        : !effectiveModels && modelsObs.kind === 'loading'
          ? observedLoading()
          : observedUnreported()
    const spendObs: Observed<number> = costCoverage.hasReported
      ? observedValue(costCoverage.reportedUsd)
      : !effectiveModels && modelsObs.kind === 'failed'
        ? observedFailed(modelsObs.error)
        : !effectiveModels && modelsObs.kind === 'loading'
          ? observedLoading()
          : observedUnreported()

    const exactRuns = !adminLocked && exactObs.kind === 'value' ? (exactObs.data.runs ?? []) : []
    const readings = exactRuns.map(laneRunPassReading)
    const terminalExact = readings.filter((reading) => reading !== 'running')
    const passedExact = terminalExact.filter((reading) => reading === 'passed')
    const exactPassObs: Observed<number> = terminalExact.length > 0
      ? observedValue((passedExact.length / terminalExact.length) * 100)
      : !adminLocked && exactObs.kind === 'failed'
        ? observedFailed(exactObs.error)
        : !adminLocked && exactObs.kind === 'loading'
          ? observedLoading()
          : observedAbsent()

    const toolTotal = toolSeriesObs.kind === 'value' ? toolSeriesObs.data.total : null
    const settledTools = toolTotal ? Math.max(0, toolTotal.call_count - (toolTotal.deferred_count ?? 0)) : 0
    const toolErrObs: Observed<number> = toolTotal && settledTools > 0
      ? observedValue((toolTotal.failure_count / settledTools) * 100)
      : toolSeriesObs.kind === 'failed'
        ? observedFailed(toolSeriesObs.error)
        : toolSeriesObs.kind === 'loading'
          ? observedLoading()
          : toolTotal
            ? observedUnreported()
            : observedAbsent()

    return { cacheHitObs, spendObs, exactPassObs, toolErrObs, cacheCoverage, costCoverage }
  }, [effectiveModels, modelsObs, exactObs, toolSeriesObs, adminLocked])

  const joinedKeepers = useMemo<readonly JoinedKeeperSpendRow[]>(() => {
    const map = new Map<string, JoinedKeeperSpendRow>()
    const effByName = new Map<string, KeeperEfficiencyPayload['keepers'][number]>()
    if (effObs.kind === 'value') {
      for (const row of effObs.data.keepers ?? []) effByName.set(row.keeper, row)
    }

    const resolveEffCacheHitPct = (
      eff: KeeperEfficiencyPayload['keepers'][number] | undefined,
    ): Observed<number> => {
      if (!eff) return observedUnreported()
      if (typeof eff.cache_hit_pct === 'number' && Number.isFinite(eff.cache_hit_pct)) {
        return observedValue(Math.min(100, Math.max(0, eff.cache_hit_pct)))
      }
      if (eff.cache_hit_pct === null) {
        return observedUnreported()
      }
      if (typeof eff.cache_read_tokens === 'number' && eff.input_tokens > 0) {
        return observedValue(Math.min(100, (eff.cache_read_tokens / eff.input_tokens) * 100))
      }
      return observedUnreported()
    }

    if (costsObs.kind === 'value') {
      for (const c of costsObs.data.keepers ?? []) {
        const eff = effByName.get(c.keeper_name)
        map.set(c.keeper_name, {
          keeper: c.keeper_name,
          turns: eff ? observedValue(eff.turns) : observedUnreported(),
          totalTokens: c.tokens_reported_samples > 0 && c.total_tokens !== null
            ? observedValue(c.total_tokens)
            : observedUnreported(),
          cacheHitPct: resolveEffCacheHitPct(eff),
          spendUsd: c.cost_reported_samples > 0 && c.total_cost_usd !== null
            ? observedValue(c.total_cost_usd)
            : observedUnreported(),
          toolCalls: eff ? observedValue(eff.calls) : observedUnreported(),
          toolErrors: eff ? observedValue(eff.failed) : observedUnreported(),
          p95LatencyMs: toObservedNumber(c.p95_latency_ms, true),
        })
      }
    }

    if (effObs.kind === 'value') {
      for (const eff of effObs.data.keepers ?? []) {
        if (map.has(eff.keeper)) continue
        // Keep 24h spend/token/p95 columns strictly scoped to the 24h cost ledger
        // instead of mixing MTD totals or fabricating $0.00 for unreported subscription spend.
        map.set(eff.keeper, {
          keeper: eff.keeper,
          turns: observedValue(eff.turns),
          totalTokens: observedUnreported(),
          cacheHitPct: resolveEffCacheHitPct(eff),
          spendUsd: observedUnreported(),
          toolCalls: observedValue(eff.calls),
          toolErrors: observedValue(eff.failed),
          p95LatencyMs: observedUnreported(),
        })
      }
    }

    return [...map.values()]
  }, [costsObs, effObs])

  const keeperColumns = useMemo<readonly DataTableColumn<JoinedKeeperSpendRow>[]>(() => [
    {
      id: 'keeper',
      header: 'Keeper',
      width: '20.5rem',
      sortable: true,
      sortValue: (r) => r.keeper,
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} size="sm" />`,
    },
    {
      id: 'turns',
      header: '월간 턴',
      width: '4.5rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.turns,
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'tokens',
      header: '토큰 (24h)',
      width: '6rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.totalTokens,
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'cacheHit',
      header: '월간 캐시 %',
      width: '6rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.cacheHitPct,
      formatValue: (v) => formatPercent(Number(v)),
    },
    {
      id: 'spend',
      header: '비용 (24h USD)',
      width: '7.75rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.spendUsd,
      formatValue: (v) => formatUsd(Number(v)),
    },
    {
      id: 'tools',
      header: '월간 도구 호출',
      width: '6.75rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.toolCalls,
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'errors',
      header: '월간 도구 실패',
      width: '6.75rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.toolErrors,
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'p95',
      header: 'p95 지연 (24h)',
      width: '7.75rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.p95LatencyMs,
      formatValue: (v) => formatMs(Number(v)),
    },
  ], [])

  const handleCacheSummary = useCallback((summary: CacheStatsHeaderSummary | null) => {
    setCacheSummaryState((prev) => {
      if (prev.epoch === epoch && prev.summary === summary) return prev
      if (
        prev.epoch === epoch
        && prev.summary !== null
        && summary !== null
        && prev.summary.hitRatio === summary.hitRatio
        && prev.summary.entries === summary.entries
        && prev.summary.maxEntries === summary.maxEntries
        && prev.summary.fresh === summary.fresh
      ) {
        return prev
      }
      return { epoch, summary }
    })
  }, [epoch])

  return html`
    <div className="ov" data-testid="runtime-efficiency-tab">
      <header className="ov-head">
        <div>
          <span className="ov-eyebrow">5 RUNTIME · EFFICIENCY & CACHE</span>
          <h1>프롬프트 캐시 · 토큰 속도 · 4패널 상관 피드백 루프</h1>
          <p className="ov-sub">
            공유 크로스헤어 (<span className="mono">masc-telemetry</span>) · 2+1 SSE 규율 준수
          </p>
        </div>
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <${RefreshButton} onRefresh=${() => loadSnapshots('manual')} />
        </div>
      </header>

      ${streamDecodeError && html`
        <div className="ap-error" role="alert">실시간 모델 지표 디코드 오류: ${streamDecodeError}</div>
      `}

      <section className="ov-kpis" aria-label="효율성 핵심 지표">
        <div className="ov-kpi">
          <div className="ov-kpi-k">프롬프트 캐시 적중률 (paired 입력)</div>
          <div className="ov-kpi-v ok">${formatObserved(kpis.cacheHitObs, (v) => formatPercent(v))}</div>
          ${kpis.cacheCoverage.expectedSamples > 0 && html`<div className="ov-sub" data-testid="efficiency-cache-coverage">캐시 telemetry ${kpis.cacheCoverage.reportedSamples}/${kpis.cacheCoverage.expectedSamples} 샘플</div>`}
        </div>
        <div className="ov-kpi">
          <div className="ov-kpi-k">보고된 비용 합계 (${modelsWindowLabel})</div>
          <div className="ov-kpi-v volt">${formatObserved(kpis.spendObs, (v) => formatUsd(v))}</div>
          ${(kpis.costCoverage.successModels + kpis.costCoverage.unknownSuccessModels) > 0 && html`<div className="ov-sub" data-testid="efficiency-cost-coverage">성공 기록 기준 · 비용 보고 ${kpis.costCoverage.reportedSuccessModels}/${kpis.costCoverage.successModels} 성공 모델${kpis.costCoverage.unknownSuccessModels > 0 ? ` · 성공 수 미확인 ${kpis.costCoverage.unknownSuccessModels}개 모델` : ''} · 전체 여부 미확인</div>`}
        </div>
        <div className="ov-kpi">
          <div className="ov-kpi-k">도구 오류율</div>
          <div className=${`ov-kpi-v ${kpis.toolErrObs.kind === 'value' && kpis.toolErrObs.data > 5 ? 'bad' : ''}`}>
            ${formatObserved(kpis.toolErrObs, (v) => formatPercent(v))}
          </div>
        </div>
        <div className="ov-kpi">
          <div className="ov-kpi-k">Exact-Output 통과율</div>
          <div className=${`ov-kpi-v ${adminLocked ? '' : 'ok'}`} data-testid="efficiency-exact-pass-kpi">
            ${adminLocked ? '관리자 전용' : formatObserved(kpis.exactPassObs, (v) => formatPercent(v))}
          </div>
        </div>
      </section>

      <!-- 4-Panel Synchronized uPlot Suite (balanced 2x2 on >=1024px) -->
      <section
        className="uplot-grid-2x2"
        aria-label="4패널 동기화 텔레메트리 차트"
      >
        <!-- Panel 1: Prompt Cache Hit % & Savings -->
        <${UPlotChart}
          id="eff-panel-1-cache"
          title="1. Prompt Cache Hit % & 대시보드 캐시"
          subtitle=${cacheSummary
            ? html`<span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                ${cacheBucketCoverage} · API 캐시 적중 ${(cacheSummary.hitRatio * 100).toFixed(1)}% · 항목 ${cacheSummary.entries}/${cacheSummary.maxEntries} (신선 ${cacheSummary.fresh})
              </span>`
            : html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${cacheBucketCoverage} · 스냅샷</span>`}
          data=${cacheChartData}
          series=${CACHE_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${snapshotError ? `모델 지표 조회 실패: ${snapshotError}`
            : modelsObs.kind === 'loading' ? '모델 지표 불러오는 중…'
            : '캐시 적중률 버킷 없음'}
        />

        <!-- Panel 2: Token Velocity vs Spend -->
        <${UPlotChart}
          id="eff-panel-2-velocity"
          title="2. Token Velocity vs Spend"
          subtitle=${html`<span
            className="mono"
            data-testid="efficiency-stream-badge"
            style=${{ fontSize: 'var(--fs-11)', color: live ? 'var(--ok-fg)' : 'var(--fg-3)' }}
          >${seriesSource}</span><span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
            · 구간 기록 기준 보고 비용 · 전체 여부 미확인 (미보고 버킷은 공백)
          </span>`}
          data=${velocitySpendChartData}
          series=${VELOCITY_SPEND_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${snapshotError ? `모델 지표 조회 실패: ${snapshotError}`
            : modelsObs.kind === 'loading' ? '모델 지표 불러오는 중…'
            : '토큰 속도/비용 버킷 없음'}
        />

        <!-- Panel 3: 429 / Quota Cooldown Pressure -->
        <${UPlotChart}
          id="eff-panel-3-cooldown"
          title="3. 429 / Quota Cooldown Pressure"
          subtitle=${html`<button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${() => props.onNavigate(ROUTE.runtimeQuotas)}>
            Quotas →
          </button>`}
          data=${cooldownChartData}
          series=${COOLDOWN_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${historyAdminOnly
            ? OPERATOR_ACCOUNTS_ADMIN_ONLY
            : historyObs.kind === 'failed'
              ? `사용량 이력 조회 실패: ${historyObs.error.message}`
              : historyObs.kind === 'loading'
                ? '사용량 이력 불러오는 중…'
                : historyObs.kind === 'value' && historyObs.data.state === 'unavailable'
                  ? `사용량 이력 불가: ${historyObs.data.reason}`
                  : '일시 중지 이력 없음'}
        />

        <!-- Panel 4: Tool Error Rate & Call Volume -->
        <${UPlotChart}
          id="eff-panel-4-tools-exact"
          title="4. Tool Error Rate & Call Volume"
          subtitle=${html`
            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
              <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${() => props.onNavigate(ROUTE.runtimeTools)}>
                Tools →
              </button>
              <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${() => props.onNavigate(ROUTE.runtimeLanes)}>
                Lanes →
              </button>
            </div>
          `}
          data=${toolChartData}
          series=${TOOL_EXACT_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${toolSeriesObs.kind === 'failed'
            ? `도구 시계열 조회 실패: ${toolSeriesObs.error.message}`
            : '도구 오류 시계열 없음'}
        />
      </section>

      ${canReadMember && html`
        <${EfficiencyCacheStatsSection}
          refreshHandleRef=${cacheStatsRefreshRef}
          onSummary=${handleCacheSummary}
        />
      `}

      <!-- Virtualized Keeper Spend & Prompt Cache Outcomes Table -->
      <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
        <div className="wka-h">
          <h3>Keeper별 24h 비용 · 월간 프롬프트 캐시 성과 (${joinedKeepers.length})</h3>
          <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
            비용은 24h 상한 창 · 미보고 구독 비용은 0이 아닌 "미보고"로 표기
          </span>
        </div>
        ${(costsObs.kind === 'failed' || effObs.kind === 'failed') && html`
          <div className="ap-error" role="alert">
            ${costsObs.kind === 'failed' ? `Keeper 비용 조회 실패: ${costsObs.error.message}` : ''}
            ${costsObs.kind === 'failed' && effObs.kind === 'failed' ? ' · ' : ''}
            ${effObs.kind === 'failed' ? `Keeper 효율 조회 실패: ${effObs.error.message}` : ''}
          </div>
        `}
        ${costsObs.kind === 'value' && costsObs.refreshError && html`
          <div className="wka-card dtable-absent" data-testid="efficiency-costs-refresh-failed" role="status">
            ${RETAINED_VALUE_NOTE}: ${costsObs.refreshError.message}
          </div>
        `}
        <${DataTable}
          data=${joinedKeepers}
          columns=${keeperColumns}
          getRowId=${(r: JoinedKeeperSpendRow) => r.keeper}
          virtualizeThreshold=${30}
          maxHeight=${420}
          caption="Keeper 비용 및 프롬프트 캐시 효율"
          emptyLabel=${costsObs.kind === 'loading' ? '불러오는 중…'
            : costsObs.kind === 'failed' ? 'Keeper 비용을 읽지 못했습니다.'
            : '기록된 Keeper 비용 데이터가 없습니다.'}
        />
      </section>
    </div>
  `
}
