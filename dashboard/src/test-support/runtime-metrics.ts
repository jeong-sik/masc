/** A `RuntimeMetrics24hSnapshot` from the values a test cares about. */

import type {
  RuntimeCallMetricRow,
  RuntimeMetricBucket,
  RuntimeMetrics24hSnapshot,
} from '../api/runtime-metrics'

export type ReadyRuntimeMetrics = Extract<RuntimeMetrics24hSnapshot, { readonly state: 'ready' }>

type BucketFields = Partial<RuntimeMetricBucket> & Pick<RuntimeMetricBucket, 'ts_start'>
type RowFields = Omit<Partial<RuntimeCallMetricRow>, 'buckets'>
  & Pick<RuntimeCallMetricRow, 'runtime_id'>
  & { readonly buckets?: readonly BucketFields[] }
type ReadyFields = Omit<Partial<ReadyRuntimeMetrics>, 'state' | 'runtimes'>
  & { readonly runtimes?: readonly RowFields[] }

function bucket(fields: BucketFields): RuntimeMetricBucket {
  return {
    entry_count: 0,
    error_count: 0,
    input_tokens: null,
    output_tokens: null,
    cache_read_tokens: null,
    cached_input: null,
    ...fields,
  }
}

function row({ buckets = [], ...fields }: RowFields): RuntimeCallMetricRow {
  return {
    entry_count: 0,
    reading_count: 0,
    error_count: 0,
    total_input_tokens: null,
    total_output_tokens: null,
    cached_input: null,
    total_cost_usd: null,
    p50_latency_ms: null,
    p95_latency_ms: null,
    ...fields,
    buckets: buckets.map(bucket),
  }
}

export function readyRuntimeMetrics({ runtimes = [], ...fields }: ReadyFields = {}): ReadyRuntimeMetrics {
  return {
    state: 'ready',
    windowMinutes: 1440,
    bucketMinutes: 0,
    observedAt: 0,
    attributedEntries: 0,
    attributedReadings: 0,
    unattributedEntries: 0,
    ...fields,
    runtimes: runtimes.map(row),
  }
}
