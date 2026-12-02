import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, registerWorkspaceTargets, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { pruneSchedules } from './dashboard-schedule'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('pruneSchedules', () => {
  it('prunes on the selected workspace through the active admin session with CSRF', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'fixture-account',
      email: null,
      displayName: 'Fixture',
      role: 'admin',
      csrfToken: 'fixture-csrf',
    })
    registerWorkspaceTargets([{ id: 'selected', label: 'Selected', baseUrl: '/ws/selected' }])
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => new Response(
      JSON.stringify({ ok: true, pruned_count: 2 }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    ))
    vi.stubGlobal('fetch', fetchMock)

    await expect(pruneSchedules()).resolves.toEqual({ ok: true, pruned_count: 2 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(url).toBe('/ws/selected/api/v1/dashboard/schedule/prune')
    expect(init?.credentials).toBe('same-origin')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('fixture-csrf')
  })

  it('prunes through the default workspace endpoint', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'local-admin',
      role: 'admin',
      csrfToken: 'csrf-default',
    })
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => new Response(
      JSON.stringify({ ok: true, pruned_count: 1 }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    ))
    vi.stubGlobal('fetch', fetchMock)

    await expect(pruneSchedules()).resolves.toEqual({ ok: true, pruned_count: 1 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(url).toBe('/api/v1/dashboard/schedule/prune')
    expect(init?.method).toBe('POST')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('csrf-default')
  })
})
