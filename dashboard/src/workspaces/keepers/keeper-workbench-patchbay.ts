/** Projection of the saved routes shown in one workbench slot. */
import { parseModuleAddr, receiverOf, senderOf, type ParsedModuleAddr } from '../../lib/patchbay-address'
import { isUndeliveredFault, undeliveredText } from '../../lib/patchbay-delivery'
import {
  newestUndelivered, reaches,
  type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'

interface VisibleCable {
  readonly cable: PatchbayCable
  readonly faults: readonly string[] | null
}

interface VisiblePatch {
  readonly patch: PatchbayPatch
  readonly cables: readonly VisibleCable[]
}

/** Membership in the source group is independent of a restriction on the receiving group.
 * A route describes the whole cable. It does not say which member owns a queued row. */
function keeperScope(snapshot: PatchbaySnapshot, name: string) {
  const groups = new Map(snapshot.groups.map(group => [
    group.id, group.members.some(member => member.name === name),
  ]))

  return (patch: PatchbayPatch) => {
    const walks = new Set(patch.walks.filter(walk => walk.keeper === name).map(walk => walk.id))
    const touches = (end: ParsedModuleAddr | null): boolean | undefined => {
      if (end === null) return undefined
      switch (end.kind) {
        case 'keeper': return end.name === name
        case 'group': return groups.get(end.id)
        case 'walk': return walks.has(end.id)
        default: return false
      }
    }
    const side = patch.outsideText?.some(rule => rule.keeper === name)
      || patch.selfRunningLoop?.some(step => step.keeperName === name)
      || walks.size > 0
      || patch.mounted?.some(address => touches(parseModuleAddr(address)))
      || patch.bays?.some(bay => bay.modules.some(address => touches(parseModuleAddr(address))))
    const includes = (cable: PatchbayCable): boolean | undefined => {
      if (cable.turns?.some(turn => turn.keeperName === name)
        || (cable.review != null && walks.has(cable.review))) return true
      const from = touches(senderOf(cable.fromJack))
      const target = receiverOf(cable.toJack)
      const to = target?.kind === 'group' && !reaches(cable, name) ? false : touches(target)
      if (from || to) return true
      if (from === undefined || to === undefined || cable.turns == null) return undefined
      return false
    }
    return { side, includes }
  }
}

export function monitorPatchbay(snapshot: PatchbaySnapshot, keeper: string | null) {
  const scope = keeper === null ? null : keeperScope(snapshot, keeper)
  const patches: VisiblePatch[] = []
  let enabledPatches = 0
  let totalCables = 0
  let unresolvedRoutes = 0
  let countedQueues = 0
  let waitingRows = 0
  let readRecords = 0
  let faultCables = 0
  let selfLoops = 0

  for (const patch of snapshot.patches) {
    const related = scope?.(patch)
    const cables: VisibleCable[] = []
    for (const cable of patch.cables) {
      if (related) {
        const included = related.includes(cable)
        if (included === undefined) unresolvedRoutes += 1
        if (!included) continue
      }

      totalCables += 1
      if (cable.waiting != null) {
        waitingRows += cable.waiting.rowCount
        countedQueues += 1
      }
      const newest = cable.undelivered === undefined ? null : newestUndelivered(cable)
      const faults = newest === null ? null : newest
        .filter(entry => isUndeliveredFault(entry.reason))
        .map(entry => undeliveredText(entry.reason))
      if (faults !== null) {
        readRecords += 1
        if (faults.length > 0) faultCables += 1
      }
      cables.push({ cable, faults })
    }

    if (related && !related.side && cables.length === 0) continue
    patches.push({ patch, cables })
    if (patch.enabled) enabledPatches += 1
    if (patch.selfRunningLoop && patch.selfRunningLoop.length > 0) selfLoops += 1
  }

  // Configuration problems are workspace-wide. A refused file has no
  // parsed graph that could safely narrow it to a Keeper.
  const configIssues = snapshot.refusedPatches.length + snapshot.refusedGroups.length
    + snapshot.unresolvedKeepers.length + snapshot.shutGuestPaths.length

  return {
    patches, enabledPatches, totalCables, countedQueues, waitingRows, readRecords, faultCables,
    selfLoops, unresolvedRoutes, configIssues,
  }
}
