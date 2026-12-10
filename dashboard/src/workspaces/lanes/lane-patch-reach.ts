/**
 * Where `Lanes -> 목록` and `Lanes -> 패치베이` meet.
 *
 * The list draws the work that runs now as lane cards; the patchbay says whom an event wakes. A patch
 * touches a lane when one of its cable ends or mounted modules is exactly a module of that lane: a
 * Keeper of the card, a group of the card, a Goal of the card, or an Add-on module the card draws (its
 * run and its installation). Modules are compared as whole values, so no part of a name ever matches
 * another name.
 *
 * Who names the module at a cable's end depends on who read the cable. The server names it for a cable
 * the list read (`lanes-patch-links.ts`). A cable the rack hands over may be a draft the server has not
 * read, so the patchbay parsers read its two jacks; they know no Goal, so such a cable reaches no lane
 * through one.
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
  readonly goalIds: readonly string[]
  readonly addonModules: readonly LaneAddonModule[]
}

/**
 * The module at one end of a cable, as far as a lane can hold it.
 *   outside — a module no lane holds: the Task store, the verifier, every Goal at once, a fusion, a
 *             board, a schedule, a connector, a tool, the artifact store, the candle ledger, a utility.
 */
export type CableEnd =
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }
  | { readonly kind: 'addon'; readonly runId: string; readonly installationId: string }
  | { readonly kind: 'goal'; readonly goalId: string }
  | { readonly kind: 'outside' }

/** The two ends of a cable as the server read them. */
export interface CableEnds {
  readonly source: CableEnd
  readonly sink: CableEnd
}

/** What the lane test reads of a cable: its two jacks, and its ends when the server answered them. */
export type ReachCable = Pick<PatchbayCable, 'fromJack' | 'toJack'> & {
  /** Absent on a cable the rack handed over, whose read does not ask. */
  readonly ends?: CableEnds
}

/** What the touch test reads of a patch: the two ends of each cable and the mounted modules. */
export interface PatchReachFields {
  readonly cables: readonly ReachCable[]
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
    goalIds: card.goals.map((goal) => goal.id),
    addonModules,
  }
}

/** An address the patchbay parsers read, as a cable end. They read no Goal: `domain:goals` is every Goal at once. */
function endOfParsedAddr(addr: ParsedModuleAddr): CableEnd {
  switch (addr.kind) {
    case 'keeper':
      return { kind: 'keeper', name: addr.name }
    case 'group':
      return { kind: 'group', id: addr.id }
    case 'addon':
      return { kind: 'addon', runId: addr.runId, installationId: addr.installationId }
    case 'domain':
    case 'utility':
    case 'tool':
      return { kind: 'outside' }
  }
}

/**
 * The two ends of a cable: the server's when it answered them, else what the patchbay parsers read of
 * the two jacks. An end the parsers cannot read is null and names no one.
 */
export function cableEndsOf(cable: ReachCable): { readonly source: CableEnd | null; readonly sink: CableEnd | null } {
  if (cable.ends !== undefined) return cable.ends
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  return {
    source: from === null ? null : endOfParsedAddr(from.owner),
    sink: to === null ? null : endOfParsedAddr(to.target),
  }
}

/** Every module the patch names: the source and the sink of each cable, each mounted module. */
function patchModules(patch: PatchReachFields): readonly CableEnd[] {
  const out: CableEnd[] = []
  for (const cable of patch.cables) {
    const { source, sink } = cableEndsOf(cable)
    if (source !== null) out.push(source)
    if (sink !== null) out.push(sink)
  }
  // The server answers a mounted module as its address only, so the patchbay parsers read it.
  for (const raw of patch.mounted ?? []) {
    const addr = parseModuleAddr(raw)
    if (addr !== null) out.push(endOfParsedAddr(addr))
  }
  return out
}

type LaneModules = Omit<LaneReach, 'laneId' | 'title'>

/** Whether the module is exactly a module of the lane. */
function laneHasModule(lane: LaneModules, end: CableEnd): boolean {
  switch (end.kind) {
    case 'keeper':
      return lane.keeperNames.includes(end.name)
    case 'group':
      return lane.groups.includes(end.id)
    case 'goal':
      return lane.goalIds.includes(end.goalId)
    case 'addon':
      return lane.addonModules.some(
        (module) => module.runId === end.runId && module.installationId === end.installationId,
      )
    case 'outside':
      return false
  }
}

export function patchTouchesLane(patch: PatchReachFields, lane: LaneModules): boolean {
  return patchModules(patch).some((end) => laneHasModule(lane, end))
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
 * cables. A patch that is switched off wakes no one, so it wires nothing. An end no one could read
 * names no one.
 */
export function patchWiringOf(
  patches: readonly {
    readonly enabled: boolean
    readonly cables: readonly ReachCable[]
  }[],
): PatchWiring {
  const keepers = new Set<string>()
  const groups = new Set<string>()
  const note = (end: CableEnd | null): void => {
    if (end === null) return
    if (end.kind === 'keeper') keepers.add(end.name)
    if (end.kind === 'group') groups.add(end.id)
  }
  for (const patch of patches) {
    if (!patch.enabled) continue
    for (const cable of patch.cables) {
      const { source, sink } = cableEndsOf(cable)
      note(source)
      note(sink)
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
   * The far end when it is a Keeper, a group or a Goal: the source of a cable that comes in, the sink
   * of one that goes out. Null for a cable within the lane, and when the far end is an Add-on module or
   * a module no lane holds.
   */
  readonly peer: CablePeer | null
  /**
   * The Keeper or group of the lane the cable ends at: its sink when the cable comes in or stays within
   * and that sink is a Keeper or a group. Null for a cable that leaves, and when the sink is an Add-on
   * module. Whether the cable wakes that receiver or only tells it is the cable's wake mode.
   */
  readonly receiver: KeeperOrGroup | null
}

type KeeperOrGroup = Extract<CableEnd, { readonly kind: 'keeper' | 'group' }>

/** A far end the list can name a lane for. */
export type CablePeer = Extract<CableEnd, { readonly kind: 'keeper' | 'group' | 'goal' }>

function keeperOrGroupOf(end: CableEnd | null): KeeperOrGroup | null {
  return end !== null && (end.kind === 'keeper' || end.kind === 'group') ? end : null
}

function peerOf(end: CableEnd | null): CablePeer | null {
  return end !== null && (end.kind === 'keeper' || end.kind === 'group' || end.kind === 'goal') ? end : null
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
 * end is a module of the lane; an end no one could read counts as outside the lane, so a cable with one
 * such end still makes a row when its other end is in the lane.
 */
export function cablesReachingLane<P extends { readonly cables: readonly ReachCable[] }>(
  patches: readonly P[],
  lane: LaneModules,
): readonly LaneCableLink<P, P['cables'][number]>[] {
  const out: LaneCableLink<P, P['cables'][number]>[] = []
  for (const patch of patches) {
    const cables: readonly P['cables'][number][] = patch.cables
    for (const cable of cables) {
      const { source, sink } = cableEndsOf(cable)
      const fromLane = source !== null && laneHasModule(lane, source)
      const toLane = sink !== null && laneHasModule(lane, sink)
      if (fromLane && toLane) {
        out.push({ patch, cable, direction: 'within', peer: null, receiver: keeperOrGroupOf(sink) })
      } else if (toLane) {
        out.push({ patch, cable, direction: 'in', peer: peerOf(source), receiver: keeperOrGroupOf(sink) })
      } else if (fromLane) {
        out.push({ patch, cable, direction: 'out', peer: peerOf(sink), receiver: null })
      }
    }
  }
  return out
}
