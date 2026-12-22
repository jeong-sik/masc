// @vitest-environment happy-dom
import { act, cleanup, fireEvent, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observerConnected, resetObserverStateForTests, startObserverStream } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import { renderInShell as render } from '../../test-support/relay-shell'
import { routed } from '../../test-support/routed-screen'
import { WorkWorkspace } from './index'
import { executionKey, loadTaskSources, planningKey } from './task-sources'

const tab = vi.hoisted(() => {
  let open!: () => void
  const ready = new Promise<void>(resolve => { open = resolve })
  return { ready, open }
})
vi.mock('./tasks-tab', async importOriginal => {
  await tab.ready
  return importOriginal()
})

const ZERO_BACKLOG = { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 }

function isPlanningQuery(url: string): boolean {
  return url.startsWith('/graphql') && url.includes('operationName=TaskSourcesPlanningQuery')
}

function isTasksQuery(url: string): boolean {
  return url.startsWith('/graphql') && url.includes('operationName=TaskSourcesExecutionQuery')
}

function gqlTaskRow(id: string, title: string, status: 'todo' | 'in_progress') {
  return {
    id: btoa(`Task:${id}`),
    taskId: id,
    title,
    description: '',
    priority: 2,
    createdAt: '',
    lastTransitionAt: '',
    goalId: null,
    lifecycle: status === 'in_progress'
      ? { __typename: 'TaskInProgress', assignee: 'worker' }
      : { __typename: 'TaskTodo', todo: true },
    unansweredRejection: null,
    flawRejections: [],
    handoff: null,
  }
}

function gqlTasksPayload(currentTasks: readonly unknown[] = []) {
  return {
    data: {
      tasks: {
        __typename: 'TasksSnapshot',
        currentTasks,
        backlog: ZERO_BACKLOG,
      },
    },
  }
}

afterEach(() => {
  cleanup()
  tab.open()
  resetObserverStateForTests()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  resourceCache.clearAll()
  vi.unstubAllGlobals()
})

it('loads the selected Task rows before the tab, and never adopts a retired session response', async () => {
  resetRouterForTests('/work/tasks')
  authSession.value = makeSignedInSession({ role: 'worker', workspaceId: 'first' })
  const calls: { url: string; signal: AbortSignal | null; answer: (title: string) => void }[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    if (url === '/api/v1/auth/events') return new Response(new ReadableStream(), { headers: observerHeaders })
    if (isPlanningQuery(url)) {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (isTasksQuery(url)) {
      return new Promise<Response>(resolve => calls.push({
        url,
        signal: init?.signal ?? null,
        answer: title => resolve(Response.json(gqlTasksPayload([gqlTaskRow('task-1', title, 'in_progress')]))),
      }))
    }
    return Response.json({ tasks: [], goals: [], items: [], schedules: [] })
  }))
  void startObserverStream()
  await waitFor(() => expect(observerConnected.peek()).toBe(true))
  const view = render(routed(WorkWorkspace, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn() }))
  await waitFor(() => expect(calls).toHaveLength(1))
  expect(view.container.querySelector('.md-master')).toBeNull()
  await act(async () => {
    authSession.value = makeSignedInSession({ role: 'worker', workspaceId: 'second' })
    bumpSessionEpoch()
    tab.open()
  })
  await waitFor(() => expect(calls).toHaveLength(2))
  expect(calls[0]!.signal?.aborted).toBe(true)
  await act(async () => {
    calls[1]!.answer('Current workspace row')
    calls[0]!.answer('Retired workspace row')
  })
  await waitFor(() => expect(view.container.textContent).toContain('Current workspace row'))
  expect(view.container.textContent).not.toContain('Retired workspace row')
  expect(calls).toHaveLength(2)
  expect(calls.every(call => isTasksQuery(call.url))).toBe(true)
})

it.each([
  { planning: 503, execution: 400, onRetry: 200, expected: [2, 1], final: ['value', 'failed'] },
  { planning: 403, execution: 503, onRetry: 200, expected: [1, 2], final: ['failed', 'value'] },
  { planning: 200, execution: 200, onRetry: 200, expected: [1, 1], final: ['value', 'value'] },
  { planning: 200, execution: 503, onRetry: 503, expected: [1, 2], final: ['value', 'failed'] },
])('retries each earlier read only when its failure was retryable ($planning, $execution)', async ({ planning, execution, onRetry, expected, final }) => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  resetRouterForTests('/work/tasks')
  tab.open()
  const { TasksTab } = await import('./tasks-tab')
  const reads: [number, number] = [0, 0]
  const initial: [number, number] = [planning, execution]
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    const index = isPlanningQuery(url) ? 0 : isTasksQuery(url) ? 1 : null
    if (index === null) return Response.json({ items: [], schedules: [] })
    reads[index]++
    const status = reads[index] === 1 ? initial[index] : onRetry
    const okBody = index === 0 ? { data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } } : gqlTasksPayload()
    return Response.json(status === 200 ? okBody : { error: 'Fixture failure' }, { status })
  }))
  await loadTaskSources('mount')
  expect(reads).toEqual([1, 1])
  render(routed(TasksTab, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn(), readsOwnedByWorkspace: true }))
  await waitFor(() => expect([resourceCache.peek(planningKey)?.kind, resourceCache.peek(executionKey)?.kind]).toEqual(final))
  expect(reads).toEqual(expected)
})

// The tab opens on Active. With nothing chosen, the detail shows a row the
// list shows: the first task of the read is one the chip leaves out.
it('opens on the tasks in progress, and the detail shows a row the list shows', async () => {
  tab.open()
  resetRouterForTests('/work/tasks')
  authSession.value = makeSignedInSession({ role: 'worker', workspaceId: 'first' })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    if (url === '/api/v1/auth/events') return new Response(new ReadableStream(), { headers: observerHeaders })
    if (isPlanningQuery(url)) {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (isTasksQuery(url)) {
      return Response.json(gqlTasksPayload([
        gqlTaskRow('task-1', 'Row nobody took', 'todo'),
        gqlTaskRow('task-2', 'Row in progress', 'in_progress'),
      ]))
    }
    return Response.json({ tasks: [], goals: [], items: [], schedules: [] })
  }))
  void startObserverStream()
  await waitFor(() => expect(observerConnected.peek()).toBe(true))
  const view = render(routed(WorkWorkspace, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn() }))
  await waitFor(() => expect(view.container.textContent).toContain('Row in progress'))
  expect(view.container.textContent).not.toContain('Row nobody took')
})

it('keeps a read still running when the tab opens and leaves a later failure visible', async () => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  resetRouterForTests('/work/tasks')
  tab.open()
  const { TasksTab } = await import('./tasks-tab')
  let finish!: (response: Response) => void
  let reads = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (isPlanningQuery(url)) {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (isTasksQuery(url)) {
      reads++
      return new Promise<Response>(resolve => { finish = resolve })
    }
    return Response.json({ tasks: [], goals: [], items: [], schedules: [] })
  }))
  const earlier = loadTaskSources('mount')
  await waitFor(() => expect(reads).toBe(1))
  const view = render(routed(TasksTab, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn(), readsOwnedByWorkspace: true }))
  await act(async () => {
    finish(Response.json({ error: 'Failure after mount' }, { status: 503 }))
    await earlier
  })
  await waitFor(() => expect(view.container.textContent).toContain('Failure after mount'))
  expect(reads).toBe(1)
})

/** Opens Work > schedules on [route] with an empty schedule ledger; `pages` collects the schedule page variables asked for. */
async function openScheduleScreen(route: string) {
  tab.open()
  resetRouterForTests(route)
  authSession.value = makeSignedInSession({ role: 'worker', workspaceId: 'first' })
  const pages: Array<{ activeOnly: unknown; payloadTarget: unknown; cursor: unknown }> = []
  const urls: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    urls.push(url)
    if (url === '/api/v1/auth/events') return new Response(new ReadableStream(), { headers: observerHeaders })
    const parsed = parseGraphqlRequest(input, init)
    if (parsed?.op === 'ScheduledAutomationPageQuery') {
      pages.push({
        activeOnly: parsed.vars.activeOnly,
        payloadTarget: parsed.vars.payloadTarget,
        cursor: parsed.vars.cursor,
      })
      return Response.json({
        data: gqlScheduledAutomationPageData([], {
          activeOnlySelector: Boolean(parsed.vars.activeOnly),
          payloadTargetSelector: typeof parsed.vars.payloadTarget === 'string' ? parsed.vars.payloadTarget : null,
          requestCount: 0,
        }),
      })
    }
    return Response.json({ tasks: [], goals: [], items: [], schedules: [] })
  }))
  void startObserverStream()
  await waitFor(() => expect(observerConnected.peek()).toBe(true))
  const view = render(routed(WorkWorkspace, { subroute: currentRoute.value.subroute, onNavigate: navigate, onInspect: vi.fn() }))
  const pressed = () => [...view.container.querySelectorAll('.wk-chip[aria-pressed="true"]')].map((node) => node.textContent?.trim())
  const keeper = () => view.container.querySelector<HTMLSelectElement>('.wk-schedule-keeper')?.value
  return { view, pages, urls, pressed, keeper }
}

// The Keeper Config card links here for the schedules it does not list: the
// finished and cancelled ones of that Keeper.
it("lists a Keeper's whole schedule history when the route names it", async () => {
  const { pages, urls, pressed, keeper } = await openScheduleScreen(scheduleHistoryRoute('acme-clerk'))

  await waitFor(() => expect(pages).toContainEqual({
    activeOnly: false,
    payloadTarget: 'keeper:acme-clerk',
    cursor: null,
  }))
  expect(new Set(pages.map((p) => JSON.stringify(p)))).toEqual(new Set([
    JSON.stringify({ activeOnly: false, payloadTarget: 'keeper:acme-clerk', cursor: null }),
  ]))
  expect(urls.some((u) => u.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
  await waitFor(() => expect(keeper()).toBe('acme-clerk'))
  expect(pressed()).toContain('전체 이력')
  expect(pressed()).not.toContain('활성만')
})

it('starts from the scope its route names again when the route comes back to it', async () => {
  const { view, pressed, keeper } = await openScheduleScreen(scheduleHistoryRoute('acme-clerk'))
  await waitFor(() => expect(pressed()).toContain('전체 이력'))

  // The tab's own choice under this route.
  const activeOnly = [...view.container.querySelectorAll<HTMLButtonElement>('.wk-chip')].find((node) => node.textContent?.trim() === '활성만')
  if (!activeOnly) throw new Error('no chip labelled 활성만')
  fireEvent.click(activeOnly)
  await waitFor(() => expect(pressed()).toContain('활성만'))

  act(() => { navigate('/work/tasks?view=schedules') })
  await waitFor(() => expect(keeper()).toBe(''))
  act(() => { navigate(scheduleHistoryRoute('acme-clerk')) })
  await waitFor(() => expect(keeper()).toBe('acme-clerk'))
  expect(pressed()).toContain('전체 이력')
  expect(pressed()).not.toContain('활성만')
})
