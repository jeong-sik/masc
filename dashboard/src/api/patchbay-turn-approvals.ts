/** A turn can receive several events. Gate evidence belongs to the turn,
 * never to the newest decision of the Keeper or to a particular cable. */
import { graphql } from 'relay-runtime'
import type { PatchbayTurnApprovalsQuery } from '../__generated__/PatchbayTurnApprovalsQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { decodeTurnHistory, type PassageTurnHistory } from '../patchbay/cable-passages'
import type { ApprovalQueuePhase, GateDecisionSource } from '../types/gate'
import { mapRelayApprovalQueuePhase, mapRelayDecisionKind, mapRelayDecisionSource } from './dashboard-gate-read'

// The server scopes both reads before pagination. The browser still
// verifies each witness and keeps the turn identity out of the URL.
const query = graphql`
  query PatchbayTurnApprovalsQuery($turn: DashboardGateTurnInput!) {
    dashboardGate(forTurn: $turn) {
      approvalQueue {
        __typename
        ... on DashboardGateApprovalQueueReady {
          items {
            approvalId
            keeperName
            origin { turnRef }
            toolName
            heldTool
            requestedAt
            phase
            waitsForPerson
          }
        }
      }
      recentResolved {
        __typename
        ... on DashboardGateRecentResolvedReady {
          items {
            approvalId
            keeperName
            turnRef
            toolName
            heldTool
            resolvedAt
            approvalRef
            recentSteps { kind at }
            decisionKind
            decisionSource
            continuationHistory {
              boundary
              runningSince
              runningRef
              attempts { turnRef openedAt closedAt callsUntil outcome }
            }
          }
          page { windowMinutes truncated scanExhausted }
        }
      }
    }
  }
`

export type ApprovalStep = {
  readonly kind: 'REQUESTED' | 'CONSUMED' | 'CLOSED_UNUSED' | 'ALLOWED'
  readonly at: number
}

export type TurnApproval = {
  readonly id: string
  readonly tool: string
  readonly at: number
} & (
  | { readonly kind: 'pending'; readonly phase: ApprovalQueuePhase; readonly person: boolean }
  | { readonly kind: 'decided'; readonly decision: 'approve' | 'reject'; readonly source: GateDecisionSource
      readonly continuation: PassageTurnHistory | null
      readonly approvalRef?: string
      readonly steps?: readonly ApprovalStep[] | null }
)

export interface TurnApprovals {
  readonly rows: readonly TurnApproval[]
  readonly queueRead: boolean
  readonly windowMinutes: number | null
  readonly partial: boolean
}

export async function readTurnApprovals(keeper: string, ref: string, signal: AbortSignal): Promise<TurnApprovals | null> {
  const result = await fetchRelaySnapshot<PatchbayTurnApprovalsQuery>(query,
    { turn: { keeperName: keeper, turnRef: ref } }, { signal, privateVariables: true })
  if (!result.ok) return null
  const { approvalQueue, recentResolved } = result.value.dashboardGate
  const rows = new Map<string, TurnApproval>()
  let partial = false
  const queueRead = approvalQueue.__typename === 'DashboardGateApprovalQueueReady'
  if (queueRead) {
    for (const item of approvalQueue.items) {
      if (item.keeperName !== keeper) continue
      if (!item.origin.turnRef) { partial = true; continue }
      if (item.origin.turnRef !== ref) continue
      const phase = mapRelayApprovalQueuePhase(item.phase)
      const tool = item.heldTool ?? item.toolName
      if (!phase || !item.approvalId || !tool || !Number.isFinite(item.requestedAt)) { partial = true; continue }
      rows.set(item.approvalId, { kind: 'pending', id: item.approvalId, tool, at: item.requestedAt,
        phase, person: item.waitsForPerson })
    }
  }
  let windowMinutes = null
  if (recentResolved.__typename === 'DashboardGateRecentResolvedReady') {
    const { page } = recentResolved
    windowMinutes = page.windowMinutes
    partial ||= page.truncated || page.scanExhausted
    for (const item of recentResolved.items) {
      if (item.keeperName !== keeper) continue
      if (!item.turnRef) { partial = true; continue }
      if (item.turnRef !== ref) continue
      // The queue can have been sampled just before this decision.
      rows.delete(item.approvalId)
      const decision = mapRelayDecisionKind(item.decisionKind)
      const source = mapRelayDecisionSource(item.decisionSource)
      const tool = item.heldTool ?? item.toolName
      if (!decision || !source || !item.approvalId || !tool || !Number.isFinite(item.resolvedAt)) { partial = true; continue }
      const decoded = item.continuationHistory && decodeTurnHistory(keeper, false, item.continuationHistory)
      const continuation = decoded?.ok && !decoded.value.attempts.some(turn => turn.ref === ref) ? decoded.value : null
      const steps: ApprovalStep[] = []
      let valid = item.recentSteps != null
      for (const { kind, at } of item.recentSteps ?? []) {
        if (kind === '%future added value' || !Number.isFinite(at)) { valid = false; break }
        steps.push({ kind, at })
      }
      const approvalRef = /^[a-f0-9]{64}$/.test(item.approvalRef) ? item.approvalRef : undefined
      rows.set(item.approvalId, { kind: 'decided', id: item.approvalId, tool, at: item.resolvedAt,
        decision, source, continuation, approvalRef, steps: valid ? steps : null })
    }
  }
  return { rows: [...rows.values()], queueRead, windowMinutes, partial }
}
