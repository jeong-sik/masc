/** What went over some cables, read for the scene: the day, the last time, what still waits and what was lost. */

import { newestUndelivered, type PatchbayCable } from '../../../patchbay/patchbay-model'
import { summarizeQueuedRows } from '../../../components/patchbay/patchbay-queued-rows'
import { isUndeliveredFault, undeliveredText } from '../../../lib/patchbay-delivery'
import { eventLabel } from './event-name'
import { DAY_SLOTS, HALF_HOUR_SEC, type DayCounts, type SceneLost, type ScenePassage, type SceneWaiting } from '../../../flow-views/scene'

/** The day a scene shows, and how much of it the flows were read for. */
export interface PassageDay {
  readonly startsAt: number
  /** Unix seconds. The record holds nothing older, and nothing newer was read. Null without such an end. */
  readonly since: number | null
  readonly until: number | null
  /** False when the clock runs on past what was read: how long a row has waited by now is then not known. */
  readonly agesHold: boolean
  /** Null for a flow that is off: what it lost before is over. */
  readonly isThere: ((inJack: string) => boolean) | null
}

/** `slots` in their places of the day. What lies outside the day is left out, so it falls off as the clock moves. */
export function dayCounts(
  { startsAt: dayStartsAt, since, until }: Pick<PassageDay, 'startsAt' | 'since' | 'until'>,
  slots: readonly { readonly startsAt: number; readonly count: number }[],
): DayCounts {
  const counts = Array.from({ length: DAY_SLOTS }, (_, i): number | null => {
    const from = dayStartsAt + i * HALF_HOUR_SEC
    return (since !== null && from + HALF_HOUR_SEC <= since) || (until !== null && from > until) ? null : 0
  })
  for (const { startsAt, count } of slots) {
    const at = (startsAt - dayStartsAt) / HALF_HOUR_SEC
    if (at in counts) counts[at] = (counts[at] ?? 0) + count
  }
  return counts
}

/** Null when the server could not say it for one of the cables: a part never passes for the whole. */
function waitingOver(cables: readonly PatchbayCable[], agesHold: boolean): SceneWaiting | null {
  const known = cables.flatMap((cable) => cable.waiting ?? [])
  if (known.length < cables.length) return null
  const rows = summarizeQueuedRows(known)
  const turns = cables.flatMap((cable) => cable.turns ?? [])
  const unknownTurns = cables.some((cable) => cable.turns === null)
  return {
    count: rows?.count ?? 0,
    oldestAt: agesHold ? rows?.since ?? null : null,
    takenBy: unknownTurns ? null : [...new Set(turns.map((turn) => turn.keeperName))],
  }
}

/** `isThere` tells whether the module a cable leads to is there now: the record speaks of the time of the event. */
function lostOver(cables: readonly PatchbayCable[], isThere: (inJack: string) => boolean): SceneLost | null {
  let newest: SceneLost | null = null
  for (const cable of cables) {
    for (const { reason, lastAt } of newestUndelivered(cable) ?? []) {
      if (!isUndeliveredFault(reason) || (newest !== null && newest.at >= lastAt)) continue
      const back = reason === 'keeper_absent' && isThere(cable.toJack)
      newest = { at: lastAt, what: eventLabel(cable.fromJack), why: back ? '그때는 없던 Keeper' : undeliveredText(reason) }
    }
  }
  return newest
}

function deliveriesOver(cables: readonly PatchbayCable[], day: PassageDay): DayCounts | null {
  const known = cables.flatMap((cable) => (cable.recentDeliveries ? [cable.recentDeliveries] : []))
  if (known.length < cables.length) return null
  return dayCounts(day, known.flat().map((slot) => ({ startsAt: slot.startsAt, count: slot.deliveredCount })))
}

/** The sum of the half hours that were counted. Null when none was. */
function sumOf(day: DayCounts | null): number | null {
  const counted = day?.filter((count) => count !== null) ?? []
  return counted.length === 0 ? null : counted.reduce((sum, count) => sum + count, 0)
}

export function passageOver(cables: readonly PatchbayCable[], over: PassageDay): ScenePassage {
  const day = deliveriesOver(cables, over)
  const times = over.agesHold ? cables.flatMap((cable) => cable.lastFiredAt ?? []) : []
  return {
    day,
    delivered: sumOf(day),
    lastAt: times.length === 0 ? null : Math.max(...times),
    waiting: waitingOver(cables, over.agesHold),
    lost: over.isThere === null ? null : lostOver(cables, over.isThere),
  }
}
