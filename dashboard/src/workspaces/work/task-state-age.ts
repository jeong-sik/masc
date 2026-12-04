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
//   started. Its row counts from that start, and so does its place in the order.

import { html } from 'htm/preact'
import { earliestFirst } from '../../lib/earliest-first'
import { formatDuration, readInstantMs } from '../../lib/format-time'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import type { TaskFilterChip, TaskItem } from './types'

const MS_PER_SECOND = 1000

/** The instant the Task's status carries, or null when the row names none. */
export function taskStateSinceMs(task: Pick<TaskItem, 'updatedAt'>): number | null {
  return readInstantMs(task.updatedAt)
}

/** Longest in its state first. A Task with no time comes after those, in the place it had. */
export function orderByLongestInState(tasks: readonly TaskItem[]): readonly TaskItem[] {
  return earliestFirst(tasks, taskStateSinceMs)
}

/** The order of a filter's rows. The two filters that list work in flight
 *  (someone holds it, or it waits for a verdict) read longest first, so the
 *  one most likely stuck is the first row. The others keep the backlog's order. */
export function orderTasksForChip(tasks: readonly TaskItem[], chip: TaskFilterChip): readonly TaskItem[] {
  switch (chip) {
    case 'active':
    case 'awaiting_verify':
      return orderByLongestInState(tasks)
    case 'all':
    case 'todo':
    case 'unlinked':
    case 'done':
    case 'cancelled':
    case 'schedules':
      return tasks
  }
}

type TimedTask = Pick<TaskItem, 'status' | 'updatedAt'>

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
  switch (task.status) {
    case 'Todo':
      return `만든 지 ${elapsed}`
    case 'Claimed':
      return `맡은 지 ${elapsed}`
    case 'InProgress':
      return `시작한 지 ${elapsed}`
    case 'AwaitingVerification':
      return `${elapsed}째 검증 대기`
    case 'Done':
      return `${elapsed} 전 완료`
    case 'Cancelled':
      return `${elapsed} 전 취소`
  }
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
  return html`<span class="wk-row-age tnum" data-testid="task-row-state-age" title=${taskStateAgeText(task, nowMs) ?? undefined}>${elapsed}</span>`
}
