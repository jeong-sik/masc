import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { buildSchema } from 'graphql'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { readInlineData } from 'relay-runtime'
import { readCacheMode } from '../api/core'
import { fetchConfiguredKeeperGroups } from '../api/dashboard-shell-groups'
import { GoalSourceUnavailableError } from '../api/dashboard-goals'
import { bumpSessionEpoch, resetAuthStateForTests } from './auth'
import {
  GRAPHQL_GET_URL_LIMIT,
  buildGraphqlGetPath,
  compactGraphqlQuery,
  fetchRelayQuery,
  getRelayEnvironment,
  resetRelayEnvironmentForTest,
} from './relay-environment'
import { transformRelayGraphql } from '../../dev/relay-plugin'
import {
  mapRelayCriterionVerdict,
  mapRelayGoalStoreUnavailable,
  relayGoalStoreUnavailableError,
} from '../workspaces/work/planning-relay'
import {
  mapRelayCacheStats,
  mapRelayMcpClientsSnapshot,
} from '../workspaces/runtime/runtime-relay'
import testAwaitingGoalFragment, {
  type ShellAwaitingGoal_goal$key,
} from '../__generated__/ShellAwaitingGoal_goal.graphql'
import testPlanningQuery, {
  type ShellPlanningAwaitingGoalsQuery,
} from '../__generated__/ShellPlanningAwaitingGoalsQuery.graphql'

const dashboardRoot = process.cwd()
const schemaPath = resolve(dashboardRoot, '../schema.graphql')

function jsonResponse(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json', ...headers },
  })
}

describe('Relay schema, artifacts, and transport contract', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('parses ../schema.graphql cleanly and validates committed __generated__ artifacts via relay-compiler --validate', () => {
    const sdl = readFileSync(schemaPath, 'utf8')
    const schema = buildSchema(sdl)
    expect(schema.getQueryType()?.name).toBe('Query')
    expect(schema.getType('PlanningResult')).toBeDefined()
    expect(schema.getType('GoalStoreUnavailable')).toBeDefined()
    expect(schema.getType('KeeperGroup')).toBeDefined()
    expect(schema.getType('KeeperGroupsSnapshot')).toBeDefined()
    expect(schema.getType('VerificationRunsSnapshot')).toBeDefined()
    expect(schema.getType('GoalVerificationRunsSnapshot')).toBeDefined()
    expect(schema.getType('RuntimeObservablesSnapshot')).toBeDefined()
    expect(schema.getType('McpClientsSnapshot')).toBeDefined()
    expect(schema.getType('McpClient')).toBeDefined()
    expect(schema.getType('DashboardCacheStats')).toBeDefined()
    expect(schema.getType('DashboardCacheEntry')).toBeDefined()
    expect(schema.getType('Node')).toBeDefined()

    const bin = resolve(dashboardRoot, 'node_modules/.bin/relay-compiler')
    const output = execFileSync(bin, ['--noWatchman', '--validate'], {
      cwd: dashboardRoot,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    expect(output).toBeDefined()
  })

  it('marks /graphql eligible for browser HTTP cache revalidation (no-cache)', () => {
    expect(readCacheMode('/graphql')).toBe('no-cache')
    expect(readCacheMode('/graphql?query=%7B__typename%7D')).toBe('no-cache')
  })

  it('rotates Relay Environment on sessionEpoch advance so normalized records cannot cross epochs', () => {
    const env1 = getRelayEnvironment()
    expect(getRelayEnvironment()).toBe(env1)
    bumpSessionEpoch()
    const env2 = getRelayEnvironment()
    expect(env2).not.toBe(env1)
  })

  it('sends planning read queries via GET /graphql?query=... with weak ETag 304 reuse', async () => {
    const calls: Array<{ url: string; method: string; ifNoneMatch: string | null; cache?: RequestCache }> = []
    const payload = {
      data: {
        planning: {
          __typename: 'PlanningSnapshot',
          goals: [
            {
              id: 'R29hbDpnb2FsLTE=',
              goalId: 'goal-1',
              title: 'Verify Relay GET 304',
              updatedAt: '2026-12-07T07:00:00Z',
              phase: { kind: 'AWAITING_CONFIRMATION' },
            },
          ],
        },
      },
    }

    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const headers = new Headers(init?.headers)
      calls.push({
        url,
        method: init?.method ?? 'GET',
        ifNoneMatch: headers.get('if-none-match'),
        cache: init?.cache,
      })
      if (headers.get('if-none-match') === 'W/"relay-etag-1"') {
        return new Response(null, { status: 304, headers: { ETag: 'W/"relay-etag-1"' } })
      }
      return jsonResponse(payload, 200, { ETag: 'W/"relay-etag-1"' })
    })

    const first = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(first.ok).toBe(true)
    if (!first.ok) return
    expect(first.value.planning.__typename).toBe('PlanningSnapshot')
    if (first.value.planning.__typename === 'PlanningSnapshot') {
      const goal = readInlineData<ShellAwaitingGoal_goal$key>(
        testAwaitingGoalFragment,
        first.value.planning.goals[0]!,
      )
      expect(goal.goalId).toBe('goal-1')
      expect(goal.phase.kind).toBe('AWAITING_CONFIRMATION')
    }

    const second = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(second.ok).toBe(true)
    expect(calls).toHaveLength(2)
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain('/graphql?query=')
    expect(calls[0]?.cache).toBe('no-cache')
    expect(calls[1]?.ifNoneMatch).toBe('W/"relay-etag-1"')
  })

  it('fetches keeperGroups via Relay GET /graphql preserving nullable group names and unreadable keeper names', async () => {
    const calls: Array<{ url: string; method: string }> = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        calls.push({ url, method: init?.method ?? 'GET' })
        return jsonResponse({
          data: {
            keeperGroups: {
              groups: [
                { id: 'S2VlcGVyR3JvdXA6bmFtZWQ6R2VuZXJhbA==', name: 'General', keepers: ['k-general'] },
                { id: 'S2VlcGVyR3JvdXA6bmFtZWQ6YWxwaGE=', name: 'alpha', keepers: ['k-a1', 'k-a2'] },
                { id: 'S2VlcGVyR3JvdXA6bmFtZWQ6dW5ncm91cGVk', name: 'ungrouped', keepers: ['k-literal'] },
                { id: 'S2VlcGVyR3JvdXA6dW5ncm91cGVk', name: null, keepers: ['k-none'] },
              ],
              configuredKeeperNames: ['k-a1', 'k-a2', 'k-general', 'k-literal', 'k-none', 'unreadable'],
            },
          },
        })
      }),
    )

    const res = await fetchConfiguredKeeperGroups()
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value).toEqual({
      groups: [
        { group: 'General', keeper_count: 1, keepers: ['k-general'] },
        { group: 'alpha', keeper_count: 2, keepers: ['k-a1', 'k-a2'] },
        { group: 'ungrouped', keeper_count: 1, keepers: ['k-literal'] },
        { group: null, keeper_count: 1, keepers: ['k-none'] },
      ],
      configuredKeeperNames: ['k-a1', 'k-a2', 'k-general', 'k-literal', 'k-none', 'unreadable'],
    })
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain('/graphql?query=')
    expect(calls[0]?.url).toContain('operationName=DashboardShellGroupsQuery')
  })

  it('decodes GoalStoreUnavailable union cleanly into GoalSourceUnavailableError', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({
        data: {
          planning: {
            __typename: 'GoalStoreUnavailable',
            reason: 'NOT_JSON',
            field: null,
            file: '/srv/masc/.masc/goals.json',
            mirror: { status: 'MIRROR_ABSENT', goalCount: null },
            resetStep: 'RESET_GOAL_STORE',
          },
        },
      }),
    )

    const res = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.planning.__typename).toBe('GoalStoreUnavailable')
    if (res.value.planning.__typename === 'GoalStoreUnavailable') {
      const mapped = mapRelayGoalStoreUnavailable(res.value.planning)
      expect(mapped).toEqual({
        kind: 'unavailable',
        reason: 'not_json',
        field: null,
        file: '/srv/masc/.masc/goals.json',
        mirror: { status: 'mirror_absent', goalCount: null },
        resetStep: 'reset_goal_store',
      })
      const errObj = relayGoalStoreUnavailableError(res.value.planning)
      expect(errObj).toBeInstanceOf(GoalSourceUnavailableError)
      expect(errObj.message).toContain('/srv/masc/.masc/goals.json')
    }
  })

  it('builds GET URLs with encoded variables and respects GRAPHQL_GET_URL_LIMIT', () => {
    const shortUrl = buildGraphqlGetPath('{ __typename }', { id: 'g-1' }, 'Ping')
    expect(shortUrl).toContain('/graphql?query=')
    expect(shortUrl).toContain('variables=')
    expect(shortUrl).toContain('operationName=Ping')
    expect(shortUrl.length).toBeLessThan(GRAPHQL_GET_URL_LIMIT)

    const hugeQuery = `{ ${'a '.repeat(GRAPHQL_GET_URL_LIMIT)} }`
    const hugeUrl = buildGraphqlGetPath(hugeQuery, {})
    expect(hugeUrl.length).toBeGreaterThan(GRAPHQL_GET_URL_LIMIT)
  })

  it('compacts comments and whitespace while preserving quoted and triple-quoted block strings', () => {
    const raw = `
      # leading comment with "unmatched quote
      query Sample {
        note(
          single: "keep : { spaces }",
          block: """say "hi : there" and keep   spaces"""
        ) # trailing comment
        { __typename }
      }
    `
    const compacted = compactGraphqlQuery(raw)
    expect(compacted).not.toContain('#')
    expect(compacted).toContain('"keep : { spaces }"')
    expect(compacted).toContain('"""say "hi : there" and keep   spaces"""')
    expect(compacted).toContain('query Sample{note(')
  })

  it('transforms aliased graphql imports, skips leading comments, and respects local shadowing', () => {
    const src = `
      import { graphql as gql } from 'relay-runtime'
      const q = gql \`
        # query NotThisName
        query RealQuery { __typename }
      \`
      function shadowed(gql: (s: TemplateStringsArray) => string) {
        return gql\`untouched\`
      }
      export { q, shadowed }
    `
    const result = transformRelayGraphql(
      src,
      resolve(dashboardRoot, 'src/shell/sample.ts'),
      resolve(dashboardRoot, 'src/__generated__'),
    )
    expect(result?.code).toContain('from "../__generated__/RealQuery.graphql.ts"')
    expect(result?.code).not.toContain('NotThisName')
    expect(result?.code).toContain('return gql`untouched`')
  })

  it('maps DISPATCHING to execution_pending and fails closed on unknown criterion review states', () => {
    expect(mapRelayCriterionVerdict({ state: 'DISPATCHING', reason: null, detail: null })).toEqual({
      kind: 'pending',
      state: 'execution_pending',
      detail: null,
    })
    expect(mapRelayCriterionVerdict({ state: '%future added value', reason: null, detail: null })).toEqual({
      kind: 'unavailable',
      detail: '알 수 없는 기준 검토 상태: %future added value',
    })
  })

  it('rejects malformed array data envelopes as decode errors and preserves HTTP 400 GraphQL messages', async () => {
    const arrayDataFetch = vi.fn(async () => jsonResponse({ data: [] }))
    const badRes = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: arrayDataFetch as typeof fetch },
    )
    expect(badRes.ok).toBe(false)
    if (!badRes.ok) {
      expect(badRes.error.kind).toBe('decode')
      expect(badRes.error.code).toBe('invalid_graphql_envelope')
    }

    const badReqFetch = vi.fn(async () =>
      jsonResponse({ errors: [{ message: 'Unknown field "bogus" on type Goal' }] }, 400),
    )
    const err400 = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: badReqFetch as typeof fetch },
    )
    expect(err400.ok).toBe(false)
    if (!err400.ok) {
      expect(err400.error.code).toBe('graphql_error')
      expect(err400.error.message).toBe('Unknown field "bogus" on type Goal')
    }
  })

  it('falls back to POST /graphql when the encoded GET path exceeds GRAPHQL_GET_URL_LIMIT', async () => {
    const calls: Array<{ url: string; method: string; body: unknown }> = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      calls.push({
        url,
        method: init?.method ?? 'GET',
        body: typeof init?.body === 'string' ? JSON.parse(init.body) : null,
      })
      return jsonResponse({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    })
    const oversizedArtifact = {
      ...testPlanningQuery,
      params: {
        cacheID: 'oversized-planning-query-test',
        id: null,
        metadata: testPlanningQuery.params.metadata,
        name: 'OversizedPlanningQuery',
        operationKind: 'query' as const,
        text: `${testPlanningQuery.params.text ?? ''} ${'"x" '.repeat(2_000)}`,
      },
    }
    const res = await fetchRelayQuery<ShellPlanningAwaitingGoalsQuery>(
      oversizedArtifact,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(true)
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('POST')
    expect(calls[0]?.url).toBe('/graphql')
    expect((calls[0]?.body as { operationName?: string })?.operationName).toBe('OversizedPlanningQuery')
  })

  it('renders degraded core Goals in a single Relay Query.goals request on GoalTaskLinksUnavailable', async () => {
    const { render, waitFor } = await import('@testing-library/react')
    const { h } = await import('../lib/html')
    const { authSession } = await import('./auth')
    const { resourceCache } = await import('./resource-cache')
    const { makeSignedInSession } = await import('../test-support/auth-session')
    // The entry starts the tab's reads and hands the tab its query reference.
    const { GoalsTab } = await import('../workspaces/work')

    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetched: Array<{ url: string; method: string }> = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        fetched.push({ url, method: init?.method ?? 'GET' })
        if (url.startsWith('/graphql') && url.includes('DashboardGoalVerificationRunsQuery')) {
          return jsonResponse({
            data: {
              goalVerificationRuns: {
                generatedAt: '2026-12-07T07:00:00Z',
                rows: [],
              },
            },
          })
        }
        if (url.startsWith('/graphql')) {
          return jsonResponse({
            data: {
              goals: {
                __typename: 'GoalTaskLinksUnavailable',
                detail: 'primary link registry unreadable',
                goals: [
                  {
                    id: 'R29hbDpnb2FsLWRlZ3JhZGVkLTE=',
                    goalId: 'goal-degraded-1',
                    criterionRevision: 'rev-deg-1',
                    title: 'Relay Degraded Goal',
                    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Rendered in 1 round-trip' },
                    procedure: 'Simulate GoalTaskLinksUnavailable',
                    dueDate: null,
                    priority: 1,
                    phase: { kind: 'EXECUTING', resumePhase: null },
                    lastReviewNote: null,
                    createdAt: '2026-12-07T00:00:00Z',
                    updatedAt: '2026-12-07T07:00:00Z',
                    criterionReview: { state: 'UNCHECKED', reason: null, detail: null },
                    verification: {
                      __typename: 'GoalVerificationRecord',
                      goalId: 'goal-degraded-1',
                      completion: { __typename: 'GoalCompletionIdle', idle: true },
                    },
                  },
                ],
              },
            },
          })
        }
        if (url.startsWith('/api/v1/verification/requests')) {
          return jsonResponse({ requests: [] })
        }
        return jsonResponse({})
      }),
    )

    const view = render(h(GoalsTab, { subroute: 'goals', onNavigate: vi.fn(), onInspect: vi.fn() }))
    await waitFor(() => {
      expect(view.container.textContent).toContain('Relay Degraded Goal')
      expect(view.container.textContent).toContain('연결된 태스크 목록을 모두 확인하지 못했습니다.')
    })
    const gqlCalls = fetched.filter((call) => call.url.startsWith('/graphql?query='))
    expect(gqlCalls).toHaveLength(1)
    expect(gqlCalls[0]?.method).toBe('GET')
    const allowedPrefixes = [
      '/api/v1/goals/confirmation',
      '/api/v1/published-artifacts',
      '/api/v1/verification/requests',
      '/graphql?query=',
    ]
    expect(
      fetched
        .map((call) => call.url)
        .filter((url) => !allowedPrefixes.some((prefix) => url.startsWith(prefix))),
    ).toEqual([])
    view.unmount()
  })

  it('maps Relay Runtime mcpClients & cacheStats snapshots and fails closed on unknown enums/unions', () => {
    const clients = mapRelayMcpClientsSnapshot({
      generatedAt: '2026-12-07T11:00:00Z',
      readFailures: ['registry-err'],
      clients: [
        {
          id: 'TWNwQ2xpZW50OmFscGhh',
          name: 'alpha',
          agentType: 'mcp',
          keeperName: null,
          keeperId: null,
          status: 'LISTENING',
          source: 'WORKSPACE_STATE',
          currentTask: null,
          sessionBoundAt: null,
          lastSeen: null,
          capabilities: ['read'],
        },
      ],
    })
    expect(clients.readFailures).toEqual(['registry-err'])
    expect(clients.clients[0]).toMatchObject({ name: 'alpha', status: 'listening', last_seen: null })

    expect(() =>
      mapRelayMcpClientsSnapshot({
        generatedAt: '2026-12-07T11:00:00Z',
        readFailures: [],
        clients: [
          {
            id: 'x',
            name: 'bad',
            agentType: 'mcp',
            keeperName: null,
            keeperId: null,
            status: 'BOGUS',
            source: 'AGENT_RECORD',
            currentTask: null,
            sessionBoundAt: null,
            lastSeen: null,
            capabilities: [],
          },
        ],
      }),
    ).toThrow(/AgentStatus/)

    const cache = mapRelayCacheStats({
      entries: 2,
      fresh: 1,
      stale: 0,
      expired: 0,
      computing: 1,
      maxEntries: 64,
      hitsTotal: 3,
      missesTotal: 1,
      hitRatio: 0.75,
      timeoutCircuitOpen: 0,
      timeoutCircuitTracked: 2,
      entriesTruncatedTo: 50,
      entryDetails: [
        { __typename: 'DashboardCacheReadyEntry', key: 'k1', state: 'FRESH', ttlRemainingMs: 1000, staleRemainingMs: 5000 },
        { __typename: 'DashboardCacheComputingEntry', key: 'k2', computingForMs: 250, hasStaleFallback: false },
      ],
    })
    expect(cache.ready_fresh).toBe(1)
    expect(cache.entry_details).toEqual([
      { key: 'k1', kind: 'fresh', ttl_remaining_ms: 1000, stale_remaining_ms: 5000 },
      { key: 'k2', kind: 'computing', computing_for_ms: 250, has_stale_fallback: false },
    ])

    expect(() =>
      mapRelayCacheStats({
        entries: 1,
        fresh: 0,
        stale: 0,
        expired: 0,
        computing: 0,
        maxEntries: 64,
        hitsTotal: 0,
        missesTotal: 0,
        hitRatio: 0,
        timeoutCircuitOpen: 0,
        timeoutCircuitTracked: 0,
        entriesTruncatedTo: 50,
        entryDetails: [{ __typename: 'FutureEntryVariant' }],
      }),
    ).toThrow(/DashboardCacheEntry/)
  })
})
