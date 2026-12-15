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
  effective_max_context: 200_000,
  max_context_source: 'capability',
  max_output_tokens: null,
  is_local: false,
  is_default: false,
  quota_rest: null,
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
          gatewaySpend=${read.spend}
          gatewaySpendError=${read.error}
          gatewaySpendDays=${DAYS}
          nowUnix=${NOW}
          onInspect=${() => {}}
          onOpenAccount=${() => {}}
        />
      `, { container: host })
    })
    return host.querySelector('[data-testid="qo-gateway-spend"]')
  }

  it('shows each Keeper and the label the gateway sent when an account reports the OpenCode Go window', () => {
    const section = draw(OPENCODE_GO_USAGE_SOURCE, { spend, error: null })
    expect(section).not.toBeNull()
    const text = section?.textContent ?? ''
    for (const needle of ['alpha', 'beta', 'go-plus', 'future-plan', '1.5000', '0.2500']) {
      expect(text).toContain(needle)
    }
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
