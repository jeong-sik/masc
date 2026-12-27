/**
 * Which modules the rack draws in each of its two modes.
 *
 * In 보기 the rack draws only the modules the patch's cables name at either end: a patch with
 * three cables shows its three ends, not every module the workspace has installed. In 편집 the
 * rack draws every module so a cable can go anywhere, and marks the ones the patch does not use.
 */

import { parseModuleAddr } from '../../lib/patchbay-address'
import { gateLeaves } from '../../patchbay/patchbay-gate'
import { extractJackModuleKey, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'

export type RackMode = 'view' | 'edit'

/** 'shelf' is the editing surface. 'stage' draws the same patch on the stages the server laid out, and
 *  'diagram' as a flowchart of those stages. */
export type RackView = 'shelf' | 'stage' | 'diagram'

/** The module keys (`moduleAddrKey`) the cables name at either end. */
export function rackScopeOf(
  cables: readonly Pick<PatchbayCable, 'fromJack' | 'toJack'>[],
): ReadonlySet<string> {
  const keys = new Set<string>()
  for (const cable of cables) {
    for (const jack of [cable.fromJack, cable.toJack]) {
      const key = extractJackModuleKey(jack)
      if (key !== null) keys.add(key)
    }
  }
  return keys
}

function groupIdsAmong(moduleKeys: Iterable<string>): readonly string[] {
  return [...moduleKeys].flatMap((key) => {
    const module = parseModuleAddr(key)
    return module?.kind === 'group' ? [module.id] : []
  })
}

/** Groups named by either end of the wiring, in the order the cables introduce them. */
export function wiredGroupIds(cables: readonly PatchbayCable[]): readonly string[] {
  return groupIdsAmong(rackScopeOf(cables))
}

/**
 * Every group a patch names, in the places the server looks (`Patchbay_reseat.named_groups`): cable
 * ends, mounted modules, pinned bays, and the gates of cables and utilities.
 */
export function namedGroupIds(patch: PatchbayPatch): ReadonlySet<string> {
  return new Set([
    ...wiredGroupIds(patch.cables),
    ...groupIdsAmong(patch.mounted ?? []),
    ...groupIdsAmong((patch.bays ?? []).flatMap((bay) => bay.modules)),
    ...[...patch.cables, ...patch.utilities]
      .flatMap(({ gate }) => gateLeaves(gate))
      .flatMap((leaf) => (leaf.kind === 'group_has_idle' ? [leaf.groupId] : [])),
  ])
}

/** What the rack has on it when a patch is opened. */
export interface ShownPatch {
  /** No one has saved the patch yet. */
  readonly isNew: boolean
  /** A preset preview or a walkthrough: a sandbox to wire in. */
  readonly sandbox: boolean
  readonly cableCount: number
  /** The patch carries edits not saved yet, such as a draft kept from the last visit. */
  readonly unsaved: boolean
}

/**
 * The mode a patch opens in. A saved patch with a cable opens in 보기 to show what it does.
 * Anything still being made opens in 편집, and so does a patch with no cable: 보기 would show
 * nothing.
 */
export function defaultRackMode(shown: ShownPatch): RackMode {
  if (shown.isNew || shown.sandbox || shown.unsaved || shown.cableCount === 0) return 'edit'
  return 'view'
}

/** The items a shelf draws: all of them in 편집, the ones a cable names in 보기. */
export function onShelf<T>(
  mode: RackMode,
  scope: ReadonlySet<string>,
  items: readonly T[],
  keyOf: (item: T) => string,
): readonly T[] {
  if (mode === 'edit') return items
  return items.filter((item) => scope.has(keyOf(item)))
}

/**
 * A card whose modules no cable names, drawn faintly in 편집. While the patch has no cable,
 * every card would be faint, so none is.
 */
export function unusedOnShelf(
  mode: RackMode,
  scope: ReadonlySet<string>,
  keys: readonly string[],
): boolean {
  return mode === 'edit' && scope.size > 0 && !keys.some((key) => scope.has(key))
}
