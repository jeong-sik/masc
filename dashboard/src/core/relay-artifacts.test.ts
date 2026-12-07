import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { buildSchema } from 'graphql'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { readInlineData } from 'relay-runtime'
import { readCacheMode } from '../api/core'
import { GoalSourceUnavailableError } from '../api/dashboard-goals'
import { bumpSessionEpoch, resetAuthStateForTests } from './auth'
import {
  GRAPHQL_GET_URL_LIMIT,
  buildGraphqlGetPath,
  fetchRelayQuery,
  getRelayEnvironment,
  resetRelayEnvironmentForTest,
} from './relay-environment'
import {
  mapRelayGoalStoreUnavailable,
  relayGoalStoreUnavailableError,
} from '../workspaces/work/planning-relay'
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

  it('falls back to Relay GraphQL planning when /api/v1/dashboard/goals?view=work fails in GoalsTab', async () => {
    const { render, waitFor } = await import('@testing-library/react')
    const { h } = await import('../lib/html')
    const { authSession } = await import('./auth')
    const { resourceCache } = await import('./resource-cache')
    const { makeSignedInSession } = await import('../test-support/auth-session')
    const { GoalsTab } = await import('../workspaces/work/goals-tab')

    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetched: Array<{ url: string; method: string }> = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        fetched.push({ url, method: init?.method ?? 'GET' })
        if (url.startsWith('/api/v1/dashboard/goals?view=work')) {
          return jsonResponse({ error: 'tree unavailable' }, 500)
        }
        if (url.startsWith('/graphql')) {
          return jsonResponse({
            data: {
              planning: {
                __typename: 'PlanningSnapshot',
                goals: [
                  {
                    id: 'R29hbDpnb2FsLWZhbGxiYWNrLTE=',
                    goalId: 'goal-fallback-1',
                    criterionRevision: 'rev-fb-1',
                    title: 'Relay Fallback Goal',
                    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Fallback rendered' },
                    procedure: 'Simulate goals tree 500',
                    dueDate: null,
                    priority: 1,
                    phase: { kind: 'EXECUTING', resumePhase: null },
                    lastReviewNote: null,
                    createdAt: '2026-12-07T00:00:00Z',
                    updatedAt: '2026-12-07T07:00:00Z',
                    criterionReview: { state: 'UNCHECKED', reason: null, detail: null },
                    verification: {
                      __typename: 'GoalVerificationRecord',
                      goalId: 'goal-fallback-1',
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
      expect(view.container.textContent).toContain('Relay Fallback Goal')
    })
    const gqlCall = fetched.find((call) => call.url.startsWith('/graphql?query='))
    expect(gqlCall).toBeDefined()
    expect(gqlCall?.method).toBe('GET')
    expect(fetched.some((call) => call.url.includes('/api/v1/dashboard/planning'))).toBe(false)
    view.unmount()
  })
})
