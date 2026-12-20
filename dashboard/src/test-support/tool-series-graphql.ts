import { SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../lib/format-time'

export function toolSeriesGqlBody(url: string | URL, calls = 0, failures = 0, deferred = 0) {
  const raw = new URL(url, 'http://localhost').searchParams.get('variables')
  if (!raw) throw new Error('Missing toolSeries variables')
  const { sinceHours, bucket, utcOffsetMin } = JSON.parse(raw)
  const width = bucket === 'HOUR' ? SECONDS_PER_HOUR : SECONDS_PER_DAY
  const windowSince = Date.UTC(2026, 11, 1) / 1000 - utcOffsetMin * SECONDS_PER_MINUTE
  const generatedAt = windowSince + sinceHours * SECONDS_PER_HOUR
  const counts = { callCount: calls, failureCount: failures, deferredCount: deferred }
  const buckets = []
  for (let start = windowSince; start < generatedAt; start += width) {
    buckets.push(start === windowSince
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
