/**
 * Where the rows a patch's cables added to Keeper queues, and a queue still holds, belong on a flow row of
 * `Lanes → 목록`.
 *
 * The server counts the rows for each saved cable (`PatchbayCable.waiting`), and the cable's receiving jack
 * names a module: a Keeper, or the group whose member took the row. A station of the flow row and a cable's
 * rows meet on that module. Rows of a cable whose jack names no such module are kept apart, so the flow row
 * can still say them.
 */

import { moduleAddrKey, type ParsedModuleAddr } from '../../lib/patchbay-address'
import { parseInJack, type PatchbayCableWaiting, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { queuedRowsText, summarizeQueuedRows, type QueuedRowsSummary } from '../../components/patchbay/patchbay-queued-rows'

/** Rows the patch's cables added that a Keeper's queue still holds, read as one. */
export interface FlowQueued extends QueuedRowsSummary {
  /** `큐에 남은 사건 2건 · 3시간 전부터`. */
  readonly word: string
}

/** The module a cable's row ends at is a Keeper or a group. A cable's rows and a station meet on this key. */
export function receiverKey(addr: ParsedModuleAddr): string | null {
  switch (addr.kind) {
    case 'keeper':
    case 'group':
      return moduleAddrKey(addr)
    case 'fusion':
    case 'goal':
    case 'addon':
    case 'domain':
    case 'utility':
    case 'tool':
    case 'schedule':
    case 'walk':
      return null
  }
}

export function flowQueued(waiting: readonly PatchbayCableWaiting[], nowSec: number): FlowQueued | null {
  const summary = summarizeQueuedRows(waiting)
  return summary === null ? null : { ...summary, word: queuedRowsText(summary, nowSec) }
}

/**
 * The patch's waiting rows by the module that receives them. Rows of a cable whose receiving jack does not
 * name a Keeper or a group are `unplaced`. A cable the server gave no count for adds nothing: the list says
 * apart why a count is missing (`FlowList.passageReadError`, `FlowList.unreadQueues`).
 */
export function queuedByReceiver(patch: PatchbayPatch): {
  readonly byReceiver: ReadonlyMap<string, readonly PatchbayCableWaiting[]>
  readonly unplaced: readonly PatchbayCableWaiting[]
} {
  const byReceiver = new Map<string, PatchbayCableWaiting[]>()
  const unplaced: PatchbayCableWaiting[] = []
  for (const cable of patch.cables) {
    const waiting = cable.waiting
    if (waiting === undefined || waiting === null || waiting.rowCount === 0) continue
    const target = parseInJack(cable.toJack)
    const key = target === null ? null : receiverKey(target.target)
    if (key === null) {
      unplaced.push(waiting)
      continue
    }
    byReceiver.set(key, [...(byReceiver.get(key) ?? []), waiting])
  }
  return { byReceiver, unplaced }
}
