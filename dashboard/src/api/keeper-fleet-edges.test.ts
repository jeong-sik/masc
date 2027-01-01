// @vitest-environment jsdom

import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession, withWorkspaceRead } from '../test-support/auth-session'
import { decodeKeeperFleetEdges, fetchKeeperFleetEdges, FLEET_SCOPE_NOTICE } from './keeper-fleet-edges'

const edge = { source: 'alpha', target: 'beta', kind: 'delegation', weight: 3, last_at: 1234.5 }
const response = {
  window_s: 3600, max_edges: 200, scope_notice: FLEET_SCOPE_NOTICE,
  truncated: false, degraded_sources: [], nodes: ['alpha', 'beta'], edges: [edge],
}

describe('fleet-edges wire contract', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    bumpSessionEpoch()
    resetAuthStateForTests()
  })

  it('distinguishes a complete empty result from a truncated partial read', () => {
    expect(decodeKeeperFleetEdges({ ...response, nodes: [], edges: [] })).toMatchObject({
      edges: [], truncated: false, degraded_sources: [],
    })
    const partial = {
      ...response, truncated: true, degraded_sources: ['patchbay_passages'],
      edges: [edge, { ...edge, kind: 'verification' }, { ...edge, kind: 'patchbay' }],
    }
    expect(decodeKeeperFleetEdges(partial)).toEqual(partial)
  })

  it('refuses invalid bounds, leaked metadata, dangling nodes and ambiguous aggregates', () => {
    for (const change of [
      { window_s: 299 }, { window_s: 86401 }, { max_edges: 201 }, { max_edges: 0 },
      { truncated: null }, { scope_notice: '1 hidden' }, { private_count: 3 },
      { degraded_sources: ['unexpected'] }, { degraded_sources: ['turn_records', 'turn_records'] },
      { nodes: ['alpha', 'alpha'] }, { nodes: ['alpha', 'gamma'] }, { nodes: ['alpha', 'beta', 'extra'] },
      { edges: [edge, edge] }, { max_edges: 1, edges: [edge, { ...edge, kind: 'patchbay' }] },
      { nodes: ['alpha', 'REDACTED_PEER'], edges: [{ ...edge, target: 'REDACTED_PEER' }] },
      { nodes: ['alpha', ' '], edges: [{ ...edge, target: ' ' }] },
    ]) {
      expect(() => decodeKeeperFleetEdges({ ...response, ...change })).toThrow()
    }
    for (const change of [
      { kind: 'unknown' }, { weight: 0 }, { weight: 1.5 }, { weight: Number.MAX_VALUE },
      { last_at: Number.NaN }, { last_at: -1 }, { last_at: Infinity }, { last_at: undefined },
      { target: 'alpha' }, { source: 'someone-else' }, { detail: 'private' },
    ]) {
      expect(() => decodeKeeperFleetEdges({ ...response, edges: [{ ...edge, ...change }] })).toThrow()
    }
  })

  it('uses the authenticated GET transport and preserves HTTP and decoder failures', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(Response.json(response))
      .mockResolvedValueOnce(Response.json({ ...response, nodes: null }))
      .mockResolvedValueOnce(Response.json({ error: 'refused' }, { status: 403 }))
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), fetch))
    const read = () => fetchKeeperFleetEdges(new AbortController().signal)
    expect(await read()).toEqual({ ok: true, value: response })
    expect(String(fetch.mock.calls[0]?.[0])).toContain('/api/v1/keepers/fleet-edges')
    expect(await read()).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect(await read()).toMatchObject({ ok: false, error: { status: 403 } })
  })

  it('revalidates a private answer for its caller and drops the validator on an account change', async () => {
    const sent: Array<string | null> = []
    const fetch = vi.fn<typeof globalThis.fetch>(async (_input, init) => {
      const tag = new Headers(init?.headers).get('if-none-match')
      sent.push(tag)
      if (tag) return new Response(null, { status: 304 })
      if (sent.length > 1) return Response.json({ ...response, nodes: [], edges: [] })
      return Response.json(response, { headers: { ETag: 'W/"scope-a"', 'Cache-Control': 'private, no-cache' } })
    })
    vi.stubGlobal('fetch', fetch)
    authSession.value = makeSignedInSession({ accountId: 'a' })
    const read = () => fetchKeeperFleetEdges(new AbortController().signal)
    expect(await read()).toEqual({ ok: true, value: response })
    expect(await read()).toEqual({ ok: true, value: response })
    authSession.value = makeSignedInSession({ accountId: 'b' })
    expect(await read()).toMatchObject({ ok: true, value: { nodes: [], edges: [] } })
    expect(sent).toEqual([null, 'W/"scope-a"', null])
  })
})
