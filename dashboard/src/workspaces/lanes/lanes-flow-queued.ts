/**
 * Where the cable wakes a Keeper has not taken yet belong on a flow row of `Lanes → 목록`.
 *
 * A queued wake names its patch and its cable (`Query.patchbayQueuedWakes`), and the cable's receiving jack
 * names a module: a Keeper, or the group whose member was woken. A station of the row and a queued wake meet
 * on that module. A wake whose cable or jack names no such module is kept apart, so the row can still say it.
 */

import {
  parseInJack,
  type ParsedModuleAddr,
  type PatchbayPatch,
  type PatchbayQueuedWake,
  type PatchbayQueuedWakesRead,
} from './patchbay-model'
import { queuedWakesText, summarizeQueuedWakes, type QueuedWakeSummary } from './patchbay-queued-wakes'

/** Wakes the patch's cables sent that the receiving Keeper has not taken yet, read as one. */
export interface FlowQueued extends QueuedWakeSummary {
  /** `큐에 남은 깨움 2건 · 3시간 전부터`. */
  readonly word: string
}

/** The module a wake cable ends at is a Keeper or a group. A queued wake and a station meet on this key. */
export function receiverKey(addr: ParsedModuleAddr): string | null {
  switch (addr.kind) {
    case 'keeper':
      return `keeper:${addr.name}`
    case 'group':
      return `group:${addr.id}`
    case 'fusion':
    case 'goal':
    case 'addon':
    case 'domain':
    case 'utility':
    case 'tool':
    case 'schedule':
      return null
  }
}

function queuedWakesOfPatch(read: PatchbayQueuedWakesRead | undefined, patchId: string): readonly PatchbayQueuedWake[] {
  if (read === undefined) return []
  switch (read.kind) {
    case 'queued':
      return read.wakes.filter((wake) => wake.patchId === patchId)
    case 'unreadable':
    case 'failed':
      return []
  }
}

export function flowQueued(wakes: readonly PatchbayQueuedWake[], nowSec: number): FlowQueued | null {
  const summary = summarizeQueuedWakes(wakes)
  return summary === null ? null : { ...summary, word: queuedWakesText(summary, nowSec) }
}

/**
 * The patch's queued wakes by the module that receives them. A wake names its cable, and the cable's
 * receiving jack names the module. A wake whose cable or jack does not say one is `unplaced`.
 */
export function queuedByReceiver(patch: PatchbayPatch, read: PatchbayQueuedWakesRead | undefined): {
  readonly byReceiver: ReadonlyMap<string, readonly PatchbayQueuedWake[]>
  readonly unplaced: readonly PatchbayQueuedWake[]
} {
  const cableById = new Map(patch.cables.map((cable) => [cable.id, cable]))
  const byReceiver = new Map<string, PatchbayQueuedWake[]>()
  const unplaced: PatchbayQueuedWake[] = []
  for (const wake of queuedWakesOfPatch(read, patch.id)) {
    const cable = cableById.get(wake.cableId)
    const target = cable === undefined ? null : parseInJack(cable.toJack)
    const key = target === null ? null : receiverKey(target.target)
    if (key === null) {
      unplaced.push(wake)
      continue
    }
    byReceiver.set(key, [...(byReceiver.get(key) ?? []), wake])
  }
  return { byReceiver, unplaced }
}

/** Why the queued wakes could not be read; null when they were read or the reader did not ask. */
export function queuedErrorOf(read: PatchbayQueuedWakesRead | undefined): string | null {
  if (read === undefined) return null
  switch (read.kind) {
    case 'queued':
      return null
    case 'unreadable':
      return read.detail
    case 'failed':
      return read.message
  }
}

/** The Keepers whose queue the server could not read. */
export function unreadQueuesOf(read: PatchbayQueuedWakesRead | undefined): readonly string[] {
  if (read === undefined) return []
  switch (read.kind) {
    case 'queued':
      return read.unreadQueues.map((queue) => queue.keeperName)
    case 'unreadable':
    case 'failed':
      return []
  }
}
