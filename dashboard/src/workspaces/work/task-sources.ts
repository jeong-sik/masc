import { useLayoutEffect } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { readInstantMs } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import type { StoredHandoff } from '../../store-normalizers'
import type { TaskSourcesExecutionQuery } from '../../__generated__/TaskSourcesExecutionQuery.graphql'
import type { TaskSourcesGoal_goal$key } from '../../__generated__/TaskSourcesGoal_goal.graphql'
import type { TaskSourcesPlanningQuery } from '../../__generated__/TaskSourcesPlanningQuery.graphql'
import type { TaskSourcesTask_task$data, TaskSourcesTask_task$key } from '../../__generated__/TaskSourcesTask_task.graphql'
import { mapRelayPhaseKind, relayGoalStoreUnavailableError } from './planning-relay'
import {
  asNonEmptyString, asSafeInt, isRecord,
  type CompletionAuthorityKind, type GoalItem, type RejectionDelivery, type TaskFlaw, type TaskFlawProgress,
  type TaskFlawRejection, type TaskFlawRejections, type TaskItem, type TaskStatus, type UnansweredRejection,
} from './types'

const taskSourcesGoalFragment = graphql`
  fragment TaskSourcesGoal_goal on Goal @inline {
    goalId
    title
    phase {
      kind
    }
  }
`

/** The Task fields a `TaskItem` reads. The list and the lookup of a Task the
 *  list does not show both spread it, so a linked Task reads like a listed one. */
const taskSourcesTaskFragment = graphql`
  fragment TaskSourcesTask_task on Task @inline {
    taskId
    title
    description
    priority
    createdAt
    lastTransitionAt
    goalId
    lifecycle {
      __typename
      ... on TaskTodo {
        todo
      }
      ... on TaskClaimed {
        assignee
      }
      ... on TaskInProgress {
        assignee
      }
      ... on TaskAwaitingVerification {
        assignee
        verificationId
      }
      ... on TaskDone {
        assignee
      }
      ... on TaskCancelled {
        cancelledBy
        reason
      }
    }
    unansweredRejection {
      committedAt
      delivery
    }
    flawRejections {
      verificationId
      authorityKind
      authorityActor
      flaws {
        flawId
        description
      }
      progress {
        __typename
        ... on TaskFlawProgressFirst {
          first
        }
        ... on TaskFlawProgressShrunk {
          shrunk
        }
        ... on TaskFlawProgressNotShrinking {
          previous {
            flawId
            description
          }
        }
      }
      rejectedAt
    }
    handoff {
      __typename
      ... on TaskHandoffDecoded {
        summary
        reason
        nextStep
        failureMode
        evidenceRefs
        updatedAt
        updatedBy
      }
      ... on TaskHandoffUnreadable {
        detail
      }
    }
  }
`

const taskSourcesPlanningQuery = graphql`
  query TaskSourcesPlanningQuery {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          ...TaskSourcesGoal_goal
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

const taskSourcesExecutionQuery = graphql`
  query TaskSourcesExecutionQuery {
    tasks {
      __typename
      ... on TasksSnapshot {
        currentTasks {
          ...TaskSourcesTask_task
        }
        backlog {
          todo
          claimed
          inProgress
          awaitingVerification
          done
          cancelled
        }
      }
      ... on TasksBacklogUnavailable {
        detail
      }
    }
  }
`

type RelayTask = TaskSourcesTask_task$data

export interface PlanningTasks {
  readonly tasks: readonly TaskItem[]
  readonly goals: readonly Pick<GoalItem, 'id' | 'title' | 'phase'>[]
}

export interface ExecutionTasks {
  readonly tasks: readonly TaskItem[]
  readonly omitted: number
  readonly retained: boolean
}

export const planningKey = 'work:tasks:planning'
export const executionKey = 'work:tasks:execution'
export const taskTopics = [
  'task', 'tasks', 'task_updated', 'planning', 'backlog',
  'verification', 'verification_requests', 'goal_projection_changed',
]

function mapRelayTaskLifecycle(lifecycle: RelayTask['lifecycle']): {
  readonly status: TaskStatus
  readonly assignee: string | null
  readonly verificationId: string | null
  readonly cancelledBy: string | null
  readonly cancelReason: string | null
} | null {
  if (!lifecycle || typeof lifecycle !== 'object') return null
  switch (lifecycle.__typename) {
    case 'TaskTodo':
      return { status: 'Todo', assignee: null, verificationId: null, cancelledBy: null, cancelReason: null }
    case 'TaskClaimed':
      return {
        status: 'Claimed',
        assignee: asNonEmptyString(lifecycle.assignee),
        verificationId: null,
        cancelledBy: null,
        cancelReason: null,
      }
    case 'TaskInProgress':
      return {
        status: 'InProgress',
        assignee: asNonEmptyString(lifecycle.assignee),
        verificationId: null,
        cancelledBy: null,
        cancelReason: null,
      }
    case 'TaskAwaitingVerification':
      return {
        status: 'AwaitingVerification',
        assignee: asNonEmptyString(lifecycle.assignee),
        verificationId: asNonEmptyString(lifecycle.verificationId),
        cancelledBy: null,
        cancelReason: null,
      }
    case 'TaskDone':
      return {
        status: 'Done',
        assignee: asNonEmptyString(lifecycle.assignee),
        verificationId: null,
        cancelledBy: null,
        cancelReason: null,
      }
    case 'TaskCancelled':
      return {
        status: 'Cancelled',
        assignee: null,
        verificationId: null,
        cancelledBy: asNonEmptyString(lifecycle.cancelledBy),
        cancelReason: asNonEmptyString(lifecycle.reason),
      }
    default: {
      const _exhaustive: '%other' = lifecycle.__typename
      void _exhaustive
      return null
    }
  }
}

function mapRelayRejectionDelivery(
  delivery: NonNullable<RelayTask['unansweredRejection']>['delivery'],
): RejectionDelivery | null {
  switch (delivery) {
    case 'AWAITING_DELIVERY': return 'awaiting_delivery'
    case 'DELIVERED': return 'delivered'
    default: {
      const _exhaustive: '%future added value' = delivery
      void _exhaustive
      return null
    }
  }
}

function mapRelayUnansweredRejection(raw: RelayTask['unansweredRejection']): UnansweredRejection | null {
  if (raw === null || raw === undefined) return null
  const committedAtMs = readInstantMs(asNonEmptyString(raw.committedAt))
  const delivery = mapRelayRejectionDelivery(raw.delivery)
  if (committedAtMs === null || delivery === null) return { kind: 'unreadable' }
  return { kind: 'read', committedAtMs, delivery }
}

type RelayFlawRejection = RelayTask['flawRejections'][number]

function mapRelayFlaws(raw: RelayFlawRejection['flaws']): readonly TaskFlaw[] {
  return raw.map(({ flawId, description }) => ({ id: flawId, description }))
}

function mapRelayAuthorityKind(kind: RelayFlawRejection['authorityKind']): CompletionAuthorityKind | null {
  switch (kind) {
    case 'SYSTEM_LLM_AGENT': return 'system_llm_agent'
    case 'HUMAN_OPERATOR': return 'human_operator'
    default: {
      const _exhaustive: '%future added value' = kind
      void _exhaustive
      return null
    }
  }
}

function mapRelayFlawProgress(raw: RelayFlawRejection['progress']): TaskFlawProgress | null {
  switch (raw.__typename) {
    case 'TaskFlawProgressFirst': return { kind: 'first' }
    case 'TaskFlawProgressShrunk': return { kind: 'shrunk' }
    case 'TaskFlawProgressNotShrinking':
      return { kind: 'not_shrinking', previous: mapRelayFlaws(raw.previous) }
    default: {
      const _exhaustive: '%other' = raw.__typename
      void _exhaustive
      return null
    }
  }
}

/** A row this dashboard does not read makes the whole list unreadable, so
 *  no chain is shown short. */
function mapRelayFlawRejections(raw: RelayTask['flawRejections']): TaskFlawRejections {
  const rows: TaskFlawRejection[] = []
  for (const row of raw) {
    const authorityKind = mapRelayAuthorityKind(row.authorityKind)
    const progress = mapRelayFlawProgress(row.progress)
    if (authorityKind === null || progress === null) return { kind: 'unreadable' }
    rows.push({
      verificationId: row.verificationId,
      authorityKind,
      authorityActor: row.authorityActor,
      flaws: mapRelayFlaws(row.flaws),
      progress,
      rejectedAt: row.rejectedAt,
    })
  }
  return { kind: 'read', rows }
}

function mapRelayTaskHandoff(raw: RelayTask['handoff']): StoredHandoff {
  if (raw === null || raw === undefined) return { kind: 'absent' }
  switch (raw.__typename) {
    case 'TaskHandoffDecoded':
      return {
        kind: 'readable',
        context: {
          summary: typeof raw.summary === 'string' ? raw.summary : '',
          reason: asNonEmptyString(raw.reason),
          next_step: asNonEmptyString(raw.nextStep),
          failure_mode: asNonEmptyString(raw.failureMode),
          evidence_refs: Array.isArray(raw.evidenceRefs)
            ? raw.evidenceRefs
                .map((ref) => (typeof ref === 'string' ? ref.trim() : ''))
                .filter(Boolean)
            : [],
          updated_at: asNonEmptyString(raw.updatedAt),
          updated_by: asNonEmptyString(raw.updatedBy),
        },
      }
    case 'TaskHandoffUnreadable':
      return { kind: 'unreadable' }
    default: {
      const _exhaustive: '%other' = raw.__typename
      void _exhaustive
      return { kind: 'unreadable' }
    }
  }
}

function mapRelayTask(raw: RelayTask): TaskItem | null {
  if (!raw || typeof raw !== 'object') return null
  const id = asNonEmptyString(raw.taskId)
  const title = asNonEmptyString(raw.title)
  const lifecycle = mapRelayTaskLifecycle(raw.lifecycle)
  if (!id || !title || !lifecycle) return null
  return {
    id,
    title,
    description: asNonEmptyString(raw.description),
    priority: asSafeInt(raw.priority) ?? 2,
    status: lifecycle.status,
    assignee: lifecycle.assignee,
    goalId: asNonEmptyString(raw.goalId),
    verificationId: lifecycle.verificationId,
    createdAt: asNonEmptyString(raw.createdAt),
    updatedAt: asNonEmptyString(raw.lastTransitionAt),
    cancelledBy: lifecycle.cancelledBy,
    cancelReason: lifecycle.cancelReason,
    unansweredRejection: mapRelayUnansweredRejection(raw.unansweredRejection),
    flawRejections: mapRelayFlawRejections(raw.flawRejections),
    handoff: mapRelayTaskHandoff(raw.handoff),
  }
}

/** The row a Task's shared fields make, or null when they do not read as one. */
export function readTaskItem(ref: TaskSourcesTask_task$key): TaskItem | null {
  return mapRelayTask(readInlineData<TaskSourcesTask_task$key>(taskSourcesTaskFragment, ref))
}

async function fetchPlanningTasks(signal: AbortSignal): Promise<Result<PlanningTasks, ApiError>> {
  const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(taskSourcesPlanningQuery, {}, { signal })
  if (!res.ok) return res
  const planning = res.value.planning
  try {
    switch (planning.__typename) {
      case 'GoalStoreUnavailable': {
        const cause = relayGoalStoreUnavailableError(planning)
        return err({
          kind: 'decode',
          status: 200,
          code: 'goal_store_unavailable',
          message: cause.message,
          retryable: false,
          cause,
        })
      }
      case 'PlanningSnapshot': {
        const goals: Pick<GoalItem, 'id' | 'title' | 'phase'>[] = planning.goals.map((ref) => {
          const goal = readInlineData<TaskSourcesGoal_goal$key>(taskSourcesGoalFragment, ref)
          return {
            id: goal.goalId,
            title: goal.title,
            phase: mapRelayPhaseKind(goal.phase.kind),
          }
        })
        return ok({ tasks: [], goals })
      }
      default: {
        const _exhaustive: '%other' = planning.__typename
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_planning_union',
          message: `계획 목록 응답 형식이 잘못되었습니다 (${String(_exhaustive)}).`,
          retryable: false,
        })
      }
    }
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '계획 목록 응답 형식이 잘못되었습니다.'
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message,
      retryable: false,
      cause,
    })
  }
}

async function fetchExecutionTasks(signal: AbortSignal): Promise<Result<ExecutionTasks, ApiError>> {
  const res = await fetchRelayQuery<TaskSourcesExecutionQuery>(taskSourcesExecutionQuery, {}, { signal })
  if (!res.ok) return res
  const tasksResult = res.value.tasks
  if (!tasksResult || typeof tasksResult !== 'object') {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Task 목록 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  switch (tasksResult.__typename) {
    case 'TasksBacklogUnavailable':
      return err({
        kind: 'server',
        status: 200,
        code: 'tasks_backlog_unavailable',
        message: asNonEmptyString(tasksResult.detail) ?? '실행 Task 백로그를 읽지 못했습니다.',
        retryable: false,
      })
    case 'TasksSnapshot': {
      if (!Array.isArray(tasksResult.currentTasks)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'decode_failed',
          message: 'Task 목록 응답 형식이 잘못되었습니다.',
          retryable: false,
        })
      }
      const tasks: TaskItem[] = []
      for (const row of tasksResult.currentTasks) {
        const task = readTaskItem(row)
        if (task) tasks.push(task)
      }
      const backlog = tasksResult.backlog
      const backlogTotal = backlog && typeof backlog === 'object'
        ? (asSafeInt(backlog.todo) ?? 0)
          + (asSafeInt(backlog.claimed) ?? 0)
          + (asSafeInt(backlog.inProgress) ?? 0)
          + (asSafeInt(backlog.awaitingVerification) ?? 0)
          + (asSafeInt(backlog.done) ?? 0)
          + (asSafeInt(backlog.cancelled) ?? 0)
        : tasks.length
      const omitted = Math.max(0, backlogTotal - tasks.length)
      return ok({ tasks, omitted, retained: false })
    }
    default: {
      const _exhaustive: '%other' = tasksResult.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_tasks_union',
        message: `실행 Task 목록 응답 형식이 잘못되었습니다 (${String(_exhaustive)}).`,
        retryable: false,
      })
    }
  }
}

export function loadTaskSources(reason: FetchReason, selection: 'all' | 'retryable-failures' = 'all') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve([])
  const options = { ttlMs: 10_000, topics: taskTopics, reason }
  function read<T>(key: string, loader: (signal: AbortSignal) => Promise<Result<T, ApiError>>) {
    if (selection === 'retryable-failures') {
      const previous = resourceCache.peek<T>(key)
      if (previous?.kind !== 'failed' || !previous.retryable) return
    }
    return resourceCache.fetch(key, loader, options)
  }
  return Promise.all([
    read(planningKey, fetchPlanningTasks),
    read(executionKey, fetchExecutionTasks),
  ])
}

/** Keep the selected Tasks reads and their invalidations together while the tab is loading. */
export function useWorkTaskSources(active: boolean): void {
  const epoch = sessionEpoch.value
  const allowed = canAccessMemberWorkspace(authSession.value)
  useLayoutEffect(() => {
    if (!active || !allowed || !isEpochCurrent(epoch)) return
    let timer: ReturnType<typeof setTimeout> | null = null
    const refresh = () => {
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        if (isEpochCurrent(epoch)) void loadTaskSources('sse')
      }, WORK_READ_COALESCE_MS)
    }
    const unsubFrame = subscribeObserverFrames(frame => {
      if (!isEpochCurrent(epoch)) return
      const topics = extractObserverTopics(frame)
      const data = isRecord(frame.data) ? frame.data : null
      const payload = isRecord(data?.payload) ? data.payload : data
      const invalidated = topics.includes('execution_snapshot') && payload?.execution_invalidated === true
      if (invalidated) resourceCache.invalidateTopic('tasks')
      if (invalidated || topics.some(topic => taskTopics.includes(topic))) refresh()
    })
    const unsubResync = subscribeObserverResync(reason => {
      if (!isEpochCurrent(epoch)) return
      resourceCache.invalidateTopic('tasks')
      if (reason === 'observer_resync_required') refresh()
    })
    const unsubReconnect = subscribeObserverReconnect(refresh)
    void loadTaskSources('mount')
    return () => {
      unsubFrame()
      unsubResync()
      unsubReconnect()
      if (timer !== null) clearTimeout(timer)
    }
  }, [active, allowed, epoch])
}
