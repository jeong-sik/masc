// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { decodeRuntimeMetrics24h, enrichQuotaScopes } from './quota-scope-view'
import { QuotasLimitsOverview, QuotasNowOverview, QuotasUsageOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import type { ProviderUsageScope, RuntimeResolution, RuntimeResolvedPayload, SetupAccountEmail } from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

const NOW = 1_700_000_000
const DAY = 86_400
const HOUR = 3600

const pool = (name: string, active: number, queue: number): ProviderAdmissionPool => ({
  pool: name,
  scope: 'process_endpoint_credential',
  runtime_ids: [`${name}-rt`],
  snapshot: { max_slots: 4, active, available: 4 - active, queue_length: queue },
})

const resolved = (
  pools: readonly ProviderAdmissionPool[],
  runtimes: readonly RuntimeResolution[] = [],
): OverviewRead<RuntimeResolvedPayload> => ({
  kind: 'ready',
  data: {
    config_path: null,
    default_route: null,
    default_runtime: null,
    runtimes,
    lanes: [],
    exact_lanes: { state: 'read', lanes: [] },
    assignments: [],
    provider_admission_pools: pools,
  },
})

const runtimeRow = (id: string, providerId: string, model: string): RuntimeResolution => ({
  id,
  provider: providerId,
  provider_id: providerId,
  model,
  effective_max_context: 200_000,
  max_context_source: 'capability',
  max_output_tokens: null,
  is_local: false,
  is_default: false,
  quota_rest: null,
  standing: UNVERIFIED,
  last_success: null,
})

describe('Quotas overview tabs', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const drawPools = (pools: readonly ProviderAdmissionPool[]) => act(() => {
    render(html`
      <${QuotasNowOverview}
        resolved=${resolved(pools)}
        accounts=${{ kind: 'loading' }}
        metrics=${{ kind: 'loading' }}
        nowUnix=${NOW}
        onInspect=${() => {}}
      />
    `, { container: host })
  })
  const shown = () => [...host.querySelectorAll('[data-testid^="qo-pool-pool"]')].map((row) => row.getAttribute('data-testid'))

  it('shows the pools that run or wait and folds the idle ones behind one line', () => {
    drawPools([pool('pool:a', 0, 0), pool('pool:b', 2, 0), pool('pool:c', 0, 0), pool('pool:d', 0, 1)])

    expect(shown()).toEqual(['qo-pool-pool:d', 'qo-pool-pool:b'])
    const toggle = host.querySelector<HTMLButtonElement>('[data-testid="qo-pools-idle"]')!
    expect(toggle.textContent?.trim()).toBe('쉬는 풀 2개')

    act(() => toggle.click())
    expect(shown()).toEqual(['qo-pool-pool:d', 'qo-pool-pool:b', 'qo-pool-pool:a', 'qo-pool-pool:c'])
    expect(toggle.textContent?.trim()).toBe('접기')
  })

  it('marks each pool row with what it does, and only a running row carries the turning ring', () => {
    drawPools([pool('pool:a', 0, 0), pool('pool:b', 2, 1), pool('pool:d', 0, 1)])
    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-pools-idle"]')!.click())

    const state = (name: string) => host.querySelector(`[data-testid="qo-pool-${name}"]`)?.getAttribute('data-state')
    expect([state('pool:b'), state('pool:d'), state('pool:a')]).toEqual(['running', 'queued', 'idle'])
    expect(host.querySelectorAll('.qo-live-dot')).toHaveLength(1)
    expect(host.querySelector('[data-testid="qo-pool-pool:b"] .qo-live-dot')).not.toBeNull()
  })

  it('says nothing runs when every pool is idle and keeps them one press away', () => {
    drawPools([pool('pool:a', 0, 0), pool('pool:b', 0, 0)])

    const section = host.querySelector('[data-testid="qo-pools"]')!
    expect(section.textContent).toContain('도는 요청도 기다리는 요청도 없어요.')
    expect(shown()).toEqual([])
    expect(host.querySelector('[data-testid="qo-pools-idle"]')?.textContent?.trim()).toBe('쉬는 풀 2개')
  })

  it('collapses multi-account pools with unique 1-click account buttons before and after expanding', () => {
    const onOpenAccount = vi.fn()
    const scopes: ProviderUsageScope[] = [
      {
        scope: 'account:1',
        scope_id: 'cc-1',
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/secret/home/1' },
        runtime_ids: ['claude_code_f2458adc.opus'],
        credential_state: 'client_managed',
        providers: [{ id: 'claude_code_f2458adc', display_name: 'claude_code_f2458adc' }],
        // The usage read found the 7d window spent: the server defers the account until its reset.
        standing: standingOf('deferred', 'window', NOW + 5 * HOUR),
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'seven_day' },
          utilization: { unit: 'percent', value: 100 },
          resets_at: NOW + 5 * HOUR,
          observed_at: NOW - 60,
          source: 'cli',
          role: 'gates_model_calls',
        }],
      },
      {
        scope: 'account:2',
        scope_id: 'cc-2',
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/secret/home/2' },
        runtime_ids: ['claude_code_ac22c1f2.opus'],
        credential_state: 'client_managed',
        providers: [{ id: 'claude_code_ac22c1f2', display_name: 'claude_code_ac22c1f2' }],
        standing: UNVERIFIED,
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'seven_day' },
          utilization: { unit: 'percent', value: 10 },
          resets_at: NOW + 6 * DAY,
          observed_at: NOW - 60,
          source: 'cli',
          role: 'gates_model_calls',
        }],
      },
    ]
    const emails = new Map<string, SetupAccountEmail>([
      ['claude_code_ac22c1f2', { integration_id: 'claude_code_ac22c1f2', state: 'read', email: 'alice@example.com', plan: ['max'] }],
    ])
    const runtimes: RuntimeResolution[] = [
      runtimeRow('claude_code_f2458adc.opus', 'claude_code_f2458adc', 'opus'),
      runtimeRow('claude_code_ac22c1f2.opus', 'claude_code_ac22c1f2', 'opus'),
    ]
    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: emails,
      runtimes,
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    const metrics = decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        observed_at: NOW,
        runtimes: [{
          runtime_id: 'claude_code_ac22c1f2.opus',
          entry_count: 100,
          reading_count: 250,
          total_input_tokens: 100_000_000,
          total_output_tokens: 500_000,
          cached_input: { input_tokens: 100_000_000, cache_read_tokens: 90_000_000, sample_count: 250 },
        }],
      },
    })

    const keeperCosts = {
      window_minutes: 1440,
      keepers: [{
        keeper_name: 'k1',
        total_cost_usd: 0,
        cost_reported_samples: 0,
        cost_unreported_samples: 100,
        total_input_tokens: 100_000_000,
        total_output_tokens: 500_000,
        total_tokens: 100_500_000,
        tokens_reported_samples: 100,
        p50_latency_ms: 500,
        p95_latency_ms: 900,
        sample_count: 100,
      }],
    }
    act(() => {
      render(html`
        <div>
          <${QuotasLimitsOverview}
            resolved=${resolved([], runtimes)}
            accounts=${{ kind: 'ready', data: enriched }}
            accountEmails=${emails}
            metrics=${{ kind: 'ready', data: metrics }}
            keeperCosts=${keeperCosts}
            nowUnix=${NOW}
            onInspect=${() => {}}
            onOpenAccount=${onOpenAccount}
          />
          <${QuotasUsageOverview}
            resolved=${resolved([], runtimes)}
            accounts=${{ kind: 'ready', data: enriched }}
            accountEmails=${emails}
            metrics=${{ kind: 'ready', data: metrics }}
            keeperCosts=${keeperCosts}
            nowUnix=${NOW}
            onInspect=${() => {}}
          />
        </div>
      `, { container: host })
    })

    // Collapsed: 1 pool row, canonical email label in tokens table, no raw hex hash or secret home path.
    const overviewText = host.textContent ?? ''
    expect(host.querySelectorAll('[data-testid="qo-limit-row"]')).toHaveLength(1)
    expect(overviewText).toContain('Claude Code')
    expect(overviewText).toContain('1 / 2 가용')
    expect(overviewText).toContain('Claude Code (alice@example.com · max) · opus')
    expect(overviewText).not.toContain('claude_code_f2458adc')
    expect(overviewText).not.toContain('claude_code_ac22c1f2')
    expect(overviewText).not.toContain('/secret/home/')

    // Turn economics & 7d Keeper capacity cards render.
    expect(host.querySelector('[data-testid="qo-turn-economics"]')?.textContent).toContain('/턴')
    expect(host.querySelector('[data-testid="qo-keeper-capacity"]')?.textContent).toContain('최소')

    // Unique qo-account button while collapsed (mini-cell).
    expect(host.querySelectorAll('[data-testid="qo-account-cc-2"]')).toHaveLength(1)
    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-account-cc-2"]')!.click()
    })
    expect(onOpenAccount).toHaveBeenCalledWith('cc-2')

    // Expand pool inline -> shows human email label & keeps qo-account unique.
    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-pool-toggle-client:claude_code"]')!.click()
    })
    expect(host.querySelector('[data-testid="qo-pool-accounts-client:claude_code"]')?.textContent)
      .toContain('alice@example.com · max')
    expect(host.querySelectorAll('[data-testid="qo-account-cc-2"]')).toHaveLength(1)
    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-account-cc-1"]')!.click()
    })
    expect(onOpenAccount).toHaveBeenCalledWith('cc-1')
  })

  it('surfaces explicit keeper-costs failure reason when switching capacity headline to daily turns', () => {
    const runtimes: RuntimeResolution[] = [runtimeRow('or.opus', 'openrouter', 'opus')]
    const scopes: ProviderUsageScope[] = [
      {
        scope: 'account:or',
        scope_id: 'or-1',
        credential_source: { kind: 'env', name: 'OR_KEY' },
        runtime_ids: ['or.opus'],
        credential_state: 'configured',
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        standing: UNVERIFIED,
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'provider_label', label: 'credits' },
          utilization: { unit: 'credit_unlimited' },
          resets_at: null,
          observed_at: NOW - 60,
          source: 'api',
          role: 'gates_model_calls',
        }],
      },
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
    const metrics = decodeRuntimeMetrics24h({
      history: {
        state: 'ready',
        window_minutes: 1440,
        observed_at: NOW,
        runtimes: [{
          runtime_id: 'or.opus',
          entry_count: 50,
          reading_count: 50,
          total_input_tokens: 50_000,
          total_output_tokens: 5_000,
        }],
      },
    })

    act(() => {
      render(html`
        <${QuotasUsageOverview}
          resolved=${resolved([], runtimes)}
          accounts=${{ kind: 'ready', data: enriched }}
          metrics=${{ kind: 'ready', data: metrics }}
          keeperCosts=${null}
          keeperCostsError="HTTP 503"
          nowUnix=${NOW}
          onInspect=${() => {}}
        />
      `, { container: host })
    })

    expect(host.querySelector('[data-testid="qo-turn-economics"]')?.textContent).toContain('활동 Keeper 조회 실패')
    const capacityText = host.querySelector('[data-testid="qo-keeper-capacity"]')?.textContent ?? ''
    expect(capacityText).toContain('턴 / 일')
    expect(capacityText).toContain('활동 Keeper 조회 실패(HTTP 503)')
  })
})
