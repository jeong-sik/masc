import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { signal } from '@preact/signals'
import { startNavTelemetry } from '../lib/nav-telemetry'
import {
  captureDashboardCredentialOwner,
  clearStoredToken,
  dashboardCredentialOwnerIsCurrent,
  getStoredToken,
  getStoredTokenMeta,
  setStoredToken,
  subscribeStoredTokenChanges,
} from '../api/core'
import { apiGet } from './transport'
import { currentCanonicalDashboardActor, setCanonicalDashboardActor } from '../lib/dashboard-session-actor'
import type { RouteState } from '../types'
import {
  activeWorkspaceId,
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canAccessTokenAdmin,
  canUseSingleUserTokenAdmin,
  canUseSingleUserTokenRead,
  currentSessionEpoch,
  getActiveCsrfToken,
  getSingleUserToken,
  installAuthLifecycleGuards,
  isAuthenticated,
  isEpochCurrent,
  isSingleUserMember,
  normalizeBearerToken,
  refreshMultiAccountCsrf,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  resolveWorkspaceUrl,
  selectWorkspace,
  sessionEpoch,
  setSingleUserToken,
  verifyAndApplySingleUserToken,
  wipeTransientSecrets,
  workspaceTargets,
} from './auth'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('core/auth', () => {
  beforeEach(() => {
    resetAuthStateForTests()
  })

  afterEach(() => {
    resetAuthStateForTests()
  })

  it('defaults to single_user when /health omits account_mode and never probes dev-token unless advertised', async () => {
    const calls: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calls.push(url)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ ok: true })
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('single_user_local')
    expect(isAuthenticated.value).toBe(true)
    expect(calls).toEqual(['/health', '/api/v1/dashboard/shell'])
    expect(calls).not.toContain('/api/v1/dashboard/dev-token')
  })

  it('probes /api/v1/dashboard/dev-token ONLY when health.auth_methods.dev_token === true', async () => {
    const calls: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push(url)
      if (url === '/health') {
        return jsonResponse({ status: 'ok', account_mode: null, auth_methods: { dev_token: true } })
      }
      if (url === '/api/v1/dashboard/dev-token') {
        return jsonResponse({ token: 'dev-placeholder-val' })
      }
      if (url === '/api/v1/dashboard/shell') {
        const hdrs = init?.headers as Record<string, string>
        expect(hdrs.Authorization).toBe('Bearer dev-placeholder-val')
        return jsonResponse({ ok: true })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('single_user_local')
    if (session.kind === 'single_user_local') {
      expect(session.tokenPresent).toBe(true)
    }
    expect(getSingleUserToken()).toBe('dev-placeholder-val')
    expect(calls).toEqual(['/health', '/api/v1/dashboard/dev-token', '/api/v1/dashboard/shell'])
  })

  it('transitions to single_user_auth_required on 401 and unavailable on 5xx from shell probe', async () => {
    const authReqFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ error: 'unauthorized' }, 401)
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: authReqFetch as unknown as typeof fetch })
    expect(session.kind).toBe('single_user_auth_required')
    expect(isAuthenticated.value).toBe(false)

    // 503 during engine startup must fail closed to unavailable, NEVER single_user_local
    resetAuthStateForTests()
    const unavailableFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ error: 'engine_starting' }, 503)
      throw new Error(`unexpected url: ${url}`)
    })
    const down = await bootstrapAuthSession({ fetchImpl: unavailableFetch as unknown as typeof fetch })
    expect(down.kind).toBe('unavailable')
    expect(isAuthenticated.value).toBe(false)
  })

  it('reads live OCaml GET /auth/session + GET /api/v1/auth/whoami for Multi_account Admin/Worker/signed-out', async () => {
    const calls: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calls.push(url)
      if (url === '/health') {
        return jsonResponse({
          status: 'ok',
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, dev_token: false },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'usr-alice',
          expires_at_ms: 1_800_000_000_000,
          csrf_token: 'csrf-val-1',
          reads_shared_source: false,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'usr-alice' },
          role: 'admin',
          binding: { kind: 'browser_session' },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('multi_account_signed_in')
    if (session.kind === 'multi_account_signed_in') {
      expect(session.accountId).toBe('usr-alice')
      expect(session.role).toBe('admin')
      expect(session.csrfToken).toBe('csrf-val-1')
    }
    expect(getActiveCsrfToken()).toBe('csrf-val-1')
    expect(calls).toEqual(['/health', '/auth/session', '/api/v1/auth/whoami'])
    expect(calls).not.toContain('/api/v1/dashboard/dev-token')

    // Worker role + unknown role fail-closed to 'viewer'
    resetAuthStateForTests()
    const workerFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-bob', expires_at_ms: 1, csrf_token: 'csrf-b', reads_shared_source: false })
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-bob' }, role: 'worker' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const workerSession = await bootstrapAuthSession({ fetchImpl: workerFetch as unknown as typeof fetch })
    expect(workerSession.kind).toBe('multi_account_signed_in')
    if (workerSession.kind === 'multi_account_signed_in') {
      expect(workerSession.role).toBe('worker')
    }

    // Signed-out transition (401 on GET /auth/session)
    resetAuthStateForTests()
    const signedOutFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'multi_account' })
      if (url === '/auth/session') return jsonResponse({ error: 'credential_required' }, 401)
      throw new Error(`unexpected url: ${url}`)
    })
    const out = await bootstrapAuthSession({ fetchImpl: signedOutFetch as unknown as typeof fetch })
    expect(out.kind).toBe('multi_account_signed_out')
    expect(isAuthenticated.value).toBe(false)
  })

  it('reads whether the account server shows a shared source, and refuses a session that does not say', async () => {
    const answering = (session: Record<string, unknown>): typeof fetch => async (input) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse(session)
      if (url === '/api/v1/auth/whoami') return jsonResponse({ principal: { kind: 'human', id: 'usr-1' }, role: 'worker' })
      throw new Error(`unexpected url: ${url}`)
    }
    const signedIn = { user_id: 'usr-1', csrf_token: 'c1' }
    const shared = await bootstrapAuthSession({ fetchImpl: answering({ ...signedIn, reads_shared_source: true }) })
    expect(shared).toMatchObject({ kind: 'multi_account_signed_in', readsSharedSource: true })
    for (const session of [signedIn, { ...signedIn, reads_shared_source: 'true' }]) {
      resetAuthStateForTests()
      const refused = await bootstrapAuthSession({ fetchImpl: answering(session) })
      expect(refused.kind).toBe('unavailable')
    }
  })

  it.each(['/auth/session', '/api/v1/auth/whoami'])(
    'reports a malformed %s response without surfacing the JSON parser exception',
    async (malformedPath) => {
      const fetchMock: typeof fetch = async (input) => {
        const url = String(input)
        if (url === malformedPath) return new Response('{ invalid json')
        if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
        if (url === '/auth/session') return jsonResponse({ user_id: 'acct-1', csrf_token: 'csrf-1', reads_shared_source: false })
        throw new Error(`unexpected url: ${url}`)
      }
      const session = await bootstrapAuthSession({ fetchImpl: fetchMock })
      expect(session).toEqual({ kind: 'unavailable', reason: `GET ${malformedPath} returned malformed payload` })
      expect(getActiveCsrfToken()).toBeNull()
    },
  )

  it('rejects non-human principals and detects mid-bootstrap session/whoami user_id mismatch', async () => {
    const servicePrincipalFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-1', csrf_token: 'c1', reads_shared_source: false })
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'service_credential', id: 'svc-1' }, role: 'worker' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const rejected = await bootstrapAuthSession({ fetchImpl: servicePrincipalFetch as unknown as typeof fetch })
    expect(rejected.kind).toBe('unavailable')

    resetAuthStateForTests()
    const epochBefore = currentSessionEpoch()
    const mismatchFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-1', csrf_token: 'c1', reads_shared_source: false })
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-2' }, role: 'admin' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const drifted = await bootstrapAuthSession({ fetchImpl: mismatchFetch as unknown as typeof fetch })
    expect(drifted.kind).toBe('account_changed')
    expect(currentSessionEpoch()).toBe(epochBefore + 1)
  })

  it('fails closed to unavailable on unknown account_mode', async () => {
    const fetchMock = vi.fn(async () => jsonResponse({ account_mode: 'future_mode_v9' }))
    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('unavailable')
  })

  it('increments monotonic sessionEpoch on workspace switch, token update, and enforces same-origin baseUrl', async () => {
    const epoch0 = currentSessionEpoch()
    registerWorkspaceTargets([
      { id: 'ws-1', label: 'Workspace 1', baseUrl: '/ws/one/' },
      { id: 'ws-2', label: 'Workspace 2', baseUrl: 'https://evil.example.invalid/ws' },
      { id: 'ws-3', label: 'Workspace 3', baseUrl: '//evil.example/ws' },
    ])
    expect(workspaceTargets.value).toHaveLength(3)
    expect(activeWorkspaceId.value).toBe('ws-1')
    expect(resolveWorkspaceUrl('/api/v1/dashboard/shell')).toBe('/ws/one/api/v1/dashboard/shell')
    expect(sessionEpoch.value).toBeGreaterThan(epoch0)

    const epoch1 = currentSessionEpoch()
    expect(selectWorkspace('ws-2')).toBe(true)
    expect(selectWorkspace('ws-2')).toBe(false) // idempotent
    expect(currentSessionEpoch()).toBe(epoch1 + 1)
    expect(isEpochCurrent(epoch1)).toBe(false)
    // Cross-origin baseUrl is refused fail-closed so cookies/CSRF stay same-origin
    expect(resolveWorkspaceUrl('/api/v1/dashboard/shell')).toBe('/api/v1/dashboard/shell')

    // Protocol-relative baseUrl ("//evil.example/ws") is ALSO refused fail-closed
    expect(selectWorkspace('ws-3')).toBe(true)
    expect(resolveWorkspaceUrl('/api/v1/dashboard/shell')).toBe('/api/v1/dashboard/shell')

    const epoch2 = currentSessionEpoch()
    setSingleUserToken('local-val-1')
    expect(currentSessionEpoch()).toBe(epoch2 + 1)

    const epoch3 = bumpSessionEpoch()
    expect(epoch3).toBe(epoch2 + 2)
  })

  it('detects cross-tab account switch via storage event and wipes secrets on pagehide', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'acct-1', expires_at_ms: 1, csrf_token: 'csrf-initial', reads_shared_source: false })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-1' }, role: 'worker' })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    const epochBefore = currentSessionEpoch()
    const dispose = installAuthLifecycleGuards(fetchMock as unknown as typeof fetch)

    try {
      const storageEvt = new StorageEvent('storage', {
        key: 'masc.core.account_marker',
        oldValue: 'acct-1',
        newValue: 'acct-2',
      })
      window.dispatchEvent(storageEvt)

      expect(authSession.value.kind).toBe('account_changed')
      if (authSession.value.kind === 'account_changed') {
        expect(authSession.value.previousAccountId).toBe('acct-1')
        expect(authSession.value.nextAccountId).toBe('acct-2')
      }
      expect(currentSessionEpoch()).toBe(epochBefore + 1)
      expect(getActiveCsrfToken()).toBeNull()

      setSingleUserToken('ephemeral-val')
      expect(getSingleUserToken()).toBe('ephemeral-val')
      window.dispatchEvent(new Event('pagehide'))
      expect(getSingleUserToken()).toBeNull()
    } finally {
      dispose()
      wipeTransientSecrets()
    }
  })

  it('bumps sessionEpoch and exits signed-in state on visibilitychange when session expires or workspace_id drifts', async () => {
    let sessionAlive = true
    let serverWorkspace = 'ws-initial'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        if (!sessionAlive) return jsonResponse({ error: 'expired' }, 401)
        return jsonResponse({ user_id: 'acct-vis', expires_at_ms: 1, csrf_token: 'csrf-vis', reads_shared_source: false })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'acct-vis' },
          role: 'admin',
          workspace_id: serverWorkspace,
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const epoch0 = currentSessionEpoch()
    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(activeWorkspaceId.value).toBe('ws-initial')
    expect(currentSessionEpoch()).toBe(epoch0 + 1)

    const dispose = installAuthLifecycleGuards(fetchMock as unknown as typeof fetch)
    try {
      // Server expires session while tab was hidden
      sessionAlive = false
      const epochBeforeVis = currentSessionEpoch()
      Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'visible' })
      document.dispatchEvent(new Event('visibilitychange'))
      await new Promise((r) => setTimeout(r, 0))

      expect(authSession.value.kind).toBe('account_changed')
      expect(currentSessionEpoch()).toBe(epochBeforeVis + 1)
      expect(getActiveCsrfToken()).toBeNull()
    } finally {
      dispose()
      wipeTransientSecrets()
    }
  })

  it('refreshes CSRF token via GET /auth/session + whoami and detects account drift', async () => {
    let csrfCounter = 1
    let accountId = 'acct-1'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: accountId,
          expires_at_ms: 1_800_000_000_000,
          csrf_token: `csrf-rev-${csrfCounter++}`,
          reads_shared_source: false,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: accountId }, role: 'admin' })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(getActiveCsrfToken()).toBe('csrf-rev-1')

    const refreshed = await refreshMultiAccountCsrf(fetchMock as unknown as typeof fetch)
    expect(refreshed).toBe('csrf-rev-2')
    expect(getActiveCsrfToken()).toBe('csrf-rev-2')

    accountId = 'acct-other'
    const epochBefore = currentSessionEpoch()
    const afterDrift = await refreshMultiAccountCsrf(fetchMock as unknown as typeof fetch)
    expect(afterDrift).toBeNull()
    expect(authSession.value.kind).toBe('account_changed')
    expect(currentSessionEpoch()).toBe(epochBefore + 1)
  })

  it('gates nav-telemetry POSTs while unauthenticated (0x 401 on boot/sign-out)', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(jsonResponse({ ok: true }))
    const routeSig = signal<RouteState>({ tab: 'overview', params: {}, postId: null })
    const dispose = startNavTelemetry({ routeSignal: routeSig })
    try {
      expect(fetchSpy).not.toHaveBeenCalled()

      authSession.value = {
        kind: 'multi_account_signed_out',
        mode: 'multi_account',
        authMethods: { google: true, github: false, dev_token: false },
      }
      routeSig.value = { tab: 'keepers', params: { section: 'keepers' }, postId: null }
      expect(fetchSpy).not.toHaveBeenCalled()

      authSession.value = {
        kind: 'multi_account_signed_in',
        mode: 'multi_account',
        accountId: 'acct-1',
        email: null,
        displayName: 'Alice',
        role: 'admin',
        csrfToken: 'csrf-nav-1',
        authMethods: { google: true, github: false, dev_token: false },
        workspaceId: 'default',
        readsSharedSource: false,
      }
      routeSig.value = { tab: 'monitoring', params: { section: 'agents' }, postId: null }
      expect(fetchSpy).toHaveBeenCalledTimes(1)
      const [url, init] = fetchSpy.mock.calls[0]!
      expect(url).toBe('/api/v1/dashboard/nav-event')
      expect((init?.headers as Record<string, string>)['x-masc-csrf-token']).toBe('csrf-nav-1')
    } finally {
      dispose()
      fetchSpy.mockRestore()
    }
  })

  it('retires the old credential owner on URL login, manual replacement, and clear', async () => {
    setStoredToken('previous-dev-token', { source: 'dev', actor: 'dashboard', role: 'admin' })
    setCanonicalDashboardActor('previous-actor')
    const oldOwner = captureDashboardCredentialOwner()
    const onChange = vi.fn()
    const unsubscribe = subscribeStoredTokenChanges(onChange)

    try {
      window.history.replaceState(null, '', '/dashboard/?token=new-url-token')
      const fetchMock = vi.fn(async () => jsonResponse({ account_mode: 'Single_user' }))

      await bootstrapAuthSession({ fetchImpl: fetchMock, probeShell: false })
      expect(getStoredTokenMeta()).toEqual({ source: 'url' })
      expect(currentCanonicalDashboardActor()).toBeNull()
      expect(dashboardCredentialOwnerIsCurrent(oldOwner)).toBe(false)
      expect(captureDashboardCredentialOwner().managed).toBe(false)

      setCanonicalDashboardActor('url-actor')
      setSingleUserToken('manual-token')
      expect(getStoredTokenMeta()).toEqual({ source: 'manual' })
      expect(currentCanonicalDashboardActor()).toBeNull()

      setCanonicalDashboardActor('manual-actor')
      setSingleUserToken(null)
      expect(getStoredTokenMeta()).toBeNull()
      expect(currentCanonicalDashboardActor()).toBeNull()
      expect(onChange.mock.calls).toEqual([
        [{ token: 'new-url-token', meta: { source: 'url' } }],
        [{ token: 'manual-token', meta: { source: 'manual' } }],
        [{ token: null, meta: null }],
      ])
    } finally {
      unsubscribe()
    }
  })

  it.each([401, 403])('keeps a newer login when an earlier shell probe returns %i', async status => {
    setSingleUserToken('old-token')
    let finishOldProbe!: (response: Response) => void
    const oldProbe = new Promise<Response>(resolve => { finishOldProbe = resolve })
    const oldFetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/health') return jsonResponse({ account_mode: 'Single_user' })
      return oldProbe
    })
    const oldBootstrap = bootstrapAuthSession({ fetchImpl: oldFetch })
    await vi.waitFor(() => expect(oldFetch).toHaveBeenCalledTimes(2))

    setSingleUserToken('new-token')
    const newFetch = vi.fn(async () => jsonResponse({ account_mode: 'Single_user' }))
    const signedIn = await bootstrapAuthSession({ fetchImpl: newFetch })
    const currentOwner = captureDashboardCredentialOwner()
    const epoch = currentSessionEpoch()
    setCanonicalDashboardActor('new-actor')

    finishOldProbe(jsonResponse({ error: 'denied' }, status))
    await expect(oldBootstrap).resolves.toEqual(signedIn)
    expect(getSingleUserToken()).toBe('new-token')
    expect(getStoredTokenMeta()).toEqual({ source: 'manual' })
    expect(captureDashboardCredentialOwner().tokenRevision).toBe(currentOwner.tokenRevision)
    expect(currentCanonicalDashboardActor()).toBe('new-actor')
    expect(currentSessionEpoch()).toBe(epoch)
  })

  it('keeps a manual login when an earlier dev-token probe succeeds', async () => {
    let finishDevProbe!: (response: Response) => void
    const devProbe = new Promise<Response>(resolve => { finishDevProbe = resolve })
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/health') return jsonResponse({ auth_methods: { dev_token: true } })
      return devProbe
    })
    const oldBootstrap = bootstrapAuthSession({ fetchImpl: fetchMock, probeShell: false })
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2))

    setSingleUserToken('manual-token')
    const newFetch = vi.fn(async () => jsonResponse({ account_mode: 'Single_user' }))
    const signedIn = await bootstrapAuthSession({ fetchImpl: newFetch, probeShell: false })

    finishDevProbe(jsonResponse({ token: 'late-dev-token' }))
    await expect(oldBootstrap).resolves.toEqual(signedIn)
    expect(getSingleUserToken()).toBe('manual-token')
    expect(getStoredTokenMeta()).toEqual({ source: 'manual' })
    expect(captureDashboardCredentialOwner().managed).toBe(false)
  })

  it('consumes ?token= from masc login URL, strips URL history, persists in sessionStorage across reload, and clears on 401 or multi_account', async () => {
    window.history.replaceState(null, '', '/dashboard/?agent=local-admin&token=url-bearer-123#/keepers')
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') {
        const hdrs = init?.headers as Record<string, string>
        if (hdrs.Authorization === 'Bearer url-bearer-123') return jsonResponse({ ok: true })
        return jsonResponse({ error: 'unauthorized' }, 401)
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('single_user_local')
    expect(getSingleUserToken()).toBe('url-bearer-123')
    expect(window.location.search).toBe('?agent=local-admin')
    expect(window.location.hash).toBe('#/keepers')
    expect(sessionStorage.getItem('masc_bearer_token')).toBe('url-bearer-123')
    expect(localStorage.getItem('masc_bearer_token')).toBeNull()

    // Simulate reload: in-memory secrets wiped on pagehide, sessionStorage hydrates cleanly
    wipeTransientSecrets()
    expect(getSingleUserToken()).toBeNull()
    const reloaded = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(reloaded.kind).toBe('single_user_local')
    expect(getSingleUserToken()).toBe('url-bearer-123')

    // Revoked token (401) clears stale sessionStorage bearer
    const revokedFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ error: 'revoked' }, 401)
      throw new Error(`unexpected url: ${url}`)
    })
    const revoked = await bootstrapAuthSession({ fetchImpl: revokedFetch as unknown as typeof fetch })
    expect(revoked.kind).toBe('single_user_auth_required')
    expect(getSingleUserToken()).toBeNull()
    expect(sessionStorage.getItem('masc_bearer_token')).toBeNull()

    // Multi-account mode strips stray ?token= and clears sessionStorage
    window.history.replaceState(null, '', '/dashboard/?token=stray-token#/pulse')
    sessionStorage.setItem('masc_bearer_token', 'old-single-token')
    const multiFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ error: 'signed_out' }, 401)
      throw new Error(`unexpected url: ${url}`)
    })
    const multi = await bootstrapAuthSession({ fetchImpl: multiFetch as unknown as typeof fetch })
    expect(multi.kind).toBe('multi_account_signed_out')
    expect(window.location.search).toBe('')
    expect(sessionStorage.getItem('masc_bearer_token')).toBeNull()
  })

  it('rejects non-ASCII Bearer tokens before fetch(), self-heals poisoned sessionStorage, and times out cleanly without poisoning authSession', async () => {
    expect(normalizeBearerToken('Bearer "abc-123_XYZ"')).toEqual({ ok: true, token: 'abc-123_XYZ' })
    expect(normalizeBearerToken('한글토큰')).toMatchObject({ ok: false })
    expect(normalizeBearerToken('tok with space')).toMatchObject({ ok: false })

    // Poisoned sessionStorage value is automatically purged without throwing in fetch()
    sessionStorage.setItem('masc_bearer_token', '잘못된한글토큰')
    const cleanFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/api/v1/dashboard/shell') {
        const hdrs = init?.headers as Record<string, string>
        expect(hdrs.Authorization).toBeUndefined()
        return jsonResponse({ error: 'missing_token' }, 401)
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const healed = await bootstrapAuthSession({ fetchImpl: cleanFetch as unknown as typeof fetch })
    expect(healed.kind).toBe('single_user_auth_required')
    expect(sessionStorage.getItem('masc_bearer_token')).toBeNull()

    // verifyAndApplySingleUserToken rejects non-ASCII before calling fetch() and keeps session intact
    const neverFetch = vi.fn()
    const badRes = await verifyAndApplySingleUserToken('한글복사본', {
      fetchImpl: neverFetch as unknown as typeof fetch,
    })
    expect(badRes.ok).toBe(false)
    expect(neverFetch).not.toHaveBeenCalled()
    expect(authSession.value.kind).toBe('single_user_auth_required')

    // Timeout returns clean error without overwriting authSession to unavailable or flipping to Bearer Active
    const hangingFetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) =>
      new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
      }),
    )
    const timedOut = await verifyAndApplySingleUserToken('valid-ascii-token-123', {
      fetchImpl: hangingFetch as unknown as typeof fetch,
      timeoutMs: 25,
    })
    expect(timedOut.ok).toBe(false)
    if (!timedOut.ok) expect(timedOut.error).toContain('시간 초과')
    expect(authSession.value.kind).toBe('single_user_auth_required')
    expect(getSingleUserToken()).toBeNull()
  })

  it('synchronizes shell bearer cache, authSession, and core/transport immediately when API clears or replaces the shared token', async () => {
    window.history.replaceState(null, '', '/dashboard/?token=initial-shell-token')
    const bootstrapFetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/health') return jsonResponse({ status: 'ok' })
      if (String(input) === '/api/v1/dashboard/shell') return jsonResponse({ ok: true })
      throw new Error(`unexpected url: ${String(input)}`)
    })
    const initialSession = await bootstrapAuthSession({ fetchImpl: bootstrapFetch as unknown as typeof fetch })
    expect(initialSession.kind).toBe('single_user_local')
    expect(getSingleUserToken()).toBe('initial-shell-token')

    const seenAuthHeaders: (string | undefined)[] = []
    const transportFetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      seenAuthHeaders.push(hdrs.Authorization)
      return jsonResponse({ ok: true })
    })

    await apiGet('/api/v1/test', { fetchImpl: transportFetch as unknown as typeof fetch })
    expect(seenAuthHeaders).toEqual(['Bearer initial-shell-token'])

    // API rejection path clears the shared store via clearStoredToken()
    const epochBeforeClear = currentSessionEpoch()
    clearStoredToken()
    expect(getSingleUserToken()).toBeNull()
    expect(currentSessionEpoch()).toBe(epochBeforeClear + 1)
    expect(authSession.value.kind).toBe('single_user_auth_required')

    await apiGet('/api/v1/test', { fetchImpl: transportFetch as unknown as typeof fetch })
    expect(seenAuthHeaders).toEqual(['Bearer initial-shell-token', undefined])

    // Subsequent bootstrapAuthSession must not reuse the retired bearer
    const postClearShellAuth: (string | undefined)[] = []
    const postClearBootstrapFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/health') return jsonResponse({ status: 'ok' })
      if (String(input) === '/api/v1/dashboard/shell') {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        postClearShellAuth.push(hdrs.Authorization)
        return jsonResponse({ error: 'unauthorized' }, 401)
      }
      throw new Error(`unexpected url: ${String(input)}`)
    })
    const postClear = await bootstrapAuthSession({ fetchImpl: postClearBootstrapFetch as unknown as typeof fetch })
    expect(postClear.kind).toBe('single_user_auth_required')
    expect(postClearShellAuth).toEqual([undefined])

    // API replacement path updates the shared store via setStoredToken()
    const epochBeforeReplace = currentSessionEpoch()
    setStoredToken('api-rotated-token', { source: 'dev', actor: 'dashboard', role: 'admin' })
    expect(getSingleUserToken()).toBe('api-rotated-token')
    expect(currentSessionEpoch()).toBe(epochBeforeReplace + 1)
    expect(authSession.value.kind).toBe('single_user_local')

    await apiGet('/api/v1/test', { fetchImpl: transportFetch as unknown as typeof fetch })
    expect(seenAuthHeaders).toEqual([
      'Bearer initial-shell-token',
      undefined,
      'Bearer api-rotated-token',
    ])
  })

  it('purges corrupted sessionStorage tokens in O(1) without mutual getStoredToken/clearStoredToken recursion', () => {
    sessionStorage.setItem('masc_bearer_token', '잘못된한글토큰')
    sessionStorage.setItem('masc_bearer_token_meta', JSON.stringify({ source: 'manual' }))
    const onChange = vi.fn()
    const unsub = subscribeStoredTokenChanges(onChange)
    const getItemSpy = vi.spyOn(sessionStorage, 'getItem')
    const removeItemSpy = vi.spyOn(sessionStorage, 'removeItem')

    try {
      expect(getStoredToken()).toBeNull()
      // Strict bounds prove real reads ran AND zero mutual recursion / stack exhaustion occurred
      expect(getItemSpy.mock.calls.length).toBeGreaterThanOrEqual(2)
      expect(getItemSpy.mock.calls.length).toBeLessThanOrEqual(4)
      expect(removeItemSpy).toHaveBeenCalledWith('masc_bearer_token')
      expect(removeItemSpy).toHaveBeenCalledWith('masc_bearer_token_meta')
      expect(onChange).toHaveBeenCalledTimes(1)
      expect(onChange).toHaveBeenCalledWith({ token: null, meta: null })
      expect(sessionStorage.getItem('masc_bearer_token')).toBeNull()
      expect(sessionStorage.getItem('masc_bearer_token_meta')).toBeNull()

      // Overwriting a corrupted value with setStoredToken also completes in O(1) without recursion
      sessionStorage.setItem('masc_bearer_token', '또다른비ASCII')
      getItemSpy.mockClear()
      setStoredToken('clean-ascii-token', { source: 'manual' })
      expect(getItemSpy.mock.calls.length).toBeGreaterThanOrEqual(2)
      expect(getItemSpy.mock.calls.length).toBeLessThanOrEqual(4)
      expect(getStoredToken()).toBe('clean-ascii-token')
      expect(onChange).toHaveBeenLastCalledWith({ token: 'clean-ascii-token', meta: { source: 'manual' } })
    } finally {
      unsub()
      getItemSpy.mockRestore()
      removeItemSpy.mockRestore()
    }
  })

  it('parses single-user shell.auth role/canTokenAdmin and rejects loopback HTTP 200 when require_token && !token_valid', async () => {
    // 1. Loopback HTTP 200 with enabled && require_token && !token_valid MUST fail closed
    const missingTokenFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          auth: {
            enabled: true,
            require_token: true,
            token_valid: false,
            effective_role: null,
            effective_admin: false,
          },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const unauth = await bootstrapAuthSession({ fetchImpl: missingTokenFetch as unknown as typeof fetch })
    expect(unauth.kind).toBe('single_user_auth_required')
    expect(canAccessAdmin(unauth)).toBe(false)

    // verifyAndApplySingleUserToken also rejects loopback HTTP 200 when token_valid is false
    const verifyRejected = await verifyAndApplySingleUserToken('bad-token', {
      fetchImpl: missingTokenFetch as unknown as typeof fetch,
    })
    expect(verifyRejected.ok).toBe(false)
    expect(authSession.value.kind).toBe('single_user_auth_required')

    // 2. Worker token -> single_user_local with role='worker', canTokenAdmin=false
    const workerFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          auth: {
            enabled: true,
            require_token: true,
            token_valid: true,
            effective_role: 'worker',
            effective_admin: false,
          },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const verifyWorker = await verifyAndApplySingleUserToken('worker-token', {
      fetchImpl: workerFetch as unknown as typeof fetch,
    })
    expect(verifyWorker.ok).toBe(true)
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      role: 'worker',
      canTokenAdmin: false,
      canTokenRead: true,
    })
    expect(canAccessAdmin(authSession.value)).toBe(false)
    expect(canUseSingleUserTokenAdmin(authSession.value)).toBe(false)
    expect(canUseSingleUserTokenRead(authSession.value)).toBe(true)
    expect(canAccessMemberWorkspace(authSession.value)).toBe(true)
    expect(isSingleUserMember(authSession.value)).toBe(true)

    // 3. Player token -> role='player', canAccessAdmin=false, canTokenRead=false, member denied
    const playerFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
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
      throw new Error(`unexpected url: ${url}`)
    })
    const playerRes = await verifyAndApplySingleUserToken('player-token', {
      fetchImpl: playerFetch as unknown as typeof fetch,
    })
    expect(playerRes.ok).toBe(true)
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      role: 'player',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(authSession.value)).toBe(false)
    expect(canUseSingleUserTokenRead(authSession.value)).toBe(false)
    expect(canAccessMemberWorkspace(authSession.value)).toBe(false)
    expect(isSingleUserMember(authSession.value)).toBe(false)

    // 4. Admin token -> role='admin', canTokenAdmin=true, canTokenRead=true
    const adminFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          auth: {
            enabled: true,
            require_token: true,
            token_valid: true,
            effective_role: 'admin',
            effective_admin: true,
          },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const adminRes = await verifyAndApplySingleUserToken('admin-token', {
      fetchImpl: adminFetch as unknown as typeof fetch,
    })
    expect(adminRes.ok).toBe(true)
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      role: 'admin',
      canTokenAdmin: true,
      canTokenRead: true,
    })
    expect(canAccessAdmin(authSession.value)).toBe(true)
    expect(canUseSingleUserTokenAdmin(authSession.value)).toBe(true)
    expect(canUseSingleUserTokenRead(authSession.value)).toBe(true)

    // 5. Auth disabled -> role='admin', canTokenAdmin=false, canTokenRead=false
    const disabledFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') {
        return jsonResponse({
          auth: { enabled: false, require_token: false, token_valid: false, effective_role: null, effective_admin: true },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    resetAuthStateForTests()
    const disabled = await bootstrapAuthSession({ fetchImpl: disabledFetch as unknown as typeof fetch })
    expect(disabled).toMatchObject({
      kind: 'single_user_local',
      role: 'admin',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(disabled)).toBe(true)
    expect(canUseSingleUserTokenAdmin(disabled)).toBe(false)
    expect(canUseSingleUserTokenRead(disabled)).toBe(false)
    expect(canAccessMemberWorkspace(disabled)).toBe(true)
  })

  it('fails closed on unverified setSingleUserToken and external manual token changes while keeping dev admin metadata', () => {
    authSession.value = {
      kind: 'single_user_auth_required',
      mode: 'single_user',
      authMethods: { google: false, github: false, dev_token: false },
      reason: 'Authorization required',
    }

    // Manual unverified token must NOT elevate to Admin before shell verification
    setSingleUserToken('unverified-manual-tok')
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      tokenPresent: true,
      role: 'worker',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(authSession.value)).toBe(false)
    expect(canUseSingleUserTokenAdmin(authSession.value)).toBe(false)
    expect(canUseSingleUserTokenRead(authSession.value)).toBe(false)

    // External dev token with explicit admin metadata carries admin capabilities
    setStoredToken('verified-dev-tok', { source: 'dev', actor: 'dashboard', role: 'admin' })
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      canTokenRead: true,
    })
    expect(canAccessAdmin(authSession.value)).toBe(true)

    // Rotating to an unverified manual token demotes back to fail-closed worker until verified
    setStoredToken('rotated-unknown-tok', { source: 'manual' })
    expect(authSession.value).toMatchObject({
      kind: 'single_user_local',
      tokenPresent: true,
      role: 'worker',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(authSession.value)).toBe(false)
  })

  it('bumps sessionEpoch on in-place multi-account role demotion via visibilitychange and CSRF refresh', async () => {
    let serverRole: 'admin' | 'worker' = 'admin'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'acct-demote', expires_at_ms: 1, csrf_token: 'csrf-d1', reads_shared_source: false })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-demote' }, role: serverRole })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(authSession.value).toMatchObject({ kind: 'multi_account_signed_in', role: 'admin' })

    const dispose = installAuthLifecycleGuards(fetchMock as unknown as typeof fetch)
    try {
      serverRole = 'worker'
      const epochBefore = currentSessionEpoch()
      Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'visible' })
      document.dispatchEvent(new Event('visibilitychange'))
      await vi.waitFor(() => {
        expect(authSession.value).toMatchObject({ kind: 'multi_account_signed_in', role: 'worker' })
      })
      expect(currentSessionEpoch()).toBe(epochBefore + 1)

      // Role promotion/change via refreshMultiAccountCsrf also bumps sessionEpoch
      serverRole = 'admin'
      const epochBeforeCsrf = currentSessionEpoch()
      await refreshMultiAccountCsrf(fetchMock as unknown as typeof fetch)
      expect(authSession.value).toMatchObject({ kind: 'multi_account_signed_in', role: 'admin' })
      expect(currentSessionEpoch()).toBe(epochBeforeCsrf + 1)
    } finally {
      dispose()
      wipeTransientSecrets()
    }
  })

  it('fails closed on missing shell.auth, null/malformed shell body, HTML 200 captive portal, and probeShell:false', async () => {
    // 1. Omitted auth ({ auth: undefined } / {}) -> lowest capability worker, never admin
    const omittedAuthFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse({ auth: undefined })
      throw new Error(`unexpected url: ${url}`)
    })
    const omittedSession = await bootstrapAuthSession({ fetchImpl: omittedAuthFetch as unknown as typeof fetch })
    expect(omittedSession).toMatchObject({
      kind: 'single_user_local',
      role: 'worker',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(omittedSession)).toBe(false)
    expect(canAccessTokenAdmin(omittedSession)).toBe(false)
    expect(canUseSingleUserTokenAdmin(omittedSession)).toBe(false)
    expect(canUseSingleUserTokenRead(omittedSession)).toBe(false)

    const verifyOmitted = await verifyAndApplySingleUserToken('tok-omitted-auth', {
      fetchImpl: omittedAuthFetch as unknown as typeof fetch,
    })
    expect(verifyOmitted.ok).toBe(true)
    if (verifyOmitted.ok) {
      expect(verifyOmitted.session).toMatchObject({
        role: 'worker',
        canTokenAdmin: false,
        canTokenRead: false,
      })
      expect(canAccessAdmin(verifyOmitted.session)).toBe(false)
      expect(canAccessTokenAdmin(verifyOmitted.session)).toBe(false)
    }

    // 2. Malformed non-object auth ({ auth: null }, { auth: 'admin' }) -> unavailable / rejected
    for (const badAuthPayload of [{ auth: null }, { auth: 'admin' }, { auth: [] }]) {
      resetAuthStateForTests()
      const badAuthFetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
        if (url === '/api/v1/dashboard/shell') return jsonResponse(badAuthPayload)
        throw new Error(`unexpected url: ${url}`)
      })
      const session = await bootstrapAuthSession({ fetchImpl: badAuthFetch as unknown as typeof fetch })
      expect(session.kind).toBe('unavailable')
      expect(isAuthenticated.value).toBe(false)
      expect(canAccessAdmin(session)).toBe(false)

      const verifyRes = await verifyAndApplySingleUserToken('tok-bad-auth', {
        fetchImpl: badAuthFetch as unknown as typeof fetch,
      })
      expect(verifyRes.ok).toBe(false)
      expect(getSingleUserToken()).toBeNull()
    }

    // 3. JSON null body -> unavailable / rejected
    resetAuthStateForTests()
    const nullBodyFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') return jsonResponse(null)
      throw new Error(`unexpected url: ${url}`)
    })
    const nullSession = await bootstrapAuthSession({ fetchImpl: nullBodyFetch as unknown as typeof fetch })
    expect(nullSession).toEqual({
      kind: 'unavailable',
      reason: 'GET /api/v1/dashboard/shell returned malformed payload',
    })
    expect(isAuthenticated.value).toBe(false)
    expect(canAccessAdmin(nullSession)).toBe(false)
    const verifyNull = await verifyAndApplySingleUserToken('tok-null-body', {
      fetchImpl: nullBodyFetch as unknown as typeof fetch,
    })
    expect(verifyNull.ok).toBe(false)
    expect(getSingleUserToken()).toBeNull()

    // 4. HTML 200 captive portal / proxy page -> unavailable / rejected (never elevates to admin)
    resetAuthStateForTests()
    const html200Fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Single_user' })
      if (url === '/api/v1/dashboard/shell') {
        return new Response('<!doctype html><html><body>Captive Portal</body></html>', {
          status: 200,
          headers: { 'Content-Type': 'text/html' },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const htmlSession = await bootstrapAuthSession({ fetchImpl: html200Fetch as unknown as typeof fetch })
    expect(htmlSession).toEqual({
      kind: 'unavailable',
      reason: 'GET /api/v1/dashboard/shell returned malformed payload',
    })
    expect(isAuthenticated.value).toBe(false)
    expect(canAccessAdmin(htmlSession)).toBe(false)
    expect(canAccessTokenAdmin(htmlSession)).toBe(false)
    const verifyHtml = await verifyAndApplySingleUserToken('tok-html-200', {
      fetchImpl: html200Fetch as unknown as typeof fetch,
    })
    expect(verifyHtml.ok).toBe(false)
    expect(getSingleUserToken()).toBeNull()

    // 5. bootstrapAuthSession({ probeShell: false }) defaults to lowest capability worker/false/false
    resetAuthStateForTests()
    const noProbeFetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/health') return jsonResponse({ account_mode: 'Single_user' })
      throw new Error(`unexpected url: ${String(input)}`)
    })
    const noProbeSession = await bootstrapAuthSession({
      fetchImpl: noProbeFetch as unknown as typeof fetch,
      probeShell: false,
    })
    expect(noProbeSession).toMatchObject({
      kind: 'single_user_local',
      role: 'worker',
      canTokenAdmin: false,
      canTokenRead: false,
    })
    expect(canAccessAdmin(noProbeSession)).toBe(false)
    expect(canAccessTokenAdmin(noProbeSession)).toBe(false)
    expect(canUseSingleUserTokenRead(noProbeSession)).toBe(false)
  })
})
