import type { DashboardGateDecisionRoute } from '../__generated__/DashboardGateQuery.graphql'
import { canManageWorkspaceContent, canWriteWorkspaceContent, type AuthSession } from '../core/auth'

export type GateDecisionRoute = DashboardGateDecisionRoute | null

/** The server chooses the route from the pending entry and current viewer.
 * A missing or unknown route leaves both buttons locked. */
export function decodeGateDecisionRoute(value: unknown): GateDecisionRoute {
  return value === 'DASHBOARD_GATE' || value === 'KEEPER_REVIEW' ? value : null
}

export const gateResolvePath = '/api/v1/dashboard/gate/resolve'
const keeperReviewPath = '/api/v1/keepers/patchbay-review'
export type GateDecisionPath = typeof gateResolvePath | typeof keeperReviewPath

export function gateDecisionPath(route: GateDecisionRoute, session: AuthSession): GateDecisionPath | null {
  switch (route) {
    case 'KEEPER_REVIEW': return canWriteWorkspaceContent(session) ? keeperReviewPath : null
    case 'DASHBOARD_GATE': return canManageWorkspaceContent(session) ? gateResolvePath : null
    case null: return null
    default: {
      const unknownRoute: '%future added value' = route
      void unknownRoute
      return null
    }
  }
}
