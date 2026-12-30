import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { attachedInstanceId } from './addon-detach'
import { AddonsTab } from './addons-tab'

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

const makeUndeclaredWorker = (id: string, title: string) => ({
  instance_id: id,
  addon_id: 'custom-worker',
  title,
  revision: 'a'.repeat(64),
  incarnation: `inc-${id}`,
  run_id: `run-${id}`,
  runtime_presence: 'live',
  stopping: false,
  phase: { kind: 'attached' },
  observation_seq: 1,
  rows_count: 0,
  action_schema: null,
  configuration: null,
})

describe('attachedInstanceId', () => {
  it('reads the new instance out of an attach response', () => {
    expect(attachedInstanceId({ instance_id: 'new-1' })).toBe('new-1')
    expect(attachedInstanceId({ instance: { instance_id: 'new-2' } })).toBe('new-2')
    expect(attachedInstanceId({})).toBeNull()
    expect(attachedInstanceId(null)).toBeNull()
  })
})

describe('AddonsTab per-addon detach & observe busy scoping', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(() => () => {})
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it('scopes handleDetach busy state per-addon, prevents repeated Enter, and cleans up only the failing addon', async () => {
    const rack = {
      configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
      instances: [
        makeUndeclaredWorker('worker-a', 'Worker A'),
        makeUndeclaredWorker('worker-b', 'Worker B'),
      ],
      rows: [],
      coverage: [],
    }
    const pendingDetach = new Map<string, (resp: Response) => void>()
    const detachPosts: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(rack))
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        return json({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/detach')) {
        const body = JSON.parse(String(init?.body)) as { instance_id: string }
        detachPosts.push(body.instance_id)
        return await new Promise<Response>((resolve) => {
          pendingDetach.set(body.instance_id, resolve)
        })
      }
      return json({})
    }) as typeof fetch

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)

    const moduleBtn = (id: string) => container.querySelector<HTMLButtonElement>(`button.rack-module[data-instance-id="${id}"]`)
    await waitFor(() => expect(moduleBtn('worker-a')).not.toBeNull())
    expect(moduleBtn('worker-b')).not.toBeNull()

    const openAdvancedAndGetDetachBtn = () => {
      const details = container.querySelector<HTMLDetailsElement>('details.la-more')
      if (details && !details.open) details.open = true
      return screen.getByRole<HTMLButtonElement>('button', { name: /지금 종료|종료하는 중…/ })
    }

    // Select worker-a and confirm repeated Enter is prevented on 지금 종료.
    fireEvent.click(moduleBtn('worker-a')!)
    const detachA = openAdvancedAndGetDetachBtn()
    const repeatedEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    detachA.dispatchEvent(repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)

    // Start detaching worker-a; double-clicking synchronously sends only one POST.
    fireEvent.click(detachA)
    fireEvent.click(detachA)
    await waitFor(() => expect(pendingDetach.has('worker-a')).toBe(true))
    expect(detachPosts).toEqual(['worker-a'])
    expect(openAdvancedAndGetDetachBtn().disabled).toBe(true)
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('true')

    // Switch to worker-b while worker-a is detaching: worker-b stays actionable.
    fireEvent.click(moduleBtn('worker-b')!)
    const detachB = openAdvancedAndGetDetachBtn()
    expect(detachB.disabled).toBe(false)
    expect(detachB.getAttribute('aria-busy')).toBe('false')

    // Start detaching worker-b as well.
    fireEvent.click(detachB)
    await waitFor(() => expect(pendingDetach.has('worker-b')).toBe(true))
    expect(openAdvancedAndGetDetachBtn().disabled).toBe(true)
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('true')

    // Fail worker-a: cleans up only worker-a, keeping worker-b busy.
    await act(async () => {
      pendingDetach.get('worker-a')!(json({ error: 'detach failed' }, 500))
    })
    await waitFor(() => expect(container.textContent).toContain('detach failed'))
    expect(openAdvancedAndGetDetachBtn().disabled).toBe(true)
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('true')

    // Switching back to worker-a confirms worker-a is re-enabled after its failure.
    fireEvent.click(moduleBtn('worker-a')!)
    expect(openAdvancedAndGetDetachBtn().disabled).toBe(false)
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('false')

    // Complete worker-b cleanly.
    fireEvent.click(moduleBtn('worker-b')!)
    await act(async () => {
      pendingDetach.get('worker-b')!(json({ ok: true }))
    })
    await waitFor(() => expect(openAdvancedAndGetDetachBtn().disabled).toBe(false))
    expect(detachPosts).toEqual(['worker-a', 'worker-b'])
  })

  it.each(['attached', 'failed'])('only sends one observation at a time for a %s worker', async (phase) => {
    const instance = makeUndeclaredWorker('worker-a', 'Worker A')
    const rack = {
      configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
      instances: [phase === 'attached' ? instance : {
        ...instance, phase: { kind: phase }, observation_seq: 0,
        host_requests: { cycles: 0, waiting_complete: false, can_retry_binding: true, waiting: [] },
      }],
      rows: [],
      coverage: [],
    }
    let finishObserve: ((resp: Response) => void) | null = null
    const observePosts: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(rack))
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        return json({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/observe')) {
        const body = JSON.parse(String(init?.body)) as { instance_id: string }
        observePosts.push(body.instance_id)
        return await new Promise<Response>((resolve) => {
          finishObserve = resolve
        })
      }
      return json({})
    }) as typeof fetch

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)

    const moduleBtn = () => container.querySelector<HTMLButtonElement>('button.rack-module[data-instance-id="worker-a"]')
    await waitFor(() => expect(moduleBtn()).not.toBeNull())
    fireEvent.click(moduleBtn()!)

    const observeBtn = () => screen.getByRole<HTMLButtonElement>('button', {
      name: phase === 'attached' ? /상태 갱신|갱신하는 중…/ : /관측 다시 요청|관측 요청 중…/,
    })
    await waitFor(() => expect(observeBtn()).toBeTruthy())
    if (phase === 'failed') {
      await act(async () => { fireEvent.click(screen.getByRole('button', { name: '요청 상태 다시 불러오기' })) })
      expect(observePosts).toEqual([])
    }

    // Synchronous double-click fires only one observe POST.
    fireEvent.click(observeBtn())
    fireEvent.click(observeBtn())
    await waitFor(() => expect(finishObserve).not.toBeNull())
    expect(observePosts).toEqual(['worker-a'])
    expect(observeBtn().disabled).toBe(true)
    expect(observeBtn().getAttribute('aria-busy')).toBe('true')
    if (phase === 'failed') expect(observeBtn().textContent).toContain('관측 요청 중')

    await act(async () => {
      finishObserve!(json({ error: 'observe timeout' }, 503))
    })
    await waitFor(() => expect(observeBtn().disabled).toBe(false))
    expect(observeBtn().getAttribute('aria-busy')).toBe('false')
    if (phase === 'failed') expect(observeBtn().textContent).toContain('관측 다시 요청')
    expect(observePosts).toEqual(['worker-a'])
  })
})
