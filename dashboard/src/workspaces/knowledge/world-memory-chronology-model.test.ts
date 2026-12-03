import { describe, expect, it } from 'vitest'
import { decodeWorldDiff, type WorldClaimRow } from './types'
import { buildWorldMemoryChronology, findDatedWorldMemoryRelation } from './world-memory-chronology-model'

function decode(raw: unknown) {
  const decoded = decodeWorldDiff(raw)
  if (!decoded.ok) throw new Error('Expected a World Diff fixture')
  return decoded.value
}

const visibleClaim: WorldClaimRow = {
  claimId: 'visible-fact',
  claim: 'Current wording',
  stage: 'verified',
  supportingKeepers: [],
  supportCount: 0,
  hasSourceBound: false,
  category: 'review',
  scope: 'workspace',
  facets: [],
  revision: 4,
}

describe('World Memory chronology', () => {
  it('keeps historical wording and matches current graph claims only by the recorded identity', () => {
    const diff = decode({
      range: { window: '7d', from_unix: 1795622400.25, to_unix: 1796227200.5 },
      added: [{
        seq: 2,
        fact_id: 'claim:visible-fact',
        claim_id: 'visible-fact',
        claim_text: 'Published wording',
        author_keeper: 'release',
        ts: 1796202600.125,
        summary: 'First release note',
      }, {
        seq: 1,
        fact_id: 'conflict:visible-fact',
        claim_id: 'visible-fact',
        summary: 'Conflict entry from the ledger',
        recorded_at: '2026-12-02T08:00:00Z',
      }],
      updated: [{
        seq: 4,
        fact_id: 'another-fact',
        claim_text: 'Current wording',
        recorded_at: '2026-12-02T11:10:00+01:00',
      }],
      retracted: [{
        seq: 7,
        fact_id: 'retired-fact',
        claim_text: 'Post-retraction representation',
        before_text: 'Last published wording',
        recorded_at: '2026-12-02T12:10:00Z',
      }],
      revisions: [
        { rev: 2, fact_id: 'claim:visible-fact', op: 'added', recorded_at: '2026-12-02T08:30:00Z' },
        { rev: 4, fact_id: 'another-fact', op: 'updated', recorded_at: '2026-12-02T10:10:00Z' },
        { rev: 7, fact_id: 'retired-fact', op: 'retracted', recorded_at: '2026-12-02T12:10:00Z' },
        { rev: 8, fact_id: 'visible-fact', op: 'edge_added', recorded_at: '2026-12-02T13:00:00Z' },
        { rev: 9, fact_id: 'visible-fact', op: 'index_upserted', recorded_at: '2026-12-02T13:45:00Z' },
        { rev: 10, fact_id: 'digest-rev-1', op: 'digest_committed', recorded_at: '2026-12-02T14:00:00Z' },
        { rev: 11, fact_id: 'visible-fact', op: 'unknown', recorded_at: '2026-12-02T15:00:00Z' },
      ],
    })
    const chronology = buildWorldMemoryChronology(diff, [visibleClaim])
    expect(chronology.rangeStartSec).toBe(1795622400.25)
    expect(chronology.rangeEndSec).toBe(1796227200.5)
    expect(chronology.events.map(({ seq }) => seq)).toEqual([10, 9, 8, 7, 4, 2, 1])
    const event = (seq: number) => chronology.events.find((entry) => entry.seq === seq)
    expect(event(2)).toMatchObject({
      kind: 'added', factId: 'claim:visible-fact', currentClaimId: 'visible-fact', category: 'review',
      claimLabel: 'Published wording', summary: 'First release note', authorKeeper: 'release', timestampSec: 1796202600.125,
    })
    expect(event(4)).toMatchObject({ currentClaimId: null, category: null, claimLabel: 'Current wording' })
    expect(event(7)).toMatchObject({ currentClaimId: null, category: null, claimLabel: 'Last published wording' })
    expect(event(8)).toMatchObject({ currentClaimId: 'visible-fact', category: 'review', authorKeeper: null })
    expect(event(9)).toMatchObject({ currentClaimId: null, category: null, authorKeeper: null })
    expect(event(1)).toMatchObject({ currentClaimId: null, category: null })
  })

  it('sorts real timestamps and sequence ties while keeping unrecorded dates explicitly unknown', () => {
    const diff = decode({
      added: [
        'Only the old wording was recorded',
        { seq: 5, claim_text: 'RFC3339 offset', recorded_at: '2026-12-02T19:00:00.124567+09:00' },
        { seq: 7, claim_text: 'RFC3339 UTC', recorded_at: '2026-12-02T10:00:00.124567Z' },
        { seq: 8, claim_text: 'Date without a time', recorded_at: '2026-12-02' },
        { seq: 9, claim_text: 'Impossible date', recorded_at: '2026-02-30T10:00:00Z' },
        null,
      ],
      updated: [{ seq: 6, claim_text: 'Timezone absent', recorded_at: '2026-12-02T11:20:00' }],
    })
    const chronology = buildWorldMemoryChronology(diff, [])

    expect(chronology).toMatchObject({ rangeStartSec: null, rangeEndSec: null })
    expect(chronology.events.map(({ seq }) => seq)).toEqual([7, 5, 9, 8, 6, null])
    expect(chronology.events.slice(0, 2).map(({ timestampSec }) => timestampSec)).toEqual([
      1796205600.124567, 1796205600.124567,
    ])
    expect(chronology.events.slice(2).every(({ timestampSec }) => timestampSec === null)).toBe(true)
    expect(chronology.events.at(-1)).toMatchObject({
      claimLabel: 'Only the old wording was recorded', factId: null, currentClaimId: null, summary: null,
    })
  })

  it('joins relation details only to the exact typed revision and takes its timestamp from history', () => {
    const diff = decode({
      revisions: [
        { rev: 20, fact_id: 'visible-fact', op: 'edge_added', recorded_at: '2026-12-02T14:00:00Z' },
        { rev: 21, fact_id: 'source', op: 'edge_added', recorded_at: '2026-12-02T14:00:00Z' },
        { rev: 22, fact_id: 'visible-fact', op: 'edge_added', recorded_at: 'bad-date' },
      ],
      updated: [{ seq: 20, fact_id: 'visible-fact', claim_text: 'A separate edit', recorded_at: '2026-12-02T17:00:00Z' }],
    })
    const currentEdge = {
      fromFactId: 'visible-fact', toFactId: 'source', kind: 'refines' as const, reason: 'Recorded verification',
      createdSeq: 20, createdAt: 42, actor: null,
    }
    const claims = [visibleClaim, { ...visibleClaim, claimId: 'source', claim: 'Source wording' }]
    const chronology = buildWorldMemoryChronology(diff, claims,
      [currentEdge, { ...currentEdge, createdSeq: 21 }, { ...currentEdge, createdSeq: 22 }])
    expect(findDatedWorldMemoryRelation(chronology.events, { seq: 20, factId: 'visible-fact' })).toMatchObject({
      kind: 'edge_added',
      timestampSec: Date.parse('2026-12-02T14:00:00Z') / 1000,
      relation: { kind: 'refines', sourceTitle: 'Source wording', resultTitle: 'Current wording', reason: 'Recorded verification' },
    })
    expect(chronology.events.find(({ seq }) => seq === 21)?.relation).toBeUndefined()
    expect(findDatedWorldMemoryRelation(chronology.events, { seq: 21, factId: 'visible-fact' })).toBeUndefined()
    expect(findDatedWorldMemoryRelation(chronology.events, { seq: 22, factId: 'visible-fact' })).toBeUndefined()
  })
})
