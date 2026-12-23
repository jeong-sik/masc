// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { decodeRuntimeMetrics24h, enrichQuotaScopes } from './quota-scope-view'
import { QuotasLimitsOverview, QuotasUsageOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import type { ProviderUsageScope, RuntimeResolution, RuntimeResolvedPayload, SetupAccountEmail } from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import { standingShortLabel } from './standing-view'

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
  account_fact_noted_at: null,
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
        account_fact_noted_at: null,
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
        account_fact_noted_at: null,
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
      state: 'reported', standing: standingOf('verified'), account_fact_noted_at: null,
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
        account_fact_noted_at: null,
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
      account_fact_noted_at: null,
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
    expect(row.textContent).toContain('월간')
    expect(row.querySelector('.qo-limit-window[title="monthly"]')?.textContent).toBe('월간')
    // Observation timestamp renders once on the row instead of repeating on every matching chip.
    expect(row.querySelector('.qo-provider-main > .qo-limit-reset')?.textContent).toContain('관측')
    expect(chips.every((chip) => !chip.textContent?.includes('관측'))).toBe(true)
    expect(chips.every((chip) => chip.getAttribute('title')?.includes('관측'))).toBe(true)
    // No window gates, so the row itself draws no remaining-share gauge and
    // repeats no unnamed percent next to it.
    expect(row.querySelector('.qo-provider-gauge .qo-meter')).toBeNull()
    expect(gaugeText(row)).toBe('차단 여부 미확인 · 3개 창')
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
    expect(gaugeText(row)).toBe('차단 여부 미확인 · 2개 창')
  })

  it('humanizes raw provider window labels while preserving raw titles and keeps retracted balance notes', () => {
    const row = renderRow([
      meter({ kind: 'provider_label', label: 'seven_day_overage_included' }, 20),
      meter({ kind: 'provider_label', label: 'five_hour_overage_included' }, 10),
      {
        ...meter({ kind: 'provider_label', label: 'monthly' }, 10),
        limit_id: 'alt-1',
      },
      {
        ...meter({ kind: 'provider_label', label: 'monthly' }, 25),
        limit_id: 'alt-2',
      },
    ])
    expect(row.querySelector('.qo-limit-window[title="seven_day_overage_included"]')?.textContent).toBe('7일 추가 한도')
    expect(row.querySelector('.qo-limit-window[title="five_hour_overage_included"]')?.textContent).toBe('5시간 추가 한도')
    expect(row.querySelector('.qo-limit-window[title="monthly (alt-1)"]')?.textContent).toBe('월간 (alt-1)')

    // Non-metered retracted note windows render in the expanded multi-account view with humanized labels and separators.
    const scopes: ProviderUsageScope[] = [{
      scope: 'account:note-only',
      scope_id: 'note-only',
      credential_source: { kind: 'env', name: 'NOTE_KEY' },
      runtime_ids: ['note.m'],
      credential_state: 'configured',
      providers: [{ id: 'note', display_name: 'Note Provider' }],
      standing: UNVERIFIED,
      account_fact_noted_at: null,
      state: 'reported',
      windows: [{
        limit_id: null,
        window: { kind: 'provider_label', label: 'free model requests, daily' },
        utilization: { unit: 'credit_retracted' },
        resets_at: null,
        observed_at: NOW - 60,
        source: 'note.usage',
        role: 'counts_other_use',
      }],
    }, {
      scope: 'account:note-2',
      scope_id: 'note-2',
      credential_source: { kind: 'env', name: 'NOTE_KEY_2' },
      runtime_ids: ['note.m'],
      credential_state: 'configured',
      providers: [{ id: 'note', display_name: 'Note Provider' }],
      standing: UNVERIFIED,
      account_fact_noted_at: null,
      state: 'reported',
      windows: [{
        limit_id: null,
        window: { kind: 'provider_label', label: '1 x unit 5' },
        utilization: { unit: 'credit_retracted' },
        resets_at: null,
        observed_at: NOW - 60,
        source: 'note.usage',
        role: 'counts_other_use',
      }],
    }]
    const runtimes = [runtimeRow('note.m', 'note', 'm')]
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
    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-pool-toggle-provider:Note Provider"]')!.click()
    })
    const noteList = host.querySelector('[data-testid="qo-pool-accounts-provider:Note Provider"]')!
    expect(noteList.querySelector('.qo-limit-window[title="free model requests, daily"]')?.textContent).toBe('무료 모델 일간 요청')
    expect(noteList.querySelector('.qo-limit-window[title="1 x unit 5"]')?.textContent).toBe('단위 한도 (1×5)')
    expect(noteList.querySelectorAll('.qo-wchip .qo-wsep')).toHaveLength(2)

    // Single-account retracted note keeps its explicit summary rather than collapsing into fallback text.
    const singleRetracted = enrichQuotaScopes({
      scopes: [{
        scope: 'account:silent-note',
        scope_id: 'sn-1',
        credential_source: { kind: 'env', name: 'SN_KEY' },
        runtime_ids: ['sn.m'],
        credential_state: 'configured',
        providers: [{ id: 'sn', display_name: 'Silent Note' }],
        standing: UNVERIFIED,
        account_fact_noted_at: null,
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'provider_label', label: 'note' },
          utilization: { unit: 'credit_retracted' },
          resets_at: null,
          observed_at: NOW - 60,
          source: 'sn.usage',
          role: 'counts_other_use',
        }],
      }],
      accountEmails: new Map(),
      runtimes: [runtimeRow('sn.m', 'sn', 'm')],
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    act(() => {
      render(html`
        <${QuotasLimitsOverview}
          resolved=${resolved([runtimeRow('sn.m', 'sn', 'm')])}
          accounts=${{ kind: 'ready', data: singleRetracted }}
          accountEmails=${new Map()}
          metrics=${{ kind: 'loading' }}
          keeperCosts=${null}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })
    const singleRow = host.querySelector('[data-testid="qo-limit-row"]')!
    expect(gaugeText(singleRow)).toBe('잔액 보고 철회')
  })

  it('strips provider prefix from plan tags, places status pill outside ident, and deduplicates row observation timestamps', () => {
    const scopes: ProviderUsageScope[] = [
      {
        scope: 'account:cc-a',
        scope_id: 'cc-a',
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/a' },
        runtime_ids: ['claude_code_a.opus'],
        credential_state: 'client_managed',
        providers: [{ id: 'claude_code_a', display_name: 'claude_code_a' }],
        standing: UNVERIFIED,
        account_fact_noted_at: null,
        state: 'reported',
        windows: [
          {
            limit_id: null,
            window: { kind: 'five_hour' },
            utilization: { unit: 'percent', value: 20 },
            resets_at: NOW + 2 * HOUR,
            observed_at: NOW - 60,
            source: 'cli',
            role: 'gates_model_calls',
          },
          {
            limit_id: null,
            window: { kind: 'seven_day' },
            utilization: { unit: 'percent', value: 30 },
            resets_at: NOW + 4 * DAY,
            observed_at: NOW - 60,
            source: 'cli',
            role: 'gates_model_calls',
          },
          {
            limit_id: null,
            window: { kind: 'provider_label', label: 'seven_day_overage_included' },
            utilization: { unit: 'percent', value: 90 },
            resets_at: NOW - 3600,
            observed_at: NOW - 7200,
            source: 'cli',
            role: 'gates_model_calls',
          },
        ],
      },
      {
        scope: 'account:cc-b',
        scope_id: 'cc-b',
        credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/b' },
        runtime_ids: ['claude_code_b.opus'],
        credential_state: 'client_managed',
        providers: [{ id: 'claude_code_b', display_name: 'claude_code_b' }],
        standing: UNVERIFIED,
        account_fact_noted_at: null,
        state: 'reported',
        windows: [
          {
            limit_id: null,
            window: { kind: 'five_hour' },
            utilization: { unit: 'percent', value: 40 },
            resets_at: NOW + 2 * HOUR,
            observed_at: NOW - 60,
            source: 'cli',
            role: 'gates_model_calls',
          },
          {
            limit_id: null,
            window: { kind: 'seven_day' },
            utilization: { unit: 'percent', value: 50 },
            resets_at: NOW + 4 * DAY,
            observed_at: NOW - 7200,
            source: 'cli',
            role: 'gates_model_calls',
          },
        ],
      },
    ]
    const emails = new Map<string, SetupAccountEmail>([
      ['claude_code_a', { integration_id: 'claude_code_a', state: 'read', email: 'alice@example.com', plan: ['claude_max', 'default_raven', 'default_claude_max_5x'] }],
      ['claude_code_b', { integration_id: 'claude_code_b', state: 'read', email: 'bob@example.com', plan: ['chatgpt_plus'] }],
    ])
    const runtimes = [
      runtimeRow('claude_code_a.opus', 'claude_code_a', 'opus'),
      runtimeRow('claude_code_b.opus', 'claude_code_b', 'opus'),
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
    act(() => {
      render(html`
        <${QuotasLimitsOverview}
          resolved=${resolved(runtimes)}
          accounts=${{ kind: 'ready', data: enriched }}
          accountEmails=${emails}
          metrics=${{ kind: 'loading' }}
          keeperCosts=${null}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })
    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-pool-toggle-client:claude_code"]')!.click()
    })
    const items = Array.from(host.querySelectorAll('[data-testid="qo-pool-accounts-client:claude_code"] .qo-acct-item'))
    expect(items).toHaveLength(2)

    const aliceItem = items.find((el) => el.textContent?.includes('alice@example.com'))!
    const bobItem = items.find((el) => el.textContent?.includes('bob@example.com'))!

    expect(aliceItem.querySelector('.qo-acct-primary')?.textContent).toBe('alice@example.com')
    expect(aliceItem.querySelector('.qo-acct-plan')?.textContent).toBe('max · default_raven · default_claude_max_5x')
    expect(aliceItem.querySelector('.qo-account')?.textContent).toBe('alice@example.com · max · default_raven · default_claude_max_5x')
    expect(bobItem.querySelector('.qo-acct-plan')?.textContent).toBe('plus')
    expect(bobItem.querySelector('.qo-account')?.textContent).toBe('bob@example.com · plus')

    for (const item of items) {
      expect(item.querySelector(':scope > .qo-pill')).not.toBeNull()
      expect(item.querySelector('.qo-acct-ident .qo-pill')).toBeNull()
      expect(item.querySelector('.qo-acct-meta .qo-obs-clock')?.textContent).toContain('관측')
    }

    // Alice: matching gating chips omit inline 관측; reset_elapsed chip keeps 마지막 관측 inline + separator.
    const aliceChips = Array.from(aliceItem.querySelectorAll('.qo-wchip'))
    const aliceActive = aliceChips.filter((c) => !c.textContent?.includes('리셋 뒤 관측 없음'))
    const aliceElapsed = aliceChips.find((c) => c.textContent?.includes('리셋 뒤 관측 없음'))!
    expect(aliceActive).toHaveLength(2)
    expect(aliceActive.every((c) => !c.textContent?.includes('관측'))).toBe(true)
    expect(aliceActive.every((c) => c.getAttribute('title')?.includes('관측'))).toBe(true)
    expect(aliceElapsed.textContent).toContain('마지막 관측')
    expect(aliceElapsed.querySelector('.qo-wsep')).not.toBeNull()
    expect(aliceElapsed.querySelector('.qo-limit-window[title="seven_day_overage_included"]')?.textContent).toBe('7일 추가 한도')

    // Bob: oldest clock lives in .qo-acct-meta; divergent newer chip keeps inline · 관측.
    const bobChips = Array.from(bobItem.querySelectorAll('.qo-wchip'))
    expect(bobChips.filter((c) => c.textContent?.includes('관측'))).toHaveLength(1)
  })

  it('preserves standing summary on single-account held_back and no_runtime pools and keeps raw labels in table view', () => {
    // (a) deferred rate hold with metered unclassified_limit windows (effectiveRemainingPct === null)
    const rateHeld = standingOf('deferred', 'rate', NOW + 60)
    const rateHeldRow = renderRow(
      [meter({ kind: 'five_hour' }, 30), meter({ kind: 'seven_day' }, 40)],
      rateHeld,
    )
    expect(gaugeText(rateHeldRow)).toBe(standingShortLabel(rateHeld))
    expect(gaugeText(rateHeldRow)).not.toContain('차단 여부 미확인')
    expect(gaugeText(rateHeldRow)).not.toContain('한도 수치 미보고')

    // (b) indefinite payment block with room left:
    // - without a gating window (unclassified_limit at 40% used), effectiveRemainingPct is null so gauge preserves standingShortLabel
    const paymentBlocked = standingOf('blocked', 'payment', null)
    const paymentUnmeteredRow = renderRow(
      [meter({ kind: 'five_hour' }, 40)],
      paymentBlocked,
    )
    expect(gaugeText(paymentUnmeteredRow)).toBe(standingShortLabel(paymentBlocked))
    expect(gaugeText(paymentUnmeteredRow)).not.toContain('차단 여부 미확인')
    expect(gaugeText(paymentUnmeteredRow)).not.toContain('한도 수치 미보고')

    // - with a gating window at 40% used, quotas-overview-model sets effectiveRemainingPct = 0, so pill keeps standingShortLabel and gauge renders 0% 남음
    const paymentGatedRow = renderRow(
      [{
        limit_id: null,
        window: { kind: 'five_hour' },
        utilization: { unit: 'percent', value: 40 },
        resets_at: NOW + 5 * HOUR,
        observed_at: NOW - 60,
        source: 'opencode_go.usage',
        role: 'gates_model_calls',
      }],
      paymentBlocked,
    )
    expect(paymentGatedRow.querySelector('.qo-pill')?.textContent?.trim()).toBe(standingShortLabel(paymentBlocked))
    expect(gaugeText(paymentGatedRow)).toBe('0% 남음')
    expect(gaugeText(paymentGatedRow)).not.toContain('차단 여부 미확인')
    expect(gaugeText(paymentGatedRow)).not.toContain('한도 수치 미보고')

    // (2) no_runtime pool (runtime_ids: [], standing: null) preserves '런타임 없음'
    const noRuntimeScopes: ProviderUsageScope[] = [{
      scope: 'account:no-rt',
      scope_id: 'no-rt-1',
      credential_source: { kind: 'env', name: 'NO_RT_KEY' },
      runtime_ids: [],
      credential_state: 'configured',
      providers: [{ id: 'no_rt', display_name: 'Orphan Provider' }],
      standing: null,
      account_fact_noted_at: null,
      state: 'not_reported_since_start',
      windows: [],
    }]
    const noRuntimeEnriched = enrichQuotaScopes({
      scopes: noRuntimeScopes,
      accountEmails: new Map(),
      runtimes: [],
      lanes: [],
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    act(() => {
      render(html`
        <${QuotasLimitsOverview}
          resolved=${resolved([])}
          accounts=${{ kind: 'ready', data: noRuntimeEnriched }}
          accountEmails=${new Map()}
          metrics=${{ kind: 'loading' }}
          keeperCosts=${null}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })
    const noRuntimeRow = host.querySelector('[data-testid="qo-limit-row"]')!
    expect(gaugeText(noRuntimeRow)).toBe('런타임 없음')
    expect(gaugeText(noRuntimeRow)).not.toContain('한도 수치 미보고')

    // (3) Flat table toggle keeps raw wire identifier in parens when humanized
    renderRow([
      meter({ kind: 'five_hour' }, 30),
      meter({ kind: 'provider_label', label: 'monthly' }, 50),
    ])
    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-limits-table-toggle"]')!.click())
    const tableText = host.querySelector('table')?.textContent ?? ''
    expect(tableText).toContain('월간 (monthly)')
    expect(tableText).toContain('5시간 30% 사용')
    expect(tableText).not.toContain('5시간 (5시간)')
  })
})
