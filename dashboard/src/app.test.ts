// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useEffect, useState, type ChangeEvent } from 'react'
import { h } from './lib/html'
import { render, act, fireEvent, waitFor, within } from '@testing-library/react'
import { observerHeaders } from '../fixtures/observer/headers'
import { App, RECONNECT_EVERY_MS, ShellToastHost, shouldBootstrapCommandPaletteShortcut } from './app'
import {
  authSession,
  bumpSessionEpoch,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  selectWorkspace,
} from './core/auth'
import { resetObserverStateForTests } from './core/observer'
import { serverBoot } from './core/server-boot'
import { switchWorkspace } from './shell/switch-workspace'
import { SERVER_BOOT_POLL_MS } from './core/server-boot-watch'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from './test-support/keeper-tool-approvals'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from './test-support/lane-addons-graphql'
import {
  gqlDashboardGateQueueData,
  gqlKeeperAsk,
  gqlKeeperAsksListData,
  isDashboardGateQueueRead,
  isKeeperAsksOpenRead,
} from './test-support/gate-graphql'
import { toolCallsRead } from './test-support/tool-calls-graphql'
import { musicStudioPath, ROUTE } from './routes/paths'
import { SCREENS_OF_OTHER_MENUS, SETTINGS_PAGES } from './workspaces/settings/settings-catalog'
import { addonView } from './workspaces/runtime/addon-route'
import { currentRoute, navigate, resetRouterForTests, resolveRoute, routeAddress } from './routes/router'
import {
  WORKSPACE_LOADERS,
  workspaceEntry,
  preloadWorkspace,
  resetWorkspaceRegistryForTests,
  type WorkspaceComponent,
  type WorkspaceViewProps,
} from './workspaces/registry'
import {
  activeOverlay,
  commandPaletteMounted,
  commandPaletteOpen,
  historicalIncidents,
  inboxPendingCount,
  openInspectDrawer,
  pendingAsks,
  pushShellToast,
  railExpanded,
  refreshPendingHitl,
  resetShellStateForTests,
  shellToasts,
} from './shell/shell-state'

vi.mock('./workspaces/runtime/addons-tab', () => ({
  AddonsTab: () => h('p', { 'data-testid': 'addon-rack' }, 'Rack'),
}))
vi.mock('./workspaces/runtime/music-studio', () => ({
  MusicStudio: ({ installationId }: { installationId: string }) => h('p', { 'data-testid': 'addon-studio' }, installationId),
}))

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
    window.location.hash = '#/lanes'
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRouterForTests('/lanes')
    resetShellStateForTests()
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it.each(['/pulse', '/work/tasks'])('gates protected reads while booting signed out on %s', async (path) => {
    window.location.hash = '#' + path
    resetRouterForTests(path)
    const preload = vi.spyOn(WORKSPACE_LOADERS.work, 'preloadSubroute')
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: false },
        })
      }
      if (url === '/api/v1/auth/session' || url === '/auth/session') {
        return jsonResponse({ authenticated: false }, 401)
      }
      return jsonResponse({ error: 'unexpected' }, 500)
    })

    await act(async () => {
      render(h(App, {}), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="route-gate-auth-required"]')).not.toBeNull()
    })
    if (path === '/work/tasks') {
      expect(preload).toHaveBeenCalledWith('tasks', 'navigation')
      await preload.mock.results[0]?.value
      expect(requestedUrls.some(url => url.startsWith('/api/v1/dashboard/'))).toBe(false)
    }
    expect(requestedUrls).toContain('/health')
    expect(requestedUrls.some(isKeeperToolApprovalsRead)).toBe(false)
    // Zero hidden DashboardHealthStrip, zero CopilotDock FAB
    expect(container.querySelector('[data-testid="dashboard-health-strip"]')).toBeNull()
    expect(container.querySelector('.copilot-dock')).toBeNull()
  })

  const timelineSetup = '/keepers?view=connectors&setup=add'
  it.each(['/infra/sandboxes', '/observability/quotas/limits', timelineSetup])('blocks a worker on %s without fetching protected data', async path => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: false },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'u-worker',
          csrf_token: 'csrf-1',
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
          status: 200,
          headers: observerHeaders,
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (url === '/api/v1/lane-addons/asks') return jsonResponse({ asks: [] })
      if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
      if (url.startsWith('/graphql')) {
        return jsonResponse({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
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
      return jsonResponse({ ok: true })
    })

    window.location.hash = '#' + path
    resetRouterForTests(path)

    await act(async () => {
      render(h(App, {}), { container })
    })

    await waitFor(() => {
      expect(authSession.value.kind).toBe('signed_in')
      expect(container.querySelector('[data-testid="route-gate-admin-only"]')).not.toBeNull()
    })
    const calledUrls = fetchSpy.mock.calls.map(([u]) => String(u))
    if (path === timelineSetup) {
      const gate = container.querySelector('[data-testid="route-gate-admin-only"]')
      expect(gate?.textContent).toContain('「커넥터 타임라인」')
      expect(calledUrls.some(url => toolCallsRead(url) !== null || url.includes('/tool-result'))).toBe(false)
    }
    expect(calledUrls.some((u) => u.includes('/api/v1/infra/'))).toBe(false)
    expect(calledUrls).not.toContain('/dashboard/.build-identity.json')
    expect(historicalIncidents.value).toHaveLength(0)
  })

  it.each(['admin', 'worker'] as const)(
    'opens the shared prompts and the Git repositories in Settings for a signed-in %s, also at their old addresses',
    async (role) => {
      vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
        if (url === '/health') {
          return jsonResponse({
            account_mode: 'Multi_account',
            auth_methods: { google: true, github: true, local_operator: false },
          })
        }
        if (url === '/auth/session') {
          return jsonResponse({
            user_id: `u-${role}`,
            csrf_token: 'csrf-ma',
            expires_at_ms: Date.now() + 3_600_000,
          })
        }
        if (url === '/api/v1/auth/whoami') {
          return jsonResponse({
            principal: { kind: 'human', id: `u-${role}` },
            role,
          })
        }
        if (url === '/api/v1/auth/events') {
          return new Response(new ReadableStream<Uint8Array>(), {
            status: 200,
            headers: observerHeaders,
          })
        }
        if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
        if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
        if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
        if (url.startsWith('/graphql')) {
          return jsonResponse({
            data: {
              planning: { __typename: 'PlanningSnapshot', goals: [] },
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
        return jsonResponse({ ok: true })
      })

      window.location.hash = '#/observability/prompts'
      resetRouterForTests('/observability/prompts')

      await act(async () => {
        render(h(App, {}), { container })
      })

      await waitFor(() => {
        expect(authSession.value).toMatchObject({ kind: 'signed_in', role })
      })
      const heading = () => container.querySelector('[data-testid="settings-workspace"] h2')?.textContent
      await waitFor(() => expect(container.querySelector('[data-testid="settings-prompts"]')).not.toBeNull(), { timeout: 10_000 })
      expect([heading(), document.title]).toEqual(['공유 프롬프트', '공유 프롬프트 · MASC'])

      act(() => navigate('/infra/repos'))
      await waitFor(() => expect(container.querySelector('[data-testid="settings-repositories"]')).not.toBeNull())
      expect([heading(), document.title]).toEqual(['Git 저장소', 'Git 저장소 · MASC'])

      // A member's menu and home list the pages a member may open.
      const menu = [...container.querySelectorAll('.set-nav-btn')].map((node) => node.firstChild?.textContent)
      act(() => navigate('/settings'))
      await waitFor(() => expect(container.querySelector('[data-testid="settings-home"]')).not.toBeNull())
      const pages = [...container.querySelectorAll('[data-testid="settings-home"] strong')].map((node) => node.textContent)
      // An admin's home also leads to what other menus set.
      expect(pages).toEqual([...menu.slice(1), ...(role === 'admin' ? SCREENS_OF_OTHER_MENUS.map(({ title }) => title.ko) : [])])
      // The home is the list of pages, so it has no second one beside it.
      expect(container.querySelector('.set-nav-btn')).toBeNull()
      const memberPages: readonly string[] = ['connectors', 'repositories', 'prompts', 'presets']
      expect(menu.slice(1)).toEqual(SETTINGS_PAGES.filter(({ id }) => role === 'admin' || memberPages.includes(id)).map(({ title }) => title.ko))
    },
  )

  it('blocks Player role on member routes without observer SSE or HITL fetches', async () => {
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: false },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'u-player',
          csrf_token: 'csrf-player',
          expires_at_ms: Date.now() + 3_600_000,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'u-player' },
          role: 'player',
        })
      }
      return jsonResponse({ error: 'forbidden' }, 403)
    })

    window.location.hash = '#/pulse'
    resetRouterForTests('/pulse')

    await act(async () => {
      render(h(App, {}), { container })
    })

    await waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'player' })
      expect(container.querySelector('[data-testid="route-gate-role-restricted"]')).not.toBeNull()
    })
    for (const modifier of [{ ctrlKey: true }, { metaKey: true }]) {
      expect(fireEvent.keyDown(document, { key: 't', ...modifier })).toBe(true)
      expect(activeOverlay.value).toBeNull()
    }
    expect(requestedUrls.some((u) => u.includes('/api/v1/auth/events'))).toBe(false)
    expect(requestedUrls.some(isKeeperToolApprovalsRead)).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/graphql'))).toBe(false)
  })

  it('wires global shortcuts: [b] rail toggle, [1]-[6] trunks, [,] settings, [i] incidents, [⌘T] queue, and [⌘K] palette', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return jsonResponse({
          version: '0.81.0',
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: true },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'u-admin',
          csrf_token: 'csrf-admin',
          expires_at_ms: Date.now() + 3_600_000,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'u-admin' },
          role: 'admin',
        })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), {
          status: 200,
          headers: observerHeaders,
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
      if (url.startsWith('/graphql')) {
        return jsonResponse({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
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
      return jsonResponse({}, 404)
    })
    window.innerWidth = 1440

    await act(async () => {
      render(h(App, {}), { container })
    })
    await waitFor(() => {
      expect(authSession.value.kind).toBe('signed_in')
    })

    expect(railExpanded.value).toBe(true)
    await act(async () => {
      fireEvent.keyDown(document, { key: 'b' })
    })
    expect(railExpanded.value).toBe(false)

    await act(async () => {
      fireEvent.keyDown(document, { key: '3' })
    })
    expect(currentRoute.value.path).toBe('/keepers')

    await act(async () => {
      fireEvent.keyDown(document, { key: '4' })
    })
    expect(currentRoute.value.path).toBe('/knowledge/board')

    await act(async () => {
      fireEvent.keyDown(document, { key: '5' })
    })
    expect(currentRoute.value.path).toBe('/observability/pulse')

    await act(async () => {
      fireEvent.keyDown(document, { key: ',' })
    })
    expect(currentRoute.value.path).toBe('/settings')

    await act(async () => {
      fireEvent.keyDown(document, { key: 'i' })
    })
    expect(activeOverlay.value?.kind).toBe('incidents')

    await act(async () => {
      expect(fireEvent.keyDown(document, { key: 't', ctrlKey: true })).toBe(false)
    })
    expect(activeOverlay.value?.kind).toBe('queue_context')

    const modal = document.createElement('dialog')
    modal.setAttribute('aria-modal', 'true')
    modal.setAttribute('open', '')
    container.appendChild(modal)
    try {
      for (const mod of [{ ctrlKey: true }, { metaKey: true }]) {
        await act(async () => {
          expect(fireEvent.keyDown(modal, { key: 'k', ...mod })).toBe(false)
        })
        expect(commandPaletteOpen.value).toBe(false)
      }
    } finally {
      modal.remove()
    }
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
      render(h(App, {}), { container })
    })
    expect(container.querySelector('.ap-shell')?.getAttribute('data-mobile')).toBe('true')
    expect(document.documentElement.getAttribute('data-mobile')).toBe('true')
    expect(container.querySelector('[data-testid="mobile-nav-bar"]')).not.toBeNull()
    expect(container.querySelector('.ap-rail')).toBeNull()

    await act(async () => {
      window.innerWidth = 1280
      window.dispatchEvent(new Event('resize'))
    })
    expect(container.querySelector('.ap-shell')?.getAttribute('data-mobile')).toBe('false')
    expect(document.documentElement.getAttribute('data-mobile')).toBe('false')
    expect(container.querySelector('.ap-rail')).not.toBeNull()
    expect(container.querySelector('[data-testid="mobile-nav-bar"]')).toBeNull()
  })

  it('opens QuickPeekDrawer when a workspace invokes onInspect and navigates via onNavigate', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') return jsonResponse({ version: '0.81.0', account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'u-admin', csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'u-admin' }, role: 'admin' })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
      if (url.startsWith('/graphql')) {
        return jsonResponse({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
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
      return jsonResponse({})
    })

    await act(async () => {
      render(h(App, {}), { container })
    })
    expect(currentRoute.value.workspace).toBe('lanes')
    navigate('/work/goals')
    expect(currentRoute.value.path).toBe('/work/goals')
  })

  it('keeps a question that was opened under the top bar on another screen, and after the last wait is gone', async () => {
    // Files of their own, read here so that nothing below waits for them.
    await Promise.all([import('./shell/fast-approval-strip'), import('./shell/ask-strip-panel')])
    let asks = [gqlKeeperAsk()]
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ version: '0.81.0', account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'u-admin', csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'u-admin' }, role: 'admin' })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData(asks) })
      return jsonResponse({}, 404)
    })
    window.innerWidth = 1440
    await act(async () => {
      render(h(App, {}), { container })
    })

    fireEvent.click(await within(container).findByRole('button', { name: /Shift\+J$/ }))
    const form = await within(container).findByRole('region', { name: /의 질문$/ })
    await act(async () => { navigate('/settings') })
    expect(form.isConnected).toBe(true)

    asks = []
    await act(() => refreshPendingHitl(undefined, { sources: ['asks'] }))
    expect(inboxPendingCount.value).toBe(0)
    expect(form.isConnected).toBe(true)
  }, 60_000)

  it('starts the data viewer of the drawer anew for another item of the same title', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ ok: true }))
    await act(async () => {
      render(h(App, {}), { container })
    })
    // Two held calls of one Keeper for the same tool.
    const preview = (itemId: string, secret: string) => act(async () => {
      openInspectDrawer({
        title: '도구 승인 요청 · run_command', subtitle: 'reviewer', kind: 'approval', itemId,
        data: { approvalId: itemId, args: { access_token: secret } },
      })
    })
    const drawer = () => document.querySelector('.qpeek')?.textContent ?? ''
    const search = () => document.querySelector<HTMLInputElement>('[data-testid="spv-search-input"]')

    await preview('call-a', 'first-value')
    await waitFor(() => expect(search()).not.toBeNull(), { timeout: 15_000 })
    fireEvent.click(document.querySelector('[data-testid="spv-redact-toggle"]')!)
    fireEvent.input(search()!, { target: { value: 'token' } })
    expect(drawer()).toContain('first-value')

    await preview('call-b', 'second-value')
    expect(drawer()).toContain('call-b')
    expect(drawer()).not.toContain('second-value')
    expect(search()!.value).toBe('')
  })

  it('reloads the document when a workspace chunk fails to load', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ ready: true }))
    const load = vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockRejectedValueOnce(new Error('Chunk unavailable'))
    const reload = vi.spyOn(window.location, 'reload').mockImplementation(() => {})
    window.location.hash = '#/account'
    resetRouterForTests('/account')

    await act(async () => {
      render(h(App, {}), { container })
    })

    const alert = await within(container).findByRole('alert')
    const reloadBtn = within(container).getByRole('button', { name: '새로고침' })
    expect(alert.contains(reloadBtn)).toBe(false)
    fireEvent.click(reloadBtn)
    expect(load).toHaveBeenCalledTimes(1)
    expect(reload).toHaveBeenCalledTimes(1)
  })

  it('offers no reload while the server is away, and opens the screen once the server is back', async () => {
    let isReady = false
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ ready: isReady }, isReady ? 200 : 503))
    vi.spyOn(WORKSPACE_LOADERS.account, 'load')
      .mockRejectedValueOnce(new Error('Failed to fetch'))
      .mockResolvedValue({ default: () => h('p', {}, 'the account') })
    window.location.hash = '#/account'
    resetRouterForTests('/account')

    await act(async () => {
      render(h(App, {}), { container })
    })
    const alert = await within(container).findByRole('alert')
    expect(within(container).queryByRole('button', { name: '새로고침' })).toBeNull()
    expect(alert.contains(within(container).getByRole('button', { name: '다시 시도' }))).toBe(false)

    isReady = true
    await within(container).findByText('the account', {}, { timeout: SERVER_BOOT_POLL_MS * 5 })
  })

  it('keeps the page when an inspected record cannot be drawn', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ ready: true }))
    vi.spyOn(console, 'error').mockImplementation(() => {})
    vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockResolvedValue({ default: () => h('p', {}, 'the account') })
    window.location.hash = '#/account'
    resetRouterForTests('/account')
    await act(async () => {
      render(h(App, {}), { container })
    })
    await within(container).findByText('the account')

    await act(async () => {
      openInspectDrawer({ title: 'record', kind: 'record', render: () => { throw new Error('no such field') } })
    })
    await waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(within(container).queryByText('the account')).not.toBeNull()
  })

  it('scopes ShellToastHost role="alert" to the message text, leaving action and close buttons outside', async () => {
    await act(async () => {
      pushShellToast('저장하지 못했습니다', 'error', 0, { label: '다시 시도', run: vi.fn() })
      render(h(ShellToastHost, {}), { container })
    })
    const host = container.querySelector<HTMLElement>('.ap-toast-host')!
    expect(host.getAttribute('aria-live')).toBeNull()
    expect(host.getAttribute('aria-atomic')).toBeNull()
    const alert = within(container).getByRole('alert')
    const actionBtn = within(container).getByRole('button', { name: '다시 시도' })
    const closeBtn = within(container).getByRole('button', { name: '닫기' })
    expect(alert.textContent).toBe('저장하지 못했습니다')
    expect(alert.contains(actionBtn)).toBe(false)
    expect(alert.contains(closeBtn)).toBe(false)
  })

  it('draws the workspace again when the address changes under its error card, by the query alone', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(jsonResponse({ version: '0.81.0' }))
    vi.spyOn(console, 'error').mockImplementation(() => {})
    // A workspace whose view is named by the query, like `#/lanes?view=patchbay`, and one view of it fails.
    const ViewNamedByTheQuery = () => {
      if (currentRoute.value.query.view === 'broken') throw new Error('the broken view failed')
      return h('p', { 'data-testid': 'account-stub' }, 'account')
    }
    resetWorkspaceRegistryForTests()
    vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockResolvedValue({ default: ViewNamedByTheQuery })
    window.location.hash = '#/account?view=broken'
    resetRouterForTests('/account?view=broken')

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      const alert = await within(container).findByRole('alert')
      expect(alert.textContent).toContain('the broken view failed')

      // A link, the back button or the card's own way out: the path stays and the query changes.
      await act(async () => {
        navigate('/account')
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="account-stub"]')).not.toBeNull()
      })
      expect(within(container).queryByRole('alert')).toBeNull()

      // While the workspace is drawn, a change of the query alone keeps it mounted.
      const drawn = container.querySelector('[data-testid="account-stub"]')
      await act(async () => {
        navigate('/account?view=other')
      })
      expect(container.querySelector('[data-testid="account-stub"]')).toBe(drawn)

      // Going from a view that is drawn to the one that fails raises the card in the update that changed
      // the address. The failing view is tried once and its failure recorded once.
      const workspaceFailures = () => historicalIncidents.value.filter((incident) => incident.source === 'workspace').length
      const failuresBefore = workspaceFailures()
      await act(async () => {
        navigate('/account?view=broken')
      })
      expect(within(container).queryByRole('alert')).not.toBeNull()
      expect(workspaceFailures()).toBe(failuresBefore + 1)
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  function serveSession(role: 'admin' | 'worker', sessionAnswer?: Promise<void>) {
    const userId = `u-${role}`
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: false },
        })
      }
      if (url === '/auth/session') {
        if (sessionAnswer) await sessionAnswer
        return jsonResponse({ user_id: userId, csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: userId }, role })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
      return jsonResponse({ ok: true })
    })
  }

  it('opens the rack and Studio at their existing addresses without loading Workflows', async () => {
    serveSession('admin')
    resetWorkspaceRegistryForTests()
    const studioPath = musicStudioPath('my score')
    const rack = vi.spyOn(addonView(), 'preload')
    const studio = vi.spyOn(addonView(resolveRoute(studioPath)), 'preload')
    const workflows = vi.spyOn(WORKSPACE_LOADERS.lanes, 'load')
    const reads = vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute')
    window.location.hash = '#' + ROUTE.lanesAddons
    resetRouterForTests(ROUTE.lanesAddons)
    try {
      await act(async () => { render(h(App, {}), { container }) })
      await within(container).findByTestId('addon-rack')
      expect(rack).toHaveBeenCalled()
      expect(studio).not.toHaveBeenCalled()
      rack.mockClear()
      await act(async () => { navigate(studioPath) })
      expect((await within(container).findByTestId('addon-studio')).textContent).toBe('my score')
      expect(studio).toHaveBeenCalled()
      expect(rack).not.toHaveBeenCalled()
      await act(async () => { navigate(ROUTE.lanesAddons) })
      await within(container).findByTestId('addon-rack')
      expect(rack).toHaveBeenCalled()
      expect(workflows).not.toHaveBeenCalled()
      expect(reads).not.toHaveBeenCalled()
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  it('keeps the screen that is left on display, at its own address and marked busy, until the code of the next one arrives', async () => {
    serveSession('worker')
    // A screen reads what its address names, so drawing it with an address it is not at sends its reads again.
    const lanesDrawnAt = new Set<string>()
    const LanesStub = ({ route }: WorkspaceViewProps) => {
      lanesDrawnAt.add(routeAddress(route))
      return h('p', { 'data-testid': 'lanes-stub' }, 'lanes')
    }
    const WorkStub = () => h('p', { 'data-testid': 'work-stub' }, 'work')
    let workCodeArrives = (_code: { default: WorkspaceComponent }): void => {}
    resetWorkspaceRegistryForTests()
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'load').mockResolvedValue({ default: LanesStub })
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute').mockResolvedValue(undefined)
    vi.spyOn(WORKSPACE_LOADERS.work, 'load').mockReturnValue(new Promise((resolve) => { workCodeArrives = resolve }))
    vi.spyOn(WORKSPACE_LOADERS.work, 'preloadSubroute').mockResolvedValue(undefined)
    window.location.hash = '#/lanes?view=patchbay'
    resetRouterForTests('/lanes?view=patchbay')

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      const lanes = await within(container).findByTestId('lanes-stub')
      const main = within(container).getByRole('main')
      // The first screen is drawn for the address itself: nothing is kept, so nothing is marked.
      expect(main.hasAttribute('aria-busy')).toBe(false)

      await act(async () => {
        navigate('/work/goals')
      })
      expect(window.location.hash).toBe('#/work/goals')
      expect(within(container).getByTestId('lanes-stub')).toBe(lanes)
      // React hides a screen behind a loading notice instead of removing it.
      expect(lanes.style.display).toBe('')
      expect(container.querySelector('.ap-gate')).toBeNull()
      // The navigation has moved on; the kept screen says it is about to be replaced.
      expect(main.getAttribute('aria-busy')).toBe('true')
      expect(main.classList.contains('ap-main--stale')).toBe(true)

      await act(async () => {
        workCodeArrives({ default: WorkStub })
      })
      await within(container).findByTestId('work-stub')
      expect(within(container).queryByTestId('lanes-stub')).toBeNull()
      expect([...lanesDrawnAt]).toEqual(['/lanes?view=patchbay'])
      expect(main.hasAttribute('aria-busy')).toBe(false)
      expect(main.classList.contains('ap-main--stale')).toBe(false)
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  it('keeps the screen that is left only in the session epoch it was drawn in, so a new epoch does not mount it again', async () => {
    serveSession('worker')
    // A screen starts its reads when it mounts.
    let lanesMounts = 0
    const LanesStub = () => {
      useEffect(() => { lanesMounts += 1 }, [])
      return h('p', { 'data-testid': 'lanes-stub' }, 'lanes')
    }
    const WorkStub = () => h('p', { 'data-testid': 'work-stub' }, 'work')
    let workCodeArrives = (_code: { default: WorkspaceComponent }): void => {}
    resetWorkspaceRegistryForTests()
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'load').mockResolvedValue({ default: LanesStub })
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute').mockResolvedValue(undefined)
    vi.spyOn(WORKSPACE_LOADERS.work, 'load').mockReturnValue(new Promise((resolve) => { workCodeArrives = resolve }))
    vi.spyOn(WORKSPACE_LOADERS.work, 'preloadSubroute').mockResolvedValue(undefined)

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      const lanes = await within(container).findByTestId('lanes-stub')
      await act(async () => {
        navigate('/work/goals')
      })
      // The move waits for the code of Work with Lanes on display.
      expect(lanes.style.display).toBe('')

      // A role check or a switch of workspace target moves the epoch while the code of Work is on its way.
      await act(async () => {
        bumpSessionEpoch()
      })
      // Lanes is not drawn again under the new epoch. The next address is drawn instead: its loading notice
      // shows, and React hides Lanes behind it until the code arrives.
      expect(lanesMounts).toBe(1)
      expect(lanes.style.display).toBe('none')
      const main = within(container).getByRole('main')
      expect(within(main).getByRole('status').textContent).toContain('화면을 불러오는 중')

      await act(async () => {
        workCodeArrives({ default: WorkStub })
      })
      await within(container).findByTestId('work-stub')
      expect(within(container).queryByTestId('lanes-stub')).toBeNull()
      expect(lanesMounts).toBe(1)
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  it('mounts the screen on display again in a new session epoch, so what was typed into it does not reach the next session', async () => {
    serveSession('admin')
    // As a form that takes a secret key does: the words live in the screen's own state.
    const FormStub = () => {
      const [typed, setTyped] = useState('')
      const type = (event: ChangeEvent<HTMLInputElement>) => setTyped(event.currentTarget.value)
      return h('input', { 'aria-label': 'secret', value: typed, onInput: type, onChange: type })
    }
    resetWorkspaceRegistryForTests()
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'load').mockResolvedValue({ default: FormStub })
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute').mockResolvedValue(undefined)

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      const field = await within(container).findByLabelText<HTMLInputElement>('secret')
      fireEvent.input(field, { target: { value: 'typed-secret' } })
      expect(field.value).toBe('typed-secret')

      await act(async () => {
        bumpSessionEpoch()
      })
      const next = await within(container).findByLabelText<HTMLInputElement>('secret')
      expect(next).not.toBe(field)
      expect(next.value).toBe('')
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  it('keeps the screen that is left only if it was on display, so a first session answer during a move does not mount the screen a gate stood in for', async () => {
    let answerSession = (): void => {}
    const sessionAnswer = new Promise<void>((resolve) => { answerSession = resolve })
    serveSession('worker', sessionAnswer)
    // A screen starts its reads when it mounts.
    let lanesMounts = 0
    const LanesStub = () => {
      useEffect(() => { lanesMounts += 1 }, [])
      return h('p', { 'data-testid': 'lanes-stub' }, 'lanes')
    }
    const WorkStub = () => h('p', { 'data-testid': 'work-stub' }, 'work')
    let workCodeArrives = (_code: { default: WorkspaceComponent }): void => {}
    resetWorkspaceRegistryForTests()
    const lanesLoad = vi.spyOn(WORKSPACE_LOADERS.lanes, 'load').mockResolvedValue({ default: LanesStub })
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute').mockResolvedValue(undefined)
    vi.spyOn(WORKSPACE_LOADERS.work, 'load').mockReturnValue(new Promise((resolve) => { workCodeArrives = resolve }))
    vi.spyOn(WORKSPACE_LOADERS.work, 'preloadSubroute').mockResolvedValue(undefined)

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      // While the session is probed, a gate is on display at /lanes. The code of Lanes has been fetched behind
      // it, so a Lanes kept by mistake would mount at once.
      expect(container.querySelector('[data-testid="route-gate-probing"]')).not.toBeNull()
      expect(lanesLoad).toHaveBeenCalled()

      // React draws nothing inside act, so the first session answer lands after the move and before React
      // draws the address it defers. In separate acts the deferred render would already be committed: a gate
      // does not wait for code.
      await act(async () => {
        navigate('/work/goals')
        answerSession()
        await vi.waitFor(() => { expect(authSession.peek().kind).toBe('signed_in') }, { timeout: 5_000 })
      })
      // The next address is drawn: its loading notice shows, and Lanes, which was never on display, does not mount.
      expect(lanesMounts).toBe(0)
      expect(within(container).queryByTestId('lanes-stub')).toBeNull()
      const main = within(container).getByRole('main')
      expect(within(main).getByRole('status').textContent).toContain('화면을 불러오는 중')

      await act(async () => {
        workCodeArrives({ default: WorkStub })
      })
      await within(container).findByTestId('work-stub')
      expect(lanesMounts).toBe(0)
    } finally {
      resetWorkspaceRegistryForTests()
    }
  })

  it('lets the error card be left by its buttons: `다시 시도` draws the address again, `Lanes로 이동` clears the card at Lanes and goes to Lanes from another view', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: false },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'u-worker', csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'u-worker' }, role: 'worker' })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return jsonResponse({ data: gqlDashboardGateQueueData() })
      if (url.startsWith('/graphql')) {
        return jsonResponse({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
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
      return jsonResponse({ ok: true })
    })
    vi.spyOn(console, 'error').mockImplementation(() => {})
    let failing = true
    // One object for every failure: Relay throws again the error it keeps for a failed query.
    const theFailure = new Error('the view failed')
    const LanesThatFails = () => {
      if (failing || currentRoute.value.query.view === 'broken') throw theFailure
      return h('p', { 'data-testid': 'lanes-stub' }, 'lanes')
    }
    resetWorkspaceRegistryForTests()
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'load').mockResolvedValue({ default: LanesThatFails })
    vi.spyOn(WORKSPACE_LOADERS.lanes, 'preloadSubroute').mockResolvedValue(undefined)
    vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockResolvedValue({ default: () => { throw theFailure } })
    const card = () => container.querySelector<HTMLElement>('.ap-gate')

    try {
      await act(async () => {
        render(h(App, {}), { container })
      })
      await waitFor(() => {
        expect(card()?.textContent).toContain('the view failed')
      })
      expect(window.location.hash).toBe('#/lanes')

      // `다시 시도` draws the same address again. While the workspace still fails, that is one more failure.
      const workspaceFailures = () => historicalIncidents.value.filter((incident) => incident.source === 'workspace').length
      const failuresAtFirstCard = workspaceFailures()
      const retryBtn = within(card() as HTMLElement).getByRole('button', { name: '다시 시도' })
      const gateAlert = card()?.querySelector('[role="alert"]')
      expect(gateAlert).not.toBeNull()
      expect(gateAlert?.contains(retryBtn)).toBe(false)
      fireEvent.click(retryBtn)
      await waitFor(() => {
        expect(workspaceFailures()).toBe(failuresAtFirstCard + 1)
      })
      expect(card()?.textContent).toContain('the view failed')

      // The address is Lanes already: the button has nowhere to go, and still draws the workspace again.
      failing = false
      fireEvent.click(within(card() as HTMLElement).getByRole('button', { name: 'Lanes로 이동' }))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="lanes-stub"]')).not.toBeNull()
      })
      expect(card()).toBeNull()

      // Another view of Lanes fails: the button goes to Lanes, where the workspace is drawn.
      await act(async () => {
        navigate('/lanes?view=broken')
      })
      expect(card()?.textContent).toContain('the view failed')
      fireEvent.click(within(card() as HTMLElement).getByRole('button', { name: 'Lanes로 이동' }))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="lanes-stub"]')).not.toBeNull()
      })
      expect(window.location.hash).toBe('#/lanes')
      expect(card()).toBeNull()

      // The button leads to a view that fails as well: that view is tried once and its failure recorded once.
      await act(async () => {
        navigate('/lanes?view=broken')
      })
      const failuresBefore = workspaceFailures()
      failing = true
      fireEvent.click(within(card() as HTMLElement).getByRole('button', { name: 'Lanes로 이동' }))
      await waitFor(() => {
        expect(window.location.hash).toBe('#/lanes')
      })
      expect(card()?.textContent).toContain('the view failed')
      expect(workspaceFailures()).toBe(failuresBefore + 1)

      // The failure is gone: `다시 시도` draws the workspace.
      failing = false
      fireEvent.click(within(card() as HTMLElement).getByRole('button', { name: '다시 시도' }))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="lanes-stub"]')).not.toBeNull()
      })
      expect(card()).toBeNull()

      // Another workspace fails: its card leaves with it, and the workspace is not drawn again on the way out.
      await act(async () => {
        navigate('/account')
      })
      await waitFor(() => {
        expect(card()?.textContent).toContain('the view failed')
      })
      const failuresAtAccount = workspaceFailures()
      fireEvent.click(within(card() as HTMLElement).getByRole('button', { name: 'Lanes로 이동' }))
      await waitFor(() => {
        expect(container.querySelector('[data-testid="lanes-stub"]')).not.toBeNull()
      })
      expect(card()).toBeNull()
      expect(workspaceFailures()).toBe(failuresAtAccount)
    } finally {
      resetWorkspaceRegistryForTests()
    }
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
  beforeEach(() => {
    resetWorkspaceRegistryForTests()
  })

  afterEach(() => {
    resetWorkspaceRegistryForTests()
    vi.restoreAllMocks()
  })

  it('retries a load after a background preload failed', async () => {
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
      const KnowledgeComp = workspaceEntry({ workspace: 'knowledge', subroute: '' }).Component
      const { Suspense } = await import('react')
      await act(async () => {
        render(h(Suspense, { fallback: null }, h(KnowledgeComp, {
          route: currentRoute.value,
          subroute: '',
          onNavigate: () => {},
          onInspect: () => {},
        })), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="dummy-knowledge"]')).not.toBeNull()
      })
      expect(load).toHaveBeenCalledTimes(2)
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('shares a successful preload promise with the selected screen without duplicate loads', async () => {
    const DummyKeepers = () => h('div', { 'data-testid': 'dummy-keepers' }, 'Keepers Ready')
    const load = vi.spyOn(WORKSPACE_LOADERS.keepers, 'load')
      .mockResolvedValueOnce({ default: DummyKeepers })

    preloadWorkspace('keepers')
    const container = document.createElement('div')
    document.body.appendChild(container)
    try {
      const KeepersComp = workspaceEntry({ workspace: 'keepers', subroute: '' }).Component
      const { Suspense } = await import('react')
      await act(async () => {
        render(h(Suspense, { fallback: null }, h(KeepersComp, {
          route: currentRoute.value,
          subroute: '',
          onNavigate: () => {},
          onInspect: () => {},
        })), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="dummy-keepers"]')).not.toBeNull()
      })
      expect(load).toHaveBeenCalledTimes(1)
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('renders a workspace whose code has arrived without showing the loading fallback', async () => {
    const DummyWork = () => h('div', { 'data-testid': 'dummy-work' }, 'Work Ready')
    vi.spyOn(WORKSPACE_LOADERS.work, 'load').mockResolvedValueOnce({ default: DummyWork })
    preloadWorkspace('work')
    // A task boundary runs every continuation of the already-settled load.
    await new Promise((resolve) => setTimeout(resolve, 0))
    const { Suspense } = await import('react')
    let fallbacks = 0
    const Fallback = () => {
      fallbacks += 1
      return null
    }
    const container = document.createElement('div')
    try {
      act(() => {
        render(h(Suspense, { fallback: h(Fallback) }, h(workspaceEntry({ workspace: 'work', subroute: '' }).Component, {
          route: currentRoute.value,
          subroute: '',
          onNavigate: () => {},
          onInspect: () => {},
        })), { container })
      })
      expect(container.querySelector('[data-testid="dummy-work"]')).not.toBeNull()
      expect(fallbacks).toBe(0)
    } finally {
      render(null, { container })
    }
  })
})

describe('the gate while the server cannot be reached', () => {
  let container: HTMLDivElement
  let healthReads: number
  let answerHealth: () => Promise<Response>
  let answerReadiness: (url: string) => Promise<Response>

  const down = async (): Promise<Response> => jsonResponse({ status: 'initializing' }, 503)
  const signedOut = async (): Promise<Response> => jsonResponse({
    account_mode: 'Multi_account',
    auth_methods: { google: true, github: true, local_operator: false },
  })
  const gate = (name: string): Element | null => container.querySelector(`[data-testid="route-gate-${name}"]`)
  const passTime = (ms: number): Promise<void> => act(async () => { await vi.advanceTimersByTimeAsync(ms) })

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    container = document.createElement('div')
    document.body.appendChild(container)
    window.location.hash = '#/lanes'
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRouterForTests('/lanes')
    resetShellStateForTests()
    healthReads = 0
    answerHealth = down
    answerReadiness = down
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health' || url === '/ws/beta/health') {
        healthReads += 1
        return answerHealth()
      }
      if (url.endsWith('/health/ready')) return answerReadiness(url)
      if (url === '/api/v1/auth/session' || url === '/auth/session') return jsonResponse({ authenticated: false }, 401)
      return jsonResponse({ error: 'unexpected' }, 500)
    })
    await act(async () => { render(h(App, {}), { container }) })
    await passTime(0)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('forgets the previous workspace boot state and reconnects on the new readiness answer', async () => {
    let finishBeta!: (response: Response) => void
    const betaReadiness = new Promise<Response>((resolve) => { finishBeta = resolve })
    const readReadiness = vi.fn(async (url: string) => {
      // A copy for each read: the gate reads readiness again once the session is asked for, and a body is read once.
      if (url === '/ws/beta/health/ready') return (await betaReadiness).clone()
      return jsonResponse({ ready: false, step: 'starting_executors' }, 503)
    })
    answerReadiness = readReadiness

    await act(async () => {
      registerWorkspaceTargets([
        { id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' },
        { id: 'beta', label: 'Beta', baseUrl: '/ws/beta' },
      ])
    })
    await passTime(0)
    expect(readReadiness).toHaveBeenCalledWith('/ws/alpha/health/ready')
    expect(serverBoot.peek()).toEqual({ kind: 'booting', step: 'starting_executors' })
    expect(gate('booting')).not.toBeNull()
    expect(healthReads).toBe(1)

    await act(async () => { selectWorkspace('beta') })
    await passTime(0)
    expect(readReadiness).toHaveBeenCalledWith('/ws/beta/health/ready')
    expect(healthReads).toBe(1)
    expect(serverBoot.peek()).toBeNull()
    expect(gate('booting')).toBeNull()

    await act(async () => { finishBeta(jsonResponse({ ready: true, phase: 'ready' })) })
    await passTime(0)
    expect(serverBoot.peek()).toEqual({ kind: 'serving' })
    expect(healthReads).toBe(2)
  })

  it('loads existing questions after switching to a workspace with a resumed stream', async () => {
    const beta = { id: 'beta', label: 'Beta', baseUrl: '/ws/beta' }
    const resumeIds: (string | null)[] = []
    vi.mocked(globalThis.fetch).mockImplementation(async (input, init) => {
      const url = String(input)
      if (!url.startsWith('/ws/beta/')) return jsonResponse({}, 503)
      const path = url.slice(beta.baseUrl.length)
      if (path === '/health') return signedOut()
      if (path === '/health/ready') return jsonResponse({ ready: true })
      if (path === '/auth/session' || path === '/api/v1/auth/session') {
        return jsonResponse({ user_id: 'u-beta', csrf_token: 'csrf-beta', expires_at_ms: Date.now() + 3_600_000 })
      }
      if (path === '/api/v1/auth/whoami') {
        const response = jsonResponse({ principal: { kind: 'human', id: 'u-beta' }, role: 'admin' })
        response.headers.set('x-masc-sse-instance-id', 'test-observer')
        response.headers.set('last-event-id', '12')
        return response
      }
      if (path === '/api/v1/auth/events') {
        resumeIds.push(new Headers(init?.headers).get('last-event-id'))
        return new Response(new ReadableStream<Uint8Array>(), {
          status: 200,
          headers: { ...observerHeaders, 'x-masc-sse-replay': 'resumed' },
        })
      }
      if (isKeeperAsksOpenRead(path)) return jsonResponse({ data: gqlKeeperAsksListData([gqlKeeperAsk()]) })
      return jsonResponse({}, 404)
    })
    await act(async () => {
      registerWorkspaceTargets([{ id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' }, beta])
    })
    expect(pendingAsks.peek()).toHaveLength(0)

    await act(async () => { switchWorkspace(beta) })
    await passTime(0)
    expect(resumeIds).toContain('12')
    expect(pendingAsks.peek()).toHaveLength(1)
  })

  it('keeps reconnect available for a responding account server and rechecks auth when ready', async () => {
    answerReadiness = async () => jsonResponse({ ready: false }, 503)
    await passTime(SERVER_BOOT_POLL_MS)
    const prompt = within(gate('unavailable') as HTMLElement)
    expect(prompt.getByRole('heading', { name: 'MASC 서버가 아직 준비되지 않았습니다' })).toBeTruthy()
    expect(prompt.getByRole('button', { name: '다시 연결' })).toBeTruthy()
    expect(gate('booting')).toBeNull()

    answerHealth = signedOut
    answerReadiness = async () => jsonResponse({ ready: true })
    await passTime(SERVER_BOOT_POLL_MS)
    await passTime(0)
    expect(serverBoot.peek()).toEqual({ kind: 'serving' })
    expect(healthReads).toBe(2)
    expect(gate('auth-required')).not.toBeNull()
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
    const gateAlert = gate('unavailable')?.querySelector('[role="alert"]')
    expect(gateAlert).not.toBeNull()
    expect(gateAlert?.contains(button())).toBe(false)
  })
})
