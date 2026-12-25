import { commitMutation, createOperationDescriptor } from 'relay-runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import rosterQuery, { type KeeperRosterRelayQuery } from '../__generated__/KeeperRosterRelayQuery.graphql'
import deleteMutation, { type WebPushDeviceDeleteMutation } from '../__generated__/WebPushDeviceDeleteMutation.graphql'
import { resetAuthStateForTests } from './auth'
import {
  fetchRelayQuery,
  fetchRelaySnapshot,
  getRelayEnvironment,
  GRAPHQL_GET_URL_LIMIT,
  resetRelayEnvironmentForTest,
} from './relay-environment'

function server(postData: unknown = { keepers: null }) {
  let release!: () => void
  const pending = new Promise<void>(resolve => { release = resolve })
  const fetchImpl = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') return Response.json({ data: postData })
    await pending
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
    const read = () => fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, small, { noStore, fetchImpl })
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
      const read = fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, variables, {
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
      const answer = await fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, small, { noStore, fetchImpl })
      expect(answer).toMatchObject({ ok: true, value: { keepers: null } })
    }
    expect(validators).toEqual([null, null, '"ordinary"'])
  })

  it('cancels only the selected private snapshot', async () => {
    const { fetchImpl, release } = server()
    const controller = new AbortController()
    const read = (signal?: AbortSignal) =>
      fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, small, { noStore: true, fetchImpl, signal })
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
    const shared = fetchRelayQuery<KeeperRosterRelayQuery>(rosterQuery, small, { environment, fetchImpl })
    const privateRead = fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, small, { environment, fetchImpl, noStore: true })
    release()
    expect((await Promise.all([shared, privateRead])).every(result => result.ok)).toBe(true)
    expect(calls()).toEqual([{ method: 'GET', cache: 'no-cache' }, { method: 'GET', cache: 'no-store' }])
  })

  it.each(['query', 'mutation'])('keeps an older read available only across a read-only POST (%s)', async kind => {
    const { fetchImpl, calls, release } = server(kind === 'mutation' ? { deleteWebPushSubscription: true } : undefined)
    const snapshot = (variables: KeeperRosterRelayQuery['variables']) =>
      fetchRelaySnapshot<KeeperRosterRelayQuery>(rosterQuery, variables, { fetchImpl })
    const before = snapshot(small)
    if (kind === 'query') {
      expect((await snapshot(large)).ok).toBe(true)
    } else {
      const deleted = await new Promise<boolean>((resolve, reject) => {
        commitMutation<WebPushDeviceDeleteMutation>(getRelayEnvironment(), {
          mutation: deleteMutation,
          variables: { id: 'x' },
          cacheConfig: { metadata: { fetchImpl } },
          onCompleted: data => resolve(data.deleteWebPushSubscription),
          onError: reject,
        })
      })
      expect(deleted).toBe(true)
    }
    const after = snapshot(small)
    release()
    expect((await Promise.all([before, after])).every(result => result.ok)).toBe(true)
    expect(calls().map(call => call.method)).toEqual(kind === 'query' ? ['GET', 'POST'] : ['GET', 'POST', 'GET'])
  })
})
