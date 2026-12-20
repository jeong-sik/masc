import { graphql } from 'relay-runtime'
import type { RuntimeToolSeriesQuery, RuntimeToolSeriesQuery$data } from '../__generated__/RuntimeToolSeriesQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { type FetchReason, resourceCache } from '../core/resource-cache'
import type { TimeWindow } from '../core/time-window'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { matchesToolSeries, toolSeriesWindow, type ToolMetricsSeriesPayload, type ToolSeriesWindow } from '../lib/tool-series'
import { readToolSeriesStat } from './tool-series-stat'

const query = graphql`
  query RuntimeToolSeriesQuery($bucket: ToolSeriesWidth!, $sinceHours: Int!, $utcOffsetMin: Int!) {
    toolSeries(bucket: $bucket, sinceHours: $sinceHours, utcOffsetMin: $utcOffsetMin) {
      generatedAt
      windowSince
      total { ...ToolSeriesStat_stat }
      buckets { start callCount failureCount deferredCount }
    }
  }
`

function project(
  request: ToolSeriesWindow,
  data: RuntimeToolSeriesQuery$data['toolSeries'],
): Result<ToolMetricsSeriesPayload, ApiError> {
  const invalid = () => err({
    kind: 'decode' as const,
    status: 200,
    code: 'invalid_tool_series',
    message: '도구 시계열의 조회 기간, 집계 또는 구간별 호출 수가 맞지 않습니다.',
    retryable: false,
  })
  if (!data?.total || !Array.isArray(data.buckets)) return invalid()
  const total = readToolSeriesStat(data.total)
  if (!total) return invalid()
  const series: ToolMetricsSeriesPayload = {
    generated_at: data.generatedAt,
    window: {
      since: data.windowSince,
      until: data.generatedAt,
      bucket: request.bucket,
      bucket_seconds: request.bucketSeconds,
      utc_offset_min: request.utcOffsetMin,
    },
    tool: null,
    total,
    buckets: data.buckets.map(b => ({
      start: b?.start,
      call_count: b?.callCount,
      failure_count: b?.failureCount,
      deferred_count: b?.deferredCount,
    })),
  }
  return matchesToolSeries(request, series) ? ok(series) : invalid()
}

const observedAt = (sample: ToolMetricsSeriesPayload) => sample.generated_at

// Both tabs read the same snapshot. Only this cache retains the answer,
// joins outstanding reads and retires them on a session change.
export function runtimeToolSeries(win: TimeWindow, utcOffsetMin: number) {
  const request = toolSeriesWindow(win, utcOffsetMin)
  const { bucket, sinceHours } = request
  const key = `runtime:tool-series:${sinceHours}:${bucket}:${utcOffsetMin}`
  const streamPath = `/api/v1/tool-metrics/series/stream?since_hours=${sinceHours}&bucket=${bucket}&utc_offset_min=${utcOffsetMin}`
  function load(reason: FetchReason) {
    return resourceCache.fetch<ToolMetricsSeriesPayload>(key, async signal => {
      const res = await fetchRelaySnapshot<RuntimeToolSeriesQuery>(query, {
        bucket: bucket === 'hour' ? 'HOUR' : 'DAY', sinceHours, utcOffsetMin,
      }, { signal })
      return res.ok ? project(request, res.value.toolSeries) : res
    }, { topics: ['tool_metrics', 'tools', 'telemetry'], reason, observedAt, retainOnRetryableError: true })
  }
  return {
    key, streamPath, load,
    decodeFrame: (value: unknown) => matchesToolSeries(request, value) ? value : null,
    acceptFrame: (epoch: number, value: ToolMetricsSeriesPayload) =>
      resourceCache.acceptFrame(key, epoch, value, observedAt),
    get current() { return resourceCache.observe<ToolMetricsSeriesPayload>(key) },
  }
}
