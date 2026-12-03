import type { WorldEdgeKind, WorldMemoryEdge } from './memory-graph-model'
import type { indexWorldMemoryParticipation } from './world-memory-participation'

interface RelationEvidence {
  readonly reason: string
  readonly createdSeq: number | null
  readonly recordedFactId: string
}

type KeeperRelation =
  | {
    readonly kind: 'directed'
    readonly relation: Exclude<WorldEdgeKind, 'contradicts'>
    readonly sourceClaimId: string
    readonly resultClaimId: string
  }
  | {
    readonly kind: 'conflict'
    readonly leftClaimId: string
    readonly rightClaimId: string
  }

export type WorldMemoryKeeperRelation = RelationEvidence & KeeperRelation

export interface WorldMemoryKeeperEvidence {
  readonly sharedClaimIds: readonly string[]
  readonly relations: readonly WorldMemoryKeeperRelation[]
}

/** Project evidence for one selected pair from the published World Memory snapshot. */
export function projectWorldMemoryKeeperEvidence(
  participation: ReturnType<typeof indexWorldMemoryParticipation>,
  edges: readonly WorldMemoryEdge[],
  [firstKeeperId, secondKeeperId]: readonly [string, string],
  visibleClaimIds?: ReadonlySet<string>,
): WorldMemoryKeeperEvidence {
  const first = participation.byKeeper.get(firstKeeperId)
  const second = participation.byKeeper.get(secondKeeperId)
  if (!first || !second || firstKeeperId === secondKeeperId) return { sharedClaimIds: [], relations: [] }

  const [fewerClaims, moreClaims] = first.size <= second.size ? [first, second] : [second, first]
  const visible = (id: string) => visibleClaimIds === undefined || visibleClaimIds.has(id)
  const sharedClaimIds = [...fewerClaims].filter((id) => moreClaims.has(id) && visible(id))
  const relations: WorldMemoryKeeperRelation[] = []
  const seen = new Set<string>()
  for (const { fromFactId, toFactId, kind, reason, createdSeq } of edges) {
    if (fromFactId === toFactId || !visible(fromFactId) || !visible(toFactId)) continue
    const connectsPair = (first.has(fromFactId) && second.has(toFactId))
      || (second.has(fromFactId) && first.has(toFactId))
    if (!connectsPair) continue

    let relation: KeeperRelation
    if (kind === 'contradicts') {
      const [leftClaimId, rightClaimId] = fromFactId < toFactId ? [fromFactId, toFactId] : [toFactId, fromFactId]
      relation = { kind: 'conflict', leftClaimId, rightClaimId }
    } else {
      // The wire points from the resulting claim to its recorded source.
      relation = { kind: 'directed', relation: kind, sourceClaimId: toFactId, resultClaimId: fromFactId }
    }
    const record = { ...relation, reason, createdSeq }
    const key = JSON.stringify(record)
    if (seen.has(key)) continue
    seen.add(key)
    relations.push({ ...record, recordedFactId: fromFactId })
  }

  return { sharedClaimIds, relations }
}
