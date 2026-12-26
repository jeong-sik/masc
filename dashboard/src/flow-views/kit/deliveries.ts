import { DAY_SLOTS, type SceneFlow } from '../scene'
import { sumOf, type KnownSum } from './words'

/** A missing flow report contributes uncertainty, even if a different flow reported zero. */
export function deliveriesBySlot(flows: readonly SceneFlow[] | null): readonly (KnownSum | null)[] {
  return Array.from({ length: DAY_SLOTS }, (_, slot) => flows?.length
    ? sumOf(flows.map(flow => flow.day?.[slot] ?? null))
    : null)
}
