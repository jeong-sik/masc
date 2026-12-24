import { describe, expect, it } from 'vitest'
import {
  analyzeWindowBurn,
  computeScopeImpact,
  credentialSourceLabel,
  decodeRuntimeMetrics24h,
  enrichQuotaScopes,
  formatDurationKo,
  summarizeScopeHistory,
} from './quota-scope-view'
import type {
  ProviderUsageHistoryResponse,
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeAssignment,
  RuntimeLaneSnapshot,
  RuntimeResolution,
  SetupAccountEmail,
} from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import { tokenTotals } from './quotas-tokens-model'

const NOW = 1_795_760_000

function makeWindow(overrides: Partial<ProviderUsageWindow> = {}): ProviderUsageWindow {
  return {
    limit_id: null,
    window: { kind: 'five_hour' },
    utilization: { unit: 'fraction', value: 0.4 },
    resets_at: NOW + 3600,
    observed_at: NOW - 60,
    source: 'claude_code.rate_limit_event',
    role: 'gates_model_calls',
    ...overrides,
  }
}

function makeScope(overrides: Partial<ProviderUsageScope> = {}): ProviderUsageScope {
  return {
    scope: 'provider:claude_a',
    scope_id: 'scope-claude-a',
    credential_source: { kind: 'provider_row', provider: 'claude_a' },
    runtime_ids: [],
    credential_state: 'configured',
    providers: [{ id: 'claude_a', display_name: 'Claude · A' }],
    standing: UNVERIFIED,
    account_fact_noted_at: null,
    state: 'reported',
    windows: [makeWindow()],
    ...overrides,
  }
}

describe('quota-scope-view', () => {
  it('does not count down to a reset that preceded the spent observation', () => {
    const burn = analyzeWindowBurn(makeWindow({
      utilization: { unit: 'fraction', value: 1 },
      resets_at: NOW - 120,
      observed_at: NOW - 60,
    }), NOW)
    expect(burn).toMatchObject({
      spent: true, resetsAtSec: null, remainingToResetSec: null, windowStartSec: null,
    })
  })

  it('computes elapsed time from window start to the last observation for a spent 5h window with resets_at', () => {
    // 5h = 18000s. Reset in 3h (10800s) -> window started 2h (7200s) ago.
    // Observed spent 18m (1080s) ago -> elapsed before cutoff = 7200 - 1080 = 6120s (1h 42m).
    const burn = analyzeWindowBurn(
      makeWindow({
        window: { kind: 'five_hour' },
        utilization: { unit: 'fraction', value: 1.0 },
        resets_at: NOW + 10_800,
        observed_at: NOW - 1080,
      }),
      NOW,
    )
    expect(burn.spent).toBe(true)
    expect(burn.durationSec).toBe(18_000)
    expect(burn.windowStartSec).toBe(NOW - 7200)
    expect(burn.elapsedSinceStartSec).toBe(6120)
    expect(formatDurationKo(burn.elapsedSinceStartSec!)).toBe('1시간 42분')
    expect(burn.projectedTotalSec).toBeNull()
  })

  it('computes active burn pace projection only when utilization >= 5% and elapsed >= 60s', () => {
    // 7d = 604800s. Window started 2d (172800s) ago, currently 50% used -> projected 4d (345600s).
    const burn = analyzeWindowBurn(
      makeWindow({
        window: { kind: 'seven_day' },
        utilization: { unit: 'percent', value: 50 },
        resets_at: NOW + 5 * 86_400,
        observed_at: NOW,
      }),
      NOW,
    )
    expect(burn.spent).toBe(false)
    expect(burn.elapsedSinceStartSec).toBe(2 * 86_400)
    expect(burn.projectedTotalSec).toBe(4 * 86_400)
    expect(formatDurationKo(burn.projectedTotalSec!)).toBe('4일')

    const tooEarly = analyzeWindowBurn(
      makeWindow({
        window: { kind: 'five_hour' },
        utilization: { unit: 'percent', value: 2 },
        resets_at: NOW + 17_900,
        observed_at: NOW,
      }),
      NOW,
    )
    expect(tooEarly.projectedTotalSec).toBeNull()
  })

  it('decodes runtime metrics and totals the 24-hour calls of every runtime', () => {
    expect(decodeRuntimeMetrics24h({}).state).toBe('unavailable')
    expect(decodeRuntimeMetrics24h({ history: { state: 'unavailable', decision_read: { cause: 'directory_unavailable' } } })).toEqual({
      state: 'unavailable',
      reason: 'directory_unavailable',
    })

    const decoded = decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        observed_at: NOW,
        attributed_entries: 45,
        unattributed_entries: 3,
        runtimes: [
          {
            runtime_id: 'claude_a.sonnet',
            entry_count: 30,
            success_count: 28,
            error_count: 2,
            total_tool_calls: 50,
            total_input_tokens: 120_000,
            total_output_tokens: 10_000,
            total_cache_read_tokens: 90_000,
            total_cost_usd: 0,
            p50_latency_ms: 1200,
            p95_latency_ms: 3400,
          },
          {
            runtime_id: 'claude_a.haiku',
            entry_count: 10,
            success_count: 10,
            error_count: 0,
            total_tool_calls: 8,
            total_input_tokens: 20_000,
            total_output_tokens: 3_000,
            total_cache_read_tokens: null,
            total_cost_usd: null,
            p50_latency_ms: 400,
            p95_latency_ms: 800,
          },
          {
            runtime_id: 'glm.glm-5-4',
            entry_count: 5,
            success_count: 5,
            error_count: 0,
            total_tool_calls: 2,
            total_input_tokens: null,
            total_output_tokens: null,
            total_cache_read_tokens: null,
            total_cost_usd: null,
            p50_latency_ms: 900,
            p95_latency_ms: 1500,
          },
        ],
      },
    })
    expect(decoded.state).toBe('ready')

    const totals = tokenTotals(decoded.state === 'ready' ? decoded.runtimes : [])
    expect(totals.turns).toBe(45)
    expect(totals.input).toBe(140_000)
    expect(totals.costUsd).toBe(0)
  })

  it('summarizes scope history exhausted days and peak utilization', () => {
    const history: ProviderUsageHistoryResponse = {
      state: 'ready',
      days: 14,
      generated_at: NOW,
      sampling: 'latest_provider_report_per_utc_day',
      unreadable_reports: 0,
      reported_no_windows: [],
      undecodable_points: 0,
      points: [
        {
          scope_id: 'scope-claude-a',
          source: 'claude_code.rate_limit_event',
          kind: 'seven_day',
          limit_id: null,
          observed_at: 1_795_500_000,
          resets_at: 1_796_000_000,
          utilization: { unit: 'fraction', value: 0.62 },
        },
        {
          scope_id: 'scope-claude-a',
          source: 'claude_code.rate_limit_event',
          kind: 'seven_day',
          limit_id: null,
          observed_at: 1_795_600_000,
          resets_at: 1_796_000_000,
          utilization: { unit: 'fraction', value: 1.0 },
        },
        {
          scope_id: 'scope-other',
          source: 'zai.quota_limit',
          kind: 'five_hour',
          limit_id: null,
          observed_at: 1_795_600_000,
          resets_at: null,
          utilization: { unit: 'percent', value: 12 },
        },
      ],
    }

    const summary = summarizeScopeHistory(makeScope(), history)
    expect(summary).not.toBeNull()
    expect(summary!.days).toBe(14)
    expect(summary!.observedDays).toBe(2)
    expect(summary!.exhaustedDays).toBe(1)
    expect(summary!.peakPct).toBe(100)
    expect(summary!.points).toHaveLength(2)
  })

  it('filters by group/resting/search and sorts by utilization, reset time, and 24h calls', () => {
    const scopes: ProviderUsageScope[] = [
      makeScope({
        scope: 'provider:claude_exhausted',
        scope_id: 's1',
        runtime_ids: ['claude_exhausted.opus'],
        providers: [{ id: 'claude_exhausted', display_name: 'Claude · Exhausted' }],
        standing: standingOf('deferred', 'window', NOW + 7200),
        windows: [makeWindow({ utilization: { unit: 'fraction', value: 1.0 }, resets_at: NOW + 7200 })],
      }),
      makeScope({
        scope: 'provider:codex_b',
        scope_id: 's2',
        credential_source: { kind: 'env', name: 'CODEX_B_API_KEY' },
        runtime_ids: ['codex_b.gpt'],
        providers: [{ id: 'codex_b', display_name: 'Codex · B' }],
        windows: [makeWindow({ utilization: { unit: 'percent', value: 25 }, resets_at: NOW + 1800 })],
      }),
      makeScope({
        scope: 'provider:glm',
        scope_id: 's3',
        providers: [{ id: 'glm', display_name: 'Z.AI GLM' }],
        windows: [makeWindow({ utilization: { unit: 'percent', value: 60 }, resets_at: NOW + 3600 })],
      }),
      makeScope({
        scope: 'provider:vibe',
        scope_id: 's4',
        providers: [{ id: 'vibe', display_name: 'Mistral Vibe' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]
    const lanes: RuntimeLaneSnapshot[] = [
      { id: 'pool-a', declared: true, runtime_ids: ['codex_b.gpt', 'glm.glm-5-4'], order: 'fixed' },
    ]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'wkbl-data', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'pool-a' } },
    ]
    const runtimes: RuntimeResolution[] = [
      {
        id: 'codex_b.gpt',
        provider: 'Codex · B',
        provider_id: 'codex_b',
        model: 'gpt',
        model_table_id: 'gpt',
        effective_max_context: 200_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'claude_exhausted.opus',
        provider: 'Claude · Exhausted',
        provider_id: 'claude_exhausted',
        model: 'opus',
        model_table_id: 'opus',
        effective_max_context: 200_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        quota_rest: { cause: 'usage_read', reset_stated: true, until: NOW + 7200 },
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
    ]
    const accountEmails = new Map<string, SetupAccountEmail>([
      ['codex_b', { integration_id: 'codex_b', state: 'read', email: 'ops-b@example.com', plan: ['plus'] }],
    ])

    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails,
      runtimes,
      lanes,
      assignments,
      history: null,
      nowUnix: NOW,
    })

    // Impact mapping
    const impact = computeScopeImpact(enriched[1]!.scopeRuntimes, lanes, assignments)
    expect(impact).toEqual({
      runtimeIds: ['codex_b.gpt'],
      laneIds: ['pool-a'],
      keepers: ['wkbl-data'],
    })
  })

  it('keeps hybrid credits, overage, multi-currency balances, and configured API keys usable while hiding unusable scopes', () => {
    const scopes: ProviderUsageScope[] = [
      // Hybrid Codex: 5h spent (100%) + 2500.75 credits remaining -> USABLE credit
      makeScope({
        scope: 'provider:codex',
        scope_id: 's-codex',
        credential_state: 'client_managed',
        providers: [{ id: 'codex', display_name: 'Codex' }],
        windows: [
          makeWindow({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW + 3600 }),
          makeWindow({
            window: { kind: 'provider_label', label: 'credit balance' },
            utilization: { unit: 'credit_balance', currency: 'credits', total: null, remaining: 2500.75 },
            resets_at: null,
            role: 'counts_other_use',
            source: 'codex.account_rate_limits_read',
          }),
        ],
      }),
      // DeepSeek multi-currency: USD 0.00 + CNY 50.00 -> USABLE credit (CNY 50.00)
      makeScope({
        scope: 'provider:deepseek',
        scope_id: 's-deepseek',
        credential_state: 'configured',
        providers: [{ id: 'deepseek', display_name: 'DeepSeek' }],
        windows: [
          makeWindow({
            limit_id: 'USD',
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 0 },
            resets_at: null,
            source: 'deepseek.balance',
          }),
          makeWindow({
            limit_id: 'CNY',
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: null, remaining: 50 },
            resets_at: null,
            source: 'deepseek.balance',
          }),
        ],
      }),
      // OpenRouter: $74.75 / $100.00 -> USABLE credit
      makeScope({
        scope: 'provider:openrouter',
        scope_id: 's-openrouter',
        credential_state: 'configured',
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 100, remaining: 74.75 },
            resets_at: null,
            role: 'counts_other_use',
            source: 'openrouter.credits',
          }),
        ],
      }),
      // Claude Code: 5h spent + overage active -> USABLE overage
      makeScope({
        scope: 'provider:claude_overage',
        scope_id: 's-claude-ov',
        credential_state: 'client_managed',
        providers: [{ id: 'claude_overage', display_name: 'Claude Overage' }],
        windows: [
          makeWindow({ utilization: { unit: 'fraction', value: 1.0 }, resets_at: NOW + 3600 }),
          makeWindow({
            window: { kind: 'provider_label', label: 'overage credits' },
            utilization: { unit: 'credit_overage', in_use: true },
            resets_at: null,
            role: 'counts_other_use',
          }),
        ],
      }),
      // OpenAI API key configured (no provider balance API) -> USABLE api_ready
      makeScope({
        scope: 'provider:openai',
        scope_id: 's-openai',
        credential_state: 'configured',
        providers: [{ id: 'openai', display_name: 'OpenAI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      // Missing API key: the server blocks the account (key_missing)
      makeScope({
        scope: 'provider:xai',
        scope_id: 's-xai',
        credential_state: 'missing',
        standing: standingOf('blocked_account', 'key_missing'),
        providers: [{ id: 'xai', display_name: 'xAI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      // OpenRouter zero credit: the server blocks the account (window)
      makeScope({
        scope: 'provider:openrouter_empty',
        scope_id: 's-or-empty',
        credential_state: 'configured',
        // A spent balance without a reset: the server blocks the account and looks again later.
        standing: standingOf('blocked_account', 'window', NOW + 900, 'masc'),
        providers: [{ id: 'openrouter_empty', display_name: 'OpenRouter Empty' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 0 },
            resets_at: null,
            role: 'counts_other_use',
            source: 'openrouter.credits',
          }),
        ],
      }),
    ]

    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: new Map(),
      runtimes: [],
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })

    const byId = new Map(enriched.map((e) => [e.primaryProviderId, e]))
    expect(byId.get('codex')!.usability).toEqual({ kind: 'usable_credit' })
    expect(byId.get('codex')!.classification.badge).toBe('2,500.75 credits')
    expect(byId.get('deepseek')!.usability).toEqual({ kind: 'usable_credit' })
    expect(byId.get('deepseek')!.classification.badge).toBe('CNY 50.00')
    expect(byId.get('openrouter')!.usability).toEqual({ kind: 'usable_credit' })
    expect(byId.get('openrouter')!.creditHighlights).toEqual(['$74.75 / $100.00'])
    expect(byId.get('claude_overage')!.usability).toEqual({ kind: 'usable_overage', inUse: true })
    expect(byId.get('openai')!.usability).toEqual({ kind: 'usable_api_unreported' })
    expect(byId.get('openai')!.apiUnreportedKind).toBe('balance_unreported')
    expect(byId.get('xai')!.usability).toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'key_missing') })
    expect(byId.get('openrouter_empty')!.usability)
      .toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'window', NOW + 900, 'masc') })
  })

  it('handles counts_other_use, unclassified_limit, key caps, cumulative spend, Kimi booster, Ollama reset, and honest credential kinds', () => {
    const runtimes: RuntimeResolution[] = [
      {
        id: 'local_token.qwen',
        provider: 'Local Token Ollama',
        provider_id: 'local_token',
        model: 'qwen',
        model_table_id: 'qwen',
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: true,
        is_default: false,
        credential_state: 'configured',
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'mixed_bad.a',
        provider: 'Mixed Bad',
        provider_id: 'mixed_bad',
        model: 'a',
        model_table_id: 'a',
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'missing',
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'mixed_bad.b',
        provider: 'Mixed Bad',
        provider_id: 'mixed_bad',
        model: 'b',
        model_table_id: 'b',
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'unconfigured',
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'auth_refused.m',
        provider: 'Auth Refused',
        provider_id: 'auth_refused',
        model: 'm',
        model_table_id: 'm',
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'configured',
        account_fact_noted_at: NOW - 30,
        quota_rest: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'expired_rest.m',
        provider: 'Expired Rest',
        provider_id: 'expired_rest',
        model: 'm',
        model_table_id: 'm',
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'configured',
        quota_rest: { cause: 'provider_quota_refused', until: NOW - 10, reset_stated: true },
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
    ]

    const scopes: ProviderUsageScope[] = [
      // 1. OpenRouter $0 credits + free_model_daily_requests (counts_other_use) -> the server blocks the account
      makeScope({
        scope: 'provider:or_dead',
        scope_id: 'or_dead',
        credential_state: 'configured',
        standing: standingOf('blocked_account', 'window', NOW + 900, 'masc'),
        providers: [{ id: 'or_dead', display_name: 'OpenRouter Dead' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 0 },
            role: 'counts_other_use',
            resets_at: null,
            source: 'openrouter.credits',
          }),
          makeWindow({
            window: { kind: 'provider_label', label: 'free_model_daily_requests' },
            utilization: { unit: 'fraction', value: 0.1 },
            role: 'counts_other_use',
            resets_at: null,
            source: 'openrouter.key',
          }),
        ],
      }),
      // 2. Z.AI: 5h 4% gating + 100% counts_other_use + 100% unclassified_limit -> USABLE with maxPct = 4
      makeScope({
        scope: 'provider:zai_ok',
        scope_id: 'zai_ok',
        credential_state: 'configured',
        providers: [{ id: 'zai_ok', display_name: 'Z.AI' }],
        windows: [
          makeWindow({ utilization: { unit: 'percent', value: 4 }, role: 'gates_model_calls' }),
          makeWindow({ utilization: { unit: 'percent', value: 100 }, role: 'counts_other_use' }),
          makeWindow({ utilization: { unit: 'percent', value: 100 }, role: 'unclassified_limit' }),
        ],
      }),
      // 3. OpenRouter /key cumulative spend only (limit: null) -> api_ready (spend_only), NOT credits
      makeScope({
        scope: 'provider:or_spend',
        scope_id: 'or_spend',
        credential_state: 'configured',
        providers: [{ id: 'or_spend', display_name: 'OpenRouter Spend' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'key spend' },
            utilization: { unit: 'usd', value: 42.5, limit: null },
            role: 'counts_other_use',
            resets_at: null,
            source: 'openrouter.key',
          }),
        ],
      }),
      // 4. OpenRouter org $100 + key cap $5 remaining -> badge shows tighter $5.00 남음
      makeScope({
        scope: 'provider:or_cap',
        scope_id: 'or_cap',
        credential_state: 'configured',
        providers: [{ id: 'or_cap', display_name: 'OpenRouter Capped' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'account credit balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 100, remaining: 100 },
            role: 'counts_other_use',
            resets_at: null,
            source: 'openrouter.credits',
          }),
          makeWindow({
            window: { kind: 'provider_label', label: 'key spend' },
            utilization: { unit: 'usd', value: 45, limit: 50 },
            role: 'gates_model_calls',
            resets_at: null,
            source: 'openrouter.key',
          }),
        ],
      }),
      // 5. Kimi 5h 100% + display-only booster credit -> the server defers the account until the window resets
      makeScope({
        scope: 'provider:kimi_spent',
        scope_id: 'kimi_spent',
        credential_state: 'configured',
        standing: standingOf('deferred', 'window', NOW + 3600),
        providers: [{ id: 'kimi_spent', display_name: 'Kimi' }],
        windows: [
          makeWindow({ utilization: { unit: 'percent', value: 100 }, role: 'gates_model_calls', source: 'kimi_coding.usages' }),
          makeWindow({
            window: { kind: 'provider_label', label: 'booster credit balance' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: 100, remaining: 50 },
            role: 'display_only_credit',
            resets_at: null,
            source: 'kimi_coding.usages',
          }),
        ],
      }),
      // 5b. Display-only booster classification is driven by typed role, never by window label text
      makeScope({
        scope: 'provider:kimi_renamed',
        scope_id: 'kimi_renamed',
        credential_state: 'configured',
        standing: standingOf('deferred', 'window', NOW + 3600),
        providers: [{ id: 'kimi_renamed', display_name: 'Kimi Renamed' }],
        windows: [
          makeWindow({ utilization: { unit: 'percent', value: 100 }, role: 'gates_model_calls', source: 'kimi_coding.usages' }),
          makeWindow({
            window: { kind: 'provider_label', label: 'renamed promo wallet' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: 100, remaining: 50 },
            role: 'display_only_credit',
            resets_at: null,
            source: 'kimi_coding.usages',
          }),
        ],
      }),
      makeScope({
        scope: 'provider:booster_label_bypass',
        scope_id: 'booster_label_bypass',
        credential_state: 'configured',
        providers: [{ id: 'booster_label_bypass', display_name: 'Booster Label Bypass' }],
        windows: [
          makeWindow({ utilization: { unit: 'percent', value: 100 }, role: 'gates_model_calls', source: 'kimi_coding.usages' }),
          makeWindow({
            window: { kind: 'provider_label', label: 'booster credit balance' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: 100, remaining: 50 },
            role: 'counts_other_use',
            resets_at: null,
            source: 'kimi_coding.usages',
          }),
        ],
      }),
      // 6. Ollama Cloud credit plan: included $0 whose reset already passed + purchased $0 -> USABLE
      makeScope({
        scope: 'provider:ollama_reset',
        scope_id: 'ollama_reset',
        credential_state: 'configured',
        providers: [{ id: 'ollama_reset', display_name: 'Ollama Cloud' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'included credit' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 0 },
            role: 'gates_model_calls',
            observed_at: NOW - 600,
            resets_at: NOW - 60,
            source: 'ollama.balance',
          }),
          makeWindow({
            window: { kind: 'provider_label', label: 'purchased credit' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 0 },
            role: 'counts_other_use',
            resets_at: null,
            source: 'ollama.balance',
          }),
        ],
      }),
      // 7. Honest credential kinds: local with token, client_managed, person_scoped, mixed missing+unconfigured, auth_refused, expired_rest
      makeScope({
        scope: 'provider:local_token',
        scope_id: 'local_token',
        runtime_ids: ['local_token.qwen'],
        credential_state: 'configured',
        providers: [{ id: 'local_token', display_name: 'Local Token Ollama' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'provider:cli_unrep',
        scope_id: 'cli_unrep',
        credential_state: 'client_managed',
        providers: [{ id: 'cli_unrep', display_name: 'Claude CLI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'provider:person_unrep',
        scope_id: 'person_unrep',
        credential_state: 'person_scoped',
        providers: [{ id: 'person_unrep', display_name: 'Multi Account Provider' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      // The server sends the best state of the account's runtimes (missing over unconfigured).
      makeScope({
        scope: 'provider:mixed_bad',
        scope_id: 'mixed_bad',
        runtime_ids: ['mixed_bad.a', 'mixed_bad.b'],
        credential_state: 'missing',
        standing: standingOf('blocked_account', 'key_missing'),
        providers: [{ id: 'mixed_bad', display_name: 'Mixed Bad' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'provider:auth_refused',
        scope_id: 'auth_refused',
        runtime_ids: ['auth_refused.m'],
        credential_state: 'configured',
        standing: standingOf('blocked_account', 'credential'),
        providers: [{ id: 'auth_refused', display_name: 'Auth Refused' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'provider:expired_rest',
        scope_id: 'expired_rest',
        runtime_ids: ['expired_rest.m'],
        credential_state: 'configured',
        providers: [{ id: 'expired_rest', display_name: 'Expired Rest' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      // 8. Currency alias canonicalization: RMB + CNY merged cleanly
      makeScope({
        scope: 'provider:ds_rmb',
        scope_id: 'ds_rmb',
        credential_state: 'configured',
        providers: [{ id: 'ds_rmb', display_name: 'DeepSeek RMB' }],
        windows: [
          makeWindow({
            window: { kind: 'provider_label', label: 'balance' },
            utilization: { unit: 'credit_balance', currency: 'RMB', total: null, remaining: 30 },
            resets_at: null,
          }),
          makeWindow({
            window: { kind: 'provider_label', label: 'balance2' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: null, remaining: 20 },
            resets_at: null,
          }),
        ],
      }),
    ]

    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: new Map(),
      runtimes,
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    const byId = new Map(enriched.map((i) => [i.primaryProviderId, i]))

    expect(byId.get('or_dead')!.usability)
      .toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'window', NOW + 900, 'masc') })
    expect(byId.get('zai_ok')!.isUsable).toBe(true)
    expect(byId.get('zai_ok')!.maxPct).toBe(4)
    expect(byId.get('or_spend')!.group).toBe('api_ready')
    expect(byId.get('or_spend')!.apiUnreportedKind).toBe('spend_only')
    expect(byId.get('or_cap')!.classification.badge).toBe('$5.00 남음')
    expect(byId.get('kimi_spent')!.usability).toEqual({ kind: 'held_back', standing: standingOf('deferred', 'window', NOW + 3600) })
    expect(byId.get('kimi_spent')!.classification.kind).toBe('exhausted_zero')
    expect(byId.get('kimi_renamed')!.classification.kind).toBe('exhausted_zero')
    expect(byId.get('booster_label_bypass')!.classification).toMatchObject({
      kind: 'amount',
      amount: 50,
      currency: 'CNY',
    })
    expect(byId.get('ollama_reset')!.isUsable).toBe(true)
    expect(byId.get('local_token')!.isLocalOnly).toBe(true)
    expect(byId.get('cli_unrep')!.apiUnreportedKind).toBe('client_managed')
    expect(byId.get('person_unrep')!.apiUnreportedKind).toBe('person_scoped')
    expect(byId.get('mixed_bad')!.usability).toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'key_missing') })
    expect(byId.get('auth_refused')!.usability).toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'credential') })
    // A rest whose end has passed is gone from the server's standing.
    expect(byId.get('expired_rest')!.isUsable).toBe(true)
    expect(byId.get('ds_rmb')!.classification.badge).toBe('CNY 50.00')
  })

  it('joins each account to the runtimes the accounts read lists, not to every runtime of its provider', () => {
    const openai = (id: string, quota_rest: RuntimeResolution['quota_rest']): RuntimeResolution => ({
      id,
      provider: 'OpenAI',
      provider_id: 'openai',
      model: 'gpt-5',
      model_table_id: 'gpt-5',
      effective_max_context: 200_000,
      max_context_source: 'capability',
      max_output_tokens: null,
      is_local: false,
      is_default: false,
      credential_state: 'configured',
      quota_rest,
      account_fact_noted_at: null,
      standing: UNVERIFIED,
      last_success: null,
    })
    const runtimes: RuntimeResolution[] = [
      openai('openai.gpt5_team_a', null),
      openai('openai.gpt5_team_b', { cause: 'payment_refused', reset_stated: false, until: NOW + 3600 }),
      openai('openai.unlisted_healthy', null),
    ]
    const lanes: RuntimeLaneSnapshot[] = [
      { id: 'team-b-lane', declared: true, runtime_ids: ['openai.gpt5_team_b'], order: 'fixed' },
    ]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'billing-keeper', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'team-b-lane' } },
    ]

    const scopes: ProviderUsageScope[] = [
      makeScope({
        scope: 'account:1',
        scope_id: 'scope-team-a',
        credential_source: { kind: 'env', name: 'OPENAI_TEAM_A_KEY' },
        runtime_ids: ['openai.gpt5_team_a'],
        providers: [{ id: 'openai', display_name: 'OpenAI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'account:2',
        scope_id: 'scope-team-b',
        credential_source: { kind: 'file', path: '/srv/keys/openai-team-b' },
        runtime_ids: ['openai.gpt5_team_b'],
        // An undated payment refusal: the server blocks the account and looks again after the cap.
        standing: standingOf('blocked_account', 'payment', NOW + 3600, 'masc'),
        providers: [{ id: 'openai', display_name: 'OpenAI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      // A runtime id the runtime document does not hold (the two documents are two reads) joins nothing.
      makeScope({
        scope: 'account:3',
        scope_id: 'scope-team-c',
        credential_source: { kind: 'official_client_home', client: 'codex', home: '/home/op/.codex-c' },
        runtime_ids: ['openai.retired'],
        providers: [{ id: 'openai', display_name: 'OpenAI' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]

    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: new Map(),
      runtimes,
      lanes,
      assignments,
      history: null,
      nowUnix: NOW,
    })
    const [teamA, teamB, teamC] = enriched

    expect(teamA?.usability).toEqual({ kind: 'usable_api_unreported' })
    expect(teamA?.scopeRuntimes.map((rt) => rt.id)).toEqual(['openai.gpt5_team_a'])
    expect(teamA?.credentialSourceLabel).toBe('환경 변수 OPENAI_TEAM_A_KEY')

    expect(teamB?.usability)
      .toEqual({ kind: 'held_back', standing: standingOf('blocked_account', 'payment', NOW + 3600, 'masc') })
    expect(teamB?.impact).toEqual({
      runtimeIds: ['openai.gpt5_team_b'],
      laneIds: ['team-b-lane'],
      keepers: ['billing-keeper'],
    })

    // The drawer lists the runtimes the card counts: an id the runtime document
    // does not hold is in neither.
    expect(teamC?.scopeRuntimes).toEqual([])
    expect(teamC?.impact).toEqual({ runtimeIds: [], laneIds: [], keepers: [] })
    expect(teamC?.usability).toEqual({ kind: 'usable_api_unreported' })
    expect(enriched.map((item) => item.key)).toEqual(['scope-team-a', 'scope-team-b', 'scope-team-c'])
  })

  it('names where each credential lives without the credential', () => {
    expect(credentialSourceLabel({ kind: 'env', name: 'ZAI_API_KEY' })).toBe('환경 변수 ZAI_API_KEY')
    expect(credentialSourceLabel({ kind: 'file', path: '/srv/keys/openrouter' })).toBe('키 파일 /srv/keys/openrouter')
    expect(credentialSourceLabel({ kind: 'official_client_home', client: 'claude_code', home: '/home/op/.claude-b' }))
      .toBe('claude_code 로그인 /home/op/.claude-b')
    expect(credentialSourceLabel({ kind: 'provider_row', provider: 'glm-coding' })).toBe('runtime.toml [providers.glm-coding]')

    // An account a report named that no runtime uses has no provider: its source names it.
    const [orphan] = enrichQuotaScopes({
      scopes: [makeScope({
        scope: 'account:9',
        scope_id: 'scope-orphan',
        credential_source: { kind: 'file', path: '/srv/keys/old' },
        credential_state: 'unconfigured',
        providers: [],
        standing: null,
        state: 'reported_no_windows',
        windows: [],
      })],
      accountEmails: new Map(),
      runtimes: [],
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    expect(orphan?.displayName).toBe('키 파일 /srv/keys/old')
    // No runtime uses it, so the server gives it no standing: no Keeper can call it,
    // and it is not counted as usable whatever its records say.
    expect(orphan?.usability).toEqual({ kind: 'no_runtime' })
    expect(orphan?.isUsable).toBe(false)
  })

  it('retains runtime totals once after an account rebind, including retired runtimes', () => {
    const runtimes: RuntimeResolution[] = [
      {
        id: 'openai.gpt5_a',
        provider: 'OpenAI',
        provider_id: 'openai',
        model: 'gpt-5',
        model_table_id: 'gpt-5',
        effective_max_context: 200_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'configured',
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
      {
        id: 'openai.gpt5_b',
        provider: 'OpenAI',
        provider_id: 'openai',
        model: 'gpt-5',
        model_table_id: 'gpt-5',
        effective_max_context: 200_000,
        max_context_source: 'capability',
        max_output_tokens: null,
        is_local: false,
        is_default: false,
        credential_state: 'configured',
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
      },
    ]
    runtimes.push({ ...runtimes[0]!, id: 'openai.unscoped' })

    const scopes: ProviderUsageScope[] = [
      // After the rebind no runtime uses account 1 and account 2 holds both.
      makeScope({
        scope: 'account:1',
        scope_id: 'scope-openai-1',
        credential_state: 'configured',
        runtime_ids: [],
        providers: [{ id: 'openai', display_name: 'OpenAI A' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
      makeScope({
        scope: 'account:2',
        scope_id: 'scope-openai-2',
        credential_state: 'configured',
        runtime_ids: ['openai.gpt5_a', 'openai.gpt5_b'],
        providers: [{ id: 'openai', display_name: 'OpenAI B' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]

    const metrics24h = decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        observed_at: NOW,
        attributed_entries: 29,
        unattributed_entries: 0,
        runtimes: [
          {
            runtime_id: 'openai.gpt5_a',
            entry_count: 10,
            success_count: 10,
            error_count: 0,
            total_tool_calls: 0,
            total_input_tokens: 1000,
            total_output_tokens: 100,
            total_cache_read_tokens: null,
            total_cost_usd: 1.0,
            p50_latency_ms: 500,
            p95_latency_ms: 900,
          },
          {
            runtime_id: 'openai.gpt5_b',
            entry_count: 4,
            success_count: 4,
            error_count: 0,
            total_tool_calls: 0,
            total_input_tokens: 400,
            total_output_tokens: 40,
            total_cache_read_tokens: null,
            total_cost_usd: 0.4,
            p50_latency_ms: 400,
            p95_latency_ms: 700,
          },
          {
            runtime_id: 'openai.deleted_model',
            entry_count: 10,
            success_count: 10,
            error_count: 0,
            total_tool_calls: 0,
            total_input_tokens: 5000,
            total_output_tokens: 500,
            total_cache_read_tokens: null,
            total_cost_usd: 5.0,
            p50_latency_ms: 600,
            p95_latency_ms: 1000,
          },
          {
            runtime_id: 'openai.unscoped',
            entry_count: 5,
            success_count: 5,
            error_count: 0,
            total_cost_usd: 0.8,
          },
        ],
      },
    })

    const rebound = enrichQuotaScopes({
      scopes,
      accountEmails: new Map(),
      runtimes,
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    expect(rebound.map((item) => item.scopeRuntimes.map((rt) => rt.id)))
      .toEqual([[], ['openai.gpt5_a', 'openai.gpt5_b']])
    const totals = tokenTotals(metrics24h.state === 'ready' ? metrics24h.runtimes : [])
    expect(totals.turns).toBe(29)
    expect(totals.costUsd).toBeCloseTo(7.2)
  })
})
