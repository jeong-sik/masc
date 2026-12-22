import { createOperationDescriptor } from 'relay-runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import rosterQuery, { type KeepersApiRosterQuery } from '../__generated__/KeepersApiRosterQuery.graphql'
import { resetAuthStateForTests } from './auth'
import {
  fetchRelayQuery,
  fetchRelaySnapshot,
  getRelayEnvironment,
  GRAPHQL_GET_URL_LIMIT,
  resetRelayEnvironmentForTest,
} from './relay-environment'
import { apiMutate } from './transport'

function server() {
  let release!: () => void
  const pending = new Promise<void>(resolve => { release = resolve })
  const fetchImpl = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'GET') await pending
    return Response.json({ data: { keepers: null } })
  })
  const calls = () => fetchImpl.mock.calls.map(([, init]) => ({
    method: init?.method, cache: init?.cache,
  }))
  return { fetchImpl, calls, release }
}

const small = { name: 'shared' }
const large = { name: 'x'.repeat(GRAPHQL_GET_URL_LIMIT) }

afterEach(() => {
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

describe('Relay snapshot scope', () => {
  it.each([true, false])('shares ordinary reads only (noStore=%s)', async noStore => {
    const { fetchImpl, calls, release } = server()
    const read = () => fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, small, { noStore, fetchImpl })
    const a = read()
    const b = read()
    release()
    expect((await Promise.all([a, b])).every(result => result.ok)).toBe(true)
    const privateGet = { method: 'GET', cache: 'no-store' }
    expect(calls()).toEqual(noStore ? [privateGet, privateGet] : [{ method: 'GET', cache: 'no-cache' }])
  })

  for (const [method, variables] of [['GET', small], ['POST', large]] as const) {
    it('keeps a private ' + method + ' response out of a supplied store', async () => {
      const { fetchImpl, calls, release } = server()
      const environment = getRelayEnvironment()
      const descriptor = createOperationDescriptor(rosterQuery, variables)
      const read = fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, variables, {
        noStore: true, environment, fetchImpl,
      })
      release()
      expect((await read).ok).toBe(true)
      expect(calls()).toEqual([{ method, cache: 'no-store' }])
      expect(environment.check(descriptor).status).toBe('missing')
    })
  }

  it('keeps a private snapshot out of the next revalidation', async () => {
    const validators: Array<string | null> = []
    const fetchImpl = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const validator = new Headers(init?.headers).get('if-none-match')
      validators.push(validator)
      if (validator !== null) return new Response(null, { status: 304 })
      const tag = init?.cache === 'no-store' ? '"private"' : '"ordinary"'
      return Response.json({ data: { keepers: null } }, { headers: { ETag: tag } })
    })
    for (const noStore of [false, true, false]) {
      const answer = await fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, small, { noStore, fetchImpl })
      expect(answer).toMatchObject({ ok: true, value: { keepers: null } })
    }
    expect(validators).toEqual([null, null, '"ordinary"'])
  })

  it('cancels only the selected private snapshot', async () => {
    const { fetchImpl, release } = server()
    const controller = new AbortController()
    const read = (signal?: AbortSignal) =>
      fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, small, { noStore: true, fetchImpl, signal })
    const canceled = read(controller.signal)
    const active = read()
    controller.abort()
    const signals = fetchImpl.mock.calls.map(([, init]) => init?.signal?.aborted)
    release()
    expect(await canceled).toMatchObject({ ok: false, error: { kind: 'aborted' } })
    expect(signals).toEqual([true, false])
    expect((await active).ok).toBe(true)
  })

  it('does not join a stored query when a private reader is given the same environment', async () => {
    const { fetchImpl, calls, release } = server()
    const environment = getRelayEnvironment()
    const shared = fetchRelayQuery<KeepersApiRosterQuery>(rosterQuery, small, { environment, fetchImpl })
    const privateRead = fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, small, { environment, fetchImpl, noStore: true })
    release()
    expect((await Promise.all([shared, privateRead])).every(result => result.ok)).toBe(true)
    expect(calls()).toEqual([{ method: 'GET', cache: 'no-cache' }, { method: 'GET', cache: 'no-store' }])
  })

  it.each(['query', 'mutation'])('keeps an older read available only across a read-only POST (%s)', async kind => {
    const { fetchImpl, calls, release } = server()
    const snapshot = (variables: KeepersApiRosterQuery['variables']) =>
      fetchRelaySnapshot<KeepersApiRosterQuery>(rosterQuery, variables, { fetchImpl })
    const before = snapshot(small)
    const post = kind === 'query' ? await snapshot(large) : await apiMutate('POST', '/change', {}, { fetchImpl })
    const after = snapshot(small)
    release()
    expect(post.ok).toBe(true)
    expect((await Promise.all([before, after])).every(result => result.ok)).toBe(true)
    expect(calls().map(call => call.method)).toEqual(kind === 'query' ? ['GET', 'POST'] : ['GET', 'POST', 'GET'])
  })
})
