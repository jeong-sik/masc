/**
 * The rows a cable added to a Keeper's queue that the queue still holds.
 *
 * A cable hands a Keeper an event as a row of the Keeper's queue. The passage record says which cable added a
 * row, and the queue says whether it still holds it. The server reads both at the time of the call: it counts
 * the rows for each saved cable (`PatchbayCable.waiting`), and a cable's log marks its own lines
 * (`CablePassageLine.inQueue`). Nothing is stored.
 * A row stays in the queue until the turn that took it ends, so a row a running turn is reading is counted too.
 */

import { formatRelativeTimeKo, type PatchbayCableWaiting } from './patchbay-model'

/** Several cables' rows read as one. */
export interface QueuedRowsSummary {
  readonly count: number
  /** Unix seconds: when the longest-waiting row entered its Keeper's queue. Null when the server kept no time. */
  readonly since: number | null
}

/** Null when no row waits. */
export function summarizeQueuedRows(waiting: readonly PatchbayCableWaiting[]): QueuedRowsSummary | null {
  const count = waiting.reduce((sum, one) => sum + one.rowCount, 0)
  if (count === 0) return null
  const times = waiting.map((one) => one.oldestAt).filter((at): at is number => at !== null)
  return { count, since: times.length === 0 ? null : Math.min(...times) }
}

/**
 * The queue lets go of a row only when the turn that took it ends. So "in the queue" covers a row no turn has
 * taken and a row a running turn is reading, and the words here are true of both.
 */
const UNTIL_TURN_ENDS = '턴이 끝나야 그 턴이 받은 사건이 대기열에서 빠집니다.'

export const QUEUED_ROWS_TEXT = {
  inQueue: 'Keeper 대기열에 남음',
  untilTurnEnds: UNTIL_TURN_ENDS,
  hint: `케이블이 전한 사건이 Keeper 대기열에 남아 있습니다. ${UNTIL_TURN_ENDS}`,
} as const

/** `큐에 남은 사건 2건 · 3시간 전부터`, said beside the module that receives the rows. */
export function queuedRowsText(summary: QueuedRowsSummary, nowSec: number): string {
  const since = formatRelativeTimeKo(summary.since, nowSec)
  return `대기열에 남은 사건 ${summary.count}건${since === null ? '' : ` · ${since}부터`}`
}

/** The log shows only its newest lines; an older line of the cable can still have a row in a queue. */
export function queuedBeyondLogText(count: number): string {
  return `기록에 보이지 않는 사건 ${count}건도 Keeper 대기열에 남아 있습니다.`
}

/** Rows whose receiving module is not drawn on a stage of the flow row. */
export function queuedElsewhereText(word: string): string {
  return `단계에 없는 모듈 · ${word}`
}

/** Says whose queue could not be read, so a missing mark is not read as "taken". */
export function unreadQueuesText(keeperNames: readonly string[]): string {
  return `대기열을 읽지 못한 Keeper가 있어 대기열에 남은 사건이 빠졌을 수 있습니다: ${keeperNames.join(', ')}`
}
