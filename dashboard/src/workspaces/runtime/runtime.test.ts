import { observerHeaders } from '../../../fixtures/observer/headers'
import { OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
// @vitest-environment jsdom

import { html } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchRelayQuery, getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import workflowsTabQueryNode, { type WorkflowsTabQuery } from '../../__generated__/WorkflowsTabQuery.graphql'
import {
  acquireViewStream,
  activeViewStreamKey,
  authSession,
  bumpSessionEpoch,
  registerWorkspaceTargets,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resetTimeWindowForTests,
  resourceCache,
  selectWorkspace,
  setObserverSseInstanceId,
  setTimeWindow,
  startObserverStream,
  apiGet,
} from '../../core'
import * as observer from '../../core/observer'
import * as transport from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { currentRoute, navigate as goTo, resetRouterForTests } from '../../routes/router'
import { refreshMusicInstallation } from '../../api/music'
import { currentSessionEpoch } from '../../core/auth'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { RuntimeWorkspace, type WorkspaceInspectPayload } from './index'
import { aggregateModelBuckets, cacheBucketCoverageLabel, modelCostCoverage, pairedCacheCoverage } from './efficiency-model'
import {
  formatLocalReleaseTime,
  formatReleaseSummary,
  groupRestingRuntimes,
  quotaRestCauseMeta,
  restClockDelayMs,
  someRestIsOver,
  soonestReleaseWords,
} from './quota-rest-groups'
import {
  classifyQuotaScope,
  decodeModelsMetricsPayload,
  formatIsoTime,
  formatResetCountdown,
  formatUsd,
  localUtcOffsetMin,
  maxUtilizationPct,
  openViewSseStream,
  type ProviderUsageScope,
  type RuntimeResolution,
} from './types'
import { decodeToolsCatalogPayload, ToolsTab } from './tools-tab'
import { MCP_CLIENTS_TTL_MS, mcpClientsRead, preloadToolsTabMcpClients } from './mcp-clients-reads'
import { EfficiencyTab } from './efficiency-tab'
import { CACHE_STATS_TTL_MS, cacheStatsRead } from './cache-stats-reads'
import { loadRuntimeAccounts, OPERATOR_ACCOUNTS_ADMIN_ONLY } from './operator-accounts-read'

/** The words a server 403 carries; a view that shows the failed read shows them. */
const ACCOUNTS_REFUSAL = 'operator accounts refused for this session'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

type AccountFields = Pick<ProviderUsageScope, 'scope_id' | 'credential_source' | 'credential_state'>
type AccountRow = Omit<ProviderUsageScope, keyof AccountFields | 'runtime_ids'>
  & Partial<AccountFields>
  & { readonly runtime_ids: readonly [string, ...string[]] }

/** One row of GET /api/v1/runtime/accounts for an account the runtime config
 *  uses (build_accounts in server_dashboard_runtime_resolved_json.ml): it lists
 *  at least one runtime, and the test's runtime document holds each one. What
 *  a test leaves out reads as a runtime.toml provider row with a configured
 *  credential. */
function account(row: AccountRow): ProviderUsageScope {
  const providerId = row.providers[0]?.id ?? row.scope
  return {
    scope_id: `scope-${providerId}`,
    credential_source: { kind: 'provider_row', provider: providerId },
    credential_state: 'configured',
    ...row,
  }
}

/** A runtime of the runtime document: its provider in words and its id. */
function runtimeRow(id: string, providerId: string, overrides: Partial<RuntimeResolution> = {}): RuntimeResolution {
  return {
    id,
    provider: `Provider of ${id}`,
    provider_id: providerId,
    model: 'fixture-model',
    effective_max_context: 200_000,
    max_context_source: 'capability',
    max_output_tokens: 16_384,
    is_local: false,
    is_default: false,
    quota_rest: null,
    ...overrides,
  }
}

function accountsBody(rows: readonly ProviderUsageScope[]) {
  return {
    generated_at_iso: '2026-12-03T00:00:00Z',
    source: 'runtime.toml',
    provider_usage_windows_since: 1_700_000_000,
    provider_usage_windows: rows,
  }
}

describe('Models metrics cache-pair decoding', () => {
  it('applies one paired-cache contract to model and bucket rows', () => {
    const result = decodeModelsMetricsPayload({ models: [
      {
        model_id: 'lane-a',
        cached_input: { input_tokens: 100, cache_read_tokens: 0, sample_count: 2 },
        buckets: [
          { ts_start: 1, cached_input: { input_tokens: 100, cache_read_tokens: 80, sample_count: 3 } },
          { ts_start: 2, cached_input: { input_tokens: 10.5, cache_read_tokens: 5, sample_count: 1 } },
          { ts_start: 3, cached_input: { input_tokens: 10, cache_read_tokens: 11, sample_count: 1 } },
          { ts_start: 4, cached_input: { input_tokens: 10, cache_read_tokens: 5, sample_count: 0 } },
          { ts_start: 5, cached_input: null },
          { ts_start: 6 },
        ],
      },
    ] })
    const model = result.models[0]!
    expect(model.cached_input).toEqual({ input_tokens: 100, cache_read_tokens: 0, sample_count: 2 })
    expect(model.buckets.map(bucket => bucket.cached_input)).toEqual([
      { input_tokens: 100, cache_read_tokens: 80, sample_count: 3 },
      null,
      null,
      null,
      null,
      null,
    ])
  })
})

describe('Runtime Efficiency coverage aggregation', () => {
  const bucket = (overrides: Record<string, unknown> = {}) => ({
    ts_start: 100,
    entry_count: 10,
    success_count: 10,
    error_count: 0,
    p50_latency_ms: null,
    p95_latency_ms: null,
    error_rate: 0,
    total_cost_usd: 1,
    cache_hit_ratio: 0.5,
    cached_input: { input_tokens: 100, cache_read_tokens: 50, sample_count: 1 },
    ...overrides,
  })
  const model = (overrides: Record<string, unknown> = {}) => ({
    model_id: 'lane-a',
    entry_count: 10,
    success_count: 10,
    total_input_tokens: 1000,
    total_cache_read_tokens: 900,
    cached_input: { input_tokens: 100, cache_read_tokens: 90, sample_count: 1 },
    total_cost_usd: 1,
    buckets: [bucket()],
    ...overrides,
  })

  it('uses paired cache telemetry only and reports sample coverage', () => {
    const coverage = pairedCacheCoverage([
      model(),
      model({ model_id: 'lane-b', cached_input: null, total_input_tokens: 9000, total_cache_read_tokens: 0 }),
    ] as never)
    expect(coverage).toEqual({ hitPct: 90, reportedSamples: 1, expectedSamples: 20 })
  })

  it('combines paired bucket tokens and exposes partial cache coverage', () => {
    const aggregate = aggregateModelBuckets({ models: [
      model(),
      model({ model_id: 'lane-b', buckets: [bucket({ cached_input: null, total_cost_usd: null })] }),
    ] } as never)
    expect(aggregate).toEqual([{
      ts: 100,
      entries: 20,
      costUsd: null,
      costCoverage: 'partial',
      cacheHitPct: 50,
      cacheReportedSamples: 1,
      cacheExpectedSamples: 20,
      cacheSource: 'paired',
    }])
  })

  it('weights paired bucket cache rates by input tokens, not requests', () => {
    const aggregate = aggregateModelBuckets({ models: [
      model(),
      model({ model_id: 'lane-b', buckets: [bucket({
        cached_input: { input_tokens: 900, cache_read_tokens: 810, sample_count: 3 },
        cache_hit_ratio: 0.99,
      })] }),
    ] } as never)
    expect(aggregate[0]).toMatchObject({
      cacheHitPct: 86,
      cacheReportedSamples: 4,
      cacheExpectedSamples: 20,
      cacheSource: 'paired',
    })
  })

  it('uses a single legacy bucket ratio but withholds multi-model legacy ratios', () => {
    const single = aggregateModelBuckets({ models: [
      model({ buckets: [bucket({ cached_input: null, cache_hit_ratio: 0.25 })] }),
    ] } as never)
    expect(single[0]).toMatchObject({ cacheHitPct: 25, cacheSource: 'legacy_single_model' })
    expect(single[0]?.cacheReportedSamples).toBeNull()

    const multiple = aggregateModelBuckets({ models: [
      model({ buckets: [bucket({ cached_input: null })] }),
      model({ model_id: 'lane-b', buckets: [bucket({ cached_input: null, cache_hit_ratio: 0.9 })] }),
    ] } as never)
    expect(multiple[0]?.cacheHitPct).toBeNull()
    expect(multiple[0]?.cacheSource).toBe('unreported')
  })

  it('limits cache sample coverage text to intervals with paired reports', () => {
    const buckets = aggregateModelBuckets({ models: [
      model({ buckets: [
        bucket({ ts_start: 100 }),
        bucket({ ts_start: 200, cached_input: null, cache_hit_ratio: null }),
      ] }),
    ] } as never)
    expect(buckets.map((row) => row.cacheSource)).toEqual(['paired', 'unreported'])
    expect(cacheBucketCoverageLabel(buckets)).toBe('paired 보고가 있는 구간 내 1/10 샘플')
  })

  it('preserves explicit zero bucket cost and single-model paired cache rate', () => {
    expect(aggregateModelBuckets({ models: [
      model({ buckets: [bucket({
        total_cost_usd: 0,
        cache_hit_ratio: 0.25,
        cached_input: { input_tokens: 100, cache_read_tokens: 25, sample_count: 1 },
      })] }),
    ] } as never)).toEqual([{
      ts: 100,
      entries: 10,
      costUsd: 0,
      costCoverage: 'reported',
      cacheHitPct: 25,
      cacheReportedSamples: 1,
      cacheExpectedSamples: 10,
      cacheSource: 'paired',
    }])
  })

  it('keeps explicit zero cost without claiming wire-level completeness', () => {
    expect(modelCostCoverage([model({ total_cost_usd: 0 })] as never)).toEqual({
      reportedUsd: 0,
      reportedSuccessModels: 1,
      successModels: 1,
      unknownSuccessModels: 0,
      hasReported: true,
    })
    expect(modelCostCoverage([model({ total_cost_usd: 0 }), model({ model_id: 'lane-b', total_cost_usd: null })] as never)).toEqual({
      reportedUsd: 0,
      reportedSuccessModels: 1,
      successModels: 2,
      unknownSuccessModels: 0,
      hasReported: true,
    })
  })

  it('excludes error-only models and preserves unknown success scope', () => {
    expect(modelCostCoverage([
      model({ model_id: 'error-only', success_count: 0, total_cost_usd: 0.5 }),
      model({ model_id: 'old-wire', success_count: null, total_cost_usd: 0.25 }),
    ] as never)).toEqual({
      reportedUsd: 0,
      reportedSuccessModels: 0,
      successModels: 0,
      unknownSuccessModels: 1,
      hasReported: false,
    })
  })
})

describe('Runtime USD formatting', () => {
  it('keeps small non-zero charges visible instead of rounding them to zero', () => {
    expect(formatUsd(0)).toBe('$0.00')
    expect(formatUsd(0.00004)).toBe('$0.00004')
    expect(formatUsd(0.00000123)).toBe('$0.00000123')
    expect(formatUsd(1e-7)).toBe('$1.000e-7')
    expect(formatUsd(0.009)).toBe('$0.009')
    expect(formatUsd(0.012)).toBe('$0.01')
  })
})

function pendingSseResponse(instance: string): Response {
  const stream = new ReadableStream<Uint8Array>({
    start() {
      // keep open until aborted
    },
  })
  return new Response(stream, {
    status: 200,
    headers: { ...observerHeaders, [OBSERVER_INSTANCE_HEADER]: instance },
  })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

describe('workspaces/runtime', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    // Provide lightweight 2D canvas + Path2D stubs for real uPlot rendering in happy-dom
    if (typeof (globalThis as Record<string, unknown>).Path2D === 'undefined') {
      class StubPath2D {
        moveTo() {}
        lineTo() {}
        rect() {}
        arc() {}
        closePath() {}
        addPath() {}
      }
      ;(globalThis as Record<string, unknown>).Path2D = StubPath2D
    }
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => ({
      save: () => {},
      restore: () => {},
      scale: () => {},
      clearRect: () => {},
      fillRect: () => {},
      strokeRect: () => {},
      beginPath: () => {},
      closePath: () => {},
      moveTo: () => {},
      lineTo: () => {},
      rect: () => {},
      arc: () => {},
      clip: () => {},
      fill: () => {},
      stroke: () => {},
      setLineDash: () => {},
      translate: () => {},
      rotate: () => {},
      fillText: () => {},
      strokeText: () => {},
      measureText: (t: string) => ({ width: t.length * 7 }),
      createLinearGradient: () => ({ addColorStop: () => {} }),
      drawImage: () => {},
      font: '11px monospace',
      fillStyle: '',
      strokeStyle: '',
      lineWidth: 1,
      lineJoin: 'round',
      lineCap: 'butt',
      textAlign: 'left',
      textBaseline: 'alphabetic',
      globalAlpha: 1,
    }) as unknown as CanvasRenderingContext2D)
    // Provide deterministic clientHeight/clientWidth for VirtualList scroll viewports in happy-dom
    // (@tanstack/virtual-core reads element.clientWidth / element.clientHeight in observeElementRect)
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 400
      return 0
    })
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 1100
      return 0
    })
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    releaseAllViewStreams()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('classifies $0 Sub / $0 Exhausted / ? Unreported, draws what each gating window has left, folds silent accounts, clamps history to {1,7,14} and opens Config Key from the account drawer', async () => {
    const scopes: ProviderUsageScope[] = [
      account({
        scope: 'openai:credit',
        runtime_ids: ['openai.gpt'],
        providers: [{ id: 'openai', display_name: 'OpenAI API' }],
        state: 'reported',
        windows: [{
          limit_id: 'credits',
          window: { kind: 'seven_day' },
          utilization: { unit: 'credit_balance', currency: 'USD', total: 50, remaining: 0 },
          resets_at: null,
          observed_at: 1_700_000_000,
          source: 'api',
          role: 'gates_model_calls',
        }],
      }),
      account({
        scope: 'claude:pro',
        runtime_ids: ['anthropic.sonnet'],
        providers: [{ id: 'anthropic', display_name: 'Claude Max' }],
        state: 'reported',
        windows: [{
          limit_id: '5h',
          window: { kind: 'five_hour' },
          utilization: { unit: 'fraction', value: 0.42 },
          resets_at: Math.floor(Date.now() / 1000) + 3600,
          observed_at: 1_700_000_000,
          source: 'cli',
          role: 'gates_model_calls',
        }],
      }),
      account({
        scope: 'local:ollama',
        runtime_ids: ['ollama.llama'],
        credential_state: 'not_required',
        providers: [{ id: 'ollama', display_name: 'Ollama Local' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]

    expect(classifyQuotaScope(scopes[0]!).badge).toBe('$0 Exhausted')
    expect(classifyQuotaScope(scopes[1]!).badge).toBe('$0 Sub')
    expect(classifyQuotaScope(scopes[2]!).badge).toBe('? Unreported')

    // A spent 100% subscription window whose resets_at has already passed is no longer $0 Exhausted
    const alreadyResetScope: ProviderUsageScope = account({
      scope: 'claude:reset',
      runtime_ids: ['anthropic.reset'],
      providers: [{ id: 'anthropic', display_name: 'Claude Reset' }],
      state: 'reported',
      windows: [{
        limit_id: '5h',
        window: { kind: 'five_hour' },
        utilization: { unit: 'fraction', value: 1.0 },
        resets_at: 1_700_000_000,
        observed_at: 1_699_999_000,
        source: 'cli',
        role: 'gates_model_calls',
      }],
    })
    expect(classifyQuotaScope(alreadyResetScope, 1_700_000_500).badge).toBe('$0 Sub')
    expect(classifyQuotaScope(alreadyResetScope, 1_699_999_500).badge).toBe('$0 Exhausted')
    expect(maxUtilizationPct(alreadyResetScope, 1_700_000_500)).toBeNull()

    // A spent reading taken at or after its own reset still refuses: $0 Exhausted,
    // and its utilization still counts for the max bar (server gating_reading).
    const seenSpentAfterReset: ProviderUsageScope = account({
      scope: 'claude:spent-after-reset',
      runtime_ids: ['anthropic.spent'],
      providers: [{ id: 'anthropic', display_name: 'Claude Spent After Reset' }],
      state: 'reported',
      windows: [{
        limit_id: '5h',
        window: { kind: 'five_hour' },
        utilization: { unit: 'fraction', value: 1.0 },
        resets_at: 1_700_000_000,
        observed_at: 1_700_000_100,
        source: 'cli',
        role: 'gates_model_calls',
      }],
    })
    expect(classifyQuotaScope(seenSpentAfterReset, 1_700_000_500).badge).toBe('$0 Exhausted')
    expect(maxUtilizationPct(seenSpentAfterReset, 1_700_000_500)).toBe(100)

    // Switch timeWindow to '30d' -> MUST clamp provider-usage-history days to 14 (NEVER 30!)
    setTimeWindow('30d')

    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: null,
          // The runtimes the three rendered accounts list.
          runtimes: [
            runtimeRow('openai.gpt', 'openai'),
            runtimeRow('anthropic.sonnet', 'anthropic'),
            runtimeRow('ollama.llama', 'ollama', { is_local: true }),
          ],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts')) return jsonResponse(accountsBody(scopes))
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({
          state: 'unavailable',
          reason: 'usage history sqlite store disabled',
        })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({ integrations: [] })
      }
      return jsonResponse({})
    }) as typeof fetch

    const onNavigate = vi.fn()
    const onInspect = vi.fn()

    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${onNavigate} onInspect=${onInspect} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="provider-usage-unavailable"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="qo-limit-row"]')).not.toBeNull()
    })

    // Verify days=14 clamp on 30d window
    expect(seenUrls).toContain('/api/v1/dashboard/provider-usage-history?days=14')
    expect(seenUrls.some((u) => u.includes('days=30'))).toBe(false)

    // Verify HTTP 200 { state: "unavailable", reason } explicit card
    const unavail = container.querySelector('[data-testid="provider-usage-unavailable"]')
    expect(unavail).not.toBeNull()
    expect(unavail!.textContent).toContain('usage history sqlite store disabled')

    // Each reported provider renders one grouped pool row; credit balances stay inline
    // instead of spilling into a separate note dump; silent usable accounts fold once.
    const limits = container.querySelector('[data-testid="qo-limits"]')!
    const rows = Array.from(limits.querySelectorAll('[data-testid="qo-limit-row"]'))
    expect(rows).toHaveLength(2)
    expect(rows[0]!.textContent).toContain('Claude Max')
    expect(rows[0]!.textContent).toContain('58% 남음')
    // A window name stays on one line; the whole name is in its tooltip.
    const windowName = rows[0]!.querySelector('.qo-limit-window')!
    expect(windowName.getAttribute('title')).toBe(windowName.textContent)
    expect(rows[1]!.textContent).toContain('OpenAI API')
    expect(rows[1]!.textContent).toContain('잔액')
    expect(limits.querySelector('[data-testid="qo-limits-silent"]')!.textContent).toContain('Ollama Local')

    // Config Key remediation lives in the account's drawer, not on the screen.
    expect(container.querySelector('[data-testid="quotas-overview"]')!.textContent).not.toContain('Open Config Key')
    ;(limits.querySelector('[data-testid="qo-account-scope-openai"]') as HTMLButtonElement).click()
    const drawerHost = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: drawerHost })
    const openKeyBtn = Array.from(drawerHost.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Open Config Key'),
    )
    expect(openKeyBtn).toBeDefined()
    openKeyBtn!.click()
    expect(onNavigate).toHaveBeenCalledWith('/settings?key=providers.openai')
  })

  it('QuotasTab leads with usable runtimes, remaining limits and 24h tokens, and keeps paths and cutoff timing in the drawers', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const scopes: ProviderUsageScope[] = [
      account({
        scope: 'provider:claude_sub',
        scope_id: 'scope-claude',
        credential_source: { kind: 'official_client_home', client: 'claude_code', home: '/home/op/.claude-sub' },
        runtime_ids: ['claude_sub.sonnet'],
        credential_state: 'client_managed',
        providers: [{ id: 'claude_sub', display_name: 'Claude Sub' }],
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'five_hour' },
          utilization: { unit: 'fraction', value: 1.0 },
          resets_at: nowSec + 10_800, // 3h left -> started 2h ago
          observed_at: nowSec - 1080, // observed spent 18m ago -> 1h 42m elapsed
          source: 'claude_code.rate_limit_event',
          role: 'gates_model_calls',
        }],
      }),
      account({
        scope: 'provider:codex_b',
        scope_id: 'scope-codex',
        credential_source: { kind: 'env', name: 'CODEX_B_API_KEY' },
        runtime_ids: ['codex_b.gpt'],
        providers: [{ id: 'codex_b', display_name: 'Codex Account B' }],
        state: 'reported',
        windows: [{
          limit_id: null,
          window: { kind: 'seven_day' },
          utilization: { unit: 'percent', value: 20 },
          resets_at: nowSec + 5 * 86_400,
          observed_at: nowSec - 60,
          source: 'codex.account_rate_limits_read',
          role: 'gates_model_calls',
        }],
      }),
      account({
        scope: 'provider:vibe_acp',
        scope_id: 'scope-vibe',
        runtime_ids: ['vibe_acp.devstral'],
        providers: [{ id: 'vibe_acp', display_name: 'Mistral Vibe' }],
        state: 'not_reported_since_start',
        windows: [],
      }),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'pool-a',
          default_runtime: null,
          runtimes: [
            {
              id: 'claude_sub.sonnet',
              provider: 'Claude Sub',
              provider_id: 'claude_sub',
              model: 'sonnet',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: null,
              is_local: false,
              is_default: false,
              quota_rest: { cause: 'usage_read', reset_stated: true, until: nowSec + 10_800 },
            },
            {
              id: 'codex_b.gpt',
              provider: 'Codex Account B',
              provider_id: 'codex_b',
              model: 'gpt',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: null,
              is_local: false,
              is_default: false,
              quota_rest: null,
            },
            runtimeRow('vibe_acp.devstral', 'vibe_acp'),
          ],
          lanes: [{ id: 'pool-a', declared: true, runtime_ids: ['claude_sub.sonnet', 'codex_b.gpt'] }],
          assignments: [{ keeper: 'wkbl-data', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'pool-a' } }],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts')) return jsonResponse(accountsBody(scopes))
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({
          days: 7,
          generated_at: nowSec,
          sampling: 'latest_provider_report_per_utc_day',
          unreadable_reports: 0,
          reported_no_windows: [],
          points: [
            {
              scope_id: 'scope-claude',
              source: 'claude_code.rate_limit_event',
              kind: 'five_hour',
              limit_id: null,
              observed_at: nowSec - 1080,
              resets_at: nowSec + 10_800,
              unit: 'fraction',
              value: 1.0,
            },
          ],
        })
      }
      if (url.startsWith('/api/v1/runtime/metrics')) {
        return jsonResponse({
          history: {
            state: 'ready',
            window_minutes: 1440,
            observed_at: nowSec,
            attributed_entries: 55,
            unattributed_entries: 0,
            runtimes: [
              {
                runtime_id: 'claude_sub.sonnet',
                entry_count: 35,
                success_count: 32,
                error_count: 3,
                total_tool_calls: 40,
                total_input_tokens: 150_000,
                total_output_tokens: 12_000,
                total_cache_read_tokens: 110_000,
                total_cost_usd: 0,
                p50_latency_ms: 950,
                p95_latency_ms: 2100,
              },
              {
                runtime_id: 'codex_b.gpt',
                entry_count: 20,
                success_count: 20,
                error_count: 0,
                total_tool_calls: 15,
                total_input_tokens: 80_000,
                total_output_tokens: 6_000,
                total_cache_read_tokens: 40_000,
                total_cost_usd: 0,
                p50_latency_ms: 1100,
                p95_latency_ms: 2400,
              },
            ],
          },
          specifications: [],
        })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({ integrations: [] })
      }
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-token-totals"]')?.textContent).toContain('턴 55')
      expect(container.querySelector('[data-testid="qo-limit-row"]')).not.toBeNull()
    })

    // How many runtimes can answer: the Keeper lane's two, one of them resting; all three.
    expect(container.querySelector('[data-testid="qo-standing-keeper"]')!.textContent).toContain('1 / 2')
    expect(container.querySelector('[data-testid="qo-standing-all"]')!.textContent).toContain('2 / 3')
    ;(container.querySelector('[data-testid="qo-seg-keeper-resting"]') as HTMLButtonElement).click()
    const standingDrawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: standingDrawer })
    expect(standingDrawer.textContent).toContain('claude_sub.sonnet')
    expect(standingDrawer.textContent).toContain('사용량 100% 도달')

    // Usable provider pools appear first, exhausted pools follow. The names carry no path or variable.
    const rows = Array.from(container.querySelectorAll('[data-testid="qo-limit-row"]')).map((row) => row.textContent ?? '')
    expect(rows).toHaveLength(2)
    expect(rows[0]).toContain('Codex Account B')
    expect(rows[0]).toContain('80% 남음')
    expect(rows[1]).toContain('Claude Sub')
    expect(rows[1]).toContain('0% 남음')
    expect(container.querySelector('[data-testid="qo-limits-silent"]')!.textContent).toContain('Mistral Vibe')
    const overview = container.querySelector('[data-testid="quotas-overview"]')!.textContent ?? ''
    expect(overview).not.toContain('/home/op/.claude-sub')
    expect(overview).not.toContain('CODEX_B_API_KEY')

    // The day's tokens by runtime count turns, not calls.
    const claudeRow = container.querySelector('[data-testid="qo-runtime-claude_sub.sonnet"]')!
    expect(claudeRow.textContent).toContain('턴 35')
    expect(claudeRow.textContent).toContain('오류 3')
    expect(container.querySelector('[data-testid="qo-tokens"]')!.textContent).toContain('이 서버는 시간당 기록을 보내지 않아요')

    // The account drawer holds cutoff timing, history, affected Keepers, the rest and where the credential lives.
    ;(container.querySelector('[data-testid="qo-account-scope-claude"]') as HTMLButtonElement).click()
    const inspectArg = onInspect.mock.calls.at(-1)![0]
    expect(inspectArg.title).toContain('Claude Sub')
    const drawerHost = document.createElement('div')
    render(inspectArg.render(), { container: drawerHost })
    expect(drawerHost.textContent).toContain('창 시작 후 1시간 42분 시점에 마지막 소진 관측')
    expect(drawerHost.textContent).toContain('소진 일수 1일')
    expect(drawerHost.textContent).toContain('claude_sub.sonnet')
    expect(drawerHost.textContent).toContain('wkbl-data')
    expect(drawerHost.textContent).toContain('pool-a')
    expect(drawerHost.querySelector('[data-testid="quota-detail-rest"]')?.textContent).toContain('일시 중지')
    // The drawer names where the credential lives, never the credential.
    expect(drawerHost.querySelector('[data-testid="quota-detail-credential-source"]')?.textContent)
      .toContain('claude_code 로그인 /home/op/.claude-sub')
    ;(container.querySelector('[data-testid="qo-account-scope-codex"]') as HTMLButtonElement).click()
    const codexDrawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: codexDrawer })
    expect(codexDrawer.querySelector('[data-testid="quota-detail-credential-source"]')?.textContent).toBe('환경 변수 CODEX_B_API_KEY')
  })

  it.each([
    { subroute: 'tools', seriesPrefix: '/api/v1/tool-metrics/series', catalogPrefix: '/api/v1/dashboard/tools', badge: 'tools-stream-badge' },
    { subroute: 'efficiency', seriesPrefix: '/api/v1/models/metrics', catalogPrefix: '/graphql?query=', badge: 'efficiency-stream-badge' },
  ])('grants live series to Worker and denies all fetches to Player for $subroute', async ({ subroute, seriesPrefix, catalogPrefix, badge }) => {
    // 1. Player session makes zero fetches
    authSession.value = makePlayerSession()
    setObserverSseInstanceId('account-observer.1')
    const playerUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      playerUrls.push(String(input))
      return jsonResponse({ error: 'unexpected player route' }, 403)
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(activeViewStreamKey.value).toBeNull()
    expect(playerUrls).toEqual([])

    // 2. Worker session reads both catalog and series endpoints
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({
      accountId: 'ops-1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'fixture-csrf',
    })
    const workerUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      workerUrls.push(url)
      if (url.includes('/stream')) {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        return pendingSseResponse(hdrs[OBSERVER_INSTANCE_HEADER]!)
      }
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        return jsonResponse({
          data: {
            cacheStats: {
              entries: 1, fresh: 1, stale: 0, expired: 0, computing: 0,
              maxEntries: 10, hitsTotal: 1, missesTotal: 1, hitRatio: 0.5,
              timeoutCircuitOpen: 0, timeoutCircuitTracked: 0, entriesTruncatedTo: 50, entryDetails: [],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/models/metrics')) return jsonResponse({ models: [] })
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) return jsonResponse({ keepers: [] })
      if (url.startsWith('/api/v1/keeper-efficiency')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(workerUrls.some((url) => url.startsWith(catalogPrefix))).toBe(true)
      expect(workerUrls.some((url) => url.startsWith(seriesPrefix))).toBe(true)
    })
    expect(container.querySelector(`[data-testid="${badge}"]`)).not.toBeNull()

    setTimeWindow('7d')
    await vi.waitFor(() => {
      expect(activeViewStreamKey.value).toBeNull()
    })
  })

  it('enforces 2+1 SSE discipline on 4-panel Efficiency: live SSE ONLY on 24h, snapshot on 7d/30d, clamps keeper-costs?window=1440', async () => {
    const sseCalls: { url: string; instanceHeader: string | undefined }[] = []
    const keeperCostUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/stream')) {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        sseCalls.push({ url, instanceHeader: hdrs[OBSERVER_INSTANCE_HEADER] })
        return pendingSseResponse(hdrs[OBSERVER_INSTANCE_HEADER]!)
      }
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) {
        keeperCostUrls.push(url)
      }
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        return jsonResponse({
          data: {
            cacheStats: {
              entries: 12, fresh: 10, stale: 2, expired: 0,
              computing: 0, maxEntries: 128, hitsTotal: 420, missesTotal: 80, hitRatio: 0.84,
              timeoutCircuitOpen: 0, timeoutCircuitTracked: 4, entriesTruncatedTo: 50, entryDetails: [],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/models/metrics')) {
        return jsonResponse({
          window_minutes: 1440,
          bucket_minutes: 60,
          total_entries: 24,
          total_error_entries: 1,
          models: [{
            model_id: 'runtime_lane_abcdef012345',
            entry_count: 24,
            avg_tok_per_sec: 48,
            p50_latency_ms: 820,
            p95_latency_ms: 1400,
            total_input_tokens: 10_000,
            total_output_tokens: 2_500,
            total_cache_read_tokens: 7_500,
            cached_input: { input_tokens: 10_000, cache_read_tokens: 7_500, sample_count: 23 },
            total_cache_creation_tokens: 500,
            success_count: 23,
            error_count: 1,
            total_cost_usd: 1.25,
            total_tool_calls: 15,
            buckets: [
              { ts_start: 1_700_000_000, entry_count: 12, success_count: 12, error_count: 0, p50_latency_ms: 800, p95_latency_ms: 1200, error_rate: 0, total_cost_usd: 0.6, cache_hit_ratio: 0.75, cached_input: null },
              { ts_start: 1_700_003_600, entry_count: 12, success_count: 11, error_count: 1, p50_latency_ms: 840, p95_latency_ms: 1400, error_rate: 0.08, total_cost_usd: 0.65, cache_hit_ratio: 0.78, cached_input: { input_tokens: 1000, cache_read_tokens: 780, sample_count: 3 } },
            ],
          }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ days: 1, generated_at: 1_700_003_600, sampling: 'latest_provider_report_per_utc_day', unreadable_reports: 0, reported_no_windows: [], points: [] })
      }
      if (url.startsWith('/api/v1/tool-metrics/series')) {
        return jsonResponse({
          generated_at: 1_700_003_600,
          window: { since: 1_699_920_000, until: 1_700_003_600, bucket: 'hour', bucket_seconds: 3600 },
          tool: null,
          total: { call_count: 10, failure_count: 1, failure_classes: { dependency_unavailable: 0, policy_rejection: 0, runtime_failure: 1, workflow_rejection: 0, operator_cancelled: 0 }, failure_unclassified_count: 0, deferred_count: 0, total_ms: 1200, p50_ms: 90, p95_ms: 210, max_ms: 300 },
          buckets: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/exact-lane-runs')) {
        return jsonResponse({ generated_at: '2026-11-24T00:00:00Z', count: 1, total: 1, has_more: false, runs: [{ run_id: 'r1', run_kind: 'task_verification', lane: 'verifier_exact', subject_id: 'task-1', actor: 'sangsu', started_at: 1_700_000_000, status: 'approved', elapsed_s: 2, selected_slot: null }] })
      }
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) {
        return jsonResponse({
          window_minutes: 1440,
          keepers: [{
            keeper_name: 'code-reviewer-sister',
            total_cost_usd: null,
            cost_reported_samples: 0,
            cost_unreported_samples: 5,
            total_input_tokens: 5000,
            total_output_tokens: 1200,
            total_tokens: 6200,
            tokens_reported_samples: 5,
            p50_latency_ms: 400,
            p95_latency_ms: 900,
            sample_count: 5,
          }],
        })
      }
      if (url.startsWith('/api/v1/keeper-efficiency')) {
        return jsonResponse({
          month: '2026-11',
          generated_at: 1_700_003_600,
          days_covered: 10,
          keepers: [],
          fleet: { turns_total: 5, calls_per_turn: 2, tool_s_per_turn: 1.2, output_tokens_per_turn: 240, input_tokens_per_turn: 1000, cost_usd_per_turn: 0 },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(30)

    // Before observer x-masc-sse-instance-id arrives: zero premature 400 stream fetches
    expect(sseCalls).toHaveLength(0)

    // Once observer SSE delivers x-masc-sse-instance-id: opens strictly 1 view SSE with header
    setObserverSseInstanceId('inst-live-rt.epoch-1')
    await vi.waitFor(() => {
      expect(activeViewStreamKey.value).toBe('runtime-efficiency')
      expect(sseCalls).toEqual([
        { url: '/api/v1/models/metrics/stream?window=1440&bucket_min=60', instanceHeader: 'inst-live-rt.epoch-1' },
      ])
    })
    expect(container.querySelector('.uplot-grid-2x2')).not.toBeNull()
    expect(container.textContent).toContain('code-reviewer-sister')
    expect(container.textContent).toContain('미보고')
    expect(container.querySelector('[data-testid="efficiency-cache-coverage"]')?.textContent).toContain('23/23 샘플')

    // Switch to 7d -> MUST release view-scoped SSE stream, stay snapshot-only, and NEVER request keeper-costs > 1440
    setTimeWindow('7d')
    await vi.waitFor(() => {
      expect(activeViewStreamKey.value).toBeNull()
      expect(container.querySelector('[data-testid="efficiency-stream-badge"]')?.textContent).toContain('SNAPSHOT (7d)')
    })
    expect(sseCalls).toHaveLength(1)
    expect(keeperCostUrls.every((u) => u === '/api/v1/dashboard/keeper-costs?window=1440')).toBe(true)
  })

  it('virtualizes 240+ Runtime probes cleanly under <1,000 DOM nodes and opens Exact Output Quick-Peek on click', async () => {
    const probes = Array.from({ length: 240 }, (_, i) => ({
      runtime_id: `rt-${i}`,
      provider_id: i % 2 === 0 ? 'openai' : 'anthropic',
      provider_display_name: i % 2 === 0 ? 'OpenAI' : 'Anthropic',
      model_id: `model-${i}`,
      protocol: 'openai',
      runtime_kind: 'http',
      transport: 'http',
      status: i % 10 === 0 ? 'http_error' : 'reachable',
      reachable: i % 10 !== 0,
      http_status: i % 10 === 0 ? 429 : 200,
      latency_ms: 80 + i,
      error: i % 10 === 0 ? 'rate limited' : null,
      checked_at: '2026-11-24T00:00:00Z',
    }))

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: null,
          runtimes: [],
          lanes: [{ id: 'default', declared: true, runtime_ids: ['rt-0', 'rt-1', 'rt-2'] }],
          assignments: [{ keeper: 'sangsu', assignment_source: 'default', resolved: { kind: 'lane', id: 'default' } }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/runtime-probe')) {
        return jsonResponse({
          generated_at: '2026-11-24T00:00:00Z',
          cache_ttl_sec: 60,
          cache_age_sec: 4,
          cache_hit: true,
          refresh_state: 'fresh',
          probe: {
            status: 'ok',
            probe_ok: true,
            checked_at: '2026-11-24T00:00:00Z',
            summary: { runtimes: 240, probed: 240, reachable: 216, failed: 24, skipped: 0, default_runtime_id: 'rt-0' },
            providers: probes,
            errors: [],
            observations: [],
            limitations: [],
          },
        })
      }
      if (url.startsWith('/api/v1/dashboard/exact-lane-runs/run-exact-1')) {
        return jsonResponse({
          generated_at: '2026-11-24T00:00:00Z',
          run: {
            run_id: 'run-exact-1',
            run_kind: 'exact_output',
            lane: 'librarian_exact',
            subject_id: null,
            actor: 'sangsu',
            started_at: 1_700_000_000,
            status: 'succeeded',
            completion_origin: 'producer',
            usage: null,
            elapsed_s: 1.42,
            selected_slot: 'slot-a',
            input: { kind: 'exact', payload: null },
            output: { verdict: 'ok' },
            skill_evidence: { state: 'no_keeper_skills' },
            payload_availability: { input: { state: 'available' }, output: { state: 'available' } },
          },
        })
      }
      if (url.startsWith('/api/v1/dashboard/exact-lane-runs')) {
        return jsonResponse({
          generated_at: '2026-11-24T00:00:00Z',
          count: 2,
          total: 2,
          has_more: false,
          runs: [{
            run_id: 'run-exact-1',
            run_kind: 'exact_output',
            lane: 'librarian_exact',
            subject_id: null,
            actor: 'sangsu',
            started_at: 1_700_000_000,
            status: 'succeeded',
            completion_origin: 'producer',
            usage: null,
            elapsed_s: 1.42,
            selected_slot: 'slot-a',
          }, {
            // The unfiltered listing also returns Verifier reviews.
            run_id: 'run-goal-1',
            run_kind: 'goal_verification',
            lane: 'verifier_exact',
            subject_id: 'goal-1',
            actor: 'sangsu',
            started_at: 1_699_999_000,
            status: 'running',
          }],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const inspected: WorkspaceInspectPayload[] = []
    render(
      html`<${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${(p: WorkspaceInspectPayload) => inspected.push(p)} />`,
      { container },
    )
    const probeRows = '[data-testid="failover-probes-list"] .vlist-row'
    await vi.waitFor(() => expect(container.querySelector(probeRows)).not.toBeNull())

    // Strict < 1,000 DOM nodes even with 240 probes!
    const totalDomNodes = container.querySelectorAll('*').length
    expect(totalDomNodes).toBeLessThan(1000)
    const renderedProbeRows = container.querySelectorAll(probeRows).length
    expect(renderedProbeRows).toBeGreaterThan(0)
    expect(renderedProbeRows).toBeLessThan(60)

    // The 640px-min probe track scrolls sideways on narrow screens; the scroll
    // container must take keyboard focus and carry its own accessible name.
    const probeScroller = container.querySelector('[data-testid="failover-probes-list"]') as HTMLElement
    expect(probeScroller.style.overflowX).toBe('auto')
    expect(probeScroller.firstElementChild?.classList.contains('v2-failover-probes-track')).toBe(true)
    expect(probeScroller.getAttribute('role')).toBe('region')
    expect(probeScroller.getAttribute('aria-label')).toBe('런타임 프로브 표')
    expect(probeScroller.tabIndex).toBe(0)
    probeScroller.focus()
    expect(document.activeElement).toBe(probeScroller)

    // Switch to Exact Output tab and click row -> opens onInspect Quick-Peek Drawer
    const exactTabBtn = Array.from(container.querySelectorAll('button[role="tab"]')).find((b) =>
      b.textContent?.trim() === 'Exact Output',
    ) as HTMLButtonElement
    exactTabBtn.click()
    const rowEl = await vi.waitFor(() => {
      const exactRow = Array.from(container.querySelectorAll<HTMLTableRowElement>('tbody tr')).find(
        (row) => row.textContent?.includes('run-exact-1'),
      )
      expect(exactRow).toBeDefined()
      return exactRow!
    })
    expect(container.textContent).toContain('goal_verification')
    rowEl.click()
    await vi.waitFor(() => expect(inspected.length).toBeGreaterThanOrEqual(1))
    expect(inspected[inspected.length - 1]!.kind).toBe('exact_lane_run')
    expect(inspected[inspected.length - 1]!.title).toContain('librarian_exact')
  })

  it('reads the current Fusion run again on Observer events and reports a failed registry read', async () => {
    let wireStatus: 'running' | 'completed' | 'unavailable' = 'running'
    let stage = 'panel'
    let reads = 0
    let stream!: ReadableStreamDefaultController<Uint8Array>
    globalThis.fetch = vi.fn(async () => {
      reads += 1
      if (wireStatus === 'unavailable') return jsonResponse({ error: 'registry unavailable' }, 500)
      const completed = wireStatus === 'completed'
      return jsonResponse({
        generated_at: '2026-11-24T00:00:00Z',
        count: 1,
        replay: { status: 'not_replayed' },
        historical_evidence: [],
        runs: [{
          run_id: 'fusion-1', keeper: 'keeper-1', preset: 'panel', topology: 'simple',
          status: wireStatus, stage: completed ? 'completed' : stage,
          started_at: 100, finished_at: completed ? 112 : null,
        }],
      })
    }) as typeof fetch
    render(
      html`<${RuntimeWorkspace} subroute="lanes" entityTab="fusion" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.textContent).toContain('패널 응답 수집'))
    stage = 'judge'
    const observer = startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(new ReadableStream<Uint8Array>({
        start(controller) { stream = controller },
      }), { headers: observerHeaders }),
    })

    const notify = (status: 'completed' | 'failed') => {
      stream.enqueue(new TextEncoder().encode(
        `event: fusion_run_status\ndata: ${JSON.stringify({ type: 'fusion_run_status', run_id: 'fusion-1', status })}\n\n`,
      ))
    }
    try {
      await vi.waitFor(() => expect(container.textContent).toContain('판정 중'))
      wireStatus = 'completed'
      notify('completed')
      await vi.waitFor(() => expect(container.textContent).toContain('12초'))
      expect(reads).toBe(3)
      wireStatus = 'unavailable'
      notify('failed')
      await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('Fusion 실행 이력 조회 실패'))
      expect(container.textContent).not.toContain('Fusion 실행 이력이 없습니다.')
    } finally {
      stream.close()
      await observer
    }
  })

  it('launches Fusion with closed topology union and acquires single runtime-tools SSE on Tools tab', async () => {
    const postCalls: { url: string; body: unknown }[] = []
    const toolStreamCalls: { url: string; instanceHeader: string | undefined }[] = []
    setObserverSseInstanceId('inst-tools.42')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/tool-metrics/series/stream')) {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        toolStreamCalls.push({ url, instanceHeader: hdrs[OBSERVER_INSTANCE_HEADER] })
        return pendingSseResponse(hdrs[OBSERVER_INSTANCE_HEADER]!)
      }
      if (url.startsWith('/api/v1/dashboard/fusion-runs')) {
        return jsonResponse({
          generated_at: '2026-11-24T00:00:00Z',
          count: 0, runs: [], replay: { status: 'not_replayed' }, historical_evidence: [],
        })
      }
      if (url.startsWith('/api/v1/keepers/') && url.endsWith('/fusion') && init?.method === 'POST') {
        postCalls.push({ url, body: JSON.parse(String(init.body)) })
        return jsonResponse({ ok: true, run_id: 'fus-1' })
      }
      if (url.startsWith('/api/v1/tool-metrics/series')) {
        return jsonResponse({
          generated_at: 1_700_003_600,
          window: { since: 1_699_920_000, until: 1_700_003_600, bucket: 'hour', bucket_seconds: 3600 },
          tool: null,
          total: { call_count: 5, failure_count: 0, failure_classes: { dependency_unavailable: 0, policy_rejection: 0, runtime_failure: 0, workflow_rejection: 0, operator_cancelled: 0 }, failure_unclassified_count: 0, deferred_count: 0, total_ms: 500, p50_ms: 80, p95_ms: 120, max_ms: 150 },
          buckets: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/tools')) {
        return jsonResponse({ tools: [{ name: 'masc_board_post', description: 'Post to board', calls: 0, failure_rate: 0, p95_ms: 42 }] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="lanes" entityTab="fusion" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(30)

    const openModalBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('+ Fusion 실행'),
    ) as HTMLButtonElement
    openModalBtn.click()
    await flushUi(15)

    const form = container.querySelector('[data-testid="fusion-launch-form"]') as HTMLFormElement
    const keeperInput = form.querySelector('input[type="text"]') as HTMLInputElement
    const topoSelect = form.querySelector('select') as HTMLSelectElement
    const promptArea = form.querySelector('textarea') as HTMLTextAreaElement

    keeperInput.value = 'sangsu'
    keeperInput.dispatchEvent(new Event('input', { bubbles: true }))
    topoSelect.value = 'judge_of_judges'
    topoSelect.dispatchEvent(new Event('change', { bubbles: true }))
    promptArea.value = 'Evaluate architecture trade-offs'
    promptArea.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)

    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(30)

    expect(postCalls).toHaveLength(1)
    expect(postCalls[0]!.url).toBe('/api/v1/keepers/sangsu/fusion')
    expect(postCalls[0]!.body).toMatchObject({
      prompt: 'Evaluate architecture trade-offs',
      topology: 'judge_of_judges',
      web_tools: false,
    })

    // Render Tools tab -> acquires 'runtime-tools' view SSE on 24h
    render(
      html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(activeViewStreamKey.value).toBe('runtime-tools')
      expect(container.textContent).toContain('masc_board_post')
    })
    expect(toolStreamCalls).toEqual([
      {
        url: `/api/v1/tool-metrics/series/stream?since_hours=24&bucket=hour&utc_offset_min=${localUtcOffsetMin()}`,
        instanceHeader: 'inst-tools.42',
      },
    ])
  })

  it('unbinds a connector channel only from the keeper shown on its row', async () => {
    const unbinds: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/gate/connector/unbind') && init?.method === 'POST') {
        unbinds.push(JSON.parse(String(init.body)))
        return jsonResponse({ error: 'binding changed' }, 409)
      }
      if (url.startsWith('/api/v1/gate/connectors')) {
        return jsonResponse({
          connectors: [{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true,
            configured_bindings: [{ channel_id: '900000000000000002', keeper_name: 'lane_a' }],
          }],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
      (b) => b.textContent?.trim() === label,
    ) as HTMLButtonElement
    await vi.waitFor(() => expect(button('Gate 커넥터')).toBeTruthy())
    button('Gate 커넥터').click()
    await vi.waitFor(() => expect(button('Unbind')).toBeTruthy())
    button('Unbind').click()

    await vi.waitFor(() => expect(unbinds).toEqual([
      { channel_id: '900000000000000002', keeper_name: 'lane_a' },
    ]))
    await vi.waitFor(() => expect(container.textContent).toContain('바인딩 해제 실패'))
  })

  it('aborts the outstanding target page when the binding scope changes', async () => {
    const nameReads: string[] = []
    let finishChannelPage = () => {}
    const channelPage = new Promise<void>((resolve) => { finishChannelPage = resolve })
    let channelSignal: AbortSignal | null | undefined
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/gate/connector/names?')) {
        nameReads.push(url)
        const params = new URLSearchParams(url.split('?')[1])
        const scope = params.get('scope')
        const after = params.get('after_id')
        if (after !== null) {
          channelSignal = init?.signal
          await channelPage
        }
        const id = scope === 'server' ? '2002' : after === null ? '1001' : '1002'
        return jsonResponse({
          connector_id: 'discord', kind: scope, after_id: after,
          has_more: scope === 'channel' && after === null, next_after_id: id,
          mappings: [{ id, name: `luna ${scope}` }],
        })
      }
      if (url.startsWith('/api/v1/gate/connectors')) {
        return jsonResponse({
          connectors: [{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true,
            configured_bindings: [], configured_targets: [],
          }],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const findButton = (label: string) => vi.waitFor(() => {
      const button = Array.from(container.querySelectorAll('button')).find(
        (b) => b.textContent?.trim() === label,
      )
      expect(button).toBeDefined()
      return button!
    })
    const connectors = await findButton('Gate 커넥터')
    await act(() => connectors.click())
    const bind = await findButton('+ 채널·서버 바인딩')
    const selectServer = () => act(() => {
      const field = container.querySelector<HTMLSelectElement>('select[aria-label="바인딩 대상 종류"]')!
      field.value = 'server'
      field.dispatchEvent(new Event('change', { bubbles: true }))
    })
    const serverOption = () => container.querySelector('select[aria-label="서버 선택"] option[value="2002"]')

    await act(() => bind.click())
    const channelPicker = await vi.waitFor(() => {
      const picker = container.querySelector<HTMLSelectElement>('select[aria-label="채널 선택"]')
      expect(picker?.querySelector('option[value="1001"]')).not.toBeNull()
      expect(picker).not.toBeNull()
      return picker!
    })
    await act(() => {
      channelPicker.value = '1001'
      channelPicker.dispatchEvent(new Event('change', { bubbles: true }))
    })
    expect(container.querySelector<HTMLInputElement>('input[aria-label="채널 ID"]')?.value).toBe('1001')
    const channelPath = '/api/v1/gate/connector/names?name=discord&scope=channel'
    expect(nameReads).toEqual([channelPath])
    const more = await findButton('채널 더 불러오기')
    await act(() => more.click())
    await vi.waitFor(() => expect(channelSignal).toBeDefined())
    await selectServer()
    await vi.waitFor(() => expect(serverOption()).not.toBeNull())
    expect(container.querySelector<HTMLInputElement>('input[aria-label="서버 ID"]')?.value).toBe('')
    expect(channelSignal?.aborted).toBe(true)
    await act(() => finishChannelPage())
    expect(container.querySelector('option[value="1002"]')).toBeNull()
    expect(nameReads).toEqual([channelPath, channelPath + '&after_id=1001', '/api/v1/gate/connector/names?name=discord&scope=server'])
  })

  it('keeps available connector targets and the manual ID while a later page is retried', async () => {
    const nameReads: Array<string | null> = []
    const cursor = 'channel/id & one'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), location.origin)
      if (url.pathname === '/api/v1/gate/connector/names') {
        expect(url.searchParams.get('name')).toBe('discord')
        expect(url.searchParams.get('scope')).toBe('channel')
        expect(url.searchParams.has('limit')).toBe(false)
        const after = url.searchParams.get('after_id')
        nameReads.push(after)
        if (nameReads.length === 2) return jsonResponse({ error: 'directory unavailable' }, 503)
        const id = after === null ? cursor : nameReads.length === 4 ? '0 earlier id' : 'next channel'
        const loops = nameReads.length === 3
        return jsonResponse({
          connector_id: 'discord', kind: 'channel', after_id: after,
          has_more: after === null || loops, next_after_id: loops ? cursor : id,
          mappings: [{ id, name: after === null ? 'first choice' : 'second choice' }],
        })
      }
      if (url.pathname === '/api/v1/gate/connectors') {
        return jsonResponse({ connectors: [{ connector_id: 'discord', display_name: 'Discord', channel: 'discord',
          status: 'connected', connected: true, error: '', binding_store_read_ok: true,
          configured_bindings: [], configured_targets: [] }] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const click = async (label: string) => {
      const button = await vi.waitFor(() => {
        const found = Array.from(container.querySelectorAll('button')).find((item) => item.textContent?.trim() === label)
        expect(found).toBeDefined()
        return found!
      })
      await act(() => button.click())
    }
    const picker = () => container.querySelector<HTMLSelectElement>('select[aria-label="채널 선택"]')!
    const options = () => Array.from(picker()?.options ?? [], (item) => item.value)
    const manualId = () => container.querySelector<HTMLInputElement>('input[aria-label="채널 ID"]')!
    await click('Gate 커넥터')
    await click('+ 채널·서버 바인딩')
    await vi.waitFor(() => expect(options()).toEqual(['', cursor]))
    await act(() => {
      manualId().value = 'manually-entered'
      manualId().dispatchEvent(new Event('input', { bubbles: true }))
    })
    await click('채널 더 불러오기')
    await vi.waitFor(() => expect(container.textContent).toContain('채널 목록을 읽지 못했습니다.'))
    expect(options()).toEqual(['', cursor])
    expect(manualId().value).toBe('manually-entered')
    await click('채널 다시 불러오기')
    await vi.waitFor(() => expect(container.textContent).toContain('대상 목록의 다음 페이지를 확인할 수 없습니다.'))
    expect(options()).toEqual(['', cursor])
    await click('채널 다시 불러오기')
    await vi.waitFor(() => expect(container.textContent).toContain('대상 목록의 ID 순서가 올바르지 않습니다.'))
    expect(manualId().value).toBe('manually-entered')
    await act(() => {
      picker().value = cursor
      picker().dispatchEvent(new Event('change', { bubbles: true }))
    })
    await click('채널 다시 불러오기')
    await vi.waitFor(() => expect(options()).toEqual(['', cursor, 'next channel']))
    expect(picker().value).toBe(cursor)
    expect(manualId().value).toBe(cursor)
    expect(nameReads).toEqual([null, cursor, cursor, cursor, cursor])
    expect([...container.querySelectorAll('button')].some((item) => item.textContent?.trim() === '채널 더 불러오기')).toBe(false)
  })

  it('reconciles a pending runtime param write after tabs change and the workspace view remounts', async () => {
    registerWorkspaceTargets([{ id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' }])
    selectWorkspace('alpha')
    const path = '/ws/alpha/api/v1/runtime/params'
    const key = 'discord.trigger_policy'
    const readPaths: string[] = []
    const posts: { url: string; body: unknown }[] = []
    let current = 'mention_only'
    let finishWrite = () => {}
    const writeDone = new Promise<void>((resolve) => { finishWrite = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.endsWith('/api/v1/runtime/params')) {
        readPaths.push(url)
        return jsonResponse({ parameters: [{
          key, current, default: 'mention_only', has_override: current !== 'mention_only',
          meta: { value_type: 'enum', description: 'Policy', choices: ['all', 'mention_only'] },
        }] })
      }
      if (url.endsWith('/runtime/params/set') || url.endsWith('/runtime/params/clear')) {
        const body = JSON.parse(String(init?.body))
        posts.push({ url, body })
        if (url.endsWith('/set')) {
          await writeDone
          current = body.value
          return jsonResponse({ error: 'response lost' }, 502)
        }
        current = 'mention_only'
        return jsonResponse({ ok: true })
      }
      return jsonResponse({})
    }) as typeof fetch

    const config = () => html`<${RuntimeWorkspace} subroute="config" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    render(config(), { container })
    const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
      (e) => e.textContent?.trim() === label,
    )!
    const observedCurrent = () => Array.from(container.querySelectorAll('dt')).find(
      (e) => e.textContent === '현재값',
    )?.nextElementSibling?.textContent
    await act(() => button('실시간 파라미터').click())
    await vi.waitFor(() => expect(observedCurrent()).toBe('mention_only'))

    await act(() => {
      const input = container.querySelector<HTMLInputElement>('input[list]')!
      input.value = 'user_only:42'
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(() => button('저장').click())
    await vi.waitFor(() => expect(posts).toEqual([{ url: `${path}/set`, body: { param_key: key, value: 'user_only:42' } }]))
    await act(() => button('runtime.toml').click())
    await act(() => button('실시간 파라미터').click())
    await act(() => render(null, { container }))
    await act(() => render(config(), { container }))
    await act(() => button('실시간 파라미터').click())
    expect(readPaths).toEqual([path])
    expect(observedCurrent()).toBeUndefined()
    finishWrite()

    await vi.waitFor(() => expect(observedCurrent()).toBe('user_only:42'))
    await act(() => button('기본값 복원').click())
    await vi.waitFor(() => expect(observedCurrent()).toBe('mention_only'))
    expect(posts[1]).toEqual({ url: `${path}/clear`, body: { param_key: key } })
    expect(readPaths).toEqual([path, path, path])
  })

  it('handles Browser Lane HTTP 503 unattached state gracefully on Addons tab', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const card503 = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="browser-lane-503"]')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    expect(card503.textContent).toContain('HTTP 503')
    expect(card503.textContent).toContain('browser lane addon is not attached')
    expect(container.querySelector('[data-testid="runtime-addons-tab"]')?.classList.contains('ov--split')).toBe(true)
  })

  it('opens the matching live Music Lane and removes the entry after detach', async () => {
    const id = 'music-worker'
    let detached = false
    const navigate = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/detach' && init?.method === 'POST') {
        detached = true
        return jsonResponse({ ok: true })
      }
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: 'a'.repeat(64),
        companion_revision: { state: 'matches', revision: 'a'.repeat(64) },
        lanes: detached ? [] : [{ instance_id: id, incarnation: id }],
      })
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: detached ? 'retained' : 'live', phase: { kind: detached ? 'detached' : 'attached' },
        }],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
      (entry) => entry.textContent?.trim() === label,
    )
    await vi.waitFor(() => expect(button('Music Studio 열기')).toBeDefined())
    expect(button('액션 실행')).toBeUndefined()
    await act(() => button('Music Studio 열기')!.click())
    // No declaration holds the worker, so its address is its own addon_id.
    expect(navigate).toHaveBeenCalledWith('/lanes/addons/music-studio/studio')
    await act(() => button('Detach')!.click())
    await vi.waitFor(() => expect(button('Music Studio 열기')).toBeUndefined())
    expect(detached).toBe(true)
  })

  it('opens the Music Studio under the declaration that holds the live Music Lane', async () => {
    const id = 'music-worker'
    const navigate = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: 'a'.repeat(64), lanes: [{ instance_id: id, incarnation: id }],
        companion_revision: { state: 'matches', revision: 'a'.repeat(64) },
      })
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [{ id: 'studio-a', source_path: '/cfg/lane-addons/studio-a.toml', enabled: true, instance_id: id, source_revision: 'src', desired_revision: 'rev', application: { kind: 'applied', instance_id: id } }],
        },
        rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', phase: { kind: 'attached' },
        }],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const open = () => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === 'Music Studio 열기')
    await vi.waitFor(() => expect(open()).toBeDefined())
    await act(() => open()!.click())
    expect(navigate).toHaveBeenCalledWith('/lanes/addons/studio-a/studio')
  })

  /** Puts back the route signal and the location hash a test found, for a test that moves them. */
  function keepRoute(): () => void {
    const hash = window.location.hash
    const { path, query } = currentRoute.value
    const search = new URLSearchParams(Object.entries(query)).toString()
    return () => {
      window.history.replaceState(null, '', `${window.location.pathname}${window.location.search}${hash}`)
      resetRouterForTests(search === '' ? path : `${path}?${search}`)
    }
  }

  /**
   * A live Music lane worker, `music-worker` unless `worker` says otherwise, that
   * the declaration `holder` holds. `listGate` holds each Add-on list answer back.
   */
  function musicLaneFetch(
    holder: string,
    requested: string[],
    worker: () => string = () => 'music-worker',
    listGate: () => Promise<void> = async () => {},
  ): typeof fetch {
    return vi.fn(async (input: RequestInfo | URL) => {
      const id = worker()
      const url = String(input)
      requested.push(url)
      if (url === '/api/v1/lane-addons') await listGate()
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: 'a'.repeat(64), lanes: [{ instance_id: id, incarnation: id }],
        companion_revision: { state: 'matches', revision: 'a'.repeat(64) },
      })
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [{ id: holder, source_path: `/cfg/lane-addons/${holder}.toml`, enabled: true, instance_id: id, source_revision: 'src', desired_revision: 'rev', application: { kind: 'applied', instance_id: id } }],
        },
        rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', phase: { kind: 'attached' },
        }],
      })
      return jsonResponse({})
    }) as typeof fetch
  }

  const studioAssetLinks = () =>
    Array.from(document.head.querySelectorAll('link')).filter((link) => link.href.includes('/api/v1/music/assets/'))

  /** Counts every studio stylesheet the view appends, including ones it removes again. */
  function watchStudioMounts(): { readonly count: () => number; readonly stop: () => void } {
    const append = vi.spyOn(document.head, 'append')
    return {
      count: () => append.mock.calls.flat().filter(
        (node) => node instanceof HTMLLinkElement && node.href.includes('/api/v1/music/assets/'),
      ).length,
      stop: () => append.mockRestore(),
    }
  }

  it('mounts the Music Studio only at the address of the installation that holds the lane', async () => {
    const requested: string[] = []
    globalThis.fetch = musicLaneFetch('studio-a', requested)
    const restore = keepRoute()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1), { timeout: 5000 })
      expect(container.textContent).not.toContain('다른 Add-on 설치')
      // The list is read once the lane is known, not also before it.
      expect(requested.filter((url) => url === '/api/v1/lane-addons')).toHaveLength(1)
    } finally {
      render(null, { container })
      restore()
    }
    expect(studioAssetLinks()).toHaveLength(0)
  })

  it('reads the Add-on list again when the lane runs under a new worker', async () => {
    const requested: string[] = []
    let worker = 'music-worker'
    globalThis.fetch = musicLaneFetch('studio-a', requested, () => worker)
    const restore = keepRoute()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1), { timeout: 5000 })
      const listReads = () => requested.filter((url) => url === '/api/v1/lane-addons').length
      const before = listReads()
      // Every text the view paints, even for one frame. Preact may reuse a
      // neighbouring paragraph and only change its text, so added, removed and
      // rewritten text all count.
      const painted: string[] = []
      const watch = new MutationObserver((records) => {
        for (const record of records) {
          if (record.oldValue !== null) painted.push(record.oldValue)
          for (const node of [...Array.from(record.addedNodes), ...Array.from(record.removedNodes)]) {
            painted.push(node.textContent ?? '')
          }
        }
      })
      watch.observe(container, { childList: true, subtree: true, characterData: true, characterDataOldValue: true })
      // The list read before the restart is still fresh, and it does not name the new worker.
      worker = 'music-worker-2'
      await act(() => refreshMusicInstallation(currentSessionEpoch(), 'manual'))
      await vi.waitFor(() => expect(listReads()).toBe(before + 1))
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1))
      watch.disconnect()
      // That list never calls the new worker's address wrong.
      expect(painted.filter((text) => text.includes('찾지 못했습니다') || text.includes('다른 Add-on 설치'))).toEqual([])
    } finally {
      render(null, { container })
      restore()
    }
  })

  it('does not mount the Music Studio when the Add-on list cannot be read, and mounts it once a check reads it', async () => {
    const requested: string[] = []
    const lane = musicLaneFetch('studio-a', requested)
    let down = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons' && down) {
        requested.push(String(input))
        return jsonResponse({ error: 'lane add-ons store is down' }, 500)
      }
      return lane(input, init)
    }) as typeof fetch
    const restore = keepRoute()
    const mounts = watchStudioMounts()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('Add-on 목록을 읽지 못했습니다'), { timeout: 5000 })
      expect(mounts.count()).toBe(0)
      down = false
      const check = Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === '다시 확인')
      await act(() => check!.click())
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1))
    } finally {
      mounts.stop()
      render(null, { container })
      restore()
    }
  })

  it('reads again when the list answers after an invalidation, and offers a read while it checks', async () => {
    const requested: string[] = []
    const held: Array<() => void> = []
    let holding = true
    const gate = () => holding ? new Promise<void>((resolve) => { held.push(resolve) }) : Promise.resolve()
    globalThis.fetch = musicLaneFetch('studio-b', requested, () => 'music-worker', gate)
    const restore = keepRoute()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const button = (label: string) => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === label)
      await vi.waitFor(() => expect(held).toHaveLength(1), { timeout: 5000 })
      await vi.waitFor(() => expect(container.querySelector('[role="status"]')?.textContent).toContain('확인 중'))
      expect(button('다시 확인')).toBeDefined()
      // A lane Add-on frame lands while the list is read; its answer is kept stale.
      resourceCache.invalidateTopics(['lane_addon'])
      holding = false
      await act(() => held[0]!())
      await vi.waitFor(() => expect(button('그 설치의 Music Studio 열기')).toBeDefined())
      expect(requested.filter((url) => url === '/api/v1/lane-addons')).toHaveLength(2)
    } finally {
      render(null, { container })
      restore()
    }
  })

  it('does not mount the Music Studio when no installation holds the lane', async () => {
    const requested: string[] = []
    const lane = musicLaneFetch('studio-a', requested)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons') {
        requested.push(String(input))
        return jsonResponse({ configuration: null, rows: [], coverage: [], instances: [] })
      }
      return lane(input, init)
    }) as typeof fetch
    const restore = keepRoute()
    const mounts = watchStudioMounts()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('Add-on 설치를 찾지 못했습니다'), { timeout: 5000 })
      expect(mounts.count()).toBe(0)
    } finally {
      mounts.stop()
      render(null, { container })
      restore()
    }
  })

  it('says where the Music Studio lives when its address names another installation', async () => {
    const requested: string[] = []
    globalThis.fetch = musicLaneFetch('studio-b', requested)
    const restore = keepRoute()
    const mounts = watchStudioMounts()
    goTo('/runtime/addons/studio-a/studio?project=p1')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const go = () => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === '그 설치의 Music Studio 열기')
      await vi.waitFor(() => expect(go()).toBeDefined(), { timeout: 5000 })
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('다른 Add-on 설치(studio-b)')
      // The studio of the lane never mounts under the wrong installation.
      expect(mounts.count()).toBe(0)
      await act(() => go()!.click())
      expect(currentRoute.value.path).toBe('/lanes/addons/studio-b/studio')
      expect(currentRoute.value.query.project).toBe('p1')
    } finally {
      mounts.stop()
      render(null, { container })
      restore()
    }
  })

  it('shows the Music Studio at its Add-on address and leads back to that installation', async () => {
    const requested: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: 'b'.repeat(64), lanes: [],
        companion_revision: { state: 'matches', revision: 'b'.repeat(64) },
      })
      return jsonResponse({})
    }) as typeof fetch
    const restore = keepRoute()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const back = () => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === 'Add-on 설치 보기')
      await vi.waitFor(() => expect(back()).toBeDefined(), { timeout: 5000 })
      expect(container.querySelector('.wk-music')).not.toBeNull()
      expect(container.querySelector('[data-testid="runtime-addons-tab"]')).toBeNull()
      // The studio fills the Add-on read the top bar's Add-on menu lists, once the lane is known.
      await vi.waitFor(() => expect(requested).toContain('/api/v1/lane-addons'))
      await act(() => back()!.click())
      expect(currentRoute.value.path).toBe('/lanes/addons/studio-a')
    } finally {
      restore()
    }
  })

  it('explains companion revision mismatch on a live Music Studio Lane when Studio is inactive', async () => {
    const oldRev = 'a'.repeat(64)
    const newRev = 'b'.repeat(64)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: newRev, lanes: [],
        companion_revision: { state: 'matches', revision: newRev },
        workspace: { base_path: '/tmp/ws', masc_root: '/tmp/ws/.masc' },
      })
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: 'music-worker', incarnation: 'music-worker', addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: oldRev, observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', phase: { kind: 'attached' },
        }],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const diagnostic = await vi.waitFor(() => {
      const node = container.querySelector('[data-testid="music-lane-diagnostic"]')
      expect(node).not.toBeNull()
      return node!
    })
    const openBtn = Array.from(container.querySelectorAll('button')).find(
      (entry) => entry.textContent?.trim() === 'Music Studio 열기',
    )
    expect(openBtn).toBeUndefined()
    expect(diagnostic.textContent).toContain(newRev.slice(0, 12))
    expect(diagnostic.textContent).toContain(oldRev.slice(0, 12))
    expect(diagnostic.textContent).toContain('--base-path /tmp/ws --update-existing')
  })

  it('keeps the public action control on a live Add-on that declares a schema', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/lane-addons') return jsonResponse({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: 'test-worker', incarnation: 'test-worker', addon_id: 'action-test',
          title: 'Action test', run_id: 'test', revision: '1', observation_seq: 1, rows_count: 1,
          runtime_presence: 'live', phase: { kind: 'attached' }, action_schema: { type: 'object' },
        }],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.textContent).toContain('액션 실행'))
  })

  it('draws every declaration as a rack module grouped by run and opens a stopped one with its reason', async () => {
    const declaration = (id: string, instanceId: string | null, application: Record<string, unknown>) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, desired_revision: `rev-${id}`, application })
    const worker = (id: string, run: string, sources: readonly Record<string, unknown>[] = []) => ({
      instance_id: `w-${id}`, addon_id: id, title: id, revision: 'r1', incarnation: 'i1', run_id: run, runtime_presence: 'live',
      phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
      configuration: { id, source_path: `/cfg/lane-addons/${id}.toml`, revision: `rev-${id}` },
      binding: { sources }, visibility: { kind: 'shared' },
      package: { outputs: { runs: { lanes: ['runs'] } }, exported_tools: [], contributions: ['derive'], refresh_policy: 'every_hint', model_access: 'disabled' },
    })
    const fromPbp = { source_id: 'evidence', kind: 'lane_output', installation_id: 'pbp', output_id: 'runs', selection: 'latest_completed' }
    const refusal = 'host_process execution requires operator configuration'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [
            declaration('pbp', 'w-pbp', { kind: 'applied', instance_id: 'w-pbp' }),
            declaration('review', 'w-review', { kind: 'applied', instance_id: 'w-review' }),
            declaration('alone', 'w-alone', { kind: 'applied', instance_id: 'w-alone' }),
            declaration('broken', null, { kind: 'failed', messages: [refusal] }),
          ],
        },
        instances: [worker('pbp', 'game'), worker('review', 'game', [fromPbp]), worker('alone', 'solo', [fromPbp])], rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const moduleIds = (root: ParentNode) =>
      Array.from(root.querySelectorAll('button[data-module-id]')).map((entry) => entry.getAttribute('data-module-id'))
    await vi.waitFor(() => expect(moduleIds(container)).toEqual(['pbp', 'review', 'alone', 'broken']))
    expect(moduleIds(container.querySelector('[data-run-id="game"]')!)).toEqual(['pbp', 'review'])
    // A module that never attached has no worker record, and is still opened with the server's reason.
    const broken = container.querySelector<HTMLButtonElement>('button[data-module-id="broken"]')!
    expect(broken.getAttribute('data-lamp')).toBe('trouble')
    expect(container.querySelector('[data-testid="addon-module-facts"]')?.textContent).not.toContain(refusal)
    expect(container.querySelector('.md-split')?.getAttribute('data-pane')).toBe('master')
    await act(() => broken.click())
    expect(broken.getAttribute('aria-pressed')).toBe('true')
    expect(container.querySelector('[data-testid="addon-module-facts"]')?.textContent).toContain(refusal)
    // Picking a module opens its detail where a narrow container shows one pane at a time.
    expect(container.querySelector('.md-split')?.getAttribute('data-pane')).toBe('detail')
    // The same output is joined inside its run and refused from another one.
    const joinOf = async (moduleId: string) => {
      await act(() => container.querySelector<HTMLButtonElement>(`button[data-module-id="${moduleId}"]`)!.click())
      return container.querySelector('[data-testid="addon-module-facts"] [data-from="pbp"]')?.getAttribute('data-join')
    }
    expect(await joinOf('review')).toBe('connected')
    expect(await joinOf('alone')).toBe('other_run')
  })

  it('draws Keeper subscriptions as jacks under the rack and says in a module who reads its outputs', async () => {
    const declaration = (id: string, instanceId: string) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, source_revision: `src-${id}`, desired_revision: `rev-${id}`, application: { kind: 'applied', instance_id: instanceId } })
    const worker = (id: string, run: string) => ({
      instance_id: `w-${id}`, addon_id: id, title: id, revision: 'r1', incarnation: 'i1', run_id: run, runtime_presence: 'live',
      phase: { kind: 'attached' }, observation_seq: 3, rows_count: 0, action_schema: null,
      configuration: { id, source_path: `/cfg/lane-addons/${id}.toml`, revision: `rev-${id}` },
      binding: { sources: [] }, visibility: { kind: 'shared' },
      package: { outputs: { changes: { lanes: ['changes'] } }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
    })
    const subscription = (keeper: string, run: string, installation: string, output = 'changes') =>
      ({ keeper_name: keeper, run_id: run, installation_id: installation, output_id: output })
    const inspects: unknown[] = []
    const answer = { failing: false }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/subscriptions') {
        inspects.push(JSON.parse(String(init?.body)))
        if (answer.failing) return jsonResponse({ error: 'subscription configuration is unreadable' }, 500)
        return jsonResponse({
          source_path: '/cfg/lane-subscriptions.toml', source_revision: 'a'.repeat(64),
          subscriptions: [
            subscription('sensei', 'study', 'documents'), subscription('deshi', 'study', 'documents'), subscription('sensei', 'old-run', 'documents'),
            subscription('kohai', 'study', 'documents', 'summary'), subscription('senpai', 'study', 'documents'),
          ],
          reader_states: [
            { subscription: subscription('sensei', 'study', 'documents'), instance_id: 'w-documents', after_sequence: 1, latest_sequence: 3, new_observations: true, replaced: false },
            { subscription: subscription('deshi', 'study', 'documents'), instance_id: 'w-documents', after_sequence: 3, latest_sequence: 3, new_observations: false, replaced: false },
            { subscription: subscription('sensei', 'old-run', 'documents'), unavailable: 'subscribed installation unavailable' },
            { subscription: subscription('senpai', 'study', 'documents'), unavailable: 'subscription cursor is unreadable' },
          ],
        })
      }
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('documents', 'w-documents'), declaration('other', 'w-other')] },
        instances: [worker('documents', 'study'), worker('other', 'elsewhere')], rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const keepers = await vi.waitFor(() => {
      const found = container.querySelector('[data-testid="addon-rack-keepers"]')
      expect(found).not.toBeNull()
      return found!
    })
    expect(inspects).toEqual([{ operation: 'inspect' }])
    // Where each Keeper stands is not read again each time the Lanes change, so the group says when it was read.
    expect(keepers.querySelector('[data-testid="addon-subscriptions-read-at"]')?.textContent).toMatch(/\d{1,2}:\d{2}:\d{2}/)
    // One jack per Keeper, however many outputs it reads.
    expect(Array.from(keepers.querySelectorAll('[data-keeper-jack]')).map((jack) => jack.getAttribute('data-keeper-jack'))).toEqual(['sensei', 'deshi', 'kohai', 'senpai'])
    // The subscription to a run this installation is not in reads nothing: it is listed with what the server says of it.
    expect(keepers.querySelectorAll('[data-testid="addon-rack-dangling-subscription"]')).toHaveLength(1)
    const dangling = keepers.querySelector('[data-testid="addon-rack-dangling-subscription"]')!
    expect(dangling.textContent).toContain('old-run')
    expect(dangling.textContent).toContain('subscribed installation unavailable')

    const facts = container.querySelector('[data-testid="addon-module-facts"]')!
    expect(Array.from(facts.querySelectorAll('[data-subscriber]')).map((line) => [line.getAttribute('data-subscriber'), line.getAttribute('data-subscription')]))
      // The module has no output `summary`: that subscription reads nothing, and is said so.
      .toEqual([['sensei', 'unread'], ['deshi', 'read'], ['senpai', 'unavailable'], ['kohai', 'no_output']])
    // The Keepers that find references in their next turn: not one whose subscription reads nothing or cannot be read.
    expect(facts.querySelector('[data-effect="keeper_reads"]')?.textContent).toContain('sensei deshi')
    expect(facts.querySelector('[data-effect="keeper_reads"]')?.textContent).not.toContain('kohai')
    expect(facts.querySelector('[data-effect="keeper_reads"]')?.textContent).not.toContain('senpai')
    expect(facts.textContent).toContain('끊긴 구독')

    // A module no Keeper subscribes to says nothing of Keepers.
    await act(() => container.querySelector<HTMLButtonElement>('button[data-module-id="other"]')!.click())
    await vi.waitFor(() => expect(container.querySelector('button[data-module-id="other"]')?.getAttribute('aria-pressed')).toBe('true'))
    const otherFacts = container.querySelector('[data-testid="addon-module-facts"]')!
    expect(otherFacts.querySelector('[data-subscriber]')).toBeNull()
    expect(otherFacts.querySelector('[data-effect="keeper_reads"]')).toBeNull()
    expect(otherFacts.textContent).not.toContain('끊긴 구독')

    // A read that fails is said, and is not drawn as "no Keeper subscribes".
    answer.failing = true
    await act(() => container.querySelector<HTMLButtonElement>('.refresh-btn[data-label="새로고침"]')!.click())
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-subscriptions-unread"]')?.textContent).toContain('subscription configuration is unreadable'))
    expect(container.querySelector('[data-testid="addon-rack-keepers"]')).toBeNull()
  })

  it('adds and removes a Keeper subscription by saving the whole configuration against the revision it read', async () => {
    const wire = (keeper: string, output: string, wake = false) => ({ keeper_name: keeper, run_id: 'study', installation_id: 'documents', output_id: output, wake })
    // Like the real server: a save that names another revision than the configuration has is refused.
    const server = {
      subscriptions: [wire('sensei', 'changes')], revision: 1,
      /** A save, or a read, waits for this before it is answered. */
      hold: null as Promise<void> | null,
      holdRead: null as Promise<void> | null,
      /** The module's declaration file. It names the run the list states until a test writes another. */
      declaration: { text: 'id = "documents"\nrun_id = "study"\n', revision: 'src' },
    }
    const revision = () => String(server.revision).padStart(64, '0')
    const saves: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/subscriptions') {
        const body = JSON.parse(String(init?.body)) as { operation: string; expected_source_revision?: string; subscriptions?: ReturnType<typeof wire>[] }
        if (body.operation === 'save') {
          saves.push(body)
          if (server.hold !== null) await server.hold
          if (body.expected_source_revision !== revision()) return jsonResponse({ error: 'subscription configuration revision conflict' }, 400)
          server.subscriptions = body.subscriptions ?? []
          server.revision += 1
        } else if (server.holdRead !== null) {
          await server.holdRead
        }
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: revision(), subscriptions: server.subscriptions, reader_states: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/declaration')) return jsonResponse({
        file_name: 'documents.toml', source_path: '/cfg/lane-addons/documents.toml', source_text: server.declaration.text,
        source_revision: server.declaration.revision, desired_revision: null, validation: { valid: true, messages: [] },
        enabled: true, run_id: /^run_id = "([^"]+)"$/m.exec(server.declaration.text)?.[1] ?? null, binding: null,
      })
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [{ id: 'documents', source_path: '/cfg/lane-addons/documents.toml', enabled: true, instance_id: 'w-documents', source_revision: 'src', desired_revision: 'rev-documents', application: { kind: 'applied', instance_id: 'w-documents' } }],
        },
        instances: [{
          instance_id: 'w-documents', addon_id: 'documents', title: 'documents', revision: 'r1', incarnation: 'i1', run_id: 'study', runtime_presence: 'live',
          phase: { kind: 'attached' }, observation_seq: 3, rows_count: 0, action_schema: null,
          configuration: { id: 'documents', source_path: '/cfg/lane-addons/documents.toml', revision: 'rev-documents' },
          binding: { sources: [] }, visibility: { kind: 'shared' },
          package: { outputs: { changes: {}, summary: {} }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
        }],
        rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const facts = () => container.querySelector('[data-testid="addon-module-facts"]')!
    const subscribers = () => Array.from(facts().querySelectorAll('[data-subscriber]')).map((line) => line.getAttribute('data-subscriber'))
    await vi.waitFor(() => expect(subscribers()).toEqual(['sensei']))
    const subscribe = async (output: string, keeper: string) => {
      const form = facts().querySelector<HTMLFormElement>(`form[data-subscribe-output="${output}"]`)!
      const input = form.querySelector('input')!
      input.value = keeper
      await act(() => { input.dispatchEvent(new Event('input', { bubbles: true })) })
      await act(() => { form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })) })
    }
    const unsubscribe = async (keeper: string) => {
      const selector = `[data-subscriber="${keeper}"] button[aria-label*="삭제"]`
      await vi.waitFor(() => expect(facts().querySelector<HTMLButtonElement>(selector)?.disabled).toBe(false))
      await act(() => facts().querySelector<HTMLButtonElement>(selector)!.click())
    }

    await subscribe('summary', '  deshi ')
    await vi.waitFor(() => expect(saves).toEqual([
      { operation: 'save', expected_source_revision: String(1).padStart(64, '0'), subscriptions: [wire('sensei', 'changes'), wire('deshi', 'summary')] },
    ]))
    await vi.waitFor(() => expect(subscribers()).toEqual(['sensei', 'deshi']))

    // The same subscription again is not sent: the server would refuse a duplicate.
    await subscribe('summary', 'deshi')
    await vi.waitFor(() => expect(container.textContent).toContain('이미'))
    expect(saves).toHaveLength(1)

    // Another writer adds a subscription. A removal that names the revision this page read is refused, the page says
    // so and reads the configuration again.
    server.subscriptions = [...server.subscriptions, wire('kohai', 'changes')]
    server.revision += 1
    await unsubscribe('sensei')
    await vi.waitFor(() => expect(container.textContent).toContain('subscription configuration revision conflict'))
    await vi.waitFor(() => expect(subscribers()).toEqual(['sensei', 'kohai', 'deshi']))
    expect(server.subscriptions).toHaveLength(3)
    // From what it read again, the removal goes through and leaves the other writer's subscription.
    await unsubscribe('sensei')
    await vi.waitFor(() => expect(saves.at(-1)).toEqual(
      { operation: 'save', expected_source_revision: String(3).padStart(64, '0'), subscriptions: [wire('deshi', 'summary'), wire('kohai', 'changes')] },
    ))
    await vi.waitFor(() => expect(subscribers()).toEqual(['kohai', 'deshi']))

    // A change made right after another goes by the configuration read after the first: the controls stay held
    // until then, so it names the new revision and is not refused.
    const sent = saves.length
    const addButton = () => facts().querySelector<HTMLButtonElement>('form[data-subscribe-output="changes"] button')!
    const nameField = () => facts().querySelector<HTMLInputElement>('form[data-subscribe-output="changes"] input')!
    let readAgain = () => {}
    server.holdRead = new Promise<void>((resolve) => { readAgain = resolve })
    await subscribe('changes', 'senpai')
    await vi.waitFor(() => expect(saves).toHaveLength(sent + 1))
    // The save is answered and the read after it is still out: the page shows the old revision, and holds.
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(nameField().disabled).toBe(true)
    server.holdRead = null
    readAgain()
    await vi.waitFor(() => expect(nameField().disabled).toBe(false))
    const readRevision = revision()
    await subscribe('summary', 'senpai')
    await vi.waitFor(() => expect(saves).toHaveLength(sent + 2))
    expect(saves.at(-1)).toMatchObject({ expected_source_revision: readRevision })
    await vi.waitFor(() => expect(subscribers()).toEqual(['kohai', 'senpai', 'deshi', 'senpai']))
    expect(container.textContent).not.toContain('revision conflict')

    // A save that is answered after the session changed releases the controls for the new session.
    let answer = () => {}
    server.hold = new Promise<void>((resolve) => { answer = resolve })
    await subscribe('changes', 'late')
    await vi.waitFor(() => expect(saves).toHaveLength(sent + 3))
    await act(() => { bumpSessionEpoch() })
    // The new session's controls are its own: the save of the session before, still unanswered, does not hold them.
    await vi.waitFor(() => expect(container.querySelector('form[data-subscribe-output="changes"]')).not.toBeNull())
    await vi.waitFor(() => expect(addButton().closest('form')!.querySelector('input')!.disabled).toBe(false))
    server.hold = null
    answer()
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(addButton().closest('form')!.querySelector('input')!.disabled).toBe(false)

    // A subscription left in another run is made to name the run the module is in.
    server.subscriptions = [...server.subscriptions, { ...wire('ronin', 'changes'), run_id: 'old-run' }]
    server.revision += 1
    await act(() => container.querySelector<HTMLButtonElement>('.refresh-btn[data-label="새로고침"]')!.click())
    await vi.waitFor(() => expect(facts().querySelector('[data-move-subscription="ronin"]')).not.toBeNull())
    await act(() => facts().querySelector<HTMLButtonElement>('[data-move-subscription="ronin"]')!.click())
    await vi.waitFor(() => expect(server.subscriptions).toContainEqual(wire('ronin', 'changes')))
    expect(server.subscriptions).not.toContainEqual({ ...wire('ronin', 'changes'), run_id: 'old-run' })
    await vi.waitFor(() => expect(subscribers()).toContain('ronin'))

    // The declaration file names a run the server has yet to apply. A subscription made now would name the run the
    // module leaves, so none is made here until the list states the new run; one that is there can still be removed.
    expect(container.querySelector('[data-testid="addon-module-pending-run"]')).toBeNull()
    server.declaration = { text: 'id = "documents"\nrun_id = "elsewhere"\n', revision: 'ahead' }
    const openDeclaration = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="addon-declaration"] button'))
      .find((entry) => entry.textContent?.trim() === '열기')!
    await act(() => openDeclaration.click())
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-module-pending-run"]')?.textContent).toContain('elsewhere'))
    expect(facts().querySelector('form[data-subscribe-output]')).toBeNull()
    expect(facts().querySelector('[data-subscriber="ronin"] button[aria-label*="삭제"]')).not.toBeNull()
  })

  it('does not ask for the subscription configuration in a session that is not an admin\'s', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const urls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      urls.push(String(input))
      return String(input) === '/api/v1/lane-addons'
        ? jsonResponse({ configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
        : jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-rack"]')).not.toBeNull())
    expect(urls).not.toContain('/api/v1/lane-addons/subscriptions')
    expect(container.querySelector('[data-testid="addon-subscriptions-unread"]')).toBeNull()
  })

  /**
   * The Add-ons tab over two stopped declarations, with a fake server that keeps the file of `quiz`. Like the real one
   * it refuses a save that names another revision than the file has, and answers `unchanged` to the text it already
   * holds. `applied` is the text the server last read: the list speaks of that, and a save does not change it.
   * The card reads the file when it is drawn, so `reads` has that read before any the switch or the editor makes.
   */
  const mountDeclarationCard = async (initialText: string, readFails = false) => {
    const quizPath = '/cfg/lane-addons/quiz.toml'
    const otherPath = '/cfg/lane-addons/other.toml'
    const otherText = 'id = "other"\n'
    const revisionOf = (text: string) => {
      let sum = 0
      for (const char of text) sum = (sum * 31 + char.charCodeAt(0)) >>> 0
      return sum.toString(16).padStart(8, '0').repeat(8)
    }
    const documentOf = (path: string, text: string) => {
      const enabledMatch = /^(?:enabled|"enabled") = (true|false)$/m.exec(text)
      const runMatch = /^(?:run_id|"run_id") = "([^"]+)"$/m.exec(text)
      return {
        file_name: path.slice(path.lastIndexOf('/') + 1), source_path: path, source_text: text, source_revision: revisionOf(text),
        desired_revision: 'rev', validation: { valid: true, messages: [] },
        enabled: enabledMatch === null ? true : enabledMatch[1] === 'true',
        run_id: runMatch === null ? null : runMatch[1],
        binding: null,
      }
    }
    const server = {
      text: initialText,
      applied: initialText,
      /** A save waits for this before it is answered. */
      hold: null as Promise<void> | null,
      /** The list answers 500 while this is set. */
      listFails: false,
      /** Reading a declaration file answers 500 while this is set. */
      readFails,
      /** How many reads of a declaration file had come in when the last save came in. */
      readsAtSave: 0,
      apply() { this.applied = this.text },
    }
    const listed = (id: string, path: string, text: string) => ({
      id, source_path: path, enabled: !text.includes('enabled = false'), source_revision: revisionOf(text),
      instance_id: null, desired_revision: `rev-${id}`, application: { kind: 'inactive' },
    })
    const reads: string[] = []
    const saves: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration/edit') {
        const body = JSON.parse(String(init?.body)) as { source_text: string; change: { kind: string; enabled?: boolean; run_id?: string } }
        if (body.change.kind === 'set_enabled') {
          if (/^"enabled" =/m.test(body.source_text)) {
            return jsonResponse({ error: 'enabled is written in a form the line editor does not change', code: 'uneditable_form' }, 422)
          }
          const flag = String(body.change.enabled === true)
          const next = /^enabled = (true|false)$/m.test(body.source_text)
            ? body.source_text.replace(/^enabled = (true|false)$/m, `enabled = ${flag}`)
            : body.change.enabled === true ? body.source_text : `enabled = false\n${body.source_text}`
          return jsonResponse({ source_text: next })
        }
        if (body.change.kind === 'set_run_id') {
          if (typeof body.change.run_id !== 'string' || body.change.run_id.trim() === '') {
            return jsonResponse({ error: 'run_id requires a non-blank string', code: 'invalid_request' }, 400)
          }
          if (!/^run_id = "[^"]+"$/m.test(body.source_text)) {
            return jsonResponse({ error: 'run_id is written in a form the line editor does not change', code: 'uneditable_form' }, 422)
          }
          return jsonResponse({ source_text: body.source_text.replace(/^run_id = "[^"]+"$/m, `run_id = ${JSON.stringify(body.change.run_id)}`) })
        }
        return jsonResponse({ error: 'unsupported edit', code: 'invalid_request' }, 400)
      }
      if (url.startsWith('/api/v1/lane-addons/declaration')) {
        if (init?.method !== 'POST') {
          reads.push(url)
          if (server.readFails) return jsonResponse({ error: 'declaration file is unreadable' }, 500)
          return jsonResponse(url.includes('other.toml') ? documentOf(otherPath, otherText) : documentOf(quizPath, server.text))
        }
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        saves.push(body)
        server.readsAtSave = reads.length
        if (server.hold !== null) await server.hold
        if (body.expected_source_revision !== revisionOf(server.text)) {
          return jsonResponse({ error: 'declaration source changed; read the current document before saving', code: 'revision_conflict', current: documentOf(quizPath, server.text) }, 409)
        }
        const state = body.source_text === server.text ? 'unchanged' : 'saved'
        server.text = String(body.source_text)
        return jsonResponse({ document: documentOf(quizPath, server.text), write: { state, durability: 'durable', detail: null }, application: 'pending_reconciliation' })
      }
      if (url === '/api/v1/lane-addons' && server.listFails) return jsonResponse({ error: 'unavailable' }, 500)
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [listed('quiz', quizPath, server.applied), listed('other', otherPath, otherText)],
        },
        instances: [], rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-declaration"]')).not.toBeNull())
    // The card is drawn anew for each module, so it is looked up each time.
    const card = () => container.querySelector('[data-testid="addon-declaration"]')!
    const button = (label: string) => Array.from(card().querySelectorAll('button')).find((entry) => entry.textContent?.trim() === label)!
    const power = () => card().querySelector<HTMLButtonElement>('[data-testid="addon-declaration-power"]')!
    /** Presses the switch once it is free, and waits for the save it sends. */
    const pressPower = async () => {
      const sent = saves.length
      await vi.waitFor(() => expect(power().disabled).toBe(false))
      await act(() => power().click())
      await vi.waitFor(() => expect(saves).toHaveLength(sent + 1))
    }
    const awaitsServer = () => card().querySelector('[data-testid="addon-declaration-awaits-server"]') !== null
    // The rack's own refresh comes first in the page; its label changes while it reads, its data-label does not.
    const refreshList = async () => {
      await act(() => container.querySelector<HTMLButtonElement>('.refresh-btn[data-label="새로고침"]')!.click())
    }
    const pick = async (moduleId: string) => {
      await act(() => container.querySelector<HTMLButtonElement>(`button[data-module-id="${moduleId}"]`)!.click())
      await vi.waitFor(() => expect(container.querySelector(`button[data-module-id="${moduleId}"]`)?.getAttribute('aria-pressed')).toBe('true'))
    }
    return { card, button, power, pressPower, awaitsServer, refreshList, pick, server, reads, saves, revisionOf }
  }
  const declarationOn = 'id = "quiz"\nenabled = true\nrun_id = "quiz"\n'
  const declarationOff = 'id = "quiz"\nenabled = false\nrun_id = "quiz"\n'

  it('switches a declaration by its file while the list still shows what the server applied', async () => {
    const { card, power, pressPower, awaitsServer, refreshList, server, reads, saves, revisionOf } = await mountDeclarationCard(declarationOn)
    expect(power().textContent?.trim()).toBe('끄기')
    // The switch works with the editor closed: it reads the file and saves that text with the key changed.
    await pressPower()
    expect(saves[0]).toEqual({ mode: 'save', file_name: 'quiz.toml', source_text: declarationOff, expected_source_revision: revisionOf(declarationOn) })
    // Every read is of this module's file. The read the card makes when it is drawn and the one the switch makes
    // may go out as one request, so they are not counted.
    expect(new Set(reads)).toEqual(new Set([`/api/v1/lane-addons/declaration?source_path=${encodeURIComponent('/cfg/lane-addons/quiz.toml')}`]))
    expect(card().querySelector('textarea')).toBeNull()
    // The list still says enabled. The switch offers the way back and says the server has yet to apply the file.
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('켜기'))
    expect(awaitsServer()).toBe(true)
    // The answer of the save is the file: nothing reads it again after the save went out.
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(reads).toHaveLength(server.readsAtSave)
    await pressPower()
    expect(saves[1]).toEqual({ mode: 'save', file_name: 'quiz.toml', source_text: declarationOn, expected_source_revision: revisionOf(declarationOff) })
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('끄기'))
    expect(awaitsServer()).toBe(false)

    // Off again, and the server reads the file: the list speaks for it from then on.
    await pressPower()
    await vi.waitFor(() => expect(awaitsServer()).toBe(true))
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(awaitsServer()).toBe(false))
    expect(power().textContent?.trim()).toBe('켜기')
    // Someone else turns it on and the server reads that too: the card reads the file again and goes by it.
    server.text = declarationOn
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('끄기'))
    expect(awaitsServer()).toBe(false)
    // The switch reads the file again, so it names the revision the file has now.
    await pressPower()
    expect(saves.at(-1)).toEqual({ mode: 'save', file_name: 'quiz.toml', source_text: declarationOff, expected_source_revision: revisionOf(declarationOn) })
  })

  it('keeps the file\'s word when the list catches up with an earlier save only', async () => {
    const { power, pressPower, awaitsServer, refreshList, server } = await mountDeclarationCard(declarationOn)
    await pressPower()
    await vi.waitFor(() => expect(awaitsServer()).toBe(true))
    // The server reads the file that says off. Nothing reads the list again until the next save does.
    server.apply()
    await pressPower()
    // That read shows the first save applied: off. The file says on again, and the card goes by the file.
    await vi.waitFor(() => expect(awaitsServer()).toBe(true))
    expect(power().textContent?.trim()).toBe('끄기')
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(awaitsServer()).toBe(false))
    expect(power().textContent?.trim()).toBe('끄기')
  })

  it('goes by the file after another module was picked, after a list read failed, and after another writer', async () => {
    const { power, pressPower, awaitsServer, refreshList, pick, server } = await mountDeclarationCard(declarationOn)
    await pressPower()
    await vi.waitFor(() => expect(awaitsServer()).toBe(true))
    // The other module's card has its own file; coming back, this module's card reads its file again.
    await pick('other')
    expect(power().textContent?.trim()).toBe('끄기')
    expect(awaitsServer()).toBe(false)
    await pick('quiz')
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('켜기'))
    expect(awaitsServer()).toBe(true)
    // A list read that fails takes the card away; when the list is back the card reads the file again.
    server.listFails = true
    await refreshList()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-declaration"]')).toBeNull())
    server.listFails = false
    await refreshList()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-declaration"]')).not.toBeNull())
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('켜기'))
    expect(awaitsServer()).toBe(true)
    // Another writer turns it on again before the list ever showed it off, and the server reads that file:
    // the list keeps saying enabled, and it is right.
    server.text = `${declarationOn}# elsewhere\n`
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(awaitsServer()).toBe(false))
    expect(power().textContent?.trim()).toBe('끄기')
  })

  it('lets the list speak when the file cannot be read after the list moved', async () => {
    const { power, pressPower, awaitsServer, refreshList, server } = await mountDeclarationCard(declarationOn)
    await pressPower()
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(awaitsServer()).toBe(false))
    expect(power().textContent?.trim()).toBe('켜기')
    // Another writer turns it on and the server reads that, and this card's read of the file fails: what it held
    // before is no longer the file, so it says nothing of it.
    server.text = `${declarationOn}# elsewhere\n`
    server.apply()
    server.readFails = true
    await refreshList()
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('끄기'))
    expect(awaitsServer()).toBe(false)
  })

  it('shows a save that was answered after another module was picked', async () => {
    const { power, awaitsServer, pick, server, saves } = await mountDeclarationCard(declarationOn)
    let answer = () => {}
    server.hold = new Promise<void>((resolve) => { answer = resolve })
    await act(() => power().click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    await pick('other')
    server.hold = null
    answer()
    await pick('quiz')
    await vi.waitFor(() => expect(power().textContent?.trim()).toBe('켜기'))
    expect(awaitsServer()).toBe(true)
  })

  it('moves a module to another run by one line of its file, after saying what the move changes', async () => {
    const { card, pressPower, awaitsServer, refreshList, server, saves, revisionOf } = await mountDeclarationCard(declarationOn)
    const field = () => card().querySelector<HTMLInputElement>('[data-testid="addon-declaration-run"] input')!
    const moveButton = () => card().querySelector<HTMLButtonElement>('[data-testid="addon-declaration-move"]')!
    const effects = () => Array.from(card().querySelectorAll('[data-testid="addon-declaration-move-effects"] li')).map((line) => line.getAttribute('data-move'))
    const type = async (name: string) => {
      field().value = name
      await act(() => { field().dispatchEvent(new Event('input', { bubbles: true })) })
    }
    // Nothing to move to yet, and the run it is in is not a move. No worker record states the run of this module,
    // so the card knows it once it has read the file.
    expect(moveButton().disabled).toBe(true)
    await vi.waitFor(() => expect(card().querySelector('[data-testid="addon-declaration-run"] .mono')?.textContent).toBe('quiz'))
    await type('quiz')
    expect(moveButton().disabled).toBe(true)
    expect(effects()).toEqual([])
    // A name no module has is a run of its own. This module is stopped, so no worker is replaced.
    await type(' study ')
    expect(effects()).toEqual(['joins'])
    expect(moveButton().disabled).toBe(false)
    // Someone else wrote the file since the card read it. The move reads it as it is now and changes one line of that.
    const elsewhere = `${declarationOn}# a note left by another writer\n`
    server.text = elsewhere
    await act(() => moveButton().click())
    const moved = elsewhere.replace('run_id = "quiz"', 'run_id = "study"')
    await vi.waitFor(() => expect(saves).toEqual([
      { mode: 'save', file_name: 'quiz.toml', source_text: moved, expected_source_revision: revisionOf(elsewhere) },
    ]))
    // The file names the new run and the list still has the old worker record: the card says both.
    await vi.waitFor(() => expect(card().querySelector('[data-testid="addon-declaration-run"]')?.textContent).toContain('study'))
    expect(field().value).toBe('')
    // The switch still works on the moved file.
    await pressPower()
    expect(saves.at(-1)).toMatchObject({ source_text: moved.replace('enabled = true', 'enabled = false'), expected_source_revision: revisionOf(moved) })
    await vi.waitFor(() => expect(awaitsServer()).toBe(true))
    server.apply()
    await refreshList()
    await vi.waitFor(() => expect(awaitsServer()).toBe(false))
  })

  it('tells the joins of a move by the run the file names when no worker record states the run', async () => {
    // `source` has no worker; its file names run rA. `reader` runs in rB and names the output of `source`.
    const path = (id: string) => `/cfg/lane-addons/${id}.toml`
    const file = (id: string, run: string, revision: string) => ({
      file_name: `${id}.toml`, source_path: path(id), source_text: `id = "${id}"\nrun_id = "${run}"\n`,
      source_revision: revision, desired_revision: null, validation: { valid: true, messages: [] },
      enabled: id !== 'source', run_id: run, binding: { sources: [] },
    })
    let releaseReader = () => {}
    const readerHeld = new Promise<void>((resolve) => { releaseReader = resolve })
    const files = {
      /** The run the file of `reader` names. */
      readerRun: 'rB',
      /** A read of the file of `source` waits for this before it is answered. */
      sourceHeld: null as Promise<void> | null,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration')) {
        if (!url.includes('reader.toml')) {
          if (files.sourceHeld !== null) await files.sourceHeld
          return jsonResponse(file('source', 'rA', 'file'))
        }
        await readerHeld
        return jsonResponse(file('reader', files.readerRun, files.readerRun === 'rB' ? 'src' : 'ahead'))
      }
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [
            { id: 'source', source_path: path('source'), enabled: false, instance_id: null, source_revision: 'file', desired_revision: 'rev-source', application: { kind: 'inactive' } },
            { id: 'reader', source_path: path('reader'), enabled: true, instance_id: 'w-reader', source_revision: 'src', desired_revision: 'rev-reader', application: { kind: 'applied', instance_id: 'w-reader' } },
          ],
        },
        instances: [{
          instance_id: 'w-reader', addon_id: 'reader', title: 'reader', revision: 'r1', incarnation: 'i1', run_id: 'rB', runtime_presence: 'live',
          phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
          configuration: { id: 'reader', source_path: path('reader'), revision: 'rev-reader' },
          binding: { sources: [{ source_id: 'source-screen', kind: 'lane_output', installation_id: 'source', output_id: 'screen', selection: 'latest_completed' }] },
          visibility: { kind: 'shared' },
          package: { outputs: { digest: {} }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
        }],
        rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('button[data-module-id="source"]')).not.toBeNull())
    await act(() => container.querySelector<HTMLButtonElement>('button[data-module-id="source"]')!.click())
    const run = () => container.querySelector('[data-testid="addon-declaration-run"]')!
    await vi.waitFor(() => expect(run().querySelector('.mono')?.textContent).toBe('rA'))
    // The module's own card says which run the file names, where no worker record states one.
    expect(container.querySelector('[data-testid="addon-module-pending-run"]')?.textContent).toContain('rA')
    const effects = async (target: string) => {
      const field = run().querySelector('input')!
      field.value = target
      await act(() => { field.dispatchEvent(new Event('input', { bubbles: true })) })
      return Array.from(container.querySelectorAll('[data-testid="addon-declaration-move-effects"] li')).map((line) => line.getAttribute('data-move'))
    }
    // To the run of the reader: the join is made. Anywhere else: the reader was not joined, so nothing is lost.
    expect(await effects('rB')).toEqual(['joins', 'readers_gained'])
    expect(await effects('rC')).toEqual(['joins'])

    // What one module's file names is not said of another: `reader`, whose file has yet to be read, has no such line,
    // and none once its file is read and names the run its worker is in.
    await act(() => container.querySelector<HTMLButtonElement>('button[data-module-id="reader"]')!.click())
    await vi.waitFor(() => expect(container.querySelector('button[data-module-id="reader"]')?.getAttribute('aria-pressed')).toBe('true'))
    expect(container.querySelector('[data-testid="addon-module-pending-run"]')).toBeNull()
    await act(async () => { releaseReader() })
    await vi.waitFor(() => expect(run().querySelector('.mono')?.textContent).toBe('rB'))
    expect(container.querySelector('[data-testid="addon-module-pending-run"]')).toBeNull()

    // A card that is gone is still answered, and what it read is of its own file: the read `source` asked for comes
    // back while `reader` is shown, and what `reader`'s file names stays said.
    const pick = async (id: string) => {
      await act(() => container.querySelector<HTMLButtonElement>(`button[data-module-id="${id}"]`)!.click())
      await vi.waitFor(() => expect(container.querySelector(`button[data-module-id="${id}"]`)?.getAttribute('aria-pressed')).toBe('true'))
    }
    await pick('source')
    await vi.waitFor(() => expect(run().querySelector('.mono')?.textContent).toBe('rA'))
    let releaseSource = () => {}
    files.sourceHeld = new Promise<void>((resolve) => { releaseSource = resolve })
    const open = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="addon-declaration"] button')).find((entry) => entry.textContent?.trim() === '열기')!
    await act(() => open.click())
    files.readerRun = 'rZ'
    await pick('reader')
    const pending = () => container.querySelector('[data-testid="addon-module-pending-run"]')?.textContent ?? ''
    await vi.waitFor(() => expect(pending()).toContain('rZ'))
    await act(async () => { releaseSource() })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(pending()).toContain('rZ')
  })

  it('keeps the name typed when the server refuses the move', async () => {
    const { card, server, saves } = await mountDeclarationCard(declarationOn)
    const field = () => card().querySelector<HTMLInputElement>('[data-testid="addon-declaration-run"] input')!
    field().value = 'study'
    await act(() => { field().dispatchEvent(new Event('input', { bubbles: true })) })
    // The file changes between the read the move makes and its save: the server refuses the save.
    let release = () => {}
    server.hold = new Promise<void>((resolve) => { release = resolve })
    await act(() => card().querySelector<HTMLButtonElement>('[data-testid="addon-declaration-move"]')!.click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    server.text = `${declarationOn}# written meanwhile\n`
    await act(async () => { release() })
    await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('선언 저장 실패'))
    expect(field().value).toBe('study')
    expect(card().querySelector('[data-testid="addon-declaration-run"]')?.textContent).toContain('quiz')
  })

  it('opens the editor instead of moving a declaration whose run_id it cannot read with certainty', async () => {
    const quoted = 'id = "quiz"\n"run_id" = "quiz"\nenabled = true\n'
    const { card, saves } = await mountDeclarationCard(quoted)
    const field = card().querySelector<HTMLInputElement>('[data-testid="addon-declaration-run"] input')!
    field.value = 'study'
    await act(() => { field.dispatchEvent(new Event('input', { bubbles: true })) })
    await act(() => card().querySelector<HTMLButtonElement>('[data-testid="addon-declaration-move"]')!.click())
    await vi.waitFor(() => expect(card().querySelector('textarea')?.value).toBe(quoted))
    expect(card().querySelector('[role="alert"]')?.textContent).toContain('run_id')
    expect(saves).toEqual([])
  })

  it('saves an edited declaration against the revision it was read at and keeps the draft when the server refuses', async () => {
    const { card, button, power, server, saves, revisionOf } = await mountDeclarationCard(declarationOn)
    await act(() => button('열기').click())
    const editor = await vi.waitFor(() => {
      const found = card().querySelector('textarea')
      expect(found?.value).toBe(declarationOn)
      return found!
    })
    // Nothing to save, and the switch is free, until the text differs from the file.
    expect(button('저장').disabled).toBe(true)
    expect(power().disabled).toBe(false)
    const edited = `${declarationOn}# edited\n`
    editor.value = edited
    await act(() => { editor.dispatchEvent(new Event('input', { bubbles: true })) })
    expect(power().disabled).toBe(true)
    await act(() => button('저장').click())
    await vi.waitFor(() => expect(saves).toEqual([
      { mode: 'save', file_name: 'quiz.toml', source_text: edited, expected_source_revision: revisionOf(declarationOn) },
    ]))
    // The save is over when the switch is free again.
    await vi.waitFor(() => expect(power().disabled).toBe(false))
    expect(button('저장').disabled).toBe(true)

    // Another writer changes the file after this card read it: the save is refused and the draft stays as typed.
    const mine = `${edited}# mine\n`
    editor.value = mine
    await act(() => { editor.dispatchEvent(new Event('input', { bubbles: true })) })
    server.text = `${edited}# elsewhere\n`
    await act(() => button('저장').click())
    await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('declaration source changed'))
    expect(card().querySelector('textarea')!.value).toBe(mine)
    expect(server.text).toBe(`${edited}# elsewhere\n`)
    // Reading again is the reader's own step, and it replaces the draft.
    await act(() => button('다시 읽기').click())
    await vi.waitFor(() => expect(card().querySelector('textarea')!.value).toBe(`${edited}# elsewhere\n`))
  })

  it('leaves the list to speak when the file cannot be read as the card is drawn, and says so when asked to read', async () => {
    const { card, button, power, reads } = await mountDeclarationCard(declarationOn, true)
    await vi.waitFor(() => expect(reads).toHaveLength(1))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(card().querySelector('[role="alert"]')).toBeNull()
    expect(power().textContent?.trim()).toBe('끄기')
    await act(() => button('열기').click())
    await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('declaration file is unreadable'))
    expect(card().querySelector('textarea')).toBeNull()
  })

  it('opens the editor instead of switching a declaration whose enabled it cannot read with certainty', async () => {
    const quoted = 'id = "quiz"\n"enabled" = true\n'
    const { card, power, saves } = await mountDeclarationCard(quoted)
    await act(() => power().click())
    await vi.waitFor(() => expect(card().querySelector('textarea')?.value).toBe(quoted))
    expect(card().querySelector('[role="alert"]')?.textContent).toContain('enabled')
    expect(saves).toEqual([])
  })

  /**
   * The Add-ons tab over `consumer` and `producer` in one run, with a fake server that keeps the file of `consumer`
   * as a list of sources. Like the real one, the edit route answers the text it is given with one entry changed and
   * writes nothing, and the save refuses another revision than the file has. `producer` runs and has the port `runs`.
   * `workerSources` is the binding the worker of `consumer` runs with; undefined when it has no worker.
   */
  const mountInputs = async (fileSources: readonly Record<string, unknown>[] | null, workerSources?: readonly Record<string, unknown>[]) => {
    type Source = Record<string, unknown>
    const path = (id: string) => `/cfg/lane-addons/${id}.toml`
    const head = 'id = "consumer"\nrun_id = "world"\nmanifest_path = "p/lane.toml"\n\n[binding]\n'
    const textOf = (sources: readonly Source[]) => sources.length === 0
      ? `${head}sources = []\n`
      : `${head}\n${sources.map((source) => `[[binding.sources]]\n${Object.entries(source).map(([key, value]) => `${key} = ${JSON.stringify(value)}`).join('\n')}\n`).join('\n')}`
    const revisionOf = (text: string) => {
      let sum = 0
      for (const char of text) sum = (sum * 31 + char.charCodeAt(0)) >>> 0
      return sum.toString(16).padStart(8, '0').repeat(8)
    }
    // A file the loader refuses is a text with no reading of its sources.
    const unreadable = 'id = "consumer"\nbinding.sources = []\n'
    const known = new Map<string, readonly Source[]>()
    const remember = (sources: readonly Source[]) => { const text = textOf(sources); known.set(text, sources); return text }
    const server = {
      text: fileSources === null ? unreadable : remember(fileSources),
      /** What the edit route answers instead of an edited text. */
      editRefusal: null as { readonly status: number; readonly body: Record<string, unknown> } | null,
      /** The run the loader reads from the file. */
      runId: 'world',
      /** Runs once the edit route has its answer: another writer between the edit and the save. */
      afterEdit: null as (() => void) | null,
      /** The edit route waits for this before it answers. */
      editHold: null as Promise<void> | null,
    }
    const documentOf = (text: string) => {
      const sources = known.get(text)
      return {
        file_name: 'consumer.toml', source_path: path('consumer'), source_text: text, source_revision: revisionOf(text),
        desired_revision: sources === undefined ? null : 'rev-consumer', validation: { valid: sources !== undefined, messages: [] },
        enabled: sources === undefined ? null : true, run_id: sources === undefined ? null : server.runId, binding: sources === undefined ? null : { sources },
      }
    }
    const workerOf = (id: string, sources: readonly Source[], outputs: Record<string, unknown>) => ({
      instance_id: `i-${id}`, addon_id: id, title: id, revision: 'pkg-rev', incarnation: `i-${id}`, run_id: 'world',
      runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
      configuration: { id, source_path: path(id), revision: `rev-${id}` }, binding: { sources }, visibility: { kind: 'shared' },
      package: { outputs, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
    })
    const listed = (id: string, instanceId: string | null) => ({
      id, source_path: path(id), enabled: true, source_revision: id === 'consumer' ? revisionOf(server.text) : `src-${id}`,
      instance_id: instanceId, desired_revision: `rev-${id}`,
      application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId },
    })
    const reads: string[] = []
    const edits: Record<string, unknown>[] = []
    const saves: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration/edit') {
        const body = JSON.parse(String(init?.body)) as { source_text: string; change: { kind: string; source_id: string; fields?: Source } }
        edits.push(body)
        if (server.editHold !== null) await server.editHold
        if (server.editRefusal !== null) return jsonResponse(server.editRefusal.body, server.editRefusal.status)
        const before = known.get(body.source_text) ?? []
        const holds = before.some((source) => source.source_id === body.change.source_id)
        if (body.change.kind === 'add_source' && holds) return jsonResponse({ error: 'the id is taken', code: 'source_exists' }, 409)
        if (body.change.kind !== 'add_source' && !holds) return jsonResponse({ error: 'no entry has the id', code: 'no_such_source' }, 404)
        const entry = { source_id: body.change.source_id, ...body.change.fields }
        const after = body.change.kind === 'add_source' ? [...before, entry]
          : body.change.kind === 'replace_source' ? before.map((source) => (source.source_id === body.change.source_id ? entry : source))
          : before.filter((source) => source.source_id !== body.change.source_id)
        const answer = jsonResponse({ source_text: remember(after) })
        server.afterEdit?.()
        return answer
      }
      if (url.startsWith('/api/v1/lane-addons/declaration')) {
        if (init?.method !== 'POST') {
          reads.push(url)
          return jsonResponse(documentOf(server.text))
        }
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        saves.push(body)
        if (body.expected_source_revision !== revisionOf(server.text)) {
          return jsonResponse({ error: 'declaration source changed; read the current document before saving', code: 'revision_conflict', current: documentOf(server.text) }, 409)
        }
        server.text = String(body.source_text)
        return jsonResponse({ document: documentOf(server.text), write: { state: 'saved', durability: 'durable', detail: null }, application: 'pending_reconciliation' })
      }
      if (url === '/api/v1/lane-addons') return jsonResponse({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [listed('consumer', workerSources === undefined ? null : 'i-consumer'), listed('producer', 'i-producer')],
        },
        instances: [
          workerOf('producer', [], { runs: { lanes: ['runs'] } }),
          ...(workerSources === undefined ? [] : [workerOf('consumer', workerSources, {})]),
        ],
        rows: [], coverage: [],
      })
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('button[data-module-id="consumer"]')).not.toBeNull())
    await act(() => container.querySelector<HTMLButtonElement>('button[data-module-id="consumer"]')!.click())
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-declaration"] [data-testid^="addon-inputs"]')).not.toBeNull())
    const card = () => container.querySelector('[data-testid="addon-declaration"]')!
    const rows = () => Array.from(card().querySelectorAll('[data-testid="addon-inputs"] li')).map((row) => `${row.getAttribute('data-source-id')}:${row.getAttribute('data-standing')}`)
    const joinButton = () => card().querySelector<HTMLButtonElement>('[data-testid="addon-input-join"]')!
    const choose = async (label: string) => {
      const select = card().querySelector<HTMLSelectElement>('select[aria-label="이을 출력"]')!
      const option = Array.from(select.options).find((entry) => entry.textContent === label)!
      select.value = option.value
      await act(() => { select.dispatchEvent(new Event('change', { bubbles: true })) })
    }
    const typeId = async (sourceId: string) => {
      const field = card().querySelector<HTMLInputElement>('input[aria-label="입력 id"]')!
      field.value = sourceId
      await act(() => { field.dispatchEvent(new Event('input', { bubbles: true })) })
    }
    const laneOutput = (sourceId: string, outputId?: string): Source => ({
      source_id: sourceId, kind: 'lane_output', installation_id: 'producer', ...(outputId === undefined ? {} : { output_id: outputId }), selection: 'latest_completed',
    })
    /** Another writer's file: the list is not told, so the card still shows what it read. */
    const writeElsewhere = (sources: readonly Source[]) => { server.text = remember(sources) }
    const removes = () => Array.from(card().querySelectorAll<HTMLButtonElement>('[data-testid="addon-input-remove"]'))
    const idField = () => card().querySelector<HTMLInputElement>('input[aria-label="입력 id"]')!
    const alert = () => card().querySelector('[role="alert"]')?.textContent ?? ''
    return { server, card, rows, joinButton, choose, typeId, textOf, revisionOf, laneOutput, reads, edits, saves, writeElsewhere, removes, idField, alert }
  }

  it('joins a module to another module\'s output: the file is read, the server changes one entry, and the text is saved', async () => {
    const { card, rows, joinButton, choose, textOf, revisionOf, laneOutput, reads, edits, saves } = await mountInputs([])
    expect(rows()).toEqual([])
    const options = Array.from(card().querySelectorAll('select[aria-label="이을 출력"] option')).map((option) => option.textContent)
    expect(options).toEqual(['이을 출력 고르기', 'producer · 출력 전체', 'producer / runs'])
    // Nothing is chosen yet.
    expect(joinButton().disabled).toBe(true)
    await choose('producer / runs')
    expect(joinButton().textContent?.trim()).toBe('잇기')
    // The id is filled in as a value the admin can change, not shown as a hint.
    expect(card().querySelector<HTMLInputElement>('input[aria-label="입력 id"]')!.value).toBe('producer-runs')
    const readsBefore = reads.length
    await act(() => joinButton().click())
    const before = textOf([])
    const after = textOf([laneOutput('producer-runs', 'runs')])
    await vi.waitFor(() => expect(saves).toEqual([
      { mode: 'save', file_name: 'consumer.toml', source_text: after, expected_source_revision: revisionOf(before) },
    ]))
    // The change reads the file as it is now, and the server is given that text and the one entry.
    expect(reads.length).toBeGreaterThan(readsBefore)
    expect(edits).toEqual([{
      source_text: before,
      change: { kind: 'add_source', source_id: 'producer-runs', fields: { kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' } },
    }])
    // The file holds the input and no worker runs with it yet.
    await vi.waitFor(() => expect(rows()).toEqual(['producer-runs:file_only']))
    expect(card().querySelector('[data-testid="addon-inputs"] li')?.textContent).toContain('worker 에 아직 없음')
    // The form is empty again, so a second press does not join the same output twice.
    await vi.waitFor(() => expect(card().querySelector<HTMLInputElement>('input[aria-label="입력 id"]')!.value).toBe(''))
    expect(joinButton().disabled).toBe(true)
  })

  it('moves a wire with the id it has and takes it out, while the worker still holds the old one', async () => {
    const applied = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const { card, rows, joinButton, choose, typeId, edits, saves, removes } = await mountInputs([applied], [applied])
    expect(rows()).toEqual(['scores:applied'])
    await choose('producer · 출력 전체')
    await typeId('scores')
    // An id the file holds is a wire to move, not a new one.
    expect(joinButton().textContent?.trim()).toBe('선 옮기기')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    expect(edits[0]?.change).toEqual({
      kind: 'replace_source', source_id: 'scores', fields: { kind: 'lane_output', installation_id: 'producer', selection: 'latest_completed' },
    })
    // The same id now names two inputs: the one the file holds and the one the worker still runs with.
    await vi.waitFor(() => expect(rows()).toEqual(['scores:file_only', 'scores:worker_only']))
    // Only the file's input can be taken out: the worker's is not in the file.
    expect(removes()).toHaveLength(1)
    expect(removes()[0]?.getAttribute('aria-label')).toBe('scores 빼기')
    await vi.waitFor(() => expect(removes()[0]?.disabled).toBe(false))
    await act(() => removes()[0]!.click())
    await vi.waitFor(() => expect(saves).toHaveLength(2))
    expect(edits[1]?.change).toEqual({ kind: 'remove_source', source_id: 'scores' })
    await vi.waitFor(() => expect(rows()).toEqual(['scores:worker_only']))
    expect(removes()).toHaveLength(0)
    expect(card().querySelector('[data-testid="addon-inputs"] li')?.textContent).toContain('파일에서 빠짐')
  })

  it('changes the file as it is now, not the file the card read when it was drawn', async () => {
    const { joinButton, choose, textOf, revisionOf, laneOutput, edits, saves, writeElsewhere } = await mountInputs([])
    const screen = { source_id: 'screen', kind: 'msx_capture' }
    writeElsewhere([screen])
    await choose('producer / runs')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    // Both requests go by the text another writer left, which the card had not seen.
    expect(edits[0]?.source_text).toBe(textOf([screen]))
    expect(saves[0]).toEqual({
      mode: 'save', file_name: 'consumer.toml', source_text: textOf([screen, laneOutput('producer-runs', 'runs')]),
      expected_source_revision: revisionOf(textOf([screen])),
    })
  })

  it('does not touch an input another writer put under the id the admin was shown', async () => {
    const scores = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const { rows, joinButton, choose, typeId, edits, saves, writeElsewhere, removes, alert } = await mountInputs([scores])
    // The id now names a screen capture, so the stale lane_output removal is refused by CAS;
    // once reloaded, 빼기 is offered on the file-backed entry while wire-join overwrite stays blocked.
    writeElsewhere([{ source_id: 'scores', kind: 'msx_capture' }])
    await act(() => removes()[0]!.click())
    await vi.waitFor(() => expect(alert()).toContain('파일이 그사이 바뀌어서 입력 scores 를 고치지 않았어요'))
    expect(edits).toEqual([])
    expect(saves).toEqual([])
    // What is shown is the file as it is now.
    await vi.waitFor(() => expect(rows()).toEqual(['scores:file_only']))
    expect(removes()).toHaveLength(1)
    await choose('producer / runs')
    await typeId('scores')
    expect(joinButton().disabled).toBe(true)
  })

  it('does not join an output of the run the file has left', async () => {
    const { server, joinButton, choose, edits, saves, alert } = await mountInputs([])
    await choose('producer / runs')
    // Another writer moved the module to a run of its own; the output on offer is of the run it left.
    server.runId = 'elsewhere'
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(alert()).toContain('파일이 그사이 바뀌어서'))
    expect(edits).toEqual([])
    expect(saves).toEqual([])
  })

  it('sends a refused save once, says so, and shows the file as another writer left it', async () => {
    const { server, rows, joinButton, choose, edits, saves, writeElsewhere, alert } = await mountInputs([])
    server.afterEdit = () => {
      server.afterEdit = null
      writeElsewhere([{ source_id: 'screen', kind: 'msx_capture' }])
    }
    await choose('producer / runs')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(alert()).toContain('파일이 그사이 바뀌어서 저장하지 않았어요'))
    expect(edits).toHaveLength(1)
    expect(saves).toHaveLength(1)
    await vi.waitFor(() => expect(rows()).toEqual(['screen:file_only']))
    // Nothing is sent again on its own.
    expect(saves).toHaveLength(1)
  })

  it('joins a new wire under an id only the worker still holds', async () => {
    const old = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const { rows, joinButton, choose, typeId, edits, saves } = await mountInputs([], [old])
    expect(rows()).toEqual(['scores:worker_only'])
    await choose('producer · 출력 전체')
    await typeId('scores')
    // The file holds no such id, so there is nothing in it to move.
    expect(joinButton().textContent?.trim()).toBe('잇기')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    expect((edits[0]?.change as { kind: string }).kind).toBe('add_source')
  })

  it('keeps an id the admin typed when an output is chosen after it, and moves that wire', async () => {
    const scores = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const { joinButton, choose, typeId, idField, edits, saves } = await mountInputs([scores])
    await typeId('scores')
    await choose('producer · 출력 전체')
    // Choosing an output fills in an id only where none was typed.
    expect(idField().value).toBe('scores')
    expect(joinButton().textContent?.trim()).toBe('선 옮기기')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    expect((edits[0]?.change as { kind: string }).kind).toBe('replace_source')
  })

  it('fills in an id for the chosen output, follows another choice, and steps past an id the file takes', async () => {
    const { server, joinButton, choose, typeId, idField, edits, saves, writeElsewhere, laneOutput, alert } = await mountInputs([])
    await choose('producer / runs')
    expect(idField().value).toBe('producer-runs')
    await choose('producer · 출력 전체')
    expect(idField().value).toBe('producer')
    // The field shows the id a press would send: emptied, it is empty and nothing can be sent.
    await typeId('')
    expect(idField().value).toBe('')
    expect(joinButton().disabled).toBe(true)
    expect(joinButton().title).toBe('입력 id 를 적어 주세요.')
    // Leaving the field changes nothing: a button that is off stays off until an id is typed or an output chosen.
    await act(() => { idField().dispatchEvent(new FocusEvent('focusout', { bubbles: true })) })
    expect(idField().value).toBe('')
    expect(joinButton().disabled).toBe(true)
    // Another choice fills the emptied field in again.
    await choose('producer / runs')
    expect(idField().value).toBe('producer-runs')
    expect(joinButton().disabled).toBe(false)
    // An id the admin typed stays through another choice, and through leaving the field.
    await typeId('mine')
    await choose('producer · 출력 전체')
    await act(() => { idField().dispatchEvent(new FocusEvent('focusout', { bubbles: true })) })
    expect(idField().value).toBe('mine')
    await typeId('')
    await choose('producer / runs')
    expect(idField().value).toBe('producer-runs')
    // Another writer joins under the very id the form had filled in.
    writeElsewhere([laneOutput('producer-runs')])
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(alert()).toContain('the id is taken'))
    expect(saves).toEqual([])
    // The form steps to an id the file does not have, so the next press is still a new wire.
    await vi.waitFor(() => expect(idField().value).toBe('producer-runs-2'))
    expect(joinButton().textContent?.trim()).toBe('잇기')
    expect(server.text).toContain('producer-runs')
    expect(edits).toHaveLength(1)
  })

  it('keeps what was typed when a move is refused, so the next press is still a move', async () => {
    const scores = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const { server, joinButton, choose, typeId, idField, saves, alert } = await mountInputs([scores])
    server.editRefusal = { status: 500, body: { error: 'the server could not edit the text' } }
    await choose('producer · 출력 전체')
    await typeId('scores')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(alert()).toContain('입력을 고치지 못했어요'))
    expect(saves).toEqual([])
    expect(idField().value).toBe('scores')
    expect(joinButton().textContent?.trim()).toBe('선 옮기기')
  })

  it('locks the inputs and the text while a change is out, and the inputs while the text holds an edit', async () => {
    const scores = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const whole = { source_id: 'whole', kind: 'lane_output', installation_id: 'producer', selection: 'latest_completed' }
    const { server, card, removes, saves } = await mountInputs([scores, whole])
    const open = Array.from(card().querySelectorAll('button')).find((entry) => entry.textContent?.trim() === '열기')!
    await act(() => open.click())
    await vi.waitFor(() => expect(card().querySelector('textarea[aria-label="선언 TOML"]')).not.toBeNull())
    const text = () => card().querySelector<HTMLTextAreaElement>('textarea[aria-label="선언 TOML"]')!
    let release = () => {}
    server.editHold = new Promise<void>((resolve) => { release = resolve })
    await vi.waitFor(() => expect(removes()[0]?.disabled).toBe(false))
    await act(() => removes()[0]!.click())
    // The change is out: nothing else can be asked, and the text cannot be typed into and then replaced.
    await vi.waitFor(() => expect(removes()[0]?.disabled).toBe(true))
    expect(text().readOnly).toBe(true)
    release()
    await vi.waitFor(() => expect(saves).toHaveLength(1))
    await vi.waitFor(() => expect(text().readOnly).toBe(false))
    // An edit of the text that is not saved holds the inputs until it is saved or closed.
    text().value = `${text().value}# edited by hand\n`
    await act(() => { text().dispatchEvent(new Event('input', { bubbles: true })) })
    expect(card().querySelector<HTMLSelectElement>('select[aria-label="이을 출력"]')!.disabled).toBe(true)
    // The wire that is left cannot be taken out either.
    expect(removes()).toHaveLength(1)
    expect(removes()[0]?.disabled).toBe(true)
  })

  it('opens the text when the server does not edit it line by line, and saves nothing', async () => {
    const { server, card, joinButton, choose, saves } = await mountInputs([])
    server.editRefusal = { status: 422, body: { error: 'binding is set by a key before the first table header', code: 'uneditable_form' } }
    await choose('producer / runs')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(card().querySelector('textarea[aria-label="선언 TOML"]')).not.toBeNull())
    expect(card().querySelector('[role="alert"]')?.textContent).toContain('아래 글에서 직접 고쳐 주세요')
    expect(card().querySelector('[role="alert"]')?.textContent).toContain('binding is set by a key before the first table header')
    expect(saves).toEqual([])
    // With the text open and changed, the form waits for it to be saved or closed.
    const text = card().querySelector<HTMLTextAreaElement>('textarea[aria-label="선언 TOML"]')!
    text.value = `${text.value}# edited by hand\n`
    await act(() => { text.dispatchEvent(new Event('input', { bubbles: true })) })
    expect(joinButton().disabled).toBe(true)
    expect(joinButton().title).toBe('고친 글을 먼저 저장하거나 닫아 주세요.')
  })

  it('says what the server said when the id is taken, and saves nothing', async () => {
    const { server, card, joinButton, choose, saves } = await mountInputs([])
    server.editRefusal = { status: 409, body: { error: 'binding.sources already holds an entry with source_id "producer-runs"', code: 'source_exists' } }
    await choose('producer / runs')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('already holds an entry'))
    expect(card().querySelector('textarea[aria-label="선언 TOML"]')).toBeNull()
    expect(saves).toEqual([])
  })

  it('offers no change to a file the server does not read', async () => {
    const { card } = await mountInputs(null)
    expect(card().querySelector('[data-testid="addon-inputs-unread"]')?.textContent).toContain('글을 고쳐 주세요')
    expect(card().querySelector('[data-testid="addon-input-join"]')).toBeNull()
  })

  it('offers remove on a non-wire file input while refusing to turn it into a module wire', async () => {
    const { card, rows, joinButton, choose, typeId } = await mountInputs([{ source_id: 'screen', kind: 'msx_capture' }])
    expect(rows()).toEqual(['screen:file_only'])
    expect(card().querySelector('[data-testid="addon-input-remove"]')).not.toBeNull()
    await choose('producer / runs')
    await typeId('screen')
    expect(joinButton().disabled).toBe(true)
    expect(joinButton().title).toBe('그 id 는 다른 종류의 입력이 쓰고 있어요.')
  })

  it('gives the declaration card to an admin session only', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => String(input) === '/api/v1/lane-addons'
      ? jsonResponse({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [{ id: 'quiz', source_path: '/cfg/lane-addons/quiz.toml', enabled: true, instance_id: null, desired_revision: 'rev-quiz', application: { kind: 'inactive' } }],
          },
          instances: [], rows: [], coverage: [],
        })
      : jsonResponse({})) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-module-facts"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="addon-declaration"]')).toBeNull()
  })

  it('opens the Add-on installation named by #/runtime/addons/<installation_id> instead of the first instance', async () => {
    const declaration = (id: string, instanceId: string | null, title: string, category: string) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, title, ui_category: category, application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId } })
    const instance = (instanceId: string, title: string, presence: 'live' | 'retained' = 'live') =>
      ({ instance_id: instanceId, addon_id: instanceId, title, revision: 'r1', incarnation: 'i1', run_id: 'run', runtime_presence: presence, phase: { kind: presence === 'live' ? 'attached' : 'retained' }, observation_seq: 1, rows_count: 0, action_schema: null })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [declaration('librarian', 'worker-a', 'Librarian', 'memory_judgment'), declaration('music-studio', 'worker-b', 'Music Studio', 'voice_media')],
          },
          instances: [instance('worker-a', 'Librarian'), instance('worker-b', 'Music Studio')],
          rows: [], coverage: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="addons" entityId="music-studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const opened = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="addon-address-opened"]')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    expect(opened.textContent).toContain('music-studio')
    expect(container.querySelector('[data-testid="addon-address-missing"]')).toBeNull()
    // The addressed instance, not the first one, is the selected detail.
    await vi.waitFor(() => {
      expect(container.querySelector('button[data-instance-id="worker-b"]')?.getAttribute('aria-pressed')).toBe('true')
    })
    expect(container.querySelector('button[data-instance-id="worker-a"]')?.getAttribute('aria-pressed')).toBe('false')
  })

  it('opens the past-records list when the addressed installation is retained', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [
              { id: 'live-one', source_path: '/cfg/lane-addons/live.toml', enabled: true, instance_id: 'worker-live', title: 'Live', application: { kind: 'applied', instance_id: 'worker-live' } },
              { id: 'old-one', source_path: '/cfg/lane-addons/old.toml', enabled: true, instance_id: 'worker-old', title: 'Old', application: { kind: 'applied', instance_id: 'worker-old' } },
            ],
          },
          instances: [
            // An unrelated retained record listed first: the address, not the list order, picks the record.
            { instance_id: 'worker-other', addon_id: 'other', title: 'Other', revision: 'r1', incarnation: 'i9', run_id: 'run', runtime_presence: 'retained', phase: { kind: 'retained' }, observation_seq: 1, rows_count: 0, action_schema: null },
            { instance_id: 'worker-live', addon_id: 'live-one', title: 'Live', revision: 'r1', incarnation: 'i1', run_id: 'run', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null },
            { instance_id: 'worker-old', addon_id: 'old-one', title: 'Old', revision: 'r1', incarnation: 'i0', run_id: 'run', runtime_presence: 'retained', phase: { kind: 'retained' }, observation_seq: 1, rows_count: 0, action_schema: null },
          ],
          rows: [], coverage: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RuntimeWorkspace} subroute="addons" entityId="old-one" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      const past = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('지난 기록'))
      expect(past?.getAttribute('aria-pressed')).toBe('true')
    }, { timeout: 3000 })
    await vi.waitFor(() => {
      expect(container.querySelector('button[data-instance-id="worker-old"]')?.getAttribute('aria-pressed')).toBe('true')
    })
    expect(container.querySelector('button[data-instance-id="worker-live"]')).toBeNull()
  })

  it('follows the addressed installation between the live and past lists when the cached value changes', async () => {
    const declaration = (id: string, instanceId: string | null) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, title: id, application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId } })
    const instance = (id: string, presence: 'live' | 'retained') =>
      ({ instance_id: id, addon_id: 'one', title: 'One', revision: 'r1', incarnation: 'i1', run_id: 'run', runtime_presence: presence, phase: { kind: presence }, observation_seq: 1, rows_count: 0, action_schema: null })
    let payload: unknown = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w1')] }, instances: [instance('w1', 'live')], rows: [], coverage: [] }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) return jsonResponse(payload)
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonResponse({ ok: false, error: 'not attached' }, 503)
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RuntimeWorkspace} subroute="addons" entityId="one" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const pressed = () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('지난 기록'))?.getAttribute('aria-pressed')
    await vi.waitFor(() => expect(container.querySelector('button[data-instance-id="w1"]')?.getAttribute('aria-pressed')).toBe('true'))
    expect(pressed()).toBe('false')

    // The worker's record turns retained inside the same `value`: the address follows it to the past list.
    resourceCache.invalidateKey('runtime:lane-addons')
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w1')] }, instances: [instance('w1', 'retained')], rows: [], coverage: [] }
    const refreshed = await resourceCache.fetch<{ instances: { runtime_presence: string }[] }>('runtime:lane-addons', (signal) => apiGet('/api/v1/lane-addons', { signal }), { reason: 'manual' })
    expect(refreshed.kind === 'value' ? refreshed.data?.instances?.[0]?.runtime_presence : refreshed.kind + ': ' + (refreshed.kind === 'failed' ? refreshed.error.message : '')).toBe('retained')
    await vi.waitFor(() => expect(pressed()).toBe('true'))
    expect(container.querySelector('button[data-instance-id="w1"]')?.getAttribute('aria-pressed')).toBe('true')

    // Detach: the declaration keeps `instance_id: null`; the retained record is still reachable from the address.
    resourceCache.invalidateKey('runtime:lane-addons')
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', null)] }, instances: [instance('w1', 'retained')], rows: [], coverage: [] }
    await act(async () => { await resourceCache.fetch('runtime:lane-addons', (signal) => apiGet('/api/v1/lane-addons', { signal }), { reason: 'manual' }) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-address-missing"]')).toBeNull())
    expect(container.querySelector('[data-testid="addon-address-opened"]')?.textContent).toContain('one')
    expect(pressed()).toBe('true')

    // Re-attach under a new worker: the address returns to the live list and selects the new instance.
    resourceCache.invalidateKey('runtime:lane-addons')
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w2')] }, instances: [instance('w2', 'live'), instance('w1', 'retained')], rows: [], coverage: [] }
    await act(async () => { await resourceCache.fetch('runtime:lane-addons', (signal) => apiGet('/api/v1/lane-addons', { signal }), { reason: 'manual' }) })
    await vi.waitFor(() => expect(pressed()).toBe('false'))
    expect(container.querySelector('button[data-instance-id="w2"]')?.getAttribute('aria-pressed')).toBe('true')

    // The declaration disappears: the address is reported missing, not silently redirected.
    resourceCache.invalidateKey('runtime:lane-addons')
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [instance('w2', 'live')], rows: [], coverage: [] }
    await act(async () => { await resourceCache.fetch('runtime:lane-addons', (signal) => apiGet('/api/v1/lane-addons', { signal }), { reason: 'manual' }) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-address-missing"]')).not.toBeNull())
  })

  it('shows an address-missing notice when #/runtime/addons/<id> names no declaration', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RuntimeWorkspace} subroute="addons" entityId="gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const missing = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="addon-address-missing"]')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    expect(missing.textContent).toContain('gone')
  })

  it.each(['receipt received', 'receipt lost', 'rollback failed', 'session expired'] as const)('handles the key registration result (%s) and requires a real host config revision', async outcome => {
    authSession.value = makeSignedInSession({
      accountId: 'user-1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'csrf-tok-1',
    })

    const postBodies: { url: string; body: Record<string, unknown> }[] = []
    const newAccount = { provider_account_id: 'pa-key-02', integration_id: 'openai_codex', kind: 'key' }
    let registered = false
    let authReads = 0
    let finishAuthRead!: () => void
    const authResponse = new Promise<void>(resolve => { finishAuthRead = resolve })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/auth/session') {
        authReads += 1
        await authResponse
        return jsonResponse({}, 401)
      }
      if (init?.method === 'POST') {
        postBodies.push({ url, body: JSON.parse(String(init.body)) as Record<string, unknown> })
        if (url === '/api/v1/setup/accounts/key') {
          if (outcome === 'session expired') return jsonResponse({}, 401)
          registered = true
          if (outcome === 'receipt lost') throw new TypeError('connection closed')
          if (outcome === 'rollback failed') {
            return jsonResponse({
              error: 'The account could not be removed.',
              code: 'account_not_removed',
              provider_account_id: newAccount.provider_account_id,
            }, 503)
          }
          return jsonResponse(newAccount)
        }
        if (url === '/api/v1/setup/accounts/verify') {
          return jsonResponse({
            verification: {
              schema: 'masc.runtime_verification.v1',
              runtime_id: 'pa-codex-01.gpt-5-codex',
              model: 'gpt-5-codex',
              observed_model: 'gpt-5-codex',
              status: 'verified',
              checks: { response: true, tool_called: true, tool_roundtrip: true },
              failure: null,
            },
            runtime: { runtime_id: 'pa-codex-01.gpt-5-codex', record: 'made' },
          })
        }
        return jsonResponse({ ok: true })
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-codex-01',
            integration_id: 'openai_codex',
            kind: 'login',
          }, ...(registered ? [newAccount] : [])],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({
          integrations: [{
            integration_id: 'openai_codex',
            display_name: 'OpenAI Codex',
            connect: ['login', 'key'],
            models: ['gpt-5-codex'],
            calls: 'allowed',
          }],
        })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], assignments: [] })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'no history yet' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    // Provider inventory section is default-collapsed via .ap-disclosure
    const invToggle = await vi.waitFor(() => {
      const el = container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')
      expect(el?.textContent).toContain('1개 계정')
      return el!
    }, { timeout: 3000 })
    expect(invToggle.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="provider-inventory-body"]')).toBeNull()

    invToggle.click()
    await flushUi(15)
    expect(invToggle.getAttribute('aria-expanded')).toBe('true')
    expect(container.textContent).toContain('pa-codex-01')
    expect(container.textContent).toContain('openai_codex')

    // Verify account sends exact 2-member { provider_account_id, model }
    const verifyBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.trim() === '검증',
    ) as HTMLButtonElement
    verifyBtn.click()
    await flushUi(30)

    expect(postBodies[0]).toEqual({
      url: '/api/v1/setup/accounts/verify',
      body: { provider_account_id: 'pa-codex-01', model: 'gpt-5-codex' },
    })

    // Register API key sends exact { integration_id, key } (NOT api_key!)
    const openKeyFormBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('+ API 키 등록'),
    ) as HTMLButtonElement
    openKeyFormBtn.click()
    await flushUi(15)

    const form = container.querySelector('form') as HTMLFormElement
    // A signed-in person picks the provider from the key-capable integrations;
    // there is no free-text provider id.
    expect(form.querySelector('input[type="text"]')).toBeNull()
    const providerSelect = form.querySelector('select') as HTMLSelectElement
    expect(providerSelect.value).toBe('openai_codex')
    const pwInput = form.querySelector('input[type="password"]') as HTMLInputElement
    pwInput.value = 'sk-test-1234'
    pwInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)

    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(30)

    expect(postBodies[1]).toEqual({
      url: '/api/v1/setup/accounts/key',
      body: { integration_id: 'openai_codex', key: 'sk-test-1234' },
    })

    if (outcome === 'session expired') {
      try {
        await vi.waitFor(() => {
          expect(authReads).toBe(1)
          expect(form.isConnected).toBe(false)
        })
        expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
      } finally {
        finishAuthRead()
      }
      await vi.waitFor(() => expect(authSession.peek().kind).toBe('account_changed'))
      return
    }
    await vi.waitFor(() => expect(container.textContent).toContain(newAccount.provider_account_id))
    expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
    if (outcome === 'receipt lost') {
      expect(container.textContent).toContain('개인 API 키가 등록됐는지 확인하지 못했어요.')
      expect(form.querySelector<HTMLInputElement>('input[type="password"]')?.value).toBe('')
    } else if (outcome === 'rollback failed') {
      expect(container.textContent).toContain('The account could not be removed. (계정 pa-key-02)')
    } else {
      expect(form.isConnected).toBe(false)
    }

    // Admin credential save MUST NOT fabricate source_revision: 'latest' when config/raw lacks revision
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    const adminPosts: string[] = []
    let hostInventoryRead = false
    let hostRawConfigRead = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        adminPosts.push(url)
        return jsonResponse({ ok: true })
      }
      if (url.startsWith('/api/v1/runtime/config/raw')) {
        hostRawConfigRead = true
        return jsonResponse({})
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        hostInventoryRead = true
        return jsonResponse({ integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full' }] })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], assignments: [] })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'no history' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(null, { container })
    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(hostInventoryRead).toBe(true)
      expect(hostRawConfigRead).toBe(true)
    })
    const openBtn2 = await vi.waitFor(() => {
      const btn = Array.from(container.querySelectorAll('button')).find((b) =>
        b.textContent?.includes('+ API 키 등록'),
      ) as HTMLButtonElement | undefined
      expect(btn).toBeDefined()
      return btn!
    })
    openBtn2.click()

    const form2 = await vi.waitFor(() => {
      const f = container.querySelector('form') as HTMLFormElement | null
      expect(f).not.toBeNull()
      return f!
    })
    const pw2 = form2.querySelector('input[type="password"]') as HTMLInputElement
    pw2.value = 'sk-admin-test'
    pw2.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)
    form2.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.textContent).toContain('source_revision')
    })

    expect(adminPosts).toEqual([])
  })

  it('submits Lane-Addon asks to POST /api/v1/lane-addons/ask-answer with exact {declaration_id,ask_id,answers} and enforces resolveWorkspaceUrl + sessionEpoch on openViewSseStream', async () => {
    const postCalls: { url: string; body: Record<string, unknown> }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        // The tab reads the Keeper subscriptions with a POST (`operation = inspect`); that read changes nothing.
        if (!(url === '/api/v1/lane-addons/subscriptions' && body.operation === 'inspect')) postCalls.push({ url, body })
        return jsonResponse({ recorded: true, declaration_id: 'decl-1', ask_id: 'ask-9', answer_count: 1 })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({
          asks: [{
            declaration_id: 'decl-1',
            title: 'Confirm browser workspace',
            ask_id: 'ask-9',
            asked_at: 1_700_000_000,
            context: null,
            questions: [{ id: 'q-space', prompt: '**Workspace** name?' }],
            resolution: { state: 'open' },
          }],
        })
      }
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const asksPanel = await vi.waitFor(() => {
      const panel = container.querySelector('[data-testid="lane-addon-asks-panel"]')
      expect(panel?.querySelector('input[aria-labelledby]')).toBeInstanceOf(HTMLInputElement)
      return panel!
    })
    const input = asksPanel.querySelector('input[aria-labelledby]') as HTMLInputElement
    const prompt = document.getElementById(input.getAttribute('aria-labelledby')!)
    expect(prompt?.querySelector('strong')?.textContent).toBe('Workspace')
    expect(prompt?.textContent?.trim()).toBe('Workspace name?')
    input.value = 'masc-prod'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)

    const submitBtn = Array.from(asksPanel.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('질문 응답 제출'),
    ) as HTMLButtonElement
    submitBtn.click()
    await flushUi(30)

    expect(postCalls).toEqual([{
      url: '/api/v1/lane-addons/ask-answer',
      body: {
        declaration_id: 'decl-1',
        ask_id: 'ask-9',
        answers: [{ question_id: 'q-space', response: { kind: 'wrote', text: 'masc-prod' } }],
      },
    }])

    // Verify openViewSseStream honors resolveWorkspaceUrl, sends x-masc-sse-instance-id, and drops frames after bumpSessionEpoch
    registerWorkspaceTargets([{ id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' }])
    selectWorkspace('alpha')
    setObserverSseInstanceId('inst-alpha.7')

    let fetchedSseUrl = ''
    let fetchedInstanceHeader: string | undefined
    let streamController: ReadableStreamDefaultController<Uint8Array> | null = null
    const mockSseFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      fetchedSseUrl = String(input)
      fetchedInstanceHeader = ((init?.headers ?? {}) as Record<string, string>)[OBSERVER_INSTANCE_HEADER]
      const stream = new ReadableStream<Uint8Array>({
        start(ctrl) { streamController = ctrl },
      })
      return new Response(stream, { status: 200, headers: { ...observerHeaders, [OBSERVER_INSTANCE_HEADER]: 'inst-alpha.7' } })
    }) as typeof fetch

    const received: unknown[] = []
    const ac = new AbortController()
    openViewSseStream('/api/v1/models/metrics/stream?window=1440&bucket_min=60', ac.signal, (f) => received.push(f), undefined, mockSseFetch)
    await flushUi(20)
    expect(fetchedSseUrl).toBe('/ws/alpha/api/v1/models/metrics/stream?window=1440&bucket_min=60')
    expect(fetchedInstanceHeader).toBe('inst-alpha.7')

    // Bump epoch BEFORE chunk arrives -> frame MUST be dropped!
    bumpSessionEpoch()
    streamController!.enqueue(new TextEncoder().encode('event: metrics\ndata: {"stale":true}\n\n'))
    await flushUi(20)
    expect(received).toHaveLength(0)
    ac.abort()
  })

  it('attaches a previewed package with the binding written in its input, starting again from no sources for each preview, and sends nothing for text that is not a JSON object (#56654)', async () => {
    const attachBodies: Record<string, unknown>[] = []
    let addonsReads = 0
    const manifestPath = '/w/.masc/packages/workspace-curator-0.1.7/lane.toml'
    const otherManifestPath = '/w/.masc/packages/alternate-curator/lane.toml'
    let delayedAttachment: Promise<Response> | null = null
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/lane-addons/attach') {
        attachBodies.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return delayedAttachment ?? jsonResponse({ instance_id: 'i-new' })
      }
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonResponse({
          directory: '/w/.masc/packages',
          parent: null,
          entries: [
            { kind: 'package', manifest_path: manifestPath, id: 'workspace-curator', title: 'Workspace curator', revision: '0.1.7', description: null },
            { kind: 'package', manifest_path: otherManifestPath, id: 'workspace-curator', title: 'Workspace curator', revision: '0.1.7', description: null },
          ],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/package-preview')) {
        const path = new URL(url, 'http://masc.test').searchParams.get('manifest_path')
        return jsonResponse({
          manifest_path: path,
          package: { title: path === otherManifestPath ? 'Alternate curator' : 'Workspace curator', binding_schema: { type: 'object', required: ['sources'] } },
          execution: {
            kind: 'container',
            image: path === otherManifestPath
              ? { state: 'unverified', detail: 'No such image' }
              : { state: 'available', digest: 'sha256:fixture' },
          },
        })
      }
      if (url === '/api/v1/lane-addons') {
        addonsReads++
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    // The mount pass clears the catalog; open it after that pass has read the instances.
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))
    await flushUi(10)
    const button = (text: string, index = 0) => vi.waitFor(() => {
      const buttons = Array.from(container.querySelectorAll('button'))
      const found = buttons.filter((b) => b.textContent?.trim() === text)[index]
      expect(found, `"${text}" button among ${JSON.stringify(buttons.map((b) => b.textContent?.trim()))}`).toBeInstanceOf(HTMLButtonElement)
      return found as HTMLButtonElement
    })
    const bindingInput = () => vi.waitFor(() => {
      const found = container.querySelector('[data-testid="addon-attach-binding"]')
      expect(found).toBeInstanceOf(HTMLTextAreaElement)
      return found as HTMLTextAreaElement
    })
    const write = async (input: HTMLTextAreaElement, text: string) => {
      input.value = text
      input.dispatchEvent(new Event('input', { bubbles: true }))
      await flushUi(10)
    }

    ;(await button('패키지 탐색')).click()
    ;(await button('미리보기')).click()
    await write(await bindingInput(), '{"sources": [')
    ;(await button('Attach')).click()
    await flushUi(30)
    await write(await bindingInput(), '[]')
    ;(await button('Attach')).click()
    await flushUi(30)
    expect(attachBodies).toEqual([])

    await write(await bindingInput(), '{"sources": [], "language": "ko"}')
    ;(await button('Attach')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(1))
    // A completed Attach closes the preview; the next one opens a fresh preview.
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())

    ;(await button('미리보기')).click()
    ;(await button('Attach')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(2))
    expect(attachBodies).toEqual([
      { manifest_path: manifestPath, run_id: 'default', binding: { sources: [], language: 'ko' } },
      { manifest_path: manifestPath, run_id: 'default', binding: { sources: [] } },
    ])
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())

    let finishAttachment!: (response: Response) => void
    delayedAttachment = new Promise((resolve) => { finishAttachment = resolve })
    ;(await button('미리보기')).click()
    ;(await button('Attach')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(3))

    ;(await button('미리보기', 1)).click()
    await vi.waitFor(() => expect(container.textContent).toContain('Alternate curator (container)'))
    const matchingRows = [...container.querySelectorAll('.mono')]
      .filter((node) => node.textContent === 'workspace-curator @ 0.1.7')
    expect(matchingRows.map((node) => node.parentElement?.textContent)).toEqual([
      expect.stringContaining(manifestPath),
      expect.stringContaining(otherManifestPath),
    ])
    expect(matchingRows[0]?.parentElement?.textContent).not.toContain('No such image')
    expect(matchingRows[1]?.parentElement?.textContent).toContain('No such image')
    const otherBinding = '{"sources": [], "language": "en"}'
    await write(await bindingInput(), otherBinding)

    const readsBeforeAttachment = addonsReads
    delayedAttachment = null
    finishAttachment(jsonResponse({ instance_id: 'i-later' }))
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(readsBeforeAttachment))
    expect((await bindingInput()).value).toBe(otherBinding)
  })

  it('lists a package whose pinned image the engine cannot confirm apart from installed packages with its reason before any preview, and keeps Attach off for it (#57273)', async () => {
    const readyPath = '/w/.masc/packages/ready-curator-0.1.0/lane.toml'
    const pinnedPath = '/w/.masc/packages/output-statistics-0.1.0/lane.toml'
    const reason = 'Add-on Docker image inspect failed: exit 1: Error response from daemon: No such image: sha256:387013b9…'
    let attachPosts = 0
    let addonsReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/lane-addons/attach') {
        attachPosts++
        return jsonResponse({ instance_id: 'i-none' })
      }
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonResponse({
          root: '/w/.masc/packages',
          entries: [
            { kind: 'package', manifest_path: pinnedPath, id: 'output-statistics', title: 'Output statistics', revision: '0.1.0', description: null, image: { state: 'unverified', detail: reason } },
            { kind: 'package', manifest_path: readyPath, id: 'ready-curator', title: 'Ready curator', revision: '0.1.0', description: null, image: { state: 'available' } },
            { kind: 'issue', path: '/w/.masc/packages/broken/lane.toml', message: 'id = [' },
          ],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/package-preview')) {
        const path = new URL(url, 'http://masc.test').searchParams.get('manifest_path')
        return jsonResponse({
          manifest_path: path,
          package: { title: path === pinnedPath ? 'Output statistics' : 'Ready curator', binding_schema: null },
          execution: {
            kind: 'container',
            image: path === pinnedPath
              ? { state: 'unverified', detail: reason }
              : { state: 'available', digest: 'sha256:fixture' },
          },
        })
      }
      if (url === '/api/v1/lane-addons') {
        addonsReads++
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))
    await flushUi(10)
    const button = (text: string, index = 0) => vi.waitFor(() => {
      const buttons = Array.from(container.querySelectorAll('button'))
      const found = buttons.filter((b) => b.textContent?.trim() === text)[index]
      expect(found, `"${text}" button among ${JSON.stringify(buttons.map((b) => b.textContent?.trim()))}`).toBeInstanceOf(HTMLButtonElement)
      return found as HTMLButtonElement
    })

    ;(await button('패키지 탐색')).click()
    // The reason is read from the catalog itself, before any preview: the
    // pinned package is not counted among the installed packages.
    await vi.waitFor(() => expect(container.textContent).toContain('이미지를 확인할 수 없는 패키지 (1)'))
    expect(container.textContent).toContain('설치된 패키지 (1)')
    expect(container.textContent).toContain('거절된 매니페스트 (1)')
    expect(container.textContent).toContain(reason)
    const unverified = container.querySelectorAll('[data-testid="addon-catalog-image-unverified"]')
    expect(unverified).toHaveLength(1)
    expect(unverified[0]?.textContent).toContain('output-statistics @ 0.1.0')
    // Installed rows come first, so the pinned package owns the second preview button.
    ;(await button('미리보기', 1)).click()
    await vi.waitFor(() => expect(container.textContent).toContain('Output statistics (container)'))
    const attach = await button('Attach')
    expect(attach.disabled).toBe(true)
    expect(container.querySelector('[data-testid="addon-attach-image-unverified"]')?.textContent).toContain(reason)
    attach.click()
    await flushUi(30)
    expect(attachPosts).toBe(0)
    // A package whose image the engine confirmed still offers Attach.
    ;(await button('미리보기', 0)).click()
    await vi.waitFor(() => expect(container.textContent).toContain('Ready curator (container)'))
    expect((await button('Attach')).disabled).toBe(false)
  })

  it('paces metric retries by the server floor and increasing local backoff until the account changes', async () => {
    setObserverSseInstanceId(observerHeaders['x-masc-sse-instance-id'])
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response('retry: 3000\n\n', { headers: observerHeaders }))
      .mockImplementation(async () => new Response(null, { status: 503 }))
    vi.useFakeTimers()
    try {
      acquireViewStream('runtime-tools', signal => {
        openViewSseStream('/api/v1/tool-metrics/series/stream', signal, () => {}, undefined, fetchImpl)
      })
      await vi.advanceTimersByTimeAsync(2_999)
      expect(fetchImpl).toHaveBeenCalledTimes(1)
      await vi.advanceTimersByTimeAsync(3_001)
      expect(fetchImpl).toHaveBeenCalledTimes(3)
      await vi.advanceTimersByTimeAsync(3_999)
      expect(fetchImpl).toHaveBeenCalledTimes(3)
      await vi.advanceTimersByTimeAsync(1)
      expect(fetchImpl).toHaveBeenCalledTimes(4)
      bumpSessionEpoch()
      await vi.advanceTimersByTimeAsync(30_000)
      expect(fetchImpl).toHaveBeenCalledTimes(4)
    } finally {
      releaseAllViewStreams()
      vi.useRealTimers()
    }
  })

  it('drops a metrics response from another observer instance before publishing frames', async () => {
    setObserverSseInstanceId('requested-instance')
    const frame = vi.fn()
    const status = vi.fn()
    const fetchImpl = vi.fn(async () => new Response('data: {"type":"metrics"}\n\n', { headers: observerHeaders }))
    const controller = new AbortController()
    try {
      openViewSseStream('/api/v1/models/metrics/stream', controller.signal, frame, status, fetchImpl)
      await vi.waitFor(() => expect(status).toHaveBeenCalledWith('error', 'observer_invalid_handshake'))
      expect(frame).not.toHaveBeenCalled()
    } finally {
      controller.abort()
    }
  })

  it('humanizes quota_rest causes, formats local release times, and groups/sorts/filters paused runtimes', () => {
    expect(quotaRestCauseMeta('provider_quota_refused')).toEqual({
      label: '한도 초과',
      shortLabel: '한도 초과',
      tone: 'warn',
    })
    expect(quotaRestCauseMeta('payment_refused')).toEqual({
      label: '결제·크레딧 거절',
      shortLabel: '결제 거절',
      tone: 'bad',
    })
    expect(quotaRestCauseMeta('usage_read')).toEqual({
      label: '사용량 100% 도달',
      shortLabel: '사용량 100%',
      tone: 'warn',
    })
    expect(quotaRestCauseMeta('custom_cap')).toEqual({
      label: '일시 중지 (custom_cap)',
      shortLabel: '일시 중지 (custom_cap)',
      tone: 'warn',
    })

    const baseLocal = new Date(2026, 10, 26, 10, 0, 0).getTime() / 1000
    const sameDayTarget = new Date(2026, 10, 26, 10, 33, 0).getTime() / 1000
    const nextDayTarget = new Date(2026, 10, 27, 9, 5, 0).getTime() / 1000
    const multiDayTarget = new Date(2026, 10, 28, 14, 28, 0).getTime() / 1000

    expect(formatLocalReleaseTime(sameDayTarget, baseLocal)).toBe('오늘 10:33')
    expect(formatLocalReleaseTime(nextDayTarget, baseLocal)).toBe('내일 09:05')
    expect(formatLocalReleaseTime(multiDayTarget, baseLocal)).toBe('11/28 14:28')
    expect(formatLocalReleaseTime(0, baseLocal)).toBeNull()
    expect(formatLocalReleaseTime(Number.NaN, baseLocal)).toBeNull()

    const soonSummary = formatReleaseSummary(baseLocal + 300, false, baseLocal)
    expect(soonSummary.countdown).toBe('5분 후')
    expect(soonSummary.isSoon).toBe(true)
    expect(soonSummary.isEstimated).toBe(true)

    const mkRt = (
      id: string,
      provider: string,
      model: string,
      quotaRest: RuntimeResolution['quota_rest'],
      isDefault = false,
    ): RuntimeResolution => ({
      id,
      provider,
      provider_id: provider,
      model,
      effective_max_context: 200_000,
      max_context_source: 'capability',
      max_output_tokens: 16_384,
      is_local: false,
      is_default: isDefault,
      quota_rest: quotaRest,
    })

    const runtimes: RuntimeResolution[] = [
      mkRt('claude_a:opus', 'claude_a', 'claude-opus', { cause: 'provider_quota_refused', reset_stated: true, until: baseLocal + 172_800 }),
      mkRt('claude_a:sonnet', 'claude_a', 'claude-sonnet', { cause: 'provider_quota_refused', reset_stated: true, until: baseLocal + 172_800 }),
      mkRt('claude_a:haiku', 'claude_a', 'claude-haiku', { cause: 'usage_read', reset_stated: true, until: baseLocal + 180_000 }),
      mkRt('codex:gpt5', 'codex', 'gpt-5-codex', { cause: 'provider_quota_refused', reset_stated: true, until: baseLocal + 300 }, true),
      mkRt('codex:mini', 'codex', 'gpt-5-mini', null),
      mkRt('gemini:pro', 'gemini', 'gemini-pro', { cause: 'payment_refused', reset_stated: false, until: baseLocal + 420 }),
      mkRt('gemini:flash', 'gemini', 'gemini-flash', { cause: 'provider_quota_refused', reset_stated: true, until: baseLocal + 900 }),
      mkRt('ollama:local', 'ollama', 'qwen', null),
    ]

    const displayNames = new Map([
      ['claude_a', 'Claude Code A'],
      ['codex', 'OpenAI Codex'],
      ['gemini', 'Gemini API'],
    ])
    const emails = new Map([
      ['codex', { integration_id: 'codex', state: 'read' as const, email: 'ops@example.com', plan: ['Pro'] }],
    ])

    // Default sort ('release'): soonest until first -> codex (300s), gemini (420s), claude_a (172800s)
    const byRelease = groupRestingRuntimes(runtimes, {
      providerDisplayNames: displayNames,
      accountEmails: emails,
      sortBy: 'release',
      causeFilter: 'all',
    })
    expect(byRelease.summary.totalRegistered).toBe(8)
    expect(byRelease.summary.restingCount).toBe(6)
    expect(byRelease.summary.groupCount).toBe(3)
    expect(byRelease.summary.hasPaymentRefused).toBe(true)
    expect(byRelease.summary.soonestUntil).toBe(baseLocal + 300)
    expect(byRelease.groups.map((g) => g.provider)).toEqual(['codex', 'gemini', 'claude_a'])
    expect(byRelease.groups[0]!.restingCount).toBe(1)
    expect(byRelease.groups[0]!.totalInProvider).toBe(2)
    expect(byRelease.groups[0]!.accountLineText).toBe('ops@example.com · Pro')
    // payment_refused wins primaryCause precedence on mixed gemini group
    expect(byRelease.groups[1]!.primaryCause).toBe('payment_refused')
    expect(byRelease.groups[1]!.hasEstimatedReset).toBe(true)

    // Sort by count desc -> claude_a (3), gemini (2), codex (1)
    const byCount = groupRestingRuntimes(runtimes, {
      providerDisplayNames: displayNames,
      sortBy: 'count',
      causeFilter: 'all',
    })
    expect(byCount.groups.map((g) => g.provider)).toEqual(['claude_a', 'gemini', 'codex'])

    // Sort by name -> Claude Code A, Gemini API, OpenAI Codex
    const byName = groupRestingRuntimes(runtimes, {
      providerDisplayNames: displayNames,
      sortBy: 'name',
      causeFilter: 'all',
    })
    expect(byName.groups.map((g) => g.provider)).toEqual(['claude_a', 'gemini', 'codex'])

    // Cause filter ('payment_refused') keeps only gemini and only its payment_refused runtime
    const onlyPayment = groupRestingRuntimes(runtimes, {
      providerDisplayNames: displayNames,
      sortBy: 'release',
      causeFilter: 'payment_refused',
    })
    expect(onlyPayment.groups).toHaveLength(1)
    expect(onlyPayment.groups[0]!.provider).toBe('gemini')
    expect(onlyPayment.groups[0]!.runtimes).toHaveLength(1)
    expect(onlyPayment.summary.restingCount).toBe(6)
  })

  it('renders collapsible grouped Paused Runtimes panel on Quotas tab with expand, filter, sort, and the runtime summary', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const mkRt = (
      id: string,
      provider: string,
      model: string,
      quotaRest: RuntimeResolution['quota_rest'],
      isDefault = false,
    ): RuntimeResolution => ({
      id,
      provider,
      provider_id: provider,
      model,
      effective_max_context: 200_000,
      max_context_source: 'capability',
      max_output_tokens: 16_384,
      is_local: false,
      is_default: isDefault,
      quota_rest: quotaRest,
    })

    const runtimes: RuntimeResolution[] = [
      mkRt('claude_acct:opus', 'claude_acct', 'claude-opus-4', { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 172_800 }),
      mkRt('claude_acct:sonnet', 'claude_acct', 'claude-sonnet-4', { cause: 'provider_quota_refused', reset_stated: false, until: nowSec + 180_000 }),
      mkRt('claude_acct:haiku', 'claude_acct', 'claude-haiku-4', { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 172_800 }),
      mkRt('codex_acct:gpt5', 'codex_acct', 'gpt-5-codex', { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 300 }, true),
      mkRt('codex_acct:mini', 'codex_acct', 'gpt-5-mini', null),
      mkRt('gemini_acct:pro', 'gemini_acct', 'gemini-2.5-pro', { cause: 'payment_refused', reset_stated: false, until: nowSec + 420 }),
      mkRt('gemini_acct:flash', 'gemini_acct', 'gemini-2.5-flash', { cause: 'payment_refused', reset_stated: false, until: nowSec + 480 }),
      mkRt('local_acct:qwen', 'local_acct', 'qwen-local', null),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: runtimes[3],
          runtimes,
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'no history' })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({
          integrations: [
            { id: 'claude_acct', display_name: 'Claude Code Alpha', setup_support: 'full' },
            { id: 'codex_acct', display_name: 'Codex CLI Alpha', setup_support: 'full' },
            { id: 'gemini_acct', display_name: 'Gemini API Alpha', setup_support: 'full' },
          ],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const onNavigate = vi.fn()
    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
      { container },
    )

    const panel = await vi.waitFor(() => {
      const p = container.querySelector('[data-testid="paused-runtimes-panel"]')
      expect(p).not.toBeNull()
      return p!
    })

    // The runtime summary says how many can answer of all registered, and names the resting ones
    const summary = container.querySelector('[data-testid="qo-standing-all"]')!
    expect(summary.textContent).toContain('2 / 8')
    expect(summary.textContent).toContain('쉼 6')

    // Provider groups rendered in soonest-release order and collapsed by default
    const groupEls = Array.from(panel.querySelectorAll('[data-testid^="paused-group-"]')).filter(
      (el) => !el.getAttribute('data-testid')?.startsWith('paused-group-body-'),
    )
    expect(groupEls.map((el) => el.getAttribute('data-testid'))).toEqual([
      'paused-group-codex_acct',
      'paused-group-gemini_acct',
      'paused-group-claude_acct',
    ])
    expect(panel.querySelector('[data-testid="paused-group-body-gemini_acct"]')).toBeNull()
    expect(panel.textContent).toContain('결제·크레딧 거절')
    expect(panel.textContent).toContain('한도 초과')
    expect(panel.textContent).toContain('1/2 중지')
    // Group header with provider-stated soonestUntil does NOT falsely tag 예상 even if a later runtime is unstated
    expect(panel.querySelector('[data-testid="paused-group-claude_acct"]')?.textContent).not.toContain('예상')
    expect(panel.querySelector('[data-testid="paused-group-gemini_acct"]')?.textContent).toContain('예상')

    // Group wrapper must not clip :focus-visible outlines with overflow: hidden
    const geminiGroupEl = panel.querySelector('[data-testid="paused-group-gemini_acct"]') as HTMLElement
    expect(geminiGroupEl.style.overflow).not.toBe('hidden')

    // Expanding gemini_acct reveals individual runtimes, local time, 예상 tag, and API 키 등록 action
    const geminiBtn = geminiGroupEl.querySelector('button[aria-expanded]') as HTMLButtonElement
    geminiBtn.click()
    await flushUi(10)
    const geminiBody = panel.querySelector('[data-testid="paused-group-body-gemini_acct"]')
    expect(geminiBody).not.toBeNull()
    expect(geminiBody!.textContent).toContain('gemini-2.5-pro')
    expect(geminiBody!.textContent).toContain('gemini_acct:pro')
    expect(geminiBody!.textContent).toContain('예상')
    expect(geminiBody!.textContent).toContain('API 키 등록')

    // Sort switch via PopoverMenu ('정렬·필터 ▾') -> count -> claude_acct (3) first
    const controlsTrigger = panel.querySelector('[data-testid="paused-controls-trigger"]') as HTMLButtonElement
    expect(controlsTrigger).not.toBeNull()
    controlsTrigger.click()
    await flushUi(10)
    const sortCountBtn = panel.querySelector('[data-testid="paused-sort-count"]') as HTMLButtonElement
    expect(sortCountBtn.getAttribute('role')).toBe('menuitemradio')
    expect(sortCountBtn.getAttribute('aria-checked')).toBe('false')
    sortCountBtn.click()
    await flushUi(10)
    const sortedGroupIds = Array.from(panel.querySelectorAll('[data-testid^="paused-group-"]'))
      .map((el) => el.getAttribute('data-testid'))
      .filter((id) => id && !id.startsWith('paused-group-body-'))
    expect(sortedGroupIds).toEqual([
      'paused-group-claude_acct',
      'paused-group-gemini_acct',
      'paused-group-codex_acct',
    ])

    // Cause filter via PopoverMenu -> payment_refused -> shows only gemini_acct
    controlsTrigger.click()
    await flushUi(10)
    const paymentFilterBtn = panel.querySelector('[data-testid="paused-filter-payment_refused"]') as HTMLButtonElement
    expect(paymentFilterBtn.getAttribute('role')).toBe('menuitemradio')
    paymentFilterBtn.click()
    await flushUi(10)
    expect(panel.querySelector('[data-testid="paused-group-gemini_acct"]')).not.toBeNull()
    expect(panel.querySelector('[data-testid="paused-group-claude_acct"]')).toBeNull()

    // Collapse entire panel -> renders compact 1-line summary and hides group list
    const panelToggle = panel.querySelector('[data-testid="paused-panel-toggle"]') as HTMLButtonElement
    panelToggle.click()
    await flushUi(10)
    expect(panelToggle.getAttribute('aria-expanded')).toBe('false')
    // The overview above owns the usable count; the panel counts rests only.
    expect(panel.textContent).toContain('일시 중지 6/8 (3개 계정)')
    expect(panel.textContent).not.toContain('가용')
    expect(panel.querySelector('[data-testid="paused-group-gemini_acct"]')).toBeNull()
  })

  it('names each standing in the runtime summary, default-collapses non-payment paused panel, and ticks shared 30s clock', async () => {
    vi.useFakeTimers({ toFake: ['Date', 'setInterval', 'clearInterval'] })
    try {
      const baseMs = new Date(2026, 10, 26, 12, 0, 0).getTime()
      vi.setSystemTime(baseMs)
      const nowSec = baseMs / 1000

      const mkRt = (id: string, extra: Partial<RuntimeResolution> = {}): RuntimeResolution => ({
        id,
        provider: 'openai',
        provider_id: 'openai',
        model: `model-${id}`,
        effective_max_context: 128_000,
        max_context_source: 'capability',
        max_output_tokens: 16_384,
        is_local: false,
        is_default: false,
        quota_rest: null,
        ...extra,
      })

      // Case 1: nothing rests, 1 active rate_limited expiring in 20s -> 1 / 2 usable, then 2 / 2 at +30s
      const rateLimitedOnly: RuntimeResolution[] = [
        mkRt('rt-ok'),
        mkRt('rt-429', { rate_limited: true, rate_limit_resets_at: nowSec + 20 }),
      ]

      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/runtime/resolved')) {
          return jsonResponse({
            config_path: 'runtime.toml',
            default_route: 'default',
            default_runtime: null,
            runtimes: rateLimitedOnly,
            lanes: [],
            assignments: [],
          })
        }
        if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
          return jsonResponse({ state: 'unavailable', reason: 'no history' })
        }
        if (url.startsWith('/api/v1/setup/inventory')) {
          return jsonResponse({ integrations: [] })
        }
        return jsonResponse({})
      }) as typeof fetch

      render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="runtime-liveness-rt-429"]')).not.toBeNull()
      }, { timeout: 3000 })

      const summary = container.querySelector('[data-testid="qo-standing-all"]')!
      expect(summary.textContent).toContain('1 / 2')
      expect(summary.textContent).toContain('속도 제한 1')

      // Advance 30s -> the shared clock ends the 20s rate limit in both the summary and RuntimeLivenessPanel
      vi.advanceTimersByTime(30_000)
      await vi.waitFor(() => {
        expect(summary.textContent).toContain('2 / 2')
        expect(container.querySelector('[data-testid="runtime-liveness-panel"]')).toBeNull()
      })
      expect(summary.querySelector('[data-testid="qo-seg-all-rate_limited"]')).toBeNull()

      // Case 2: credential_refused + non-payment quota_rest -> both named in the summary; non-payment paused panel starts collapsed
      render(null, { container })
      resourceCache.clearAll()
      const mixedRuntimes: RuntimeResolution[] = [
        mkRt('rt-ok'),
        mkRt('rt-refused', { credential_refused_at: nowSec - 60 }),
        mkRt('rt-rest', { quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 } }),
      ]
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/runtime/resolved')) {
          return jsonResponse({
            config_path: 'runtime.toml',
            default_route: 'default',
            default_runtime: null,
            runtimes: mixedRuntimes,
            lanes: [],
            assignments: [],
          })
        }
        if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
          return jsonResponse({ state: 'unavailable', reason: 'no history' })
        }
        if (url.startsWith('/api/v1/setup/inventory')) {
          return jsonResponse({ integrations: [{ id: 'openai', display_name: 'OpenAI', enabled: true, setup_support: 'full' }] })
        }
        return jsonResponse({})
      }) as typeof fetch

      render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const pausedToggle = await vi.waitFor(() => {
        const btn = container.querySelector<HTMLButtonElement>('[data-testid="paused-panel-toggle"]')
        expect(btn).not.toBeNull()
        return btn!
      }, { timeout: 3000 })

      const summaryMixed = container.querySelector('[data-testid="qo-standing-all"]')!
      expect(summaryMixed.textContent).toContain('1 / 3')
      expect(summaryMixed.textContent).toContain('쉼 1')
      expect(summaryMixed.textContent).toContain('인증 거부 1')

      // Non-payment paused panel starts default-collapsed with 1-line summary bar
      expect(pausedToggle.getAttribute('aria-expanded')).toBe('false')
      expect(pausedToggle.textContent).toContain('일시 중지 1/3 (1개 계정)')
      expect(pausedToggle.textContent).not.toContain('가용')
      expect(container.querySelector('[data-testid="paused-group-openai"]')).toBeNull()
      pausedToggle.click()
      await flushUi(15)
      expect(pausedToggle.getAttribute('aria-expanded')).toBe('true')
      expect(container.querySelector('[data-testid="paused-group-openai"]')).not.toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it('default-collapses Lanes routing/CRUD config behind .ap-disclosure and renders compact liveness badges on probe & lane rows', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const runtimes: RuntimeResolution[] = [
      {
        id: 'rt-refused', provider: 'openai', provider_id: 'openai', model: 'gpt-5',
        effective_max_context: 128_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: null, credential_refused_at: nowSec - 120,
      },
      {
        id: 'rt-limited', provider: 'anthropic', provider_id: 'anthropic', model: 'claude-4',
        effective_max_context: 200_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: null, rate_limited: true, rate_limit_resets_at: nowSec + 180,
      },
      {
        id: 'rt-paused', provider: 'gemini', provider_id: 'gemini', model: 'gemini-2.5',
        effective_max_context: 200_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 },
      },
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'primary',
          default_runtime: null,
          runtimes,
          lanes: [{ id: 'primary', declared: true, runtime_ids: ['rt-refused', 'rt-limited', 'rt-paused'] }],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/runtime-probe')) {
        return jsonResponse({
          generated_at: '2026-11-26T00:00:00Z',
          cache_ttl_sec: 60,
          cache_age_sec: 1,
          cache_hit: true,
          refresh_state: 'fresh',
          probe: {
            status: 'ok',
            probe_ok: true,
            checked_at: '2026-11-26T00:00:00Z',
            summary: { runtimes: 3, probed: 3, reachable: 3, failed: 0, skipped: 0, default_runtime_id: 'rt-refused' },
            providers: [
              { runtime_id: 'rt-refused', provider_id: 'openai', provider_display_name: 'OpenAI', model_id: 'gpt-5', protocol: 'openai', runtime_kind: 'http', transport: 'http', status: 'reachable', reachable: true, http_status: 200, latency_ms: 80, error: null, checked_at: '2026-11-26T00:00:00Z' },
              { runtime_id: 'rt-limited', provider_id: 'anthropic', provider_display_name: 'Anthropic', model_id: 'claude-4', protocol: 'anthropic', runtime_kind: 'http', transport: 'http', status: 'reachable', reachable: true, http_status: 200, latency_ms: 90, error: null, checked_at: '2026-11-26T00:00:00Z' },
              { runtime_id: 'rt-paused', provider_id: 'gemini', provider_display_name: 'Gemini', model_id: 'gemini-2.5', protocol: 'gemini', runtime_kind: 'http', transport: 'http', status: 'reachable', reachable: true, http_status: 200, latency_ms: 95, error: null, checked_at: '2026-11-26T00:00:00Z' },
            ],
            errors: [], observations: [], limitations: [],
          },
        })
      }
      if (url === '/api/v1/runtime/config/raw') {
        return jsonResponse({
          ok: true,
          source_revision: 'a'.repeat(64),
          path: '/ws/runtime.toml',
          source_text: '[runtime]\ndefault = "primary"\n[runtime.lanes.primary]\ncandidates = ["rt-refused", "rt-limited", "rt-paused"]\n',
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="probe-liveness-rt-refused"]')).not.toBeNull()
    }, { timeout: 3000 })

    // Routing & Lane CRUD config starts collapsed behind .ap-disclosure
    const configToggle = container.querySelector('[data-testid="lane-config-toggle"]') as HTMLButtonElement
    expect(configToggle.getAttribute('aria-expanded')).toBe('false')
    expect(configToggle.textContent).toContain('라우팅 · 레인 설정')
    expect(container.querySelector('[data-testid="lane-config-body"]')).toBeNull()

    // Probes rows immediately show compact liveness badges + provider attention highlighting
    expect(container.querySelector('[data-testid="probe-liveness-rt-refused"]')?.textContent).toBe('인증 거부')
    expect(container.querySelector('[data-testid="probe-liveness-rt-limited"]')?.textContent).toBe('속도 제한')
    expect(container.querySelector('[data-testid="probe-liveness-rt-paused"]')?.textContent).toBe('일시 중지')
    expect(container.querySelector('[data-probe-runtime="rt-refused"]')?.getAttribute('data-provider-attention')).toBe('true')
    expect(container.querySelector('[data-probe-runtime="rt-limited"]')?.getAttribute('data-provider-attention')).toBe('true')

    // Expanding config reveals declared lane candidates with compact liveness badges too
    configToggle.click()
    await flushUi(15)
    expect(configToggle.getAttribute('aria-expanded')).toBe('true')
    const laneRow = container.querySelector('[data-lane-row="failover:primary"]')!
    expect(laneRow.textContent).toContain('인증 거부')
    expect(laneRow.textContent).toContain('속도 제한')
    expect(laneRow.textContent).toContain('일시 중지')
  })
  it('decodes OCaml tool_inventory + tool_usage.by_tool, handles is_warming, and formats ISO last_seen', () => {
    const warming = decodeToolsCatalogPayload({ is_warming: true, tool_inventory: { count: 0, tools: [] }, tool_usage: {} })
    expect(warming.isWarming).toBe(true)
    expect(warming.rows).toEqual([])

    const decoded = decodeToolsCatalogPayload({
      is_warming: false,
      tool_inventory: {
        count: 2,
        tools: [
          { name: 'Execute', description: 'Run shell', category: 'sandbox' },
          { name: 'Read', description: 'Read file', category: 'fs' },
        ],
      },
      tool_usage: {
        by_tool: [
          {
            name: 'tool_execute',
            public_names: ['Execute'],
            call_count: 10,
            failure_count: 2,
            deferred_count: 2,
            p95_ms: 420,
          },
        ],
      },
    })
    expect(decoded.isWarming).toBe(false)
    expect(decoded.rows).toHaveLength(2)
    expect(decoded.rows[0]).toMatchObject({
      name: 'Execute',
      calls: 10,
      failure_count: 2,
      deferred_count: 2,
      failure_rate: 25,
      p95_ms: 420,
    })
    expect(decoded.rows[1]).toMatchObject({
      name: 'Read',
      calls: null,
      failure_rate: null,
      p95_ms: null,
    })

    expect(formatIsoTime('2026-11-26T12:34:56Z')).toBe('11-26 12:34:56')
    expect(formatIsoTime(null)).toBe('미보고')

    // When deferred_count is omitted, success_count + failure_count computes settled failure rate honestly
    const withoutDeferred = decodeToolsCatalogPayload({
      tool_inventory: {
        tools: [{ name: 'Execute' }, { name: 'DeferredOnly' }],
      },
      tool_usage: {
        top_20: [
          { name: 'Execute', call_count: 10, success_count: 6, failure_count: 2, p95_ms: 100 },
          { name: 'DeferredOnly', call_count: 4, success_count: 0, failure_count: 0, p95_ms: 50 },
        ],
      },
    })
    expect(withoutDeferred.rows[0]?.failure_rate).toBe(25)
    expect(withoutDeferred.rows[1]?.failure_rate).toBeNull()
  })

  it('gates admin-only Runtime fetches and /settings deep-links for non-admin workers and tolerates omitted wire arrays', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'primary',
          default_runtime: null,
          runtimes: [{
            id: 'rt-paused',
            provider: 'anthropic',
            model: 'claude-4',
            source: 'config',
            status: 'configured',
            quota_rest: {
              cause: 'payment_refused',
              until_unix: Math.floor(Date.now() / 1000) + 3600,
              detail: 'payment required',
            },
          }],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts') || url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ error: 'admin only' }, 403)
      }
      return jsonResponse({})
    }) as typeof fetch

    // 1. Efficiency tab skips /api/v1/dashboard/exact-lane-runs
    render(html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(container.querySelector('[data-testid="efficiency-exact-pass-kpi"]')?.textContent).toContain('관리자 전용')
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs'))).toBe(false)
    expect(container.textContent).toContain('운영자 계정 한도는 admin 만 봅니다')

    // 2. Lanes tab skips exact-lane-runs & runtime/config/raw, and shows admin-locked states (also tolerating empty {} probe payload)
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)
    const cfgToggle = container.querySelector<HTMLButtonElement>('[data-testid="lane-config-toggle"]')!
    cfgToggle.click()
    await flushUi(15)
    expect(container.querySelector('[data-testid="lane-config-admin-locked"]')).not.toBeNull()
    const exactTab = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
      .find((b) => b.textContent?.trim() === 'Exact Output')!
    exactTab.click()
    await flushUi(15)
    expect(container.querySelector('[data-testid="exact-runs-admin-locked"]')).not.toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs'))).toBe(false)

    // 3. Quotas tab skips runtime/config/raw and hides /settings deep-link buttons
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)
    const settingsBtns = [...container.querySelectorAll('button')].filter((b) =>
      b.textContent?.includes('Open Config Key') || b.textContent?.includes('설정 열기'),
    )
    expect(settingsBtns).toHaveLength(0)
    // The operator accounts and their history are Admin reads: no tab sent either request.
    expect(seenUrls.some((u) => u.startsWith('/api/v1/runtime/accounts'))).toBe(false)
    expect(seenUrls.some((u) => u.startsWith('/api/v1/dashboard/provider-usage-history'))).toBe(false)
    expect(container.querySelector('[data-testid="quota-accounts-admin-only"]')?.textContent)
      .toBe('운영자 계정 한도는 admin 만 봅니다')

    // 4. Addons tab: Worker reads lane-addons & browser-lane (tolerating omitted wire arrays {})
    //    while Player sees addons-mode-notice with 0 fetches
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.textContent).toContain('Add-on 랙 · 모듈 0')

    seenUrls.length = 0
    authSession.value = makePlayerSession()
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.querySelector('[data-testid="addons-mode-notice"]')).not.toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/lane-addons') || u.includes('/api/v1/dashboard/browser-lane'))).toBe(false)
  })

  it('preserves worker Manage_own_provider OAuth while gating host setup routes and aborting on sign-out/epoch change', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    const seenUrls: string[] = []
    const loginSignals: AbortSignal[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-worker-1',
            integration_id: 'openai_codex',
            kind: 'login',
          }],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({
          integrations: [{
            integration_id: 'openai_codex',
            display_name: 'OpenAI Codex',
            connect: ['login', 'key'],
            models: ['gpt-5-codex'],
          }],
        })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: null,
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      }
      if (url === '/api/v1/setup/accounts/login?auth_hints=1' && init?.method === 'POST') {
        const signal = init.signal!
        loginSignals.push(signal)
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'worker-login-1', integration_id: 'openai_codex', status: 'running' })}\n\n`,
            ))
            signal.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)

    // Worker never hits admin-only setup/inventory or runtime/config/raw
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)

    // Worker CAN start own-provider OAuth via Manage_own_provider (server_login_http.ml:592)
    const invToggle = container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!
    invToggle.click()
    await flushUi(15)
    const reAuthBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'Re-auth') as HTMLButtonElement
    expect(reAuthBtn).toBeDefined()
    reAuthBtn.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('worker-login-1')
    })
    expect(loginSignals).toHaveLength(1)
    expect(loginSignals[0]!.aborted).toBe(false)

    // Sign-out / epoch change immediately aborts the active login stream, clears loginReceipt, and hides triggers
    authSession.value = makeSignedOutSession({ google: true, github: false })
    bumpSessionEpoch()
    await flushUi(30)
    expect(loginSignals[0]!.aborted).toBe(true)
    expect(container.querySelector('[data-testid="setup-login-panel"]')).toBeNull()
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.includes('+ API 키 등록'))).toBe(false)
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.trim() === 'Re-auth')).toBe(false)

    // Signed-out / probing mount NEVER hits /api/v1/setup/inventory, /api/v1/runtime/config/raw, or /api/v1/setup/accounts/login
    const signedOutSeen: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      signedOutSeen.push(String(input))
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(signedOutSeen).toEqual([])
  })

  it('surfaces explicit decode errors for malformed non-array Runtime wire payloads instead of empty defaults', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({ asks: 'not-an-array' })
      }
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({ instances: 'oops' })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: true, data: { clients: {}, inventoryComplete: true, inventoryIssues: [] } })
      }
      if (url.startsWith('/api/v1/models/metrics')) {
        return jsonResponse({ models: 'broken' })
      }
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) {
        return jsonResponse({ keepers: {} })
      }
      if (url.startsWith('/api/v1/keeper-efficiency')) {
        return jsonResponse({ keepers: 'bad' })
      }
      if (url.startsWith('/api/v1/dashboard/runtime-probe')) {
        return jsonResponse({ probe: { providers: 'not-an-array' } })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({ integrations: 'oops' })
      }
      if (url.startsWith('/api/v1/tool-metrics/series')) {
        return jsonResponse({ buckets: {} })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Lane-Addons 조회 실패')
      expect(container.textContent).toContain('instances')
      expect(container.textContent).toContain('Browser Lane 조회 실패')
      expect(container.textContent).toContain('clients')
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('모델 지표 조회 실패')
      expect(container.textContent).toContain('Keeper 비용 조회 실패')
      expect(container.textContent).toContain('도구 시계열 조회 실패')
    })
    expect(container.textContent).toContain('Keeper 비용을 읽지 못했습니다.')
    expect(container.textContent).not.toContain('기록된 Keeper 비용 데이터가 없습니다.')

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('런타임 프로브 조회 실패')
      expect(container.textContent).toContain('providers')
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).not.toBeNull()
    })
    container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!.click()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(container.textContent).toContain('integrations')
    })
  })

  it('stops EfficiencyTab observer refreshes from fetching exact-lane-runs after in-place Admin demotion', async () => {
    vi.useFakeTimers()
    try {
      const observerListeners = new Set<(frame: observer.ObserverFrame) => void>()
      const spy = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
        observerListeners.add(listener)
        return () => {
          observerListeners.delete(listener)
        }
      })
      const emitObserverFrame = (frame: observer.ObserverFrame) => {
        for (const listener of observerListeners) listener(frame)
      }

      authSession.value = makeSignedInSession({
        accountId: 'acct-demoted',
        email: 'ops@example.com',
        displayName: 'Ops',
        role: 'admin',
        csrfToken: 'csrf-admin',
      })

      const exactRunCalls: string[] = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/dashboard/exact-lane-runs')) {
          exactRunCalls.push(url)
          return jsonResponse({ runs: [], has_more: false, next_cursor: null })
        }
        if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
          return jsonResponse({ state: 'unavailable', reason: 'disabled' })
        }
        if (url.startsWith('/api/v1/models/metrics')) {
          return jsonResponse({ models: [] })
        }
        if (url.startsWith('/api/v1/tool-metrics/series')) {
          return jsonResponse({ buckets: [] })
        }
        if (url.startsWith('/api/v1/dashboard/keeper-costs')) {
          return jsonResponse({ keepers: [] })
        }
        if (url.startsWith('/api/v1/keeper-efficiency')) {
          return jsonResponse({ keepers: [] })
        }
        return jsonResponse({})
      }) as typeof fetch

      await act(async () => {
        render(html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
        await vi.advanceTimersByTimeAsync(150)
      })
      expect(exactRunCalls).toHaveLength(1)

      // Schedule a pending debounce timer while still admin, then demote in-place without epoch bump
      emitObserverFrame({ id: '1', event: 'exact_lane_runs', data: { topic: 'exact_lane_runs' }, raw: '{}' })
      authSession.value = makeSignedInSession({
        accountId: 'acct-demoted',
        email: 'ops@example.com',
        displayName: 'Ops',
        role: 'worker',
        csrfToken: 'csrf-worker',
      })
      await vi.advanceTimersByTimeAsync(700)
      expect(exactRunCalls).toHaveLength(1)

      // Fire another observer frame after demotion and verify zero exact-lane-runs fetch
      emitObserverFrame({ id: '2', event: 'exact_lane_runs', data: { topic: 'exact_lane_runs' }, raw: '{}' })
      await vi.advanceTimersByTimeAsync(700)
      expect(exactRunCalls).toHaveLength(1)
      expect(container.querySelector('[data-testid="efficiency-exact-pass-kpi"]')?.textContent).toContain('관리자 전용')

      spy.mockRestore()
    } finally {
      vi.useRealTimers()
    }
  })

  it('surfaces inline decode alert when /api/v1/auth/integrations payload is malformed', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acct-worker-bad-integ',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-w',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/provider-accounts') {
        return jsonResponse({ accounts: [] })
      }
      if (url === '/api/v1/auth/integrations') {
        return jsonResponse({ integrations: 'not-an-array' })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    // A person with no account sees the list open, with no click.
    await vi.waitFor(() => {
      const toggle = container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')
      expect(toggle?.getAttribute('aria-expanded')).toBe('true')
      expect(container.textContent).toContain('제공자 연동 목록 조회 실패')
      expect(container.textContent).toContain('integrations')
    })
  })
  it('rejects malformed null elements in /api/v1/setup/inventory integrations and /api/v1/lane-addons instances with explicit alert', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/setup/inventory') {
        return jsonResponse({ integrations: [null], account_emails: [] })
      }
      if (url === '/api/v1/runtime/config/raw') {
        return jsonResponse({ source_revision: 'rev-1' })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts')) return jsonResponse(accountsBody([]))
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ instances: [null], rows: [], coverage: [] })
      }
      if (url === '/api/v1/lane-addons/asks') {
        return jsonResponse({ asks: [] })
      }
      if (url === '/api/v1/dashboard/browser-lane/clients') {
        return jsonResponse({ ok: true, data: { clients: [null], inventoryIssues: [] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    // 1. Setup inventory integrations: [null] must NOT crash render; must surface role="alert"
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).not.toBeNull()
    })
    container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!.click()
    await vi.waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert?.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(alert?.textContent).toContain('integrations[0]')
    })

    // 2. Lane-addons instances: [null] and browser clients: [null] surface decode errors without crashing
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('instances[0]')
      expect(container.textContent).toContain('clients[0]')
    })
  })

  it('enforces unified RBAC boundaries across Lanes/Quotas/Tools/Addons/Efficiency for Admin vs Worker', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'primary',
          default_runtime: null,
          runtimes: [],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/dashboard/exact-lane-runs')) {
        return jsonResponse({ runs: [], total: 0, has_more: false })
      }
      if (url.startsWith('/api/v1/dashboard/fusion-runs')) {
        return jsonResponse({ runs: [] })
      }
      if (url.startsWith('/api/v1/dashboard/runtime-probe')) {
        return jsonResponse({ probe: { providers: [] } })
      }
      if (url.startsWith('/api/v1/runtime/config/raw')) {
        return jsonResponse({ source_revision: 'rev-admin-1', content: '[runtime]\n' })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({
          integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full', enabled: true }],
          account_emails: [],
        })
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) return jsonResponse({ provider_accounts: [], runtimes: [] })
      if (url.startsWith('/api/v1/auth/integrations')) return jsonResponse({ integrations: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        return jsonResponse({
          data: {
            cacheStats: {
              entries: 1, fresh: 1, stale: 0, expired: 0, computing: 0,
              maxEntries: 10, hitsTotal: 1, missesTotal: 1, hitRatio: 0.5,
              timeoutCircuitOpen: 0, timeoutCircuitTracked: 0, entriesTruncatedTo: 50, entryDetails: [],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/models/metrics')) return jsonResponse({ models: [] })
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) return jsonResponse({ keepers: [] })
      if (url.startsWith('/api/v1/keeper-efficiency')) return jsonResponse({ keepers: [] })
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      }
      if (url.startsWith('/api/v1/skills')) {
        return jsonResponse({
          state: 'ready',
          snapshot: {
            snapshot_revision: 'rev-1',
            skills: [{ identity: { source_id: 'local', package_id: 'core', name: 'audit' }, content_revision: 'c1', description: 'Audit', body_bytes: 42 }],
          },
        })
      }
      if (url.startsWith('/api/v1/gate/connectors')) {
        return jsonResponse({
          connectors: [{
            connector_id: 'discord-main',
            display_name: 'Discord',
            channel: 'discord',
            connected: true,
            status: 'connected',
            bindings: [{ channel_id: 'ch-1', keeper_name: 'sangsu' }],
          }],
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [{ name: 'sangsu' }] })
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools')) {
        return jsonResponse({
          providers: [{ provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['pr'] }],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({
          asks: [{ declaration_id: 'decl-1', ask_id: 'ask-1', title: 'Operator Quiz', questions: [{ id: 'q1', prompt: 'Approve?' }] }],
        })
      }
      if (url.startsWith('/api/v1/lane-addons')) {
        return jsonResponse({
          instances: [{ instance_id: 'inst-1', addon_id: 'browser', status: 'running' }],
          catalog: [{ id: 'browser', name: 'Browser', description: 'Browser addon' }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: true, data: { clients: [], inventoryComplete: true, inventoryIssues: [] } })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    // 1. Admin on Lanes & Quotas: loads runtime-probe, config/raw, fusion-runs, provider-usage-history, AND dual Personal + Host inventory
    authSession.value = makeSignedInSession({
      accountId: 'admin-rt',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-rt',
    })
    render(html`<${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/runtime-probe'))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(true)
    })
    const fusionTab = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
      .find((b) => b.textContent?.trim() === 'Fusion')!
    fusionTab.click()
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/fusion-runs'))).toBe(true)
    })
    expect(container.querySelector('[data-testid="fusion-mode-notice"]')).toBeNull()

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/provider-usage-history'))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/auth/provider-accounts'))).toBe(true)
    })
    expect(container.querySelector('[data-testid="provider-usage-mode-notice"]')).toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/runtime-probe'))).toBe(true)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(true)
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/fusion-runs'))).toBe(true)

    container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-cli-oauth-openai"]')).not.toBeNull()
    })

    // 2. Worker: Quotas skips CanAdmin setup/inventory & raw config; Tools locks Skills editor, Gate Connector bind/unbind (D4), & OAuth mutations; Addons locks Attach/Detach & Ask-Answer (D4); Efficiency skips exact-lane-runs
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({
      accountId: 'worker-rt',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/auth/provider-accounts'))).toBe(true)
      expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).not.toBeNull()
    })
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)
    const workerInvToggle = container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!
    if (workerInvToggle.getAttribute('aria-expanded') !== 'true') {
      workerInvToggle.click()
    }
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="provider-inventory-admin-locked"]')).not.toBeNull()
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const skillsTab = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
        .find((b) => b.textContent?.includes('Skills'))
      expect(btn).toBeDefined()
      return btn!
    })
    skillsTab.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="tools-skills-admin-locked"]')).not.toBeNull()
    })

    const connectorsTab = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
      .find((b) => b.textContent?.includes('Gate 커넥터'))!
    connectorsTab.click()
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/gate/connectors'))).toBe(true)
      expect(connectorsTab.getAttribute('aria-selected')).toBe('true')
    })
    const connBtns = [...container.querySelectorAll('button')].map((b) => b.textContent?.trim() ?? '')
    expect(connBtns.some((t) => t.includes('바인딩') || t.includes('해제'))).toBe(false)

    const oauthTab = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
      .find((b) => b.textContent?.includes('Keeper OAuth'))!
    oauthTab.click()
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/oauth/attached-tools'))).toBe(true)
      expect(container.querySelector('[data-testid="tools-oauth-admin-locked"]')).not.toBeNull()
    })
    expect(container.textContent).not.toContain('연결 해제')

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="addon-ask-admin-locked"]')).not.toBeNull()
    })
    const addonBtns = [...container.querySelectorAll('button')].map((b) => b.textContent?.trim() ?? '')
    expect(addonBtns.some((t) => t.includes('질문 응답 제출') || t === '연결' || t === '해제' || t.includes('Attach') || t.includes('Detach'))).toBe(false)

    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/graphql') && u.includes('EfficiencyTabCacheStatsQuery'))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/keeper-efficiency'))).toBe(true)
    })
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs'))).toBe(false)

    // 3. Admin on Addons can submit Ask-Answer
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="addon-ask-admin-locked"]')).toBeNull()
      const adminSubmitBtns = [...container.querySelectorAll('button')].filter((b) =>
        b.textContent?.includes('질문 응답 제출'),
      )
      expect(adminSubmitBtns.length).toBeGreaterThan(0)
    })
  })

  it('routes Admin Host CLI OAuth to /api/v1/setup/host-accounts/login while Personal OAuth stays on /api/v1/setup/accounts/login', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-host-oauth' })
    const loginUrls: string[] = []
    let inventoryLoaded = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/setup/host-accounts/login') && init?.method === 'POST') {
        loginUrls.push(url)
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'host-login-1', integration_id: 'openai', status: 'running' })}\n\n`,
            ))
            init.signal?.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        inventoryLoaded = true
        return jsonResponse({
          integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full', enabled: true }],
          account_emails: [],
        })
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) return jsonResponse({ provider_accounts: [], runtimes: [] })
      if (url.startsWith('/api/v1/auth/integrations')) return jsonResponse({ integrations: [] })
      if (url.startsWith('/api/v1/runtime/config/raw')) return jsonResponse({ source_revision: 'rev-1', content: '' })
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], assignments: [] })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) return jsonResponse({ state: 'unavailable', reason: 'disabled' })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(inventoryLoaded).toBe(true)
      expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).not.toBeNull()
    })
    container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')!.click()
    const hostOAuthBtn = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-cli-oauth-openai"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    hostOAuthBtn.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('host-login-1')
    })
    expect(loginUrls).toEqual(['/api/v1/setup/host-accounts/login?auth_hints=1'])
  })

  it('surfaces explicit failures in Tools/Quotas, hides remove on login accounts, and rejects deferred browser tab reads', async () => {
    // 1. QuotasTab hides 제거 on kind=login and keeps 제거 on kind=key
    authSession.value = makeSignedInSession({
      accountId: 'acc-r5',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'admin',
      csrfToken: 'csrf-r5',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/runtime/resolved')) {
        return jsonResponse({ error: 'runtime backend offline' }, 500)
      }
      if (url.includes('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [
            { provider_account_id: 'pa-login', integration_id: 'openai', kind: 'login', status: 'active' },
            { provider_account_id: 'pa-key', integration_id: 'anthropic', kind: 'key', key: 'sk-***', status: 'active' },
          ],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('할당량 요약 조회 실패')
    })
    container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')?.click()
    await flushUi(5)
    const removeBtns = [...container.querySelectorAll<HTMLButtonElement>('button')].filter((b) => b.textContent?.trim() === '제거')
    expect(removeBtns).toHaveLength(1)

    // 2. ToolsTab renders explicit error alert when /api/v1/dashboard/tools fails (500)
    render(null, { container })
    resourceCache.clearAll()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/tools')) {
        return jsonResponse({ error: 'catalog unavailable' }, 500)
      }
      if (url.includes('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({
          ok: true,
          data: {
            clients: [{ clientId: 'chrome-1', browser: 'Chrome', version: '130', transport: 'extension' }],
            inventoryIssues: [],
            inventoryComplete: true,
          },
        })
      }
      if (url.includes('/api/v1/dashboard/browser-lane/read')) {
        return jsonResponse({ ok: false, status: 'deferred', message: 'browser busy' }, 202)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('도구 카탈로그 조회 실패')
    })

    // 3. AddonsTab rejects HTTP 202 { ok: false, status: 'deferred' } on browser-lane/read instead of claiming 0 open tabs
    render(null, { container })
    resourceCache.clearAll()
    const onInspect = vi.fn()
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${onInspect} />`, { container })
    await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((b) => b.textContent?.includes('Open Tabs 읽기'))
      expect(btn).toBeDefined()
    })
    const readTabsBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes('Open Tabs 읽기'))
    readTabsBtn!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('탭 읽기 실패')
    })
    expect(onInspect).not.toHaveBeenCalled()
    expect(container.textContent).not.toContain('열린 탭 없음')
  })

  it('says a passed window reset in one word, for the card line that starts with 리셋', () => {
    const now = 1_800_000_000
    expect(formatResetCountdown(now - 60, now)).toBe('지남')
    expect(formatResetCountdown(now + 2 * 86_400 + 3600, now)).toBe('2d 1h')
    expect(formatResetCountdown(null, now)).toBe('없음')
  })


  it('says in the drawer of a resting account that it is paused and why, and in no other drawer', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: null,
          runtimes: [
            runtimeRow('quota.one', 'quota_plan', { quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 } }),
            // A second runtime of the same provider carries the same rest.
            runtimeRow('quota.two', 'quota_plan', { quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 } }),
            runtimeRow('payment.one', 'payment_plan', { quota_rest: { cause: 'payment_refused', reset_stated: false, until: nowSec + 3600 } }),
            runtimeRow('spent.one', 'spent_plan'),
            // The same provider has a separate account whose rest already ended.
            runtimeRow('over.one', 'quota_plan', { quota_rest: { cause: 'usage_read', reset_stated: true, until: nowSec - 5 } }),
          ],
          lanes: [],
          assignments: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts')) {
        // Each account lists the runtimes that use it: two accounts of one provider stay apart.
        return jsonResponse(accountsBody([
          account({ scope: 'account:1', scope_id: 'scope-quota', runtime_ids: ['quota.one', 'quota.two'], providers: [{ id: 'quota_plan', display_name: 'Quota Plan' }], state: 'not_reported_since_start', windows: [] }),
          account({ scope: 'account:2', runtime_ids: ['payment.one'], providers: [{ id: 'payment_plan', display_name: 'Payment Plan' }], state: 'not_reported_since_start', windows: [] }),
          account({ scope: 'account:4', scope_id: 'scope-over', runtime_ids: ['over.one'], providers: [{ id: 'quota_plan', display_name: 'Over Plan' }], state: 'not_reported_since_start', windows: [] }),
          // In Tier 1 by its usage, not by a rest.
          account({
            scope: 'account:3',
            runtime_ids: ['spent.one'],
            providers: [{ id: 'spent_plan', display_name: 'Spent Plan' }],
            state: 'reported',
            windows: [{
              limit_id: '7d',
              window: { kind: 'seven_day' },
              utilization: { unit: 'fraction', value: 1 },
              resets_at: nowSec + 86_400,
              observed_at: nowSec,
              source: 'cli',
              role: 'gates_model_calls',
            }],
          }),
        ]))
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'no history' })
      }
      if (url.startsWith('/api/v1/setup/inventory')) return jsonResponse({ integrations: [] })
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-account-scope-over"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="paused-runtimes-panel"]')).not.toBeNull()
    })
    const restLineOf = (scopeId: string) => {
      ;(container.querySelector(`[data-testid="qo-account-${scopeId}"]`) as HTMLButtonElement).click()
      const drawer = document.createElement('div')
      render(onInspect.mock.calls.at(-1)![0].render(), { container: drawer })
      return drawer.querySelector('[data-testid="quota-detail-rest"]')?.textContent?.replace(/\s+/g, ' ').trim() ?? null
    }
    // The words are the paused panel's words for the cause.
    expect(restLineOf('scope-quota')).toBe('일시 중지 · 한도 초과')
    expect(restLineOf('scope-payment_plan')).toBe('일시 중지 · 결제 거절')
    expect(restLineOf('scope-spent_plan')).toBeNull()
    // The drawer of the rest that is over says nothing of a pause.
    expect(restLineOf('scope-over')).toBeNull()
    // The open panel says of that rest, next to its label, that the time has passed,
    // and says it once. The rest's own row keeps its word.
    const panel = container.querySelector('[data-testid="paused-runtimes-panel"]')?.textContent ?? ''
    expect(panel).toContain('가장 빠른 해제 시각 지남')
    expect(panel).not.toContain('가장 빠른 해제 해제됨')
    expect(panel).toContain('해제됨')
  })

  // The server refuses both Admin reads with 403; the whoami the transport
  // sends on a 403 answers with `whoamiRole` for the same account.
  const refusedAccountsFetch = (whoamiRole: 'admin' | 'worker', seen: string[]) => vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    seen.push(url)
    if (url.startsWith('/api/v1/auth/whoami')) {
      return jsonResponse({ principal: { kind: 'human', id: 'acct-admin-1' }, role: whoamiRole })
    }
    if (url.startsWith('/api/v1/runtime/resolved')) {
      return jsonResponse({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], assignments: [] })
    }
    if (url.startsWith('/api/v1/runtime/accounts') || url.startsWith('/api/v1/dashboard/provider-usage-history')) {
      return jsonResponse({ error: ACCOUNTS_REFUSAL }, 403)
    }
    if (url.startsWith('/api/v1/setup/inventory')) return jsonResponse({ integrations: [] })
    return jsonResponse({})
  }) as typeof fetch

  it.each(['quotas', 'efficiency'] as const)(
    'shows a 403 to an Admin session on %s as a failed read with its error while the role re-check keeps Admin',
    async (subroute) => {
      const seen: string[] = []
      globalThis.fetch = refusedAccountsFetch('admin', seen)
      render(html`<${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        expect(container.textContent).toContain(ACCOUNTS_REFUSAL)
        expect(seen.some((u) => u.startsWith('/api/v1/auth/whoami'))).toBe(true)
      })
      await flushUi(25)
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })
      expect(container.textContent).not.toContain(OPERATOR_ACCOUNTS_ADMIN_ONLY)
      expect(container.querySelector('[data-testid="quota-accounts-admin-only"]')).toBeNull()
      if (subroute === 'quotas') {
        const alerts = [...container.querySelectorAll('[role="alert"]')].map((el) => el.textContent ?? '')
        expect(alerts.some((text) => text.includes(ACCOUNTS_REFUSAL))).toBe(true)
      }
    },
  )

  it.each(['quotas', 'efficiency'] as const)(
    'ends on the admin-only line on %s when the role re-check after a 403 finds the session lost Admin',
    async (subroute) => {
      const seen: string[] = []
      globalThis.fetch = refusedAccountsFetch('worker', seen)
      render(html`<${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
        expect(container.textContent).toContain(OPERATOR_ACCOUNTS_ADMIN_ONLY)
      })
      expect(seen.some((u) => u.startsWith('/api/v1/runtime/accounts') || u.startsWith('/api/v1/dashboard/provider-usage-history')))
        .toBe(true)
      expect(container.textContent).not.toContain(ACCOUNTS_REFUSAL)
      if (subroute === 'quotas') {
        expect(container.querySelector('[data-testid="quota-accounts-admin-only"]')).not.toBeNull()
      }
    },
  )

  it('keeps the last accounts read on Quotas through a passing error and says the refresh failed', async () => {
    let accountsDown = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({
          config_path: 'runtime.toml', default_route: 'default', default_runtime: null,
          runtimes: [runtimeRow('acme.coder', 'acme')], lanes: [], assignments: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/accounts')) {
        if (accountsDown) return jsonResponse({ error: 'accounts store restarting' }, 503)
        return jsonResponse(accountsBody([account({
          scope: 'account:1',
          runtime_ids: ['acme.coder'],
          providers: [{ id: 'acme', display_name: 'Acme Coding' }],
          state: 'not_reported_since_start',
          windows: [],
        })]))
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) return jsonResponse({ state: 'unavailable', reason: 'no history' })
      if (url.startsWith('/api/v1/setup/inventory')) return jsonResponse({ integrations: [] })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-account-scope-acme"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="quota-accounts-refresh-failed"]')).toBeNull()

    accountsDown = true
    const retained = await loadRuntimeAccounts('manual')
    expect(retained).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 503 } })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quota-accounts-refresh-failed"]')?.textContent)
        .toContain('accounts store restarting')
    })
    expect(container.querySelector('[data-testid="qo-account-scope-acme"]')).not.toBeNull()
  })

  it('keeps the last Keeper costs on Efficiency through a retryable refresh failure and says the refresh failed', async () => {
    let costsDown = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/dashboard/keeper-costs')) {
        if (costsDown) return jsonResponse({ error: 'costs computation timed out' }, 504)
        return jsonResponse({
          window_minutes: 1440,
          keepers: [{
            keeper_name: 'cost-keeper-a',
            total_cost_usd: 2.5,
            cost_reported_samples: 3,
            cost_unreported_samples: 0,
            total_input_tokens: 3000,
            total_output_tokens: 600,
            total_tokens: 3600,
            tokens_reported_samples: 3,
            p50_latency_ms: 400,
            p95_latency_ms: 900,
            sample_count: 3,
          }],
        })
      }
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        return jsonResponse({
          data: {
            cacheStats: {
              entries: 1, fresh: 1, stale: 0, expired: 0, computing: 0,
              maxEntries: 10, hitsTotal: 1, missesTotal: 1, hitRatio: 0.5,
              timeoutCircuitOpen: 0, timeoutCircuitTracked: 0, entriesTruncatedTo: 50, entryDetails: [],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/models/metrics')) return jsonResponse({ models: [] })
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/keeper-efficiency')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('cost-keeper-a')
    })
    expect(container.querySelector('[data-testid="efficiency-costs-refresh-failed"]')).toBeNull()

    costsDown = true
    const refresh = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '새로고침')
    expect(refresh).toBeDefined()
    refresh!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="efficiency-costs-refresh-failed"]')?.textContent)
        .toContain('마지막 조회 · 갱신 실패')
    })
    expect(container.textContent).toContain('cost-keeper-a')
    expect(container.textContent).not.toContain('Keeper 비용 조회 실패')
    expect(container.textContent).not.toContain('기록된 Keeper 비용 데이터가 없습니다.')
  })

  it('says a passed soonest release once, as a time that has passed', () => {
    const now = new Date(2026, 10, 26, 10, 0, 0).getTime() / 1000
    const ahead = formatReleaseSummary(now + 300, false, now)
    expect(ahead.hasPassed).toBe(false)
    expect(soonestReleaseWords(ahead)).toBe('가장 빠른 해제 5분 후 (오늘 10:05) · 예상')
    const passed = formatReleaseSummary(now - 60, true, now)
    expect(passed.hasPassed).toBe(true)
    expect(soonestReleaseWords(passed)).toBe('가장 빠른 해제 시각 지남 (오늘 09:59)')
    // No time stated: nothing has passed.
    const unknown = formatReleaseSummary(null, true, now)
    expect(unknown.hasPassed).toBe(false)
    expect(soonestReleaseWords(unknown)).toBe('가장 빠른 해제 미정')
  })

  it('looks at the clock again when a rest is over, and no later than the longest wait', () => {
    const nowMs = 1_800_000_000_000
    const nowUnix = nowMs / 1000
    // Nothing rests: the tab sets no timer.
    expect(restClockDelayMs([], nowMs)).toBeNull()
    // The next end is far: the tab looks again after the longest wait.
    expect(restClockDelayMs([nowUnix + 600, nowUnix + 86_400], nowMs)).toBe(30_000)
    // The next end is near: a second after it, when the server no longer reports the rest.
    expect(restClockDelayMs([nowUnix + 600, nowUnix + 12], nowMs)).toBe(13_000)
    // A rest that is over sets no time of its own: the read for it is the next look.
    expect(restClockDelayMs([nowUnix - 5], nowMs)).toBe(30_000)
    expect(restClockDelayMs([nowUnix - 5, nowUnix + 3], nowMs)).toBe(4_000)

    expect(someRestIsOver([nowUnix + 600], nowMs)).toBe(false)
    expect(someRestIsOver([nowUnix + 600, nowUnix], nowMs)).toBe(true)
    expect(someRestIsOver([], nowMs)).toBe(false)
  })

  it('counts a rest down on the open Quotas tab and reads again once it is over, with no press', async () => {
    vi.useFakeTimers()
    try {
      vi.setSystemTime(new Date('2026-11-26T03:00:00Z'))
      // Ten and a half minutes: the minute the tab shows does not hang on
      // how many milliseconds the reads below take.
      const restEndUnix = Date.now() / 1000 + 630
      let resolvedReads = 0
      // The answers follow the clock as the server's do: the rest is in them until its end.
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/runtime/resolved')) {
          resolvedReads += 1
          const resting = Date.now() / 1000 < restEndUnix
          return jsonResponse({
            config_path: 'runtime.toml',
            default_route: 'default',
            default_runtime: null,
            runtimes: [{
              id: 'acme.coder',
              provider: 'acme_coding',
              provider_id: 'acme_coding',
              model: 'acme-coder-2',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: 16_384,
              is_local: false,
              is_default: false,
              quota_rest: resting ? { cause: 'provider_quota_refused', reset_stated: true, until: restEndUnix } : null,
            }],
            lanes: [],
            assignments: [],
          })
        }
        if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
          return jsonResponse({ state: 'unavailable', reason: 'no history' })
        }
        if (url.startsWith('/api/v1/setup/inventory')) return jsonResponse({ integrations: [] })
        return jsonResponse({})
      }) as typeof fetch

      render(
        html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      const head = () => container.querySelector('[data-testid="paused-panel-toggle"]')?.textContent ?? ''
      const summary = () => container.querySelector('[data-testid="qo-standing-all"]')?.textContent ?? ''
      // An answer's body is read outside the faked clock: wait for it in real time.
      await vi.waitFor(() => {
        expect(head()).toContain('가장 빠른 해제 10분 후')
      }, { timeout: 5000 })
      expect(summary()).toContain('0 / 1')
      expect(summary()).toContain('쉼 1')
      expect(resolvedReads).toBe(1)

      // Five minutes on, nothing pressed: the countdown has moved and nothing was read.
      await vi.advanceTimersByTimeAsync(5 * 60_000)
      expect(head()).toContain('가장 빠른 해제 5분 후')
      expect(resolvedReads).toBe(1)

      // A second after the end the tab reads, and the runtime is no longer listed as paused.
      await vi.advanceTimersByTimeAsync(5 * 60_000 + 32_000)
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="paused-runtimes-panel"]')).toBeNull()
      }, { timeout: 5000 })
      expect(resolvedReads).toBe(2)
      expect(summary()).toContain('1 / 1')
      expect(summary()).not.toContain('쉼')

      // Nothing rests: the tab sets no further timer and reads no more.
      await vi.advanceTimersByTimeAsync(10 * 60_000)
      expect(resolvedReads).toBe(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it('surfaces HTTP 200 verification failure/unavailable/malformed payloads as errors instead of green success toast', async () => {
    resetShellStateForTests()
    authSession.value = makeSignedInSession({
      accountId: 'user-verify-1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'csrf-verify',
    })

    const verifyPayloads: unknown[] = [
      {
        verification: {
          schema: 'masc.runtime_verification.v1',
          runtime_id: 'pa-codex-01.gpt-5-codex',
          model: 'gpt-5-codex',
          observed_model: null,
          status: 'failed',
          checks: { response: false, tool_called: false, tool_roundtrip: false },
          failure: {
            code: 'key_refused',
            message: 'The provider refused the API key of this account.',
            detail: null,
          },
        },
        runtime: null,
      },
      {
        verification: {
          schema: 'masc.runtime_verification.v1',
          runtime_id: 'pa-codex-01.gpt-5-codex',
          model: 'gpt-5-codex',
          observed_model: null,
          status: 'unavailable',
          checks: { response: false, tool_called: false, tool_roundtrip: false },
          failure: {
            code: 'client_not_authenticated',
            message: 'The configured client reports no sign-in.',
            detail: null,
          },
        },
        runtime: null,
      },
      { ok: true },
      {
        verification: {
          schema: 'masc.runtime_verification.v1',
          runtime_id: 'pa-codex-01.gpt-5-codex',
          model: 'gpt-5-codex',
          observed_model: 'gpt-5-codex',
          status: 'verified',
          checks: { response: true, tool_called: true, tool_roundtrip: true },
          failure: null,
        },
        runtime: { runtime_id: 'pa-codex-01.gpt-5-codex', record: 'made' },
      },
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        return jsonResponse(verifyPayloads.shift() ?? {})
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-codex-01',
            integration_id: 'openai_codex',
            kind: 'key',
          }],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({
          integrations: [{
            integration_id: 'openai_codex',
            display_name: 'OpenAI Codex',
            connect: ['login', 'key'],
            models: ['gpt-5-codex'],
            calls: 'allowed',
          }],
        })
      }
      if (url.startsWith('/api/v1/runtime/resolved')) {
        return jsonResponse({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], assignments: [] })
      }
      if (url.startsWith('/api/v1/dashboard/provider-usage-history')) {
        return jsonResponse({ state: 'unavailable', reason: 'no history yet' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    const invToggle = await vi.waitFor(() => {
      const el = container.querySelector<HTMLButtonElement>('[data-testid="provider-inventory-toggle"]')
      expect(el?.textContent).toContain('1개 계정')
      return el!
    })
    invToggle.click()
    await flushUi(15)

    const clickVerify = () => {
      const btn = Array.from(container.querySelectorAll('button')).find((b) =>
        b.textContent?.trim() === '검증',
      ) as HTMLButtonElement
      expect(btn).toBeDefined()
      btn.click()
    }

    // 1. HTTP 200 with verification.status === "failed" -> error banner + error toast, NO green success
    clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The provider refused the API key of this account.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    expect(shellToasts.value.at(-1)?.message).toContain('The provider refused the API key of this account.')

    // 2. HTTP 200 with verification.status === "unavailable" -> error banner + error toast, NO green success
    clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The configured client reports no sign-in.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 3. HTTP 200 with malformed payload -> fail-closed error banner + error toast, NO green success
    clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('서버 검증 응답 형식을 읽지 못했습니다.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 4. HTTP 200 with verification.status === "verified" + runtime -> clears error banner and emits green success toast
    clickVerify()
    await vi.waitFor(() => {
      expect(shellToasts.value.at(-1)?.tone).toBe('success')
    })
    expect(shellToasts.value.at(-1)?.message).toContain('pa-codex-01 (gpt-5-codex) 계정 검증 완료.')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('loads ToolsTab MCP clients via Relay Query.mcpClients and surfaces readFailures', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        return jsonResponse({
          data: {
            mcpClients: {
              generatedAt: '2026-12-07T11:00:00Z',
              readFailures: ['keeper registry timeout'],
              clients: [
                {
                  id: 'TWNwQ2xpZW50OmNvZGV4LTAx',
                  name: 'codex-01',
                  agentType: 'mcp',
                  keeperName: 'sangsu',
                  keeperId: 'k-1',
                  status: 'BUSY',
                  source: 'AGENT_RECORD',
                  currentTask: 'task-99',
                  sessionBoundAt: '2026-12-07T10:50:00Z',
                  lastSeen: '2026-12-07T10:59:00Z',
                  capabilities: ['code'],
                },
              ],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const clientsTabBtn = Array.from(container.querySelectorAll('button[role="tab"]'))
      .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement | undefined
    expect(clientsTabBtn).toBeDefined()
    clientsTabBtn!.click()

    await vi.waitFor(() => {
      expect(container.textContent).toContain('codex-01')
    })
    expect(container.textContent).toContain('busy')
    expect(container.querySelector('[data-testid="mcp-clients-read-failures"]')?.textContent)
      .toContain('keeper registry timeout')
    expect(seenUrls.some((u) => u.startsWith('/graphql?query=') && u.includes('ToolsTabMcpClientsQuery'))).toBe(true)
    expect(
      seenUrls.every(
        (u) =>
          u.startsWith('/api/v1/tool-metrics/series')
          || u.startsWith('/api/v1/dashboard/tools')
          || u.startsWith('/graphql?query='),
      ),
    ).toBe(true)
  })

  function makeMcpClientsPayload(overrides?: {
    readonly id?: string
    readonly name?: string
    readonly status?: string
    readonly keeperName?: string | null
    readonly readFailures?: readonly string[]
  }) {
    return {
      data: {
        mcpClients: {
          generatedAt: '2026-12-07T11:00:00Z',
          readFailures: overrides?.readFailures ?? [],
          clients: [
            {
              id: overrides?.id ?? 'TWNwQ2xpZW50OmNvZGV4LTAx',
              name: overrides?.name ?? 'codex-01',
              agentType: 'mcp',
              keeperName: overrides?.keeperName === undefined ? 'sangsu' : overrides.keeperName,
              keeperId: 'k-1',
              status: overrides?.status ?? 'BUSY',
              source: 'AGENT_RECORD',
              currentTask: 'task-99',
              sessionBoundAt: '2026-12-07T10:50:00Z',
              lastSeen: '2026-12-07T10:59:00Z',
              capabilities: ['code'],
            },
          ],
        },
      },
    }
  }

  it('mcp-clients refresh button still requests when the preload settled before the section mounted', async () => {
    const gqlCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeMcpClientsPayload({ name: 'settled-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    preloadToolsTabMcpClients()
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const clientsTabBtn = Array.from(container.querySelectorAll('button[role="tab"]'))
      .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement
    fireEvent.click(clientsTabBtn)
    await waitFor(() => {
      expect(container.textContent).toContain('settled-client')
    })
    expect(gqlCalls).toHaveLength(1)

    fireEvent.click(container.querySelector('[data-testid="mcp-clients-refresh-btn"]') as HTMLButtonElement)
    await waitFor(() => expect(gqlCalls).toHaveLength(2))
  })

  it('preloadToolsTabMcpClients() + ToolsTab mount consumes preloaded query in 1 GET /graphql fetch total', async () => {
    const gqlCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeMcpClientsPayload({ name: 'preloaded-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    preloadToolsTabMcpClients()
    expect(gqlCalls).toHaveLength(1)
    expect(gqlCalls[0]).toContain('/graphql?query=')

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const clientsTabBtn = Array.from(container.querySelectorAll('button[role="tab"]'))
      .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement
    fireEvent.click(clientsTabBtn)

    await waitFor(() => {
      expect(container.textContent).toContain('preloaded-client')
    })
    expect(container.textContent).toContain('active')
    expect(gqlCalls).toHaveLength(1)
  })

  /**
   * Moves the clock the read cache measures TTLs by and nothing else, so a
   * test can reopen a view after the TTL without waiting for it.
   */
  function startClock(): { readonly advance: (ms: number) => void } {
    vi.useFakeTimers({ toFake: ['Date'] })
    let now = Date.UTC(2026, 11, 8, 0, 0, 0)
    vi.setSystemTime(now)
    return {
      advance: (ms) => {
        now += ms
        vi.setSystemTime(now)
      },
    }
  }

  const openMcpClients = (root: HTMLElement) =>
    fireEvent.click(
      Array.from(root.querySelectorAll('button[role="tab"]'))
        .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement,
    )

  it('ToolsTab MCP clients remount keeps the answer within the TTL and reads again once it has passed', async () => {
    const clock = startClock()
    try {
      let gqlCallCount = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
        if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
        if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
          gqlCallCount += 1
          return jsonResponse(
            makeMcpClientsPayload(
              gqlCallCount === 1
                ? { name: 'client-v1', status: 'LISTENING' }
                : { name: 'client-v2', status: 'ACTIVE' },
            ),
          )
        }
        return jsonResponse({})
      }) as typeof fetch

      const first = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      openMcpClients(first.container)
      await waitFor(() => {
        expect(first.container.textContent).toContain('client-v1')
      })
      expect(gqlCallCount).toBe(1)
      first.unmount()

      // Within the TTL the sub-section opens on the answer the store holds.
      clock.advance(MCP_CLIENTS_TTL_MS - 1)
      const second = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      openMcpClients(second.container)
      await waitFor(() => {
        expect(second.container.textContent).toContain('client-v1')
      })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(1)
      second.unmount()

      clock.advance(2)
      const third = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      try {
        openMcpClients(third.container)
        await waitFor(() => {
          expect(third.container.textContent).toContain('client-v2')
        })
        expect(third.container.textContent).toContain('active')
        expect(gqlCallCount).toBe(2)
      } finally {
        third.unmount()
      }
    } finally {
      vi.useRealTimers()
    }
  })

  it('ToolsTab MCP clients initial fetch failure -> unmount -> remount retries and recovers automatically', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return jsonResponse({ errors: [{ message: 'mcp clients backend unavailable' }] })
        }
        return jsonResponse(makeMcpClientsPayload({ name: 'recovered-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      const first = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      fireEvent.click(
        Array.from(first.container.querySelectorAll('button[role="tab"]'))
          .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement,
      )
      await waitFor(() => {
        expect(first.container.querySelector('[data-testid="mcp-clients-error"]')?.textContent)
          .toContain('mcp clients backend unavailable')
      })
      expect(gqlCallCount).toBe(1)

      first.unmount()

      const second = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      try {
        fireEvent.click(
          Array.from(second.container.querySelectorAll('button[role="tab"]'))
            .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement,
        )
        await waitFor(() => {
          expect(second.container.textContent).toContain('recovered-client')
        })
        expect(gqlCallCount).toBe(2)
      } finally {
        second.unmount()
      }
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('ToolsTab MCP clients updates rendered row live via commitLocalUpdate with 0 network requests', async () => {
    let gqlCallCount = 0
    const clientId = 'TWNwQ2xpZW50OmxpdmUtMDE='
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ id: clientId, name: 'live-client', status: 'LISTENING' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    fireEvent.click(
      Array.from(container.querySelectorAll('button[role="tab"]'))
        .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement,
    )
    await waitFor(() => {
      expect(container.textContent).toContain('live-client')
      expect(container.textContent).toContain('listening')
    })
    expect(gqlCallCount).toBe(1)

    act(() => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const record = store.get(clientId)
        record?.setValue('live-client-mutated', 'name')
        record?.setValue('BUSY', 'status')
      })
    })

    await waitFor(() => {
      expect(container.textContent).toContain('live-client-mutated')
      expect(container.textContent).toContain('busy')
    })
    expect(gqlCallCount).toBe(1)
  })

  it('ToolsTab MCP clients keeps existing rows mounted during in-flight refresh without Suspense unmount and updates on resolve', async () => {
    let gqlCallCount = 0
    let resolveSecond!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return jsonResponse(makeMcpClientsPayload({ name: 'before-refresh', status: 'LISTENING' }))
        }
        return new Promise<Response>((resolve) => {
          resolveSecond = resolve
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    fireEvent.click(
      Array.from(container.querySelectorAll('button[role="tab"]'))
        .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement,
    )
    await waitFor(() => {
      expect(container.textContent).toContain('before-refresh')
    })
    const tableBefore = container.querySelector('[data-testid="mcp-clients-table"]')
    expect(tableBefore).not.toBeNull()

    const refreshBtn = container.querySelector('[data-testid="mcp-clients-refresh-btn"]') as HTMLButtonElement
    fireEvent.click(refreshBtn)

    await waitFor(() => expect(gqlCallCount).toBe(2))
    expect(container.querySelector('[data-testid="mcp-clients-table"]')).toBe(tableBefore)
    expect(container.querySelector('[data-testid="mcp-clients-loading"]')).toBeNull()
    expect(container.textContent).toContain('before-refresh')
    expect(refreshBtn.disabled).toBe(true)

    resolveSecond(jsonResponse(makeMcpClientsPayload({ name: 'after-refresh', status: 'ACTIVE' })))

    await waitFor(() => {
      expect(container.textContent).toContain('after-refresh')
      expect(container.textContent).toContain('active')
    })
    expect(refreshBtn.disabled).toBe(false)
  })

  it('ToolsTab enters on default catalog with 0 mcpClients requests, then catalog -> clients -> catalog -> clients reads again only once the TTL has passed', async () => {
    const clock = startClock()
    try {
      let gqlCallCount = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
        if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
        if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
          gqlCallCount += 1
          return jsonResponse(
            makeMcpClientsPayload(
              gqlCallCount === 1
                ? { name: 'first-open-client', status: 'LISTENING' }
                : { name: 'second-open-client', status: 'ACTIVE' },
            ),
          )
        }
        return jsonResponse({})
      }) as typeof fetch

      render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="runtime-tools-tab"]')).not.toBeNull()
      })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(0)

      const findTab = (label: string) =>
        Array.from(container.querySelectorAll('button[role="tab"]'))
          .find((b) => b.textContent?.includes(label)) as HTMLButtonElement

      fireEvent.click(findTab('MCP 클라이언트'))
      await waitFor(() => {
        expect(container.textContent).toContain('first-open-client')
      })
      expect(gqlCallCount).toBe(1)

      fireEvent.click(findTab('Tools 카탈로그'))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="mcp-clients-body"]')).toBeNull()
      })
      expect(gqlCallCount).toBe(1)

      // Reopened within the TTL: the answer it has is shown, nothing is read.
      clock.advance(MCP_CLIENTS_TTL_MS - 1)
      fireEvent.click(findTab('MCP 클라이언트'))
      await waitFor(() => {
        expect(container.textContent).toContain('first-open-client')
      })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(1)

      // Reopened after it: the answer is read again.
      fireEvent.click(findTab('Tools 카탈로그'))
      clock.advance(2)
      fireEvent.click(findTab('MCP 클라이언트'))
      await waitFor(() => {
        expect(container.textContent).toContain('second-open-client')
        expect(container.textContent).toContain('active')
      })
      expect(gqlCallCount).toBe(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it('ToolsTab MCP clients replaces a read that is out when a clients change arrives, and the replaced read never draws', async () => {
    const observerListeners = new Set<(frame: observer.ObserverFrame) => void>()
    const spy = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      observerListeners.add(listener)
      return () => {
        observerListeners.delete(listener)
      }
    })
    const emitObserverFrame = (frame: observer.ObserverFrame) => {
      for (const listener of observerListeners) listener(frame)
    }

    let gqlCallCount = 0
    let resolveSecond!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return jsonResponse(makeMcpClientsPayload({ name: 'initial-client', status: 'LISTENING' }))
        }
        if (gqlCallCount === 2) {
          return new Promise<Response>((resolve) => {
            resolveSecond = resolve
          })
        }
        return jsonResponse(makeMcpClientsPayload({ name: 'post-signal-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      openMcpClients(container)

      await waitFor(() => {
        expect(container.textContent).toContain('initial-client')
      })
      expect(gqlCallCount).toBe(1)

      // Unrelated SSE topic should NOT refetch mcpClients
      emitObserverFrame({ id: 'u1', event: 'tools', data: { topic: 'tools' }, raw: '{}' })
      await new Promise((r) => setTimeout(r, 500))
      expect(gqlCallCount).toBe(1)

      // Start manual refresh #1 (gqlCallCount -> 2), keep it in-flight
      const refreshBtn = container.querySelector('[data-testid="mcp-clients-refresh-btn"]') as HTMLButtonElement
      fireEvent.click(refreshBtn)
      await waitFor(() => expect(gqlCallCount).toBe(2))

      // A clients change arrives while that read is out: it is not dropped.
      // The read that started before it cannot hold the change, so it is
      // replaced by one that starts after it.
      emitObserverFrame({ id: 'c1', event: 'clients', data: { topic: 'clients' }, raw: '{}' })
      await waitFor(() => {
        expect(gqlCallCount).toBe(3)
        expect(container.textContent).toContain('post-signal-client')
        expect(container.textContent).toContain('active')
      })

      // The replaced read answers late; what it carries is not drawn.
      resolveSecond(jsonResponse(makeMcpClientsPayload({ name: 'stale-during-signal', status: 'BUSY' })))
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(container.textContent).toContain('post-signal-client')
      expect(container.textContent).not.toContain('stale-during-signal')
      expect(gqlCallCount).toBe(3)
    } finally {
      spy.mockRestore()
    }
  })

  it('ToolsTab MCP clients reads on its own Observer topics, on reconnect and resync, and not on other topics', async () => {
    const frameListeners = new Set<(frame: observer.ObserverFrame) => void>()
    const reconnectListeners = new Set<() => void>()
    const resyncListeners = new Set<(reason: string) => void>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => {
        frameListeners.delete(listener)
      }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => {
        reconnectListeners.delete(listener)
      }
    })
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.add(listener)
      return () => {
        resyncListeners.delete(listener)
      }
    })
    const emitTopic = (topic: string) => {
      for (const listener of frameListeners) listener({ id: topic, event: topic, data: { topic }, raw: '{}' })
    }

    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ name: `client-read-${gqlCallCount}` }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openMcpClients(container)
    await waitFor(() => {
      expect(container.textContent).toContain('client-read-1')
    })

    // A topic of the other sub-sections starts no read of the clients.
    emitTopic('tools')
    emitTopic('skills')
    await new Promise((r) => setTimeout(r, 500))
    expect(gqlCallCount).toBe(1)

    let expected = 1
    for (const topic of ['clients', 'ide_presence', 'dataset_invalidation']) {
      expected += 1
      emitTopic(topic)
      await waitFor(() => expect(gqlCallCount).toBe(expected))
      await waitFor(() => expect(container.textContent).toContain(`client-read-${expected}`))
    }

    expected += 1
    act(() => {
      for (const listener of reconnectListeners) listener()
    })
    await waitFor(() => expect(gqlCallCount).toBe(expected))
    await waitFor(() => expect(container.textContent).toContain(`client-read-${expected}`))

    expected += 1
    act(() => {
      for (const listener of resyncListeners) listener('observer_eof')
    })
    await waitFor(() => expect(gqlCallCount).toBe(expected))
    await waitFor(() => expect(container.textContent).toContain(`client-read-${expected}`))

    // The button always reads, however fresh the answer is.
    expected += 1
    fireEvent.click(container.querySelector('[data-testid="mcp-clients-refresh-btn"]') as HTMLButtonElement)
    await waitFor(() => expect(gqlCallCount).toBe(expected))
  })

  it('ToolsTab MCP clients says why a read failed or was refused, and reads again from the retry button', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) return jsonResponse({ errors: [{ message: 'mcp backend down' }] })
        if (gqlCallCount === 2) return jsonResponse(makeMcpClientsPayload({ status: 'BOGUS' }))
        return jsonResponse(makeMcpClientsPayload({ name: 'after-retry-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      openMcpClients(container)

      // The first read did not answer: the reason, and a way to ask again.
      await waitFor(() => {
        expect(container.querySelector('[data-testid="mcp-clients-error"]')?.textContent)
          .toContain('mcp backend down')
      })
      fireEvent.click(container.querySelector('[data-testid="mcp-clients-retry-btn"]') as HTMLButtonElement)

      // The second answered, with a status this build does not know: refused.
      await waitFor(() => {
        expect(container.querySelector('[data-testid="mcp-clients-error"]')?.textContent)
          .toContain('AgentStatus')
      })
      expect(gqlCallCount).toBe(2)
      fireEvent.click(container.querySelector('[data-testid="mcp-clients-retry-btn"]') as HTMLButtonElement)

      // The refusal does not outlive the answer it was made about.
      await waitFor(() => {
        expect(container.textContent).toContain('after-retry-client')
      })
      expect(container.querySelector('[data-testid="mcp-clients-error"]')).toBeNull()
      expect(gqlCallCount).toBe(3)
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('ToolsTab MCP clients marks an answer it cannot draw stale each time it is refused, so reopening reads again', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        // A newer server can give a client a status this bundle does not know.
        if (gqlCallCount <= 3) return jsonResponse(makeMcpClientsPayload({ status: 'BOGUS' }))
        return jsonResponse(makeMcpClientsPayload({ name: 'drawable-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch
    const findTab = (label: string) =>
      Array.from(container.querySelectorAll('button[role="tab"]'))
        .find((b) => b.textContent?.includes(label)) as HTMLButtonElement
    const reopen = () => {
      fireEvent.click(findTab('Tools 카탈로그'))
      fireEvent.click(findTab('MCP 클라이언트'))
    }
    // The read has ended and what the section made of its answer has been done.
    const readEnded = async () => {
      await waitFor(() => expect(resourceCache.isFetching(mcpClientsRead.key)).toBe(false))
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    }

    try {
      render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      fireEvent.click(findTab('MCP 클라이언트'))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="mcp-clients-error"]')?.textContent).toContain('AgentStatus')
      })
      await readEnded()
      expect(gqlCallCount).toBe(1)

      // Reopened within the TTL: an answer that could be drawn would be kept.
      reopen()
      await waitFor(() => expect(gqlCallCount).toBe(2))
      await readEnded()

      // A read that started after the refusal brought the same answer again,
      // and the read recorded it as current once more.
      fireEvent.click(container.querySelector('[data-testid="mcp-clients-retry-btn"]') as HTMLButtonElement)
      await waitFor(() => expect(gqlCallCount).toBe(3))
      await readEnded()
      expect(container.querySelector('[data-testid="mcp-clients-error"]')?.textContent).toContain('AgentStatus')

      reopen()
      await waitFor(() => expect(container.textContent).toContain('drawable-client'))
      expect(gqlCallCount).toBe(4)
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('ToolsTab MCP clients start no read for a session that may not read the member workspace', async () => {
    authSession.value = makePlayerSession()
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) gqlCallCount += 1
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openMcpClients(container)
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(gqlCallCount).toBe(0)
    expect(container.querySelector('[data-testid="tools-section-mode-notice"]')).not.toBeNull()
  })

  it('ToolsTab MCP clients press judges the session as it is at the press, and the section reads once when it mounts', async () => {
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ name: 'pressed-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const clientsButton = Array.from(container.querySelectorAll('button[role="tab"]'))
      .find((b) => b.textContent?.includes('MCP 클라이언트')) as HTMLButtonElement
    // The session stops being a member in the same tick as the press, before
    // the tab has drawn again: the press runs on what the last draw knew.
    act(() => {
      authSession.value = { kind: 'probing' }
      clientsButton.click()
    })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(gqlCallCount).toBe(0)

    // The session is known again: the section mounts and reads, once.
    act(() => {
      authSession.value = makeSignedInSession({ role: 'admin' })
    })
    await waitFor(() => {
      expect(container.textContent).toContain('pressed-client')
    })
    expect(gqlCallCount).toBe(1)
  })

  it('ToolsTab MCP clients leave the answer of a session that ended while a read was out out of the next session', async () => {
    let gqlCallCount = 0
    let resolveFirst!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return new Promise<Response>((resolve) => {
            resolveFirst = resolve
          })
        }
        return jsonResponse(makeMcpClientsPayload({ name: 'next-session-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openMcpClients(container)
    await waitFor(() => expect(gqlCallCount).toBe(1))

    act(() => {
      bumpSessionEpoch()
    })
    await waitFor(() => {
      expect(gqlCallCount).toBe(2)
      expect(container.textContent).toContain('next-session-client')
    })

    // The first session's read answers late: its answer is for a store nothing reads.
    resolveFirst(jsonResponse(makeMcpClientsPayload({ name: 'ended-session-client' })))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(container.textContent).toContain('next-session-client')
    expect(container.textContent).not.toContain('ended-session-client')
    expect(gqlCallCount).toBe(2)
  })

  it('ToolsTab MCP clients read again, with no error shown, when another query left the shared store holding only part of an answer', async () => {
    const clientRow = (id: string, name: string) => ({
      id,
      name,
      agentType: 'mcp',
      keeperName: null,
      keeperId: null,
      status: 'ACTIVE',
      source: 'AGENT_RECORD',
      currentTask: null,
      sessionBoundAt: null,
      lastSeen: null,
      capabilities: [],
    })
    let toolsReads = 0
    let releaseSecond!: () => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        toolsReads += 1
        const clients = toolsReads === 1
          ? [clientRow('ID-A', 'client-a')]
          : [clientRow('ID-A', 'client-a'), clientRow('ID-C', 'client-c-new')]
        const body = { data: { mcpClients: { generatedAt: '2026-12-07T11:00:00Z', readFailures: [], clients } } }
        if (toolsReads === 2) {
          return new Promise<Response>((resolve) => {
            releaseSecond = () => resolve(jsonResponse(body))
          })
        }
        return jsonResponse(body)
      }
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) {
        // The Lanes read: the same list, each client by id, name and status only.
        return jsonResponse({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            mcpClients: {
              readFailures: [],
              clients: [
                { id: 'ID-A', name: 'client-a', status: 'BUSY' },
                { id: 'ID-C', name: 'client-c-new', status: 'ACTIVE' },
              ],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const first = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    openMcpClients(first.container)
    await waitFor(() => expect(first.container.textContent).toContain('client-a'))
    first.unmount()

    // Lanes reads while the sub-section is closed and adds a client the sub-section never read.
    await act(async () => {
      await fetchRelayQuery<WorkflowsTabQuery>(workflowsTabQueryNode, {}, { environment: getRelayEnvironment() })
    })

    // Opened within the TTL: the store lists the new client without the fields
    // the sub-section selects, so it is read again, and until then it waits.
    const second = render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    try {
      openMcpClients(second.container)
      await waitFor(() => expect(toolsReads).toBe(2))
      expect(second.container.querySelector('[data-testid="mcp-clients-error"]')).toBeNull()
      expect(second.container.querySelector('[data-testid="mcp-clients-loading"]')).not.toBeNull()

      releaseSecond()
      await waitFor(() => expect(second.container.textContent).toContain('client-c-new'))
      expect(second.container.querySelector('[data-testid="mcp-clients-error"]')).toBeNull()
      expect(toolsReads).toBe(2)
    } finally {
      second.unmount()
    }
  })

  it('ToolsTab MCP clients read carries the GET timeout the transport applies to every read', async () => {
    const transportGet = vi.spyOn(transport, 'apiGet')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
      if (url.startsWith('/api/v1/dashboard/tools')) return jsonResponse({ tools: [] })
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        return jsonResponse(makeMcpClientsPayload({ name: 'timed-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openMcpClients(container)
    await waitFor(() => {
      expect(container.textContent).toContain('timed-client')
    })
    const graphqlReads = transportGet.mock.calls.filter(([path]) => String(path).includes('ToolsTabMcpClientsQuery'))
    expect(graphqlReads).toHaveLength(1)
    expect(graphqlReads[0]?.[1]?.timeoutMs).toBe(DEFAULT_GET_TIMEOUT_MS)
  })

  function makeCacheStatsPayload(overrides?: {
    readonly entries?: number
    readonly fresh?: number
    readonly hitRatio?: number
    readonly entryKey?: string
    readonly entryState?: string
  }) {
    return {
      data: {
        cacheStats: {
          entries: overrides?.entries ?? 4,
          fresh: overrides?.fresh ?? 3,
          stale: 1,
          expired: 0,
          computing: 1,
          maxEntries: 64,
          hitsTotal: 30,
          missesTotal: 10,
          hitRatio: overrides?.hitRatio ?? 0.75,
          timeoutCircuitOpen: 0,
          timeoutCircuitTracked: 2,
          entriesTruncatedTo: 50,
          entryDetails: [
            {
              __typename: 'DashboardCacheReadyEntry',
              key: overrides?.entryKey ?? 'shell:overview',
              state: overrides?.entryState ?? 'FRESH',
              ttlRemainingMs: 1200,
              staleRemainingMs: 5000,
            },
            {
              __typename: 'DashboardCacheComputingEntry',
              key: 'models:metrics',
              computingForMs: 320,
              hasStaleFallback: true,
            },
          ],
        },
      },
    }
  }

  function mockEfficiencyAuxUrl(url: string): Response | null {
    if (url.startsWith('/api/v1/models/metrics')) return jsonResponse({ models: [] })
    if (url.startsWith('/api/v1/tool-metrics/series')) return jsonResponse({ buckets: [] })
    if (url.startsWith('/api/v1/dashboard/keeper-costs')) return jsonResponse({ keepers: [] })
    if (url.startsWith('/api/v1/keeper-efficiency')) return jsonResponse({ keepers: [] })
    if (url.startsWith('/api/v1/dashboard/provider-usage-history')) return jsonResponse({ points: [] })
    if (url.startsWith('/api/v1/exact-lane/runs')) return jsonResponse({ runs: [] })
    return null
  }

  it('EfficiencyTab cacheStats refresh button still requests when the preload settled before mount', async () => {
    const gqlCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'settled:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    void cacheStatsRead.refresh('route')
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('settled:cache:key')
    })
    expect(gqlCalls).toHaveLength(1)

    fireEvent.click(container.querySelector('[data-testid="efficiency-cache-stats-refresh-btn"]') as HTMLButtonElement)
    await waitFor(() => expect(gqlCalls).toHaveLength(2))
  })

  it('a cache stats read started before EfficiencyTab mounts is the only GET /graphql fetch the mount needs', async () => {
    const gqlCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'preloaded:cache:key', hitRatio: 0.88 }))
      }
      return jsonResponse({})
    }) as typeof fetch

    void cacheStatsRead.refresh('route')
    expect(gqlCalls).toHaveLength(1)
    expect(gqlCalls[0]).toContain('/graphql?query=')

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="efficiency-cache-stats-summary"]')?.textContent)
        .toContain('88.0%')
      expect(container.textContent).toContain('preloaded:cache:key')
    })
    expect(gqlCalls).toHaveLength(1)
  })

  it('EfficiencyTab cacheStats remount keeps the answer within the TTL and reads again once it has passed', async () => {
    const clock = startClock()
    try {
      let gqlCallCount = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        const aux = mockEfficiencyAuxUrl(url)
        if (aux) return aux
        if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
          gqlCallCount += 1
          return jsonResponse(
            makeCacheStatsPayload(
              gqlCallCount === 1
                ? { entryKey: 'cache-key-v1', hitRatio: 0.5 }
                : { entryKey: 'cache-key-v2', hitRatio: 0.92 },
            ),
          )
        }
        return jsonResponse({})
      }) as typeof fetch

      const first = render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await waitFor(() => {
        expect(first.container.textContent).toContain('cache-key-v1')
      })
      expect(gqlCallCount).toBe(1)
      first.unmount()

      clock.advance(CACHE_STATS_TTL_MS - 1)
      const second = render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await waitFor(() => {
        expect(second.container.textContent).toContain('cache-key-v1')
      })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(1)
      second.unmount()

      clock.advance(2)
      const third = render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      try {
        await waitFor(() => {
          expect(third.container.textContent).toContain('cache-key-v2')
          expect(third.container.textContent).toContain('92.0%')
        })
        expect(gqlCallCount).toBe(2)
      } finally {
        third.unmount()
      }
    } finally {
      vi.useRealTimers()
    }
  })

  it('EfficiencyTab cacheStats initial fetch failure -> unmount -> remount retries and recovers automatically', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return jsonResponse({ errors: [{ message: 'cacheStats backend down' }] })
        }
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'recovered:cache:key', hitRatio: 0.81 }))
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      const first = render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await waitFor(() => {
        expect(first.container.querySelector('[data-testid="efficiency-cache-stats-error"]')?.textContent)
          .toContain('cacheStats backend down')
      })
      expect(gqlCallCount).toBe(1)

      first.unmount()

      const second = render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      try {
        await waitFor(() => {
          expect(second.container.textContent).toContain('recovered:cache:key')
          expect(second.container.textContent).toContain('81.0%')
        })
        expect(gqlCallCount).toBe(2)
      } finally {
        second.unmount()
      }
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('EfficiencyTab cacheStats updates rendered rows live via commitLocalUpdate with 0 network requests', async () => {
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'live:cache:key', entryState: 'FRESH', hitRatio: 0.7 }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('live:cache:key')
      expect(container.textContent).toContain('70.0%')
    })
    expect(gqlCallCount).toBe(1)

    act(() => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const stats = store.getRoot().getLinkedRecord('cacheStats')
        stats?.setValue(0.95, 'hitRatio')
        const details = stats?.getLinkedRecords('entryDetails')
        details?.[0]?.setValue('STALE', 'state')
      })
    })

    await waitFor(() => {
      expect(container.textContent).toContain('95.0%')
      expect(container.querySelector('[data-cache-key="live:cache:key"]')?.textContent).toContain('stale')
    })
    expect(gqlCallCount).toBe(1)
  })

  it('EfficiencyTab cacheStats keeps existing rows mounted during in-flight refresh without Suspense unmount and updates on resolve', async () => {
    let gqlCallCount = 0
    let resolveSecond!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return jsonResponse(makeCacheStatsPayload({ entryKey: 'before:cache:refresh', hitRatio: 0.65 }))
        }
        return new Promise<Response>((resolve) => {
          resolveSecond = resolve
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('before:cache:refresh')
    })
    const tableBefore = container.querySelector('[data-testid="efficiency-cache-entries-table"]')
    expect(tableBefore).not.toBeNull()

    const refreshBtn = container.querySelector('[data-testid="efficiency-cache-stats-refresh-btn"]') as HTMLButtonElement
    fireEvent.click(refreshBtn)

    await waitFor(() => expect(gqlCallCount).toBe(2))
    expect(container.querySelector('[data-testid="efficiency-cache-entries-table"]')).toBe(tableBefore)
    expect(container.querySelector('[data-testid="efficiency-cache-stats-loading"]')).toBeNull()
    expect(container.textContent).toContain('before:cache:refresh')
    expect(refreshBtn.disabled).toBe(true)

    resolveSecond(jsonResponse(makeCacheStatsPayload({ entryKey: 'after:cache:refresh', hitRatio: 0.99 })))

    await waitFor(() => {
      expect(container.textContent).toContain('after:cache:refresh')
      expect(container.textContent).toContain('99.0%')
    })
    expect(refreshBtn.disabled).toBe(false)
  })

  it('EfficiencyTab cacheStats reads on its own Observer topics, on reconnect, resync and both buttons, and not on other topics', async () => {
    const frameListeners = new Set<(frame: observer.ObserverFrame) => void>()
    const reconnectListeners = new Set<() => void>()
    const resyncListeners = new Set<(reason: string) => void>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => {
        frameListeners.delete(listener)
      }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => {
        reconnectListeners.delete(listener)
      }
    })
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.add(listener)
      return () => {
        resyncListeners.delete(listener)
      }
    })
    const emitTopic = (topic: string) => {
      for (const listener of frameListeners) listener({ id: topic, event: topic, data: { topic }, raw: '{}' })
    }

    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeCacheStatsPayload({ entryKey: `cache-read-${gqlCallCount}` }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('cache-read-1')
    })

    // Topics the tab watches for its other panels start no cache statistics read.
    emitTopic('provider_usage')
    emitTopic('tool_metrics')
    emitTopic('keeper_turns')
    await new Promise((r) => setTimeout(r, 750))
    expect(gqlCallCount).toBe(1)

    let expected = 1
    const readsAgain = async () => {
      await waitFor(() => expect(gqlCallCount).toBe(expected))
      await waitFor(() => expect(container.textContent).toContain(`cache-read-${expected}`))
    }
    for (const topic of ['cache_stats', 'model_metrics', 'telemetry', 'dataset_invalidation']) {
      expected += 1
      emitTopic(topic)
      await readsAgain()
    }

    expected += 1
    act(() => {
      for (const listener of reconnectListeners) listener()
    })
    await readsAgain()

    expected += 1
    act(() => {
      for (const listener of resyncListeners) listener('observer_eof')
    })
    await readsAgain()

    // Both buttons read, however fresh the answer is.
    expected += 1
    fireEvent.click(container.querySelector('[data-testid="efficiency-cache-stats-refresh-btn"]') as HTMLButtonElement)
    await readsAgain()

    expected += 1
    const screenRefresh = Array.from(container.querySelectorAll('.ov-head button'))
      .find((b) => b.textContent?.includes('새로고침')) as HTMLButtonElement
    fireEvent.click(screenRefresh)
    await readsAgain()
  })

  it('EfficiencyTab cacheStats replaces a read that is out when a change arrives, and the replaced read never draws', async () => {
    const frameListeners = new Set<(frame: observer.ObserverFrame) => void>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => {
        frameListeners.delete(listener)
      }
    })
    let gqlCallCount = 0
    let resolveSecond!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) return jsonResponse(makeCacheStatsPayload({ entryKey: 'initial:cache:key' }))
        if (gqlCallCount === 2) {
          return new Promise<Response>((resolve) => {
            resolveSecond = resolve
          })
        }
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'post-signal:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('initial:cache:key')
    })

    fireEvent.click(container.querySelector('[data-testid="efficiency-cache-stats-refresh-btn"]') as HTMLButtonElement)
    await waitFor(() => expect(gqlCallCount).toBe(2))

    for (const listener of frameListeners) {
      listener({ id: 'c1', event: 'cache_stats', data: { topic: 'cache_stats' }, raw: '{}' })
    }
    await waitFor(() => {
      expect(gqlCallCount).toBe(3)
      expect(container.textContent).toContain('post-signal:cache:key')
    })

    resolveSecond(jsonResponse(makeCacheStatsPayload({ entryKey: 'stale-during-signal:cache:key' })))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(container.textContent).toContain('post-signal:cache:key')
    expect(container.textContent).not.toContain('stale-during-signal:cache:key')
    expect(gqlCallCount).toBe(3)
  })

  it('EfficiencyTab screen refresh replaces a cacheStats read that is out, and the replaced read never draws', async () => {
    let gqlCallCount = 0
    let resolveSecond!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) return jsonResponse(makeCacheStatsPayload({ entryKey: 'initial:cache:key' }))
        if (gqlCallCount === 2) {
          return new Promise<Response>((resolve) => {
            resolveSecond = resolve
          })
        }
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'pressed:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('initial:cache:key')
    })

    fireEvent.click(container.querySelector('[data-testid="efficiency-cache-stats-refresh-btn"]') as HTMLButtonElement)
    await waitFor(() => expect(gqlCallCount).toBe(2))

    // The screen's button is never disabled: a press while a read is out
    // starts the read again.
    fireEvent.click(container.querySelector('.ov-head button.refresh-btn') as HTMLButtonElement)
    await waitFor(() => {
      expect(gqlCallCount).toBe(3)
      expect(container.textContent).toContain('pressed:cache:key')
    })

    resolveSecond(jsonResponse(makeCacheStatsPayload({ entryKey: 'stale-during-press:cache:key' })))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(container.textContent).toContain('pressed:cache:key')
    expect(container.textContent).not.toContain('stale-during-press:cache:key')
    expect(gqlCallCount).toBe(3)
  })

  it('EfficiencyTab cacheStats read carries the GET timeout the transport applies to every read', async () => {
    const transportGet = vi.spyOn(transport, 'apiGet')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'timed:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(container.textContent).toContain('timed:cache:key')
    })
    const graphqlReads = transportGet.mock.calls.filter(([path]) => String(path).includes('EfficiencyTabCacheStatsQuery'))
    expect(graphqlReads).toHaveLength(1)
    expect(graphqlReads[0]?.[1]?.timeoutMs).toBe(DEFAULT_GET_TIMEOUT_MS)
  })

  it('EfficiencyTab cacheStats marks an answer it cannot draw stale each time it is refused, so reopening reads again', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        // A newer server can give a cache entry a state this bundle does not know.
        if (gqlCallCount <= 3) return jsonResponse(makeCacheStatsPayload({ entryState: 'BOGUS' }))
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'drawable:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch
    const open = () => render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const readEnded = async () => {
      await waitFor(() => expect(resourceCache.isFetching(cacheStatsRead.key)).toBe(false))
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    }

    try {
      const first = open()
      await waitFor(() => {
        expect(first.container.querySelector('[data-testid="efficiency-cache-stats-error"]')?.textContent)
          .toContain('DashboardCacheReadyState')
      })
      await readEnded()
      expect(gqlCallCount).toBe(1)
      first.unmount()

      // Reopened within the TTL: an answer that could be drawn would be kept.
      const second = open()
      await waitFor(() => expect(gqlCallCount).toBe(2))
      await readEnded()

      // A read that started after the refusal brought the same answer again.
      fireEvent.click(second.container.querySelector('[data-testid="efficiency-cache-stats-retry-btn"]') as HTMLButtonElement)
      await waitFor(() => expect(gqlCallCount).toBe(3))
      await readEnded()
      expect(second.container.querySelector('[data-testid="efficiency-cache-stats-error"]')?.textContent)
        .toContain('DashboardCacheReadyState')
      second.unmount()

      const third = open()
      try {
        await waitFor(() => expect(third.container.textContent).toContain('drawable:cache:key'))
        expect(gqlCallCount).toBe(4)
      } finally {
        third.unmount()
      }
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('EfficiencyTab cacheStats starts no read for a session that may not read the member workspace', async () => {
    authSession.value = makePlayerSession()
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) gqlCallCount += 1
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(gqlCallCount).toBe(0)
    expect(container.querySelector('[data-testid="efficiency-cache-stats"]')).toBeNull()
  })

  it('EfficiencyTab cacheStats leave the answer of a session that ended while a read was out out of the next session', async () => {
    let gqlCallCount = 0
    let resolveFirst!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const aux = mockEfficiencyAuxUrl(url)
      if (aux) return aux
      if (url.startsWith('/graphql') && url.includes('EfficiencyTabCacheStatsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) {
          return new Promise<Response>((resolve) => {
            resolveFirst = resolve
          })
        }
        return jsonResponse(makeCacheStatsPayload({ entryKey: 'next-session:cache:key' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => expect(gqlCallCount).toBe(1))

    act(() => {
      bumpSessionEpoch()
    })
    await waitFor(() => {
      expect(gqlCallCount).toBe(2)
      expect(container.textContent).toContain('next-session:cache:key')
    })

    resolveFirst(jsonResponse(makeCacheStatsPayload({ entryKey: 'ended-session:cache:key' })))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(container.textContent).toContain('next-session:cache:key')
    expect(container.textContent).not.toContain('ended-session:cache:key')
    expect(gqlCallCount).toBe(2)
  })
})
