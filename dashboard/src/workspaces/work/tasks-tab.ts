/**
 * `2 Work > Tasks & Schedules` Tab (`tasks-tab.ts`)
 *
 * - `MasterDetail` + `VirtualList` (bounded DOM even with hundreds of tasks).
 * - 8 status filter chips (`All | Active | AwaitingVerify | Todo | Unlinked | Done | Cancelled | Schedules`)
 *   with exact reconciled counts (`Active = Claimed + InProgress`, fixing `#7`!).
 *   The tab opens on `Active`, the tasks someone is working on, unless the route names a filter.
 * - Full CRUD: Create Task (`masc_add_task`), Claim/Transition (`masc_transition`),
 *   Goal-link (`POST /api/v1/tasks/:id/link-goal` — strictly goalless tasks only per `constitution.xml`),
 *   Cancel (`POST /api/v1/dashboard/tasks/cancel`), Delete (`POST /api/v1/dashboard/tasks/delete`).
 * - Cursor-paginated Task History Timeline (`GET /api/v1/dashboard/tasks/history/page?task_id=&limit=20[&cursor=]`,
 *   with per-effect `AbortController` race guard and explicit `409 task_history_source_changed` handling).
 * - A link to a task the list does not hold is read through `GET /api/v1/dashboard/tasks/inspection`
 *   (the backlog, then the archive). An archived task is shown read-only.
 * - Scheduled Automation view, create & prune (`GET /api/v1/dashboard/scheduled-automation?active_only=true`,
 *   `POST /api/v1/tools/masc_schedule_create`, `POST /api/v1/tools/masc_schedule_cancel`,
 *   `POST /api/v1/dashboard/schedule/prune`).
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
import '../knowledge/wiki-editor.css'
import './schedule.css'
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
  activeWorkspaceId, authSession, canAccessAdmin, canAccessMemberWorkspace, canManageWorkspaceContent, canWriteWorkspaceContent,
  isEpochCurrent, isSharedWorkspaceReadOnly, sessionEpoch,
} from '../../core/auth'
import { pruneSchedules } from '../../api/dashboard-schedule'
import { fetchVerificationRuns, type VerificationRunRecord } from '../../api/dashboard-verification-runs'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { currentRoute } from '../../routes/router'
import { routedTaskFilter } from '../../routes/work-tasks-view'
import { useLateRead } from '../../core/late-read'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, apiMutate } from '../../core/transport'
import { VerificationSubmission } from './verification-submission'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { decodeVerificationCoverage, type VerificationCoverage } from '../../lib/verification-coverage'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { VirtualList } from '../../components/primitives/virtual-list'
import { ShellIcon } from '../../shell/icons'
import { pushShellToast } from '../../shell/shell-state'
import { scheduleCancelFailure } from './schedule-cancel-failure'
import { ScheduleActionDialog, type ScheduleDialog } from './schedule-editor'
import {
  decodeScheduleDetail, decodeSchedulesResponse, isTerminalSchedule, runStatus, scheduleDate, scheduleDetailPath,
  scheduleKey, schedulePagePath, scheduleStatus,
  type ScheduleDetail, type ScheduleProjection, type ScheduleRow,
} from './schedule-observation'
import {
  ScheduleBadge, ScheduleClock, ScheduleOverview, SchedulePayload, ScheduleRunHistory, ScheduleScopeSummary,
} from './schedule-view'
import {
  asNonEmptyString,
  callMcpToolViaCore,
  checkTaskGoalLinkable,
  computeTaskFilterCounts,
  decodeVerificationRequestItem,
  filterTasksByChip,
  goalChoiceLabel,
  goalSelectChoices,
  isRecord,
  readWorkspacePrecondition,
  toExpectedWorkspaceBody,
  type TaskFilterChip,
  type TaskHistoryPageData,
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
  inspectedTask, loadTaskInspection, taskInspectionKey, TaskInspectionNotice, type TaskInspection,
} from './task-inspection'
import { orderTasksForChip, TaskRejectionBadge, TaskStateAge } from './task-state-age'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { ROUTE, entityPath } from '../../routes/paths'
import { isImeComposing } from '../../lib/keyboard'

interface TaskReadOwner {
  readonly epoch: number
  readonly taskId: string
}

const scheduleTopics = [
  'schedules', 'schedule_store_changed', 'scheduled_automation_changed', 'scheduled_automation',
]
const keeperQueueTopic = 'keeper_event_queue_changed'
// Retained attempts can belong to a Keeper other than the current target.
// Invalidate the registered reads even when the schedule view is absent.
const scheduleReadTopics = [...scheduleTopics, keeperQueueTopic]

function sourceAlert(label: string, observation: Observed<unknown>) {
  switch (observation.kind) {
    case 'loading':
    case 'value':
      return null
    case 'absent':
    case 'unreported':
    case 'failed': {
      const reason = observation.kind === 'failed' ? observation.error.message : observation.reason
      return html`
        <div className="wk-notice wk-notice--warn wk-inset" role="alert">
          ${label} 조회 불가${reason ? ` · ${reason}` : ''}
        </div>
      `
    }
  }
}

/** Each source's `late` is `useLateRead` of its observation. A retained
 *  result is an earlier read whatever the cache says, so it is said at once. */
function renderTaskSyncPill(sources: readonly { label: string; observation: Observed<unknown>; late: boolean; retained?: boolean }[]) {
  const loadingLabels: string[] = []
  const staleLabels: string[] = []
  for (const s of sources) {
    if (s.observation.kind === 'loading') {
      loadingLabels.push(s.label)
    } else if (s.observation.kind === 'value' && (s.late || Boolean(s.retained))) {
      staleLabels.push(s.label)
    }
  }
  const parts: string[] = []
  if (loadingLabels.length > 0) parts.push(`${loadingLabels.join(', ')} 불러오는 중…`)
  if (staleLabels.length > 0) parts.push(`${staleLabels.join(', ')} · 마지막 조회 결과`)
  if (parts.length === 0) return null
  const text = parts.join(' · ')
  const tone = staleLabels.length > 0 ? 'warn' : 'info'
  return html`
    <span className=${`wk-status-pill wk-status-pill--${tone}`} role="status" title=${text}>
      ${loadingLabels.length > 0 && html`<${InlineSpinner} />`}
      <span className="wk-status-pill-text">${text}</span>
    </span>
  `
}

interface TaskVerificationReport {
  readonly rows: readonly VerificationRequestItem[]
  readonly coverage: VerificationCoverage
  readonly malformedRows: number
}

type TaskVerificationRead = TaskReadOwner & (
  | { readonly kind: 'loading'; readonly report: TaskVerificationReport | null }
  | { readonly kind: 'ready'; readonly report: TaskVerificationReport }
  | { readonly kind: 'failed'; readonly report: TaskVerificationReport | null; readonly message: string }
)

function decodeTaskVerifications(raw: unknown, expectedTaskId: string): TaskVerificationReport {
  if (!isRecord(raw) || !Array.isArray(raw.requests)) {
    throw new Error('응답에 검증 이력이 없습니다')
  }
  const rows: VerificationRequestItem[] = []
  for (const row of raw.requests) {
    const item = decodeVerificationRequestItem(row)
    if (item?.taskId === expectedTaskId) rows.push(item)
  }
  return { rows, coverage: decodeVerificationCoverage(raw), malformedRows: raw.requests.length - rows.length }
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
  const schedulePayloadRef = useRef<HTMLDivElement>(null)
  const routeViewParam = currentRoute.value.query.view
  const [chip, setChip] = useState<TaskFilterChip>(() => routedTaskFilter(routeViewParam) ?? 'active')
  const [scheduleScope, setScheduleScope] = useState({
    epoch, activeOnly: true, keeper: '', cursors: [null] as readonly (string | null)[],
  })
  const scope = scheduleScope.epoch === epoch
    ? scheduleScope
    : { epoch, activeOnly: true, keeper: '', cursors: [null] }
  const { activeOnly: schedulesActiveOnly, keeper: scheduleKeeper, cursors: scheduleCursors } = scope
  const scheduleCursor = scheduleCursors.at(-1) ?? null
  const scheduleUrl = schedulePagePath(schedulesActiveOnly, scheduleKeeper, scheduleCursor)
  const scheduleCacheKey = 'work:schedules:' + scheduleUrl
  const planningObs = resourceCache.observe<PlanningTasks>(planningKey).value
  const executionObs = resourceCache.observe<ExecutionTasks>(executionKey).value
  const scheduleObs = resourceCache.observe<ScheduleProjection>(scheduleCacheKey).value
  const keeperTargets = new Set<string>()
  for (const activeOnly of [true, false]) {
    const rootKey = 'work:schedules:' + schedulePagePath(activeOnly, '')
    const root = resourceCache.observe<ScheduleProjection>(rootKey).value
    if (root.kind === 'value' && root.data.state === 'available') {
      for (const keeper of root.data.keeperTargets) keeperTargets.add(keeper)
    }
  }
  if (scheduleKeeper) keeperTargets.add(scheduleKeeper)
  const planningLate = useLateRead(planningObs)
  const executionLate = useLateRead(executionObs)
  const scheduleLate = useLateRead(scheduleObs)

  const planning = planningObs.kind === 'value' ? planningObs.data : null
  const execution = executionObs.kind === 'value' ? executionObs.data : null
  const schedules = scheduleObs.kind === 'value' ? scheduleObs.data : null
  const tasks = useMemo(() => {
    const byId = new Map<string, TaskItem>()
    for (const task of planning?.tasks ?? []) byId.set(task.id, task)
    for (const task of execution?.tasks ?? []) byId.set(task.id, task)
    return [...byId.values()]
  }, [planning, execution])
  const tasksCurrent = planningObs.kind === 'value' && !planningObs.stale
    && executionObs.kind === 'value' && !executionObs.stale && !executionObs.data.retained
  const schedulesCurrent = scheduleObs.kind === 'value' && !scheduleObs.stale
    && schedules?.state === 'available'

  useEffect(() => {
    const named = routedTaskFilter(routeViewParam)
    if (named !== null) setChip(named)
  }, [routeViewParam])
  const [query, setQuery] = useState('')
  const [selectedTaskId, setSelectedTaskId] = useState<string | null>(props.entityId ?? null)
  const [selectedScheduleId, setSelectedScheduleId] = useState<string | null>(null)

  useEffect(() => {
    setSelectedTaskId(props.entityId ?? null)
  }, [props.entityId, epoch])
  useEffect(() => {
    setSelectedScheduleId(null)
  }, [epoch])

  // Task Create form
  const [showCreateTask, setShowCreateTask] = useState(false)
  const [newTaskTitle, setNewTaskTitle] = useState('')
  const [newTaskDesc, setNewTaskDesc] = useState('')
  const [newTaskPriority, setNewTaskPriority] = useState(2)
  const [newTaskGoalId, setNewTaskGoalId] = useState('')

  const [scheduleDialog, setScheduleDialog] = useState<ScheduleDialog | null>(null)
  const [scheduleActionError, setScheduleActionError] = useState<string | null>(null)

  // Mutations & Detail controls
  const [linkGoalId, setLinkGoalId] = useState('')
  const [cancelReason, setCancelReason] = useState('')
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [feedback, setFeedback] = useState<{ kind: 'err' | 'warn'; message: string } | null>(null)
  const mountedRef = useRef(true)
  const scheduleActionOwnerRef = useRef<{ readonly epoch: number; readonly action: string } | null>(null)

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
  const canAdminTask = canManageWorkspaceContent(session)
  const canReadTaskVerifications = canReadMember && !sharedReadOnly

  const taskDescMedia = useWorkspaceMediaComposer({
    value: newTaskDesc,
    onChange: setNewTaskDesc,
    draftKey: showCreateTask ? 'tasks:new-task' : 'tasks:new-task:closed',
    disabled: busyAction !== null || !canWriteTasks,
  })

  useEffect(() => {
    if (scheduleActionOwnerRef.current?.epoch !== epoch) {
      scheduleActionOwnerRef.current = null
      setBusyAction(null)
      setScheduleDialog(null)
      setScheduleActionError(null)
    }
    setFeedback(null)
  }, [epoch])

  // Per-task verification history (surfaces verdicts even for unlinked/goalless tasks)
  const [taskVerificationRead, setTaskVerificationRead] = useState<TaskVerificationRead | null>(null)
  const [verifRefreshTick, setVerifRefreshTick] = useState(0)
  const [verdictReasonByReq, setVerdictReasonByReq] = useState<Readonly<Record<string, string>>>({})
  const [runsOpen, setRunsOpen] = useState(false)
  const [runsLoading, setRunsLoading] = useState(false)
  const [runsError, setRunsError] = useState<string | null>(null)
  const [runsOwner, setRunsOwner] = useState<TaskReadOwner | null>(null)
  const [taskRuns, setTaskRuns] = useState<readonly VerificationRunRecord[]>([])

  // Cursor-paginated Task History Timeline (`#36`) with AbortController race guard
  const [historyEvents, setHistoryEvents] = useState<TaskHistoryPageData['events']>([])
  const [historyNextCursor, setHistoryNextCursor] = useState<string | null>(null)
  const [historyLoading, setHistoryLoading] = useState(false)
  const [historyError, setHistoryError] = useState<string | null>(null)
  const [historySourceChanged, setHistorySourceChanged] = useState(false)
  const [historyOwner, setHistoryOwner] = useState<TaskReadOwner | null>(null)
  const historyAbortRef = useRef<AbortController | null>(null)
  const runsAbortRef = useRef<AbortController | null>(null)
  const selectedTaskKeyRef = useRef<string | null>(null)

  const loadSchedules = useCallback((reason: FetchReason) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
    return resourceCache.fetch(
      scheduleCacheKey,
      (signal) => apiGet(scheduleUrl, { signal, decode: decodeSchedulesResponse }),
      { ttlMs: 10_000, topics: scheduleReadTopics, reason },
    )
  }, [scheduleCacheKey, scheduleUrl])
  const loadSchedulesRef = useRef(loadSchedules)
  loadSchedulesRef.current = loadSchedules
  useWorkTaskSources(!props.readsOwnedByWorkspace)
  useLayoutEffect(() => {
    // The tab can arrive after a transient failure in the earlier workspace read.
    if (props.readsOwnedByWorkspace) void loadTaskSources('mount', 'retryable-failures')
  }, [props.readsOwnedByWorkspace, epoch])
  useEffect(() => {
    if (!canReadMember) return
    void loadSchedules('mount')
  }, [loadSchedules, epoch, canReadMember])
  useEffect(() => {
    if (!canReadMember) return
    if (chip === 'schedules') void loadSchedulesRef.current('route')
  }, [chip, canReadMember])
  useEffect(() => {
    if (chip === 'schedules' ? schedulesCurrent : tasksCurrent) markViewSynced()
  }, [chip, planningObs, executionObs, scheduleObs, tasksCurrent, schedulesCurrent])
  useEffect(() => {
    if (schedules?.state !== 'available') return
    setSelectedScheduleId((prev) => {
      if (prev && (!schedulesCurrent || schedules.rows.some((row) => scheduleKey(row) === prev))) return prev
      const first = schedules.rows[0]
      return first ? scheduleKey(first) : null
    })
  }, [schedules, schedulesCurrent, epoch])

  const selectedSchedule = schedules?.state === 'available'
    ? schedules.rows.find((row) => scheduleKey(row) === selectedScheduleId) ?? schedules.rows[0] ?? null
    : null
  const detailId = chip === 'schedules' ? selectedSchedule?.scheduleId ?? null : null
  const detailInstance = chip === 'schedules' ? selectedSchedule?.scheduleInstanceId ?? null : null
  const detailCacheKey = 'work:schedule-history:' + JSON.stringify([detailId, detailInstance])
  const scheduleDetailObs = resourceCache.observe<ScheduleDetail>(detailCacheKey).value
  const scheduleDetail = scheduleDetailObs.kind === 'value' ? scheduleDetailObs.data : null
  const scheduleDetailCurrent = scheduleDetailObs.kind === 'value' && !scheduleDetailObs.stale
  const schedulesVisible = useRef(false)
  schedulesVisible.current = chip === 'schedules'
  const loadScheduleDetail = useCallback((reason: FetchReason) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    if (detailId === null || detailInstance === null) return
    return resourceCache.fetch(
      detailCacheKey,
      signal => apiGet(scheduleDetailPath(detailId), {
        signal, decode: raw => decodeScheduleDetail(raw, detailId, detailInstance),
      }),
      { ttlMs: 10_000, topics: scheduleReadTopics, reason },
    )
  }, [detailCacheKey, detailId, detailInstance])
  const scheduleDetailLoader = useRef(loadScheduleDetail)
  scheduleDetailLoader.current = loadScheduleDetail
  useEffect(() => {
    if (!canReadMember) return
    void loadScheduleDetail('mount')
  }, [loadScheduleDetail, epoch, canReadMember])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingScheduleReload = false
    let pendingVerifReload = false
    const scheduleReload = (scheduleChanged: boolean, verificationsChanged: boolean) => {
      pendingScheduleReload ||= scheduleChanged
      pendingVerifReload ||= verificationsChanged
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
        if (pendingScheduleReload) {
          void loadSchedulesRef.current('sse')
          void scheduleDetailLoader.current('sse')
        }
        if (pendingVerifReload) setVerifRefreshTick((t) => t + 1)
        pendingScheduleReload = false
        pendingVerifReload = false
      }, WORK_READ_COALESCE_MS)
    }
    const unsub = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const topics = extractObserverTopics(frame)
      const scheduleChanged = topics.some((t) => scheduleTopics.includes(t))
        || (schedulesVisible.current && topics.includes(keeperQueueTopic))
      const verificationsChanged = topics.includes('verification') || topics.includes('verification_requests')
      if (scheduleChanged || verificationsChanged) scheduleReload(scheduleChanged, verificationsChanged)
    })
    const invalidateSources = () => {
      if (!isEpochCurrent(epoch)) return
      resourceCache.invalidateTopic('schedules')
    }
    const unsubResync = subscribeObserverResync((reason) => {
      invalidateSources()
      if (reason === 'observer_resync_required') scheduleReload(true, true)
    })
    const unsubReconnect = subscribeObserverReconnect(() => scheduleReload(true, true))
    return () => {
      unsub()
      unsubResync()
      unsubReconnect()
      if (timer) clearTimeout(timer)
    }
  }, [epoch])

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
  // the chip leaves it out of the list.
  useEffect(() => {
    setSelectedTaskId((prev) => {
      // The task a link names stays selected when the list does not hold it:
      // the detail says so, and no other task is selected in its place.
      if (prev && (!tasksCurrent || prev === props.entityId || tasks.some((t) => t.id === prev))) return prev
      return filteredTasks[0]?.id ?? null
    })
  }, [tasks, filteredTasks, tasksCurrent, props.entityId, epoch])
  const listedTask = useMemo(
    () => tasks.find((t) => t.id === selectedTaskId) ?? (selectedTaskId === null ? filteredTasks[0] ?? null : null),
    [tasks, filteredTasks, selectedTaskId],
  )
  // The task a link names, once both sources of the list were read without it.
  // The list leaves out finished rows past its window and the archive pass
  // moves finished tasks out of the backlog, so the inspection read asks the
  // workspace where it holds this one.
  const unlistedTaskId = chip !== 'schedules' && planning !== null && execution !== null
    && listedTask === null && selectedTaskId !== null && selectedTaskId === (props.entityId ?? null)
    ? selectedTaskId
    : null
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
  const loadHistoryPage = useCallback(async (
    taskId: string,
    cursor: string | null,
    append: boolean,
  ) => {
    historyAbortRef.current?.abort()
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setHistoryLoading(false)
      return
    }
    const controller = new AbortController()
    historyAbortRef.current = controller
    const signal = controller.signal

    setHistoryOwner({ epoch, taskId })
    if (!append) {
      setHistoryEvents([])
      setHistoryNextCursor(null)
    }
    setHistoryLoading(true)
    setHistoryError(null)
    setHistorySourceChanged(false)
    const params = new URLSearchParams({
      task_id: taskId,
      limit: '20',
    })
    if (cursor) params.set('cursor', cursor)
    const res = await apiGet<TaskHistoryPageData>(`/api/v1/dashboard/tasks/history/page?${params.toString()}`, { signal })
    if (signal.aborted || !isEpochCurrent(epoch)) return
    setHistoryLoading(false)
    if (!res.ok) {
      if (res.error.kind === 'conflict_cas' || res.error.status === 409 || res.error.code === 'task_history_source_changed') {
        setHistorySourceChanged(true)
        setHistoryNextCursor(null)
        setHistoryError('이력 원장이 변경되어 현재 커서가 만료되었습니다 (409 task_history_source_changed). 처음부터 다시 불러오세요.')
        return
      }
      setHistoryError(res.error.message)
      return
    }
    const pageEvents = Array.isArray(res.value.events) ? res.value.events : []
    setHistoryEvents((prev) => (append ? [...prev, ...pageEvents] : pageEvents))
    setHistoryNextCursor(res.value.next_cursor ?? null)
  }, [epoch])

  const canPruneSchedules = canAccessAdmin(session)
  const canWriteSchedules = canWriteTasks
  const isSchedulesView = chip === 'schedules'
  useEffect(() => { setScheduleDialog(null); setScheduleActionError(null) }, [epoch, isSchedulesView])
  const selectedTaskKey = selectedTask?.id ?? null
  const historyCurrent = historyOwner?.epoch === epoch && historyOwner.taskId === selectedTaskKey
  const visibleVerificationRead = taskVerificationRead?.taskId === selectedTaskKey
    && taskVerificationRead.epoch === epoch ? taskVerificationRead : null
  const visibleVerificationReport = visibleVerificationRead?.report ?? null
  const taskVerifications = visibleVerificationReport?.rows ?? []
  const verificationCoverageNotices: string[] = []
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

  selectedTaskKeyRef.current = isSchedulesView ? null : selectedTaskKey

  useEffect(() => {
    runsAbortRef.current?.abort()
    runsAbortRef.current = null
    setCancelReason('')
    setLinkGoalId('')
    setVerdictReasonByReq({})
    setRunsOpen(false)
    setRunsLoading(false)
    setRunsError(null)
    setRunsOwner(null)
    setTaskRuns([])
    return () => {
      runsAbortRef.current?.abort()
    }
  }, [selectedTaskKey, selectedSchedule?.scheduleId, chip, epoch])

  useEffect(() => {
    if (isSchedulesView || !selectedTaskKey || !canReadMember) return undefined
    void loadHistoryPage(selectedTaskKey, null, false)
    return () => historyAbortRef.current?.abort()
  }, [isSchedulesView, selectedTaskKey, canReadMember, loadHistoryPage])

  useEffect(() => {
    if (isSchedulesView || !selectedTaskKey || !canReadTaskVerifications) return undefined
    const controller = new AbortController()
    const scope = { taskId: selectedTaskKey, epoch }
    const lastReport = (read: TaskVerificationRead | null) =>
      read?.taskId === scope.taskId && read.epoch === scope.epoch ? read.report : null
    setTaskVerificationRead((read) => ({ ...scope, kind: 'loading', report: lastReport(read) }))
    void apiGet<TaskVerificationReport>(
      `/api/v1/verification/requests?view=all&task_id=${encodeURIComponent(selectedTaskKey)}&limit=10`,
      { signal: controller.signal, decode: (raw) => decodeTaskVerifications(raw, selectedTaskKey) },
    ).then((res) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      if (res.ok) {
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
  }, [isSchedulesView, selectedTaskKey, verifRefreshTick, canReadTaskVerifications, epoch])

  const handleLoadVerificationRuns = async (taskId: string) => {
    runsAbortRef.current?.abort()
    const controller = new AbortController()
    runsAbortRef.current = controller
    setRunsOpen(true)
    setRunsLoading(true)
    setRunsError(null)
    try {
      const res = await fetchVerificationRuns({ signal: controller.signal })
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(epoch) || selectedTaskKeyRef.current !== taskId) return
      setTaskRuns(res.runs.filter((run) => run.taskId === taskId))
      setRunsOwner({ taskId, epoch })
    } catch (err) {
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(epoch) || selectedTaskKeyRef.current !== taskId) return
      setRunsError(err instanceof Error ? err.message : '검증기 실행 기록 조회 실패')
      setRunsOwner({ taskId, epoch })
    } finally {
      if (!controller.signal.aborted && mountedRef.current && runsAbortRef.current === controller) {
        setRunsLoading(false)
      }
    }
  }

  const handleInspectVerificationEvidence = async (req: VerificationRequestItem) => {
    if (!canManageWorkspaceContent(authSession.peek()) || busyAction !== null) return
    setBusyAction(`evidence:${req.requestId}`)
    setFeedback(null)
    const res = await apiGet<unknown>(
      `/api/v1/verification/evidence?task_id=${encodeURIComponent(req.taskId)}&verification_id=${encodeURIComponent(req.requestId)}`,
    )
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (selectedTaskKeyRef.current !== req.taskId) return
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `검증 증거 조회 실패: ${res.error.message}` })
      return
    }
    props.onInspect({
      title: '검증 제출 증거',
      subtitle: `${req.taskId} · ${req.requestId}`,
      kind: 'verification_evidence',
      data: isRecord(res.value) && 'result' in res.value ? res.value.result : res.value,
    })
  }

  const handleTaskVerificationVerdict = async (
    req: VerificationRequestItem,
    verdict: 'approve' | 'reject',
  ) => {
    if (!canManageWorkspaceContent(authSession.peek()) || busyAction !== null) return
    const reason = (verdictReasonByReq[req.requestId] ?? '').trim()
    if (verdict === 'reject' && !reason) {
      setFeedback({ kind: 'err', message: '반려(reject) 시 사유를 반드시 입력해야 합니다.' })
      return
    }
    setBusyAction(`verif:${req.requestId}`)
    setFeedback(null)
    const body: Record<string, unknown> = {
      task_id: req.taskId,
      verification_id: req.requestId,
      verdict,
    }
    if (verdict === 'reject') body.reason = reason
    const res = await apiMutate<unknown>('POST', '/api/v1/verification/verdict', body)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `검증 판정 실패: ${res.error.message}` })
      return
    }
    setVerdictReasonByReq(({ [req.requestId]: _done, ...rest }) => rest)
    pushShellToast(`검증 ${req.requestId} (${req.taskId}) ${verdict === 'approve' ? '승인' : '반려'} 완료`, 'success')
    resourceCache.invalidateTopic('verification')
    setVerifRefreshTick((n) => n + 1)
    void loadTaskSources('manual')
  }

  const handleCreateTask = async (e: SyntheticEvent) => {
    e.preventDefault()
    if (!canWriteWorkspaceContent(authSession.peek())) return
    if (taskDescMedia.uploading) {
      setFeedback({ kind: 'err', message: '이미지 업로드가 끝난 뒤 Task를 생성할 수 있습니다.' })
      return
    }
    const trimmed = newTaskTitle.trim()
    if (!trimmed) {
      setFeedback({ kind: 'err', message: 'Task 제목을 입력하세요.' })
      return
    }
    setBusyAction('create-task')
    setFeedback(null)
    const args: Record<string, unknown> = {
      title: trimmed,
      description: newTaskDesc.trim(),
      priority: newTaskPriority,
    }
    if (newTaskGoalId.trim()) args.goal_id = newTaskGoalId.trim()
    const res = await callMcpToolViaCore('masc_add_task', args)
    if (!isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `Task 생성 실패: ${res.error.message}` })
      return
    }
    taskDescMedia.reset()
    setNewTaskTitle('')
    setNewTaskDesc('')
    setNewTaskGoalId('')
    setShowCreateTask(false)
    setFeedback(null)
    pushShellToast(`Task "${trimmed}" 생성 완료`, 'success')
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const handleTaskTransition = async (task: TaskItem, action: 'claim' | 'start' | 'release') => {
    if (!canWriteWorkspaceContent(authSession.peek())) return
    setBusyAction(action)
    setFeedback(null)
    const res = await callMcpToolViaCore('masc_transition', { task_id: task.id, action })
    if (!isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `전환 실패 (${action}): ${res.error.message}` })
      return
    }
    setFeedback(null)
    pushShellToast(`${task.id} → ${action} 적용됨`, 'success')
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const handleLinkGoal = async (task: TaskItem) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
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
    setBusyAction('link-goal')
    setFeedback(null)
    const wsRes = await readWorkspacePrecondition()
    if (!isEpochCurrent(epoch)) return
    if (!wsRes.ok) {
      setBusyAction(null)
      setFeedback({ kind: 'err', message: wsRes.error.message })
      return
    }
    const res = await apiMutate<unknown>(
      'POST',
      `/api/v1/tasks/${encodeURIComponent(task.id)}/link-goal`,
      { goal_id: targetGoalId, expected_workspace: toExpectedWorkspaceBody(wsRes.value) },
    )
    if (!isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `Goal 연결 실패: ${res.error.message}` })
      return
    }
    setLinkGoalId('')
    setFeedback(null)
    pushShellToast(`${task.id} → Goal ${targetGoalId} 연결 완료`, 'success')
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const handleCancelTask = async (task: TaskItem) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    setBusyAction('cancel')
    setFeedback(null)
    const wsRes = await readWorkspacePrecondition()
    if (!isEpochCurrent(epoch)) return
    if (!wsRes.ok) {
      setBusyAction(null)
      setFeedback({ kind: 'err', message: wsRes.error.message })
      return
    }
    const body: Record<string, unknown> = {
      task_id: task.id,
      expected_workspace: toExpectedWorkspaceBody(wsRes.value),
    }
    if (cancelReason.trim()) body.reason = cancelReason.trim()
    const res = await apiMutate<unknown>('POST', '/api/v1/dashboard/tasks/cancel', body)
    if (!isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `Task 취소 실패: ${res.error.message}` })
      return
    }
    setCancelReason('')
    setFeedback(null)
    pushShellToast(`Task ${task.id} 취소 완료`, 'success')
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const handleDeleteTask = async (task: TaskItem) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    setBusyAction('delete')
    setFeedback(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/dashboard/tasks/delete', { task_id: task.id })
    if (!isEpochCurrent(epoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `Task 삭제 실패: ${res.error.message}` })
      return
    }
    setFeedback(null)
    pushShellToast(`Task ${task.id} 삭제 완료`, 'success')
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('manual')
  }

  const openScheduleDialog = (dialog: ScheduleDialog) => {
    const current = authSession.peek()
    const removesHistory = dialog.kind === 'delete' || dialog.kind === 'prune'
    if (removesHistory ? !canAccessAdmin(current) : !canWriteWorkspaceContent(current)) return
    setScheduleActionError(null)
    setScheduleDialog(dialog)
  }

  const handleScheduleAction = async (args: Record<string, unknown>) => {
    if (scheduleDialog === null || busyAction !== null || !isEpochCurrent(epoch)) return
    const cur = authSession.peek()
    const { kind } = scheduleDialog
    const row = 'row' in scheduleDialog ? scheduleDialog.row : null
    const instance = row?.scheduleInstanceId
    const removesHistory = kind === 'delete' || kind === 'prune'
    if (removesHistory ? !canAccessAdmin(cur) : !canWriteWorkspaceContent(cur)) return
    if (row && !instance) return
    const startEpoch = epoch
    if (scheduleActionOwnerRef.current?.epoch === startEpoch) return
    const action = 'schedule-' + kind
    const owner = { epoch: startEpoch, action }
    scheduleActionOwnerRef.current = owner
    setBusyAction(action)
    setScheduleActionError(null)
    const ownsAction = () =>
      mountedRef.current && scheduleActionOwnerRef.current === owner && isEpochCurrent(startEpoch)
    try {
      let message: string
      if (removesHistory) {
        const { pruned_count: count } = await pruneSchedules(row && instance
          ? { scheduleId: row.scheduleId, instanceId: instance } : undefined)
        if (kind === 'delete' && count !== 1) throw new Error('삭제된 예약이 없습니다. 현재 이력을 다시 확인하세요.')
        message = count > 0 ? `완료된 예약 ${count}건을 정리했습니다.` : '정리할 완료된 예약이 없습니다.'
      } else {
        const tool = kind === 'create' ? 'masc_schedule_create'
          : kind === 'cancel' ? 'masc_schedule_cancel'
          : row?.definition?.kind === 'lane' ? 'masc_schedule_lane_act_update' : 'masc_schedule_update'
        const body = row ? {
          ...args, schedule_id: row.scheduleId, expected_schedule_instance_id: instance,
        } : args
        const result = await apiMutate<unknown>('POST', '/api/v1/tools/' + tool, body)
        if (!result.ok) {
          const message = kind === 'cancel' && row
            ? scheduleCancelFailure(result.error, row.scheduleId)
            : result.error.message
          throw new Error(message)
        }
        if (!isRecord(result.value) || result.value.ok !== true) {
          throw new Error('원장이 반환한 저장 결과를 확인할 수 없습니다.')
        }
        if (ownsAction() && kind !== 'cancel' && isRecord(result.value.data)) {
          const updated = asNonEmptyString(result.value.data.schedule_instance_id)
          if (updated !== null) setSelectedScheduleId(updated)
        }
        message = kind === 'create' ? '새 예약을 등록했습니다.'
          : kind === 'edit' ? '예약을 수정했습니다.' : '예약을 취소했습니다. 전체 이력에서 확인할 수 있습니다.'
      }
      if (!ownsAction()) return
      setScheduleDialog(null)
      pushShellToast(message, 'success')
    } catch (err) {
      if (!ownsAction()) return
      setScheduleActionError(err instanceof Error ? err.message : String(err))
    } finally {
      try {
        if (ownsAction()) {
          resourceCache.invalidateTopic('schedules')
          await loadSchedulesRef.current('manual')
        }
      } finally {
        if (scheduleActionOwnerRef.current === owner) {
          scheduleActionOwnerRef.current = null
          if (mountedRef.current) setBusyAction((prev) => (prev === action ? null : prev))
        }
      }
    }
  }

  const taskCountLabel = (count: number) => tasksCurrent ? String(count) : '—'
  const scheduleCountLabel = schedulesCurrent && schedules?.state === 'available'
    ? String(schedules.totalCount)
    : '—'

  const chipItems: readonly { id: TaskFilterChip; label: string; count: string }[] = [
    { id: 'all', label: '전체', count: taskCountLabel(counts.all) },
    { id: 'active', label: 'Active', count: taskCountLabel(counts.active) },
    { id: 'rejected', label: '반려됨', count: taskCountLabel(counts.rejected) },
    { id: 'awaiting_verify', label: 'AwaitingVerify', count: taskCountLabel(counts.awaiting_verify) },
    { id: 'todo', label: 'Todo', count: taskCountLabel(counts.todo) },
    { id: 'unlinked', label: 'Unlinked', count: taskCountLabel(counts.unlinked) },
    { id: 'done', label: 'Done', count: taskCountLabel(counts.done) },
    { id: 'cancelled', label: 'Cancelled', count: taskCountLabel(counts.cancelled) },
    { id: 'schedules', label: 'Schedules', count: scheduleCountLabel },
  ]

  const tasksSyncPill = isSchedulesView
    ? renderTaskSyncPill([{ label: '예약 목록', observation: scheduleObs, late: scheduleLate }])
    : renderTaskSyncPill([
        { label: '계획 목록', observation: planningObs, late: planningLate },
        { label: '실행 Task', observation: executionObs, late: executionLate, retained: execution?.retained },
      ])

  const masterPane = html`
    <div className="wk-pane-col">
      <div className="wk-pane-head">
        <h2 className="wk-pane-title">
          ${isSchedulesView && html`<${ShellIcon} name="layers" size=${17} />`}
          ${chip === 'schedules' ? '예약' : 'Tasks'}
        </h2>
        <div className="wk-pane-status-slot" data-testid="tasks-sync-slot">
          ${tasksSyncPill}
        </div>
        <div className="wk-actions">
          ${chip === 'schedules' && canPruneSchedules && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="prune-schedules-btn"
              disabled=${busyAction !== null}
              onClick=${() => openScheduleDialog({ kind: 'prune' })}
            >
              완료된 예약 정리
            </button>
          `}
          ${isSchedulesView
            ? canWriteSchedules && html`<button type="button" className="btn-primary" disabled=${busyAction !== null} onClick=${() => openScheduleDialog({ kind: 'create' })}>+ 새 예약</button>`
            : canWriteTasks && html`<button type="button" className="btn-primary" onClick=${() => setShowCreateTask((v) => !v)}>${showCreateTask ? '닫기' : '+ 새 Task'}</button>`}
          <${RefreshButton} onRefresh=${() => isSchedulesView
            ? Promise.all([loadSchedules('manual'), loadScheduleDetail('manual')])
            : loadTaskSources('manual')} />
        </div>
      </div>

      <div className="wk-filter-bar">
        <div className="wk-filter-row">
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
          ${chip === 'schedules'
            ? html`
                <div className="wk-chips wk-schedule-switch" role="group" aria-label="예약 범위 필터">
                  <button
                    type="button"
                    className="wk-chip"
                    aria-pressed=${schedulesActiveOnly}
                    onClick=${() => setScheduleScope({ ...scope, activeOnly: true, cursors: [null] })}
                  >
                    활성만
                  </button>
                  <button
                    type="button"
                    className="wk-chip"
                    aria-pressed=${!schedulesActiveOnly}
                    onClick=${() => setScheduleScope({ ...scope, activeOnly: false, cursors: [null] })}
                  >
                    전체 이력
                  </button>
                </div>
                <select
                  className="wk-select wk-schedule-keeper"
                  aria-label="예약 대상 Keeper"
                  value=${scheduleKeeper}
                  onChange=${(e: SyntheticEvent) => setScheduleScope({
                    ...scope, keeper: (e.currentTarget as HTMLSelectElement).value, cursors: [null],
                  })}
                >
                  <option value="">모든 대상</option>
                  ${[...keeperTargets].sort().map(name => html`<option key=${name} value=${name}>${name}</option>`)}
                </select>
              `
            : html`
                <input
                  type="search"
                  className="wk-input wk-filter-search"
                  placeholder="Task 제목, ID, 담당 Keeper, Goal ID 검색…"
                  value=${query}
                  onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
                  aria-label="Task 검색"
                />
              `}
        </div>
      </div>

      ${canWriteTasks && showCreateTask && chip !== 'schedules' && html`
        <form className="wk-form wk-inset" onSubmit=${handleCreateTask}>
          <div className="wk-section-title">새 Task 추가</div>
          <div className="wk-field">
            <label htmlFor="new-task-title">제목</label>
            <input id="new-task-title" className="wk-input" required value=${newTaskTitle} onInput=${(e: SyntheticEvent) => setNewTaskTitle((e.target as HTMLInputElement).value)} />
          </div>
          <div className="wk-field">
            <label htmlFor="new-task-desc">설명</label>
            <div
              className="kn-editor-dropzone"
              data-testid="task-desc-dropzone"
              data-drag-active=${taskDescMedia.dragActive ? 'true' : 'false'}
              onDragEnter=${taskDescMedia.handleDragEnter}
              onDragOver=${taskDescMedia.handleDragOver}
              onDragLeave=${taskDescMedia.handleDragLeave}
              onDrop=${taskDescMedia.handleDrop}
            >
              <textarea
                id="new-task-desc"
                ref=${taskDescMedia.textareaRef}
                className="wk-textarea"
                value=${newTaskDesc}
                onInput=${(e: SyntheticEvent) => {
                  taskDescMedia.syncSelection()
                  setNewTaskDesc((e.target as HTMLTextAreaElement).value)
                }}
                onPaste=${taskDescMedia.handlePaste}
                onSelect=${taskDescMedia.syncSelection}
                onKeyUp=${taskDescMedia.syncSelection}
                onClick=${taskDescMedia.syncSelection}
                onKeyDown=${(e: ReactKeyboardEvent) => {
                  if (isImeComposing(e)) return
                  if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && busyAction === null && !taskDescMedia.uploading) {
                    e.preventDefault()
                    void handleCreateTask(e)
                  }
                }}
              />
              ${taskDescMedia.dragActive && html`
                <div className="kn-editor-drop-overlay">이미지를 놓아 업로드 (PNG, JPEG, GIF, WebP)</div>
              `}
            </div>
            ${taskDescMedia.uploadProgress && html`
              <div className="kn-notice kn-notice--info kn-section-head" role="status" aria-live="polite" data-testid="task-desc-upload-status">
                <span>이미지 업로드 중… (${taskDescMedia.uploadProgress.current}/${taskDescMedia.uploadProgress.total})</span>
                <button type="button" className="btn-ghost kn-btn-compact" onClick=${taskDescMedia.cancelUpload}>업로드 취소</button>
              </div>
            `}
            ${taskDescMedia.uploadError && html`
              <div className="kn-notice kn-notice--err" role="alert" data-testid="task-desc-upload-error">${taskDescMedia.uploadError}</div>
            `}
          </div>
          <div className="wk-form-grid">
            <div className="wk-field">
              <label htmlFor="new-task-pri">우선순위</label>
              <input id="new-task-pri" type="number" min="1" max="5" className="wk-input tnum" value=${newTaskPriority} onInput=${(e: SyntheticEvent) => setNewTaskPriority(Number((e.target as HTMLInputElement).value))} />
            </div>
            <div className="wk-field">
              <label htmlFor="new-task-goal">연결 Goal (선택 — 미지정 시 독립 Task)</label>
              <select id="new-task-goal" className="wk-select" value=${newTaskGoalId} onChange=${(e: SyntheticEvent) => setNewTaskGoalId((e.target as HTMLSelectElement).value)}>
                <option value="">(없음 — 독립 Task)</option>
                ${goalSelectChoices(planning?.goals ?? [], newTaskGoalId).map((g) => html`<option key=${g.id} value=${g.id}>${goalChoiceLabel(g)}</option>`)}
              </select>
            </div>
          </div>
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
            <button type="submit" className="btn-primary" disabled=${busyAction !== null || taskDescMedia.uploading}>생성</button>
            <button type="button" className="btn-ghost" onClick=${() => { taskDescMedia.reset(); setShowCreateTask(false) }}>취소</button>
          </div>
        </form>
      `}

      ${isSchedulesView
        ? html`
            ${feedback && !selectedSchedule && html`<div className=${`wk-notice wk-notice--${feedback.kind} wk-inset`} role="alert">${feedback.message}</div>`}
            ${sourceAlert('예약 목록', scheduleObs)}
            ${schedules?.state === 'unavailable' && html`
              <div className="wk-notice wk-notice--warn wk-inset" role="alert">예약 저장소 조회 불가 · ${schedules.reason}</div>
            `}
            ${schedules?.state === 'available' && html`
              <${ScheduleScopeSummary} page=${schedules} />
              ${schedules.truncated && html`
                <div className="wk-notice wk-notice--warn wk-inset" role="note">
                  예약 목록이 표시 제한으로 일부만 표시됩니다 (${schedules.rows.length} / ${schedules.totalCount}건).
                </div>
              `}
              <${VirtualList}
                key=${scheduleUrl}
                items=${schedules.rows}
                estimateSize=${104}
                height="100%"
                ariaLabel="예약 자동화 목록"
                keyboardNavigation=${true}
                getItemKey=${scheduleKey}
                empty=${schedulesCurrent
                  ? html`<div className="wk-detail-pad"><span className="dtable-absent">${schedulesActiveOnly ? '활성 예약이 없습니다 (0).' : '기록된 예약 이력이 없습니다 (0).'}</span></div>`
                  : null}
                renderItem=${(s: ScheduleRow, index: number) => {
                  const at = s.nextDueAt ?? s.dueAt
                  const day = scheduleDate(at)
                  const previous = schedules.rows[index - 1]
                  const previousDay = scheduleDate(previous?.nextDueAt ?? previous?.dueAt ?? null)
                  return html`
                  ${day && day !== previousDay && html`<div className="wk-schedule-day tnum">${day}</div>`}
                  <div className="wk-schedule-list-item">
                    <button
                      type="button"
                      className="wk-schedule-row"
                      aria-current=${selectedSchedule !== null && scheduleKey(selectedSchedule) === scheduleKey(s)}
                      onClick=${() => setSelectedScheduleId(scheduleKey(s))}
                    >
                      <${ScheduleClock} at=${at} />
                      <span className="wk-schedule-row-body">
                        <span className="wk-schedule-row-title" title=${s.summary ?? s.scheduleId}>${s.summary ?? s.scheduleId}</span>
                        <span className="wk-schedule-row-meta">
                          ${s.keeperName ? html`<${KeeperBadge} id=${s.keeperName} size="sm" />` : s.target}
                          <${ScheduleBadge} label=${runStatus(s.lastWake, s.queueStatus)} />
                        </span>
                        ${s.recurrence && html`<span className="wk-schedule-recurrence" title=${s.recurrence}>${s.recurrence}</span>`}
                      </span>
                      <${ScheduleBadge} label=${scheduleStatus(s.status)} />
                    </button>
                  </div>
                `}}
              />
            `}
            ${(scheduleCursors.length > 1 || (schedules?.state === 'available' && schedules.nextCursor)) && html`
              <nav className="wk-inset wk-schedule-pager" aria-label="예약 원장 페이지">
                <button type="button" className="btn-ghost" disabled=${scheduleCursors.length < 2}
                  onClick=${() => setScheduleScope({ ...scope, cursors: scheduleCursors.slice(0, -1) })}>이전 페이지</button>
                <span>${scheduleCursors.length}쪽</span>
                <button type="button" className="btn-ghost"
                  disabled=${!schedulesCurrent || schedules?.state !== 'available' || !schedules.nextCursor}
                  onClick=${() => {
                    if (schedules?.state === 'available' && schedules.nextCursor !== null) {
                      setScheduleScope({ ...scope, cursors: [...scheduleCursors, schedules.nextCursor] })
                    }
                  }}>다음 페이지</button>
              </nav>
            `}
          `
        : html`
            ${sourceAlert('계획 목록', planningObs)}
            ${sourceAlert('실행 Task', executionObs)}
            ${execution !== null && execution.omitted > 0 && html`
              <div className="wk-notice wk-inset" role="note">
                종료된 실행 Task ${execution.omitted}건이 현재 목록의 표시 범위 밖에 있습니다.
              </div>
            `}
              <${VirtualList}
                items=${filteredTasks}
                estimateSize=${76}
                height="100%"
                ariaLabel="Task 목록"
                keyboardNavigation=${true}
                getItemKey=${(t: TaskItem) => t.id}
                empty=${tasksCurrent
                  ? html`
                      <div className="wk-detail-pad">
                        <span className="dtable-absent">${(execution?.omitted ?? 0) > 0
                          ? '표시 범위에 해당하는 Task가 없습니다.'
                          : '조건에 맞는 Task가 없습니다.'}</span>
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
                              「${idQuery}」를 Task ID 로 보관함까지 찾기
                            </button>
                          </div>
                        `}
                      </div>
                    `
                  : null}
                renderItem=${(t: TaskItem) => html`
                  <button
                    type="button"
                    className="wk-row-btn"
                    title=${t.id}
                    data-selected=${selectedTask?.id === t.id ? 'true' : 'false'}
                    onClick=${() => setSelectedTaskId(t.id)}
                  >
                    <div className="wk-row-top">
                      <span className="wk-row-title">${t.title}</span>
                      <span className=${`wk-badge wk-badge--${taskStatusTone(t.status)}`}>${t.status}</span>
                      <${TaskRejectionBadge} task=${t} />
                      <${TaskStateAge} task=${t} />
                    </div>
                    <div className="wk-row-meta">
                      <span className="mono">P${t.priority}</span>
                      ${t.assignee ? html`<${KeeperBadge} id=${t.assignee} size="sm" />` : html`<span>미배정</span>`}
                      ${t.goalId
                        ? html`<span className="wk-badge wk-badge--info" title=${t.goalId}>Goal 연결됨</span>`
                        : html`<span className="wk-badge wk-badge--idle">Unlinked</span>`}
                    </div>
                  </button>
                `}
              />
            `}
    </div>
  `

  const scheduleViewRow = scheduleDetailCurrent ? scheduleDetail?.request ?? selectedSchedule : selectedSchedule
  const scheduleActions = scheduleViewRow && (canWriteSchedules || canPruneSchedules) && html`
    <div className="wk-actions wk-schedule-actions">
      ${canWriteSchedules && (scheduleViewRow.status === 'scheduled' || scheduleViewRow.status === 'due') && html`
        ${scheduleViewRow.definition !== null && html`
          <button type="button" className="btn-ghost"
            disabled=${busyAction !== null || !schedulesCurrent || scheduleViewRow.scheduleInstanceId === null}
            onClick=${() => openScheduleDialog({ kind: 'edit', row: scheduleViewRow })}>수정</button>
        `}
        <button type="button" className="btn-ghost wk-schedule-destructive"
          disabled=${busyAction !== null || !schedulesCurrent || scheduleViewRow.scheduleInstanceId === null}
          onClick=${() => openScheduleDialog({ kind: 'cancel', row: scheduleViewRow })}>예약 취소</button>
      `}
      ${canPruneSchedules && isTerminalSchedule(scheduleViewRow.status) && html`
        <button type="button" className="btn-ghost wk-schedule-destructive"
          disabled=${busyAction !== null || !schedulesCurrent || scheduleViewRow.scheduleInstanceId === null}
          onClick=${() => openScheduleDialog({ kind: 'delete', row: scheduleViewRow })}>실행 기록 삭제</button>
      `}
    </div>
  `
  const detailPane = chip === 'schedules'
    ? scheduleViewRow
      ? html`
          <div className="wk-detail-pad wk-schedule-detail">
            ${feedback && html`<div className=${`wk-notice wk-notice--${feedback.kind}`} role="alert">${feedback.message}</div>`}
            <${ScheduleOverview} row=${scheduleViewRow} detail=${scheduleDetailCurrent ? scheduleDetail : null} actions=${scheduleActions} />
            ${(scheduleViewRow.message !== null || scheduleViewRow.action !== undefined) && html`
              <button type="button" className="btn-ghost wk-schedule-payload-jump"
                onClick=${() => {
                  schedulePayloadRef.current?.focus({ preventScroll: true })
                  schedulePayloadRef.current?.scrollIntoView({ block: 'start' })
                }}>${scheduleViewRow.message !== null ? '예약 프롬프트로 이동' : '예약 Lane 작업으로 이동'}
              </button>
            `}
            <div className="wk-schedule-content">
              <div className="wk-schedule-history-region">
                ${sourceAlert('회차 원장', scheduleDetailObs)}
                ${scheduleDetailObs.kind === 'value' && scheduleDetailObs.stale && html`
                  <p className="wk-notice wk-notice--info" role="status">회차 원장 · 마지막 확인 기록</p>
                `}
                ${detailInstance !== null && scheduleDetail === null && scheduleDetailObs.kind === 'loading'
                  && html`<${InlineSpinner} label="회차 원장을 읽는 중" />`}
                <${ScheduleRunHistory} key=${scheduleKey(scheduleViewRow)} row=${scheduleViewRow} detail=${scheduleDetail} />
              </div>
              <${SchedulePayload} row=${scheduleViewRow} panelRef=${schedulePayloadRef} />
            </div>
            ${!canWriteSchedules && html`<div className="wk-notice wk-notice--info" data-testid="schedule-mode-notice" role="status">${sharedReadOnly
              ? '이 서버에서는 예약을 추가·수정·취소할 수 없습니다.'
              : '워크스페이스 구성원(Admin/Worker)만 예약 자동화를 추가·수정·취소할 수 있습니다.'}</div>`}
          </div>
        `
      : null
    : selectedTask
      ? (() => {
          const linkCheck = checkTaskGoalLinkable(selectedTask)
          // Every control below changes the backlog, and none of them reaches
          // a task the archive holds.
          const canWriteTask = canWriteTasks && !selectedTaskArchived
          const canAdminThisTask = canAdminTask && !selectedTaskArchived
          return html`
            <div className="wk-detail-pad">
              ${feedback && html`<div className=${`wk-notice wk-notice--${feedback.kind}`} role="alert">${feedback.message}</div>`}
              <div className="wk-section-head">
                <div className="wk-min-w-0">
                  <div className="mono wk-sub-id">${selectedTask.id}</div>
                  <h2 className="wk-heading">${selectedTask.title}</h2>
                </div>
                <span className=${`wk-badge wk-badge--${taskStatusTone(selectedTask.status)}`}>${selectedTask.status}</span>
              </div>
              ${selectedTaskArchived && html`
                <div className="wk-notice wk-notice--info" role="note" data-testid="task-archived-notice">
                  보관된 Task입니다. 끝난 뒤 보존 기간이 지나 목록에서 빠졌고, 여기서는 읽기만 됩니다.
                </div>
              `}
              ${unlistedTaskId !== null && !selectedTaskArchived && html`
                <div className="wk-notice wk-notice--info" role="note" data-testid="task-unlisted-notice">
                  현재 목록의 표시 범위 밖에 있는 Task입니다.
                </div>
              `}

              <div className="wk-kv-grid">
                <div className="wk-kv">
                  <span className="wk-kv-k">담당자</span>
                  <span className="wk-kv-v">${selectedTask.assignee ? html`<${KeeperBadge} id=${selectedTask.assignee} size="sm" />` : '없음'}</span>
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

              <${WorkMaterials} key=${`${epoch}:${selectedTask.id}`}
                target=${{ kind: 'task', id: selectedTask.id }} onNavigate=${props.onNavigate} />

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
                <h3 className="wk-section-title">Lifecycle Actions</h3>
                <div className="wk-actions">
                  ${canWriteTask && selectedTask.status === 'Todo' && html`
                    <button type="button" className="btn-primary" disabled=${busyAction !== null} onClick=${() => void handleTaskTransition(selectedTask, 'claim')}>
                      Claim (담당 잡기)
                    </button>
                  `}
                  ${canWriteTask && selectedTask.status === 'Claimed' && html`
                    <button type="button" className="btn-primary" disabled=${busyAction !== null} onClick=${() => void handleTaskTransition(selectedTask, 'start')}>
                      Start (진행 시작)
                    </button>
                    <button type="button" className="btn-ghost" disabled=${busyAction !== null} onClick=${() => void handleTaskTransition(selectedTask, 'release')}>
                      Release (담당 해제)
                    </button>
                  `}
                  ${canWriteTask && selectedTask.status === 'InProgress' && html`
                    <button type="button" className="btn-ghost" disabled=${busyAction !== null} onClick=${() => void handleTaskTransition(selectedTask, 'release')}>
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
                      aria-label="Task 취소 사유"
                    />
                    <button type="button" className="wk-btn-warn" disabled=${busyAction !== null} onClick=${() => void handleCancelTask(selectedTask)}>
                      Cancel Task
                    </button>
                    <button type="button" className="wk-btn-danger" disabled=${busyAction !== null} onClick=${() => void handleDeleteTask(selectedTask)}>
                      Delete Task
                    </button>
                  </div>
                `}
                ${canAdminThisTask && (selectedTask.status === 'Done' || selectedTask.status === 'Cancelled') && html`
                  <div className="wk-actions wk-mt-1">
                    <button type="button" className="wk-btn-danger" disabled=${busyAction !== null} onClick=${() => void handleDeleteTask(selectedTask)}>
                      Delete Task
                    </button>
                  </div>
                `}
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
                      Verification Verdicts <span className="wk-chip-count">(${visibleVerificationRead?.kind === 'ready' && verificationCoverageNotices.length === 0 ? taskVerifications.length : '—'})</span>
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
                      const reviewLabel = reviewObservationLabel(vr.review)
                      const reviewDetail = reviewObservationDetail(vr.review)
                      return html`
                      <div key=${vr.requestId} className="wk-kv">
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
                          && selectedTask.status === 'AwaitingVerification'
                          && (selectedTask.verificationId !== null
                            ? vr.requestId === selectedTask.verificationId
                            : (vr.review.kind !== 'approved' && vr.review.kind !== 'rejected' && vr.review.kind !== 'superseded'))
                          && html`
                          <div className="wk-mt-1" data-testid="task-verdict-controls">
                            <input
                              type="text"
                              className="wk-input"
                              placeholder="반려 사유 (반려 시 필수)"
                              aria-label=${`${vr.requestId} 반려 사유`}
                              value=${verdictReasonByReq[vr.requestId] ?? ''}
                              onInput=${(e: SyntheticEvent) => {
                                const val = (e.target as HTMLInputElement).value
                                setVerdictReasonByReq((prev) => ({ ...prev, [vr.requestId]: val }))
                              }}
                            />
                            <${TargetLockedAction}
                              target=${{
                                workspaceId: activeWorkspaceId.value,
                                keeper: vr.submittedBy || 'worker',
                                requestId: vr.requestId,
                                revision: vr.requestId,
                              }}
                              currentRevision=${selectedTask.verificationId ?? vr.requestId}
                              lockedEpoch=${epoch}
                              onRefresh=${() => setVerifRefreshTick((n) => n + 1)}
                            >
                              <button
                                type="button"
                                className="wk-btn-ok"
                                disabled=${busyAction !== null || visibleVerificationRead?.kind !== 'ready'}
                                onClick=${() => void handleTaskVerificationVerdict(vr, 'approve')}
                              >
                                검증 승인
                              </button>
                              <button
                                type="button"
                                className="wk-btn-danger"
                                disabled=${busyAction !== null || visibleVerificationRead?.kind !== 'ready'}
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
                  <div className="wk-mt-1" data-testid="task-verification-runs">
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${runsLoading}
                      onClick=${() => void handleLoadVerificationRuns(selectedTask.id)}
                    >
                      ${runsLoading ? '실행 기록 불러오는 중…' : (runsOpen ? '검증기 실행 기록 새로고침' : '검증기 실행 기록 조회')}
                    </button>
                    ${runsError !== null && runsOwner?.taskId === selectedTask.id && runsOwner.epoch === epoch && html`<div className="wk-notice wk-notice--err wk-mt-1" role="alert">${runsError}</div>`}
                    ${runsOpen && !runsLoading && runsError === null && runsOwner?.taskId === selectedTask.id && runsOwner.epoch === epoch && (
                      taskRuns.length === 0
                        ? html`<p className="wk-muted-sm wk-mt-1">기록된 검증기 실행이 없습니다.</p>`
                        : html`
                            <div className="wk-stack-1 wk-mt-1">
                              ${taskRuns.map((run) => html`
                                <div key=${`${run.verificationId}:${run.startedAt}`} className="wk-kv">
                                  <div className="wk-row-top">
                                    <span className="mono wk-sub-id">${run.verificationId}</span>
                                    <span className="wk-badge">${run.status}</span>
                                  </div>
                                  <div className="wk-muted-sm">
                                    ${run.authorityActor}${run.evaluatorRuntime ? ` · ${run.evaluatorRuntime}` : ''}${run.gate ? ` · gate:${run.gate}` : ''}
                                  </div>
                                  ${run.cause && html`<div className="wk-body-pre">${run.cause}</div>`}
                                </div>
                              `)}
                            </div>
                          `
                    )}
                  </div>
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
                          aria-label="연결할 Goal 선택"
                        >
                          <option value="">Goal 선택…</option>
                          ${goalSelectChoices(planning?.goals ?? [], linkGoalId).map((g) => html`<option key=${g.id} value=${g.id}>${goalChoiceLabel(g)}</option>`)}
                        </select>
                        <button
                          type="button"
                          className="btn-primary"
                          disabled=${busyAction !== null || !linkGoalId}
                          onClick=${() => void handleLinkGoal(selectedTask)}
                        >
                          Goal 연결
                        </button>
                      </div>
                    `}
              </section>`}

              <details
                className="ap-disclosure"
                data-testid="task-history-disclosure"
                aria-label="Task 이력 타임라인"
                open=${(historyCurrent && Boolean(historyError)) || undefined}
              >
                <summary className="ap-disclosure-trigger">
                  <span>
                    변경 이력 (${historyCurrent && !historyLoading ? `${historyEvents.length}건` : '…'})
                  </span>
                  <span aria-hidden="true">▸</span>
                </summary>
                <div className="ap-disclosure-body">
                  <div className="wk-section-head">
                    <button
                      type="button"
                      className="btn-ghost"
                      onClick=${() => void loadHistoryPage(selectedTask.id, null, false)}
                    >
                      처음부터 다시 읽기
                    </button>
                  </div>
                  ${historyCurrent && historySourceChanged && html`
                    <div className="wk-notice wk-notice--warn" role="alert">
                      ${historyError}
                    </div>
                  `}
                  ${historyCurrent && !historySourceChanged && historyError && html`
                    <div className="wk-notice wk-notice--err" role="alert">${historyError}</div>
                  `}
                  ${!historyCurrent || (historyLoading && historyEvents.length === 0)
                    ? html`<span className="dtable-absent" role="status"><${InlineSpinner} /> 이력 불러오는 중…</span>`
                    : historyEvents.length === 0
                      ? historyError ? null : html`<span className="dtable-absent">기록된 이력이 없습니다.</span>`
                      : html`
                          <ol className="wk-timeline">
                            ${historyEvents.map((ev, idx) => html`
                              <li key=${`${ev.source}-${ev.offset}-${idx}`} className="wk-timeline-item">
                                <div className="wk-row-top">
                                  <span className="mono wk-sub-id" title=${`offset ${ev.offset}`}>
                                    ${ev.source}
                                  </span>
                                </div>
                                <${StructuredPayloadView}
                                  value=${ev.event}
                                  testId="task-history-payload"
                                />
                              </li>
                            `)}
                          </ol>
                          ${historyNextCursor && html`
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${historyLoading}
                              onClick=${() => void loadHistoryPage(selectedTask.id, historyNextCursor, true)}
                            >
                              ${historyLoading ? '불러오는 중…' : '이전 이력 더 불러오기'}
                            </button>
                          `}
                        `}
                </div>
              </details>
            </div>
          `
        })()
      : unlistedTaskId !== null
        ? html`
            <div className="wk-detail-pad">
              <${TaskInspectionNotice}
                taskId=${unlistedTaskId}
                observation=${inspectionObs}
                onRetry=${() => void loadTaskInspection(unlistedTaskId, 'manual')}
              />
            </div>
          `
        : null

  return html`
    ${isSchedulesView && scheduleDialog
      && ((scheduleDialog.kind === 'delete' || scheduleDialog.kind === 'prune') ? canPruneSchedules : canWriteSchedules)
      && html`
      <${ScheduleActionDialog} dialog=${scheduleDialog} keepers=${[...keeperTargets].sort()}
        defaultKeeper=${scheduleKeeper} busy=${busyAction !== null} error=${scheduleActionError}
        onSubmit=${handleScheduleAction} onClose=${() => setScheduleDialog(null)} />
    `}
    <${MasterDetail}
      splitId="work-tasks"
      className=${isSchedulesView ? 'wk-schedule-split' : undefined}
      master=${masterPane}
      detail=${detailPane}
      hasSelection=${chip === 'schedules' ? selectedSchedule !== null : selectedTask !== null || unlistedTaskId !== null}
      selectionKey=${chip === 'schedules' ? selectedScheduleId : selectedTaskId}
      linkedKey=${props.entityId ?? null}
      masterLabel=${chip === 'schedules' ? '예약 목록' : 'Task 목록'}
      detailLabel=${chip === 'schedules' ? '예약 상세' : 'Task 상세'}
      emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">항목을 선택하세요.</span></div>`}
    />
  `
}
