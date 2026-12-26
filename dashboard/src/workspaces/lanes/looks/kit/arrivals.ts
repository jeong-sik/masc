/** What was delivered between two scenes, for a look that shows it on its way. */

import { HALF_HOUR_SEC, type LanesScene, type ScenePassage } from '../scene'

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
    const then = before.day[i + later]
    // A half hour the first day did not reach had nothing in it. One it could not count (null) says nothing.
    if (now !== null && then !== null) sum += Math.max(0, now - (then ?? 0))
  }
  return sum
}

/** A flow or a receiver that was not there before brings nothing: its day is old. */
export function arrivals(before: LanesScene | null, after: LanesScene): readonly Arrival[] {
  if (before === null || before.flows === after.flows) return []
  const later = Math.round((after.dayStartsAt - before.dayStartsAt) / HALF_HOUR_SEC)
  const flows = new Map(before.flows?.map((f) => [f.id, f]))
  return (after.flows ?? []).flatMap((flow) => {
    const old = new Map(flows.get(flow.id)?.receivers.map((r) => [r.end.key, r]))
    return flow.receivers.flatMap((r) => {
      const was = old.get(r.end.key), count = was === undefined ? 0 : added(was, r, later)
      return count === 0 ? [] : [{ flow: flow.id, end: r.end.key, count }]
    })
  })
}
