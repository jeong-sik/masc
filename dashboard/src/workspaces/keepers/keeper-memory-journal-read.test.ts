import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeeperMemoryJournalGqlUrl,
  keeperMemoryJournalFromLegacy,
  keeperMemoryJournalReadError,
  keeperMemoryVariables,
} from '../../test-support/keeper-memory-graphql'
import { readKeeperMemoryJournal } from './keeper-memory-journal-read'

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

async function readJournal(legacy: Record<string, unknown>, keeper = 'atlas') {
  const { fetchImpl } = graphqlAnswer(keeperMemoryJournalFromLegacy(legacy, keeper))
  return readKeeperMemoryJournal(keeper, 150, { fetchImpl })
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readKeeperMemoryJournal', () => {
  it('asks Query.keeperMemoryJournal for the limit and the activity events', async () => {
    const { fetchImpl, urls } = graphqlAnswer(keeperMemoryJournalFromLegacy({ entries: [] }, 'atlas'))
    const res = await readKeeperMemoryJournal('atlas', 150, { fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isKeeperMemoryJournalGqlUrl(urls[0]!)).toBe(true)
    expect(keeperMemoryVariables(urls[0]!)).toEqual({ keeper: 'atlas', limit: 150, includeActivity: true })
  })

  it('summarizes a committed pass and keeps an undecodable line with its error', async () => {
    const res = await readJournal({
      returned: 2,
      undecodable_lines: 1,
      entries: [
        {
          structural_id: 'memory:journal:5:atlas:12',
          ok: true,
          recorded_at: 1_794_700_000,
          revision: 48,
          source: { kind: 'explicit_retract' },
          change: {
            added: [{ memory_id: 'sha256:aa', category: 'constraint' }],
            removed: [{ memory_id: 'sha256:bb', category: 'validated_approach' }, { memory_id: 'sha256:cc', category: 'constraint' }],
            retained: 4,
            invalidated: [{}],
          },
        },
        { structural_id: 'memory:journal:5:atlas:11', ok: false, error: 'unknown record version' },
      ],
    })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.returned).toBe(2)
    expect(res.value.undecodable_lines).toBe(1)
    expect(res.value.entries).toEqual([
      {
        structural_id: 'memory:journal:5:atlas:12',
        ok: true,
        recorded_at: 1_794_700_000,
        revision: 48,
        source_kind: 'explicit_retract',
        added: 1,
        removed: 2,
        retained: 4,
        invalidated: 1,
      },
      { structural_id: 'memory:journal:5:atlas:11', ok: false, error: 'unknown record version' },
    ])
    expect(Object.fromEntries(res.value.factCategories)).toEqual({
      'sha256:aa': 'constraint',
      'sha256:bb': 'validated_approach',
      'sha256:cc': 'constraint',
    })
  })

  it('reads activity refs, drops an event of an unknown kind and counts it', async () => {
    const res = await readJournal({
      entries: [],
      activity: {
        events: [
          {
            identity: 'ev-1',
            recorded_at: 500,
            revision: 49,
            kind: 'revised',
            before: [{ memory_id: 'sha256:old', claim: 'Old claim' }],
            after: [{ memory_id: 'sha256:new', claim: '  ' }, { memory_id: ' ', claim: 'no id' }],
            reason: ' sharper wording ',
          },
          { identity: 'ev-2', recorded_at: 501, revision: 50, kind: 'teleported', before: [], after: [], reason: null },
        ],
        notes: [' kept ', ' '],
      },
    })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.activity).toEqual({
      events: [
        {
          identity: 'ev-1',
          recordedAt: 500,
          revision: 49,
          kind: 'revised',
          before: [{ memoryId: 'sha256:old', claim: 'Old claim' }],
          after: [{ memoryId: 'sha256:new', claim: null }],
          reason: 'sharper wording',
        },
      ],
      dropped_unknown_events: 1,
      notes: ['kept'],
    })
  })

  it('has no activity when the answer carries none', async () => {
    const res = await readJournal({ entries: [] })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.activity).toBeNull()
  })

  it('fails the read for a Keeper the answer does not name', async () => {
    const { fetchImpl } = graphqlAnswer(keeperMemoryJournalFromLegacy({ entries: [] }, 'another'))
    const res = await readKeeperMemoryJournal('atlas', 150, { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read for an entry source it does not know instead of hiding the pass', async () => {
    const res = await readJournal({
      entries: [{ structural_id: 'j:1', ok: true, source: { kind: 'a_new_source' }, change: {} }],
    })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('reports a journal that exists and cannot be read as a server error with the cause', async () => {
    const { fetchImpl } = graphqlAnswer(keeperMemoryJournalReadError('journal.jsonl: permission denied', 'atlas'))
    const res = await readKeeperMemoryJournal('atlas', 150, { fetchImpl })
    expect(res).toMatchObject({
      ok: false,
      error: { kind: 'server', status: 500, code: 'memory_journal_read_failed', message: 'journal.jsonl: permission denied', retryable: true },
    })
  })

  it.each([{ entries: null }, { entries: [null] }])('returns a decode error for malformed journal entries %j', async ({ entries }) => {
    const answer = keeperMemoryJournalFromLegacy({}, 'atlas')
    answer.data.keeperMemoryJournal.entries = entries
    const { fetchImpl } = graphqlAnswer(answer)
    const res = await readKeeperMemoryJournal('atlas', 150, { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })

  it('fails the read when the answer holds no journal', async () => {
    const { fetchImpl } = graphqlAnswer({ data: {} })
    const res = await readKeeperMemoryJournal('atlas', 150, { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode', code: 'decode_failed' } })
  })
})
