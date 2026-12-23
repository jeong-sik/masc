/**
 * Usage > 비용 · 캐시: what the models cost and how much of each prompt came
 * from the cache, per hour and per Keeper. Tool failures are on Tools > 호출
 * and account limits on 한도 · 실행.
 *
 * On 24h the charts follow /api/v1/models/metrics/stream; on 7d and 30d they
 * are the last read. The per-Keeper table joins Query.keeperCosts (24 hours)
 * with Query.keeperEfficiency (this month). The last section is this server's
 * own response cache, not a prompt cache.
 */

import { html } from '../../lib/html'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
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
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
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
import { useMetricStream } from './use-metric-stream'
import type uPlot from 'uplot'
import { fetchRelayQuery } from '../../core/relay-environment'
import { useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { decodeCachedInput } from '../../lib/cached-input'
import { err, ok, type Result } from '../../lib/result'
import type { ApiError } from '../../core/transport'
import {
  authSession,
  canAccessMemberWorkspace,
  extractObserverTopics,
  formatObserved,
  isEpochCurrent,
  markViewSynced,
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
  type Observed,
  type TimeWindow,
} from '../../core'
import { DataTable, RefreshButton, UPlotChart, type DataTableColumn, type UPlotSeriesSpec } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import {
  decodeModelsMetricsPayload,
  formatCompactNumber,
  formatMs,
  formatPercent,
  formatUsd,
  snapshotUnavailableReason,
  toObservedNumber,
  type KeeperCostsPayload,
  type KeeperEfficiencyPayload,
  type ModelsMetricsPayload,
  type WorkspaceViewProps,
} from './types'
import { aggregateModelBuckets, cacheBucketCoverageLabel, matchesModelWindow, pairedCacheCoverage, reportedCost } from './efficiency-model'
import { keeperPath } from '../../routes/paths'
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

type KeeperQuickFilter = 'all' | 'spend'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  const action = sharedListNavDelta(event)
  return action === 'home' || action === 'end' ? null : action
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

  return html`
    <section className="wka-card" data-testid="efficiency-cache-stats" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <span className="mono tnum" data-testid="efficiency-cache-stats-summary" style=${{ fontSize: 'var(--fs-12)' }}>
          적중 ${(stats.hitRatio * 100).toFixed(1)}% · 항목 ${stats.entries}/${stats.maxEntries}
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

function EfficiencyCacheStatsSection() {
  const opening = useStoreRead(cacheStatsRead)
  const readAgain = () => {
    void cacheStatsRead.refresh('manual')
  }
  const frame = (children: ReactNode) => html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
      <div className="wka-h"><h2>대시보드 응답 캐시</h2></div>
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
              fallback=${failure}
            >
              <${Suspense} fallback=${html`<${EfficiencyCacheStatsLoadingFallback} />`}>
                <${EfficiencyTabCacheStatsReader}
                  queryRef=${opening.queryRef}
                  refreshError=${opening.refreshError}
                  refreshing=${opening.refreshing}
                  onRefresh=${readAgain}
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
      keepers {
        keeper
        turns
        cacheHitPct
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
  if (!data || !Array.isArray(data.keepers)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_efficiency',
      message: 'Query.keeperEfficiency: "keepers" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    keepers: data.keepers.map((k) => ({
      keeper: k.keeper,
      turns: k.turns,
      cache_hit_pct: k.cacheHitPct ?? null,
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
        recordsRead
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
      records_read: k.recordsRead,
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

const SPEND_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '보고된 비용 (¢)', colorToken: '--brass-1', width: 2, fillAlpha: 0.12, unit: '¢' },
  { label: '요청 수', colorToken: '--info-fg', width: 2 },
]

const COST_RECORDS_UNREAD: ApiError = {
  kind: 'server',
  status: 200,
  code: 'keeper_cost_records_unread',
  message: '이 Keeper 의 턴 기록을 읽지 못했습니다. 이유는 서버 로그에 있습니다.',
  retryable: true,
}

interface JoinedKeeperSpendRow {
  readonly keeper: string
  /** The 24h sums leave out records that could not be read. */
  readonly partlyRead: boolean
  readonly turns: Observed<number>
  readonly totalTokens: Observed<number>
  readonly cacheHitPct: Observed<number>
  readonly spendUsd: Observed<number>
  readonly p95LatencyMs: Observed<number>
}

export function EfficiencyTab(props: WorkspaceViewProps) {
  const { onNavigate } = props
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const params = windowToModelsParams(win)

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

  const debounceTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const modelsKey = `runtime:models-metrics:${win}`
  const costsKey = 'runtime:keeper-costs:24h'
  const effKey = 'runtime:keeper-efficiency'

  const modelsObs = resourceCache.observe<ModelsMetricsPayload>(modelsKey).value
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
    return Promise.all(jobs).then(() => {
      if (isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  // Initial + window-change snapshots
  useEffect(() => {
    void loadSnapshots('mount')
  }, [win, epoch, session.kind, canReadMember])

  const stream = useMetricStream({
    view: 'runtime-efficiency',
    instance: win === '24h' ? sseInstanceId : null,
    epoch,
    path: `/api/v1/models/metrics/stream?window=${params.windowMinutes}&bucket_min=${params.bucketMinutes}`,
    decode: decodeLiveModels,
    cacheKey: modelsKey,
  })

  // Changes the metric stream does not carry: costs, efficiency and the response cache.
  useEffect(() => {
    const watchedTopics = new Set([
      'cache_stats',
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
  }, [win, epoch, session.kind, canReadMember])

  const effectiveModels = canReadMember && modelsObs.kind === 'value' ? modelsObs.data : null
  const live = !!stream?.live && stream.value === effectiveModels
  const snapshotError = canReadMember && !effectiveModels ? snapshotUnavailableReason(modelsObs) : null
  const modelsWindowLabel = win === '30d' ? '최근 7일' : win
  const seriesSource = !canReadMember ? '○ 구성원만 볼 수 있음'
    : live ? '● 실시간'
    : snapshotError ? '○ 읽지 못함'
    : modelsObs.kind === 'loading' && !effectiveModels ? '◐ 불러오는 중'
    : `○ 마지막으로 읽은 값 (${modelsWindowLabel})`

  const buckets = useMemo(() => aggregateModelBuckets(effectiveModels), [effectiveModels])
  const cacheBucketCoverage = useMemo(() => cacheBucketCoverageLabel(buckets), [buckets])

  const cacheChartData = useMemo<uPlot.AlignedData>(() => {
    if (buckets.length === 0) return [[], []]
    return [
      buckets.map((b) => b.ts),
      buckets.map((b) => b.cacheHitPct),
    ]
  }, [buckets])

  const spendChartData = useMemo<uPlot.AlignedData>(() => {
    if (buckets.length === 0) return [[], [], []]
    return [
      buckets.map((b) => b.ts),
      buckets.map((b) => b.costUsd === null ? null : Number((b.costUsd * 100).toFixed(2))),
      buckets.map((b) => b.entries),
    ]
  }, [buckets])

  // KPI calculations (honest Observed<T>)
  const kpis = useMemo(() => {
    const cacheCoverage = pairedCacheCoverage(effectiveModels?.models ?? [])
    const cost = reportedCost(buckets)
    const cacheHitObs: Observed<number> = cacheCoverage.hitPct !== null
      ? observedValue(cacheCoverage.hitPct)
      : !effectiveModels && modelsObs.kind === 'failed'
        ? observedFailed(modelsObs.error)
        : !effectiveModels && modelsObs.kind === 'loading'
          ? observedLoading()
          : observedUnreported()
    const spendObs: Observed<number> = cost.usd !== null
      ? observedValue(cost.usd)
      : !effectiveModels && modelsObs.kind === 'failed'
        ? observedFailed(modelsObs.error)
        : !effectiveModels && modelsObs.kind === 'loading'
          ? observedLoading()
          : observedUnreported()

    return { cacheHitObs, spendObs, cacheCoverage, shortBuckets: cost.shortBuckets }
  }, [effectiveModels, modelsObs, buckets])

  const joinedKeepers = useMemo<readonly JoinedKeeperSpendRow[]>(() => {
    const map = new Map<string, JoinedKeeperSpendRow>()
    const effByName = new Map<string, KeeperEfficiencyPayload['keepers'][number]>()
    if (effObs.kind === 'value') {
      for (const row of effObs.data.keepers ?? []) effByName.set(row.keeper, row)
    }

    const cacheHitPct = (
      eff: KeeperEfficiencyPayload['keepers'][number] | undefined,
    ): Observed<number> => eff === undefined || eff.cache_hit_pct === null
      ? observedUnreported()
      : observedValue(eff.cache_hit_pct)

    if (costsObs.kind === 'value') {
      for (const c of costsObs.data.keepers ?? []) {
        const eff = effByName.get(c.keeper_name)
        const recordsUnread = c.records_read === 'FAILED' ? observedFailed<number>(COST_RECORDS_UNREAD) : null
        map.set(c.keeper_name, {
          keeper: c.keeper_name,
          partlyRead: c.records_read === 'PARTIAL',
          turns: eff ? observedValue(eff.turns) : observedUnreported(),
          totalTokens: recordsUnread ?? (c.tokens_reported_samples > 0 && c.total_tokens !== null
            ? observedValue(c.total_tokens)
            : observedUnreported()),
          cacheHitPct: cacheHitPct(eff),
          spendUsd: recordsUnread ?? (c.cost_reported_samples > 0 && c.total_cost_usd !== null
            ? observedValue(c.total_cost_usd)
            : observedUnreported()),
          p95LatencyMs: recordsUnread ?? toObservedNumber(c.p95_latency_ms, true),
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
          partlyRead: false,
          turns: observedValue(eff.turns),
          totalTokens: observedUnreported(),
          cacheHitPct: cacheHitPct(eff),
          spendUsd: observedUnreported(),
          p95LatencyMs: observedUnreported(),
        })
      }
    }

    return [...map.values()]
  }, [costsObs, effObs])

  const spendKeepersCount = useMemo(
    () => joinedKeepers.filter((r) => r.spendUsd.kind === 'value' && r.spendUsd.data > 0).length,
    [joinedKeepers],
  )
  const normalizedKeeperQuery = keeperQuery.trim().toLowerCase()
  const keeperFilterActive = normalizedKeeperQuery !== '' || keeperFilter !== 'all'
  const filteredKeepers = useMemo(() => {
    return joinedKeepers.filter((r) => {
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
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} />${r.partlyRead
        && html` <span className="ap-muted">일부 기록 못 읽음</span>`}`,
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
      id: 'tokens',
      header: '토큰 (24h)',
      width: '6rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.totalTokens,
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
      id: 'turns',
      header: '월간 턴',
      width: '4.5rem',
      numeric: true,
      sortable: true,
      observed: (r) => r.turns,
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
  ], [])

  return html`
    <div ref=${rootRef} className="ov" data-testid="runtime-efficiency-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_L2_SEGMENT_COPY.efficiency)}</h1>
        </div>
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <${RefreshButton} onRefresh=${() => loadSnapshots('manual')} />
        </div>
      </header>

      ${stream?.error && html`
        <div className="ap-error" role="alert">실시간 모델 지표 오류: ${stream?.error}</div>
      `}

      <section className="ov-kpis" aria-label="비용과 캐시 합계">
        <div className="ov-kpi">
          <div className="ov-kpi-k">보고된 비용 (${modelsWindowLabel})</div>
          <div className="ov-kpi-v volt">${formatObserved(kpis.spendObs, (v) => formatUsd(v))}</div>
          ${kpis.shortBuckets > 0 && html`<div className="ov-sub" data-testid="efficiency-cost-short">일부 모델의 비용이 빠진 구간 ${kpis.shortBuckets}/${buckets.length}</div>`}
        </div>
        <div className="ov-kpi">
          <div className="ov-kpi-k">프롬프트 캐시 적중률 (${modelsWindowLabel})</div>
          <div className="ov-kpi-v ok">${formatObserved(kpis.cacheHitObs, (v) => formatPercent(v))}</div>
          ${kpis.cacheCoverage.expectedSamples > 0 && html`<div className="ov-sub" data-testid="efficiency-cache-coverage">적중률을 보고한 샘플 ${kpis.cacheCoverage.reportedSamples}/${kpis.cacheCoverage.expectedSamples}</div>`}
        </div>
      </section>

      <section className="uplot-grid-2x2" aria-label="시간별 비용과 캐시">
        <${UPlotChart}
          heading="h2"
          id="efficiency-spend-chart"
          title="비용과 요청 수"
          subtitle=${html`<span
            className="mono"
            data-testid="efficiency-stream-badge"
            style=${{ fontSize: 'var(--fs-11)', color: live ? 'var(--ok-fg)' : 'var(--fg-3)' }}
          >${seriesSource}</span>`}
          data=${spendChartData}
          series=${SPEND_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${snapshotError ? `모델 지표 조회 실패: ${snapshotError}`
            : modelsObs.kind === 'loading' ? '모델 지표 불러오는 중…'
            : '비용 기록이 없습니다.'}
        />

        <${UPlotChart}
          heading="h2"
          id="efficiency-cache-chart"
          title="프롬프트 캐시 적중률"
          subtitle=${html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${cacheBucketCoverage}</span>`}
          data=${cacheChartData}
          series=${CACHE_SERIES}
          height=${190}
          syncCrosshair=${true}
          emptyLabel=${snapshotError ? `모델 지표 조회 실패: ${snapshotError}`
            : modelsObs.kind === 'loading' ? '모델 지표 불러오는 중…'
            : '캐시 기록이 없습니다.'}
        />
      </section>

      <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
        <div className="wka-h">
          <h2>Keeper별 비용</h2>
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

      ${canReadMember && html`<${EfficiencyCacheStatsSection} />`}
    </div>
  `
}
