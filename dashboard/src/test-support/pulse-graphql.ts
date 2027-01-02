import type { DashboardGateQueueQuery$data } from '../__generated__/DashboardGateQueueQuery.graphql'
import type { InboxGoalsAwaiting_query$data } from '../__generated__/InboxGoalsAwaiting_query.graphql'
import type { KeeperAsksOpenQuery$data } from '../__generated__/KeeperAsksOpenQuery.graphql'
import type { PulseDataBoardPostsQuery$data } from '../__generated__/PulseDataBoardPostsQuery.graphql'
import type { PulseDataKeeperCostsQuery$data } from '../__generated__/PulseDataKeeperCostsQuery.graphql'
import type { RuntimeMetricsReadQuery$data } from '../__generated__/RuntimeMetricsReadQuery.graphql'
import type { PulseDataShellQuery$data } from '../__generated__/PulseDataShellQuery.graphql'
import type { PulseDataWorldMemoryQuery$data } from '../__generated__/PulseDataWorldMemoryQuery.graphql'
import type { PulseGoalsQuery$data } from '../__generated__/PulseGoalsQuery.graphql'
import type { PulseReliabilityScorecardQuery$data } from '../__generated__/PulseReliabilityScorecardQuery.graphql'
import type { pulseTaskLoopDetails_snapshot$data } from '../__generated__/pulseTaskLoopDetails_snapshot.graphql'
import type { pulseTaskLoopPrimary_snapshot$data } from '../__generated__/pulseTaskLoopPrimary_snapshot.graphql'
import type { pulseTaskLoopResult_result$data } from '../__generated__/pulseTaskLoopResult_result.graphql'
import type { ShellVerificationRequestsQuery$data } from '../__generated__/ShellVerificationRequestsQuery.graphql'
import { gqlCandleLedgerReady } from './candle-graphql'
import { graphqlOperation } from './graphql-request'
import { keeperToolApprovalsData } from './keeper-tool-approvals'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from './keepers-graphql'
import { RUNTIME_ACCOUNTS_GQL_OP, runtimeAccountsGqlBody } from './runtime-accounts-graphql'
import { runtimeResolvedGqlBody } from './runtime-resolved-graphql'

// Fragment aliases and ownership markers exist on Relay's reader, not on the wire.
export function completeCoverage(observedTurns: number, targetKeepers = 1) {
  return {
    asOf: 1_795_252_000, windowStart: 1_795_167_000,
    targetKeepers, invalidDeclarations: 0, observedKeepers: targetKeepers,
    completeKeepers: targetKeepers, latestKnownSince: 1_795_166_000, observedTurns,
  }
}

type Loop = Extract<pulseTaskLoopResult_result$data, { __typename: 'TaskLoopSnapshot' }>
type Snapshot = Omit<Loop, ' $fragmentType' | 'primary' | 'details'>
  & Omit<pulseTaskLoopPrimary_snapshot$data, ' $fragmentType'>
  & Omit<pulseTaskLoopDetails_snapshot$data, ' $fragmentType'>

export const QUIET_LOOP = {
  __typename: 'TaskLoopSnapshot',
  windowDays: 1,
  generatedAt: '2026-12-06T00:00:00Z',
  windowStart: '2026-12-05T00:00:00Z',
  windowEnd: '2026-12-06T00:00:00Z',
  approved: 0,
  rejected: 0,
  submitToVerdict: null,
  verdictsWithoutSubmission: 0,
  rejectionToNextMove: null,
  rejectionToResubmission: null,
  afterRejection: { resubmitted: 0, released: 0, cancelled: 0, completed: 0, unanswered: 0 },
  unreadableRows: 0,
} satisfies Snapshot

/** Answer the background reads a Pulse test does not override. Explicit
 * errors and nonempty rows belong to the individual test. */
export function quietPulseResponse(input: RequestInfo | URL, init?: RequestInit): Response {
  const data = <T>(fields: T) => Response.json({ data: fields })
  if (String(input) === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
  const operation = graphqlOperation(input, init)
  switch (operation) {
    case 'PulseDataKeepersQuery':
    case 'KeeperRosterRelayQuery':
      return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [] }))
    case 'KeeperTurnsRelayQuery':
      return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
    case RUNTIME_ACCOUNTS_GQL_OP:
      return Response.json(runtimeAccountsGqlBody([]))
    case 'RuntimeResolvedQuery':
      return Response.json(runtimeResolvedGqlBody())
    case 'PulseCandleLedgerQuery':
      return data(gqlCandleLedgerReady())
    case 'PulseDataBoardPostsQuery':
      return data<PulseDataBoardPostsQuery$data>({ boardPosts: { edges: [], unreadableSources: [] } })
    case 'PulseDataKeeperCostsQuery':
      return data<PulseDataKeeperCostsQuery$data>({ keeperCosts: { windowMinutes: 1440, keepers: [] } })
    case 'RuntimeMetricsReadQuery':
      return data<RuntimeMetricsReadQuery$data>({
        runtimeMetrics: {
          __typename: 'RuntimeMetricsReady',
          observedAt: 1_795_200_000,
          windowMinutes: 1440,
          bucketMinutes: 60,
          attributedEntries: 0,
          attributedReadings: 0,
          unattributedEntries: 0,
          runtimes: [],
        },
      })
    case 'PulseDataShellQuery':
      return data<PulseDataShellQuery$data>({
        dashboardShell: {
          generatedAt: '2026-12-07T00:00:00Z',
          status: { project: 'masc', version: null },
          scorecard24h: {
            turns24h: null, turns24hCoverage: null, tasksDone24h: null, tasksInProgress: null, tasksAwaitingVerification: null,
            verificationsPassed24h: null, verificationsRejected24h: null,
            unansweredRejections: null, oldestUnansweredRejectionAt: null,
          },
          keeperDirectory: { configuredKeepers: 0, groups: [] },
        },
      })
    case 'PulseDataWorldMemoryQuery':
      return data<PulseDataWorldMemoryQuery$data>({
        worldMemory: { state: 'AVAILABLE', digest: null, claims: [], edges: [] },
      })
    case 'PulseGoalsQuery':
      return data<PulseGoalsQuery$data>({ goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] } })
    case 'pulseTaskLoopQuery':
      return data({ taskLoop: QUIET_LOOP })
    case 'PulseReliabilityScorecardQuery':
      return data<PulseReliabilityScorecardQuery$data>({
        reliabilityScorecard: {
          status: 'UNAVAILABLE',
          campaignId: null,
          generatedAt: null,
          officialExternal: null,
          internalSmoke: null,
        },
      })
    case 'DashboardGateQueueQuery':
      return data<DashboardGateQueueQuery$data>({
        dashboardGate: { approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [] } },
      })
    case 'KeeperToolApprovalsQuery':
      return data(keeperToolApprovalsData())
    case 'KeeperAsksOpenQuery':
      return data<KeeperAsksOpenQuery$data>({ keeperAsks: { __typename: 'KeeperAsksList', asks: [] } })
    case 'InboxGoalsQuery':
      return data<Omit<InboxGoalsAwaiting_query$data, ' $fragmentType'>>({
        planning: { __typename: 'PlanningSnapshot', goals: [] },
      })
    case 'ShellVerificationRequestsQuery':
      return data<ShellVerificationRequestsQuery$data>({
        verificationRequests: {
          total: 0,
          truncated: false, backlogError: null, backlogRecovery: null,
          awaitingUnresolvedTotal: 0, unreadableTotal: 0, requests: [],
        },
      })
    default:
      return new Response(null, { status: 404 })
  }
}
