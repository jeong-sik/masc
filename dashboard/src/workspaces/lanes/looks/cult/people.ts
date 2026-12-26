/** Who needs a place on the floor, and which flow a Keeper belongs to. */

import { MUCH_BACKLOG, type SceneFlow, type SceneKeeper } from '../scene'

/** A Keeper that does nothing and has at least this much waiting stands on the floor with those who work. */
const PILE = 10
/** A wide place starts at `MUCH_BACKLOG` waiting and ends below this, so that a number at the border moves nobody. */
const NOT_MUCH = 13

export const clamp = (low: number, value: number, high: number): number => Math.min(high, Math.max(low, value))
export const sum = (numbers: readonly number[]): number => numbers.reduce((a, b) => a + b, 0)

/** How many letters the widest part of a name has, for places that make room for it. */
export const longestPart = (name: string): number => Math.max(...name.split(/[-_.]/).map((part) => part.length))

export const needsFloor = (k: SceneKeeper): boolean => k.activity === 'turning' || (k.backlog ?? 0) >= PILE

export const isWide = (k: SceneKeeper, was: boolean): boolean => (k.backlog ?? 0) >= (was ? NOT_MUCH : MUCH_BACKLOG)

/** What a flow brought to one Keeper today. A group shares what came to it. Null is not known. */
export interface Reach {
  readonly flow: SceneFlow
  /** `SceneEnd.key` of the module it stands at. */
  readonly end: string
  readonly keeper: string
  readonly n: number | null
  /** The end is this Keeper alone. Of a group nobody can say who of it got how much. */
  readonly own: boolean
}

export function reachesOf(flow: SceneFlow): Reach[] {
  return flow.receivers.flatMap(({ end, delivered }) => end.keepers.map((keeper) => ({ flow, end: end.key, keeper, n: delivered === null ? null : delivered / end.keepers.length, own: end.keepers.length === 1 })))
}

/** Whether wax runs there: something came today, or nobody can say. */
export const runs = ({ n }: Reach): boolean => n === null || n > 0

/** Each Keeper's home: the flow that brought it the most, else the busiest one it sends into. */
export function homesOf(flows: readonly SceneFlow[]): ReadonlyMap<string, SceneFlow> {
  const best = new Map<string, Reach>(), homes = new Map<string, SceneFlow>()
  for (const flow of flows) for (const reach of reachesOf(flow)) {
    const before = best.get(reach.keeper)
    if (runs(reach) && (before === undefined || (reach.n ?? 0) > (before.n ?? 0))) best.set(reach.keeper, reach)
  }
  for (const [keeper, { flow }] of best) homes.set(keeper, flow)
  for (const flow of flows) for (const line of flow.lines) for (const keeper of [...line.from.keepers, ...line.to.keepers]) if (!homes.has(keeper)) homes.set(keeper, flow)
  return homes
}

/** The one module all lines of a flow come from. */
export function sourceOf(flow: SceneFlow): { readonly key: string; readonly title: string; readonly isKeeper: boolean } | null {
  const first = flow.lines[0]?.from
  if (first === undefined || flow.lines.some((l) => l.from.key !== first.key)) return null
  return { key: first.key, title: first.title, isKeeper: first.kind === 'keeper' }
}
