/**
 * Runtime L1 Tab 2: Efficiency & Cache
 *
 * - 4-Panel Synchronized UPlotChart Feedback-Loop Suite (shared `masc-telemetry` crosshair,
 *   synced to global `timeWindow` 24h | 7d | 30d):
 *   1. Prompt Cache Hit % & Savings (GraphQL Query.cacheStats + Query.modelsMetrics via Relay)
 *   2. Token Velocity vs Spend (dual series; live SSE via acquireViewStream('runtime-efficiency')
 *      ONLY when timeWindow === '24h'; snapshot on 7d | 30d per #26 SRE #3!)
 *   3. 429 / Quota Cooldown Pressure (debounced ResourceCache snapshot invalidated by Observer SSE —
 *      NEVER opens a 2nd concurrent view-scoped SSE!). The operator accounts' usage history is
 *      an Admin read (operator-accounts-read.ts); other sessions see one line in the panel.
 *   4. Tool Error Rate & Exact-Output Pass % (linked 1-click to /runtime/tools & /runtime/lanes)
 * - Virtualized DataTable of Keeper Spend & Prompt Cache Outcomes (GraphQL Query.keeperCosts
 *   joined with GraphQL Query.keeperEfficiency).
 */

import { html } from '../../lib/html'
import {
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
} from 'react'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import {
  RelayEnvironmentProvider,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { graphql } from 'relay-runtime'
import type { EfficiencyTabCacheStatsQuery } from '../../__generated__/EfficiencyTabCacheStatsQuery.graphql'
import type { EfficiencyTabCacheStats_stats$key } from '../../__generated__/EfficiencyTabCacheStats_stats.graphql'
import type {
  EfficiencyTabCacheEntryRow_entry$data,
  EfficiencyTabCacheEntryRow_entry$key,
} from '../../__generated__/EfficiencyTabCacheEntryRow_entry.graphql'
import type {
  EfficiencyTabModelsMetricsQuery,
  EfficiencyTabModelsMetricsQuery$data,
} from '../../__generated__/EfficiencyTabModelsMetricsQuery.graphql'
import type {
  EfficiencyTabKeeperEfficiencyQuery,
  EfficiencyTabKeeperEfficiencyQuery$data,
} from '../../__generated__/EfficiencyTabKeeperEfficiencyQuery.graphql'
import type {
  EfficiencyTabKeeperCostsQuery,
  EfficiencyTabKeeperCostsQuery$data,
} from '../../__generated__/EfficiencyTabKeeperCostsQuery.graphql'
import { toolFailurePercent } from '../../lib/tool-series'
import { useMetricStream } from './use-metric-stream'
import { runtimeToolSeries } from '../../api/runtime-tool-series'
import type uPlot from 'uplot'
import { fetchRelayQuery } from '../../core/relay-environment'
import { useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { decodeCachedInput } from '../../lib/cached-input'
import { err, ok, type Result } from '../../lib/result'
import type { ApiError } from '../../core/transport'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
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
import { buildUsageHistoryChartData } from './quotas-usage-view'
import {
  canReadOperatorAccounts,
  loadProviderUsageHistory,
  OPERATOR_ACCOUNTS_ADMIN_ONLY,
  readProviderUsageHistory,
} from './operator-accounts-read'
import {
  decodeModelsMetricsPayload,
  formatCompactNumber,
  formatMs,
  formatPercent,
  formatUsd,
  loadLaneRunsPage,
  localUtcOffsetMin,
  snapshotUnavailableReason,
  toObservedNumber,
  type KeeperCostsPayload,
  type KeeperEfficiencyPayload,
  type ModelsMetricsPayload,
  type WorkspaceViewProps,
} from './types'
import type { LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { laneRunPassReading } from './lane-run-view'
import { aggregateModelBuckets, cacheBucketCoverageLabel, matchesModelWindow, modelCostCoverage, pairedCacheCoverage } from './efficiency-model'
import { keeperPath, ROUTE } from '../../routes/paths'
import { CACHE_STATS_CHANGE_TOPICS, cacheStatsRead, readCacheStatsAfterChange } from './cache-stats-reads'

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

interface CacheStatsHeaderSummary {
  readonly hitRatio: number
  readonly entries: number
  readonly maxEntries: number
  readonly fresh: number
}

export type CacheEntryState = 'fresh' | 'stale' | 'expired' | 'computing'

export function humanCacheEntryStateLabel(state: CacheEntryState): string {
  switch (state) {
    case 'fresh':
      return '신선'
    case 'stale':
      return '유예 (stale)'
    case 'expired':
      return '만료'
    case 'computing':
      return '계산 중'
  }
}

type KeeperQuickFilter = 'all' | 'errors' | 'spend'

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

function cacheEntryRowKey(
  entry: { readonly __typename: string; readonly key?: string },
  idx: number,
): string {
  return 'key' in entry && typeof entry.key === 'string'
    ? `${entry.__typename}:${entry.key}`
    : `${entry.__typename}:${idx}`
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

function readCacheEntryState(entry: EfficiencyTabCacheEntryRow_entry$data): CacheEntryState {
  if (entry.__typename === 'DashboardCacheReadyEntry') {
    return mapCacheReadyState(entry.state)
  }
  if (entry.__typename === 'DashboardCacheComputingEntry') {
    return 'computing'
  }
  throw new Error(`알 수 없는 DashboardCacheEntry union 분기: ${entry.__typename}`)
}

function CacheEntryStateProbe(props: {
  readonly rowKey: string
  readonly entryRef: EfficiencyTabCacheEntryRow_entry$key
  readonly onReport: (rowKey: string, state: CacheEntryState) => void
}) {
  const entry = useFragment(efficiencyTabCacheEntryRowFragment, props.entryRef)
  const rawState = readCacheEntryState(entry)
  const { onReport, rowKey } = props
  useLayoutEffect(() => {
    onReport(rowKey, rawState)
  }, [onReport, rowKey, rawState])
  return null
}

function EfficiencyTabCacheEntryRow(props: {
  readonly entryRef: EfficiencyTabCacheEntryRow_entry$key
}) {
  const entry = useFragment(efficiencyTabCacheEntryRowFragment, props.entryRef)
  if (entry.__typename === 'DashboardCacheReadyEntry') {
    const rawState = mapCacheReadyState(entry.state)
    return html`
      <tr data-testid="efficiency-cache-entry-row" data-cache-key=${entry.key}>
        <td className="mono">${entry.key}</td>
        <td title=${rawState} style=${{ whiteSpace: 'nowrap' }}>${humanCacheEntryStateLabel(rawState)}</td>
        <td className="dtable-num mono tnum">TTL ${formatMs(entry.ttlRemainingMs)} · Stale ${formatMs(entry.staleRemainingMs)}</td>
      </tr>
    `
  }
  if (entry.__typename === 'DashboardCacheComputingEntry') {
    const rawState: CacheEntryState = 'computing'
    return html`
      <tr data-testid="efficiency-cache-entry-row" data-cache-key=${entry.key}>
        <td className="mono">${entry.key}</td>
        <td title=${rawState} style=${{ whiteSpace: 'nowrap' }}>${humanCacheEntryStateLabel(rawState)}</td>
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
  const [cacheQuery, setCacheQuery] = useState('')
  const [entryStates, setEntryStates] = useState<Readonly<Record<string, CacheEntryState>>>({})

  const handleReportEntryState = useCallback((rowKey: string, state: CacheEntryState) => {
    setEntryStates((prev) => (prev[rowKey] === state ? prev : { ...prev, [rowKey]: state }))
  }, [])

  const keyedEntries = useMemo(
    () => stats.entryDetails.map((entry, idx) => ({ entry, rowKey: cacheEntryRowKey(entry, idx) })),
    [stats.entryDetails],
  )

  useLayoutEffect(() => {
    const liveKeys = new Set(keyedEntries.map((item) => item.rowKey))
    setEntryStates((prev) => {
      const keys = Object.keys(prev)
      if (keys.every((key) => liveKeys.has(key))) return prev
      const next: Record<string, CacheEntryState> = {}
      for (const key of keys) {
        if (liveKeys.has(key)) next[key] = prev[key]!
      }
      return next
    })
  }, [keyedEntries])

  const normalizedCacheQuery = cacheQuery.trim().toLowerCase()
  const filteredEntries = useMemo(() => {
    if (normalizedCacheQuery === '') return keyedEntries
    return keyedEntries.filter(({ entry, rowKey }) => {
      const key = 'key' in entry && typeof entry.key === 'string' ? entry.key : ''
      if (key.toLowerCase().includes(normalizedCacheQuery)) return true
      const state = entryStates[rowKey]
      if (state === undefined) return false
      return state.toLowerCase().includes(normalizedCacheQuery)
        || humanCacheEntryStateLabel(state).toLowerCase().includes(normalizedCacheQuery)
    })
  }, [keyedEntries, normalizedCacheQuery, entryStates])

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
          (신선 ${stats.fresh} · 유예 ${stats.stale} · 만료 ${stats.expired} · 계산 중 ${stats.computing})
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
        <details className="ap-disclosure" data-testid="efficiency-cache-entries-details">
          <summary className="ap-disclosure-trigger">
            <span>캐시 항목 상세 (${stats.entryDetails.length}개 표시 · 상한 ${stats.entriesTruncatedTo})</span>
            <span aria-hidden="true">▸</span>
          </summary>
          <div className="ap-disclosure-body">
            ${keyedEntries.map(({ entry, rowKey }) => html`
              <${CacheEntryStateProbe}
                key=${`probe:${rowKey}`}
                rowKey=${rowKey}
                entryRef=${entry}
                onReport=${handleReportEntryState}
              />
            `)}
            <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', marginBottom: 'var(--sp-2)' }}>
              <input
                type="search"
                className="ap-input"
                aria-label="캐시 키 필터"
                placeholder="캐시 키 또는 상태 필터…"
                value=${cacheQuery}
                style=${{ flex: '1 1 14rem', minWidth: 0 }}
                onChange=${(event: Event) => setCacheQuery((event.currentTarget as HTMLInputElement).value)}
                onKeyDown=${(event: ReactKeyboardEvent<HTMLInputElement>) => {
                  if (isDismissEscape(event) && cacheQuery !== '') {
                    event.preventDefault()
                    event.stopPropagation()
                    setCacheQuery('')
                  }
                }}
              />
              ${normalizedCacheQuery !== '' && html`
                <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                  ${filteredEntries.length} / ${stats.entryDetails.length}
                </span>
              `}
            </div>
            <div className="dtable-scroll ap-scroll-shadow" style=${{ maxHeight: '240px' }} role="region" aria-label="캐시 항목" tabIndex=${0}>
              <table className="dtable" aria-label="대시보드 캐시 항목" data-testid="efficiency-cache-entries-table">
                <thead>
                  <tr>
                    <th scope="col">키</th>
                    <th scope="col" style=${{ whiteSpace: 'nowrap' }}>상태</th>
                    <th scope="col" className="dtable-num">잔여 / 소요</th>
                  </tr>
                </thead>
                <tbody>
                  ${filteredEntries.length === 0
                    ? html`
                        <tr>
                          <td colSpan=${3} className="dtable-absent">검색 조건에 맞는 캐시 항목이 없습니다.</td>
                        </tr>
                      `
                    : filteredEntries.map(({ entry, rowKey }) => html`
                        <${EfficiencyTabCacheEntryRow} key=${rowKey} entryRef=${entry} />
                      `)}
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
}) {
  const data = usePreloadedQuery<EfficiencyTabCacheStatsQuery>(
    efficiencyTabCacheStatsQuery,
    props.queryRef,
  )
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

const CACHE_STATS_UNNAMED_FAILURE = '캐시 통계 조회 실패'

function unansweredDetail(read: UnansweredRead): string {
  switch (read.kind) {
    case 'failed':
      return read.error.message
    case 'absent':
    case 'unreported':
      return read.reason ?? CACHE_STATS_UNNAMED_FAILURE
  }
}

function EfficiencyCacheStatsSection(props: {
  readonly onSummary: (summary: CacheStatsHeaderSummary | null) => void
}) {
  const opening = useStoreRead(cacheStatsRead)
  const { onSummary } = props
  const readAgain = () => {
    void cacheStatsRead.refresh('manual')
  }
  const frame = (children: ReactNode) => html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
      ${children}
    </div>
  `
  const failure = (reason: string) => html`
    <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
      <button
        type="button"
        className="btn-ghost btn-compact"
        data-testid="efficiency-cache-stats-retry-btn"
        onClick=${readAgain}
      >
        캐시 다시 시도
      </button>
    </div>
    <div className="ap-error" role="alert" data-testid="efficiency-cache-stats-error">
      대시보드 캐시 통계 조회 실패: ${reason}
    </div>
  `
  switch (opening.kind) {
    case 'not_permitted':
      return null
    case 'reading':
      return frame(html`<${EfficiencyCacheStatsLoadingFallback} />`)
    case 'unreadable':
      return frame(failure(unansweredDetail(opening.read)))
    // The query reference reads the Relay store it was prepared on, so the
    // section is given that store.
    case 'readable':
      return html`
        <${RelayEnvironmentProvider} environment=${opening.environment}>
          ${frame(html`
            <${StoreReadBoundary}
              read=${cacheStatsRead}
              unnamed=${CACHE_STATS_UNNAMED_FAILURE}
              onError=${() => onSummary(null)}
              fallback=${failure}
            >
              <${Suspense} fallback=${html`<${EfficiencyCacheStatsLoadingFallback} />`}>
                <${EfficiencyTabCacheStatsReader}
                  queryRef=${opening.queryRef}
                  refreshError=${opening.refreshError}
                  refreshing=${opening.refreshing}
                  onRefresh=${readAgain}
                  onSummary=${onSummary}
                />
              <//>
            <//>
          `)}
        <//>
      `
  }
}

const efficiencyTabModelsMetricsQuery = graphql`
  query EfficiencyTabModelsMetricsQuery($windowMinutes: Int!, $bucketMinutes: Int) {
    modelsMetrics(windowMinutes: $windowMinutes, bucketMinutes: $bucketMinutes) {
      windowMinutes
      bucketMinutes
      totalEntries
      totalErrorEntries
      models {
        modelId
        entryCount
        successCount
        errorCount
        avgTokPerSec
        p50LatencyMs
        p95LatencyMs
        totalInputTokens
        totalOutputTokens
        totalCacheReadTokens
        totalCacheCreationTokens
        cachedInput {
          inputTokens
          cacheReadTokens
          sampleCount
        }
        totalCostUsd
        totalToolCalls
        buckets {
          tsStart
          entryCount
          successCount
          errorCount
          p50LatencyMs
          p95LatencyMs
          errorRate
          totalCostUsd
          cacheHitRatio
          cachedInput {
            inputTokens
            cacheReadTokens
            sampleCount
          }
          inputTokens
          outputTokens
        }
      }
    }
  }
`

const efficiencyTabKeeperEfficiencyQuery = graphql`
  query EfficiencyTabKeeperEfficiencyQuery {
    keeperEfficiency {
      month
      generatedAt
      daysCovered
      fleet {
        turnsTotal
        callsPerTurn
        toolSPerTurn
        outputTokensPerTurn
        inputTokensPerTurn
        costUsdPerTurn
        costComplete
      }
      keepers {
        keeper
        turns
        inputTokens
        outputTokens
        cacheReadTokens
        cachePairedReadTokens
        cachePairedInputTokens
        cacheHitPct
        costUsd
        costComplete
        calls
        failed
        deferred
        toolMs
      }
    }
  }
`

function mapRelayCachedInput(
  c: { readonly inputTokens: number; readonly cacheReadTokens: number; readonly sampleCount: number } | null | undefined,
) {
  if (!c) return null
  return decodeCachedInput({
    input_tokens: c.inputTokens,
    cache_read_tokens: c.cacheReadTokens,
    sample_count: c.sampleCount,
  })
}

function mapModelsMetricsData(
  data: EfficiencyTabModelsMetricsQuery$data['modelsMetrics'] | null | undefined,
  expected: ReturnType<typeof windowToModelsParams>,
): Result<ModelsMetricsPayload, ApiError> {
  if (!data || !Array.isArray(data.models)
    || data.models.some(m => !m || !Array.isArray(m.buckets) || m.buckets.includes(null))) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_models_metrics',
      message: 'Query.modelsMetrics: "models" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  const snapshot: ModelsMetricsPayload = {
    window_minutes: data.windowMinutes,
    bucket_minutes: data.bucketMinutes,
    total_entries: data.totalEntries,
    total_error_entries: data.totalErrorEntries,
    models: data.models.map((m) => ({
      model_id: m.modelId,
      entry_count: m.entryCount,
      avg_tok_per_sec: m.avgTokPerSec ?? null,
      p50_latency_ms: m.p50LatencyMs ?? null,
      p95_latency_ms: m.p95LatencyMs ?? null,
      total_input_tokens: m.totalInputTokens ?? null,
      total_output_tokens: m.totalOutputTokens ?? null,
      total_cache_read_tokens: m.totalCacheReadTokens ?? null,
      cached_input: mapRelayCachedInput(m.cachedInput),
      total_cache_creation_tokens: m.totalCacheCreationTokens ?? null,
      success_count: m.successCount,
      error_count: m.errorCount,
      total_cost_usd: m.totalCostUsd ?? null,
      total_tool_calls: m.totalToolCalls,
      buckets: m.buckets.map((b: EfficiencyTabModelsMetricsQuery$data['modelsMetrics']['models'][number]['buckets'][number]) => ({
        ts_start: b.tsStart,
        entry_count: b.entryCount,
        success_count: b.successCount,
        error_count: b.errorCount,
        p50_latency_ms: b.p50LatencyMs ?? null,
        p95_latency_ms: b.p95LatencyMs ?? null,
        error_rate: b.errorRate,
        total_cost_usd: b.totalCostUsd ?? null,
        cache_hit_ratio: b.cacheHitRatio ?? null,
        cached_input: mapRelayCachedInput(b.cachedInput),
        input_tokens: b.inputTokens ?? null,
        output_tokens: b.outputTokens ?? null,
      })),
    })),
  }
  if (matchesModelWindow(snapshot, expected)) return ok(snapshot)
  return err({
    kind: 'decode', status: 200, code: 'invalid_models_metrics',
    message: '요청한 기간과 모델별 구간 집계가 맞지 않습니다.', retryable: false,
  })
}

function mapKeeperEfficiencyData(
  data: EfficiencyTabKeeperEfficiencyQuery$data['keeperEfficiency'] | null | undefined,
): Result<KeeperEfficiencyPayload, ApiError> {
  if (!data || !data.fleet || !Array.isArray(data.keepers)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_efficiency',
      message: 'Query.keeperEfficiency: "keepers" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    month: data.month,
    generated_at: data.generatedAt,
    days_covered: data.daysCovered,
    fleet: {
      turns_total: data.fleet.turnsTotal,
      calls_per_turn: data.fleet.callsPerTurn,
      tool_s_per_turn: data.fleet.toolSPerTurn,
      output_tokens_per_turn: data.fleet.outputTokensPerTurn,
      input_tokens_per_turn: data.fleet.inputTokensPerTurn,
      cost_usd_per_turn: data.fleet.costUsdPerTurn,
      cost_complete: data.fleet.costComplete,
    },
    keepers: data.keepers.map((k) => ({
      keeper: k.keeper,
      turns: k.turns,
      input_tokens: k.inputTokens,
      output_tokens: k.outputTokens,
      cache_read_tokens: k.cacheReadTokens ?? null,
      cache_paired_read_tokens: k.cachePairedReadTokens,
      cache_paired_input_tokens: k.cachePairedInputTokens,
      cache_hit_pct: k.cacheHitPct ?? null,
      cost_usd: k.costUsd,
      cost_complete: k.costComplete,
      calls: k.calls,
      failed: k.failed,
      deferred: k.deferred,
      tool_ms: k.toolMs,
    })),
  })
}

const efficiencyTabKeeperCostsQuery = graphql`
  query EfficiencyTabKeeperCostsQuery($windowMinutes: Int!) {
    keeperCosts(windowMinutes: $windowMinutes) {
      windowMinutes
      generatedAt
      keepers {
        keeperName
        sampleCount
        totalTokens
        totalCostUsd
        tokensSamples {
          reported
        }
        costSamples {
          reported
          unreported
        }
        totalInputTokens
        totalOutputTokens
        p50LatencyMs
        p95LatencyMs
      }
    }
  }
`

function mapEfficiencyKeeperCosts(
  data: EfficiencyTabKeeperCostsQuery$data['keeperCosts'] | null | undefined,
): Result<KeeperCostsPayload, ApiError> {
  if (!data || !Array.isArray(data.keepers)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_costs',
      message: 'Query.keeperCosts: "keepers" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    window_minutes: data.windowMinutes,
    generated_at: data.generatedAt,
    keepers: data.keepers.map((k) => ({
      keeper_name: k.keeperName,
      sample_count: k.sampleCount,
      total_tokens: k.totalTokens ?? null,
      total_cost_usd: k.totalCostUsd ?? null,
      total_input_tokens: k.totalInputTokens ?? null,
      total_output_tokens: k.totalOutputTokens ?? null,
      tokens_reported_samples: k.tokensSamples.reported,
      cost_reported_samples: k.costSamples.reported,
      cost_unreported_samples: k.costSamples.unreported,
      p50_latency_ms: k.p50LatencyMs ?? null,
      p95_latency_ms: k.p95LatencyMs ?? null,
    })),
  })
}

function decodeLiveModels(raw: unknown): ModelsMetricsPayload | null {
  const data = decodeModelsMetricsPayload(raw)
  return matchesModelWindow(data, windowToModelsParams('24h')) ? data : null
}

function windowToModelsParams(win: TimeWindow): { windowMinutes: number; bucketMinutes: number } {
  switch (win) {
    case '24h': return { windowMinutes: 1440, bucketMinutes: 60 }
    case '7d': return { windowMinutes: 10_080, bucketMinutes: 360 }
    case '30d': return { windowMinutes: 10_080, bucketMinutes: 720 }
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
  const { onNavigate } = props
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const adminLocked = !canAccessAdmin(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const params = windowToModelsParams(win)
  const providerDays = timeWindowProviderDays(win)

  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  const keeperTableWrapRef = useRef<HTMLDivElement>(null)
  const pendingFocusKeeperRef = useRef<string | null>(null)
  const sortedKeepersRef = useRef<readonly JoinedKeeperSpendRow[]>([])
  const handleSortedKeepersChange = useCallback((rows: readonly JoinedKeeperSpendRow[]) => {
    sortedKeepersRef.current = rows
  }, [])
  const [keeperQuery, setKeeperQuery] = useState('')
  const [keeperFilter, setKeeperFilter] = useState<KeeperQuickFilter>('all')
  const [selectedKeeper, setSelectedKeeper] = useState<string | null>(null)

  const [cacheSummaryState, setCacheSummaryState] = useState<{
    readonly epoch: number
    readonly summary: CacheStatsHeaderSummary | null
  }>(() => ({ epoch, summary: null }))
  const cacheSummary = canReadMember && cacheSummaryState.epoch === epoch ? cacheSummaryState.summary : null
  const debounceTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const series = runtimeToolSeries(win, localUtcOffsetMin())

  const modelsKey = `runtime:models-metrics:${win}`
  const exactRunsKey = 'runtime:exact-runs-snap'
  const costsKey = 'runtime:keeper-costs:24h'
  const effKey = 'runtime:keeper-efficiency'

  const modelsObs = resourceCache.observe<ModelsMetricsPayload>(modelsKey).value
  const historyObs = readProviderUsageHistory(providerDays)
  const historyAdminOnly = !canReadOperatorAccounts(session)
  const toolSeriesObs = series.current.value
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
    const jobs: Promise<unknown>[] = [
      resourceCache.fetch<ModelsMetricsPayload>(
        modelsKey,
        async (signal) => {
          const res = await fetchRelayQuery<EfficiencyTabModelsMetricsQuery>(
            efficiencyTabModelsMetricsQuery,
            { windowMinutes: params.windowMinutes, bucketMinutes: params.bucketMinutes },
            { signal },
          )
          if (!res.ok) return res
          return mapModelsMetricsData(res.value.modelsMetrics, params)
        },
        { ttlMs: 20_000, topics: ['model_metrics', 'telemetry'], reason },
      ),
      series.load(reason),
      // Server enforces keeper_costs_max_window_minutes = 1440 (rejects >1440)
      resourceCache.fetch<KeeperCostsPayload>(
        costsKey,
        async (signal) => {
          const res = await fetchRelayQuery<EfficiencyTabKeeperCostsQuery>(
            efficiencyTabKeeperCostsQuery,
            { windowMinutes: 1440 },
            { signal },
          )
          if (!res.ok) return res
          return mapEfficiencyKeeperCosts(res.value.keeperCosts)
        },
        { ttlMs: 20_000, topics: ['keeper_costs', 'model_metrics', 'keeper_turn_complete', 'cost'], reason, retainOnRetryableError: true },
      ),
      resourceCache.fetch<KeeperEfficiencyPayload>(
        effKey,
        async (signal) => {
          const res = await fetchRelayQuery<EfficiencyTabKeeperEfficiencyQuery>(
            efficiencyTabKeeperEfficiencyQuery,
            {},
            { signal },
          )
          if (!res.ok) return res
          return mapKeeperEfficiencyData(res.value.keeperEfficiency)
        },
        { ttlMs: 60_000, topics: ['keeper_efficiency', 'model_metrics', 'keeper_turn_complete', 'cost'], reason },
      ),
    ]
    // The cache statistics section reads when it mounts. Here a press reads,
    // and so does a change that touches them or a stream that was cut.
    if (reason === 'manual') {
      jobs.push(cacheStatsRead.refresh('manual'))
    } else if (
      reason === 'sse'
      && (sseTopics === undefined || Array.from(sseTopics).some((topic) => CACHE_STATS_CHANGE_TOPICS.has(topic)))
    ) {
      jobs.push(readCacheStatsAfterChange())
    }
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
    void loadSnapshots('mount')
  }, [series.key, epoch, session.kind, canReadMember, adminLocked])

  const stream = useMetricStream({
    view: 'runtime-efficiency',
    instance: win === '24h' ? sseInstanceId : null,
    epoch,
    path: `/api/v1/models/metrics/stream?window=${params.windowMinutes}&bucket_min=${params.bucketMinutes}`,
    decode: decodeLiveModels,
    cacheKey: modelsKey,
  })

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
  }, [series.key, epoch, session.kind, canReadMember, adminLocked])

  const effectiveModels = canReadMember && modelsObs.kind === 'value' ? modelsObs.data : null
  const live = !!stream?.live && stream.value === effectiveModels
  const snapshotError = canReadMember && !effectiveModels ? snapshotUnavailableReason(modelsObs) : null
  const modelsWindowLabel = win === '30d' ? '7d 상한' : win
  const seriesSource = !canReadMember ? '○ MEMBER ONLY'
    : live ? '● LIVE SSE (models/metrics/stream)'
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
    for (const b of toolSeriesObs.data.buckets) {
      ts.push(b.start)
      const rate = toolFailurePercent(b)
      errRate.push(rate === null ? null : Number(rate.toFixed(1)))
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
    const rate = toolTotal && toolFailurePercent(toolTotal)
    const toolErrObs: Observed<number> = rate !== null
      ? observedValue(rate)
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

  const errorKeepersCount = useMemo(
    () => joinedKeepers.filter((r) => r.toolErrors.kind === 'value' && r.toolErrors.data > 0).length,
    [joinedKeepers],
  )
  const spendKeepersCount = useMemo(
    () => joinedKeepers.filter((r) => r.spendUsd.kind === 'value' && r.spendUsd.data > 0).length,
    [joinedKeepers],
  )
  const normalizedKeeperQuery = keeperQuery.trim().toLowerCase()
  const keeperFilterActive = normalizedKeeperQuery !== '' || keeperFilter !== 'all'
  const filteredKeepers = useMemo(() => {
    return joinedKeepers.filter((r) => {
      if (keeperFilter === 'errors' && !(r.toolErrors.kind === 'value' && r.toolErrors.data > 0)) {
        return false
      }
      if (keeperFilter === 'spend' && !(r.spendUsd.kind === 'value' && r.spendUsd.data > 0)) {
        return false
      }
      if (normalizedKeeperQuery !== '' && !r.keeper.toLowerCase().includes(normalizedKeeperQuery)) {
        return false
      }
      return true
    })
  }, [joinedKeepers, keeperFilter, normalizedKeeperQuery])

  useEffect(() => {
    if (filteredKeepers.length === 0) {
      sortedKeepersRef.current = []
    }
    if (selectedKeeper !== null && !filteredKeepers.some((r) => r.keeper === selectedKeeper)) {
      setSelectedKeeper(null)
      pendingFocusKeeperRef.current = null
    }
  }, [filteredKeepers, selectedKeeper])

  useEffect(() => {
    if (selectedKeeper === null || pendingFocusKeeperRef.current !== selectedKeeper) return
    const focusSelected = () => {
      const rowEl = keeperTableWrapRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
      if (!rowEl) return false
      pendingFocusKeeperRef.current = null
      rowEl.scrollIntoView?.({ block: 'nearest' })
      rowEl.focus({ preventScroll: true })
      return true
    }
    if (focusSelected()) return
    const frameId = window.requestAnimationFrame(() => {
      if (pendingFocusKeeperRef.current !== selectedKeeper) return
      focusSelected()
    })
    return () => window.cancelAnimationFrame(frameId)
  }, [selectedKeeper])

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null || filteredKeepers.length === 0) return
      const activeRows = sortedKeepersRef.current.length === filteredKeepers.length
        ? sortedKeepersRef.current
        : filteredKeepers
      if (action === 'enter') {
        if (selectedKeeper === null) return
        if (!activeRows.some((r) => r.keeper === selectedKeeper)) return
        event.preventDefault()
        onNavigate(keeperPath(selectedKeeper, 'chat'))
        return
      }
      const currentIdx = selectedKeeper === null
        ? -1
        : activeRows.findIndex((r) => r.keeper === selectedKeeper)
      const nextIdx = currentIdx < 0
        ? 0
        : Math.max(0, Math.min(activeRows.length - 1, currentIdx + action))
      const nextKeeper = activeRows[nextIdx]?.keeper
      if (nextKeeper === undefined) return
      event.preventDefault()
      if (nextKeeper === selectedKeeper) {
        const rowEl = keeperTableWrapRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
        rowEl?.scrollIntoView?.({ block: 'nearest' })
        rowEl?.focus({ preventScroll: true })
        return
      }
      pendingFocusKeeperRef.current = nextKeeper
      setSelectedKeeper(nextKeeper)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [filteredKeepers, selectedKeeper, onNavigate])

  const keeperColumns = useMemo<readonly DataTableColumn<JoinedKeeperSpendRow>[]>(() => [
    {
      id: 'keeper',
      header: 'Keeper',
      width: '20.5rem',
      sortable: true,
      sortValue: (r) => r.keeper,
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} />`,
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
    <div ref=${rootRef} className="ov" data-testid="runtime-efficiency-tab">
      <header className="ov-head">
        <div>
          <h1>모델 비용과 효율</h1>
        </div>
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <${RefreshButton} onRefresh=${() => loadSnapshots('manual')} />
        </div>
      </header>

      ${canReadMember && toolSeriesObs.kind === 'value' && toolSeriesObs.refreshError && html`
        <div role="status" className="ap-error">
          도구 시계열 · ${RETAINED_VALUE_NOTE} · ${toolSeriesObs.refreshError.message}
        </div>
      `}
      ${stream?.error && html`
        <div className="ap-error" role="alert">실시간 모델 지표 오류: ${stream?.error}</div>
      `}

      <section className="ov-kpis" aria-label="효율성 핵심 지표">
        <div className="ov-kpi">
          <div className="ov-kpi-k">프롬프트 캐시 적중률 (대응 표본)</div>
          <div className="ov-kpi-v ok">${formatObserved(kpis.cacheHitObs, (v) => formatPercent(v))}</div>
          ${kpis.cacheCoverage.expectedSamples > 0 && html`<div className="ov-sub" data-testid="efficiency-cache-coverage">적중률 보고 ${kpis.cacheCoverage.reportedSamples}/${kpis.cacheCoverage.expectedSamples} 샘플</div>`}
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
          heading="h2"
          id="eff-panel-1-cache"
          title="1. 프롬프트 캐시 적중률 & 대시보드 캐시 (Cache Hit %)"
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
          heading="h2"
          id="eff-panel-2-velocity"
          title="2. 토큰 속도 vs 비용 (Velocity vs Spend)"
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
          heading="h2"
          id="eff-panel-3-cooldown"
          title="3. 429 / 쿼터 쿨다운 압력 (Cooldown Pressure)"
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
          heading="h2"
          id="eff-panel-4-tools-exact"
          title="4. 도구 오류율 & 호출량 (Tool Error Rate)"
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
        <${EfficiencyCacheStatsSection} onSummary=${handleCacheSummary} />
      `}

      <!-- Virtualized Keeper Spend & Prompt Cache Outcomes Table -->
      <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
        <div className="wka-h">
          <h2>Keeper별 24시간 비용과 월간 캐시 효율 (${joinedKeepers.length})</h2>
          <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
            구독 비용을 알 수 없으면 ‘미보고’로 표시합니다.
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
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <input
            type="search"
            className="ap-input"
            data-shortcut-search="true"
            aria-label="Keeper 비용·효율 검색"
            placeholder="Keeper 이름 검색…"
            value=${keeperQuery}
            style=${{ flex: '1 1 14rem', minWidth: 0 }}
            onChange=${(event: Event) => setKeeperQuery((event.currentTarget as HTMLInputElement).value)}
            onKeyDown=${(event: ReactKeyboardEvent<HTMLInputElement>) => {
              if (isDismissEscape(event) && keeperQuery !== '') {
                event.preventDefault()
                event.stopPropagation()
                setKeeperQuery('')
              }
            }}
          />
          <div role="group" aria-label="Keeper 비용·효율 필터" style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-pressed=${keeperFilter === 'all'}
              onClick=${() => setKeeperFilter('all')}
            >
              전체 (${joinedKeepers.length})
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-pressed=${keeperFilter === 'errors'}
              onClick=${() => setKeeperFilter('errors')}
            >
              도구 실패 있음 (${errorKeepersCount})
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-pressed=${keeperFilter === 'spend'}
              onClick=${() => setKeeperFilter('spend')}
            >
              비용 발생 (${spendKeepersCount})
            </button>
          </div>
          ${keeperFilterActive && html`
            <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
              ${filteredKeepers.length} / ${joinedKeepers.length}
            </span>
          `}
        </div>
        <div ref=${keeperTableWrapRef}>
          <${DataTable}
            data=${filteredKeepers}
            columns=${keeperColumns}
            getRowId=${(r: JoinedKeeperSpendRow) => r.keeper}
            selectedRowId=${selectedKeeper}
            onSortedRowsChange=${handleSortedKeepersChange}
            onRowClick=${(r: JoinedKeeperSpendRow) => onNavigate(keeperPath(r.keeper, 'chat'))}
            virtualizeThreshold=${30}
            maxHeight=${420}
            caption="Keeper 비용 및 프롬프트 캐시 효율"
            emptyLabel=${joinedKeepers.length > 0 && filteredKeepers.length === 0
              ? '필터 조건에 맞는 Keeper가 없습니다.'
              : costsObs.kind === 'loading'
                ? '불러오는 중…'
                : costsObs.kind === 'failed'
                  ? 'Keeper 비용을 읽지 못했습니다.'
                  : '기록된 Keeper 비용 데이터가 없습니다.'}
          />
        </div>
      </section>
    </div>
  `
}
