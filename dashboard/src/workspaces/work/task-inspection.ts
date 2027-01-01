/**
 * Where the workspace holds a Task that the Tasks list does not show.
 *
 * The list reads the live backlog and leaves out finished rows past its
 * window. The archive pass moves a Task out of the backlog once it has been
 * finished for `maintenance.task_archive_retention_days`. A link still names such a Task,
 * so the tab asks `Query.taskInspection`, which looks in the backlog first and
 * in the archive second.
 */

import { graphql } from 'relay-runtime'
import type { TaskInspectionQuery } from '../../__generated__/TaskInspectionQuery.graphql'
import { html } from '../../lib/html'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { fetchRelaySnapshot, type FetchRelaySnapshotOptions } from '../../core/relay-environment'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { formatRelativeTime } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import { readTaskItem, taskTopics } from './task-sources'
import { type TaskItem } from './types'
import { isRecord } from '../../lib/type-guards'
import { asNonEmptyString } from '../../lib/json-coerce'
import { decodeFailed } from '../../core/transport'

const taskInspectionQuery = graphql`
  query TaskInspectionQuery($taskId: String!) {
    taskInspection(taskId: $taskId) {
      __typename
      ... on TaskInspectionBacklog {
        taskId
        task {
          ...TaskSourcesTask_task
        }
      }
      ... on TaskInspectionArchive {
        taskId
        task {
          ...TaskSourcesTask_task
        }
      }
      ... on TaskInspectionDeletionRecorded {
        taskId
        requestedAt
        cleanup
      }
      ... on TaskInspectionNotObserved {
        taskId
      }
      ... on TaskInspectionInvalidRequest {
        detail
      }
      ... on TaskInspectionUnavailable {
        detail
      }
    }
  }
`

export type TaskInspection =
  | { readonly observation: 'backlog'; readonly task: TaskItem }
  | { readonly observation: 'archive'; readonly task: TaskItem }
  | { readonly observation: 'deletion_recorded'; readonly requestedAt: string; readonly cleanup: 'required' | 'verified' }
  | { readonly observation: 'not_observed' }

type InspectionAnswer = TaskInspectionQuery['response']['taskInspection']

/** What OCaml's `String.trim` removes: space, tab, line feed, form feed and
 *  carriage return. The server trims the id it is asked for with it and
 *  answers with the trimmed one. JS `trim` removes more, and for those
 *  characters the server answers for the longer id. */
const SERVER_BLANK_ENDS = /^[ \t\n\f\r]+|[ \t\n\f\r]+$/g

/** The server's word for a lookup it could not make, kept as it wrote it. */
function refused(code: string, detail: string): ApiError {
  return { kind: 'server', status: 200, code, message: detail, retryable: false }
}

function cleanupOf(cleanup: Extract<InspectionAnswer, { readonly __typename: 'TaskInspectionDeletionRecorded' }>['cleanup']) {
  switch (cleanup) {
    case 'REQUIRED':
      return 'required'
    case 'VERIFIED':
      return 'verified'
    default: {
      const unnamed: '%future added value' = cleanup
      void unnamed
      return null
    }
  }
}

function inspectionOf(answer: InspectionAnswer, asked: string): Result<TaskInspection, ApiError> {
  switch (answer.__typename) {
    case 'TaskInspectionBacklog':
    case 'TaskInspectionArchive': {
      if (answer.taskId !== asked) return err(decodeFailed('Task 조회 응답이 다른 Task를 가리킵니다.'))
      const task = readTaskItem(answer.task)
      if (task === null || task.id !== asked) return err(decodeFailed('Task 조회 응답의 Task를 읽을 수 없습니다.'))
      return ok({ observation: answer.__typename === 'TaskInspectionBacklog' ? 'backlog' : 'archive', task })
    }
    case 'TaskInspectionDeletionRecorded': {
      if (answer.taskId !== asked) return err(decodeFailed('Task 조회 응답이 다른 Task를 가리킵니다.'))
      // The store takes any request time that is not blank, so this does too.
      const requestedAt = asNonEmptyString(answer.requestedAt)
      const cleanup = cleanupOf(answer.cleanup)
      if (requestedAt === null || cleanup === null) return err(decodeFailed('Task 조회 응답의 삭제 기록을 읽을 수 없습니다.'))
      return ok({ observation: 'deletion_recorded', requestedAt, cleanup })
    }
    case 'TaskInspectionNotObserved':
      if (answer.taskId !== asked) return err(decodeFailed('Task 조회 응답이 다른 Task를 가리킵니다.'))
      return ok({ observation: 'not_observed' })
    case 'TaskInspectionInvalidRequest':
      return err(refused('task_inspection_invalid_request', answer.detail))
    case 'TaskInspectionUnavailable':
      return err(refused('task_inspection_unavailable', answer.detail))
    default: {
      const unnamed: '%other' = answer.__typename
      return err(decodeFailed(`Task 조회 응답이 모르는 위치를 말합니다 (${String(unnamed)}).`))
    }
  }
}

/** The id goes out as it was given: the server trims it, and answers for the
 *  trimmed one. */
export async function readTaskInspection(
  taskId: string,
  opts: FetchRelaySnapshotOptions,
): Promise<Result<TaskInspection, ApiError>> {
  const res = await fetchRelaySnapshot<TaskInspectionQuery>(taskInspectionQuery, { taskId }, opts)
  if (!res.ok) return res
  // An answer without the union is a broken contract. The check reads an
  // `unknown` alias so the switch below keeps the generated type.
  const answered: unknown = res.value.taskInspection
  if (!isRecord(answered)) return err(decodeFailed('Task 조회 응답 형식이 잘못되었습니다.'))
  return inspectionOf(res.value.taskInspection, taskId.replace(SERVER_BLANK_ENDS, ''))
}

export function taskInspectionKey(taskId: string | null): string {
  return 'work:task-inspection:' + JSON.stringify(taskId)
}

/** Shares the list's topics: whatever makes the list stale can also move the
 *  Task this read found. A failed read is asked again on the next call, as the
 *  list reads are: a rate limit, a body cut short and an expired session all
 *  arrive marked as not retryable, and each can answer differently next time. */
export function loadTaskInspection(taskId: string, reason: FetchReason) {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  return resourceCache.fetch(
    taskInspectionKey(taskId),
    signal => readTaskInspection(taskId, { signal }),
    { ttlMs: 10_000, topics: taskTopics, reason },
  )
}

/** The Task the read found, wherever the workspace holds it. */
export function inspectedTask(observation: Observed<TaskInspection>): TaskItem | null {
  if (observation.kind !== 'value') return null
  const found = observation.data
  return found.observation === 'backlog' || found.observation === 'archive' ? found.task : null
}

/** What the detail pane says while the read has no Task to show. */
export function TaskInspectionNotice(props: {
  readonly taskId: string
  readonly observation: Observed<TaskInspection>
  readonly onRetry: () => void
  /** What this reader's deletion of the task left behind, in the server's
   *  words. A copy of the backlog that could not be written is here and not in
   *  the deletion record. */
  readonly unfinished: readonly string[] | null
  readonly cleanupUnconfirmed?: boolean
  /** Null for a reader who may not delete tasks. */
  readonly onFinishCleanup: (() => void) | null
  readonly busy: boolean
}) {
  const { taskId, observation } = props
  const id = html`<span className="mono">${taskId}</span>`
  const unread = (reason: string | undefined) => html`
    <div className="wk-notice wk-notice--err" data-testid="task-inspection-failed">
      <span role="alert">Task(${id})가 어디에 있는지 확인하지 못했습니다${reason ? ` · ${reason}` : ''}</span>
      <button type="button" className="btn-ghost wk-btn-compact" onClick=${props.onRetry}>다시 확인</button>
    </div>
  `
  switch (observation.kind) {
    case 'loading':
      return html`
        <div className="wk-notice wk-notice--info" role="status" data-testid="task-inspection-loading">
          Task(${id})를 ID로 조회하고 있습니다. 보관함도 확인합니다.
        </div>
      `
    case 'failed':
      return unread(observation.error.message)
    case 'absent':
    case 'unreported':
      return unread(observation.reason)
    case 'value': {
      const found = observation.data
      switch (found.observation) {
        case 'backlog':
        case 'archive':
          return null
        case 'deletion_recorded': {
          const left = found.cleanup === 'required' || Boolean(props.unfinished?.length)
          const ledgerOnly = !left && props.unfinished === null
          const detail = props.cleanupUnconfirmed ? '결과 미확인' : left ? '남음'
            : ledgerOnly ? '원장 확인 · 이 조회에는 복구 사본 결과가 없습니다' : '끝남'
          return html`
            <div className="wk-notice wk-notice--warn" role="status" data-testid="task-deletion-recorded">
              Task(${id})는 삭제되었습니다.
              삭제 요청 ${formatRelativeTime(found.requestedAt)} · 뒤처리 ${detail}${(props.unfinished ?? []).map((reason) => ` · ${reason}`).join('')}
              ${(left || ledgerOnly || props.cleanupUnconfirmed) && props.onFinishCleanup !== null && html`
                <button type="button" className="btn-ghost wk-btn-compact" disabled=${props.busy} onClick=${props.onFinishCleanup}>뒤처리 다시 하기</button>
              `}
            </div>
          `
        }
        case 'not_observed':
          return html`
            <div className="wk-notice wk-notice--warn" role="status" data-testid="task-not-observed">
              Task(${id})는 현재 목록과 보관함 어디에도 없습니다.
            </div>
          `
      }
    }
  }
}
