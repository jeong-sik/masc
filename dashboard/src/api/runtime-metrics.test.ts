import { describe, expect, it } from 'vitest'
import { decodeRuntimeMetrics } from './runtime-metrics'

const NOW = 1_700_000_000

describe('decodeRuntimeMetrics', () => {
  it('reads a day with its hours and the calls that reported cache reads', () => {
    const res = decodeRuntimeMetrics({
      __typename: 'RuntimeMetricsReady',
      observedAt: NOW,
      windowMinutes: 1440,
      bucketMinutes: 60,
      attributedEntries: 10,
      attributedReadings: 9,
      unattributedEntries: 1,
      runtimes: [
        {
          runtimeId: 'openai.gpt-5',
          entryCount: 10,
          readingCount: 9,
          errorCount: 1,
          totalInputTokens: 10_000,
          totalOutputTokens: 2_500,
          cachedInput: { inputTokens: 8_000, cacheReadTokens: 4_000, sampleCount: 6 },
          p50LatencyMs: 750,
          p95LatencyMs: 1400,
          buckets: [
            {
              tsStart: NOW - 3600,
              entryCount: 4,
              errorCount: 0,
              totalCostUsd: 2.34,
              inputTokens: 4_000,
              outputTokens: 1_000,
              cacheReadTokens: 2_000,
              cachedInput: { inputTokens: 4_000, cacheReadTokens: 2_000, sampleCount: 3 },
            },
          ],
        },
      ],
    })
    expect(res.ok).toBe(true)
    if (res.ok && res.value.state === 'ready') {
      expect(res.value.windowMinutes).toBe(1440)
      expect(res.value.bucketMinutes).toBe(60)
      expect(res.value.attributedReadings).toBe(9)
      expect(res.value.runtimes).toHaveLength(1)
      expect(res.value.runtimes[0]).toEqual({
        runtime_id: 'openai.gpt-5',
        entry_count: 10,
        reading_count: 9,
        error_count: 1,
        total_input_tokens: 10_000,
        total_output_tokens: 2_500,
        cached_input: { input_tokens: 8_000, cache_read_tokens: 4_000, sample_count: 6 },
        p50_latency_ms: 750,
        p95_latency_ms: 1400,
        buckets: [{
          ts_start: NOW - 3600,
          entry_count: 4,
          error_count: 0,
          total_cost_usd: 2.34,
          input_tokens: 4_000,
          output_tokens: 1_000,
          cache_read_tokens: 2_000,
          cached_input: { input_tokens: 4_000, cache_read_tokens: 2_000, sample_count: 3 },
        }],
      })
    }
  })

  it('says why a day could not be read, and fails on a cause or an answer it does not know', () => {
    expect(decodeRuntimeMetrics({ __typename: 'RuntimeMetricsUnavailable', cause: 'DIRECTORY_UNAVAILABLE' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'directory_unavailable' },
    })
    expect(decodeRuntimeMetrics({ __typename: 'RuntimeMetricsUnavailable', cause: 'FILES_UNREADABLE' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'files_unreadable' },
    })
    expect(decodeRuntimeMetrics({ __typename: 'RuntimeMetricsUnavailable', cause: 'ROWS_INVALID' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'rows_invalid' },
    })
    const unknownCause = decodeRuntimeMetrics({ __typename: 'RuntimeMetricsUnavailable', cause: '%future added value' })
    expect(unknownCause.ok).toBe(false)
    if (!unknownCause.ok) expect(unknownCause.error.code).toBe('invalid_runtime_metrics')

    const unknownBranch = decodeRuntimeMetrics({ __typename: '%other' })
    expect(unknownBranch.ok).toBe(false)
    if (!unknownBranch.ok) expect(unknownBranch.error.code).toBe('invalid_runtime_metrics')
  })
})
