/**
 * `2 Work > Goals` Tab (`goals-tab.ts`)
 *
 * - `MasterDetail` (42%/58%) + `VirtualList` for bounded DOM (<1,200 nodes).
 * - Strict closed-sum `goal_phase` badges (rejecting legacy `status` field).
 * - Strict `decodeGoalConfirmation()` reading `verification.completion.verdict` + `/health?full=1` `runtime_instance_id`.
 * - Goal writes require both a matching RBAC role and a server that supports the operation.
 * - Per-effect `AbortController` guards detail confirmation fetches against selection races.
 * - Verification verdicts strictly scoped to the selected Goal's linked tasks (zero unrelated fallback).
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { WorkMaterials } from './work-materials'
import { copyToClipboard } from '../../components/common/copyable-code'
import { usePreloadedQuery, useRelayEnvironment } from 'react-relay'
import { graphql, readInlineData, type OperationAvailability } from 'relay-runtime'
import { err, ok, type Result } from '../../lib/result'
import type { GoalsTabCoreGoal_goal$key } from '../../__generated__/GoalsTabCoreGoal_goal.graphql'
import type { GoalsTabWorkGoal_goal$key } from '../../__generated__/GoalsTabWorkGoal_goal.graphql'
import type { GoalsTabGoalsQuery } from '../../__generated__/GoalsTabGoalsQuery.graphql'
import type { GoalEvidenceMeasurement_goal$key } from '../../__generated__/GoalEvidenceMeasurement_goal.graphql'
import type { GoalVerificationRunsSection_goal$key } from '../../__generated__/GoalVerificationRunsSection_goal.graphql'
import type { GoalVerificationRunsProof_goal$key } from '../../__generated__/GoalVerificationRunsProof_goal.graphql'
import { GoalLatestMeasurement } from './goal-evidence'
import { GoalProofRun, GoalVerificationRuns } from './goal-verification-runs'
import { mapRelayGoalToItem, mapRelayWorkGoalToItem } from './planning-relay'
import {
  activeWorkspaceId, authSession, canAccessMemberWorkspace, canManageWorkspaceContent,
  canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent, isSharedWorkspaceReadOnly,
} from '../../core/auth'
import { extractObserverTopics, markViewSynced, subscribeObserverFrames } from '../../core/observer'
import { useLateRead } from '../../core/late-read'
import {
  formatObserved, observedAbsent, observedFailed, observedLoading, observedUnreported, observedValue,
  resourceCache, type FetchReason, type Observed,
} from '../../core/resource-cache'
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import { KeeperBadge } from '../../components/keeper-badge'
import { TimeAgo } from '../../components/common/time-ago'
import { VerificationSubmission } from './verification-submission'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { formatDuration, formatRelativeTime } from '../../lib/format-time'
import { reviewObservationDetail, reviewObservationLabel } from '../../lib/review-observation'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { VirtualList } from '../../components/primitives/virtual-list'
import { pushShellToast } from '../../shell/shell-state'
import {
  GOAL_PHASES,
  asNonEmptyString,
  availableGoalActions,
  callMcpToolViaCore,
  decodeGoalConfirmation,
  goalActivitySourceLabel,
  goalPhaseIsOpen,
  goalPhaseLabel,
  goalPhaseTone,
  isRecord,
  readWorkspacePrecondition,
  toExpectedWorkspaceBody,
  validateNewGoalInput,
  type GoalAction,
  type GoalActivity,
  type GoalConfirmationEvidence,
  type GoalItem,
  type GoalPhase,
  type VerificationRequestItem,
} from './types'
import { ROUTE, entityPath } from '../../routes/paths'
import {
  goalListKey,
  goalTopics,
  goalsAnswerHoldsList,
  goalsAnswerWithoutListError,
  goalsTabOperation,
  refreshGoalList,
  refreshVerificationList,
  startGoalsTabReads,
  unreadableGoalsAnswer,
  verificationListKey,
  type GoalsAnswer,
  type GoalsQueryAnswer,
  type GoalsTabProps,
  type VerificationListRead,
} from './goals-tab-reads'
import { isImeComposing } from '../../lib/keyboard'

interface GoalListRead {
  readonly goals: readonly GoalItem[]
  readonly rejectedCount: number
  readonly incompleteTaskLinks: ReadonlySet<string>
  /** Each Goal's reference for the detail parts that read their own fragment, by Goal id. */
  readonly detailRefs: ReadonlyMap<string, GoalDetailRef>
}

/** A Goal as its measurement, its verifier runs and its verdict's run read it. */
type GoalDetailRef = GoalEvidenceMeasurement_goal$key
  & GoalVerificationRunsSection_goal$key
  & GoalVerificationRunsProof_goal$key

type ConfirmationRead = {
  readonly epoch: number
  readonly goalId: string
  readonly source: Observed<GoalListRead>
  readonly evidence: GoalConfirmationEvidence | null
} & (
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'ready'; readonly evidence: GoalConfirmationEvidence }
)

const emptyRows: readonly never[] = []

/** The activity time as an instant, when the server sent a readable one.
 *  Then the age keeps counting while the page stays open; otherwise only the
 *  server's age at payload time is known. */
function goalActivityInstant(activity: GoalActivity): string | null {
  if (activity.kind !== 'observed' || activity.lastActivityAt === null) return null
  return Number.isNaN(Date.parse(activity.lastActivityAt)) ? null : activity.lastActivityAt
}

function GoalActivityAge({ activity }: { activity: Extract<GoalActivity, { kind: 'observed' }> }) {
  const instant = goalActivityInstant(activity)
  return instant === null
    ? html`${formatDuration(activity.stagnationSeconds)} 전`
    : html`<${TimeAgo} timestamp=${instant} />`
}

function goalActivityText(activity: GoalActivity) {
  switch (activity.kind) {
    case 'observed':
      return html`<${GoalActivityAge} activity=${activity} /> · ${goalActivitySourceLabel(activity.source)}`
    case 'unavailable':
      return '기록된 활동 없음'
    case 'unknown':
      return '확인 불가'
  }
}

const goalsTabCoreGoalFragment = graphql`
  fragment GoalsTabCoreGoal_goal on Goal @inline {
    goalId
    criterionRevision
    title
    measure {
      __typename
      ... on GoalCountMeasure {
        noun
        total
      }
      ... on GoalQuantityMeasure {
        unit
        direction
        target
      }
      ... on GoalDoneWhenMeasure {
        condition
      }
    }
    procedure
    dueDate
    priority
    phase {
      kind
      resumePhase
    }
    lastReviewNote
    createdAt
    updatedAt
    criterionReview {
      __typename
      ... on GoalCriterionReviewViable {
        reason
      }
      ... on GoalCriterionReviewNeedsRevision {
        reason
      }
      ... on GoalCriterionReviewUnavailable {
        detail
      }
      ... on GoalCriterionReviewExecutionUnknown {
        detail
      }
      ... on GoalCriterionReviewPending {
        detail
      }
      ... on GoalCriterionReviewDeferred {
        detail
      }
      ... on GoalCriterionReviewUnchecked {
        unchecked
      }
      ... on GoalCriterionReviewDispatching {
        dispatching
      }
      ... on GoalCriterionReviewJudgmentPending {
        judgmentPending
      }
      ... on GoalCriterionReviewSuperseded {
        superseded
      }
    }
    verification {
      __typename
      ... on GoalVerificationLedgerError {
        detail
      }
      ... on GoalVerificationRecord {
        completion {
          __typename
          ... on GoalCompletionIdle {
            idle
          }
          ... on GoalProofPending {
            requestId
            requestedAt
            criterion {
              revision
              title
              procedure
              measure {
                __typename
                ... on GoalCountMeasure { noun total }
                ... on GoalQuantityMeasure { unit direction target }
                ... on GoalDoneWhenMeasure { condition }
              }
            }
          }
          ... on GoalProofProven {
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              __typename
              ... on GoalConfirmationAwaitingTiming {
                creationToProofSeconds
                provenAt
              }
              ... on GoalConfirmationCompletedTiming {
                creationToProofSeconds
                proofToConfirmationSeconds
              }
            }
          }
          ... on GoalProofRefuted {
            reason
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
          }
          ... on GoalHumanConfirmed {
            operatorId
            confirmedAt
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              __typename
              ... on GoalConfirmationAwaitingTiming {
                creationToProofSeconds
                provenAt
              }
              ... on GoalConfirmationCompletedTiming {
                creationToProofSeconds
                proofToConfirmationSeconds
              }
            }
          }
          ... on GoalStaleCriterion {
            historicalCompletion {
              __typename
              ... on GoalProofPending {
                requestId
                requestedAt
                criterion {
                  revision
                  title
                  procedure
                  measure {
                    __typename
                    ... on GoalCountMeasure { noun total }
                    ... on GoalQuantityMeasure { unit direction target }
                    ... on GoalDoneWhenMeasure { condition }
                  }
                }
              }
              ... on GoalHistoricalProofProven {
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalProofRefuted {
                reason
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalHistoricalHumanConfirmed {
                operatorId
                confirmedAt
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
`

const goalsTabWorkGoalFragment = graphql`
  fragment GoalsTabWorkGoal_goal on Goal @inline {
    linkedTaskSummary {
      total
    }
    tasks {
      id
      taskId
      title
      priority
      lifecycle {
        __typename
        ... on TaskAwaitingVerification {
          assignee
        }
        ... on TaskClaimed {
          assignee
        }
        ... on TaskDone {
          assignee
        }
        ... on TaskInProgress {
          assignee
        }
      }
    }
    pendingApprovalCount
    activity {
      __typename
      ... on GoalActivityObserved {
        source
        lastActivityAt
        stagnationSeconds
      }
      ... on GoalActivityUnavailable {
        unavailable
        detail
      }
    }
  }
`

const goalsTabGoalsQuery = graphql`
  query GoalsTabGoalsQuery {
    goals {
      __typename
      ... on GoalsSnapshot {
        goals {
          ...GoalsTabCoreGoal_goal
          ...GoalsTabWorkGoal_goal
          ...GoalEvidenceMeasurement_goal
          ...GoalVerificationRunsSection_goal
          ...GoalVerificationRunsProof_goal
        }
      }
      ... on GoalTaskLinksUnavailable {
        goals {
          ...GoalsTabCoreGoal_goal
          ...GoalEvidenceMeasurement_goal
          ...GoalVerificationRunsSection_goal
          ...GoalVerificationRunsProof_goal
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
      ... on ApprovalQueueUnavailable {
        title
        operatorDetail
      }
    }
  }
`

function detailRefsOf(
  rows: readonly { readonly goal: GoalItem; readonly ref: GoalDetailRef }[],
): ReadonlyMap<string, GoalDetailRef> {
  return new Map(rows.map((row) => [row.goal.id, row.ref] as const))
}

/** The answer in the Relay store, as the list this tab shows. */
function goalListFromAnswer(answer: GoalsAnswer): Result<GoalListRead, ApiError> {
  // The schema makes the answer non-null. One that breaks it is caught below
  // and said to be unreadable, as any other answer this tab cannot map.
  try {
    if (!goalsAnswerHoldsList(answer)) return err(goalsAnswerWithoutListError(answer))
    switch (answer.__typename) {
      case 'GoalTaskLinksUnavailable': {
        const rows = answer.goals.map((ref) => ({
          goal: mapRelayGoalToItem(readInlineData<GoalsTabCoreGoal_goal$key>(goalsTabCoreGoalFragment, ref)),
          ref,
        }))
        const goals = rows.map((row) => row.goal)
        return ok({
          goals,
          rejectedCount: 0,
          incompleteTaskLinks: new Set(goals.map((goal) => goal.id)),
          detailRefs: detailRefsOf(rows),
        })
      }
      case 'GoalsSnapshot': {
        const rows = answer.goals.map((ref) => {
          const coreRow = readInlineData<GoalsTabCoreGoal_goal$key>(goalsTabCoreGoalFragment, ref)
          const workRow = readInlineData<GoalsTabWorkGoal_goal$key>(goalsTabWorkGoalFragment, ref)
          return { goal: mapRelayWorkGoalToItem(coreRow, workRow), ref }
        })
        const goals = rows.map((row) => row.goal)
        const incompleteTaskLinks = new Set(
          goals
            .filter((g) => g.linkedTaskCount.kind !== 'value' || g.linkedTaskCount.data !== g.linkedTasks.length)
            .map((g) => g.id),
        )
        return ok({ goals, rejectedCount: 0, incompleteTaskLinks, detailRefs: detailRefsOf(rows) })
      }
    }
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '응답에서 목표 목록을 확인할 수 없습니다.'
    return err(unreadableGoalsAnswer('decode_failed', message, cause))
  }
}

/**
 * What the Relay store holds for this tab's query. Another query that reads
 * the same list with fewer fields can leave Goals in it without the fields
 * this tab reads; the store then no longer answers this query.
 */
type StoredGoalList =
  | { readonly kind: 'incomplete' }
  | { readonly kind: 'read'; readonly read: Result<GoalListRead, ApiError> }

/** Where the read stands that an incomplete store caused. */
type IncompleteStoreReread = 'out' | 'ended'

function storedGoalList(availability: OperationAvailability, answer: GoalsAnswer): StoredGoalList {
  switch (availability.status) {
    case 'missing':
      return { kind: 'incomplete' }
    case 'available':
    case 'stale':
      return { kind: 'read', read: goalListFromAnswer(answer) }
  }
}

/**
 * The Goal list as this tab shows it. `recorded` says whether the answer in
 * the Relay store is current; `stored` is that answer.
 */
function observeGoalList(
  recorded: Observed<GoalsQueryAnswer>,
  stored: StoredGoalList,
  reread: IncompleteStoreReread,
): Observed<GoalListRead> {
  switch (recorded.kind) {
    case 'loading':
      return observedLoading()
    case 'absent':
      return observedAbsent(recorded.reason)
    case 'unreported':
      return observedUnreported(recorded.reason)
    case 'failed':
      return observedFailed(recorded.error)
    case 'value':
      switch (stored.kind) {
        // The store is being answered again; until then no list is current.
        // An answer that leaves it incomplete is one this tab cannot read.
        case 'incomplete':
          return reread === 'out'
            ? observedLoading()
            : observedFailed(unreadableGoalsAnswer('incomplete_goals_answer', '응답에서 목표 목록을 확인할 수 없습니다.'))
        case 'read':
          return stored.read.ok
            ? observedValue(stored.read.value, recorded.updatedAt, recorded.stale)
            : observedFailed(stored.read.error)
      }
  }
}

// This view is keyed by auth epoch. Keep data already shown when a scoped
// reread fails, without treating it as the current response.
function useLastRead<T>(observation: Observed<T>): T | null {
  const last = useRef<T | null>(null)
  useLayoutEffect(() => {
    if (observation.kind === 'value') last.current = observation.data
  }, [observation])
  return observation.kind === 'value' ? observation.data : last.current
}

// The tab opens on the Goals not finished yet; the menu also names one
// phase, or every Goal.
type GoalPhaseFilter = GoalPhase | 'OPEN' | 'ALL'

function goalInPhaseFilter(phase: GoalPhase, filter: GoalPhaseFilter): boolean {
  if (filter === 'ALL') return true
  if (filter === 'OPEN') return goalPhaseIsOpen(phase)
  return phase === filter
}

function phaseFilterLabel(filter: GoalPhaseFilter): string {
  if (filter === 'ALL') return '전체'
  if (filter === 'OPEN') return '끝나지 않음'
  return goalPhaseLabel(filter)
}

interface SyncPillState {
  readonly tone: 'info' | 'warn'
  readonly text: string
}

/** `late` is `useLateRead` of the same observation. */
function readSyncPill(label: string, observation: Observed<unknown>, late: boolean): SyncPillState | null {
  if (observation.kind === 'loading') {
    return { tone: 'info', text: `${label} 불러오는 중…` }
  }
  if (late) {
    return { tone: 'warn', text: `${label} · 마지막 조회` }
  }
  return null
}

function renderSyncPill(pill: SyncPillState | null) {
  if (!pill) return null
  return html`
    <span className=${`wk-status-pill wk-status-pill--${pill.tone}`} role="status" title=${pill.text}>
      ${pill.tone === 'info' && html`<${InlineSpinner} size="xs" />`}
      <span className="wk-status-pill-text">${pill.text}</span>
    </span>
  `
}

function showReadAlert(label: string, observation: Observed<unknown>, retained: boolean) {
  switch (observation.kind) {
    case 'loading':
    case 'value':
      return null
    case 'failed':
    case 'unreported':
    case 'absent': {
      const detail = observation.kind === 'failed' ? observation.error.message : observation.reason
      return html`<div className="wk-notice wk-notice--err" role="alert">
        ${label} 조회 불가${retained ? ' · 마지막 조회 표시 중' : ''}${detail ? ` · ${detail}` : ''}
      </div>`
    }
  }
}

function actionLabel(action: GoalAction): string {
  switch (action) {
    case 'request_complete': return '완료 검증 요청'
    case 'pause': return '일시정지'
    case 'resume': return '재개'
    case 'block': return '차단'
    case 'unblock': return '차단 해제'
    case 'drop': return '중단(Drop)'
    case 'reopen': return '다시 열기'
  }
}

export function GoalsTab(props: GoalsTabProps) {
  const epoch = currentSessionEpoch()
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const sharedReadOnly = isSharedWorkspaceReadOnly(session)
  const canWriteGoals = canWriteWorkspaceContent(session)
  const canAdminGoal = canManageWorkspaceContent(session)
  const canReadVerificationList = canReadMember && !sharedReadOnly
  // The answer is read from the Relay store and follows it. `resourceCache`
  // holds only whether that answer is current.
  const relayEnvironment = useRelayEnvironment()
  const goalsAnswer = usePreloadedQuery<GoalsTabGoalsQuery>(goalsTabGoalsQuery, props.queryRef).goals
  const goalsRecorded = resourceCache.observe<GoalsQueryAnswer>(goalListKey).value
  const goalsStored = useMemo(
    () => storedGoalList(relayEnvironment.check(goalsTabOperation), goalsAnswer),
    [relayEnvironment, goalsAnswer],
  )
  const [incompleteStoreReread, setIncompleteStoreReread] = useState<IncompleteStoreReread>('out')
  const goalObservation = useMemo(
    () => observeGoalList(goalsRecorded, goalsStored, incompleteStoreReread),
    [goalsRecorded, goalsStored, incompleteStoreReread],
  )
  const goalsStoredKind = goalsStored.kind
  // The read recorded this answer as a current value: it holds a list. Whether
  // the list can be drawn is known only here, where its Goals are mapped. One
  // that cannot is not kept for its TTL, so the next opening reads again, as
  // it does after any read that failed.
  const goalsCannotBeDrawn = goalsStored.kind === 'read' && goalsStored.read.ok === false
  // Every read records its answer as current again, the same answer too, so
  // the record is judged each time it changes and not each time the answer
  // does. While a read is out the record is left alone: that read is about
  // to write it.
  const goalsRecordedAsCurrent = goalsRecorded.kind === 'value' && goalsRecorded.stale === false
  useEffect(() => {
    if (goalsCannotBeDrawn && goalsRecordedAsCurrent && !resourceCache.isFetching(goalListKey)) {
      resourceCache.invalidateKey(goalListKey)
    }
  }, [goalsCannotBeDrawn, goalsRecordedAsCurrent, goalsRecorded])
  useEffect(() => {
    setIncompleteStoreReread('out')
    if (goalsStoredKind !== 'incomplete' || !isEpochCurrent(epoch)) return undefined
    // The store stopped answering this query, so the server is asked again.
    let current = true
    const askAgain = async () => {
      // A read that is already out may bring a whole answer: it is waited
      // for in place of a second request. It may also be the read whose
      // answer left the store like this, so the store is asked afterwards.
      if (resourceCache.isFetching(goalListKey)) {
        await refreshGoalList('sse')
        if (!current || relayEnvironment.check(goalsTabOperation).status !== 'missing') return
      }
      await refreshGoalList('manual')
      // A change can start a read that replaces this one before it answers.
      // The reread has ended once no read is out.
      while (current && resourceCache.isFetching(goalListKey)) await refreshGoalList('sse')
      if (current) setIncompleteStoreReread('ended')
    }
    void askAgain()
    return () => {
      current = false
    }
  }, [goalsStoredKind, epoch, relayEnvironment])
  const verificationObservation = resourceCache.observe<VerificationListRead>(verificationListKey).value
  const goalsLate = useLateRead(goalObservation)
  const verificationsLate = useLateRead(verificationObservation)
  const lastGoalRead = useLastRead(goalObservation)
  // The store's answer is shown whatever the record says of it: a reread that
  // failed, or one that is out, leaves the earlier answer in the store.
  const goalRead = goalsStored.kind === 'read' && goalsStored.read.ok ? goalsStored.read.value : lastGoalRead
  const verificationRead = useLastRead(verificationObservation)
  const goals = goalRead?.goals ?? emptyRows
  const verificationRows = verificationRead?.rows ?? emptyRows
  const goalsCurrent = goalObservation.kind === 'value' && !goalObservation.stale
  const goalCountsKnown = goalsCurrent && goalRead?.rejectedCount === 0
  const verificationsCurrent = canReadVerificationList && verificationObservation.kind === 'value'
    && !verificationObservation.stale && verificationObservation.data.recovery === null
  const [phaseFilter, setPhaseFilter] = useState<GoalPhaseFilter>('OPEN')
  const [query, setQuery] = useState('')
  const [selectedGoalId, setSelectedGoalId] = useState<string | null>(props.entityId ?? null)
  const selectedGoalRef = useRef<string | null>(null)

  // Create Goal form state
  const [showCreate, setShowCreate] = useState(false)
  const [title, setTitle] = useState('')
  const [measureKind, setMeasureKind] = useState<'done_when' | 'count' | 'quantity'>('done_when')
  const [condition, setCondition] = useState('')
  const [noun, setNoun] = useState('')
  const [total, setTotal] = useState('1')
  const [unit, setUnit] = useState('')
  const [direction, setDirection] = useState<'at_least' | 'at_most'>('at_least')
  const [target, setTarget] = useState('1')
  const [procedure, setProcedure] = useState('')
  const [priority, setPriority] = useState(2)
  const [createError, setCreateError] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)

  // Transition & Confirmation state
  const [transitionNote, setTransitionNote] = useState('')
  const [actionBusy, setActionBusy] = useState<string | null>(null)
  const [actionFeedback, setActionFeedback] = useState<{ kind: 'err'; message: string } | null>(null)

  const [confirmationRead, setConfirmationRead] = useState<ConfirmationRead | null>(null)
  const [liveConfirmRev, setLiveConfirmRev] = useState<string | null>(null)
  const confirmAbortRef = useRef<AbortController | null>(null)

  // Verification verdict state
  const [verdictReasonByReq, setVerdictReasonByReq] = useState<Record<string, string>>({})

  // Both reads start together. The promise ends when both have ended: the
  // refresh button waits on it.
  const loadData = useCallback((reason: FetchReason): Promise<unknown> => {
    if (!isEpochCurrent(epoch)) return Promise.resolve()
    return startGoalsTabReads(reason)
  }, [epoch, canReadMember])

  useEffect(() => {
    if (goalsCurrent) markViewSynced()
  }, [goalsCurrent])

  useLayoutEffect(() => {
    setSelectedGoalId(props.entityId ?? null)
  }, [props.entityId])

  const filteredGoals = useMemo(() => {
    const q = query.trim().toLowerCase()
    return goals.filter((g) => {
      if (!goalInPhaseFilter(g.phase, phaseFilter)) return false
      if (q && !g.title.toLowerCase().includes(q) && !g.id.toLowerCase().includes(q) && !g.measureText.toLowerCase().includes(q)) {
        return false
      }
      return true
    })
  }, [goals, phaseFilter, query])

  const phaseCounts = useMemo(() => {
    const counts: Record<string, number> = { ALL: goals.length, OPEN: 0 }
    for (const p of GOAL_PHASES) counts[p] = 0
    for (const g of goals) {
      counts[g.phase] = (counts[g.phase] ?? 0) + 1
      if (goalPhaseIsOpen(g.phase)) counts.OPEN = (counts.OPEN ?? 0) + 1
    }
    return counts
  }, [goals])

  // With nothing chosen the detail shows the first row the list shows. A
  // chosen goal is looked up among all goals, so a link opens it even when
  // the filter leaves it out of the list.
  const selectedGoal = useMemo(
    () => selectedGoalId === null
      ? filteredGoals[0] ?? null
      : goals.find((g) => g.id === selectedGoalId) ?? null,
    [goals, filteredGoals, selectedGoalId],
  )
  useLayoutEffect(() => {
    selectedGoalRef.current = selectedGoal?.id ?? null
    if (selectedGoalId === null && goalsCurrent && selectedGoal) setSelectedGoalId(selectedGoal.id)
  }, [selectedGoalId, selectedGoal, goalsCurrent])
  // The goal a link names, once a list was read without it. It stays the
  // selection: no other goal is shown in its place.
  const linkedGoalAbsent = goalRead !== null && selectedGoal === null
    && selectedGoalId !== null && selectedGoalId === (props.entityId ?? null)
  const taskLinksIncomplete = selectedGoal !== null
    && (goalRead?.incompleteTaskLinks.has(selectedGoal.id) === true || !!verificationRead?.recovery)
  const selectedConfirmationRead = confirmationRead?.epoch === epoch
    && confirmationRead.goalId === selectedGoal?.id ? confirmationRead : null
  const currentConfirmation = selectedConfirmationRead?.evidence ?? null
  const confirmationCurrent = selectedConfirmationRead?.kind === 'ready'
    && selectedConfirmationRead.source === goalObservation && goalsCurrent

  useEffect(() => subscribeObserverFrames((frame) => {
    if (!currentConfirmation || !isEpochCurrent(epoch)) return
    const topics = extractObserverTopics(frame)
    if (!topics.some((topic) => goalTopics.includes(topic))) return
    const data = isRecord(frame.data) ? frame.data : null
    const payload = isRecord(data?.payload) ? data.payload : data
    const goalId = asNonEmptyString(payload?.goal_id)
    if (!goalId || goalId === currentConfirmation.goalId) {
      const revision = asNonEmptyString(payload?.criterion_revision) ?? asNonEmptyString(payload?.revision)
      setLiveConfirmRev(revision ?? `${currentConfirmation.criterionRevision}:sse-${Date.now()}`)
    }
  }), [currentConfirmation, epoch])
  const verification = selectedGoal?.verification
  const timing = verification?.state === 'current' ? verification.timing : undefined
  const observedTiming = goalsCurrent && (
    (selectedGoal?.phase === 'Completed' && timing?.stage === 'confirmed')
    || (selectedGoal?.phase === 'Awaiting_confirmation' && timing?.stage === 'awaiting_operator')
  ) ? timing : undefined
  const currentCompletion = verification?.state === 'current' ? verification.completion : null
  const confirmation = selectedGoal?.phase === 'Completed' && currentCompletion?.state === 'proven'
    ? currentCompletion.confirmation ?? null : null
  const selectedDetailRef = selectedGoal ? goalRead?.detailRefs.get(selectedGoal.id) ?? null : null
  // While a Goal awaits confirmation, an admin reads the evidence from the
  // confirmation read below, which the confirm action is locked to. Everyone
  // else reads the same verdict here.
  const proof = verification?.state === 'stale' ? verification.historical
    : verification?.state === 'current' && (selectedGoal?.phase !== 'Awaiting_confirmation' || !canAdminGoal)
      ? verification.completion : null
  const isStaleProof = verification?.state === 'stale'
  const proofHeading = isStaleProof
    ? '이전 기준 검증 기록'
    : proof?.state === 'refuted'
      ? '검증 반증 사유'
      : '검증 증거'

  const loadConfirmation = useCallback(async (goalId: string, source: Observed<GoalListRead>) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !isEpochCurrent(epoch) || source.kind !== 'value' || source.stale) return
    confirmAbortRef.current?.abort()
    const controller = new AbortController()
    confirmAbortRef.current = controller
    const { signal } = controller
    const owner = { epoch, goalId, source }
    const retainEvidence = (previous: ConfirmationRead | null): GoalConfirmationEvidence | null =>
      previous?.epoch === epoch && previous.goalId === goalId ? previous.evidence : null
    const isTransientFailure = (kind: string): boolean =>
      kind === 'network' || kind === 'timeout' || kind === 'server'

    setConfirmationRead((previous) => ({ ...owner, kind: 'loading', evidence: retainEvidence(previous) }))

    const wsRes = await readWorkspacePrecondition(undefined, { requireRuntimeInstanceId: true })
    if (signal.aborted || !isEpochCurrent(epoch)) return
    if (!wsRes.ok) {
      const keep = isTransientFailure(wsRes.error.kind)
      setConfirmationRead((previous) => ({
        ...owner,
        kind: 'failed',
        message: wsRes.error.message,
        evidence: keep ? retainEvidence(previous) : null,
      }))
      return
    }
    const params = new URLSearchParams({
      goal_id: goalId,
      expected_base_path: wsRes.value.base_path,
      expected_masc_root: wsRes.value.masc_root,
    })
    const res = await apiGet<unknown>(`/api/v1/goals/confirmation?${params.toString()}`, { signal })
    if (signal.aborted || !isEpochCurrent(epoch)) return
    if (!res.ok) {
      const keep = isTransientFailure(res.error.kind)
      setConfirmationRead((previous) => ({
        ...owner,
        kind: 'failed',
        message: res.error.message,
        evidence: keep ? retainEvidence(previous) : null,
      }))
      return
    }
    const decoded = decodeGoalConfirmation(res.value, goalId, wsRes.value)
    if (!decoded.ok) {
      setConfirmationRead({
        ...owner,
        kind: 'failed',
        message: decoded.error,
        evidence: null,
      })
      return
    }
    setConfirmationRead({ ...owner, kind: 'ready', evidence: decoded.value })
    setLiveConfirmRev(decoded.value.criterionRevision)
  }, [epoch, canAdminGoal])

  useEffect(() => {
    setTransitionNote('')
    setActionFeedback(null)
  }, [selectedGoal?.id])

  useEffect(() => {
    if (canAdminGoal && selectedGoal && selectedGoal.phase === 'Awaiting_confirmation') {
      void loadConfirmation(selectedGoal.id, goalObservation)
    } else if (!canAdminGoal) {
      confirmAbortRef.current?.abort()
      setConfirmationRead(null)
    }
    return () => confirmAbortRef.current?.abort()
  }, [selectedGoal?.id, selectedGoal?.phase, goalObservation, loadConfirmation, canAdminGoal])

  const handleCreateGoal = async (e: SyntheticEvent) => {
    e.preventDefault()
    if (!canWriteWorkspaceContent(authSession.peek()) || !isEpochCurrent(epoch) || creating) return
    setCreateError(null)
    const validated = validateNewGoalInput({
      title,
      measureKind,
      condition,
      noun,
      total,
      unit,
      direction,
      target,
      procedure,
      priority,
    })
    if (!validated.ok) {
      setCreateError(validated.error)
      return
    }
    setCreating(true)
    const wsRes = await readWorkspacePrecondition()
    if (!isEpochCurrent(epoch)) return
    if (!wsRes.ok) {
      setCreating(false)
      setCreateError(wsRes.error.message)
      return
    }
    const goalId = `goal-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`
    const callRes = await callMcpToolViaCore('masc_goal_upsert', {
      id: goalId,
      if_absent: true,
      expected_workspace: toExpectedWorkspaceBody(wsRes.value),
      title: validated.value.title,
      measure: validated.value.measure,
      procedure: validated.value.procedure,
      priority: validated.value.priority,
    })
    if (!isEpochCurrent(epoch)) return
    setCreating(false)
    if (!callRes.ok) {
      setCreateError(callRes.error.message)
      return
    }
    pushShellToast(`목표 "${validated.value.title}" 생성 완료`, 'success')
    setTitle('')
    setCondition('')
    setNoun('')
    setProcedure('')
    setShowCreate(false)
    resourceCache.invalidateTopic('goals')
    void loadData('manual')
  }

  const handleTransition = async (goal: GoalItem, action: GoalAction) => {
    if (!canWriteWorkspaceContent(authSession.peek()) || !isEpochCurrent(epoch) || !goalsCurrent || actionBusy !== null) return
    setActionBusy(action)
    setActionFeedback(null)
    const wsRes = await readWorkspacePrecondition()
    if (!isEpochCurrent(epoch)) return
    if (resourceCache.peek(goalListKey) !== goalsRecorded || selectedGoalRef.current !== goal.id) {
      setActionBusy(null)
      setActionFeedback({ kind: 'err', message: '목표 정보가 변경되었습니다. 최신 상태를 확인한 뒤 다시 실행하세요.' })
      return
    }
    if (!wsRes.ok) {
      setActionBusy(null)
      setActionFeedback({ kind: 'err', message: wsRes.error.message })
      return
    }
    const body: Record<string, unknown> = {
      goal_id: goal.id,
      action,
      expected_workspace: toExpectedWorkspaceBody(wsRes.value),
    }
    if (transitionNote.trim()) body.note = transitionNote.trim()
    const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_goal_transition', body)
    if (!isEpochCurrent(epoch)) return
    setActionBusy(null)
    if (!res.ok) {
      setActionFeedback({ kind: 'err', message: `전이 실패 (${action}): ${res.error.message}` })
      return
    }
    setTransitionNote('')
    setActionFeedback(null)
    pushShellToast(`${goal.id} → ${action} 전이 적용됨`, 'success')
    resourceCache.invalidateTopic('goals')
    void loadData('manual')
  }

  const handleConfirmCompletion = async () => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    const confirmation = currentConfirmation
    if (!confirmation || !confirmationCurrent || !isEpochCurrent(epoch) || actionBusy !== null
        || resourceCache.peek(goalListKey) !== goalsRecorded
        || selectedGoalRef.current !== confirmation.goalId
        || liveConfirmRev !== confirmation.criterionRevision) return
    setActionBusy('confirm')
    setActionFeedback(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/goals/confirmation', {
      goal_id: confirmation.goalId,
      criterion_revision: confirmation.criterionRevision,
      request_id: confirmation.requestId,
      verification_run_id: confirmation.verificationRunId,
      expected_workspace: confirmation.workspace,
      expected_operator_id: confirmation.inspectionOperatorId,
      expected_runtime_instance_id: confirmation.runtimeInstanceId,
    })
    if (!isEpochCurrent(epoch)) return
    setActionBusy(null)
    if (!res.ok) {
      setActionFeedback({ kind: 'err', message: `완료 확정 실패: ${res.error.message}` })
      return
    }
    setActionFeedback(null)
    pushShellToast(`목표 ${confirmation.goalId} 최종 완료 확정됨`, 'success')
    resourceCache.invalidateTopic('goals')
    void loadData('manual')
  }

  const copyText = async (label: string, text: string) => {
    if (!text) return
    if (await copyToClipboard(text)) {
      setActionFeedback(null)
      pushShellToast(`${label} 복사됨`, 'success')
    } else {
      setActionFeedback({ kind: 'err', message: `${label} 복사에 실패했습니다. 직접 선택해 복사해 주세요.` })
    }
  }

  const handleVerificationVerdict = async (
    req: VerificationRequestItem,
    verdict: 'approve' | 'reject',
  ) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    if (!isEpochCurrent(epoch) || !goalsCurrent || !verificationsCurrent || actionBusy !== null
        || resourceCache.peek(goalListKey) !== goalsRecorded
        || resourceCache.peek(verificationListKey) !== verificationObservation
        || selectedGoalRef.current !== selectedGoal?.id) return
    const reason = (verdictReasonByReq[req.requestId] ?? '').trim()
    if (verdict === 'reject' && !reason) {
      setActionFeedback({ kind: 'err', message: '반려(reject) 시 사유를 반드시 입력해야 합니다.' })
      return
    }
    setActionBusy(`verif:${req.requestId}`)
    setActionFeedback(null)
    const body: Record<string, unknown> = {
      task_id: req.taskId,
      verification_id: req.requestId,
      verdict,
    }
    if (verdict === 'reject') body.reason = reason
    const res = await apiMutate<unknown>('POST', '/api/v1/verification/verdict', body)
    if (!isEpochCurrent(epoch)) return
    setActionBusy(null)
    if (!res.ok) {
      setActionFeedback({ kind: 'err', message: `검증 판정 실패: ${res.error.message}` })
      return
    }
    setActionFeedback(null)
    pushShellToast(`검증 ${req.requestId} (${req.taskId}) ${verdict === 'approve' ? '승인' : '반려'} 완료`, 'success')
    resourceCache.invalidateTopic('verification')
    void loadData('manual')
  }

  // Strictly scope verifications to the selected goal's linked tasks (zero cross-goal fallback!)
  const relatedVerifications = useMemo(() => {
    if (!selectedGoal) return []
    const linkedIds = new Set(selectedGoal.linkedTasks.map((t) => t.id))
    return verificationRows.filter((v) => linkedIds.has(v.taskId))
  }, [verificationRows, selectedGoal])
  // A count of related verifications is a fact only when both reads are current
  // and complete; otherwise an empty or partial list would read as "none".
  const relatedVerificationsKnown = verificationsCurrent && goalsCurrent
    && !verificationRead?.incomplete && !taskLinksIncomplete

  const goalSyncPill = readSyncPill('목표 목록', goalObservation, goalsLate)
  const verifSyncPill = canReadVerificationList ? readSyncPill('검증 목록', verificationObservation, verificationsLate) : null
  const confirmationSyncPill: SyncPillState | null = canReadMember && currentConfirmation !== null
    ? selectedConfirmationRead?.kind === 'loading'
      ? { tone: 'info', text: '증거 확인 중…' }
      : !confirmationCurrent
        ? { tone: 'warn', text: '증거 · 마지막 조회' }
        : null
    : null

  const masterPane = html`
    <div className="wk-pane-col">
      <div className="wk-pane-head">
        <h2 className="wk-pane-title">Goals <span className="wk-chip-count">(${goalCountsKnown ? filteredGoals.length : '—'})</span></h2>
        <div className="wk-pane-status-slot">
          ${renderSyncPill(goalSyncPill)}
        </div>
        <div className="wk-actions">
          ${canWriteGoals && html`
            <button type="button" className="btn-primary" onClick=${() => setShowCreate((v) => !v)}>
              ${showCreate ? '닫기' : '+ 새 목표'}
            </button>
          `}
          <${RefreshButton} onRefresh=${() => loadData('manual')} />
        </div>
      </div>

      <div className="wk-filter-bar">
        <div className="wk-filter-row">
          <${PopoverMenu}
            triggerLabel=${`단계: ${phaseFilterLabel(phaseFilter)} (${goalCountsKnown ? phaseCounts[phaseFilter] : '—'}) ▾`}
            triggerClassName="btn-ghost"
            triggerTestId="goals-phase-filter"
            popoverTestId="goals-phase-filter-menu"
            ariaLabel="목표 단계 필터"
            items=${[
              {
                id: 'OPEN',
                testId: 'goals-phase-OPEN',
                label: `${phaseFilterLabel('OPEN')} (${goalCountsKnown ? phaseCounts.OPEN : '—'})`,
                active: phaseFilter === 'OPEN',
                onSelect: () => setPhaseFilter('OPEN'),
              },
              {
                id: 'ALL',
                testId: 'goals-phase-ALL',
                label: `${phaseFilterLabel('ALL')} (${goalCountsKnown ? phaseCounts.ALL : '—'})`,
                active: phaseFilter === 'ALL',
                onSelect: () => setPhaseFilter('ALL'),
              },
              ...GOAL_PHASES.map((phase) => ({
                id: phase,
                testId: `goals-phase-${phase}`,
                label: `${goalPhaseLabel(phase)} (${goalCountsKnown ? phaseCounts[phase] : '—'})`,
                active: phaseFilter === phase,
                onSelect: () => setPhaseFilter(phase),
              })),
            ]}
          />
          <input
            type="search"
            className="wk-input wk-filter-search"
            placeholder="목표 제목, ID, 측정 조건 검색…"
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
            aria-label="목표 검색"
          />
        </div>
        ${goalRead && goalRead.rejectedCount > 0 && html`
          <div className="wk-notice wk-notice--warn" role="status">
            형식이 올바르지 않은 목표 ${goalRead.rejectedCount}건을 읽지 못했습니다.
          </div>
        `}
      </div>

      ${canWriteGoals && showCreate && html`
        <form className="wk-form wk-inset" onSubmit=${handleCreateGoal}>
          <div className="wk-section-title">새 목표 생성</div>
          <div className="wk-field">
            <label htmlFor="goal-title">제목</label>
            <input
              id="goal-title"
              className="wk-input"
              required
              value=${title}
              onInput=${(e: SyntheticEvent) => setTitle((e.target as HTMLInputElement).value)}
              placeholder="예: 대시보드 DOM 1,200 이하 달성"
            />
          </div>
          <div className="wk-form-grid">
            <div className="wk-field">
              <label htmlFor="goal-measure-kind">성공 조건 유형</label>
              <select
                id="goal-measure-kind"
                className="wk-select"
                value=${measureKind}
                onChange=${(e: SyntheticEvent) => setMeasureKind((e.target as HTMLSelectElement).value as 'done_when' | 'count' | 'quantity')}
              >
                <option value="done_when">완료 조건</option>
                <option value="count">개수 달성</option>
                <option value="quantity">수량 기준</option>
              </select>
            </div>
            <div className="wk-field">
              <label htmlFor="goal-priority">우선순위 (1=최고)</label>
              <input
                id="goal-priority"
                type="number"
                min="1"
                max="5"
                className="wk-input tnum"
                value=${priority}
                onInput=${(e: SyntheticEvent) => setPriority(Number((e.target as HTMLInputElement).value))}
              />
            </div>
          </div>

          ${measureKind === 'done_when' && html`
            <div className="wk-field">
              <label htmlFor="goal-measure-cond">완료 조건</label>
              <input
                id="goal-measure-cond"
                className="wk-input"
                value=${condition}
                onInput=${(e: SyntheticEvent) => setCondition((e.target as HTMLInputElement).value)}
                placeholder="참/거짓으로 판정 가능한 한 줄 조건"
              />
            </div>
          `}
          ${measureKind === 'count' && html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="goal-measure-noun">단위 명사</label>
                <input id="goal-measure-noun" className="wk-input" value=${noun} onInput=${(e: SyntheticEvent) => setNoun((e.target as HTMLInputElement).value)} placeholder="예: PR" />
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-total">목표 개수</label>
                <input id="goal-measure-total" type="number" min="1" className="wk-input tnum" value=${total} onInput=${(e: SyntheticEvent) => setTotal((e.target as HTMLInputElement).value)} />
              </div>
            </div>
          `}
          ${measureKind === 'quantity' && html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="goal-measure-dir">방향</label>
                <select id="goal-measure-dir" className="wk-select" value=${direction} onChange=${(e: SyntheticEvent) => setDirection((e.target as HTMLSelectElement).value as 'at_least' | 'at_most')}>
                  <option value="at_least">이상 (≥)</option>
                  <option value="at_most">이하 (≤)</option>
                </select>
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-target">목표 수치</label>
                <input id="goal-measure-target" type="number" step="any" className="wk-input tnum" value=${target} onInput=${(e: SyntheticEvent) => setTarget((e.target as HTMLInputElement).value)} />
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-unit">단위</label>
                <input id="goal-measure-unit" className="wk-input" value=${unit} onInput=${(e: SyntheticEvent) => setUnit((e.target as HTMLInputElement).value)} placeholder="예: ms, KB" />
              </div>
            </div>
          `}

          <div className="wk-field">
            <label htmlFor="goal-procedure">측정 절차 (필수)</label>
            <textarea
              id="goal-procedure"
              className="wk-textarea"
              value=${procedure}
              onInput=${(e: SyntheticEvent) => setProcedure((e.target as HTMLTextAreaElement).value)}
              onKeyDown=${(e: ReactKeyboardEvent) => {
                if (isImeComposing(e)) return
                if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !creating) {
                  e.preventDefault()
                  void handleCreateGoal(e)
                }
              }}
              placeholder="Verifier가 실재성·도달 가능성을 검증할 수 있는 구체적 측정 절차"
            />
          </div>
          ${createError && html`<div className="wk-notice wk-notice--err" role="alert">${createError}</div>`}
          <div className="wk-actions">
            <button type="submit" className="btn-primary" disabled=${creating}>
              ${creating ? '생성 중…' : '목표 저장'}
            </button>
            <button type="button" className="btn-ghost" onClick=${() => setShowCreate(false)}>취소</button>
          </div>
        </form>
      `}

      ${showReadAlert('목표 목록', goalObservation, goalRead !== null)}

      ${goalRead && html`
            <${VirtualList}
              items=${filteredGoals}
              estimateSize=${96}
              height="100%"
              ariaLabel="목표 목록"
              keyboardNavigation=${true}
              getItemKey=${(g: GoalItem) => g.id}
              empty=${goalsCurrent && html`<div className="wk-detail-pad"><span className="dtable-absent">${goals.length > 0
                // Goals were read and the filter or search left none: say so,
                // so an empty list is not read as no Goals at all.
                ? `읽은 목표 ${goals.length}건 중 조건에 맞는 것이 없습니다.`
                : goalRead.rejectedCount > 0 ? '읽은 범위에 표시할 목표가 없습니다.' : '표시할 목표가 없습니다.'}</span></div>`}
              renderItem=${(g: GoalItem) => html`
                <button
                  type="button"
                  className="wk-row-btn wk-goal-row"
                  data-selected=${selectedGoal?.id === g.id ? 'true' : 'false'}
                  onClick=${() => setSelectedGoalId(g.id)}
                >
                  <div className="wk-row-top">
                    <span className="wk-row-title" title=${g.title}>${g.title}</span>
                    <span className=${`wk-badge wk-badge--${goalPhaseTone(g.phase)}`}>
                      ${goalPhaseLabel(g.phase)}
                      ${g.resumePhase ? ` ↩ ${g.resumePhase}` : ''}
                    </span>
                  </div>
                  ${g.measureText && html`
                    <div className="wk-goal-measure" title=${g.measureText}>${g.measureText}</div>
                  `}
                  <div className="wk-row-meta">
                    <span className="mono">P${g.priority}</span>
                    <span className="tnum">Tasks: ${formatObserved(g.linkedTaskCount)}</span>
                    ${g.pendingApprovalCount !== null && g.pendingApprovalCount > 0 && html`
                      <span className="wk-badge wk-badge--warn tnum">승인 대기 ${g.pendingApprovalCount}</span>
                    `}
                    ${g.activity.kind === 'observed' && html`
                      <span className="tnum">마지막 활동 <${GoalActivityAge} activity=${g.activity} /></span>
                    `}
                    ${g.criterionVerdict.kind === 'viable' && html`<span className="wk-badge wk-badge--ok">기준 적합</span>`}
                    ${g.criterionVerdict.kind === 'needs_revision' && html`<span className="wk-badge wk-badge--err">기준 수정 필요</span>`}
                  </div>
                </button>
              `}
            />
          `}
    </div>
  `

  const detailPane = selectedGoal
    ? html`
        <div className="wk-detail-pad">
          <div className="wk-section-head">
            <div className="wk-min-w-0">
              <div className="mono wk-sub-id">${selectedGoal.id}</div>
              <h2 className="wk-heading">${selectedGoal.title}</h2>
            </div>
            <div className="wk-actions">
              <span className=${`wk-badge wk-badge--${goalPhaseTone(selectedGoal.phase)}`}>
                ${goalPhaseLabel(selectedGoal.phase)}
                ${selectedGoal.resumePhase ? ` (보존: ${selectedGoal.resumePhase})` : ''}
              </span>
              <${PopoverMenu}
                align="right"
                triggerLabel="⋯"
                triggerClassName="btn-ghost"
                triggerTestId="goal-detail-actions"
                popoverTestId="goal-detail-actions-menu"
                ariaLabel="목표 추가 작업"
                items=${[
                  {
                    id: 'copy-id',
                    testId: 'goal-action-copy-id',
                    label: 'ID 복사',
                    description: selectedGoal.id,
                    onSelect: () => void copyText('목표 ID', selectedGoal.id),
                  },
                  {
                    id: 'candle',
                    testId: 'goal-action-candle',
                    label: 'Candle 지급 보기 →',
                    onSelect: () => props.onNavigate(entityPath(ROUTE.workCandle, selectedGoal.id)),
                  },
                  {
                    id: 'inspect',
                    testId: 'goal-action-inspect',
                    label: '원본 검사',
                    onSelect: () => props.onInspect({
                      title: `Goal: ${selectedGoal.title}`,
                      subtitle: `${selectedGoal.id} · ${selectedGoal.phase}`,
                      kind: 'goal',
                      data: selectedGoal,
                    }),
                  },
                ]}
              />
            </div>
          </div>

          ${actionFeedback && html`
            <div className="wk-notice wk-notice--err" role="alert">
              ${actionFeedback.message}
            </div>
          `}

          <div className="wk-kv-grid">
            <div className="wk-kv">
              <span className="wk-kv-k">성공 조건</span>
              <span className="wk-kv-v">${selectedGoal.measureText}</span>
            </div>
            <div className="wk-kv">
              <span className="wk-kv-k">우선순위 / 마감</span>
              <span className="wk-kv-v tnum">P${selectedGoal.priority} · ${selectedGoal.dueDate ?? '없음'}</span>
            </div>
            <div className="wk-kv">
              <span className="wk-kv-k">연결 Task</span>
              <span className="wk-kv-v tnum">${formatObserved(selectedGoal.linkedTaskCount)}</span>
            </div>
            ${observedTiming && html`
              <div className="wk-kv">
                <span className="wk-kv-k">생성부터 증명까지</span>
                <span className="wk-kv-v tnum">${formatDuration(observedTiming.creationToProofSeconds)}</span>
              </div>
              <div className="wk-kv">
                <span className="wk-kv-k">${observedTiming.stage === 'confirmed' ? '증명 후 운영자 확인까지' : '증명 판정 시각'}</span>
                <span className="wk-kv-v tnum">${observedTiming.stage === 'confirmed'
                  ? formatDuration(observedTiming.proofToConfirmationSeconds)
                  : observedTiming.provenAt === null ? '확인 필요'
                    : html`<${TimeAgo} timestamp=${observedTiming.provenAt} mode="both" />`}</span>
              </div>
            `}
            ${confirmation && html`
              <div className="wk-kv" data-testid="goal-confirmed-by">
                <span className="wk-kv-k">완료 확인</span>
                <span className="wk-kv-v">${confirmation.operatorId} · <${TimeAgo} timestamp=${confirmation.confirmedAt} mode="both" /></span>
              </div>
            `}
            <div className="wk-kv">
              <span className="wk-kv-k">승인 대기</span>
              <span className="wk-kv-v tnum">${selectedGoal.pendingApprovalCount === null ? '확인 불가' : `${selectedGoal.pendingApprovalCount}건`}</span>
            </div>
            <div className="wk-kv">
              <span className="wk-kv-k">마지막 활동</span>
              <span className="wk-kv-v tnum">${goalActivityText(selectedGoal.activity)}</span>
            </div>
          </div>

          <section className="wk-section" aria-label="측정 절차 및 기준 심사">
            <div className="wk-section-head">
              <h3 className="wk-section-title">측정 절차 및 기준 심사</h3>
              ${selectedGoal.criterionVerdict.kind === 'viable' && html`<span className="wk-badge wk-badge--ok">Viable</span>`}
              ${selectedGoal.criterionVerdict.kind === 'needs_revision' && html`<span className="wk-badge wk-badge--err">Needs Revision</span>`}
              ${selectedGoal.criterionVerdict.kind === 'pending' && html`<span className="wk-badge wk-badge--idle">${selectedGoal.criterionVerdict.state}</span>`}
              ${selectedGoal.criterionVerdict.kind === 'unavailable' && html`<span className="wk-badge wk-badge--warn">Unavailable</span>`}
              <button
                type="button"
                className="btn-ghost"
                aria-label="측정 절차 복사"
                title="측정 절차 복사"
                disabled=${!selectedGoal.procedure}
                onClick=${() => void copyText('측정 절차', selectedGoal.procedure)}
              >
                복사
              </button>
            </div>
            <${MarkdownContent} class="wk-prose" text=${selectedGoal.procedure || '측정 절차 없음'} document onNavigate=${props.onNavigate} />
            <${MarkdownContent} class="wk-muted-sm" text=${
              selectedGoal.criterionVerdict.kind === 'viable' || selectedGoal.criterionVerdict.kind === 'needs_revision'
                ? selectedGoal.criterionVerdict.reason
                : selectedGoal.criterionVerdict.kind === 'unavailable'
                  ? selectedGoal.criterionVerdict.detail
                  : (selectedGoal.criterionVerdict.detail ?? 'Verifier 기준 심사 대기 중')
            } />
            ${selectedGoal.lastReviewNote && html`
              <div className="wk-notice">최근 전환 메모<${MarkdownContent} text=${selectedGoal.lastReviewNote} /></div>
            `}
            ${selectedDetailRef && html`
              <${GoalLatestMeasurement} goal=${selectedDetailRef} onNavigate=${props.onNavigate} />
            `}
          </section>

          <${WorkMaterials} key=${`${epoch}:${selectedGoal.id}`}
            target=${{ kind: 'goal', id: selectedGoal.id }} onNavigate=${props.onNavigate} />

          ${canWriteGoals && html`<section className="wk-section" aria-label="목표 단계 전환">
            <h3 className="wk-section-title">단계 전환</h3>
            <input
              type="text"
              className="wk-input"
              placeholder="전환 사유/메모 (선택)"
              value=${transitionNote}
              onInput=${(e: SyntheticEvent) => setTransitionNote((e.target as HTMLInputElement).value)}
              aria-label="단계 전환 메모"
            />
            <div className="wk-actions">
              ${availableGoalActions(selectedGoal.phase).map((act) => html`
                <button
                  key=${act}
                  type="button"
                  className=${act === 'drop' || act === 'block' ? 'wk-btn-danger' : act === 'request_complete' ? 'btn-primary' : 'btn-ghost'}
                  disabled=${actionBusy !== null || !goalsCurrent}
                  onClick=${() => void handleTransition(selectedGoal, act)}
                >
                  ${actionBusy === act ? '처리 중…' : actionLabel(act)}
                </button>
              `)}
            </div>
          </section>`}

          ${!sharedReadOnly && selectedGoal.phase === 'Awaiting_confirmation' && html`
            <section className="wk-section" aria-label="목표 최종 완료 확인">
              <div className="wk-section-head">
                <h3 className="wk-section-title">Goal Completion Confirmation</h3>
                <div className="wk-pane-status-slot">
                  ${renderSyncPill(confirmationSyncPill)}
                </div>
                ${currentConfirmation && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    aria-label="완료 증거 복사"
                    title="완료 증거 복사"
                    onClick=${() => void copyText('완료 증거', currentConfirmation.evidence)}
                  >
                    증거 복사
                  </button>
                `}
                ${canAdminGoal && html`
                  <button type="button" className="btn-ghost" disabled=${!goalsCurrent} onClick=${() => void loadConfirmation(selectedGoal.id, goalObservation)}>
                    증거 다시 읽기
                  </button>
                `}
              </div>
              ${!canAdminGoal && html`
                <div className="wk-notice wk-notice--info" data-testid="goal-confirm-admin-locked">
                  최종 완료 확정은 관리자만 할 수 있습니다.
                </div>
              `}
              ${!currentConfirmation && selectedConfirmationRead?.kind === 'loading' && html`
                <span className="dtable-absent" role="status"><${InlineSpinner} /> Verifier 증명 증거 불러오는 중…</span>
              `}
              ${selectedConfirmationRead?.kind === 'failed' && html`
                <div className="wk-notice wk-notice--err" role="alert">${selectedConfirmationRead.message}</div>
              `}
              ${currentConfirmation && html`
                <div className="wk-muted-sm">
                  증명 주체: <strong>${currentConfirmation.actor}</strong> (${currentConfirmation.authorityKind}) · 기록: ${formatRelativeTime(currentConfirmation.recordedAt)}
                </div>
                <${MarkdownContent} class="wk-prose" text=${currentConfirmation.evidence} />
                <${TargetLockedAction}
                  target=${{
                    workspaceId: activeWorkspaceId.peek(),
                    keeper: currentConfirmation.actor,
                    requestId: currentConfirmation.requestId,
                    revision: currentConfirmation.criterionRevision,
                  }}
                  currentRevision=${liveConfirmRev ?? currentConfirmation.criterionRevision}
                  lockedEpoch=${epoch}
                  onRefresh=${() => {
                    if (goalsCurrent) void loadConfirmation(selectedGoal.id, goalObservation)
                    else void loadData('manual')
                  }}
                >
                  <button
                    type="button"
                    className="wk-btn-ok"
                    disabled=${actionBusy !== null || !confirmationCurrent}
                    onClick=${() => void handleConfirmCompletion()}
                  >
                    ${actionBusy === 'confirm' ? '확정 중…' : '최종 완료 확정 (Confirm Completion)'}
                  </button>
                <//>
              `}
            </section>
          `}

          ${(proof?.state === 'proven' || proof?.state === 'refuted') && html`
            <details
              key=${selectedGoal.id}
              className="ap-disclosure"
              data-testid="goal-verification-evidence-disclosure"
              aria-label=${isStaleProof ? '이전 기준 검증 기록' : '목표 검증 증거'}
              open=${proof.state === 'refuted'}
            >
              <summary className="ap-disclosure-trigger">
                <span>
                  ${proofHeading} · ${proof.state === 'proven' ? '증명됨' : '반증됨'} (${proof.actor})
                </span>
                <span aria-hidden="true">▸</span>
              </summary>
              <div className="ap-disclosure-body">
                <div className="wk-section-head">
                  <div className="wk-muted-sm">
                    ${proof.state === 'proven' ? '증명됨' : '반증됨'} · ${proof.actor} · ${formatRelativeTime(proof.recordedAt)}
                    · 검증 실행 <span className="mono" data-testid="goal-verification-run-id">${proof.runId}</span>
                  </div>
                  <button
                    type="button"
                    className="btn-ghost"
                    aria-label="검증 증거 복사"
                    title="검증 증거 복사"
                    onClick=${() => void copyText('검증 증거', proof.evidence)}
                  >
                    증거 복사
                  </button>
                </div>
                ${canReadVerificationList && selectedDetailRef && html`<${GoalProofRun} goal=${selectedDetailRef} />`}
                <${MarkdownContent} class="wk-prose" text=${proof.evidence} />
                ${proof.state === 'refuted' && proof.reason && html`<${MarkdownContent} class="wk-notice" text=${proof.reason} />`}
              </div>
            </details>
          `}

          <section className="wk-section" aria-label="연결된 Task">
            <div className="wk-section-head">
              <h3 className="wk-section-title">연결된 Task (${taskLinksIncomplete || !goalsCurrent ? '—' : selectedGoal.linkedTasks.length})</h3>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => props.onNavigate(ROUTE.workTasks)}
              >
                전체 Task 보기 →
              </button>
            </div>
            ${taskLinksIncomplete && html`
              <div className="wk-notice wk-notice--warn" role="status">연결된 Task 목록을 모두 확인하지 못했습니다.</div>
            `}
            ${selectedGoal.linkedTasks.length === 0
              ? !taskLinksIncomplete && goalsCurrent && html`<span className="dtable-absent">연결된 Task가 없습니다.</span>`
              : html`
                  <div className="wk-stack-1">
                    ${selectedGoal.linkedTasks.map((t) => html`
                      <button
                        key=${t.id}
                        type="button"
                        className="wk-row-btn wk-linked-row"
                        onClick=${() => props.onNavigate(entityPath(ROUTE.workTasks, t.id))}
                      >
                        <div className="wk-row-top">
                          <span className="wk-row-title">${t.title}</span>
                          <span className="wk-badge">${t.status}</span>
                        </div>
                        <div className="wk-row-meta">
                          <span className="mono">${t.id}</span>
                          ${t.assignee ? html`<${KeeperBadge} id=${t.assignee} size="sm" />` : html`<span>미배정</span>`}
                        </div>
                      </button>
                    `)}
                  </div>
                `}
          </section>

          <section className="wk-section" aria-label="연결 Task 검증 판정">
            <div className="wk-section-head">
              <h3 className="wk-section-title">Verification Verdicts <span className="wk-chip-count">(${relatedVerificationsKnown ? relatedVerifications.length : '—'})</span></h3>
              <div className="wk-pane-status-slot">
                ${renderSyncPill(verifSyncPill)}
              </div>
              ${canReadVerificationList && html`
                <button type="button" className="btn-ghost" onClick=${() => void refreshVerificationList('manual')}>검증 다시 읽기</button>
              `}
            </div>
            ${!canReadVerificationList
              ? html`<div className="wk-notice wk-notice--info">${sharedReadOnly
                ? '이 서버는 검증 대기열을 제공하지 않습니다.'
                : '워크스페이스 구성원(Admin/Worker)만 검증 대기열을 조회할 수 있습니다.'}</div>`
              : html`
                  ${showReadAlert('검증 목록', verificationObservation, verificationRead !== null)}
                  ${verificationRead?.recovery && html`
                    <div className="wk-notice wk-notice--warn" role="status">현재 검증 목록 조회 불가 · 복구 스냅샷 표시 중</div>
                  `}
                  ${verificationRead?.incomplete && html`
                    <div className="wk-notice wk-notice--warn" role="status">검증 목록의 일부만 확인되었습니다.</div>
                  `}
                  ${relatedVerifications.length === 0 && verificationsCurrent && goalsCurrent && html`
                    <span className="dtable-absent">${verificationRead?.incomplete || taskLinksIncomplete
                      ? '읽은 범위에 이 목표의 검증 제출이 없습니다.'
                      : '이 목표에 연결된 Task의 대기 중인 검증 제출이 없습니다.'}</span>
                  `}
                  ${relatedVerifications.map((req) => {
                    const reviewLabel = reviewObservationLabel(req.review)
                    const reviewDetail = reviewObservationDetail(req.review)
                    return html`
                    <div key=${req.requestId} className="wk-subcard">
                      <div className="wk-row-top">
                        <strong>${req.taskTitle}</strong>
                        <span className="mono wk-sub-id">${req.requestId}</span>
                      </div>
                      <div className="wk-row-meta">
                        <span>제출: <${KeeperBadge} id=${req.submittedBy} size="sm" /></span>
                        <span>Task: <span className="mono">${req.taskId}</span></span>
                        ${req.review.kind === 'running' && verificationsCurrent
                          ? html`<span className="wk-badge wk-badge--info"><${InlineSpinner} /> ${reviewLabel}</span>`
                          : reviewLabel !== null && html`<span className="wk-badge">${req.review.kind === 'running'
                            ? `마지막 관측 · ${reviewLabel}` : reviewLabel}</span>`}
                      </div>
                      ${reviewDetail !== null && html`<div className="wk-muted-sm">${reviewDetail}</div>`}
                      <${VerificationSubmission} request=${req} />
                      ${canAdminGoal
                        ? html`
                            <input
                              type="text"
                              className="wk-input"
                              placeholder="반려 사유 (reject 시 필수)"
                              value=${verdictReasonByReq[req.requestId] ?? ''}
                              onInput=${(e: SyntheticEvent) => setVerdictReasonByReq((prev) => ({
                                ...prev,
                                [req.requestId]: (e.target as HTMLInputElement).value,
                              }))}
                              aria-label=${`검증 ${req.requestId} 반려 사유`}
                            />
                            <div className="wk-actions">
                              <button
                                type="button"
                                className="wk-btn-ok"
                                disabled=${actionBusy !== null || !goalsCurrent || !verificationsCurrent}
                                onClick=${() => void handleVerificationVerdict(req, 'approve')}
                              >
                                검증 승인
                              </button>
                              <button
                                type="button"
                                className="wk-btn-danger"
                                disabled=${actionBusy !== null || !goalsCurrent || !verificationsCurrent}
                                onClick=${() => void handleVerificationVerdict(req, 'reject')}
                              >
                                검증 반려
                              </button>
                            </div>
                          `
                        : html`<div className="wk-muted-sm" data-testid="goal-verdict-admin-locked">검증 판정(승인/반려)은 관리자 전용입니다.</div>`}
                    </div>
                  `})}
                `}
            ${canReadVerificationList && selectedDetailRef && html`
              <${GoalVerificationRuns} key=${selectedGoal.id} goal=${selectedDetailRef} />
            `}
          </section>
        </div>
      `
    : linkedGoalAbsent
      ? html`<div className="wk-detail-pad"><${LinkedItemAbsent} kind="목표" id=${selectedGoalId} class="wk-notice wk-notice--warn" /></div>`
      : null

  return html`
    <${MasterDetail}
      splitId="work-goals"
      master=${masterPane}
      detail=${detailPane}
      hasSelection=${selectedGoal !== null || linkedGoalAbsent}
      selectionKey=${selectedGoalId}
      linkedKey=${props.entityId ?? null}
      masterLabel="목표 목록"
      detailLabel="목표 상세"
      emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">목표를 선택하면 단계 전환, 기준 심사, 검증 판정 및 연결 Task를 확인할 수 있습니다.</span></div>`}
    />
  `
}
