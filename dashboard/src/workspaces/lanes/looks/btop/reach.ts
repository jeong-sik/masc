/** Which Keeper a flow reaches, and with how much. */

import { directKeeper, type LanesScene, type SceneFlow, type SceneWaiting } from '../scene'

export interface Reach {
  readonly flow: SceneFlow
  /** `SceneEnd.key` of the module it stands in. */
  readonly end: string
  readonly personal: boolean
  /** What came there in the last day. Null when it is not known. */
  readonly count: number | null
  readonly day: SceneFlow['day']
  /** Nothing came. */
  readonly silent: boolean
  readonly waiting: SceneWaiting | null
}

/** In the order of `flows`. */
export function reachOf(flows: readonly SceneFlow[]): ReadonlyMap<string, readonly Reach[]> {
  const found = new Map<string, Reach[]>()
  for (const flow of flows) for (const { end, delivered, day, waiting } of flow.receivers) for (const keeper of end.keepers) {
    const list = found.get(keeper) ?? []
    const personal = directKeeper(end) === keeper
    list.push({ flow, end: end.key, personal, count: personal ? delivered : null, day: personal ? day : null,
      silent: delivered === 0, waiting: personal ? waiting : null })
    found.set(keeper, list)
  }
  return found
}

const SAME_WEIGHT = 1.2
const TOO_MANY_TO_PAIR = 24
/** A flow comes at most so many places before its own, or the list would no longer be read by size. */
const MOST_AHEAD = 4

/** How much weight each flow has on the stage. It keeps the old one until the new differs by a fifth, so that no row moves for one more delivery. */
export function weigh(flows: readonly SceneFlow[], held: ReadonlyMap<string, number>): ReadonlyMap<string, number> {
  return new Map(flows.map(({ id, delivered }) => {
    const now = delivered ?? 0, was = held.get(id)
    const same = was !== undefined && (now === was || (now > 0 && was > 0 && Math.max(now, was) / Math.min(now, was) < SAME_WEIGHT))
    return [id, same ? was : now]
  }))
}

/** Busiest first, but right after a flow come the smaller ones that lead to the same Keeper, so that their lines run together. */
export function inOrder(flows: readonly SceneFlow[], weights: ReadonlyMap<string, number>): readonly SceneFlow[] {
  const left = [...flows].sort((a, b) => (weights.get(b.id) ?? 0) - (weights.get(a.id) ?? 0) || a.id.localeCompare(b.id))
  if (left.length > TOO_MANY_TO_PAIR) return left
  const keepersOf = (flow: SceneFlow) => new Set(flow.receivers.flatMap((r) => r.delivered === 0 ? [] : r.end.keepers))
  const order: SceneFlow[] = []
  for (let first = left.shift(); first !== undefined; first = left.shift()) {
    const at = order.push(first)
    const mine = keepersOf(first)
    for (const [ahead, other] of [...left].entries()) if (ahead - (order.length - at) < MOST_AHEAD && [...keepersOf(other)].some((k) => mine.has(k))) { order.push(other); left.splice(left.indexOf(other), 1) }
  }
  return order
}

export const flowsOf = (scene: LanesScene): readonly SceneFlow[] => scene.flows ?? []
