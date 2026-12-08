/**
 * The Pulse verification loop's reads (`pulse-task-loop-reads.ts`).
 *
 * `Query.taskLoop(window)` is one read per time window, and each answer lives
 * in the Relay store (`core/relay-store-read.ts`). A window is a read of its
 * own, with its own key, so one window going stale says nothing of another.
 * The card reads when it mounts or shows another window; the workspace reads
 * on its refresh button and on a Task change.
 */

import { getSingularSelector, type Environment } from 'relay-runtime'
import taskLoopQueryNode, {
  type pulseTaskLoopQuery,
  type TaskLoopWindow,
} from '../../__generated__/pulseTaskLoopQuery.graphql'
import taskLoopResultFragmentNode from '../../__generated__/pulseTaskLoopResult_result.graphql'
import { createStoreRead, type StoreRead } from '../../core/relay-store-read'
import type { FetchReason } from '../../core/resource-cache'
import type { TimeWindow } from '../../core/time-window'
import type { ApiError } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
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

/**
 * An answer the card cannot draw is in the store, but it is recorded as a
 * failed read so the next opening reads again where a good answer would be
 * kept for its TTL: one that says the event log could not be read, and one
 * whose union member this build does not know. The generated type names such
 * a member '%other', but at run time it comes under its own name, so the
 * members this build knows are named and the rest is taken as unknown.
 */
function unreadableTaskLoop(
  environment: Environment,
  response: pulseTaskLoopQuery['response'],
): ApiError | null {
  const result: unknown = environment.lookup(
    getSingularSelector(taskLoopResultFragmentNode, response.taskLoop),
  ).data
  if (!isRecord(result)) {
    return {
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: '검증 루프 응답 형식이 잘못되었습니다.',
      retryable: false,
    }
  }
  switch (result.__typename) {
    case 'TaskLoopSnapshot':
      return null
    case 'TaskLoopUnreadable': {
      const reason = typeof result.error === 'string' && result.error !== '' ? result.error : '이유 없음'
      return {
        kind: 'decode',
        status: 200,
        code: 'task_loop_unreadable',
        message: `이벤트 기록을 읽지 못했습니다: ${reason}`,
        retryable: false,
      }
    }
    default:
      return {
        kind: 'decode',
        status: 200,
        code: 'invalid_task_loop_union',
        message: '검증 루프 응답의 __typename 값을 확인할 수 없습니다.',
        retryable: false,
      }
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
    unreadable: unreadableTaskLoop,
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
