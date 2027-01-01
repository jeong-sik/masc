import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { decodePackagePreview } from './addon-attach'
import { attachedWorker, detachedWorker, observeQueued, restartQueued } from './addon-worker-receipt'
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

describe('worker acknowledgements', () => {
  const worker = makeUndeclaredWorker('worker-a', 'Worker A')
  const live = { ...worker, lifecycle: worker.phase }
  const detached = {
    ...worker, phase: { kind: 'detached' },
    lifecycle: { kind: 'detached', release: { kind: 'never_created' } },
    declaration: { outcome: 'not_declared' },
  }

  it('checks what ran against the reviewed package, run and binding', () => {
    const preview = decodePackagePreview({
      manifest_path: '/pkg/lane.toml', execution_revision: 'e'.repeat(64),
      package: { id: worker.addon_id, revision: worker.revision, title: worker.title, binding_schema: null },
      impact: { complete: true, items: [] }, execution: { kind: 'host_process' },
    })
    const read = attachedWorker(preview, worker.run_id, { sources: [], limit: 0 })
    const launched = { ...live, ...preview, incarnation: worker.instance_id, binding: { limit: 0, sources: [] } }
    expect(read(launched, 200)).toBe(worker.instance_id)
    expect(() => read({ instance_id: 'someone-else' }, 200)).toThrow()
    expect(() => read({ instance: launched }, 200)).toThrow()
    for (const mismatch of [{ run_id: 'elsewhere' }, { addon_id: 'other' }, { manifest_path: '/elsewhere' },
      { execution_revision: 'old' }, { binding: { sources: [] } }, { incarnation: 'someone-else' }]) {
      expect(() => read({ ...launched, ...mismatch }, 200)).toThrow()
    }
  })

  it('requires a recorded wake or restart for that instance and declaration', () => {
    const readWake = observeQueued(worker)
    const wake = { ...live, observation_pending: true }
    expect(() => readWake(wake, 200)).not.toThrow()
    expect(() => readWake({ ...wake, observation_pending: false }, 200)).toThrow()
    expect(() => readWake({ ...wake, instance_id: 'other' }, 200)).toThrow()
    const configuration = { id: 'observer', revision: '1', source_path: '/a.toml' }
    const restart = { ...live, configuration, restart_request: { requested_at: 10, held_by: 'missing image' } }
    const readRestart = restartQueued(restart)
    expect(readRestart(restart, 200)).toEqual({ requestedAt: 10, heldBy: 'missing image' })
    expect(() => readRestart({ ...restart, restart_request: null }, 200)).toThrow()
    expect(() => readRestart({ ...restart, configuration: { ...configuration, revision: '2' } }, 200)).toThrow()
    expect(() => readRestart({ ...restart, incarnation: 'other' }, 200)).toThrow()
  })

  it('waits for the terminal release and a known declaration outcome', () => {
    const read = detachedWorker(worker)
    expect(read(detached, 200)).toBeNull()
    expect(() => read(detached, 202)).toThrow()
    for (const mismatch of [{ phase: { kind: 'detaching' } }, { lifecycle: { kind: 'detached' } },
      { lifecycle: { kind: 'detached', release: { kind: 'native_released', instance_id: 'other', installation_id: 'a' } } },
      { declaration: {} }, { declaration: { outcome: 'kept', reason: 'unknown' } },
      { error: 'failed' }, { ok: 'no' }, { success: false }, { error_code: 'denied' }]) {
      expect(() => read({ ...detached, ...mismatch }, 200)).toThrow()
    }
    expect(read({ ...detached, declaration: { outcome: 'kept', reason: 'changed_during_cleanup' } }, 200))
      .toContain('파일은 유지')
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

  it.each(['worker-a', 'worker-b'])('keeps the unconfirmed result for %s when the other detach succeeds later', async (failedId) => {
    const otherId = failedId === 'worker-a' ? 'worker-b' : 'worker-a'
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

    // The second POST may lose its answer first. Its warning belongs to that worker.
    await act(async () => {
      pendingDetach.get(failedId)!(json({ error: 'detach failed' }, 500))
    })
    const warning = `${failedId} 종료 결과를 확인하지 못했습니다`
    await waitFor(() => expect(container.textContent).toContain(warning))
    expect(container.textContent).toContain('detach failed')
    fireEvent.click(moduleBtn(failedId)!)
    await waitFor(() => expect(openAdvancedAndGetDetachBtn().disabled).toBe(false))
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('false')

    fireEvent.click(moduleBtn(otherId)!)
    expect(openAdvancedAndGetDetachBtn().disabled).toBe(true)
    expect(openAdvancedAndGetDetachBtn().getAttribute('aria-busy')).toBe('true')
    await act(async () => {
      pendingDetach.get(otherId)!(json({
        ...rack.instances.find(row => row.instance_id === otherId), phase: { kind: 'detached' },
        lifecycle: { kind: 'detached', release: { kind: 'released', container_id: null, engine: { kind: 'docker', id: 'engine' } } },
        declaration: { outcome: 'not_declared' },
      }))
    })
    await waitFor(() => expect(openAdvancedAndGetDetachBtn().disabled).toBe(false))
    expect(detachPosts).toEqual(['worker-a', 'worker-b'])
    expect(shellToasts.peek().filter(toast => toast.tone === 'success').map(toast => toast.message))
      .toEqual([`${otherId} 연결을 해제했습니다.`])
    expect(container.textContent).toContain(warning)
    fireEvent.click(screen.getByRole('button', { name: `${failedId} 안내 닫기` }))
    expect(container.textContent).not.toContain(warning)
  })

  it('rechecks the rack after a mismatched release and never repeats the POST', async () => {
    const instance = makeUndeclaredWorker('worker-a', 'Worker A')
    let posts = 0
    let readsAfter = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        if (posts > 0) readsAfter++
        return json(laneAddonsRelayData({ configuration: null, instances: [instance], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        return json({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/detach')) {
        posts++
        return json({
          ...instance, incarnation: 'other', phase: { kind: 'detached' },
          lifecycle: { kind: 'detached', release: { kind: 'never_created' } },
          declaration: { outcome: 'not_declared' },
        })
      }
      return json({})
    }) as typeof fetch
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const moduleBtn = () => container.querySelector<HTMLButtonElement>('button.rack-module[data-instance-id="worker-a"]')
    await waitFor(() => expect(moduleBtn()).not.toBeNull())
    fireEvent.click(moduleBtn()!)
    const details = container.querySelector<HTMLDetailsElement>('details.la-more')
    if (details) details.open = true
    fireEvent.click(await screen.findByRole('button', { name: '지금 종료' }))
    await waitFor(() => expect(container.textContent).toContain('worker-a 종료 결과를 확인하지 못했습니다'))
    await waitFor(() => expect(readsAfter).toBeGreaterThan(0))
    expect(shellToasts.peek().some(toast => toast.tone === 'success')).toBe(false)
    expect(posts).toBe(1)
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
