import { describe, expect, it } from 'vitest'
import { decodeRuntimeMetrics24h, type RuntimeMetrics24hSnapshot } from './quota-scope-view'
import { hourInput, hourlyTokens, rankRuntimesByInput, tokenTotals } from './quotas-tokens-model'

const NOW = 1_794_500_000
const HOUR = 3600

function ready(metrics: RuntimeMetrics24hSnapshot): Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }> {
  if (metrics.state !== 'ready') throw new Error(`expected ready metrics, got ${metrics.reason}`)
  return metrics
}

/** Four hours of one runtime's history, observed at 10:30 on an hour grid. */
function metricsFixture(): Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }> {
  const base = Math.floor(NOW / HOUR) * HOUR
  const observedAt = base + 30 * 60
  return ready(decodeRuntimeMetrics24h({
    history: {
      state: 'ready',
      window_minutes: 1440,
      bucket_minutes: 60,
      observed_at: observedAt,
      attributed_entries: 3,
      attributed_readings: 7,
      unattributed_entries: 0,
      runtimes: [
        {
          runtime_id: 'rt-a',
          entry_count: 2,
          reading_count: 5,
          error_count: 1,
          total_input_tokens: 9_000,
          total_output_tokens: 300,
          total_cache_read_tokens: 5_000,
          cached_input: { input_tokens: 7_000, cache_read_tokens: 5_000, sample_count: 4 },
          buckets: [
            {
              ts_start: base - 2 * HOUR,
              entry_count: 1,
              error_count: 0,
              input_tokens: 4_000,
              output_tokens: 100,
              cache_read_tokens: 3_000,
              cached_input: { input_tokens: 3_500, cache_read_tokens: 3_000, sample_count: 2 },
            },
            {
              ts_start: base,
              entry_count: 1,
              error_count: 1,
              input_tokens: 5_000,
              output_tokens: 200,
              cache_read_tokens: 2_000,
              cached_input: { input_tokens: 3_500, cache_read_tokens: 2_000, sample_count: 2 },
            },
          ],
        },
        {
          runtime_id: 'rt-b',
          entry_count: 1,
          reading_count: 2,
          error_count: 0,
          total_input_tokens: 1_000,
          total_output_tokens: 50,
          total_cache_read_tokens: null,
          cached_input: null,
          buckets: [
            {
              ts_start: base,
              entry_count: 1,
              error_count: 0,
              input_tokens: 1_000,
              output_tokens: 50,
              cache_read_tokens: null,
              cached_input: null,
            },
          ],
        },
      ],
    },
  }))
}

describe('tokens by hour', () => {
  it('reads the readings, the cache pairs and the buckets of the runtime history', () => {
    const metrics = metricsFixture()
    expect(metrics.bucketMinutes).toBe(60)
    expect(metrics.attributedReadings).toBe(7)
    const rtA = metrics.runtimes[0]
    expect(rtA?.reading_count).toBe(5)
    expect(rtA?.cached_input).toEqual({ input_tokens: 7_000, cache_read_tokens: 5_000, sample_count: 4 })
    expect(rtA?.buckets).toHaveLength(2)
  })

  it('lays out every hour of the window, the two ends partial', () => {
    const hours = hourlyTokens(metricsFixture())
    if (hours.kind !== 'hours') throw new Error('expected hours')
    expect(hours.hours).toHaveLength(25)
    expect(hours.hours[0]?.minutes).toBe(30)
    expect(hours.hours[1]?.minutes).toBe(60)
    expect(hours.hours[24]?.minutes).toBe(30)
    expect(hours.outside).toBe(0)
  })

  it('divides each hour into cache reads, the rest of the paired input, and input it cannot divide', () => {
    const hours = hourlyTokens(metricsFixture())
    if (hours.kind !== 'hours') throw new Error('expected hours')
    const twoAgo = hours.hours[22]
    const current = hours.hours[24]
    expect(twoAgo).toMatchObject({ cacheRead: 3_000, fresh: 500, unsplit: 500, output: 100, turns: 1 })
    // rt-a divides 3,500 of its 5,000; rt-b reported no cache read at all.
    expect(current).toMatchObject({ cacheRead: 2_000, fresh: 1_500, unsplit: 2_500, output: 250, turns: 2 })
    const totalInput = hours.hours.reduce((sum, hour) => sum + hourInput(hour), 0)
    expect(totalInput).toBe(tokenTotals(metricsFixture().runtimes).input)
  })

  it('keeps input whole when its cache reads cannot divide it, and counts buckets outside the hours', () => {
    const base = Math.floor(NOW / HOUR) * HOUR
    const metrics = ready(decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        bucket_minutes: 60,
        observed_at: base + 60,
        runtimes: [{
          runtime_id: 'rt-a',
          entry_count: 1,
          buckets: [
            { ts_start: base, entry_count: 1, input_tokens: 100, cached_input: { input_tokens: 100, cache_read_tokens: 400, sample_count: 1 } },
            { ts_start: base - 30 * HOUR, entry_count: 0, input_tokens: 7 },
            { ts_start: base + 1800, entry_count: 0, input_tokens: 7 },
          ],
        }],
      },
    }))
    const hours = hourlyTokens(metrics)
    if (hours.kind !== 'hours') throw new Error('expected hours')
    expect(hours.hours.at(-1)).toMatchObject({ cacheRead: 0, fresh: 0, unsplit: 100, undividedRuntimes: 1 })
    expect(hours.outside).toBe(2)
  })

  it('has no hours to draw for a server that sends no buckets', () => {
    const metrics = ready(decodeRuntimeMetrics24h({
      history: { state: 'ready', window_minutes: 1440, observed_at: NOW, runtimes: [] },
    }))
    expect(hourlyTokens(metrics)).toEqual({ kind: 'no_buckets' })
  })

  it('totals the day, the cache hit over paired rows only', () => {
    const totals = tokenTotals(metricsFixture().runtimes)
    expect(totals).toMatchObject({ input: 10_000, output: 350, turns: 3, readings: 7 })
    expect(totals.avgInputPerTurn).toBeCloseTo(10_000 / 3, 6)
    expect(totals.cacheHitPct).toBeCloseTo((5_000 / 7_000) * 100, 6)
    const [rtA, rtB] = rankRuntimesByInput(metricsFixture().runtimes).top
    expect(rtA?.parts).toEqual({ cacheRead: 5_000, fresh: 2_000, unsplit: 2_000, inconsistent: false })
    expect(rtA?.avgInputPerTurn).toBeCloseTo(4_500, 6)
    expect(rtB?.parts).toEqual({ cacheRead: 0, fresh: 0, unsplit: 1_000, inconsistent: false })
    expect(rtB?.avgInputPerTurn).toBeCloseTo(1_000, 6)
    expect(tokenTotals([])).toEqual({ input: null, output: null, cacheHitPct: null, turns: 0, readings: 0, avgInputPerTurn: null, costUsd: null })
  })

  it('ranks runtimes by input, folds the rest, and puts unreported input last', () => {
    const rows = ready(decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        observed_at: NOW,
        runtimes: [
          { runtime_id: 'quiet', entry_count: 4, total_input_tokens: null },
          ...Array.from({ length: 9 }, (_, i) => ({
            runtime_id: `rt-${i}`,
            entry_count: 1,
            total_input_tokens: (i + 1) * 100,
          })),
        ],
      },
    })).runtimes
    const ranks = rankRuntimesByInput(rows)
    expect(ranks.top.map((r) => r.runtimeId)).toEqual(['rt-8', 'rt-7', 'rt-6', 'rt-5', 'rt-4', 'rt-3', 'rt-2', 'rt-1'])
    expect(ranks.rest.map((r) => r.runtimeId)).toEqual(['rt-0', 'quiet'])
    expect(ranks.maxInput).toBe(900)
  })
})
