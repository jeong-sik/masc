import { useLayoutEffect } from 'preact/hooks'
import { WORK_PLANNING_PATH } from '../../config/constants'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { apiGet } from '../../core/transport'
import {
  asNonEmptyString, asSafeInt, decodeGoalItem, decodeTaskItem, isRecord,
  type GoalItem, type TaskItem,
} from './types'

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
const taskTopics = [
  'task', 'tasks', 'task_updated', 'planning', 'backlog',
  'verification', 'verification_requests', 'goal_projection_changed',
]
export const workReadCoalesceMs = 450

function decodeTasks(raw: unknown): TaskItem[] {
  if (!isRecord(raw) || !Array.isArray(raw.tasks)) {
    throw new Error('태스크 목록 응답 형식이 잘못되었습니다.')
  }
  const tasks: TaskItem[] = []
  for (const row of raw.tasks) {
    const task = decodeTaskItem(row)
    if (task) tasks.push(task)
  }
  return tasks
}

function decodePlanningTasks(raw: unknown): PlanningTasks {
  if (!isRecord(raw) || (!Array.isArray(raw.goals) && !Array.isArray(raw.tasks))) {
    const detail = isRecord(raw) && raw.ok === false ? asNonEmptyString(raw.reason) : null
    throw new Error(detail ?? '계획 목록 응답 형식이 잘못되었습니다.')
  }
  const tasks = Array.isArray(raw.tasks) ? decodeTasks(raw) : []
  const goals: GoalItem[] = []
  if (Array.isArray(raw.goals)) {
    for (const row of raw.goals) {
      const goal = decodeGoalItem(row)
      if (goal.ok) goals.push(goal.value)
    }
  }
  return { tasks, goals }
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
  return Promise.all([
    read(planningKey, WORK_PLANNING_PATH, decodePlanningTasks),
    read(executionKey, '/api/v1/dashboard/execution?light=true&view=tasks', decodeExecutionTasks),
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
      }, workReadCoalesceMs)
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
