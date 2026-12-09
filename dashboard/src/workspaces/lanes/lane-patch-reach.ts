/**
 * Where `Lanes -> 목록` and `Lanes -> 패치베이` meet.
 *
 * The list draws the work that runs now as lane cards; the patchbay says whom an event wakes. A patch
 * touches a lane when one of its cable ends or mounted modules is exactly a module of that lane:
 * `keeper:<k>` for a Keeper of the card, `group:<g>` for a group of the card, or `addon:<run>/<inst>`
 * for an Add-on module the card draws (its run and its installation). Addresses are compared after the
 * patchbay parsers read them, so no part of a name ever matches another name.
 */

import type { WorkflowLaneCard } from './lanes-model'
import {
  parseInJack,
  parseModuleAddr,
  parseOutJack,
  type ParsedModuleAddr,
  type PatchbayCable,
} from './patchbay-model'

/**
 * An Add-on module as both screens name it. The rack's `runId` and `installationId` (the declaration id)
 * are the `<run>` and `<inst>` of the patchbay address `addon:<run>/<inst>`.
 */
export interface LaneAddonModule {
  readonly runId: string
  readonly installationId: string
}

/** A lane card as the patchbay sees it: the card to open and the modules that belong to it. */
export interface LaneReach {
  readonly laneId: string
  readonly title: string
  readonly keeperNames: readonly string[]
  readonly groups: readonly string[]
  readonly addonModules: readonly LaneAddonModule[]
}

/** What the touch test reads of a patch: the two ends of each cable and the mounted modules. */
export interface PatchReachFields {
  readonly cables: readonly Pick<PatchbayCable, 'fromJack' | 'toJack'>[]
  readonly mounted?: readonly string[]
}

export function laneReachOf(card: WorkflowLaneCard): LaneReach {
  const addonModules: LaneAddonModule[] = []
  for (const module of card.modules) {
    // A module with no run or no installation has no patchbay address.
    if (module.runId !== null && module.installationId !== null) {
      addonModules.push({ runId: module.runId, installationId: module.installationId })
    }
  }
  return {
    laneId: card.id,
    title: card.title,
    keeperNames: card.keepers.map((k) => k.name),
    groups: card.groups,
    addonModules,
  }
}

/** Every module the patch names: the owner of each cable's source, the target of each cable's sink, each mounted module. */
function patchModuleAddresses(patch: PatchReachFields): readonly ParsedModuleAddr[] {
  const out: ParsedModuleAddr[] = []
  for (const cable of patch.cables) {
    const from = parseOutJack(cable.fromJack)
    if (from !== null) out.push(from.owner)
    const to = parseInJack(cable.toJack)
    if (to !== null) out.push(to.target)
  }
  for (const raw of patch.mounted ?? []) {
    const addr = parseModuleAddr(raw)
    if (addr !== null) out.push(addr)
  }
  return out
}

export function patchTouchesLane(patch: PatchReachFields, lane: Omit<LaneReach, 'laneId' | 'title'>): boolean {
  const keepers = new Set(lane.keeperNames)
  const groups = new Set(lane.groups)
  return patchModuleAddresses(patch).some((addr) => {
    switch (addr.kind) {
      case 'keeper':
        return keepers.has(addr.name)
      case 'group':
        return groups.has(addr.id)
      case 'addon':
        return lane.addonModules.some(
          (module) => module.runId === addr.runId && module.installationId === addr.installationId,
        )
      case 'domain':
      case 'utility':
      case 'tool':
        return false
    }
  })
}

/** The patches that touch the lane, in the order the patch list holds them. */
export function patchesTouchingLane<P extends PatchReachFields>(
  patches: readonly P[],
  lane: Omit<LaneReach, 'laneId' | 'title'>,
): readonly P[] {
  return patches.filter((patch) => patchTouchesLane(patch, lane))
}

/** The lanes the patch touches, in the order the list draws them. */
export function lanesTouchedByPatch(patch: PatchReachFields, lanes: readonly LaneReach[]): readonly LaneReach[] {
  return lanes.filter((lane) => patchTouchesLane(patch, lane))
}
