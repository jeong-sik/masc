import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, registerWorkspaceTargets, resetAuthStateForTests } from '../core/auth'
import { mutationOutbox } from '../core/mutation-outbox'
import { makeSignedInSession } from '../test-support/auth-session'
import { scheduleTarget } from '../lib/schedule-target'
import { pruneSchedules } from './dashboard-schedule'

beforeEach(() => {
  mutationOutbox.clearAll()
})

afterEach(() => {
  mutationOutbox.clearAll()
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
      JSON.stringify({ ok: true, scope: 'selected', schedule_id: 'notes + readings',
        schedule_instance_id: 'revision-7', pruned_count: 1, pruned_wake_count: 2 }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    ))
    vi.stubGlobal('fetch', fetchMock)

    await expect(pruneSchedules({ kind: 'selected', scheduleId: 'notes + readings', instanceId: 'revision-7' }))
      .resolves.toEqual({ pruned_count: 1, pruned_wake_count: 2 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    const target = new URL(String(url), 'http://localhost')
    expect(target.pathname).toBe('/ws/selected/api/v1/dashboard/schedule/prune')
    expect([...target.searchParams]).toEqual([['schedule_id', 'notes + readings'], ['schedule_instance_id', 'revision-7']])
    expect(init?.credentials).toBe('same-origin')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('fixture-csrf')
  })

  it('refuses missing selectors before posting and binds the reply to the selected version', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'session' })
    const selected = { kind: 'selected', scheduleId: 'brief', instanceId: 'v1' } as const
    const result = { ok: true, scope: 'selected', schedule_id: 'brief', schedule_instance_id: 'v1',
      pruned_count: 1, pruned_wake_count: 3 }
    let body: unknown
    const send = vi.fn(async () => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' } }))
    vi.stubGlobal('fetch', send)
    await expect(pruneSchedules({ ...selected, instanceId: ' ' })).rejects.toThrow()
    expect(send).not.toHaveBeenCalled()
    for (body of [
      { ok: true, pruned_count: 1 }, { ...result, scope: 'all_terminal' }, { ...result, schedule_id: 'other' },
      { ...result, schedule_instance_id: 'v2' }, { ...result, pruned_count: 2 }, { ...result, pruned_count: 0 },
      { ...result, error: 'conflict' }, { ...result, pruned_wake_count: -1 },
    ]) {
      mutationOutbox.clearAll()
      await expect(pruneSchedules(selected)).rejects.toThrow()
      expect(mutationOutbox.isTargetReconciling('schedule', scheduleTarget(selected.scheduleId, selected.instanceId))).toBe(true)
    }
    mutationOutbox.clearAll()
    body = result
    await expect(pruneSchedules({ kind: 'all_terminal' })).rejects.toThrow()
    expect(mutationOutbox.isTargetReconciling('schedule', 'all_terminal')).toBe(true)
    mutationOutbox.clearAll()
    body = { ...result, pruned_count: 0, pruned_wake_count: 0 }
    await expect(pruneSchedules(selected)).resolves.toEqual({ pruned_count: 0, pruned_wake_count: 0 })
  })

  it('prunes through the default workspace endpoint', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'local-admin',
      role: 'admin',
      csrfToken: 'csrf-default',
    })
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => new Response(
      JSON.stringify({ ok: true, scope: 'all_terminal', pruned_count: 0, pruned_wake_count: 3 }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    ))
    vi.stubGlobal('fetch', fetchMock)

    await expect(pruneSchedules({ kind: 'all_terminal' })).resolves.toEqual({ pruned_count: 0, pruned_wake_count: 3 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(url).toBe('/api/v1/dashboard/schedule/prune?scope=all_terminal')
    expect(init?.method).toBe('POST')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('csrf-default')
  })
})
