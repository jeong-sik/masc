import type { GoalConfirm_goal$data } from '../__generated__/GoalConfirm_goal.graphql'
import type { GoalsTabCoreGoal_goal$data } from '../__generated__/GoalsTabCoreGoal_goal.graphql'
import type { GoalsTabMeasure_measure$data } from '../__generated__/GoalsTabMeasure_measure.graphql'
import { inboxGoalsRead, type AwaitingGoal } from '../workspaces/work/inbox-goals'

// Fragment markers exist on Relay's reader, not on the wire.
type WireGoal = Omit<AwaitingGoal, ' $fragmentSpreads' | 'measure'>
  & Omit<GoalConfirm_goal$data, ' $fragmentType'>
  & Omit<GoalsTabCoreGoal_goal$data, ' $fragmentType' | 'measure'>
  & {
    readonly measure: Omit<
      Extract<GoalsTabMeasure_measure$data, { readonly __typename: 'GoalDoneWhenMeasure' }>,
      ' $fragmentType'
    >
  }

/** One Goal as `InboxGoalsQuery` answers it, whole: an answer that lacks a field of it is read again. */
export function gqlAwaitingGoal(goalId: string, over: Partial<WireGoal> = {}): WireGoal {
  return {
    id: btoa(`Goal:${goalId}`),
    goalId,
    criterionRevision: 'rev-current',
    title: `Goal ${goalId}`,
    procedure: 'Count the rows',
    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    dueDate: null,
    priority: 1,
    phase: { kind: 'AWAITING_CONFIRMATION', resumePhase: null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    pushedToOperator: null,
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: { __typename: 'GoalVerificationLedgerError', detail: 'The ledger is not part of this answer' },
    ...over,
  }
}

/** The Shell and the Inbox read the waiting Goals once, and the answer is `goals`. It needs a signed-in member. */
export async function readAwaitingGoals(...goals: readonly WireGoal[]): Promise<void> {
  const answer = { data: { planning: { __typename: 'PlanningSnapshot', goals } } }
  await inboxGoalsRead.refresh('manual', async () => Response.json(answer))
}
