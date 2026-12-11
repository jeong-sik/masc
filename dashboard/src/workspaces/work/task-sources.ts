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
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { TaskSourcesGoal_goal$key } from '../../__generated__/TaskSourcesGoal_goal.graphql'
import type { TaskSourcesPlanningQuery } from '../../__generated__/TaskSourcesPlanningQuery.graphql'
import { mapRelayPhaseKind, relayGoalStoreUnavailableError } from './planning-relay'
import {
  asSafeInt, decodeTaskItem, isRecord,
  type GoalItem, type TaskItem,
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
const EXECUTION_TASKS_PATH = '/api/v1/dashboard/execution?light=true&view=tasks'
export const taskTopics = [
  'task', 'tasks', 'task_updated', 'planning', 'backlog',
  'verification', 'verification_requests', 'goal_projection_changed',
]

function decodeTasks(raw: unknown): TaskItem[] {
  if (!isRecord(raw) || !Array.isArray(raw.tasks)) {
    throw new Error('Task 목록 응답 형식이 잘못되었습니다.')
  }
  const tasks: TaskItem[] = []
  for (const row of raw.tasks) {
    const task = decodeTaskItem(row)
    if (task) tasks.push(task)
  }
  return tasks
}

async function fetchPlanningTasks(signal: AbortSignal): Promise<Result<PlanningTasks, ApiError>> {
  const res = await fetchRelayQuery<TaskSourcesPlanningQuery>(taskSourcesPlanningQuery, {}, { signal })
  if (!res.ok) return res
  const planning = res.value.planning
  try {
    if (planning.__typename === 'GoalStoreUnavailable') {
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
    if (planning.__typename !== 'PlanningSnapshot') {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_planning_union',
        message: '계획 목록 응답 형식이 잘못되었습니다.',
        retryable: false,
      })
    }
    const goals: Pick<GoalItem, 'id' | 'title' | 'phase'>[] = planning.goals.map((ref) => {
      const goal = readInlineData<TaskSourcesGoal_goal$key>(taskSourcesGoalFragment, ref)
      return {
        id: goal.goalId,
        title: goal.title,
        phase: mapRelayPhaseKind(goal.phase.kind),
      }
    })
    return ok({ tasks: [], goals })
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

function decodeExecutionTasks(raw: unknown): ExecutionTasks {
  const tasks = decodeTasks(raw)
  const counts = isRecord(raw) && isRecord(raw.task_counts) ? raw.task_counts : null
  const diagnostics = isRecord(raw) && isRecord(raw.projection_diagnostics) ? raw.projection_diagnostics : null
  const total = asSafeInt(counts?.total)
  const shown = asSafeInt(counts?.shown)
  const omitted = total !== null && shown !== null ? Math.max(0, total - shown) : 0
  return { tasks, omitted, retained: diagnostics?.cache_state === 'stale' }
}

/**
 * The one Tasks read a shell-level surface shares with the Tasks tab: same
 * key, path, TTL and topics, so two readers cost one request. `null` when the
 * session cannot read the workspace.
 */
export function loadExecutionTasks(reason: FetchReason): Promise<Observed<ExecutionTasks> | null> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
  return resourceCache.fetch(
    executionKey,
    (signal) => apiGet(EXECUTION_TASKS_PATH, { signal, decode: decodeExecutionTasks }),
    { ttlMs: 10_000, topics: taskTopics, reason },
  )
}

export function loadTaskSources(reason: FetchReason, selection: 'all' | 'retryable-failures' = 'all') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve([])
  const options = { ttlMs: 10_000, topics: taskTopics, reason }
  function read<T>(key: string, url: string, decode: (raw: unknown) => T) {
    if (selection === 'retryable-failures') {
      const previous = resourceCache.peek<T>(key)
      if (previous?.kind !== 'failed' || !previous.retryable) return
    }
    return resourceCache.fetch(key, signal => apiGet(url, { signal, decode }), options)
  }
  function readCustom<T>(key: string, loader: (signal: AbortSignal) => Promise<Result<T, ApiError>>) {
    if (selection === 'retryable-failures') {
      const previous = resourceCache.peek<T>(key)
      if (previous?.kind !== 'failed' || !previous.retryable) return
    }
    return resourceCache.fetch(key, loader, options)
  }
  return Promise.all([
    readCustom(planningKey, fetchPlanningTasks),
    read(executionKey, EXECUTION_TASKS_PATH, decodeExecutionTasks),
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
