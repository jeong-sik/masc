import { fetchQuery } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import rosterQuery, { type KeeperRosterRelayQuery } from '../__generated__/KeeperRosterRelayQuery.graphql'
import { bumpSessionEpoch, resetAuthStateForTests } from './auth'
import {
  fetchRelayQuery,
  getRelayEnvironment,
  GRAPHQL_GET_URL_LIMIT,
  resetRelayEnvironmentForTest,
} from './relay-environment'

function heldRead(name = 'same') {
  let release!: () => void
  const held = new Promise<void>(resolve => { release = resolve })
  const fetchImpl = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => {
    await held
    return Response.json({ data: { keepers: null } })
  })
  const read = (timeoutMs?: number, signal?: AbortSignal) =>
    fetchRelayQuery<KeeperRosterRelayQuery>(rosterQuery, { name }, { fetchImpl, timeoutMs, signal })
  const aborted = () => fetchImpl.mock.calls[0]?.[1]?.signal?.aborted
  return { fetchImpl, read, release, aborted }
}

describe('callers of a shared Relay request', () => {
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  afterEach(() => {
    vi.useRealTimers()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  for (const method of ['GET', 'POST']) {
    it.each(['first', 'last'])('expires just the short ' + method + ' subscriber when it joins %s', async order => {
      const { read, release, fetchImpl, aborted } = heldRead(method === 'GET' ? 'short' : 'x'.repeat(GRAPHQL_GET_URL_LIMIT))
      const shortFirst = order === 'first'
      const a = read(shortFirst ? 10 : 100)
      const b = read(shortFirst ? 100 : 10)
      const [short, long] = shortFirst ? [a, b] as const : [b, a] as const
      const finished: string[] = []
      void short.then(() => finished.push('short'))
      void long.then(() => finished.push('long'))
      await vi.advanceTimersByTimeAsync(10)
      const atDeadline = { finished: [...finished], aborted: aborted() }
      release()

      const results = await Promise.all([short, long])
      expect(fetchImpl).toHaveBeenCalledTimes(1)
      expect(fetchImpl.mock.calls[0]?.[1]?.method).toBe(method)
      expect(atDeadline).toEqual({ finished: ['short'], aborted: false })
      expect(results[0]).toMatchObject({
        ok: false, error: { kind: 'timeout', code: 'request_timeout', retryable: true, status: null },
      })
      expect(results[1]).toMatchObject({ ok: true, value: { keepers: null } })
    })
  }

  it('ends the read with an error when the refusal cannot read the answer', async () => {
    const read = fetchRelayQuery<KeeperRosterRelayQuery>(rosterQuery, { name: 'same' }, {
      fetchImpl: async () => Response.json({ data: {} }),
      refusal: ({ keepers }) => (keepers.members.length > 0 ? null : 'empty'),
    })
    expect(await read).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it('cancels the wire read when its last subscriber expires and starts a fresh read next time', async () => {
    const { read, release, fetchImpl, aborted } = heldRead()
    const first = read(10)
    await vi.advanceTimersByTimeAsync(10)
    const canceled = aborted()
    const next = read()
    release()
    expect(await first).toMatchObject({ ok: false, error: { kind: 'timeout' } })
    expect(canceled).toBe(true)
    expect(await next).toMatchObject({ ok: true })
    expect(fetchImpl).toHaveBeenCalledTimes(2)
  })

  it('removes a canceled subscriber and its deadline while an unbounded subscriber waits', async () => {
    const { read, release, aborted } = heldRead()
    const caller = new AbortController()
    const short = read(10, caller.signal)
    const long = read()
    caller.abort()
    await vi.advanceTimersByTimeAsync(10)
    const canceled = aborted()
    release()
    expect(await short).toMatchObject({ ok: false, error: { kind: 'aborted' } })
    expect(canceled).toBe(false)
    expect(await long).toMatchObject({ ok: true })
  })

  it('drops both old-session answers before either deadline', async () => {
    const { read, release, aborted } = heldRead()
    const a = read(10)
    const b = read(100)
    bumpSessionEpoch()
    release()
    await vi.advanceTimersByTimeAsync(10)
    expect(aborted()).toBe(true)
    for (const answer of await Promise.all([a, b])) {
      expect(answer).toMatchObject({ ok: false, error: { kind: 'epoch_stale' } })
    }
  })

  it('ignores cacheConfig.metadata.timeoutMs on queries so a shared execution never aborts later subscribers', async () => {
    const { release, fetchImpl, aborted } = heldRead()
    const rawValues: unknown[] = []
    const rawErrors: unknown[] = []
    const sub = fetchQuery<KeeperRosterRelayQuery>(
      getRelayEnvironment(),
      rosterQuery,
      { name: 'same' },
      {
        fetchPolicy: 'network-only',
        networkCacheConfig: {
          force: true,
          metadata: { fetchImpl, timeoutMs: 10 },
        },
      },
    ).subscribe({
      next: (data) => rawValues.push(data),
      error: (error: unknown) => rawErrors.push(error),
    })

    const later = fetchRelayQuery<KeeperRosterRelayQuery>(
      rosterQuery,
      { name: 'same' },
      { fetchImpl, timeoutMs: 100 },
    )

    await vi.advanceTimersByTimeAsync(20)
    expect(aborted()).toBe(false)
    expect(rawErrors).toEqual([])

    release()
    expect(await later).toMatchObject({ ok: true, value: { keepers: null } })
    expect(rawValues).toEqual([{ keepers: null }])
    expect(fetchImpl).toHaveBeenCalledTimes(1)
    sub.unsubscribe()
  })
})
