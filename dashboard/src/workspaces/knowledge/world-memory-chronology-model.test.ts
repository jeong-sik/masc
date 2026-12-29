import { FRAGMENTS_KEY } from 'relay-runtime'
import { describe, expect, it } from 'vitest'
import type {
  WorldMemoryChronologyModel_diff$data, WorldMemoryChronologyModel_diff$key,
} from '../../__generated__/WorldMemoryChronologyModel_diff.graphql'
import { addedEdge, claimChange } from '../../test-support/world-log-graphql'
import type { WorldClaimRow } from './types'
import { buildWorldMemoryChronology, indexWorldMemoryNow } from './world-memory-chronology-model'

type Diff = Omit<WorldMemoryChronologyModel_diff$data, ' $fragmentType'>

/** An answer as the store hands it over: the data of an inline fragment travels inside the reference to it. */
function answered(diff: Pick<Diff, 'changes'> & Partial<Diff>): WorldMemoryChronologyModel_diff$key {
  const data: Diff = {
    observedRev: 30, missingEvidence: 0, retainedFromSeq: null, range: { fromUnix: null, toUnix: null }, ...diff,
  }
  return {
    ' $fragmentSpreads': { WorldMemoryChronologyModel_diff: true },
    [FRAGMENTS_KEY]: { WorldMemoryChronologyModel_diff: data },
  }
}

const visibleClaim: WorldClaimRow = {
  claimId: 'visible-fact',
  claim: 'Current wording',
  stage: 'verified',
  supportingKeepers: [],
  supportCount: 0,
  category: 'review',
  scope: 'workspace',
  facets: [],
  revision: 4,
}

describe('World Memory chronology', () => {
  it('keeps historical wording and matches the memories of the map only by their identity', () => {
    const recordedAt = Date.parse('2026-12-02T14:00:00Z') / 1000
    const chronology = buildWorldMemoryChronology(answered({
      range: { fromUnix: 1795622400.25, toUnix: 1796227200.5 },
      changes: [
        claimChange({
          seq: 2, at: '2026-12-02T08:30:00.125Z', kind: 'ADDED', claimId: 'visible-fact', claim: 'Published wording',
          actor: 'release', summary: 'First release note',
        }),
        claimChange({ seq: 4, at: '2026-12-02T10:10:00Z', claimId: 'another-fact', claim: 'Current wording' }),
        claimChange({
          seq: 7, at: '2026-12-02T12:10:00Z', kind: 'RETRACTED', claimId: 'retired-fact',
          claim: 'Post-retraction representation', previousClaim: 'Last published wording',
        }),
        addedEdge({ seq: 8, at: '2026-12-02T13:00:00Z', fromFactId: 'visible-fact' }),
        { __typename: 'WorldMemoryDiffUpdatedIndex', seq: 9, recordedAt, targetId: 'visible-fact' },
      ],
    }), indexWorldMemoryNow([visibleClaim], [], 30))

    expect(chronology).toMatchObject({ rangeStartSec: 1795622400.25, rangeEndSec: 1796227200.5 })
    expect(chronology.events.map(({ seq }) => seq)).toEqual([9, 8, 7, 4, 2])
    const event = (seq: number) => chronology.events.find((entry) => entry.seq === seq)
    expect(event(2)).toMatchObject({
      kind: 'added', currentClaimId: 'visible-fact', category: 'review',
      claimLabel: 'Published wording', summary: 'First release note', authorKeeper: 'release', timestampSec: 1796200200.125,
    })
    expect(event(4)).toMatchObject({ currentClaimId: null, category: null, claimLabel: 'Current wording' })
    expect(event(7)).toMatchObject({ currentClaimId: null, category: null, claimLabel: 'Last published wording' })
    expect(event(8)).toMatchObject({ currentClaimId: 'visible-fact', category: 'review', authorKeeper: null })
    expect(event(9)).toMatchObject({ currentClaimId: null, category: null, authorKeeper: null })
  })

  it('uses the reader-visible references and dated relationship from the log without joining another read', () => {
    const at = '2026-12-02T10:00:00Z'
    const currentRef = { claimId: 'port', revision: 4, category: 'fact' }
    const endpoints = { toFactId: 'tide', fromClaim: 'Port open', toClaim: 'Low tide', reason: 'Exception' }
    const diff = answered({ changes: [
      claimChange({ seq: 2, at, claimId: 'port', revision: 1, claim: 'Under repair', currentRef }),
      addedEdge({ seq: 3, at, fromFactId: 'port', currentRef, endpoints: { ...endpoints, kind: 'REFINES' } }),
      addedEdge({ seq: 4, at, fromFactId: 'port', currentRef, endpoints: { ...endpoints, kind: 'CONTRADICTS' } }),
      claimChange({ seq: 5, at, claimId: 'another', claim: 'Also open', currentRef }),
      addedEdge({ seq: 6, at, fromFactId: 'old', endpoints: null, currentRef: null }),
    ] })
    const { events } = buildWorldMemoryChronology(diff)
    expect(events.map(row => row.seq)).toEqual([6, 5, 4, 3, 2])
    expect(events[4]).toMatchObject({ revision: 1, claimLabel: 'Under repair', currentClaimId: 'port', currentRevision: 4 })
    expect(events[3]?.relation).toEqual({
      kind: 'refines', sourceTitle: 'Low tide', resultTitle: 'Port open', reason: 'Exception',
    })
    expect(events[2]?.relation).toMatchObject({ kind: 'contradicts', sourceTitle: 'Port open', resultTitle: 'Low tide' })
    expect(events[1]?.currentClaimId).toBeNull()
    expect(events[0]?.relation).toBeUndefined()
    expect(events[0]?.currentClaimId).toBeNull()
  })

  it('orders changes of one moment by their numbers', () => {
    const at = '2026-12-02T10:00:00.124567Z'
    const chronology = buildWorldMemoryChronology(answered({
      changes: [
        claimChange({ seq: 5, at, claimId: 'a', claim: 'Recorded first' }),
        claimChange({ seq: 7, at, claimId: 'b', claim: 'Recorded last' }),
        claimChange({ seq: 6, at: '2026-12-02T11:00:00Z', claimId: 'c', claim: 'Recorded an hour later' }),
      ],
    }), indexWorldMemoryNow([], [], 30))
    expect(chronology.events.map(({ seq }) => seq)).toEqual([6, 7, 5])
  })

  it('tells of a relation only what the map has under the same number, and takes its date from the log', () => {
    const edge = {
      fromFactId: 'visible-fact', toFactId: 'source', kind: 'refines' as const, reason: 'Recorded verification',
      createdSeq: 20 ,
    }
    const endpoints = { toFactId: 'source', fromClaim: 'Recorded finding', toClaim: 'Recorded source' }
    const diff = answered({
      changes: [
        addedEdge({ seq: 20, at: '2026-12-02T14:00:00Z', fromFactId: 'visible-fact', endpoints }),
        addedEdge({ seq: 21, at: '2026-12-02T14:00:01Z', fromFactId: 'source', endpoints }),
        addedEdge({ seq: 22, at: '2026-12-02T14:00:02Z', fromFactId: 'visible-fact', endpoints }),
        addedEdge({ seq: 23, at: '2026-12-02T14:00:03Z', fromFactId: 'visible-fact' }),
        addedEdge({ seq: 24, at: '2026-12-02T14:00:04Z', fromFactId: 'visible-fact',
          endpoints: { ...endpoints, toFactId: 'other' } }),
        addedEdge({ seq: 25, at: '2026-12-02T14:00:05Z', fromFactId: 'visible-fact', endpoints }),
      ],
    })
    const now = indexWorldMemoryNow(
      [visibleClaim, { ...visibleClaim, claimId: 'source', claim: 'Source wording' }],
      [edge, { ...edge, createdSeq: 21 }, { ...edge, createdSeq: 23 }, { ...edge, createdSeq: 24 },
        { ...edge, kind: 'contradicts', createdSeq: 25 }],
      30,
    )
    const { events } = buildWorldMemoryChronology(diff, now)
    const event = (seq: number) => events.find((entry) => entry.seq === seq)
    expect(event(20)).toMatchObject({
      kind: 'edge_added',
      timestampSec: Date.parse('2026-12-02T14:00:00Z') / 1000,
      relation: { kind: 'refines', sourceTitle: 'Recorded source', resultTitle: 'Recorded finding', reason: 'Recorded verification' },
    })
    expect(event(21)?.relation).toBeUndefined()
    expect(event(22)?.relation).toBeUndefined()
    expect(event(23)?.relation).toBeUndefined()
    expect(event(24)?.relation).toBeUndefined()
    expect(event(25)?.relation).toMatchObject({
      kind: 'contradicts', sourceTitle: 'Recorded finding', resultTitle: 'Recorded source',
    })
    const stale = buildWorldMemoryChronology(diff, { ...now, observedRev: 31 })
    expect(stale.events.every(row => row.relation === undefined)).toBe(true)
  })
})
