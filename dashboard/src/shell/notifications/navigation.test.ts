import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import {
  observerConnected, observerLastEventId, resetObserverStateForTests, startObserverStream, stopObserverStream,
} from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { setDocumentHidden } from '../../test-support/document-hidden'
import {
  gqlKeeperAsksListData, gqlScheduleRequestFromRest, gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import { graphqlOperation } from '../../test-support/graphql-request'
import { resetNotificationEngine } from './engine'
import { NOTIFICATION_FEED_TTL_MS } from './feed'
import {
  installShellNotifications, NOTIFICATION_REFRESH_MS, NOTIFICATION_SSE_DEBOUNCE_MS, refreshShellNotifications,
} from './install'
import { clearShellNotifications, shellNotifications } from './store'

const schedules = 'ScheduledAutomationPageQuery'
const board = 'FeedBoardPostsQuery'
const runtime = '/api/v1/runtime/alerts'
const allFeeds = [board, 'FeedTasksQuery', 'KeeperAsksOpenQuery', schedules, runtime].sort()
const schedule = { schedule_id: 'daily', schedule_instance_id: 'run-1', status: 'scheduled' }
const lastWake = { attempt_id: 'a1', status: 'succeeded', finished_at: 1_796_960_000 }
const post = {
  id: btoa('BoardPost:p1'), postId: 'p1', title: '회의', author: 'sangsu', replyCount: 0,
  createdAtIso: '2026-12-11T06:00:00.000Z', postKind: 'HUMAN',
}
const reconnectMs = 2 * NOTIFICATION_SSE_DEBOUNCE_MS
const streamFetch = vi.fn<typeof globalThis.fetch>()
const reads: string[] = []
let delivered: boolean
let boardGate: Promise<void> | null
let source: ReadableStreamDefaultController<Uint8Array>
let done: Promise<void>
let stop: (() => void) | null

function channel(replay: 'fresh' | 'resumed'): Response {
  const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller } })
  return new Response(body, { headers: { ...observerHeaders, 'x-masc-sse-replay': replay } })
}

beforeEach(async () => {
  vi.useFakeTimers()
  resetAuthStateForTests()
  resetObserverStateForTests()
  delivered = false
  boardGate = null
  reads.length = 0
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const op = graphqlOperation(input, init)
      ?? new URL(input instanceof Request ? input.url : input, 'http://dashboard.test').pathname
    reads.push(op)
    switch (op) {
      case schedules: {
        const row = gqlScheduleRequestFromRest(delivered ? { ...schedule, last_wake: lastWake } : schedule)
        return Response.json({ data: gqlScheduledAutomationPageData([row]) })
      }
      case board:
        if (boardGate) await boardGate
        return Response.json({ data: { boardPosts: {
          edges: delivered ? [{ node: post }] : [], unreadableSources: [],
        } } })
      case 'FeedTasksQuery':
        return Response.json({ data: { tasks: { __typename: 'TasksSnapshot', currentTasks: [] } } })
      case 'KeeperAsksOpenQuery':
        return Response.json({ data: gqlKeeperAsksListData([]) })
      case runtime:
        return Response.json({ instance_id: 'workspace', alerts: [] })
      default:
        throw new Error(`Unexpected notification request ${op}`)
    }
  })
  // On a reload the shell installs while probing, then primes the signed-in owner's feeds.
  stop = installShellNotifications()
  authSession.value = makeSignedInSession()
  streamFetch.mockReset().mockResolvedValueOnce(channel('fresh'))
  done = startObserverStream({ fetchImpl: streamFetch, reconnectBaseDelayMs: reconnectMs })
  await vi.advanceTimersByTimeAsync(0)
  expect(observerConnected.peek()).toBe(true)
  await refreshShellNotifications('mount')
  expect(reads.sort()).toEqual(allFeeds)
  reads.length = 0
  delivered = true
  // A fresh cache would mask a stray request in the departing document.
  await vi.advanceTimersByTimeAsync(NOTIFICATION_FEED_TTL_MS + 1)
})

afterEach(async () => {
  stopObserverStream()
  await done
  stop?.()
  setDocumentHidden(false)
  resetObserverStateForTests()
  resetNotificationEngine()
  clearShellNotifications()
  resourceCache.clearAll()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

async function notify(...topics: string[]): Promise<void> {
  const frames = topics.map((topic, index) => {
    const data = JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic })
    return `id: ${index + 1}\nevent: message\ndata: ${data}\n\n`
  })
  source.enqueue(new TextEncoder().encode(frames.join('')))
  await vi.advanceTimersByTimeAsync(NOTIFICATION_SSE_DEBOUNCE_MS - 1)
  expect(observerLastEventId.peek()).toBe(String(topics.length))
  expect(reads).toEqual([])
}

it('holds a pending observer burst past stream teardown and reads only its feeds on restore', async () => {
  await notify('scheduled_automation', 'board', 'scheduled_automation')
  window.dispatchEvent(new Event('beforeunload'))
  source.close()
  await done
  await vi.advanceTimersByTimeAsync(NOTIFICATION_SSE_DEBOUNCE_MS)
  expect(reads).toEqual([])
  window.dispatchEvent(Object.assign(new Event('pagehide'), { persisted: true }))
  window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
  await vi.advanceTimersByTimeAsync(0)
  expect(reads.sort()).toEqual([board, schedules])
  expect(shellNotifications.peek().map(item => item.id).sort()).toEqual([
    'board:post:p1', 'schedule:run:run-1:a1:delivered',
  ])
})

it.each(['heartbeat', 'reconnect', 'keydown'])('continues a cancelled departure after %s', async activity => {
  await notify('scheduled_automation')
  window.dispatchEvent(new Event('beforeunload'))
  await vi.advanceTimersByTimeAsync(NOTIFICATION_SSE_DEBOUNCE_MS)
  expect(reads).toEqual([])
  if (activity === 'reconnect') {
    source.close()
    await done
    streamFetch.mockResolvedValueOnce(channel('resumed'))
    await vi.advanceTimersByTimeAsync(reconnectMs)
    expect(observerConnected.peek()).toBe(true)
  } else if (activity === 'heartbeat') {
    source.enqueue(new TextEncoder().encode(': alive\n\n'))
  } else {
    window.dispatchEvent(new Event('keydown'))
  }
  await vi.advanceTimersByTimeAsync(0)
  expect(reads).toEqual([schedules])
})

it('continues to notify a background tab that stayed on the same document', async () => {
  setDocumentHidden(true)
  await notify('board')
  await vi.advanceTimersByTimeAsync(NOTIFICATION_SSE_DEBOUNCE_MS)
  expect(reads).toEqual([board])
  expect(shellNotifications.peek().map(item => item.id)).toEqual(['board:post:p1'])
})

it('holds periodic reads after pagehide even with a late heartbeat and resumes all feeds once', async () => {
  window.dispatchEvent(new Event('pagehide'))
  await vi.advanceTimersByTimeAsync(NOTIFICATION_REFRESH_MS)
  source.enqueue(new TextEncoder().encode(': alive\n\n'))
  await vi.advanceTimersByTimeAsync(0)
  expect(reads).toEqual([])
  window.dispatchEvent(new Event('pageshow'))
  window.dispatchEvent(new Event('pageshow'))
  await vi.advanceTimersByTimeAsync(0)
  expect(reads.sort()).toEqual(allFeeds)
})

it.each(['restored', 'unmounted'])('starts no follow-up while leaving and honours a %s shell', async state => {
  let release!: () => void
  boardGate = new Promise<void>(resolve => { release = resolve })
  const first = refreshShellNotifications('manual', { feeds: ['board'] })
  await vi.advanceTimersByTimeAsync(0)
  expect(reads).toEqual([board])
  await refreshShellNotifications('sse', { feeds: ['schedules'] })
  window.dispatchEvent(new Event('beforeunload'))
  if (state === 'unmounted') {
    stop?.()
    stop = null
  }
  release()
  await first
  await vi.advanceTimersByTimeAsync(0)
  expect(reads).toEqual([board])
  window.dispatchEvent(new Event('pageshow'))
  await vi.advanceTimersByTimeAsync(0)
  if (state === 'restored') {
    expect(reads).toEqual([board, schedules])
  } else {
    await refreshShellNotifications('manual', { feeds: ['tasks'] })
    expect(reads).toEqual([board, 'FeedTasksQuery'])
  }
})

it('forgets the previous account’s deferred reads when the session changes', async () => {
  await notify('scheduled_automation')
  window.dispatchEvent(new Event('beforeunload'))
  await vi.advanceTimersByTimeAsync(NOTIFICATION_SSE_DEBOUNCE_MS)
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ accountId: 'other', role: 'worker' })
  window.dispatchEvent(new Event('pageshow'))
  await vi.advanceTimersByTimeAsync(0)
  expect(reads).toEqual([])
  await refreshShellNotifications('manual', { feeds: ['board', 'runtime'] })
  expect(reads).toEqual([board])
})
