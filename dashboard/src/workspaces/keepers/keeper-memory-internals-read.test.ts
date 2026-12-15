import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeeperMemoryInternalsGqlUrl,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryVariables,
} from '../../test-support/keeper-memory-graphql'
import { readKeeperMemoryInternals } from './keeper-memory-internals-read'

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readKeeperMemoryInternals', () => {
  it('asks Query.keeperMemoryOsInternals for the Keeper it names', async () => {
    const { fetchImpl, urls } = graphqlAnswer(keeperMemoryInternalsFromLegacy({}, 'atlas'))
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isKeeperMemoryInternalsGqlUrl(urls[0]!)).toBe(true)
    expect(keeperMemoryVariables(urls[0]!)).toEqual({ keeper: 'atlas' })
  })

  it('keeps the live compaction, turn, digest and molt fields the Memory tab shows', async () => {
    const { fetchImpl } = graphqlAnswer(
      keeperMemoryInternalsFromLegacy(
        {
          compaction: {
            present: true,
            epoch_count: 3,
            archived_turns_count: 40,
            anchor_bytes: 2048,
            latest_epoch_id: 7,
            observations_count: 12,
            covers_through_turn: 'trace#88',
            archived_epochs_through: 2,
            read_error: null,
          },
          canonical_turns: {
            present: true,
            turn_count: 90,
            latest_turn_id: 'trace#90',
            compaction_watermark_seq: 88,
            compaction_watermark_epoch: 7,
            history_resets_count: 1,
            read_error: null,
          },
          memory_digest: { present: true, revision: 48, digest_sha256: 'abc', bytes: 4096, fact_count: 21, derived_count: 4 },
          librarian_molt: {
            writer_kind: 'librarian',
            writer_state: 'pending_molt',
            pending_molt: { reason: 'compaction', categories: ['constraint'] },
            pending_molt_categories: ['constraint'],
            available_acts: ['resume', 'skip_item'],
          },
        },
        'atlas',
      ),
    )
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toEqual({
      keeper: 'atlas',
      compaction: {
        present: true,
        epoch_count: 3,
        archived_turns_count: 40,
        anchor_bytes: 2048,
        latest_epoch_id: 7,
        observations_count: 12,
        covers_through_turn: 'trace#88',
        archived_epochs_through: 2,
        read_error: null,
      },
      canonical_turns: {
        present: true,
        turn_count: 90,
        latest_turn_id: 'trace#90',
        compaction_watermark_seq: 88,
        compaction_watermark_epoch: 7,
        history_resets_count: 1,
        read_error: null,
      },
      memory_digest: { present: true, revision: 48, digest_sha256: 'abc', bytes: 4096, fact_count: 21, derived_count: 4 },
      librarian_molt: {
        writer_kind: 'librarian',
        writer_state: 'pending_molt',
        pending_molt: { reason: 'compaction', categories: ['constraint'] },
        pending_molt_categories: ['constraint'],
        available_acts: ['resume', 'skip_item'],
      },
    })
  })

  it('reads a Keeper with nothing stored as absent parts with no pending molt', async () => {
    const { fetchImpl } = graphqlAnswer(keeperMemoryInternalsFromLegacy({}, 'atlas'))
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.compaction.present).toBe(false)
    expect(res.value.canonical_turns.present).toBe(false)
    expect(res.value.memory_digest.present).toBe(false)
    expect(res.value.librarian_molt.pending_molt).toBeNull()
    expect(res.value.librarian_molt.available_acts).toEqual([])
  })

  it('fails the read when the pending molt is not JSON', async () => {
    const answer = keeperMemoryInternalsFromLegacy({}, 'atlas')
    const molt = answer.data.keeperMemoryOsInternals.librarianMolt as Record<string, unknown>
    molt.pendingMoltJson = '{not json'
    const { fetchImpl } = graphqlAnswer(answer)
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it.each(['compaction', 'canonicalTurns', 'memoryDigest', 'librarianMolt'])('returns a decode error for a null %s object', async (field) => {
    const answer = keeperMemoryInternalsFromLegacy({}, 'atlas')
    answer.data.keeperMemoryOsInternals[field] = null
    const { fetchImpl } = graphqlAnswer(answer)
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read when the answer holds no internals object', async () => {
    const { fetchImpl } = graphqlAnswer({ data: {} })
    const res = await readKeeperMemoryInternals('atlas', { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })
})
