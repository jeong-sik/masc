import { runtimeToolSeries } from '../../api/runtime-tool-series'
import { toolSeriesGqlBody, toolSeriesStreamBody } from '../../test-support/tool-series-graphql'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
// @vitest-environment jsdom

import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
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
} from '../../core'
import * as observer from '../../core/observer'
import * as transport from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentRoute, navigate as goTo, resetRouterForTests } from '../../routes/router'
import { refreshMusicInstallation } from '../../api/music'
import { currentSessionEpoch } from '../../core/auth'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import {
  isLaneAddonsRelayUrl,
  laneAddonsIncludeRetainedFromRequest,
  laneAddonsRelayData,
} from '../../test-support/lane-addons-graphql'
import { fetchLaneAddonsRelay } from './lane-addons-relay'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlGateConnectorNamesEnvelope,
  gqlGateConnectorsEnvelope,
  isGateConnectorNamesRead,
  isGateConnectorsRead,
} from '../../test-support/gate-connectors-graphql'
import { RuntimeWorkspace, type WorkspaceInspectPayload } from './index'
import { blue, browserRack } from './addon-browser.test-fixture'
import { ProviderAccountsTab } from '../account/provider-accounts-tab'
import { HostProvidersPanel } from '../settings/host-providers-panel'
import { aggregateModelBuckets, cacheBucketCoverageLabel, matchesModelWindow, modelCostCoverage, pairedCacheCoverage } from './efficiency-model'
import {
  formatLocalReleaseTime,
  formatReleaseSummary,
  restClockDelayMs,
  someRestIsOver,
} from './quota-rest-groups'
import {
  classifyQuotaScope,
  decodeModelsMetricsPayload,
  formatIsoTime,
  formatResetCountdown,
  formatUsd,
  KEEPER_ADDON_SUBSCRIPTIONS_KEY,
  LANE_ADDONS_CACHE_KEY,
  LANE_ADDONS_RETAINED_CACHE_KEY,
  localUtcOffsetMin,
  maxUtilizationPct,
  openViewSseStream,
  type ProviderUsageScope,
  type RuntimeResolution,
} from './types'
import { ToolsTab } from './tools-tab'
import { mapDashboardToolsCatalog, TOOLS_CATALOG_KEY, type DashboardToolsCatalog } from './tools-catalog'
import { MCP_CLIENTS_TTL_MS, mcpClientsRead, preloadToolsTabMcpClients } from './mcp-clients-reads'
import { EfficiencyTab } from './efficiency-tab'
import { CACHE_STATS_TTL_MS, cacheStatsRead } from './cache-stats-reads'
import { loadRuntimeAccounts, OPERATOR_ACCOUNTS_ADMIN_ONLY } from './operator-accounts-read'
import {
  isRuntimeAccountsGqlUrl,
  runtimeAccountsForbiddenGqlBody,
  runtimeAccountsGqlBody,
  isProviderUsageHistoryGqlUrl,
  providerUsageHistoryDaysOfUrl,
  providerUsageHistoryFromLegacy,
  providerUsageHistoryUnavailableGqlBody,
} from '../../test-support/runtime-accounts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { formatQuotaInstant } from './quotas-freshness'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import { standingCauseLabel, standingShortLabel, standingStateLabel } from './standing-view'

/** The words a server 403 carries; a view that shows the failed read shows them. */
const ACCOUNTS_REFUSAL = 'operator accounts refused for this session'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function isGraphqlOp(url: string, opName: string): boolean {
  return url.includes('/graphql') && url.includes(opName)
}

function modelWindow(url: string): { windowMinutes: number, bucketMinutes: number } {
  const value = new URL(url, window.location.origin).searchParams.get('variables')
  if (!value) throw new Error('Missing modelsMetrics variables')
  const { windowMinutes, bucketMinutes } = JSON.parse(value)
  return { windowMinutes, bucketMinutes }
}

function emptyModelsMetricsGql(url: string): Response {
  return jsonResponse({
    data: {
      modelsMetrics: {
        ...modelWindow(url),
        totalEntries: 0,
        totalErrorEntries: 0,
        models: [],
      },
    },
  })
}

function emptyKeeperEfficiencyGql(): Response {
  return jsonResponse({
    data: {
      keeperEfficiency: {
        month: '2026-11',
        generatedAt: 1_700_003_600,
        daysCovered: 0,
        fleet: {
          turnsTotal: 0,
          callsPerTurn: 0,
          toolSPerTurn: 0,
          outputTokensPerTurn: 0,
          inputTokensPerTurn: 0,
          costUsdPerTurn: 0,
          costComplete: true,
        },
        keepers: [],
      },
    },
  })
}

function emptySetupInventoryGql(): Response {
  return jsonResponse({
    data: {
      setupInventory: {
        defaultRuntimeId: null,
        integrations: [],
        accountEmails: [],
      },
    },
  })
}

function emptyQuotasKeeperCostsGql(): Response {
  return jsonResponse({
    data: {
      keeperCosts: {
        generatedAt: 1_700_003_600,
        windowMinutes: 1440,
        keepers: [],
      },
    },
  })
}

function emptyDashboardToolsGql(): Response {
  return jsonResponse({
    data: {
      dashboardTools: {
        __typename: 'DashboardToolsReady',
        tools: [],
      },
    },
  })
}

function emptyRuntimeMetricsGql(): Response {
  return jsonResponse({
    data: {
      runtimeMetrics: {
        __typename: 'RuntimeMetricsReady',
        observedAt: 1_700_003_600,
        windowMinutes: 1440,
        bucketMinutes: 60,
        attributedEntries: 0,
        attributedReadings: 0,
        unattributedEntries: 0,
        runtimes: [],
      },
    },
  })
}

function emptyRuntimeProbeGql(): Response {
  return jsonResponse({
    data: {
      runtimeProbe: {
        generatedAt: '2026-11-26T00:00:00Z',
        cacheTtlSec: 60,
        cacheAgeSec: 0,
        cacheHit: true,
        refreshState: 'FRESH',
        probe: {
          status: 'OK',
          probeOk: true,
          summary: {
            runtimes: 0,
            probed: 0,
            reachable: 0,
            failed: 0,
            skipped: 0,
            defaultRuntimeId: null,
          },
          providers: [],
          errors: [],
          observations: [],
          limitations: [],
        },
      },
    },
  })
}

type AccountFields = Pick<
  ProviderUsageScope,
  'scope_id' | 'credential_source' | 'credential_state' | 'standing' | 'account_fact_noted_at'
>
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
    standing: UNVERIFIED,
    account_fact_noted_at: null,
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
    model_table_id: 'fixture-model',
    effective_max_context: 200_000,
    max_context_source: 'capability',
    max_output_tokens: 16_384,
    is_local: false,
    is_default: false,
    quota_rest: null,
    account_fact_noted_at: null,
    standing: UNVERIFIED,
    last_success: null,
    ...overrides,
  }
}

describe('Models metrics cache-pair decoding', () => {
  it('conserves model outcomes by bucket, including rested turns and ledger-only rows', () => {
    const window = { windowMinutes: 1440, bucketMinutes: 60 }
    const count = { entry_count: 2, error_count: 0, success_count: 1 }
    const first = { ts_start: 3600, ...count }
    const usage = { ts_start: 7200, entry_count: 0, error_count: 0, success_count: 0 }
    function accepts(buckets: unknown[]) {
      const payload = decodeModelsMetricsPayload({
        window_minutes: 1440, bucket_minutes: 60, total_entries: 2, total_error_entries: 0,
        models: [{ model_id: 'lane-a', ...count, buckets }],
      })
      return matchesModelWindow(payload, window)
    }
    expect(accepts([first, usage])).toBe(true)
    expect(accepts([{ ...first, entry_count: 99 }])).toBe(false)
    expect(accepts([{ ...first, success_count: 2 }])).toBe(false)
    expect(accepts([{ ...first, error_count: 1 }])).toBe(false)
    expect(accepts([{ ...first, ts_start: 3601 }])).toBe(false)
    expect(accepts([first, usage, usage])).toBe(false)
    expect(accepts([usage, first])).toBe(false)
  })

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

  it('does not count an amount, a balance or an overage read before its window reset (RFC quotas D5-3)', () => {
    const now = 1_794_500_000
    const aged = { resets_at: now - 3600, observed_at: now - 7200, source: 'fixture', limit_id: null } as const
    const scopeWith = (windows: ProviderUsageScope['windows']) =>
      ({ ...account({ scope: 'x', runtime_ids: ['x.model'], providers: [{ id: 'x', display_name: 'X' }], state: 'reported', windows: [] }), windows })
    // A spend cap read before the month turned: no amount is known now.
    expect(classifyQuotaScope(scopeWith([{
      ...aged,
      window: { kind: 'provider_label', label: 'API key credit limit' },
      utilization: { unit: 'usd', value: 40, limit: 100 },
      role: 'gates_model_calls',
    }]), now).kind).toBe('unreported')
    // An included allowance read before its period ended: it renews, as a
    // spent one already did.
    expect(classifyQuotaScope(scopeWith([{
      ...aged,
      window: { kind: 'provider_label', label: 'included credit period' },
      utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 5 },
      role: 'gates_model_calls',
    }]), now)).toEqual({ kind: 'subscription_zero', badge: '$0 Sub' })
    // An overage read in use before its reset is not in use now.
    expect(classifyQuotaScope(scopeWith([
      { ...aged, resets_at: now + 3600, window: { kind: 'five_hour' }, utilization: { unit: 'percent', value: 100 }, role: 'gates_model_calls' },
      { ...aged, window: { kind: 'provider_label', label: 'overage credits' }, utilization: { unit: 'credit_overage', in_use: true }, role: 'counts_other_use' },
    ]), now)).toEqual({ kind: 'overage', inUse: false, badge: '추가 크레딧 활성' })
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
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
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
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) return jsonResponse(runtimeAccountsGqlBody(scopes))
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({
          state: 'unavailable',
          reason: 'usage history sqlite store disabled',
        }))
      }
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) {
        return emptySetupInventoryGql()
      }
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) {
        return emptyQuotasKeeperCostsGql()
      }
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) {
        return emptyRuntimeMetricsGql()
      }
      return jsonResponse({})
    }) as typeof fetch

    const onNavigate = vi.fn()
    const onInspect = vi.fn()

    const showTab = (tab: 'limits' | 'usage') => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${onNavigate} onInspect=${onInspect} />`,
      { container },
    )
    showTab('usage')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="provider-usage-unavailable"]')).not.toBeNull()
    })

    // Verify days=14 clamp on 30d window
    expect(seenUrls.some((u) => isProviderUsageHistoryGqlUrl(u, 14))).toBe(true)
    expect(seenUrls.some((u) => providerUsageHistoryDaysOfUrl(u) === 30)).toBe(false)

    // Verify HTTP 200 { state: "unavailable", reason } explicit card
    const unavail = container.querySelector('[data-testid="provider-usage-unavailable"]')
    expect(unavail).not.toBeNull()
    expect(unavail!.textContent).toContain('usage history sqlite store disabled')

    // The limits tab draws from the same reads without reading again. The
    // accounts read waits on its schema import before it sends, so count
    // after it has gone out.
    const accountReads = () => seenUrls.filter((u) => isRuntimeAccountsGqlUrl(u)).length
    await vi.waitFor(() => {
      expect(accountReads()).toBeGreaterThan(0)
    })
    const readsBefore = accountReads()
    showTab('limits')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-limit-row"]')).not.toBeNull()
    })
    expect(accountReads()).toBe(readsBefore)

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
        // The usage read found the 5h window spent: the server defers the account until its reset.
        standing: standingOf('deferred', 'window', nowSec + 10_800),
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
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: 'pool-a',
          default_runtime: null,
          runtimes: [
            {
              id: 'claude_sub.sonnet',
              provider: 'Claude Sub',
              provider_id: 'claude_sub',
              model: 'sonnet',
              model_table_id: 'sonnet',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: null,
              is_local: false,
              is_default: false,
              quota_rest: { cause: 'usage_read', reset_stated: true, until: nowSec + 10_800 },
              standing: standingOf('deferred', 'window', nowSec + 10_800),
              last_success: null,
            },
            {
              id: 'codex_b.gpt',
              provider: 'Codex Account B',
              provider_id: 'codex_b',
              model: 'gpt',
              model_table_id: 'gpt',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: null,
              is_local: false,
              is_default: false,
              quota_rest: null,
              standing: UNVERIFIED,
              last_success: null,
            },
            runtimeRow('vibe_acp.devstral', 'vibe_acp'),
          ],
          lanes: [{ id: 'pool-a', declared: true, runtime_ids: ['claude_sub.sonnet', 'codex_b.gpt'] }],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [{ keeper: 'wkbl-data', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'pool-a' } }],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) return jsonResponse(runtimeAccountsGqlBody(scopes))
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({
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
        }))
      }
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) {
        return jsonResponse({
          data: {
            runtimeMetrics: {
              __typename: 'RuntimeMetricsReady',
              windowMinutes: 1440,
              bucketMinutes: 0,
              observedAt: nowSec,
              attributedEntries: 55,
              attributedReadings: 55,
              unattributedEntries: 0,
              runtimes: [
                {
                  runtimeId: 'claude_sub.sonnet',
                  entryCount: 35,
                  readingCount: 35,
                  errorCount: 3,
                  totalInputTokens: 150_000,
                  totalOutputTokens: 12_000,
                  cachedInput: null,
                  totalCostUsd: 0,
                  p50LatencyMs: 950,
                  p95LatencyMs: 2100,
                  buckets: [],
                },
                {
                  runtimeId: 'codex_b.gpt',
                  entryCount: 20,
                  readingCount: 20,
                  errorCount: 0,
                  totalInputTokens: 80_000,
                  totalOutputTokens: 6_000,
                  cachedInput: null,
                  totalCostUsd: 0,
                  p50LatencyMs: 1100,
                  p95LatencyMs: 2400,
                  buckets: [],
                },
              ],
            },
          },
        })
      }
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) {
        return emptySetupInventoryGql()
      }
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) {
        return emptyQuotasKeeperCostsGql()
      }
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    const showTab = (tab: 'now' | 'limits' | 'usage') => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    showTab('now')

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-now-account-scope-claude"]')).not.toBeNull()
    })

    // The Keeper's lane holds a deferred account and an unverified one: no verified account.
    ;(container.querySelector('[data-testid="qo-keepers-without-verified"]') as HTMLButtonElement).click()
    const keepersDrawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: keepersDrawer })
    expect([...keepersDrawer.querySelectorAll('[data-testid="qo-keepers-without-verified-list"] li')].map((li) => li.textContent))
      .toEqual(['wkbl-data'])
    // Accounts sit in their server standing's group; nothing is verified, so that group is absent.
    expect(container.querySelector('[data-testid="qo-now-verified"]')).toBeNull()
    expect(container.querySelector('[data-testid="qo-now-deferred"] [data-testid="qo-now-account-scope-claude"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="qo-now-unverified"] [data-testid="qo-now-account-scope-codex"]')).not.toBeNull()
    // Mistral Vibe's runtime is in no lane.
    expect(container.querySelector('[data-testid="qo-now-no-lane"] [data-testid="qo-now-account-scope-vibe"]')).not.toBeNull()
    // An account opens to its runtimes' standings.
    expect(container.querySelector('[data-testid="qo-now-account-scope-claude"]')!.textContent).toContain('claude_sub.sonnet')

    // Usable provider pools appear first, exhausted pools follow. The names carry no path or variable.
    showTab('limits')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-limit-row"]')).not.toBeNull()
    })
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


    // The account drawer holds cutoff timing, history, affected Keepers, the server's standing and where the credential lives.
    ;(container.querySelector('[data-testid="qo-account-scope-claude"]') as HTMLButtonElement).click()
    const inspectArg = onInspect.mock.calls.at(-1)![0]
    expect(inspectArg.title).toContain('Claude Sub')
    const drawerHost = document.createElement('div')
    render(inspectArg.render(), { container: drawerHost })
    expect(drawerHost.textContent).toContain('창 시작 후 1시간 42분 시점에 마지막 소진 관측')
    // Times are in the browser zone with how far they are from now, not bare UTC (D11).
    expect(drawerHost.textContent).toMatch(/마지막 관측 [^(]+ \(18분 전\)/)
    expect(drawerHost.textContent).not.toMatch(/\d\d-\d\d \d\d:\d\d:\d\d/)
    expect(drawerHost.textContent).toContain('소진 일수 1일')
    expect(drawerHost.textContent).toContain('claude_sub.sonnet')
    expect(drawerHost.textContent).toContain('wkbl-data')
    expect(drawerHost.textContent).toContain('pool-a')
    expect(drawerHost.querySelector('[data-testid="quota-detail-standing"]')?.textContent).toContain(standingStateLabel('deferred'))
    // The drawer names where the credential lives, never the credential.
    expect(drawerHost.querySelector('[data-testid="quota-detail-credential-source"]')?.textContent)
      .toContain('claude_code 로그인 /home/op/.claude-sub')
    ;(container.querySelector('[data-testid="qo-account-scope-codex"]') as HTMLButtonElement).click()
    const codexDrawer = document.createElement('div')
    render(onInspect.mock.calls.at(-1)![0].render(), { container: codexDrawer })
    expect(codexDrawer.querySelector('[data-testid="quota-detail-credential-source"]')?.textContent).toBe('환경 변수 CODEX_B_API_KEY')

    // The day's tokens by runtime count turns, not calls.
    showTab('usage')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-token-totals"]')?.textContent).toContain('턴 55')
    })
    const claudeRow = container.querySelector('[data-testid="qo-runtime-claude_sub.sonnet"]')!
    expect(claudeRow.textContent).toContain('턴 35')
    expect(claudeRow.textContent).toContain('오류 3')
    expect(container.querySelector('[data-testid="qo-tokens"]')!.textContent).toContain('이 서버는 시간당 기록을 보내지 않습니다')
  })

  it('shows Quotas to an Admin as three tabs and moves between them by path', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [] }))
      }
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      return jsonResponse({})
    }) as typeof fetch
    const onNavigate = vi.fn()
    const showTab = (tab: string | undefined) => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
      { container },
    )

    showTab(undefined)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quotas-view-now"]')).not.toBeNull()
    })
    const tabs = [...container.querySelectorAll('[role="tablist"][aria-label="Quotas 탭"] [role="tab"]')]
    expect(tabs.map((tab) => tab.textContent?.trim())).toEqual(['지금', '한도', '사용량'])
    expect(container.querySelector('[data-testid="quotas-tab-now"]')?.getAttribute('aria-selected')).toBe('true')

    ;(container.querySelector('[data-testid="quotas-tab-usage"]') as HTMLButtonElement).click()
    expect(onNavigate).toHaveBeenCalledWith('/observability/quotas/usage')

    showTab('usage')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quotas-view-usage"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="quotas-view-now"]')).toBeNull()
    expect(container.querySelector('[data-testid="quotas-tab-usage"]')?.getAttribute('aria-selected')).toBe('true')
  })

  it.each([
    { subroute: 'tools', seriesPrefix: '/api/v1/tool-metrics/series/stream', catalogPrefix: '/graphql?query=', badge: 'tools-stream-badge' },
    { subroute: 'efficiency', seriesPrefix: '/api/v1/models/metrics/stream', catalogPrefix: '/graphql?query=', badge: 'efficiency-stream-badge' },
  ])('grants live series to Worker and denies all fetches to Player for $subroute', async ({ subroute, seriesPrefix, catalogPrefix, badge }) => {
    // 1. Player session makes zero fetches
    authSession.value = makePlayerSession()
    setObserverSseInstanceId('account-observer.1')
    const playerUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      playerUrls.push(String(input))
      return jsonResponse({ error: 'unexpected player route' }, 403)
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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
      if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) return emptyModelsMetricsGql(url)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) return emptyKeeperEfficiencyGql()
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(workerUrls.some((url) => url.startsWith(catalogPrefix))).toBe(true)
      expect(workerUrls.some((url) => url.startsWith(seriesPrefix))).toBe(true)
    })
    expect(container.querySelector(`[data-testid="${badge}"]`)).not.toBeNull()

    const other = subroute === 'efficiency' ? 'tools' : 'efficiency'
    const snapshots = () => workerUrls.filter(url => isGraphqlOp(url, 'RuntimeToolSeriesQuery'))
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${other} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(activeViewStreamKey.value).toBe(`runtime-${other}`))
    expect(snapshots()).toHaveLength(1)

    setTimeWindow('7d')
    await vi.waitFor(() => expect(snapshots()).toHaveLength(2))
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
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) {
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
      if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) {
        const params = modelWindow(url)
        const first = Date.UTC(2026, 11, 1) / 1000
        return jsonResponse({
          data: {
            modelsMetrics: {
              ...params,
              totalEntries: 24,
              totalErrorEntries: 1,
              models: [{
                modelId: 'runtime_lane_abcdef012345',
                entryCount: 24,
                avgTokPerSec: 48,
                p50LatencyMs: 820,
                p95LatencyMs: 1400,
                totalInputTokens: 10_000,
                totalOutputTokens: 2_500,
                totalCacheReadTokens: 7_500,
                cachedInput: { inputTokens: 10_000, cacheReadTokens: 7_500, sampleCount: 23 },
                totalCacheCreationTokens: 500,
                successCount: 23,
                errorCount: 1,
                totalCostUsd: 1.25,
                totalToolCalls: 15,
                buckets: [
                  { tsStart: first, entryCount: 12, successCount: 12, errorCount: 0, p50LatencyMs: 800, p95LatencyMs: 1200, errorRate: 0, totalCostUsd: 0.6, cacheHitRatio: 0.75, cachedInput: null, inputTokens: 5000, outputTokens: 1200 },
                  { tsStart: first + params.bucketMinutes * 60, entryCount: 12, successCount: 11, errorCount: 1, p50LatencyMs: 840, p95LatencyMs: 1400, errorRate: 0.08, totalCostUsd: 0.65, cacheHitRatio: 0.78, cachedInput: { inputTokens: 1000, cacheReadTokens: 780, sampleCount: 3 }, inputTokens: 5000, outputTokens: 1300 },
                ],
              }],
            },
          },
        })
      }
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ days: 1, generated_at: 1_700_003_600, sampling: 'latest_provider_report_per_utc_day', unreadable_reports: 0, reported_no_windows: [], points: [] }))
      }
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
        return jsonResponse(toolSeriesGqlBody(url, 10, 1))
      }
      if (isGraphqlOp(url, 'DashboardExactLaneRunsPageQuery')) {
        return jsonResponse({
          data: {
            laneRunsPage: {
              generatedAt: '2026-11-24T00:00:00Z',
              count: 1,
              total: 1,
              hasMore: false,
              nextCursor: null,
              runs: [{
                runId: 'r1',
                runKind: 'TASK_VERIFICATION',
                lane: 'verifier_exact',
                subjectId: 'task-1',
                actor: 'sangsu',
                startedAt: 1_700_000_000,
                cursor: 'c1',
                status: 'APPROVED',
                failure: null,
                elapsedSeconds: 2,
                selectedSlot: null,
                completionOrigin: null,
                usage: null,
                persistenceFailure: null,
                slotObservations: null,
              }],
            },
          },
        })
      }
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) {
        return jsonResponse({
          data: {
            keeperCosts: {
              generatedAt: 1_700_003_600,
              windowMinutes: 1440,
              keepers: [{
                keeperName: 'code-reviewer-sister',
                totalCostUsd: null,
                costSamples: { reported: 0, unreported: 5 },
                totalInputTokens: 5000,
                totalOutputTokens: 1200,
                totalTokens: 6200,
                tokensSamples: { reported: 5 },
                p50LatencyMs: 400,
                p95LatencyMs: 900,
                sampleCount: 5,
              }],
            },
          },
        })
      }
      if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) {
        return jsonResponse({
          data: {
            keeperEfficiency: {
              month: '2026-11',
              generatedAt: 1_700_003_600,
              daysCovered: 10,
              keepers: [],
              fleet: {
                turnsTotal: 5,
                callsPerTurn: 2,
                toolSPerTurn: 1.2,
                outputTokensPerTurn: 240,
                inputTokensPerTurn: 1000,
                costUsdPerTurn: 0,
                costComplete: true,
              },
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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
    expect(keeperCostUrls.length).toBeGreaterThan(0)
    expect(
      keeperCostUrls.every((u) => {
        const vars = JSON.parse(new URL(u, window.location.origin).searchParams.get('variables') ?? '{}') as { windowMinutes?: number }
        return vars.windowMinutes === 1440
      }),
    ).toBe(true)
  })

  it('virtualizes 240+ Runtime probes cleanly under <1,000 DOM nodes and opens Exact Output Quick-Peek on click', async () => {
    const probes = Array.from({ length: 240 }, (_, i) => ({
      runtimeId: `rt-${i}`,
      transport: 'HTTP',
      status: i % 10 === 0 ? 'HTTP_ERROR' : 'REACHABLE',
      reachable: i % 10 !== 0,
      httpStatus: i % 10 === 0 ? 429 : 200,
      latencyMs: 80 + i,
      error: i % 10 === 0 ? 'rate limited' : null,
      checkedAt: '2026-11-24T00:00:00Z',
    }))

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: null,
          runtimes: [],
          lanes: [{ id: 'default', declared: true, runtime_ids: ['rt-0', 'rt-1', 'rt-2'] }],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [{ keeper: 'sangsu', assignment_source: 'default', resolved: { kind: 'lane', id: 'default' } }],
        }))
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeProbeQuery')) {
        return jsonResponse({
          data: {
            runtimeProbe: {
              generatedAt: '2026-11-24T00:00:00Z',
              cacheTtlSec: 60,
              cacheAgeSec: 4,
              cacheHit: true,
              refreshState: 'FRESH',
              probe: {
                status: 'OK',
                probeOk: true,
                summary: { runtimes: 240, probed: 240, reachable: 216, failed: 24, skipped: 0, defaultRuntimeId: 'rt-0' },
                providers: probes,
                errors: [],
                observations: [],
                limitations: [],
              },
            },
          },
        })
      }
      if (isGraphqlOp(url, 'DashboardExactLaneRunDetailQuery')) {
        return jsonResponse({
          data: {
            laneRun: {
              __typename: 'LaneRunDetailFound',
              generatedAt: '2026-11-24T00:00:00Z',
              run: {
                runId: 'run-exact-1',
                runKind: 'EXACT_OUTPUT',
                lane: 'librarian_exact',
                subjectId: null,
                actor: 'sangsu',
                startedAt: 1_700_000_000,
                cursor: 'c-exact-1',
                status: 'SUCCEEDED',
                failure: null,
                completionOrigin: 'PRODUCER',
                usage: null,
                elapsedSeconds: 1.42,
                selectedSlot: 'slot-a',
                persistenceFailure: null,
                slotObservations: null,
              },
              inputJson: JSON.stringify({ kind: 'exact', payload: null }),
              outputJson: JSON.stringify({ verdict: 'ok' }),
              skillEvidenceState: 'NO_KEEPER_SKILLS',
              inputAvailability: { state: 'AVAILABLE', error: null },
              outputAvailability: { state: 'AVAILABLE', error: null },
            },
          },
        })
      }
      if (isGraphqlOp(url, 'DashboardExactLaneRunsPageQuery')) {
        return jsonResponse({
          data: {
            laneRunsPage: {
              generatedAt: '2026-11-24T00:00:00Z',
              count: 2,
              total: 2,
              hasMore: false,
              nextCursor: null,
              runs: [{
                runId: 'run-exact-1',
                runKind: 'EXACT_OUTPUT',
                lane: 'librarian_exact',
                subjectId: null,
                actor: 'sangsu',
                startedAt: 1_700_000_000,
                cursor: 'c-exact-1',
                status: 'SUCCEEDED',
                failure: null,
                completionOrigin: 'PRODUCER',
                usage: null,
                elapsedSeconds: 1.42,
                selectedSlot: 'slot-a',
                persistenceFailure: null,
                slotObservations: null,
              }, {
                // The unfiltered listing also returns Verifier reviews.
                runId: 'run-goal-1',
                runKind: 'GOAL_VERIFICATION',
                lane: 'verifier_exact',
                subjectId: 'goal-1',
                actor: 'sangsu',
                startedAt: 1_699_999_000,
                cursor: 'c-goal-1',
                status: 'RUNNING',
                failure: null,
                completionOrigin: null,
                usage: null,
                elapsedSeconds: null,
                selectedSlot: null,
                persistenceFailure: null,
                slotObservations: null,
              }],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const inspected: WorkspaceInspectPayload[] = []
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${(p: WorkspaceInspectPayload) => inspected.push(p)} />`,
      { container },
    )
    const probeRows = '[data-testid="failover-probes-list"] .vlist-row'
    await vi.waitFor(() => expect(container.querySelector(probeRows)).not.toBeNull())
    // The list opens on the three runtimes in lanes; all 240 are one click away.
    const allProbes = Array.from(container.querySelectorAll('[aria-label="프로브 범위 필터"] button'))
      .find((button) => button.textContent?.trim().startsWith('전체')) as HTMLButtonElement
    allProbes.click()
    await vi.waitFor(() => expect(container.querySelectorAll(probeRows).length).toBeGreaterThan(3))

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

  it('requires a current metric frame and falls back on malformed or disconnected streams', async () => {
    const senders: Array<(data: unknown) => void> = []
    const offset = localUtcOffsetMin()
    setObserverSseInstanceId('test-first')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/tool-metrics/series/stream')) {
        const id = new Headers(init?.headers).get(OBSERVER_INSTANCE_HEADER)!
        const stream = new ReadableStream<Uint8Array>({
          start(ctrl) {
            senders.push(data => ctrl.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(data)}\n\n`)))
          },
        })
        return new Response(stream, { headers: { ...observerHeaders, [OBSERVER_INSTANCE_HEADER]: id } })
      }
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url, 3, 0, 0, 10))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const badge = () => container.querySelector('[data-testid="tools-stream-badge"]')?.textContent
    const expectReading = async (source: string, count: number) => {
      await vi.waitFor(() => {
        expect(badge()).toContain(source)
        expect(container.textContent).toContain(`총 ${count}회`)
      })
    }
    await vi.waitFor(() => expect(senders).toHaveLength(1))
    await expectReading('SNAPSHOT', 3)
    const first = senders[0]!
    first(toolSeriesStreamBody(offset, 5, 30))
    await expectReading('LIVE', 5)
    first(toolSeriesStreamBody(offset, 2, 20))
    await flushUi(0)
    await expectReading('LIVE', 5)
    first(toolSeriesStreamBody(offset + 60, 9, 40))
    await expectReading('SNAPSHOT', 5)
    first(toolSeriesStreamBody(offset, 6, 50))
    await expectReading('LIVE', 6)
    first({ buckets: [] })
    await expectReading('SNAPSHOT', 6)
    first(toolSeriesStreamBody(offset, 7, 60))
    await expectReading('LIVE', 7)
    setObserverSseInstanceId('test-next')
    await vi.waitFor(() => expect(senders).toHaveLength(2))
    await expectReading('SNAPSHOT', 7)
    senders[1]!(toolSeriesStreamBody(offset, 1, 1))
    await flushUi(0)
    await expectReading('SNAPSHOT', 7)
    senders[1]!(toolSeriesStreamBody(offset, 8, 65))
    await expectReading('LIVE', 8)
    releaseAllViewStreams()
    await expectReading('SNAPSHOT', 8)
  })

  it('clears the shared Tools and Efficiency reading on a denied stream reconnect', async () => {
    const offset = localUtcOffsetMin()
    const series = runtimeToolSeries('24h', offset)
    let send!: (data: unknown) => void
    setObserverSseInstanceId('accepted')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/tool-metrics/series/stream')) {
        const id = new Headers(init?.headers).get(OBSERVER_INSTANCE_HEADER)!
        if (id === 'revoked') return new Response(null, { status: 403 })
        const stream = new ReadableStream<Uint8Array>({
          start(ctrl) {
            send = data => ctrl.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(data)}\n\n`))
          },
        })
        return new Response(stream, { headers: { ...observerHeaders, [OBSERVER_INSTANCE_HEADER]: id } })
      }
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url, 3, 0, 0, 90))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(send).toBeDefined()
      expect(series.current.peek().kind).toBe('value')
    })
    send(toolSeriesStreamBody(offset, 5, 120))
    await vi.waitFor(() => expect(series.current.peek()).toMatchObject({ data: { total: { call_count: 5 } } }))
    setObserverSseInstanceId('revoked')
    const otherTab = runtimeToolSeries('24h', offset)
    await vi.waitFor(() => expect(otherTab.current.peek()).toMatchObject({
      kind: 'failed', error: { kind: 'forbidden', status: 403 },
    }))
    expect(resourceCache.observeKeepingLastValue(otherTab.key).peek().kind).toBe('failed')
  })

  it('opens a single runtime-tools SSE stream on the Tools tab', async () => {
    const toolStreamCalls: { url: string; instanceHeader: string | undefined }[] = []
    setObserverSseInstanceId('inst-tools.42')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/tool-metrics/series/stream')) {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        toolStreamCalls.push({ url, instanceHeader: hdrs[OBSERVER_INSTANCE_HEADER] })
        return pendingSseResponse(hdrs[OBSERVER_INSTANCE_HEADER]!)
      }
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
        return jsonResponse(toolSeriesGqlBody(url, 5))
      }
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) {
        return jsonResponse({
          data: {
            dashboardTools: {
              __typename: 'DashboardToolsReady',
              tools: [{
                name: 'masc_board_post', backendToolName: 'board_write_handler',
                description: 'Post to board', domain: null, family: null, boundary: 'PUBLIC_MCP',
                usage: { callCount: 3, deferredCount: 1, failureCount: 1, durationObservedCount: 2, p95Ms: 40 },
              }],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const inspect = vi.fn()
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${inspect} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(activeViewStreamKey.value).toBe('runtime-tools')
      expect(container.textContent).toContain('masc_board_post')
    })
    const search = container.querySelector<HTMLInputElement>('input[aria-label="도구 검색"]')!
    fireEvent.input(search, { target: { value: 'board_write_handler' } })
    const button = container.querySelector<HTMLButtonElement>('button[aria-label="masc_board_post 관측과 설명"]')!
    fireEvent.click(button)
    const drawer = document.createElement('div')
    render(inspect.mock.calls.at(-1)![0].render(), { container: drawer })
    expect(drawer.textContent).toContain('board_write_handler')
    expect(drawer.textContent).toContain('Post to board')
    expect(button.closest('tr')?.textContent).toContain('50.0%')
    const key = TOOLS_CATALOG_KEY
    const catalog = resourceCache.observe<DashboardToolsCatalog>(key).peek()
    if (catalog.kind !== 'value') throw new Error('catalog read failed')
    const refresh = (backend: string) => act(async () => {
      await resourceCache.fetch<DashboardToolsCatalog>(key, async () => ({
        ok: true, value: { ...catalog.data, rows: catalog.data.rows.map(r =>
          ({ ...r, backend, calls: 4, failure_rate: 100 / 3, p95_ms: 77 })) },
      }), { reason: 'manual' })
    })
    await refresh('board_write_handler')
    expect(drawer.textContent).toContain('77ms')
    await refresh('different_handler')
    expect(drawer.textContent).not.toContain('Post to board')
    await refresh('board_write_handler')
    expect(drawer.textContent).toContain('Post to board')
    await act(async () => {
      await resourceCache.fetch<DashboardToolsCatalog>(key, async () => ({
        ok: false, error: { kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false },
      }), { reason: 'manual' })
    })
    expect(drawer.textContent).not.toContain('Post to board')
    expect(drawer.textContent).not.toContain('77ms')
    expect(drawer.textContent).not.toContain('masc_board_post')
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
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true, enabled: true,
            configured_bindings: [{ channel_id: '900000000000000002', keeper_name: 'lane_a' }],
          }]),
        )
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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

  it('reads the connectors again on the connector notice, and not on a Gate queue notice', async () => {
    const listeners = new Set<observer.ObserverListener>()
    const spy = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const notice = (topic: string) => {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['workspace'] }
      for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
    }
    let connectorReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        connectorReads += 1
        return jsonResponse(
          gqlGateConnectorsEnvelope([{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true, enabled: true,
            configured_bindings: [],
          }]),
        )
      }
      return jsonResponse({})
    }) as typeof fetch
    const settle = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 600)) })

    try {
      render(
        html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
        (b) => b.textContent?.trim() === label,
      ) as HTMLButtonElement
      await vi.waitFor(() => expect(button('Gate 커넥터')).toBeTruthy())
      button('Gate 커넥터').click()
      await vi.waitFor(() => expect(connectorReads).toBeGreaterThan(0))
      await settle()
      const before = connectorReads

      notice('gate_queue')
      await settle()
      expect(connectorReads).toBe(before)

      notice('gate_connector')
      await vi.waitFor(() => expect(connectorReads).toBe(before + 1))
      await settle()
      expect(connectorReads).toBe(before + 1)
    } finally {
      spy.mockRestore()
    }
  })

  it('offers binding rows and a bind button only to connectors that keep rows, never to Slack', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([
            {
              connector_id: 'slack', display_name: 'Slack', channel: 'slack',
              status: 'connected', connected: true, error: '', enabled: true,
              config_state: { state: 'enabled' }, gateway_state: 'connected', trigger_policy: 'mention_or_thread',
              slack_apps: {
                apps: [{
                  keeper_name: 'luna', phase: 'open', connected: true, gateway_state: 'connected',
                  bot_user_id: 'ULUNA', bot_name: null, workspace_id: 'T1', workspace_name: null,
                  error: null, granted_scopes: null,
                }],
                stray_files: [],
                folder_error: null,
              },
            },
            {
              connector_id: 'telegram', display_name: 'Telegram', channel: 'telegram',
              status: 'connected', connected: true, error: '', binding_store_read_ok: true, enabled: true,
              configured_bindings: [{ channel_id: '-100', keeper_name: 'luna' }],
            },
            {
              connector_id: 'imessage', display_name: 'iMessage', channel: 'imessage',
              status: 'offline', connected: true, error: 'chat database unreadable', enabled: true,
              binding_store_read_ok: true, configured_bindings: [],
              poll_state: 'polling', reply_mode: 'self-chat', chat_db_readable: false, cursor_rowid: 1,
            },
          ]),
        )
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const connectors = await vi.waitFor(() => {
      const button = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === 'Gate 커넥터')
      expect(button).toBeDefined()
      return button!
    })
    await act(() => connectors.click())
    const card = (name: string) => Array.from(container.querySelectorAll('article'))
      .find((article) => article.querySelector('h3')?.textContent?.startsWith(name))
    await vi.waitFor(() => {
      expect(card('Slack')).toBeDefined()
      expect(card('Telegram')).toBeDefined()
    })
    // iMessage is polling but its chat database cannot be read.
    expect(card('iMessage')?.querySelector('[data-connection="unavailable"]')?.getAttribute('data-tone')).toBe('warn')
    expect(card('Slack')?.querySelector('[data-connection="connected"]')?.getAttribute('data-tone')).toBe('ok')
    const buttons = (name: string) => Array.from(card(name)?.querySelectorAll('button') ?? []).map((b) => b.textContent?.trim())
    const bindingButtons = (name: string) => buttons(name).filter((label) => label === 'Unbind' || label?.includes('바인딩'))
    expect(bindingButtons('Telegram')).toEqual(['Unbind', '+ 채널 바인딩'])
    expect(bindingButtons('Slack')).toEqual([])
    expect(card('Slack')?.querySelectorAll('[data-testid="slack-app-row"]')).toHaveLength(1)
  })

  it('aborts the outstanding target page when the binding scope changes', async () => {
    const nameReads: Array<{ readonly connector: string; readonly scope: string; readonly afterId: string | null }> = []
    let finishChannelPage = () => {}
    const channelPage = new Promise<void>((resolve) => { finishChannelPage = resolve })
    let channelSignal: AbortSignal | null | undefined
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input, init)
        const connector = String(req?.vars.connector ?? '')
        const scope = String(req?.vars.scope ?? '')
        const after = typeof req?.vars.afterId === 'string' ? req.vars.afterId : null
        nameReads.push({ connector, scope, afterId: after })
        if (after !== null) {
          channelSignal = init?.signal
          await channelPage
        }
        const id = scope === 'SERVER' ? '2002' : after === null ? '1001' : '1002'
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope,
            afterId: after,
            hasMore: scope === 'CHANNEL' && after === null,
            nextAfterId: id,
            mappings: [{ id, name: `luna ${scope.toLowerCase()}` }],
          }),
        )
      }
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true, enabled: true,
            configured_bindings: [], configured_targets: [],
          }]),
        )
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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
    expect(nameReads).toEqual([{ connector: 'discord', scope: 'CHANNEL', afterId: null }])
    const more = await findButton('채널 더 불러오기')
    await act(() => more.click())
    await vi.waitFor(() => expect(channelSignal).toBeDefined())
    await selectServer()
    await vi.waitFor(() => expect(serverOption()).not.toBeNull())
    expect(container.querySelector<HTMLInputElement>('input[aria-label="서버 ID"]')?.value).toBe('')
    expect(channelSignal?.aborted).toBe(true)
    await act(() => finishChannelPage())
    expect(container.querySelector('option[value="1002"]')).toBeNull()
    expect(nameReads).toEqual([
      { connector: 'discord', scope: 'CHANNEL', afterId: null },
      { connector: 'discord', scope: 'CHANNEL', afterId: '1001' },
      { connector: 'discord', scope: 'SERVER', afterId: null },
    ])
  })

  it('keeps available connector targets and the manual ID while a later page is retried', async () => {
    const nameReads: Array<string | null> = []
    const cursor = 'channel/id & one'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input, init)
        expect(req?.vars.connector).toBe('discord')
        expect(req?.vars.scope).toBe('CHANNEL')
        expect(req?.vars.limit ?? null).toBeNull()
        const after = typeof req?.vars.afterId === 'string' ? req.vars.afterId : null
        nameReads.push(after)
        if (nameReads.length === 2) return jsonResponse({ error: 'directory unavailable' }, 503)
        const id = after === null ? cursor : nameReads.length === 4 ? '0 earlier id' : 'next channel'
        const loops = nameReads.length === 3
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope: 'CHANNEL',
            afterId: after,
            hasMore: after === null || loops,
            nextAfterId: loops ? cursor : id,
            mappings: [{ id, name: after === null ? 'first choice' : 'second choice' }],
          }),
        )
      }
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([{
            connector_id: 'discord', display_name: 'Discord', channel: 'discord',
            status: 'connected', connected: true, error: '', binding_store_read_ok: true, enabled: true,
            configured_bindings: [], configured_targets: [],
          }]),
        )
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
    const gqlReadPath = '/ws/alpha/graphql'
    const key = 'discord.trigger_policy'
    const readPaths: string[] = []
    const posts: { url: string; body: unknown }[] = []
    let current = 'mention_only'
    let finishWrite = () => {}
    const writeDone = new Promise<void>((resolve) => { finishWrite = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/ws/alpha/graphql') && url.includes('dashboardRuntimeParamsQuery')) {
        readPaths.push(url.split('?')[0]!)
        return jsonResponse({
          data: {
            runtimeParams: [{
              key,
              current: { __typename: 'RuntimeParamTextValue', textValue: current },
              default: { __typename: 'RuntimeParamTextValue', textValue: 'mention_only' },
              hasOverride: current !== 'mention_only',
              meta: {
                valueType: 'enum',
                description: 'Policy',
                choices: ['all', 'mention_only'],
                minValue: null,
                maxValue: null,
              },
            }],
          },
        })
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

    const config = () => html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="config" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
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
    expect(readPaths).toEqual([gqlReadPath])
    expect(observedCurrent()).toBeUndefined()
    finishWrite()

    await vi.waitFor(() => expect(observedCurrent()).toBe('user_only:42'))
    await act(() => button('기본값 복원').click())
    await vi.waitFor(() => expect(observedCurrent()).toBe('mention_only'))
    expect(posts[1]).toEqual({ url: `${path}/clear`, body: { param_key: key } })
    expect(readPaths).toEqual([gqlReadPath, gqlReadPath, gqlReadPath])
  })

  it('handles Browser Lane HTTP 503 unattached state gracefully on Addons tab', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData(browserRack()))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          ...(detached
            ? { runtime_presence: 'retained', phase: { kind: 'detached' } }
            : { runtime_presence: 'live', stopping: false, phase: { kind: 'attached' } }),
        }],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
      (entry) => entry.textContent?.trim() === label,
    )
    await vi.waitFor(() => expect(button('Music Studio 열기')).toBeDefined())
    expect(button('액션 실행')).toBeUndefined()
    await act(() => button('Music Studio 열기')!.click())
    // No declaration holds the worker, so its address is its own addon_id.
    expect(navigate).toHaveBeenCalledWith('/lanes/addons/music-studio/studio')
    await act(() => button('지금 종료')!.click())
    await vi.waitFor(() => expect(button('Music Studio 열기')).toBeUndefined())
    expect(detached).toBe(true)
  })

  it('asks before a restart of a declared worker and shows the request waiting', async () => {
    const id = 'declared-worker'
    let restartBody: unknown = null
    let restartPosts = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/restart' && init?.method === 'POST') {
        restartPosts += 1
        restartBody = JSON.parse(String(init.body))
        return jsonResponse({ instance_id: id, restart_request: { requested_at: 1, held_by: null } })
      }
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'observer', run_id: 'observer',
          title: 'Observer', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 0, action_schema: null,
          runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
          configuration: { id: 'observer', source_path: '/decl/observer.toml', revision: 'r1' },
          restart_request: restartBody === null ? null : { requested_at: 1, held_by: 'image is not on the host' },
        }],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const button = (label: string) => Array.from(container.querySelectorAll('button')).find(
      (entry) => entry.textContent?.trim() === label,
    )
    await vi.waitFor(() => expect(button('다시 시작')).toBeDefined())
    expect(container.querySelector('[data-testid="addon-restart-waiting"]')).toBeNull()
    await act(() => button('다시 시작')!.click())
    expect(container.querySelector('[data-testid="addon-restart-confirm"]')?.textContent).toContain('취소할 수 없습니다')
    expect(restartBody).toBeNull()
    // A double click lands before the disabled button renders.
    await act(() => {
      const confirm = button('다시 시작 확인')!
      confirm.click()
      confirm.click()
    })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-restart-waiting"]')?.textContent)
      .toContain('image is not on the host'))
    expect(restartBody).toEqual({ instance_id: id })
    expect(restartPosts).toBe(1)
    expect(container.querySelector('[data-testid="addon-restart-confirm"]')).toBeNull()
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [{ id: 'studio-a', source_path: '/cfg/lane-addons/studio-a.toml', enabled: true, instance_id: id, source_revision: 'src', desired_revision: 'rev', application: { kind: 'applied', instance_id: id } }],
        },
        rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
        }],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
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
      if (isLaneAddonsRelayUrl(url)) await listGate()
      if (url === '/api/v1/music/capabilities') return jsonResponse({
        protocol: 1, installed: true, revision: 'a'.repeat(64), lanes: [{ instance_id: id, incarnation: id }],
        companion_revision: { state: 'matches', revision: 'a'.repeat(64) },
      })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [{ id: holder, source_path: `/cfg/lane-addons/${holder}.toml`, enabled: true, instance_id: id, source_revision: 'src', desired_revision: 'rev', application: { kind: 'applied', instance_id: id } }],
        },
        rows: [], coverage: [], instances: [{
          instance_id: id, incarnation: id, addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: 'a'.repeat(64), observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
        }],
      }))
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
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1), { timeout: 5000 })
      expect(container.textContent).not.toContain('다른 Add-on 설치')
      // The list is read once the lane is known, not also before it.
      expect(requested.filter(isLaneAddonsRelayUrl)).toHaveLength(1)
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
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(studioAssetLinks()).toHaveLength(1), { timeout: 5000 })
      const listReads = () => requested.filter(isLaneAddonsRelayUrl).length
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
      if (isLaneAddonsRelayUrl(String(input)) && down) {
        requested.push(String(input))
        return jsonResponse({ error: 'lane add-ons store is down' }, 500)
      }
      return lane(input, init)
    }) as typeof fetch
    const restore = keepRoute()
    const mounts = watchStudioMounts()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const button = (label: string) => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === label)
      await vi.waitFor(() => expect(held).toHaveLength(1), { timeout: 5000 })
      await vi.waitFor(() => expect(container.querySelector('[role="status"]')?.textContent).toContain('확인 중'))
      expect(button('다시 확인')).toBeDefined()
      // A lane Add-on frame lands while the list is read; its answer is kept stale.
      resourceCache.invalidateTopics(['lane_addon'])
      holding = false
      await act(() => held[0]!())
      await vi.waitFor(() => expect(button('그 설치의 Music Studio 열기')).toBeDefined())
      expect(requested.filter(isLaneAddonsRelayUrl)).toHaveLength(2)
    } finally {
      render(null, { container })
      restore()
    }
  })

  it('does not mount the Music Studio when no installation holds the lane', async () => {
    const requested: string[] = []
    const lane = musicLaneFetch('studio-a', requested)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isLaneAddonsRelayUrl(String(input))) {
        requested.push(String(input))
        return jsonResponse(laneAddonsRelayData({ configuration: null, rows: [], coverage: [], instances: [] }))
      }
      return lane(input, init)
    }) as typeof fetch
    const restore = keepRoute()
    const mounts = watchStudioMounts()
    goTo('/runtime/addons/studio-a/studio')
    try {
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="studio-a" entityTab="studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const back = () => Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === 'Add-on 설치 보기')
      await vi.waitFor(() => expect(back()).toBeDefined(), { timeout: 5000 })
      expect(container.querySelector('.wk-music')).not.toBeNull()
      expect(container.querySelector('[data-testid="runtime-addons-tab"]')).toBeNull()
      // The studio fills the Add-on read the top bar's Add-on menu lists, once the lane is known.
      await vi.waitFor(() => expect(requested.some(isLaneAddonsRelayUrl)).toBe(true))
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: 'music-worker', incarnation: 'music-worker', addon_id: 'music-studio', run_id: 'music-studio',
          title: 'Music Studio', revision: oldRev, observation_seq: 1, rows_count: 1, action_schema: null,
          runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
        }],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isLaneAddonsRelayUrl(String(input))) return jsonResponse(laneAddonsRelayData({
        configuration: null, rows: [], coverage: [], instances: [{
          instance_id: 'test-worker', incarnation: 'test-worker', addon_id: 'action-test',
          title: 'Action test', run_id: 'test', revision: '1', observation_seq: 1, rows_count: 1,
          runtime_presence: 'live', phase: { kind: 'attached' }, action_schema: { type: 'object' },
        }],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isLaneAddonsRelayUrl(String(input))) return jsonResponse(laneAddonsRelayData({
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
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('documents', 'w-documents'), declaration('other', 'w-other')] },
        instances: [worker('documents', 'study'), worker('other', 'elsewhere')], rows: [], coverage: [],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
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
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

    // The Keepers workspace marks each Keeper's saved subscriptions from a read of its own, taken before this save.
    await resourceCache.fetch(KEEPER_ADDON_SUBSCRIPTIONS_KEY, async () => ({ ok: true as const, value: new Map() }))
    expect(resourceCache.peek(KEEPER_ADDON_SUBSCRIPTIONS_KEY)).toMatchObject({ kind: 'value', stale: false })

    await subscribe('summary', '  deshi ')
    await vi.waitFor(() => expect(saves).toEqual([
      { operation: 'save', expected_source_revision: String(1).padStart(64, '0'), subscriptions: [wire('sensei', 'changes'), wire('deshi', 'summary')] },
    ]))
    await vi.waitFor(() => expect(subscribers()).toEqual(['sensei', 'deshi']))
    // The server announces no save, so the save marks that read stale: the marks are read again when drawn.
    expect(resourceCache.peek(KEEPER_ADDON_SUBSCRIPTIONS_KEY)).toMatchObject({ kind: 'value', stale: true })

    // The same subscription again is not sent: the server would refuse a duplicate.
    await subscribe('summary', 'deshi')
    await vi.waitFor(() => expect(container.textContent).toContain('이미'))
    expect(saves).toHaveLength(1)

    // Another writer adds a subscription. A removal that names the revision this page read is refused, the page says
    // so and reads the configuration again.
    server.subscriptions = [...server.subscriptions, wire('kohai', 'changes')]
    server.revision += 1
    await resourceCache.fetch(KEEPER_ADDON_SUBSCRIPTIONS_KEY, async () => ({ ok: true as const, value: new Map() }))
    expect(resourceCache.peek(KEEPER_ADDON_SUBSCRIPTIONS_KEY)).toMatchObject({ kind: 'value', stale: false })
    await unsubscribe('sensei')
    await vi.waitFor(() => expect(container.textContent).toContain('subscription configuration revision conflict'))
    // A refusal means the file moved since: the Keepers workspace's read is as stale as after a save.
    expect(resourceCache.peek(KEEPER_ADDON_SUBSCRIPTIONS_KEY)).toMatchObject({ kind: 'value', stale: true })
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
      .find((entry) => entry.textContent?.trim() === 'TOML 열기')!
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
      return isLaneAddonsRelayUrl(String(input))
        ? jsonResponse(laneAddonsRelayData({ configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] }))
        : jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
  const mountDeclarationCard = async (initialText: string, readFails = false, options: { ports?: unknown[]; settings?: boolean } = {}) => {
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
        webhook_ports: path === quizPath ? options.ports ?? [] : [],
        installation_id: path === quizPath ? server.installationId : 'other',
        binding: null,
      }
    }
    const server = {
      text: initialText,
      applied: initialText,
      installationId: 'quiz' as string | null | undefined,
      readHold: null as Promise<void> | null,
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
          if (server.readHold) await server.readHold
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
      if (isLaneAddonsRelayUrl(url) && server.listFails) return jsonResponse({ error: 'unavailable' }, 500)
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [listed('quiz', quizPath, server.applied), listed('other', otherPath, otherText)],
        },
        instances: [], rows: [], coverage: [],
      }))
      return jsonResponse({})
    }) as typeof fetch
    if (options.settings) resetRouterForTests('/lanes/addons/quiz?view=settings')
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId=${options.settings ? 'quiz' : undefined} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

  it('identifies Webhook settings by the saved ports and opens the right declaration without writing', async () => {
    const text = declarationOn + '[[webhooks]]\nid = "alerts"\n'
    const { card, button, reads, saves, pick } = await mountDeclarationCard(text, false, { ports: [
      { id: 'alerts', direction: 'inbound', port: 'received' },
      { id: 'report', direction: 'outbound', port: 'send' },
    ] })
    await vi.waitFor(() => expect(card().querySelector('h3')?.textContent).toBe('Webhook 설정'))
    expect(card().textContent).toContain('quiz.toml 기준')
    expect(card().textContent).toContain('수신 1')
    expect(card().textContent).toContain('발신 1')
    expect(card().textContent).toMatch(/alerts\s*출력\s*received/)
    expect(card().textContent).toMatch(/report\s*동작\s*send/)
    expect(card().querySelector('textarea')).toBeNull()
    expect(reads).toHaveLength(1)
    await act(() => button('TOML 열기').click())
    await vi.waitFor(() => expect(card().querySelector('textarea')?.value).toBe(text))
    expect(button('TOML 닫기').getAttribute('aria-expanded')).toBe('true')
    expect(saves).toHaveLength(0)
    await pick('other')
    expect(card().querySelector('h3')?.textContent).toBe('플러그인 사용 설정')
    expect(card().textContent).not.toContain('alerts')
  })

  it.each(['other', undefined])('keeps a settings link off a replaced declaration with installation ID %s', async (id) => {
    const restore = keepRoute()
    try {
      const { card, button, server, saves, power } = await mountDeclarationCard(declarationOn, false, { settings: true })
      server.installationId = id
      server.text = 'id = "other"\nenabled = true\n'
      await act(() => button('TOML 열기').click())
      await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('설치'))
      expect(card().querySelector('textarea')).toBeNull()
      await act(() => power().click())
      await vi.waitFor(() => expect(power().disabled).toBe(false))
      expect(saves).toHaveLength(0)
    } finally { restore() }
  })

  it.each(['other', undefined])('keeps a rack switch off a replaced file with installation ID %s', async (id) => {
    const { card, server, saves, power } = await mountDeclarationCard(declarationOn)
    await vi.waitFor(() => expect(card().textContent).toContain('quiz'))
    server.installationId = id
    server.text = 'id = "other"\nenabled = true\n'
    await act(() => power().click())
    await vi.waitFor(() => expect(power().disabled).toBe(false))
    expect(saves).toHaveLength(0)
    expect(card().querySelector('[role="alert"]')?.textContent).toContain('설치')
    expect(server.text).toBe('id = "other"\nenabled = true\n')
  })

  it('keeps a rack switch off broken TOML but leaves its text open for repair', async () => {
    const { card, button, server, saves, power } = await mountDeclarationCard(declarationOn)
    server.installationId = null
    server.text = 'id = ['
    await act(() => power().click())
    await vi.waitFor(() => expect(power().disabled).toBe(false))
    expect(saves).toHaveLength(0)
    await act(() => button('TOML 열기').click())
    await vi.waitFor(() => expect(card().querySelector('textarea')?.value).toBe(server.text))
  })

  it('permits a legacy rack switch while the listed revision still matches', async () => {
    const { server, pressPower } = await mountDeclarationCard(declarationOn)
    server.installationId = undefined
    await pressPower()
    expect(server.text).toBe(declarationOff)
  })

  it('does not move the replacement installation to a different run', async () => {
    const { server, card, saves } = await mountDeclarationCard(declarationOn)
    const field = card().querySelector<HTMLInputElement>('[data-testid="addon-declaration-run"] input')!
    field.value = 'new-run'
    await act(() => { field.dispatchEvent(new Event('input', { bubbles: true })) })
    server.installationId = 'other'
    server.text = 'id = "other"\nrun_id = "quiz"\n'
    await act(() => card().querySelector<HTMLButtonElement>('[data-testid="addon-declaration-move"]')!.click())
    await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('설치'))
    expect(saves).toHaveLength(0)
  })

  it('reports a settings list refresh failure without claiming that the admin lacks access', async () => {
    const restore = keepRoute()
    try {
      const { server, refreshList } = await mountDeclarationCard(declarationOn, false, { settings: true })
      server.listFails = true
      await refreshList()
      await vi.waitFor(() => expect(container.textContent).toContain('모듈 목록을 갱신하지 못해'))
      expect(container.textContent).not.toContain('설정은 관리자만')
      expect(container.querySelector('[data-testid="addon-declaration"]')).toBeNull()
    } finally { restore() }
  })

  it('keeps a late file read out of a settings link to the same module', async () => {
    const restore = keepRoute()
    let release = () => {}
    try {
      const { card, button, server, reads } = await mountDeclarationCard(declarationOn)
      await vi.waitFor(() => expect(card().textContent).toContain('quiz'))
      server.readHold = new Promise<void>(resolve => { release = resolve })
      await act(() => button('TOML 열기').click())
      await vi.waitFor(() => expect(reads).toHaveLength(2))
      server.installationId = 'replacement'
      server.text = 'id = "replacement"\n'
      resetRouterForTests('/lanes/addons/quiz?view=settings')
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="quiz" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await act(async () => { release() })
      await vi.waitFor(() => expect(card().querySelector('[role="alert"]')?.textContent).toContain('설치'))
      expect(card().querySelector('textarea')).toBeNull()
      expect(card().textContent).not.toContain('replacement')
    } finally {
      release()
      restore()
    }
  })

  it.each(['renamed', undefined])('ends a settings edit when a saved file can no longer be attributed to this installation (%s)', async (id) => {
    const restore = keepRoute()
    try {
      const { card, button, server, saves } = await mountDeclarationCard(declarationOn, false, { settings: true })
      if (id === undefined) server.installationId = undefined
      await act(() => button('TOML 열기').click())
      await vi.waitFor(() => expect(card().querySelector('textarea')).not.toBeNull())
      const field = card().querySelector('textarea')!
      field.value = 'id = "renamed"\n'
      fireEvent.input(field)
      server.installationId = id
      await act(() => button('저장').click())
      await vi.waitFor(() => expect(saves).toHaveLength(1))
      await vi.waitFor(() => expect(card().querySelector('textarea')).toBeNull())
      expect(card().textContent).toContain('저장했습니다')
    } finally { restore() }
  })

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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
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
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
    const open = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="addon-declaration"] button')).find((entry) => entry.textContent?.trim() === 'TOML 열기')!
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
    await act(() => button('TOML 열기').click())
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
    await act(() => button('TOML 열기').click())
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
      installationId: 'consumer',
      /** What the edit route answers instead of an edited text. */
      editRefusal: null as { readonly status: number; readonly body: Record<string, unknown> } | null,
      /** The run the loader reads from the file. */
      runId: 'world',
      readHold: null as Promise<void> | null,
      /** Runs once the edit route has its answer: another writer between the edit and the save. */
      afterEdit: null as (() => void) | null,
      /** The edit route waits for this before it answers. */
      editHold: null as Promise<void> | null,
    }
    const documentOf = (text: string) => {
      const sources = known.get(text)
      return {
        file_name: 'consumer.toml', source_path: path('consumer'), source_text: text, source_revision: revisionOf(text),
        installation_id: sources === undefined ? null : server.installationId,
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
          if (server.readHold) await server.readHold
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
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({
        configuration: {
          directory: '/cfg/lane-addons', complete: true, issues: [],
          declarations: [listed('consumer', workerSources === undefined ? null : 'i-consumer'), listed('producer', 'i-producer')],
        },
        instances: [
          workerOf('producer', [], { runs: { lanes: ['runs'] } }),
          ...(workerSources === undefined ? [] : [workerOf('consumer', workerSources, {})]),
        ],
        rows: [], coverage: [],
      }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
    const writeElsewhere = (sources: readonly Source[], id = 'consumer') => {
      server.installationId = id
      server.text = textOf(sources).replace('id = "consumer"', `id = "${id}"`)
      known.set(server.text, sources)
    }
    const removes = () => Array.from(card().querySelectorAll<HTMLButtonElement>('[data-testid="addon-input-remove"]'))
    const idField = () => card().querySelector<HTMLInputElement>('input[aria-label="입력 id"]')!
    const alert = () => card().querySelector('[role="alert"]')?.textContent ?? ''
    return { server, card, rows, joinButton, choose, typeId, textOf, revisionOf, laneOutput, reads, edits, saves, writeElsewhere, removes, idField, alert }
  }

  it('never edits inputs on a replacement installation with the same run', async () => {
    const { writeElsewhere, choose, joinButton, alert, edits, saves } = await mountInputs([])
    await choose('producer / runs')
    writeElsewhere([], 'replacement')
    await act(() => joinButton().click())
    await vi.waitFor(() => expect(alert()).toContain('설치'))
    expect(edits).toHaveLength(0)
    expect(saves).toHaveLength(0)
  })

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
    await vi.waitFor(() => expect(alert()).toContain('파일이 그사이 바뀌어서 입력 scores 를 고치지 않았습니다'))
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
    await vi.waitFor(() => expect(alert()).toContain('파일이 그사이 바뀌어서 저장하지 않았습니다'))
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
    await vi.waitFor(() => expect(alert()).toContain('입력을 고치지 못했습니다'))
    expect(saves).toEqual([])
    expect(idField().value).toBe('scores')
    expect(joinButton().textContent?.trim()).toBe('선 옮기기')
  })

  it('brings the declaration into view once on open and keeps the editing position during input', async () => {
    const { card, saves } = await mountInputs([])
    const toggle = Array.from(card().querySelectorAll('button')).find(button => button.textContent?.trim() === 'TOML 열기')!
    const reveal = vi.fn()
    card().scrollIntoView = reveal
    await act(() => { toggle.focus(); toggle.click() })
    await vi.waitFor(() => expect(card().querySelector('textarea')).not.toBeNull())
    const editor = card().querySelector<HTMLTextAreaElement>('textarea[aria-label="선언 TOML"]')!
    expect(reveal).toHaveBeenCalledTimes(1)
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(toggle.getAttribute('aria-controls')).toBe(editor.id)
    await act(() => {
      editor.focus()
      editor.value += '# draft\n'
      editor.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(document.activeElement).toBe(editor)
    expect(reveal).toHaveBeenCalledTimes(1)
    await act(() => toggle.click())
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(card().querySelector('textarea')).toBeNull()
    expect(saves).toEqual([])
  })

  it('does not pull a reader back after focusing the inputs while a declaration opens', async () => {
    const { server, card, reads } = await mountInputs([])
    let release = () => {}
    server.readHold = new Promise<void>(resolve => { release = resolve })
    const reveal = vi.fn()
    card().scrollIntoView = reveal
    const toggle = Array.from(card().querySelectorAll('button')).find(button => button.textContent?.trim() === 'TOML 열기')!
    const count = reads.length
    await act(() => { toggle.focus(); toggle.click() })
    await vi.waitFor(() => expect(reads.length).toBeGreaterThan(count))
    const summary = card().querySelector<HTMLElement>('summary')!
    await act(() => { summary.focus(); summary.click() })
    expect(document.activeElement).toBe(summary)
    await act(async () => { release() })
    await vi.waitFor(() => expect(card().querySelector('textarea')).not.toBeNull())
    expect(document.activeElement).toBe(summary)
    expect(reveal).not.toHaveBeenCalled()
  })

  it('locks the inputs and the text while a change is out, and the inputs while the text holds an edit', async () => {
    const scores = { source_id: 'scores', kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' }
    const whole = { source_id: 'whole', kind: 'lane_output', installation_id: 'producer', selection: 'latest_completed' }
    const { server, card, removes, saves } = await mountInputs([scores, whole])
    const open = Array.from(card().querySelectorAll('button')).find((entry) => entry.textContent?.trim() === 'TOML 열기')!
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
    expect(joinButton().title).toBe('그 id 는 다른 종류의 입력이 쓰고 있습니다.')
  })

  it('gives the declaration card to an admin session only', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => isLaneAddonsRelayUrl(String(input))
      ? jsonResponse(laneAddonsRelayData({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [{ id: 'quiz', source_path: '/cfg/lane-addons/quiz.toml', enabled: true, instance_id: null, desired_revision: 'rev-quiz', application: { kind: 'inactive' } }],
          },
          instances: [], rows: [], coverage: [],
        }))
      : jsonResponse({})) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-module-facts"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="addon-declaration"]')).toBeNull()
  })

  it('opens the Add-on installation named by #/lanes/addons/<installation_id> instead of the first instance', async () => {
    const declaration = (id: string, instanceId: string | null, title: string, category: string) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, title, ui_category: category, application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId } })
    const instance = (instanceId: string, title: string, presence: 'live' | 'retained' = 'live') =>
      ({ instance_id: instanceId, addon_id: instanceId, title, revision: 'r1', incarnation: 'i1', run_id: 'run', runtime_presence: presence, phase: { kind: presence === 'live' ? 'attached' : 'retained' }, observation_seq: 1, rows_count: 0, action_schema: null })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [declaration('librarian', 'worker-a', 'Librarian', 'memory_judgment'), declaration('music-studio', 'worker-b', 'Music Studio', 'voice_media')],
          },
          instances: [instance('worker-a', 'Librarian'), instance('worker-b', 'Music Studio')],
          rows: [], coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="music-studio" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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

  it('names each rack module by the glyph of its category: declared, none, and a live worker no declaration names', async () => {
    const declaration = (id: string, category: string | null) => ({
      id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: null, desired_revision: `rev-${id}`,
      ...(category === null ? {} : { ui_category: category }),
      application: { kind: 'inactive' },
    })
    // Attached by hand: no declaration names it, and its category comes with the instance's package.
    const attachedByHand = {
      instance_id: 'machine-by-hand', addon_id: 'machine', title: 'Machine', revision: 'r1', incarnation: 'i1', run_id: 'run',
      runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
      package: { ui_category: 'execution_environment' },
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => isLaneAddonsRelayUrl(String(input))
      ? jsonResponse(laneAddonsRelayData({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [declaration('studio', 'voice_media'), declaration('plain', null)],
          },
          instances: [attachedByHand], rows: [], coverage: [],
        }))
      : jsonResponse({})) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const glyphOf = (moduleId: string) => container.querySelector(`button[data-module-id="${moduleId}"] [data-category-glyph]`)
    await vi.waitFor(() => expect(glyphOf('studio')).not.toBeNull())
    expect(glyphOf('studio')?.getAttribute('data-category-glyph')).toBe('voice_media')
    expect(glyphOf('studio')?.getAttribute('title')).toBe('분류: 음성 · 미디어')
    expect(glyphOf('plain')?.getAttribute('data-category-glyph')).toBe('uncategorized')
    expect(glyphOf('plain')?.getAttribute('title')).toBe('분류: 기타')
    expect(glyphOf('machine-by-hand')?.getAttribute('data-category-glyph')).toBe('execution_environment')
  })

  it.each(['old', 'gone'])('resolves a settings link to the saved declaration only, including a retained worker (%s)', async (id) => {
    const restore = keepRoute()
    const reads: string[] = []
    let names = ['other', 'old']
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/lane-addons/declaration') reads.push(url.searchParams.get('source_path')!)
      if (isLaneAddonsRelayUrl(String(input))) return jsonResponse(laneAddonsRelayData({
        configuration: {
          directory: '/cfg', complete: true, issues: [],
          declarations: names.map((name) => ({
            id: name, source_path: `/cfg/${name}.toml`, enabled: true, instance_id: name,
            title: name, application: { kind: 'applied', instance_id: name },
          })),
        },
        instances: names.map((name) => ({
          addon_id: 'shared', instance_id: name, title: name, revision: 'r1', incarnation: 'i1', run_id: name,
          runtime_presence: name === 'old' ? 'retained' : 'live', phase: { kind: name === 'old' ? 'retained' : 'attached' },
          observation_seq: 1, rows_count: 0, action_schema: null,
        })),
        rows: [], coverage: [],
      }, { url: String(input), init }))
      return jsonResponse({})
    }) as typeof fetch
    try {
      resetRouterForTests(`/lanes/addons/${id}?view=settings`)
      const workspace = () => html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId=${id} onNavigate=${resetRouterForTests} onInspect=${vi.fn()} />`
      const view = render(workspace(), { container })
      const editor = () => container.querySelector('[data-testid="addon-declaration"]')
      if (id === 'old') {
        await vi.waitFor(() => expect(reads).toEqual(['/cfg/old.toml']))
        expect(editor()).not.toBeNull()
        expect(container.querySelector('[data-testid="addon-declaration"], [data-testid="addon-module-facts"]')).toBe(editor())
        fireEvent.click(container.querySelector('button[data-module-id="other"]')!)
        await vi.waitFor(() => expect(reads.at(-1)).toBe('/cfg/other.toml'))
        names = ['old']
        resourceCache.invalidateKey('runtime:lane-addons')
        await act(async () => { await resourceCache.fetch('runtime:lane-addons', (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }), { reason: 'manual' }) })
        await vi.waitFor(() => expect(container.querySelector('button[data-module-id="other"]')).toBeNull())
        expect(editor()).toBeNull()
        expect(container.textContent).toMatch(/other\s*설정을 찾을 수 없습니다/)
        expect(reads).toEqual(['/cfg/old.toml', '/cfg/other.toml'])
        fireEvent.click(view.getByRole('button', { name: 'old 다시 열기' }))
        view.rerender(workspace())
        expect(currentRoute.value.query.view).toBe('settings')
        await vi.waitFor(() => expect(reads).toEqual(['/cfg/old.toml', '/cfg/other.toml', '/cfg/old.toml']))
      } else {
        await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-address-missing"]')).not.toBeNull())
        expect(editor()).toBeNull()
        expect(reads).toEqual([])
        fireEvent.click(container.querySelector('button[data-module-id="other"]')!)
        await vi.waitFor(() => expect(reads).toEqual(['/cfg/other.toml']))
      }
    } finally { restore() }
  })

  it('opens the past-records list when the addressed installation is retained', async () => {
    const requestedIncludeRetained: (boolean | undefined)[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        requestedIncludeRetained.push(laneAddonsIncludeRetainedFromRequest(url, init))
        return jsonResponse(laneAddonsRelayData({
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
        }, { url, init }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="old-one" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      const past = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('과거 분리·실패 이력'))
      expect(past?.getAttribute('aria-pressed')).toBe('true')
    }, { timeout: 3000 })
    await vi.waitFor(() => {
      expect(container.querySelector('button[data-instance-id="worker-old"]')?.getAttribute('aria-pressed')).toBe('true')
    })
    expect(container.querySelector('button[data-instance-id="worker-live"]')).toBeNull()
    expect(requestedIncludeRetained).toContain(false)
    expect(requestedIncludeRetained).toContain(true)
  })

  it('follows the addressed installation between the live and past lists when the cached value changes', async () => {
    const declaration = (id: string, instanceId: string | null) =>
      ({ id, source_path: `/cfg/lane-addons/${id}.toml`, enabled: true, instance_id: instanceId, title: id, application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId } })
    const instance = (id: string, presence: 'live' | 'retained') =>
      ({ instance_id: id, addon_id: 'one', title: 'One', revision: 'r1', incarnation: 'i1', run_id: 'run', runtime_presence: presence, phase: { kind: presence }, observation_seq: 1, rows_count: 0, action_schema: null })
    let payload: unknown = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w1')] }, instances: [instance('w1', 'live')], rows: [], coverage: [] }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(payload as Parameters<typeof laneAddonsRelayData>[0], { url, init }))
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonResponse({ ok: false, error: 'not attached' }, 503)
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="one" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const pressed = () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('과거 분리·실패 이력'))?.getAttribute('aria-pressed')
    await vi.waitFor(() => expect(container.querySelector('button[data-instance-id="w1"]')?.getAttribute('aria-pressed')).toBe('true'))
    expect(pressed()).toBe('false')

    // The worker's record turns retained: `includeRetained: false` returns no live worker, so the tab lazily fetches retained history.
    resourceCache.invalidateKey(LANE_ADDONS_CACHE_KEY)
    resourceCache.invalidateKey(LANE_ADDONS_RETAINED_CACHE_KEY)
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w1')] }, instances: [instance('w1', 'retained')], rows: [], coverage: [] }
    const refreshed = await resourceCache.fetch<{ readonly instances: readonly { readonly runtime_presence?: string }[] }>(LANE_ADDONS_CACHE_KEY, (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }), { reason: 'manual' })
    expect(refreshed.kind === 'value' ? refreshed.data?.instances : refreshed.kind + ': ' + (refreshed.kind === 'failed' ? refreshed.error.message : '')).toEqual([])
    await vi.waitFor(() => expect(pressed()).toBe('true'))
    await vi.waitFor(() => expect(container.querySelector('button[data-instance-id="w1"]')?.getAttribute('aria-pressed')).toBe('true'))

    // Detach: the declaration keeps `instance_id: null`; the retained record is still reachable from the address.
    resourceCache.invalidateKey(LANE_ADDONS_CACHE_KEY)
    resourceCache.invalidateKey(LANE_ADDONS_RETAINED_CACHE_KEY)
    payload = {
      configuration: { directory: '/cfg/lane-addons', complete: true, issues: [],
        declarations: [{ ...declaration('one', null), desired_revision: 'rev' }] },
      instances: [{ ...instance('w1', 'retained'), configuration: { id: 'one', revision: 'rev' } }],
      rows: [], coverage: [],
    }
    await act(async () => {
      await Promise.all([
        resourceCache.fetch(LANE_ADDONS_CACHE_KEY, (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }), { reason: 'manual' }),
        resourceCache.fetch(LANE_ADDONS_RETAINED_CACHE_KEY, (signal) => fetchLaneAddonsRelay({ signal, includeRetained: true }), { reason: 'manual' }),
      ])
    })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-address-missing"]')).toBeNull())
    expect(container.querySelector('[data-testid="addon-address-opened"]')?.textContent).toContain('one')
    expect(pressed()).toBe('true')

    // Re-attach under a new worker: the address returns to the live list and selects the new instance.
    resourceCache.invalidateKey(LANE_ADDONS_CACHE_KEY)
    resourceCache.invalidateKey(LANE_ADDONS_RETAINED_CACHE_KEY)
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [declaration('one', 'w2')] }, instances: [instance('w2', 'live'), instance('w1', 'retained')], rows: [], coverage: [] }
    await act(async () => { await resourceCache.fetch(LANE_ADDONS_CACHE_KEY, (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }), { reason: 'manual' }) })
    await vi.waitFor(() => expect(pressed()).toBe('false'))
    expect(container.querySelector('button[data-instance-id="w2"]')?.getAttribute('aria-pressed')).toBe('true')

    // The declaration disappears: the address is reported missing, not silently redirected.
    resourceCache.invalidateKey(LANE_ADDONS_CACHE_KEY)
    resourceCache.invalidateKey(LANE_ADDONS_RETAINED_CACHE_KEY)
    payload = { configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [instance('w2', 'live')], rows: [], coverage: [] }
    await act(async () => { await resourceCache.fetch(LANE_ADDONS_CACHE_KEY, (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }), { reason: 'manual' }) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-address-missing"]')).not.toBeNull())
  })

  it('shows an address-missing notice when #/lanes/addons/<id> names no declaration', async () => {
    const privateCalls: unknown[] = []
    const otherPlayer = {
      instance_id: 'other', addon_id: 'gone', incarnation: 'other', title: 'Player', revision: 'r1',
      run_id: 'other', runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
      observation_seq: 1, rows_count: 0, action_schema: null,
      package: { ui_category: 'voice_media', outputs: { playback: {} } },
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/operator') {
        privateCalls.push(JSON.parse(String(init?.body)))
        return jsonResponse({ schema: null })
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({ configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [otherPlayer], rows: [], coverage: [] }, { url, init }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'browser lane addon is not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const missing = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="addon-address-missing"]')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    expect(missing.textContent).toContain('gone')
    expect(privateCalls).toEqual([])
    expect(container.querySelector('.la-admin')).toBeNull()
    expect(container.querySelector('[data-testid="addon-declaration"]')).toBeNull()
    expect(container.querySelector('.la-schedule')).toBeNull()
    fireEvent.click(container.querySelector('button[data-instance-id="other"]')!)
    await vi.waitFor(() => expect(privateCalls).toEqual([
      { mode: 'describe', instance_id: 'other', expected_incarnation: 'other' },
    ]))
    expect(container.querySelector('.la-admin')).not.toBeNull()
  })

  it('opens retained history for an undeclared retained instance id deep link', async () => {
    const requestedIncludeRetained: (boolean | undefined)[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        requestedIncludeRetained.push(laneAddonsIncludeRetainedFromRequest(url, init))
        return jsonResponse(laneAddonsRelayData({
          configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] },
          instances: [
            { instance_id: 'worker-retained-9', addon_id: 'legacy-worker', title: 'Retained Nine', revision: 'r1', incarnation: 'i0', run_id: 'run', runtime_presence: 'retained', phase: { kind: 'retained' }, observation_seq: 3, rows_count: 2, action_schema: null },
          ],
          rows: [], coverage: [],
        }, { url, init }))
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId="worker-retained-9" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(container.querySelector('button[data-instance-id="worker-retained-9"]')?.getAttribute('aria-pressed')).toBe('true')
    }, { timeout: 3000 })
    expect(container.querySelector('[data-testid="addon-address-missing"]')).toBeNull()
    expect(requestedIncludeRetained).toContain(false)
    expect(requestedIncludeRetained).toContain(true)
  })

  it('shows explicit loading and error alerts for retained history instead of empty copy', async () => {
    let failRetained: ((res: Response) => void) | null = null
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        if (laneAddonsIncludeRetainedFromRequest(url, init) === true) {
          return new Promise<Response>((resolve) => { failRetained = resolve })
        }
        return jsonResponse(laneAddonsRelayData({
          configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] },
          instances: [],
          rows: [], coverage: [],
        }, { url, init }))
      }
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const pastBtn = await vi.waitFor(() => {
      const btn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('과거 분리·실패 이력'))
      expect(btn).toBeTruthy()
      return btn!
    })
    fireEvent.click(pastBtn)
    await vi.waitFor(() => expect(container.textContent).toContain('불러오는 중…'))
    expect(container.textContent).not.toContain('지난 기록이 없습니다.')
    await act(async () => {
      failRetained?.(jsonResponse({ errors: [{ message: '보관 저장소 오류' }] }, 500))
    })
    const errEl = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="addon-retained-error"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(errEl.textContent).toContain('과거 이력 조회 실패')
    expect(container.textContent).not.toContain('지난 기록이 없습니다.')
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
            questions: [{
              question_id: 'q-space', header: 'Workspace', prompt: '**Workspace** name?',
              mode: 'single', free_text: { allowed: true, hint: null }, choices: [],
            }],
            resolution: { state: 'open' },
          }],
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const asksPanel = await vi.waitFor(() => {
      const panel = container.querySelector('[data-testid="lane-addon-asks-panel"]')
      expect(panel?.querySelector('input[aria-describedby]')).toBeInstanceOf(HTMLInputElement)
      return panel!
    })
    const input = asksPanel.querySelector('input[aria-describedby]') as HTMLInputElement
    const prompt = document.getElementById(input.getAttribute('aria-describedby')!)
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
    await import('./addons-tab')
    const attachBodies: Record<string, unknown>[] = []
    let addonsReads = 0
    const manifestPath = '/w/.masc/packages/workspace-curator-0.1.7/lane.toml'
    const otherManifestPath = '/w/.masc/packages/alternate-curator/lane.toml'
    let delayedAttachment: Promise<Response> | null = null
    let delayedPreview: Promise<Response> | null = null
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
        if (delayedPreview) return delayedPreview
        const path = new URL(url, 'http://masc.test').searchParams.get('manifest_path')
        return jsonResponse({
          manifest_path: path,
          execution_revision: 'previewed-curator',
          package: { id: 'workspace-curator', revision: '0.1.7', title: path === otherManifestPath ? 'Alternate curator' : 'Workspace curator', binding_schema: { type: 'object', required: ['sources'] } },
          execution: {
            kind: 'container',
            image: path === otherManifestPath
              ? { state: 'unverified', detail: 'No such image' }
              : { state: 'available', digest: 'sha256:fixture' },
          },
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        addonsReads++
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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
    ;(await button('등록 없이 실행')).click()
    await flushUi(30)
    await write(await bindingInput(), '[]')
    ;(await button('등록 없이 실행')).click()
    await flushUi(30)
    expect(attachBodies).toEqual([])

    await write(await bindingInput(), '{"sources": [], "language": "ko"}')
    ;(await button('등록 없이 실행')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(1))
    // A completed Attach closes the preview; the next one opens a fresh preview.
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())

    ;(await button('미리보기')).click()
    ;(await button('등록 없이 실행')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(2))
    const expectedPackage = { id: 'workspace-curator', revision: '0.1.7' }
    expect(attachBodies).toEqual([
      { manifest_path: manifestPath, expected_execution_revision: 'previewed-curator', run_id: 'default', binding: { sources: [], language: 'ko' } },
      { manifest_path: manifestPath, expected_execution_revision: 'previewed-curator', run_id: 'default', binding: { sources: [] } },
    ])
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())

    let finishAttachment!: (response: Response) => void
    delayedAttachment = new Promise((resolve) => { finishAttachment = resolve })
    ;(await button('미리보기')).click()
    const launch = await button('등록 없이 실행')
    launch.click()
    launch.click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(3))
    expect(launch.disabled).toBe(true)
    expect((await bindingInput()).disabled).toBe(true)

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
    expect((await bindingInput()).disabled).toBe(false)
    await write(await bindingInput(), otherBinding)

    const readsBeforeAttachment = addonsReads
    delayedAttachment = null
    finishAttachment(jsonResponse({ instance_id: 'i-later' }))
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(readsBeforeAttachment))
    expect((await bindingInput()).value).toBe(otherBinding)
    expect(attachBodies).toHaveLength(3)

    // A new selection retires the old launch and registration targets immediately.
    let finishPreview!: (response: Response) => void
    delayedPreview = new Promise(resolve => { finishPreview = resolve })
    ;(await button('미리보기')).click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())
    expect(container.querySelector('[data-testid="addon-preview-create-declaration"]')).toBeNull()
    finishPreview(jsonResponse({
      manifest_path: otherManifestPath,
      execution_revision: 'another-path',
      package: { ...expectedPackage, title: 'Alternate curator', binding_schema: null },
      execution: { kind: 'container', image: { state: 'available', digest: 'sha256:fixture' } },
    }))
    await vi.waitFor(() => expect(container.textContent).toContain('선택한 패키지와 미리보기가 다릅니다'))
    expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull()
    expect(attachBodies).toHaveLength(3)

    delayedPreview = Promise.resolve(jsonResponse({
      manifest_path: manifestPath,
      execution_revision: 'updated-curator',
      package: { ...expectedPackage, revision: '0.1.8', title: 'Updated curator', binding_schema: null },
      execution: { kind: 'container', image: { state: 'available', digest: 'sha256:fixture' } },
    }))
    ;(await button('미리보기')).click()
    await vi.waitFor(() => expect(container.textContent).toContain('선택한 패키지와 미리보기가 다릅니다'))
    expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull()
    delayedPreview = null
    ;(await button('미리보기')).click()
    await bindingInput()
    ;(await button('패키지 탐색')).click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())
    // The worker may already have started when only the response goes missing.
    // The uncertain launch must not leave its old approval ready to fire again.
    const readsBeforeLoss = addonsReads
    let loseReply!: (error: Error) => void
    delayedAttachment = new Promise((_resolve, reject) => { loseReply = reject })
    ;(await button('미리보기')).click()
    const launchBeforeLoss = await button('등록 없이 실행')
    launchBeforeLoss.click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(4))
    loseReply(new TypeError('response lost after dispatch'))
    await vi.waitFor(() => expect(container.textContent).toContain('실행 결과를 확인하지 못했습니다'))
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(readsBeforeLoss))
    expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull()
    launchBeforeLoss.click()
    expect(attachBodies).toHaveLength(4)

    delayedAttachment = new Promise(resolve => { finishAttachment = resolve })
    ;(await button('미리보기')).click()
    ;(await button('등록 없이 실행')).click()
    await vi.waitFor(() => expect(attachBodies).toHaveLength(5))
    const history = container.querySelectorAll<HTMLButtonElement>('.la-views button')[2]!
    history.focus()
    await act(async () => { fireEvent.click(history) })
    finishAttachment(jsonResponse({ instance_id: 'i-finished' }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-attach-binding"]')).toBeNull())
    expect(history.getAttribute('aria-pressed')).toBe('true')
    expect(document.activeElement).toBe(history)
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
      // The server answers image state only to a catalog read that asks for it.
      if (url === '/api/v1/lane-addons/package-catalog?images=check') {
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
          execution_revision: 'image-preview',
          package: { id: path === pinnedPath ? 'output-statistics' : 'ready-curator', revision: '0.1.0',
            title: path === pinnedPath ? 'Output statistics' : 'Ready curator', binding_schema: null },
          execution: {
            kind: 'container',
            image: path === pinnedPath
              ? { state: 'unverified', detail: reason }
              : { state: 'available', digest: 'sha256:fixture' },
          },
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        addonsReads++
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: false, error: 'not attached' }, 503)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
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
    const attach = await button('등록 없이 실행')
    expect(attach.disabled).toBe(true)
    expect(container.querySelector('[data-testid="addon-attach-image-unverified"]')?.textContent).toContain(reason)
    attach.click()
    await flushUi(30)
    expect(attachPosts).toBe(0)
    // A package whose image the engine confirmed still offers Attach.
    ;(await button('미리보기', 0)).click()
    await vi.waitFor(() => expect(container.textContent).toContain('Ready curator (container)'))
    expect((await button('등록 없이 실행')).disabled).toBe(false)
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

  it('formats local release times and release countdowns', () => {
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
  })

  it('default-collapses Lanes routing/CRUD config behind .ap-disclosure and renders compact liveness badges on probe & lane rows', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const runtimes: RuntimeResolution[] = [
      {
        id: 'rt-refused', provider: 'openai', provider_id: 'openai', model: 'gpt-5', model_table_id: 'gpt-5',
        effective_max_context: 128_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: null, account_fact_noted_at: nowSec - 120,
        standing: standingOf('blocked_account', 'credential'), last_success: null,
      },
      {
        id: 'rt-limited', provider: 'anthropic', provider_id: 'anthropic', model: 'claude-4', model_table_id: 'claude-4',
        effective_max_context: 200_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: null, rate_limited: true, rate_limit_resets_at: nowSec + 180, account_fact_noted_at: null,
        standing: standingOf('deferred', 'rate', nowSec + 180), last_success: null,
      },
      {
        id: 'rt-paused', provider: 'gemini', provider_id: 'gemini', model: 'gemini-2.5', model_table_id: 'gemini-2.5',
        effective_max_context: 200_000, max_context_source: 'capability', max_output_tokens: null,
        is_local: false, is_default: false, quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 }, account_fact_noted_at: null,
        standing: standingOf('deferred', 'window', nowSec + 600), last_success: null,
      },
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: 'primary',
          default_runtime: null,
          runtimes,
          lanes: [{ id: 'primary', declared: true, runtime_ids: ['rt-refused', 'rt-limited', 'rt-paused'] }],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeProbeQuery')) {
        return jsonResponse({
          data: {
            runtimeProbe: {
              generatedAt: '2026-11-26T00:00:00Z',
              cacheTtlSec: 60,
              cacheAgeSec: 1,
              cacheHit: true,
              refreshState: 'FRESH',
              probe: {
                status: 'OK',
                probeOk: true,
                summary: { runtimes: 3, probed: 3, reachable: 3, failed: 0, skipped: 0, defaultRuntimeId: 'rt-refused' },
                providers: [
                  { runtimeId: 'rt-refused', transport: 'HTTP', status: 'REACHABLE', reachable: true, httpStatus: 200, latencyMs: 80, error: null, checkedAt: '2026-11-26T00:00:00Z' },
                  { runtimeId: 'rt-limited', transport: 'HTTP', status: 'REACHABLE', reachable: true, httpStatus: 200, latencyMs: 90, error: null, checkedAt: '2026-11-26T00:00:00Z' },
                  { runtimeId: 'rt-paused', transport: 'HTTP', status: 'REACHABLE', reachable: true, httpStatus: 200, latencyMs: 95, error: null, checkedAt: '2026-11-26T00:00:00Z' },
                ],
                errors: [],
                observations: [],
                limitations: [],
              },
            },
          },
        })
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeConfigRawQuery')) {
        return jsonResponse({
          data: {
            runtimeConfigRaw: {
              sourceRevision: 'a'.repeat(64),
              path: '/ws/runtime.toml',
              sourceText: '[runtime]\ndefault = "primary"\n[runtime.lanes.primary]\ncandidates = ["rt-refused", "rt-limited", "rt-paused"]\n',
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="probe-liveness-rt-refused"]')).not.toBeNull()
    }, { timeout: 3000 })

    // Routing & Lane CRUD config starts collapsed behind .ap-disclosure
    const configToggle = container.querySelector('[data-testid="lane-config-toggle"]') as HTMLButtonElement
    expect(configToggle.getAttribute('aria-expanded')).toBe('false')
    expect(configToggle.textContent).toContain('라우팅 · 레인 설정')
    expect(container.querySelector('[data-testid="lane-config-body"]')).toBeNull()

    // Probe rows show each runtime's held-back standing as the server gave it, and highlight its provider
    const badgeOf = (id: string) => standingShortLabel(runtimes.find((rt) => rt.id === id)!.standing)
    for (const id of ['rt-refused', 'rt-limited', 'rt-paused']) {
      expect(container.querySelector(`[data-testid="probe-liveness-${id}"]`)?.textContent).toBe(badgeOf(id))
    }
    expect(container.querySelector('[data-probe-runtime="rt-refused"]')?.getAttribute('data-provider-attention')).toBe('true')
    expect(container.querySelector('[data-probe-runtime="rt-limited"]')?.getAttribute('data-provider-attention')).toBe('true')

    // Expanding config reveals declared lane candidates with compact liveness badges too
    configToggle.click()
    await flushUi(15)
    expect(configToggle.getAttribute('aria-expanded')).toBe('true')
    const laneRow = container.querySelector('[data-lane-row="failover:primary"]')!
    for (const id of ['rt-refused', 'rt-limited', 'rt-paused']) {
      expect(laneRow.textContent).toContain(badgeOf(id))
    }
  })
  it('maps backend usage, unknown and deferred observations and the GraphQL result union', () => {
    const warming = mapDashboardToolsCatalog({
      __typename: 'DashboardToolsWarming',
      staleReason: 'warming',
    })
    expect(warming.ok).toBe(true)
    if (warming.ok) {
      expect(warming.value.isWarming).toBe(true)
      expect(warming.value.rows).toEqual([])
    }

    const decoded = mapDashboardToolsCatalog({
      __typename: 'DashboardToolsReady',
      tools: [
        {
          name: 'Execute', backendToolName: 'tool_execute', description: 'Run shell',
          domain: null, family: 'sandbox', boundary: 'SPAWNED_AGENT_MCP',
          usage: { callCount: 10, failureCount: 2, deferredCount: 2, durationObservedCount: 7, p95Ms: 420 },
        },
        {
          name: 'Read', backendToolName: 'reader', description: 'Read file',
          domain: 'fs', family: null, boundary: 'INTERNAL_CORE', usage: null,
        },
        {
          name: 'DeferredOnly', backendToolName: 'queued', description: '',
          domain: null, family: null, boundary: 'PUBLIC_MCP',
          usage: { callCount: 4, failureCount: 0, deferredCount: 4, durationObservedCount: 4, p95Ms: 50 },
        },
      ],
    })
    expect(decoded.ok).toBe(true)
    if (decoded.ok) {
      expect(decoded.value.isWarming).toBe(false)
      expect(decoded.value.rows).toHaveLength(3)
      expect(decoded.value.rows[0]).toMatchObject({
        name: 'Execute',
        backend: 'tool_execute',
        description: 'Run shell',
        duration_observed_count: 7,
        family: 'sandbox',
        calls: 10,
        failure_count: 2,
        deferred_count: 2,
        failure_rate: 25,
        p95_ms: 420,
      })
      expect(decoded.value.rows[1]).toMatchObject({
        name: 'Read',
        domain: 'fs',
        calls: null,
        failure_count: null,
        deferred_count: null,
        duration_observed_count: null,
        failure_rate: null,
        p95_ms: null,
      })
      expect(decoded.value.rows[2]).toMatchObject({
        name: 'DeferredOnly',
        description: null,
        calls: 4,
        deferred_count: 4,
        failure_rate: null,
        p95_ms: 50,
      })
    }

    const entry = {
      name: 'alias', backendToolName: 'real', description: '', domain: null, family: null,
      boundary: 'INTERNAL_CORE' as const,
    }
    const idle = { callCount: 0, failureCount: 0, deferredCount: 0, durationObservedCount: 0, p95Ms: null }
    const measured = { ...idle, callCount: 1, durationObservedCount: 1, p95Ms: 0 }
    const sample = mapDashboardToolsCatalog({
      __typename: 'DashboardToolsReady',
      tools: [
        { ...entry, usage: measured },
        { ...entry, name: 'real', usage: measured },
        { ...entry, name: 'idle', backendToolName: 'idle', usage: idle },
        { ...entry, name: 'untimed', backendToolName: 'untimed', usage: { ...idle, callCount: 1 } },
      ],
    })
    expect(sample.ok && sample.value.rows.map(r => [r.calls, r.p95_ms, r.failure_rate])).toEqual([
      [1, 0, 0], [1, 0, 0], [0, null, null], [1, null, 0],
    ])
    for (const invalid of [
      { failureCount: -1 }, { deferredCount: 1, failureCount: 1 }, { callCount: 0.5 },
      { durationObservedCount: 2 }, { durationObservedCount: 0 }, { p95Ms: null }, { p95Ms: -1 },
    ]) {
      const result = mapDashboardToolsCatalog({
        __typename: 'DashboardToolsReady', tools: [{ ...entry, usage: { ...measured, ...invalid } }],
      })
      expect(result.ok).toBe(false)
    }
    const unknownBranch = mapDashboardToolsCatalog({ __typename: '%other' })
    expect(unknownBranch.ok).toBe(false)
    if (!unknownBranch.ok) {
      expect(unknownBranch.error.kind).toBe('decode')
      expect(unknownBranch.error.code).toBe('invalid_dashboard_tools')
    }

    expect(formatIsoTime('2026-11-26T12:34:56Z')).toBe('11-26 12:34:56')
    expect(formatIsoTime(null)).toBe('미보고')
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
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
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
            standing: UNVERIFIED,
            last_success: null,
              cause: 'payment_refused',
              until_unix: Math.floor(Date.now() / 1000) + 3600,
              detail: 'payment required',
            },
          }],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url) || isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(runtimeAccountsForbiddenGqlBody('admin only'))
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({ asks: [] })
      }
      return jsonResponse({})
    }) as typeof fetch

    // 1. Efficiency tab skips /api/v1/dashboard/exact-lane-runs
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(container.querySelector('[data-testid="efficiency-exact-pass-kpi"]')?.textContent).toContain('관리자 전용')
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs') || isGraphqlOp(u, 'DashboardExactLaneRunsPageQuery'))).toBe(false)
    expect(container.textContent).toContain('운영자 계정 한도는 admin 만 봅니다')

    // 2. Lanes tab skips exact-lane-runs & runtime/config/raw, and shows admin-locked states (also tolerating empty {} probe payload)
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs') || isGraphqlOp(u, 'DashboardExactLaneRunsPageQuery'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw') || isGraphqlOp(u, 'RuntimeConfigRawQuery'))).toBe(false)
    const cfgToggle = container.querySelector<HTMLButtonElement>('[data-testid="lane-config-toggle"]')!
    cfgToggle.click()
    await flushUi(15)
    expect(container.querySelector('[data-testid="lane-config-admin-locked"]')).not.toBeNull()
    const exactTab = [...container.querySelectorAll<HTMLButtonElement>('button[role="tab"]')]
      .find((b) => b.textContent?.trim() === 'Exact Output')!
    exactTab.click()
    await flushUi(15)
    expect(container.querySelector('[data-testid="exact-runs-admin-locked"]')).not.toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs') || isGraphqlOp(u, 'DashboardExactLaneRunsPageQuery'))).toBe(false)

    // 3. Quotas tab skips runtime/config/raw and hides /settings deep-link buttons
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw') || isGraphqlOp(u, 'RuntimeConfigRawQuery'))).toBe(false)
    const settingsBtns = [...container.querySelectorAll('button')].filter((b) =>
      b.textContent?.includes('Open Config Key') || b.textContent?.includes('설정 열기'),
    )
    expect(settingsBtns).toHaveLength(0)
    // The operator accounts and their history are Admin reads: no tab sent either request.
    expect(seenUrls.some((u) => isRuntimeAccountsGqlUrl(u) || u.startsWith('/api/v1/runtime/accounts'))).toBe(false)
    expect(seenUrls.some((u) => isProviderUsageHistoryGqlUrl(u) || u.startsWith('/api/v1/dashboard/provider-usage-history'))).toBe(false)
    // A worker has the now tab alone: no tab bar, and a link to limits or
    // usage opens now.
    expect(container.querySelector('[aria-label="Quotas 탭"]')).toBeNull()
    for (const tab of ['limits', 'usage']) {
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi(10)
      expect(container.querySelector('[data-testid="quotas-view-now"]')).not.toBeNull()
      expect(container.querySelector(`[data-testid="quotas-view-${tab}"]`)).toBeNull()
    }

    // 4. Addons tab: Worker reads the empty rack without probing the browser service
    //    while Player sees addons-mode-notice with 0 fetches
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    await vi.waitFor(() => expect(container.textContent).toContain('선언된 Add-on이 없습니다.'))
    expect(container.querySelector('[data-testid="runtime-addons-tab"] [role="group"][aria-label="보기"]')).not.toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/browser-lane'))).toBe(false)

    seenUrls.length = 0
    authSession.value = makePlayerSession()
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.querySelector('[data-testid="addons-mode-notice"]')).not.toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/lane-addons') || isLaneAddonsRelayUrl(u) || u.includes('/api/v1/dashboard/browser-lane'))).toBe(false)
  })

  it('keeps a worker\'s Quotas off host setup routes and free of key and login controls, and reads nothing signed out', async () => {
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
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: null,
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'disabled' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(seenUrls.some(isRuntimeResolvedGqlUrl)).toBe(true))
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/resolved'))).toBe(false)
    await flushUi(30)

    // Worker never hits admin-only setup/inventory or runtime/config/raw
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory') || isGraphqlOp(u, 'SetupInventoryReadQuery'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw') || isGraphqlOp(u, 'RuntimeConfigRawQuery'))).toBe(false)

    // A worker's own provider login lives in Account → 제공자 계정 (provider-accounts-tab.test.ts):
    // Quotas holds no key form, no login trigger and no inventory.
    expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).toBeNull()
    expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).toBeNull()
    expect(container.querySelector('[data-testid="setup-login-panel"]')).toBeNull()
    expect(container.querySelector('form')).toBeNull()
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.includes('+ API 키 등록'))).toBe(false)
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.trim() === 'Re-auth')).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/accounts/login'))).toBe(false)

    // Signed-out / probing mount NEVER hits /api/v1/setup/inventory, /api/v1/runtime/config/raw, or /api/v1/setup/accounts/login
    authSession.value = makeSignedOutSession({ google: true, github: false })
    bumpSessionEpoch()
    const signedOutSeen: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      signedOutSeen.push(String(input))
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(30)
    expect(signedOutSeen).toEqual([])
  })

  it('surfaces explicit decode errors for malformed non-array Runtime wire payloads instead of empty defaults', async () => {
    let malformedRack = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({ asks: 'not-an-array' })
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(malformedRack
          ? { data: { laneAddons: { __typename: 'LaneAddonsSnapshot', configuration: null, instances: [{ rawJson: '"oops"' }], rows: [], coverage: [] } } }
          : laneAddonsRelayData(browserRack()))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: true, data: { clients: {}, inventoryComplete: true, inventoryIssues: [] } })
      }
      if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) {
        return jsonResponse({ data: { modelsMetrics: { windowMinutes: 1440, bucketMinutes: 60, totalEntries: 0, totalErrorEntries: 0, models: 'broken' } } })
      }
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery') || isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) {
        return jsonResponse({ data: { keeperCosts: { generatedAt: 1_700_003_600, windowMinutes: 1440, keepers: {} } } })
      }
      if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) {
        return jsonResponse({ data: { keeperEfficiency: { month: '2026-11', generatedAt: 0, daysCovered: 0, fleet: null, keepers: 'bad' } } })
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeProbeQuery')) {
        return jsonResponse({
          data: {
            runtimeProbe: {
              generatedAt: '2026-11-26T00:00:00Z',
              cacheTtlSec: 60,
              cacheAgeSec: 0,
              cacheHit: true,
              refreshState: 'FRESH',
              probe: {
                status: 'OK',
                probeOk: true,
                summary: { runtimes: 0, probed: 0, reachable: 0, failed: 0, skipped: 0, defaultRuntimeId: null },
                providers: 'not-an-array',
                errors: [],
                observations: [],
                limitations: [],
              },
            },
          },
        })
      }
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'disabled' }))
      }
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) {
        return jsonResponse({ data: { setupInventory: { defaultRuntimeId: null, integrations: 'oops', accountEmails: [] } } })
      }
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
        return jsonResponse({ data: { toolSeries: { generatedAt: 1_700_003_600, windowSince: 1_699_920_000, total: null, buckets: {}, topByTime: [] } } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Add-on 조회 실패')
      expect(container.textContent).toContain('instances')
      expect(container.querySelector('[data-testid="browser-lane-section"]')).toBeNull()
    })
    malformedRack = false
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="browser-lane-section"] [role="alert"]')).toBeTruthy()
      expect(container.textContent).toContain('clients')
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('모델 지표 조회 실패')
      expect(container.textContent).toContain('Keeper 비용 조회 실패')
      expect(container.textContent).toContain('도구 시계열 조회 실패')
    })
    expect(container.textContent).toContain('Keeper 비용을 읽지 못했습니다.')
    expect(container.textContent).not.toContain('기록된 Keeper 비용 데이터가 없습니다.')

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('런타임 프로브 조회 실패')
      expect(container.textContent).toContain('providers')
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="runtime-quotas-tab"]')).not.toBeNull()
    })
    // The inventory and its decode alert are Settings → Providers & Models now
    // (host-providers-panel.test.ts); Quotas renders no inventory section.
    expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).toBeNull()
    expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).toBeNull()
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
        if (isGraphqlOp(url, 'DashboardExactLaneRunsPageQuery')) {
          exactRunCalls.push(url)
          return jsonResponse({
            data: {
              laneRunsPage: {
                generatedAt: '2026-11-24T00:00:00Z',
                count: 0,
                total: 0,
                hasMore: false,
                nextCursor: null,
                runs: [],
              },
            },
          })
        }
        if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'disabled' }))
        }
        if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) {
          return emptyModelsMetricsGql(url)
        }
        if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
          return jsonResponse(toolSeriesGqlBody(url))
        }
        if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) {
          return emptyQuotasKeeperCostsGql()
        }
        if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) {
          return emptyKeeperEfficiencyGql()
        }
        return jsonResponse({})
      }) as typeof fetch

      await act(async () => {
        render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

  it('rejects malformed null elements in /api/v1/lane-addons instances and browser clients with explicit alert', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let malformedRack = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) {
        return jsonResponse({ data: { setupInventory: { defaultRuntimeId: null, integrations: [null], accountEmails: [] } } })
      }
      if (isGraphqlOp(url, 'RuntimeConfigRawQuery')) {
        return jsonResponse({ data: { runtimeConfigRaw: { path: '/ws/runtime.toml', sourceRevision: 'rev-1', sourceText: '' } } })
      }
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: null,
          default_runtime: null,
          runtimes: [],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) return jsonResponse(runtimeAccountsGqlBody([]))
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'disabled' }))
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(malformedRack
          ? { data: { laneAddons: { __typename: 'LaneAddonsSnapshot', configuration: null, instances: [{ rawJson: 'null' }], rows: [], coverage: [] } } }
          : laneAddonsRelayData(browserRack()))
      }
      if (url === '/api/v1/lane-addons/asks') {
        return jsonResponse({ asks: [] })
      }
      if (url === '/api/v1/dashboard/browser-lane/clients') {
        return jsonResponse({ ok: true, data: { clients: [null], inventoryIssues: [] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    // Setup inventory integrations: [null] is host-providers-panel.test.ts now (Settings → Providers & Models).
    // Lane-addons instances: [null] and browser clients: [null] surface decode errors without crashing
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('instances[0]')
      expect(container.querySelector('[data-testid="browser-lane-section"]')).toBeNull()
    })
    malformedRack = false
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('clients[0]')
    })
  })

  it('enforces unified RBAC boundaries across Lanes/Quotas/Tools/Addons/Efficiency for Admin vs Worker', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: 'primary',
          default_runtime: null,
          runtimes: [],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isGraphqlOp(url, 'DashboardExactLaneRunsPageQuery')) {
        return jsonResponse({
          data: {
            laneRunsPage: {
              generatedAt: '2026-11-24T00:00:00Z',
              count: 0,
              total: 0,
              hasMore: false,
              nextCursor: null,
              runs: [],
            },
          },
        })
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeProbeQuery')) {
        return emptyRuntimeProbeGql()
      }
      if (isGraphqlOp(url, 'LanesTabRuntimeConfigRawQuery') || isGraphqlOp(url, 'HostProvidersPanelRuntimeConfigRawQuery')) {
        return jsonResponse({
          data: {
            runtimeConfigRaw: {
              path: '/ws/runtime.toml',
              sourceRevision: 'rev-admin-1',
              sourceText: '[runtime]\n',
            },
          },
        })
      }
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) {
        return jsonResponse({
          data: {
            setupInventory: {
              defaultRuntimeId: null,
              integrations: [{
                integrationId: 'openai',
                displayName: 'OpenAI',
                protocol: 'openai',
                origin: 'AGENT_CORE_CATALOG',
                setupSupport: 'NEW_CONNECTION',
                enabled: true,
                credentialKind: 'FILE',
                hostLogin: 'UNAVAILABLE',
                configuredRuntimeIds: [],
                apiKeyWritable: false,
                httpCatalogModelsAvailable: true,
              }],
              accountEmails: [],
            },
          },
        })
      }
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) {
        return emptyQuotasKeeperCostsGql()
      }
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) {
        return emptyRuntimeMetricsGql()
      }
      if (url.startsWith('/graphql') && url.includes('ProviderAccountsReadQuery')) {
        return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      }
      if (url.startsWith('/graphql') && url.includes('IntegrationsReadQuery')) {
        return jsonResponse({ data: { personIntegrations: [] } })
      }
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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
      if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) return emptyModelsMetricsGql(url)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) return emptyKeeperEfficiencyGql()
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'disabled' }))
      }
      if (isGraphqlOp(url, 'ToolsTabSkillsQuery')) {
        return jsonResponse({
          data: {
            skills: {
              __typename: 'SkillCatalogReady',
              snapshotRevision: 'rev-1',
              surfaces: [{
                __typename: 'SkillInstructionSurface',
                reference: {
                  identity: { sourceId: 'local', packageId: 'core', name: 'audit' },
                  contentRevision: 'c1',
                },
                bodyBytes: 42,
              }],
              rejections: [],
            },
          },
        })
      }
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([{
            connector_id: 'discord-main',
            display_name: 'Discord',
            channel: 'discord',
            connected: true,
            status: 'connected',
            error: '',
            binding_store_read_ok: true,
            enabled: true,
            configured_bindings: [{ channel_id: 'ch-1', keeper_name: 'sangsu' }],
          }]),
        )
      }
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools')) {
        return jsonResponse({
          providers: [{ provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['pr'] }],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        return jsonResponse({
          asks: [{
            declaration_id: 'decl-1', ask_id: 'ask-1', title: 'Operator Quiz', asked_at: 1_700_000_000, context: null,
            questions: [{ question_id: 'q1', header: 'Approve', prompt: 'Approve?', mode: 'single', free_text: { allowed: true }, choices: [] }],
            resolution: { state: 'open' },
          }],
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonResponse(laneAddonsRelayData({
          configuration: null,
          instances: [{ instance_id: 'inst-1', addon_id: 'browser', status: 'running' } as never],
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({ ok: true, data: { clients: [], inventoryComplete: true, inventoryIssues: [] } })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    // Admin sees the runtime probe, raw configuration and quota history.
    authSession.value = makeSignedInSession({
      accountId: 'admin-rt',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-rt',
    })
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => isGraphqlOp(u, 'LanesTabRuntimeProbeQuery'))).toBe(true)
      expect(seenUrls.some((u) => isGraphqlOp(u, 'LanesTabRuntimeConfigRawQuery'))).toBe(true)
    })
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => isProviderUsageHistoryGqlUrl(u))).toBe(true)
      expect(seenUrls.some((u) => isGraphqlOp(u, 'SetupInventoryReadQuery'))).toBe(true)
    })
    expect(container.querySelector('[data-testid="provider-usage-mode-notice"]')).toBeNull()
    expect(seenUrls.some((u) => isGraphqlOp(u, 'LanesTabRuntimeProbeQuery'))).toBe(true)
    expect(seenUrls.some((u) => isGraphqlOp(u, 'LanesTabRuntimeConfigRawQuery'))).toBe(true)
    // Quotas manages no credentials: no personal accounts read, no inventory controls.
    expect(seenUrls.some((u) => u.includes('ProviderAccountsReadQuery'))).toBe(false)
    expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).toBeNull()
    expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).toBeNull()

    // The Admin's own accounts are in Account → 제공자 계정, the host's in Settings → Providers & Models.
    render(null, { container })
    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('ProviderAccountsReadQuery'))).toBe(true)
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).not.toBeNull()
    })
    render(null, { container })
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-api-key-connect-openai"]')).not.toBeNull()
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
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some(isRuntimeResolvedGqlUrl)).toBe(true)
      expect(container.querySelector('[data-testid="runtime-quotas-tab"]')).not.toBeNull()
    })
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/resolved'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory') || isGraphqlOp(u, 'SetupInventoryReadQuery'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw') || isGraphqlOp(u, 'RuntimeConfigRawQuery'))).toBe(false)
    expect(container.querySelector('[data-testid="provider-inventory-toggle"]')).toBeNull()

    // The Worker's own accounts open on Account; the host panel sends no CanAdmin read for a Worker.
    render(null, { container })
    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('ProviderAccountsReadQuery'))).toBe(true)
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).not.toBeNull()
    })
    render(null, { container })
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory') || isGraphqlOp(u, 'SetupInventoryReadQuery'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw') || isGraphqlOp(u, 'RuntimeConfigRawQuery'))).toBe(false)

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      expect(seenUrls.some(isGateConnectorsRead)).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/gate/connectors'))).toBe(false)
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
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="addon-ask-admin-locked"]')).not.toBeNull()
    })
    const addonBtns = [...container.querySelectorAll('button')].map((b) => b.textContent?.trim() ?? '')
    expect(addonBtns.some((t) => t.includes('질문 응답 제출') || t === '연결' || t === '해제' || t.includes('등록 없이 실행') || t.includes('등록 해제') || t.includes('지금 종료'))).toBe(false)

    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/graphql') && u.includes('EfficiencyTabCacheStatsQuery'))).toBe(true)
      expect(seenUrls.some((u) => isGraphqlOp(u, 'EfficiencyTabKeeperEfficiencyQuery'))).toBe(true)
    })
    expect(seenUrls.some((u) => u.includes('/api/v1/dashboard/exact-lane-runs') || isGraphqlOp(u, 'DashboardExactLaneRunsPageQuery'))).toBe(false)

    // 3. Admin on Addons can submit Ask-Answer
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="addon-ask-admin-locked"]')).toBeNull()
      const adminSubmitBtns = [...container.querySelectorAll('button')].filter((b) =>
        b.textContent?.includes('질문 응답 제출'),
      )
      expect(adminSubmitBtns.length).toBeGreaterThan(0)
    })
  })

  it('surfaces explicit failures in Tools/Quotas, hides remove on login accounts, and rejects deferred browser tab reads', async () => {
    // 1. Quotas says its read failed; Account → 제공자 계정 hides 제거 on kind=login and keeps 제거 on kind=key
    authSession.value = makeSignedInSession({
      accountId: 'acc-r5',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'admin',
      csrfToken: 'csrf-r5',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse({ error: 'runtime backend offline' }, 500)
      }
      if (url.startsWith('/graphql') && url.includes('ProviderAccountsReadQuery')) {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [
                { providerAccountId: 'pa-login', integrationId: 'openai', kind: 'LOGIN', blocked: null },
                { providerAccountId: 'pa-key', integrationId: 'anthropic', kind: 'KEY_READABLE', blocked: null },
              ],
              runtimes: [],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('할당량 요약 조회 실패')
    })
    // Nothing was kept: the head marks the read with a cross and leaves the
    // alert to the section, so the failure is announced once.
    const quotasHead = container.querySelector('[data-testid="quotas-freshness"]')
    expect(quotasHead?.textContent).toContain('읽기 실패 ✕ · runtime backend offline')
    expect(quotasHead?.getAttribute('role')).toBeNull()
    render(null, { container })
    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(2)
    })
    const removeBtns = [...container.querySelectorAll<HTMLButtonElement>('button')].filter((b) => b.textContent?.trim() === '제거')
    expect(removeBtns).toHaveLength(1)

    // 2. ToolsTab renders explicit error alert when Query.dashboardTools fails (500)
    render(null, { container })
    resourceCache.clearAll()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) {
        return jsonResponse({ error: 'catalog unavailable' }, 500)
      }
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(browserRack()))
      if (url.includes('/api/v1/dashboard/browser-lane/clients')) {
        return jsonResponse({
          ok: true,
          data: {
            clients: [blue],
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

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('도구 카탈로그 조회 실패')
    })

    // 3. AddonsTab rejects HTTP 202 { ok: false, status: 'deferred' } on browser-lane/read instead of claiming 0 open tabs
    render(null, { container })
    resourceCache.clearAll()
    const onInspect = vi.fn()
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" onNavigate=${vi.fn()} onInspect=${onInspect} />`, { container })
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


  it('draws in an account drawer the standing the server gave the account and each of its runtimes', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml',
          default_route: 'default',
          default_runtime: null,
          runtimes: [
            runtimeRow('quota.one', 'quota_plan', {
              quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 },
              standing: standingOf('deferred', 'window', nowSec + 600),
            }),
            // A second runtime of the same provider carries the same rest.
            runtimeRow('quota.two', 'quota_plan', {
              quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: nowSec + 600 },
              standing: standingOf('deferred', 'window', nowSec + 600),
            }),
            runtimeRow('payment.one', 'payment_plan', {
              quota_rest: { cause: 'payment_refused', reset_stated: false, until: nowSec + 3600 },
              standing: standingOf('blocked_account', 'payment', nowSec + 3600, 'masc'),
            }),
            runtimeRow('spent.one', 'spent_plan', { standing: standingOf('deferred', 'window', nowSec + 86_400) }),
            // The same provider has a separate account whose rest already ended and that answered since.
            runtimeRow('over.one', 'quota_plan', {
              quota_rest: { cause: 'usage_read', reset_stated: true, until: nowSec - 5 },
              standing: standingOf('verified'),
              last_success: { started_at: nowSec - 4, at: nowSec - 3 },
            }),
          ],
          lanes: [],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        // Each account lists the runtimes that use it: two accounts of one provider stay apart.
        return jsonResponse(runtimeAccountsGqlBody([
          account({
            scope: 'account:1', scope_id: 'scope-quota', runtime_ids: ['quota.one', 'quota.two'],
            providers: [{ id: 'quota_plan', display_name: 'Quota Plan' }],
            standing: standingOf('deferred', 'window', nowSec + 600),
            state: 'not_reported_since_start', windows: [],
          }),
          account({
            scope: 'account:2', runtime_ids: ['payment.one'],
            providers: [{ id: 'payment_plan', display_name: 'Payment Plan' }],
            standing: standingOf('blocked_account', 'payment', nowSec + 3600, 'masc'),
            state: 'not_reported_since_start', windows: [],
          }),
          account({
            scope: 'account:4', scope_id: 'scope-over', runtime_ids: ['over.one'],
            providers: [{ id: 'quota_plan', display_name: 'Over Plan' }],
            standing: standingOf('verified'),
            state: 'not_reported_since_start', windows: [],
          }),
          account({
            scope: 'account:3',
            runtime_ids: ['spent.one'],
            providers: [{ id: 'spent_plan', display_name: 'Spent Plan' }],
            standing: standingOf('deferred', 'window', nowSec + 86_400),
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
      if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'no history' }))
      }
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    const showTab = (tab: 'now' | 'limits') => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    showTab('limits')

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-account-scope-over"]')).not.toBeNull()
    })
    const drawerOf = (scopeId: string) => {
      ;(container.querySelector(`[data-testid="qo-account-${scopeId}"]`) as HTMLButtonElement).click()
      const drawer = document.createElement('div')
      render(onInspect.mock.calls.at(-1)![0].render(), { container: drawer })
      const text = (testId: string) => drawer.querySelector(`[data-testid="${testId}"]`)?.textContent?.replace(/\s+/g, ' ').trim() ?? null
      const runtimes = drawer.querySelector('[data-testid="quota-detail-runtimes"]')?.textContent ?? ''
      return { standing: text('quota-detail-standing'), runtimes }
    }
    // The account line is the server's standing: its state and its cause.
    const quota = drawerOf('scope-quota')
    expect(quota.standing).toContain(standingStateLabel('deferred'))
    expect(quota.standing).toContain(standingCauseLabel('window', 'deferred'))
    // Each runtime the account lists has its own line; the other account of the same provider has none here.
    expect(quota.runtimes).toContain('quota.one')
    expect(quota.runtimes).toContain('quota.two')
    expect(quota.runtimes).not.toContain('over.one')
    expect(drawerOf('scope-payment_plan').standing).toContain(standingCauseLabel('payment', 'blocked_account'))
    // An account the server no longer holds back carries no hold, though a rest is still on its runtime.
    const over = drawerOf('scope-over')
    expect(over.standing).not.toBeNull()
    for (const held of ['blocked_account', 'deferred', 'blocked'] as const) {
      expect(over.standing).not.toContain(standingStateLabel(held))
    }
  })

  // The server refuses both Admin reads with 403; the whoami the transport
  // sends on a 403 answers with `whoamiRole` for the same account.
  const refusedAccountsFetch = (whoamiRole: 'admin' | 'worker', seen: string[]) => vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    seen.push(url)
    if (url.startsWith('/api/v1/auth/whoami')) {
      return jsonResponse({ principal: { kind: 'human', id: 'acct-admin-1' }, role: whoamiRole })
    }
    if (isRuntimeResolvedGqlUrl(url)) {
      return jsonResponse(runtimeResolvedGqlBody({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [] }))
    }
    if (isRuntimeAccountsGqlUrl(url)) {
      return jsonResponse(runtimeAccountsForbiddenGqlBody(ACCOUNTS_REFUSAL))
    }
    if (isProviderUsageHistoryGqlUrl(url)) {
      return jsonResponse(runtimeAccountsForbiddenGqlBody(ACCOUNTS_REFUSAL))
    }
    if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
    if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
    if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
    return jsonResponse({})
  }) as typeof fetch

  it.each(['quotas', 'efficiency'] as const)(
    'shows a 403 to an Admin session on %s as a failed read with its error while the role re-check keeps Admin',
    async (subroute) => {
      const seen: string[] = []
      globalThis.fetch = refusedAccountsFetch('admin', seen)
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${subroute} entityTab=${subroute === 'quotas' ? 'limits' : undefined} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
    'shows no refusal on %s when the role re-check after a 403 finds the session lost Admin',
    async (subroute) => {
      const seen: string[] = []
      globalThis.fetch = refusedAccountsFetch('worker', seen)
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${subroute} entityTab=${subroute === 'quotas' ? 'limits' : undefined} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
        if (subroute === 'quotas') {
          // A member has the now tab alone, so the limits tab gives way to now.
          expect(container.querySelector('[data-testid="quotas-view-now"]')).not.toBeNull()
        } else {
          expect(container.textContent).toContain(OPERATOR_ACCOUNTS_ADMIN_ONLY)
        }
      })
      expect(seen.some((u) => isRuntimeAccountsGqlUrl(u) || isProviderUsageHistoryGqlUrl(u)))
        .toBe(true)
      expect(container.textContent).not.toContain(ACCOUNTS_REFUSAL)
      if (subroute === 'quotas') {
        expect(container.querySelector('[data-testid="quotas-view-limits"]')).toBeNull()
        expect(container.querySelector('[aria-label="Quotas 탭"]')).toBeNull()
      }
    },
  )

  const hiveStatusFetch = (hiveReads: string[]) => vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (isRuntimeResolvedGqlUrl(url)) {
      return jsonResponse(runtimeResolvedGqlBody({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [] }))
    }
    if (isGraphqlOp(url, 'GraphqlHiveStatusReadQuery')) {
      hiveReads.push(url)
      return jsonResponse({ data: { graphqlHiveStatus: {
        settings: 'CONFIGURED',
        target: 'hive-target-1',
        settingsProblems: [],
        publish: { __typename: 'GraphqlHivePublishRetrying', at: 1_700_000_000, retryReason: 'RATE_LIMITED', httpStatus: 429, nextInSeconds: 30, detail: 'HTTP 429' },
        deployment: null,
        usage: { __typename: 'GraphqlHiveUsageOff', offReason: 'NOT_STARTED' },
      } } })
    }
    if (isRuntimeAccountsGqlUrl(url)) return jsonResponse(runtimeAccountsGqlBody([]))
    if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
    if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
    if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
    if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
    return jsonResponse({})
  }) as typeof fetch

  it('shows the GraphQL Hive publish on Limits to an Admin with its reason in words', async () => {
    globalThis.fetch = hiveStatusFetch([])
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab="limits" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="graphql-hive-publish"]')?.textContent?.trim())
        .toBe('다시 시도 대기 · 요청이 너무 많음')
    })
    const card = container.querySelector('[data-testid="graphql-hive-status"]')?.textContent ?? ''
    expect(card).toContain('hive-target-1')
    expect(card).toContain('429')
    expect(card).toContain('30초 뒤')
    expect(container.querySelector('[data-testid="graphql-hive-usage"]')?.textContent?.trim())
      .toBe('꺼짐 · 아직 시작 전')
  })

  it('sends no GraphQL Hive read for a member, whose Quotas has the now tab alone', async () => {
    const hiveReads: string[] = []
    globalThis.fetch = hiveStatusFetch(hiveReads)
    authSession.value = makeSignedInSession({ role: 'worker' })
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab="limits" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quotas-view-now"]')).not.toBeNull()
    })
    await flushUi(25)
    expect(hiveReads).toEqual([])
    expect(container.querySelector('[data-testid="graphql-hive-status"]')).toBeNull()
  })

  it('flags a failed refresh of retained gateway spend only while Limits shows it', async () => {
    let reportsGo = true
    let spendDown = false
    let spendReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml', default_route: 'default', default_runtime: null,
          runtimes: [runtimeRow('acme.coder', 'acme')], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        return jsonResponse(runtimeAccountsGqlBody([account({
          scope: 'account:1',
          runtime_ids: ['acme.coder'],
          providers: [{ id: 'acme', display_name: 'Acme Coding' }],
          state: 'reported',
          windows: [{
            limit_id: null, window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 20 },
            resets_at: 1_700_086_400, observed_at: 1_700_000_000,
            source: reportsGo ? 'opencode_go.usage' : 'muse.usage', role: 'gates_model_calls',
          }],
        })]))
      }
      if (isGraphqlOp(url, 'QuotasTabKeeperGatewaySpendQuery')) {
        spendReads++
        if (spendDown) return jsonResponse({ error: 'gateway ledger restarting' }, 503)
        return jsonResponse({ data: { keeperGatewaySpend: {
          firstDay: '2026-12-09', lastDay: '2026-12-15', daysWithRows: 2,
          rows: [{ keeperName: 'studio-one', billingSource: 'go-plus', requests: 3, requestsWithAllowance: 2, allowanceUsd: 0.25 }],
        } } })
      }
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      return jsonResponse({})
    }) as typeof fetch

    const showTab = (tab: 'now' | 'limits') => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const head = () => container.querySelector('[data-testid="quotas-freshness"]')
    const table = () => container.querySelector('[data-testid="qo-gateway-spend"]')
    const refresh = async () => {
      await act(() => container.querySelector<HTMLButtonElement>('.refresh-btn[data-label="새로고침"]')!.click())
    }
    showTab('limits')
    await vi.waitFor(() => {
      expect(table()?.textContent).toContain('studio-one')
      expect(head()?.textContent).toContain('읽은 시각')
    })
    expect(spendReads).toBe(1)
    spendDown = true
    await refresh()
    await vi.waitFor(() => {
      expect(spendReads).toBe(2)
      expect(head()?.textContent).toContain('gateway ledger restarting')
    })
    expect(head()?.getAttribute('role')).toBe('alert')
    expect(table()?.textContent).toContain('studio-one')
    showTab('now')
    expect(head()?.textContent).not.toContain('gateway ledger restarting')
    showTab('limits')
    reportsGo = false
    await refresh()
    await vi.waitFor(() => expect(table()).toBeNull())
    expect(head()?.textContent).not.toContain('gateway ledger restarting')
    expect(spendReads).toBe(2)
  })

  it('keeps the last accounts read on Quotas through a passing error and says in each tab head that the refresh failed', async () => {
    let accountsDown = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml', default_route: 'default', default_runtime: null,
          runtimes: [runtimeRow('acme.coder', 'acme')], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        if (accountsDown) return jsonResponse({ error: 'accounts store restarting' }, 503)
        return jsonResponse(runtimeAccountsGqlBody([account({
          scope: 'account:1',
          runtime_ids: ['acme.coder'],
          providers: [{ id: 'acme', display_name: 'Acme Coding' }],
          state: 'not_reported_since_start',
          windows: [],
        })]))
      }
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      return jsonResponse({})
    }) as typeof fetch

    const showTab = (tab: 'now' | 'limits') => render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    showTab('limits')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-account-scope-acme"]')).not.toBeNull()
    })
    const head = () => container.querySelector('[data-testid="quotas-freshness"]')
    expect(head()?.textContent).toContain('읽은 시각')
    expect(head()?.getAttribute('role')).toBeNull()

    accountsDown = true
    const retained = await loadRuntimeAccounts('manual')
    expect(retained).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 503 } })
    await vi.waitFor(() => {
      expect(head()?.textContent).toContain('읽기 실패 · 마지막 성공')
    })
    expect(head()?.textContent).toContain('accounts store restarting')
    expect(head()?.getAttribute('role')).toBe('alert')
    expect(container.querySelector('[data-testid="qo-account-scope-acme"]')).not.toBeNull()

    // The now tab draws its pool line from the same accounts, so its head says so too.
    showTab('now')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quotas-view-now"]')).not.toBeNull()
    })
    expect(head()?.textContent).toContain('accounts store restarting')
  })

  it('keeps the runtime document on Quotas through a passing refresh error that Lanes still sees as failed', async () => {
    let resolvedDown = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        if (resolvedDown) return jsonResponse({ error: 'runtime document busy' }, 503)
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml', default_route: 'default', default_runtime: null,
          runtimes: [runtimeRow('acme.coder', 'acme')], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        return jsonResponse(runtimeAccountsGqlBody([account({
          scope: 'account:1', runtime_ids: ['acme.coder'], providers: [{ id: 'acme', display_name: 'Acme' }],
          state: 'not_reported_since_start', windows: [],
        })]))
      }
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      // The now tab's open Exact lane runs (D13): none.
      if (isGraphqlOp(url, 'DashboardExactLaneRunsPageQuery')) {
        return jsonResponse({
          data: {
            laneRunsPage: {
              generatedAt: '2026-12-10T00:00:00Z',
              count: 0,
              total: 0,
              hasMore: false,
              nextCursor: null,
              runs: [],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    // The account row lists the runtime the runtime document holds.
    const acmeRow = () => container.querySelector('[data-testid="qo-now-account-scope-acme"]')?.textContent ?? ''
    await vi.waitFor(() => {
      expect(acmeRow()).toContain('acme.coder')
    })

    resolvedDown = true
    const refresh = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('새로고침'))!
    fireEvent.click(refresh)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="quotas-freshness"]')?.textContent).toContain('runtime document busy')
    })
    expect(container.querySelector('[data-testid="quotas-freshness"]')?.textContent).toContain('읽기 실패 · 마지막 성공')
    // The last document still draws, and no failed-read alert replaces it.
    expect(acmeRow()).toContain('acme.coder')
    expect(container.textContent).not.toContain('할당량 요약 조회 실패')
    // The entry itself still says failed for every other reader.
    expect(resourceCache.observe('runtime:resolved').value.kind).toBe('failed')
  })

  it('says in the accounts section of the now tab that the accounts read failed, and why', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          config_path: 'runtime.toml', default_route: 'default', default_runtime: null,
          runtimes: [runtimeRow('acme.coder', 'acme')], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        return jsonResponse({ errors: [{ message: 'accounts body did not parse' }] }, 400)
      }
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-now-accounts"] [role="alert"]')?.textContent).toContain('accounts body did not parse')
    })
  })

  it('keeps the last Keeper costs on Efficiency through a retryable refresh failure and says the refresh failed', async () => {
    let costsDown = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) {
        if (costsDown) return jsonResponse({ error: 'costs computation timed out' }, 504)
        return jsonResponse({
          data: {
            keeperCosts: {
              generatedAt: 1_700_003_600,
              windowMinutes: 1440,
              keepers: [{
                keeperName: 'cost-keeper-a',
                totalCostUsd: 2.5,
                costSamples: { reported: 3, unreported: 0 },
                totalInputTokens: 3000,
                totalOutputTokens: 600,
                totalTokens: 3600,
                tokensSamples: { reported: 3 },
                p50LatencyMs: 400,
                p95LatencyMs: 900,
                sampleCount: 3,
              }],
            },
          },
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
      if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) return emptyModelsMetricsGql(url)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) return emptyKeeperEfficiencyGql()
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      // Ten and a quarter minutes: the rounded minute the tab shows does not
      // hang on how many milliseconds the reads below take.
      const restEndUnix = Date.now() / 1000 + 615
      let resolvedReads = 0
      const resting = () => Date.now() / 1000 < restEndUnix
      // The answers follow the clock as the server's do: the rest and the
      // deferral it sets are in them until its end.
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isRuntimeAccountsGqlUrl(url)) {
          return jsonResponse(runtimeAccountsGqlBody([account({
            scope: 'account:1', runtime_ids: ['acme.coder'], providers: [{ id: 'acme_coding', display_name: 'Acme Coding' }],
            standing: resting() ? standingOf('deferred', 'window', restEndUnix) : UNVERIFIED,
            state: 'not_reported_since_start', windows: [],
          })]))
        }
        if (isRuntimeResolvedGqlUrl(url)) {
          resolvedReads += 1
          return jsonResponse(runtimeResolvedGqlBody({
            config_path: 'runtime.toml',
            default_route: 'default',
            default_runtime: null,
            runtimes: [{
              id: 'acme.coder',
              provider: 'acme_coding',
              provider_id: 'acme_coding',
              model: 'acme-coder-2',
              model_table_id: 'acme-coder-2',
              effective_max_context: 200_000,
              max_context_source: 'capability',
              max_output_tokens: 16_384,
              is_local: false,
              is_default: false,
              quota_rest: resting() ? { cause: 'provider_quota_refused', reset_stated: true, until: restEndUnix } : null,
              standing: resting() ? standingOf('deferred', 'window', restEndUnix) : UNVERIFIED,
              last_success: null,
            }],
            lanes: [{ id: 'default', declared: true, runtime_ids: ['acme.coder'] }],
            exact_lanes: { state: 'read', lanes: [] }, assignments: [],
          }))
        }
        if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'no history' }))
        }
        if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
        if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
        if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
        return jsonResponse({})
      }) as typeof fetch

      render(
        html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      const deferredHead = () => container.querySelector('[data-testid="qo-now-deferred"] summary')?.textContent ?? ''
      // An answer's body is read outside the faked clock: wait for it in real time.
      await vi.waitFor(() => {
        expect(deferredHead()).toContain(formatQuotaInstant(restEndUnix, Date.now() / 1000))
      }, { timeout: 5000 })
      expect(resolvedReads).toBe(1)

      // Five minutes on, nothing pressed: the countdown has moved and nothing was read.
      await vi.advanceTimersByTimeAsync(5 * 60_000)
      expect(deferredHead()).toContain(formatQuotaInstant(restEndUnix, Date.now() / 1000))
      expect(resolvedReads).toBe(1)

      // A second after the end the tab reads, and the account is no longer deferred.
      await vi.advanceTimersByTimeAsync(5 * 60_000 + 17_000)
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="qo-now-deferred"]')).toBeNull()
      }, { timeout: 5000 })
      expect(resolvedReads).toBe(2)
      expect(container.querySelector('[data-testid="qo-now-unverified"] [data-testid="qo-now-account-scope-acme_coding"]')).not.toBeNull()

      // Nothing rests: the tab sets no further timer and reads no more.
      await vi.advanceTimersByTimeAsync(10 * 60_000)
      expect(resolvedReads).toBe(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it('reads once when a kept rest ends while the server is down, and not again every 30 seconds', async () => {
    vi.useFakeTimers()
    try {
      vi.setSystemTime(new Date('2026-11-26T03:00:00Z'))
      const restEndUnix = Date.now() / 1000 + 615
      let resolvedReads = 0
      let down = false
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isRuntimeAccountsGqlUrl(url)) {
          return jsonResponse(runtimeAccountsGqlBody([account({
            scope: 'account:1', runtime_ids: ['acme.coder'], providers: [{ id: 'acme', display_name: 'Acme' }],
            standing: standingOf('deferred', 'window', restEndUnix),
            state: 'not_reported_since_start', windows: [],
          })]))
        }
        if (isRuntimeResolvedGqlUrl(url)) {
          resolvedReads += 1
          if (down) return jsonResponse({ error: 'runtime document busy' }, 503)
          return jsonResponse(runtimeResolvedGqlBody({
            config_path: 'runtime.toml',
            default_route: 'default',
            default_runtime: null,
            runtimes: [runtimeRow('acme.coder', 'acme', {
              quota_rest: { cause: 'provider_quota_refused', reset_stated: true, until: restEndUnix },
              standing: standingOf('deferred', 'window', restEndUnix),
              last_success: null,
            })],
            lanes: [{ id: 'default', declared: true, runtime_ids: ['acme.coder'] }],
            exact_lanes: { state: 'read', lanes: [] }, assignments: [],
          }))
        }
        if (isProviderUsageHistoryGqlUrl(url)) {
        return jsonResponse(providerUsageHistoryFromLegacy({ state: 'unavailable', reason: 'no history' }))
        }
        if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
        if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
        if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) return emptyRuntimeMetricsGql()
        return jsonResponse({})
      }) as typeof fetch

      render(
        html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      const head = () => container.querySelector('[data-testid="quotas-freshness"]')?.textContent ?? ''
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="qo-now-deferred"] summary')?.textContent)
          .toContain(formatQuotaInstant(restEndUnix, Date.now() / 1000))
      }, { timeout: 5000 })
      expect(resolvedReads).toBe(1)

      // The server goes down while the rest runs. At its end the tab reads once.
      down = true
      await vi.advanceTimersByTimeAsync(10 * 60_000 + 17_000)
      await vi.waitFor(() => {
        expect(head()).toContain('runtime document busy')
      }, { timeout: 5000 })
      expect(resolvedReads).toBe(2)

      // The kept document still holds the ended rest; it sets no clock.
      await vi.advanceTimersByTimeAsync(5 * 60_000)
      expect(resolvedReads).toBe(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it('loads ToolsTab MCP clients via Relay Query.mcpClients and surfaces readFailures', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      seenUrls.every((u) => u.startsWith('/graphql?query=')),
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeMcpClientsPayload({ name: 'settled-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    preloadToolsTabMcpClients()
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCalls.push(url)
        return jsonResponse(makeMcpClientsPayload({ name: 'preloaded-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    preloadToolsTabMcpClients()
    expect(gqlCalls).toHaveLength(1)
    expect(gqlCalls[0]).toContain('/graphql?query=')

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
        if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
        if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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

      const first = render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      openMcpClients(first.container)
      await waitFor(() => {
        expect(first.container.textContent).toContain('client-v1')
      })
      expect(gqlCallCount).toBe(1)
      first.unmount()

      // Within the TTL the sub-section opens on the answer the store holds.
      clock.advance(MCP_CLIENTS_TTL_MS - 1)
      const second = render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      openMcpClients(second.container)
      await waitFor(() => {
        expect(second.container.textContent).toContain('client-v1')
      })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(1)
      second.unmount()

      clock.advance(2)
      const third = render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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
      const first = render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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

      const second = render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ id: clientId, name: 'live-client', status: 'LISTENING' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
        if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
        if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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

      render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

  it('ToolsTab MCP clients keeps a read that is out when a clients change arrives, and reads once more after it', async () => {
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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
      render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

      // A clients change arrives while that read is out: it is not dropped,
      // and it does not cancel that read. The read that started before it
      // cannot hold the change, so one more read starts when it answers.
      emitObserverFrame({ id: 'c1', event: 'clients', data: { topic: 'clients' }, raw: '{}' })
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
      expect(gqlCallCount).toBe(2)

      resolveSecond(jsonResponse(makeMcpClientsPayload({ name: 'during-signal', status: 'BUSY' })))
      await waitFor(() => {
        expect(gqlCallCount).toBe(3)
        expect(container.textContent).toContain('post-signal-client')
        expect(container.textContent).toContain('active')
      })
      expect(container.textContent).not.toContain('during-signal')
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ name: `client-read-${gqlCallCount}` }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        if (gqlCallCount === 1) return jsonResponse({ errors: [{ message: 'mcp backend down' }] })
        if (gqlCallCount === 2) return jsonResponse(makeMcpClientsPayload({ status: 'BOGUS' }))
        return jsonResponse(makeMcpClientsPayload({ name: 'after-retry-client', status: 'ACTIVE' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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
      render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openMcpClients(container)
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(gqlCallCount).toBe(0)
    expect(container.querySelector('[data-testid="tools-section-mode-notice"]')).not.toBeNull()
  })

  it('ToolsTab MCP clients press judges the session as it is at the press, and the section reads once when it mounts', async () => {
    let gqlCallCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        gqlCallCount += 1
        return jsonResponse(makeMcpClientsPayload({ name: 'pressed-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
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

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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

  it('ToolsTab MCP clients read carries the GET timeout the transport applies to every read', async () => {
    const transportGet = vi.spyOn(transport, 'apiGet')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      if (url.startsWith('/graphql') && url.includes('ToolsTabMcpClientsQuery')) {
        return jsonResponse(makeMcpClientsPayload({ name: 'timed-client' }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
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
    if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) return emptyModelsMetricsGql(url)
    if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) return jsonResponse(toolSeriesGqlBody(url))
    if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
    if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) return emptyKeeperEfficiencyGql()
    if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryFromLegacy({ points: [] }))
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

  it('EfficiencyTab cacheStats keeps a read that is out when a change arrives, and reads once more after it', async () => {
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

    // A change arrives while the refresh is out: one more read starts when it answers.
    for (const listener of frameListeners) {
      listener({ id: 'c1', event: 'cache_stats', data: { topic: 'cache_stats' }, raw: '{}' })
    }
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(gqlCallCount).toBe(2)

    resolveSecond(jsonResponse(makeCacheStatsPayload({ entryKey: 'during-signal:cache:key' })))
    await waitFor(() => {
      expect(gqlCallCount).toBe(3)
      expect(container.textContent).toContain('post-signal:cache:key')
    })
    expect(container.textContent).not.toContain('during-signal:cache:key')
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

  it('QuotasTab renders RuntimeMetricsUnavailable cause honestly without fabricating metrics', async () => {
    const runtimeMetricsCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({ config_path: null, default_route: null, default_runtime: null, runtimes: [], lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [] }))
      }
      if (isRuntimeAccountsGqlUrl(url)) return jsonResponse(runtimeAccountsGqlBody([]))
      if (isProviderUsageHistoryGqlUrl(url)) return jsonResponse(providerUsageHistoryUnavailableGqlBody('no history'))
      if (isGraphqlOp(url, 'SetupInventoryReadQuery')) return emptySetupInventoryGql()
      if (isGraphqlOp(url, 'QuotasTabKeeperCostsQuery')) return emptyQuotasKeeperCostsGql()
      if (isGraphqlOp(url, 'QuotasTabRuntimeMetricsQuery')) {
        runtimeMetricsCalls.push(url)
        return jsonResponse({
          data: {
            runtimeMetrics: {
              __typename: 'RuntimeMetricsUnavailable',
              cause: 'DIRECTORY_UNAVAILABLE',
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="quotas" entityTab="usage" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="qo-tokens"]')?.textContent).toContain('directory_unavailable')
    })
    expect(runtimeMetricsCalls).toHaveLength(1)
    expect(container.querySelector('[data-testid="qo-token-totals"]')).toBeNull()
  })

  it('ToolsTab requests Query.toolSeries with DAY bucket on 7d snapshot window', async () => {
    setTimeWindow('7d')
    const seriesVars: Array<{ bucket?: string; sinceHours?: number; utcOffsetMin?: number }> = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
        const rawVars = new URL(url, window.location.origin).searchParams.get('variables') ?? '{}'
        seriesVars.push(JSON.parse(rawVars) as { bucket?: string; sinceHours?: number; utcOffsetMin?: number })
        return jsonResponse(toolSeriesGqlBody(url))
      }
      if (isGraphqlOp(url, 'ToolsTabDashboardToolsQuery')) return emptyDashboardToolsGql()
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seriesVars.length).toBeGreaterThan(0)
    })
    expect(Object.is(localUtcOffsetMin(), -0)).toBe(false)
    expect(seriesVars[0]).toEqual({
      bucket: 'DAY',
      sinceHours: 168,
      utcOffsetMin: localUtcOffsetMin(),
    })
  })
})
