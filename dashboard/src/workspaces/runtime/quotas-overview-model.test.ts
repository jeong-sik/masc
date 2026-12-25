import { describe, expect, it } from 'vitest'
import { OWN_LIMIT_WORDS } from './own-limit-words'
import { enrichQuotaScopes } from './quota-scope-view'
import {
  accountTitlesByScopeId,
  buildProviderPoolView,
  formatRemainingPct,
  humanRuntimeLabel,
  parseOfficialClient,
  windowLengthLabel,
} from './quotas-overview-model'
import type {
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeAssignment,
  RuntimeLaneSnapshot,
  RuntimeResolution,
} from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import { classifyQuotaScope, RESET_WITHOUT_OBSERVATION } from './types'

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
    max_output_tokens: null,
    is_local: false,
    quota_rest: null,
    account_fact_noted_at: null,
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
    account_fact_noted_at: null,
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
    accountEmails?: ReadonlyMap<string, string>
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

describe('provider pool grouping and human naming', () => {
  it('keeps account standing separate from the limits each model group has spent', () => {
    const limit = (index: number, value: number, short = false) => window({
      source: 'antigravity.usage',
      model_group: { index, count: 2 },
      window: { kind: short ? 'five_hour' : 'seven_day' },
      utilization: { unit: 'percent', value },
      resets_at: NOW + (short ? HOUR : DAY),
    })
    const weekly = limit(0, 100)
    const spare = limit(1, 50)
    const short = limit(1, 100, true)
    const blocked = scope('sample', {
      standing: standingOf('deferred', 'window', NOW + HOUR),
      windows: [spare, weekly, short],
    })
    const row = (item: ProviderUsageScope) =>
      buildProviderPoolView(enrich([item]), new Map(), NOW).pools[0]!.accounts[0]!
    expect(classifyQuotaScope(blocked, NOW).kind).toBe('exhausted_zero')
    expect(row(blocked)).toMatchObject({
      isUsable: false, effectiveRemainingPct: 0,
      soonestRecoveryAt: NOW + HOUR, bottleneckResetAt: NOW + HOUR,
    })
    const overlap = { ...blocked, windows: [
      weekly, limit(0, 100, true), { ...limit(1, 100), resets_at: NOW + 3 * HOUR },
    ], standing: standingOf('deferred', 'window', NOW + 3 * HOUR) }
    expect(row(overlap).bottleneckResetAt).toBe(NOW + 3 * HOUR)
    expect(row({ ...blocked, windows: [weekly, spare, { ...short, resets_at: null }] }).bottleneckResetAt)
      .toBeNull()
    expect(row({ ...blocked, windows: [weekly, spare, { ...short, resets_at: short.observed_at }] }))
      .toMatchObject({ bottleneckResetAt: null, soonestRecoveryAt: NOW + HOUR, effectiveRemainingPct: 0 })
    expect(row({ ...blocked, standing: standingOf('verified') }))
      .toMatchObject({ isUsable: true, effectiveRemainingPct: 0 })
    expect(classifyQuotaScope(blocked, NOW + HOUR).kind).toBe('subscription_zero')
    const open = scope('sample', { standing: standingOf('verified'), windows: [
      limit(0, 99), limit(0, 100, true), spare,
    ] })
    expect(classifyQuotaScope(open, NOW).kind).toBe('subscription_zero')
    expect(row(open).effectiveRemainingPct).toBe(50)
    expect(row(open).windows).toEqual(expect.arrayContaining([
      expect.objectContaining({ remainingPct: 1, blockedByGroup: true, isBottleneck: false }),
      expect.objectContaining({ remainingPct: 50, blockedByGroup: false, isBottleneck: true }),
    ]))
    expect(row({ ...open, windows: [spare] }).windows[0])
      .toMatchObject({ remainingPct: 50, blockedByGroup: false, isBottleneck: false })
    const rateHeld = row({ ...open, standing: standingOf('deferred', 'rate', NOW + 60) })
    expect(rateHeld).toMatchObject({
      isUsable: false, effectiveRemainingPct: 0, soonestRecoveryAt: NOW + 60,
      bottleneckLabel: null, bottleneckResetAt: null,
    })
    expect(rateHeld.windows).toContainEqual(
      expect.objectContaining({ remainingPct: 50, isBottleneck: false, blockedByGroup: false }),
    )
    expect(row({ ...open, windows: [weekly] }).effectiveRemainingPct).toBeNull()
    expect(classifyQuotaScope({ ...open, windows: [weekly, { ...short, model_group: null }] }, NOW).kind)
      .toBe('subscription_zero')
    expect(classifyQuotaScope({ ...open, windows: [weekly, { ...short, observed_at: NOW - 1 }] }, NOW).kind)
      .toBe('subscription_zero')
    const legacy = (w: ProviderUsageWindow) => ({ ...w, model_group: null })
    expect(row({ ...blocked, windows: [legacy(weekly), legacy(short)] }).bottleneckResetAt)
      .toBe(NOW + HOUR)
    expect(row({ ...blocked, windows: [legacy(weekly), { ...legacy(short), resets_at: NOW - HOUR }] })
      .bottleneckResetAt).toBeNull()
    expect(classifyQuotaScope({ ...open, windows: [legacy(weekly), legacy(short)] }, NOW).kind)
      .toBe('exhausted_zero')
    expect(classifyQuotaScope({ ...open, windows: [legacy(weekly), legacy(spare)] }, NOW).kind)
      .toBe('subscription_zero')
  })

  it('distinguishes nearly full and nearly empty limits from exact endpoints', () => {
    expect([0, 0.2, 0.8, 1, 99, 99.2, 99.8, 100].map(formatRemainingPct))
      .toEqual(['0%', '<1%', '<1%', '1%', '99%', '>99%', '>99%', '100%'])
  })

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
    const emails = new Map([
      ['claude_code_ac22c1f2', 'alice@example.com'],
    ])
    const enriched = enrich(scopes, { accountEmails: emails })
    const view = buildProviderPoolView(enriched, emails, NOW)

    expect(view.pools).toHaveLength(1)
    const cc = view.pools[0]!
    expect(cc.title).toBe('Claude Code')
    expect(cc.status).toBe('partial')
    expect([cc.usableCount, cc.totalCount]).toEqual([2, 3])
    expect(cc.primarySummary).toContain('89%–92%')
    expect(cc.timingLabel).toContain('다음 충원')

    // Usable accounts first (89%, then 92%), exhausted account last; unnamed accounts number sequentially across active + silent.
    expect(cc.accounts.map((a) => a.scopeId)).toEqual(['s2', 's3', 's1'])
    expect(cc.accounts[0]!.label).toBe('alice@example.com')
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
    // in `제공자별 한도` / `silent` and `humanRuntimeLabel` (`토큰 · 24시간`).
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
      ['s2', 'claude_code_ac22c1f2.claude-opus', 'Claude Code (alice@example.com) · claude-opus'],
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

  it('numbers accounts without a name of their own only when there are several', () => {
    const login = (id: string, display: string) => scope(id, {
      credential_source: { kind: 'official_client_home', client: 'claude-code', home: `/home/op/.${id}` },
      runtime_ids: [`${id}.claude-opus`],
      providers: [{ id, display_name: display }],
      state: 'not_reported_since_start',
      windows: [],
    })
    const titles = (...scopes: readonly ProviderUsageScope[]) => {
      const byScope = accountTitlesByScopeId(enrich(scopes), new Map())
      return scopes.map(({ scope_id }) => byScope.get(scope_id))
    }
    const [first, second, named] = [login('first', 'Claude Code'), login('second', 'Claude Code'), login('named', 'Team')]
    expect(titles(first, named)).toEqual([titles(first)[0], 'Claude Code (Team)'])
    expect(new Set(titles(first, second, named)).size).toBe(3)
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

  it('names every reason once when no account of a provider can be used', () => {
    const home = (n: number, standing: ProviderUsageScope['standing']) => scope(`cc${n}`, {
      standing,
      credential_source: { kind: 'official_client_home', client: 'claude-code', home: `/home/op/.claude-${n}` },
      providers: [{ id: `claude_code_aaaa000${n}`, display_name: `claude_code_aaaa000${n}` }],
      windows: [],
    })
    const [pool] = buildProviderPoolView(enrich([
      home(1, standingOf('blocked_account', 'credential')),
      home(2, standingOf('deferred', 'connection', NOW + 60)),
      home(3, standingOf('deferred', 'connection', NOW + 90)),
    ]), new Map(), NOW).pools
    expect(pool!.status).toBe('exhausted')
    const [refused, resting] = pool!.accounts.map((account) => account.statusLabel).filter((label, i, all) => all.indexOf(label) === i)
    expect(pool!.primarySummary.split(', ').sort()).toEqual([refused, resting].sort())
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

  it('says no value for a window whose reset passed with no report since, whatever its unit, and dates every window (RFC quotas D5-3)', () => {
    const SPEND = { kind: 'provider_label', label: 'monthly spend' } as const
    const scopes = [
      scope('api', {
        standing: standingOf('verified'),
        windows: [
          // Read before their reset: 90% and $40 of the old windows.
          window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 90 }, resets_at: NOW - HOUR, observed_at: NOW - 2 * HOUR }),
          window({ window: SPEND, utilization: { unit: 'usd', value: 40, limit: 100 }, resets_at: NOW - DAY, observed_at: NOW - 2 * DAY }),
          // Read after its reset passed: the reading is of the new window.
          window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 20 }, resets_at: NOW - 60, observed_at: NOW - 30 }),
        ],
      }),
    ]
    const chips = buildProviderPoolView(enrich(scopes), new Map(), NOW).pools[0]!.accounts[0]!.windows
    const byLabel = new Map(chips.map((chip) => [chip.label, chip]))
    expect(byLabel.get(windowLengthLabel({ kind: 'five_hour' })))
      .toMatchObject({ kind: 'reset_elapsed', text: RESET_WITHOUT_OBSERVATION, observedAt: NOW - 2 * HOUR })
    expect(byLabel.get(windowLengthLabel(SPEND)))
      .toMatchObject({ kind: 'reset_elapsed', text: RESET_WITHOUT_OBSERVATION, observedAt: NOW - 2 * DAY })
    expect(byLabel.get(windowLengthLabel({ kind: 'seven_day' })))
      .toMatchObject({ kind: 'gating_pct', remainingPct: 80, observedAt: NOW - 30 })
    // The open window is the one the row's gauge reads.
    expect(buildProviderPoolView(enrich(scopes), new Map(), NOW).pools[0]!.accounts[0]!.summaryObserved).toEqual({ at: NOW - 30, lastBeforeReset: false })
  })

  it('waits on an observation only when a window that gates calls reset unread, and keeps a credit account a credit account', () => {
    const SPEND = { kind: 'provider_label', label: 'API key credit limit' } as const
    const OVERAGE = { kind: 'provider_label', label: 'overage credits' } as const
    const capped = scope('router', {
      standing: standingOf('verified'),
      windows: [window({ window: SPEND, utilization: { unit: 'usd', value: 40, limit: 100 }, resets_at: NOW - DAY, observed_at: NOW - 2 * DAY })],
    })
    expect(buildProviderPoolView(enrich([capped]), new Map(), NOW).pools[0]!.accounts[0]!).toMatchObject({
      status: 'reset_ready',
      statusLabel: '관측 대기',
      summaryText: RESET_WITHOUT_OBSERVATION,
      // Its only window is not shown: the row says when it was last read.
      summaryObserved: { at: NOW - 2 * DAY, lastBeforeReset: true },
    })
    // Both plan windows spent, calls go on overage; the overage window aged
    // out. It does not gate calls, so the account does not wait on it.
    const onOverage = scope('claude', {
      standing: standingOf('verified'),
      windows: [
        window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + HOUR }),
        window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW + DAY }),
        window({ window: OVERAGE, utilization: { unit: 'credit_overage', in_use: true }, role: 'counts_other_use', resets_at: NOW - HOUR, observed_at: NOW - 2 * HOUR }),
      ],
    })
    expect(buildProviderPoolView(enrich([onOverage]), new Map(), NOW).pools[0]!.accounts[0]!).toMatchObject({
      status: 'credit',
      statusLabel: '추가 크레딧',
      summaryText: RESET_WITHOUT_OBSERVATION,
    })
    // The drawer's flag line reads the aged-out overage as the badge does:
    // enabled, not known in use.
    expect(enrich([onOverage])[0]!.creditFlags).toEqual(['추가 크레딧 활성'])
    // Ollama's included allowance gates calls while the purchased balance is
    // empty. The allowance aged out: the empty purchased balance does not say
    // the account has nothing.
    const ollama = scope('ollama', {
      standing: standingOf('verified'),
      windows: [
        window({ window: { kind: 'provider_label', label: 'included credit period' }, utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 5 }, resets_at: NOW - HOUR, observed_at: NOW - 2 * HOUR }),
        window({ window: { kind: 'provider_label', label: 'purchased credit balance' }, utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 0 }, role: 'counts_other_use', resets_at: null, observed_at: NOW - 2 * HOUR }),
      ],
    })
    expect(buildProviderPoolView(enrich([ollama]), new Map(), NOW).pools[0]!.accounts[0]!).toMatchObject({
      status: 'reset_ready',
      statusLabel: '관측 대기',
      summaryText: RESET_WITHOUT_OBSERVATION,
    })
    // In one Claude Code pool: a credit row with no amount left to show
    // adds nothing to the pool's summary; a row waiting on a reset is counted.
    const claudeHome = (n: number, id: string, windows: ProviderUsageScope['windows']) => scope(`cc${n}`, {
      standing: standingOf('verified'),
      credential_source: { kind: 'official_client_home', client: 'claude-code', home: `/home/op/.claude-${n}` },
      providers: [{ id, display_name: id }],
      windows,
    })
    const claudePool = buildProviderPoolView(enrich([
      claudeHome(1, 'claude_code_aaaa0001', onOverage.windows),
      claudeHome(2, 'claude_code_aaaa0002', [
        window({ window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, resets_at: NOW - HOUR, observed_at: NOW - 2 * HOUR }),
      ]),
    ]), new Map(), NOW).pools
    expect(claudePool).toHaveLength(1)
    expect(claudePool[0]!.primarySummary).toBe(`${RESET_WITHOUT_OBSERVATION} 1`)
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
    const refusedRt = runtime('ref.one', { account_fact_noted_at: NOW - 60 })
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

describe('display-only usage provenance', () => {
  const meter = window({
    source: 'opencode_go.usage', role: 'unclassified_limit',
    window: { kind: 'provider_label', label: 'monthly' },
    utilization: { unit: 'percent', value: 100 }, observed_at: NOW - 300,
  })
  const row = (windows: ProviderUsageWindow[]) =>
    buildProviderPoolView(enrich([scope('go', { windows })]), new Map(), NOW).pools[0]!.accounts[0]!

  it('timestamps the named meter only when the summary uses standing alone', () => {
    const account = row([meter])
    expect(account.summaryText).toBe('')
    expect(account.windows[0]).toMatchObject({ observedAt: NOW - 300, meter: { remainingPct: 0 } })
    expect(account.summaryObserved).toBeNull()
  })

  it('uses the observation of the displayed note, excluding older named meters', () => {
    const note = window({ role: 'counts_other_use', observed_at: NOW - 30 })
    const account = row([meter, note])
    expect(account.summaryText).toContain('40%')
    expect(account.summaryObserved).toEqual({ at: NOW - 30, lastBeforeReset: false })
  })

  it('numbers accounts that share a login, and exposes the window displayLabel without re-parsing', () => {
    const scopes = [
      scope('cc-a', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/a' },
        providers: [{ id: 'cc_a', display_name: 'cc_a' }],
        windows: [
          window({
            limit_id: 'tier_a',
            window: { kind: 'own_limit', limit: 'SEVEN_DAY_EXTRA', label: 'seven_day_overage_included' },
            utilization: { unit: 'percent', value: 20 },
          }),
          window({
            limit_id: 'tier_b',
            window: { kind: 'own_limit', limit: 'SEVEN_DAY_EXTRA', label: 'seven_day_overage_included' },
            utilization: { unit: 'percent', value: 40 },
          }),
        ],
      }),
      scope('cc-b', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/b' },
        providers: [{ id: 'cc_b', display_name: 'cc_b' }],
        windows: [window({ utilization: { unit: 'percent', value: 10 } })],
      }),
      scope('cc-c', {
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/c' },
        providers: [{ id: 'cc_c', display_name: 'cc_c' }],
        windows: [window({ utilization: { unit: 'percent', value: 15 } })],
      }),
    ]
    const accountEmails = new Map([
      ['cc_a', 'alice@example.com'],
      ['cc_b', 'alice@example.com'],
      ['cc_c', 'solo@example.com'],
    ])
    const view = buildProviderPoolView(enrich(scopes, { accountEmails }), accountEmails, NOW)
    const accounts = view.pools[0]!.accounts
    const byId = new Map(accounts.map((acc) => [acc.scopeId, acc]))

    expect(byId.get('cc-a')).toMatchObject({
      label: 'alice@example.com #1',
      bottleneckLabel: 'seven_day_overage_included (tier_b)',
      bottleneckDisplayLabel: `${OWN_LIMIT_WORDS.SEVEN_DAY_EXTRA.ko} (tier_b)`,
    })
    expect(byId.get('cc-b')?.label).toBe('alice@example.com #2')
    expect(byId.get('cc-c')?.label).toBe('solo@example.com')
  })
})
