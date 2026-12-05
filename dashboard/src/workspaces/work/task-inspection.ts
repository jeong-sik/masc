/**
 * Where the workspace holds a Task that the Tasks list does not show.
 *
 * The list reads the live backlog and leaves out finished rows past its
 * window. The archive pass moves a Task out of the backlog once it has been
 * finished for `task.archive_retention_days`. A link still names such a Task,
 * so the tab asks `GET /api/v1/dashboard/tasks/inspection`, which looks in
 * the backlog first and in the archive second.
 */

import { html } from 'htm/preact'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet } from '../../core/transport'
import { formatRelativeTime, readInstantMs } from '../../lib/format-time'
import { taskTopics } from './task-sources'
import { asNonEmptyString, decodeTaskItem, isRecord, type TaskItem } from './types'

const INSPECTION_SCHEMA = 'masc.task-inspection/v1'

export type TaskInspection =
  | { readonly observation: 'backlog'; readonly task: TaskItem }
  | { readonly observation: 'archive'; readonly task: TaskItem }
  | { readonly observation: 'deletion_recorded'; readonly requestedAt: string; readonly cleanup: 'required' | 'verified' }
  | { readonly observation: 'not_observed' }

/** What OCaml's `String.trim` removes: space, tab, line feed, form feed and
 *  carriage return. The server trims the id it is asked for with it and
 *  answers with the trimmed one. JS `trim` removes more, and for those
 *  characters the server answers for the longer id. */
const SERVER_BLANK_ENDS = /^[ \t\n\f\r]+|[ \t\n\f\r]+$/g

/** Every answer carries both `task` and `deletion`, and the server leaves the
 *  one that does not apply `null`. An answer that fills a field its location
 *  has no use for says two things at once and is refused. */
export function decodeTaskInspection(raw: unknown, taskId: string): TaskInspection {
  const asked = taskId.replace(SERVER_BLANK_ENDS, '')
  if (!isRecord(raw) || raw.schema !== INSPECTION_SCHEMA) {
    throw new Error('태스크 조회 응답 형식이 잘못되었습니다.')
  }
  if (raw.task_id !== asked) {
    throw new Error('태스크 조회 응답이 다른 태스크를 가리킵니다.')
  }
  const observation = raw.observation
  if (observation === 'backlog' || observation === 'archive') {
    const task = decodeTaskItem(raw.task)
    if (task === null || task.id !== asked || raw.deletion !== null) {
      throw new Error('태스크 조회 응답의 태스크를 읽을 수 없습니다.')
    }
    return { observation, task }
  }
  if (observation === 'deletion_recorded') {
    const deletion = isRecord(raw.deletion) ? raw.deletion : null
    const requestedAt = asNonEmptyString(deletion?.requested_at)
    const cleanup = deletion?.cleanup
    if (
      raw.task !== null || requestedAt === null || readInstantMs(requestedAt) === null
      || (cleanup !== 'required' && cleanup !== 'verified')
    ) {
      throw new Error('태스크 조회 응답의 삭제 기록을 읽을 수 없습니다.')
    }
    return { observation, requestedAt, cleanup }
  }
  if (observation === 'not_observed') {
    if (raw.task !== null || raw.deletion !== null) {
      throw new Error('태스크 조회 응답이 없다고 한 태스크의 내용을 함께 보냈습니다.')
    }
    return { observation }
  }
  throw new Error('태스크 조회 응답이 모르는 위치를 말합니다.')
}

export function taskInspectionKey(taskId: string | null): string {
  return 'work:task-inspection:' + JSON.stringify(taskId)
}

/** Shares the list's topics: whatever makes the list stale can also move the
 *  Task this read found. */
export function loadTaskInspection(taskId: string, reason: FetchReason) {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  const key = taskInspectionKey(taskId)
  // An answer this build cannot read, or a refusal, does not change by asking
  // again. Only the reader's own request reads it again.
  const previous = resourceCache.peek<TaskInspection>(key)
  if (reason !== 'manual' && previous?.kind === 'failed' && !previous.retryable) {
    return Promise.resolve(previous)
  }
  return resourceCache.fetch(
    key,
    signal => apiGet(`/api/v1/dashboard/tasks/inspection?task_id=${encodeURIComponent(taskId)}`, {
      signal, decode: raw => decodeTaskInspection(raw, taskId),
    }),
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
}) {
  const { taskId, observation } = props
  const id = html`<span class="mono">${taskId}</span>`
  const unread = (reason: string | undefined) => html`
    <div class="wk-notice wk-notice--err" role="alert" data-testid="task-inspection-failed">
      태스크(${id})가 어디에 있는지 확인하지 못했습니다${reason ? ` · ${reason}` : ''}
      <button type="button" class="btn-ghost wk-btn-compact" onClick=${props.onRetry}>다시 확인</button>
    </div>
  `
  switch (observation.kind) {
    case 'loading':
      return html`
        <div class="wk-notice wk-notice--info" role="status" data-testid="task-inspection-loading">
          목록에 없는 태스크(${id})를 보관함까지 찾는 중…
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
        case 'deletion_recorded':
          return html`
            <div class="wk-notice wk-notice--warn" role="status" data-testid="task-deletion-recorded">
              이 링크가 가리키는 태스크(${id})는 삭제되었습니다.
              삭제 요청 ${formatRelativeTime(found.requestedAt)} · 뒤처리 ${found.cleanup === 'verified' ? '끝남' : '남음'}
            </div>
          `
        case 'not_observed':
          return html`
            <div class="wk-notice wk-notice--warn" role="status" data-testid="task-not-observed">
              이 링크가 가리키는 태스크(${id})는 현재 목록과 보관함 어디에도 없습니다.
            </div>
          `
      }
    }
  }
}
