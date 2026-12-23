// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { LanesTab } from './lanes-tab'
import { buildRoutingOverviewModel, filterRoutingRows } from './routing-overview-model'
import { RoutingOverviewTable } from './routing-overview-table'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import type {
  RuntimeProbePayload,
  RuntimeResolution,
  RuntimeResolvedPayload,
} from './types'

const NOW = 1_700_000_000

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
})

function rt(id: string, overrides: Partial<RuntimeResolution> = {}): RuntimeResolution {
  const [provider = id, model = id] = id.split('.')
  return {
    id,
    provider,
    provider_id: provider,
    model,
    model_table_id: model,
    effective_max_context: 200_000,
    max_context_source: 'capability',
    max_output_tokens: 16_000,
    is_local: false,
    is_default: false,
    quota_rest: null,
    account_fact_noted_at: null,
    standing: standingOf('verified'),
    last_success: { started_at: NOW - 60, at: NOW - 30 },
    ...overrides,
  }
}

function makeProbe(rows: readonly { readonly runtime_id: string; readonly latency_ms: number | null }[]): RuntimeProbePayload {
  return {
    generated_at: '2026-12-20T00:00:00Z',
    cache_ttl_sec: 30,
    cache_age_sec: 1,
    cache_hit: false,
    refresh_state: 'fresh',
    probe: {
      status: 'ok',
      probe_ok: true,
      checked_at: '2026-12-20T00:00:00Z',
      summary: {
        runtimes: rows.length,
        probed: rows.length,
        reachable: rows.length,
        failed: 0,
        skipped: 0,
        default_runtime_id: null,
      },
      providers: rows.map((row) => ({
        runtime_id: row.runtime_id,
        provider_id: '',
        provider_display_name: '',
        model_id: '',
        protocol: '',
        runtime_kind: 'http',
        transport: 'http',
        status: 'reachable',
        reachable: true,
        http_status: 200,
        latency_ms: row.latency_ms,
        error: null,
        checked_at: '2026-12-20T00:00:00Z',
      })),
      errors: [],
      observations: [],
      limitations: [],
    },
  }
}

describe('buildRoutingOverviewModel', () => {
  it('handles null resolved and null probe payloads cleanly', () => {
    const model = buildRoutingOverviewModel(null, null)
    expect(model.rows).toEqual([])
    expect(model.defaultRoutedKeepers).toEqual([])
    expect(model.exactLanesUnavailableReason).toBeNull()
    expect(model.counts).toEqual({
      healthyPaths: 0,
      failoverActiveCount: 0,
      attentionCount: 0,
      totalAllRows: 0,
    })
  })

  it('builds system/media, failover, exact, explicit, broken, and folded default rows accurately', () => {
    const runtimes = [
      rt('anthropic.opus', { provider: 'Anthropic', model: 'claude-opus-4-6', standing: standingOf('deferred', 'rate', NOW + 600) }),
      rt('openai.gpt5', { provider: 'OpenAI', model: 'gpt-5', standing: standingOf('verified') }),
      rt('google.gemini', { provider: 'Google', model: 'gemini-2.5-pro', standing: standingOf('verified'), exact_slot_kind: 'cli' }),
      rt('local.qwen', { provider: 'Ollama', model: 'qwen3', is_local: true, standing: UNVERIFIED, exact_slot_kind: 'http' }),
      rt('extra.a', { provider: 'Extra', model: 'extra-a' }),
      rt('extra.b', { provider: 'Extra', model: 'extra-b' }),
    ]
    const resolved: RuntimeResolvedPayload = {
      config_path: '/cfg/runtime.toml',
      default_route: 'primary',
      spare_lane: null,
      default_runtime: runtimes[0]!,
      runtimes,
      lanes: [
        {
          id: 'primary',
          declared: true,
          runtime_ids: ['anthropic.opus', 'openai.gpt5', 'google.gemini', 'local.qwen', 'extra.a', 'extra.b'],
          order: 'fixed',
        },
        {
          id: 'balanced',
          declared: true,
          runtime_ids: ['anthropic.opus', 'openai.gpt5'],
          order: 'spread_by_keeper',
        },
        {
          id: 'empty-lane',
          declared: true,
          runtime_ids: [],
          order: 'fixed',
        },
        {
          id: 'undeclared.alias',
          declared: false,
          runtime_ids: ['openai.gpt5'],
          order: 'fixed',
        },
      ],
      exact_lanes: {
        state: 'read',
        lanes: [{ id: 'verifier_exact', runtime_ids: ['google.gemini', 'local.qwen'] }],
      },
      assignments: [
        { keeper: 'keeper-default-b', assignment_source: 'default', resolved: { kind: 'lane', id: 'primary' } },
        { keeper: 'keeper-default-a', assignment_source: 'default', resolved: { kind: 'lane', id: 'primary' } },
        { keeper: 'keeper-explicit', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'primary' } },
        { keeper: 'keeper-missing', assignment_source: 'default', resolved: { kind: 'missing', id: null } },
        {
          keeper: 'keeper-broken',
          assignment_source: 'explicit',
          resolved: {
            kind: 'unavailable',
            id: 'dead.model',
            reason: {
              kind: 'missing_key',
              message: 'API 키가 없습니다.',
              provider_id: 'dead',
              provider_label: 'Dead',
              model_id: 'model',
            },
          },
        },
      ],
      media: { vision_reader: 'google.gemini', image_generator: null },
      provider_admission: [
        {
          runtime_id: 'openai.gpt5',
          admission: {
            scope: 'process_endpoint_credential',
            declared_max: 2,
            enforced_for_runtime: true,
            snapshot: { max_slots: 2, active: 2, available: 0, queue_length: 3 },
          },
        },
      ],
    }

    const model = buildRoutingOverviewModel(resolved, makeProbe([{ runtime_id: 'openai.gpt5', latency_ms: 145 }]))

    // System rows: spare & image_generator hidden in 'all', always shown in 'system'
    expect(filterRoutingRows(model, 'all', '').map((r) => r.key)).not.toContain('system:spare')
    expect(filterRoutingRows(model, 'system', '').map((r) => r.key)).toEqual([
      'system:default',
      'system:spare',
      'system:media:vision',
      'system:media:image',
    ])

    // Failover promotion #2 when hop #1 is deferred
    const primaryRow = model.rows.find((r) => r.key === 'failover:primary')!
    expect(primaryRow.failoverPromoted).toBe(true)
    expect(primaryRow.effectiveResponder?.index).toBe(2)
    expect(primaryRow.effectiveResponder?.model).toBe('gpt-5')
    expect(primaryRow.effectiveResponder?.probeLatencyMs).toBe(145)
    expect(primaryRow.admissionSummary).toBe('슬롯 2/2 · 대기 3')
    expect(primaryRow.admissionSaturated).toBe(true)
    expect(primaryRow.healthyCount).toBe(5)
    expect(primaryRow.totalCount).toBe(6)

    // spread_by_keeper never claims a single failover-promoted responder
    const balancedRow = model.rows.find((r) => r.key === 'failover:balanced')!
    expect(balancedRow.order).toBe('spread_by_keeper')
    expect(balancedRow.effectiveResponder).toBeNull()
    expect(balancedRow.failoverPromoted).toBe(false)
    expect(balancedRow.healthyCount).toBe(1)

    // Empty lane is marked broken with bad tone
    const emptyRow = model.rows.find((r) => r.key === 'failover:empty-lane')!
    expect(emptyRow.isBroken).toBe(true)
    expect(emptyRow.tone).toBe('bad')
    expect(emptyRow.standingLabel).toBe('후보 없음')

    // Exact lane carries HTTP/CLI slot kind
    const exactRow = model.rows.find((r) => r.key === 'exact:verifier_exact')!
    expect(exactRow.hops.map((h) => h.exactSlotKind)).toEqual(['cli', 'http'])

    // Broken & explicit assignments appear individually; healthy defaults fold
    expect(model.defaultRoutedKeepers).toEqual(['keeper-default-a', 'keeper-default-b'])
    const keeperKeys = filterRoutingRows(model, 'keeper_assignment', '').map((r) => r.key)
    expect(keeperKeys).toEqual(['keeper:keeper-broken', 'keeper:keeper-missing', 'keeper:keeper-explicit'])
    expect(model.rows.find((r) => r.key === 'keeper:keeper-broken')?.brokenReason).toBe('API 키가 없습니다.')
    expect(model.rows.find((r) => r.key === 'keeper:keeper-missing')?.brokenReason).toBe('배정 대상 없음')

    // Summary counts deduplicate aliased rows sharing the same canonical target.
    // Healthy unique paths: lane:primary (default + failover + explicit deduped),
    // target:google.gemini (vision override), lane:balanced, exact:verifier_exact = 4.
    // Failover promoted unique paths: lane:primary only = 1.
    // Attention: failover:empty-lane + keeper:keeper-broken + keeper:keeper-missing = 3.
    expect(model.counts.failoverActiveCount).toBe(1)
    expect(model.counts.healthyPaths).toBe(4)
    expect(model.counts.attentionCount).toBe(3)

    // Search filters by model, provider, or keeper
    expect(filterRoutingRows(model, 'all', 'gemini-2.5-pro').map((r) => r.key)).toContain('system:media:vision')
    expect(filterRoutingRows(model, 'all', 'keeper-missing').map((r) => r.key)).toEqual(['keeper:keeper-missing'])
  })

  it('falls back to hop 0 without failover promotion when every hop is held back, and handles unavailable exact lanes', () => {
    const blockedA = rt('a.one', { standing: standingOf('deferred', 'window', NOW + 300) })
    const blockedB = rt('b.two', { standing: standingOf('blocked', 'connection') })
    const resolved: RuntimeResolvedPayload = {
      config_path: null,
      default_route: 'all-held',
      spare_lane: null,
      default_runtime: blockedA,
      runtimes: [blockedA, blockedB],
      lanes: [{ id: 'all-held', declared: true, runtime_ids: ['a.one', 'b.two'], order: 'fixed' }],
      exact_lanes: { state: 'unavailable', reason: 'registry offline' },
      assignments: [],
    }
    const model = buildRoutingOverviewModel(resolved, null)
    const lane = model.rows.find((r) => r.key === 'failover:all-held')!
    expect(lane.healthyCount).toBe(0)
    expect(lane.failoverPromoted).toBe(false)
    expect(lane.effectiveResponder?.runtimeId).toBe('a.one')
    expect(model.exactLanesUnavailableReason).toBe('registry offline')
    expect(model.rows.some((r) => r.kind === 'exact_lane')).toBe(false)
  })
})

describe('RoutingOverviewTable UI & LanesTab integration', () => {
  it('supports scope filtering, candidate folding, default-keeper expansion, and hides quick-edit when read-only', () => {
    const runtimes = ['r1', 'r2', 'r3', 'r4', 'r5'].map((id, idx) =>
      rt(`${id}.model-${id}`, { standing: idx === 0 ? standingOf('deferred', 'rate', NOW + 60) : standingOf('verified') }),
    )
    const resolved: RuntimeResolvedPayload = {
      config_path: '/cfg/runtime.toml',
      default_route: 'long-lane',
      spare_lane: null,
      default_runtime: runtimes[0]!,
      runtimes,
      lanes: [{ id: 'long-lane', declared: true, runtime_ids: runtimes.map((x) => x.id), order: 'fixed' }],
      exact_lanes: { state: 'unavailable', reason: 'booting' },
      assignments: [
        { keeper: 'alpha', assignment_source: 'default', resolved: { kind: 'lane', id: 'long-lane' } },
        { keeper: 'beta', assignment_source: 'default', resolved: { kind: 'lane', id: 'long-lane' } },
      ],
    }
    const model = buildRoutingOverviewModel(resolved, null)
    const onQuickEdit = vi.fn()

    const adminView = render(html`<${RoutingOverviewTable} model=${model} loading=${false} onQuickEdit=${onQuickEdit} />`)
    expect(adminView.getByTestId('routing-exact-unavailable').textContent).toContain('booting')
    expect(adminView.getByTestId('routing-failover-badge-failover:long-lane').textContent).toContain('페일오버 #2 응답')

    // Candidate chain > 4 folds behind +1 button
    const expandBtn = adminView.getByTestId('routing-expand-hops-failover:long-lane')
    expect(expandBtn.textContent).toContain('+1개 후보 더 보기')
    fireEvent.click(expandBtn)
    expect(expandBtn.textContent).toContain('접기')

    // Admin quick-edit triggers callback
    fireEvent.click(adminView.getByTestId('routing-edit-failover:long-lane'))
    expect(onQuickEdit).toHaveBeenCalledWith({
      kind: 'edit_lane',
      laneKind: 'failover',
      laneId: 'long-lane',
      candidates: runtimes.map((x) => x.id),
    })

    // Scope filter buttons update aria-pressed
    fireEvent.click(adminView.getByTestId('routing-filter-system'))
    expect(adminView.getByTestId('routing-filter-system').getAttribute('aria-pressed')).toBe('true')
    expect(adminView.queryByTestId('routing-row-failover:long-lane')).toBeNull()

    // Read-only view hides quick-edit buttons
    cleanup()
    const memberView = render(html`<${RoutingOverviewTable} model=${model} loading=${false} />`)
    expect(memberView.queryByTestId('routing-edit-failover:long-lane')).toBeNull()
  })

  it('keeps DOM count strictly under 1,000 in LanesTab with 240 probes and wires admin quick-edit', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()

    const runtimes = Array.from({ length: 240 }, (_, i) =>
      rt(`prov${i % 8}.model-${i}`, { standing: i === 0 ? standingOf('deferred', 'rate', NOW + 60) : standingOf('verified') }),
    )
    const probes = runtimes.map((r) => ({ runtime_id: r.id, latency_ms: 42 }))
    const resolved: RuntimeResolvedPayload = {
      config_path: '/cfg/runtime.toml',
      default_route: 'primary',
      spare_lane: null,
      default_runtime: runtimes[0]!,
      runtimes,
      lanes: [{ id: 'primary', declared: true, runtime_ids: [runtimes[0]!.id, runtimes[1]!.id], order: 'fixed' }],
      exact_lanes: { state: 'read', lanes: [] },
      assignments: Array.from({ length: 24 }, (_, i) => ({
        keeper: `keeper-${i}`,
        assignment_source: 'default' as const,
        resolved: { kind: 'lane' as const, id: 'primary' },
      })),
    }

    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
      if (isRuntimeResolvedGqlUrl(String(input))) return json(runtimeResolvedGqlBody({ ...resolved }))
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'LanesTabRuntimeProbeQuery') {
        const probe = makeProbe(probes)
        return json({
          data: {
            runtimeProbe: {
              generatedAt: probe.generated_at,
              cacheTtlSec: probe.cache_ttl_sec,
              cacheAgeSec: probe.cache_age_sec,
              cacheHit: probe.cache_hit,
              refreshState: 'FRESH',
              probe: {
                status: 'OK',
                probeOk: true,
                summary: {
                  runtimes: 240,
                  probed: 240,
                  reachable: 240,
                  failed: 0,
                  skipped: 0,
                  defaultRuntimeId: runtimes[0]!.id,
                },
                providers: probe.probe.providers.map((p) => ({
                  runtimeId: p.runtime_id,
                  transport: 'HTTP',
                  status: 'REACHABLE',
                  reachable: true,
                  httpStatus: 200,
                  latencyMs: 42,
                  error: null,
                  checkedAt: p.checked_at,
                })),
                errors: [],
                observations: [],
                limitations: [],
              },
            },
          },
        })
      }
      return json({})
    }))

    const view = render(html`<${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => expect(view.getByTestId('routing-row-failover:primary')).not.toBeNull())
    expect(view.getByTestId('default-route-kpi-sub').textContent).toContain('model-0')
    expect(view.getByTestId('probe-verified-prov1.model-1').textContent).toBe('확인됨')
    expect(view.queryByTestId('probe-liveness-prov1.model-1')).toBeNull()

    // Switch probes to all 240 and verify DOM budget stays strictly < 1,000
    const allProbesBtn = Array.from(view.getByRole('group', { name: '프로브 범위 필터' }).querySelectorAll('button'))
      .find((b) => b.textContent?.startsWith('전체')) as HTMLButtonElement
    fireEvent.click(allProbesBtn)
    await waitFor(() => expect(view.container.querySelectorAll('[data-testid="failover-probes-list"] .vlist-row').length).toBeGreaterThan(0))
    expect(view.container.querySelectorAll('*').length).toBeLessThan(1000)

    // Quick-edit opens lane-config-disclosure even before rawConfig finishes loading
    fireEvent.click(view.getByTestId('routing-edit-failover:primary'))
    expect(view.getByTestId('lane-config-toggle').getAttribute('aria-expanded')).toBe('true')
    expect(view.getByTestId('lane-editor-form')).not.toBeNull()
  })

  it('targets search on /, clears non-empty query on IME-safe Escape, filters attention rows, and shows active count', () => {
    const healthy = rt('alpha.healthy', { provider: 'Alpha', model: 'alpha-1', standing: standingOf('verified') })
    const deferred = rt('beta.deferred', { provider: 'Beta', model: 'beta-1', standing: standingOf('deferred', 'rate', NOW + 60) })
    const backup = rt('gamma.backup', { provider: 'Gamma', model: 'gamma-1', standing: standingOf('verified') })
    const resolved: RuntimeResolvedPayload = {
      config_path: '/cfg/runtime.toml',
      default_route: 'healthy-lane',
      spare_lane: null,
      default_runtime: healthy,
      runtimes: [healthy, deferred, backup],
      lanes: [
        { id: 'healthy-lane', declared: true, runtime_ids: [healthy.id], order: 'fixed' },
        { id: 'promoted-lane', declared: true, runtime_ids: [deferred.id, backup.id], order: 'fixed' },
        { id: 'empty-lane', declared: true, runtime_ids: [], order: 'fixed' },
      ],
      exact_lanes: { state: 'read', lanes: [] },
      assignments: [],
    }
    const model = buildRoutingOverviewModel(resolved, null)
    const attentionCount = model.rows.filter(
      (row) => row.isBroken || row.failoverPromoted || row.tone === 'bad' || row.tone === 'warn',
    ).length
    expect(attentionCount).toBe(2)

    const view = render(html`<${RoutingOverviewTable} model=${model} loading=${false} />`)
    const searchInput = view.getByLabelText('라우팅 표 검색') as HTMLInputElement
    expect(searchInput.getAttribute('data-shortcut-search')).toBe('true')
    expect(view.queryByTestId('routing-active-count')).toBeNull()

    // `/` focuses and selects the search input
    fireEvent.input(searchInput, { target: { value: 'healthy' } })
    searchInput.blur()
    expect(document.activeElement).not.toBe(searchInput)
    fireEvent.keyDown(window, { key: '/' })
    expect(document.activeElement).toBe(searchInput)
    expect(searchInput.selectionStart).toBe(0)
    expect(searchInput.selectionEnd).toBe('healthy'.length)

    // Active count appears when search is active; attention badge count stays stable
    const attentionBtn = view.getByTestId('routing-filter-attention')
    expect(attentionBtn.textContent?.trim()).toBe(`주의 · 페일오버 (${attentionCount})`)
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('false')
    expect(view.getByTestId('routing-active-count').textContent?.trim()).toBe(`2 / ${model.rows.length}`)

    // IME-composing Escape does NOT clear search (isComposing and legacy keyCode 229)
    fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: true })
    expect(searchInput.value).toBe('healthy')
    const legacyEsc = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    Object.defineProperty(legacyEsc, 'keyCode', { value: 229 })
    searchInput.dispatchEvent(legacyEsc)
    expect(searchInput.value).toBe('healthy')

    // Committed Escape clears non-empty search and stops propagation
    const docKeySpy = vi.fn()
    document.addEventListener('keydown', docKeySpy)
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    document.removeEventListener('keydown', docKeySpy)
    expect(searchInput.value).toBe('')
    expect(docKeySpy).not.toHaveBeenCalled()
    expect(view.queryByTestId('routing-active-count')).toBeNull()

    // Empty search Escape does not preventDefault
    const emptyEsc = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    searchInput.dispatchEvent(emptyEsc)
    expect(emptyEsc.defaultPrevented).toBe(false)

    // Toggle `주의 · 페일오버` quick filter
    fireEvent.click(attentionBtn)
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('true')
    expect(attentionBtn.textContent?.trim()).toBe(`주의 · 페일오버 (${attentionCount})`)
    expect(view.queryByTestId('routing-row-failover:healthy-lane')).toBeNull()
    expect(view.queryByTestId('routing-row-failover:promoted-lane')).not.toBeNull()
    expect(view.queryByTestId('routing-row-failover:empty-lane')).not.toBeNull()
    expect(view.getByTestId('routing-active-count').textContent?.trim()).toBe(`2 / ${model.rows.length}`)

    // Badge count stays stable even under scope filter narrowing
    fireEvent.click(view.getByTestId('routing-filter-system'))
    expect(attentionBtn.textContent?.trim()).toBe(`주의 · 페일오버 (${attentionCount})`)
    expect(view.getByTestId('routing-active-count').textContent?.trim()).toBe(`0 / ${model.rows.length}`)
  })

  it('supports IME-safe j/k/ArrowDown/ArrowUp row navigation, stale reset, row click, and Enter activation', async () => {
    const runtimes = ['r1', 'r2', 'r3', 'r4', 'r5'].map((id) =>
      rt(`${id}.model-${id}`, { standing: standingOf('verified') }),
    )
    const resolved: RuntimeResolvedPayload = {
      config_path: '/cfg/runtime.toml',
      default_route: 'long-lane',
      spare_lane: null,
      default_runtime: runtimes[0]!,
      runtimes,
      lanes: [
        { id: 'long-lane', declared: true, runtime_ids: runtimes.map((x) => x.id), order: 'fixed' },
        { id: 'short-lane', declared: true, runtime_ids: [runtimes[0]!.id], order: 'fixed' },
      ],
      exact_lanes: { state: 'read', lanes: [] },
      assignments: [],
    }
    const model = buildRoutingOverviewModel(resolved, null)
    const onQuickEdit = vi.fn()

    const view = render(html`<${RoutingOverviewTable} model=${model} loading=${false} onQuickEdit=${onQuickEdit} />`)
    const rows = () => Array.from(view.container.querySelectorAll<HTMLTableRowElement>('.rt-routing-table tbody tr[data-testid]'))
    const selectedKey = () => rows().find((row) => row.getAttribute('data-selected') === 'true')?.getAttribute('data-testid') ?? null
    const searchInput = view.getByLabelText('라우팅 표 검색') as HTMLInputElement

    expect(rows()).toHaveLength(3)
    expect(selectedKey()).toBeNull()

    // Ignored inside editable targets, IME composition, modifiers, open dialogs, and tablists
    fireEvent.keyDown(searchInput, { key: 'j', code: 'KeyJ' })
    expect(selectedKey()).toBeNull()

    fireEvent.keyDown(window, { key: 'ㅓ', code: 'KeyJ', isComposing: true })
    expect(selectedKey()).toBeNull()

    const legacyNav = new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true })
    Object.defineProperty(legacyNav, 'keyCode', { value: 229 })
    window.dispatchEvent(legacyNav)
    expect(selectedKey()).toBeNull()

    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ', ctrlKey: true })
    expect(selectedKey()).toBeNull()

    const dialog = document.createElement('div')
    dialog.setAttribute('role', 'dialog')
    dialog.setAttribute('aria-modal', 'true')
    document.body.appendChild(dialog)
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    expect(selectedKey()).toBeNull()
    dialog.remove()

    const tablist = document.createElement('div')
    tablist.setAttribute('role', 'tablist')
    const tab = document.createElement('button')
    tablist.appendChild(tab)
    document.body.appendChild(tablist)
    fireEvent.keyDown(tab, { key: 'j', code: 'KeyJ' })
    expect(selectedKey()).toBeNull()
    tablist.remove()

    // j -> ㅓ -> ArrowDown -> k -> ㅏ -> ArrowUp move selection and focus rows
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-system:default'))
    expect(document.activeElement).toBe(rows()[0])

    fireEvent.keyDown(window, { key: 'ㅓ', code: 'KeyJ' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-failover:long-lane'))
    expect(document.activeElement).toBe(rows()[1])

    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-failover:short-lane'))

    fireEvent.keyDown(window, { key: 'k', code: 'KeyK' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-failover:long-lane'))

    fireEvent.keyDown(window, { key: 'ㅏ', code: 'KeyK' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-system:default'))

    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-failover:long-lane'))

    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => expect(selectedKey()).toBe('routing-row-system:default'))

    // Enter on focused editable row invokes onQuickEdit exactly once
    fireEvent.keyDown(rows()[0]!, { key: 'Enter' })
    expect(onQuickEdit).toHaveBeenCalledTimes(1)
    expect(onQuickEdit).toHaveBeenLastCalledWith({ kind: 'default_route' })

    // Enter from window with selected editable row invokes onQuickEdit once more
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onQuickEdit).toHaveBeenCalledTimes(2)
    expect(onQuickEdit).toHaveBeenLastCalledWith({ kind: 'default_route' })

    // Enter on an inner button does NOT trigger row-level activation (no double-fire)
    const editBtn = view.getByTestId('routing-edit-failover:long-lane')
    fireEvent.keyDown(editBtn, { key: 'Enter' })
    expect(onQuickEdit).toHaveBeenCalledTimes(2)

    // Clicking an inner button does NOT change selected row; clicking the row itself selects it
    fireEvent.click(editBtn)
    expect(onQuickEdit).toHaveBeenCalledTimes(3)
    expect(selectedKey()).toBe('routing-row-system:default')

    fireEvent.click(rows()[2]!)
    await waitFor(() => expect(selectedKey()).toBe('routing-row-failover:short-lane'))

    // Stale selection clears when filtered out and does not resurrect when cleared
    fireEvent.input(searchInput, { target: { value: 'long-lane' } })
    await waitFor(() => {
      expect(rows()).toHaveLength(2)
      expect(view.queryByTestId('routing-row-failover:short-lane')).toBeNull()
      expect(selectedKey()).toBeNull()
    })
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    await waitFor(() => {
      expect(rows()).toHaveLength(3)
      expect(selectedKey()).toBeNull()
    })

    // Read-only mode: Enter on a row with > 4 hops toggles hop expansion
    cleanup()
    const readOnlyView = render(html`<${RoutingOverviewTable} model=${model} loading=${false} />`)
    const expandBtn = readOnlyView.getByTestId('routing-expand-hops-failover:long-lane')
    const longRow = readOnlyView.getByTestId('routing-row-failover:long-lane')
    expect(expandBtn.getAttribute('aria-expanded')).toBe('false')

    fireEvent.click(longRow)
    await waitFor(() => expect(longRow.getAttribute('data-selected')).toBe('true'))
    fireEvent.keyDown(longRow, { key: 'Enter' })
    expect(expandBtn.getAttribute('aria-expanded')).toBe('true')

    fireEvent.keyDown(window, { key: 'Enter' })
    expect(expandBtn.getAttribute('aria-expanded')).toBe('false')

    // Enter on inner expand button does NOT toggle via row handler
    fireEvent.keyDown(expandBtn, { key: 'Enter' })
    expect(expandBtn.getAttribute('aria-expanded')).toBe('false')
  })
})
