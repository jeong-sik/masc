/**
 * The Goals that wait for the operator's confirmation, as the Inbox lists them.
 *
 * The answer lives in the Relay store and the Inbox follows it there, so a Goal confirmed on any screen leaves the
 * list with the answer of its confirmation. `resourceCache` records only when it was read and whether it is stale.
 */

import { useEffect, useMemo } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { GoalConfirm_goal$key } from '../../__generated__/GoalConfirm_goal.graphql'
import type {
  InboxGoalsAwaiting_query$data,
  InboxGoalsAwaiting_query$key,
} from '../../__generated__/InboxGoalsAwaiting_query.graphql'
import inboxGoalsRequest, { type InboxGoalsQuery } from '../../__generated__/InboxGoalsQuery.graphql'
import { INBOX_READ_TTL_MS } from '../../config/constants'
import { noticeNamesFor } from '../../core/observer-notice'
import { answerRoot, createStoreRead, useStoreRead } from '../../core/relay-store-read'
import { readGoalMeasureText, relayGoalStoreUnavailableError } from './planning-relay'

const awaitingGoalsFragment = graphql`
  fragment InboxGoalsAwaiting_query on Query {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          goalId
          title
          procedure
          measure {
            ...GoalsTabMeasure_measure
          }
          phase {
            kind
            resumePhase
          }
          verification {
            ... on GoalVerificationRecord {
              completion {
                ... on GoalProofProven {
                  timing {
                    ... on GoalConfirmationAwaitingTiming {
                      provenAt
                    }
                  }
                }
              }
            }
          }
          ...GoalConfirm_goal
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

void graphql`
  query InboxGoalsQuery {
    ...InboxGoalsAwaiting_query
  }
`

export const inboxGoalsRead = createStoreRead<InboxGoalsQuery>({
  key: 'work:inbox:goal-confirmations',
  node: inboxGoalsRequest,
  variables: {},
  ttlMs: INBOX_READ_TTL_MS,
  // `goals` is what this dashboard's own Goal writes mark stale.
  topics: ['goals', ...noticeNamesFor(['goals'])],
})

export interface AwaitingGoal {
  readonly id: string
  readonly title: string
  readonly measureText: string
  readonly procedure: string
  /** When it was proven, and so began to wait. */
  readonly provenAt: string | null
  /** The Goal as its confirmation card reads it. */
  readonly confirm: GoalConfirm_goal$key
}

export interface AwaitingGoals {
  readonly goals: readonly AwaitingGoal[]
  /** Why the answer holds no Goals this screen can list. */
  readonly problem: string | null
}

const noGoals: AwaitingGoals = { goals: [], problem: null }

function awaitingGoalsIn(answer: InboxGoalsAwaiting_query$data): AwaitingGoals {
  const { planning } = answer
  try {
    switch (planning.__typename) {
      case 'PlanningSnapshot': {
        const waiting = planning.goals.filter((goal) => goal.phase.kind === 'AWAITING_CONFIRMATION')
        const goals = waiting.map((goal) => ({
          id: goal.goalId,
          title: goal.title,
          measureText: readGoalMeasureText(goal.measure),
          procedure: goal.procedure,
          provenAt: goal.verification.completion?.timing?.provenAt ?? null,
          confirm: goal,
        }))
        return { goals, problem: null }
      }
      case 'GoalStoreUnavailable':
        return { goals: [], problem: relayGoalStoreUnavailableError(planning).message }
      default: {
        const unnamed: '%other' = planning.__typename
        return { goals: [], problem: `이 화면이 모르는 답입니다 (${unnamed})` }
      }
    }
  } catch (cause) {
    return { goals: [], problem: cause instanceof Error ? cause.message : String(cause) }
  }
}

/** Follows the list in the Relay store, and reads it when the Inbox opens. */
export function useAwaitingGoals(): AwaitingGoals {
  const root: InboxGoalsAwaiting_query$key | null = answerRoot(inboxGoalsRead, useStoreRead(inboxGoalsRead))
  const answer = useFragment(awaitingGoalsFragment, root)
  const awaiting = useMemo(() => (answer == null ? noGoals : awaitingGoalsIn(answer)), [answer])
  // An answer without a list is recorded as current too. Refused, it is read again when the Inbox next opens.
  const answers = inboxGoalsRead.answers.value
  const refused = awaiting.problem !== null
  useEffect(() => {
    if (refused) inboxGoalsRead.refuse()
  }, [answers, refused])
  return awaiting
}
