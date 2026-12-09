// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { enrichQuotaScopes } from './quota-scope-view'
import { NowAccountStandings, type NowStandingsProps } from './quotas-now-accounts'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import type { ProviderUsageScope, RuntimeLaneSnapshot, RuntimeResolution, RuntimeStanding } from './types'

const NOW = 1_700_000_000
const CREDENTIALS_HREF = '/settings?key=providers'

function runtime(id: string, standing: RuntimeStanding): RuntimeResolution {
  return {
    id,
    provider: id,
    provider_id: id,
    model: 'm',
    effective_max_context: 200_000,
    max_context_source: 'capability',
    max_output_tokens: null,
    is_local: false,
    is_default: false,
    quota_rest: null,
    standing,
    last_success: null,
  }
}

/** One account whose one runtime has the account's own standing. */
function account(id: string, standing: RuntimeStanding): { scope: ProviderUsageScope; runtime: RuntimeResolution } {
  return {
    scope: {
      scope: `account:${id}`,
      scope_id: id,
      credential_source: { kind: 'env', name: `${id.toUpperCase()}_KEY` },
      runtime_ids: [`${id}.m`],
      credential_state: 'configured',
      providers: [{ id, display_name: id }],
      standing,
      state: 'not_reported_since_start',
      windows: [],
    },
    runtime: runtime(`${id}.m`, standing),
  }
}

describe('the now tab accounts by standing', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const draw = (
    rows: readonly { scope: ProviderUsageScope; runtime: RuntimeResolution }[],
    laneRuntimeIds: readonly string[],
    overrides: Partial<NowStandingsProps> = {},
  ) => {
    const lanes: RuntimeLaneSnapshot[] = [{ id: 'lane', declared: true, runtime_ids: laneRuntimeIds }]
    const runtimes = rows.map((row) => row.runtime)
    const enriched = enrichQuotaScopes({
      scopes: rows.map((row) => row.scope),
      accountEmails: new Map(),
      runtimes,
      lanes,
      assignments: [],
      history: null,
      nowUnix: NOW,
    })
    const props: NowStandingsProps = {
      resolved: {
        kind: 'ready',
        data: { config_path: null, default_route: null, default_runtime: null, runtimes, lanes, assignments: [] },
      },
      accounts: { kind: 'ready', data: enriched },
      accountEmails: new Map(),
      nowUnix: NOW,
      canManageProviders: true,
      credentialsHref: CREDENTIALS_HREF,
      onInspect: () => {},
      onNavigate: () => {},
      ...overrides,
    }
    act(() => {
      render(html`<${NowAccountStandings} ...${props} />`, { container: host })
    })
  }
  const inGroup = (group: string, id: string) =>
    host.querySelector(`[data-testid="qo-now-${group}"] [data-testid="qo-now-account-${id}"]`) !== null

  it('opens verified and blocked accounts, folds deferred ones, and puts unverified and lane-less accounts last', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('nokey', standingOf('blocked_account', 'key_missing')),
      account('down', standingOf('blocked', 'connection')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
      account('sooner', standingOf('deferred', 'window', NOW + 120)),
      account('quiet', UNVERIFIED),
      account('outside', standingOf('verified')),
    ]
    draw(rows, rows.filter((row) => row.scope.scope_id !== 'outside').map((row) => row.runtime.id))

    expect(inGroup('verified', 'ok')).toBe(true)
    expect(inGroup('blocked', 'nokey')).toBe(true)
    expect(inGroup('blocked', 'down')).toBe(true)
    expect(inGroup('deferred', 'later')).toBe(true)
    expect(inGroup('deferred', 'sooner')).toBe(true)
    expect(inGroup('quiet', 'quiet')).toBe(true)
    // No lane calls it, so it is not counted as verified for any Keeper.
    expect(inGroup('quiet', 'outside')).toBe(true)
    expect(inGroup('verified', 'outside')).toBe(false)

    // Shown open are plain groups; the deferred and the last line are folded.
    expect(host.querySelector('[data-testid="qo-now-verified"]')!.tagName).toBe('DIV')
    expect(host.querySelector('[data-testid="qo-now-blocked"]')!.tagName).toBe('DIV')
    const deferred = host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!
    expect(deferred.open).toBe(false)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-quiet"]')!.open).toBe(false)
    // The folded line names the earliest end, not the other one.
    const head = deferred.querySelector('summary')!.textContent ?? ''
    expect(head).toContain('2분')
    expect(head).not.toContain('10분')
  })

  it('links a missing or refused key to the account settings, and no other block', () => {
    const onNavigate = vi.fn()
    const rows = [
      account('nokey', standingOf('blocked_account', 'key_missing')),
      account('refused', standingOf('blocked_account', 'credential')),
      account('payment', standingOf('blocked_account', 'payment')),
      account('down', standingOf('blocked', 'connection')),
    ]
    draw(rows, rows.map((row) => row.runtime.id), { onNavigate })
    const link = (id: string) => host.querySelector<HTMLButtonElement>(`[data-testid="qo-now-account-settings-${id}"]`)

    expect(link('nokey')).not.toBeNull()
    expect(link('refused')).not.toBeNull()
    expect(link('payment')).toBeNull()
    expect(link('down')).toBeNull()
    act(() => link('refused')!.click())
    expect(onNavigate).toHaveBeenCalledWith(CREDENTIALS_HREF)
  })

  it('shows no settings link to a session that cannot manage providers', () => {
    const rows = [account('nokey', standingOf('blocked_account', 'key_missing'))]
    draw(rows, rows.map((row) => row.runtime.id), { canManageProviders: false })
    expect(host.querySelector('[data-testid^="qo-now-account-settings-"]')).toBeNull()
  })

  it('draws nothing for a member, who reads no accounts', () => {
    draw([], [], { accounts: { kind: 'admin_only' } })
    expect(host.querySelector('[data-testid="qo-now-accounts"]')).toBeNull()
  })
})
