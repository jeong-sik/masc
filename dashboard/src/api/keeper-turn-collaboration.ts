import { graphql } from 'relay-runtime'
import type { KeeperTurnCollaborationQuery } from '../__generated__/KeeperTurnCollaborationQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { canonicalTurnRef } from '../keeper-delivery-provenance'

const query = graphql`
  query KeeperTurnCollaborationQuery($keeper: String!, $turn: String!, $followApproval: Boolean!) {
    keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {
      partial
      approvalHandoff @include(if: $followApproval) {
        pending
        turns { turnRef openedAt closedAt }
      }
      branches {
        relation
        peer
        operationRef
        state
        createdAt
        startedAt
        settledAt
        execution { turnRef openedAt closedAt }
        returns { turnRef openedAt closedAt }
      }
    }
  }
`

export type Collaboration = NonNullable<KeeperTurnCollaborationQuery['response']['keeperTurnCollaboration']>
export type CollaborationBranch = Collaboration['branches'][number]
type Window = NonNullable<CollaborationBranch['execution']>

function validSpan(span: Window) {
  return !!span.turnRef?.trim() && Number.isFinite(span.openedAt) && Number.isFinite(span.closedAt)
}

export async function fetchTurnCollaboration(
  keeper: string, turn: string, signal: AbortSignal, followApproval = false,
): Promise<Collaboration | null> {
  const result = await fetchRelaySnapshot<KeeperTurnCollaborationQuery>(query, { keeper, turn, followApproval }, {
    signal, privateVariables: true,
  })
  if (!result.ok) return null
  const answer = result.value.keeperTurnCollaboration
  if (!answer || typeof answer.partial !== 'boolean' || !Array.isArray(answer.branches)) return null
  const handoff = answer.approvalHandoff
  if (handoff != null) {
    if (!followApproval || typeof handoff.pending !== 'boolean' || !Array.isArray(handoff.turns)) return null
    const visited = new Set([turn])
    for (const hit of handoff.turns) {
      if (!canonicalTurnRef(hit?.turnRef) || !validSpan(hit) || visited.has(hit.turnRef)) return null
      visited.add(hit.turnRef)
    }
  }
  const seen = new Set<string>()
  for (const edge of answer.branches) {
    const key = JSON.stringify([edge.relation, edge.peer, edge.operationRef])
    if (!edge.peer?.trim() || !/^[a-f0-9]{64}$/.test(edge.operationRef) || seen.has(key)
      || !['RECEIVED', 'DISPATCHED'].includes(edge.relation)
      || !['QUEUED', 'RUNNING', 'SUCCEEDED', 'FAILED', 'CANCELLED', 'UNKNOWN'].includes(edge.state)
      || [edge.createdAt, edge.startedAt, edge.settledAt].some(at => at != null && !Number.isFinite(at))
      || edge.execution && !validSpan(edge.execution)
      || !Array.isArray(edge.returns) || !edge.returns.every(validSpan)
      || (edge.relation === 'RECEIVED' && edge.returns.length > 0)) return null
    seen.add(key)
  }
  return answer
}
