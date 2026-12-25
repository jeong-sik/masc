// @vitest-environment jsdom

import { signal } from '@preact/signals-react'
import { act, cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { enrichQuotaScopes, summarizeScopeHistory } from './quota-scope-view'
import { openAccountDrawer, type AccountHistoryRead } from './quotas-account-drawer'
import { OWN_LIMIT_WORDS, type OwnLimit } from './own-limit-words'
import { formatPastInstant } from './quotas-freshness'
import { NowAccountStandings } from './quotas-now-accounts'
import {
  contextWindowLabel,
  credentialStateLabel,
  runtimeIdentityParts,
  shouldHighlightCredentialState,
  standingTone,
} from './runtime-info-format'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import type {
  ProviderUsageHistoryPoint,
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeAssignment,
  RuntimeCredentialState,
  RuntimeLaneSnapshot,
  RuntimeResolution,
  WorkspaceInspectPayload,
} from './types'

const NOW = 1_700_000_000

afterEach(() => {
  cleanup()
})

function makeRuntime(overrides: Partial<RuntimeResolution> = {}): RuntimeResolution {
  return {
    id: 'claude_sub.sonnet',
    provider: 'Claude Sub',
    provider_id: 'claude_sub',
    model: 'claude-sonnet-4-6',
    effective_max_context: 200_000,
    max_output_tokens: 16_000,
    is_local: false,
    credential_state: 'configured',
    quota_rest: null,
    account_fact_noted_at: null,
    standing: standingOf('verified'),
    last_success: { started_at: NOW - 120, at: NOW - 60 },
    ...overrides,
  }
}

function makeScope(runtimeIds: readonly string[], overrides: Partial<ProviderUsageScope> = {}): ProviderUsageScope {
  return {
    scope: 'account:claude',
    scope_id: 'scope-claude',
    credential_source: { kind: 'env', name: 'CLAUDE_KEY' },
    runtime_ids: runtimeIds,
    credential_state: 'configured',
    providers: [{ id: 'claude_sub', display_name: 'Claude Sub' }],
    state: 'not_reported_since_start',
    windows: [],
    standing: standingOf('verified'),
    account_fact_noted_at: null,
    ...overrides,
  }
}

describe('runtime-info-format', () => {
  it('maps every RuntimeStanding state and null to its semantic tone', () => {
    expect(standingTone(null)).toBe('idle')
    expect(standingTone(standingOf('verified'))).toBe('ok')
    expect(standingTone(UNVERIFIED)).toBe('idle')
    expect(standingTone(standingOf('deferred', 'rate', NOW + 60))).toBe('warn')
    expect(standingTone(standingOf('blocked', 'connection'))).toBe('bad')
    expect(standingTone(standingOf('blocked_account', 'key_missing'))).toBe('bad')
  })

  it('marks a credential a person has to look at, and leaves a working one plain', () => {
    const cases: readonly (readonly [RuntimeCredentialState, string, boolean])[] = [
      ['configured', 'ok', false],
      ['not_required', 'idle', false],
      ['client_managed', 'info', true],
      ['person_scoped', 'info', true],
      ['missing', 'bad', true],
      ['unconfigured', 'warn', true],
    ]
    expect(credentialStateLabel(undefined)).toBeNull()
    expect(shouldHighlightCredentialState(undefined)).toBe(false)
    for (const [state, tone, highlight] of cases) {
      expect(credentialStateLabel(state)?.tone).toBe(tone)
      expect(shouldHighlightCredentialState(state)).toBe(highlight)
    }
  })

  it('formats context window and output token labels using compact numbers', () => {
    expect(contextWindowLabel(200_000)).toBe('200k ctx')
    expect(contextWindowLabel(200_000, 16_000)).toBe('200k ctx · 출력 16k')
    expect(contextWindowLabel(1_048_576, 32_768)).toBe('1.05M ctx · 출력 32.8k')
    expect(contextWindowLabel(null, 8_000)).toBe('출력 8k')
    expect(contextWindowLabel(0, null)).toBeNull()
    expect(contextWindowLabel(undefined, undefined)).toBeNull()
  })

  it('extracts primary model, provider label, technical id, locality, and slot kind', () => {
    const rt = makeRuntime({ is_local: true, exact_slot_kind: 'cli' })
    expect(runtimeIdentityParts(rt.id, rt)).toEqual({
      primaryModel: 'claude-sonnet-4-6',
      providerLabel: 'Claude Sub',
      technicalId: 'claude_sub.sonnet',
      showTechnicalId: true,
      isLocal: true,
      slotKind: 'cli',
    })
    expect(runtimeIdentityParts('ghost.model', undefined)).toEqual({
      primaryModel: 'ghost.model',
      providerLabel: null,
      technicalId: 'ghost.model',
      showTechnicalId: false,
      isLocal: false,
      slotKind: null,
    })
    const sameId = makeRuntime({ id: 'same-id', model: 'same-id', provider: '', provider_id: 'openai' })
    expect(runtimeIdentityParts('same-id', sameId)).toMatchObject({
      primaryModel: 'same-id',
      providerLabel: 'openai',
      showTechnicalId: false,
    })
  })
})

describe('runtime info clarity surfaces', () => {
  it('renders structured runtime rows and standing tone on NowAccountStandings', () => {
    const rt = makeRuntime({
      is_local: true,
      capabilities: { supports_image_input: true, supports_image_output: true },
    })
    const scope = makeScope([rt.id])
    const lanes: RuntimeLaneSnapshot[] = [{ id: 'primary', runtime_ids: [rt.id], order: 'fixed' }]
    const enriched = enrichQuotaScopes({
      scopes: [scope],
      accountEmails: new Map(),
      runtimes: [rt],
      lanes,
      assignments: [],
      nowUnix: NOW,
    })
    const view = render(html`
      <${NowAccountStandings}
        resolved=${{
          kind: 'ready',
          data: {
            runtimes: [rt],
            lanes,
            exact_lanes: { state: 'read', lanes: [] },
            assignments: [],
          },
        }}
        accounts=${{ kind: 'ready', data: enriched }}
        accountEmails=${new Map()}
        nowUnix=${NOW}
        canManageHost=${true}
        onInspect=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    const standingEl = view.getByTestId('qo-now-account-standing')
    expect(standingEl.getAttribute('data-tone')).toBe('ok')

    const accountEl = view.getByTestId('qo-now-account-scope-claude')
    const row = accountEl.querySelector('li.rt-info-row')
    expect(row).not.toBeNull()
    expect(row?.textContent).toContain('claude-sonnet-4-6')
    expect(row?.textContent).toContain('claude_sub.sonnet')
    expect(row?.textContent).toContain('200k ctx · 출력 16k')
    expect(row?.textContent).toContain('Vision')
    expect(row?.textContent).toContain('Image Gen')
    expect(row?.textContent).toContain('로컬')
    expect(row?.querySelector('.rt-status-label')?.getAttribute('data-tone')).toBe('ok')
  })

  it('renders drawer runtime cards, credential badge, failed attempt reason, and impact chips', () => {
    const rtMissing = makeRuntime({
      id: 'quota.one',
      model: 'gpt-5',
      provider: 'OpenAI',
      provider_id: 'openai',
      credential_state: 'missing',
      standing: standingOf('blocked', 'connection'),
      failed_attempt: { noted_at: NOW - 90, failure: 'provider_timeout', recorded_by: 'driver' },
    })
    const rtConfigured = makeRuntime({
      id: 'quota.two',
      model: 'gpt-5-mini',
      provider: 'OpenAI',
      provider_id: 'openai',
      credential_state: 'configured',
      standing: standingOf('verified'),
    })
    const scope = makeScope([rtMissing.id, rtConfigured.id], {
      standing: standingOf('deferred', 'window', NOW + 600),
    })
    const lanes: RuntimeLaneSnapshot[] = [{ id: 'coding', runtime_ids: [rtMissing.id], order: 'fixed' }]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'alpha-keeper', resolved: { kind: 'lane', id: 'coding' } },
    ]
    const [enriched] = enrichQuotaScopes({
      scopes: [scope],
      accountEmails: new Map(),
      runtimes: [rtMissing, rtConfigured],
      lanes,
      assignments,
      nowUnix: NOW,
    })

    const onInspect = vi.fn<(next: WorkspaceInspectPayload) => void>()
    openAccountDrawer(enriched!, {
      nowUnix: NOW,
      canManageProviders: true,
      readHistory: () => ({ history: null, note: null }),
      credentialsHref: () => '/models',
      onInspect,
      onNavigate: vi.fn(),
    })
    expect(onInspect).toHaveBeenCalledTimes(1)
    const renderDrawer = onInspect.mock.calls[0]![0].render
    expect(renderDrawer).toBeTypeOf('function')
    const view = render(renderDrawer!())

    const standing = view.getByTestId('quota-detail-standing')
    expect(standing.classList.contains('rt-status-label')).toBe(true)
    expect(standing.getAttribute('data-tone')).toBe('warn')

    const runtimesEl = view.getByTestId('quota-detail-runtimes')
    expect(runtimesEl.textContent).toContain('quota.one')
    expect(runtimesEl.textContent).toContain('quota.two')
    expect(runtimesEl.textContent).toContain('키 없음')
    expect(runtimesEl.textContent).not.toContain('설정됨')
    expect(runtimesEl.textContent).toContain('제공자 응답 시간 초과')

    expect(view.container.querySelectorAll('.rt-impact-group')).toHaveLength(3)
    expect(view.container.querySelector('.rt-impact-chips .kb-chip')?.textContent).toContain('alpha-keeper')
  })

  function drawerOf(account: Partial<ProviderUsageScope>, runtimes: readonly RuntimeResolution[], points: readonly ProviderUsageHistoryPoint[] = []) {
    const [enriched] = enrichQuotaScopes({
      scopes: [makeScope(runtimes.map((rt) => rt.id), account)],
      accountEmails: new Map(),
      runtimes,
      lanes: [],
      assignments: [],
      nowUnix: NOW,
    })
    const onInspect = vi.fn<(next: WorkspaceInspectPayload) => void>()
    openAccountDrawer(enriched!, {
      nowUnix: NOW,
      canManageProviders: true,
      readHistory: (scope) => ({
        history: points.length === 0 ? null : summarizeScopeHistory(scope, {
          state: 'ready', days: 7, generated_at: NOW, sampling: 'daily', unreadable_reports: 0, reported_no_windows: [], undecodable_points: 0, points,
        }),
        note: null,
      }),
      credentialsHref: () => '/models',
      onInspect,
      onNavigate: vi.fn(),
    })
    const view = render(onInspect.mock.calls[0]![0].render!())
    return {
      view,
      text: view.container.textContent,
      account: view.getByTestId('quota-detail-standing').textContent,
      runtimes: view.getByTestId('quota-detail-runtimes').textContent,
    }
  }

  it('names a limit in the drawer as the list does, and tells two of one kind apart', () => {
    const limited = (limit_id: string | null, limit: OwnLimit, label: string): ProviderUsageWindow => ({
      limit_id,
      window: { kind: 'own_limit', limit, label },
      utilization: { unit: 'percent', value: 12 },
      resets_at: NOW + 600,
      observed_at: NOW - 60,
      source: 'fixture',
      role: 'gates_model_calls',
    })
    const { text } = drawerOf(
      { windows: [limited(null, 'CURRENT', 'window'), limited('a', 'MONTH', 'monthly'), limited('b', 'MONTH', 'monthly')] },
      [makeRuntime({})],
    )
    expect(text).toContain(OWN_LIMIT_WORDS.CURRENT.ko)
    expect(text).toContain(`${OWN_LIMIT_WORDS.MONTH.ko} (a)`)
    expect(text).toContain(`${OWN_LIMIT_WORDS.MONTH.ko} (b)`)
    expect(text).not.toContain('window')
    expect(text).not.toContain('monthly')
  })

  it('names a limit in the history of the drawer too, and tells its days apart by no id', () => {
    const month = (limit_id: string, day: number): ProviderUsageHistoryPoint => ({
      scope_id: makeScope([]).scope_id, source: 'fixture', limit_id, window: { kind: 'own_limit', limit: 'MONTH', label: 'monthly' },
      observed_at: NOW - day * 86_400, resets_at: null, utilization: { unit: 'percent', value: 12 },
    })
    const rows = (points: readonly ProviderUsageHistoryPoint[]) => {
      const { view } = drawerOf({}, [makeRuntime({})], points)
      const names = [...view.container.querySelectorAll('tbody tr')].map((row) => row.children[1]?.textContent)
      view.unmount()
      return names
    }
    expect(rows([month('a', 0), month('a', 1)])).toEqual([OWN_LIMIT_WORDS.MONTH.ko, OWN_LIMIT_WORDS.MONTH.ko])
    expect(rows([month('a', 0), month('b', 0)])).toEqual([`${OWN_LIMIT_WORDS.MONTH.ko} (a)`, `${OWN_LIMIT_WORDS.MONTH.ko} (b)`])
  })

  it('shows the history in an open drawer once its read ends', () => {
    const [enriched] = enrichQuotaScopes({
      scopes: [makeScope([])], accountEmails: new Map(), runtimes: [], lanes: [], assignments: [], nowUnix: NOW,
    })
    const read = signal<AccountHistoryRead>({ history: null, note: 'reading' })
    const onInspect = vi.fn<(next: WorkspaceInspectPayload) => void>()
    openAccountDrawer(enriched!, {
      nowUnix: NOW, canManageProviders: true, readHistory: () => read.value,
      credentialsHref: () => '/models', onInspect, onNavigate: vi.fn(),
    })
    const view = render(onInspect.mock.calls[0]![0].render!())
    expect(view.queryByText('reading')).not.toBeNull()
    act(() => { read.value = { history: { days: 14, observedDays: 0, exhaustedDays: 0, peakPct: null, points: [] }, note: null } })
    expect(view.queryByText('reading')).toBeNull()
  })

  it('says in the drawer when a refusing account and its runtime were last refused', () => {
    const refusing = standingOf('blocked_account', 'payment')
    const drawer = drawerOf(
      { standing: refusing, account_fact_noted_at: NOW - 120 },
      [makeRuntime({ standing: refusing, account_fact_noted_at: NOW - 720 })],
    )
    expect(drawer.account).toContain(`결제 · ${formatPastInstant(NOW - 120, NOW)}`)
    expect(drawer.runtimes).toContain(`결제 · ${formatPastInstant(NOW - 720, NOW)}`)
  })

  it('dates in the drawer an account its runtimes block by the cause it names', () => {
    const failed = (id: string, cause: 'connection' | 'provider', at: number) => makeRuntime({
      id,
      standing: standingOf('blocked', cause),
      failed_attempt: { noted_at: at, failure: 'network_transient', recorded_by: 'driver' },
    })
    const drawer = drawerOf(
      { standing: standingOf('blocked', 'connection') },
      [failed('claude_sub.one', 'connection', NOW - 720), failed('claude_sub.two', 'provider', NOW - 120)],
    )
    expect(drawer.account).toContain(formatPastInstant(NOW - 720, NOW))
  })
})
