import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlKeeperAsksListData,
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
  isKeeperAsksOpenRead,
  isScheduledAutomationPageRead,
} from '../../test-support/gate-graphql'
import { refreshNotifications, resetNotificationEngine } from './engine'
import { clearShellNotifications, shellNotifications } from './store'

afterEach(() => {
  vi.unstubAllGlobals()
  resetNotificationEngine()
  clearShellNotifications()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

const active = { schedule_id: 'daily', schedule_instance_id: 'run-1', status: 'scheduled' }
const delivered = { ...active, last_wake: { attempt_id: 'a1', status: 'succeeded', finished_at: 1_796_960_000 } }

function isFeedBoardPostsQuery(url: string): boolean {
  return graphqlOperation(url) === 'FeedBoardPostsQuery'
}

function scheduleReader() {
  authSession.value = makeSignedInSession()
  let page: Record<string, unknown>
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const gql = parseGraphqlRequest(input, init)
    if (gql?.op === 'ScheduledAutomationPageQuery') {
      const rawRequests = Array.isArray(page.requests) ? (page.requests as readonly Record<string, unknown>[]) : []
      const reqs = rawRequests.map(gqlScheduleRequestFromRest)
      const fsmRaw = page.fsm && typeof page.fsm === 'object' ? (page.fsm as Record<string, unknown>) : null
      return Response.json({
        data: gqlScheduledAutomationPageData(reqs, {
          truncated: page.truncated === true,
          nextCursor: typeof page.next_cursor === 'string' ? page.next_cursor : null,
          pageCursor: typeof page.page_cursor === 'string' ? page.page_cursor : null,
          requestCount: typeof page.request_count === 'number' ? page.request_count : reqs.length,
          payloadTargetSelector: typeof page.payload_target_selector === 'string' ? page.payload_target_selector : null,
          activeOnlySelector: typeof page.active_only_selector === 'boolean' ? page.active_only_selector : true,
          fsm: { activeCount: typeof fsmRaw?.active_count === 'number' ? fsmRaw.active_count : reqs.length },
        }),
      })
    }
    if (gql?.op === 'KeeperAsksOpenQuery') return Response.json({ data: gqlKeeperAsksListData([]) })
    if (gql?.op === 'FeedBoardPostsQuery') {
      return Response.json({ data: { boardPosts: { posts: [] } } })
    }
    if (gql?.op === 'FeedTasksQuery') {
      return Response.json({ data: { tasks: { __typename: 'TasksSnapshot', currentTasks: [] } } })
    }
    return Response.json({ posts: [], tasks: [], asks: [] })
  }))
  return async (next: Record<string, unknown>) => {
    page = next
    await refreshNotifications('manual')
    return shellNotifications.value.map(item => item.id).sort()
  }
}

it.each([
  { truncated: true },
  { next_cursor: 'next' },
  { page_cursor: 'later' },
  { request_count: 1 },
  { fsm: { active_count: 1 } },
  { requests: [{ schedule_id: '' }] },
  { payload_target_selector: 'keeper:other' },
  { active_only_selector: false },
])('keeps the active schedule baseline through an incomplete read %j', async (partial) => {
  const read = scheduleReader()
  await read({ requests: [active] })
  expect(await read(partial)).toEqual([])

  // Only the next complete list proves the schedule ended.
  expect(await read({ requests: [], request_count: 0, truncated: false, next_cursor: null }))
    .toEqual(['schedule:end:daily:run-1'])
})

it('reports visible deliveries and failures on a partial page, keeping absent schedules until a full read', async () => {
  const read = scheduleReader()
  const other = { schedule_id: 'weekly', schedule_instance_id: 'run-2', status: 'scheduled' }
  const partial = { truncated: true, next_cursor: 'next', request_count: 2 }
  await read({ requests: [active, other] })
  expect(await read({ ...partial, requests: [delivered] })).toEqual(['schedule:run:run-1:a1:delivered'])
  const failed = { ...other, last_wake: { attempt_id: 'b1', status: 'failed' } }
  expect(await read({ ...partial, requests: [failed] })).toEqual([
    'schedule:run:run-1:a1:delivered', 'schedule:run:run-2:b1:failed',
  ])
  expect(await read({ requests: [failed] })).toEqual([
    'schedule:end:daily:run-1', 'schedule:run:run-1:a1:delivered', 'schedule:run:run-2:b1:failed',
  ])
})

it.each([
  { payload_target_selector: 'keeper:other' },
  { active_only_selector: false },
  { page_cursor: 'later' },
])('ignores even visible transitions in a different schedule selection %j', async (selection) => {
  const read = scheduleReader()
  await read({ requests: [active] })
  expect(await read({ ...selection, requests: [delivered] })).toEqual([])
  expect(await read({ requests: [delivered] })).toEqual(['schedule:run:run-1:a1:delivered'])
})

it('only fetches the requested feeds on a topic-scoped refresh and queues overlapping feeds', async () => {
  authSession.value = makeSignedInSession()
  const urls: string[] = []
  let releaseBoard!: () => void
  const boardGate = new Promise<void>((resolve) => {
    releaseBoard = resolve
  })
  let boardCalls = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    urls.push(url)
    if (isFeedBoardPostsQuery(url)) {
      boardCalls += 1
      if (boardCalls === 1) await boardGate
      return Response.json({ data: { boardPosts: { posts: [] } } })
    }
    if (isKeeperAsksOpenRead(url)) {
      return Response.json({ data: gqlKeeperAsksListData([]) })
    }
    return Response.json({ posts: [], tasks: [], asks: [], status: 'ok', schedule_store_known: true, requests: [] })
  }))

  const first = refreshNotifications('sse', { feeds: ['board'] })
  await Promise.resolve()
  expect(urls.filter(isFeedBoardPostsQuery)).toHaveLength(1)
  expect(urls.some((u) => u.includes('/api/v1/dashboard/board'))).toBe(false)
  expect(urls.some((u) => u.includes('/api/v1/dashboard/execution'))).toBe(false)
  expect(urls.some(isScheduledAutomationPageRead)).toBe(false)

  // Overlapping refresh for a different feed queues cleanly for the follow-up pass.
  await refreshNotifications('sse', { feeds: ['asks'] })
  expect(urls.some(isKeeperAsksOpenRead)).toBe(false)

  releaseBoard()
  await first
  await vi.waitFor(() => {
    expect(urls.some(isKeeperAsksOpenRead)).toBe(true)
  })
  expect(urls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)
  expect(urls.some((u) => u.includes('/api/v1/dashboard/execution'))).toBe(false)
  expect(urls.some(isScheduledAutomationPageRead)).toBe(false)
  expect(urls.some((u) => u.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
})

it('preserves manual priority and epoch-2 queued refreshes across an overlapping epoch-1 read', async () => {
  authSession.value = makeSignedInSession()
  let releaseFirstBoard!: () => void
  const firstBoardGate = new Promise<void>((resolve) => {
    releaseFirstBoard = resolve
  })
  let boardCalls = 0
  let asksCalls = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (isFeedBoardPostsQuery(url)) {
      boardCalls += 1
      if (boardCalls === 1) await firstBoardGate
      return Response.json({ data: { boardPosts: { posts: [] } } })
    }
    if (isKeeperAsksOpenRead(url)) {
      asksCalls += 1
      return Response.json({ data: gqlKeeperAsksListData([]) })
    }
    return Response.json({ posts: [], tasks: [], asks: [], status: 'ok', schedule_store_known: true, requests: [] })
  }))

  // Prime asks in resourceCache so an 'sse' read would hit cache while 'manual' bypasses it.
  await refreshNotifications('mount', { feeds: ['asks'] })
  expect(asksCalls).toBe(1)

  const epoch1Board = refreshNotifications('sse', { feeds: ['board'] })
  await Promise.resolve()

  // Advance sessionEpoch while epoch-1 board read is still in flight.
  sessionEpoch.value = sessionEpoch.peek() + 1
  // Enqueue a manual asks refresh in epoch 2, followed by an sse trigger that must not downgrade it.
  await refreshNotifications('manual', { feeds: ['asks'] })
  await refreshNotifications('sse', { feeds: ['asks'] })
  // Simulate install.ts async epoch reset microtask arriving after epoch 2 queued.
  resetNotificationEngine({ preserveCurrentEpochQueue: true })

  releaseFirstBoard()
  await epoch1Board
  await vi.waitFor(() => {
    expect(asksCalls).toBe(2)
  })
})

function isRuntimeAlertsRead(url: string): boolean {
  return url.includes('/api/v1/runtime/alerts')
}

const accountAlert = {
  kind: 'account_needs_person',
  scope_id: 'scope-a',
  runtime_ids: ['own_a.model'],
  cause: 'credential_rejected',
}

it('keeps the runtime alerts it last read through a failed read and tells no recovery', async () => {
  authSession.value = makeSignedInSession()
  const answers: Array<() => Response> = [
    () => Response.json({ instance_id: 'inst-1', alerts: [accountAlert] }),
    () => Response.json({ error: 'the authorization zone cannot say which Keepers are the operator\'s' }, { status: 503 }),
    () => Response.json({ instance_id: 'inst-1', alerts: [accountAlert] }),
  ]
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    if (isRuntimeAlertsRead(String(input))) return (answers.shift() ?? answers[answers.length - 1]!)()
    return Response.json({})
  }))
  const read = async () => {
    await refreshNotifications('manual', { feeds: ['runtime'] })
    return shellNotifications.value.map((item) => item.id)
  }
  expect(await read()).toEqual(['runtime:open:inst-1:account:scope-a'])
  expect(await read()).toEqual(['runtime:open:inst-1:account:scope-a'])
  expect(await read()).toEqual(['runtime:open:inst-1:account:scope-a'])
})

it('reads the runtime alerts again when the server says the list moved, inside the cache window', async () => {
  authSession.value = makeSignedInSession()
  const lists = [
    { instance_id: 'inst-1', alerts: [] },
    { instance_id: 'inst-1', alerts: [accountAlert] },
  ]
  let reads = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    if (!isRuntimeAlertsRead(String(input))) return Response.json({})
    const list = lists[Math.min(reads, lists.length - 1)]!
    reads += 1
    return Response.json(list)
  }))
  await refreshNotifications('sse', { feeds: ['runtime'] })
  expect(reads).toBe(1)
  // What the observer does with the server's `runtime_alerts` frame.
  resourceCache.invalidateTopics(['runtime_alerts'])
  await refreshNotifications('sse', { feeds: ['runtime'] })
  expect(reads).toBe(2)
  expect(shellNotifications.value.map((item) => item.title)).toEqual(['계정 확인 필요 · own_a.model'])
})

it('never reads the runtime alerts for a session that is not Admin', async () => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  const urls: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return Response.json({ instance_id: 'inst-1', alerts: [accountAlert] })
  }))
  await refreshNotifications('manual')
  expect(urls.some(isRuntimeAlertsRead)).toBe(false)
  expect(shellNotifications.value.filter((item) => item.kind === 'runtime')).toEqual([])
})
