import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, registerWorkspaceTargets, resetAuthStateForTests } from '../core/auth'
import { pruneSchedules } from './dashboard-schedule'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('pruneSchedules', () => {
  it('prunes on the selected workspace through the active multi-account admin session', async () => {
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'fixture-account',
      email: null,
      displayName: 'Fixture',
      role: 'admin',
      csrfToken: 'fixture-csrf',
      authMethods: { google: true, github: false, dev_token: false },
      workspaceId: 'default',
      readsSharedSource: false,
    }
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

  it('prunes through the single-user endpoint', async () => {
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      canTokenRead: true,
      authMethods: { google: false, github: false, dev_token: true },
      workspaceId: 'default',
    }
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
  })
})
