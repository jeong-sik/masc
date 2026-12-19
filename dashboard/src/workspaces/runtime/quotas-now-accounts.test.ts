// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ROUTE } from '../../routes/paths'
import { enrichQuotaScopes } from './quota-scope-view'
import { formatPastInstant, formatQuotaInstant } from './quotas-freshness'
import { NowAccountStandings, NowLaneLines, type NowStandingsProps } from './quotas-now-accounts'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import type {
  ProviderUsageScope,
  RuntimeAssignment,
  RuntimeExactLanes,
  RuntimeLaneSnapshot,
  RuntimeResolution,
  RuntimeStanding,
} from './types'

const NOW = 1_700_000_000

function runtime(id: string, standing: RuntimeStanding): RuntimeResolution {
  return {
    id,
    provider: id,
    provider_id: id,
    model: 'm',
    model_table_id: 'm',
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

interface Row {
  readonly scope: ProviderUsageScope
  readonly runtime: RuntimeResolution
}

/** One account whose one runtime has the account's own standing. */
function account(id: string, standing: RuntimeStanding, runtimeExtra: Partial<RuntimeResolution> = {}): Row {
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
    runtime: { ...runtime(`${id}.m`, standing), ...runtimeExtra },
  }
}

const declaredLane = (rows: readonly Row[]): RuntimeLaneSnapshot =>
  ({ id: 'lane', declared: true, runtime_ids: rows.map((row) => row.runtime.id), order: 'fixed' })

function propsFor(
  rows: readonly Row[],
  lanes: readonly RuntimeLaneSnapshot[],
  assignments: readonly RuntimeAssignment[] = [],
  overrides: Partial<NowStandingsProps> = {},
  exactLanes: RuntimeExactLanes = { state: 'read', lanes: [] },
): NowStandingsProps {
  const runtimes = rows.map((row) => row.runtime)
  const enriched = enrichQuotaScopes({
    scopes: rows.map((row) => row.scope),
    accountEmails: new Map(),
    runtimes,
    lanes,
    assignments,
    history: null,
    nowUnix: NOW,
  })
  return {
    resolved: {
      kind: 'ready',
      data: {
        config_path: null,
        default_route: null,
        spare_lane: null,
        default_runtime: null,
        runtimes,
        lanes,
        exact_lanes: exactLanes,
        assignments,
      },
    },
    accounts: { kind: 'ready', data: enriched },
    accountEmails: new Map(),
    nowUnix: NOW,
    canManageHost: true,
    onInspect: () => {},
    onNavigate: () => {},
    ...overrides,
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

  const draw = (props: NowStandingsProps) => {
    act(() => {
      render(html`
        <div>
          <${NowLaneLines} ...${props} />
          <${NowAccountStandings} ...${props} />
        </div>
      `, { container: host })
    })
  }
  const inGroup = (group: string, id: string) =>
    host.querySelector(`[data-testid="qo-now-${group}"] [data-testid="qo-now-account-${id}"]`) !== null

  it('opens verified and blocked accounts and folds deferred, unverified and lane-less ones apart', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('nokey', standingOf('blocked_account', 'key_missing')),
      account('down', standingOf('blocked', 'connection')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
      account('sooner', standingOf('deferred', 'window', NOW + 120)),
      account('quiet', UNVERIFIED),
    ]
    const outside = account('outside', standingOf('verified'))
    draw(propsFor([...rows, outside], [declaredLane(rows)]))

    expect(inGroup('verified', 'ok')).toBe(true)
    expect(inGroup('blocked', 'nokey')).toBe(true)
    expect(inGroup('blocked', 'down')).toBe(true)
    expect(inGroup('deferred', 'later')).toBe(true)
    expect(inGroup('deferred', 'sooner')).toBe(true)
    expect(inGroup('unverified', 'quiet')).toBe(true)
    // No lane calls it, so it is not counted as verified for any Keeper.
    expect(inGroup('no-lane', 'outside')).toBe(true)
    expect(inGroup('verified', 'outside')).toBe(false)

    // Shown open are plain groups; the other three are folded.
    expect(host.querySelector('[data-testid="qo-now-verified"]')!.tagName).toBe('DIV')
    expect(host.querySelector('[data-testid="qo-now-blocked"]')!.tagName).toBe('DIV')
    const deferred = host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!
    expect(deferred.open).toBe(false)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-unverified"]')!.open).toBe(false)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-no-lane"]')!.open).toBe(false)
    // The folded head names the earliest end, not the other one.
    const head = deferred.querySelector('summary')!.textContent ?? ''
    expect(head).toContain(formatQuotaInstant(NOW + 120, NOW))
    expect(head).not.toContain(formatQuotaInstant(NOW + 600, NOW))
  })

  it('counts an account in a lane a Keeper assignment makes on its own as in a lane, as the Keeper line does', () => {
    // A Keeper on a bare runtime id dispatches through an undeclared lane of that id.
    const bare = account('bare', standingOf('verified'))
    const lanes: RuntimeLaneSnapshot[] = [{ id: bare.runtime.id, declared: false, runtime_ids: [bare.runtime.id], order: 'fixed' }]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'k1', assignment_source: 'explicit', resolved: { kind: 'lane', id: bare.runtime.id } },
    ]
    draw(propsFor([bare], lanes, assignments))

    expect(inGroup('verified', 'bare')).toBe(true)
    expect(host.querySelector('[data-testid="qo-keeper-line"]')).toBeNull()
  })

  it('names the Keepers whose lane holds no verified account, and only those', () => {
    const ok = account('ok', standingOf('verified'))
    const held = account('held', standingOf('deferred', 'window', NOW + 600))
    const lanes: RuntimeLaneSnapshot[] = [
      { id: 'lane-ok', declared: true, runtime_ids: [ok.runtime.id], order: 'fixed' },
      { id: 'lane-held', declared: true, runtime_ids: [held.runtime.id], order: 'fixed' },
    ]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'k-ok', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-ok' } },
      { keeper: 'k-held', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-held' } },
    ]
    const onInspect = vi.fn()
    draw(propsFor([ok, held], lanes, assignments, { onInspect }))

    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-keepers-without-verified"]')!.click())
    const drawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: drawer })
    const named = [...drawer.querySelectorAll('[data-testid="qo-keepers-without-verified-list"] li')].map((li) => li.textContent)
    expect(named).toEqual(['k-held'])
  })

  it('counts an account only an Exact lane walks as in a lane', () => {
    const librarian = account('librarian', standingOf('verified'))
    draw(propsFor([librarian], [], [], {}, {
      state: 'read',
      lanes: [{ id: 'librarian_exact', runtime_ids: [librarian.runtime.id] }],
    }))

    expect(inGroup('verified', 'librarian')).toBe(true)
    expect(host.querySelector('[data-testid="qo-exact-lane-line"]')).toBeNull()
  })

  it('names the Exact lanes with no verified account, an empty one included, and only those', () => {
    const ok = account('ok', standingOf('verified'))
    const held = account('held', standingOf('deferred', 'window', NOW + 600))
    const onInspect = vi.fn()
    draw(propsFor([ok, held], [], [], { onInspect }, {
      state: 'read',
      lanes: [
        { id: 'verifier_exact', runtime_ids: [ok.runtime.id] },
        { id: 'librarian_exact', runtime_ids: [held.runtime.id] },
        { id: 'board_attention_exact', runtime_ids: [] },
      ],
    }))

    expect(host.querySelector('[data-testid="qo-keeper-line"]')).toBeNull()
    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-exact-lanes-without-verified"]')!.click())
    const drawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: drawer })
    const named = [...drawer.querySelectorAll('[data-testid="qo-exact-lanes-without-verified-list"] li')]
      .map((li) => li.textContent)
    expect(named).toEqual(['board_attention_exact', 'librarian_exact'])
  })

  it('says when the Exact lanes could not be read, and that lane-less accounts were held to Keeper lanes only', () => {
    const outside = account('outside', standingOf('verified'))
    draw(propsFor([outside], [], [], {}, { state: 'unavailable', reason: 'registry busy' }))

    expect(host.querySelector('[data-testid="qo-exact-lanes-unread"]')!.textContent).toContain('registry busy')
    expect(host.querySelector('[data-testid="qo-exact-lanes-without-verified"]')).toBeNull()
    expect(inGroup('no-lane', 'outside')).toBe(true)
    expect(host.querySelector('[data-testid="qo-now-no-lane-keeper-only"]')).not.toBeNull()
  })

  it('links a missing or refused key to that account in the settings, and no other block', () => {
    const onNavigate = vi.fn()
    const rows = [
      account('nokey', standingOf('blocked_account', 'key_missing')),
      account('refused', standingOf('blocked_account', 'credential')),
      account('payment', standingOf('blocked_account', 'payment')),
      account('down', standingOf('blocked', 'connection')),
    ]
    draw(propsFor(rows, [declaredLane(rows)], [], { onNavigate }))
    const link = (id: string) => host.querySelector<HTMLButtonElement>(`[data-testid="qo-now-account-settings-${id}"]`)

    expect(link('nokey')).not.toBeNull()
    expect(link('refused')).not.toBeNull()
    expect(link('payment')).toBeNull()
    expect(link('down')).toBeNull()
    act(() => link('refused')!.click())
    expect(onNavigate).toHaveBeenCalledWith(`${ROUTE.settings}?key=providers.refused`)
  })

  it('shows no settings link to a session that cannot edit the host config', () => {
    const rows = [account('nokey', standingOf('blocked_account', 'key_missing'))]
    draw(propsFor(rows, [declaredLane(rows)], [], { canManageHost: false }))
    expect(host.querySelector('[data-testid^="qo-now-account-settings-"]')).toBeNull()
  })

  it('says when a blocked account last failed', () => {
    const failedAt = NOW - 300
    const rows = [account('down', standingOf('blocked', 'connection'), {
      failed_attempt: { noted_at: failedAt, failure: 'network_transient', recorded_by: 'driver' },
    })]
    draw(propsFor(rows, [declaredLane(rows)]))
    const line = host.querySelector('[data-testid="qo-now-account-down"] [data-testid="qo-now-account-standing"]')!
    expect(line.textContent).toContain(formatPastInstant(failedAt, NOW))
  })

  it('draws neither the Keeper line nor the accounts for a member, who reads no accounts', () => {
    const held = account('held', standingOf('deferred', 'window', NOW + 600))
    const assignments: RuntimeAssignment[] = [
      { keeper: 'k-held', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane' } },
    ]
    draw(propsFor([held], [declaredLane([held])], assignments, { accounts: { kind: 'admin_only' } }))
    expect(host.querySelector('[data-testid="qo-keeper-line"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-now-accounts"]')).toBeNull()
  })
})
