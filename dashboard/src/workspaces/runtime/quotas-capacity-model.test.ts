import { describe, expect, it } from 'vitest'
import { decodeRuntimeMetrics24h, enrichQuotaScopes, type RuntimeMetrics24hSnapshot } from './quota-scope-view'
import { computeSevenDayCapacity, computeTurnEconomics } from './quotas-capacity-model'
import { buildProviderPoolView } from './quotas-overview-model'
import type {
  KeeperCostsPayload,
  ProviderUsageHistoryResponse,
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeResolution,
} from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

const NOW = 1_796_620_000
const HOUR = 3600
const DAY = 86_400

function readyMetrics(raw: Record<string, unknown>): Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }> {
  const decoded = decodeRuntimeMetrics24h({ history: { state: 'ready', window_minutes: 1440, observed_at: NOW, ...raw } })
  if (decoded.state !== 'ready') throw new Error(`expected ready metrics, got ${decoded.reason}`)
  return decoded
}

function runtime(id: string, providerId: string, extra: Partial<RuntimeResolution> = {}): RuntimeResolution {
  return {
    id,
    provider: providerId,
    provider_id: providerId,
    model: 'opus',
    model_table_id: 'opus',
    effective_max_context: 200_000,
    max_context_source: 'capability',
    max_output_tokens: null,
    is_local: false,
    is_default: false,
    quota_rest: null,
    account_fact_noted_at: null,
    standing: UNVERIFIED,
    last_success: null,
    ...extra,
  }
}

function win(extra: Partial<ProviderUsageWindow> = {}): ProviderUsageWindow {
  return {
    limit_id: null,
    window: { kind: 'seven_day' },
    utilization: { unit: 'percent', value: 10 },
    resets_at: NOW + 6 * DAY,
    observed_at: NOW - 60,
    source: 'fixture',
    role: 'gates_model_calls',
    ...extra,
  }
}

function scope(id: string, extra: Partial<ProviderUsageScope> = {}): ProviderUsageScope {
  return {
    scope: `account:${id}`,
    scope_id: id,
    credential_source: { kind: 'official_client_home', client: 'claude-code', home: `/home/${id}` },
    runtime_ids: [`${id}.opus`],
    credential_state: 'client_managed',
    providers: [{ id, display_name: id }],
    standing: UNVERIFIED,
    account_fact_noted_at: null,
    state: 'reported',
    windows: [],
    ...extra,
  }
}

function keeperCosts(activeCount: number): KeeperCostsPayload {
  return {
    window_minutes: 1440,
    keepers: [
      ...Array.from({ length: activeCount }, (_, i) => ({
        keeper_name: `keeper-${i + 1}`,
        records_read: 'COMPLETE' as const,
        total_cost_usd: 0,
        cost_reported_samples: 0,
        cost_unreported_samples: 10,
        total_input_tokens: 100_000,
        total_output_tokens: 5_000,
        total_tokens: 105_000,
        tokens_reported_samples: 10,
        p50_latency_ms: 800,
        p95_latency_ms: 1500,
        sample_count: 10,
      })),
      // Idle keeper with 0 samples must not dilute active count.
      {
        keeper_name: 'idle-keeper',
        records_read: 'COMPLETE' as const,
        total_cost_usd: null,
        cost_reported_samples: 0,
        cost_unreported_samples: 0,
        total_input_tokens: null,
        total_output_tokens: null,
        total_tokens: null,
        tokens_reported_samples: 0,
        p50_latency_ms: null,
        p95_latency_ms: null,
        sample_count: 0,
      },
    ],
  }
}

function makePools(scopes: readonly ProviderUsageScope[], runtimes: readonly RuntimeResolution[]) {
  const enriched = enrichQuotaScopes({
    scopes,
    accountEmails: new Map(),
    runtimes,
    lanes: [],
    assignments: [],
    history: null,
    nowUnix: NOW,
  })
  return buildProviderPoolView(enriched, new Map(), NOW).pools
}

describe('computeTurnEconomics', () => {
  it('computes exact per-turn averages splitting cache read, fresh input, and unsplit input', () => {
    const metrics = readyMetrics({
      runtimes: [
        {
          runtime_id: 'rt-1',
          entry_count: 8,
          reading_count: 24,
          total_input_tokens: 800_000,
          total_output_tokens: 40_000,
          total_cache_read_tokens: 600_000,
          cached_input: { input_tokens: 800_000, cache_read_tokens: 600_000, sample_count: 24 },
        },
        {
          runtime_id: 'rt-2',
          entry_count: 2,
          reading_count: 6,
          total_input_tokens: 200_000,
          total_output_tokens: 10_000,
          total_cache_read_tokens: null,
          cached_input: null,
        },
      ],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(5))
    expect(econ.kind).toBe('ready')
    if (econ.kind !== 'ready') return
    expect(econ.turns).toBe(10)
    expect(econ.readings).toBe(30)
    expect(econ.readingsPerTurn).toBeCloseTo(3, 6)
    expect(econ.avgInputPerTurn).toBeCloseTo(100_000, 6)
    expect(econ.avgOutputPerTurn).toBeCloseTo(5_000, 6)
    expect(econ.avgTotalPerTurn).toBeCloseTo(105_000, 6)
    expect(econ.avgCacheReadPerTurn).toBeCloseTo(60_000, 6)
    expect(econ.avgFreshInputPerTurn).toBeCloseTo(20_000, 6)
    expect(econ.avgUnsplitInputPerTurn).toBeCloseTo(20_000, 6)
    expect(econ.cacheHitPct).toBeCloseTo(75, 6)
    expect(econ.activeKeepers24h).toBe(5)
    expect(econ.turnsPerActiveKeeperDay).toBeCloseTo(2, 6)
  })

  it('does not count active Keepers while a Keeper without turns has records that did not read', () => {
    const metrics = readyMetrics({
      runtimes: [
        { runtime_id: 'reported', entry_count: 10, reading_count: 10, total_input_tokens: 1_000_000, total_output_tokens: 20_000 },
      ],
    })
    const costs = keeperCosts(5)
    const active = (failed: string) => {
      const econ = computeTurnEconomics(metrics, {
        ...costs,
        keepers: costs.keepers.map((k) => k.keeper_name === failed ? { ...k, records_read: 'PARTIAL' as const } : k),
      })
      return econ.kind === 'ready' ? [econ.activeKeepers24h, econ.turnsPerActiveKeeperDay] : econ.kind
    }
    expect(active('idle-keeper')).toEqual([null, null])
    // This one has turns, so it was active however much of its records is missing.
    expect(active('keeper-1')).toEqual([5, 2])
  })

  it('divides per-turn averages only by turns from rows reporting tokens', () => {
    const metrics = readyMetrics({
      runtimes: [
        { runtime_id: 'reported', entry_count: 10, reading_count: 10, total_input_tokens: 1_000_000, total_output_tokens: 20_000 },
        { runtime_id: 'unreported', entry_count: 90, reading_count: 90, total_input_tokens: null, total_output_tokens: null },
      ],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(2))
    expect(econ.kind).toBe('ready')
    if (econ.kind !== 'ready') return
    expect(econ.avgInputPerTurn).toBeCloseTo(100_000, 6)
    expect(econ.avgOutputPerTurn).toBeCloseTo(2_000, 6)
    expect(econ.avgCacheReadPerTurn).toBeNull()
    expect(econ.avgFreshInputPerTurn).toBeNull()
  })

  it('returns explicit no_turns and unavailable variants without dividing by zero', () => {
    expect(computeTurnEconomics(null, null).kind).toBe('unavailable')
    expect(computeTurnEconomics({ state: 'unavailable', reason: 'disabled' }, null)).toEqual({
      kind: 'unavailable',
      reason: 'disabled',
    })
    expect(computeTurnEconomics(readyMetrics({ runtimes: [] }), keeperCosts(3))).toEqual({ kind: 'no_turns' })
  })

  it('rejects non-positive metrics.windowMinutes explicitly instead of defaulting to 1440', () => {
    const base = readyMetrics({
      runtimes: [{ runtime_id: 'rt-1', entry_count: 10, reading_count: 10, total_input_tokens: 100_000 }],
    })
    const expected = { kind: 'unavailable', reason: '런타임 기록의 조회 창 길이가 유효하지 않습니다.' }
    expect(computeTurnEconomics({ ...base, windowMinutes: 0 }, keeperCosts(2))).toEqual(expected)
    expect(computeTurnEconomics({ ...base, windowMinutes: -60 }, keeperCosts(2))).toEqual(expected)

    const validEcon = computeTurnEconomics(base, keeperCosts(2))
    expect(
      computeSevenDayCapacity({
        pools: [],
        metrics: { ...base, windowMinutes: 0 },
        history: null,
        economics: validEcon,
        nowUnix: NOW,
      }),
    ).toEqual(expected)
  })
})

describe('computeSevenDayCapacity', () => {
  it('projects the first group to reopen and respects a later server deferral', () => {
    const short = win({ source: 'antigravity.usage', model_group: { index: 1, count: 2 },
      window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + HOUR })
    const weekly = win({ source: 'antigravity.usage', model_group: { index: 0, count: 2 },
      utilization: { unit: 'percent', value: 100 }, resets_at: NOW + DAY })
    const remaining = win({ source: 'antigravity.usage', model_group: short.model_group })
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'ag_1.opus', entry_count: 100, reading_count: 100, total_input_tokens: 1_000_000 }],
    })
    const economics = computeTurnEconomics(metrics, keeperCosts(2))
    const capacity = (windows: ProviderUsageWindow[], wait: number) => {
      const pools = makePools([scope('ag_1', { standing: standingOf('deferred', 'window', NOW + wait), windows })],
        [runtime('ag_1.opus', 'ag_1')])
      return computeSevenDayCapacity({ pools, metrics, history: null, economics, nowUnix: NOW })
    }
    const both = [weekly, short, remaining]
    const first = [{ ...short, model_group: null }]
    const early = capacity(both, HOUR)
    expect(early).toMatchObject({ kind: 'ready', safeDailyTurns: 0 })
    expect(early).toEqual(capacity(first, HOUR))
    expect(capacity([{ ...weekly, model_group: null }, ...first], HOUR)).toEqual(early)
    expect(capacity(both, 2 * HOUR)).toEqual(capacity(first, 2 * HOUR))
    expect(capacity(both, 2 * HOUR)).not.toEqual(early)
  })

  it('excludes an unused weekly allowance in a group with a spent five-hour bucket', () => {
    const limit = (index: number, value: number, short = false) => win({
      model_group: { index, count: 2 },
      source: 'antigravity.usage',
      utilization: { unit: 'percent', value },
      window: { kind: short ? 'five_hour' : 'seven_day' },
      observed_at: NOW,
      resets_at: NOW + (short ? HOUR : 5 * DAY),
    })
    const scopes = [scope('ag_1', {
      standing: standingOf('verified'),
      windows: [limit(0, 90), limit(0, 100, true), limit(1, 20)],
    })]
    const pools = makePools(scopes, [runtime('ag_1.opus', 'ag_1')])
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'ag_1.opus', entry_count: 100, reading_count: 100, total_input_tokens: 1_000_000 }],
    })
    const economics = computeTurnEconomics(metrics, keeperCosts(2))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind === 'ready') expect(cap.safeDailyTurns).toBeCloseTo((100 / 7) * 10, 1)
  })

  it('calibrates via Tier 1 hourly bucket overlap and applies staggered 7d reset lower-envelope bottleneck', () => {
    const baseHour = Math.floor(NOW / HOUR) * HOUR
    // 2 fresh Claude Code accounts started 12h ago (used 10% and 10%) + 4 exhausted accounts resetting on day 6
    // => C_at_zero = 180%, first reset at t = 6d => pre-reset bottleneck = 180 / 6 = 30%/day
    // (strictly below steady-state 600 / 7 = 85.7%/day!)
    const scopes = [
      scope('cc_a', { windows: [win({ utilization: { unit: 'percent', value: 10 }, resets_at: NOW + 7 * DAY - 12 * HOUR })] }),
      scope('cc_b', { windows: [win({ utilization: { unit: 'percent', value: 10 }, resets_at: NOW + 7 * DAY - 12 * HOUR })] }),
      scope('cc_c', { windows: [win({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 6 * DAY })] }),
      scope('cc_d', { windows: [win({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 6 * DAY })] }),
      scope('cc_e', { windows: [win({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 6 * DAY })] }),
      scope('cc_f', { windows: [win({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 6 * DAY })] }),
    ]
    const runtimes = scopes.map((s) => runtime(`${s.scope_id}.opus`, s.scope_id))
    const pools = makePools(scopes, runtimes)

    // In the last 12h, cc_a ran 100 turns (for 10% -> 10 turns/%) and cc_b ran 100 turns (10% -> 10 turns/%).
    // Plus 200 older turns earlier in the 24h window that belong before windowStart (must be excluded by bucket match).
    const metrics = readyMetrics({
      bucket_minutes: 60,
      observed_at: baseHour + 1800,
      runtimes: [
        {
          runtime_id: 'cc_a.opus',
          entry_count: 200,
          reading_count: 400,
          total_input_tokens: 200_000_000,
          total_output_tokens: 1_000_000,
          buckets: [
            { ts_start: baseHour - 20 * HOUR, entry_count: 100, input_tokens: 100_000_000 },
            { ts_start: baseHour - 4 * HOUR, entry_count: 100, input_tokens: 100_000_000 },
          ],
        },
        {
          runtime_id: 'cc_b.opus',
          entry_count: 200,
          reading_count: 400,
          total_input_tokens: 200_000_000,
          total_output_tokens: 1_000_000,
          buckets: [
            { ts_start: baseHour - 20 * HOUR, entry_count: 100, input_tokens: 100_000_000 },
            { ts_start: baseHour - 2 * HOUR, entry_count: 100, input_tokens: 100_000_000 },
          ],
        },
      ],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(4)) // 400 turns / 4 keepers = 100 turns/keeper/day
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    // turnsPerPct = 200 / 20 = 10; safePctPerDay = 180 / 6 = 30%/day => 300 turns/day => floor(300 / 100) = 3 keepers
    expect(cap.pools[0]?.calibration).toBe('bucket_overlap')
    expect(cap.safeDailyTurns).toBeCloseTo(300, 1)
    expect(cap.minConcurrentKeepers).toBe(3)
    expect(cap.posture).toBe('over_pace')
    expect(cap.bottleneckSummary).toContain('리셋 전 구간')
  })

  it('treats a fully exhausted pool (7d = 0% even when 5h = 100%) as 0 uninterrupted Keepers', () => {
    const scopes = [
      scope('codex_a', {
        credential_source: { kind: 'official_client_home', client: 'codex-app-server', home: '/h/a' },
        // The usage read found the 7d window spent: the server defers the account until its reset.
        standing: standingOf('deferred', 'window', NOW + 3 * DAY),
        windows: [
          win({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 3 * DAY }),
          win({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 0 }, resets_at: NOW + 2 * HOUR }),
        ],
      }),
      scope('codex_b', {
        credential_source: { kind: 'official_client_home', client: 'codex-app-server', home: '/h/b' },
        // The usage read found the 7d window spent: the server defers the account until its reset.
        standing: standingOf('deferred', 'window', NOW + 4 * DAY),
        windows: [
          win({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 4 * DAY }),
          win({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 0 }, resets_at: NOW + 3 * HOUR }),
        ],
      }),
    ]
    const runtimes = scopes.map((s) => runtime(`${s.scope_id}.opus`, s.scope_id))
    const pools = makePools(scopes, runtimes)
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'codex_a.opus', entry_count: 50, reading_count: 50, total_input_tokens: 50_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(2))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    expect(cap.safeDailyTurns).toBe(0)
    expect(cap.minConcurrentKeepers).toBe(0)
    expect(cap.posture).toBe('over_pace')
    expect(cap.pools[0]?.calibration).toBe('exhausted')
  })

  it('calibrates via Tier 2 history delta when window started more than 24h ago', () => {
    const resetAt = NOW + 4 * DAY // started 3d ago -> outside 24h buckets
    const scopes = [
      scope('ag_1', {
        credential_source: { kind: 'file', path: '/keys/ag' },
        providers: [{ id: 'ag', display_name: 'Antigravity ACP' }],
        windows: [win({ utilization: { unit: 'percent', value: 30 }, resets_at: resetAt, observed_at: NOW })],
      }),
    ]
    const pools = makePools(scopes, [runtime('ag_1.opus', 'ag')])
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'ag_1.opus', entry_count: 100, reading_count: 100, total_input_tokens: 1_000_000 }],
    })
    const history: ProviderUsageHistoryResponse = {
      state: 'ready',
      days: 7,
      generated_at: NOW,
      sampling: 'daily',
      unreadable_reports: 0,
      reported_no_windows: [],
      undecodable_points: 0,
      points: [
        {
          scope_id: 'ag_1',
          source: 'fixture',
          kind: 'seven_day',
          limit_id: null,
          observed_at: NOW - DAY,
          resets_at: resetAt,
          utilization: { unit: 'percent', value: 20 }, // burned 10% in last 24h for 100 turns -> 10 turns/%
        },
      ],
    }
    const econ = computeTurnEconomics(metrics, keeperCosts(2)) // 50 turns/keeper/day
    const cap = computeSevenDayCapacity({ pools, metrics, history, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    // steady = 100/7 = 14.2857%/day, pre-reset = 70/4 = 17.5%/day -> bottleneck is steady 14.2857%/day * 10 = 142.86 turns/day -> floor(142.86/50) = 2
    expect(cap.pools[0]?.calibration).toBe('history_delta')
    expect(cap.safeDailyTurns).toBeCloseTo((100 / 7) * 10, 1)
    expect(cap.minConcurrentKeepers).toBe(2)
    expect(cap.posture).toBe('comfortable')
  })

  it('calibrates via Tier 3 elapsed cycle burn when neither buckets nor history delta exist', () => {
    const resetAt = NOW + 5 * DAY // started 2d ago, 20% used -> 10%/day burn rate
    const scopes = [
      scope('ag_1', {
        credential_source: { kind: 'file', path: '/keys/ag' },
        providers: [{ id: 'ag', display_name: 'Antigravity ACP' }],
        windows: [win({ utilization: { unit: 'percent', value: 20 }, resets_at: resetAt, observed_at: NOW })],
      }),
    ]
    const pools = makePools(scopes, [runtime('ag_1.opus', 'ag')])
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'ag_1.opus', entry_count: 100, reading_count: 100, total_input_tokens: 1_000_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(2))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    expect(cap.pools[0]?.calibration).toBe('elapsed_burn')
    expect(cap.safeDailyTurns).toBeCloseTo((100 / 7) * 10, 1)
  })

  it('returns uncalibrated honestly when 0% quota burn has been observed', () => {
    const scopes = [
      scope('fresh', {
        windows: [win({ utilization: { unit: 'percent', value: 0 }, resets_at: NOW + 7 * DAY })],
      }),
    ]
    const pools = makePools(scopes, [runtime('fresh.opus', 'fresh')])
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'fresh.opus', entry_count: 10, reading_count: 10, total_input_tokens: 10_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(1))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('uncalibrated')
    if (cap.kind !== 'uncalibrated') return
    expect(cap.usablePoolCount).toBe(1)
    expect(cap.sevenDayWindowUnits).toBeCloseTo(1, 6)
  })

  it('does not roll over unused quota across resets (EDF counterexample: 90%@1d + 10%@6d -> 22%/day)', () => {
    const scopes = [
      scope('cc_a', { windows: [win({ utilization: { unit: 'percent', value: 10 }, resets_at: NOW + 1 * DAY, observed_at: NOW })] }),
      scope('cc_b', { windows: [win({ utilization: { unit: 'percent', value: 90 }, resets_at: NOW + 6 * DAY, observed_at: NOW })] }),
    ]
    const pools = makePools(scopes, scopes.map((s) => runtime(`${s.scope_id}.opus`, s.scope_id)))
    // History delta: 10% burned in last 24h for 100 turns -> 10 turns/%
    const history: ProviderUsageHistoryResponse = {
      state: 'ready',
      days: 7,
      generated_at: NOW,
      sampling: 'daily',
      unreadable_reports: 0,
      reported_no_windows: [],
      undecodable_points: 0,
      points: [
        { scope_id: 'cc_a', source: 'fixture', kind: 'seven_day', limit_id: null, observed_at: NOW - DAY, resets_at: NOW + 1 * DAY, utilization: { unit: 'percent', value: 0 } },
      ],
    }
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'cc_a.opus', entry_count: 100, reading_count: 100, total_input_tokens: 1_000_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(1))
    const cap = computeSevenDayCapacity({ pools, metrics, history, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    // On [1d, 6d) (5 days): A's unused quota expired at t=1d, leaving 100% (A reset) + 10% (B) = 110% -> 22%/day * 10 = 220 turns/day (NOT 285.7!)
    expect(cap.safeDailyTurns).toBeCloseTo(220, 0)
  })

  it('returns uncalibrated instead of fake 0 when an exhausted pool coexists with a fresh uncalibrated pool', () => {
    const scopes = [
      scope('codex_a', {
        credential_source: { kind: 'official_client_home', client: 'codex-app-server', home: '/h/a' },
        windows: [win({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 3 * DAY })],
      }),
      scope('cc_fresh', {
        windows: [win({ utilization: { unit: 'percent', value: 0 }, resets_at: NOW + 7 * DAY })],
      }),
    ]
    const pools = makePools(scopes, scopes.map((s) => runtime(`${s.scope_id}.opus`, s.scope_id)))
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'cc_fresh.opus', entry_count: 20, reading_count: 20, total_input_tokens: 200_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(1))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('uncalibrated')
  })

  it('intersects org credit_balance with key usd cap without clamping healthy credit pools to 1x pace', () => {
    const scopes = [
      scope('or_1', {
        credential_source: { kind: 'env', name: 'OR_KEY' },
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        windows: [
          win({ window: { kind: 'provider_label', label: 'org balance' }, utilization: { unit: 'credit_balance', currency: '$', total: 500, remaining: 500 }, resets_at: null }),
          win({ window: { kind: 'provider_label', label: 'key cap' }, utilization: { unit: 'usd', value: 6, limit: 20 }, resets_at: null }),
        ],
      }),
    ]
    const pools = makePools(scopes, [runtime('or_1.opus', 'openrouter')])
    // Key cap constrains remaining USD to min(500, 14) = $14; spending $1/day for 100 turns -> $2/day = 200 turns/day!
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'or_1.opus', entry_count: 100, reading_count: 100, total_input_tokens: 100_000, total_cost_usd: 1.0 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(1))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    expect(cap.safeDailyTurns).toBeCloseTo(200, 4)
    expect(cap.posture).toBe('comfortable')
    expect(cap.bottleneckSummary).toContain('크레딧 잔액')
  })

  it('avoids IEEE-754 off-by-one floor at exact parity (29 turns across 7 keepers)', () => {
    const scopes = [
      scope('or_parity', {
        credential_source: { kind: 'env', name: 'OR_KEY' },
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        windows: [
          win({ window: { kind: 'provider_label', label: 'credits' }, utilization: { unit: 'credit_unlimited' }, resets_at: null }),
        ],
      }),
    ]
    const pools = makePools(scopes, [runtime('or_parity.opus', 'openrouter')])
    const metrics = readyMetrics({
      runtimes: [{ runtime_id: 'or_parity.opus', entry_count: 29, reading_count: 29, total_input_tokens: 29_000 }],
    })
    const econ = computeTurnEconomics(metrics, keeperCosts(7))
    const cap = computeSevenDayCapacity({ pools, metrics, history: null, economics: econ, nowUnix: NOW })
    expect(cap.kind).toBe('ready')
    if (cap.kind !== 'ready') return
    expect(cap.minConcurrentKeepers).toBe(7)
  })
})
