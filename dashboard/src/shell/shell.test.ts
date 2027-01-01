import { toolReceipt } from '../test-support/keeper-decision'
import { observerHeaders } from '../../fixtures/observer/headers'
// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import { h } from '../lib/html'
import { createCommandSearcher } from '../components/primitives/command-search'
import { render, act, fireEvent, waitFor, within } from '@testing-library/react'
import {
  activeWorkspaceId,
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  selectWorkspace,
  sessionEpoch,
} from '../core/auth'
import {
  observerConnected,
  resetObserverStateForTests,
  setObserverSseInstanceId,
  startObserverStream,
  stopObserverStream,
  viewProvenance,
} from '../core/observer'
import * as observer from '../core/observer'
import { readKeeperToolApprovals } from '../api/keeper-tool-approvals'
import { resourceCache } from '../core/resource-cache'
import { DEFAULT_GET_TIMEOUT_MS, TRANSPORT_RETRY_BASE_MS, TRANSPORT_RETRY_MAX_MS } from '../config/constants'
import { schedulePagePath } from '../workspaces/work/schedule-observation'
import { loadSchedulePage } from '../workspaces/work/schedule-read'
import { readOpenKeeperAsks } from '../api/keeper-asks-read'
import { readOpenAsksFeed, readSchedulesFeed } from './notifications/feed'
import { resetTimeWindowForTests } from '../core/time-window'
import { apiGet, apiMutate } from '../core/transport'
import { initUserPrefs, resetUserPrefs, updateUserPrefs } from '../lib/user-prefs'
import { ROUTE, settingsSearchPath } from '../routes/paths'
import { ACCOUNT_SUBROUTES, currentRoute, navigate, OBSERVABILITY_SUBROUTES, resetRouterForTests, resolveRoute, WORKSPACE_NAV } from '../routes/router'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../workspaces/runtime/types'
import { settingsPageOf, settingsPageTitle } from '../workspaces/settings/settings-catalog'
import { inboxGoalsRead } from '../workspaces/work/inbox-goals'
import { App, ShellToastHost } from '../app'
import { CommandPalette, buildPaletteCommands } from './command-palette'
import { FastApprovalStrip } from './fast-approval-strip'
import { IncidentsOverlayBody } from './incidents-overlay'
import { MobileNav } from './mobile-nav'
import { NavRail } from './nav-rail'
import { QueueContextOverlayBody } from './queue-context-overlay'
import type { PendingVerificationItem } from './shell-state'
import {
  activeOverlay,
  buildConnectionInfo,
  closeActiveOverlay,
  hitlSourceStatus,
  hitlLoading,
  commandPaletteOpen,
  currentShellOverlay,
  effectiveHitlSourceStatus,
  formatInboxBadge,
  formatSourceIdentity,
  historicalIncidents,
  inboxPendingCount,
  installShellObservers,
  openInspectDrawer,
  pendingApprovals,
  pendingAsks,
  visibleInboxAsk,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pendingVerifications,
  probeBuildConnectionInfo,
  pushShellToast,
  railExpanded,
  recordIncident,
  readPendingHitlNow,
  refreshPendingHitl,
  resetShellStateForTests,
  shellToasts,
  submitFastToolApproval,
  toggleRail,
  unreadIncidentCount,
  viewportWidth,
} from './shell-state'
import { TopBar } from './top-bar'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../test-support/auth-session'
import { gqlAwaitingGoal, readAwaitingGoals } from '../test-support/awaiting-goals'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'
import { graphqlOperation, parseGraphqlRequest } from '../test-support/graphql-request'
import {
  gqlKeeperAsk,
  gqlKeeperAsksListData,
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
  gqlDashboardGateQueueData,
  gqlDashboardGateQueueUnavailableData,
  gqlScheduledAutomationUnavailableData,
  isDashboardGateQueueRead,
  isKeeperAsksOpenRead,
  isScheduledAutomationPageRead,
} from '../test-support/gate-graphql'
import { makePendingAsk } from '../test-support/pending-ask'
import { stillClock } from '../test-support/still-clock'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

const EMPTY_VERIFICATION_REQUESTS = {
  total: 0,
  truncated: false,
  backlogError: null,
  backlogRecovery: null,
  awaitingUnresolvedTotal: 0,
  unreadableTotal: 0,
  requests: [],
}

const EMPTY_HITL: Readonly<Record<string, object>> = {
  '/api/v1/lane-addons/asks': { asks: [] },
  '/graphql': {
    data: {
      planning: { __typename: 'PlanningSnapshot', goals: [] },
      verificationRequests: EMPTY_VERIFICATION_REQUESTS,
      ...keeperToolApprovalsData(),
      ...gqlKeeperAsksListData(),
      ...gqlDashboardGateQueueData(),
      ...gqlScheduledAutomationPageData(),
    },
  },
}

const EMPTY_ACTIVE_SCHEDULES = {
  data: gqlScheduledAutomationPageData(),
}

// The surrounding menu tests can leave a mock with its own calls. A decision
// needs a fresh queue, including when its preceding read never completes.
function approvalFetch() {
  const previous = globalThis.fetch
  const requests = vi.fn<typeof fetch>()
  globalThis.fetch = requests
  onTestFinished(() => { globalThis.fetch = previous })
  return requests
}

function hitlJson(payload: object, status = 200): Response {
  return new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })
}

/** The waiting lists the Shell reads from GraphQL, by operation name. */
const WAITING_LIST_OPS: ReadonlySet<string> = new Set([
  'KeeperToolApprovalsQuery',
  'KeeperAsksOpenQuery',
  'DashboardGateQueueQuery',
  'InboxGoalsQuery',
  'ShellVerificationRequestsQuery',
])

/** Installs the Shell for a signed-in admin with its frame listeners in hand, on fake timers. */
async function shellOnNotices(answers: Readonly<Record<string, object>> = EMPTY_HITL) {
  vi.useFakeTimers()
  const frames = new Set<observer.ObserverListener>()
  const spy = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    frames.add(listener)
    return () => { frames.delete(listener) }
  })
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) =>
    hitlJson(answers[new URL(String(input), location.href).pathname] ?? {}))
  authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
  const stopShell = installShellObservers(fetchImpl)
  await vi.advanceTimersByTimeAsync(1_000)
  return {
    /** Sends one notice and lists, sorted, the waiting lists read in the second after it. */
    async listsReadAfter(data: unknown): Promise<string[]> {
      fetchImpl.mockClear()
      for (const listener of [...frames]) listener({ id: null, event: 'message', raw: '', data })
      await vi.advanceTimersByTimeAsync(1_000)
      return fetchImpl.mock.calls
        .map(([url]) => parseGraphqlRequest(String(url))?.op ?? '')
        .filter((op) => WAITING_LIST_OPS.has(op))
        .sort()
    },
    stop() {
      stopShell()
      spy.mockRestore()
      vi.useRealTimers()
    },
  }
}

/** Counts `GET /api/v1/lane-addons` calls on the mocked fetch. */
function laneAddonReads(): number {
  return vi.mocked(globalThis.fetch).mock.calls
    .filter(([input]) => String(input).startsWith('/api/v1/lane-addons')).length
}

/** The read the Add-ons tab sends. TopBar sends none for the Lane Add-on menu. */
function readAsTheAddonsTab() {
  return resourceCache.fetch<LaneAddonsPayload>(
    LANE_ADDONS_CACHE_KEY,
    (signal) => apiGet<LaneAddonsPayload>('/api/v1/lane-addons', { signal }),
    { reason: 'mount' },
  )
}

describe('Proposal A+ Shell components', () => {
  let container: HTMLDivElement
  let disposePrefs: () => void

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    resetRouterForTests('/pulse')
    resetShellStateForTests()
    resetUserPrefs()
    disposePrefs = initUserPrefs()
    resourceCache.clearAll()
  })

  afterEach(() => {
    disposePrefs()
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it.each(['before', 'after'])('keeps a warning reported %s the shell handles a workspace change and drops old actions', order => {
    registerWorkspaceTargets([
      { id: 'default', label: 'Current' },
      { id: 'other', label: 'Other', baseUrl: '/ws/other' },
    ])
    const initial = sessionEpoch.peek()
    let warning: number | undefined
    const subscribe = () => sessionEpoch.subscribe(epoch => {
      if (epoch !== initial) warning = pushShellToast('Write outcome unknown', 'warning', 0)
    })
    const early = order === 'before' ? subscribe() : null
    const stopObserving = installShellObservers()
    const stopWriting = early ?? subscribe()
    try {
      openInspectDrawer({ title: 'Workspace log', kind: 'log', data: { source: 'previous workspace' } })
      const old = pushShellToast('Workspace log', 'info', 0, { label: 'Open log', run: vi.fn() })
      expect(shellToasts.peek().some(item => item.id === old)).toBe(true)
      expect(currentShellOverlay.value?.kind).toBe('inspect')
      selectWorkspace('other')
      expect(currentShellOverlay.value).toBeNull()
      expect(activeOverlay.value).toBeNull()
      expect(shellToasts.peek().some(item => item.id === old)).toBe(false)
      expect(shellToasts.peek().some(item => item.id === warning)).toBe(true)
    } finally {
      stopWriting()
      stopObserving()
    }
  })

  it('checks an already expired session once and finishes the sign-out command', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    navigate(ROUTE.workInbox)
    const command = buildPaletteCommands(session).find(c => c.id === 'account:sign-out')!
    const requests: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async input => {
      requests.push(String(input))
      return String(input) === '/health'
        ? Response.json({ account_mode: 'Multi_account' })
        : new Response(null, { status: 401 })
    })
    await command.run()
    expect(requests.filter(path => path === '/auth/logout')).toHaveLength(1)
    expect(requests.filter(path => path === '/auth/session')).toHaveLength(1)
    expect(requests.filter(path => path === '/api/v1/auth/whoami')).toHaveLength(1)
    expect(authSession.peek().kind).toBe('signed_out')
    expect(shellToasts.peek().map(item => item.tone)).toEqual(['info'])
    expect(currentRoute.value.workspace).toBe('account')
  })

  it.each(['still signed in', 'workspace changed'])('does not announce a logout with an unconfirmed result: %s', async outcome => {
    const session = makeSignedInSession()
    authSession.value = session
    const command = buildPaletteCommands(session).find(c => c.id === 'account:sign-out')!
    let release!: () => void
    const hold = new Promise<void>(resolve => { release = resolve })
    const writes: string[] = []
    const check = vi.fn()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async input => {
      switch (String(input)) {
        case '/auth/logout':
          writes.push(String(input))
          return new Response(null, { status: 204 })
        case '/health': return Response.json({ account_mode: 'Multi_account' })
        case '/auth/session':
          check()
          await hold
          return outcome === 'workspace changed'
            ? new Response(null, { status: 401 })
            : Response.json({ user_id: session.accountId, csrf_token: 'renewed' })
        case '/api/v1/auth/whoami':
          return Response.json({ principal: { kind: 'human', id: session.accountId }, role: session.role })
        default: throw new Error('unexpected request')
      }
    })
    const original = command.run()
    try {
      await vi.waitFor(() => expect(check).toHaveBeenCalled())
      expect(shellToasts.peek()).toHaveLength(0)
      await command.run()
      if (outcome === 'workspace changed') {
        selectWorkspace('other')
        authSession.value = { kind: 'signed_out', authMethods: session.authMethods }
      }
    } finally { release() }
    await original
    if (outcome === 'workspace changed') {
      expect(shellToasts.peek()).toHaveLength(0)
      authSession.value = makeSignedInSession({ workspaceId: 'other', accountId: 'next' })
      await command.run()
    } else {
      expect(shellToasts.peek().map(item => item.tone)).toEqual(['warning'])
    }
    expect(writes).toEqual(['/auth/logout'])
  })

  it('withdraws the queue drawer and refuses a saved command when its reader loses access', async () => {
    const shell = await shellOnNotices()
    try {
      const open = buildPaletteCommands(authSession.value).find(command => command.id === 'action:queue-context')!
      open.run()
      expect(currentShellOverlay.value?.kind).toBe('queue_context')
      authSession.value = makePlayerSession()
      expect(currentShellOverlay.value).toBeNull()
      open.run()
      expect(activeOverlay.value).toBeNull()
    } finally { shell.stop() }
  })

  it('opens the shared home from the rail, groups workspaces, marks locked links and collapses for the drawer', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker-1',
      email: 'w@example.com',
      displayName: 'worker-kim',
      role: 'worker',
      csrfToken: 'csrf-1',
      authMethods: AUTH_METHODS,
    })
    viewportWidth.value = 1440

    await act(async () => {
      render(h(NavRail, {}), { container })
    })

    const rail = container.querySelector('.ap-rail')
    expect(rail?.getAttribute('data-expanded')).toBe('true')
    const trunks = WORKSPACE_NAV.filter(item => item.section === 'trunk')
    const footer = WORKSPACE_NAV.filter(item => item.section === 'footer')
    const destinations = (selector: string) => Array.from(container.querySelectorAll<HTMLAnchorElement>(selector), a => a.hash)
    expect(destinations('.ap-rail-trunks a:not(.ap-timeline-link)')).toEqual(trunks.map(item => '#' + item.defaultPath))
    expect(container.querySelector('[data-nav-id="keeper-connectors"]')?.getAttribute('href')).toBe('#/keepers?view=connectors')
    expect(destinations('.ap-rail-footer a')).toEqual(footer.map(item => '#' + item.defaultPath))
    const brand = container.querySelector<HTMLAnchorElement>('.ap-brand-link')!
    await act(async () => { fireEvent.click(brand) })
    expect(currentRoute.value).toEqual(resolveRoute('/'))
    expect(brand.hash).toBe('#' + currentRoute.value.path)
    expect(resolveRoute('/unknown-link?tab=one')).toEqual({ ...currentRoute.value, query: { tab: 'one' } })

    // Worker sees explicit RBAC lock signifier on Models; Settings holds pages a member may open
    expect(container.querySelector('[data-nav-id="settings"]')?.hasAttribute('data-rbac-locked')).toBe(false)
    expect(container.querySelector('[data-nav-id="models"]')?.getAttribute('data-rbac-locked')).toBe('true')
    expect(container.querySelector('[data-nav-id="lanes"]')?.hasAttribute('data-rbac-locked')).toBe(false)
    expect(container.querySelector('[data-nav-id="observability"]')?.hasAttribute('data-rbac-locked')).toBe(false)

    await act(async () => {
      navigate('/settings/connectors')
    })
    const activeSettings = container.querySelector('[data-nav-id="settings"]')
    expect(activeSettings?.classList.contains('is-active')).toBe(true)
    expect(activeSettings?.hasAttribute('data-rbac-locked')).toBe(false)

    // A player is no member of the workspace, so Settings is locked.
    const prevSession = authSession.value
    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'player', authMethods: AUTH_METHODS })
    })
    expect(container.querySelector('[data-nav-id="settings"]')?.getAttribute('data-rbac-locked')).toBe('true')
    await act(async () => {
      authSession.value = prevSession
      navigate('/lanes')
    })

    // Opening Quick-Peek at <=1440px auto-collapses rail to 56px
    await act(async () => {
      openInspectDrawer({ title: 'Diff', kind: 'diff', data: {} })
    })
    expect(railExpanded.value).toBe(false)
    expect(container.querySelector('.ap-rail')?.getAttribute('data-expanded')).toBe('false')

    // Closing overlay restores expanded preference; toggleRail collapses explicitly
    await act(async () => {
      activeOverlay.value = null
    })
    expect(railExpanded.value).toBe(true)
    await act(async () => {
      toggleRail()
    })
    expect(railExpanded.value).toBe(false)
  })

  it('TopBar switches workspace targets (bumping sessionEpoch) and opens provenance popover', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    registerWorkspaceTargets([
      { id: 'default', label: 'Primary Local' },
      { id: 'staging', label: 'Staging MASC', baseUrl: 'http://127.0.0.1:8940' },
    ])

    await act(async () => {
      render(h(TopBar, {}), { container })
    })

    // Provenance pill opens connection/build popover (no permanent amber top warning banner)
    const provBtn = container.querySelector('[data-testid="provenance-pill"]') as HTMLButtonElement
    expect(provBtn.getAttribute('data-provenance')).toBe('SNAPSHOT')
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response(JSON.stringify({ version: '0.81.0' }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    }))
    await act(async () => {
      fireEvent.click(provBtn)
    })
    expect(container.querySelector('.ap-prov-popover')).not.toBeNull()

    // Switch workspace via Top-Left switcher -> bumps sessionEpoch!
    const beforeEpoch = sessionEpoch.value
    const trigger = container.querySelector('[data-testid="account-workspace-switcher"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(trigger)
    })
    const stagingBtn = container.querySelector('[data-workspace-target="staging"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(stagingBtn)
    })
    expect(activeWorkspaceId.value).toBe('staging')
    expect(sessionEpoch.value).toBeGreaterThan(beforeEpoch)
  })

  it('reports unread and inaccessible HITL sources until a successful empty read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })

    let release!: () => void
    const firstRead = new Promise<void>((resolve) => { release = resolve })
    let recovered = false
    const blockedStatuses: Readonly<Record<string, number>> = {
      '/graphql': 403,
    }
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const path = new URL(String(input), location.href).pathname
      const status = blockedStatuses[path]
      if (status && !recovered) {
        await firstRead
        return hitlJson({ error: 'HITL source unavailable' }, status)
      }
      return hitlJson(EMPTY_HITL[path] ?? {})
    })

    await act(async () => {
      render(h('div', {}, h(TopBar, {}), h(FastApprovalStrip, {}), h(QueueContextOverlayBody, {})), { container })
    })
    const askEmpty = '대기 중인 Keeper 질문이 없습니다.'
    const strip = () => container.querySelector('[data-testid="fast-approval-strip"]')
    const inboxBadge = () => container.querySelector('[data-testid="inbox-pill"] .ap-top-count')?.textContent
    expect(container.textContent).toContain('도구 승인 대기 (조회 대기)')
    expect(container.textContent).toContain('열린 Keeper 질문 (조회 대기)')
    expect(container.textContent).not.toContain(askEmpty)
    expect(strip()).toBeNull()
    expect(inboxBadge()).toBe('?')

    release()
    await waitFor(() => {
      expect(container.textContent).toContain('도구 승인 대기 (조회 실패)')
      expect(container.textContent).toContain('열린 Keeper 질문 (조회 실패)')
      expect(container.textContent).toContain('채널 Gate 승인 (조회 실패)')
      expect(container.textContent).toContain('Goal 완료 확인 (조회 실패)')
      expect(container.textContent).toContain('검증 대기 (조회 실패)')
    })
    expect(container.textContent).not.toContain(askEmpty)
    expect(strip()).toBeNull()
    expect(inboxBadge()).toBe('?')

    recovered = true
    await act(async () => { await refreshPendingHitl() })
    expect(container.textContent).toContain(askEmpty)
    expect(strip()).toBeNull()
    expect(inboxBadge()).toBeUndefined()
  })

  it('opens each same-numbered question from the queue drawer with its own Keeper', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const askId = 'shared / ?#'
    const keepers = ['sangsu', 'studio']
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = String(input)
      if (isKeeperAsksOpenRead(url)) {
        return hitlJson({ data: gqlKeeperAsksListData(keepers.map(keeperName => gqlKeeperAsk({ askId, keeperName }))) })
      }
      if (graphqlOperation(url, init) === 'QueueContextOverlayShellQuery') {
        return hitlJson({ data: { dashboardShell: { counts: { keepers: 2, tasks: 0, agents: 0 } } } })
      }
      return hitlJson(EMPTY_HITL[new URL(url, location.href).pathname] ?? {})
    })
    await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })
    for (const keeper of keepers) {
      const button = await within(container).findByRole('button', { name: keeper + ' · 질문 열기' })
      fireEvent.click(button)
      expect(currentRoute.value.entityId).toBe(askId)
      expect(currentRoute.value.query.keeper).toBe(keeper)
    }
  })

  it('on a phone, opens the pending Ask by its ID and skips only the answer currently visible in this session', async () => {
    const ask = makePendingAsk({ askId: 'first' })
    const other = makePendingAsk({ askId: 'a/b #2' })
    await act(async () => {
      viewportWidth.value = 390
      pendingAsks.value = [ask, other]
      visibleInboxAsk.value = { epoch: sessionEpoch.peek(), askId: ask.askId, keeper: ask.keeper }
      render(h(FastApprovalStrip, {}), { container })
    })
    fireEvent.click(container.querySelector('.ap-fast-strip--ask button')!)
    expect(currentRoute.value.entityId).toBe(other.askId)
    expect(currentRoute.value.query.keeper).toBe(other.keeper)
    await act(async () => { pendingAsks.value = [ask] })
    expect(container.querySelector('.ap-fast-strip--ask')).toBeNull()
    await act(async () => { visibleInboxAsk.value = null })
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    expect(currentRoute.value.entityId).not.toBe(ask.askId)
    fireEvent.keyDown(window, { key: 'J', code: 'KeyJ', shiftKey: true })
    expect(currentRoute.value.entityId).toBe(ask.askId)
  })

  it('ignores a retired Inbox Ask shortcut before the shell effect updates', async () => {
    await act(async () => {
      pendingAsks.value = [makePendingAsk()]
      render(h(FastApprovalStrip, {}), { container })
    })
    navigate('/observability/pulse')
    const shortcut = new KeyboardEvent('keydown', { key: 'J', code: 'KeyJ', shiftKey: true, cancelable: true })
    await act(async () => {
      bumpSessionEpoch()
      pendingAsks.value = []
      window.dispatchEvent(shortcut)
    })
    expect(currentRoute.value.path).toBe('/observability/pulse')
    expect(shortcut.defaultPrevented).toBe(false)
  })

  it('FastApprovalStrip renders 0px when clear, wraps mutations in TargetLockedAction, and locks on sessionEpoch drift', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })

    const fetchEmpty: typeof fetch = async (input) => hitlJson(EMPTY_HITL[new URL(String(input), location.href).pathname] ?? {})
    await refreshPendingHitl(fetchEmpty)
    await act(async () => {
      render(h(FastApprovalStrip, {}), { container })
    })
    // 0px when clear
    expect(container.querySelector('[data-testid="fast-approval-strip"]')).toBeNull()

    // Add a pending approval -> strip mounts with immutable TargetLockedAction metadata
    await act(async () => {
      pendingApprovals.value = [{
        approvalId: 'apr-42',
        keeper: 'code-reviewer-sister',
        toolCallId: 'tc-99',
        tool: 'git_push',
        args: '{}',
        question: 'Allow git push?',
        because: 'needs approval',
        askedAt: 1700000000,
        timeoutSec: 600,
        workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true,
        revision: 'rev-7',
      }]
    })

    const strip = container.querySelector('[data-testid="fast-approval-strip"]')
    expect(strip).not.toBeNull()
    expect(strip?.textContent).not.toContain('workspace_id:')
    expect(strip?.textContent).toContain('code-reviewer-sister')

    const tla = strip?.querySelector('.tla')
    expect(tla?.getAttribute('data-locked')).toBe('false')
    expect(tla?.getAttribute('data-workspace-id')).toBe('default')
    expect(tla?.getAttribute('data-keeper')).toBe('code-reviewer-sister')
    expect(tla?.getAttribute('data-request-id')).toBe('apr-42')
    expect(tla?.getAttribute('data-revision')).toBe('rev-7')

    // Bumping sessionEpoch immediately locks the TargetLockedAction and reveals lock identity!
    await act(async () => {
      bumpSessionEpoch()
    })
    expect(strip?.querySelector('.tla')?.getAttribute('data-locked')).toBe('true')
    expect(strip?.textContent).toContain('workspace_id:')
    expect(strip?.textContent).toContain('apr-42')
    expect(strip?.textContent).toContain('rev-7')
    const approveBtn = strip?.querySelector('.btn-primary') as HTMLButtonElement
    expect(approveBtn.disabled).toBe(true)
  })

  it('lists a screen under the name and the menu that open it', () => {
    const row = (path: string) => {
      const found = buildPaletteCommands(makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })).find((c) => c.destination === path)!
      return [found.category, found.label]
    }
    expect([ROUTE.workInbox, ROUTE.accountProviders, ROUTE.runtimeUsage, ROUTE.settingsRepositories].map(row)).toEqual([
      ['작업', '승인 · 질문'], ['내 계정 · 구성원', '내 모델 계정'], ['관측', '사용량 · 비용'], ['설정', 'Git 저장소'],
    ])
  })

  it('finds a screen by every name on the menu that leads to it, in both languages', () => {
    const search = createCommandSearcher(buildPaletteCommands(makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })))
    const tabs = WORKSPACE_NAV.flatMap((nav) => nav.subtabs)
    const segments = [...OBSERVABILITY_SUBROUTES, ...ACCOUNT_SUBROUTES]
    for (const { labelCopy, path } of [...tabs, ...segments]) {
      for (const name of [labelCopy.ko, labelCopy.en]) {
        expect(search.search(name).map(({ item }) => item.destination), name).toContain(path)
      }
    }
  })

  it('finds a single destination by a route or its provider and preference aliases', () => {
    const commands = buildPaletteCommands(makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS }))
    const destinations = commands.flatMap(c => c.destination ? [c.destination] : [])
    expect(new Set(destinations).size).toBe(destinations.length)
    const search = createCommandSearcher(commands)
    for (const [term, path] of [
      ['provider quota', '/observability/quotas/limits'],
      ['microphone', '/account/profile'],
      ['패치베이', '/lanes?view=patchbay'],
      ['모델 흐름', '/lanes?view=patchbay'],
      ['패널 심의', '/lanes?view=patchbay'],
      ['디스크', '/observability/disk'],
      ...['lane', '레인', 'failover', '페일오버', 'routing', '라우팅', 'provider', '제공자', 'runtime', '런타임']
        .map((word) => [word, '/models'] as const),
    ] as const) {
      const result = search.search(term).find(match => match.item.destination === path)
      expect(result?.item.locked).toBe(false)
      result!.item.run()
      expect(window.location.hash).toBe(`#${path}`)
    }
  })

  it('leaves the palette open and the route unchanged when a restricted command is chosen', async () => {
    authSession.value = makePlayerSession()
    navigate('/account/profile')
    commandPaletteOpen.value = true
    await act(async () => { render(h(CommandPalette, {}), { container }) })
    const input = container.querySelector('.ap-cmdk-input')!
    fireEvent.input(input, { target: { value: '권한 묶음' } })
    const item = container.querySelector('[data-command-id="account:permission-sets"]')!
    expect(item.getAttribute('aria-disabled')).toBe('true')
    fireEvent.keyDown(input, { key: 'Enter' })
    fireEvent.click(item)
    expect(currentRoute.value.path).toBe('/account/profile')
    expect(commandPaletteOpen.value).toBe(true)
  })

  it('hands words no command has to the settings search, for those who may open the settings', async () => {
    const admin = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    authSession.value = admin
    commandPaletteOpen.value = true
    await act(async () => { render(h(CommandPalette, {}), { container }) })
    const input = container.querySelector('.ap-cmdk-input')!
    const found = () => container.querySelector('[data-command-id="setting:search"]')
    expect(found()).toBeNull()
    fireEvent.input(input, { target: { value: ' qqqq 간격 ' } })
    expect(found()).not.toBeNull()

    await act(async () => { authSession.value = makePlayerSession() })
    expect(found()).toBeNull()

    await act(async () => { authSession.value = admin })
    fireEvent.keyDown(input, { key: 'Enter' })
    expect(currentRoute.value).toMatchObject({ workspace: 'settings', query: { q: 'qqqq 간격' } })
    expect(currentRoute.value).toEqual(resolveRoute(settingsSearchPath('qqqq 간격')))
    expect(commandPaletteOpen.value).toBe(false)
  })

  it('toggles high contrast from a palette search', async () => {
    commandPaletteOpen.value = true
    await act(async () => {
      render(h(CommandPalette, {}), { container })
    })

    const input = container.querySelector('.ap-cmdk-input') as HTMLInputElement
    await act(async () => {
      fireEvent.input(input, { target: { value: 'High-Contrast' } })
    })
    const hcItem = container.querySelector('[data-command-id="theme:high-contrast"]') as HTMLButtonElement
    expect(hcItem).not.toBeNull()
    await act(async () => {
      fireEvent.click(hcItem)
    })
    expect(document.documentElement.dataset.contrast).toBe('high')
    expect(commandPaletteOpen.value).toBe(false)
  })

  it('Channel 3 Incidents overlay stays strictly isolated from Channel 2 Live SSOT', async () => {
    const beforeProv = viewProvenance.value
    const beforeConn = observerConnected.value
    recordIncident({
      severity: 'error',
      source: 'transport',
      summary: '503 upstream timeout',
      detail: 'GET /api/v1/dashboard/shell',
    })
    expect(unreadIncidentCount.value).toBe(1)
    expect(viewProvenance.value).toBe(beforeProv)
    expect(observerConnected.value).toBe(beforeConn)

    await act(async () => {
      render(h(IncidentsOverlayBody, {}), { container })
    })
    expect(container.textContent).toContain('503 upstream timeout')
    const dismissBtn = container.querySelector('.ap-inc-actions button') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(dismissBtn)
    })
    expect(historicalIncidents.value[0]?.dismissed).toBe(true)
  })

  it('shows the way to the incidents while one is unread or their drawer is open', async () => {
    const button = () => container.querySelector<HTMLButtonElement>('[data-testid="incidents-pill"]')
    await act(async () => { render(h(TopBar, {}), { container }) })
    expect(button()).toBeNull()
    await act(async () => { recordIncident({ severity: 'error', source: 'transport', summary: '503', detail: 'GET /' }) })
    button()!.focus()
    await act(async () => { fireEvent.click(button()!) })
    expect(unreadIncidentCount.value).toBe(0)
    expect(activeOverlay.value?.kind).toBe('incidents')
    expect(button()).not.toBeNull()
    await act(async () => { closeActiveOverlay() })
    expect(button()).toBeNull()
    // The button is gone, and the keyboard is not lost with it.
    expect(container.contains(document.activeElement)).toBe(true)
  })

  it('opens each workspace in its declared phone location and preserves focus when changing language', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await act(async () => { render(h(MobileNav, {}), { container }) })
    const ui = within(container)
    const bar = ui.getByRole('navigation', { name: '모바일 탐색' })
    const primary = WORKSPACE_NAV.filter(item => item.mobile === 'tab')
    expect(within(bar).getAllByRole('link')).toHaveLength(primary.length)
    for (const item of primary) {
      const link = bar.querySelector<HTMLAnchorElement>(`[data-mobile-nav-id="${item.id}"]`)!
      await act(async () => { fireEvent.click(link) })
      expect(currentRoute.value.workspace).toBe(item.id)
      expect(link.getAttribute('aria-current')).toBe('page')
      if (item.id === 'work') expect(currentRoute.value.path).toBe(ROUTE.workInbox)
    }
    const trigger = within(bar).getByRole('button', { name: '더 보기' })
    await act(async () => { fireEvent.click(trigger) })
    const sheet = ui.getByRole('dialog', { name: '더 보기' })
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    expect(ui.getByRole('dialog', { name: 'More' })).toBe(sheet)
    expect(ui.getByRole('navigation', { name: 'Mobile navigation' })).toBe(bar)
    expect(within(bar).getByRole('button', { name: 'More' })).toBe(trigger)
    const queue = () => within(sheet).queryByRole('button', { name: 'Queue & Context' })
    expect(queue()).not.toBeNull()
    await act(async () => { authSession.value = makePlayerSession() })
    expect(queue()).toBeNull()
    await act(async () => { authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS }) })
    expect(queue()).not.toBeNull()
    expect(document.activeElement).toBe(within(sheet).getByRole('button', { name: 'Close' }))
    await act(async () => { fireEvent.keyDown(document.activeElement!, { key: 'Escape' }) })
    expect(ui.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(trigger)
    for (const item of WORKSPACE_NAV.filter(item => item.mobile === 'more')) {
      await act(async () => { fireEvent.click(trigger) })
      const menu = within(ui.getByRole('dialog', { name: 'More' }))
      await act(async () => { fireEvent.click(menu.getByRole('button', { name: item.labelCopy.en })) })
      expect(currentRoute.value.workspace).toBe(item.id)
      expect(ui.queryByRole('dialog')).toBeNull()
    }
    await act(async () => { updateUserPrefs({ language: 'ko' }) })
  })

  it('CommandPalette ignores IME composing Enter, scrolls active option into view on ArrowDown, and FastApprovalStrip ignores shortcuts while palette is open', async () => {
    commandPaletteOpen.value = true
    pendingApprovals.value = [{
      approvalId: 'apr-ime-1',
      keeper: 'code-reviewer-sister',
      toolCallId: 'tc-ime-1',
      tool: 'git_push',
      args: '{}',
      question: 'Allow?',
      because: 'guard',
      askedAt: 1700000000,
      timeoutSec: 600,
      workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true,
      revision: 'rev-1',
    }]
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{}', { status: 200 }))
    const scrollSpy = vi.fn()
    HTMLElement.prototype.scrollIntoView = scrollSpy

    await act(async () => {
      render(h('div', {}, h(FastApprovalStrip, {}), h(CommandPalette, {})), { container })
    })

    const input = container.querySelector('.ap-cmdk-input') as HTMLInputElement
    // IME composing Enter must NOT execute or close CommandPalette
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Enter', isComposing: true })
      fireEvent.keyDown(input, { key: 'Enter', repeat: true })
      fireEvent.keyDown(input, { key: 'Enter', ctrlKey: true })
    })
    expect(commandPaletteOpen.value).toBe(true)

    // ArrowDown scrolls selected command into view
    scrollSpy.mockClear()
    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    expect(scrollSpy).toHaveBeenCalledWith({ block: 'nearest' })

    // FastApprovalStrip must NOT fire approval when Y is pressed while CommandPalette is open
    await act(async () => {
      fireEvent.keyDown(window, { key: 'y' })
    })
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('unifies Gate, Goal Confirmation, Verification, and Schedules across inboxPendingCount, FastApprovalStrip, and QueueContextOverlayBody', async () => {
    const gates = [{
      id: 'g-1', keeper: 'sangsu', toolName: 'masc_git_push', phase: 'human_required', waitsForPerson: true,
      waitingSec: 42, requestedAt: null, workspaceId: 'default', pushedToOperator: null,
    }]
    const verifs: PendingVerificationItem[] = [{
      requestId: 'vr-1', taskId: 't-1', title: 'Verify fix', worker: 'dreamer',
      waitingSinceMs: null, review: { kind: 'absent' }, workspaceId: 'default',
    }]

    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    pendingGateApprovals.value = gates
    pendingVerifications.value = verifs
    await readAwaitingGoals(gqlAwaitingGoal('goal-1', { title: 'Release v0.83' }))
    expect(inboxPendingCount.value).toBe(2)

    await act(async () => {
      render(h(FastApprovalStrip, {}), { container })
    })
    const tag = () => container.querySelector('.ap-fast-pill')?.textContent
    expect(tag()).toContain('2')
    expect(container.textContent).toContain('masc_git_push')

    pendingGateApprovals.value = []
    await act(async () => {
      render(h(FastApprovalStrip, {}), { container })
    })
    expect(tag()).not.toMatch(/\d/)
    expect(container.textContent).toContain('Release v0.83')

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (d: unknown) => new Response(JSON.stringify(d), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'QueueContextOverlayShellQuery') {
        return json({ data: { dashboardShell: { counts: { keepers: 3, tasks: 7, agents: 2 } } } })
      }
      if (isScheduledAutomationPageRead(url)) {
        return json({
          data: gqlScheduledAutomationPageData(
            [
              gqlScheduleRequestFromRest({
                schedule_id: 'sc-1',
                status: 'scheduled',
                payload_keeper_name: 'sangsu',
                payload_summary: 'Nightly patrol',
                next_due_at: 1795651200,
                next_due_at_iso: '2026-11-26T00:00:00Z',
              }),
            ],
            { requestCount: 2, truncated: true },
          ),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData() })
      if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) {
        return json({
          data: gqlDashboardGateQueueData([
            {
              approvalId: 'g-1',
              keeperName: 'sangsu',
              toolName: 'masc_git_push',
              sequence: 1,
              phase: 'HUMAN_REQUIRED',
              waitingSec: 42,
              requestedAt: 1800000000.5,
            },
          ]),
        })
      }
      if (url.startsWith('/graphql')) {
        return json({
          data: {
            planning: {
              __typename: 'PlanningSnapshot',
              goals: [gqlAwaitingGoal('goal-2', { title: 'Release v0.84', updatedAt: '2026-11-25T00:00:00Z' })],
            },
            verificationRequests: {
              ...EMPTY_VERIFICATION_REQUESTS,
              total: 1,
              requests: [{
                requestId: 'vr-1',
                taskId: 't-1',
                taskTitle: 'Verify fix',
                createdAt: '2026-11-25T00:00:00Z',
                submittedBy: 'dreamer',
                review: { state: 'UNOBSERVED', detail: '', actor: '' },
              }],
            },
          },
        })
      }
      return json({})
    }))

    // A notice said the Goals changed, so the overlay reads them again too.
    inboxGoalsRead.invalidate()
    await act(async () => {
      render(h(QueueContextOverlayBody, {}), { container })
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 30))
    })
    expect(container.textContent).toContain('채널 Gate 승인 (1)')
    // The read keeps the instant the row began to wait, beside the server's count of seconds.
    expect(pendingGateApprovals.value).toMatchObject([
      { id: 'g-1', phase: 'human_required', waitingSec: 42, requestedAt: 1800000000.5 },
    ])
    expect(container.textContent).toContain('Goal 완료 확인 (1)')
    expect(pendingGoalConfirmations.value).toMatchObject([
      { goalId: 'goal-2', title: 'Release v0.84', updatedAt: '2026-11-25T00:00:00Z' },
    ])
    expect(container.textContent).toContain('검증 대기 (1)')
    expect(container.textContent).toContain('Nightly patrol')
    expect(container.textContent).toContain('due=2026-11-26T00:00:00Z')
    expect(container.textContent).toContain('표시 제한으로 일부 예약만 표시됩니다')

    // Gate unavailable reads operator_detail and deduplicates consecutive identical incidents
    const unavailFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (d: unknown) => new Response(JSON.stringify(d), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isDashboardGateQueueRead(url)) {
        return json({ data: gqlDashboardGateQueueUnavailableData('gate store locked') })
      }
      if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData() })
      if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData() })
      if (url === '/api/v1/lane-addons/asks') return json({ asks: [] })
      if (url.includes('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            verificationRequests: EMPTY_VERIFICATION_REQUESTS,
          },
        })
      }
      return json({})
    })
    resetShellStateForTests()
    await refreshPendingHitl(unavailFetch as unknown as typeof fetch)
    await refreshPendingHitl(unavailFetch as unknown as typeof fetch)
    expect(historicalIncidents.value).toHaveLength(1)
    expect(historicalIncidents.value[0]?.detail).toBe('gate store locked')
    vi.unstubAllGlobals()
  })

  it('refreshPendingHitl applies healthy sources immediately while another source hangs, then times out the hung source into an incident', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const json = (d: unknown) =>
      new Response(JSON.stringify(d), { status: 200, headers: { 'content-type': 'application/json' } })

    const hangingFetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'ShellVerificationRequestsQuery') {
        // Simulate a hung endpoint that never responds (even ignores AbortSignal)
        return new Promise<Response>(() => {})
      }
      if (isKeeperToolApprovalsRead(url)) {
        return Promise.resolve(json({
          data: keeperToolApprovalsData([{
            approvalId: 'apr-fast-1',
            keeperName: 'sangsu',
            toolCallId: 'tc-1',
            tool: 'git_push',
            args: '{}',
            question: 'Allow push?',
            because: 'guard',
          }]),
        }))
      }
      if (isKeeperAsksOpenRead(url)) {
        return Promise.resolve(json({
          data: gqlKeeperAsksListData([
            gqlKeeperAsk({
              askId: 'ask-fast-1',
              keeperName: 'sangsu',
              questions: [
                {
                  questionId: 'q1',
                  header: '확인',
                  prompt: 'Proceed?',
                  mode: 'SINGLE',
                  freeText: { hint: null },
                  choices: [],
                },
              ],
            }),
          ]),
        }))
      }
      if (isDashboardGateQueueRead(url)) return Promise.resolve(json({ data: gqlDashboardGateQueueData() }))
      if (url.includes('/graphql')) return Promise.resolve(json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } }))
      return Promise.resolve(json({}))
    })

    const refreshPromise = refreshPendingHitl(hangingFetch as unknown as typeof fetch, { timeoutMs: 60 })
    // Even BEFORE the 60ms timeout fires on /verification/requests, approvals & asks must already be applied!
    await new Promise((r) => setTimeout(r, 15))
    expect(pendingApprovals.value.map((a) => a.approvalId)).toEqual(['apr-fast-1'])
    expect(inboxPendingCount.value).toBe(2)

    // Once the hung request hits timeoutMs, refresh finishes cleanly and records an explicit timeout incident
    await refreshPromise
    expect(historicalIncidents.value.some((inc) => inc.source === 'verification' && inc.summary.includes('timeout'))).toBe(true)
  })

  it('keeps other HITL sources live and resumes approvals after recovery', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let reject = true
    const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
      const path = new URL(String(input), location.href).pathname
      return reject && isKeeperToolApprovalsRead(String(input))
        ? new Response('{}', { status: 401 }) : hitlJson(EMPTY_HITL[path] ?? {})
    })
    await refreshPendingHitl(fetchImpl)
    fetchImpl.mockClear()
    await refreshPendingHitl(fetchImpl, { sources: ['asks', 'approvals'] })
    expect(fetchImpl.mock.calls.map(([url]) => parseGraphqlRequest(String(url))?.op)).toEqual(['KeeperAsksOpenQuery'])
    reject = false
    await refreshPendingHitl(fetchImpl)
    fetchImpl.mockClear()
    await refreshPendingHitl(fetchImpl, { sources: ['approvals'] })
    expect(fetchImpl).toHaveBeenCalledOnce()
  })

  it('reads a list that failed at the transport again by itself, later each time, until it answers', async () => {
    vi.useFakeTimers()
    vi.spyOn(Math, 'random').mockReturnValue(0)
    try {
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
      let offline = true
      const afterOutage: Readonly<Record<string, object>> = {
        InboxGoalsQuery: { planning: { __typename: 'PlanningSnapshot', goals: [gqlAwaitingGoal('goal-after-outage')] } },
        KeeperToolApprovalsQuery: keeperToolApprovalsData([{ approvalId: 'apr-after-outage' }]),
      }
      const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isKeeperAsksOpenRead(url)) return hitlJson({ error: 'not a member' }, 403)
        const data = afterOutage[parseGraphqlRequest(url)?.op ?? '']
        if (!data) return hitlJson(EMPTY_HITL[new URL(url, location.href).pathname] ?? {})
        return offline ? hitlJson({ error: 'store offline' }, 503) : hitlJson({ data })
      })
      // The Goals are read with the Inbox, so the Shell reads them again with the page's own `fetch`.
      vi.stubGlobal('fetch', fetchImpl)
      const operations = () => fetchImpl.mock.calls.map(([url]) => parseGraphqlRequest(String(url))?.op).sort()
      await refreshPendingHitl(fetchImpl)
      expect(hitlSourceStatus.value)
        .toMatchObject({ approvals: { kind: 'failed' }, asks: { kind: 'failed' }, planning: { kind: 'failed' } })
      fetchImpl.mockClear()

      await vi.advanceTimersByTimeAsync(TRANSPORT_RETRY_BASE_MS)
      expect(operations()).toEqual(['InboxGoalsQuery', 'KeeperToolApprovalsQuery'])
      expect(historicalIncidents.value.filter(({ source }) => source === 'planning')).toHaveLength(1)
      offline = false
      await vi.advanceTimersByTimeAsync(TRANSPORT_RETRY_BASE_MS * 2 - 1)
      expect(fetchImpl).toHaveBeenCalledTimes(2)
      await vi.advanceTimersByTimeAsync(1)
      expect(operations())
        .toEqual(['InboxGoalsQuery', 'InboxGoalsQuery', 'KeeperToolApprovalsQuery', 'KeeperToolApprovalsQuery'])
      expect(hitlSourceStatus.value).toMatchObject({ approvals: { kind: 'ok' }, planning: { kind: 'ok' } })
      expect(pendingApprovals.value.map(({ approvalId }) => approvalId)).toEqual(['apr-after-outage'])
      expect(pendingGoalConfirmations.value.map(({ goalId }) => goalId)).toEqual(['goal-after-outage'])

      // Neither a list that answered nor the one the server refused is read on a timer.
      await vi.advanceTimersByTimeAsync(TRANSPORT_RETRY_MAX_MS * 2)
      expect(fetchImpl).toHaveBeenCalledTimes(4)
    } finally {
      vi.useRealTimers()
      vi.unstubAllGlobals()
    }
  })

  it('drops a read that does not answer when a person asks to read now, and reads at once', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const signals: AbortSignal[] = []
    let hang = true
    const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (!isKeeperAsksOpenRead(url)) return hitlJson(EMPTY_HITL[new URL(url, location.href).pathname] ?? {})
      if (init?.signal) signals.push(init.signal)
      if (hang) return new Promise<Response>(() => {})
      return hitlJson({ data: gqlKeeperAsksListData() })
    })
    void refreshPendingHitl(fetchImpl)
    await waitFor(() => expect(signals).toHaveLength(1))

    hang = false
    await readPendingHitlNow(fetchImpl)
    expect(signals).toHaveLength(2)
    expect(signals[0]?.aborted).toBe(true)
    expect(hitlSourceStatus.value.asks.kind).toBe('ok')
    expect(hitlLoading.value).toBe(false)
  })

  it('reads again after a read now when the list changed during the read it dropped', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let asksRequests = 0
    let release!: () => void
    const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (!isKeeperAsksOpenRead(url)) return hitlJson(EMPTY_HITL[new URL(url, location.href).pathname] ?? {})
      asksRequests += 1
      if (asksRequests > 1) return hitlJson({ data: gqlKeeperAsksListData([gqlKeeperAsk({ askId: 'ask-after' })]) })
      return new Promise<Response>(resolve => {
        release = () => resolve(hitlJson({ data: gqlKeeperAsksListData([gqlKeeperAsk({ askId: 'ask-before' })]) }))
      })
    })
    // The notification feed and Inbox read the same query with no deadline, so the request the shell
    // drops stays out, and the shell's next read is answered by it.
    const held = readOpenKeeperAsks({ fetchImpl })
    await waitFor(() => expect(asksRequests).toBe(1))
    void refreshPendingHitl(fetchImpl, { sources: ['asks'] })
    // The list changes while that request is out.
    void refreshPendingHitl(fetchImpl, { sources: ['asks'] })
    const readNow = readPendingHitlNow(fetchImpl)
    await new Promise<void>(resolve => setTimeout(resolve, 0))
    release()
    await held
    // The read now settles once the read that follows has answered, as a read coalesced into one does.
    await readNow
    expect(pendingAsks.value.map(ask => ask.askId)).toEqual(['ask-after'])
    expect(asksRequests).toBe(2)
  })

  it('reads each waiting list again on the notices that name it', async () => {
    const shell = await shellOnNotices()
    const topic = (name: string) =>
      ({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: name, scope: ['workspace'] })
    try {
      expect(await shell.listsReadAfter(topic('keeper_asks'))).toEqual(['KeeperAsksOpenQuery'])
      expect(await shell.listsReadAfter(topic('tool_approval_waits'))).toEqual(['KeeperToolApprovalsQuery'])
      expect(await shell.listsReadAfter(topic('gate_queue'))).toEqual(['DashboardGateQueueQuery'])
      expect(await shell.listsReadAfter({ type: 'workspace_dataset_changed', dataset: 'goals' }))
        .toEqual(['InboxGoalsQuery'])
      expect(await shell.listsReadAfter(topic('verification_requests')))
        .toEqual(['InboxGoalsQuery', 'ShellVerificationRequestsQuery'])
      // The rules and the modes name no waiting list. A lane's Gate mode also sends `gate_queue`
      // (lib/server/server_dashboard_observation_broadcast.ml), and that reads the queue.
      expect(await shell.listsReadAfter(topic('gate_policy'))).toEqual([])
      expect(await shell.listsReadAfter(topic('tool_approval_mode'))).toEqual([])
      // The raw events come with the topics of the same commit, so they read nothing themselves.
      expect(await shell.listsReadAfter({ type: 'keeper_asks_changed', keeper_name: 'k1' })).toEqual([])
      expect(await shell.listsReadAfter({ type: 'keeper_tool_approval_mode_changed', keeper_name: 'k1' })).toEqual([])
      expect(await shell.listsReadAfter({ type: 'gate_mode_changed' })).toEqual([])
    } finally {
      shell.stop()
    }
  })

  it('counts the open question of an installed Add-on with the Inbox until a notice says that it was answered', async () => {
    const asks = [{
      declaration_id: 'studio', title: 'Design Studio', ask_id: 'slow-bread:3', asked_at: 1_798_000_000, context: null,
      questions: [{
        question_id: 'which', header: '디자인 고르기', prompt: '어느 쪽이 가게 앞 같으세요?', mode: 'single', free_text: {}, choices: [],
      }],
    }]
    const answers: Record<string, object> = { ...EMPTY_HITL, '/api/v1/lane-addons/asks': { asks } }
    const shell = await shellOnNotices(answers)
    const notice = {
      type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'installation_asks', scope: ['workspace'],
    }
    try {
      await shell.listsReadAfter(notice)
      expect(inboxPendingCount.value).toBe(1)
      answers['/api/v1/lane-addons/asks'] = { asks: [] }
      await shell.listsReadAfter(notice)
      expect(inboxPendingCount.value).toBe(0)
    } finally {
      shell.stop()
    }
  })

  it('reads every waiting list on a notice with a name this build lacks, and records the name once', async () => {
    const shell = await shellOnNotices()
    const unknownTopic = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'lamp_memory', scope: ['workspace'] }
    const everyList = [...WAITING_LIST_OPS].sort()
    try {
      expect(await shell.listsReadAfter(unknownTopic)).toEqual(everyList)
      expect(await shell.listsReadAfter(unknownTopic)).toEqual(everyList)
      expect(historicalIncidents.value.filter((incident) =>
        incident.summary === 'Observer notice with an unknown name: lamp_memory')).toHaveLength(1)
    } finally {
      shell.stop()
    }
  })

  it('leaves an in-flight full refresh intact when a rejected source notifies', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
      const path = new URL(String(input), location.href).pathname
      if (isKeeperToolApprovalsRead(String(input))) return new Response('{}', { status: 401 })
      await held
      return hitlJson(EMPTY_HITL[path] ?? {})
    })
    const full = refreshPendingHitl(fetchImpl)
    await waitFor(() => expect(hitlSourceStatus.value.approvals.kind).toBe('failed'))
    await refreshPendingHitl(fetchImpl, { sources: ['approvals'] })
    release()
    await full
    expect(hitlLoading.value).toBe(false)
    expect(hitlSourceStatus.value.asks.kind).toBe('ok')
    expect(fetchImpl.mock.calls.filter(([url]) => isKeeperToolApprovalsRead(String(url)))).toHaveLength(1)
  })

  it('refreshPendingHitl stops observer-driven refires once credentials are rejected in the epoch (#56018)', async () => {
    const session = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    authSession.value = session
    const rejectedFetch = vi.fn(async (input: RequestInfo | URL) => String(input) === '/api/v1/auth/whoami'
      ? hitlJson({ principal: { kind: 'human', id: session.accountId }, role: session.role })
      : hitlJson({ auth_error_code: 'invalid' }, 401))
    const fetchImpl = rejectedFetch as unknown as typeof fetch

    // First full refresh retries the rejected paths and marks this epoch.
    await refreshPendingHitl(fetchImpl)
    expect(rejectedFetch.mock.calls.length).toBeGreaterThan(0)

    // Observer-driven (subset sources) refires are suppressed in this epoch.
    const before = rejectedFetch.mock.calls.length
    await refreshPendingHitl(fetchImpl, { sources: ['approvals'] })
    expect(rejectedFetch.mock.calls.length).toBe(before)

    // An explicit full refresh still retries once (credential rotation recovery).
    await refreshPendingHitl(fetchImpl)
    expect(rejectedFetch.mock.calls.length).toBeGreaterThan(before)

    // Suppression remains after that retry re-confirmed the rejection.
    const settled = rejectedFetch.mock.calls.length
    await refreshPendingHitl(fetchImpl, { sources: ['gate'] })
    expect(rejectedFetch.mock.calls.length).toBe(settled)

    // An epoch change (rotation/re-auth) releases the suppression.
    bumpSessionEpoch()
    await refreshPendingHitl(fetchImpl, { sources: ['approvals'] })
    expect(rejectedFetch.mock.calls.length).toBeGreaterThan(settled)
  })

  it('fetches every HITL source in unified RBAC, locks tool approval mutations for Workers, and surfaces source failures honestly without imposing a default timeout on apiMutate', async () => {
    // 1. P2-1: apiMutate has NO implicit 15s default timeout (must not abort slow mutations)
    vi.useFakeTimers()
    try {
      let resolveSlow!: (r: Response) => void
      const slowFetch = vi.fn(() => new Promise<Response>((r) => { resolveSlow = r }))
      const mutPromise = apiMutate('POST', '/api/v1/tools/slow_op', { ok: true }, { fetchImpl: slowFetch as unknown as typeof fetch })
      await vi.advanceTimersByTimeAsync(20_000)
      resolveSlow(new Response(JSON.stringify({ ok: true }), { status: 200, headers: { 'content-type': 'application/json' } }))
      const mutRes = await mutPromise
      expect(mutRes.ok).toBe(true)
    } finally {
      vi.useRealTimers()
    }

    // 2. Signed-in Worker reads every HITL source; FastApprovalStrip shows pending approval read-only (Admin-only decision)
    authSession.value = makeSignedInSession({
      accountId: 'acc-worker-1',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker-1',
      authMethods: AUTH_METHODS,
    })
    const requestedUrls: string[] = []
    const unifiedFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (d: unknown) => new Response(JSON.stringify(d), { status: 200, headers: { 'content-type': 'application/json' } })
      if (isKeeperToolApprovalsRead(url)) {
        return json({
          data: keeperToolApprovalsData([{
            approvalId: 'apr-worker-view',
            keeperName: 'sangsu',
            toolCallId: 'tc-w1',
            tool: 'git_push',
            args: '{}',
            question: 'Allow push?',
            because: 'guard',
            viewerCanAnswer: false,
          }]),
        })
      }
      if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData() })
      if (isScheduledAutomationPageRead(url)) return json(EMPTY_ACTIVE_SCHEDULES)
      if (isDashboardGateQueueRead(url)) return json({ data: gqlDashboardGateQueueData() })
      if (graphqlOperation(url, init) === 'QueueContextOverlayShellQuery') {
        return json({ data: { dashboardShell: { counts: { keepers: 2, tasks: 4, agents: 1 } } } })
      }
      if (url.includes('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            verificationRequests: EMPTY_VERIFICATION_REQUESTS,
          },
        })
      }
      return json({})
    })
    vi.stubGlobal('fetch', unifiedFetch)

    await refreshPendingHitl(unifiedFetch as unknown as typeof fetch)
    expect(requestedUrls.some(isKeeperToolApprovalsRead)).toBe(true)
    expect(requestedUrls.some(isKeeperAsksOpenRead)).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)

    await act(async () => {
      render(h('div', {}, h(FastApprovalStrip, {}), h(QueueContextOverlayBody, {})), { container })
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 30))
    })

    const strip = container.querySelector('[data-testid="fast-approval-strip"]')
    expect(strip).not.toBeNull()
    expect(strip?.querySelector('[data-testid="fast-approval-locked"]')?.textContent).toContain('답할 권한 없음')
    expect(strip?.querySelector('.ap-fast-deny')).toBeNull()

    // 3. Source failure surfaces explicit (조회 실패) in Quick-Peek
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const failFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (d: unknown) => new Response(JSON.stringify(d), { status: 200, headers: { 'content-type': 'application/json' } })
      if (isKeeperToolApprovalsRead(url)) {
        return new Response(JSON.stringify({ error: 'approval store offline' }), { status: 503, headers: { 'content-type': 'application/json' } })
      }
      if (graphqlOperation(url, init) === 'QueueContextOverlayShellQuery') {
        return json({ data: { dashboardShell: { counts: { keepers: 2, tasks: 4, agents: 1 } } } })
      }
      if (isScheduledAutomationPageRead(url)) return json(EMPTY_ACTIVE_SCHEDULES)
      if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return json({ data: gqlDashboardGateQueueData() })
      if (url.includes('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            verificationRequests: EMPTY_VERIFICATION_REQUESTS,
          },
        })
      }
      return json({})
    })
    vi.stubGlobal('fetch', failFetch)
    await refreshPendingHitl(failFetch as unknown as typeof fetch)
    await act(async () => {
      render(h('div', {}, h(FastApprovalStrip, {}), h(QueueContextOverlayBody, {})), { container })
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 30))
    })
    expect(container.textContent).toContain('도구 승인 대기 (조회 실패)')
    expect(container.textContent).toContain('도구 승인 조회 실패')
    expect(container.textContent).toContain('일부 미확인')
    vi.unstubAllGlobals()
  })

  it('shows verification queue coverage, recovery, and failure with the applicable rows', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const json = (d: unknown) =>
      new Response(JSON.stringify(d), { status: 200, headers: { 'content-type': 'application/json' } })

    let verifPayload: Record<string, unknown> = {
      total: 0,
      truncated: false,
      requests: [],
      backlogError: null,
      backlogRecovery: null,
      unreadableTotal: 2,
      awaitingUnresolvedTotal: 0,
    }
    const verifFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'QueueContextOverlayShellQuery') {
        return json({ data: { dashboardShell: { counts: { keepers: 1, tasks: 2, agents: 1 } } } })
      }
      if (isScheduledAutomationPageRead(url)) {
        return json(EMPTY_ACTIVE_SCHEDULES)
      }
      if (operation === 'ShellVerificationRequestsQuery') {
        return json({ data: { verificationRequests: verifPayload } })
      }
      for (const [prefix, body] of Object.entries(EMPTY_HITL)) {
        if (url.includes(prefix)) return json(body)
      }
      return json({})
    })
    vi.stubGlobal('fetch', verifFetch)

    // 1. Empty readable list + unreadable_total > 0 -> must surface failure in Quick-Peek instead of hiding as confirmed empty
    await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    expect(pendingVerifications.value).toHaveLength(0)
    expect(effectiveHitlSourceStatus.value.verification).toMatchObject({
      kind: 'partial',
      message: expect.stringContaining('읽기 불가 2건'),
    })
    expect(historicalIncidents.value.some((i) => i.source === 'verification' && i.detail?.includes('2'))).toBe(true)

    await act(async () => {
      render(h(QueueContextOverlayBody, {}), { container })
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 20))
    })
    expect(container.textContent).toContain('검증 일부만 확인')
    expect(container.textContent).toContain('검증 대기 (일부만 확인)')
    expect(container.textContent).toContain('읽기 불가 2건')

    // The longest wait comes first; a row without a readable time comes last.
    const waiting = (requestId: string, createdAt: string, state: string) => ({
      requestId, taskId: `t-${requestId}`, taskTitle: requestId, createdAt, submittedBy: 'sangsu', review: { state, detail: 'why', actor: '' },
    })
    verifPayload = {
      total: 3,
      truncated: false,
      requests: [
        waiting('untimed', 'yesterday', 'UNOBSERVED'),
        waiting('later', '2026-11-25T01:00:00Z', 'NOT_REVIEWED'),
        waiting('sooner', '2026-11-25T00:00:00Z', 'RUNNING'),
      ],
      backlogError: null,
      backlogRecovery: null,
      unreadableTotal: 0,
      awaitingUnresolvedTotal: 0,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(pendingVerifications.value.map(({ requestId, waitingSinceMs, review }) => [requestId, waitingSinceMs, review])).toEqual([
      ['sooner', Date.parse('2026-11-25T00:00:00Z'), { kind: 'running', detail: 'why' }],
      ['later', Date.parse('2026-11-25T01:00:00Z'), { kind: 'stopped', cause: 'not_reviewed', detail: 'why' }],
      ['untimed', null, { kind: 'unobserved', detail: 'why' }],
    ])

    // 2. Readable awaiting item + awaiting_unresolved_total > 0 -> keep readable item while flagging partial failure
    verifPayload = {
      total: 1,
      truncated: false,
      requests: [{
        requestId: 'vr-live',
        taskId: 't-7',
        taskTitle: 'Review patch',
        createdAt: '2026-11-25T00:00:00Z',
        submittedBy: 'sangsu',
        review: { state: 'UNOBSERVED', detail: '', actor: '' },
      }],
      backlogError: null,
      backlogRecovery: null,
      unreadableTotal: 0,
      awaitingUnresolvedTotal: 1,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(pendingVerifications.value.map((v) => v.requestId)).toEqual(['vr-live'])
    expect(effectiveHitlSourceStatus.value.verification).toMatchObject({
      kind: 'partial',
      message: expect.stringContaining('대기 기록 누락 1건'),
    })
    expect(container.textContent).toContain('검증 대기 (1 · 일부만 확인)')
    expect(container.textContent).toContain('Review patch')
    expect(container.textContent).toContain('대기 기록 누락 1건')

    // A bad snapshot cannot clear the last queue or displace its one visible request.
    const duplicate = waiting('dup', '2026-11-25T00:00:00Z', 'RUNNING')
    for (const change of [
      { awaitingUnresolvedTotal: null }, { unreadableTotal: 1.5 }, { truncated: null },
      { total: 1 }, { total: 2, requests: [duplicate, duplicate] },
      { total: 1, requests: [{ ...duplicate, taskId: '' }] },
    ]) {
      verifPayload = { ...EMPTY_VERIFICATION_REQUESTS, ...change }
      await act(async () => { await refreshPendingHitl(verifFetch as unknown as typeof fetch) })
      expect(effectiveHitlSourceStatus.value.verification).toMatchObject({ kind: 'failed' })
      expect(pendingVerifications.value.map(row => row.requestId)).toEqual(['vr-live'])
    }

    verifPayload = {
      total: 0,
      truncated: false,
      requests: [],
      backlogError: 'backlog locked',
      backlogRecovery: null,
      unreadableTotal: 4,
      awaitingUnresolvedTotal: 0,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(effectiveHitlSourceStatus.value.verification).toMatchObject({ kind: 'failed' })
    expect(container.textContent).toContain('backlog locked')
    expect(container.textContent).toContain('읽기 불가 4건')
    expect(container.textContent).toContain('마지막으로 읽은 검증 대기열을 표시합니다')
    expect(container.textContent).toContain('Review patch')

    verifPayload = {
      total: 0,
      truncated: false,
      requests: [],
      backlogError: null,
      backlogRecovery: 'last durable snapshot',
      unreadableTotal: 0,
      awaitingUnresolvedTotal: 0,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(effectiveHitlSourceStatus.value.verification).toMatchObject({ kind: 'recovered' })
    expect(container.textContent).toContain('검증 대기 (복구본 · 읽기 전용)')
    expect(container.textContent).toContain('last durable snapshot')
    expect(container.textContent).not.toContain('Review patch')

    verifPayload = {
      total: 12,
      requests: Array.from({ length: 11 }, (_, i) => ({
        requestId: `vr-${i}`,
        taskId: `task-${i}`,
        taskTitle: `task-${i}`,
        createdAt: '2026-11-25T00:00:00Z',
        submittedBy: 'sangsu',
        review: { state: 'UNOBSERVED', detail: '', actor: '' },
      })),
      backlogError: null,
      backlogRecovery: null,
      awaitingUnresolvedTotal: 0,
      unreadableTotal: 0,
      truncated: true,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(container.textContent).toContain('일부 항목만 표시')
    expect(container.textContent).toContain('조회한 11건 중 10건 표시')

    // 3. Zero unreadable & zero unresolved -> clears back to ok
    verifPayload = {
      total: 0,
      truncated: false,
      requests: [],
      backlogError: null,
      backlogRecovery: null,
      unreadableTotal: 0,
      awaitingUnresolvedTotal: 0,
    }
    await act(async () => {
      await refreshPendingHitl(verifFetch as unknown as typeof fetch)
    })
    expect(effectiveHitlSourceStatus.value.verification).toEqual({ kind: 'ok' })
    expect(container.textContent).not.toContain('검증 대기')
    vi.unstubAllGlobals()
  })

  describe('Shared queue snapshots', () => {
    beforeEach(() => {
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    })

    afterEach(() => vi.unstubAllGlobals())

    it('keeps answered asks out of Inbox while Notifications holds a previous read', async () => {
      let finish!: (response: Response) => void
      let answered = false
      vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
        if (init?.method === 'POST') {
          answered = true
          return hitlJson({ ok: true, recorded: true })
        }
        if (!isKeeperAsksOpenRead(String(input))) return hitlJson({})
        if (answered) return hitlJson({ data: gqlKeeperAsksListData([]) })
        return new Promise<Response>(resolve => { finish = resolve })
      })
      const feed = readOpenAsksFeed('manual')
      await vi.waitFor(() => expect(finish).toBeDefined())
      const result = await apiMutate('POST', '/api/v1/keepers/ask-answer', { ask_id: 'ask-1' })
      expect(result.ok).toBe(true)
      resourceCache.invalidateTopic('ask')
      const inbox = readOpenKeeperAsks({})
      finish(hitlJson({ data: gqlKeeperAsksListData([gqlKeeperAsk()]) }))
      await feed
      expect(await inbox).toEqual({ ok: true, value: [] })
    })

    it('keeps cancelled schedules out of Work while Notifications holds a previous read', async () => {
      const page = schedulePagePath(true, '')
      let finish!: (response: Response) => void
      let cancelled = false
      vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
        if (init?.method === 'POST') {
          cancelled = true
          return hitlJson({ ok: true })
        }
        if (!isScheduledAutomationPageRead(String(input))) return hitlJson({})
        if (cancelled) return hitlJson(EMPTY_ACTIVE_SCHEDULES)
        return new Promise<Response>(resolve => { finish = resolve })
      })
      const feed = readSchedulesFeed('manual')
      await vi.waitFor(() => expect(finish).toBeDefined())
      const result = await apiMutate('POST', '/api/v1/tools/masc_schedule_cancel', { schedule_id: 'sc-1' })
      expect(result.ok).toBe(true)
      resourceCache.invalidateTopic('schedules')
      const work = loadSchedulePage(page, 'manual')
      finish(hitlJson({ data: gqlScheduledAutomationPageData([
        gqlScheduleRequestFromRest({ schedule_id: 'sc-1', status: 'scheduled' }),
      ]) }))
      await feed
      expect(await work).toMatchObject({ kind: 'value', stale: false, data: { state: 'available', rows: [] } })
    })
  })

  describe('Upcoming Schedules', () => {
    beforeEach(() => {
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    })

    afterEach(() => vi.unstubAllGlobals())

    it('releases the shared active page across quick peek, notifications and Work before a retry', async () => {
      vi.useFakeTimers()
      try {
        const page = schedulePagePath(true, '')
        const calls: AbortSignal[] = []
        vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
          const url = String(input)
          if (!isScheduledAutomationPageRead(url)) return hitlJson(Object.entries(EMPTY_HITL).find(([path]) => url.includes(path))?.[1] ?? {})
          calls.push(init!.signal!)
          if (calls.length > 1) return hitlJson(EMPTY_ACTIVE_SCHEDULES)
          return new Promise<Response>((_, reject) => {
            init!.signal!.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
          })
        })
        await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })
        const feed = readSchedulesFeed('manual')
        const work = loadSchedulePage(page, 'manual')
        await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS) })
        expect(calls).toHaveLength(1)
        expect(calls[0]?.aborted).toBe(true)
        expect(await feed).toBeNull()
        expect(await work).toMatchObject({ kind: 'failed', error: { kind: 'timeout' } })
        expect(await loadSchedulePage(page, 'manual')).toMatchObject({ kind: 'value', data: { state: 'available' } })
        expect(calls).toHaveLength(2)
      } finally {
        vi.useRealTimers()
      }
    })

    it('reports a missing schedule array as unavailable', async () => {
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isScheduledAutomationPageRead(url)) {
          return hitlJson({ data: gqlScheduledAutomationPageData([], { requests: null }) })
        }
        return hitlJson(Object.entries(EMPTY_HITL).find(([path]) => url.includes(path))?.[1] ?? {})
      }))

      await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })

      await waitFor(() => expect(container.textContent).toContain('예약 조회 실패'))
      expect(container.textContent).not.toContain('Upcoming Schedules (0)')
      expect(container.textContent).not.toContain('활성 예약 자동화가 없습니다.')
    })

    it('loads schedules without legacy executionWorkspaceAuthority and retains its last sample through an unavailable response', async () => {
      const reads: Array<(response: Response) => void> = []
      const encoder = new TextEncoder()
      let pushObserverFrame: ((topic: string) => void) | null = null
      const observerStream = new ReadableStream<Uint8Array>({
        start(controller) {
          pushObserverFrame = (topic: string) => {
            controller.enqueue(encoder.encode(`event: change\ndata: ${JSON.stringify({ topic })}\n\n`))
          }
        },
      })
      const observerFetch: typeof fetch = vi.fn(async () => new Response(observerStream, {
        status: 200,
        headers: observerHeaders,
      }))
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isScheduledAutomationPageRead(url)) {
          return new Promise<Response>(resolve => { reads.push(resolve) })
        }
        return hitlJson(Object.entries(EMPTY_HITL).find(([path]) => url.includes(path))?.[1] ?? {})
      }))

      void startObserverStream({ fetchImpl: observerFetch })
      try {
        await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })
        await waitFor(() => expect(reads).toHaveLength(1))
        expect(container.textContent).toContain('예약 불러오는 중')
        await act(async () => reads[0]!(hitlJson({
          data: gqlScheduledAutomationPageData([
            gqlScheduleRequestFromRest({ schedule_id: 'sc-2', status: 'scheduled', payload_summary: 'Patrol sample' }),
          ], { requestCount: 1 }),
        })))
        await waitFor(() => expect(container.textContent).toContain('Patrol sample'))
        expect(container.textContent).toContain('Upcoming Schedules (1)')

        await act(async () => pushObserverFrame?.('scheduled_automation'))
        await waitFor(() => expect(reads).toHaveLength(2))
        expect(container.textContent).toContain('예약 갱신 중')
        expect(container.textContent).toContain('Patrol sample')
        await act(async () => reads[1]!(hitlJson({
          data: gqlScheduledAutomationUnavailableData('ledger offline'),
        })))
        await waitFor(() => expect(container.textContent).toContain('ledger offline'))
        expect(container.textContent).toContain('Patrol sample')
        expect(container.textContent).toContain('마지막 확인')
        expect(container.querySelector('time')?.getAttribute('datetime')).toBeTruthy()

        await act(async () => pushObserverFrame?.('scheduled_automation'))
        await waitFor(() => expect(reads).toHaveLength(3))
        await act(async () => reads[2]!(hitlJson(EMPTY_ACTIVE_SCHEDULES)))
        await waitFor(() => expect(container.textContent).toContain('활성 예약 자동화가 없습니다.'))
        expect(container.textContent).toContain('Upcoming Schedules (0)')
        expect(container.textContent).not.toContain('Patrol sample')
        expect(container.textContent).not.toContain('ledger offline')
      } finally { stopObserverStream() }
    })

    it('does not abort or multiply in-flight schedule reads when keeper_queue fires on busy Keepers', async () => {
      const reads: Array<{ signal: AbortSignal | null; resolve: (response: Response) => void }> = []
      const encoder = new TextEncoder()
      let pushFrame: ((payload: Record<string, unknown>) => void) | null = null
      const observerStream = new ReadableStream<Uint8Array>({
        start(controller) {
          pushFrame = (payload) => {
            controller.enqueue(encoder.encode(`event: message\ndata: ${JSON.stringify(payload)}\n\n`))
          }
        },
      })
      const observerFetch: typeof fetch = vi.fn(async () => new Response(observerStream, {
        status: 200,
        headers: observerHeaders,
      }))
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isScheduledAutomationPageRead(url)) {
          return new Promise<Response>((resolve) => {
            reads.push({ signal: init?.signal ?? null, resolve })
          })
        }
        return hitlJson(Object.entries(EMPTY_HITL).find(([path]) => url.includes(path))?.[1] ?? {})
      }))

      void startObserverStream({ fetchImpl: observerFetch })
      try {
        await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })
        await waitFor(() => expect(reads).toHaveLength(1))

        // Emit busy Keeper queue notices while the initial schedule read is in flight.
        await act(async () => {
          pushFrame?.({
            type: 'workspace_dataset_changed',
            dataset: 'dashboard_observation',
            topic: 'keeper_queue',
            scope: ['keeper', 'alpha'],
          })
          pushFrame?.({
            type: 'workspace_dataset_changed',
            dataset: 'dashboard_observation',
            topic: 'keeper_queue',
            scope: ['keeper', 'beta'],
          })
          await new Promise((r) => setTimeout(r, 30))
        })

        expect(reads).toHaveLength(1)
        expect(reads[0]?.signal?.aborted).toBe(false)

        await act(async () => reads[0]!.resolve(hitlJson({
          data: gqlScheduledAutomationPageData([
            gqlScheduleRequestFromRest({ schedule_id: 'sc-busy', status: 'scheduled', payload_summary: 'Busy-keeper patrol' }),
          ], { requestCount: 1 }),
        })))
        await waitFor(() => expect(container.textContent).toContain('Busy-keeper patrol'))

        // Real schedule changes still trigger a fresh schedule read.
        await act(async () => {
          pushFrame?.({
            type: 'workspace_dataset_changed',
            dataset: 'dashboard_observation',
            topic: 'scheduled_automation',
            scope: 'workspace',
          })
        })
        await waitFor(() => expect(reads).toHaveLength(2))
      } finally { stopObserverStream() }
    })

    it('releases the previous workspace sample and request before reading the selected route', async () => {
      const reads: Array<{ url: string; signal: AbortSignal | null; finish: (response: Response) => void }> = []
      const encoder = new TextEncoder()
      let pushObserverFrame: ((topic: string) => void) | null = null
      const observerStream = new ReadableStream<Uint8Array>({
        start(controller) {
          pushObserverFrame = (topic: string) => {
            controller.enqueue(encoder.encode(`event: change\ndata: ${JSON.stringify({ topic })}\n\n`))
          }
        },
      })
      const observerFetch: typeof fetch = vi.fn(async () => new Response(observerStream, {
        status: 200,
        headers: observerHeaders,
      }))
      registerWorkspaceTargets([
        { id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' },
        { id: 'beta', label: 'Beta', baseUrl: '/ws/beta' },
      ])
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isScheduledAutomationPageRead(url)) {
          return new Promise<Response>(finish => { reads.push({ url, signal: init?.signal ?? null, finish }) })
        }
        return hitlJson(Object.entries(EMPTY_HITL).find(([path]) => url.includes(path))?.[1] ?? {})
      }))
      const page = (id: string) => hitlJson({
        data: gqlScheduledAutomationPageData([
          gqlScheduleRequestFromRest({ schedule_id: id, payload_summary: id, status: 'scheduled' }),
        ], { requestCount: 1 }),
      })
      void startObserverStream({ fetchImpl: observerFetch })
      try {
        await act(async () => { render(h(QueueContextOverlayBody, {}), { container }) })
        await waitFor(() => expect(reads).toHaveLength(1))
        expect(reads[0]?.url.startsWith('/ws/alpha/graphql?')).toBe(true)
        expect(parseGraphqlRequest(reads[0]!.url)).toEqual({
          op: 'ScheduledAutomationPageQuery',
          vars: { activeOnly: true, payloadTarget: null, cursor: null },
        })
        await act(async () => reads[0]!.finish(page('Alpha patrol')))
        await waitFor(() => expect(container.textContent).toContain('Alpha patrol'))

        await act(async () => pushObserverFrame?.('scheduled_automation'))
        await waitFor(() => expect(reads).toHaveLength(2))
        await act(async () => { selectWorkspace('beta') })
        expect(container.textContent).not.toContain('Alpha patrol')
        expect(reads[1]?.signal?.aborted).toBe(true)
        await waitFor(() => expect(reads).toHaveLength(3))
        expect(reads[2]?.url.startsWith('/ws/beta/graphql?')).toBe(true)
        expect(parseGraphqlRequest(reads[2]!.url)).toEqual({
          op: 'ScheduledAutomationPageQuery',
          vars: { activeOnly: true, payloadTarget: null, cursor: null },
        })
        await act(async () => reads[2]!.finish(page('Beta patrol')))
        await waitFor(() => expect(container.textContent).toContain('Beta patrol'))
        await act(async () => reads[1]!.finish(page('Alpha late patrol')))
        expect(container.textContent).toContain('Beta patrol')
        expect(container.textContent).not.toContain('Alpha late patrol')
      } finally { stopObserverStream() }
    })
  })

  it('shows the checked Inbox count to members and drops it when access changes before the next read', async () => {
    viewportWidth.value = 1440
    navigate('/work/goals')
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await refreshPendingHitl(async input => hitlJson(EMPTY_HITL[new URL(String(input), location.href).pathname] ?? {}))
    pendingAsks.value = [makePendingAsk({ askId: 'a-1' }), makePendingAsk({ askId: 'a-2' })]
    expect(inboxPendingCount.value).toBe(2)

    await act(async () => {
      render(h('div', {}, h(NavRail, {}), h(TopBar, {}), h(MobileNav, {})), { container })
    })

    const inboxSubtabLink = container.querySelector('[data-subtab="inbox"]')
    const inboxSubtabBadge = container.querySelector('[data-testid="subtab-inbox-badge"]')
    expect(inboxSubtabBadge?.textContent?.trim()).toBe('2')
    expect(inboxSubtabBadge?.closest('[data-subtab="inbox"]')).toBe(inboxSubtabLink)
    expect(inboxSubtabLink?.getAttribute('aria-label')).toBe('승인 · 질문 (2건 대기 중)')

    const workRailBadge = container.querySelector('[data-nav-id="work"] .ap-rail-badge')
    expect(workRailBadge?.textContent?.trim()).toBe('2')
    expect(workRailBadge?.getAttribute('aria-label')).toBe('승인 · 질문 2건 대기 중')
    expect(workRailBadge?.getAttribute('title')).toBe('승인 · 질문 2건 대기 중')

    const phone = container.querySelector('[data-mobile-nav-id="work"]')!
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    expect(phone.getAttribute('aria-label')).toBe('Work (Inbox 2 pending)')
    expect(workRailBadge?.getAttribute('title')).toBe('Inbox 2 pending')
    expect(inboxSubtabLink?.getAttribute('aria-label')).toBe('Inbox (2 pending)')
    await act(async () => { authSession.value = makePlayerSession() })
    expect(inboxPendingCount.value).toBe(2)
    expect(phone.querySelector('.ap-mobile-count')).toBeNull()
    expect(phone.hasAttribute('aria-label')).toBe(false)
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-badge')).toBeNull()
    expect(container.querySelector('[data-testid="inbox-pill"]')).toBeNull()
    expect(container.querySelector('[data-testid="subtab-inbox-badge"]')).toBeNull()
    await act(async () => {
      resetAuthStateForTests()
      updateUserPrefs({ language: 'ko' })
    })
    expect(container.querySelector('[data-testid="subtab-inbox-badge"]')).toBeNull()
  })

  it('keeps formatInboxBadge parity across TopBar Inbox pill, Work Inbox sub-tab, NavRail Work badge, and MobileNav Work badge', async () => {
    expect(formatInboxBadge(0, false)).toBeNull()
    expect(formatInboxBadge(0, true)).toBe('?')
    expect(formatInboxBadge(2, false)).toBe('2')
    expect(formatInboxBadge(2, true)).toBe('2?')
    expect(formatInboxBadge(99, false)).toBe('99')
    expect(formatInboxBadge(99, true)).toBe('99?')
    expect(formatInboxBadge(100, false)).toBe('99+')
    expect(formatInboxBadge(101, true)).toBe('99+?')

    viewportWidth.value = 1440
    navigate('/work/goals')
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    pendingAsks.value = [makePendingAsk({ askId: 'a-1' }), makePendingAsk({ askId: 'a-2' })]

    // Authenticated with unread HITL sources + 2 pending -> ALL 4 badges show "2?"
    await act(async () => {
      render(h('div', {}, h(NavRail, {}), h(TopBar, {}), h(MobileNav, {})), { container })
    })
    expect(container.querySelector('[data-testid="inbox-pill"] .ap-top-count')?.textContent?.trim()).toBe('2?')
    expect(container.querySelector('[data-testid="subtab-inbox-badge"]')?.textContent?.trim()).toBe('2?')
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-badge')?.textContent?.trim()).toBe('2?')
    expect(container.querySelector('[data-mobile-nav-id="work"] .ap-mobile-count')?.textContent?.trim()).toBe('2?')
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    const phone = container.querySelector('[data-mobile-nav-id="work"]')!
    expect(phone.getAttribute('aria-label')).toBe('Work (Inbox 2 shown · some sources unchecked)')
    await act(async () => { updateUserPrefs({ language: 'ko' }) })
    // The collapsed rail draws the count as a mark over the icon, not as a chip
    await act(async () => { toggleRail() })
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-count')?.textContent?.trim()).toBe('2?')
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-badge')).toBeNull()
    await act(async () => { toggleRail() })

    // Authenticated with unread HITL sources + 0 pending -> ALL 4 badges show "?"
    pendingAsks.value = []
    await act(async () => {
      render(h('div', {}, h(NavRail, {}), h(TopBar, {}), h(MobileNav, {})), { container })
    })
    expect(container.querySelector('[data-testid="inbox-pill"] .ap-top-count')?.textContent?.trim()).toBe('?')
    expect(container.querySelector('[data-testid="subtab-inbox-badge"]')?.textContent?.trim()).toBe('?')
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-badge')?.textContent?.trim()).toBe('?')
    expect(container.querySelector('[data-mobile-nav-id="work"] .ap-mobile-count')?.textContent?.trim()).toBe('?')

    // Confirmed clean empty read -> the pill and the sub-tab/rail/mobile badges go
    const fetchEmpty: typeof fetch = async (input) => hitlJson(EMPTY_HITL[new URL(String(input), location.href).pathname] ?? {})
    await act(async () => {
      await refreshPendingHitl(fetchEmpty)
    })
    expect(container.querySelector('[data-testid="inbox-pill"]')).toBeNull()
    expect(container.querySelector('[data-testid="subtab-inbox-badge"]')).toBeNull()
    expect(container.querySelector('[data-nav-id="work"] .ap-rail-badge')).toBeNull()
    expect(container.querySelector('[data-mobile-nav-id="work"] .ap-mobile-count')).toBeNull()
  })

  it('lists attached Lane Add-ons under Lanes → Add-ons by ui_category and links each to its instance address', async () => {
    sessionEpoch.value += 1
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return json({
          configuration: {
            directory: '/cfg/lane-addons', complete: true, issues: [],
            declarations: [
              { id: 'librarian', source_path: '/cfg/lane-addons/librarian.toml', enabled: true, instance_id: 'worker-a', title: 'Librarian', ui_category: 'memory_judgment', application: { kind: 'applied', instance_id: 'worker-a' } },
              { id: 'browser-lane', source_path: '/cfg/lane-addons/browser.toml', enabled: true, instance_id: 'worker-b', title: 'Browser Lane', ui_category: 'browser', application: { kind: 'applied', instance_id: 'worker-b' } },
              { id: 'plain', source_path: '/cfg/lane-addons/plain.toml', enabled: true, instance_id: null, title: 'Plain', application: { kind: 'inactive' } },
            ],
          },
          instances: [],
          rows: [],
          coverage: [],
        })
      }
      return json({})
    }) as typeof fetch
    navigate('/runtime/addons')

    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    // TopBar alone sends no Add-ons read; the Add-ons tab does.
    expect(laneAddonReads()).toBe(0)
    await act(async () => {
      await readAsTheAddonsTab()
    })
    expect(laneAddonReads()).toBe(1)
    await waitFor(() => {
      expect(container.querySelector('[data-testid="addon-instance-menu"]')).not.toBeNull()
    })
    const menu = container.querySelector('[data-testid="addon-instance-menu"]')!
    // Category shortcuts stay collapsed until explicitly opened.
    expect(container.querySelector('header.ap-topbar [data-testid="addon-instance-menu"]')).toBeNull()
    expect(menu.hasAttribute('open')).toBe(false)
    fireEvent.click(menu.querySelector('summary')!)
    expect(menu.hasAttribute('open')).toBe(true)
    // Category order follows the server enum (memory_judgment, browser, …); unclassified packages come last.
    expect(Array.from(menu.querySelectorAll('[data-addon-category]')).map((g) => g.getAttribute('data-addon-category')))
      .toEqual(['memory_judgment', 'browser', 'uncategorized'])
    expect(menu.querySelector('[data-addon-category="memory_judgment"] .ap-addon-group-label')?.textContent).toBe('기억 · 판정')
    const librarian = menu.querySelector('[data-subtab="addon:librarian"]') as HTMLAnchorElement
    expect(librarian.getAttribute('href')).toBe('#/lanes/addons/librarian')
    expect(librarian.getAttribute('data-addon-instance')).toBe('worker-a')
    // A declaration with no matching serving worker cannot claim the plugin is running.
    expect(librarian.querySelector('.is-live')).toBeNull()
    const leaked = vi.fn()
    window.addEventListener('keydown', leaked)
    try {
      fireEvent.keyDown(librarian, { code: 'KeyJ' })
      fireEvent.keyDown(librarian, { code: 'KeyK' })
      expect(leaked).not.toHaveBeenCalled()
    } finally {
      window.removeEventListener('keydown', leaked)
    }
    const plain = menu.querySelector('[data-subtab="addon:plain"]') as HTMLAnchorElement
    expect(plain.querySelector('.is-live')).toBeNull()
    // No entry is current until an installation address is open.
    expect(menu.querySelector('[aria-current="page"]')).toBeNull()
    fireEvent.keyDown(librarian, { key: 'Escape' })
    expect(menu.hasAttribute('open')).toBe(false)
    expect(document.activeElement).toBe(menu.querySelector('summary'))

    // Opening the address (including legacy /runtime/addons/* alias) marks that entry current.
    navigate('/runtime/addons/librarian')
    await waitFor(() => {
      expect(container.querySelector('[data-subtab="addon:librarian"]')?.getAttribute('aria-current')).toBe('page')
    })
    expect(container.querySelector('[data-subtab="workflows"]')?.textContent).toContain('워크플로')
  })

  it('renders no Lane Add-on menu on other subtabs or while none is declared', async () => {
    sessionEpoch.value += 1
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons')) {
        return json({ configuration: { directory: '/cfg/lane-addons', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      return json({})
    }) as typeof fetch
    navigate('/runtime/addons')
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    await act(async () => {
      await readAsTheAddonsTab()
    })
    expect(laneAddonReads()).toBe(1)
    expect(container.querySelector('[data-testid="addon-instance-menu"]')).toBeNull()
    navigate('/runtime/quotas')
    expect(container.querySelector('[data-testid="addon-instance-menu"]')).toBeNull()
  })

  it('follows same-epoch session access for the Lane Add-on menu (#56660)', async () => {
    sessionEpoch.value += 1
    resourceCache.clearAll()
    authSession.value = { kind: 'probing' }
    globalThis.fetch = vi.fn(async () => new Response(JSON.stringify({
      configuration: {
        directory: '/cfg/lane-addons', complete: true, issues: [],
        declarations: [
          { id: 'librarian', source_path: '/cfg/lane-addons/librarian.toml', enabled: true, instance_id: 'worker-a', title: 'Librarian', ui_category: 'memory_judgment', application: { kind: 'applied', instance_id: 'worker-a' } },
        ],
      },
      instances: [], rows: [], coverage: [],
    }), { status: 200, headers: { 'content-type': 'application/json' } })) as typeof fetch
    navigate('/runtime/addons')
    // The top bar first renders while the session check is still probing.
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    const epoch = sessionEpoch.value
    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
    })
    expect(sessionEpoch.value).toBe(epoch)
    await act(async () => {
      await readAsTheAddonsTab()
    })
    await waitFor(() => {
      expect(container.querySelector('[data-subtab="addon:librarian"]')).not.toBeNull()
    })

    await act(async () => {
      await bootstrapAuthSession({ fetchImpl: async () => new Response(null, { status: 503 }) })
    })
    expect(authSession.value.kind).toBe('unavailable')
    expect(sessionEpoch.value).toBe(epoch)
    expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('value')
    expect(container.querySelector('[data-testid="addon-instance-menu"]')).toBeNull()
    expect(laneAddonReads()).toBe(1)
  })

  it('navigates Observability and changes the time window from the mobile top bar', async () => {
    viewportWidth.value = 375
    navigate('/observability/quotas')

    await act(async () => {
      render(h(TopBar, {}), { container })
    })

    const picker = container.querySelector<HTMLSelectElement>('[data-testid="mobile-subtabs"] select')!
    expect(picker.value).toBe('/observability/quotas')
    fireEvent.change(picker, { target: { value: '/observability/tools' } })
    expect(currentRoute.value.path).toBe('/observability/tools')
    expect(picker.value).toBe('/observability/tools')
    // Infra holds admin screens only, so a member finds it locked.
    authSession.value = makeSignedInSession({ role: 'worker', authMethods: AUTH_METHODS })
    await act(async () => { await Promise.resolve() })
    expect([...picker.options].find((o) => o.value === '/observability/sandboxes')?.disabled).toBe(true)

    // Routes without L1 sub-tabs (/keepers) omit .ap-mobile-subtabs
    await act(async () => {
      navigate('/keepers')
    })
    expect(container.querySelector('[data-testid="mobile-subtabs"]')).toBeNull()
  })

  it.each([1280, 375])('leads from the tabs of a menu to its settings, for an admin alone (%i px)', async (width) => {
    viewportWidth.value = width
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await act(async () => { render(h(TopBar, {}), { container }) })
    const link = () => container.querySelector<HTMLAnchorElement>('.ap-menu-settings')
    for (const [screen, page] of [['/knowledge/board', 'memory'], ['/observability/pulse', 'records'], ['/models/answers', 'media']] as const) {
      act(() => { navigate(screen) })
      expect(settingsPageOf(resolveRoute(link()!.getAttribute('href')!.slice(1)))?.id).toBe(page)
      // A phone draws the icon alone, so the name has to say it.
      expect(link()!.getAttribute('aria-label')).toContain(settingsPageTitle(page).ko)
    }
    act(() => { navigate('/work/goals') })
    expect(link()).toBeNull()

    authSession.value = makeSignedInSession({ role: 'worker', authMethods: AUTH_METHODS })
    await act(async () => { navigate('/knowledge/board') })
    expect(link()).toBeNull()
  })

  it('retains the Personal Keeper across desktop links, mobile selection and return to list', async () => {
    viewportWidth.value = 1280
    navigate('/keepers/worker%2Fbot/chat?scope=personal&section=sandbox')
    await act(async () => { render(h(TopBar, {}), { container }) })
    const config = container.querySelector<HTMLAnchorElement>('[data-subtab="settings"]')!
    expect(config.getAttribute('href')).toBe('#/keepers/worker%2Fbot/config?scope=personal')
    fireEvent.click(config)
    expect(currentRoute.value.entityId).toBe('worker/bot')
    expect(currentRoute.value.entityTab).toBe('config')
    expect(currentRoute.value.query).toEqual({ scope: 'personal' })
    await act(async () => { viewportWidth.value = 375 })
    const mobile = container.querySelector<HTMLElement>('[data-keeper-detail-nav]')!
    const picker = mobile.querySelector('select')!
    expect(picker.value).toBe('/keepers/worker%2Fbot/config?scope=personal')
    fireEvent.change(picker, { target: { value: '/keepers/worker%2Fbot/chat?scope=personal' } })
    expect(currentRoute.value.entityTab).toBe('chat')
    expect(currentRoute.value.query).toEqual({ scope: 'personal' })
    expect(mobile.querySelector('a')?.getAttribute('href')).toBe('#/keepers?scope=personal')
    await act(async () => { navigate('/keepers/worker%2Fbot/chat') })
    expect(picker.value).toBe('/keepers/worker%2Fbot/chat')
    expect(mobile.querySelector('a')?.getAttribute('href')).toBe('#/keepers')
  })

  it('tracks browser window focus/blur via data-window-focused on .ap-shell', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(hitlJson({ version: '0.83.0' }))
    window.innerWidth = 1440
    await act(async () => {
      render(h(App, {}), { container })
    })

    const shell = container.querySelector('.ap-shell') as HTMLElement
    expect(shell).not.toBeNull()
    expect(shell.hasAttribute('data-window-focused')).toBe(true)

    await act(async () => {
      window.dispatchEvent(new Event('blur'))
    })
    expect(shell.getAttribute('data-window-focused')).toBe('false')

    await act(async () => {
      window.dispatchEvent(new Event('focus'))
    })
    expect(shell.getAttribute('data-window-focused')).toBe('true')
  })

  it('exposes admin-only accessibility labels on locked sub-tabs, wraps TopBar in a VNode Fragment, and hides decorative mobile More badge from SR', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
      authMethods: AUTH_METHODS,
    })
    navigate('/account/profile')
    viewportWidth.value = 375
    recordIncident({ source: 'system', severity: 'warn', summary: 'Test incident' })

    await act(async () => {
      render(h('div', {}, h(TopBar, {}), h(MobileNav, {})), { container })
    })

    const account = container.querySelector<HTMLSelectElement>('[data-testid="mobile-subtabs"] select')!
    const option = (path: string) => Array.from(account.options).find(o => o.value === path)
    expect(account.options).toHaveLength(2)
    expect(option('/account/members')?.disabled).toBe(true)
    expect(option('/account/profile')?.disabled).toBe(false)
    await act(async () => { navigate('/account/changes') })
    expect(account.value).toBe('/account/members')
    fireEvent.change(account, { target: { value: '/account/profile' } })
    expect(currentRoute.value.path).toBe('/account/profile')

    const moreBtn = container.querySelector('[data-testid="mobile-more-trigger"]') as HTMLButtonElement
    expect(moreBtn.getAttribute('aria-label')).toContain('읽지 않은 장애 1건')
    const moreBadge = moreBtn.querySelector('.ap-mobile-count')
    expect(moreBadge?.getAttribute('aria-hidden')).toBe('true')
    expect(moreBadge?.textContent?.trim()).toBe('1')

    // D2 Player: member routes/subtabs label (멤버 전용), admin routes/subtabs label (관리자 전용)
    authSession.value = makePlayerSession()
    viewportWidth.value = 1280
    navigate('/account/profile')
    await act(async () => {
      render(h('div', {}, h(NavRail, {}), h(TopBar, {})), { container })
    })
    const playerLanes = container.querySelector('[data-nav-id="lanes"]') as HTMLAnchorElement
    const playerSettings = container.querySelector('[data-nav-id="settings"]') as HTMLAnchorElement
    expect(playerLanes.getAttribute('data-rbac-locked')).toBe('true')
    expect(playerLanes.getAttribute('aria-label')).toContain('(구성원 전용)')
    expect(playerLanes.querySelector('.ap-rail-lock')?.getAttribute('aria-label')).toBe('구성원 전용')
    expect(playerSettings.getAttribute('aria-label')).toContain('(구성원 전용)')
    expect(playerSettings.querySelector('.ap-rail-lock')?.getAttribute('aria-label')).toBe('구성원 전용')

    const playerProfile = container.querySelector('[data-subtab="profile"]') as HTMLAnchorElement
    const playerMembers = container.querySelector('[data-subtab="members"]') as HTMLAnchorElement
    expect(playerProfile.hasAttribute('data-rbac-locked')).toBe(false)
    expect(playerMembers.getAttribute('aria-label')).toContain('(관리자 전용)')
  })

  it('hides TopBar Account subtabs outside signed_in and deduplicates signed-out /account button', async () => {
    viewportWidth.value = 1280
    authSession.value = { kind: 'probing' }
    navigate('/account/profile')
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    expect(container.querySelectorAll('[data-subtab]').length).toBe(0)

    authSession.value = makeSignedOutSession(AUTH_METHODS)
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    expect(container.querySelectorAll('[data-subtab]').length).toBe(0)

    const switcherTrigger = container.querySelector('[data-testid="account-workspace-switcher"]') as HTMLButtonElement
    expect(switcherTrigger).not.toBeNull()
    await act(async () => {
      switcherTrigger.click()
    })
    const accountButtons = Array.from(container.querySelectorAll('.ap-popover button')).filter(
      (btn) => btn.textContent?.includes('Sign-In Gate') || btn.textContent?.includes('Manage Account'),
    )
    expect(accountButtons).toHaveLength(1)
    expect(accountButtons[0]?.textContent?.trim()).toBe('Open Sign-In Gate →')

    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    expect(container.querySelectorAll('[data-subtab]').length).toBeGreaterThan(0)
  })
  it('renders Observability L2 segments for grouped tabs with RBAC locks and bilingual copy', async () => {
    const { ObservabilityWorkspace } = await import('../workspaces/observability/index')
    const { setUiLang } = await import('../lib/copy')
    const onNavigate = vi.fn()
    authSession.value = makeSignedInSession({ role: 'worker', authMethods: AUTH_METHODS })
    setUiLang('ko')
    document.documentElement.dataset.lang = 'ko'

    await act(async () => {
      render(h(ObservabilityWorkspace, {
        route: { path: '/observability/quotas', workspace: 'observability', subroute: 'quotas', query: {}, access: 'member', defaultProvenance: 'SYNCED' },
        subroute: 'quotas',
        onNavigate,
        onInspect: vi.fn(),
      }), { container })
    })

    const quotasBtn = container.querySelector('[data-testid="obs-l2-quotas"]') as HTMLButtonElement
    expect(container.querySelector<HTMLButtonElement>('[data-testid="obs-l2-quotas-limits"]')!.disabled).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="obs-l2-usage"]')!.disabled).toBe(false)
    expect(quotasBtn.disabled).toBe(false)
    expect(quotasBtn.getAttribute('aria-checked')).toBe('true')
    expect(quotasBtn.textContent).toContain('지금 실행')

    setUiLang('en')
    document.documentElement.dataset.lang = 'en'
    await act(async () => { await Promise.resolve() })
    expect(quotasBtn.textContent).toContain('Running Now')
    delete document.documentElement.dataset.lang
    setUiLang(null)
  })

  it('renders Account L2 segments with member locks for player and admin segments for admin', async () => {
    const { AccountWorkspace } = await import('../workspaces/account/index')
    authSession.value = makePlayerSession()
    await act(async () => {
      render(h(AccountWorkspace, {
        route: { path: '/account/profile', workspace: 'account', subroute: 'profile', query: {}, access: 'public', defaultProvenance: 'SYNCED' },
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })
    expect((container.querySelector('[data-testid="account-l2-profile"]') as HTMLButtonElement).disabled).toBe(false)
    expect((container.querySelector('[data-testid="account-l2-pats"]') as HTMLButtonElement).disabled).toBe(true)
    expect((container.querySelector('[data-testid="account-l2-providers"]') as HTMLButtonElement).disabled).toBe(true)
    expect((container.querySelector('[data-testid="account-l2-slack"]') as HTMLButtonElement).disabled).toBe(false)

    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await act(async () => {
      render(h(AccountWorkspace, {
        route: { path: '/account/members', workspace: 'account', subroute: 'members', query: {}, access: 'admin', defaultProvenance: 'SYNCED' },
        subroute: 'members',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })
    // The menu keeps its own list of these screens, so a new one can be left out of it.
    expect([...container.querySelectorAll<HTMLElement>('[data-testid="account-l2-bar"] [role="radio"]')].map((tab) => tab.dataset.testid))
      .toEqual(ACCOUNT_SUBROUTES.filter((screen) => screen.access === 'admin').map((screen) => `account-l2-${screen.id}`))
  })

  it('leaves the Keeper L2 bar to the Keeper header on a wide screen, translates Connector Timeline, and hides rail kbd from SR', async () => {
    const { setUiLang } = await import('../lib/copy')
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    viewportWidth.value = 1280
    navigate('/keepers/alpha/config')
    setUiLang('ko')
    document.documentElement.dataset.lang = 'ko'
    await act(async () => {
      render(h('div', {}, h(NavRail, {}), h(TopBar, {})), { container })
    })

    expect(container.querySelector('[data-testid="keeper-l2-bar"]')).toBeNull()
    // The Keeper header hides its own copy of these five at every width, so they have to be here.
    expect([...container.querySelectorAll('nav[data-keeper-detail-nav] .ap-subtab')].map(tab => tab.textContent))
      .toEqual(['대화', '기억', '작업 공간', '초상화 · Candle', '설정'])

    // NavRail shortcut keycap badges are hidden from screen readers.
    expect(container.querySelector('.ap-rail-kbd')?.getAttribute('aria-hidden')).toBe('true')

    // Connector Timeline translates reactively under ?lang=en.
    expect(container.querySelector('[data-nav-id="keeper-connectors"]')?.textContent).toContain('커넥터 타임라인')
    setUiLang('en')
    document.documentElement.dataset.lang = 'en'
    await act(async () => { await Promise.resolve() })
    expect(container.querySelector('[data-nav-id="keeper-connectors"]')?.textContent).toContain('Connector Timeline')
    delete document.documentElement.dataset.lang
    setUiLang(null)
  })

  it('renders Keeper Detail L2 bar in TopBar on mobile width (390px) for workspace and config routes', async () => {
    const { setUiLang } = await import('../lib/copy')
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    viewportWidth.value = 390
    setUiLang('ko')
    document.documentElement.dataset.lang = 'ko'

    try {
      navigate('/keepers/alpha/work-sandbox')
      await act(async () => {
        render(h(TopBar, {}), { container })
      })
      const workspaceBar = container.querySelector('[data-testid="keeper-l2-bar"][data-keeper-detail-l2="workspace"]')
      expect(workspaceBar).not.toBeNull()
      const filesBtn = container.querySelector('[data-testid="keeper-l2-files"]') as HTMLButtonElement
      expect(filesBtn).not.toBeNull()
      expect(filesBtn.textContent).toContain('파일')
      await act(async () => {
        fireEvent.click(filesBtn)
      })
      expect(currentRoute.value.path).toBe('/keepers/alpha/files')
      expect(container.querySelector('[data-testid="keeper-l2-files"]')?.getAttribute('aria-checked')).toBe('true')

      const promptBtn = container.querySelector('[data-testid="keeper-l2-prompt"]') as HTMLButtonElement
      expect(promptBtn.textContent).toContain('받은 프롬프트')
      await act(async () => {
        fireEvent.click(promptBtn)
      })
      expect(currentRoute.value.path).toBe('/keepers/alpha/prompt')
      expect(container.querySelector('[data-testid="keeper-l2-prompt"]')?.getAttribute('aria-checked')).toBe('true')

      await act(async () => {
        navigate('/keepers/alpha/config')
      })
      const configBar = container.querySelector('[data-testid="keeper-l2-bar"][data-keeper-detail-l2="settings"]')
      expect(configBar).not.toBeNull()

      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="keeper-l2-connections"]')!)
      })
      expect(currentRoute.value.path).toBe('/keepers/alpha/config')
      expect(currentRoute.value.query.section).toBe('connections')
      expect(container.querySelector('[data-testid="keeper-l2-connections"]')?.getAttribute('aria-checked')).toBe('true')
    } finally {
      delete document.documentElement.dataset.lang
      setUiLang(null)
    }
  })

  it('CommandPalette exposes aria-activedescendant tracking the selected option id across ArrowDown', async () => {
    commandPaletteOpen.value = true
    await act(async () => {
      render(h(CommandPalette, {}), { container })
    })
    const input = container.querySelector('.ap-cmdk-input') as HTMLInputElement
    expect(input.getAttribute('aria-activedescendant')).toBe('ap-cmdk-opt-0')
    expect(container.querySelector('#ap-cmdk-opt-0')?.getAttribute('aria-selected')).toBe('true')

    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    expect(input.getAttribute('aria-activedescendant')).toBe('ap-cmdk-opt-1')
    expect(container.querySelector('#ap-cmdk-opt-1')?.getAttribute('aria-selected')).toBe('true')
  })

  it('does not carry a press to a different call with the same approval id and time', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const approval = {
      approvalId: 'same', keeper: 'one', toolCallId: 'call', tool: 'write', args: '{}', question: 'Allow?',
      because: '', askedAt: 20, timeoutSec: 30, workspaceId: 'default', pushedToOperator: null,
      viewerCanAnswer: true, revision: 'same:20',
    }
    const fetch = approvalFetch().mockImplementation(async (input, init) =>
      String(input).endsWith('/keepers/tool-approval')
        ? hitlJson(toolReceipt(JSON.parse(String(init?.body))))
        : hitlJson({}))
    const clock = stillClock()
    pendingApprovals.value = [approval]
    await act(async () => { render(h(FastApprovalStrip, {}), { container }) })
    clock.pass(1_000)
    await act(async () => { pendingApprovals.value = [{ ...approval, keeper: 'two' }] })
    const click = async () => act(async () => { fireEvent.click(container.querySelector('.btn-primary')!) })
    const posts = () => fetch.mock.calls.filter(([url]) => String(url).endsWith('/keepers/tool-approval'))
    await click()
    expect(posts()).toHaveLength(0)
    clock.pass(1_000)
    await click()
    expect(posts()).toHaveLength(1)
    expect(JSON.parse(String(posts()[0]?.[1]?.body))).toMatchObject({ name: 'two', approval_id: 'same' })
  })

  it('keeps a changed approval locked until a new read confirms the revision the operator saw', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const row = { approvalId: 'verify', keeperName: 'alpha', toolCallId: 'call', askedAt: 10 }
    const waits = (askedAt: number) => hitlJson({ data: keeperToolApprovalsData([{ ...row, askedAt }]) })
    await refreshPendingHitl(async () => waits(10), { sources: ['approvals'] })
    await act(async () => { render(h(FastApprovalStrip, {}), { container }) })
    const locked = () => (container.querySelector('.btn-primary') as HTMLButtonElement).disabled
    const reread = () => fireEvent.click(within(container).getByRole('button', { name: '대상 새로고침' }))
    expect(locked()).toBe(false)
    await act(async () => { await refreshPendingHitl(async () => waits(20), { sources: ['approvals'] }) })
    expect(locked()).toBe(true)

    let finish!: (reply: Response) => void
    const held = new Promise<Response>(resolve => { finish = resolve })
    const read = approvalFetch()
      .mockImplementationOnce(() => held)
      .mockImplementationOnce(async () => waits(30))
      .mockImplementationOnce(async () => waits(30))
    await act(async () => { reread() })
    await waitFor(() => expect(read).toHaveBeenCalledTimes(1))
    expect(locked()).toBe(true)
    await act(async () => { finish(hitlJson({ data: { keeperToolApprovals: null } })) })
    await waitFor(() => expect(hitlSourceStatus.value.approvals.kind).toBe('failed'))
    expect(locked()).toBe(true)
    await act(async () => { reread() })
    await waitFor(() => expect(pendingApprovals.value[0]?.askedAt).toBe(30))
    expect(locked()).toBe(true)
    await act(async () => { reread() })
    await waitFor(() => expect(locked()).toBe(false))
    expect(read.mock.calls.map(([url, init]) => [
      isKeeperToolApprovalsRead(String(url)), init?.method, init?.cache,
    ])).toEqual(Array.from({ length: 3 }, () => [true, 'GET', 'no-store']))
  })

  it('FastApprovalStrip locks on CAS revision drift for the same approvalId and surfaces an error toast on failed approval', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const fetchEmpty: typeof fetch = async (input) => hitlJson(EMPTY_HITL[new URL(String(input), location.href).pathname] ?? {})
    await refreshPendingHitl(fetchEmpty)

    const baseApproval = {
      approvalId: 'apr-cas-1',
      keeper: 'sangsu',
      toolCallId: 'tc-cas-1',
      tool: 'git_push',
      args: '{}',
      question: 'Allow?',
      because: 'guard',
      askedAt: 1700000000,
      timeoutSec: 600,
      workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true,
      revision: 'rev-1',
    }
    pendingApprovals.value = [baseApproval]
    const clock = stillClock()

    await act(async () => {
      render(h(FastApprovalStrip, {}), { container })
    })
    expect(container.querySelector('.tla')?.getAttribute('data-locked')).toBe('false')

    clock.pass(1_000)

    // Failed decision surfaces error toast
    const send = approvalFetch().mockResolvedValueOnce(
      new Response(JSON.stringify({ error: 'stale approval' }), { status: 409, headers: { 'content-type': 'application/json' } }),
    )
    const approveBtn = container.querySelector('.btn-primary') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(approveBtn)
    })
    await waitFor(() => {
      expect(shellToasts.value.some((t) => t.tone === 'error' && t.message.includes('승인 실패'))).toBe(true)
    })
    expect(send.mock.calls.map(([url, init]) => [String(url), init?.method])).toEqual([
      ['/api/v1/keepers/tool-approval', 'POST'],
    ])

    // Revision drift on the same approvalId immediately locks TargetLockedAction
    await act(async () => {
      pendingApprovals.value = [{ ...baseApproval, revision: 'rev-2' }]
    })
    expect(container.querySelector('.tla')?.getAttribute('data-locked')).toBe('true')
    expect((container.querySelector('.btn-primary') as HTMLButtonElement).disabled).toBe(true)
  })

  it('TopBar exposes Local Operator Sign-In action in switcher without quick-bearer input when signed_out and local_operator is enabled', async () => {
    authSession.value = makeSignedOutSession({ google: false, github: false, local_operator: true })

    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    const trigger = container.querySelector('[data-testid="account-workspace-switcher"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(trigger)
    })

    expect(container.querySelector('#ap-quick-bearer')).toBeNull()
    const localBtn = container.querySelector('[data-testid="switcher-local-login-btn"]') as HTMLButtonElement | null
    expect(localBtn).not.toBeNull()
    const duplicateGateBtns = Array.from(container.querySelectorAll('.ap-popover button')).filter(
      (btn) => btn.textContent?.includes('Open Sign-In Gate'),
    )
    expect(duplicateGateBtns).toHaveLength(0)

    await act(async () => {
      fireEvent.click(localBtn!)
    })
    expect(currentRoute.value.workspace).toBe('account')
    expect(container.querySelector('.ap-switcher-menu')).toBeNull()
  })

  it.each([
    ['another field', { data: { approvals: [{ approvalId: 'a1' }] } }],
    ['no list', { data: {} }],
    ['a null list', { data: { keeperToolApprovals: null } }],
    ['a refused read', { data: null, errors: [{ message: 'queue unavailable' }] }],
  ])('refreshPendingHitl fails closed on malformed tool-approvals payload (%s)', async (_label, payload) => {
    // A payload that leaves the field out keeps the value an earlier read stored.
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const fetchMalformed: typeof fetch = async (input) => {
      const url = String(input)
      const path = new URL(url, location.href).pathname
      if (isKeeperToolApprovalsRead(url)) {
        return new Response(JSON.stringify(payload), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      return hitlJson(EMPTY_HITL[path] ?? {})
    }
    await refreshPendingHitl(fetchMalformed)
    expect(hitlSourceStatus.value.approvals.kind).toBe('failed')
  })

  it('blocks admin-only palette actions and the models shortcut for non-admin workers, and opens Settings', async () => {
    const workerSession = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
      authMethods: AUTH_METHODS,
    })
    authSession.value = workerSession
    const seenUrls: string[] = []
    let digest: Record<string, unknown> = {}
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = String(input)
      seenUrls.push(url)
      if (url === '/api/v1/operator/digest') return hitlJson(digest)
      return hitlJson(EMPTY_HITL[url] ?? {})
    })

    const cmds = buildPaletteCommands(authSession.value)
    const digestCmd = cmds.find((c) => c.id === 'action:operator-snapshot-check')!
    expect(digestCmd.locked).toBe(true)

    await digestCmd.run()
    expect(seenUrls.some((u) => u.includes('/api/v1/operator/digest'))).toBe(false)
    expect(shellToasts.value.some((t) => t.tone === 'info' && t.message.includes('관리자 전용'))).toBe(true)

    resetShellStateForTests()
    navigate('/work/inbox')
    await act(async () => {
      render(h(App, {}), { container })
    })
    await act(async () => { authSession.value = workerSession })
    await act(async () => { fireEvent.keyDown(document, { key: ',' }) })
    expect(currentRoute.value.path).toBe('/settings')
    await act(async () => { navigate('/work/inbox') })

    await act(async () => { fireEvent.keyDown(document, { key: '6' }) })
    expect(currentRoute.value.path).toBe('/work/inbox')
    expect(shellToasts.value.some((t) => t.tone === 'info' && t.message.includes('관리자 전용'))).toBe(true)
    await act(async () => { fireEvent.keyDown(document, { key: '5' }) })
    expect(currentRoute.value.path).toBe('/observability/pulse')

    // Admin unlocks GET /api/v1/operator/digest
    seenUrls.length = 0
    const adminSession = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    await act(async () => { authSession.value = adminSession })
    const adminDigestCmd = buildPaletteCommands(adminSession).find((c) => c.id === 'action:operator-snapshot-check')!
    expect(Boolean(adminDigestCmd.locked)).toBe(false)
    await act(async () => { await adminDigestCmd.run() })
    expect(seenUrls.filter((u) => u === '/api/v1/operator/digest')).toHaveLength(1)
    // A digest that left something out is not a green answer.
    digest = { health: 'ok', read_errors: ['Keeper roster', 'approval queue'] }
    const shownBefore = shellToasts.value.map((t) => t.id)
    await act(async () => { await adminDigestCmd.run() })
    expect(shellToasts.value.filter((t) => !shownBefore.includes(t.id)).map((t) => t.tone)).toEqual(['warning'])

    // Player cannot access operator/digest, PATs, or refreshPendingHitl
    seenUrls.length = 0
    const playerSession = makePlayerSession()
    await act(async () => { authSession.value = playerSession })
    const playerCmds = buildPaletteCommands(playerSession)
    expect(playerCmds.find((c) => c.id === 'action:operator-snapshot-check')!.locked).toBe(true)
    expect(playerCmds.find((c) => c.id === 'account:pats')!.locked).toBe(true)
    expect(playerCmds.find((c) => c.id === 'action:reread')).toBeUndefined()
    await act(async () => {
      await playerCmds.find((c) => c.id === 'action:operator-snapshot-check')!.run()
      await refreshPendingHitl()
    })
    // The boot watch asks the public /health/ready when the stubbed session
    // cannot be read; that is not a request the Player's role could open.
    expect(seenUrls.filter((u) => u !== '/health/ready')).toEqual([])
  })

  it('pauses shell toast auto-dismiss while keyboard focus or hover is inside the toast and resumes on leave', async () => {
    vi.useFakeTimers()
    try {
      await act(async () => {
        render(h(ShellToastHost, {}), { container })
      })
      const toastId = pushShellToast('설정 저장 완료', 'success', 4000)
      await act(async () => {
        render(h(ShellToastHost, {}), { container })
      })

      const toastEl = container.querySelector<HTMLElement>(`[data-toast-id="${toastId}"]`)
      const closeBtn = toastEl?.querySelector<HTMLButtonElement>('button.ap-toast-close')
      expect(toastEl).not.toBeNull()
      expect(closeBtn).not.toBeNull()

      // Advance 1.5s, then move keyboard focus into the toast close button
      await act(async () => {
        vi.advanceTimersByTime(1500)
      })
      closeBtn!.focus()
      await act(async () => {
        fireEvent.focusIn(closeBtn!)
      })

      // Well past the 4s TTL, toast must stay mounted and preserve keyboard focus
      await act(async () => {
        vi.advanceTimersByTime(6000)
      })
      expect(shellToasts.value.some((t) => t.id === toastId)).toBe(true)
      expect(container.querySelector(`[data-toast-id="${toastId}"]`)).not.toBeNull()
      expect(document.activeElement).toBe(closeBtn)

      // Mouse enter/leave while keyboard focus remains inside must NOT prematurely resume dismiss
      await act(async () => {
        fireEvent.mouseEnter(toastEl!)
        fireEvent.mouseLeave(toastEl!)
        vi.advanceTimersByTime(5000)
      })
      expect(shellToasts.value.some((t) => t.id === toastId)).toBe(true)
      expect(document.activeElement).toBe(closeBtn)

      // Leaving focus resumes the remaining ~2.5s budget
      await act(async () => {
        fireEvent.focusOut(closeBtn!, { relatedTarget: document.body })
        vi.advanceTimersByTime(2000)
      })
      expect(shellToasts.value.some((t) => t.id === toastId)).toBe(true)

      await act(async () => {
        vi.advanceTimersByTime(600)
      })
      expect(shellToasts.value.some((t) => t.id === toastId)).toBe(false)
      expect(container.querySelector(`[data-toast-id="${toastId}"]`)).toBeNull()

      // Standalone hover pause/resume also holds past 4s and dismisses after mouseLeave
      const hoverId = pushShellToast('저장소 동기화 완료', 'success', 4000)
      await act(async () => {
        render(h(ShellToastHost, {}), { container })
      })
      const hoverEl = container.querySelector<HTMLElement>(`[data-toast-id="${hoverId}"]`)!
      await act(async () => {
        vi.advanceTimersByTime(1000)
        fireEvent.mouseEnter(hoverEl)
        vi.advanceTimersByTime(6000)
      })
      expect(shellToasts.value.some((t) => t.id === hoverId)).toBe(true)
      await act(async () => {
        fireEvent.mouseLeave(hoverEl)
        vi.advanceTimersByTime(3100)
      })
      expect(shellToasts.value.some((t) => t.id === hoverId)).toBe(false)
    } finally {
      vi.useRealTimers()
    }
  })

  it('gates player sessions in Quick-Peek, TopBar, and CommandPalette and recomputes palette on role updates', async () => {
    const requestedUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      requestedUrls.push(String(input))
      return new Response(JSON.stringify({}), { status: 200, headers: { 'content-type': 'application/json' } })
    }))
    try {
      authSession.value = makePlayerSession()
      hitlSourceStatus.value = {
        ...hitlSourceStatus.value,
        approvals: { kind: 'failed', message: 'stale' },
      }

      await act(async () => {
        render(h('div', {}, h(TopBar, {}), h(QueueContextOverlayBody, {})), { container })
      })
      await new Promise((r) => setTimeout(r, 20))
      expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/shell'))).toBe(false)
      expect(requestedUrls.some((u) => graphqlOperation(u) === 'QueueContextOverlayShellQuery')).toBe(false)
      expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
      expect(container.querySelector('[data-testid="inbox-pill"]')).toBeNull()
      expect(buildPaletteCommands(authSession.value).some((c) => c.id === 'action:queue-context')).toBe(false)

      // CommandPalette useMemo must recompute when signed_in role changes
      commandPaletteOpen.value = true
      await act(async () => {
        render(h(CommandPalette, {}), { container })
      })
      const input = container.querySelector<HTMLInputElement>('input')!
      await act(async () => {
        fireEvent.input(input, { target: { value: 'queue' } })
      })
      expect(container.querySelector('[data-command-id="action:queue-context"]')).toBeNull()

      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
      await act(async () => {
        render(h(CommandPalette, {}), { container })
      })
      expect(container.querySelector('[data-command-id="action:queue-context"]')).not.toBeNull()
    } finally {
      commandPaletteOpen.value = false
      vi.unstubAllGlobals()
    }
  })

  it('preserves unsettled in-flight HITL sources without aborting them when a disjoint scoped refresh runs', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let approvalsAborts = 0
    const fetchedUrls: string[] = []
    let releaseFirstApprovals: () => void = () => {}
    const firstApprovalsGate = new Promise<void>((resolve) => {
      releaseFirstApprovals = resolve
    })
    const okJson = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isKeeperToolApprovalsRead(url)) {
        return await new Promise<Response>((resolve, reject) => {
          const onAbort = () => {
            approvalsAborts += 1
            reject(new DOMException('aborted', 'AbortError'))
          }
          if (init?.signal?.aborted) {
            onAbort()
            return
          }
          init?.signal?.addEventListener('abort', onAbort, { once: true })
          void firstApprovalsGate.then(() => {
            resolve(okJson({
              data: keeperToolApprovalsData([{ approvalId: 'apr-inflight', keeperName: 'k1', toolCallId: 'tc-1', tool: 'bash' }]),
            }))
          })
        })
      }
      if (isKeeperAsksOpenRead(url)) return okJson({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return okJson({ data: gqlDashboardGateQueueData() })
      if (url.includes('/graphql')) {
        return okJson({
          data: {
            planning: {
              __typename: 'PlanningSnapshot',
              goals: [gqlAwaitingGoal('goal-1')],
            },
            verificationRequests: EMPTY_VERIFICATION_REQUESTS,
          },
        })
      }
      return okJson({ ok: true })
    })

    const firstRefresh = refreshPendingHitl(mockFetch as unknown as typeof fetch)
    await new Promise((r) => setTimeout(r, 10))

    // Disjoint scoped refresh must NOT abort the in-flight approvals request.
    const scopedRefresh = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['planning'] })
    await scopedRefresh
    expect(approvalsAborts).toBe(0)
    expect(hitlSourceStatus.value.planning.kind).toBe('ok')
    expect(pendingGoalConfirmations.value.map((g) => g.goalId)).toEqual(['goal-1'])

    releaseFirstApprovals()
    await firstRefresh

    expect(hitlSourceStatus.value.approvals.kind).toBe('ok')
    expect(pendingApprovals.value.map((a) => a.approvalId)).toEqual(['apr-inflight'])
    expect(fetchedUrls.filter(isKeeperToolApprovalsRead).length).toBe(1)
  })

  it('coalesces overlapping refreshes for the same HITL source into one trailing pass without aborting mid-flight', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let approvalsCalls = 0
    let approvalsAborts = 0
    let releaseFirstApprovals: () => void = () => {}
    const firstApprovalsGate = new Promise<void>((resolve) => {
      releaseFirstApprovals = resolve
    })
    const okJson = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalsCalls += 1
        if (approvalsCalls === 1) {
          return await new Promise<Response>((resolve, reject) => {
            const onAbort = () => {
              approvalsAborts += 1
              reject(new DOMException('aborted', 'AbortError'))
            }
            if (init?.signal?.aborted) {
              onAbort()
              return
            }
            init?.signal?.addEventListener('abort', onAbort, { once: true })
            void firstApprovalsGate.then(() => {
              resolve(okJson({
                data: keeperToolApprovalsData([{ approvalId: 'apr-first', keeperName: 'k1', toolCallId: 'tc-1', tool: 'bash' }]),
              }))
            })
          })
        }
        return okJson({
          data: keeperToolApprovalsData([{ approvalId: 'apr-trailing', keeperName: 'k1', toolCallId: 'tc-2', tool: 'bash' }]),
        })
      }
      return okJson({ ok: true })
    })

    const first = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['approvals'] })
    await new Promise((r) => setTimeout(r, 10))

    // Two overlapping bursts coalesce into a single trailing refresh without aborting.
    const second = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['approvals'] })
    const third = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['approvals'] })
    expect(approvalsAborts).toBe(0)
    expect(approvalsCalls).toBe(1)

    releaseFirstApprovals()
    await Promise.all([first, second, third])

    expect(approvalsAborts).toBe(0)
    expect(approvalsCalls).toBe(2)
    expect(hitlSourceStatus.value.approvals.kind).toBe('ok')
    expect(pendingApprovals.value.map((a) => a.approvalId)).toEqual(['apr-trailing'])
  })

  it.each([false, true])('does not bring a decided approval back after an older read (shared with Inbox: %s)', async shared => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    const undecided = [{ approvalId: 'apr-1', keeperName: 'k1', toolCallId: 'tc-1', tool: 'bash' }]
    let decided = false
    let approvalsCalls = 0
    let releaseOlderRead: () => void = () => {}
    const olderReadGate = new Promise<void>((resolve) => { releaseOlderRead = resolve })
    const okJson = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/tool-approval') && init?.method === 'POST') {
        decided = true
        return okJson(toolReceipt(JSON.parse(String(init.body))))
      }
      if (isKeeperToolApprovalsRead(url)) {
        approvalsCalls += 1
        // The server answers from its state when the read arrives, not when the reply lands.
        const snapshot = decided ? [] : undecided
        if (approvalsCalls === 2) await olderReadGate
        return okJson({ data: keeperToolApprovalsData(snapshot) })
      }
      return okJson({ ok: true })
    }) as unknown as typeof fetch

    await refreshPendingHitl(mockFetch, { sources: ['approvals'] })
    const item = pendingApprovals.value[0]!
    expect(item.approvalId).toBe('apr-1')

    const olderRead = refreshPendingHitl(mockFetch, { sources: ['approvals'] })
    await vi.waitFor(() => expect(approvalsCalls).toBe(2))
    // Inbox or Pulse can keep Relay subscribed after the shell drops its read.
    const inboxRead = shared ? readKeeperToolApprovals({ fetchImpl: mockFetch }) : undefined
    expect(approvalsCalls).toBe(2)
    expect((await submitFastToolApproval(item, 'approve', mockFetch)).ok).toBe(true)
    expect(pendingApprovals.value).toEqual([])

    const shown: string[][] = []
    const stop = pendingApprovals.subscribe((rows) => { shown.push(rows.map((row) => row.approvalId)) })
    try {
      // The decision's own observer frame asks for the same source while the older read is out.
      const frameRead = refreshPendingHitl(mockFetch, { sources: ['approvals'] })
      releaseOlderRead()
      await Promise.all([olderRead, inboxRead, frameRead])
      await vi.waitFor(() => expect(hitlLoading.value).toBe(false))
    } finally {
      stop()
    }

    expect(shown.flat()).toEqual([])
    expect(hitlSourceStatus.value.approvals.kind).toBe('ok')
  })

  it('resets hitlLoading to false when sessionEpoch changes mid-flight without starting a new read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let releaseApprovals!: () => void
    const approvalsGate = new Promise<void>((resolve) => {
      releaseApprovals = resolve
    })
    const okJson = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeeperToolApprovalsRead(String(input))) {
        return await new Promise<Response>((resolve, reject) => {
          const onAbort = () => reject(new DOMException('aborted', 'AbortError'))
          if (init?.signal?.aborted) {
            onAbort()
            return
          }
          init?.signal?.addEventListener('abort', onAbort, { once: true })
          void approvalsGate.then(() => resolve(okJson({ data: keeperToolApprovalsData() })))
        })
      }
      return okJson({ ok: true })
    })

    const stopShell = installShellObservers(mockFetch as unknown as typeof fetch)
    try {
      const pending = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['approvals'] })
      await new Promise((r) => setTimeout(r, 10))
      expect(hitlLoading.value).toBe(true)

      // Sign out + bump epoch while approvals is still in flight.
      authSession.value = { kind: 'signed_out', authMethods: AUTH_METHODS }
      sessionEpoch.value = sessionEpoch.peek() + 1
      await pending
      expect(hitlLoading.value).toBe(false)
    } finally {
      releaseApprovals()
      stopShell()
    }
  })

  it('preserves an explicit unscoped HITL retry coalesced onto an in-flight source that returns 403', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS })
    let approvalsCalls = 0
    let releaseFirst!: () => void
    const firstGate = new Promise<void>((resolve) => {
      releaseFirst = resolve
    })
    const okJson = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalsCalls += 1
        if (approvalsCalls === 1) {
          await firstGate
          return new Response(JSON.stringify({ error: 'forbidden' }), {
            status: 403,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        return okJson({
          data: keeperToolApprovalsData([{ approvalId: 'apr-retried', keeperName: 'k1', toolCallId: 'tc-9', tool: 'bash' }]),
        })
      }
      if (isKeeperAsksOpenRead(url)) return okJson({ data: gqlKeeperAsksListData() })
      if (isDashboardGateQueueRead(url)) return okJson({ data: gqlDashboardGateQueueData() })
      if (url.includes('/graphql')) {
        return okJson({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            verificationRequests: EMPTY_VERIFICATION_REQUESTS,
          },
        })
      }
      return okJson({ ok: true })
    })

    const scoped = refreshPendingHitl(mockFetch as unknown as typeof fetch, { sources: ['approvals'] })
    await new Promise((r) => setTimeout(r, 10))
    const explicitRetry = refreshPendingHitl(mockFetch as unknown as typeof fetch)

    releaseFirst()
    await Promise.all([scoped, explicitRetry])

    expect(approvalsCalls).toBe(2)
    expect(hitlSourceStatus.value.approvals.kind).toBe('ok')
    expect(pendingApprovals.value.map((a) => a.approvalId)).toEqual(['apr-retried'])
  })

  describe('provenance build probe', () => {
    const SERVER_IDENTITY = 'd5ca3fa9b36ce20c19d6f2d809154409de5b7cc0/clean'
    const BUNDLE_IDENTITY = `0123456789abcdef0123456789abcdef01234567/modified:${'a'.repeat(64)}`

    function healthJson(dashboardSurface?: Record<string, unknown>): Response {
      return hitlJson({ version: '0.83.21', ...(dashboardSurface ? { dashboard_surface: dashboardSurface } : {}) })
    }

    function popoverRow(fact: 'server-version' | 'server-build' | 'bundle-build'): { readonly value: string | null; readonly title: string | null } {
      const dd = container.querySelector(`.ap-prov-popover [data-fact="${fact}"] dd`)
      return { value: dd?.textContent ?? null, title: dd?.getAttribute('title') ?? null }
    }

    async function openProvenancePopover(): Promise<HTMLButtonElement> {
      await act(async () => {
        render(h(TopBar, {}), { container })
      })
      const provBtn = container.querySelector('[data-testid="provenance-pill"]') as HTMLButtonElement
      await act(async () => {
        fireEvent.click(provBtn)
      })
      await waitFor(() => expect(container.querySelector('.ap-prov-popover')).not.toBeNull())
      // Opening the popover forces a probe. One that ends in the epoch it began
      // sets `checkedAt`.
      await waitFor(() => expect(buildConnectionInfo.value.checkedAt).not.toBeNull())
      return provBtn
    }

    afterEach(() => {
      vi.unstubAllGlobals()
    })

    it('shows both source identities and lights the drift dot when the server reports a mismatched pair', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const healthInits: RequestInit[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthInits.push(init ?? {})
        return healthJson({
          schema: 'masc.dashboard_surface.v1',
          status: 'mismatched',
          binary_source_identity: SERVER_IDENTITY,
          dashboard_source_identity: BUNDLE_IDENTITY,
        })
      }))

      const provBtn = await openProvenancePopover()

      // The probe goes through the API client with same-origin session cookies.
      expect(healthInits).toHaveLength(1)
      expect(healthInits[0]?.credentials).toBe('same-origin')
      expect(buildConnectionInfo.value).toMatchObject({
        version: '0.83.21',
        serverSourceIdentity: SERVER_IDENTITY,
        bundleSourceIdentity: BUNDLE_IDENTITY,
        status: 'mismatched',
        mismatched: true,
      })
      await waitFor(() => expect(provBtn.querySelector('.ap-prov-drift-dot')).not.toBeNull())
      expect(popoverRow('server-version')).toEqual({ value: '0.83.21', title: null })
      expect(popoverRow('server-build')).toEqual({ value: 'd5ca3fa9b3 clean', title: SERVER_IDENTITY })
      expect(popoverRow('bundle-build')).toEqual({ value: '0123456789 modified', title: BUNDLE_IDENTITY })
      expect(container.querySelector('.ap-prov-mismatch')?.textContent).toContain('scripts/install-local-build.sh')
    })

    it('shows both builds without the drift dot when the server reports the pair as ok', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => (
        String(input) === '/health'
          ? healthJson({
            schema: 'masc.dashboard_surface.v1',
            status: 'ok',
            binary_source_identity: SERVER_IDENTITY,
            dashboard_source_identity: SERVER_IDENTITY,
          })
          : hitlJson({ error: 'unexpected' }, 500)
      )))

      const provBtn = await openProvenancePopover()

      expect(buildConnectionInfo.value).toMatchObject({
        version: '0.83.21',
        serverSourceIdentity: SERVER_IDENTITY,
        bundleSourceIdentity: SERVER_IDENTITY,
        status: 'ok',
        mismatched: false,
      })
      expect(provBtn.querySelector('.ap-prov-drift-dot')).toBeNull()
      expect(popoverRow('server-build')).toEqual({ value: 'd5ca3fa9b3 clean', title: SERVER_IDENTITY })
      expect(popoverRow('bundle-build')).toEqual({ value: 'd5ca3fa9b3 clean', title: SERVER_IDENTITY })
      expect(container.querySelector('.ap-prov-mismatch')).toBeNull()
    })

    it('does not compare the two identities itself: an ok status lights nothing even when they differ', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => (
        String(input) === '/health'
          ? healthJson({
            status: 'ok',
            binary_source_identity: SERVER_IDENTITY,
            dashboard_source_identity: BUNDLE_IDENTITY,
          })
          : hitlJson({ error: 'unexpected' }, 500)
      )))

      const provBtn = await openProvenancePopover()

      // The server alone judges the pair. This client does not compare the
      // two identities, whatever they are.
      expect(buildConnectionInfo.value).toMatchObject({
        serverSourceIdentity: SERVER_IDENTITY,
        bundleSourceIdentity: BUNDLE_IDENTITY,
        status: 'ok',
        mismatched: false,
      })
      expect(provBtn.querySelector('.ap-prov-drift-dot')).toBeNull()
      expect(container.querySelector('.ap-prov-mismatch')).toBeNull()
    })

    it('shows a build only for an identity in the declared form', () => {
      expect(formatSourceIdentity(SERVER_IDENTITY)).toBe('d5ca3fa9b3 clean')
      expect(formatSourceIdentity(BUNDLE_IDENTITY)).toBe('0123456789 modified')
      expect(formatSourceIdentity(`${'A'.repeat(40)}/clean`)).toBeNull()
      expect(formatSourceIdentity('abc/clean')).toBeNull()
      expect(formatSourceIdentity(`${'a'.repeat(39)}/clean`)).toBeNull()
      expect(formatSourceIdentity(`${'a'.repeat(41)}/clean`)).toBeNull()
      expect(formatSourceIdentity(`${'a'.repeat(40)}/modified:not-hex`)).toBeNull()
      expect(formatSourceIdentity(`${'a'.repeat(40)}/modified:`)).toBeNull()
      expect(formatSourceIdentity(`${'a'.repeat(40)}/clean/extra`)).toBeNull()
      expect(formatSourceIdentity(null)).toBeNull()
    })

    it('forgets what the earlier credential read when the session epoch changes', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      let surface: Record<string, unknown> = {
        status: 'mismatched',
        binary_source_identity: SERVER_IDENTITY,
        dashboard_source_identity: BUNDLE_IDENTITY,
      }
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => (
        String(input) === '/health' ? healthJson(surface) : hitlJson({ error: 'unexpected' }, 500)
      )))
      const stopObserving = installShellObservers()
      try {
        buildConnectionInfo.value = {
          version: '0.83.21',
          serverSourceIdentity: SERVER_IDENTITY,
          bundleSourceIdentity: BUNDLE_IDENTITY,
          status: 'mismatched',
          mismatched: true,
          checkedAt: 1,
        }
        // The next credential reads a pair the server calls ok.
        surface = {
          status: 'ok',
          binary_source_identity: SERVER_IDENTITY,
          dashboard_source_identity: SERVER_IDENTITY,
        }
        await act(async () => {
          bumpSessionEpoch()
        })
        // The reset is immediate; the reading for the new epoch follows.
        await waitFor(() => expect(buildConnectionInfo.value.status).toBe('ok'))
        expect(buildConnectionInfo.value.checkedAt).not.toBe(1)
        expect(buildConnectionInfo.value).toMatchObject({
          serverSourceIdentity: SERVER_IDENTITY,
          bundleSourceIdentity: SERVER_IDENTITY,
          status: 'ok',
          mismatched: false,
        })
      } finally { stopObserving() }
    })

    it('keeps nothing of the earlier reading while the read for the new epoch is pending, nor after it fails', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      let rejectHealth: ((reason: unknown) => void) | null = null
      let healthReads = 0
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthReads += 1
        return new Promise<Response>((_, reject) => {
          rejectHealth = reject
        })
      }))
      const stopObserving = installShellObservers()
      try {
        buildConnectionInfo.value = {
          version: '0.83.21',
          serverSourceIdentity: SERVER_IDENTITY,
          bundleSourceIdentity: BUNDLE_IDENTITY,
          status: 'mismatched',
          mismatched: true,
          checkedAt: 1,
        }
        await act(async () => {
          bumpSessionEpoch()
        })
        // The reset does not wait for the read of the new epoch.
        await waitFor(() => expect(healthReads).toBe(1))
        expect(buildConnectionInfo.value).toEqual({
          version: null,
          serverSourceIdentity: null,
          bundleSourceIdentity: null,
          status: null,
          mismatched: false,
          checkedAt: null,
        })
        await act(async () => {
          rejectHealth?.(new TypeError('Failed to fetch'))
        })
        // The failed probe ends and stamps `checkedAt`; it reports nothing.
        await waitFor(() => expect(buildConnectionInfo.value.checkedAt).not.toBeNull())
        expect(buildConnectionInfo.value).toMatchObject({
          version: null,
          serverSourceIdentity: null,
          bundleSourceIdentity: null,
          status: null,
          mismatched: false,
        })
      } finally { stopObserving() }
    })

    it('asks for the build again when another instance of the server answers, and not when the same one does', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      let healthReads = 0
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthReads += 1
        return healthJson({
          status: 'mismatched',
          binary_source_identity: SERVER_IDENTITY,
          dashboard_source_identity: BUNDLE_IDENTITY,
        })
      }))
      const stopObserving = installShellObservers()
      try {
        for (const instance of ['first', null, 'first', null]) setObserverSseInstanceId(instance)
        expect(healthReads).toBe(0)
        setObserverSseInstanceId('second')
        await waitFor(() => expect(buildConnectionInfo.value.mismatched).toBe(true))
        expect(healthReads).toBe(1)
      } finally {
        stopObserving()
        setObserverSseInstanceId(null)
      }
    })

    it('forgets the reading when the session can no longer read the server', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const stopObserving = installShellObservers()
      try {
        buildConnectionInfo.value = {
          version: '0.83.21',
          serverSourceIdentity: SERVER_IDENTITY,
          bundleSourceIdentity: BUNDLE_IDENTITY,
          status: 'mismatched',
          mismatched: true,
          checkedAt: 1,
        }
        await act(async () => {
          authSession.value = makeSignedOutSession()
        })
        expect(buildConnectionInfo.value).toEqual({
          version: null,
          serverSourceIdentity: null,
          bundleSourceIdentity: null,
          status: null,
          mismatched: false,
          checkedAt: null,
        })
      } finally { stopObserving() }
    })

    it('discards a delayed build reply after a same-epoch session refusal', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      let resolveHealth: ((response: Response) => void) | undefined
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
        String(input) === '/health'
          ? new Promise<Response>((resolve) => { resolveHealth = resolve })
          : hitlJson({ error: 'unexpected' }, 500)))
      const stopObserving = installShellObservers()
      try {
        const oldProbe = probeBuildConnectionInfo({ force: true })
        await waitFor(() => expect(resolveHealth).toBeDefined())
        const session = await bootstrapAuthSession({
          fetchImpl: async (input) => String(input) === '/health'
            ? healthJson()
            : hitlJson({ error: 'authorization required' }, 401),
        })
        expect(session.kind).toBe('signed_out')
        resolveHealth?.(healthJson({
          status: 'mismatched',
          binary_source_identity: SERVER_IDENTITY,
          dashboard_source_identity: BUNDLE_IDENTITY,
        }))
        await oldProbe
        expect(buildConnectionInfo.value).toMatchObject({
          serverSourceIdentity: null,
          bundleSourceIdentity: null,
          mismatched: false,
        })
      } finally { stopObserving() }
    })

    it('keeps the newer credentialed build probe when an earlier reply arrives late', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const replies: ((response: Response) => void)[] = []
      vi.stubGlobal('fetch', vi.fn(async () =>
        new Promise<Response>((resolve) => { replies.push(resolve) })))
      const older = probeBuildConnectionInfo({ force: true })
      const newer = probeBuildConnectionInfo({ force: true })
      try {
        expect(replies).toHaveLength(2)
        replies[1]!(healthJson({ status: 'ok', binary_source_identity: SERVER_IDENTITY }))
        await newer
        replies[0]!(healthJson({
          status: 'mismatched',
          binary_source_identity: SERVER_IDENTITY,
          dashboard_source_identity: BUNDLE_IDENTITY,
        }))
        await older
        expect(buildConnectionInfo.value).toMatchObject({ status: 'ok', mismatched: false })
      } finally {
        for (const reply of replies) reply(healthJson())
        await Promise.all([older, newer])
      }
    })

    it('keeps only the public version through repeated bootstrap failures', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const healthInits: RequestInit[] = []
      const surface = {
        status: 'mismatched',
        binary_source_identity: SERVER_IDENTITY,
        dashboard_source_identity: BUNDLE_IDENTITY,
      }
      let resolveOldHealth: ((response: Response) => void) | undefined
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthInits.push(init ?? {})
        if (init?.credentials === 'same-origin') {
          return new Promise<Response>((resolve) => { resolveOldHealth = resolve })
        }
        return healthJson(surface)
      }))
      const readUnavailableSession = () => bootstrapAuthSession({
        fetchImpl: async (input) => String(input) === '/health'
          ? healthJson()
          : hitlJson({ error: 'temporarily unavailable' }, 503),
      })
      const stopObserving = installShellObservers()
      const oldProbe = probeBuildConnectionInfo({ force: true })
      try {
        await waitFor(() => expect(resolveOldHealth).toBeDefined())
        const session = await readUnavailableSession()
        expect(session.kind).toBe('unavailable')

        await act(async () => { render(h(TopBar, {}), { container }) })
        const provBtn = container.querySelector('[data-testid="provenance-pill"]') as HTMLButtonElement
        await act(async () => { fireEvent.click(provBtn) })
        await act(async () => {
          resolveOldHealth?.(healthJson(surface))
          await oldProbe
        })
        await waitFor(() => expect(popoverRow('server-version').value).toBe('0.83.21'))
        expect(healthInits).toHaveLength(2)
        expect(healthInits[0]?.signal?.aborted).toBe(true)
        expect(healthInits[1]?.credentials).toBe('omit')
        expect(popoverRow('server-build').value).toBe('미보고')
        expect(popoverRow('bundle-build').value).toBe('미보고')
        expect(container.querySelector('.ap-prov-mismatch')).toBeNull()

        await act(async () => { await readUnavailableSession() })
        expect(popoverRow('server-version').value).toBe('0.83.21')
        expect(popoverRow('server-build').value).toBe('미보고')
        expect(healthInits).toHaveLength(2)
      } finally {
        resolveOldHealth?.(healthJson())
        stopObserving()
      }
    })

    it('refreshes the open build popover when member access recovers', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const healthCredentials: (RequestCredentials | undefined)[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthCredentials.push(init?.credentials)
        return init?.credentials === 'same-origin'
          ? healthJson({
              status: 'mismatched',
              binary_source_identity: SERVER_IDENTITY,
              dashboard_source_identity: BUNDLE_IDENTITY,
            })
          : healthJson()
      }))
      const stopObserving = installShellObservers()
      try {
        await bootstrapAuthSession({
          fetchImpl: async (input) => String(input) === '/health'
            ? healthJson()
            : hitlJson({ error: 'temporarily unavailable' }, 503),
        })
        const provBtn = await openProvenancePopover()
        expect(popoverRow('server-version').value).toBe('0.83.21')
        expect(popoverRow('server-build').value).toBe('미보고')

        await act(async () => {
          const session = await bootstrapAuthSession({
            fetchImpl: async (input) => {
              const url = String(input)
              if (url === '/health') return healthJson()
              if (url === '/auth/session') {
                return hitlJson({ user_id: 'acct-admin-1', csrf_token: 'csrf-1', expires_at_ms: 1_900_000_000_000 })
              }
              if (url === '/api/v1/auth/whoami') {
                return hitlJson({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'worker' })
              }
              return hitlJson({ error: 'unexpected' }, 500)
            },
          })
          expect(session.kind).toBe('signed_in')
        })
        await waitFor(() => expect(popoverRow('server-build').value).toBe('d5ca3fa9b3 clean'))
        expect(popoverRow('bundle-build').value).toBe('0123456789 modified')
        expect(provBtn.getAttribute('aria-expanded')).toBe('true')
        expect(container.querySelector('.ap-prov-mismatch')).not.toBeNull()
        expect(healthCredentials).toEqual(['omit', 'same-origin'])
      } finally { stopObserving() }
    })

    it('keeps identities and status null but keeps the version when the /health read is anonymous', async () => {
      authSession.value = makeSignedOutSession()
      const healthInits: RequestInit[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        if (String(input) !== '/health') return hitlJson({ error: 'unexpected' }, 500)
        healthInits.push(init ?? {})
        return healthJson()
      }))

      const provBtn = await openProvenancePopover()

      expect(healthInits).toHaveLength(1)
      expect(healthInits[0]?.credentials).toBe('omit')
      expect(buildConnectionInfo.value).toMatchObject({
        version: '0.83.21',
        serverSourceIdentity: null,
        bundleSourceIdentity: null,
        status: null,
        mismatched: false,
      })
      expect(provBtn.querySelector('.ap-prov-drift-dot')).toBeNull()
      expect(popoverRow('server-version')).toEqual({ value: '0.83.21', title: null })
      expect(popoverRow('server-build')).toEqual({ value: '미보고', title: null })
      expect(popoverRow('bundle-build')).toEqual({ value: '미보고', title: null })
      expect(container.querySelector('.ap-prov-mismatch')).toBeNull()
    })

    it('falls back to the bootstrap /health payload for the version when the next read fails on the network', async () => {
      let healthReads = 0
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url === '/health') {
          healthReads += 1
          if (healthReads > 1) throw new TypeError('Failed to fetch')
          return healthJson()
        }
        if (url === '/auth/session') {
          return hitlJson({ error: 'unauthorized' }, 401)
        }
        return hitlJson({ error: 'unexpected' }, 500)
      }))

      await act(async () => {
        await bootstrapAuthSession()
      })
      await act(async () => {
        await probeBuildConnectionInfo()
      })

      expect(healthReads).toBe(2)
      expect(buildConnectionInfo.value).toMatchObject({
        version: '0.83.21',
        serverSourceIdentity: null,
        bundleSourceIdentity: null,
        status: null,
        mismatched: false,
      })
    })

    it('does not read /health again when the bootstrap payload already carries dashboard_surface', async () => {
      let healthReads = 0
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url === '/health') {
          healthReads += 1
          return healthJson({
            schema: 'masc.dashboard_surface.v1',
            status: 'ok',
            binary_source_identity: SERVER_IDENTITY,
            dashboard_source_identity: SERVER_IDENTITY,
          })
        }
        if (url === '/auth/session') {
          return hitlJson({ user_id: 'acct-admin-1', csrf_token: 'csrf-1', expires_at_ms: 1_900_000_000_000 })
        }
        if (url === '/api/v1/auth/whoami') {
          return hitlJson({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'admin' })
        }
        return hitlJson({ error: 'unexpected' }, 500)
      }))

      await act(async () => {
        await bootstrapAuthSession()
      })
      await act(async () => {
        await probeBuildConnectionInfo()
      })

      expect(healthReads).toBe(1)
      expect(buildConnectionInfo.value).toMatchObject({
        version: '0.83.21',
        serverSourceIdentity: SERVER_IDENTITY,
        bundleSourceIdentity: SERVER_IDENTITY,
        status: 'ok',
        mismatched: false,
      })
    })
  })

  it('abbreviates opaque hex principal IDs in TopBar trigger, hides redundant single default workspace, and quiets healthy provenance', async () => {
    const opaqueHex = 'e800c7177c88f00d2a8cf1b7e63e6d53'
    authSession.value = makeSignedInSession({
      accountId: opaqueHex,
      displayName: opaqueHex,
      role: 'admin',
      authMethods: AUTH_METHODS,
    })
    registerWorkspaceTargets([{ id: 'default', label: 'Default Workspace' }])
    activeWorkspaceId.value = 'default'
    navigate('/pulse')

    const streamClosers: Array<() => void> = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/auth/events')) {
        const stream = new ReadableStream({
          start(controller) {
            streamClosers.push(() => {
              try { controller.close() } catch { /* already closed */ }
            })
          },
        })
        return new Response(stream, { status: 200, headers: observerHeaders })
      }
      return hitlJson({ ok: true })
    }))

    try {
      await act(async () => {
        render(h(TopBar, {}), { container })
        void startObserverStream()
      })
      await waitFor(() => expect(observerConnected.value).toBe(true))

      const trigger = container.querySelector('[data-testid="account-workspace-switcher"]') as HTMLButtonElement
      expect(trigger.querySelector('.ap-switcher-avatar')?.textContent).toBe('OP')
      expect(trigger.querySelector('.ap-switcher-principal')?.textContent).toBe('Operator')
      expect(trigger.querySelector('.ap-switcher-role')?.textContent).toBe('Admin')
      expect(trigger.querySelector('.ap-switcher-ws')).toBeNull()
      expect(trigger.textContent).not.toContain(opaqueHex)
      expect(trigger.getAttribute('title')).toContain(opaqueHex)

      // Full accountId remains visible when opening the account popover.
      await act(async () => {
        fireEvent.click(trigger)
      })
      expect(container.querySelector('.ap-switcher-id-sub')?.textContent).toContain(opaqueHex)
      await act(async () => { fireEvent.click(trigger) })

      // While all is well the bar says nothing. The palette still opens the panel, and closing it leaves the keyboard in the bar.
      const sign = () => container.querySelector('[data-testid="provenance-pill"]')
      const paletteButton = container.querySelector<HTMLButtonElement>('[data-testid="cmdk-trigger"]')!
      expect(sign()).toBeNull()
      await act(async () => {
        await buildPaletteCommands(authSession.value).find((c) => c.id === 'action:connection')!.run()
      })
      expect(container.querySelector('.ap-prov-popover')).not.toBeNull()
      expect(document.activeElement).toBe(sign())
      await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
      expect(container.querySelector('.ap-prov-popover')).toBeNull()
      expect(sign()).toBeNull()
      expect(document.activeElement).toBe(paletteButton)

      await act(async () => {
        stopObserverStream()
        for (const close of streamClosers) close()
      })
      await waitFor(() => expect(observerConnected.value).toBe(false))
      await waitFor(() => expect(sign()).not.toBeNull())

      // Human displayName and multi-workspace targets stay explicit.
      await act(async () => {
        authSession.value = makeSignedInSession({
          accountId: 'acc-alice',
          displayName: 'alice',
          role: 'worker',
          authMethods: AUTH_METHODS,
        })
        registerWorkspaceTargets([
          { id: 'default', label: 'Default Workspace' },
          { id: 'staging', label: 'Staging', baseUrl: 'https://staging.example' },
        ])
      })
      expect(trigger.querySelector('.ap-switcher-principal')?.textContent).toBe('@alice')
      expect(trigger.querySelector('.ap-switcher-ws')?.textContent).toBe('Default Workspace')
    } finally {
      stopObserverStream()
      for (const close of streamClosers) close()
      vi.unstubAllGlobals()
    }
  })
})
