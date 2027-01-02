import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { readInlineData } from 'relay-runtime'
import rosterQuery, {
  type KeeperRosterRelayQuery,
} from '../__generated__/KeeperRosterRelayQuery.graphql'
import { fetchConfiguredKeeperGroups } from '../api/dashboard-shell-groups'
import { GoalSourceUnavailableError, relayGoalStoreUnavailableError } from '../api/dashboard-goals'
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
import { mapRelayCriterionVerdict } from '../workspaces/work/planning-relay'
import { mapRelayAgentStatus } from '../workspaces/runtime/runtime-relay'
import testGoalFragment, { type TaskSourcesGoal_goal$key } from '../__generated__/TaskSourcesGoal_goal.graphql'
import testPlanningQuery, { type TaskSourcesPlanningQuery } from '../__generated__/TaskSourcesPlanningQuery.graphql'
import { routed } from '../test-support/routed-screen'
import { parseGraphqlRequest } from '../test-support/graphql-request'

const dashboardRoot = process.cwd()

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

    const first = await fetchRelayQuery<TaskSourcesPlanningQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(first.ok).toBe(true)
    if (!first.ok) return
    expect(first.value.planning.__typename).toBe('PlanningSnapshot')
    if (first.value.planning.__typename === 'PlanningSnapshot') {
      const goal = readInlineData<TaskSourcesGoal_goal$key>(testGoalFragment, first.value.planning.goals[0]!)
      expect(goal.goalId).toBe('goal-1')
      expect(goal.phase.kind).toBe('AWAITING_CONFIRMATION')
    }

    const second = await fetchRelayQuery<TaskSourcesPlanningQuery>(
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
              __typename: 'KeeperGroupsSnapshot',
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

    const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.planning.__typename).toBe('GoalStoreUnavailable')
    if (res.value.planning.__typename === 'GoalStoreUnavailable') {
      const errObj = relayGoalStoreUnavailableError(res.value.planning)
      expect(errObj).toBeInstanceOf(GoalSourceUnavailableError)
      expect(errObj.unavailable).toEqual({
        kind: 'unavailable',
        reason: 'not_json',
        field: null,
        file: '/srv/masc/.masc/goals.json',
        mirror: { status: 'mirror_absent', goalCount: null },
        resetStep: 'reset_goal_store',
      })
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
    expect(mapRelayCriterionVerdict({ __typename: 'GoalCriterionReviewDispatching', dispatching: true })).toEqual({
      kind: 'pending',
      state: 'execution_pending',
      detail: null,
    })
    expect(mapRelayCriterionVerdict({ __typename: '%other' })).toEqual({
      kind: 'unavailable',
      detail: '알 수 없는 기준 검토 상태: %other',
    })
  })

  it('rejects malformed array data envelopes as decode errors and preserves HTTP 400 GraphQL messages', async () => {
    const arrayDataFetch = vi.fn(async () => jsonResponse({ data: [] }))
    const badRes = await fetchRelayQuery<TaskSourcesPlanningQuery>(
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
    const err400 = await fetchRelayQuery<TaskSourcesPlanningQuery>(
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
    const calls: Array<{ url: string; method: string; body: unknown; headers: Headers }> = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      calls.push({
        url,
        method: init?.method ?? 'GET',
        body: typeof init?.body === 'string' ? JSON.parse(init.body) : null,
        headers: new Headers(init?.headers),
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
    const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(
      oversizedArtifact,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(true)
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('POST')
    expect(calls[0]?.url).toBe('/graphql')
    expect((calls[0]?.body as { operationName?: string })?.operationName).toBe('OversizedPlanningQuery')
    // A POST names the client too (graphql-client.ts); tests build with no version.
    expect(calls[0]?.headers.get('x-graphql-client-name')).toBe('masc-dashboard')
    expect(calls[0]?.headers.has('x-graphql-client-version')).toBe(false)
  })

  it('renders degraded core Goals in a single Relay Query.goals request on GoalTaskLinksUnavailable', async () => {
    const { act, render, waitFor } = await import('@testing-library/react')
    const { authSession } = await import('./auth')
    const { resourceCache } = await import('./resource-cache')
    const { makeSignedInSession } = await import('../test-support/auth-session')
    // The entry starts the tab's reads and hands the tab its query reference.
    const { GoalsTab, preloadWorkSubroute } = await import('../workspaces/work')

    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetched: Array<{ path: string; operation?: string }> = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        const operation = parseGraphqlRequest(input, init)?.op
        fetched.push({ path: new URL(url, 'http://dashboard.test').pathname, operation })
        if (operation === 'GoalsTabReadsVerificationRequestsQuery') {
          return jsonResponse({
            data: {
              verificationRequests: {
                total: 0,
                truncated: false,
                backlogError: null,
                backlogRecovery: null,
                awaitingUnresolvedTotal: 0,
                unreadableTotal: 0,
                requests: [],
              },
            },
          })
        }
        if (operation === 'PublishedArtifactsListQuery') {
          return jsonResponse({
            data: {
              publishedArtifacts: {
                __typename: 'PublishedArtifactsListing',
                publishedArtifacts: [],
                diagnostics: [],
              },
            },
          })
        }
        if (operation === 'GoalsTabGoalsQuery') {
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
                    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
                    verification: {
                      __typename: 'GoalVerificationRecord',
                      goalId: 'goal-degraded-1',
                      completion: { __typename: 'GoalCompletionIdle', idle: true },
                    },
                    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: 'rev-deg-1' },
                  },
                ],
              },
            },
          })
        }
        return jsonResponse({})
      }),
    )

    // Start opening and mount in the same navigation. Waiting for the
    // code first can age the original read past its cache lifetime.
    const opening = preloadWorkSubroute('goals')
    const view = render(routed(GoalsTab, { subroute: 'goals', onNavigate: vi.fn(), onInspect: vi.fn() }))
    await act(() => opening)
    await waitFor(() => {
      expect(view.container.textContent).toContain('Relay Degraded Goal')
      expect(view.container.textContent).toContain('연결된 Task 목록을 모두 확인하지 못했습니다. primary link registry unreadable')
      expect(view.container.textContent).toContain('Tasks: 집계 실패')
    })
    const graphql = fetched.filter(call => call.path === '/graphql')
    expect(graphql.map(call => call.operation).sort()).toEqual([
      'GoalsTabGoalsQuery',
      'GoalsTabReadsVerificationRequestsQuery',
      'PublishedArtifactsListQuery',
    ])
    expect(fetched.filter(({ path }) => path !== '/graphql')).toEqual([])
    view.unmount()
  })

  it('maps Relay Runtime AgentStatus and fails closed on unknown enum values', () => {
    expect(mapRelayAgentStatus('ACTIVE')).toBe('active')
    expect(mapRelayAgentStatus('LISTENING')).toBe('listening')
    expect(mapRelayAgentStatus('BUSY')).toBe('busy')
    expect(mapRelayAgentStatus('INACTIVE')).toBe('inactive')
    expect(() => mapRelayAgentStatus('BOGUS')).toThrow(/AgentStatus/)
  })

  it('classifies GraphQL extensions.code=FORBIDDEN as forbidden (403) and triggers role re-check', async () => {
    const { authSession } = await import('./auth')
    const { makeSignedInSession } = await import('../test-support/auth-session')
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-1' })

    const seen: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      seen.push(url)
      if (url.startsWith('/api/v1/auth/whoami')) {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'worker' })
      }
      return jsonResponse({
        data: { planning: null },
        errors: [
          { message: 'transient warning' },
          { message: 'Admin permission required', extensions: { code: 'FORBIDDEN' } },
        ],
      })
    })

    const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.kind).toBe('forbidden')
      expect(res.error.status).toBe(403)
      expect(res.error.code).toBe('forbidden')
      expect(res.error.message).toBe('Admin permission required')
    }
    await vi.waitFor(() => {
      expect(seen.some((u) => u.startsWith('/api/v1/auth/whoami'))).toBe(true)
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
    })
  })

  it('keeps only a single typed Keeper roster read failure retryable', async () => {
    const failure = {
      message: 'roster read failed', path: ['keepers'], extensions: { code: 'KEEPER_ROSTER_UNAVAILABLE' },
    }
    const rejected = { ...failure, extensions: { code: 'FORBIDDEN' } }
    for (const [payload, kind, retryable] of [
      [{ data: null, errors: [failure] }, 'server', true],
      [{ data: null, errors: [{ ...failure, extensions: undefined }] }, 'server', false],
      [{ data: null, errors: [{ ...failure, extensions: { code: 'OTHER' } }] }, 'server', false],
      [{ data: null, errors: [{ ...failure, message: undefined }] }, 'server', false],
      [{ errors: [failure] }, 'server', false],
      [{ data: null, errors: [{ ...failure, path: ['keeperTurns'] }] }, 'server', false],
      [{ data: null, errors: [{ ...failure, path: ['keepers', 'total'] }] }, 'server', false],
      [{ data: { keepers: null }, errors: [failure] }, 'server', false],
      [{ data: null, errors: [failure, failure] }, 'server', false],
      [{ data: null, errors: [rejected] }, 'forbidden', false],
      [{ data: null, errors: [failure, rejected] }, 'forbidden', false],
    ] as const) {
      const result = await fetchRelayQuery<KeeperRosterRelayQuery>(rosterQuery, {}, {
        fetchImpl: async () => jsonResponse(payload),
      })
      expect(result).toMatchObject({ ok: false, error: { kind, retryable } })
    }
  })

  it('keeps GraphQL errors without FORBIDDEN code as graphql_error without calling whoami', async () => {
    const { authSession } = await import('./auth')
    const { makeSignedInSession } = await import('../test-support/auth-session')
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-1' })

    const seen: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      seen.push(url)
      return jsonResponse({
        data: null,
        errors: [{ message: 'store unavailable' }],
      })
    })

    const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(
      testPlanningQuery,
      {},
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.kind).toBe('server')
      expect(res.error.status).toBe(200)
      expect(res.error.code).toBe('graphql_error')
      expect(res.error.message).toBe('store unavailable')
    }
    await new Promise((resolveFn) => setTimeout(resolveFn, 15))
    expect(seen.some((u) => u.startsWith('/api/v1/auth/whoami'))).toBe(false)
    expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })
  })

  it('classifies single typed UNAVAILABLE GraphQL errors as retryable graphql_unavailable while keeping code-less errors non-retryable', async () => {
    const unavailable = {
      message: 'Causal history unavailable',
      path: ['causalWaterfall'],
      extensions: { code: 'UNAVAILABLE' },
    }
    const codeless = { message: 'invalid turnRef', path: ['causalWaterfall'] }
    const forbidden = {
      message: 'Access denied',
      path: ['causalWaterfall'],
      extensions: { code: 'FORBIDDEN' },
    }

    for (const [payload, expected] of [
      [{ data: null, errors: [unavailable] }, { kind: 'server', code: 'graphql_unavailable', retryable: true }],
      [{ data: null, errors: [codeless] }, { kind: 'server', code: 'graphql_error', retryable: false }],
      [{ data: { causalWaterfall: null }, errors: [unavailable] }, { kind: 'server', code: 'graphql_error', retryable: false }],
      [{ data: null, errors: [unavailable, unavailable] }, { kind: 'server', code: 'graphql_error', retryable: false }],
      [{ data: null, errors: [unavailable, forbidden] }, { kind: 'forbidden', code: 'forbidden', retryable: false }],
    ] as const) {
      const result = await fetchRelayQuery<TaskSourcesPlanningQuery>(testPlanningQuery, {}, {
        fetchImpl: async () => jsonResponse(payload),
      })
      expect(result).toMatchObject({ ok: false, error: expected })
    }
  })
})
