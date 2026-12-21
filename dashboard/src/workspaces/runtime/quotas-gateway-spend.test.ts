// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { enrichQuotaScopes } from './quota-scope-view'
import { gatewaySpendLines } from './quotas-gateway-spend'
import { QuotasLimitsOverview } from './quotas-overview'
import {
  OPENCODE_GO_USAGE_SOURCE,
  type KeeperGatewaySpendPayload,
  type ProviderUsageScope,
  type RuntimeResolution,
} from './types'
import { UNVERIFIED } from './runtime-standing.test-fixture'

const NOW = 1_700_000_000
const DAYS = 7

const spend: KeeperGatewaySpendPayload = {
  first_day: '2026-12-09',
  last_day: '2026-12-15',
  days_with_rows: 3,
  rows: [
    { keeper_name: 'alpha', billing_source: 'go-plus', requests: 40, requests_with_allowance: 38, allowance_usd: 0.25 },
    { keeper_name: 'beta', billing_source: 'go-plus', requests: 10, requests_with_allowance: 10, allowance_usd: 1.5 },
    { keeper_name: 'alpha', billing_source: 'future-plan', requests: 2, requests_with_allowance: 0, allowance_usd: 0 },
  ],
}

const runtimeRow = (id: string, providerId: string): RuntimeResolution => ({
  id,
  provider: providerId,
  provider_id: providerId,
  model: 'm',
  model_table_id: 'm',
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

describe('gatewaySpendLines', () => {
  it('lists the largest allowance first and counts the requests that carried none', () => {
    const lines = gatewaySpendLines(spend)
    expect(lines.map((line) => [line.keeperName, line.billingSource])).toEqual([
      ['beta', 'go-plus'],
      ['alpha', 'go-plus'],
      ['alpha', 'future-plan'],
    ])
    expect(lines.map((line) => line.requestsWithoutAllowance)).toEqual([0, 2, 2])
  })
})

describe('the OpenCode Go table on the limits tab', () => {
  let host: HTMLElement
  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })
  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const draw = (source: string, read: { spend: KeeperGatewaySpendPayload | null; error: string | null }) => {
    const scopes: ProviderUsageScope[] = [{
      scope: 'account:1',
      scope_id: 'acct-1',
      credential_source: { kind: 'env', name: 'PROVIDER_KEY' },
      runtime_ids: ['p.model'],
      credential_state: 'configured',
      providers: [{ id: 'p', display_name: 'Provider' }],
      standing: UNVERIFIED,
      account_fact_noted_at: null,
      state: 'reported',
      windows: [{
        limit_id: null,
        window: { kind: 'seven_day' },
        utilization: { unit: 'percent', value: 20 },
        resets_at: NOW + 86_400,
        observed_at: NOW - 60,
        source,
        role: 'gates_model_calls',
      }],
    }]
    const runtimes = [runtimeRow('p.model', 'p')]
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
          resolved=${{
            kind: 'ready',
            data: {
              config_path: null,
              default_route: null,
              default_runtime: null,
              runtimes,
              lanes: [],
              exact_lanes: { state: 'read', lanes: [] },
              assignments: [],
            },
          }}
          accounts=${{ kind: 'ready', data: enriched }}
          accountEmails=${new Map()}
          metrics=${{ kind: 'loading' }}
          keeperCosts=${null}
          gatewaySpend=${{ days: DAYS, payload: read.spend, error: read.error }}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })
    return host.querySelector('[data-testid="qo-gateway-spend"]')
  }

  it('puts each amount on the line of its Keeper and the label the gateway sent', () => {
    const section = draw(OPENCODE_GO_USAGE_SOURCE, { spend, error: null })
    expect(section).not.toBeNull()
    const lineOf = (...needles: readonly string[]): string => {
      const lines = Array.from(section?.querySelectorAll('tr') ?? [])
        .map((row) => row.textContent ?? '')
        .filter((text) => needles.every((needle) => text.includes(needle)))
      expect(lines).toHaveLength(1)
      return lines[0] ?? ''
    }
    expect(lineOf('beta', 'go-plus')).toContain('1.5')
    expect(lineOf('beta', 'go-plus')).not.toContain('0.25')
    expect(lineOf('alpha', 'go-plus')).toContain('0.25')
    expect(lineOf('alpha', 'future-plan')).not.toContain('1.5')
  })

  it('distinguishes one small allowance from an explicit zero', () => {
    const rows = [0, 3.636e-5, 0.0001].map((allowance_usd, index) => ({
      keeper_name: `sample-${index}`, billing_source: 'go-plus',
      requests: 1, requests_with_allowance: 1, allowance_usd,
    }))
    const section = draw(OPENCODE_GO_USAGE_SOURCE, { spend: { ...spend, rows }, error: null })
    const amounts = Array.from(section!.querySelectorAll('tbody tr'), row => row.lastElementChild?.textContent)
    expect(amounts).toEqual(['0.0001', '<0.0001', '0.0000'])
  })

  it('says how many of the days carried a record', () => {
    const section = draw(OPENCODE_GO_USAGE_SOURCE, { spend, error: null })
    expect(section?.textContent ?? '').toContain(`${DAYS}일 중 ${spend.days_with_rows}일`)
  })

  it('draws nothing when no account reports the OpenCode Go window', () => {
    expect(draw('cli', { spend, error: null })).toBeNull()
  })

  it('keeps the table and says why when the read failed', () => {
    const section = draw(OPENCODE_GO_USAGE_SOURCE, { spend: null, error: 'days must be between 1 and 30, got 99' })
    expect(section).not.toBeNull()
    expect(section?.textContent ?? '').toContain('days must be between 1 and 30, got 99')
  })
})
