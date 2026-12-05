// The queue's row for rejections nobody has answered.
//
// A rejected Task is InProgress again. The backlog holds the rejection until
// the Task is submitted again, completed, cancelled, deleted or put back to
// Todo, and the scorecard counts those it holds. The queue showed none of
// this: a Task rejected a month ago and never touched since was one more
// Task in progress.
//
// One row for all of them, not one each: the count and the oldest are what
// the scorecard carries. The row opens Work > Tasks on its 「반려됨」 filter,
// which lists those Tasks, the longest rejected first.
//
// The row is `info`. A rejection is the producer's to answer and most are
// answered without anyone looking, so the row asks nobody for a decision: it
// sits under the rows that do, and its clock says how long the oldest has
// waited.

import { readInstantMs } from '../../lib/format-time'
import type { PulseAttentionItem, PulseShellSnapshot } from './types'

const REJECTED_TASKS_ROUTE = '/work/tasks?view=rejected'
const MS_PER_SECOND = 1000

type RejectionCounts = Pick<PulseShellSnapshot['scorecard'], 'unanswered_rejections' | 'oldest_unanswered_rejection_at'>

/** How many rejections nobody has answered, or null when the scorecard did
 *  not say: the field is absent or is not a count. */
export function unansweredRejectionCount(scorecard: RejectionCounts): number | null {
  const count = scorecard.unanswered_rejections
  return count !== null && Number.isInteger(count) && count >= 0 ? count : null
}

/** The row, or none when the scorecard counts no unanswered rejection or did
 *  not say. The row's time is the oldest rejection's, so the queue's clock
 *  says how long the longest has waited. */
export function buildUnansweredRejectionRows(scorecard: RejectionCounts | null): readonly PulseAttentionItem[] {
  if (scorecard === null) return []
  const count = unansweredRejectionCount(scorecard)
  if (count === null || count === 0) return []
  const oldestAt = scorecard.oldest_unanswered_rejection_at
  const oldestMs = readInstantMs(oldestAt)
  return [
    {
      id: 'unanswered_rejections',
      kind: 'unanswered_rejection',
      severity: 'info',
      keeper: null,
      title: `답 없는 반려 · Task ${count}개`,
      detail: '반려된 뒤 다시 제출되지 않은 Task',
      sinceSec: oldestMs === null ? null : oldestMs / MS_PER_SECOND,
      expiresAtSec: null,
      route: REJECTED_TASKS_ROUTE,
      raw: { unanswered_rejections: count, oldest_unanswered_rejection_at: oldestAt },
    },
  ]
}
