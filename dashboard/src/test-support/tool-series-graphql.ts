import { SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../lib/format-time.ts'

type Variables = Record<string, unknown> | null | undefined

export function modelWindow(variables: Variables) {
  const { windowMinutes, bucketMinutes } = variables ?? {}
  if (typeof windowMinutes !== 'number' || typeof bucketMinutes !== 'number') {
    throw new Error('Expected the requested model window and bucket in minutes')
  }
  return { windowMinutes, bucketMinutes }
}

export function toolSeriesGqlBody(variables: Variables, calls = 0, failures = 0, deferred = 0, shiftSeconds = 0, until?: number) {
  const { sinceHours, bucket, utcOffsetMin } = variables ?? {}
  if (typeof sinceHours !== 'number' || typeof utcOffsetMin !== 'number' || (bucket !== 'HOUR' && bucket !== 'DAY')) {
    throw new Error('Expected the requested tool series window, offset and bucket')
  }
  const width = bucket === 'HOUR' ? SECONDS_PER_HOUR : SECONDS_PER_DAY
  const offset = utcOffsetMin * SECONDS_PER_MINUTE
  const span = sinceHours * SECONDS_PER_HOUR
  const generatedAt = until ?? (Date.UTC(2026, 11, 1) / 1000 - offset + shiftSeconds + span)
  const windowSince = generatedAt - span
  const origin = Math.floor((windowSince + offset) / width) * width - offset
  const counts = { callCount: calls, failureCount: failures, deferredCount: deferred }
  const buckets = []
  for (let start = origin; start < generatedAt; start += width) {
    buckets.push(start === origin
      ? { start, ...counts }
      : { start, callCount: 0, failureCount: 0, deferredCount: 0 })
  }
  const duration = calls ? 100 : null
  return { data: { toolSeries: {
    generatedAt,
    windowSince,
    total: {
      ...counts,
      failureClasses: {
        dependencyUnavailable: 0, policyRejection: 0, runtimeFailure: failures,
        workflowRejection: 0, operatorCancelled: 0,
      },
      failureUnclassifiedCount: 0, totalMs: calls * 100,
      p50Ms: duration, p95Ms: duration, maxMs: duration,
    },
    buckets,
  } } }
}

export function toolSeriesStreamBody(offset: number, calls: number, shiftSeconds: number, failures = 0, until?: number) {
  const variables = { sinceHours: 24, bucket: 'HOUR', utcOffsetMin: offset }
  const { generatedAt, windowSince, buckets, total } = toolSeriesGqlBody(variables, calls, failures, 0, shiftSeconds, until).data.toolSeries
  return {
    generated_at: generatedAt,
    tool: null,
    window: {
      since: windowSince, until: generatedAt, bucket: 'hour', bucket_seconds: SECONDS_PER_HOUR,
      utc_offset_min: offset,
    },
    total: {
      call_count: calls, failure_count: failures, deferred_count: 0, failure_unclassified_count: 0,
      failure_classes: {
        dependency_unavailable: 0, policy_rejection: 0, runtime_failure: failures,
        workflow_rejection: 0, operator_cancelled: 0,
      },
      total_ms: total.totalMs, p50_ms: total.p50Ms, p95_ms: total.p95Ms, max_ms: total.maxMs,
    },
    buckets: buckets.map(b => ({
      start: b.start, call_count: b.callCount, failure_count: b.failureCount,
      deferred_count: b.deferredCount,
    })),
  }
}
