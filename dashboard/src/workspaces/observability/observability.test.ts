import { act, fireEvent, render, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { setUiLang } from '../../lib/copy'
import { ROUTE } from '../../routes/paths'
import { currentRoute, navigate, resolveRoute } from '../../routes/router'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { TopBar } from '../../shell/top-bar'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { routed } from '../../test-support/routed-screen'
import { WORKSPACE_LOADERS } from '../registry'
import type { SubroutePreloadCause, WorkspaceViewProps } from '../types'
import { observabilityViews } from './subroutes'

// Load only the runtime code before timing interactions. Pulse tests below
// still start their own code and reads through the navigation entry.
await observabilityViews.runtime.preload()

// One read of each source the Pulse tab reads when it mounts: the Pulse
// bundle, the Keeper roster of the Quotas line and the verification loop.
const ONE_READ_OF_EACH_SOURCE = ['PulseDataShellQuery', 'KeepersApiRosterQuery', 'pulseTaskLoopQuery']

describe('the navigation that opens Pulse', () => {
  let operations: string[]

  beforeEach(() => {
    resetAuthStateForTests()
    resetTimeWindowForTests()
    resourceCache.clearAll()
    // The navigation has moved the page to Pulse when it preloads.
    navigate(ROUTE.pulse)
    operations = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const graphql = parseGraphqlRequest(input, init)
      if (graphql !== null) operations.push(graphql.op)
      const body = graphql === null ? {} : { data: null, errors: [{ message: 'no data in this test' }] }
      return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
    })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetAuthStateForTests()
  })

  const preload = (subroute: string, cause: SubroutePreloadCause = 'navigation') =>
    WORKSPACE_LOADERS.observability.preloadSubroute?.(subroute, cause)
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

  it('starts the reads of the Pulse tab with its code', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    await preload('pulse')
    await vi.waitFor(() => expect(operations).toEqual(expect.arrayContaining(ONE_READ_OF_EACH_SOURCE)))
  })

  it('loads only code when a pointer or the focus reaches a link to Pulse', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    await preload('pulse', 'link_reached')
    await settle()
    expect(operations).toEqual([])
  })

  it('starts no read when the navigation found the session still probed, though it is known before the module arrives', async () => {
    authSession.value = { kind: 'probing' }
    const preloaded = preload('pulse')
    authSession.value = makeSignedInSession({ role: 'admin' })
    await preloaded
    await settle()
    expect(operations).toEqual([])
  })

  it('starts no read for a session that changed while the module was on its way', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const preloaded = preload('pulse')
    bumpSessionEpoch()
    await preloaded
    await settle()
    expect(operations).toEqual([])
  })

  it('starts no read for a session that lost member access while the module was on its way', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const preloaded = preload('pulse')
    authSession.value = { kind: 'unavailable', reason: 'the server stopped answering' }
    await preloaded
    await settle()
    expect(operations).toEqual([])
  })

  it('starts no read when the user left Pulse while the module was on its way', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const preloaded = preload('pulse')
    navigate(ROUTE.workGoals)
    await preloaded
    await settle()
    expect(operations).toEqual([])
  })

  it('leaves the reads to an already mounted Pulse tab, then preloads again after leaving', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const [{ default: Workspace }] = await Promise.all([
      WORKSPACE_LOADERS.observability.load(),
      preload('pulse', 'link_reached'),
    ])
    const view = render(h(Workspace, { route: currentRoute.value, subroute: 'pulse', onNavigate: vi.fn(), onInspect: vi.fn() }))
    try {
      // A fast error is eligible for retry. A late navigation import must
      // not repeat all the reads the mounted tab has just finished.
      await act(async () => { await settle() })
      expect(operations).toEqual(expect.arrayContaining(ONE_READ_OF_EACH_SOURCE))
      const mounted = [...operations]
      await act(async () => {
        await preload('pulse')
        await settle()
      })
      expect(operations).toEqual(mounted)
    } finally {
      view.unmount()
    }
    operations.length = 0
    await preload('pulse')
    await vi.waitFor(() => expect(operations).toEqual(expect.arrayContaining(ONE_READ_OF_EACH_SOURCE)))
  })
})

describe('/observability/config under ObservabilityWorkspace', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    setUiLang('ko')
    document.documentElement.dataset.lang = 'ko'
    viewportWidth.value = 1280
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const graphql = parseGraphqlRequest(input, init)
      if (graphql?.op === 'dashboardRuntimeConfigRawQuery') {
        return new Response(JSON.stringify({
          data: {
            runtimeConfigRaw: {
              path: '/ws/runtime.toml',
              sourceRevision: 'a'.repeat(64),
              sourceText: '# runtime',
            },
          },
        }), { status: 200, headers: { 'content-type': 'application/json' } })
      }
      return new Response(JSON.stringify({ data: null, errors: [{ message: 'no data in this test' }] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetShellStateForTests()
    delete document.documentElement.dataset.lang
    setUiLang(null)
  })

  it('mounts RuntimeConfigTab and highlights 런타임 L1 and 설정 원문 L2 while keeping 4 L1 tabs', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    navigate(ROUTE.runtimeConfig)
    const { subroute } = currentRoute.peek()
    const { default: Workspace } = await WORKSPACE_LOADERS.observability.load()
    const view = render(
      h('div', {},
        h(TopBar, {}),
        routed<Omit<WorkspaceViewProps, 'route'>>(Workspace, {
          subroute,
          onNavigate: navigate,
          onInspect: vi.fn(),
        }),
      ),
    )
    try {
      const l1Tabs = [...view.container.querySelectorAll('.ap-subtab')]
      expect(l1Tabs.map((el) => el.getAttribute('data-subtab'))).toEqual(['pulse', 'quotas', 'model-lanes', 'sandboxes'])
      const runtimeTab = l1Tabs.find((el) => el.getAttribute('data-subtab') === 'model-lanes')!
      expect(runtimeTab.getAttribute('aria-current')).toBe('page')
      expect(runtimeTab.textContent).toContain('런타임')

      const configSeg = view.getByTestId('obs-l2-config') as HTMLButtonElement
      expect(configSeg.disabled).toBe(false)
      expect(configSeg.getAttribute('aria-checked')).toBe('true')
      expect(configSeg.textContent).toContain('설정 원문')

      const configTabs = await view.findByRole('radiogroup', { name: '런타임 설정' })
      expect(within(configTabs).getByRole('radio', { name: 'runtime.toml' }).getAttribute('aria-checked')).toBe('true')
      expect(within(configTabs).getByRole('radio', { name: '실시간 파라미터' }).getAttribute('aria-checked')).toBe('false')

      fireEvent.click(within(configTabs).getByRole('radio', { name: '실시간 파라미터' }))
      expect(currentRoute.peek()).toEqual(resolveRoute('/observability/config?section=params'))
      expect(await within(configTabs).findByRole('radio', { name: '실시간 파라미터', checked: true })).toBeTruthy()

      // Navigate without clicking the control. The address drives the selection too.
      act(() => navigate(ROUTE.runtimeConfig))
      expect(await within(configTabs).findByRole('radio', { name: 'runtime.toml', checked: true })).toBeTruthy()
    } finally {
      view.unmount()
    }
  })

  it('locks the 설정 원문 L2 segment for non-admin workers', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    navigate(ROUTE.runtimeLanes)
    const { default: Workspace } = await WORKSPACE_LOADERS.observability.load()
    const view = render(
      h(Workspace, {
        route: currentRoute.value,
        subroute: currentRoute.value.subroute,
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }),
    )
    try {
      const configSeg = view.getByTestId('obs-l2-config') as HTMLButtonElement
      expect(configSeg.disabled).toBe(true)
      expect(configSeg.textContent).toContain('설정 원문')
    } finally {
      view.unmount()
    }
  })
})
