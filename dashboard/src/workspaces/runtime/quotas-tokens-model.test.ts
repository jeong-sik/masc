import { describe, expect, it } from 'vitest'
import { readyRuntimeMetrics, type ReadyRuntimeMetrics } from '../../test-support/runtime-metrics'
import { hourlyTokens, rankRuntimesByInput, reportedCostUsd, tokenTotals } from './quotas-tokens-model'

const NOW = 1_794_500_000
const HOUR = 3600

/** Four hours of one runtime's history, observed at 10:30 on an hour grid. */
function metricsFixture(): ReadyRuntimeMetrics {
  const base = Math.floor(NOW / HOUR) * HOUR
  const observedAt = base + 30 * 60
  return readyRuntimeMetrics({
    bucketMinutes: 60,
    observedAt,
    attributedEntries: 3,
    attributedReadings: 7,
    unattributedEntries: 0,
    runtimes: [
      {
        runtime_id: 'rt-a',
        entry_count: 2,
        reading_count: 5,
        error_count: 1,
        total_input_tokens: 9_000,
        total_output_tokens: 300,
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
  })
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
    const totalInput = hours.hours.reduce((sum, hour) => sum + (hour.input ?? 0), 0)
    expect(totalInput).toBe(tokenTotals(metricsFixture().runtimes).input)
  })

  it('keeps input whole when its cache reads cannot divide it, and counts buckets outside the hours', () => {
    const base = Math.floor(NOW / HOUR) * HOUR
    const metrics = readyRuntimeMetrics({
      bucketMinutes: 60,
      observedAt: base + 60,
      runtimes: [{
        runtime_id: 'rt-a',
        entry_count: 1,
        buckets: [
          { ts_start: base, entry_count: 1, input_tokens: 100, cached_input: { input_tokens: 100, cache_read_tokens: 400, sample_count: 1 } },
          { ts_start: base - 30 * HOUR, entry_count: 0, input_tokens: 7 },
          { ts_start: base + 1800, entry_count: 0, input_tokens: 7 },
        ],
      }],
    })
    const hours = hourlyTokens(metrics)
    if (hours.kind !== 'hours') throw new Error('expected hours')
    expect(hours.hours.at(-1)).toMatchObject({ cacheRead: 0, fresh: 0, unsplit: 100, undividedRuntimes: 1 })
    expect(hours.outside).toBe(2)
  })

  it('leaves an hour unknown when none of its turns reported tokens, and an hour without a turn at zero', () => {
    const base = Math.floor(NOW / HOUR) * HOUR
    const hours = hourlyTokens(readyRuntimeMetrics({
      bucketMinutes: 60,
      observedAt: base + 60,
      runtimes: [{ runtime_id: 'rt-a', entry_count: 1, buckets: [{ ts_start: base, entry_count: 1 }] }],
    }))
    if (hours.kind !== 'hours') throw new Error('expected hours')
    expect(hours.hours.at(-1)).toMatchObject({ turns: 1, input: null, inputMissing: true, output: null, outputMissing: true })
    expect(hours.hours.at(-2)).toMatchObject({ turns: 0, input: 0, inputMissing: false, output: 0, outputMissing: false })
  })

  it('keeps reported sums and marks missing inputs and outputs independently across active runtimes', () => {
    const base = Math.floor(NOW / HOUR) * HOUR
    const hours = hourlyTokens(readyRuntimeMetrics({
      bucketMinutes: 60,
      observedAt: base + 60,
      runtimes: [
        {
          runtime_id: 'rt-a', entry_count: 2,
          buckets: [
            { ts_start: base - HOUR, entry_count: 1, input_tokens: 30 },
            { ts_start: base, entry_count: 1, input_tokens: 0, output_tokens: 7 },
          ],
        },
        {
          runtime_id: 'rt-b', entry_count: 2,
          buckets: [
            { ts_start: base - HOUR, entry_count: 1, input_tokens: 20, output_tokens: 0 },
            { ts_start: base, entry_count: 1, output_tokens: 4 },
          ],
        },
        { runtime_id: 'idle', buckets: [{ ts_start: base }, { ts_start: base - HOUR }] },
      ],
    }))
    if (hours.kind !== 'hours') throw new Error('expected hours')
    expect(hours.hours.at(-2)).toMatchObject({ turns: 2, input: 50, inputMissing: false, output: 0, outputMissing: true })
    expect(hours.hours.at(-1)).toMatchObject({ turns: 2, input: 0, inputMissing: true, output: 11, outputMissing: false })
  })

  it('has no hours to draw for a server that sends no buckets', () => {
    const metrics = readyRuntimeMetrics({ observedAt: NOW, runtimes: [] })
    expect(hourlyTokens(metrics)).toEqual({ kind: 'no_buckets' })
  })

  it('keeps invalid pairs out of both the ranking and the input split', () => {
    for (const [input_tokens, cache_read_tokens, sample_count] of [
      [100, 110, 1], [101, 90, 1], [100, -1, 1], [100, 1.1, 1], [100, 50, 0],
    ] as const) {
      const metrics = readyRuntimeMetrics({ observedAt: NOW, runtimes: [{
        runtime_id: 'bad-pair', entry_count: 1, total_input_tokens: 100,
        cached_input: { input_tokens, cache_read_tokens, sample_count },
      }] })
      const [row] = rankRuntimesByInput(metrics.runtimes).top
      expect(row?.cacheHitPct).toBeNull()
      expect(row?.parts).toEqual({ cacheRead: 0, fresh: 0, unsplit: 100, inconsistent: true })
    }
  })

  it('totals the day', () => {
    const totals = tokenTotals(metricsFixture().runtimes)
    expect(totals).toMatchObject({ input: 10_000, output: 350 })
    expect(totals.avgInputPerTurn).toBeCloseTo(10_000 / 3, 6)
    const [rtA, rtB] = rankRuntimesByInput(metricsFixture().runtimes).top
    expect(rtA?.parts).toEqual({ cacheRead: 5_000, fresh: 2_000, unsplit: 2_000, inconsistent: false })
    expect(rtA?.avgInputPerTurn).toBeCloseTo(4_500, 6)
    expect(rtB?.parts).toEqual({ cacheRead: 0, fresh: 0, unsplit: 1_000, inconsistent: false })
    expect(rtB?.avgInputPerTurn).toBeCloseTo(1_000, 6)
    expect(tokenTotals([])).toEqual({ input: null, output: null, avgInputPerTurn: null })
  })

  it('adds up the cost by the hour, so an hour without a cost leaves out that hour alone', () => {
    const hourly = (...costs: readonly (number | null)[]) => readyRuntimeMetrics({
      runtimes: [{ runtime_id: 'rt-a', buckets: costs.map((cost, i) => ({ ts_start: NOW + i * HOUR, total_cost_usd: cost })) }],
    }).runtimes
    expect(reportedCostUsd(hourly(1.5, null, 2))).toBe(3.5)
    expect(reportedCostUsd(hourly(0))).toBe(0)
    expect(reportedCostUsd(hourly(null))).toBeNull()
    expect(reportedCostUsd([])).toBeNull()
  })

  it('ranks runtimes by input, folds the rest, and puts unreported input last', () => {
    const rows = readyRuntimeMetrics({
      observedAt: NOW,
      runtimes: [
        { runtime_id: 'quiet', entry_count: 4, total_input_tokens: null },
        ...Array.from({ length: 9 }, (_, i) => ({
          runtime_id: `rt-${i}`,
          entry_count: 1,
          total_input_tokens: (i + 1) * 100,
        })),
      ],
    }).runtimes
    const ranks = rankRuntimesByInput(rows)
    expect(ranks.top.map((r) => r.runtimeId)).toEqual(['rt-8', 'rt-7', 'rt-6', 'rt-5', 'rt-4', 'rt-3', 'rt-2', 'rt-1'])
    expect(ranks.rest.map((r) => r.runtimeId)).toEqual(['rt-0', 'quiet'])
    expect(ranks.maxInput).toBe(900)
  })
})
