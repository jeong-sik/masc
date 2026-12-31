/**
 * The Goals that wait for the operator's confirmation. The Inbox lists them, and the Shell shows how many wait and
 * which on every screen.
 *
 * The answer lives in the Relay store and both follow it there, so a Goal confirmed on any screen leaves every list
 * with the answer of its confirmation. `resourceCache` records only when it was read and whether it is stale.
 *
 * The Shell takes this file into the first load, so it imports nothing that only the Work screens need.
 */

import { useEffect, useMemo } from 'react'
import { graphql, useFragment } from 'react-relay'
import { getFragment, getSingularSelector, type RecordSourceProxy, type Snapshot } from 'relay-runtime'
import { effect, signal, type ReadonlySignal } from '@preact/signals-react'
import type {
  InboxGoalsAwaiting_query$data,
  InboxGoalsAwaiting_query$key,
} from '../../__generated__/InboxGoalsAwaiting_query.graphql'
import inboxGoalsRequest, { type InboxGoalsQuery } from '../../__generated__/InboxGoalsQuery.graphql'
import { relayGoalStoreUnavailableError } from '../../api/dashboard-goals'
import { INBOX_READ_TTL_MS } from '../../config/constants'
import { mutationOutbox } from '../../core/mutation-outbox'
import { noticeNamesFor } from '../../core/observer-notice'
import { answerRoot, createStoreRead, useStoreRead, type StoreReadReceipt } from '../../core/relay-store-read'
import { resourceCache } from '../../core/resource-cache'

const awaitingGoalsFragment = graphql`
  fragment InboxGoalsAwaiting_query on Query {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals(phase: AWAITING_CONFIRMATION) {
          goalId
          title
          updatedAt
          pushedToOperator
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

// A Goal's phase and proof have no id of their own, so whoever reads a Goal writes over them. The Shell asks this on
// every page and is often the first to bring a proof, so it brings the proof as the Goals tab draws it.
void graphql`
  query InboxGoalsQuery {
    ...InboxGoalsAwaiting_query
    planning {
      ... on PlanningSnapshot {
        goals(phase: AWAITING_CONFIRMATION) {
          ...GoalsTabCoreGoal_goal
          ...GoalVerificationRunsProof_goal
        }
      }
    }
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

type PlanningSnapshot = Extract<
  InboxGoalsAwaiting_query$data['planning'],
  { readonly __typename: 'PlanningSnapshot' }
>
export type AwaitingGoal = PlanningSnapshot['goals'][number]

export interface AwaitingGoals {
  readonly goals: readonly AwaitingGoal[]
  /** Why the answer holds no Goals this screen can list. */
  readonly problem: string | null
}

const noGoals: AwaitingGoals = { goals: [], problem: null }
const partialAnswer: AwaitingGoals = { goals: [], problem: '목표 확인 대기열 응답 형식이 올바르지 않습니다' }

function awaitingGoalsIn(answer: InboxGoalsAwaiting_query$data): AwaitingGoals {
  const { planning } = answer
  try {
    switch (planning.__typename) {
      case 'PlanningSnapshot':
        return { goals: planning.goals, problem: null }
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

const followed = signal<AwaitingGoals>(noGoals)

/**
 * The list in the Relay store, for the Shell, which follows it outside a component. An answer without a list leaves
 * the Goals of the one before it in place, beside its `problem`.
 */
export const awaitingGoals: ReadonlySignal<AwaitingGoals> = followed

effect(() => {
  const held = inboxGoalsRead.preparation.value
  if (held.kind !== 'answered') {
    followed.value = noGoals
    return undefined
  }
  const { environment } = held
  const follow = ({ data, isMissingData }: Snapshot): void => {
    const read = isMissingData ? partialAnswer : awaitingGoalsIn(data as InboxGoalsAwaiting_query$data)
    followed.value = read.problem === null ? read : { goals: followed.peek().goals, problem: read.problem }
  }
  const root = environment.lookup(inboxGoalsRead.operation.fragment).data
  const snapshot = environment.lookup(getSingularSelector(getFragment(awaitingGoalsFragment), root))
  follow(snapshot)
  const following = environment.subscribe(snapshot, follow)
  return () => following.dispose()
})

effect(() => {
  const recorded = resourceCache.observe<StoreReadReceipt>(inboxGoalsRead.key).value
  const current = followed.value
  if (recorded.kind !== 'value' || recorded.stale || recorded.refreshError) return
  if (current.problem !== null) return
  const readStartedAt = resourceCache.readStartedAt(inboxGoalsRead.key)
  if (readStartedAt === null) return
  mutationOutbox.reconcileDomain('goal', 'not_applied', {
    actionKinds: ['goal_confirm'],
    readStartedAt,
  })
})

/**
 * Takes a Goal off the list, for the updater of its confirmation. The server answers that with the Goal, and the list
 * in the store says who waited when it was read.
 */
export function takeOffAwaitingGoals(store: RecordSourceProxy, id: string): void {
  const waiting = { phase: 'AWAITING_CONFIRMATION' }
  const planning = store.getRoot().getLinkedRecord('planning')
  const goals = planning?.getLinkedRecords('goals', waiting)
  if (goals) planning?.setLinkedRecords(goals.filter((goal) => goal?.getDataID() !== id), 'goals', waiting)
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
