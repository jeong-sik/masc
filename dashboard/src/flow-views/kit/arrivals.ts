/** What was delivered between two scenes, for a look that shows it on its way. */

import { DAY_SLOTS, HALF_HOUR_SEC, type FlowScene, type ScenePassage } from '../scene'

export interface Arrival {
  readonly flow: string
  /** `SceneEnd.key` of the receiver. */
  readonly end: string
  readonly count: number
}

/** `later` is by how many half hours the second day starts after the first. */
function added(before: ScenePassage, after: ScenePassage, later: number): number {
  if (before.day === null || after.day === null) return 0
  let sum = 0
  for (const [i, now] of after.day.entries()) {
    // A slot strictly after the first window starts at zero. A missing or
    // unread slot within the overlap supplies no baseline.
    const then = i + later >= DAY_SLOTS ? 0 : before.day[i + later]
    if (now !== null && then != null) sum += Math.max(0, now - then)
  }
  return sum
}

/** A flow or a receiver that was not there before brings nothing: its day is old. */
export function arrivals(before: FlowScene | null, after: FlowScene): readonly Arrival[] {
  if (before === null || before.flows === after.flows) return []
  const later = (after.dayStartsAt - before.dayStartsAt) / HALF_HOUR_SEC
  if (!Number.isInteger(later) || later < 0) return []
  const flows = new Map(before.flows?.map((f) => [f.id, f]))
  return (after.flows ?? []).flatMap((flow) => {
    const old = new Map(flows.get(flow.id)?.receivers.map((r) => [r.end.key, r]))
    return flow.receivers.flatMap((r) => {
      const was = old.get(r.end.key)
      if (was === undefined || was.cableIds?.length !== r.cableIds?.length
        || was.cableIds?.some((id, i) => id !== r.cableIds?.[i])) return []
      const count = added(was, r, later)
      return count === 0 ? [] : [{ flow: flow.id, end: r.end.key, count }]
    })
  })
}
