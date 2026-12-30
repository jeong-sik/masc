import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  currentSessionEpoch,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  selectWorkspace,
} from './auth'
import {
  apiGet,
  apiGetV2,
  apiMutate,
  streamRefusal,
  unwrapOkData,
  unwrapV2Envelope,
} from './transport'
import { makeSignedInSession } from '../test-support/auth-session'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('core/transport', () => {
  beforeEach(() => {
    resetAuthStateForTests()
  })

  afterEach(() => {
    resetAuthStateForTests()
  })

  it.each(['GET', 'POST'] as const)('returns the caller timeout when %s headers never arrive', async method => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      const fetchImpl = vi.fn((_input: RequestInfo | URL, _init?: RequestInit) => new Promise<Response>(() => {}))
      const options = { fetchImpl, timeoutMs: 10 }
      const answer = method === 'GET'
        ? apiGet('/deadline', options)
        : apiMutate(method, '/deadline', {}, options)
      await vi.advanceTimersByTimeAsync(10)
      expect(await answer).toMatchObject({
        ok: false, error: { kind: 'timeout', code: 'request_timeout', status: null, retryable: true },
      })
      expect(fetchImpl.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
    } finally {
      vi.useRealTimers()
    }
  })

  it('sends same-origin cookies + x-masc-csrf-token (zero Bearer) in multi_account mode and retries once on 403 CSRF', async () => {
    let csrfRev = 1
    let postAttempt = 0
    const seenAuthHeaders: (string | undefined)[] = []
    const seenCsrfHeaders: (string | undefined)[] = []

    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({
          user_id: 'acct-1',
          expires_at_ms: 1_800_000_000_000,
          csrf_token: `csrf-r${csrfRev++}`,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({
          principal: { kind: 'human', id: 'acct-1' },
          role: 'admin',
        })
      }
      if (url === '/api/v1/operator/action') {
        expect(init?.credentials).toBe('same-origin')
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        seenAuthHeaders.push(hdrs.Authorization)
        seenCsrfHeaders.push(hdrs['x-masc-csrf-token'])
        postAttempt += 1
        if (postAttempt === 1) {
          return jsonResponse({ error: '이전 세션의 값입니다.', code: 'csrf_invalid' }, 403)
        }
        return jsonResponse({ ok: true, applied: true })
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    const res = await apiMutate<{ ok: boolean; applied: boolean }>(
      'POST',
      '/api/v1/operator/action',
      { action: 'pause' },
      { fetchImpl: fetchMock as unknown as typeof fetch },
    )

    expect(res.ok).toBe(true)
    if (res.ok) expect(res.value.applied).toBe(true)
    expect(seenAuthHeaders).toEqual([undefined, undefined])
    expect(seenCsrfHeaders).toEqual(['csrf-r1', 'csrf-r2'])
  })

  it('does not retry a mutation or a stream on competing refusal codes', async () => {
    const conflict = () => new Response('{"error":{"code":"forbidden","c\\u006fde":"csrf_invalid"}}', {
      status: 403, headers: { 'Content-Type': 'application/json' },
    })
    authSession.value = makeSignedInSession({ accountId: 'acct-1', csrfToken: 'old' })
    let posts = 0
    let tokenReads = 0
    const fetchImpl: typeof fetch = async (input, init) => {
      if (String(input).endsWith('/auth/session')) {
        tokenReads++
        return jsonResponse({ user_id: 'acct-1', csrf_token: 'fresh' })
      }
      if (String(input).endsWith('/api/v1/auth/whoami')) {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-1' }, role: 'admin' })
      }
      if (init?.method === 'POST') posts++
      return conflict()
    }
    const answer = await apiMutate('POST', '/api/v1/operator/action', {}, { fetchImpl })
    expect(answer).toMatchObject({ ok: false, error: { kind: 'forbidden', code: null } })
    expect(await streamRefusal(conflict())).toMatchObject({ kind: 'forbidden', code: null })
    expect(tokenReads).toBe(0)
    expect(posts).toBe(1)
  })

  it('does NOT refresh CSRF or retry on ordinary RBAC 403 forbidden or unchanged CSRF token', async () => {
    let sessionFetches = 0
    let rbacPosts = 0
    let sameCsrfPosts = 0

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        sessionFetches += 1
        return jsonResponse({ user_id: 'acct-worker', expires_at_ms: 1, csrf_token: 'csrf-fixed' })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-worker' }, role: 'worker' })
      }
      if (url === '/api/v1/infra/admin-only') {
        rbacPosts += 1
        return jsonResponse({ error: { code: 'not_an_admin', message: 'CSRF token management requires an admin' } }, 403)
      }
      if (url === '/api/v1/operator/same-csrf') {
        sameCsrfPosts += 1
        return jsonResponse({ error: { code: 'csrf_invalid', message: 'CSRF mismatch' } }, 403)
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(sessionFetches).toBe(1)

    // Ordinary RBAC 403 forbidden must NOT trigger CSRF refresh or retry
    const rbacRes = await apiMutate('POST', '/api/v1/infra/admin-only', {}, {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(rbacRes.ok).toBe(false)
    if (!rbacRes.ok) expect(rbacRes.error.kind).toBe('forbidden')
    expect(rbacPosts).toBe(1)
    expect(sessionFetches).toBe(1)

    // CSRF rejection where refresh returns identical token must NOT blindly retry
    const csrfRes = await apiMutate('POST', '/api/v1/operator/same-csrf', {}, {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(csrfRes.ok).toBe(false)
    if (!csrfRes.ok) expect(csrfRes.error.kind).toBe('csrf_rejected')
    expect(sameCsrfPosts).toBe(1)
    expect(sessionFetches).toBe(2)
  })

  it.each(['malformed response', 'network failure'])(
    'returns the original CSRF rejection after a refresh %s',
    async (failure) => {
      let sessionFetches = 0
      let postAttempts = 0
      const fetchMock: typeof fetch = async (input) => {
        const url = String(input)
        if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
        if (url === '/auth/session') {
          sessionFetches += 1
          if (sessionFetches === 1) return jsonResponse({ user_id: 'acct-1', csrf_token: 'csrf-1' })
          if (failure === 'network failure') throw new TypeError('Failed to fetch')
          return new Response('{ invalid json')
        }
        if (url === '/api/v1/auth/whoami') {
          return jsonResponse({ principal: { kind: 'human', id: 'acct-1' }, role: 'worker' })
        }
        if (url === '/api/v1/operator/action') {
          postAttempts += 1
          return jsonResponse({ error: { code: 'csrf_invalid', message: 'CSRF expired' } }, 403)
        }
        throw new Error(`unexpected url: ${url}`)
      }

      await bootstrapAuthSession({ fetchImpl: fetchMock })
      const result = await apiMutate('POST', '/api/v1/operator/action', {}, { fetchImpl: fetchMock })
      expect(result).toMatchObject({ ok: false, error: { kind: 'csrf_rejected', status: 403 } })
      expect(sessionFetches).toBe(2)
      expect(postAttempts).toBe(1)
    },
  )

  it.each([
    ['the second send is refused too', { user_id: 'acct-1', role: 'admin' }, 2],
    ['the session now belongs to another account', { user_id: 'acct-2', role: 'admin' }, 1],
    ['the account now has another role', { user_id: 'acct-1', role: 'worker' }, 1],
  ] as const)('does not keep sending a change refused for its CSRF token: %s', async (_name, next, sends) => {
    let holder: { user_id: string; role: string } = { user_id: 'acct-1', role: 'admin' }
    let tokens = 0
    let posts = 0
    const fetchMock: typeof fetch = async (input) => {
      const url = String(input)
      if (url === '/auth/session') {
        tokens += 1
        return jsonResponse({ user_id: holder.user_id, expires_at_ms: 1_800_000_000_000, csrf_token: `csrf-${tokens}` })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: holder.user_id }, role: holder.role })
      }
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      posts += 1
      return jsonResponse({ error: { code: 'csrf_invalid', message: 'CSRF expired' } }, 403)
    }

    await bootstrapAuthSession({ fetchImpl: fetchMock })
    holder = next
    expect((await apiMutate('POST', '/api/v1/operator/action', {}, { fetchImpl: fetchMock })).ok).toBe(false)
    expect(posts).toBe(sends)
  })

  it.each([
    [401, 'unauthorized', { kind: 'signed_out' }],
    [403, 'forbidden', { kind: 'signed_in', role: 'worker' }],
  ] as const)('rechecks the session when the one CSRF retry returns %i', async (status, kind, expected) => {
    let sessions = 0
    const sent: Array<string | null> = []
    const fetchImpl: typeof fetch = async (input, init) => {
      switch (String(input)) {
        case '/health':
          return jsonResponse({ account_mode: 'Multi_account' })
        case '/auth/session':
          return jsonResponse({ user_id: 'acct-1', csrf_token: `csrf-${++sessions}` })
        case '/api/v1/auth/whoami': {
          if (sent.length === 2 && status === 401) return new Response(null, { status: 401 })
          const role = sent.length === 2 ? 'worker' : 'admin'
          return jsonResponse({ principal: { kind: 'human', id: 'acct-1' }, role })
        }
        case '/api/v1/operator/action':
          sent.push(new Headers(init?.headers).get('x-masc-csrf-token'))
          return sent.length === 1
            ? jsonResponse({ error: { code: 'csrf_invalid', message: 'CSRF expired' } }, 403)
            : jsonResponse({ error: 'Access denied' }, status)
        default:
          throw new Error(`Unexpected request to ${input}`)
      }
    }
    await bootstrapAuthSession({ fetchImpl })
    const before = currentSessionEpoch()
    const result = await apiMutate('POST', '/api/v1/operator/action', {}, { fetchImpl })
    expect(result).toMatchObject({ ok: false, error: { kind, status } })
    await vi.waitFor(() => expect(authSession.peek()).toMatchObject(expected))
    expect(currentSessionEpoch()).toBe(before + 1)
    expect(sessions).toBe(2)
    expect(sent).toEqual(['csrf-1', 'csrf-2'])
  })

  it('shows the sentence of a refusal that also has a title', async () => {
    const fetchMock: typeof fetch = async () =>
      jsonResponse({ error: 'Too Many Requests', message: 'Per-agent rate limit exceeded' }, 429)
    expect(await apiGet('/api/v1/example', { fetchImpl: fetchMock })).toMatchObject({
      ok: false, error: { kind: 'validation', message: 'Per-agent rate limit exceeded' },
    })
  })

  it('never injects Authorization: Bearer on GET requests and uses same-origin cookies', async () => {
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      expect(hdrs.Authorization).toBeUndefined()
      expect(init?.credentials).toBe('same-origin')
      return jsonResponse({ items: [1, 2, 3] })
    })

    const res = await apiGet<{ items: number[] }>('/api/v1/dashboard/shell', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(res.ok).toBe(true)
    if (res.ok) expect(res.value.items).toEqual([1, 2, 3])
  })

  it.each(['switch', 'refusal', 'late success'])('drops stale in-flight responses after a workspace %s', async change => {
    authSession.value = makeSignedInSession()
    let resolveFetch!: (res: Response) => void
    const fetchMock = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      return new Promise<Response>((resolve, reject) => {
        resolveFetch = resolve
        if (change !== 'late success') {
          init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
        }
      })
    })

    const pending = apiGet<{ stale: boolean }>('/api/v1/dashboard/keepers', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })

    if (change !== 'switch') {
      const checked: string[] = []
      await apiGet('/api/v1/dashboard/logs', { fetchImpl: async input => {
        checked.push(String(input))
        return new Response(null, { status: 403 })
      } })
      await vi.waitFor(() => expect(authSession.peek().kind).toBe('access_denied'))
      expect(checked).toEqual(['/api/v1/dashboard/logs', '/api/v1/auth/whoami'])
    } else {
      bumpSessionEpoch()
    }
    expect(fetchMock.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
    const res = await pending
    if (change === 'late success') {
      const stale = jsonResponse({ stale: true })
      resolveFetch(stale)
      await Promise.resolve()
      expect(stale.bodyUsed).toBe(false)
    }
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.kind).toBe('epoch_stale')
    }
  })

  it('unwraps V2 and { ok, data } wire envelopes accurately', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({
        schema_version: 2,
        instance_id: 'inst-1',
        generated_at_unix: 1_700_000_000,
        data: { count: 42 },
      }),
    )

    const v2Res = await apiGetV2<{ count: number }>('/api/v1/dashboard/execution', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(v2Res.ok).toBe(true)
    if (v2Res.ok) expect(v2Res.value.count).toBe(42)

    const v2Err = unwrapV2Envelope({
      error: { code: 'conflict_cas', message: 'revision mismatch', field: 'revision' },
    })
    expect(v2Err.ok).toBe(false)
    if (!v2Err.ok) {
      expect(v2Err.error.kind).toBe('conflict_cas')
      expect(v2Err.error.field).toBe('revision')
    }

    const okRes = unwrapOkData<{ name: string }>({ ok: true, data: { name: 'sangsu' } })
    expect(okRes.ok).toBe(true)
    const notOk = unwrapOkData({ ok: false, error: 'denied', code: 'forbidden' })
    expect(notOk.ok).toBe(false)
  })
  it('preserves parsed JSON error body on ApiError for HTTP 500 recovery inspection', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({ recorded: true, state: 'recording_unconfirmed', ask_id: 'a1', error: 'reload the question' }, 500),
    )

    const res = await apiMutate('POST', '/api/v1/keepers/ask-answer', { ask_id: 'a1' }, {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.status).toBe(500)
      expect(res.error.body).toEqual({
        recorded: true,
        state: 'recording_unconfirmed',
        ask_id: 'a1',
        error: 'reload the question',
      })
    }
  })

  it('triggers throttled whoami-only recheck on non-CSRF 403 and bumps sessionEpoch on demotion', async () => {
    let sessionFetches = 0
    let whoamiFetches = 0
    let serverRole: 'admin' | 'worker' = 'admin'

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        sessionFetches += 1
        return jsonResponse({ user_id: 'acct-403', csrf_token: 'csrf-403' })
      }
      if (url === '/api/v1/auth/whoami') {
        whoamiFetches += 1
        return jsonResponse({ principal: { kind: 'human', id: 'acct-403' }, role: serverRole })
      }
      if (url === '/api/v1/dashboard/logs') {
        return jsonResponse({ error: { code: 'forbidden', message: 'Admin role required' } }, 403)
      }
      throw new Error(`unexpected url: ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(sessionFetches).toBe(1)
    expect(whoamiFetches).toBe(1)
    expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })

    serverRole = 'worker'
    const epochBefore = currentSessionEpoch()
    const res1 = await apiGet('/api/v1/dashboard/logs', { fetchImpl: fetchMock as unknown as typeof fetch })
    expect(res1.ok).toBe(false)

    await vi.waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
    })
    expect(currentSessionEpoch()).toBe(epochBefore + 1)
    // Must never touch /auth/session on ordinary RBAC 403
    expect(sessionFetches).toBe(1)
    expect(whoamiFetches).toBe(2)

    // Subsequent 403 inside cooldown window is throttled
    await apiGet('/api/v1/dashboard/logs', { fetchImpl: fetchMock as unknown as typeof fetch })
    await new Promise((r) => setTimeout(r, 10))
    expect(whoamiFetches).toBe(2)
  })

  it.each([
    ['ends a session whose login has ended', 401, 'signed_out'],
    ['keeps a session that the server still knows', 200, 'signed_in'],
  ] as const)('%s once a request is refused for want of one', async (_label, status, kind) => {
    const session = makeSignedInSession()
    authSession.value = session
    const fetchImpl = vi.fn(async (input: RequestInfo | URL) => String(input) === '/api/v1/auth/whoami'
      ? jsonResponse({ principal: { kind: 'human', id: session.accountId }, role: session.role }, status)
      : jsonResponse({ error: 'the route needs a credential' }, 401))
    await apiGet('/api/v1/dashboard/logs', { fetchImpl })
    await vi.waitFor(() => expect(fetchImpl).toHaveBeenCalledTimes(2))
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(authSession.value.kind).toBe(kind)
  })

  it('coalesces simultaneous GET requests while preserving independent caller AbortSignals', async () => {
    let resolveFetch!: (res: Response) => void
    const fetchMock = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      return new Promise<Response>((resolve, reject) => {
        resolveFetch = resolve
        init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
      })
    })

    const ac1 = new AbortController()
    const ac2 = new AbortController()
    const p1 = apiGet<{ ok: boolean }>('/api/v1/keepers/asks', {
      fetchImpl: fetchMock as unknown as typeof fetch,
      signal: ac1.signal,
    })
    const p2 = apiGet<{ ok: boolean }>('/api/v1/keepers/asks', {
      fetchImpl: fetchMock as unknown as typeof fetch,
      signal: ac2.signal,
    })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    ac1.abort()
    const r1 = await p1
    expect(r1.ok).toBe(false)
    if (!r1.ok) expect(r1.error.kind).toBe('aborted')

    resolveFetch(jsonResponse({ ok: true }))
    const r2 = await p2
    expect(r2.ok).toBe(true)
    if (r2.ok) expect(r2.value.ok).toBe(true)
  })

  it('keeps exact-text approval reads separate from JSON flights and 304 bodies', async () => {
    const text = '{"id":9007199254740993}'
    const fetchImpl = vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
      if (new Headers(init?.headers).has('if-none-match')) return new Response(null, { status: 304 })
      return new Response(text, { headers: { 'Content-Type': 'application/json', ETag: '"approval"' } })
    })
    const path = '/api/v1/keepers/asks'
    for (let i = 0; i < 2; i++) {
      const [parsed, raw] = await Promise.all([
        apiGet(path, { fetchImpl }), apiGet(path, { fetchImpl, bodyFormat: 'text' }),
      ])
      expect(parsed).toEqual({ ok: true, value: { id: Number('9007199254740993') } })
      expect(raw).toEqual({ ok: true, value: text })
    }
    expect(fetchImpl).toHaveBeenCalledTimes(4)
    expect(fetchImpl.mock.calls.filter(([, init]) => new Headers(init?.headers).has('if-none-match'))).toHaveLength(2)
  })

  it('keeps no validator for a GET asked with cache no-store, and an ordinary read afterwards finds none', async () => {
    const seen: Array<{ cache: RequestCache | undefined; ifNoneMatch: string | null }> = []
    const fetchImpl = vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
      const ifNoneMatch = new Headers(init?.headers).get('if-none-match')
      seen.push({ cache: init?.cache, ifNoneMatch })
      if (ifNoneMatch !== null) return new Response(null, { status: 304 })
      return new Response(JSON.stringify({ private: true }), {
        headers: { 'Content-Type': 'application/json', ETag: '"private"' },
      })
    })
    const path = '/api/v1/private/read'
    const answer = { ok: true, value: { private: true } }
    expect(await apiGet(path, { fetchImpl, cache: 'no-store' })).toEqual(answer)
    expect(await apiGet(path, { fetchImpl, cache: 'no-store' })).toEqual(answer)
    expect(await apiGet(path, { fetchImpl })).toEqual(answer)
    expect(seen).toEqual([
      { cache: 'no-store', ifNoneMatch: null },
      { cache: 'no-store', ifNoneMatch: null },
      { cache: undefined, ifNoneMatch: null },
    ])
  })

  it('reports the observer identity of the parsed bytes on a 304', async () => {
    const fetchImpl = vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
      if (new Headers(init?.headers).has('if-none-match')) return new Response(null, { status: 304 })
      return new Response('{}', {
        headers: { 'Content-Type': 'application/json', ETag: '"rev"', 'x-masc-sse-instance-id': 'workspace-a' },
      })
    })
    const read = () => apiGet('/api/v1/dashboard/recent', {
      fetchImpl, decode: (_raw, status, scope) => ({ status, scope }),
    })
    const expected = { ok: true, value: { status: 200, scope: 'workspace-a' } }
    expect(await read()).toEqual(expected)
    expect(await read()).toEqual(expected)
    expect(new Headers(fetchImpl.mock.calls[1]?.[1]?.headers).get('if-none-match')).toBe('"rev"')
  })

  it('preserves ETag revalidation across unsafe mutations (304 on unchanged resource, 200 refresh on mutated resource)', async () => {
    const seenIfNoneMatch: Array<{ url: string; etag: string | null }> = []
    let gateRev = 1
    let unchangedCalls = 0
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      if (init?.method === 'POST') {
        gateRev += 1
        return jsonResponse({ ok: true })
      }
      const inm = hdrs['If-None-Match'] ?? null
      seenIfNoneMatch.push({ url, etag: inm })
      if (url === '/api/v1/dashboard/unchanged') {
        unchangedCalls += 1
        if (inm === 'W/"u1"') {
          return new Response(null, { status: 304, headers: { ETag: 'W/"u1"' } })
        }
        return new Response(JSON.stringify({ url, seq: unchangedCalls }), {
          status: 200,
          headers: { 'Content-Type': 'application/json', ETag: 'W/"u1"' },
        })
      }
      const currentTag = `W/"v${gateRev}"`
      if (inm === currentTag) {
        return new Response(null, { status: 304, headers: { ETag: currentTag } })
      }
      return new Response(JSON.stringify({ url, rev: gateRev }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', ETag: currentTag },
      })
    })

    const gate1 = await apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    const unchanged1 = await apiGet<{ seq: number }>('/api/v1/dashboard/unchanged', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(gate1.ok && gate1.value.rev).toBe(1)
    expect(unchanged1.ok && unchanged1.value.seq).toBe(1)

    const gate2 = await apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(gate2.ok && gate2.value.rev).toBe(1)
    expect(seenIfNoneMatch[2]).toEqual({ url: '/api/v1/dashboard/gate', etag: 'W/"v1"' })

    // Unsafe mutation advances /gate but leaves /unchanged untouched
    await apiMutate('POST', '/api/v1/dashboard/gate/mutate', {}, {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })

    // Unrelated endpoint keeps its ETag across the mutation and hits 304
    const unchanged2 = await apiGet<{ seq: number }>('/api/v1/dashboard/unchanged', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenIfNoneMatch[3]).toEqual({ url: '/api/v1/dashboard/unchanged', etag: 'W/"u1"' })
    expect(unchanged2.ok && unchanged2.value.seq).toBe(1)

    // Mutated endpoint revalidates with old ETag, gets fresh 200 + new ETag, then hits 304
    const gate3 = await apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenIfNoneMatch[4]).toEqual({ url: '/api/v1/dashboard/gate', etag: 'W/"v1"' })
    expect(gate3.ok && gate3.value.rev).toBe(2)

    const gate4 = await apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenIfNoneMatch[5]).toEqual({ url: '/api/v1/dashboard/gate', etag: 'W/"v2"' })
    expect(gate4.ok && gate4.value.rev).toBe(2)
  })

  it('clears cached ETags on auth/session/workspace/baseUrl resets and preserves them across same-user CSRF refresh', async () => {
    const seenIfNoneMatch: Array<string | null> = []
    let version = 0
    let csrfRev = 1
    let role: 'admin' | 'worker' = 'admin'
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') {
        return jsonResponse({ user_id: 'acct-1', expires_at_ms: 1_800_000_000_000, csrf_token: `csrf-${csrfRev++}` })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-1' }, role })
      }
      if (init?.method === 'POST') {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        if (hdrs['x-masc-csrf-token'] === 'csrf-1') {
          return jsonResponse({ error: { code: 'csrf_invalid', message: 'CSRF expired' } }, 403)
        }
        return jsonResponse({ ok: true })
      }
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      const inm = hdrs['If-None-Match'] ?? null
      seenIfNoneMatch.push(inm)
      if (inm === `W/"v${version}"`) {
        return new Response(null, { status: 304 })
      }
      version += 1
      return new Response(JSON.stringify({ version }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', ETag: `W/"v${version}"` },
      })
    })
    const fetchImpl = fetchMock as unknown as typeof fetch

    // 1. Probing read -> bootstrap sign-in must clear pre-auth ETag cache
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    await bootstrapAuthSession({ fetchImpl })
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch).toEqual([null, null])

    // 2. Same-session CSRF refresh keeps ETag cache intact
    const mut = await apiMutate('POST', '/api/v1/operator/action', {}, { fetchImpl })
    expect(mut.ok).toBe(true)
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[2]).toBe('W/"v2"')

    // 3. Epoch bump clears ETag cache
    bumpSessionEpoch()
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[3]).toBeNull()

    // 4. Workspace switch clears ETag cache (even when returning to the prior workspace)
    registerWorkspaceTargets([
      { id: 'default', label: 'Default' },
      { id: 'ws-2', label: 'Workspace 2' },
    ])
    selectWorkspace('ws-2')
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[4]).toBeNull()
    selectWorkspace('default')
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[5]).toBeNull()

    // 5. Role demotion clears ETag cache
    role = 'worker'
    await bootstrapAuthSession({ fetchImpl })
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[6]).toBeNull()

    // 6. Active workspace baseUrl change clears ETag cache
    registerWorkspaceTargets([{ id: 'default', label: 'Sub', baseUrl: '/ws/sub' }])
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[7]).toBeNull()

    // 7. Test reset back to probing/epoch=1 clears ETag cache even on the same fetchImpl
    resetAuthStateForTests()
    await apiGet('/api/v1/dashboard/resource', { fetchImpl })
    expect(seenIfNoneMatch[8]).toBeNull()
  })

  it('retains more than 64 ETags (up to 256) with LRU refresh on 304 and evicts entry when a 200 omits ETag', async () => {
    const seen = new Map<string, Array<string | null>>()
    let omitEtagForItem0 = false
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      const inm = hdrs['If-None-Match'] ?? null
      const list = seen.get(url) ?? []
      list.push(inm)
      seen.set(url, list)
      if (url === '/api/v1/item/0' && omitEtagForItem0) {
        return new Response(JSON.stringify({ url, fresh: true }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      const tag = `W/"tag-${url}"`
      if (inm === tag) return new Response(null, { status: 304 })
      return new Response(JSON.stringify({ url }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', ETag: tag },
      })
    })
    const fetchImpl = fetchMock as unknown as typeof fetch

    // Populate 100 distinct GET entries (> previous cap of 64, <= 256)
    for (let i = 0; i < 100; i += 1) {
      await apiGet(`/api/v1/item/${i}`, { fetchImpl })
    }
    // Item 0 must still be cached and revalidate with If-None-Match
    await apiGet('/api/v1/item/0', { fetchImpl })
    expect(seen.get('/api/v1/item/0')).toEqual([null, 'W/"tag-/api/v1/item/0"'])

    // A fresh 200 without an ETag header must evict the old cached ETag
    omitEtagForItem0 = true
    await apiGet('/api/v1/item/0', { fetchImpl })
    await apiGet('/api/v1/item/0', { fetchImpl })
    expect(seen.get('/api/v1/item/0')).toEqual([
      null,
      'W/"tag-/api/v1/item/0"',
      'W/"tag-/api/v1/item/0"',
      null,
    ])
  })

  it.each(['confirmed', 'duplicate', 'lost'] as const)('starts a fresh GET after a %s reply', async outcome => {
    let resolvePre!: (res: Response) => void
    let getCalls = 0
    const seenIfNoneMatch: Array<string | null> = []
    const fetchMock = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        if (outcome === 'lost') return Promise.reject(new TypeError('connection closed'))
        if (outcome === 'duplicate') {
          return Promise.resolve(new Response('{"ok":true,"data":[{"saved":false,"saved":true}]}', {
            status: 201, headers: { 'Content-Type': 'application/json' },
          }))
        }
        return Promise.resolve(jsonResponse({ ok: true }))
      }
      getCalls += 1
      const hdrs = (init?.headers ?? {}) as Record<string, string>
      seenIfNoneMatch.push(hdrs['If-None-Match'] ?? null)
      if (getCalls === 1) {
        return new Promise<Response>((resolve) => {
          resolvePre = resolve
        })
      }
      return Promise.resolve(new Response(JSON.stringify({ rev: getCalls }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', ETag: `W/"r${getCalls}"` },
      }))
    })

    const preGet = apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(getCalls).toBe(1)

    // Unsafe mutation completes while preGet is still in flight
    const mutRes = await apiMutate('POST', '/api/v1/dashboard/gate/mutate', {}, {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    if (outcome === 'confirmed') expect(mutRes.ok).toBe(true)
    else expect(mutRes).toMatchObject({ ok: false, error: { kind: outcome === 'lost' ? 'network' : 'decode' } })

    const post = apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(getCalls).toBe(2)
    const postGet = await post
    expect(postGet.ok).toBe(true)
    if (postGet.ok) expect(postGet.value.rev).toBe(2)

    // Pre-mutation GET settles late with an old ETag — must NOT overwrite ETag cache
    resolvePre(new Response(JSON.stringify({ rev: 1 }), {
      status: 200,
      headers: { 'Content-Type': 'application/json', ETag: 'W/"stale-r1"' },
    }))
    await preGet

    await apiGet<{ rev: number }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenIfNoneMatch[2]).toBe('W/"r2"')
  })

  it('synchronously aborts shared flight on last caller abort so immediate replacement GET starts fresh', async () => {
    let calls = 0
    const signals: Array<AbortSignal | null | undefined> = []
    const fetchMock = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      calls += 1
      signals.push(init?.signal)
      if (calls === 1) {
        return new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
        })
      }
      return Promise.resolve(jsonResponse({ fresh: true }))
    })

    const ac = new AbortController()
    const p1 = apiGet<{ fresh: boolean }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
      signal: ac.signal,
    })
    // Abort and immediately issue replacement GET in the same synchronous turn (no await between)
    ac.abort()
    expect(signals[0]?.aborted).toBe(true)
    const p2 = apiGet<{ fresh: boolean }>('/api/v1/dashboard/gate', {
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(calls).toBe(2)

    const [r1, r2] = await Promise.all([p1, p2])
    expect(r1.ok).toBe(false)
    if (!r1.ok) expect(r1.error.kind).toBe('aborted')
    expect(r2.ok).toBe(true)
    if (r2.ok) expect(r2.value.fresh).toBe(true)
  })

  it('prefixes GET /api/v1/dashboard/shell with registered same-origin workspace baseUrl', async () => {
    const requested: string[] = []
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requested.push(url)
      if (url === '/health') return jsonResponse({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return jsonResponse({ user_id: 'u1', csrf_token: 'c1' })
      if (url === '/api/v1/auth/whoami') return jsonResponse({ principal: { kind: 'human', id: 'u1' }, role: 'admin' })
      if (url === '/ws/sub/api/v1/dashboard/shell') return jsonResponse({ source: 'sub-workspace' })
      return jsonResponse({}, 404)
    })

    try {
      await bootstrapAuthSession()
      registerWorkspaceTargets([{ id: 'default', label: 'Sub', baseUrl: '/ws/sub' }])
      const res = await apiGet<{ source: string }>('/api/v1/dashboard/shell')
      expect(res.ok).toBe(true)
      if (res.ok) expect(res.value.source).toBe('sub-workspace')
      expect(requested).toContain('/ws/sub/api/v1/dashboard/shell')
      expect(selectWorkspace('default')).toBe(false)
    } finally {
      fetchSpy.mockRestore()
    }
  })
})
