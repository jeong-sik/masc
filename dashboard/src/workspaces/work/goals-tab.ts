/**
 * `2 Work > Goals` Tab (`goals-tab.ts`)
 *
 * - `MasterDetail` (42%/58%) + `VirtualList` for bounded DOM (<1,200 nodes).
 * - Strict closed-sum `goal_phase` badges (rejecting legacy `status` field).
 * - Goal writes require both a matching RBAC role and a server that supports the operation.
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
import type { GoalsTabWorkGoal_goal$key } from '../../__generated__/GoalsTabWorkGoal_goal.graphql'
import type { GoalsTabGoalsQuery } from '../../__generated__/GoalsTabGoalsQuery.graphql'
import type { GoalConfirm_goal$key } from '../../__generated__/GoalConfirm_goal.graphql'
import type { GoalEvidenceMeasurement_goal$key } from '../../__generated__/GoalEvidenceMeasurement_goal.graphql'
import type { GoalVerificationRunsSection_goal$key } from '../../__generated__/GoalVerificationRunsSection_goal.graphql'
import type { GoalVerificationRunsProof_goal$key } from '../../__generated__/GoalVerificationRunsProof_goal.graphql'
import { GoalConfirm } from './goal-confirm'
import { GoalLatestMeasurement } from './goal-evidence'
import {
  GoalMeasurementEntry, measured, recordMeasurement, type MeasurementDraft, type MeasurementRequest,
} from './goal-measurement-entry'
import { GoalEditor } from './goal-editor'
import type { GoalEventStatus } from './goal-save'
import { canEditGoal, type GoalEditorTarget } from './goal-editor-fields'
import { editorScope, newGoalTarget, pendingGoalCreation } from './goal-creation'
import { GoalProofRun, GoalVerificationRuns } from './goal-verification-runs'
import { GoalProofSources, type ProofDraft } from './goal-proof-sources'
import { proofFailure, proofReceipt, type ProofRequest } from './goal-proof-request'
import { phaseReceipt, phaseRequest, type GoalDelivery, type PhaseAction, type PhaseRequest } from './goal-transition'
import { useOneWrite } from '../../lib/use-request'
import { mapRelayGoalToItem, mapRelayWorkGoalToItem, readGoalsTabCoreGoal } from './planning-relay'
import {
  authSession, canAccessMemberWorkspace, canManageWorkspaceContent,
  canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent, isSharedWorkspaceReadOnly,
} from '../../core/auth'
import { markViewSynced } from '../../core/observer'
import { useLateRead } from '../../core/late-read'
import {
  observedAbsent, observedFailed, observedLoading, observedUnreported, observedValue,
  resourceCache, type FetchReason, type Observed,
} from '../../core/resource-cache'
import { runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, type ApiError } from '../../core/transport'
import { acceptsVerdict, pendingVerdictTargets, verdictTarget } from './verification-verdict'
import { submitVerdict, taskWriteFailure } from './task-operation'
import { KeeperBadge } from '../../components/keeper-badge'
import { TimeAgo } from '../../components/common/time-ago'
import { VerificationSubmission } from './verification-submission'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { formatDuration, formatRelativeTime } from '../../lib/format-time'
import { reviewObservationDetail, reviewObservationLabel } from '../../lib/review-observation'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { VirtualList } from '../../components/primitives/virtual-list'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast, rereadHitlAfterDecision } from '../../shell/shell-state'
import { createButtonFace } from '../../components/common/list-head-buttons'
import { ReadState } from '../../components/common/read-state'
import { GOAL_PHASES } from '../../lib/goal-phase-tone'
import {
  availableGoalActions,
  goalActivitySourceLabel,
  goalPhaseIsOpen,
  goalPhaseLabel,
  goalPhaseTone,
  readWorkspacePrecondition,
  type GoalAction,
  type GoalActivity,
  type GoalItem,
  type GoalTaskCounts,
  type GoalPhase,
  type VerificationRequestItem,
} from './types'
import { ROUTE, entityPath } from '../../routes/paths'
import { TASK_STATUS_COPY, NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import {
  goalListKey,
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
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'

interface GoalListRead {
  readonly goals: readonly GoalItem[]
  readonly rejectedCount: number
  readonly incompleteTaskLinks: ReadonlySet<string>
  /** Each Goal's reference for the detail parts that read their own fragment, by Goal id. */
  readonly detailRefs: ReadonlyMap<string, GoalDetailRef>
}

/** A Goal as its measurement, its confirmation, its verifier runs and its verdict's run read it. */
type GoalDetailRef = GoalEvidenceMeasurement_goal$key
  & GoalConfirm_goal$key
  & GoalVerificationRunsSection_goal$key
  & GoalVerificationRunsProof_goal$key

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

const goalsTabWorkGoalFragment = graphql`
  fragment GoalsTabWorkGoal_goal on Goal @inline {
    linkedTaskSummary {
      __typename
      ... on GoalLinkedTasksCounted {
        total
        archived
      }
      ... on GoalLinkedTasksUncounted {
        detail
      }
    }
    tasks {
      id
      taskId
      title
      priority
      lifecycle {
        __typename
        ... on TaskAwaitingVerification {
          assigneeName
        }
        ... on TaskClaimed {
          assigneeName
        }
        ... on TaskDone {
          assigneeName
        }
        ... on TaskInProgress {
          assigneeName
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
          ...GoalConfirm_goal
          ...GoalVerificationRunsSection_goal
          ...GoalVerificationRunsProof_goal
        }
      }
      ... on GoalTaskLinksUnavailable {
        detail
        goals {
          ...GoalsTabCoreGoal_goal
          ...GoalEvidenceMeasurement_goal
          ...GoalConfirm_goal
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

function goalTaskCountText(counts: GoalTaskCounts): string {
  switch (counts.kind) {
    case 'counted':
      return String(counts.total)
    case 'uncounted':
      return '집계 실패'
    case 'not_read':
      return '—'
  }
}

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
        const taskCounts: GoalTaskCounts = { kind: 'uncounted', detail: answer.detail }
        const rows = answer.goals.map((ref) => ({
          goal: { ...mapRelayGoalToItem(readGoalsTabCoreGoal(ref)), taskCounts },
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
          const coreRow = readGoalsTabCoreGoal(ref)
          const workRow = readInlineData<GoalsTabWorkGoal_goal$key>(goalsTabWorkGoalFragment, ref)
          return { goal: mapRelayWorkGoalToItem(coreRow, workRow), ref }
        })
        const goals = rows.map((row) => row.goal)
        const incompleteTaskLinks = new Set(
          goals
            .filter((g) => g.taskCounts.kind !== 'counted'
              || g.taskCounts.total !== g.linkedTasks.length + g.taskCounts.archived)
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

interface GoalDraft {
  readonly note: string
  readonly proof: ProofDraft | null
  readonly measurement: MeasurementDraft | null
}

const emptyDraft: GoalDraft = { note: '', proof: null, measurement: null }

function actionLabel(action: PhaseAction): string {
  switch (action) {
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
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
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
      // A change while this read is out queues one more read, which starts
      // as this one ends. The reread has ended once no read is out.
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
  // The list is one that `ReadState` tells of: a reread failed or is late.
  const goalsDoubted = goalObservation.kind !== 'value' || goalsLate
  const goalCountsKnown = goalsCurrent && goalRead?.rejectedCount === 0
  const verificationsCurrent = canReadVerificationList && verificationObservation.kind === 'value'
    && !verificationObservation.stale && !verificationObservation.refreshError && verificationObservation.data.recovery === null
  const [phaseFilter, setPhaseFilter] = useState<GoalPhaseFilter>('OPEN')
  const [query, setQuery] = useState('')
  const searchInputRef = useRef<HTMLInputElement>(null)
  const [detailVisible, setDetailVisible] = useState(false)
  const handleSearchKeyDown = (e: ReactKeyboardEvent<HTMLInputElement>) => {
    if (!isDismissEscape(e)) return
    if (query !== '') {
      e.preventDefault()
      e.stopPropagation()
      setQuery('')
    } else {
      e.currentTarget.blur()
    }
  }
  const [selectedGoalId, setSelectedGoalId] = useState<string | null>(props.entityId ?? null)
  const selectedGoalRef = useRef<string | null>(null)

  const scope = editorScope()
  const [opened, setOpened] = useState<{ scope: string; target: GoalEditorTarget } | null>(null)
  const editor = opened?.scope === scope ? opened.target : null
  const setEditor = (target: GoalEditorTarget | null) => setOpened(target && { scope, target })
  const resumeCreation = canWriteGoals && pendingGoalCreation() !== null
  const editingGoal = editor?.kind === 'edit' && goalsCurrent
    ? goals.find(goal => goal.id === editor.goal.id) : null

  // Each form acknowledges its own input on the Goal that sent it.
  const [drafts, setDrafts] = useState<ReadonlyMap<string, GoalDraft>>(() => new Map())
  const draftKey = (goalId: string) => JSON.stringify([epoch, goalId])
  const changeDraft = (goalId: string, change: Partial<GoalDraft>) => {
    const key = draftKey(goalId)
    setDrafts(previous => {
      const draft = { ...(previous.get(key) ?? emptyDraft), ...change }
      const next = new Map(previous)
      if (draft.proof || draft.note || draft.measurement) next.set(key, draft)
      else next.delete(key)
      return next
    })
  }
  const goalWrite = useOneWrite<GoalAction | 'measure'>()
  const [otherAction, setOtherAction] = useState<string | null>(null)
  const actionBusy = goalWrite.running ?? otherAction
  const actionBusyRef = useRef(false)
  const mountedRef = useRef(true)
  const prevEpochRef = useRef(epoch)
  const [actionFeedback, setActionFeedback] = useState<{ kind: 'err' | 'warn'; message: string } | null>(null)
  const [confirmFailure, setConfirmFailure] = useState<{ readonly goalId: string; readonly reason: string } | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    if (prevEpochRef.current === epoch) return
    prevEpochRef.current = epoch
    actionBusyRef.current = false
    setOtherAction(null)
  }, [epoch])

  // Verification verdict state
  const pendingVerdicts = pendingVerdictTargets()
  const [verdictReasonByReq, setVerdictReasonByReq] = useState<Record<string, string>>({})

  // Both reads start together. The promise ends when both have ended: a press
  // of 다시 읽기 waits on it.
  const loadData = useCallback((reason: FetchReason): Promise<unknown> => {
    if (!isEpochCurrent(epoch)) return Promise.resolve()
    return startGoalsTabReads(reason)
  }, [epoch])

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
  const draft = selectedGoal ? drafts.get(draftKey(selectedGoal.id)) ?? emptyDraft : emptyDraft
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
  // A Goal that awaits confirmation shows its proof where it is confirmed.
  const proof = verification?.state === 'stale' ? verification.historical
    : verification?.state === 'current' && selectedGoal?.phase !== 'Awaiting_confirmation'
      ? verification.completion : null
  const isStaleProof = verification?.state === 'stale'
  const proofHeading = isStaleProof
    ? '이전 기준 검증 기록'
    : proof?.state === 'refuted'
      ? '검증 반증 사유'
      : '검증 증거'

  useEffect(() => {
    setActionFeedback(null)
  }, [epoch, selectedGoal?.id])

  const refreshEditedGoals = () => {
    resourceCache.invalidateTopic('goals')
    void loadData('manual')
  }

  const handleGoalWrite = (goal: GoalItem, input: ProofRequest | PhaseRequest | MeasurementRequest) => {
    if (!canWriteWorkspaceContent(authSession.peek()) || !isEpochCurrent(epoch) || !goalsCurrent || actionBusy !== null || actionBusyRef.current) return
    void goalWrite.run(input.action, async wanted => {
      setActionFeedback(null)
      const wsRes = await readWorkspacePrecondition()
      if (!wanted() || !canWriteWorkspaceContent(authSession.peek())) return
      const isHere = () => wanted() && selectedGoalRef.current === goal.id
      const reportFailure = (message: string) => {
        if (isHere()) setActionFeedback({ kind: 'err', message })
        pushShellToast(`${goal.title} · ${message}`, 'error')
      }
      const retryNotice = ' 후속 기록은 서버가 다시 전달할 예정입니다.'
      const reportSaved = (delivery: GoalDelivery, message: string, tone: 'info' | 'success') => {
        if (delivery === 'delivered') {
          pushShellToast(`${goal.title} · ${message}`, tone)
          return
        }
        const warning = message + retryNotice
        if (isHere()) setActionFeedback({ kind: 'warn', message: warning })
        pushShellToast(`${goal.title} · ${warning}`, 'warning')
      }
      if (selectedGoalRef.current !== goal.id) return reportFailure('선택한 목표가 바뀌어 요청을 보내지 않았습니다.')
      if (resourceCache.peek(goalListKey) !== goalsRecorded) {
        return reportFailure('목표 정보가 변경되었습니다. 요청을 보내지 않았습니다. 최신 상태를 확인한 뒤 다시 실행하세요.')
      }
      if (!wsRes.ok) return reportFailure(wsRes.error.message)
      const res = input.action === 'measure'
        ? await recordMeasurement(goal.id, input, wsRes.value)
        : await runOutboxMutation<unknown>(
            {
              domain: 'goal',
              actionKind: `goal_${input.action}`,
              targetId: goal.id,
              expectedRevision: goal.criterionRevision ?? null,
              payload: { goal_id: goal.id, ...input, expected_workspace: wsRes.value },
            },
            () =>
              apiMutate<unknown>('POST', '/api/v1/tools/masc_goal_transition', {
                goal_id: goal.id, ...input, expected_workspace: wsRes.value,
              }),
          )
      if (!isEpochCurrent(epoch)) return
      if (!res.ok) {
        reportFailure(input.action === 'request_complete' ? proofFailure(res.error.message, input.evidence_refs) : res.error.message)
      } else if (input.action === 'measure') {
        if (measured(res.value, goal.id, input)) {
          if (wanted()) changeDraft(goal.id, { measurement: null })
          pushShellToast(`${goal.title} · 측정값을 기록했습니다.`, 'success')
        } else reportFailure('저장 결과를 확인하지 못했습니다. 다시 보내기 전에 최근 측정을 확인하세요.')
      } else if (input.action === 'request_complete') {
        const proof = proofReceipt(res.value, goal.id, input)
        if (proof) {
          if (wanted()) changeDraft(goal.id, { proof: null })
          reportSaved(proof.delivery, '완료 검증 요청을 보냈습니다.', 'success')
        } else reportFailure('검증 접수를 확인하지 못했습니다. 다시 보내기 전에 목표의 검증 기록을 확인해 주세요.')
      } else {
        const saved = phaseReceipt(res.value, goal, input)
        if (!saved) {
          reportFailure('목표의 변경 결과를 확인하지 못했습니다. 다시 보내기 전에 목표의 단계와 사유를 확인해 주세요.')
        } else if (saved.change === 'applied') {
          if (wanted()) changeDraft(goal.id, { note: '' })
          reportSaved(saved.delivery, `${actionLabel(input.action)} 요청을 반영했습니다.`, 'success')
        } else if (input.note) {
          reportFailure('목표가 이미 요청한 단계여서 입력한 사유는 저장되지 않았습니다.'
            + (saved.delivery === 'deferred' ? retryNotice : ''))
        } else reportSaved(saved.delivery, '이미 요청한 단계입니다.', 'info')
      }
      // A write can commit before its reply is lost. Retire the previous
      // actions even on transport failure. Only a fresh read enables them.
      resourceCache.invalidateTopic('goals')
      if (wanted()) void loadData('manual')
    })
  }

  const confirmAnswered = (goal: GoalItem, refusal: string | null): void => {
    setOtherAction(null)
    if (refusal === null) {
      pushShellToast(`${goal.title} · 완료를 확정했습니다.`, 'success')
      return
    }
    setConfirmFailure({ goalId: goal.id, reason: refusal })
    pushShellToast(`${goal.title} · ${refusal}`, 'error')
    void refreshGoalList('manual')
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
    const targetGoal = selectedGoal
    const startEpoch = epoch
    if (!isEpochCurrent(startEpoch) || !goalsCurrent || !verificationsCurrent
        || actionBusy !== null || actionBusyRef.current || goalWrite.inFlight()
        || resourceCache.peek(goalListKey) !== goalsRecorded
        || resourceCache.peek(verificationListKey) !== verificationObservation
        || targetGoal === null || selectedGoalRef.current !== targetGoal.id) return
    const target = verdictTarget(req.taskId, req.requestId)
    if (!acceptsVerdict(req) || pendingVerdicts.has(target)) return
    const reason = (verdictReasonByReq[target] ?? '').trim()
    if (verdict === 'reject' && !reason) {
      setActionFeedback({ kind: 'err', message: '반려(reject) 시 사유를 반드시 입력해야 합니다.' })
      return
    }
    actionBusyRef.current = true
    setOtherAction(`verif:${req.requestId}`)
    setActionFeedback(null)
    let res: Awaited<ReturnType<typeof submitVerdict>>
    try {
      const workspace = await readWorkspacePrecondition()
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || !canManageWorkspaceContent(authSession.peek())
        || pendingVerdictTargets().has(target) || selectedGoalRef.current !== targetGoal.id
        || resourceCache.peek(goalListKey) !== goalsRecorded
        || resourceCache.peek(verificationListKey) !== verificationObservation) return
      if (!workspace.ok) {
        setActionFeedback({ kind: 'err', message: workspace.error.message })
        return
      }
      res = await submitVerdict(req.taskId, req.requestId, verdict, reason, workspace.value)
    } finally {
      if (isEpochCurrent(startEpoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setOtherAction(null)
      }
    }
    if (!isEpochCurrent(startEpoch)) return
    const isHere = mountedRef.current && selectedGoalRef.current === targetGoal.id
    if (!res.ok) {
      const { message, reread } = taskWriteFailure('검증 판정', res.error)
      if (isHere) {
        setActionFeedback({ kind: 'err', message })
      }
      pushShellToast(`${targetGoal.title} · ${message}`, 'error')
      if (reread) {
        resourceCache.invalidateTopic('verification')
        if (mountedRef.current) void loadData('manual')
      }
      return
    }
    if (mountedRef.current) {
      setVerdictReasonByReq(({ [target]: _done, ...rest }) => rest)
      if (isHere) setActionFeedback(null)
    }
    pushShellToast(`검증 ${req.requestId} (${req.taskId}) ${verdict === 'approve' ? '승인' : '반려'} 완료`, 'success')
    rereadHitlAfterDecision(['verification'])
    resourceCache.invalidateTopic('verification')
    if (mountedRef.current) void loadData('manual')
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

  const createFace = createButtonFace(isMobileViewport.value, false, '새 목표')
  const readState = html`
    <${ReadState}
      reads=${[{
        label: '목표 목록',
        observation: goalObservation,
        late: goalsLate,
        retained: goalObservation.kind !== 'value' && goalRead !== null,
      }]}
      onReread=${() => loadData('manual')}
    />
  `

  const masterPane = html`
    <div className="wk-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.goals)} (${goalCountsKnown ? filteredGoals.length : '—'})</h1>

      <div className="wk-filter-bar">
        <div className="list-head-row">
          <${PopoverMenu}
            triggerLabel=${html`<span className="sr-only">단계: </span>${phaseFilterLabel(phaseFilter)} (${goalCountsKnown ? phaseCounts[phaseFilter] : '—'}) ▾`}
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
            ref=${searchInputRef}
            type="search"
            enterKeyHint="search"
            data-shortcut-search="true"
            className="wk-input wk-filter-search"
            placeholder="목표 검색"
            title="제목, ID, 측정 조건에서 찾습니다"
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
            onKeyDown=${handleSearchKeyDown}
            aria-label="목표 검색"
          />
          ${canWriteGoals && html`
            <button type="button" className=${createFace.className} aria-label=${resumeCreation ? '목표 생성 확인' : createFace.ariaLabel}
              aria-haspopup="dialog" onClick=${() => setEditor(newGoalTarget())}>
              ${resumeCreation ? '목표 생성 확인' : createFace.content}
            </button>
          `}
        </div>
        ${goalRead && goalRead.rejectedCount > 0 && html`
          <div className="wk-notice wk-notice--warn" role="status">
            형식이 올바르지 않은 목표 ${goalRead.rejectedCount}건을 읽지 못했습니다.
          </div>
        `}
      </div>

      ${goalRead !== null && html`
            <${VirtualList}
              scrollParent=${isPhoneOnItsSide.value}
              items=${filteredGoals}
              estimateSize=${96}
              height="100%"
              ariaLabel="목표 목록"
              keyboardNavigation=${true}
              getItemKey=${(g: GoalItem) => g.id}
              selectedKey=${selectedGoal?.id ?? null}
              empty=${goalsCurrent && html`
                <div className="wk-detail-pad">
                  <span className="dtable-absent">${goals.length > 0
                    // Goals were read and the filter or search left none: say so,
                    // so an empty list is not read as no Goals at all.
                    ? `읽은 목표 ${goals.length}건 중 조건에 맞는 것이 없습니다.`
                    : goalRead.rejectedCount > 0 ? '읽은 범위에 표시할 목표가 없습니다.' : '표시할 목표가 없습니다.'}</span>
                  ${goals.length > 0 && (query.trim() !== '' || phaseFilter !== 'ALL') && (() => {
                    const phaseHasGoals = goals.some((g) => goalInPhaseFilter(g.phase, phaseFilter))
                    const searchOnly = query.trim() !== '' && phaseHasGoals
                    return html`
                      <div className="wk-actions wk-mt-1">
                        <button
                          type="button"
                          className="btn-ghost wk-btn-compact"
                          data-testid="goals-filter-reset"
                          onClick=${() => {
                            setQuery('')
                            if (!searchOnly) setPhaseFilter('ALL')
                            queueMicrotask(() => {
                              if (searchInputRef.current?.isConnected) searchInputRef.current.focus()
                            })
                          }}
                        >
                          ${searchOnly ? '검색어 지우기' : '필터 초기화'}
                        </button>
                      </div>
                    `
                  })()}
                </div>
              `}
              renderItem=${(g: GoalItem) => html`
                <button
                  type="button"
                  className="wk-row-btn wk-goal-row"
                  data-opens-detail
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
                    <span className="tnum">Tasks: ${goalTaskCountText(g.taskCounts)}</span>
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
      ${readState}
    </div>
  `

  useShortcutHandler(
    'workspace',
    (event) => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return false
      if (filteredGoals.length === 0) return false

      const currentIdx = selectedGoal ? filteredGoals.findIndex((g) => g.id === selectedGoal.id) : -1
      const inList = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      if (event.code === 'KeyJ' || (!inList && event.key === 'ArrowDown')) {
        event.preventDefault()
        const next = filteredGoals[Math.min(filteredGoals.length - 1, currentIdx + 1)]
        if (next) setSelectedGoalId(next.id)
        return true
      }
      if (event.code === 'KeyK' || (!inList && event.key === 'ArrowUp')) {
        event.preventDefault()
        const next = filteredGoals[currentIdx <= 0 ? 0 : currentIdx - 1]
        if (next) setSelectedGoalId(next.id)
        return true
      }
      if (event.key === 'Home') {
        event.preventDefault()
        const first = filteredGoals[0]
        if (first) setSelectedGoalId(first.id)
        return true
      }
      if (event.key === 'End') {
        event.preventDefault()
        const last = filteredGoals[filteredGoals.length - 1]
        if (last) setSelectedGoalId(last.id)
        return true
      }
      if (event.key === 'Enter' && selectedGoal
        && !(event.target instanceof Element && event.target.closest('button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'))) {
        event.preventDefault()
        setSelectedGoalId(selectedGoal.id)
        return true
      }
      return false
    },
    { id: 'work:goals-nav' },
  )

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
              ${canWriteGoals && canEditGoal(selectedGoal) && html`
                <button type="button" className="btn-ghost" aria-haspopup="dialog"
                  disabled=${!goalsCurrent || actionBusy !== null}
                  onClick=${() => setEditor({ kind: 'edit', goal: selectedGoal })}>목표 수정</button>
              `}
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
                      subtitle: `${selectedGoal.id} · ${goalPhaseLabel(selectedGoal.phase)}`,
                      kind: 'goal',
                      data: selectedGoal,
                    }),
                  },
                ]}
              />
            </div>
          </div>

          ${actionFeedback && html`
            <div className=${'wk-notice wk-notice--' + actionFeedback.kind}
              role=${actionFeedback.kind === 'err' ? 'alert' : 'status'}>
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
              <span className="wk-kv-v tnum">${goalTaskCountText(selectedGoal.taskCounts)}</span>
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
              ${selectedGoal.criterionVerdict.kind === 'viable' && html`<span className="wk-badge wk-badge--ok">유효</span>`}
              ${selectedGoal.criterionVerdict.kind === 'needs_revision' && html`<span className="wk-badge wk-badge--err">수정 필요</span>`}
              ${selectedGoal.criterionVerdict.kind === 'pending' && html`<span className="wk-badge wk-badge--idle">${selectedGoal.criterionVerdict.state}</span>`}
              ${selectedGoal.criterionVerdict.kind === 'unavailable' && html`<span className="wk-badge wk-badge--warn">확인 불가</span>`}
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
            ${canWriteGoals && html`<${GoalMeasurementEntry}
              key=${draftKey(selectedGoal.id)} revision=${selectedGoal.criterionRevision}
              unit=${selectedGoal.measure?.kind === 'quantity' ? selectedGoal.measure.unit : null}
              current=${goalsCurrent} busy=${actionBusy !== null}
              draft=${draft.measurement}
              setDraft=${(measurement: MeasurementDraft | null) => changeDraft(selectedGoal.id, { measurement })}
              request=${(body: MeasurementRequest) => handleGoalWrite(selectedGoal, body)} />`}
          </section>

          <${WorkMaterials} key=${`${epoch}:${selectedGoal.id}`}
            target=${{ kind: 'goal', id: selectedGoal.id }} onNavigate=${props.onNavigate} />

          ${canWriteGoals && html`<section className="wk-section" aria-label="목표 단계 전환">
            <h3 className="wk-section-title">단계 전환</h3>
            ${availableGoalActions(selectedGoal.phase).includes('request_complete') && html`
              <${GoalProofSources} key=${draftKey(selectedGoal.id)} goal=${selectedGoal}
                draft=${draft.proof}
                setDraft=${(proof: ProofDraft | null) => changeDraft(selectedGoal.id, { proof })}
                busy=${actionBusy !== null} current=${goalsCurrent}
                request=${(body: ProofRequest) => handleGoalWrite(selectedGoal, body)} />
            `}
            <input
              type="text"
              className="wk-input"
              disabled=${actionBusy !== null}
              placeholder="단계 전환 사유 (중단할 때 필수)"
              value=${draft.note}
              onInput=${(e: SyntheticEvent) => changeDraft(selectedGoal.id, { note: (e.target as HTMLInputElement).value })}
              aria-label="단계 전환 메모"
            />
            <div className="wk-actions">
              ${availableGoalActions(selectedGoal.phase).filter(act => act !== 'request_complete').map(act => {
                const request = phaseRequest(act, draft.note)
                return html`
                  <button
                    key=${act}
                    type="button"
                    className=${act === 'drop' || act === 'block' ? 'wk-btn-danger' : 'btn-ghost'}
                    disabled=${!request || actionBusy !== null || !goalsCurrent}
                    onClick=${() => { if (request) handleGoalWrite(selectedGoal, request) }}
                  >
                    ${actionBusy === act ? '처리 중…' : actionLabel(act)}
                  </button>
                `
              })}
            </div>
          </section>`}

          ${selectedGoal.phase === 'Awaiting_confirmation' && selectedDetailRef && html`
            <section className="wk-section" aria-label="목표 최종 완료 확인">
              <h3 className="wk-section-title">Goal 완료 확인</h3>
              <${GoalConfirm}
                key=${selectedGoal.id}
                goal=${selectedDetailRef}
                canConfirm=${canAdminGoal}
                visible=${detailVisible}
                disabled=${actionBusy !== null || goalsDoubted}
                onSend=${() => {
                  setOtherAction('confirm')
                  setActionFeedback(null)
                  setConfirmFailure(null)
                }}
                onAnswer=${(refusal: string | null) => confirmAnswered(selectedGoal, refusal)}
              >
                ${confirmFailure?.goalId === selectedGoal.id && html`
                  <div className="wk-notice wk-notice--err" role="alert">${confirmFailure.reason}</div>
                `}
              <//>
              ${!canAdminGoal && !sharedReadOnly && html`
                <div className="wk-notice wk-notice--info" data-testid="goal-confirm-admin-locked">
                  최종 완료 확정은 관리자만 할 수 있습니다.
                </div>
              `}
              ${canReadVerificationList && html`<${GoalProofRun} goal=${selectedDetailRef} />`}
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
              <h3 className="wk-section-title">연결된 Task (${taskLinksIncomplete || !goalsCurrent ? '—' : goalTaskCountText(selectedGoal.taskCounts)})</h3>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => props.onNavigate(ROUTE.workTasks)}
              >
                전체 Task 보기 →
              </button>
            </div>
            ${taskLinksIncomplete && html`
              <div className="wk-notice wk-notice--warn" role="status">연결된 Task 목록을 모두 확인하지 못했습니다.${
                selectedGoal.taskCounts.kind === 'uncounted' ? ` ${selectedGoal.taskCounts.detail}` : ''}</div>
            `}
            ${selectedGoal.taskCounts.kind === 'counted' && selectedGoal.taskCounts.archived > 0 && html`
              <div className="wk-muted-sm">끝난 뒤 보관한 Task ${selectedGoal.taskCounts.archived}개는 이 목록에 없습니다.</div>
            `}
            ${selectedGoal.linkedTasks.length === 0
              ? !taskLinksIncomplete && goalsCurrent && selectedGoal.taskCounts.kind === 'counted'
                && selectedGoal.taskCounts.total === 0 && html`<span className="dtable-absent">연결된 Task가 없습니다.</span>`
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
                          <span className="wk-row-title" title=${t.title}>${t.title}</span>
                          <span className="wk-badge">${TASK_STATUS_COPY[t.status].ko}</span>
                        </div>
                        <div className="wk-row-meta">
                          <span className="mono">${t.id}</span>
                          ${t.assignee ? html`<${KeeperBadge} id=${t.assignee} />` : html`<span>미배정</span>`}
                        </div>
                      </button>
                    `)}
                  </div>
                `}
          </section>

          <section className="wk-section" aria-label="연결 Task 검증 판정">
            <div className="wk-section-head">
              <h3 className="wk-section-title">검증 판정 <span className="wk-chip-count">(${relatedVerificationsKnown ? relatedVerifications.length : '—'})</span></h3>
            </div>
            ${!canReadVerificationList
              ? html`<div className="wk-notice wk-notice--info">${sharedReadOnly
                ? '이 서버는 검증 대기열을 제공하지 않습니다.'
                : '작업 공간 구성원(Admin/Worker)만 검증 대기열을 조회할 수 있습니다.'}</div>`
              : html`
                  <${ReadState}
                    reads=${[{
                      label: '검증 목록',
                      observation: verificationObservation,
                      late: verificationsLate,
                      retained: verificationObservation.kind !== 'value' && verificationRead !== null,
                    }]}
                    onReread=${() => refreshVerificationList('manual')}
                  />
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
                    const target = verdictTarget(req.taskId, req.requestId)
                    const reviewLabel = reviewObservationLabel(req.review)
                    const reviewDetail = reviewObservationDetail(req.review)
                    return html`
                    <div key=${target} className="wk-subcard">
                      <div className="wk-row-top">
                        <strong>${req.taskTitle}</strong>
                        <span className="mono wk-sub-id">${req.requestId}</span>
                      </div>
                      <div className="wk-row-meta">
                        <span>제출: <${KeeperBadge} id=${req.submittedBy} /></span>
                        <span>Task: <span className="mono">${req.taskId}</span></span>
                        ${req.review.kind === 'running' && verificationsCurrent
                          ? html`<span className="wk-badge wk-badge--info"><${InlineSpinner} /> ${reviewLabel}</span>`
                          : reviewLabel !== null && html`<span className="wk-badge">${req.review.kind === 'running'
                            ? `마지막 관측 · ${reviewLabel}` : reviewLabel}</span>`}
                      </div>
                      ${reviewDetail !== null && html`<div className="wk-muted-sm">${reviewDetail}</div>`}
                      <${VerificationSubmission} request=${req} />
                      ${!acceptsVerdict(req) ? null : canAdminGoal
                        ? html`
                            ${pendingVerdicts.has(target) && html`
                              <button type="button" className="btn-ghost"
                                disabled=${actionBusy !== null}
                                onClick=${() => void refreshVerificationList('manual')}>판정 대기 상태 다시 확인</button>
                            `}
                            <input
                              type="text"
                              className="wk-input"
                              placeholder="반려 사유 (reject 시 필수)"
                              value=${verdictReasonByReq[target] ?? ''}
                              onInput=${(e: SyntheticEvent) => setVerdictReasonByReq((prev) => ({
                                ...prev,
                                [target]: (e.target as HTMLInputElement).value,
                              }))}
                              aria-label=${`검증 ${req.requestId} 반려 사유`}
                            />
                            <div className="wk-actions">
                              <button
                                type="button"
                                className="wk-btn-ok"
                                disabled=${actionBusy !== null || pendingVerdicts.has(target) || !goalsCurrent || !verificationsCurrent}
                                onClick=${() => void handleVerificationVerdict(req, 'approve')}
                              >
                                검증 승인
                              </button>
                              <button
                                type="button"
                                className="wk-btn-danger"
                                disabled=${actionBusy !== null || pendingVerdicts.has(target) || !goalsCurrent || !verificationsCurrent}
                                onKeyDown=${preventRepeatedEnter}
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
    <div ref=${rootRef} className="wk-pane-grow">
      <${MasterDetail}
        splitId="work-goals"
        master=${masterPane}
        detail=${detailPane}
        hasSelection=${selectedGoal !== null || linkedGoalAbsent}
        selectionKey=${selectedGoalId}
        linkedKey=${props.entityId ?? null}
        onDetailVisibilityChange=${setDetailVisible}
        masterLabel="목표 목록"
        detailLabel="목표 상세"
        emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">목표를 선택하면 단계 전환, 기준 심사, 검증 판정 및 연결 Task를 확인할 수 있습니다.</span></div>`}
      />
      ${canWriteGoals && editor && html`
        <${GoalEditor} target=${editor} epoch=${epoch} onClose=${() => setEditor(null)}
          latest=${editingGoal && canEditGoal(editingGoal) ? editingGoal : null}
          onRefresh=${refreshEditedGoals}
          onOpenStored=${(id: string) => {
            setEditor(null)
            setSelectedGoalId(id)
            refreshEditedGoals()
          }}
          onSaved=${(id: string, title: string, events: GoalEventStatus) => {
            setEditor(null)
            setSelectedGoalId(id)
            const saved = `목표 “${title}”을 저장했습니다.`
            if (events === 'recorded') pushShellToast(saved, 'success')
            else pushShellToast(saved + (events === 'deferred'
              ? ' 변경 이력은 서버에서 다시 기록할 예정입니다.'
              : ' 변경 이력은 확인하지 못했습니다.'), 'warning')
            refreshEditedGoals()
          }} />
      `}
    </div>
  `
}
