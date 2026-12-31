import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  selectWorkspace,
  sessionEpoch,
} from './auth'
import { ResourceCache } from './resource-cache'
import { apiGet, bumpPermissionRevision } from './transport'
import { ok } from '../lib/result'
import { makeSignedInSession } from '../test-support/auth-session'

describe('304 ETag & read-cache caller/permission/sessionEpoch isolation', () => {
  beforeEach(() => {
    resetAuthStateForTests()
  })

  afterEach(() => {
    resetAuthStateForTests()
  })

  it('isolates 304 ETag cache across account switch, role change, contentAccess, reportedWorkspaceId, permissionRevision, and sessionEpoch', async () => {
    const seenIfNoneMatch: Array<string | null> = []
    let seq = 0
    const fetchMock = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const inm = new Headers(init?.headers).get('if-none-match')
      seenIfNoneMatch.push(inm)
      const currentTag = `W/"tag-${seq}"`
      if (inm === currentTag) {
        return new Response(null, {
          status: 304,
          headers: { ETag: currentTag, 'Cache-Control': 'private, no-cache', Vary: 'Cookie, Authorization' },
        })
      }
      seq += 1
      const currentSession = authSession.peek()
      const account = currentSession.kind === 'signed_in' ? currentSession.accountId : 'anon'
      return new Response(JSON.stringify({ seq, account }), {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          ETag: `W/"tag-${seq}"`,
          'Cache-Control': 'private, no-cache',
          Vary: 'Cookie, Authorization',
        },
      })
    })
    const fetchImpl = fetchMock as unknown as typeof fetch

    // Account A: first read 200, second read revalidates via 304
    authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin', workspaceId: 'ws-1' })
    const a1 = await apiGet<{ seq: number; account: string }>('/api/v1/dashboard/gate', { fetchImpl })
    const a2 = await apiGet<{ seq: number; account: string }>('/api/v1/dashboard/gate', { fetchImpl })
    expect(a1).toEqual({ ok: true, value: { seq: 1, account: 'acct-a' } })
    expect(a2).toEqual({ ok: true, value: { seq: 1, account: 'acct-a' } })
    expect(seenIfNoneMatch).toEqual([null, 'W/"tag-1"'])

    // Account B: MUST NOT send Account A's If-None-Match and MUST NOT reuse Account A's body
    authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'admin', workspaceId: 'ws-1' })
    const b1 = await apiGet<{ seq: number; account: string }>('/api/v1/dashboard/gate', { fetchImpl })
    expect(b1).toEqual({ ok: true, value: { seq: 2, account: 'acct-b' } })
    expect(seenIfNoneMatch[2]).toBeNull()

    // Same account, role demotion (admin -> worker): MUST drop ETag
    authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'worker', workspaceId: 'ws-1' })
    const bWorker = await apiGet<{ seq: number; account: string }>('/api/v1/dashboard/gate', { fetchImpl })
    expect(bWorker).toEqual({ ok: true, value: { seq: 3, account: 'acct-b' } })
    expect(seenIfNoneMatch[3]).toBeNull()

    // Same account + role, contentAccess change (read-write -> shared_read_only): MUST drop ETag
    authSession.value = makeSignedInSession({
      accountId: 'acct-b',
      role: 'worker',
      workspaceId: 'ws-1',
      contentAccess: 'shared_read_only',
    })
    await apiGet('/api/v1/dashboard/gate', { fetchImpl })
    expect(seenIfNoneMatch[4]).toBeNull()

    // Same account + role, reportedWorkspaceId change (server swapped behind URL): MUST drop ETag
    authSession.value = {
      ...makeSignedInSession({
        accountId: 'acct-b',
        role: 'worker',
        workspaceId: 'ws-1',
        contentAccess: 'shared_read_only',
      }),
      reportedWorkspaceId: 'server-ws-2',
    }
    await apiGet('/api/v1/dashboard/gate', { fetchImpl })
    expect(seenIfNoneMatch[5]).toBeNull()

    // Same account + role, explicit permissionRevision bump: MUST drop ETag
    bumpPermissionRevision()
    await apiGet('/api/v1/dashboard/gate', { fetchImpl })
    expect(seenIfNoneMatch[6]).toBeNull()

    // Same account + role, sessionEpoch bump: MUST drop ETag
    bumpSessionEpoch()
    await apiGet('/api/v1/dashboard/gate', { fetchImpl })
    expect(seenIfNoneMatch[7]).toBeNull()
  })

  it('never caches responses carrying Cache-Control: no-store or malformed/wildcard ETag headers', async () => {
    const seenIfNoneMatch: Array<string | null> = []
    let mode: 'no-store' | 'wildcard' | 'list' | 'valid' = 'no-store'
    const fetchImpl: typeof fetch = vi.fn(async (_input, init) => {
      seenIfNoneMatch.push(new Headers(init?.headers).get('if-none-match'))
      if (mode === 'no-store') {
        return new Response(JSON.stringify({ secret: 1 }), {
          status: 200,
          headers: {
            'Content-Type': 'application/json',
            'Cache-Control': 'private, no-store',
            ETag: 'W/"should-not-cache"',
          },
        })
      }
      if (mode === 'wildcard') {
        return new Response(JSON.stringify({ secret: 2 }), {
          status: 200,
          headers: { 'Content-Type': 'application/json', ETag: '*' },
        })
      }
      if (mode === 'list') {
        return new Response(JSON.stringify({ secret: 3 }), {
          status: 200,
          headers: { 'Content-Type': 'application/json', ETag: '"a", "b"' },
        })
      }
      return new Response(JSON.stringify({ secret: 4 }), {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'private, no-cache',
          ETag: 'W/"valid-1"',
        },
      })
    })

    authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin' })
    await apiGet('/api/v1/private/data', { fetchImpl })
    mode = 'wildcard'
    await apiGet('/api/v1/private/data', { fetchImpl })
    mode = 'list'
    await apiGet('/api/v1/private/data', { fetchImpl })
    mode = 'valid'
    await apiGet('/api/v1/private/data', { fetchImpl })
    await apiGet('/api/v1/private/data', { fetchImpl })

    expect(seenIfNoneMatch).toEqual([null, null, null, null, 'W/"valid-1"'])
  })

  it('fails closed when a 304 returns a mismatched ETag or observer instance, and evicts on 304 no-store', async () => {
    let phase: 'seed' | 'mismatch-etag' | 'reseed' | 'mismatch-instance' | 'reseed2' | 'nostore-304' | 'after-nostore' = 'seed'
    const seenIfNoneMatch: Array<string | null> = []

    const fetchImpl: typeof fetch = vi.fn(async (_input, init) => {
      seenIfNoneMatch.push(new Headers(init?.headers).get('if-none-match'))
      if (phase === 'seed' || phase === 'reseed' || phase === 'reseed2' || phase === 'after-nostore') {
        return new Response(JSON.stringify({ phase }), {
          status: 200,
          headers: {
            'Content-Type': 'application/json',
            ETag: 'W/"v1"',
            'x-masc-sse-instance-id': 'inst-a',
          },
        })
      }
      if (phase === 'mismatch-etag') {
        return new Response(null, { status: 304, headers: { ETag: 'W/"v-other"' } })
      }
      if (phase === 'mismatch-instance') {
        return new Response(null, {
          status: 304,
          headers: { ETag: 'W/"v1"', 'x-masc-sse-instance-id': 'inst-b' },
        })
      }
      return new Response(null, {
        status: 304,
        headers: { ETag: 'W/"v1"', 'Cache-Control': 'private, no-store' },
      })
    })

    authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin' })
    expect((await apiGet('/api/v1/dashboard/status', { fetchImpl })).ok).toBe(true)

    phase = 'mismatch-etag'
    const badTag = await apiGet('/api/v1/dashboard/status', { fetchImpl })
    expect(badTag).toMatchObject({ ok: false, error: { kind: 'decode', code: 'etag_mismatch' } })

    // Evicted after mismatch -> next GET sends no If-None-Match
    phase = 'reseed'
    expect((await apiGet('/api/v1/dashboard/status', { fetchImpl })).ok).toBe(true)
    expect(seenIfNoneMatch[2]).toBeNull()

    phase = 'mismatch-instance'
    const badInst = await apiGet('/api/v1/dashboard/status', { fetchImpl })
    expect(badInst).toMatchObject({ ok: false, error: { kind: 'decode', code: 'observer_instance_mismatch' } })

    phase = 'reseed2'
    expect((await apiGet('/api/v1/dashboard/status', { fetchImpl })).ok).toBe(true)
    expect(seenIfNoneMatch[4]).toBeNull()

    // 304 with Cache-Control: no-store evicts cached ETag so subsequent GET does not send If-None-Match
    phase = 'nostore-304'
    expect((await apiGet('/api/v1/dashboard/status', { fetchImpl })).ok).toBe(true)
    phase = 'after-nostore'
    expect((await apiGet('/api/v1/dashboard/status', { fetchImpl })).ok).toBe(true)
    expect(seenIfNoneMatch[6]).toBeNull()
  })

  it('isolates ResourceCache entries across account switch, role change, permissionRevision, workspace switch, and sessionEpoch', async () => {
    const cache = new ResourceCache()
    try {
      authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin' })
      const first = await cache.fetch('work:goals', async () => ok({ owner: 'acct-a' }), { ttlMs: 60_000 })
      expect(first).toMatchObject({ kind: 'value', data: { owner: 'acct-a' } })

      // Even if authSession changes without bumping sessionEpoch, ResourceCache
      // NEVER serves Account A's cached value to Account B on fetch or acceptFrame.
      authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'admin' })
      expect(cache.acceptFrame('work:goals', sessionEpoch.peek(), { owner: 'stale-acct-a' })).toBe(false)

      const second = await cache.fetch('work:goals', async () => ok({ owner: 'acct-b' }), { ttlMs: 60_000 })
      expect(second).toMatchObject({ kind: 'value', data: { owner: 'acct-b' } })

      // Production sessionEpoch bump (triggered by applySessionTransition on account/role/contentAccess change) clears immediately
      bumpSessionEpoch()
      expect(cache.peek('work:goals')).toEqual({ kind: 'loading' })

      authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'worker' })
      await cache.fetch('work:goals', async () => ok({ owner: 'acct-b-worker' }), { ttlMs: 60_000 })
      // Transient same-epoch 503 outage (`unavailable`) preserves cached value for same session
      authSession.value = { kind: 'unavailable', reason: 'HTTP 503' }
      expect(cache.peek('work:goals')).toMatchObject({ kind: 'value', data: { owner: 'acct-b-worker' } })

      // Returning from `unavailable` as a DIFFERENT account with epoch bump clears immediately
      authSession.value = makeSignedInSession({ accountId: 'acct-c', role: 'worker' })
      bumpSessionEpoch()
      expect(cache.peek('work:goals')).toEqual({ kind: 'loading' })

      await cache.fetch('work:goals', async () => ok({ owner: 'acct-c-worker' }), { ttlMs: 60_000 })
      // Permission revision bump clears cached value reactively (peek() is immediately loading)
      bumpPermissionRevision()
      expect(cache.peek('work:goals')).toEqual({ kind: 'loading' })
      const afterPerm = await cache.fetch('work:goals', async () => ok({ owner: 'acct-c-perm-v2' }), { ttlMs: 60_000 })
      expect(afterPerm).toMatchObject({ kind: 'value', data: { owner: 'acct-c-perm-v2' } })

      // Workspace switch clears immediately
      registerWorkspaceTargets([
        { id: 'default', label: 'Default' },
        { id: 'ws-2', label: 'Workspace 2' },
      ])
      selectWorkspace('ws-2')
      expect(cache.peek('work:goals')).toEqual({ kind: 'loading' })
    } finally {
      cache.dispose()
    }
  })
})
