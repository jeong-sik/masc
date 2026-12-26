/** How much of the light stays on while a hand points at something. */

import type { Lighting } from '../kit/lighting'
import type { Thing } from '../look'
import type { SceneFlow } from '../scene'
import type { Plan } from './plan'

export const DIM = 0.12

/** How much of what a flow brought in a half hour is lit. */
export type ShareOf = (flow: string, slot: number) => number

/** A Keeper lights only what came to it, as far as that is known. */
export function sharesOf(plan: Plan, flows: readonly SceneFlow[], shine: Lighting, lit: Thing | null): ShareOf {
  if (shine.whole) return () => 1
  if (lit?.kind !== 'keeper') return (flow) => shine.flow(flow) ? 1 : 0
  const mine = new Map((plan.reach.get(lit.id) ?? []).map((r) => [r.flow.id, r])), days = new Map(flows.map((f) => [f.id, f.day]))
  return (flow, slot) => {
    const reach = mine.get(flow)
    if (reach === undefined || !shine.flow(flow)) return 0
    const part = reach.day?.[slot] ?? null, all = days.get(flow)?.[slot] ?? null
    return part === null || all === null || all === 0 ? (reach.silent ? 0 : 1) : part / all
  }
}
