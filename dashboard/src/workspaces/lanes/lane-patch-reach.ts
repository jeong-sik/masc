/**
 * Where `Lanes -> 목록` and `Lanes -> 패치베이` meet.
 *
 * The list draws the work that runs now as lane cards; the patchbay says whom an event wakes. A patch
 * touches a lane when one of its cable ends or mounted modules is exactly a module of that lane:
 * `keeper:<k>` for a Keeper of the card, `group:<g>` for a group of the card, or `addon:<run>/<inst>`
 * for an Add-on module the card draws (its run and its installation). Addresses are compared after the
 * patchbay parsers read them, so no part of a name ever matches another name.
 *
 * A cable reaches a lane by its two ends: it comes in when only its sink is a module of the lane, goes
 * out when only its source is, and stays within when both are.
 *
 * The other way round, the patches that are switched on tell the list who stands by for an event
 * (`patchWiringOf`): the list draws those Keepers as flows.
 */

import type { PatchWiring, WorkflowLaneCard } from './lanes-model'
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

type LaneModules = Omit<LaneReach, 'laneId' | 'title'>

/** Whether the address is exactly a module of the lane. A domain, a tool or a utility belongs to no lane. */
function laneHasModule(lane: LaneModules, addr: ParsedModuleAddr): boolean {
  switch (addr.kind) {
    case 'keeper':
      return lane.keeperNames.includes(addr.name)
    case 'group':
      return lane.groups.includes(addr.id)
    case 'addon':
      return lane.addonModules.some(
        (module) => module.runId === addr.runId && module.installationId === addr.installationId,
      )
    case 'domain':
    case 'utility':
    case 'tool':
      return false
  }
}

export function patchTouchesLane(patch: PatchReachFields, lane: LaneModules): boolean {
  return patchModuleAddresses(patch).some((addr) => laneHasModule(lane, addr))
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

/**
 * What the patches that are switched on wire: every Keeper and group at either end of one of their
 * cables. A patch that is switched off wakes no one, so it wires nothing. An end the patchbay parsers
 * cannot read names no one.
 */
export function patchWiringOf(
  patches: readonly {
    readonly enabled: boolean
    readonly cables: readonly Pick<PatchbayCable, 'fromJack' | 'toJack'>[]
  }[],
): PatchWiring {
  const keepers = new Set<string>()
  const groups = new Set<string>()
  const note = (addr: ParsedModuleAddr | null): void => {
    if (addr === null) return
    if (addr.kind === 'keeper') keepers.add(addr.name)
    if (addr.kind === 'group') groups.add(addr.id)
  }
  for (const patch of patches) {
    if (!patch.enabled) continue
    for (const cable of patch.cables) {
      note(parseOutJack(cable.fromJack)?.owner ?? null)
      note(parseInJack(cable.toJack)?.target ?? null)
    }
  }
  return { keepers, groups }
}

/** Where a cable runs as one lane sees it. */
export type LaneCableDirection = 'in' | 'out' | 'within'

/** A cable that reaches a lane, with the patch that holds it. */
export interface LaneCableLink<P, C> {
  readonly patch: P
  readonly cable: C
  readonly direction: LaneCableDirection
  /**
   * The far end when it is a Keeper or a group: the source of a cable that comes in, the sink of one
   * that goes out. Null for a cable within the lane, and when the far end is a domain, a tool, a
   * utility or an Add-on module.
   */
  readonly peer: KeeperOrGroupAddr | null
  /**
   * The Keeper or group of the lane the cable ends at: its sink when the cable comes in or stays within
   * and that sink is a Keeper or a group. Null for a cable that leaves, and when the sink is an Add-on
   * module. Whether the cable wakes that receiver or only tells it is the cable's wake mode.
   */
  readonly receiver: KeeperOrGroupAddr | null
}

type KeeperOrGroupAddr = Extract<ParsedModuleAddr, { readonly kind: 'keeper' | 'group' }>

function keeperOrGroupOf(addr: ParsedModuleAddr | null): KeeperOrGroupAddr | null {
  return addr !== null && (addr.kind === 'keeper' || addr.kind === 'group') ? addr : null
}

/**
 * Which name of this Keeper the cable ends at: `'keeper'` when it names the Keeper, `'group'` when it
 * names the group the Keeper belongs to, null when it does neither. The two are told apart because a
 * cable to a group reaches whoever the engine picks inside it, which may be another member.
 *
 * The group is compared with the group the Keeper list gives. The engine reads its own roster of the
 * group file, so a group file it cannot read leaves a Keeper out there while this still answers `'group'`.
 */
export function cableReceiverOf(
  link: Pick<LaneCableLink<unknown, unknown>, 'receiver'>,
  keeper: { readonly name: string; readonly group: string | null },
): 'keeper' | 'group' | null {
  if (link.receiver === null) return null
  if (link.receiver.kind === 'keeper') return link.receiver.name === keeper.name ? 'keeper' : null
  return link.receiver.id === keeper.group ? 'group' : null
}

/**
 * The cables that reach the lane, in the order the patches hold them. A cable is left out when neither
 * end is a module of the lane; an end the patchbay parsers cannot read counts as outside the lane, so a
 * cable with one such end still makes a row when its other end is in the lane.
 */
export function cablesReachingLane<
  P extends { readonly cables: readonly Pick<PatchbayCable, 'fromJack' | 'toJack'>[] },
>(patches: readonly P[], lane: LaneModules): readonly LaneCableLink<P, P['cables'][number]>[] {
  const out: LaneCableLink<P, P['cables'][number]>[] = []
  for (const patch of patches) {
    const cables: readonly P['cables'][number][] = patch.cables
    for (const cable of cables) {
      const source = parseOutJack(cable.fromJack)?.owner ?? null
      const sink = parseInJack(cable.toJack)?.target ?? null
      const fromLane = source !== null && laneHasModule(lane, source)
      const toLane = sink !== null && laneHasModule(lane, sink)
      if (fromLane && toLane) {
        out.push({ patch, cable, direction: 'within', peer: null, receiver: keeperOrGroupOf(sink) })
      } else if (toLane) {
        out.push({ patch, cable, direction: 'in', peer: keeperOrGroupOf(source), receiver: keeperOrGroupOf(sink) })
      } else if (fromLane) {
        out.push({ patch, cable, direction: 'out', peer: keeperOrGroupOf(sink), receiver: null })
      }
    }
  }
  return out
}
