import { describe, expect, it } from 'vitest'
import type { WorldEdgeKind, WorldMemoryEdge } from './memory-graph-model'
import type { WorldClaimRow } from './types'
import { projectWorldMemoryKeeperEvidence } from './world-memory-keeper-evidence'
import { indexWorldMemoryParticipation } from './world-memory-participation'

function claim(claimId: string, supportingKeepers: readonly string[], extra: Partial<WorldClaimRow> = {}): WorldClaimRow {
  return {
    claimId, claim: claimId, supportingKeepers, supportCount: supportingKeepers.length,
    stage: 'canonical', category: 'fact', scope: 'workspace', facets: [], revision: 1, hasSourceBound: false,
    ...extra,
  }
}

function edge(fromFactId: string, toFactId: string, kind: WorldEdgeKind, createdSeq = 5, reason = 'Recorded reason'): WorldMemoryEdge {
  return { fromFactId, toFactId, kind, reason, createdSeq, createdAt: null, actor: null }
}

describe('World Memory Keeper evidence', () => {
  it('finds exact shared claims without inferring links or participants from claim contents', () => {
    const participation = indexWorldMemoryParticipation([
      claim('wf-shared', ['atlas', 'beta', 'atlas', 'gamma']),
      claim('wf-shared', ['beta']),
      claim('wf-atlas', ['atlas'], { claim: 'I heard from beta', facets: ['same-facet'] }),
      claim('wf-beta', [], {
        provenance: { kind: 'proposed_by', keeperId: 'beta', sourceFactIds: ['private-source'] },
        facets: ['same-facet'],
      }),
      claim('wf-synthesis', ['atlas'], {
        provenance: { kind: 'cross_keeper_synthesized', sourceWorldFactIds: ['wf-beta'] },
      }),
    ])

    expect(participation.byKeeper.get('beta')).toEqual(new Set(['wf-shared', 'wf-beta']))
    expect(projectWorldMemoryKeeperEvidence(participation, [], ['atlas', 'beta'])).toEqual({
      sharedClaimIds: ['wf-shared'], relations: [],
    })
    expect(projectWorldMemoryKeeperEvidence(participation, [], ['atlas', 'atlas'])).toEqual({ sharedClaimIds: [], relations: [] })
    expect(projectWorldMemoryKeeperEvidence(participation, [], ['atlas', 'unknown'])).toEqual({ sharedClaimIds: [], relations: [] })
  })

  it('keeps public edge directions on the claims and projects contradictions symmetrically', () => {
    const participation = indexWorldMemoryParticipation([
      claim('wf-source', ['atlas']), claim('wf-result', ['beta']),
    ])
    const edges = [
      edge('wf-result', 'wf-source', 'refines', 4),
      edge('wf-result', 'wf-source', 'synthesizes_from', 8),
      edge('wf-source', 'wf-result', 'supersedes', 10),
      edge('wf-source', 'wf-result', 'contradicts', 11),
      edge('wf-result', 'wf-source', 'contradicts', 11),
      edge('wf-result', 'wf-source', 'contradicts', 12, 'A separate reason'),
    ]

    const result = projectWorldMemoryKeeperEvidence(participation, edges, ['atlas', 'beta'])
    expect(result).toEqual({
      sharedClaimIds: [],
      relations: [
        { kind: 'directed', relation: 'refines', sourceClaimId: 'wf-source', resultClaimId: 'wf-result', reason: 'Recorded reason', createdSeq: 4, recordedFactId: 'wf-result' },
        { kind: 'directed', relation: 'synthesizes_from', sourceClaimId: 'wf-source', resultClaimId: 'wf-result', reason: 'Recorded reason', createdSeq: 8, recordedFactId: 'wf-result' },
        { kind: 'directed', relation: 'supersedes', sourceClaimId: 'wf-result', resultClaimId: 'wf-source', reason: 'Recorded reason', createdSeq: 10, recordedFactId: 'wf-source' },
        { kind: 'conflict', leftClaimId: 'wf-result', rightClaimId: 'wf-source', reason: 'Recorded reason', createdSeq: 11, recordedFactId: 'wf-source' },
        { kind: 'conflict', leftClaimId: 'wf-result', rightClaimId: 'wf-source', reason: 'A separate reason', createdSeq: 12, recordedFactId: 'wf-result' },
      ],
    })
    expect(projectWorldMemoryKeeperEvidence(participation, edges, ['beta', 'atlas'])).toEqual(result)
  })

  it('includes a public shared-endpoint record once and omits edges outside the visible pair', () => {
    const participation = indexWorldMemoryParticipation([
      claim('wf-a', ['atlas', 'beta']), claim('wf-b', ['atlas', 'beta']), claim('wf-unrelated', ['gamma']),
    ])
    const edges = [
      edge('wf-b', 'wf-a', 'refines'),
      edge('wf-unrelated', 'wf-a', 'refines'),
      edge('wf-hidden', 'wf-b', 'refines'),
      edge('wf-a', 'wf-a', 'refines'),
    ]

    const result = projectWorldMemoryKeeperEvidence(participation, edges, ['atlas', 'beta'])
    expect(result.sharedClaimIds).toEqual(['wf-a', 'wf-b'])
    expect(result.relations).toHaveLength(1)
    expect(projectWorldMemoryKeeperEvidence(participation, edges, ['atlas', 'beta'], new Set(['wf-a']))).toEqual({
      sharedClaimIds: ['wf-a'], relations: [],
    })
  })
})
