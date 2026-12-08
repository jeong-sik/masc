/**
 * The Pulse verification loop's reads (`pulse-task-loop-reads.ts`).
 *
 * `Query.taskLoop(window)` is one read per time window, and each answer lives
 * in the Relay store (`core/relay-store-read.ts`). A window is a read of its
 * own, with its own key, so one window going stale says nothing of another.
 * The card reads when it mounts or shows another window; the workspace reads
 * on its refresh button and on a Task change.
 */

import taskLoopQueryNode, {
  type pulseTaskLoopQuery,
  type TaskLoopWindow,
} from '../../__generated__/pulseTaskLoopQuery.graphql'
import { createStoreRead, type StoreRead } from '../../core/relay-store-read'
import type { FetchReason } from '../../core/resource-cache'
import type { TimeWindow } from '../../core/time-window'
import { PULSE_TASK_LOOP_TOPICS } from './pulse-data'

/** How long an answer is taken as current when nothing has invalidated it. */
export const TASK_LOOP_TTL_MS = 60_000

/** Maps the page's time window to the closed GraphQL TaskLoopWindow enum. */
export function taskLoopWindowOf(win: TimeWindow): TaskLoopWindow {
  switch (win) {
    case '24h':
      return 'DAY'
    case '7d':
      return 'WEEK'
    case '30d':
      return 'MONTH'
  }
}

function taskLoopReadFor(win: TimeWindow): StoreRead<pulseTaskLoopQuery> {
  return createStoreRead<pulseTaskLoopQuery>({
    key: `pulse:task-loop:${win}`,
    node: taskLoopQueryNode,
    variables: { window: taskLoopWindowOf(win) },
    ttlMs: TASK_LOOP_TTL_MS,
    topics: [...PULSE_TASK_LOOP_TOPICS],
    retainOnRetryableError: true,
  })
}

const taskLoopReads: Record<TimeWindow, StoreRead<pulseTaskLoopQuery>> = {
  '24h': taskLoopReadFor('24h'),
  '7d': taskLoopReadFor('7d'),
  '30d': taskLoopReadFor('30d'),
}

export function taskLoopReadOf(win: TimeWindow): StoreRead<pulseTaskLoopQuery> {
  return taskLoopReads[win]
}

export function refreshTaskLoop(win: TimeWindow, reason: FetchReason) {
  return taskLoopReadOf(win).refresh(reason)
}

/** A Task change or a cut stream: the answer is stale, read again. */
export function readTaskLoopAfterChange(win: TimeWindow) {
  const read = taskLoopReadOf(win)
  read.invalidate()
  return read.refresh('sse')
}
