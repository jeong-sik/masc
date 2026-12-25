/**
 * Tools > 호출: how often Keepers called tools in the chosen window, how many
 * calls failed, and which tools and reasons they failed with.
 *
 * On 24h the chart follows /api/v1/tool-metrics/series/stream. On 7d and 30d
 * it is the last read.
 */

import { html } from '../../lib/html'
import { useMemo } from 'react'
import type uPlot from 'uplot'
import { runtimeToolSeries } from '../../api/runtime-tool-series'
import {
  authSession,
  canAccessMemberWorkspace,
  observerSseInstanceId,
  RETAINED_VALUE_NOTE,
  sessionEpoch,
  type TimeWindow,
} from '../../core'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives'
import { ChartTotal } from './chart-total'
import { ToolQualityPanel, loadToolQuality } from './tool-quality'
import { formatCompactNumber, formatMs, localUtcOffsetMin, snapshotUnavailableReason } from './types'
import { useMetricStream } from './use-metric-stream'

const TOOL_SERIES_SPECS: readonly UPlotSeriesSpec[] = [
  { label: '호출', colorToken: '--info-fg', width: 2, fillAlpha: 0.14 },
  { label: '실패', colorToken: '--err-fg', width: 2, fillAlpha: 0.1 },
]

const WINDOW_LABEL: Record<TimeWindow, string> = {
  '24h': '최근 24시간',
  '7d': '최근 7일',
  '30d': '최근 30일',
}

export function loadToolCalls(win: TimeWindow, reason: 'mount' | 'sse') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
  return Promise.all([
    runtimeToolSeries(win, localUtcOffsetMin()).load(reason),
    loadToolQuality(win, reason),
  ])
}

export function ToolCallsPanel({ win }: { readonly win: TimeWindow }) {
  const epoch = sessionEpoch.value
  const instance = observerSseInstanceId.value
  const offset = localUtcOffsetMin()
  const series = useMemo(() => runtimeToolSeries(win, offset), [win, offset])
  const seriesObs = series.current.value
  const stream = useMetricStream({
    view: 'runtime-tools',
    instance: win === '24h' ? instance : null,
    epoch,
    path: series.streamPath,
    decode: series.decodeFrame,
    cacheKey: series.key,
    observedAt: series.observedAt,
  })

  const reading = seriesObs.kind === 'value' ? seriesObs.data : null
  const refreshError = seriesObs.kind === 'value' ? seriesObs.refreshError : undefined
  const live = !refreshError && !!stream?.live && stream.value === reading
  const unavailable = reading ? null : snapshotUnavailableReason(seriesObs)

  // Hours without a call draw a flat line at zero, so an empty window says so instead.
  const called = reading?.total && reading.total.call_count > 0 ? reading.total : null

  const chartData = useMemo<uPlot.AlignedData>(() => {
    if (!reading || !called) return [[], [], []]
    return [
      reading.buckets.map((b) => b.start),
      reading.buckets.map((b) => b.call_count),
      reading.buckets.map((b) => b.failure_count),
    ]
  }, [reading, called])

  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }} data-testid="tool-calls-panel">
      ${refreshError && html`
        <div role="status" className="ap-error">시간별 호출 · ${RETAINED_VALUE_NOTE} · ${refreshError.message}</div>
      `}
      ${stream?.error && html`
        <div role="alert" className="ap-error">실시간 갱신이 끊겼습니다: ${stream.error}</div>
      `}
      <${UPlotChart}
        heading="h2"
        id="runtime-tools-series"
        title="시간별 호출과 실패"
        subtitle=${html`
          <span style=${{ display: 'inline-flex', alignItems: 'baseline', justifyContent: 'flex-end', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <${ChartTotal}
              value=${called ? `${formatCompactNumber(called.call_count)}회` : null}
              period=${WINDOW_LABEL[win]}
              note=${called ? `실패 ${formatCompactNumber(called.failure_count)} · p95 ${called.p95_ms !== null ? formatMs(called.p95_ms) : '미보고'}` : null}
            />
            <span
              className="mono"
              data-testid="tools-stream-badge"
              data-live=${live ? 'true' : 'false'}
              style=${{ fontSize: 'var(--fs-11)', color: live ? 'var(--ok-fg)' : 'var(--fg-3)' }}
            >${live ? '● 실시간' : reading ? '○ 마지막으로 읽은 값' : ''}</span>
          </span>
        `}
        data=${chartData}
        series=${TOOL_SERIES_SPECS}
        height=${185}
        syncCrosshair=${true}
        emptyLabel=${unavailable ? `시간별 호출을 읽지 못했습니다: ${unavailable}`
          : seriesObs.kind === 'loading' ? '시간별 호출을 불러오는 중…'
          : '이 기간에 도구 호출이 없습니다.'}
      />
      <${ToolQualityPanel} win=${win} chartHasCalls=${called !== null} />
    </div>
  `
}
