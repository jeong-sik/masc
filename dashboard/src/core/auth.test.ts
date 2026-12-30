// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  activeWorkspaceId,
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  canWriteWorkspaceContent,
  consumeBootstrapObserverCursor,
  currentSessionEpoch,
  getActiveCsrfToken,
  installAuthLifecycleGuards,
  isAuthenticated,
  isEpochCurrent,
  localOperatorLogin,
  reconcileSessionWhoami,
  refreshSessionCsrf,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  resolveWorkspaceUrl,
  sameOriginBasePath,
  signOutDeniedSession,
  recheckSession,
  selectWorkspace,
  sessionEpoch,
  wipeTransientSecrets,
  workspaceTargets,
} from './auth'
import { makeSignedInSession } from '../test-support/auth-session'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

/** Headers and bytes arrive, but this stream stays open even after the request is cancelled. */
function unfinishedJson(payload: unknown) {
  let finish!: () => void
  const response = new Response(new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new TextEncoder().encode(JSON.stringify(payload)))
      finish = () => controller.close()
    },
  }))
  return { response, finish }
}

describe('core/auth', () => {
  beforeEach(() => {
    resetAuthStateForTests()
  })

  afterEach(() => {
    resetAuthStateForTests()
    vi.restoreAllMocks()
  })

  it('reads GET /health + GET /auth/session + GET /api/v1/auth/whoami for Admin, Worker, Player, and signed-out states without reading ?token=', async () => {
    window.history.replaceState(null, '', '/dashboard/?token=ignored-legacy-param#/pulse')
    const calls: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calls.push(url)
      if (url === '/health') {
        return jsonResponse({
          status: 'ok',
          account_mode: 'Multi_account',
          auth_methods: { google: true, github: true, local_operator: true },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'usr-alice',
          expires_at_ms: 1_800_000_000_000,
          csrf_token: 'csrf-val-1',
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
    expect(session).toMatchObject({
      kind: 'signed_in',
      accountId: 'usr-alice',
      role: 'admin',
      csrfToken: 'csrf-val-1',
      authMethods: { google: true, github: true, local_operator: true },
    })
    expect(isAuthenticated.value).toBe(true)
    expect(canAccessAdmin(session)).toBe(true)
    expect(canAccessMemberWorkspace(session)).toBe(true)
    expect(getActiveCsrfToken()).toBe('csrf-val-1')
    expect(calls).toEqual(['/health', '/auth/session', '/api/v1/auth/whoami'])
    expect(calls).not.toContain('/api/v1/dashboard/shell')

    // Absent account_mode on /health is accepted; Worker role has member access but not admin
    resetAuthStateForTests()
    const workerFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ status: 'ok' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'usr-bob', expires_at_ms: 1, csrf_token: 'csrf-b', reads_shared_source: false })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-bob' }, role: 'worker' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const workerSession = await bootstrapAuthSession({ fetchImpl: workerFetch as unknown as typeof fetch })
    expect(workerSession).toMatchObject({ kind: 'signed_in', accountId: 'usr-bob', role: 'worker' })
    expect(canAccessAdmin(workerSession)).toBe(false)
    expect(canAccessMemberWorkspace(workerSession)).toBe(true)

    // D2: Player role is authenticated (CanPlayMachine only) and denied BOTH admin and member workspace
    resetAuthStateForTests()
    const playerFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'usr-player', expires_at_ms: 1, csrf_token: 'csrf-p' })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-player' }, role: 'player' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const playerSession = await bootstrapAuthSession({ fetchImpl: playerFetch as unknown as typeof fetch })
    expect(playerSession).toMatchObject({ kind: 'signed_in', accountId: 'usr-player', role: 'player' })
    expect(isAuthenticated.value).toBe(true)
    expect(canAccessAdmin(playerSession)).toBe(false)
    expect(canAccessMemberWorkspace(playerSession)).toBe(false)

    // Signed-out transition (401 on GET /auth/session)
    resetAuthStateForTests()
    const signedOutFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'multi_account',
          auth_methods: { google: true, github: false, local_operator: true },
        })
      }
      if (url === '/auth/session') return jsonResponse({ error: 'credential_required' }, 401)
      throw new Error(`unexpected url: ${url}`)
    })
    const out = await bootstrapAuthSession({ fetchImpl: signedOutFetch as unknown as typeof fetch })
    expect(out).toEqual({
      kind: 'signed_out',
      authMethods: { google: true, github: false, local_operator: true },
    })
    expect(isAuthenticated.value).toBe(false)
    expect(canAccessAdmin(out)).toBe(false)
    expect(canAccessMemberWorkspace(out)).toBe(false)
  })

  it('authenticates a shared-source browser session while keeping shared content read-only', async () => {
    const answering = (session: Record<string, unknown>, role = 'admin'): typeof fetch => async (input) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse(session)
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-1' }, role })
      }
      throw new Error(`unexpected url: ${url}`)
    }
    const base = { user_id: 'usr-1', csrf_token: 'c1' }

    const absent = await bootstrapAuthSession({ fetchImpl: answering(base) })
    expect(absent).toMatchObject({ kind: 'signed_in', accountId: 'usr-1', role: 'admin' })
    expect(canManageWorkspaceContent(absent)).toBe(true)

    const beforeShared = currentSessionEpoch()
    const sharedPayload = { ...base, reads_shared_source: true }
    await refreshSessionCsrf(answering(sharedPayload))
    const sharedAdmin = authSession.peek()
    expect(sharedAdmin).toMatchObject({ kind: 'signed_in', accountId: 'usr-1', role: 'admin', contentAccess: 'shared_read_only' })
    expect(canAccessAdmin(sharedAdmin)).toBe(true)
    expect(canAccessMemberWorkspace(sharedAdmin)).toBe(true)
    expect(canWriteWorkspaceContent(sharedAdmin)).toBe(false)
    expect(canManageWorkspaceContent(sharedAdmin)).toBe(false)
    expect(currentSessionEpoch()).toBe(beforeShared + 1)

    const sharedWorker = await bootstrapAuthSession({ fetchImpl: answering(sharedPayload, 'worker') })
    expect(sharedWorker).toMatchObject({ kind: 'signed_in', role: 'worker' })
    expect(canAccessMemberWorkspace(sharedWorker)).toBe(true)
    expect(canWriteWorkspaceContent(sharedWorker)).toBe(false)

    const beforeLocal = currentSessionEpoch()
    const explicitFalse = await bootstrapAuthSession({ fetchImpl: answering({ ...base, reads_shared_source: false }, 'worker') })
    expect(explicitFalse).toMatchObject({ kind: 'signed_in', accountId: 'usr-1', role: 'worker' })
    expect(canWriteWorkspaceContent(explicitFalse)).toBe(true)
    expect(canManageWorkspaceContent(explicitFalse)).toBe(false)
    expect(currentSessionEpoch()).toBe(beforeLocal + 1)

    for (const invalid of [
      { ...base, reads_shared_source: 'false' },
      { ...base, reads_shared_source: 1 },
      { ...base, reads_shared_source: null },
    ]) {
      resetAuthStateForTests()
      const refused = await bootstrapAuthSession({ fetchImpl: answering(invalid) })
      expect(refused.kind).toBe('unavailable')
      expect(isAuthenticated.value).toBe(false)
      expect(getActiveCsrfToken()).toBeNull()
    }
  })

  it.each(['Single_user', 'single_user', 'future_mode_v9'])(
    'fails closed to unavailable on unsupported account_mode (%s)',
    async (mode) => {
      const fetchMock = vi.fn(async () => jsonResponse({ account_mode: mode }))
      const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
      expect(session.kind).toBe('unavailable')
      expect(isAuthenticated.value).toBe(false)
    },
  )

  it.each(['/health', '/auth/session', '/api/v1/auth/whoami'])(
    'reports a malformed %s response without surfacing the JSON parser exception',
    async (malformedPath) => {
      const fetchMock: typeof fetch = async (input) => {
        const url = String(input)
        if (url === malformedPath) return new Response('{ invalid json')
        if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
        if (url === '/auth/session') return jsonResponse({ user_id: 'acct-1', csrf_token: 'csrf-1' })
        throw new Error(`unexpected url: ${url}`)
      }
      const session = await bootstrapAuthSession({ fetchImpl: fetchMock })
      expect(session).toEqual({ kind: 'unavailable', reason: `GET ${malformedPath} returned malformed payload` })
      expect(getActiveCsrfToken()).toBeNull()
    },
  )

  it('rejects non-human principals, unknown roles, and detects mid-bootstrap session/whoami user_id mismatch', async () => {
    const servicePrincipalFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-1', csrf_token: 'c1' })
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'service_credential', id: 'svc-1' }, role: 'worker' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const rejected = await bootstrapAuthSession({ fetchImpl: servicePrincipalFetch as unknown as typeof fetch })
    expect(rejected.kind).toBe('unavailable')

    for (const badRole of ['viewer', 'owner', '', null]) {
      resetAuthStateForTests()
      const unknownRoleFetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
        if (url === '/auth/session') return jsonResponse({ user_id: 'usr-1', csrf_token: 'c1' })
        if (url === '/api/v1/auth/whoami') {
          return jsonResponse({ principal: { kind: 'human', id: 'usr-1' }, role: badRole })
        }
        throw new Error(`unexpected url: ${url}`)
      })
      const badRoleSession = await bootstrapAuthSession({ fetchImpl: unknownRoleFetch as unknown as typeof fetch })
      expect(badRoleSession.kind).toBe('unavailable')
      expect(canAccessMemberWorkspace(badRoleSession)).toBe(false)
    }

    resetAuthStateForTests()
    const epochBefore = currentSessionEpoch()
    const mismatchFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-1', csrf_token: 'c1' })
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-2' }, role: 'admin' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const drifted = await bootstrapAuthSession({ fetchImpl: mismatchFetch as unknown as typeof fetch })
    expect(drifted.kind).toBe('account_changed')
    expect(currentSessionEpoch()).toBe(epochBefore + 1)
  })

  it('does not return a different workspace login as confirmation of a local key exchange', async () => {
    const identity = unfinishedJson({ principal: { kind: 'human', id: 'first' }, role: 'admin' })
    const login = localOperatorLogin('fixture-key', { fetchImpl: async input => {
      switch (String(input)) {
        case '/api/v1/auth/local-login': return jsonResponse({ ok: true })
        case '/health': return jsonResponse({ account_mode: 'Multi_account' })
        case '/auth/session': return jsonResponse({ user_id: 'first', csrf_token: 'first-key' })
        case '/api/v1/auth/whoami': return identity.response
        default: throw new Error('unexpected request')
      }
    } })
    await vi.waitFor(() => expect(identity.response.bodyUsed).toBe(true))
    selectWorkspace('elsewhere')
    const next = makeSignedInSession({ accountId: 'second', workspaceId: 'elsewhere' })
    authSession.value = next
    identity.finish()
    expect((await login).ok).toBe(false)
    expect(authSession.peek()).toBe(next)
  })

  it('localOperatorLogin validates non-empty key, posts {"key"} same-origin, handles errors/timeouts, and transitions to signed_in', async () => {
    authSession.value = {
      kind: 'signed_out',
      authMethods: { google: false, github: false, local_operator: true },
    }
    const neverFetch = vi.fn()
    const blank = await localOperatorLogin('   ', { fetchImpl: neverFetch as unknown as typeof fetch })
    expect(blank.ok).toBe(false)
    expect(neverFetch).not.toHaveBeenCalled()

    // HTTP 401 returns error detail without modifying signed_out session
    const rejectFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(String(input)).toBe('/api/v1/auth/local-login')
      expect(init?.method).toBe('POST')
      expect(init?.credentials).toBe('same-origin')
      expect(init?.body).toBe(JSON.stringify({ key: 'wrong-key' }))
      return jsonResponse({ error: 'invalid_local_operator_key' }, 401)
    })
    const rejected = await localOperatorLogin('  wrong-key  ', { fetchImpl: rejectFetch as unknown as typeof fetch })
    expect(rejected).toEqual({ ok: false, error: 'invalid_local_operator_key' })
    expect(authSession.value.kind).toBe('signed_out')

    // Timeout aborts cleanly without clobbering authSession
    const hangingFetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) =>
      new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
      }),
    )
    const timedOut = await localOperatorLogin('candidate-key', {
      fetchImpl: hangingFetch as unknown as typeof fetch,
      timeoutMs: 25,
    })
    expect(timedOut.ok).toBe(false)
    if (!timedOut.ok) expect(timedOut.error).toContain('시간 초과')
    expect(authSession.value.kind).toBe('signed_out')

    // Successful login exchanges key for cookie and bootstraps signed_in Admin + bumps epoch
    const epochBefore = currentSessionEpoch()
    const okFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/local-login') {
        expect(init?.method).toBe('POST')
        expect(init?.body).toBe(JSON.stringify({ key: 'valid-local-key' }))
        return jsonResponse({ ok: true })
      }
      if (url === '/health') {
        return jsonResponse({
          account_mode: 'Multi_account',
          auth_methods: { google: false, github: false, local_operator: true },
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'local-operator', csrf_token: 'csrf-op-1', expires_at_ms: 1_800_000_000_000 })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'local-operator' }, role: 'admin' })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const success = await localOperatorLogin('valid-local-key', { fetchImpl: okFetch as unknown as typeof fetch })
    expect(success.ok).toBe(true)
    if (success.ok) {
      expect(success.session).toMatchObject({
        kind: 'signed_in',
        accountId: 'local-operator',
        role: 'admin',
        csrfToken: 'csrf-op-1',
      })
    }
    expect(currentSessionEpoch()).toBe(epochBefore + 1)
    expect(getActiveCsrfToken()).toBe('csrf-op-1')
  })

  it('Core Stack #56531 (#56530) cutover contract: auto-bootstrapped installation reaches signed_out Login screen cleanly (NOT unavailable)', async () => {
    const calls: Array<{ readonly url: string; readonly method: string; readonly credentials?: RequestCredentials }> = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push({ url, method: init?.method ?? 'GET', credentials: init?.credentials })
      if (url === '/health') {
        return jsonResponse({
          status: 'ok',
          server: 'masc',
          account_mode: 'Multi_account',
          live: true,
          ready: true,
          phase: 'ready',
          auth_methods: { google: false, github: false, local_operator: true },
          workspace_id: 'ws-initial',
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({ error: 'credential_required' }, 401)
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session).toEqual({
      kind: 'signed_out',
      authMethods: { google: false, github: false, local_operator: true },
    })
    expect(authSession.value).toEqual(session)
    expect(isAuthenticated.value).toBe(false)
    expect(canAccessAdmin(session)).toBe(false)
    expect(canAccessMemberWorkspace(session)).toBe(false)
    expect(getActiveCsrfToken()).toBeNull()
    expect(calls).toEqual([
      { url: '/health', method: 'GET', credentials: 'same-origin' },
      { url: '/auth/session', method: 'GET', credentials: 'same-origin' },
    ])
  })

  it('Core Stack #56531 (#56530) cutover contract: loopback first-operator localOperatorLogin exchanges key for cookie session and resolves signed_in admin with zero persisted bearer token', async () => {
    authSession.value = {
      kind: 'signed_out',
      authMethods: { google: false, github: false, local_operator: true },
    }
    const calls: string[] = []
    const expiresAtMs = 1_800_000_000_000
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push(`${init?.method ?? 'GET'} ${url}`)
      if (url === '/api/v1/auth/local-login') {
        expect(init?.method).toBe('POST')
        expect(init?.credentials).toBe('same-origin')
        expect(init?.body).toBe(JSON.stringify({ key: 'local-op-key-1' }))
        return jsonResponse({
          user_id: 'u-op-1',
          expires_at_ms: expiresAtMs,
          csrf_token: 'csrf-1',
        })
      }
      if (url === '/health') {
        return jsonResponse({
          status: 'ok',
          server: 'masc',
          account_mode: 'Multi_account',
          live: true,
          ready: true,
          phase: 'ready',
          auth_methods: { google: false, github: false, local_operator: true },
          workspace_id: 'ws-initial',
        })
      }
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'u-op-1',
          expires_at_ms: expiresAtMs,
          csrf_token: 'csrf-1',
          reads_shared_source: false,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'u-op-1' },
          role: 'admin',
          binding: 'session',
          workspace_id: 'ws-initial',
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const result = await localOperatorLogin('local-op-key-1', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(result.ok).toBe(true)
    if (result.ok) {
      expect(result.session).toMatchObject({
        kind: 'signed_in',
        accountId: 'u-op-1',
        role: 'admin',
        csrfToken: 'csrf-1',
        workspaceId: 'ws-initial',
        authMethods: { google: false, github: false, local_operator: true },
      })
      expect(canAccessAdmin(result.session)).toBe(true)
      expect(canAccessMemberWorkspace(result.session)).toBe(true)
    }
    expect(activeWorkspaceId.value).toBe('ws-initial')
    expect(getActiveCsrfToken()).toBe('csrf-1')
    expect(sessionStorage.getItem('masc_bearer_token')).toBeNull()
    expect(localStorage.getItem('masc_bearer_token')).toBeNull()
    expect(calls).toEqual([
      'POST /api/v1/auth/local-login',
      'GET /health',
      'GET /auth/session',
      'GET /api/v1/auth/whoami',
    ])
  })

  it('increments monotonic sessionEpoch on workspace switch and enforces same-origin baseUrl', () => {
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
    const epoch3 = bumpSessionEpoch()
    expect(epoch3).toBe(epoch2 + 1)
  })

  it.each([
    ['/ws/one/', '/ws/one'],
    ['/ws/a//b/', '/ws/a//b'],
    ['/', ''],
    ['/.//', ''],
    ['ws/one', '/ws/one'],
    [`${window.location.origin}/ws/two`, '/ws/two'],
    [window.location.origin, ''],
  ])('keeps the path prefix of a baseUrl on this origin: %j', (baseUrl, prefix) => {
    expect(sameOriginBasePath(baseUrl)).toBe(prefix)
    registerWorkspaceTargets([{ id: 'ws-x', label: 'Workspace X', baseUrl }])
    expect(resolveWorkspaceUrl('/api/v1/dashboard/shell')).toBe(`${prefix}/api/v1/dashboard/shell`)
  })

  it.each([
    'https://evil.example.invalid/ws',
    '//evil.example/ws',
    '/\\evil.example/ws',
    '/\t/evil.example/ws',
    '/\n/evil.example/ws',
    '/\\/evil.example/ws',
    '/.//evil.example/ws',
    '/ws/..//evil.example',
    `${window.location.origin}//evil.example/ws`,
    'javascript:void(0)',
    'http://',
  ])('refuses a baseUrl that leads to another origin, however it starts: %j', (baseUrl) => {
    expect(sameOriginBasePath(baseUrl)).toBeNull()
    registerWorkspaceTargets([{ id: 'ws-x', label: 'Workspace X', baseUrl }])
    expect(resolveWorkspaceUrl('/api/v1/dashboard/shell')).toBe('/api/v1/dashboard/shell')
  })

  it('puts the request path in front of nothing when the baseUrl is refused, even if the path has no leading slash', () => {
    registerWorkspaceTargets([{ id: 'ws-x', label: 'Workspace X', baseUrl: '//evil.example/ws' }])
    expect(resolveWorkspaceUrl('api/v1/dashboard/shell')).toBe('/api/v1/dashboard/shell')
  })

  it('judges a baseUrl against a stand-in origin when there is no page', () => {
    vi.stubGlobal('window', undefined)
    try {
      expect(sameOriginBasePath('/ws/one/')).toBe('/ws/one')
      expect(sameOriginBasePath('https://evil.example/ws')).toBeNull()
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('detects cross-tab account switch via storage event and wipes transient CSRF secrets on pagehide', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'acct-1', expires_at_ms: 1, csrf_token: 'csrf-initial' })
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

      expect(authSession.value).toMatchObject({
        kind: 'account_changed',
        previousAccountId: 'acct-1',
        nextAccountId: 'acct-2',
      })
      expect(currentSessionEpoch()).toBe(epochBefore + 1)
      expect(getActiveCsrfToken()).toBeNull()

      window.dispatchEvent(new Event('pagehide'))
      expect(getActiveCsrfToken()).toBeNull()
    } finally {
      dispose()
      wipeTransientSecrets()
    }
  })

  it('is signed out once another tab has signed out', () => {
    authSession.value = makeSignedInSession()
    const dispose = installAuthLifecycleGuards()
    try {
      window.dispatchEvent(new StorageEvent('storage', { key: 'masc.core.account_marker', newValue: null }))
      expect(authSession.value.kind).toBe('signed_out')
    } finally {
      dispose()
    }
  })

  it('receives cross-tab changes for its mount and sends an explicit denied logout only there', async () => {
    const first = makeSignedInSession()
    registerWorkspaceTargets([{ id: 'quay', label: 'Dock', baseUrl: '/dock/' }])
    const requested: [string, string | null][] = []
    const serve: typeof fetch = async (input, init) => {
      const path = String(input)
      requested.push([path, new Headers(init?.headers).get('x-masc-csrf-token')])
      switch (path) {
        case '/dock/health': return jsonResponse({ account_mode: 'Multi_account' })
        case '/dock/auth/session': return jsonResponse({ user_id: first.accountId, csrf_token: 'quay-key' })
        case '/dock/api/v1/auth/whoami': return new Response(null, { status: 403 })
        case '/dock/auth/logout': return new Response(null, { status: 204 })
        default: throw new Error('wrong mount')
      }
    }
    const dispose = installAuthLifecycleGuards(serve)
    try {
      const blocked = await bootstrapAuthSession({ fetchImpl: serve })
      expect(blocked.kind).toBe('access_denied')
      const marker = Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i))
        .find(key => key !== null && key !== 'masc.core.account_marker' && localStorage.getItem(key) === first.accountId)
      if (marker == null) throw new Error('The signed-in mount did not record its account')
      window.dispatchEvent(new StorageEvent('storage', { key: 'masc.core.account_marker', newValue: null }))
      expect(authSession.peek()).toBe(blocked)
      expect(await signOutDeniedSession(serve)).toBe(true)
      expect(requested.slice(-2)).toEqual([['/dock/auth/session', null], ['/dock/auth/logout', 'quay-key']])
      expect(getActiveCsrfToken()).toBeNull()
      await bootstrapAuthSession({ fetchImpl: serve })
      window.dispatchEvent(new StorageEvent('storage', { key: marker, newValue: null }))
      expect(authSession.peek().kind).toBe('signed_out')
    } finally {
      dispose()
    }
  })

  it('bumps sessionEpoch and exits signed-in state on visibilitychange when session expires or workspace_id drifts', async () => {
    let sessionAlive = true
    const serverWorkspace = 'ws-initial'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        if (!sessionAlive) return jsonResponse({ error: 'expired' }, 401)
        return jsonResponse({ user_id: 'acct-vis', expires_at_ms: 1, csrf_token: 'csrf-vis' })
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

      expect(authSession.value.kind).toBe('signed_out')
      expect(currentSessionEpoch()).toBe(epochBeforeVis + 1)
      expect(getActiveCsrfToken()).toBeNull()
    } finally {
      dispose()
      wipeTransientSecrets()
    }
  })

  it('refreshes CSRF token via GET /auth/session + whoami, bumps epoch on role change, and detects account drift', async () => {
    let csrfCounter = 1
    let accountId = 'acct-1'
    let serverRole: 'admin' | 'worker' = 'admin'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: accountId,
          expires_at_ms: 1_800_000_000_000,
          csrf_token: `csrf-rev-${csrfCounter++}`,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: accountId }, role: serverRole })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(getActiveCsrfToken()).toBe('csrf-rev-1')

    const refreshed = await refreshSessionCsrf(fetchMock as unknown as typeof fetch)
    expect(refreshed).toBe('csrf-rev-2')
    expect(getActiveCsrfToken()).toBe('csrf-rev-2')

    // Role demotion via visibilitychange and promotion via refreshSessionCsrf both bump epoch
    const dispose = installAuthLifecycleGuards(fetchMock as unknown as typeof fetch)
    try {
      serverRole = 'worker'
      const epochBeforeDemote = currentSessionEpoch()
      Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'visible' })
      document.dispatchEvent(new Event('visibilitychange'))
      await vi.waitFor(() => {
        expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
      })
      expect(currentSessionEpoch()).toBe(epochBeforeDemote + 1)

      serverRole = 'admin'
      const epochBeforePromote = currentSessionEpoch()
      await refreshSessionCsrf(fetchMock as unknown as typeof fetch)
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })
      expect(currentSessionEpoch()).toBe(epochBeforePromote + 1)
    } finally {
      dispose()
    }

    accountId = 'acct-other'
    const epochBeforeDrift = currentSessionEpoch()
    const afterDrift = await refreshSessionCsrf(fetchMock as unknown as typeof fetch)
    expect(afterDrift).toBeNull()
    expect(authSession.value.kind).toBe('account_changed')
    expect(currentSessionEpoch()).toBe(epochBeforeDrift + 1)
  })

  it.each(['/auth/session', '/api/v1/auth/whoami'])('can refresh CSRF again after the %s body stalled', async (path) => {
    const session = makeSignedInSession()
    authSession.value = session
    const stalled = unfinishedJson(null)
    const answer: typeof fetch = async (input) => {
      if (String(input) === '/auth/session') return jsonResponse({ user_id: session.accountId, csrf_token: 'fresh' })
      if (String(input) === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: session.accountId }, role: session.role })
      }
      throw new Error(`Unexpected request to ${input}`)
    }
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      const completed = vi.fn()
      void refreshSessionCsrf((input) =>
        String(input) === path ? Promise.resolve(stalled.response) : answer(input),
      ).then(completed)
      await vi.advanceTimersByTimeAsync(0)
      expect(stalled.response.bodyUsed).toBe(true)
      await vi.runOnlyPendingTimersAsync()
      expect(completed).toHaveBeenCalledWith(null)
      expect(authSession.peek()).toEqual(session)
      expect(await refreshSessionCsrf(answer)).toBe('fresh')
      expect(getActiveCsrfToken()).toBe('fresh')
    } finally {
      stalled.finish()
      vi.useRealTimers()
    }
  })

  it('commits workspace, role and token together and never returns a changed session token to the old caller', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    const before = currentSessionEpoch()
    const seen: unknown[] = []
    const dispose = sessionEpoch.subscribe(epoch => {
      if (epoch !== before) seen.push([activeWorkspaceId.peek(), authSession.peek(), getActiveCsrfToken()])
    })
    try {
      const token = await refreshSessionCsrf(async input => String(input) === '/auth/session'
        ? jsonResponse({ user_id: session.accountId, csrf_token: 'new-space' })
        : jsonResponse({ principal: { kind: 'human', id: session.accountId }, role: 'worker', workspace_id: 'new' }))
      expect(token).toBeNull()
      expect(seen).toEqual([['new', expect.objectContaining({ role: 'worker', workspaceId: 'new' }), 'new-space']])
      wipeTransientSecrets()
      expect(getActiveCsrfToken()).toBeNull()
    } finally {
      dispose()
    }
  })

  it('ignores a late credential refresh across a workspace switch even when the new login succeeds', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    registerWorkspaceTargets([{ id: 'default', label: 'Home' }, { id: 'dock', label: 'Dock', baseUrl: '/quay/' }])
    const stalled = unfinishedJson({ principal: { kind: 'human', id: session.accountId }, role: 'admin' })
    const pending = refreshSessionCsrf(async input => String(input) === '/auth/session'
      ? jsonResponse({ user_id: session.accountId, csrf_token: 'old' }) : stalled.response)
    await vi.waitFor(() => expect(stalled.response.bodyUsed).toBe(true))
    selectWorkspace('dock')
    const read: typeof fetch = async input => {
      switch (String(input)) {
        case '/quay/health': return jsonResponse({ account_mode: 'Multi_account' })
        case '/quay/auth/session': return jsonResponse({ user_id: session.accountId, csrf_token: 'dock-token' })
        case '/quay/api/v1/auth/whoami': return jsonResponse({
          principal: { kind: 'human', id: session.accountId }, role: 'worker', workspace_id: 'server-side-id',
        })
        default: throw new Error('wrong workspace')
      }
    }
    await bootstrapAuthSession({ fetchImpl: read })
    const epoch = currentSessionEpoch()
    stalled.finish()
    expect(await pending).toBeNull()
    expect(currentSessionEpoch()).toBe(epoch)
    expect(authSession.peek()).toMatchObject({ kind: 'signed_in', role: 'worker', workspaceId: 'dock' })
    expect(getActiveCsrfToken()).toBe('dock-token')
    expect(resolveWorkspaceUrl('/graphql')).toBe('/quay/graphql')
  })

  it('keeps server identities separate from the local addresses, including colliding names', async () => {
    let server = 'dock'
    const read: typeof fetch = async input => {
      switch (String(input)) {
        case '/health':
        case '/quay/health': return jsonResponse({ account_mode: 'Multi_account' })
        case '/auth/session':
        case '/quay/auth/session': return jsonResponse({ user_id: 'reader', csrf_token: server })
        case '/api/v1/auth/whoami':
        case '/quay/api/v1/auth/whoami': return jsonResponse({
          principal: { kind: 'human', id: 'reader' }, role: 'worker', workspace_id: server,
        })
        default: throw new Error('wrong address')
      }
    }
    await bootstrapAuthSession({ fetchImpl: read })
    expect(activeWorkspaceId.peek()).toBe('dock')
    registerWorkspaceTargets([{ id: 'default', label: 'Home' }, { id: 'dock', label: 'Dock', baseUrl: '/quay' }])
    expect(resolveWorkspaceUrl('/graphql')).toBe('/graphql')
    const registered = currentSessionEpoch()
    expect(await refreshSessionCsrf(read)).toBe('dock')
    expect(currentSessionEpoch()).toBe(registered)
    expect(resolveWorkspaceUrl('/graphql')).toBe('/graphql')
    selectWorkspace('dock')
    server = 'default'
    await bootstrapAuthSession({ fetchImpl: read })
    const epoch = currentSessionEpoch()
    expect(await refreshSessionCsrf(read)).toBe('default')
    expect(currentSessionEpoch()).toBe(epoch)
    server = 'replacement'
    expect(await refreshSessionCsrf(read)).toBeNull()
    expect(currentSessionEpoch()).toBe(epoch + 1)
    expect(getActiveCsrfToken()).toBe('replacement')
    expect(resolveWorkspaceUrl('/graphql')).toBe('/quay/graphql')
  })

  it.each(['pending', 'completed'] as const)('checks the active mount after a %s check of the previous one', async state => {
    const session = makeSignedInSession()
    authSession.value = session
    const stalled = unfinishedJson({ principal: { kind: 'human', id: 'other' }, role: 'admin' })
    vi.useFakeTimers()
    try {
      recheckSession(async () => state === 'pending' ? stalled.response : jsonResponse({
        principal: { kind: 'human', id: session.accountId }, role: session.role,
      }))
      await vi.advanceTimersByTimeAsync(0)
      registerWorkspaceTargets([{ id: 'default', label: 'Dock', baseUrl: '/quay' }])
      const checked: string[] = []
      const checking: typeof fetch = async input => {
        checked.push(String(input))
        return new Response(null, { status: 403 })
      }
      recheckSession(checking)
      recheckSession(checking)
      await vi.advanceTimersByTimeAsync(0)
      stalled.finish()
      await vi.advanceTimersByTimeAsync(0)
      expect(checked).toEqual(['/quay/api/v1/auth/whoami'])
      expect(authSession.peek()).toMatchObject({ kind: 'access_denied', lastAccountId: session.accountId })
      expect(getActiveCsrfToken()).toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it('can check the next refusal after the previous whoami body stalled', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    const epoch = currentSessionEpoch()
    const stalled = unfinishedJson({ principal: { kind: 'human', id: 'another-person' }, role: 'worker' })
    const first = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) => stalled.response)
    vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
    try {
      recheckSession(first)
      await vi.advanceTimersByTimeAsync(0)
      const signal = first.mock.calls[0]?.[1]?.signal
      expect(stalled.response.bodyUsed).toBe(true)
      expect(signal?.aborted).toBe(false)

      await vi.runOnlyPendingTimersAsync()
      expect(signal?.aborted).toBe(true)
      expect(authSession.peek()).toEqual(session)
      expect(currentSessionEpoch()).toBe(epoch)

      recheckSession(async () => new Response(null, { status: 401 }))
      await vi.advanceTimersByTimeAsync(0)
      expect(authSession.peek().kind).toBe('signed_out')
      expect(currentSessionEpoch()).toBe(epoch + 1)
    } finally {
      stalled.finish()
      vi.useRealTimers()
    }
  })

  it('retires the old session on a workspace refusal and restores the same account after a new grant', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    const epoch = currentSessionEpoch()
    let grant = false
    const fetchImpl: typeof fetch = async input => {
      if (String(input) === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (String(input) === '/auth/session') return jsonResponse({ user_id: session.accountId, csrf_token: 'new' })
      if (String(input) === '/api/v1/auth/whoami') return grant
        ? jsonResponse({ principal: { kind: 'human', id: session.accountId }, role: 'worker' })
        : new Response(null, { status: 403 })
      throw new Error('unexpected request')
    }
    expect(await refreshSessionCsrf(fetchImpl)).toBeNull()
    expect(currentSessionEpoch()).toBe(epoch + 1)
    expect(authSession.peek()).toMatchObject({ kind: 'access_denied', lastAccountId: session.accountId })
    expect('accountId' in authSession.peek()).toBe(false)
    expect(getActiveCsrfToken()).toBeNull()
    expect(canAccessMemberWorkspace(authSession.peek())).toBe(false)
    expect(canManageWorkspaceContent(authSession.peek())).toBe(false)
    grant = true
    const restored = await bootstrapAuthSession({ fetchImpl })
    expect(currentSessionEpoch()).toBe(epoch + 2)
    expect(canAccessMemberWorkspace(restored)).toBe(true)
    expect(canManageWorkspaceContent(restored)).toBe(false)
    expect(getActiveCsrfToken()).toBe('new')
  })

  it('never signs out an account that replaced the refused one, even during the check', async () => {
    const first = makeSignedInSession()
    const second = makeSignedInSession({ accountId: 'replacement' })
    const denied = { kind: 'access_denied', lastAccountId: first.accountId, authMethods: first.authMethods } as const
    authSession.value = denied
    const read = vi.fn(async () => jsonResponse({ user_id: second.accountId, csrf_token: 'second' }))
    await signOutDeniedSession(read)
    expect(read).toHaveBeenCalledTimes(1)
    expect(authSession.peek()).toMatchObject({ kind: 'account_changed', nextAccountId: second.accountId })
    authSession.value = denied
    const late = vi.fn(async () => {
      bumpSessionEpoch()
      authSession.value = second
      return jsonResponse({ user_id: first.accountId, csrf_token: 'first' })
    })
    expect(await signOutDeniedSession(late)).toBe(false)
    expect(late).toHaveBeenCalledTimes(1)
    expect(authSession.peek()).toEqual(second)
  })

  it('discards a whoami refusal arriving after the account changed', async () => {
    authSession.value = makeSignedInSession()
    const next = makeSignedInSession({ accountId: 'next-browser-account' })
    vi.useFakeTimers()
    try {
      recheckSession(async () => new Response(null, { status: 403 }))
      bumpSessionEpoch()
      authSession.value = next
      await vi.advanceTimersByTimeAsync(0)
      expect(authSession.peek()).toEqual(next)
      expect(getActiveCsrfToken()).toBe(next.csrfToken)
    } finally {
      vi.useRealTimers()
    }
  })

  it('reconciles whoami drift and throttles recheckSession on 403 demotions', async () => {
    authSession.value = {
      kind: 'signed_in',
      accountId: 'acct-reconcile',
      email: null,
      displayName: 'acct-reconcile',
      role: 'admin',
      csrfToken: 'csrf-r1',
      authMethods: { google: true, github: true, local_operator: false },
      workspaceId: 'default',
    }
    const epoch0 = currentSessionEpoch()

    // Stale epoch is ignored
    expect(reconcileSessionWhoami(epoch0 - 1, 'acct-other', 'worker')).toBe(false)
    expect(authSession.value.kind).toBe('signed_in')

    // Matching identity & role returns true without bumping epoch
    expect(reconcileSessionWhoami(epoch0, 'acct-reconcile', 'admin')).toBe(true)
    expect(currentSessionEpoch()).toBe(epoch0)

    // recheckSession demotes role on 200 whoami and respects cooldown
    const recheckFetch = vi.fn(async () =>
      jsonResponse({ principal: { kind: 'human', id: 'acct-reconcile' }, role: 'worker' }),
    )
    recheckSession(recheckFetch as unknown as typeof fetch)
    recheckSession(recheckFetch as unknown as typeof fetch) // throttled
    await vi.waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
    })
    expect(recheckFetch).toHaveBeenCalledTimes(1)
    expect(currentSessionEpoch()).toBe(epoch0 + 1)

    // Unsupported role in reconcileSessionWhoami fails closed to unavailable & clears CSRF
    const epochBeforeUnrec = currentSessionEpoch()
    expect(reconcileSessionWhoami(epochBeforeUnrec, 'acct-reconcile', 'unrecognised')).toBe(false)
    expect(authSession.value.kind).toBe('unavailable')
    expect(getActiveCsrfToken()).toBeNull()
    expect(currentSessionEpoch()).toBe(epochBeforeUnrec + 1)

    // Unsupported role in recheckSession also fails closed to unavailable & clears CSRF
    resetAuthStateForTests()
    authSession.value = {
      kind: 'signed_in',
      accountId: 'acct-recheck-bad',
      email: null,
      displayName: 'acct-recheck-bad',
      role: 'admin',
      csrfToken: 'csrf-bad-role',
      authMethods: { google: true, github: true, local_operator: false },
      workspaceId: 'default',
    }
    const epochBeforeBadRecheck = currentSessionEpoch()
    const badRoleFetch = vi.fn(async () =>
      jsonResponse({ principal: { kind: 'human', id: 'acct-recheck-bad' }, role: 'unknown_future_role' }),
    )
    recheckSession(badRoleFetch as unknown as typeof fetch)
    await vi.waitFor(() => {
      expect(authSession.value.kind).toBe('unavailable')
    })
    expect(getActiveCsrfToken()).toBeNull()
    expect(currentSessionEpoch()).toBe(epochBeforeBadRecheck + 1)
  })

  it('launches /health, /auth/session, and /api/v1/auth/whoami concurrently for returning signed-in browsers', async () => {
    localStorage.setItem('masc.core.account_marker', 'usr-returning')
    const started: string[] = []
    let releaseHealth!: () => void
    const healthGate = new Promise<void>((resolve) => {
      releaseHealth = resolve
    })
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      started.push(url)
      if (url === '/health') {
        await healthGate
        return jsonResponse({ account_mode: 'Multi_account', auth_methods: { google: false, github: false, local_operator: true } })
      }
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'usr-returning', csrf_token: 'csrf-ret' })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'usr-returning' }, role: 'admin' })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    const pending = bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    // All three probes must already be in flight before /health resolves.
    expect(started).toEqual(['/health', '/auth/session', '/api/v1/auth/whoami'])
    releaseHealth()
    const session = await pending
    expect(session).toMatchObject({
      kind: 'signed_in',
      accountId: 'usr-returning',
      role: 'admin',
      csrfToken: 'csrf-ret',
    })
  })

  it('is signed out, not unreachable, when the server refuses the cookie of an ended session', async () => {
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => (
      init?.credentials === 'omit'
        ? jsonResponse({ account_mode: 'Multi_account', auth_methods: ['google'] })
        : new Response(null, { status: 401 })
    ))

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session.kind).toBe('signed_out')
  })

  it('aborts speculative /auth/session and /api/v1/auth/whoami probes when /health fails', async () => {
    localStorage.setItem('masc.core.account_marker', 'usr-returning')
    const signals = new Map<string, AbortSignal | undefined>()
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      signals.set(url, init?.signal ?? undefined)
      if (url === '/health') return new Response(null, { status: 503 })
      return await new Promise<Response>((_resolve, reject) => {
        const onAbort = () => reject(new DOMException('aborted', 'AbortError'))
        if (init?.signal?.aborted) {
          onAbort()
          return
        }
        init?.signal?.addEventListener('abort', onAbort, { once: true })
      })
    })

    const session = await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(session).toEqual({ kind: 'unavailable', reason: 'GET /health failed (503)' })
    expect(signals.get('/auth/session')?.aborted).toBe(true)
    expect(signals.get('/api/v1/auth/whoami')?.aborted).toBe(true)
  })

  it('hands the observer position beside the committed /whoami answer to the epoch it starts, once', async () => {
    let workspaceId = 'default'
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'usr-cursor', csrf_token: 'csrf-cursor' })
      if (url === '/api/v1/auth/whoami') {
        return new Response(JSON.stringify({ principal: { kind: 'human', id: 'usr-cursor' }, role: 'admin', workspace_id: workspaceId }), {
          headers: { 'Content-Type': 'application/json', 'x-masc-sse-instance-id': 'run-1.7', 'last-event-id': '41' },
        })
      }
      throw new Error(`unexpected url: ${url}`)
    })
    const fetchImpl = fetchMock as unknown as typeof fetch

    // A first visit sends /whoami after /auth/session; the bootstrap keeps that answer too.
    expect(await bootstrapAuthSession({ fetchImpl })).toMatchObject({ kind: 'signed_in' })
    expect(consumeBootstrapObserverCursor(currentSessionEpoch())).toEqual({ instance: 'run-1.7', id: '41' })
    expect(consumeBootstrapObserverCursor(currentSessionEpoch())).toBeNull()

    // Signing in again keeps the epoch, whose views read before this answer.
    expect(await bootstrapAuthSession({ fetchImpl })).toMatchObject({ kind: 'signed_in' })
    expect(consumeBootstrapObserverCursor(currentSessionEpoch())).toBeNull()

    // The mounted app starts its stream inside the epoch notification.
    const before = currentSessionEpoch()
    const observed: unknown[] = []
    const unsubscribe = sessionEpoch.subscribe((epoch) => {
      if (epoch !== before) observed.push([authSession.peek(), consumeBootstrapObserverCursor(epoch)])
    })
    try {
      workspaceId = 'ws-next'
      await bootstrapAuthSession({ fetchImpl })
      expect(observed).toEqual([
        [expect.objectContaining({ workspaceId }), { instance: 'run-1.7', id: '41' }],
      ])
      expect(consumeBootstrapObserverCursor(currentSessionEpoch())).toBeNull()
    } finally {
      unsubscribe()
    }
  })
})
