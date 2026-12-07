// @vitest-environment happy-dom
import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { decodeRuntimeMetrics24h, enrichQuotaScopes } from './quota-scope-view'
import { QuotasOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import type { ProviderUsageScope, RuntimeResolvedPayload, SetupAccountEmail } from './types'

const NOW = 1_700_000_000
const DAY = 86_400
const HOUR = 3600

const pool = (name: string, active: number, queue: number): ProviderAdmissionPool => ({
  pool: name,
  scope: 'process_endpoint_credential',
  runtime_ids: [`${name}-rt`],
  snapshot: { max_slots: 4, active, available: 4 - active, queue_length: queue },
})

const resolved = (pools: readonly ProviderAdmissionPool[]): OverviewRead<RuntimeResolvedPayload> => ({
  kind: 'ready',
  data: {
    config_path: null,
    default_route: null,
    default_runtime: null,
    runtimes: [],
    lanes: [],
    assignments: [],
    provider_admission_pools: pools,
  },
})

describe('QuotasOverview', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, host)
    host.remove()
  })

  const drawPools = (pools: readonly ProviderAdmissionPool[]) => act(() => {
    render(html`
      <${QuotasOverview}
        resolved=${resolved(pools)}
        accounts=${{ kind: 'loading' }}
        accountsRefreshNote=${null}
        metrics=${{ kind: 'loading' }}
        nowUnix=${NOW}
        onInspect=${() => {}}
        onOpenAccount=${() => {}}
      />
    `, host)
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
    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: emails,
      runtimes: [],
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

    act(() => {
      render(html`
        <${QuotasOverview}
          resolved=${resolved([])}
          accounts=${{ kind: 'ready', data: enriched }}
          accountsRefreshNote=${null}
          accountEmails=${emails}
          metrics=${{ kind: 'ready', data: metrics }}
          keeperCosts=${{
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
          }}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${onOpenAccount}
        />
      `, host)
    })

    // Collapsed: 1 pool row, no raw hex hash or secret home path in visible text.
    const overviewText = host.textContent ?? ''
    expect(host.querySelectorAll('[data-testid="qo-limit-row"]')).toHaveLength(1)
    expect(overviewText).toContain('Claude Code')
    expect(overviewText).toContain('1 / 2 가용')
    expect(overviewText).not.toContain('claude_code_f2458adc')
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
})
