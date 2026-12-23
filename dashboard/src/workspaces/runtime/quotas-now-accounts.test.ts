// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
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
    account_fact_noted_at: null,
    standing,
    last_success: null,
  }
}

interface Row {
  readonly scope: ProviderUsageScope
  readonly runtime: RuntimeResolution
}

/** One account whose one runtime has the account's own standing. */
function account(
  id: string,
  standing: RuntimeStanding,
  runtimeExtra: Partial<RuntimeResolution> = {},
  accountFactNotedAt: number | null = null,
): Row {
  return {
    scope: {
      scope: `account:${id}`,
      scope_id: id,
      credential_source: { kind: 'env', name: `${id.toUpperCase()}_KEY` },
      runtime_ids: [`${id}.m`],
      credential_state: 'configured',
      providers: [{ id, display_name: id }],
      standing,
      account_fact_noted_at: accountFactNotedAt,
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

  it('says when a refusing account last refused, in its own line and in the line of its runtime', () => {
    // The two reads behind the lines can be a moment apart, so each line
    // draws its own row's time.
    const runtimeSaid = NOW - 720
    const accountSaid = NOW - 120
    const rows = [
      account('unpaid', standingOf('blocked_account', 'payment', NOW + 180, 'masc'), { account_fact_noted_at: runtimeSaid }, accountSaid),
      account('nokey', standingOf('blocked_account', 'key_missing')),
    ]
    draw(propsFor(rows, [declaredLane(rows)]))
    const lineOf = (id: string) =>
      host.querySelector(`[data-testid="qo-now-account-${id}"] [data-testid="qo-now-account-standing"]`)!.textContent!.trim()
    const refused = (at: number) => `결제 · ${formatPastInstant(at, NOW)} · 다시 확인 ${formatQuotaInstant(NOW + 180, NOW)}`
    expect(lineOf('unpaid')).toBe(refused(accountSaid))
    expect(host.querySelector('[data-testid="qo-now-account-unpaid"] .rt-status-label')!.textContent!.trim())
      .toBe(`막힘 (계정) · ${refused(runtimeSaid)}`)
    expect(lineOf('nokey')).toBe('키 없음')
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

  it('filters across folded deferred and no-lane groups, auto-opens matching groups, and restores folded state on Escape', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    const outside = account('outside', standingOf('verified'))
    draw(propsFor([...rows, outside], [declaredLane(rows)]))

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-now-search"]')!
    const count = () => host.querySelector('[data-testid="qo-now-match-count"]')!.textContent?.trim()
    expect(count()).toBe('3개 계정')
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!.open).toBe(false)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-no-lane"]')!.open).toBe(false)

    // `/` shortcut focuses the search input when not in an editable target.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(search)

    // Searching a folded deferred account auto-opens deferred and omits empty groups.
    act(() => {
      fireEvent.change(search, { target: { value: 'later' } })
    })
    expect(count()).toBe('1 / 3')
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!.open).toBe(true)
    expect(host.querySelector('[data-testid="qo-now-verified"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-now-no-lane"]')).toBeNull()

    // Searching the folded no-lane group opens no-lane.
    act(() => {
      fireEvent.change(search, { target: { value: 'outside' } })
    })
    expect(count()).toBe('1 / 3')
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-no-lane"]')!.open).toBe(true)
    expect(host.querySelector('[data-testid="qo-now-deferred"]')).toBeNull()

    // Escape clears the query and restores the previous folded state of both groups.
    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(search.value).toBe('')
    expect(count()).toBe('3개 계정')
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!.open).toBe(false)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-no-lane"]')!.open).toBe(false)

    // Escape on an already empty query blurs the search input.
    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(document.activeElement).not.toBe(search)
  })

  it('finds a parent account by child runtime model or id and shows empty filter state on no matches', () => {
    const ok = account('alpha', standingOf('verified'), {
      id: 'alpha.claude-sonnet-4-6',
      model: 'claude-sonnet-4-6',
      provider: 'anthropic',
      provider_id: 'alpha',
    })
    const other = account('beta', standingOf('verified'), {
      id: 'beta.gpt-5',
      model: 'gpt-5',
      provider: 'openai',
      provider_id: 'beta',
    })
    const rows: Row[] = [
      { ...ok, scope: { ...ok.scope, runtime_ids: [ok.runtime.id] } },
      { ...other, scope: { ...other.scope, runtime_ids: [other.runtime.id] } },
    ]
    draw(propsFor(rows, [declaredLane(rows)]))

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-now-search"]')!
    act(() => {
      fireEvent.change(search, { target: { value: 'sonnet-4-6' } })
    })
    expect(inGroup('verified', 'alpha')).toBe(true)
    expect(inGroup('verified', 'beta')).toBe(false)
    expect(host.querySelector('[data-testid="qo-now-match-count"]')!.textContent?.trim()).toBe('1 / 2')

    act(() => {
      fireEvent.change(search, { target: { value: 'alpha.claude-sonnet' } })
    })
    expect(inGroup('verified', 'alpha')).toBe(true)

    act(() => {
      fireEvent.change(search, { target: { value: 'no-such-runtime' } })
    })
    expect(host.querySelector('[data-testid="qo-now-match-count"]')!.textContent?.trim()).toBe('0 / 2')
    expect(host.querySelector('[data-testid="qo-now-empty-filter"]')?.textContent).toContain('검색 조건에 맞는 계정이 없습니다.')
  })

  it('toggles all runtime detail disclosures and opens folded groups when expanding all', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    draw(propsFor(rows, [declaredLane(rows)]))

    const expandBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-now-expand-all"]')!
    const detailEls = () => [...host.querySelectorAll<HTMLDetailsElement>('details.qo-now-acct-body')]
    expect(expandBtn.textContent).toBe('런타임 모두 펼치기')
    expect(expandBtn.getAttribute('aria-pressed')).toBe('false')
    expect(detailEls().every((el) => !el.open)).toBe(true)
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!.open).toBe(false)

    act(() => {
      expandBtn.click()
    })
    expect(expandBtn.textContent).toBe('런타임 모두 접기')
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
    expect(host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!.open).toBe(true)
    expect(detailEls().every((el) => el.open)).toBe(true)

    // Collapsing a single row individually via summary click updates the global toggle state.
    const firstSummary = host.querySelector<HTMLElement>('summary.qo-now-acct-line')!
    act(() => {
      fireEvent.click(firstSummary)
    })
    expect(detailEls()[0]!.open).toBe(false)
    expect(expandBtn.textContent).toBe('런타임 모두 펼치기')
    expect(expandBtn.getAttribute('aria-pressed')).toBe('false')

    // Enter and Space on summary toggle through the same single-owner state; IME Enter is ignored.
    act(() => {
      fireEvent.keyDown(firstSummary, { key: 'Enter', isComposing: true })
    })
    expect(detailEls()[0]!.open).toBe(false)
    act(() => {
      fireEvent.keyDown(firstSummary, { key: 'Enter' })
    })
    expect(detailEls()[0]!.open).toBe(true)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
    act(() => {
      fireEvent.keyDown(firstSummary, { key: ' ' })
    })
    expect(detailEls()[0]!.open).toBe(false)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('false')

    // Expanding again opens every row, and clicking once more closes every row.
    act(() => {
      expandBtn.click()
    })
    expect(detailEls().every((el) => el.open)).toBe(true)
    act(() => {
      expandBtn.click()
    })
    expect(expandBtn.textContent).toBe('런타임 모두 펼치기')
    expect(expandBtn.getAttribute('aria-pressed')).toBe('false')
    expect(detailEls().every((el) => !el.open)).toBe(true)
  })

  it('preserves row expansion across filter/remount (expand all -> filter -> clear)', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    const outside = account('outside', standingOf('verified'))
    draw(propsFor([...rows, outside], [declaredLane(rows)]))

    const expandBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-now-expand-all"]')!
    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-now-search"]')!
    const detailOf = (id: string) =>
      host.querySelector<HTMLDetailsElement>(`[data-testid="qo-now-account-${id}"] details.qo-now-acct-body`)!

    act(() => {
      expandBtn.click()
    })
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
    expect(expandBtn.textContent).toBe('런타임 모두 접기')

    act(() => {
      fireEvent.change(search, { target: { value: 'later' } })
    })
    expect(detailOf('later').open).toBe(true)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')

    act(() => {
      fireEvent.change(search, { target: { value: '' } })
    })
    expect(detailOf('ok').open).toBe(true)
    expect(detailOf('later').open).toBe(true)
    expect(detailOf('outside').open).toBe(true)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
    expect(expandBtn.textContent).toBe('런타임 모두 접기')
  })

  it('scopes expand-all to filtered subset and reflects partial expansion after clear', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    const outside = account('outside', standingOf('verified'))
    draw(propsFor([...rows, outside], [declaredLane(rows)]))

    const expandBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-now-expand-all"]')!
    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-now-search"]')!
    const detailOf = (id: string) =>
      host.querySelector<HTMLDetailsElement>(`[data-testid="qo-now-account-${id}"] details.qo-now-acct-body`)!

    act(() => {
      fireEvent.change(search, { target: { value: 'later' } })
    })
    act(() => {
      expandBtn.click()
    })
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
    expect(detailOf('later').open).toBe(true)

    act(() => {
      fireEvent.change(search, { target: { value: '' } })
    })
    expect(detailOf('later').open).toBe(true)
    expect(detailOf('ok').open).toBe(false)
    expect(detailOf('outside').open).toBe(false)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('false')
    expect(expandBtn.textContent).toBe('런타임 모두 펼치기')

    act(() => {
      expandBtn.click()
    })
    expect(detailOf('ok').open).toBe(true)
    expect(detailOf('later').open).toBe(true)
    expect(detailOf('outside').open).toBe(true)
    expect(expandBtn.getAttribute('aria-pressed')).toBe('true')
  })

  it('folds and unfolds matched groups while filtering, re-opens on expand-all, and restores pre-search fold state', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('later', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    draw(propsFor(rows, [declaredLane(rows)]))

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-now-search"]')!
    const expandBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-now-expand-all"]')!
    const deferred = () => host.querySelector<HTMLDetailsElement>('[data-testid="qo-now-deferred"]')!
    expect(deferred().open).toBe(false)

    act(() => {
      fireEvent.change(search, { target: { value: 'later' } })
    })
    expect(deferred().open).toBe(true)

    act(() => {
      fireEvent.click(deferred().querySelector('summary')!)
    })
    expect(deferred().open).toBe(false)

    act(() => {
      fireEvent.click(deferred().querySelector('summary')!)
    })
    expect(deferred().open).toBe(true)

    act(() => {
      fireEvent.click(deferred().querySelector('summary')!)
    })
    expect(deferred().open).toBe(false)

    act(() => {
      expandBtn.click()
    })
    expect(deferred().open).toBe(true)
    expect(deferred().querySelector<HTMLDetailsElement>('details.qo-now-acct-body')!.open).toBe(true)

    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(search.value).toBe('')
    expect(deferred().open).toBe(false)
  })

  it('steps focus across visible account summaries with IME-safe j/k and Home/End, skips folded groups, and ignores composing keys', () => {
    const rows = [
      account('ok', standingOf('verified')),
      account('down', standingOf('blocked', 'connection')),
      account('folded', standingOf('deferred', 'rate', NOW + 600, 'masc')),
    ]
    draw(propsFor(rows, [declaredLane(rows)]))

    const summaryOf = (id: string) =>
      host.querySelector<HTMLElement>(`[data-testid="qo-now-account-${id}"] summary.qo-now-acct-line`)!
    const acctOf = (id: string) =>
      host.querySelector<HTMLElement>(`[data-testid="qo-now-account-${id}"]`)!

    // Composing keydowns (isComposing: true or legacy keyCode: 229) are ignored.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', isComposing: true, bubbles: true, cancelable: true }))
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', keyCode: 229, bubbles: true, cancelable: true }))
    })
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBeNull()

    // Physical KeyJ with Korean 2-beolsik key 'ㅓ' focuses the first visible summary.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('ok'))
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBe('true')

    // Plain 'j' moves to the second visible summary.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('down'))
    expect(acctOf('down').getAttribute('data-kbd-active')).toBe('true')
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBeNull()

    // Another 'j' clamps at the last visible row and skips the folded deferred account.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('down'))
    expect(acctOf('folded').getAttribute('data-kbd-active')).toBeNull()

    // Physical KeyK with Korean 'ㅏ' moves back to the first visible row.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅏ', code: 'KeyK', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('ok'))
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBe('true')

    // End jumps to the last visible summary (skipping folded deferred group); Home returns to the first.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('down'))
    expect(acctOf('down').getAttribute('data-kbd-active')).toBe('true')
    expect(acctOf('folded').getAttribute('data-kbd-active')).toBeNull()

    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(summaryOf('ok'))
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBe('true')

    // Escape clears the active keyboard highlight.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    })
    expect(acctOf('ok').getAttribute('data-kbd-active')).toBeNull()
  })
})
