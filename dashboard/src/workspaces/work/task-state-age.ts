// How long a Task has been in the state it is in, and the order that puts
// the longest first.
//
// A Tasks row said the status and not since when. A Task that had waited a
// day for its verdict sat among those submitted a minute ago, in the order
// the backlog lists them, and the wait showed only after opening the Task.
//
// The server's `updated_at` is the time the Task's current status carries:
// when it was claimed, started, submitted, completed or cancelled. Two
// statuses carry a time earlier than the Task's last change:
// - Todo carries none and reads as the creation, also after a release has put
//   the Task back. Its row says "만든 지", not how long it has been unassigned.
// - A Task sent back by a rejection is InProgress with the time it was first
//   started. While the rejection is unanswered the row carries it, and the row
//   counts from the rejection: that is when the Task came to wait on its
//   producer again. So does its place in the order.

import { html } from '../../lib/html'
import { TASK_STATUS_COPY } from '../../lib/copy'
import { earliestFirst } from '../../lib/earliest-first'
import { formatDuration, readInstantMs } from '../../lib/format-time'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import type { TaskFilterChip, TaskItem } from './types'

const MS_PER_SECOND = 1000
const UNREADABLE_REJECTION_TITLE = '반려된 시각이나 전달 여부를 읽지 못했습니다'

/** The instant the Task's state began: the unanswered rejection's when the row
 *  carries one, else the instant its status carries. Null when the row names
 *  none, and for a rejection whose time did not read: the time the status
 *  carries is from before the rejection. */
export function taskStateSinceMs(task: Pick<TaskItem, 'updatedAt' | 'unansweredRejection'>): number | null {
  const rejection = task.unansweredRejection
  if (rejection === null) return readInstantMs(task.updatedAt)
  return rejection.kind === 'read' ? rejection.committedAtMs : null
}

/** Longest in its state first. A Task with no time comes after those, in the place it had. */
export function orderByLongestInState(tasks: readonly TaskItem[]): readonly TaskItem[] {
  return earliestFirst(tasks, taskStateSinceMs)
}

/** The order of a filter's rows. The filters that list work in flight
 *  (someone holds it, it was rejected and nobody answered, or it waits for a
 *  verdict) read longest first, so the one most likely stuck is the first
 *  row. The others keep the backlog's order. */
export function orderTasksForChip(tasks: readonly TaskItem[], chip: TaskFilterChip): readonly TaskItem[] {
  switch (chip) {
    case 'active':
    case 'rejected':
    case 'awaiting_verify':
      return orderByLongestInState(tasks)
    case 'all':
    case 'todo':
    case 'unlinked':
    case 'done':
    case 'cancelled':
      return tasks
  }
}

type TimedTask = Pick<TaskItem, 'status' | 'updatedAt' | 'unansweredRejection'>

/** The Task's time in its state at `nowMs`, or null for a Task with no time.
 *  A clock that reads earlier than the Task's time gives zero. */
function taskStateElapsed(task: TimedTask, nowMs: number): string | null {
  const since = taskStateSinceMs(task)
  return since === null ? null : formatDuration(Math.max(0, (nowMs - since) / MS_PER_SECOND))
}

/** The sentence for the Task's time in its state, or null for a Task with no time. */
export function taskStateAgeText(task: TimedTask, nowMs: number): string | null {
  const elapsed = taskStateElapsed(task, nowMs)
  if (elapsed === null) return null
  const rejection = task.unansweredRejection
  if (rejection !== null && rejection.kind === 'read') {
    return rejection.delivery === 'delivered'
      ? `반려된 지 ${elapsed} · 재제출 없음`
      : `반려된 지 ${elapsed} · 아직 전달 안 됨`
  }
  switch (task.status) {
    case 'Todo':
      return `만든 지 ${elapsed}`
    case 'Claimed':
      return `${TASK_STATUS_COPY.Claimed.ko}된 지 ${elapsed}`
    case 'InProgress':
      return `${TASK_STATUS_COPY.InProgress.ko} ${elapsed}`
    case 'AwaitingVerification':
      return `${elapsed}째 ${TASK_STATUS_COPY.AwaitingVerification.ko}`
    case 'Done':
      return `${elapsed} 전 ${TASK_STATUS_COPY.Done.ko}`
    case 'Cancelled':
      return `${elapsed} 전 ${TASK_STATUS_COPY.Cancelled.ko}`
  }
}

/** The badge of a Task whose rejection nobody has answered. A rejected Task
 *  is InProgress again, and its status badge alone reads as work under way.
 *  The tooltip says so when the rejection's time or delivery did not read. */
export function TaskRejectionBadge({ task }: { readonly task: Pick<TaskItem, 'unansweredRejection'> }) {
  const rejection = task.unansweredRejection
  if (rejection === null) return null
  const title = rejection.kind === 'unreadable' ? UNREADABLE_REJECTION_TITLE : undefined
  return html`<span className="wk-badge wk-badge--err" data-testid="task-row-rejected" title=${title}>반려됨</span>`
}

/** A Task row's time in its state, kept current by the shared 5 s clock.
 *  Only this element is drawn again on a tick, not the list.
 *
 *  It sits beside the status badge and shows the duration alone: the badge
 *  names the state, and the sentence is the tooltip. On the row's second line
 *  it took the room of the assignee's name at the default list width. */
export function TaskStateAge({ task }: { readonly task: TimedTask }) {
  useNowSecondsTicker()
  const nowMs = nowSecondsSignal.value * MS_PER_SECOND
  const elapsed = taskStateElapsed(task, nowMs)
  if (elapsed === null) return null
  return html`<span className="wk-row-age tnum" data-testid="task-row-state-age" title=${taskStateAgeText(task, nowMs) ?? undefined}>${elapsed}</span>`
}
