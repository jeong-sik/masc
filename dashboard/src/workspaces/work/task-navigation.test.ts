// @vitest-environment happy-dom
import { act, cleanup, render, waitFor } from '@testing-library/preact'
import { h } from 'preact'
import { afterEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observerConnected, resetObserverStateForTests, startObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { WorkWorkspace } from './index'

const tab = vi.hoisted(() => {
  let open!: () => void
  const ready = new Promise<void>(resolve => { open = resolve })
  return { ready, open }
})
vi.mock('./tasks-tab', async importOriginal => {
  await tab.ready
  return importOriginal()
})

afterEach(() => {
  cleanup()
  tab.open()
  resetObserverStateForTests()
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
    if (url.startsWith('/api/v1/dashboard/execution?')) {
      return new Promise<Response>(resolve => calls.push({
        url,
        signal: init?.signal ?? null,
        answer: title => resolve(Response.json({ tasks: [{ id: 'task-1', title, status: 'Todo' }] })),
      }))
    }
    return Response.json({ tasks: [], goals: [], items: [], schedules: [] })
  }))
  void startObserverStream()
  await waitFor(() => expect(observerConnected.peek()).toBe(true))
  const view = render(h(WorkWorkspace, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn() }))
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
  expect(calls.map(call => call.url)).toEqual(Array(2).fill('/api/v1/dashboard/execution?light=true&view=tasks'))
})
