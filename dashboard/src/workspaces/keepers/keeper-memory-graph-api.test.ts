import { describe, expect, it } from 'vitest'
import {
  decodeFactBasis,
  decodeFactOrigin,
  decodeKeeperMemoryFactsGraph,
  decodeKeeperMemoryInternalsLive,
  decodeKeeperMemoryJournalGraph,
} from './keeper-memory-graph-api'

describe('keeper-memory-graph-api strict decoders', () => {
  it('distinguishes an observed revision from fallbacks used for display', () => {
    const observed = (raw: unknown) => {
      const { ordinary } = decodeKeeperMemoryFactsGraph(raw, 'atlas')
      return ordinary.state === 'present' ? ordinary.observedRevision : undefined
    }
    const ordinary = { present: true, revision: 5, facts: [] }
    expect(observed({ keeper: 'atlas', ordinary })).toBe(5)
    expect(observed({ ordinary })).toBeUndefined()
    for (const changed of [{ revision: null }, { revision: '5' }, { revision: 4.5 }, { facts: null }, { facts: [{}] }]) {
      expect(observed({ keeper: 'atlas', ordinary: { ...ordinary, ...changed } })).toBeUndefined()
    }
  })

  it('decodes full fact basis, origin, merged_from, and events without dropping fields', () => {
    const decoded = decodeKeeperMemoryFactsGraph(
      {
        keeper: 'atlas',
        ordinary: {
          present: true,
          revision: 48,
          snapshot_sha256: 'abc',
          updated_at: 1_794_700_000,
          facts: [
            {
              memory_id: 'sha256:1111',
              claim: 'Derived rule',
              category: 'constraint',
              origin: { kind: 'librarian' },
              first_seen: 100,
              last_seen: 200,
              basis: {
                kind: 'derived',
                derivations: [{ rule_id: 'r1', premise_ids: ['sha256:0001'] }],
              },
              merged_from: ['sha256:a1', 'sha256:a2'],
              events: {
                retrieved_count: 6,
                revised_from: ['sha256:0000'],
                retracted_count: 0,
              },
            },
          ],
          support_invalidations: [
            { memory_id: 'sha256:inv1', claim: 'Broken', missing_premise_ids: ['sha256:gone'] },
          ],
        },
        source_bound: { present: false },
        events_unreadable_lines: 0,
        events_read_error: null,
      },
      'atlas',
    )

    expect(decoded.ordinary.state).toBe('present')
    if (decoded.ordinary.state === 'present') {
      const f = decoded.ordinary.facts[0]!
      expect(f.origin).toBe('librarian')
      expect(f.basis.kind).toBe('derived')
      expect(f.merged_from).toEqual(['sha256:a1', 'sha256:a2'])
      expect(f.retrieved_count).toBe(6)
      expect(f.revised_from).toEqual(['sha256:0000'])
      expect(decoded.ordinary.support_invalidations).toHaveLength(1)
    }
  })

  it('decodes live compaction observations_count and pending_molt_categories', () => {
    const live = decodeKeeperMemoryInternalsLive(
      {
        keeper: 'atlas',
        compaction: {
          present: true,
          epoch_count: 7,
          archived_turns_count: 142,
          anchor_bytes: 18000,
          latest_epoch_id: 7,
          observations_count: 39,
          covers_through_turn: 'turn-0142',
          archived_epochs_through: 6,
          read_error: null,
        },
        canonical_turns: { present: true, turn_count: 164, history_resets_count: 0 },
        memory_digest: { present: true, revision: 48, bytes: 4120, fact_count: 6, derived_count: 2 },
        librarian_molt: {
          writer_kind: 'writer',
          writer_state: 'open',
          pending_molt: null,
          pending_molt_categories: ['constraint', 'validated_approach'],
          available_acts: ['resume'],
        },
      },
      'atlas',
    )

    expect(live.compaction.observations_count).toBe(39)
    expect(live.compaction.covers_through_turn).toBe('turn-0142')
    expect(live.librarian_molt.pending_molt_categories).toEqual(['constraint', 'validated_approach'])
  })

  it('rejects journal data naming a different keeper', () => {
    expect(() => decodeKeeperMemoryJournalGraph({ keeper: 'another', entries: [] }, 'test')).toThrow()
  })

  it('decodes journal activity before/after arrays, category lookup, and drops unknown kinds explicitly', () => {
    const journal = decodeKeeperMemoryJournalGraph(
      {
        keeper: 'atlas',
        returned: 1,
        undecodable_lines: 0,
        entries: [
          {
            structural_id: 'j-1',
            ok: true,
            revision: 45,
            source: { kind: 'librarian' },
            change: {
              added: [{ memory_id: 'sha256:1111', category: 'validated_approach', claim: 'Merged' }],
              removed: [],
              retained: 4,
              invalidated: [],
            },
          },
        ],
        activity: {
          events: [
            {
              identity: 'ev-1',
              recorded_at: 1_794_680_000,
              revision: 45,
              kind: 'absorbed',
              before: [{ memory_id: 'sha256:a1', claim: 'Raw A' }],
              after: [{ memory_id: 'sha256:1111', claim: 'Merged' }],
              reason: 'Combined notes',
            },
            {
              identity: 'ev-bad',
              recorded_at: 1_794_680_100,
              revision: 45,
              kind: 'made_up_kind',
              before: [],
              after: [],
            },
          ],
          notes: ['partial history'],
        },
      },
      'atlas',
    )

    expect(journal.factCategories.get('sha256:1111')).toBe('validated_approach')
    expect(journal.activity?.events).toHaveLength(1)
    expect(journal.activity?.events[0]!.before).toHaveLength(1)
    expect(journal.activity?.events[0]!.after).toHaveLength(1)
    expect(journal.activity?.dropped_unknown_events).toBe(1)
  })

  it('strictly decodes live server basis wire shapes (observed, observed+board, personal, derived) and never defaults unknown to observed', () => {
    expect(decodeFactBasis({ kind: 'observed' })).toEqual({ kind: 'observed' })
    expect(
      decodeFactBasis({ kind: 'observed', board: { post_id: 'p-100', comment_id: 'c-200' } }),
    ).toEqual({ kind: 'observed_board', postId: 'p-100', commentId: 'c-200' })
    expect(
      decodeFactBasis({ kind: 'observed', board: { post_id: '' } }),
    ).toEqual({ kind: 'unknown', rawKind: 'observed:invalid_board' })
    expect(
      decodeFactBasis({
        kind: 'personal',
        scope: {
          account: { kind: 'discord', id: 'u-1' },
          destination: { kind: 'discord', channel_id: 'ch-42', guild_id: 'g-1' },
        },
        message_ids: ['msg-1', 'msg-2'],
      }),
    ).toEqual({
      kind: 'personal',
      scopeLabel: 'discord:#ch-42',
      messageIds: ['msg-1', 'msg-2'],
    })
    expect(decodeFactBasis({ kind: 'future_basis_v2' })).toEqual({
      kind: 'unknown',
      rawKind: 'future_basis_v2',
    })
    expect(decodeFactBasis(null)).toEqual({ kind: 'unknown', rawKind: null })
    expect(decodeFactOrigin(undefined)).toBeNull()
    expect(decodeFactOrigin({ kind: 'librarian' })).toBe('librarian')
  })
})
