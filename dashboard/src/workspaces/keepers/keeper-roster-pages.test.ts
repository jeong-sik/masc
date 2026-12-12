import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { timelineSources } from './connector-timeline-model'
import { loadKeeperIdentityConnections } from './keeper-identity-connections'
import { loadKeeperRosterSource, readKeeperRosterSources } from './keepers-api'

function page(offset: number, names: string[], patch: Record<string, unknown> = {}) {
  return {
    keepers: names.map(name => ({ name, ownership: { kind: 'operator' } })),
    observer_instance_id: 'workspace', roster_revision: 'r1', limit: 2, total: 5,
    truncated: offset < 4, offset, ...(offset < 4 && { next_offset: offset + 2 }), ...patch,
  }
}

function serve(reply: (url: URL) => Response | Promise<Response>) {
  const requests: URL[] = []
  vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL) => {
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    requests.push(url)
    return Promise.resolve(reply(url))
  }))
  return requests
}

describe('Detailed Keeper roster for workspace connectors', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => {
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetAuthStateForTests()
  })

  it('includes a connected Keeper past the 200-name boundary without granting access to a private one', async () => {
    const first = Array.from({ length: 200 }, (_, i) => 'keeper-' + String(i).padStart(3, '0'))
    const names = [...first, 'studio']
    const attached = { providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }
    let asked: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
      if (url.pathname.endsWith('/gate/keepers')) {
        const offset = Number(url.searchParams.get('offset') ?? 0)
        const keepers = names.slice(offset, offset + 200).map(name => ({
          name, ownership: name === first[0] ? { kind: 'person', owner_account_id: 'someone-else' } : { kind: 'operator' },
        }))
        return Response.json(page(offset, [], {
          keepers, total: names.length, limit: 200, truncated: offset === 0, next_offset: offset ? undefined : 200,
        }))
      }
      const query = url.searchParams.get('variables')
      const variables = query ? JSON.parse(query)
        : (input instanceof Request ? await input.json() : JSON.parse(String(init?.body))).variables
      asked = variables.keepers
      return Response.json({ data: { keeperIdentityConnections: asked.map(keeper => ({
        keeper, connections: keeper === first[0] || keeper === 'studio' ? [attached] : [],
      })) } })
    }))
    await loadKeeperRosterSource('listing', 'manual')
    const { roster } = readKeeperRosterSources()
    const connections = await loadKeeperIdentityConnections('manual')
    if (roster.kind !== 'value') throw Error('Missing workspace roster')
    if (connections.kind !== 'value') throw Error(connections.kind === 'failed' ? connections.error.message : 'Missing connections')
    expect(asked).toContain('studio')
    expect(roster.data.truncated).toBe(false)
    const sources = timelineSources(roster.data.rows, connections.data.byKeeper, authSession.peek())
    expect(sources.map(source => source.name)).toEqual(['studio'])
  })

  it('follows the name offsets even when a metadata row was unreadable and keeps named refreshes narrow', async () => {
    const requests = serve(({ searchParams }) => {
      if (searchParams.has('name')) return Response.json(page(0, ['last'], { total: 1, truncated: false }))
      switch (searchParams.get('offset')) {
        case '2': return Response.json(page(2, ['middle', 'other']))
        case '4': return Response.json(page(4, ['last']))
        default: return Response.json(page(0, ['first']))
      }
    })
    await loadKeeperRosterSource('listing', 'manual')
    const { roster } = readKeeperRosterSources()
    expect(roster.kind).toBe('value')
    if (roster.kind !== 'value') return
    expect(roster.data.rows.map(row => row.name)).toEqual(['first', 'middle', 'other', 'last'])
    expect(roster.data.total).toBe(5)
    expect(requests.map(u => u.searchParams.get('offset'))).toEqual([null, '2', '4'])
    expect(requests.every(u => u.searchParams.get('fresh') === 'true')).toBe(true)
    await loadKeeperRosterSource('listing', 'manual', 'last')
    expect(requests.at(-1)?.searchParams.get('name')).toBe('last')
    expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', data: { total: 5 } })
  })

  it.each([
    ['membership', { roster_revision: 'new' }],
    ['workspace', { observer_instance_id: 'two' }],
    ['projection', { candle: {} }],
    ['total', { total: 4 }],
    ['overlap', { offset: 0 }],
    ['gap', { next_offset: 5 }],
    ['repeated cursor', { next_offset: 2 }],
    ['premature end', { truncated: false }],
    ['repeated name', { keepers: [{ name: 'first' }] }],
  ])('refuses to join pages after a change in %s', async (_, patch) => {
    const requests = serve(({ searchParams }) => Response.json(searchParams.has('offset')
      ? page(2, ['middle'], patch) : page(0, ['first', 'front'])))
    await loadKeeperRosterSource('listing', 'manual')
    expect(requests).toHaveLength(2)
    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it('keeps a legacy partial result visibly partial without guessing another page', async () => {
    const requests = serve(() => Response.json(page(0, ['first'], { next_offset: undefined, roster_revision: undefined })))
    await loadKeeperRosterSource('listing', 'manual')
    expect(requests).toHaveLength(1)
    expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', data: { total: 5, truncated: true } })
  })

  it('keeps a confirmed roster after a transient failure only for an identical census', async () => {
    let outage = false
    let revision = 'r1'
    serve(({ searchParams }) => {
      if (outage && searchParams.has('offset')) return new Response(null, { status: 503 })
      const offset = Number(searchParams.get('offset'))
      return Response.json(page(offset, offset ? offset === 2 ? ['middle', 'other'] : ['last'] : ['first', 'front'],
        { roster_revision: revision }))
    })
    await loadKeeperRosterSource('listing', 'manual')
    const { roster } = readKeeperRosterSources()
    if (roster.kind !== 'value') throw Error('Missing first roster')
    outage = true
    await loadKeeperRosterSource('listing', 'manual')
    const after = readKeeperRosterSources().roster
    expect(after).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 503 } })
    if (after.kind === 'value') expect(after.data).toBe(roster.data)
    revision = 'different'
    await loadKeeperRosterSource('listing', 'manual')
    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it.each(['different owner', 'refused continuation'])('discards the prior rows on %s', async reason => {
    let refreshed = false
    serve(({ searchParams }) => {
      if (!searchParams.has('offset')) {
        const first = page(0, ['first', 'front'])
        if (!refreshed || reason !== 'different owner') return Response.json(first)
        return Response.json({ ...first, keepers: [
          { name: 'first', ownership: { kind: 'person', owner_account_id: 'other' } }, first.keepers[1],
        ] })
      }
      if (refreshed) return new Response(null, { status: reason === 'different owner' ? 503 : 403 })
      return Response.json(searchParams.get('offset') === '2' ? page(2, ['middle', 'other']) : page(4, ['last']))
    })
    await loadKeeperRosterSource('listing', 'manual')
    expect(readKeeperRosterSources().roster.kind).toBe('value')
    refreshed = true
    await loadKeeperRosterSource('listing', 'manual')
    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it('hides an earlier workspace while a continuation of the new one is still pending', async () => {
    let resume!: () => void
    const pending = new Promise<void>(resolve => { resume = resolve })
    let moved = false
    const requests = serve(async ({ searchParams }) => {
      if (!moved) return Response.json({ observer_instance_id: 'previous', keepers: [{ name: 'old' }] })
      if (!searchParams.has('offset')) return Response.json(page(0, ['first']))
      await pending
      return new Response(null, { status: 503 })
    })
    await loadKeeperRosterSource('listing', 'manual')
    expect(readKeeperRosterSources().roster.kind).toBe('value')
    moved = true
    const loading = loadKeeperRosterSource('listing', 'manual')
    try {
      await vi.waitFor(() => expect(requests.some(u => u.searchParams.has('offset'))).toBe(true))
      expect(readKeeperRosterSources().roster.kind).not.toBe('value')
    } finally {
      resume()
      await loading
    }
    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it('preserves the single-page read outside the admin workspace', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const requests = serve(() => Response.json(page(0, ['first'])))
    await loadKeeperRosterSource('listing', 'manual')
    expect(requests).toHaveLength(1)
    expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', data: { truncated: true } })
  })

  it('stops before the next page on an account change and never publishes the old roster', async () => {
    const requests = serve(({ searchParams }) => {
      if (!searchParams.has('offset')) return Response.json(page(0, ['first']))
      bumpSessionEpoch()
      return Response.json(page(2, ['middle']))
    })
    await loadKeeperRosterSource('listing', 'manual')
    expect(requests).toHaveLength(2)
    expect(readKeeperRosterSources().roster.kind).not.toBe('value')
  })
})
