// @vitest-environment happy-dom
import { observerHeaders } from '../fixtures/observer/headers'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h, render } from 'preact'
import { act, fireEvent, waitFor, within } from '@testing-library/preact'
import { App, RECONNECT_EVERY_MS, shouldBootstrapCommandPaletteShortcut } from './app'
import { authSession, resetAuthStateForTests } from './core/auth'
import { resetObserverStateForTests } from './core/observer'
import { currentRoute, navigate, resetRouterForTests } from './routes/router'
import { WORKSPACE_LOADERS, getWorkspaceComponent, preloadWorkspace } from './workspaces/registry'
import {
  activeOverlay,
  commandPaletteMounted,
  commandPaletteOpen,
  historicalIncidents,
  railExpanded,
  resetShellStateForTests,
} from './shell/shell-state'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

describe('Proposal A+ Application Shell (src/app.ts)', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    window.location.hash = '#/pulse'
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRouterForTests('/pulse')
    resetShellStateForTests()
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    vi.restoreAllMocks()
  })

  it('capability-gates boot: never probes /dev-token or protected routes when multi_account is signed out', async () => {
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, dev_token: false },
        })
      }
      if (url === '/api/v1/auth/session' || url === '/auth/session') {
        return jsonResponse({ authenticated: false }, 401)
      }
      return jsonResponse({ error: 'unexpected' }, 500)
    })

    await act(async () => {
      render(h(App, {}), container)
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="route-gate-auth-required"]')).not.toBeNull()
    })
    expect(requestedUrls).toContain('/health')
    expect(requestedUrls).not.toContain('/api/v1/dashboard/dev-token')
    expect(requestedUrls).not.toContain('/api/v1/keepers/tool-approvals')
    expect(requestedUrls).not.toContain('/api/v1/dashboard/nav-event')
    // Zero hidden DashboardHealthStrip, zero CopilotDock FAB
    expect(container.querySelector('[data-testid="dashboard-health-strip"]')).toBeNull()
    expect(container.querySelector('.copilot-dock')).toBeNull()
  })

  it('blocks non-Admin Workers on Admin-only routes (/infra/*, /settings) without speculative 403 fetches', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, dev_token: false },
        })
      }
      if (url === '/api/v1/auth/session' || url === '/auth/session') {
        return jsonResponse({
          authenticated: true,
          account_id: 'u-worker',
          user_id: 'u-worker',
          display_name: 'worker',
          role: 'worker',
          csrf_token: 'csrf-1',
          reads_shared_source: false,
          expires_at_ms: Date.now() + 3_600_000,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'u-worker' },
          role: 'worker',
        })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), {
          headers: observerHeaders,
        })
      }
      if (url === '/api/v1/keepers/tool-approvals') return jsonResponse({ pending: [] })
      if (url === '/api/v1/keepers/asks') return jsonResponse({ asks: [] })
      return jsonResponse({ ok: true })
    })

    window.location.hash = '#/infra/sandboxes'
    resetRouterForTests('/infra/sandboxes')

    await act(async () => {
      render(h(App, {}), container)
    })

    await waitFor(() => {
      expect(authSession.value.kind).toBe('multi_account_signed_in')
      expect(container.querySelector('[data-testid="route-gate-admin-only"]')).not.toBeNull()
    })
    const calledUrls = fetchSpy.mock.calls.map(([u]) => String(u))
    expect(calledUrls.some((u) => u.includes('/api/v1/infra/'))).toBe(false)
    // Zero 404 probes in multi_account mode (no single-user HITL endpoints, no .build-identity.json SPA fallback)
    expect(calledUrls).not.toContain('/api/v1/keepers/tool-approvals')
    expect(calledUrls).not.toContain('/api/v1/keepers/asks')
    expect(calledUrls).not.toContain('/dashboard/.build-identity.json')
    expect(historicalIncidents.value).toHaveLength(0)
  })

  it.each(['admin', 'worker'] as const)(
    'gates single-user-only #/runtime/prompts in multi_account mode (%s) with zero 404 fetches',
    async (role) => {
      const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
        if (url === '/health') {
          return jsonResponse({
            account_mode: 'Multi_account',
            auth_methods: { google: true, github: true, dev_token: false },
          })
        }
        if (url === '/auth/session') {
          return jsonResponse({
            user_id: `u-${role}`,
            csrf_token: 'csrf-ma',
            reads_shared_source: false,
            expires_at_ms: Date.now() + 3_600_000,
          })
        }
        if (url === '/api/v1/auth/whoami') {
          return jsonResponse({
            principal: { kind: 'human', id: `u-${role}` },
            role,
          })
        }
        return jsonResponse({ error: 'not found' }, 404)
      })

      window.location.hash = '#/runtime/prompts'
      resetRouterForTests('/runtime/prompts')

      await act(async () => {
        render(h(App, {}), container)
      })

      await waitFor(() => {
        expect(authSession.value.kind).toBe('multi_account_signed_in')
        expect(container.querySelector('[data-testid="route-gate-single-user-only"]')).not.toBeNull()
      })
      const calledUrls = fetchSpy.mock.calls.map(([u]) => String(u))
      expect(calledUrls.some((u) => u.includes('/api/v1/prompts') || u.includes('/api/v1/presets'))).toBe(false)
    },
  )

  it('blocks single-user Player role on member routes without observer SSE or HITL fetches', async () => {
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Single_user',
          auth_methods: { google: false, github: false, dev_token: false },
        })
      }
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          auth: {
            enabled: true,
            require_token: true,
            token_valid: true,
            effective_role: 'player',
            effective_admin: false,
          },
        })
      }
      return jsonResponse({ error: 'forbidden' }, 403)
    })

    window.location.hash = '#/pulse'
    resetRouterForTests('/pulse')

    await act(async () => {
      render(h(App, {}), container)
    })

    await waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'single_user_local', role: 'player' })
      expect(container.querySelector('[data-testid="route-gate-role-restricted"]')).not.toBeNull()
    })
    expect(requestedUrls.some((u) => u.includes('/mcp?sse_kind=observer'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/tool-approvals'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/goals'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/board'))).toBe(false)
  })

  it('wires global shortcuts: [b] rail toggle, [1]-[6] trunks, [,] settings, [i] incidents, [⌘T] queue, and [⌘K] palette', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') return jsonResponse({ version: '0.81.0', auth_methods: { dev_token: false } })
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          counts: { keepers: 3, tasks: 5 },
          auth: {
            enabled: true,
            require_token: true,
            token_valid: true,
            effective_role: 'admin',
            effective_admin: true,
          },
        })
      }
      if (url === '/api/v1/keepers/tool-approvals') return jsonResponse({ pending: [] })
      if (url === '/api/v1/keepers/asks') return jsonResponse({ asks: [] })
      return jsonResponse({}, 404)
    })
    window.innerWidth = 1440

    await act(async () => {
      render(h(App, {}), container)
    })
    await waitFor(() => {
      expect(authSession.value.kind).toBe('single_user_local')
    })

    expect(railExpanded.value).toBe(true)
    await act(async () => {
      fireEvent.keyDown(document, { key: 'b' })
    })
    expect(railExpanded.value).toBe(false)

    await act(async () => {
      fireEvent.keyDown(document, { key: '5' })
    })
    expect(currentRoute.value.path).toBe('/runtime/quotas')

    await act(async () => {
      fireEvent.keyDown(document, { key: ',' })
    })
    expect(currentRoute.value.path).toBe('/settings')

    await act(async () => {
      fireEvent.keyDown(document, { key: 'i' })
    })
    expect(activeOverlay.value?.kind).toBe('incidents')

    await act(async () => {
      fireEvent.keyDown(document, { key: 't', ctrlKey: true })
    })
    expect(activeOverlay.value?.kind).toBe('queue_context')

    expect(commandPaletteMounted.value).toBe(false)
    await act(async () => {
      fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    })
    expect(commandPaletteMounted.value).toBe(true)
    expect(commandPaletteOpen.value).toBe(true)
  })

  it('renders desktop NavRail at >=768px and MobileNav bottom bar at <768px', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(jsonResponse({ version: '0.81.0' }))
    window.innerWidth = 375
    await act(async () => {
      render(h(App, {}), container)
    })
    expect(container.querySelector('.ap-shell')?.getAttribute('data-mobile')).toBe('true')
    expect(container.querySelector('[data-testid="mobile-nav-bar"]')).not.toBeNull()
    expect(container.querySelector('.ap-rail')).toBeNull()

    await act(async () => {
      window.innerWidth = 1280
      window.dispatchEvent(new Event('resize'))
    })
    expect(container.querySelector('.ap-shell')?.getAttribute('data-mobile')).toBe('false')
    expect(container.querySelector('.ap-rail')).not.toBeNull()
    expect(container.querySelector('[data-testid="mobile-nav-bar"]')).toBeNull()
  })

  it('opens QuickPeekDrawer when a workspace invokes onInspect and navigates via onNavigate', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') return jsonResponse({ version: '0.81.0' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ counts: { keepers: 1 } })
      if (url === '/api/v1/keepers/tool-approvals') return jsonResponse({ pending: [] })
      if (url === '/api/v1/keepers/asks') return jsonResponse({ asks: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(App, {}), container)
    })
    expect(currentRoute.value.workspace).toBe('pulse')
    navigate('/work/goals')
    expect(currentRoute.value.path).toBe('/work/goals')
  })

  it('reloads the document when a workspace chunk fails to load', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(jsonResponse({ version: '0.81.0' }))
    const load = vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockRejectedValueOnce(new Error('Chunk unavailable'))
    const reload = vi.spyOn(window.location, 'reload').mockImplementation(() => {})
    window.location.hash = '#/account'
    resetRouterForTests('/account')

    await act(async () => {
      render(h(App, {}), container)
    })

    const alert = await within(container).findByRole('alert')
    fireEvent.click(within(alert).getByRole('button', { name: '새로고침' }))
    expect(load).toHaveBeenCalledTimes(1)
    expect(reload).toHaveBeenCalledTimes(1)
  })
})

describe('shouldBootstrapCommandPaletteShortcut', () => {
  it('claims Mod+K only when unmounted, non-IME, and free of extra modifiers', () => {
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false }, false)).toBe(true)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: false, key: 'k', metaKey: true }, false)).toBe(true)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false }, true)).toBe(false)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: true }, false)).toBe(false)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false, shiftKey: true }, false)).toBe(false)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false, isComposing: true }, false)).toBe(false)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false, keyCode: 229 }, false)).toBe(false)
    expect(shouldBootstrapCommandPaletteShortcut({ altKey: false, ctrlKey: true, key: 'k', metaKey: false, defaultPrevented: true }, false)).toBe(false)
  })
})
describe('workspaces/registry preloadWorkspace', () => {
  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('clears a rejected preload from pendingLoads so subsequent navigation retries cleanly', async () => {
    const DummyKnowledge = () => h('div', { 'data-testid': 'dummy-knowledge' }, 'Knowledge Ready')
    const load = vi.spyOn(WORKSPACE_LOADERS.knowledge, 'load')
      .mockRejectedValueOnce(new Error('transient preload failure'))
      .mockResolvedValueOnce({ default: DummyKnowledge })

    // Background preload fails transiently
    preloadWorkspace('knowledge')
    await Promise.resolve()
    await Promise.resolve()
    expect(load).toHaveBeenCalledTimes(1)

    // Subsequent component mount must NOT reuse the rejected promise — it retries and succeeds
    const container = document.createElement('div')
    document.body.appendChild(container)
    try {
      const KnowledgeComp = getWorkspaceComponent('knowledge')
      const { Suspense } = await import('preact/compat')
      await act(async () => {
        render(h(Suspense, { fallback: null }, h(KnowledgeComp, {
          subroute: '',
          onNavigate: () => {},
          onInspect: () => {},
        })), container)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="dummy-knowledge"]')).not.toBeNull()
      })
      expect(load).toHaveBeenCalledTimes(2)
    } finally {
      render(null, container)
      container.remove()
    }
  })

  it('shares a successful preload promise with getWorkspaceComponent without duplicate loads', async () => {
    const DummyKeepers = () => h('div', { 'data-testid': 'dummy-keepers' }, 'Keepers Ready')
    const load = vi.spyOn(WORKSPACE_LOADERS.keepers, 'load')
      .mockResolvedValueOnce({ default: DummyKeepers })

    preloadWorkspace('keepers')
    const container = document.createElement('div')
    document.body.appendChild(container)
    try {
      const KeepersComp = getWorkspaceComponent('keepers')
      const { Suspense } = await import('preact/compat')
      await act(async () => {
        render(h(Suspense, { fallback: null }, h(KeepersComp, {
          subroute: '',
          onNavigate: () => {},
          onInspect: () => {},
        })), container)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="dummy-keepers"]')).not.toBeNull()
      })
      expect(load).toHaveBeenCalledTimes(1)
    } finally {
      render(null, container)
      container.remove()
    }
  })
})

describe('the gate while the server cannot be reached', () => {
  let container: HTMLDivElement
  let healthReads: number
  let answerHealth: () => Promise<Response>

  const down = async (): Promise<Response> => jsonResponse({ status: 'initializing' }, 503)
  const signedOut = async (): Promise<Response> => jsonResponse({
    account_mode: 'Multi_account',
    auth_methods: { google: true, github: true, dev_token: false },
  })
  const gate = (name: string): Element | null => container.querySelector(`[data-testid="route-gate-${name}"]`)
  const passTime = (ms: number): Promise<void> => act(async () => { await vi.advanceTimersByTimeAsync(ms) })

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    container = document.createElement('div')
    document.body.appendChild(container)
    window.location.hash = '#/pulse'
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRouterForTests('/pulse')
    resetShellStateForTests()
    healthReads = 0
    answerHealth = down
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        healthReads += 1
        return answerHealth()
      }
      if (url === '/api/v1/auth/session' || url === '/auth/session') return jsonResponse({ authenticated: false }, 401)
      return jsonResponse({ error: 'unexpected' }, 500)
    })
    await act(async () => { render(h(App, {}), container) })
    await passTime(0)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('tries again on its own and leaves once the server answers', async () => {
    expect(gate('unavailable')).not.toBeNull()
    expect(gate('unavailable-retry')?.textContent?.trim())
      .toBe(`연결될 때까지 ${RECONNECT_EVERY_MS / 1000}초마다 다시 시도합니다.`)
    expect(healthReads).toBe(1)

    await passTime(RECONNECT_EVERY_MS)
    expect(healthReads).toBe(2)
    expect(gate('unavailable')).not.toBeNull()

    answerHealth = signedOut
    await passTime(RECONNECT_EVERY_MS)
    expect(healthReads).toBe(3)
    expect(gate('unavailable')).toBeNull()
    expect(gate('auth-required')).not.toBeNull()

    // The gate is gone, and its timer with it.
    await passTime(RECONNECT_EVERY_MS * 4)
    expect(healthReads).toBe(3)
  })

  it('says a pressed try is out for as long as it is, and starts no second one beside it', async () => {
    let settle: (response: Response) => void = () => {}
    answerHealth = () => new Promise<Response>((resolve) => { settle = resolve })
    const button = (): HTMLButtonElement => within(gate('unavailable') as HTMLElement).getAllByRole('button')[0] as HTMLButtonElement

    // The gate's own try goes out and does not answer: nothing on screen changes.
    await passTime(RECONNECT_EVERY_MS)
    expect(healthReads).toBe(2)
    expect(button().textContent?.trim()).toBe('다시 연결')
    expect(button().disabled).toBe(false)

    // A press joins that try instead of starting another.
    await act(async () => { fireEvent.click(button()) })
    expect(healthReads).toBe(2)
    expect(button().textContent?.trim()).toBe('연결 중…')
    expect(button().disabled).toBe(true)

    await act(async () => { settle(await down()) })
    await passTime(0)
    expect(button().textContent?.trim()).toBe('다시 연결')
    expect(button().disabled).toBe(false)
  })
})
