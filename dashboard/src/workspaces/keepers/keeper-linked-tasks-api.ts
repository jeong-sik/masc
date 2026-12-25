/** The tasks a Keeper holds. */

import { graphql } from 'relay-runtime'
import type {
  KeeperLinkedTasksApiQuery,
  KeeperLinkedTasksApiQuery$data,
} from '../../__generated__/KeeperLinkedTasksApiQuery.graphql'
import { err, ok, type Result } from '../../lib/result'
import { fetchRelayQuery } from '../../core/relay-environment'
import { type ApiError, decodeFailed } from '../../core/transport'
import type { KeeperLinkedTasksData } from './types'
import { asFiniteNumber, asNonEmptyString, asSafeInt } from '../../lib/json-coerce'

const keeperLinkedTasksApiQuery = graphql`
  query KeeperLinkedTasksApiQuery {
    tasks {
      __typename
      ... on TasksSnapshot {
        backlog {
          todo
          claimed
          inProgress
          awaitingVerification
          done
          cancelled
        }
        currentTasks {
          id
          taskId
          title
          priority
          goalId
          lastTransitionAt
          lifecycle {
            __typename
            ... on TaskTodo {
              todo
            }
            ... on TaskClaimed {
              assigneeName
            }
            ... on TaskInProgress {
              assigneeName
            }
            ... on TaskAwaitingVerification {
              assigneeName
            }
            ... on TaskDone {
              assigneeName
            }
            ... on TaskCancelled {
              cancelledBy
            }
          }
        }
      }
      ... on TasksBacklogUnavailable {
        detail
      }
    }
  }
`

type RelayTasksResult = KeeperLinkedTasksApiQuery$data['tasks']

type RelayLinkedTask = Extract<RelayTasksResult, { readonly __typename: 'TasksSnapshot' }>['currentTasks'][number]

type RelayLinkedTaskLifecycle = RelayLinkedTask['lifecycle']

function mapLinkedTaskLifecycle(
  lifecycle: RelayLinkedTaskLifecycle,
): Result<{ readonly status: string; readonly assignee: string | null }, string> {
  if (lifecycle == null || typeof lifecycle !== 'object') {
    return err('작업 lifecycle 필드가 올바르지 않습니다.')
  }
  switch (lifecycle.__typename) {
    case 'TaskTodo':
      return ok({ status: 'Todo', assignee: null })
    case 'TaskClaimed':
      return ok({ status: 'Claimed', assignee: asNonEmptyString(lifecycle.assigneeName) })
    case 'TaskInProgress':
      return ok({ status: 'InProgress', assignee: asNonEmptyString(lifecycle.assigneeName) })
    case 'TaskAwaitingVerification':
      return ok({ status: 'AwaitingVerification', assignee: asNonEmptyString(lifecycle.assigneeName) })
    case 'TaskDone':
      return ok({ status: 'Done', assignee: asNonEmptyString(lifecycle.assigneeName) })
    case 'TaskCancelled':
      return ok({ status: 'Cancelled', assignee: null })
    default: {
      const _: '%other' = lifecycle.__typename
      return err(`알 수 없는 TaskLifecycle 분기입니다: ${String(_)}`)
    }
  }
}

export function decodeKeeperLinkedTasks(
  payload: RelayTasksResult,
  keeper: string,
): Result<KeeperLinkedTasksData, ApiError> {
  if (payload == null || typeof payload !== 'object') {
    return err(decodeFailed('작업 목록 응답 형식이 올바르지 않습니다.'))
  }
  switch (payload.__typename) {
    case 'TasksSnapshot': {
      if (!Array.isArray(payload.currentTasks)) {
        return err(decodeFailed('작업 목록 응답에 currentTasks가 없습니다.'))
      }
      const tasks: KeeperLinkedTasksData['tasks'][number][] = []
      for (const task of payload.currentTasks) {
        if (task == null || typeof task !== 'object') {
          return err(decodeFailed('작업 항목 형식이 올바르지 않습니다.'))
        }
        const lifecycle = mapLinkedTaskLifecycle(task.lifecycle)
        if (!lifecycle.ok) return err(decodeFailed(lifecycle.error))
        if (lifecycle.value.assignee !== keeper) continue
        const taskId = asNonEmptyString(task.taskId)
        if (!taskId) continue
        tasks.push({
          id: taskId,
          title: typeof task.title === 'string' ? task.title : '',
          status: lifecycle.value.status,
          priority: asFiniteNumber(task.priority) ?? 0,
          goal_id: asNonEmptyString(task.goalId),
          updated_at: asNonEmptyString(task.lastTransitionAt),
        })
      }
      const backlog = payload.backlog
      let total: number | null = null
      if (backlog != null && typeof backlog === 'object') {
        const counts = [
          asSafeInt(backlog.todo),
          asSafeInt(backlog.claimed),
          asSafeInt(backlog.inProgress),
          asSafeInt(backlog.awaitingVerification),
          asSafeInt(backlog.done),
          asSafeInt(backlog.cancelled),
        ]
        if (counts.every((n): n is number => n !== null && n >= 0)) {
          total = counts.reduce((sum, n) => sum + n, 0)
        }
      }
      const shown = payload.currentTasks.length
      return ok({
        tasks,
        workspaceScope: total !== null && shown >= 0 && total >= shown ? { total, shown } : null,
        retained: null,
      })
    }
    case 'TasksBacklogUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'tasks_backlog_unavailable',
        message: asNonEmptyString(payload.detail) ?? '작업 백로그를 읽을 수 없습니다.',
        retryable: true,
      })
    default: {
      const _: '%other' = payload.__typename
      return err(decodeFailed(`알 수 없는 TasksResult 분기입니다: ${String(_)}`))
    }
  }
}

export async function fetchKeeperLinkedTasksApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperLinkedTasksData, ApiError>> {
  const res = await fetchRelayQuery<KeeperLinkedTasksApiQuery>(
    keeperLinkedTasksApiQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  return decodeKeeperLinkedTasks(res.value.tasks, keeper)
}
