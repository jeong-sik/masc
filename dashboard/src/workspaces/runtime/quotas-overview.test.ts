// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { decodeRuntimeMetrics24h, enrichQuotaScopes } from './quota-scope-view'
import { QuotasLimitsOverview, QuotasUsageOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import type { ProviderUsageScope, RuntimeResolution, RuntimeResolvedPayload, SetupAccountEmail } from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

const NOW = 1_700_000_000
const DAY = 86_400
const HOUR = 3600

const resolved = (runtimes: readonly RuntimeResolution[] = []): OverviewRead<RuntimeResolvedPayload> => ({
  kind: 'ready',
  data: {
    config_path: null,
    default_route: null,
    spare_lane: null,
    default_runtime: null,
    runtimes,
    lanes: [],
    exact_lanes: { state: 'read', lanes: [] },
    assignments: [],
  },
})

const runtimeRow = (id: string, providerId: string, model: string): RuntimeResolution => ({
  id,
  provider: providerId,
  provider_id: providerId,
  model,
  model_table_id: model,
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
            resolved=${resolved(runtimes)}
            accounts=${{ kind: 'ready', data: enriched }}
            accountEmails=${emails}
            metrics=${{ kind: 'ready', data: metrics }}
            keeperCosts=${keeperCosts}
            nowUnix=${NOW}
            onInspect=${() => {}}
            onOpenAccount=${onOpenAccount}
          />
          <${QuotasUsageOverview}
            resolved=${resolved(runtimes)}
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

  it('distinguishes a nearly empty open group from unused quota in a blocked group', () => {
    const runtimes = [runtimeRow('ag.model', 'ag', 'model'), runtimeRow('ag2.model', 'ag2', 'model')]
    const limit = (index: number, label: string, used: number) => ({
      limit_id: null, source: 'antigravity.usage', role: 'gates_model_calls',
      model_group: { index, count: 2 },
      utilization: { unit: 'fraction', value: used },
      window: { kind: 'provider_label', label },
      observed_at: NOW - 60, resets_at: NOW + HOUR,
    } as const)
    const open: ProviderUsageScope = {
      scope: 'account:ag', scope_id: 'ag',
      credential_source: { kind: 'official_client_home', client: 'antigravity', home: '/example' },
      runtime_ids: ['ag.model'], credential_state: 'client_managed',
      providers: [{ id: 'ag', display_name: 'Antigravity' }],
      state: 'reported', standing: standingOf('verified'),
      windows: [limit(0, 'Short', 1), limit(0, 'Weekly', 0.2), limit(1, 'Open', 0.998)],
    }
    const show = (scopes: ProviderUsageScope[]) => {
      const data = enrichQuotaScopes({
        scopes, runtimes, accountEmails: new Map(), lanes: [], assignments: [], history: null, nowUnix: NOW,
      })
      act(() => {
        render(html`<${QuotasLimitsOverview}
          resolved=${resolved(runtimes)} accounts=${{ kind: 'ready', data }}
          metrics=${{ kind: 'loading' }} nowUnix=${NOW}
          onInspect=${vi.fn()} onOpenAccount=${vi.fn()} />`, { container: host })
      })
    }
    show([open])
    const summary = host.querySelector('[data-testid="qo-limit-row"]')
    expect(summary?.textContent).toContain('<1%')
    expect(summary?.querySelector('.qo-wchip-dim')?.textContent).toContain('그룹 대기')
    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-limits-table-toggle"]')!.click())
    const table = host.querySelector('table')?.textContent
    expect(table).toContain('Open <1%')
    expect(table).toContain('Weekly 80% (그룹 대기)')
    expect(table).toContain('Short 0%')
    show([{ ...open, standing: standingOf('deferred', 'rate', NOW + 60) }])
    const held = host.querySelector('[data-testid="qo-limit-row"]')
    expect(held?.querySelector('.qo-provider-gauge')?.textContent?.trim()).toBe('0% 남음')
    expect(held?.querySelector('.qo-window-strip')?.textContent).toContain('<1%')
    show([open, {
      ...open, scope: 'account:ag2', scope_id: 'ag2',
      credential_source: { kind: 'official_client_home', client: 'antigravity', home: '/example2' },
      providers: [{ id: 'ag2', display_name: 'Antigravity' }], runtime_ids: ['ag2.model'],
      windows: [limit(0, 'Short', 1), limit(1, 'Weekly', 1)],
    }])
    const empty = host.querySelector('[data-testid="qo-account-ag2"]')
    expect(empty?.getAttribute('title')).toContain('0%')
    expect(empty?.querySelector('.qo-acct-cell-fill')).toBeNull()
    expect(host.querySelector('[data-testid="qo-account-ag"] .qo-acct-cell-fill')).toBeTruthy()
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
          resolved=${resolved(runtimes)}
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

describe('Quotas limit row for windows whose blocking is unknown', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  // The three meters OpenCode Go reports. It does not say whether spending one
  // blocks calls, so none of them gates the account.
  const meter = (
    window: ProviderUsageScope['windows'][number]['window'],
    value: number,
    resetsAt = NOW + 5 * HOUR,
  ): ProviderUsageScope['windows'][number] => ({
    limit_id: null,
    window,
    utilization: { unit: 'percent', value },
    resets_at: resetsAt,
    observed_at: NOW - 60,
    source: 'opencode_go.usage',
    role: 'unclassified_limit',
  })

  const renderRow = (
    windows: ProviderUsageScope['windows'],
    standing: ProviderUsageScope['standing'] = UNVERIFIED,
  ): Element => {
    const scopes: ProviderUsageScope[] = [{
      scope: 'account:1',
      scope_id: 'go-1',
      credential_source: { kind: 'env', name: 'OPENCODE_API_KEY' },
      runtime_ids: ['opencode_go.opencode-go-deepseek-flash'],
      credential_state: 'configured',
      providers: [{ id: 'opencode_go', display_name: 'OpenCode Go' }],
      standing,
      state: 'reported',
      windows,
    }]
    const runtimes = [runtimeRow('opencode_go.opencode-go-deepseek-flash', 'opencode_go', 'deepseek')]
    const enriched = enrichQuotaScopes({
      scopes,
      accountEmails: new Map(),
      runtimes,
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    act(() => {
      render(html`
        <${QuotasLimitsOverview}
          resolved=${resolved(runtimes)}
          accounts=${{ kind: 'ready', data: enriched }}
          accountEmails=${new Map()}
          metrics=${{ kind: 'loading' }}
          keeperCosts=${null}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })

    return host.querySelector('[data-testid="qo-limit-row"]')!
  }

  const gaugeText = (row: Element) => row.querySelector('.qo-provider-gauge')?.textContent?.trim()

  it('draws one named meter per percent window and claims no gauge for the row', () => {
    const row = renderRow([
      meter({ kind: 'five_hour' }, 30),
      meter({ kind: 'seven_day' }, 100),
      meter({ kind: 'provider_label', label: 'monthly' }, 50),
    ])
    const chips = Array.from(row.querySelectorAll('.qo-window-strip .qo-wchip'))
    expect(chips).toHaveLength(3)
    expect(row.querySelectorAll('.qo-window-strip .qo-mini-meter')).toHaveLength(3)
    expect(chips.every((chip) => chip.textContent?.includes('차단 여부 미확인'))).toBe(true)
    expect(row.textContent).toContain('monthly')
    // No window gates, so the row itself draws no remaining-share gauge and
    // repeats no unnamed percent next to it.
    expect(row.querySelector('.qo-provider-gauge .qo-meter')).toBeNull()
    expect(gaugeText(row)).toBe('가용')
  })

  it('greys the unspent meters of a held-back account, as gating meters do', () => {
    const row = renderRow(
      [meter({ kind: 'five_hour' }, 100), meter({ kind: 'seven_day' }, 60)],
      standingOf('deferred', 'window', NOW + HOUR),
    )
    const fills = Array.from(row.querySelectorAll('.qo-window-strip .qo-meter-fill'))
    expect(fills.map((fill) => fill.classList.contains('qo-meter-idle'))).toEqual([false, true])
    expect(row.querySelectorAll('.qo-window-strip .qo-wchip-spent')).toHaveLength(1)
  })

  it('keeps a window whose reset passed under its own name in the strip', () => {
    const row = renderRow([
      meter({ kind: 'five_hour' }, 30, NOW - 1),
      meter({ kind: 'seven_day' }, 40),
    ])
    expect(row.querySelectorAll('.qo-window-strip .qo-wchip')).toHaveLength(2)
    expect(row.querySelector('.qo-window-strip')?.textContent).toContain('리셋 뒤 관측 없음')
    expect(gaugeText(row)).toBe('가용')
  })
})
