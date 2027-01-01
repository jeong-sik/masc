/** Work → Tasks. A link can also reach a read-only Task in the archive. */
import { html } from '../../lib/html'
import {
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import '../knowledge/wiki-editor.css'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { WorkMaterials } from './work-materials'
import { formatRelativeTime } from '../../lib/format-time'
import {
  reviewObservationDetail,
  reviewObservationLabel,
  type ReviewObservation,
  type ReviewStopCause,
} from '../../lib/review-observation'
import { WORKSPACE_MEDIA_ACCEPT, useWorkspaceMediaComposer } from '../../lib/use-workspace-media-composer'
import {
  activeWorkspaceId, authSession, canAccessMemberWorkspace, canManageWorkspaceContent, canWriteWorkspaceContent,
  currentSessionEpoch, isEpochCurrent, isSharedWorkspaceReadOnly, sessionEpoch,
} from '../../core/auth'
import { graphql } from 'relay-runtime'
import { markViewSynced } from '../../core/observer'
import type { ServerRead } from '../../core/observer-notice'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { TasksTabVerificationEvidenceQuery } from '../../__generated__/TasksTabVerificationEvidenceQuery.graphql'
import { routedTaskFilter } from '../../routes/work-tasks-view'
import { useLateRead } from '../../core/late-read'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resourceCache } from '../../core/resource-cache'
import { acceptsVerdict, beginVerdictRead, pendingVerdictTargets, verdictTarget } from './verification-verdict'
import { checkCreation, createTask, pendingCreation, stopCheckingCreation } from './task-creation'
import { cancelTask, linkGoal, submitVerdict, taskWriteFailure } from './task-operation'
import { pendingTaskChange, recheckTaskChange, sameTaskState, transitionTask, type DeletedTask } from './task-change'
import { VerificationEvidenceFiles } from './verification-evidence-files'
import { HarnessCorrections } from './harness-corrections'
import { TaskCriteria, VerificationSubmission } from './verification-submission'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { VirtualList } from '../../components/primitives/virtual-list'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast, rereadHitlAfterDecision } from '../../shell/shell-state'
import { createButtonFace } from '../../components/common/list-head-buttons'
import { ReadState } from '../../components/common/read-state'
import { useFollowedReads } from '../../core/followed-reads'
import {
  checkTaskGoalLinkable,
  computeTaskFilterCounts,
  filterTasksByChip,
  goalChoiceLabel,
  goalSelectChoices,
  readWorkspacePrecondition,
  type TaskFilterChip,
  type TaskItem,
  type TaskStatus,
  type VerificationRequestItem,
  type WorkspaceViewProps,
} from './types'

import {
  executionKey, loadTaskSources, planningKey, useWorkTaskSources,
  type ExecutionTasks, type PlanningTasks,
} from './task-sources'
import {
  inspectedTask, loadTaskInspection, readTaskInspection, taskInspectionKey, TaskInspectionNotice, type TaskInspection,
} from './task-inspection'
import { deleteTask } from './task-deletion'
import { TaskFlawRejectionsSection } from './task-flaw-rejections'
import { blankTask, taskArguments, TaskTextFields, type TaskDraft } from './task-draft'
import { TaskHistorySection } from './task-history-section'
import { TaskPlanSection } from './task-plan-section'
import { TaskVerificationRuns } from './task-verification-runs'
import { fetchTaskVerifications, type TaskVerificationReport } from './task-verifications-read'
import { orderTasksForChip, TaskRejectionBadge, TaskStateAge } from './task-state-age'
import { ROUTE, connectorTimelinePath, entityPath } from '../../routes/paths'
import { SettingsLink } from '../settings/settings-link'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { TASK_STATUS_COPY, NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'

interface TaskReadOwner {
  readonly epoch: number
  readonly taskId: string
}

const VERIFICATION_READS: readonly ServerRead[] = ['verification_requests']

type TaskVerificationRead = TaskReadOwner & (
  | { readonly kind: 'loading'; readonly report: TaskVerificationReport | null }
  | { readonly kind: 'ready'; readonly report: TaskVerificationReport }
  | { readonly kind: 'failed'; readonly report: TaskVerificationReport | null; readonly message: string }
)

const tasksTabVerificationEvidenceQuery = graphql`
  query TasksTabVerificationEvidenceQuery($taskId: String!, $verificationId: String!) {
    verificationEvidence(taskId: $taskId, verificationId: $verificationId) {
      taskId
      verificationId
      producer
      authorityKind
      authorityActor
      access {
        __typename
        ... on VerificationEvidenceAvailable {
          items {
            __typename
            ... on VerificationEvidenceNote {
              content
            }
            ... on VerificationEvidenceArtifact {
              reference
              content
              bytes
            }
            ... on VerificationEvidenceStoredBody {
              reference
              bytes
              sha256
            }
            ... on VerificationEvidenceBinary {
              reference
              bytes
              sha256
              format
              body
            }
            ... on VerificationEvidenceCheck {
              reference
              run
              submittedFiles
              uncheckedFiles
              uncomparedFile {
                reference
                reason
              }
            }
            ... on VerificationEvidenceCollaboration {
              reference
              content
              sha256
            }
            ... on VerificationEvidenceUnreadable {
              reference
              code
              detail
              cap
              atLeast
            }
            ... on VerificationEvidenceInvalidReference {
              invalidReference
            }
          }
        }
        ... on VerificationEvidenceUnavailable {
          reason
        }
      }
    }
  }
`

type RelayVerificationEvidence = TasksTabVerificationEvidenceQuery['response']['verificationEvidence']
type RelayEvidenceAccess = RelayVerificationEvidence['access']
type RelayEvidenceItem = Extract<
  RelayEvidenceAccess,
  { readonly __typename: 'VerificationEvidenceAvailable' }
>['items'][number]
type RelayUnreadableCode = Extract<
  RelayEvidenceItem,
  { readonly __typename: 'VerificationEvidenceUnreadable' }
>['code']

type RelaySubmittedFilesState = Extract<
  RelayEvidenceItem,
  { readonly __typename: 'VerificationEvidenceCheck' }
>['submittedFiles']

function mapAuthorityKind(kind: RelayVerificationEvidence['authorityKind']): string {
  switch (kind) {
    case 'SYSTEM_LLM_AGENT':
      return 'system_llm_agent'
    case 'HUMAN_OPERATOR':
      return 'human_operator'
    default: {
      const unnamed: '%future added value' = kind
      return String(unnamed).toLowerCase()
    }
  }
}

function mapEvidenceUnreadableCode(code: RelayUnreadableCode): string {
  switch (code) {
    case 'MISSING':
      return 'missing'
    case 'NOT_REGULAR_FILE':
      return 'not_regular_file'
    case 'OUTSIDE_WORKER_PLAYGROUND':
      return 'outside_worker_playground'
    case 'INVALID_UTF8':
      return 'invalid_utf8'
    case 'SYMBOLIC_LINK':
      return 'symbolic_link'
    case 'CHANGED_DURING_READ':
      return 'changed_during_read'
    case 'READ_ERROR':
      return 'read_error'
    case 'TOO_LARGE':
      return 'too_large'
    case 'STORAGE_FAILED':
      return 'storage_failed'
    default: {
      const unnamed: '%future added value' = code
      return String(unnamed).toLowerCase()
    }
  }
}

function mapSubmittedFilesState(state: RelaySubmittedFilesState): string {
  switch (state) {
    case 'SAME_AS_CHECKED':
      return 'same_as_checked'
    case 'PARTLY_CHECKED':
      return 'partly_checked'
    case 'DIFFERS_FROM_CHECKED':
      return 'differs_from_checked'
    case 'NOT_COMPARED':
      return 'not_compared'
    default: {
      const unnamed: '%future added value' = state
      return String(unnamed).toLowerCase()
    }
  }
}

/** 검사 기록은 JSON 글자로 온다. 펼쳐 볼 수 있게 값으로 바꾸고, 못 읽으면 받은 글자를 그대로 보여 준다. */
function checkRunRecord(text: string): unknown {
  try {
    return JSON.parse(text) as unknown
  } catch {
    return text
  }
}

function mapEvidenceItem(item: RelayEvidenceItem): Record<string, unknown> {
  switch (item.__typename) {
    case 'VerificationEvidenceNote':
      return { kind: 'note', content: item.content }
    case 'VerificationEvidenceArtifact':
      return { kind: 'artifact', reference: item.reference, content: item.content, bytes: item.bytes }
    case 'VerificationEvidenceStoredBody':
      return { kind: 'artifact_body', reference: item.reference, bytes: item.bytes, sha256: item.sha256 }
    case 'VerificationEvidenceBinary':
      return {
        kind: 'artifact_binary',
        reference: item.reference,
        bytes: item.bytes,
        sha256: item.sha256,
        format: item.format,
        ...(item.body != null ? { body: item.body } : {}),
      }
    case 'VerificationEvidenceCheck':
      return {
        kind: 'check',
        reference: item.reference,
        submitted_files: {
          state: mapSubmittedFilesState(item.submittedFiles),
          ...(item.uncheckedFiles.length > 0 ? { unchecked: item.uncheckedFiles } : {}),
          ...(item.uncomparedFile ?? {}),
        },
        run: checkRunRecord(item.run),
      }
    case 'VerificationEvidenceCollaboration':
      return {
        kind: 'collaboration',
        reference: item.reference,
        content: item.content,
        sha256: item.sha256,
      }
    case 'VerificationEvidenceUnreadable':
      return {
        kind: 'artifact_unreadable',
        reference: item.reference,
        code: mapEvidenceUnreadableCode(item.code),
        ...(item.detail != null ? { detail: item.detail } : {}),
        ...(item.cap != null ? { cap: item.cap } : {}),
        ...(item.atLeast != null ? { at_least: item.atLeast } : {}),
      }
    case 'VerificationEvidenceInvalidReference':
      return { kind: 'invalid_reference', invalid_reference: item.invalidReference }
    default: {
      const unnamed: '%other' = item.__typename
      return { kind: 'unknown', typename: String(unnamed) }
    }
  }
}

function mapEvidenceAccess(access: RelayEvidenceAccess): Record<string, unknown> {
  switch (access.__typename) {
    case 'VerificationEvidenceAvailable':
      return {
        access: 'available',
        items: access.items.map(mapEvidenceItem),
      }
    case 'VerificationEvidenceUnavailable':
      return {
        access: 'unavailable',
        reason: access.reason,
      }
    default: {
      const unnamed: '%other' = access.__typename
      return {
        access: 'unknown',
        typename: String(unnamed),
      }
    }
  }
}

function mapVerificationEvidence(evidence: RelayVerificationEvidence): Record<string, unknown> {
  return {
    task_id: evidence.taskId,
    verification_id: evidence.verificationId,
    producer: evidence.producer ?? null,
    authority_kind: mapAuthorityKind(evidence.authorityKind),
    authority_actor: evidence.authorityActor,
    evidence: mapEvidenceAccess(evidence.access),
  }
}

type ReviewTone = 'ok' | 'err' | 'warn' | 'info' | 'idle'

function reviewStopTone(cause: ReviewStopCause): ReviewTone {
  switch (cause) {
    case 'failed':
    case 'commit_failed':
    case 'execution_repair_required': return 'err'
    case 'unavailable':
    case 'not_reviewed':
    case 'cancelled': return 'warn'
  }
}

function reviewTone(review: ReviewObservation): ReviewTone {
  switch (review.kind) {
    case 'approved': return 'ok'
    case 'rejected': return 'err'
    case 'running':
    case 'execution_pending': return 'info'
    case 'stopped': return reviewStopTone(review.cause)
    case 'absent':
    case 'unobserved':
    case 'superseded':
    case 'unrecognized': return 'idle'
  }
}

/** A Task no Goal links: the `unlinked` filter and the row badge. */
const TASK_NO_GOAL_LABEL = 'Goal 없음'
/** The `active` filter holds two states, Claimed and InProgress. */
const TASK_ACTIVE_LABEL = '배정·진행'

function taskStatusTone(status: TaskStatus): 'ok' | 'info' | 'warn' | 'err' | 'stalled' | 'idle' {
  switch (status) {
    case 'Todo': return 'idle'
    case 'Claimed': return 'info'
    case 'InProgress': return 'info'
    case 'AwaitingVerification': return 'warn'
    case 'Done': return 'ok'
    case 'Cancelled': return 'err'
  }
}

export interface TasksTabProps extends WorkspaceViewProps {
  readonly readsOwnedByWorkspace?: boolean
}

export function TasksTab(props: TasksTabProps) {
  const epoch = sessionEpoch.value
  const rootRef = useRef<HTMLDivElement>(null)
  const searchInputRef = useRef<HTMLInputElement>(null)
  const deleteConfirmRef = useRef<HTMLDivElement>(null)
  const pendingDeleteFocusRef = useRef<string | null>(null)
  const actionBusyRef = useRef(false)
  const deleteBusyRef = useRef(false)
  useShortcutSearchTarget(rootRef)
  const routeViewParam = props.route.query.view
  const [chip, setChip] = useState<TaskFilterChip>(() => routedTaskFilter(routeViewParam) ?? 'active')
  const planningObs = resourceCache.observe<PlanningTasks>(planningKey).value
  const executionObs = resourceCache.observe<ExecutionTasks>(executionKey).value
  const planningLate = useLateRead(planningObs)
  const executionLate = useLateRead(executionObs)

  const planning = planningObs.kind === 'value' ? planningObs.data : null
  const execution = executionObs.kind === 'value' ? executionObs.data : null
  const tasks = useMemo(() => {
    const byId = new Map<string, TaskItem>()
    for (const task of planning?.tasks ?? []) byId.set(task.id, task)
    for (const task of execution?.tasks ?? []) byId.set(task.id, task)
    return [...byId.values()]
  }, [planning, execution])
  const tasksCurrent = planningObs.kind === 'value' && !planningObs.stale
    && executionObs.kind === 'value' && !executionObs.stale && !executionObs.data.retained
  const partial = (execution?.unreadable ?? 0) > 0

  useEffect(() => {
    const named = routedTaskFilter(routeViewParam)
    if (named !== null) setChip(named)
  }, [routeViewParam])
  const [query, setQuery] = useState('')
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
  const [selectedTaskId, setSelectedTaskId] = useState<string | null>(props.entityId ?? null)

  useEffect(() => {
    setSelectedTaskId(props.entityId ?? null)
  }, [props.entityId, epoch])

  // Task Create form
  const [showCreateTask, setShowCreateTask] = useState(false)
  const [draft, setDraft] = useState(blankTask)
  const changeDraft = (patch: Partial<TaskDraft>) => setDraft(current => ({ ...current, ...patch }))
  const [createError, setCreateError] = useState<string | null>(null)
  const createForm = useRef<HTMLFormElement>(null)
  const waitingDraft = useRef<{ id: string; draft: TaskDraft } | null>(null)
  const draftEpoch = useRef(epoch)
  const [stopAskedFor, setStopAskedFor] = useState<string | null>(null)

  // Mutations & Detail controls
  const [linkGoalId, setLinkGoalId] = useState('')
  const [cancelReason, setCancelReason] = useState('')
  const [busyAction, setBusyAction] = useState<string | null>(null)
  // Deleting a Task cannot be undone, so the button only asks first. The
  // question belongs to the Task it was asked about and goes with it.
  const [deleteAskedFor, setDeleteAskedFor] = useState<string | null>(null)
  const deleteButtonRef = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    const targetId = pendingDeleteFocusRef.current
    if (targetId === null) return
    if (deleteAskedFor !== null || busyAction !== null) return
    pendingDeleteFocusRef.current = null
    if (selectedTaskId !== targetId) return
    const btn = deleteButtonRef.current
    if (!btn?.isConnected || btn.disabled) return
    const detailPane = btn.closest('.md-detail')
    if (canRestoreFocus(btn) || (detailPane !== null && deepestActiveElement() === detailPane)) {
      btn.focus()
    }
  }, [deleteAskedFor, busyAction, selectedTaskId])
  // The Task whose deletion has not answered yet, as the detail showed it. The
  // list drops it before the answer, and the detail keeps showing this one.
  const [deletingTask, setDeletingTask] = useState<TaskItem | null>(null)
  const [feedback, setFeedback] = useState<{ kind: 'err' | 'warn'; message: string } | null>(null)
  // Backlog copy failures appear only in the reply. Finishing one task cannot clear another's warning.
  const [deletionReceipts, setDeletionReceipts] = useState<ReadonlyMap<string, readonly string[]>>(new Map())
  const mountedRef = useRef(true)

  useEffect(() => {
    if (draftEpoch.current !== epoch) {
      draftEpoch.current = epoch
      waitingDraft.current = null
      setDraft(blankTask)
      setCreateError(null)
      setShowCreateTask(false)
      setStopAskedFor(null)
    }
    actionBusyRef.current = false
    deleteBusyRef.current = false
    pendingDeleteFocusRef.current = null
    setBusyAction(null)
    setDeletingTask(null)
    setDeleteAskedFor(null)
    setDeletionReceipts(new Map())
    setFeedback(null)
  }, [epoch])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const sharedReadOnly = isSharedWorkspaceReadOnly(session)
  const canWriteTasks = canWriteWorkspaceContent(session)
  const creation = canWriteTasks ? pendingCreation() : null
  const canAdminTask = canManageWorkspaceContent(session)
  const canReadTaskVerifications = canReadMember && !sharedReadOnly

  const taskDescMedia = useWorkspaceMediaComposer({
    value: draft.description,
    onChange: description => changeDraft({ description }),
    draftKey: showCreateTask ? 'tasks:new-task' : 'tasks:new-task:closed',
    disabled: busyAction !== null || !canWriteTasks,
  })

  // Per-task verification history (surfaces verdicts even for unlinked/goalless tasks)
  const [taskVerificationRead, setTaskVerificationRead] = useState<TaskVerificationRead | null>(null)
  const [verifRefreshTick, setVerifRefreshTick] = useState(0)
  const [verdictReasonByReq, setVerdictReasonByReq] = useState<Readonly<Record<string, string>>>({})

  const reviewedSubmission = useRef<VerificationRequestItem | null>(null)
  const selectedTaskKeyRef = useRef<string | null>(null)

  useWorkTaskSources(!props.readsOwnedByWorkspace)
  useLayoutEffect(() => {
    // The tab can arrive after a transient failure in the earlier workspace read.
    if (props.readsOwnedByWorkspace) void loadTaskSources('mount', 'retryable-failures')
  }, [props.readsOwnedByWorkspace, epoch])
  useEffect(() => {
    if (tasksCurrent && !partial) markViewSynced()
  }, [planningObs, executionObs, tasksCurrent, partial])
  useFollowedReads(VERIFICATION_READS, () => setVerifRefreshTick(tick => tick + 1))

  const counts = useMemo(() => computeTaskFilterCounts(tasks), [tasks])
  // The list filter matches loaded rows only. What was typed can still be the
  // id of a task the list does not hold, and the link route reads that one.
  const idQuery = query.trim()

  const filteredTasks = useMemo(() => {
    const base = orderTasksForChip(filterTasksByChip(tasks, chip), chip)
    const q = query.trim().toLowerCase()
    if (!q) return base
    return base.filter((t) =>
      t.title.toLowerCase().includes(q)
      || t.id.toLowerCase().includes(q)
      || (t.assignee?.toLowerCase().includes(q) ?? false)
      || (t.goalId?.toLowerCase().includes(q) ?? false),
    )
  }, [tasks, chip, query])

  // With nothing chosen the detail shows the first row the list shows. A
  // chosen task is looked up among all tasks, so a link opens it even when
  // the chip leaves it out of the list. It stays chosen when the list no longer
  // holds it: the detail says where it is, and no other task takes its place.
  useEffect(() => {
    setSelectedTaskId((prev) => prev ?? filteredTasks[0]?.id ?? null)
  }, [filteredTasks, props.entityId, epoch])
  const listedTask = useMemo(
    () => tasks.find((t) => t.id === selectedTaskId)
      ?? (selectedTaskId === null ? filteredTasks[0] ?? null
        : deletingTask?.id === selectedTaskId ? deletingTask : null),
    [tasks, filteredTasks, selectedTaskId, deletingTask],
  )
  // The chosen task, once both sources of the list were read without it.
  // The list leaves out finished rows past its window and the archive pass
  // moves finished tasks out of the backlog, so the inspection read asks the
  // workspace where it holds this one.
  const unlistedTaskId = planning !== null && execution !== null && listedTask === null ? selectedTaskId : null
  const inspectionObs = resourceCache.observe<TaskInspection>(taskInspectionKey(unlistedTaskId)).value
  useEffect(() => {
    if (unlistedTaskId === null || !canReadMember) return
    // Each new list read asks again: the cache answers from its own copy until
    // a change to the tasks invalidates it.
    void loadTaskInspection(unlistedTaskId, 'route')
  }, [unlistedTaskId, planning, execution, epoch, canReadMember])
  const selectedTask = listedTask ?? (unlistedTaskId === null ? null : inspectedTask(inspectionObs))
  // An archived task is read from the archive only. Transitions, cancel,
  // delete and the Goal link all work on the backlog, where it no longer is.
  const selectedTaskArchived = unlistedTaskId !== null
    && inspectionObs.kind === 'value' && inspectionObs.data.observation === 'archive'

  const deletionTarget = useRef<{ id: string; operation: 'delete' | 'cleanup' } | null>(null)
  const inspectedDeletion = unlistedTaskId !== null && inspectionObs.kind === 'value' && !inspectionObs.stale
    && inspectionObs.data.observation === 'deletion_recorded'
    ? { id: unlistedTaskId, requestedAt: inspectionObs.data.requestedAt, cleanup: inspectionObs.data.cleanup } : null
  const currentDeletion = useRef<DeletedTask | null>(null)
  currentDeletion.current = inspectedDeletion
  const pendingOnDeletion = inspectedDeletion !== null && pendingTaskChange(inspectedDeletion.id)
  deletionTarget.current = !canAdminTask || selectedTaskArchived ? null
    : selectedTask ? { id: selectedTask.id, operation: 'delete' }
    : inspectedDeletion !== null ? { id: inspectedDeletion.id, operation: 'cleanup' } : null
  const cleanupUnconfirmed = mutationOutbox.entries.value.some(entry =>
    (entry.state.kind === 'in_flight' || entry.state.kind === 'reconciling')
    && entry.domain === 'task' && entry.actionKind === 'task_delete' && entry.targetId === unlistedTaskId)
  const currentTask = useRef<TaskItem | null>(null)
  currentTask.current = selectedTaskArchived ? null : selectedTask
  const selectedTaskKey = selectedTask?.id ?? null
  const awaitingId = selectedTask?.status === 'AwaitingVerification' && !selectedTaskArchived
    ? selectedTask.verificationId : null
  const pendingVerdicts = pendingVerdictTargets()
  const visibleVerificationRead = taskVerificationRead?.taskId === selectedTaskKey
    && taskVerificationRead.epoch === epoch ? taskVerificationRead : null
  const visibleVerificationReport = visibleVerificationRead?.report ?? null
  const taskVerifications = visibleVerificationReport?.rows ?? []
  const awaitingRows = taskVerifications.filter(row => row.requestId === awaitingId)
  const verificationCoverageNotices: string[] = []
  if (awaitingRows.length > 1) verificationCoverageNotices.push('현재 제출의 이력이 중복되어 판정할 수 없습니다.')
  if (visibleVerificationReport) {
    const { coverage, malformedRows } = visibleVerificationReport
    if (coverage.unreadableTotal !== null && coverage.unreadableTotal > 0) {
      verificationCoverageNotices.push(`전체 검증 저장소에서 ${coverage.unreadableTotal}건 읽기 불가`)
    }
    if (malformedRows > 0) verificationCoverageNotices.push(`응답에서 ${malformedRows}건 표시 불가`)
    if (coverage.truncated) {
      verificationCoverageNotices.push(coverage.total === null
        ? '검증 이력 일부만 표시'
        : `검증 이력 ${coverage.total}건 중 ${taskVerifications.length}건 표시`)
    }
  }

  reviewedSubmission.current = visibleVerificationRead?.kind === 'ready' && awaitingRows.length === 1
    ? awaitingRows[0] ?? null : null
  selectedTaskKeyRef.current = selectedTaskKey

  useEffect(() => {
    setCancelReason('')
    setLinkGoalId('')
    setVerdictReasonByReq({})
    // By the chosen id: the task itself is missing for a moment when it leaves the list and is looked up.
  }, [selectedTaskId, chip, epoch])

  useEffect(() => {
    if (!selectedTaskKey || !canReadTaskVerifications) return undefined
    const controller = new AbortController()
    const scope = { taskId: selectedTaskKey, epoch }
    const lastReport = (read: TaskVerificationRead | null) =>
      read?.taskId === scope.taskId && read.epoch === scope.epoch ? read.report : null
    setTaskVerificationRead((read) => ({ ...scope, kind: 'loading', report: lastReport(read) }))
    const check = beginVerdictRead()
    const recheck = awaitingId !== null && check.includes(selectedTaskKey, awaitingId)
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
      && selectedTaskKeyRef.current === selectedTaskKey
    void fetchTaskVerifications(selectedTaskKey, controller.signal, recheck).then(async (res) => {
      if (!current()) return
      if (res.ok) {
        // ALL is historical. A request still in that list can already have
        // been decided, archived, or superseded in the primary backlog.
        const rows = res.value.rows.filter(row => row.requestId === awaitingId)
        if (recheck && !res.value.malformedRows && rows.length === 1 && acceptsVerdict(rows[0]!)) {
          const inspection = await readTaskInspection(selectedTaskKey, { signal: controller.signal, noStore: true })
          if (!current()) return
          if (inspection.ok && inspection.value.observation === 'backlog'
            && inspection.value.task.status === 'AwaitingVerification'
            && inspection.value.task.verificationId === awaitingId) check.release(rows)
        }
        setTaskVerificationRead({ ...scope, kind: 'ready', report: res.value })
      } else if (
        res.error.kind !== 'aborted'
        && res.error.kind !== 'epoch_stale'
      ) {
        setTaskVerificationRead((read) => ({ ...scope, kind: 'failed', report: lastReport(read), message: res.error.message }))
      }
    })
    return () => {
      controller.abort()
    }
  }, [selectedTaskKey, awaitingId, verifRefreshTick, canReadTaskVerifications, epoch])

  const handleInspectVerificationEvidence = async (req: VerificationRequestItem) => {
    if (!canManageWorkspaceContent(authSession.peek()) || actionBusyRef.current || deleteBusyRef.current) return
    const startEpoch = currentSessionEpoch()
    actionBusyRef.current = true
    setBusyAction(`evidence:${req.requestId}`)
    setFeedback(null)
    let res: Awaited<ReturnType<typeof fetchRelayQuery<TasksTabVerificationEvidenceQuery>>>
    try {
      res = await fetchRelayQuery<TasksTabVerificationEvidenceQuery>(
        tasksTabVerificationEvidenceQuery,
        { taskId: req.taskId, verificationId: req.requestId },
      )
    } finally {
      if (isEpochCurrent(startEpoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setBusyAction(null)
      }
    }
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (selectedTaskKeyRef.current !== req.taskId) return
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `검증 증거 조회 실패: ${res.error.message}` })
      return
    }
    const evidence = res.value?.verificationEvidence
    if (!evidence) {
      setFeedback({ kind: 'err', message: '검증 증거 조회 실패: 응답에 증거 정보가 없습니다.' })
      return
    }
    const data = mapVerificationEvidence(evidence)
    props.onInspect({
      title: '검증 제출 증거',
      subtitle: `${req.taskId} · ${req.requestId}`,
      kind: 'verification_evidence',
      data,
      render: () => html`
        <${VerificationEvidenceFiles} key=${req.requestId}
          taskId=${req.taskId} verificationId=${req.requestId} access=${evidence.access} />
        <div className="wk-mt-2"><${StructuredPayloadView} value=${data} defaultCollapsed=${false} /></div>
      `,
    })
  }

  const handleTaskVerificationVerdict = async (
    req: VerificationRequestItem,
    verdict: 'approve' | 'reject',
  ) => {
    if (!canManageWorkspaceContent(authSession.peek()) || actionBusyRef.current || deleteBusyRef.current) return
    const target = verdictTarget(req.taskId, req.requestId)
    if (!isEpochCurrent(epoch) || selectedTaskKeyRef.current !== req.taskId || awaitingId !== req.requestId
      || visibleVerificationRead?.kind !== 'ready' || !acceptsVerdict(req) || pendingVerdicts.has(target)) return
    const reason = (verdictReasonByReq[target] ?? '').trim()
    if (verdict === 'reject' && !reason) {
      setFeedback({ kind: 'err', message: '반려(reject) 시 사유를 반드시 입력해야 합니다.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    actionBusyRef.current = true
    setBusyAction(`verif:${req.requestId}`)
    setFeedback(null)
    let res: Awaited<ReturnType<typeof submitVerdict>>
    try {
      const workspace = await readWorkspacePrecondition()
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || !canManageWorkspaceContent(authSession.peek())
        || pendingVerdictTargets().has(target) || selectedTaskKeyRef.current !== req.taskId
        || reviewedSubmission.current !== req) return
      if (!workspace.ok) {
        setFeedback({ kind: 'err', message: workspace.error.message })
        return
      }
      res = await submitVerdict(req.taskId, req.requestId, verdict, reason, workspace.value)
    } finally {
      if (isEpochCurrent(startEpoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setBusyAction(null)
      }
    }
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      const { message, reread } = taskWriteFailure('검증 판정', res.error)
      setFeedback({ kind: 'err', message })
      if (reread) {
        resourceCache.invalidateTopic('verification')
        setVerifRefreshTick((n) => n + 1)
        void loadTaskSources('manual')
      }
      return
    }
    setVerdictReasonByReq(({ [target]: _done, ...rest }) => rest)
    pushShellToast(`검증 ${req.requestId} (${req.taskId}) ${verdict === 'approve' ? '승인' : '반려'} 완료`, 'success')
    rereadHitlAfterDecision(['verification'])
    resourceCache.invalidateTopic('verification')
    setVerifRefreshTick((n) => n + 1)
    void loadTaskSources('manual')
  }

  const discardTaskDraft = () => {
    taskDescMedia.reset()
    setDraft(blankTask)
    setCreateError(null)
    setShowCreateTask(false)
  }

  const handleCreateTask = async (e: SyntheticEvent) => {
    e.preventDefault()
    if (!canWriteWorkspaceContent(authSession.peek()) || actionBusyRef.current || deleteBusyRef.current
      || pendingCreation() || !isEpochCurrent(epoch)) return
    if (taskDescMedia.uploading) {
      setCreateError('이미지 업로드가 끝난 뒤 Task를 생성할 수 있습니다.')
      return
    }
    const args = taskArguments(draft)
    if (!args.title) {
      setCreateError('Task 제목을 입력하세요.')
      return
    }
    await finishCreation({ kind: 'new', form: createForm.current, args })
  }

  const finishCreation = async (intent:
    | { kind: 'new'; form: HTMLFormElement | null; args: ReturnType<typeof taskArguments> }
    | { kind: 'lookup'; id: string },
  ) => {
    if (actionBusyRef.current || deleteBusyRef.current || !isEpochCurrent(epoch)) return
    const workspaceId = activeWorkspaceId.peek()
    const current = () => isEpochCurrent(epoch) && workspaceId === activeWorkspaceId.peek()
      && canWriteWorkspaceContent(authSession.peek())
    const visible = () => mountedRef.current && (intent.kind === 'lookup'
      || (intent.form !== null && intent.form === createForm.current))
    const tell = (message: string) => {
      if (intent.kind === 'new' && visible()) setCreateError(message)
      else pushShellToast(message, 'error')
    }
    actionBusyRef.current = true
    setBusyAction(intent.kind === 'new' ? 'create-task' : 'check-task')
    setCreateError(null)
    setStopAskedFor(null)
    try {
      const workspace = await readWorkspacePrecondition()
      if (!current() || !visible()) return
      if (!workspace.ok) return tell(workspace.error.message)
      const result = intent.kind === 'new'
        ? await createTask(intent.args, workspace.value)
        : await checkCreation(intent.id, workspace.value)
      if (!current() || result.kind === 'stale') return
      if (result.kind === 'refused') return tell(`Task 생성 실패 · ${result.detail}`)
      if (result.kind === 'uncertain') {
        const prior = pendingCreation()
        if (intent.kind === 'new' && prior && mountedRef.current) waitingDraft.current = { id: prior.id, draft }
        if (!visible()) pushShellToast('Task 생성 결과를 확인하지 못했습니다. 작업 화면에서 생성 기록을 확인하세요.', 'warning')
      } else {
        // Closing and reopening can preserve a draft. A different draft must
        // survive both a late reply and a later receipt lookup.
        const submitted = intent.kind === 'new' ? draft
          : waitingDraft.current?.id === intent.id ? waitingDraft.current.draft : null
        waitingDraft.current = null
        if (mountedRef.current && submitted) {
          setDraft(current => current === submitted ? { ...blankTask, priority: submitted.priority } : current)
          if (visible() && submitted === draft) {
            taskDescMedia.reset()
            setShowCreateTask(false)
          }
        }
        pushShellToast(result.kind === 'created' ? `Task ${result.taskId} 생성 완료`
          : `Task ${result.taskId}의 생성 기록을 확인했습니다.`, 'success')
      }
      resourceCache.invalidateTopic('tasks')
      if (mountedRef.current) void loadTaskSources('manual')
    } finally {
      if (isEpochCurrent(epoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setBusyAction(null)
      }
    }
  }

  const handleLinkGoal = async (task: TaskItem) => {
    const linkable = checkTaskGoalLinkable(task)
    if (!linkable.ok) {
      setFeedback({
        kind: 'warn',
        message: linkable.error === 'Already_assigned'
          ? '이미 Goal에 연결된 Task는 재할당하거나 해제할 수 없습니다 (Already_assigned).'
          : '완료 또는 취소된 Task에는 Goal을 연결할 수 없습니다.',
      })
      return
    }
    const targetGoalId = linkGoalId.trim()
    if (!targetGoalId) {
      setFeedback({ kind: 'err', message: '연결할 Goal을 선택하세요.' })
      return
    }
    await handleTaskChange(task, 'link-goal')
  }

  const handleRecheck = async (task: TaskItem | DeletedTask) => {
    const workspaceId = activeWorkspaceId.peek()
    const current = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch) || workspaceId !== activeWorkspaceId.peek()) return false
      if ('requestedAt' in task) {
        const row = currentDeletion.current
        return canManageWorkspaceContent(authSession.peek()) && row?.id === task.id
          && row.requestedAt === task.requestedAt && row.cleanup === task.cleanup
      }
      return canWriteWorkspaceContent(authSession.peek()) && sameTaskState(currentTask.current, task)
    }
    if (!current() || actionBusyRef.current || deleteBusyRef.current || !pendingTaskChange(task.id)) return
    actionBusyRef.current = true
    setBusyAction('recheck')
    setFeedback(null)
    try {
      const outcome = await recheckTaskChange(task, current, () =>
        window.confirm(`${task.id} 요청을 보냈던 작업공간과 현재 경로가 다릅니다. 이전 요청의 결과는 확인할 수 없습니다. 이 화면에서 추적을 끝낼까요? 이미 보낸 요청은 취소되지 않습니다.`))
      if (!current()) {
        if (isEpochCurrent(epoch) && workspaceId === activeWorkspaceId.peek() && pendingTaskChange(task.id)) {
          pushShellToast(`${task.id} 선택이나 상태가 바뀌어 이전 요청이 보류 중입니다. 현재 상태를 다시 확인하세요.`, 'warning')
        }
        return
      }
      if (outcome === 'checked') {
        pushShellToast(`${task.id} 현재 상태를 확인했습니다. 새 요청은 보내지 않았습니다.`, 'info')
      } else if (outcome === 'stopped') {
        pushShellToast(`${task.id} 이전 작업공간의 요청 추적을 끝냈습니다. 처리 결과는 미확인입니다.`, 'warning')
        await loadTaskSources('manual')
      } else if (outcome === 'different_workspace') {
        setFeedback({ kind: 'warn', message: '요청을 보낸 작업공간에서 확인하세요.' })
      } else {
        setFeedback({ kind: 'warn', message: '원장의 현재 상태와 화면이 일치하는지 확인하지 못했습니다. 목록을 갱신한 뒤 다시 확인하세요.' })
        if ('requestedAt' in task) await loadTaskInspection(task.id, 'manual')
        else await loadTaskSources('manual')
      }
    } finally {
      if (isEpochCurrent(epoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setBusyAction(null)
      }
    }
  }

  const handleTaskChange = async (
    task: TaskItem, action: 'claim' | 'start' | 'release' | 'cancel' | 'link-goal',
  ) => {
    const canAct = action === 'link-goal' || action === 'cancel' ? canManageWorkspaceContent : canWriteWorkspaceContent
    const workspaceId = activeWorkspaceId.peek()
    const here = () => mountedRef.current && isEpochCurrent(epoch) && workspaceId === activeWorkspaceId.peek()
      && selectedTaskKeyRef.current === task.id
    const current = () => here() && canAct(authSession.peek()) && sameTaskState(currentTask.current, task)
    if (!current() || actionBusyRef.current || deleteBusyRef.current) return
    if (pendingTaskChange(task.id)) return
    actionBusyRef.current = true
    setBusyAction(action)
    setFeedback(null)
    try {
      const workspace = await readWorkspacePrecondition()
      if (!current() || pendingTaskChange(task.id)) {
        if (isEpochCurrent(epoch) && workspaceId === activeWorkspaceId.peek()) {
          pushShellToast(`${task.id} 선택이나 작업 상태가 바뀌어 요청을 보내지 않았습니다.`, 'warning')
        }
        return
      }
      if (!workspace.ok) {
        setFeedback({ kind: 'err', message: workspace.error.message })
        return
      }
      const res = action === 'link-goal'
        ? await linkGoal(task.id, linkGoalId.trim(), workspace.value)
        : action === 'cancel'
          ? await cancelTask(task.id, cancelReason.trim(), workspace.value)
          : await transitionTask(task.id, action, workspace.value)
      if (!isEpochCurrent(epoch) || workspaceId !== activeWorkspaceId.peek()) return
      if (!res.ok) {
        const label = action === 'link-goal' ? 'Goal 연결' : action === 'cancel' ? 'Task 취소' : `Task 전환 (${action})`
        const { message, reread } = taskWriteFailure(label, res.error)
        const pending = pendingTaskChange(task.id)
        const detail = pending ? `${label} 결과를 확인하지 못했습니다. 다시 보내기 전에 현재 상태를 확인하세요.` : message
        if (here()) setFeedback({ kind: pending ? 'warn' : 'err', message: detail })
        else pushShellToast(`${task.id} · ${detail}`, pending ? 'warning' : 'error')
        if (reread || pending) {
          resourceCache.invalidateTopic('tasks')
          await loadTaskSources('manual')
        }
        return
      }
      if (action === 'link-goal') {
        if (here()) setLinkGoalId('')
        pushShellToast(`${task.id} → Goal ${res.value} 연결 완료`, 'success')
      } else if (action === 'cancel') {
        if (here()) setCancelReason('')
        if (res.value === 'already_cancelled') pushShellToast(`Task ${task.id}은 이미 취소됐습니다.`, 'info')
        else pushShellToast(`Task ${task.id} 취소 완료`, 'success')
      } else if (res.value === 'unchanged') {
        pushShellToast(`${task.id} → ${action} · 이미 반영된 상태입니다.`, 'info')
      } else {
        pushShellToast(`${task.id} → ${action} 적용됨`, 'success')
      }
      resourceCache.invalidateTopic('tasks')
      await loadTaskSources('manual')
    } finally {
      if (isEpochCurrent(epoch)) {
        actionBusyRef.current = false
        if (mountedRef.current) setBusyAction(null)
      }
    }
  }

  // Deletes the task, or finishes the cleanup of one that is already deleted.
  const handleDeleteTask = async (taskId: string, operation: 'delete' | 'cleanup') => {
    const workspaceId = activeWorkspaceId.peek()
    const startEpoch = currentSessionEpoch()
    const current = () => mountedRef.current && isEpochCurrent(startEpoch) && workspaceId === activeWorkspaceId.peek()
      && canManageWorkspaceContent(authSession.peek()) && deletionTarget.current?.id === taskId
      && deletionTarget.current.operation === operation
    if (!isEpochCurrent(epoch) || !current() || deleteBusyRef.current || actionBusyRef.current) return
    deleteBusyRef.current = true
    setBusyAction('delete')
    setDeletingTask(selectedTask)
    setFeedback(null)
    let res: Awaited<ReturnType<typeof deleteTask>>
    try {
      const workspace = await readWorkspacePrecondition()
      if (!current()) return
      if (!workspace.ok) {
        setFeedback({ kind: 'err', message: workspace.error.message })
        setDeleteAskedFor(null)
        return
      }
      res = await deleteTask(taskId, workspace.value, { confirmRetry: true })
    } finally {
      if (isEpochCurrent(startEpoch)) {
        deleteBusyRef.current = false
        if (mountedRef.current) {
          setBusyAction(null)
          setDeletingTask(null)
        }
      }
    }
    if (!isEpochCurrent(startEpoch) || workspaceId !== activeWorkspaceId.peek() || !canManageWorkspaceContent(authSession.peek())) return
    const active = deepestActiveElement()
    const dialog = deleteConfirmRef.current
    const shouldRestoreOnFail =
      !res.ok && current()
      && dialog !== null
      && (
        (active !== null && dialog.contains(active))
        || canRestoreFocus(deleteButtonRef.current)
      )
    if (shouldRestoreOnFail) pendingDeleteFocusRef.current = taskId
    if (mountedRef.current) setDeleteAskedFor(previous => previous === taskId ? null : previous)
    if (!res.ok) {
      const what = operation === 'delete' ? '삭제' : '뒤처리'
      const { message, reread } = taskWriteFailure(`Task ${taskId} ${what}`, res.error)
      if (current()) setFeedback({ kind: 'err', message })
      else pushShellToast(message, 'error')
      if (reread) {
        resourceCache.invalidateTopic('tasks')
        await loadTaskSources('manual')
      }
      return
    }
    if (current()) setFeedback(null)
    const { status, unfinished } = res.value
    if (mountedRef.current) setDeletionReceipts(previous => new Map(previous).set(taskId, unfinished))
    if (status === 'deleted') {
      pushShellToast(`Task ${taskId} 삭제 완료`, 'success')
    } else if (status === 'already_absent') {
      pushShellToast(`Task ${taskId}는 이미 없습니다. 뒤처리를 확인했습니다.`, 'info')
    } else {
      pushShellToast(`Task ${taskId}는 지웠지만 뒤처리가 남았습니다 · ${unfinished.join(' · ')}`, 'error')
      // The list no longer holds the task, so its link is where the cleanup
      // that is left can be seen and asked for again. A reader who has opened
      // something else since stays there.
      if (mountedRef.current && selectedTaskKeyRef.current === taskId && props.entityId !== taskId) {
        props.onNavigate(entityPath(ROUTE.workTasks, taskId))
      }
    }
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const taskCountLabel = (count: number) => !tasksCurrent ? '—' : partial ? `확인 ${count}` : String(count)

  const chipItems: readonly { id: TaskFilterChip; label: string; count: string }[] = [
    { id: 'all', label: '전체', count: taskCountLabel(counts.all) },
    { id: 'active', label: TASK_ACTIVE_LABEL, count: taskCountLabel(counts.active) },
    { id: 'rejected', label: '반려됨', count: taskCountLabel(counts.rejected) },
    { id: 'awaiting_verify', label: TASK_STATUS_COPY.AwaitingVerification.ko, count: taskCountLabel(counts.awaiting_verify) },
    { id: 'todo', label: TASK_STATUS_COPY.Todo.ko, count: taskCountLabel(counts.todo) },
    { id: 'unlinked', label: TASK_NO_GOAL_LABEL, count: taskCountLabel(counts.unlinked) },
    { id: 'done', label: TASK_STATUS_COPY.Done.ko, count: taskCountLabel(counts.done) },
    { id: 'cancelled', label: TASK_STATUS_COPY.Cancelled.ko, count: taskCountLabel(counts.cancelled) },
  ]

  // The server lists only the latest of the finished Tasks, which matters to a filter that lists them.
  const omittedHere = chip === 'all' || chip === 'done' || chip === 'cancelled' ? execution?.omitted ?? 0 : 0
  const emptyMessage = partial
    ? '읽은 Task 중에는 조건에 맞는 항목이 없습니다.'
    : omittedHere > 0 ? '표시 범위에 해당하는 Task가 없습니다.' : '조건에 맞는 Task가 없습니다.'
  const createFace = createButtonFace(isMobileViewport.value, showCreateTask, '새 Task')
  const readState = html`
    <${ReadState}
      reads=${[
        { label: '계획 목록', observation: planningObs, late: planningLate },
        { label: '실행 Task', observation: executionObs, late: executionLate,
          retained: execution?.retained, unreadable: execution?.unreadable },
      ]}
      onReread=${() => loadTaskSources('manual')}
    />
  `

  const masterPane = html`
    <div className="wk-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.tasks)}</h1>

      <div className="wk-filter-bar">
        <div className="list-head-row">
          <select
            className="ap-select"
            data-testid="tasks-status-filter"
            aria-label="Task 상태 필터"
            value=${chip}
            onChange=${(event: SyntheticEvent) => setChip((event.currentTarget as HTMLSelectElement).value as TaskFilterChip)}
          >
            ${chipItems.map(item => html`
              <option key=${item.id} value=${item.id}>${item.label} (${item.count})</option>
            `)}
          </select>
          <input
            ref=${searchInputRef}
            type="search"
            enterKeyHint="search"
            data-shortcut-search="true"
            className="wk-input wk-filter-search"
            placeholder="Task 검색"
            title="제목, ID, 담당 Keeper, Goal ID에서 찾습니다"
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
            onKeyDown=${handleSearchKeyDown}
            aria-label="Task 검색"
          />
          ${canWriteTasks && html`<button type="button" className=${createFace.className} aria-label=${createFace.ariaLabel} onClick=${() => setShowCreateTask((v) => !v)}>${createFace.content}</button>`}
        </div>
        <${HarnessCorrections} />
      </div>

      ${creation && !creation.busy && html`
        <div className="wk-notice wk-notice--warn" role="status">
          <div>${creation.detail}</div>
          <div>생성 요청 <code>${creation.id}</code> · 다시 확인해도 새 Task를 만들지 않습니다.</div>
          <div className="wk-actions">
            <button type="button" className="btn-ghost" disabled=${busyAction !== null}
              onClick=${() => void finishCreation({ kind: 'lookup', id: creation.id })}>생성 결과 다시 확인</button>
            ${stopAskedFor === creation.id ? html`
              <span>이전 요청은 취소되지 않습니다. 같은 내용을 새로 보내면 Task가 중복될 수 있습니다.</span>
              <button type="button" className="btn-ghost" onClick=${() => setStopAskedFor(null)}>계속 확인</button>
              <button type="button" className="btn-ghost" disabled=${busyAction !== null}
                onClick=${() => {
                  stopCheckingCreation(creation.id)
                  setStopAskedFor(null)
                  waitingDraft.current = null
                }}>중복 가능성을 확인하고 기록 닫기</button>
            ` : html`
              <button type="button" className="btn-ghost" disabled=${busyAction !== null}
                onClick=${() => setStopAskedFor(creation.id)}>이 요청 확인 중단</button>
            `}
          </div>
        </div>
      `}
      ${creation?.busy && html`<div className="wk-notice" role="status">${creation.detail}</div>`}
      ${canWriteTasks && showCreateTask && html`
        <form ref=${createForm} className="wk-form wk-inset" onSubmit=${handleCreateTask}>
          <div className="wk-section-title">새 Task 추가</div>
          <${TaskTextFields} draft=${draft} change=${changeDraft} media=${taskDescMedia}
            busy=${busyAction !== null} submit=${handleCreateTask} />
          <div className="wk-form-grid">
            <div className="wk-field">
              <label htmlFor="new-task-pri">우선순위</label>
              <input id="new-task-pri" type="number" min="1" max="5" className="wk-input tnum" disabled=${busyAction !== null} value=${draft.priority} onInput=${(e: SyntheticEvent<HTMLInputElement>) => changeDraft({ priority: Number(e.currentTarget.value) })} />
            </div>
            <div className="wk-field">
              <label htmlFor="new-task-goal">연결 Goal (선택 — 미지정 시 독립 Task)</label>
              <select id="new-task-goal" className="wk-select" disabled=${busyAction !== null} value=${draft.goalId} onChange=${(e: SyntheticEvent<HTMLSelectElement>) => changeDraft({ goalId: e.currentTarget.value })}>
                <option value="">(없음 — 독립 Task)</option>
                ${goalSelectChoices(planning?.goals ?? [], draft.goalId).map((g) => html`<option key=${g.id} value=${g.id}>${goalChoiceLabel(g)}</option>`)}
              </select>
            </div>
          </div>
          <p className="wk-muted-sm">기본적으로 쉬는 Keeper는 다음에 깨어날 때 이 Task를 봅니다. 패치베이에서 ‘작업 생성’을 ‘바로’로 연결하면 조건에 맞을 때 Keeper를 깨웁니다. 연결이 없다면 메시지로 바로 맡길 수 있습니다.</p>
          ${createError && html`<div className="wk-notice wk-notice--err" role="alert">${createError}</div>`}
          <div className="wk-actions">
            <input
              ref=${taskDescMedia.fileInputRef}
              type="file"
              accept=${WORKSPACE_MEDIA_ACCEPT}
              multiple
              className="kn-editor-file-input"
              tabIndex=${-1}
              aria-hidden="true"
              onChange=${taskDescMedia.handleFileInputChange}
            />
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              data-testid="task-desc-upload-btn"
              disabled=${busyAction !== null || taskDescMedia.uploading}
              onClick=${taskDescMedia.openFilePicker}
            >
              ${taskDescMedia.uploading ? '업로드 중…' : '이미지 첨부'}
            </button>
            <button type="submit" className="btn-primary" disabled=${creation !== null || busyAction !== null || taskDescMedia.uploading}>${busyAction === 'create-task' ? '생성 중…' : '생성'}</button>
            <button type="button" className="btn-ghost" onClick=${discardTaskDraft}>취소</button>
          </div>
        </form>
      `}

      ${omittedHere > 0 && html`<div className="wk-notice wk-inset" role="note">끝난 Task ${omittedHere}건 생략</div>`}
        <${VirtualList}
          scrollParent=${isPhoneOnItsSide.value}
          items=${filteredTasks}
          estimateSize=${76}
          height="100%"
          ariaLabel="Task 목록"
          keyboardNavigation=${true}
          getItemKey=${(t: TaskItem) => t.id}
          selectedKey=${selectedTaskKey}
          empty=${tasksCurrent && html`
            <div className="wk-detail-pad">
              <span className="dtable-absent">${emptyMessage}</span>
              ${(query.trim() !== '' || (tasks.length > 0 && chip !== 'all')) && (() => {
                const chipHasTasks = filterTasksByChip(tasks, chip).length > 0
                const searchOnly = query.trim() !== '' && (chipHasTasks || tasks.length === 0 || chip === 'all')
                return html`
                  <div className="wk-actions wk-mt-1">
                    <button
                      type="button"
                      className="btn-ghost wk-btn-compact"
                      data-testid="tasks-filter-reset"
                      onClick=${() => {
                        setQuery('')
                        if (!searchOnly) setChip('all')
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
              ${idQuery !== '' && html`
                <div className="wk-actions wk-mt-1">
                  <button
                    type="button"
                    className="btn-ghost wk-btn-compact"
                    data-testid="task-find-by-id"
                    data-opens-detail
                    onClick=${() => {
                      // The route can already name this id while another row is
                      // selected, and navigating to the same path changes nothing.
                      setSelectedTaskId(idQuery)
                      props.onNavigate(entityPath(ROUTE.workTasks, idQuery))
                    }}
                  >
                    「${idQuery}」를 Task ID로 보관함까지 찾기
                  </button>
                </div>
              `}
            </div>
          `}
          renderItem=${(t: TaskItem) => html`
            <button
              type="button"
              className="wk-row-btn"
              title=${t.id}
              data-opens-detail
              data-selected=${selectedTask?.id === t.id ? 'true' : 'false'}
              onClick=${() => setSelectedTaskId(t.id)}
            >
              <div className="wk-row-top">
                <span className="wk-row-title" title=${t.title}>${t.title}</span>
                <span className=${`wk-badge wk-badge--${taskStatusTone(t.status)}`}>${TASK_STATUS_COPY[t.status].ko}</span>
                <${TaskRejectionBadge} task=${t} />
                <${TaskStateAge} task=${t} />
              </div>
              <div className="wk-row-meta">
                <span className="mono">P${t.priority}</span>
                ${t.assignee ? html`<${KeeperBadge} id=${t.assignee} />` : html`<span>미배정</span>`}
                ${t.goalId && html`<span className="wk-badge wk-badge--info" title=${t.goalId}>Goal 연결됨</span>`}
              </div>
            </button>
          `}
        />
      ${readState}
    </div>
  `

  useShortcutHandler(
    'workspace',
    (event) => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return false
      if (filteredTasks.length === 0) return false

      const currentIdx = selectedTask ? filteredTasks.findIndex((t) => t.id === selectedTask.id) : -1
      const inList = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      if (event.code === 'KeyJ' || (!inList && event.key === 'ArrowDown')) {
        event.preventDefault()
        const next = filteredTasks[Math.min(filteredTasks.length - 1, currentIdx + 1)]
        if (next) setSelectedTaskId(next.id)
        return true
      }
      if (event.code === 'KeyK' || (!inList && event.key === 'ArrowUp')) {
        event.preventDefault()
        const next = filteredTasks[currentIdx <= 0 ? 0 : currentIdx - 1]
        if (next) setSelectedTaskId(next.id)
        return true
      }
      if (event.key === 'Home') {
        event.preventDefault()
        const first = filteredTasks[0]
        if (first) setSelectedTaskId(first.id)
        return true
      }
      if (event.key === 'End') {
        event.preventDefault()
        const last = filteredTasks[filteredTasks.length - 1]
        if (last) setSelectedTaskId(last.id)
        return true
      }
      if (event.key === 'Enter' && selectedTask
        && !(event.target instanceof Element && event.target.closest('button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'))) {
        event.preventDefault()
        setSelectedTaskId(selectedTask.id)
        return true
      }
      return false
    },
    { id: 'work:tasks-nav' },
  )

  const detailPane =
    selectedTask
      ? (() => {
          const linkCheck = checkTaskGoalLinkable(selectedTask)
          // Every control below changes the backlog, and none of them reaches
          // a task the archive holds.
          const canWriteTask = canWriteTasks && !selectedTaskArchived
          const changePending = pendingTaskChange(selectedTask.id)
          const changeBlocked = changePending || busyAction !== null
          const canAdminThisTask = canAdminTask && !selectedTaskArchived
          // The server starts and releases a Task only for the account that
          // holds it.
          const heldByViewer = session.kind === 'signed_in' && selectedTask.assignee === session.accountId
          return html`
            <div className="wk-detail-pad">
              ${feedback && html`<div className=${`wk-notice wk-notice--${feedback.kind}`} role="alert">${feedback.message}</div>`}
              <div className="wk-section-head">
                <div className="wk-min-w-0">
                  <div className="mono wk-sub-id">${selectedTask.id}</div>
                  <h2 className="wk-heading">${selectedTask.title}</h2>
                </div>
                <div className="wk-actions">
                  <span className=${`wk-badge wk-badge--${taskStatusTone(selectedTask.status)}`}>${TASK_STATUS_COPY[selectedTask.status].ko}</span>
                  <button type="button" className="btn-ghost"
                    onClick=${() => props.onNavigate(connectorTimelinePath({ kind: 'task', id: selectedTask.id }))}>커넥터 타임라인</button>
                </div>
              </div>
              ${selectedTaskArchived && html`
                <div className="wk-notice wk-notice--info" role="note" data-testid="task-archived-notice">
                  목록에 두는 기간이 지나 보관된 Task입니다. 읽기만 됩니다.
                  ${' '}<${SettingsLink} page="records" />
                </div>
              `}
              ${unlistedTaskId !== null && !selectedTaskArchived && html`
                <div className="wk-notice wk-notice--info" role="note" data-testid="task-unlisted-notice">
                  목록에서 확인되지 않아 ID로 따로 조회한 Task입니다.
                </div>
              `}

              <div className="wk-kv-grid">
                <div className="wk-kv">
                  <span className="wk-kv-k">담당자</span>
                  <span className="wk-kv-v">${selectedTask.assignee ? html`<${KeeperBadge} id=${selectedTask.assignee} />` : '없음'}</span>
                </div>
                <div className="wk-kv">
                  <span className="wk-kv-k">연결 Goal</span>
                  <span className="wk-kv-v">
                    ${selectedTask.goalId
                      ? html`
                          <button
                            type="button"
                            className="btn-ghost wk-btn-compact"
                            onClick=${() => props.onNavigate(entityPath(ROUTE.workGoals, selectedTask.goalId!))}
                          >
                            ${selectedTask.goalId} →
                          </button>
                        `
                      : '없음 (독립 Task)'}
                  </span>
                </div>
                <div className="wk-kv">
                  <span className="wk-kv-k">우선순위</span>
                  <span className="wk-kv-v tnum">P${selectedTask.priority}</span>
                </div>
                ${!canReadTaskVerifications && selectedTask.verificationId && html`
                  <div className="wk-kv">
                    <span className="wk-kv-k">검증 ID</span>
                    <span className="wk-kv-v mono">${selectedTask.verificationId}</span>
                  </div>
                `}
              </div>

              ${selectedTask.description && html`
                <section className="wk-section">
                  <h3 className="wk-section-title">설명</h3>
                  <${MarkdownContent} class="wk-prose" text=${selectedTask.description} document onNavigate=${props.onNavigate} />
                </section>
              `}

              <${TaskCriteria} criteria=${selectedTask.criteria} />

              ${canReadMember && !sharedReadOnly && html`
                <${TaskPlanSection} key=${`plan:${epoch}:${selectedTask.id}`} taskId=${selectedTask.id} />
              `}

              <${WorkMaterials} key=${`${epoch}:${selectedTask.id}`}
                target=${{ kind: 'task', id: selectedTask.id }} onNavigate=${props.onNavigate} />

              <${TaskFlawRejectionsSection} rejections=${selectedTask.flawRejections} />

              ${selectedTask.handoff.kind === 'unreadable' && html`
                <div className="wk-notice wk-notice--warn" role="note">이 Task에 남은 인계 메모를 읽을 수 없습니다. 원본 검사에서 값을 확인하세요.</div>
              `}
              ${selectedTask.handoff.kind === 'readable' && html`
                <section className="wk-section" aria-label="인계 메모">
                  <h3 className="wk-section-title">인계 메모 (handoff)</h3>
                  <div className="wk-kv-grid">
                    <div className="wk-kv">
                      <span className="wk-kv-k">넘긴 이유</span>
                      <span className="wk-kv-v">${selectedTask.handoff.context.reason ?? '없음'}</span>
                    </div>
                    <div className="wk-kv">
                      <span className="wk-kv-k">다음 단계</span>
                      <span className="wk-kv-v">${selectedTask.handoff.context.next_step ?? '없음'}</span>
                    </div>
                    <div className="wk-kv">
                      <span className="wk-kv-k">실패 유형</span>
                      <span className="wk-kv-v">${selectedTask.handoff.context.failure_mode ?? '없음'}</span>
                    </div>
                    <div className="wk-kv">
                      <span className="wk-kv-k">남긴 이 / 시각</span>
                      <span className="wk-kv-v">${selectedTask.handoff.context.updated_by ?? '없음'} · ${formatRelativeTime(selectedTask.handoff.context.updated_at)}</span>
                    </div>
                  </div>
                  ${selectedTask.handoff.context.summary && html`<${MarkdownContent} class="wk-prose" text=${selectedTask.handoff.context.summary} />`}
                  ${(selectedTask.handoff.context.evidence_refs?.length ?? 0) > 0 && html`
                    <ul className="wk-prose">
                      ${selectedTask.handoff.context.evidence_refs?.map((ref) => html`<li key=${ref} className="mono">${ref}</li>`)}
                    </ul>
                  `}
                </section>
              `}

              <section className="wk-section" aria-label="Task 작업 제어">
                <h3 className="wk-section-title">Task 상태 바꾸기</h3>
                ${changePending && canWriteTask && html`
                  <div className="wk-notice">
                    이전 요청의 결과가 불확실합니다. 원장에서 이 작업을 다시 읽은 뒤 다음 동작을 선택하세요.
                    <button type="button" className="btn-ghost" disabled=${busyAction !== null}
                      onClick=${() => void handleRecheck(selectedTask)}>Task 상태 다시 확인</button>
                  </div>
                `}
                <div className="wk-actions">
                  ${canWriteTask && selectedTask.status === 'Todo' && html`
                    <button type="button" className="btn-primary" disabled=${changeBlocked} onClick=${() => void handleTaskChange(selectedTask, 'claim')}>
                      Claim (담당 잡기)
                    </button>
                  `}
                  ${canWriteTask && heldByViewer && selectedTask.status === 'Claimed' && html`
                    <button type="button" className="btn-primary" disabled=${changeBlocked} onClick=${() => void handleTaskChange(selectedTask, 'start')}>
                      Start (진행 시작)
                    </button>
                    <button type="button" className="btn-ghost" disabled=${changeBlocked} onClick=${() => void handleTaskChange(selectedTask, 'release')}>
                      Release (담당 해제)
                    </button>
                  `}
                  ${canWriteTask && heldByViewer && selectedTask.status === 'InProgress' && html`
                    <button type="button" className="btn-ghost" disabled=${changeBlocked} onClick=${() => void handleTaskChange(selectedTask, 'release')}>
                      Release
                    </button>
                  `}
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => props.onInspect({
                      title: `Task: ${selectedTask.title}`,
                      subtitle: `${selectedTask.id} · ${selectedTask.status}`,
                      kind: 'task',
                      data: selectedTask,
                    })}
                  >
                    원본 검사
                  </button>
                </div>

                ${canAdminThisTask && selectedTask.status !== 'Done' && selectedTask.status !== 'Cancelled' && html`
                  <div className="wk-row-wrap wk-mt-2">
                    <input
                      type="text"
                      className="wk-input wk-flex-input"
                      placeholder="취소 사유 (선택)"
                      value=${cancelReason}
                      onInput=${(e: SyntheticEvent) => setCancelReason((e.target as HTMLInputElement).value)}
                      disabled=${busyAction !== null} aria-label="Task 취소 사유"
                    />
                    <button type="button" className="wk-btn-warn" disabled=${changeBlocked} onClick=${() => void handleTaskChange(selectedTask, 'cancel')}>
                      Cancel Task
                    </button>
                    <button type="button" ref=${deleteButtonRef} className="wk-btn-danger" disabled=${changeBlocked}
                      aria-expanded=${deleteAskedFor === selectedTask.id ? 'true' : 'false'}
                      onClick=${() => setDeleteAskedFor(selectedTask.id)}>
                      Delete Task
                    </button>
                  </div>
                `}
                ${canAdminThisTask && (selectedTask.status === 'Done' || selectedTask.status === 'Cancelled') && html`
                  <div className="wk-actions wk-mt-1">
                    <button type="button" ref=${deleteButtonRef} className="wk-btn-danger" disabled=${changeBlocked}
                      aria-expanded=${deleteAskedFor === selectedTask.id ? 'true' : 'false'}
                      onClick=${() => setDeleteAskedFor(selectedTask.id)}>
                      Delete Task
                    </button>
                  </div>
                `}
                ${canAdminThisTask && deleteAskedFor === selectedTask.id && (() => {
                  const cancelDeleteConfirm = () => {
                    const active = deepestActiveElement()
                    const dialog = deleteConfirmRef.current
                    setDeleteAskedFor(null)
                    if (
                      deleteButtonRef.current?.isConnected
                      && ((dialog !== null && active !== null && dialog.contains(active)) || canRestoreFocus(deleteButtonRef.current))
                    ) {
                      deleteButtonRef.current.focus()
                    }
                  }
                  return html`
                  <div
                    ref=${deleteConfirmRef}
                    role="alertdialog"
                    aria-label="Task 삭제 확인"
                    data-testid="task-delete-confirm"
                    className="wk-notice wk-notice--err wk-delete-confirm wk-mt-1"
                    onKeyDown=${(e: ReactKeyboardEvent) => {
                      if (!isDismissEscape(e)) return
                      e.preventDefault()
                      e.stopPropagation()
                      e.nativeEvent.stopPropagation()
                      if (busyAction !== null) return
                      cancelDeleteConfirm()
                    }}
                  >
                    <span>이 Task를 지웁니다. 되돌릴 수 없습니다.</span>
                    <div className="wk-actions">
                      <button type="button" className="btn-ghost" autoFocus=${true} disabled=${busyAction !== null} onClick=${cancelDeleteConfirm}>취소</button>
                      <button
                        type="button"
                        className="wk-btn-danger"
                        disabled=${busyAction !== null}
                        aria-busy=${busyAction === 'delete'}
                        onKeyDown=${preventRepeatedEnter}
                        onClick=${() => {
                          void handleDeleteTask(selectedTask.id, 'delete')
                        }}
                      >
                        삭제 확인
                      </button>
                    </div>
                  </div>
                `
                })()}
                ${!canAdminTask && !selectedTaskArchived && html`
                  <div className="wk-muted-sm wk-mt-1" data-testid="task-admin-locked">
                    ${sharedReadOnly
                      ? '이 서버에서는 Task 취소·삭제와 Goal 연결을 지원하지 않습니다.'
                      : 'Task 취소·삭제 및 Goal 연결은 관리자 전용입니다.'}
                  </div>
                `}
              </section>

              ${canReadTaskVerifications && html`
                <section className="wk-section" aria-label="Task 검증 판정">
                  <div className="wk-section-head">
                    <h3 className="wk-section-title">
                      검증 판정 <span className="wk-chip-count">(${visibleVerificationRead?.kind === 'ready' && verificationCoverageNotices.length === 0 ? taskVerifications.length : '—'})</span>
                    </h3>
                    <div className="wk-pane-status-slot">
                      ${(!visibleVerificationRead || visibleVerificationRead.kind === 'loading') && html`
                        <span
                          className="wk-status-pill wk-status-pill--info"
                          role="status"
                          title=${visibleVerificationReport ? '검증 이력 갱신 중 · 마지막 조회 표시' : '검증 이력을 불러오는 중…'}
                        >
                          <${InlineSpinner} size="xs" />
                          <span className="wk-status-pill-text">
                            ${visibleVerificationReport ? '갱신 중 · 마지막 조회' : '검증 이력 불러오는 중…'}
                          </span>
                        </span>
                      `}
                    </div>
                  </div>
                  ${canAdminTask && awaitingId !== null && pendingVerdicts.has(verdictTarget(selectedTask.id, awaitingId)) && html`
                    <div className="wk-notice" role="status">
                      이전 판정이 반영됐는지 확인되지 않았습니다.
                      <button type="button" className="btn-ghost"
                        disabled=${busyAction !== null || visibleVerificationRead?.kind === 'loading'}
                        onClick=${() => {
                          setVerifRefreshTick(tick => tick + 1)
                          void loadTaskSources('manual')
                        }}>판정 대기 상태 다시 확인</button>
                    </div>
                  `}
                  ${visibleVerificationRead?.kind === 'failed' && html`
                    <div className="wk-notice wk-notice--err" role="alert">검증 이력 조회 실패 · ${visibleVerificationRead.message}${visibleVerificationReport ? ' · 마지막 조회 표시' : ''}</div>
                  `}
                  ${verificationCoverageNotices.length > 0 && html`
                    <div className="wk-notice" role="status">${verificationCoverageNotices.join(' · ')}</div>
                  `}
                  ${visibleVerificationRead?.kind === 'ready' && verificationCoverageNotices.length === 0
                    && taskVerifications.length === 0 && html`<p className="wk-muted-sm">표시할 검증 이력이 없습니다.</p>`}
                  <div className="wk-stack-1">
                    ${taskVerifications.map((vr) => {
                      const target = verdictTarget(vr.taskId, vr.requestId)
                      const reviewLabel = reviewObservationLabel(vr.review)
                      const reviewDetail = reviewObservationDetail(vr.review)
                      return html`
                      <div key=${target} className="wk-kv">
                        <div className="wk-row-top">
                          <span className="mono wk-sub-id" title=${vr.requestId}>${vr.requestId}</span>
                          ${reviewLabel !== null && html`
                            <span className=${`wk-badge wk-badge--${reviewTone(vr.review)}`} data-review=${vr.review.kind}>
                              ${reviewLabel}
                            </span>
                          `}
                        </div>
                        <div className="wk-muted-sm">
                          제출: ${vr.submittedBy}${vr.createdAt ? ` · ${formatRelativeTime(vr.createdAt)}` : ''}
                        </div>
                        ${reviewDetail !== null && html`<div className="wk-body-pre">${reviewDetail}</div>`}
                        <${VerificationSubmission} request=${vr} />
                        ${canAdminTask && !selectedTaskArchived && html`
                          <div className="wk-actions wk-mt-1">
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busyAction !== null}
                              onClick=${() => void handleInspectVerificationEvidence(vr)}
                            >
                              증거 조회
                            </button>
                          </div>
                        `}
                        ${canAdminTask
                          && !selectedTaskArchived
                          && awaitingId === vr.requestId && acceptsVerdict(vr)
                          && awaitingRows.length === 1
                          && html`
                          <div className="wk-mt-1" data-testid="task-verdict-controls">
                            <input
                              type="text"
                              className="wk-input"
                              placeholder="반려 사유 (반려 시 필수)"
                              aria-label=${`${vr.requestId} 반려 사유`}
                              value=${verdictReasonByReq[target] ?? ''}
                              onInput=${(e: SyntheticEvent) => {
                                const val = (e.target as HTMLInputElement).value
                                setVerdictReasonByReq((prev) => ({ ...prev, [target]: val }))
                              }}
                            />
                            <${TargetLockedAction}
                              target=${{
                                workspaceId: activeWorkspaceId.value,
                                keeper: vr.submittedBy || 'worker',
                                requestId: vr.requestId,
                                revision: vr.requestId,
                              }}
                              currentRevision=${awaitingId}
                              lockedEpoch=${epoch}
                              onRefresh=${() => setVerifRefreshTick((n) => n + 1)}
                            >
                              <button
                                type="button"
                                className="wk-btn-ok"
                                disabled=${busyAction !== null || pendingVerdicts.has(target) || visibleVerificationRead?.kind !== 'ready'}
                                onClick=${() => void handleTaskVerificationVerdict(vr, 'approve')}
                              >
                                검증 승인
                              </button>
                              <button
                                type="button"
                                className="wk-btn-danger"
                                disabled=${busyAction !== null || pendingVerdicts.has(target) || visibleVerificationRead?.kind !== 'ready'}
                                onKeyDown=${preventRepeatedEnter}
                                onClick=${() => void handleTaskVerificationVerdict(vr, 'reject')}
                              >
                                검증 반려
                              </button>
                            <//>
                          </div>
                        `}
                      </div>
                    `})}
                  </div>
                  <${TaskVerificationRuns} key=${`runs:${epoch}:${selectedTask.id}`} taskId=${selectedTask.id} />
                </section>
              `}

              ${!selectedTaskArchived && linkCheck.ok && html`<section className="wk-section" aria-label="Goal 연결">
                <h3 className="wk-section-title">목표(Goal) 연결</h3>
                ${!canAdminTask
                  ? html`<div className="wk-notice" data-testid="task-link-goal-admin-locked">${sharedReadOnly
                    ? '이 서버에서는 Goal 연결을 지원하지 않습니다.'
                    : 'Goal 연결은 관리자 전용입니다.'}</div>`
                  : html`
                      <div className="wk-row-wrap">
                        <select
                          className="wk-select wk-flex-input"
                          value=${linkGoalId}
                          onChange=${(e: SyntheticEvent) => setLinkGoalId((e.target as HTMLSelectElement).value)}
                          disabled=${busyAction !== null} aria-label="연결할 Goal 선택"
                        >
                          <option value="">Goal 선택…</option>
                          ${goalSelectChoices(planning?.goals ?? [], linkGoalId).map((g) => html`<option key=${g.id} value=${g.id}>${goalChoiceLabel(g)}</option>`)}
                        </select>
                        <button
                          type="button"
                          className="btn-primary"
                          disabled=${changeBlocked || !linkGoalId}
                          onClick=${() => void handleLinkGoal(selectedTask)}
                        >
                          Goal 연결
                        </button>
                      </div>
                    `}
              </section>`}

              <${TaskHistorySection} key=${`history:${epoch}:${selectedTask.id}`} taskId=${selectedTask.id} />
            </div>
          `
        })()
      : unlistedTaskId !== null
        ? html`
            <div className="wk-detail-pad">
              ${feedback && html`<div className=${`wk-notice wk-notice--${feedback.kind}`} role="alert">${feedback.message}</div>`}
              ${canAdminTask && inspectedDeletion && pendingOnDeletion && html`
                <div className="wk-notice">
                  이전 변경 결과가 불확실합니다. 뒤처리 전에 원장의 삭제 기록을 확인하세요.
                  <button type="button" className="btn-ghost" disabled=${busyAction !== null}
                    onClick=${() => void handleRecheck(inspectedDeletion)}>삭제 상태 다시 확인</button>
                </div>
              `}
              <${TaskInspectionNotice}
                taskId=${unlistedTaskId}
                observation=${inspectionObs}
                onRetry=${() => void loadTaskInspection(unlistedTaskId, 'manual')}
                unfinished=${canAdminTask ? deletionReceipts.get(unlistedTaskId) ?? null : null}
                cleanupUnconfirmed=${canAdminTask && cleanupUnconfirmed}
                onFinishCleanup=${canAdminTask && inspectedDeletion?.id === unlistedTaskId && !pendingOnDeletion ? () => void handleDeleteTask(unlistedTaskId, 'cleanup') : null}
                busy=${busyAction !== null}
              />
            </div>
          `
        : null

  return html`
    <div ref=${rootRef} className="wk-pane-grow">
      <${MasterDetail}
        splitId="work-tasks"
        master=${masterPane}
        detail=${detailPane}
        hasSelection=${selectedTask !== null || unlistedTaskId !== null}
        selectionKey=${selectedTaskId}
        linkedKey=${props.entityId ?? null}
        masterLabel="Task 목록"
        detailLabel="Task 상세"
        emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">항목을 선택하세요.</span></div>`}
      />
    </div>
  `
}
