/**
 * Usage: what the models cost, how many requests they answered, how much of
 * each prompt came from the cache, and which model and Keeper used the tokens.
 * One turn can send several requests. Tool failures are on Tools > 호출 and
 * account limits on 한도.
 *
 * On 24h the charts follow /api/v1/models/metrics/stream; on 7d they are the
 * last read. The tokens by hour and model (`Query.runtimeMetrics`, an Admin
 * read) and the Keeper table (usage-keepers.ts) are always the last 24 hours.
 */

import { html } from '../../lib/html'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { useEffect, useMemo, useRef } from 'react'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { graphql } from 'relay-runtime'
import type {
  UsageTabModelsMetricsQuery,
  UsageTabModelsMetricsQuery$data,
} from '../../__generated__/UsageTabModelsMetricsQuery.graphql'
import { useMetricStream } from './use-metric-stream'
import type uPlot from 'uplot'
import { fetchRelayQuery } from '../../core/relay-environment'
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
  observerSseInstanceId,
  offeredWindow,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
  type Observed,
  type TimeWindow,
} from '../../core'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives'
import {
  decodeModelsMetricsPayload,
  formatCompactNumber,
  formatPercent,
  formatUsd,
  snapshotUnavailableReason,
  type ModelsMetricsPayload,
  type WorkspaceViewProps,
} from './types'
import {
  aggregateModelBuckets,
  cacheBucketCoverageLabel,
  matchesModelWindow,
  pairedCacheCoverage,
  reportedCost,
  wholeWindow,
  type UsageChartPoint,
} from './usage-model'
import type { RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { callWords } from './call-words'
import { callNames, loadCallNames } from './model-names'
import { canReadOperatorAccounts, loadRuntimeMetrics, readRuntimeMetrics } from './operator-accounts-read'
import type { OverviewRead } from './quotas-overview-parts'
import { TokensSection } from './quotas-tokens'
import { PeriodSwitch } from '../../components/common/period-switch'
import { ReadAgain } from '../../components/common/read-state'
import { ChartTotal } from './chart-total'
import { UsageKeepers, loadKeeperCosts, readKeeperCosts } from './usage-keepers'
import { decodeFailed } from '../../core/transport'
import './usage-tab.css'

const usageTabModelsMetricsQuery = graphql`
  query UsageTabModelsMetricsQuery($windowMinutes: Int!, $bucketMinutes: Int) {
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
  data: UsageTabModelsMetricsQuery$data['modelsMetrics'] | null | undefined,
  expected: ReturnType<typeof windowToModelsParams>,
): Result<ModelsMetricsPayload, ApiError> {
  if (!data || !Array.isArray(data.models)
    || data.models.some(m => !m || !Array.isArray(m.buckets) || m.buckets.includes(null))) {
    return err(decodeFailed('Query.modelsMetrics: "models" 는 배열이어야 합니다.', 'invalid_models_metrics'))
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
      buckets: m.buckets.map((b: UsageTabModelsMetricsQuery$data['modelsMetrics']['models'][number]['buckets'][number]) => ({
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
  return err(decodeFailed('요청한 기간과 모델별 구간 집계가 맞지 않습니다.', 'invalid_models_metrics'))
}

function decodeLiveModels(raw: unknown): ModelsMetricsPayload | null {
  const data = decodeModelsMetricsPayload(raw)
  return matchesModelWindow(data, windowToModelsParams('24h')) ? data : null
}

/** The server answers seven days at most (`modelsMetrics`). */
const PERIODS = ['24h', '7d'] as const satisfies readonly TimeWindow[]

function windowToModelsParams(win: typeof PERIODS[number]): { windowMinutes: number; bucketMinutes: number } {
  switch (win) {
    case '24h': return { windowMinutes: 1440, bucketMinutes: 60 }
    case '7d': return { windowMinutes: 10_080, bucketMinutes: 360 }
  }
}

const CACHE_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '적중률', colorToken: '--ok-fg', width: 2, unit: '%' },
]

const SPEND_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '비용', colorToken: '--brass-1', width: 2, fillAlpha: 0.12 },
]

const REQUEST_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '모델 요청', colorToken: '--info-fg', width: 2, fillAlpha: 0.12 },
]

const usdText = (_series: number, raw: number | null): string => raw === null ? '모름' : formatUsd(raw)

function tokensRead(obs: Observed<RuntimeMetrics24hSnapshot>): OverviewRead<RuntimeMetrics24hSnapshot> {
  switch (obs.kind) {
    case 'value':
      return { kind: 'ready', data: obs.data }
    case 'loading':
      return { kind: 'loading' }
    case 'failed':
      return { kind: 'failed', message: `모델별 토큰을 읽지 못했습니다: ${obs.error.message}` }
    case 'absent':
    case 'unreported':
      return { kind: 'unread', text: formatObserved(obs) }
  }
}

function UsageTokens() {
  const names = callNames.value
  const formatRuntimeName = useMemo(() => (runtimeId: string) => callWords(names, runtimeId), [names])
  return html`
    <div className="qo">
      <${TokensSection} metrics=${tokensRead(readRuntimeMetrics())} formatRuntimeName=${formatRuntimeName} />
    </div>
  `
}

export function UsageTab(props: WorkspaceViewProps) {
  const win = offeredWindow(timeWindow.value, PERIODS)
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const params = windowToModelsParams(win)

  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  const debounceTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const modelsKey = `runtime:models-metrics:${win}`
  const modelsObs = resourceCache.observe<ModelsMetricsPayload>(modelsKey).value

  const loadSnapshots = (reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()

    const startEpoch = epoch
    return Promise.all([
      resourceCache.fetch<ModelsMetricsPayload>(
        modelsKey,
        async (signal) => {
          const res = await fetchRelayQuery<UsageTabModelsMetricsQuery>(
            usageTabModelsMetricsQuery,
            { windowMinutes: params.windowMinutes, bucketMinutes: params.bucketMinutes },
            { signal },
          )
          if (!res.ok) return res
          return mapModelsMetricsData(res.value.modelsMetrics, params)
        },
        { ttlMs: 20_000, topics: ['model_metrics', 'telemetry'], reason },
      ),
      loadKeeperCosts(reason),
      // These two send nothing for a session that is not Admin.
      loadRuntimeMetrics(reason),
      loadCallNames(reason),
    ]).then(() => {
      if (isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  // Initial + window-change snapshots
  useEffect(() => {
    void loadSnapshots('mount')
  }, [win, epoch, session.kind, canReadMember])

  const stream = useMetricStream({
    view: 'runtime-usage',
    instance: win === '24h' ? sseInstanceId : null,
    epoch,
    path: `/api/v1/models/metrics/stream?window=${params.windowMinutes}&bucket_min=${params.bucketMinutes}`,
    decode: decodeLiveModels,
    cacheKey: modelsKey,
  })

  // Changes the metric stream does not carry: the Keepers' costs and the tokens by model.
  useEffect(() => {
    const watchedTopics = new Set([
      'model_metrics',
      'runtime_metrics',
      'telemetry',
      'runtime_resolved',
      'keeper_turn_complete',
      'keeper_turns',
      'dataset_invalidation',
    ])
    const unsub = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watchedTopics.has(topic))) {
        if (debounceTimerRef.current !== null) clearTimeout(debounceTimerRef.current)
        debounceTimerRef.current = setTimeout(() => void loadSnapshots('sse'), 600)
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

  const costsObs = readKeeperCosts()
  const metricsObs = readRuntimeMetrics()
  const effectiveModels = canReadMember && modelsObs.kind === 'value' ? modelsObs.data : null
  const live = !!stream?.live && stream.value === effectiveModels
  const snapshotError = canReadMember && !effectiveModels ? snapshotUnavailableReason(modelsObs) : null

  const buckets = useMemo(() => aggregateModelBuckets(effectiveModels), [effectiveModels])
  const cost = useMemo(() => reportedCost(buckets), [buckets])
  const cacheHitPct = useMemo(() => pairedCacheCoverage(effectiveModels?.models ?? []).hitPct, [effectiveModels])
  const cacheBucketCoverage = useMemo(() => cacheBucketCoverageLabel(buckets), [buckets])

  const cacheReported = buckets.some((b) => b.cacheHitPct !== null)

  const readAtSec = modelsObs.kind === 'value' ? modelsObs.updatedAt / 1000 : null
  const charts = useMemo(() => {
    const hours = readAtSec === null ? [] : wholeWindow(buckets, windowToModelsParams(win), readAtSec)
    const at = hours.map((b) => b.ts)
    const drawn = (value: (b: UsageChartPoint) => number | null): uPlot.AlignedData => [at, hours.map(value)]
    return { cost: drawn((b) => b.costUsd), requests: drawn((b) => b.entries), cache: drawn((b) => b.cacheHitPct) }
  }, [buckets, win, readAtSec])
  const nothing = effectiveModels !== null && buckets.length === 0

  return html`
    <div ref=${rootRef} className="ov" data-testid="runtime-usage-tab">
      <header className="ov-head">
        <h1>${resolveCopy(NAV_L2_SEGMENT_COPY.usage)}</h1>
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          ${buckets.length > 0 && win === '24h' && html`
            <span
              className="mono"
              data-testid="usage-stream-badge"
              data-live=${live ? 'true' : 'false'}
              style=${{ fontSize: 'var(--fs-11)', color: live ? 'var(--ok-fg)' : 'var(--fg-3)' }}
            >${live ? '● 실시간' : '○ 마지막으로 읽은 값'}</span>
          `}
          <${ReadAgain} reads=${[modelsObs, costsObs, metricsObs]} onReread=${() => loadSnapshots('manual')} />
        </div>
      </header>

      ${stream?.error && html`
        <div className="ap-error" role="alert">실시간 갱신이 끊겼습니다: ${stream.error}</div>
      `}

      <div className="wka-h" style=${{ margin: 0 }}>
        <h2>추이</h2>
        <${PeriodSwitch} choices=${PERIODS} of="추이" />
      </div>
      ${snapshotError !== null ? html`<div className="ap-error" role="alert">추이를 읽지 못했습니다: ${snapshotError}</div>`
      : !effectiveModels ? html`<div className="wka-card dtable-absent us-reading">불러오는 중…</div>`
      : nothing ? html`<div className="wka-card dtable-absent">이 기간에 모델을 부르지 않았습니다.</div>`
      : html`
        <section className="us-charts" aria-label="추이">
          ${cost.usd !== null && html`
            <${UPlotChart}
              heading="h3"
              id="usage-spend-chart"
              title="비용"
              subtitle=${html`<${ChartTotal}
                value=${formatUsd(cost.usd)}
                note=${cost.shortBuckets > 0 ? '비용을 모르는 요청이 있어 실제는 더 많을 수 있음' : null}
              />`}
              data=${charts.cost}
              series=${SPEND_SERIES}
              valueFormatter=${usdText}
              height=${190}
              syncCrosshair=${true}
            />
          `}

          <${UPlotChart}
            heading="h3"
            id="usage-requests-chart"
            title="모델 요청"
            subtitle=${html`<${ChartTotal} value=${formatCompactNumber(effectiveModels.total_entries)} />`}
            data=${charts.requests}
            series=${REQUEST_SERIES}
            height=${190}
            syncCrosshair=${true}
          />

          ${cacheReported && html`
            <${UPlotChart}
              heading="h3"
              id="usage-cache-chart"
              title="프롬프트 캐시 적중률"
              subtitle=${html`<${ChartTotal}
                value=${cacheHitPct !== null ? formatPercent(cacheHitPct) : null}
                note=${cacheBucketCoverage}
              />`}
              data=${charts.cache}
              series=${CACHE_SERIES}
              height=${190}
              syncCrosshair=${true}
            />
          `}
        </section>
      `}
      ${buckets.length > 0 && cost.usd === null && html`
        <p className="us-unreported">비용을 모르는 요청이 있어 합계를 낼 수 없습니다. 구독 계정은 비용을 알려 주지 않습니다.</p>
      `}
      ${buckets.length > 0 && !cacheReported && html`<p className="us-unreported">캐시 적중을 알려 준 모델이 없습니다.</p>`}

      ${!nothing && canReadOperatorAccounts(session) && html`<${UsageTokens} />`}
      <${UsageKeepers} costs=${costsObs} amountAbove=${cost.usd !== null} onNavigate=${props.onNavigate} />
    </div>
  `
}
