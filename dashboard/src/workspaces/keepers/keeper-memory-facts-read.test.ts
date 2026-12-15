import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeeperMemoryFactsGqlUrl,
  keeperMemoryFactsFromLegacy,
  keeperMemoryVariables,
} from '../../test-support/keeper-memory-graphql'
import { decodeFactBasis, decodeFactOrigin, readKeeperMemoryFacts } from './keeper-memory-facts-read'

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

const ID = 'sha256:' + '1'.repeat(64)

/** One payload in the REST route's shape, read through the same path the tab uses. */
async function readFacts(legacy: Record<string, unknown>, keeper = 'atlas') {
  const { fetchImpl } = graphqlAnswer(keeperMemoryFactsFromLegacy(legacy, keeper))
  return readKeeperMemoryFacts(keeper, { fetchImpl })
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readKeeperMemoryFacts', () => {
  it('asks Query.keeperMemoryFacts for the Keeper it names', async () => {
    const { fetchImpl, urls } = graphqlAnswer(keeperMemoryFactsFromLegacy({}, 'atlas'))
    const res = await readKeeperMemoryFacts('atlas', { fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isKeeperMemoryFactsGqlUrl(urls[0]!)).toBe(true)
    expect(keeperMemoryVariables(urls[0]!)).toEqual({ keeper: 'atlas' })
  })

  it('keeps basis, origin, merged_from and events on a fact', async () => {
    const res = await readFacts({
      ordinary: {
        present: true,
        revision: 48,
        snapshot_sha256: 'abc',
        updated_at: 1_794_700_000,
        facts: [
          {
            memory_id: ID,
            claim: 'Derived rule',
            category: 'constraint',
            origin: 'injected',
            first_seen: 100,
            last_seen: 200,
            basis: { kind: 'derived', derivations: [{ rule_id: 'r1', premise_ids: ['sha256:0001'] }] },
            merged_from: ['sha256:a1', 'sha256:a2'],
            events: {
              retrieved_count: 6,
              revised_from: ['sha256:0000'],
              search_turns: [{ turn_ref: 'trace#4', recorded_at: 300, count: 2 }],
            },
          },
        ],
        support_invalidations: [{ memory_id: 'sha256:inv1', claim: 'Broken', missing_premise_ids: ['sha256:gone'] }],
      },
    })
    if (!res.ok) throw new Error(res.error.message)
    const { ordinary } = res.value
    if (ordinary.state !== 'present') throw new Error('expected a present branch')
    expect(ordinary.revision).toBe(48)
    expect(ordinary.snapshot_sha256).toBe('abc')
    expect(ordinary.facts).toEqual([
      {
        memory_id: ID,
        claim: 'Derived rule',
        category: 'constraint',
        origin: 'injected',
        first_seen: 100,
        last_seen: 200,
        basis: { kind: 'derived', derivations: [{ ruleId: 'r1', premiseIds: ['sha256:0001'] }] },
        merged_from: ['sha256:a1', 'sha256:a2'],
        retrieved_count: 6,
        searchTurns: [{ turn_ref: 'trace#4', recorded_at: 300, count: 2 }],
        revised_from: ['sha256:0000'],
      },
    ])
    expect(ordinary.support_invalidations).toEqual([
      { memoryId: 'sha256:inv1', claim: 'Broken', missingPremiseIds: ['sha256:gone'] },
    ])
  })

  it('names the revision a read saw only when it is not negative and every fact carries an id', async () => {
    const observed = async (facts: unknown[], revision = 5) => {
      const res = await readFacts({ ordinary: { present: true, revision, facts } })
      if (!res.ok) throw new Error(res.error.message)
      return res.value.ordinary.state === 'present' ? res.value.ordinary.observedRevision : undefined
    }
    const kept = [{ memory_id: ID, claim: 'kept' }]
    expect(await observed(kept)).toBe(5)
    expect(await observed(kept, 0)).toBe(0)
    expect(await observed(kept, -1)).toBeUndefined()
    expect(await observed([...kept, { memory_id: '', claim: 'no id' }])).toBeUndefined()
  })

  it('reads each branch as absent, read error or present', async () => {
    const res = await readFacts({
      ordinary: { read_error: 'corrupt jsonl' },
      source_bound: {
        present: true,
        revision: 2,
        updated_at: 400,
        facts: [{ claim: 'doc says so', first_seen: 200, path: 'docs/a.md', sha256: 'e' }],
        invalidations: [{ source_path: 'docs/a.md', invalidated_at: 300, reason: 'source_unavailable' }],
      },
      events_unreadable_lines: 3,
      events_read_error: 'tail cut',
    })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.ordinary).toEqual({ state: 'read_error', read_error: 'corrupt jsonl' })
    expect(res.value.source_bound).toEqual({
      state: 'present',
      revision: 2,
      updated_at: 400,
      facts: [{ claim: 'doc says so', first_seen: 200, path: 'docs/a.md', sha256: 'e' }],
      invalidations: [{ source_path: 'docs/a.md', invalidated_at: 300, reason: 'source_unavailable' }],
    })
    expect(res.value.events_unreadable_lines).toBe(3)
    expect(res.value.events_read_error).toBe('tail cut')

    const quiet = await readFacts({ ordinary: { present: false }, source_bound: { read_error: 'io_err' } })
    if (!quiet.ok) throw new Error(quiet.error.message)
    expect(quiet.value.ordinary).toEqual({ state: 'absent' })
    expect(quiet.value.source_bound).toEqual({ state: 'read_error', read_error: 'io_err' })
  })

  it('fails the read for a Keeper the answer does not name', async () => {
    const { fetchImpl } = graphqlAnswer(keeperMemoryFactsFromLegacy({}, 'another'))
    const res = await readKeeperMemoryFacts('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read for a source-bound invalidation reason it does not know', async () => {
    const res = await readFacts({
      source_bound: {
        present: true,
        invalidations: [{ source_path: 'docs/a.md', invalidated_at: 1, reason: 'moved_by_a_new_server' }],
      },
    })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read for search turns that name one turn twice or count none', async () => {
    const turns = (rows: unknown[]) =>
      readFacts({ ordinary: { present: true, facts: [{ memory_id: ID, claim: 'x', events: { search_turns: rows } }] } })
    const twice = [{ turn_ref: 't#1', recorded_at: 1, count: 1 }, { turn_ref: 't#1', recorded_at: 2, count: 1 }]
    expect(await turns(twice)).toMatchObject({ ok: false, error: { code: 'decode_failed' } })
    expect(await turns([{ turn_ref: 't#1', recorded_at: 1, count: 0 }])).toMatchObject({ ok: false })
    expect((await turns([{ turn_ref: 't#1', recorded_at: 1, count: 1 }])).ok).toBe(true)
  })

  it('reports how far the search turns could be read, and not at all for another history', async () => {
    const status = async (history: Record<string, unknown> | undefined) => {
      const res = await readFacts(history === undefined ? {} : { search_history: history })
      if (!res.ok) throw new Error(res.error.message)
      return res.value.searchHistory
    }
    const own = { source: 'keeper_memory_search', scope: 'current_decision_log' }
    expect(await status({ ...own, status: 'available' })).toBe('available')
    expect(await status({ ...own, status: 'partial' })).toBe('partial')
    expect(await status({ ...own, status: 'absent' })).toBe('absent')
    expect(await status({ ...own, status: 'unavailable' })).toBe('unavailable')
    expect(await status({ ...own, status: 'a_new_status' })).toBeNull()
    expect(await status({ source: 'another_log', scope: 'current_decision_log', status: 'available' })).toBeNull()
  })

  it.each(['ordinary', 'sourceBound', 'searchHistory'])('returns a decode error for a null %s object', async (field) => {
    const answer = keeperMemoryFactsFromLegacy({}, 'atlas')
    answer.data.keeperMemoryFacts[field] = null
    const { fetchImpl } = graphqlAnswer(answer)
    const res = await readKeeperMemoryFacts('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read when the answer holds no facts object', async () => {
    const { fetchImpl } = graphqlAnswer({ data: {} })
    const res = await readKeeperMemoryFacts('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })
})

describe('decodeFactBasis', () => {
  it('reads the four bases the schema names', () => {
    expect(decodeFactBasis({ __typename: 'KeeperMemoryBasisObserved', kind: 'observed' })).toEqual({ kind: 'observed' })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisObservedBoard',
        board: { postId: 'p-100', commentId: 'c-200' },
      }),
    ).toEqual({ kind: 'observed_board', postId: 'p-100', commentId: 'c-200' })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisObservedBoard',
        board: { postId: 'p-100', commentId: null },
      }),
    ).toEqual({ kind: 'observed_board', postId: 'p-100', commentId: null })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisPersonal',
        scope: { connector: 'discord', channelId: '1234' },
        messageIds: ['1', '2'],
      }),
    ).toEqual({ kind: 'personal', scopeLabel: 'discord:#1234', messageIds: ['1', '2'] })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisDerived',
        derivations: [{ ruleId: 'r1', premiseIds: ['sha256:0001'] }, { ruleId: 'r2', premiseIds: [] }],
      }),
    ).toEqual({ kind: 'derived', derivations: [{ ruleId: 'r1', premiseIds: ['sha256:0001'] }] })
  })

  it('says why it could not read a basis instead of showing it as observed', () => {
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisObservedBoard',
        board: { postId: ' ', commentId: null },
      }),
    ).toEqual({ kind: 'unknown', rawKind: 'observed:invalid_board' })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisObservedBoard',
        board: { postId: 'p-100', commentId: '' },
      }),
    ).toEqual({ kind: 'unknown', rawKind: 'observed:invalid_board' })
    expect(
      decodeFactBasis({
        __typename: 'KeeperMemoryBasisPersonal',
        scope: { connector: '', channelId: '1234' },
        messageIds: [],
      }),
    ).toEqual({ kind: 'unknown', rawKind: 'personal:invalid' })
    expect(
      decodeFactBasis({ __typename: 'KeeperMemoryBasisDerived', derivations: [] }),
    ).toEqual({ kind: 'unknown', rawKind: 'derived:empty' })
    expect(decodeFactBasis({ __typename: '%other' })).toEqual({ kind: 'unknown', rawKind: null })
  })
})

describe('decodeFactOrigin', () => {
  it('names the two origins and leaves an origin it does not know unnamed', () => {
    expect(decodeFactOrigin('AUTHORED')).toBe('authored')
    expect(decodeFactOrigin('INJECTED')).toBe('injected')
    expect(decodeFactOrigin('%future added value')).toBeNull()
  })
})
