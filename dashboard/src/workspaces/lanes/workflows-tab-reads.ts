/**
 * Preloaded Relay store reads for `Lanes → 목록` (`workflows-tab-reads.ts`).
 *
 * Follows RFC `a-client-asks-by-name-and-the-shape-is-written-once` §3.7:
 * - One Relay query (`WorkflowsTabQuery`: `planning`) for the tab; the list counts the Goals that need a look.
 * - Domain rows (`Goal`) live strictly inside Relay's normalized store;
 *   `resourceCache` records only the `{ environment }` receipt, TTL, topic invalidation,
 *   and in-flight deduplication state.
 * - Opening/preloading `Lanes → Workflows` (`preloadWorkflowsTabReads`) starts the read
 *   before render when signed in as a member; `WorkflowsTab` subscribes via `usePreloadedQuery`.
 */

import { loadQuery, type PreloadedQuery } from 'react-relay'
import { createOperationDescriptor, getRequest, graphql, type Environment } from 'relay-runtime'
import { signal } from '@preact/signals-react'
import workflowsTabQueryNode, {
  type WorkflowsTabQuery,
} from '../../__generated__/WorkflowsTabQuery.graphql'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { type ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'

export const WORKFLOWS_GRAPHQL_KEY = 'lanes:workflows:graphql'
export const WORKFLOWS_GRAPHQL_TOPICS: readonly string[] = [
  'goal',
  'goals',
  'goal_updated',
  'goal_projection_changed',
  'planning',
]
const READ_TTL_MS = 10_000

// Of a Goal it asks only what these screens draw. Another read writes the same Goals into the store: one that brings
// a Goal without a field asked for here leaves this query unanswered until it is read again. The phase has no id of
// its own, so it is asked for whole: `kind` alone would stand beside the `resumePhase` of an earlier phase.
export const workflowsTabQuery = graphql`
  query WorkflowsTabQuery {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          goalId
          title
          phase {
            kind
            resumePhase
          }
        }
      }
      ... on GoalStoreUnavailable {
        reason
        field
        file
        mirror {
          status
          goalCount
        }
        resetStep
      }
    }
  }
`

export type WorkflowsTabQueryRef = PreloadedQuery<WorkflowsTabQuery>
export type WorkflowsTabQueryData = WorkflowsTabQuery['response']

export const workflowsTabOperation = createOperationDescriptor(getRequest(workflowsTabQueryNode), {})

/** Zero-domain-data receipt held in `resourceCache`: tracks which Relay store holds the answer. */
export interface WorkflowsGraphqlReceipt {
  readonly environment: Environment
}

export type WorkflowsQueryPreparation =
  | { readonly kind: 'unprepared' }
  | {
      readonly kind: 'awaiting_answer'
      readonly epoch: number
      readonly environment: Environment
      readonly queryRef: WorkflowsTabQueryRef
    }
  | {
      readonly kind: 'answered'
      readonly epoch: number
      readonly environment: Environment
      readonly queryRef: WorkflowsTabQueryRef
    }

type PreparedWorkflowsQuery = Exclude<WorkflowsQueryPreparation, { readonly kind: 'unprepared' }>

export const workflowsQueryPreparation = signal<WorkflowsQueryPreparation>({ kind: 'unprepared' })

let openWorkflowsTabs = 0

function disposePreparation(): void {
  const current = workflowsQueryPreparation.peek()
  if (current.kind === 'unprepared') return
  current.queryRef.dispose()
  workflowsQueryPreparation.value = { kind: 'unprepared' }
}

sessionEpoch.subscribe(() => {
  const current = workflowsQueryPreparation.peek()
  if (current.kind === 'unprepared' || current.epoch === currentSessionEpoch()) return
  disposePreparation()
})

export function resetWorkflowsTabReadsForTest(): void {
  disposePreparation()
  openWorkflowsTabs = 0
}

export function trackOpenWorkflowsTab(): () => void {
  openWorkflowsTabs += 1
  return () => {
    openWorkflowsTabs = Math.max(0, openWorkflowsTabs - 1)
  }
}

export function prepareWorkflowsQuery(): PreparedWorkflowsQuery {
  const epoch = currentSessionEpoch()
  const environment = getRelayEnvironment()
  const current = workflowsQueryPreparation.peek()
  if (current.kind !== 'unprepared') {
    if (current.epoch === epoch && current.environment === environment) return current
    current.queryRef.dispose()
  }
  // `store-only` retains the operation and reads Relay's store without suspending;
  // network fetches go through `fetchRelayQuery` so SSE/manual refreshes update in place.
  const queryRef = loadQuery<WorkflowsTabQuery>(
    environment,
    workflowsTabQueryNode,
    {},
    { fetchPolicy: 'store-only' },
  )
  const prepared: PreparedWorkflowsQuery = { kind: 'awaiting_answer', epoch, environment, queryRef }
  workflowsQueryPreparation.value = prepared
  return prepared
}

async function readWorkflowsGraphqlIntoStore(
  environment: Environment,
  signal: AbortSignal,
): Promise<Result<WorkflowsGraphqlReceipt, ApiError>> {
  const res = await fetchRelayQuery<WorkflowsTabQuery>(workflowsTabQueryNode, {}, { signal, environment })
  if (!res.ok) return res
  const current = workflowsQueryPreparation.peek()
  if (current.kind === 'awaiting_answer' && current.environment === environment) {
    workflowsQueryPreparation.value = {
      kind: 'answered',
      epoch: current.epoch,
      environment,
      queryRef: current.queryRef,
    }
  }
  // Cache the zero-data `{ environment }` receipt uniformly whenever Relay accepted a
  // GraphQL answer into the store; partial domain states (`GoalStoreUnavailable`,
  // unknown enums) stay surfaced from the store and refresh on topic invalidation
  // (`goals`, `planning`, ...) or manual refresh without causing unrelated SSE ticks
  // to storm `/graphql`.
  return ok({ environment })
}

export function refreshWorkflowsGraphql(reason: FetchReason): Promise<Observed<WorkflowsGraphqlReceipt>> {
  const prepared = prepareWorkflowsQuery()
  const recorded = resourceCache.peek<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY)
  if (
    recorded !== undefined
    && recorded.kind === 'value'
    && (recorded.data.environment !== prepared.environment || prepared.kind === 'awaiting_answer')
  ) {
    resourceCache.clearKey(WORKFLOWS_GRAPHQL_KEY)
  }
  return resourceCache.fetch<WorkflowsGraphqlReceipt>(
    WORKFLOWS_GRAPHQL_KEY,
    (signal) => readWorkflowsGraphqlIntoStore(prepared.environment, signal),
    { ttlMs: READ_TTL_MS, topics: WORKFLOWS_GRAPHQL_TOPICS, reason },
  )
}

/** Starts `WorkflowsTabQuery` on hover/focus/route before the tab renders when signed in. */
export function preloadWorkflowsTabReads(): void {
  if (openWorkflowsTabs > 0 || !canAccessMemberWorkspace(authSession.peek())) return
  void refreshWorkflowsGraphql('route')
}
