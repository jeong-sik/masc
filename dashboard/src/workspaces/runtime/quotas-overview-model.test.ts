import { describe, expect, it } from 'vitest'
import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { enrichQuotaScopes } from './quota-scope-view'
import {
  buildProviderPoolView,
  computeFleetReadiness,
  formatRemainingPct,
  humanRuntimeLabel,
  keeperRuntimeIds,
  parseOfficialClient,
  poolState,
  poolView,
  runtimeStanding,
  splitStandings,
  standingCount,
  windowLengthLabel,
} from './quotas-overview-model'
import type {
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeAssignment,
  RuntimeLaneSnapshot,
  RuntimeResolution,
  RuntimeResolvedPayload,
  SetupAccountEmail,
} from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

const NOW = 1_794_500_000
const HOUR = 3600
const DAY = 86_400

function runtime(id: string, extra: Partial<RuntimeResolution> = {}): RuntimeResolution {
  return {
    id,
    provider: 'provider',
    provider_id: 'provider',
    model: `model-${id}`,
    effective_max_context: 128_000,
    max_context_source: 'capability',
    max_output_tokens: null,
    is_local: false,
    is_default: false,
    quota_rest: null,
    standing: UNVERIFIED,
    last_success: null,
    ...extra,
  }
}

function window(extra: Partial<ProviderUsageWindow> = {}): ProviderUsageWindow {
  return {
    limit_id: null,
    window: { kind: 'five_hour' },
    utilization: { unit: 'percent', value: 40 },
    resets_at: NOW + 2 * HOUR,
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
    credential_source: { kind: 'env', name: `${id.toUpperCase()}_KEY` },
    runtime_ids: [],
    credential_state: 'configured',
    providers: [{ id: `provider-${id}`, display_name: `Provider ${id}` }],
    standing: UNVERIFIED,
    state: 'reported',
    windows: [],
    ...extra,
  }
}

function enrich(
  scopes: readonly ProviderUsageScope[],
  opts: {
    runtimes?: readonly RuntimeResolution[]
    lanes?: readonly RuntimeLaneSnapshot[]
    assignments?: readonly RuntimeAssignment[]
    accountEmails?: ReadonlyMap<string, SetupAccountEmail>
  } = {},
) {
  return enrichQuotaScopes({
    scopes,
    accountEmails: opts.accountEmails ?? new Map(),
    runtimes: opts.runtimes ?? [],
    lanes: opts.lanes ?? [],
    assignments: opts.assignments ?? [],
    history: null,
    nowUnix: NOW,
  })
}

describe('runtime standing and fleet readiness', () => {
  it('names the first reason a runtime cannot answer', () => {
    const resting = { cause: 'provider_quota_refused', reset_stated: true, until: NOW + 600 } as const
    expect(runtimeStanding(runtime('a'), NOW)).toBe('usable')
    expect(runtimeStanding(runtime('a', { credential_state: 'missing', quota_rest: resting }), NOW)).toBe('no_key')
    expect(runtimeStanding(runtime('a', { credential_state: 'unconfigured' }), NOW)).toBe('no_key')
    expect(runtimeStanding(runtime('a', { credential_refused_at: NOW - 60, quota_rest: resting }), NOW))
      .toBe('credential_refused')
    expect(runtimeStanding(runtime('a', { quota_rest: resting, rate_limited: true }), NOW)).toBe('resting')
    expect(runtimeStanding(runtime('a', { rate_limited: true, rate_limit_resets_at: NOW + 30 }), NOW))
      .toBe('rate_limited')
  })

  it('counts a rest or a rate limit whose end has passed as over', () => {
    const over = { cause: 'usage_read', reset_stated: true, until: NOW - 1 } as const
    expect(runtimeStanding(runtime('a', { quota_rest: over }), NOW)).toBe('usable')
    expect(runtimeStanding(runtime('a', { rate_limited: true, rate_limit_resets_at: NOW - 1 }), NOW)).toBe('usable')
  })

  it('splits a population into every standing in a fixed order', () => {
    const split = splitStandings([
      runtime('c'),
      runtime('a'),
      runtime('b', { credential_state: 'missing' }),
      runtime('d', { rate_limited: true }),
    ], NOW)
    expect(split.total).toBe(4)
    expect(split.segments.map((s) => [s.standing, s.runtimeIds])).toEqual([
      ['usable', ['a', 'c']],
      ['resting', []],
      ['rate_limited', ['d']],
      ['credential_refused', []],
      ['no_key', ['b']],
    ])
    expect(standingCount(split, 'usable')).toBe(2)
  })

  it('finds the runtimes the lanes of assigned Keepers walk', () => {
    const lanes: RuntimeLaneSnapshot[] = [
      { id: 'lane-a', declared: true, runtime_ids: ['rt-1', 'rt-2'] },
      { id: 'lane-b', declared: true, runtime_ids: ['rt-3'] },
      { id: 'lane-idle', declared: true, runtime_ids: ['rt-9'] },
    ]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'k1', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-a' } },
      { keeper: 'k2', assignment_source: 'default', resolved: { kind: 'lane', id: 'lane-b' } },
      { keeper: 'k3', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-a' } },
      { keeper: 'k4', assignment_source: 'explicit', resolved: { kind: 'missing', id: 'lane-gone' } },
      { keeper: 'k5', assignment_source: 'explicit', resolved: { kind: 'lane', id: null } },
    ]
    expect([...keeperRuntimeIds(lanes, assignments)].sort()).toEqual(['rt-1', 'rt-2', 'rt-3'])
  })

  it('computes per-Keeper work readiness and soonest recovery when a lane is fully blocked', () => {
    const payload: RuntimeResolvedPayload = {
      config_path: null,
      default_route: 'lane-ok',
      default_runtime: null,
      runtimes: [
        runtime('rt-ok'),
        runtime('rt-rest-1', { quota_rest: { cause: 'usage_read', reset_stated: true, until: NOW + 1800 } }),
        runtime('rt-rest-2', { quota_rest: { cause: 'usage_read', reset_stated: true, until: NOW + 7200 } }),
      ],
      lanes: [
        { id: 'lane-ok', declared: true, runtime_ids: ['rt-rest-1', 'rt-ok'] },
        { id: 'lane-blocked', declared: true, runtime_ids: ['rt-rest-1', 'rt-rest-2'] },
      ],
      assignments: [
        { keeper: 'alice', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-ok' } },
        { keeper: 'bob', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-blocked' } },
      ],
    }
    const summary = computeFleetReadiness(payload, NOW)
    expect(summary.verdict).toBe('degraded')
    expect(summary.runnableKeepers).toEqual(['alice'])
    expect(summary.blockedKeepers).toEqual([{ keeper: 'bob', reason: 'resting', soonestRecoveryAt: NOW + 1800 }])
    expect(summary.soonestBlockedRecoveryAt).toBe(NOW + 1800)
  })
})

describe('provider pool grouping and human naming', () => {
  it('says a window length in words', () => {
    expect(windowLengthLabel({ kind: 'five_hour' })).toBe('5시간')
    expect(windowLengthLabel({ kind: 'seven_day' })).toBe('7일')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 2880 })).toBe('2일')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 120 })).toBe('2시간')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 90 })).toBe('90분')
    expect(windowLengthLabel({ kind: 'provider_label', label: 'monthly' })).toBe('monthly')
  })

  it('decodes official client wire names into closed family variants', () => {
    expect(parseOfficialClient('claude-code')).toMatchObject({ kind: 'claude_code', title: 'Claude Code' })
    expect(parseOfficialClient('claude_code')).toMatchObject({ kind: 'claude_code', title: 'Claude Code' })
    expect(parseOfficialClient('codex-app-server')).toMatchObject({ kind: 'codex', title: 'Codex' })
    expect(parseOfficialClient('acp:antigravity')).toMatchObject({ kind: 'acp_antigravity', title: 'Antigravity ACP' })
    expect(parseOfficialClient('custom-client')).toMatchObject({ kind: 'other_client', title: 'custom-client' })
  })

  it('groups multi-account claude-code logins into one pool without raw hex hashes and prefers emails', () => {
    const scopes = [
      scope('s1', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/home/op/.claude-1' },
        providers: [{ id: 'claude_code_f2458adc', display_name: 'claude_code_f2458adc' }],
        // The usage read found the window spent: the server defers the account until its reset.
        standing: standingOf('deferred', 'window', NOW + 5 * HOUR),
        windows: [window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 5 * HOUR })],
      }),
      scope('s2', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/home/op/.claude-2' },
        providers: [{ id: 'claude_code_ac22c1f2', display_name: 'claude_code_ac22c1f2' }],
        windows: [window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 11 }, resets_at: NOW + 6 * DAY })],
      }),
      scope('s3', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/home/op/.claude-3' },
        providers: [{ id: 'claude_code_56b2b1e8', display_name: 'claude_code_56b2b1e8' }],
        windows: [window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 8 }, resets_at: NOW + 6 * DAY + 2 * HOUR })],
      }),
      scope('s4', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/home/op/.claude-4' },
        runtime_ids: ['claude_code_99990000.claude-opus'],
        providers: [{ id: 'claude_code_99990000', display_name: 'claude_code_99990000' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]
    const emails = new Map<string, SetupAccountEmail>([
      ['claude_code_ac22c1f2', { integration_id: 'claude_code_ac22c1f2', state: 'read', email: 'alice@example.com', plan: ['max'] }],
      ['claude_code_56b2b1e8', { integration_id: 'claude_code_56b2b1e8', state: 'not_read', cause: 'unavailable' }],
    ])
    const enriched = enrich(scopes, { accountEmails: emails })
    const view = buildProviderPoolView(enriched, emails, NOW)

    expect(view.pools).toHaveLength(1)
    const cc = view.pools[0]!
    expect(cc.title).toBe('Claude Code')
    expect(cc.status).toBe('partial')
    expect(cc.statusLabel).toBe('2 / 3 가용')
    expect(cc.primarySummary).toBe('가용 잔여 89%–92%')
    expect(cc.timingLabel).toContain('다음 충원')

    // Usable accounts first (89%, then 92%), exhausted account last; unnamed accounts number sequentially across active + silent.
    expect(cc.accounts.map((a) => a.scopeId)).toEqual(['s2', 's3', 's1'])
    expect(cc.accounts[0]!.label).toBe('alice@example.com · max')
    expect(cc.accounts[1]!.label).toBe('계정 #2 · 로그인')
    expect(cc.accounts[2]!.label).toBe('계정 #1 · 로그인')
    expect(view.silent).toEqual([
      {
        scopeId: 's4',
        label: 'Claude Code · 계정 #3 · 로그인',
        memberLabel: '계정 #3',
        providerTitle: 'Claude Code (계정 #3)',
      },
    ])
    for (const acc of cc.accounts) {
      expect(acc.label).not.toMatch(/claude_code_|\/home\//)
    }

    // 1-to-1 attribution parity: every active & silent scope shares the exact same canonical providerTitle
    // in `제공사별 가용 상태` / `silent` and `humanRuntimeLabel` (`토큰 · 24시간` & `지금 도는 요청`).
    const rtMap = new Map([
      ['claude_code_f2458adc.claude-opus', runtime('claude_code_f2458adc.claude-opus', {
        provider: 'claude_code_f2458adc',
        provider_id: 'claude_code_f2458adc',
        model: 'claude-opus',
      })],
      ['claude_code_ac22c1f2.claude-opus', runtime('claude_code_ac22c1f2.claude-opus', {
        provider: 'claude_code_ac22c1f2',
        provider_id: 'claude_code_ac22c1f2',
        model: 'claude-opus',
      })],
      ['claude_code_56b2b1e8.claude-opus', runtime('claude_code_56b2b1e8.claude-opus', {
        provider: 'claude_code_56b2b1e8',
        provider_id: 'claude_code_56b2b1e8',
        model: 'claude-opus',
      })],
      ['claude_code_99990000.claude-opus', runtime('claude_code_99990000.claude-opus', {
        provider: 'claude_code_99990000',
        provider_id: 'claude_code_99990000',
        model: 'claude-opus',
      })],
    ])
    const expectedPairs: ReadonlyArray<readonly [string, string, string]> = [
      ['s1', 'claude_code_f2458adc.claude-opus', 'Claude Code (계정 #1) · claude-opus'],
      ['s2', 'claude_code_ac22c1f2.claude-opus', 'Claude Code (alice@example.com · max) · claude-opus'],
      ['s3', 'claude_code_56b2b1e8.claude-opus', 'Claude Code (계정 #2) · claude-opus'],
      ['s4', 'claude_code_99990000.claude-opus', 'Claude Code (계정 #3) · claude-opus'],
    ]
    const rowByScope = new Map<string, { readonly providerTitle: string }>([
      ...cc.accounts.map((a) => [a.scopeId, a] as const),
      ...view.silent.map((s) => [s.scopeId, s] as const),
    ])
    for (const [scopeId, rtId, expectedLabel] of expectedPairs) {
      const rendered = humanRuntimeLabel(rtId, rtMap, view.providerTitleById, view.runtimeProviderTitleById)
      expect(rendered).toBe(expectedLabel)
      expect(rendered).toBe(`${rowByScope.get(scopeId)!.providerTitle} · claude-opus`)
    }
  })

  it('marks an account with 7d = 0% and 5h = 100% as exhausted (0% effective) and keeps both windows together', () => {
    const scopes = [
      scope('codex-b', {
        credential_source: { kind: 'official_client_home', client: 'codex-app-server', home: '/h/b' },
        providers: [{ id: 'codex_b', display_name: 'codex / account-b' }],
        standing: standingOf('deferred', 'window', NOW + 3 * DAY),
        windows: [
          window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 3 * DAY }),
          window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 0 }, resets_at: NOW + 2 * HOUR }),
        ],
      }),
      scope('zai', {
        providers: [{ id: 'zai', display_name: 'Z.AI Coding' }],
        windows: [window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 44 }, resets_at: NOW + 2 * HOUR })],
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes), new Map(), NOW)
    // Usable pools sort ahead of exhausted pools.
    expect(view.pools.map((p) => p.title)).toEqual(['Z.AI Coding', 'codex / account-b'])
    const codex = view.pools[1]!
    expect(codex.status).toBe('exhausted')
    expect(codex.accounts[0]!.isUsable).toBe(false)
    expect(codex.accounts[0]!.effectiveRemainingPct).toBe(0)
    expect(codex.accounts[0]!.bottleneckLabel).toBe('7일')
    expect(codex.accounts[0]!.windows).toHaveLength(2)
  })

  it('does not borrow an unspent 5h window reset as recovery when the server names no end for the hold', () => {
    const scopes = [
      scope('anomalous', {
        standing: standingOf('blocked_account', 'window'),
        windows: [
          window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW - 3600, observed_at: NOW - 60 }),
          window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 10 }, resets_at: NOW + 2 * HOUR }),
        ],
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes), new Map(), NOW)
    const acc = view.pools[0]!.accounts[0]!
    expect(acc.isUsable).toBe(false)
    expect(acc.soonestRecoveryAt).toBeNull()
    expect(view.pools[0]!.timingLabel).toBe('')
  })

  it('keeps long provider_label spent pill text concise', () => {
    const scopes = [
      scope('kimi', {
        providers: [{ id: 'kimi', display_name: 'Kimi Coding' }],
        standing: standingOf('deferred', 'window', NOW + DAY),
        windows: [
          window({ window: { kind: 'provider_label', label: 'usage (provider)' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + DAY }),
        ],
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes), new Map(), NOW)
    expect(view.pools[0]!.statusLabel).toBe('한도 소진')
  })

  it('shows exact credit balance instead of a 0% bar for exhausted credit_balance accounts', () => {
    const scopes = [
      scope('ollama-cloud', {
        providers: [{ id: 'ollama_cloud', display_name: 'Ollama Cloud' }],
        // A spent balance without a reset: the server blocks the account and looks again later.
        standing: standingOf('blocked_account', 'window', NOW + 900, 'masc'),
        windows: [
          window({
            window: { kind: 'provider_label', label: 'included credit period' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 300, remaining: 0 },
            resets_at: null,
          }),
        ],
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes), new Map(), NOW)
    const pool = view.pools[0]!
    expect(pool.status).toBe('exhausted')
    expect(pool.statusLabel).toBe('잔액 소진')
    expect(pool.accounts[0]!.isUsable).toBe(false)
    expect(pool.accounts[0]!.effectiveRemainingPct).toBeNull()
    expect(pool.primarySummary).toContain('잔액')
  })

  it('takes the recovery time from the server: the last rest to end, and none for a refused credential', () => {
    const scopes = [
      scope('both-spent', {
        // The server's end is the latest rest that holds the account.
        standing: standingOf('deferred', 'window', NOW + 5 * DAY),
        windows: [
          window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 2 * HOUR }),
          window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 5 * DAY }),
        ],
      }),
      scope('refused', {
        runtime_ids: ['ref.one'],
        standing: standingOf('blocked_account', 'credential'),
        windows: [
          window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + HOUR }),
        ],
      }),
    ]
    const refusedRt = runtime('ref.one', { credential_refused_at: NOW - 60 })
    const view = buildProviderPoolView(enrich(scopes, { runtimes: [refusedRt] }), new Map(), NOW)
    const both = view.pools.find((p) => p.accounts[0]!.scopeId === 'both-spent')!
    const ref = view.pools.find((p) => p.accounts[0]!.scopeId === 'refused')!
    expect(both.accounts[0]!.soonestRecoveryAt).toBe(NOW + 5 * DAY)
    expect(ref.accounts[0]!.soonestRecoveryAt).toBeNull()
    expect(formatRemainingPct(0.2)).toBe('<1%')
  })

  it('keeps provider prefix on multi-account silent entries', () => {
    const scopes = [
      scope('sc-1', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/1' },
        providers: [{ id: 'claude_code_11111111', display_name: 'claude_code_11111111' }],
        state: 'not_reported_since_start',
      }),
      scope('sc-2', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/2' },
        providers: [{ id: 'claude_code_22222222', display_name: 'claude_code_22222222' }],
        state: 'not_reported_since_start',
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes), new Map(), NOW)
    expect(view.silent.map((s) => s.label)).toEqual([
      'Claude Code · 계정 #1 · 로그인',
      'Claude Code · 계정 #2 · 로그인',
    ])
  })

  it('keeps resting 0-window accounts visible in pools and folds only usable 0-window accounts into silent', () => {
    const restingRt = runtime('quota.one', {
      provider: 'Quota Plan',
      provider_id: 'quota_plan',
      quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: NOW + 600 },
    })
    const okRt = runtime('local.one', {
      provider: 'Ollama Local',
      provider_id: 'ollama',
      is_local: true,
    })
    const scopes = [
      scope('resting-silent', {
        runtime_ids: ['quota.one'],
        standing: standingOf('deferred', 'window', NOW + 600),
        providers: [{ id: 'quota_plan', display_name: 'Quota Plan' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      scope('ok-silent', {
        runtime_ids: ['local.one'],
        providers: [{ id: 'ollama', display_name: 'Ollama Local' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]
    const view = buildProviderPoolView(enrich(scopes, { runtimes: [restingRt, okRt] }), new Map(), NOW)
    expect(view.pools.map((p) => p.title)).toEqual(['Quota Plan'])
    expect(view.pools[0]!.status).toBe('exhausted')
    expect(view.silent).toEqual([
      {
        scopeId: 'ok-silent',
        label: 'Ollama Local · API 키',
        memberLabel: 'Ollama Local',
        providerTitle: 'Ollama Local',
      },
    ])
  })
})

describe('requests running now', () => {
  const pool = (name: string, snapshot: ProviderAdmissionPool['snapshot']): ProviderAdmissionPool => ({
    pool: name,
    scope: 'process_endpoint_credential',
    runtime_ids: [`${name}-rt`],
    snapshot,
  })

  it('puts queued pools first, then the fullest, and unread pools last', () => {
    const view = poolView([
      pool('pool:1', { max_slots: 4, active: 1, available: 3, queue_length: 0 }),
      pool('pool:2', null),
      pool('pool:3', { max_slots: 2, active: 2, available: 0, queue_length: 3 }),
      pool('pool:4', { max_slots: 2, active: 2, available: 0, queue_length: 0 }),
    ])
    expect(view.rows.map((r) => r.pool)).toEqual(['pool:3', 'pool:4', 'pool:1', 'pool:2'])
    expect(view).toMatchObject({ active: 5, max: 8, queue: 3, unread: 1 })
    expect(view.rows.at(-1)).toEqual({ kind: 'unread', pool: 'pool:2', runtimeIds: ['pool:2-rt'] })
  })

  it('shows pools that run or wait at once and folds the ones with nothing to do', () => {
    const view = poolView([
      pool('pool:idle-a', { max_slots: 4, active: 0, available: 4, queue_length: 0 }),
      pool('pool:busy', { max_slots: 4, active: 1, available: 3, queue_length: 0 }),
      pool('pool:unread', null),
      pool('pool:waiting', { max_slots: 2, active: 0, available: 2, queue_length: 1 }),
      pool('pool:idle-b', { max_slots: 1, active: 0, available: 1, queue_length: 0 }),
    ])
    // An unread pool is not idle: its counts are unknown, so it stays in view.
    expect(view.busy.map((r) => r.pool)).toEqual(['pool:waiting', 'pool:busy', 'pool:unread'])
    expect(view.idle.map((r) => r.pool)).toEqual(['pool:idle-a', 'pool:idle-b'])
    expect(view.busy.length + view.idle.length).toBe(view.rows.length)
  })

  it('calls a pool running while a request runs in it, even with a queue behind it', () => {
    const states = poolView([
      pool('pool:full', { max_slots: 2, active: 2, available: 0, queue_length: 3 }),
      pool('pool:one', { max_slots: 4, active: 1, available: 3, queue_length: 0 }),
      pool('pool:waiting', { max_slots: 2, active: 0, available: 2, queue_length: 1 }),
      pool('pool:idle', { max_slots: 4, active: 0, available: 4, queue_length: 0 }),
      pool('pool:unread', null),
    ]).rows.map((row) => [row.pool, poolState(row)])
    expect(states).toEqual([
      ['pool:full', 'running'],
      ['pool:waiting', 'queued'],
      ['pool:one', 'running'],
      ['pool:idle', 'idle'],
      ['pool:unread', 'unread'],
    ])
  })
})
