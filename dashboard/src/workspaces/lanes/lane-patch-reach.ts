/**
 * Where `Lanes -> 목록` and `Lanes -> 패치베이` meet.
 *
 * The list draws the work that runs now as lane cards; the patchbay says whom an event wakes. A patch
 * touches a lane when a module it names is exactly a module of that lane: a Keeper of the card, a group
 * of the card, a Goal of the card, or an Add-on module the card draws (its run and its installation).
 * A patch names the modules at its cable ends, the Goal a cable carries the signals of, and its mounted
 * modules. Modules are compared as whole values, so no part of a name ever matches another name.
 *
 * Who names the module at a cable's end depends on who read the cable. The server names it for a cable
 * the list read (`lanes-patch-links.ts`). A cable the rack hands over may be a draft the server has not
 * read, so the patchbay parsers read its two jacks; they know no Goal, so such a cable reaches no lane
 * through a Goal's jack.
 *
 * The two ends decide first. A cable comes in when only its sink is a module of the lane, goes out when
 * only its source is, and stays within when both are.
 *
 * A cable neither end of which is in the lane still goes out of the lane of the one Goal its `when`
 * filter names (`carriedGoalOf`). The engine passes such a cable only a signal that carries a pointer to
 * that Goal, so what it carries is about that Goal whichever jack it is plugged into. The filter is read
 * the same way for a cable the server read and for one the rack handed over.
 *
 * The other way round, the patches that are switched on tell the list who stands by for an event
 * (`patchWiringOf`): the list draws those Keepers as flows.
 */

import type { PatchWiring, WorkflowLaneCard } from './lanes-model'
import {
  parseFilterExpr,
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

type GoalEnd = Extract<CableEnd, { readonly kind: 'goal' }>

/** The two ends of a cable as the server read them. */
export interface CableEnds {
  readonly source: CableEnd
  readonly sink: CableEnd
}

/** What names the two ends of a cable: its two jacks, and its ends when the server answered them. */
export type EndsCable = Pick<PatchbayCable, 'fromJack' | 'toJack'> & {
  /** Absent on a cable the rack handed over, whose read does not ask. */
  readonly ends?: CableEnds
}

/** What the lane test reads of a cable: what names its two ends, and its `when` filter. */
export type ReachCable = EndsCable & Pick<PatchbayCable, 'whenFilter'>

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
export function cableEndsOf(cable: EndsCable): { readonly source: CableEnd | null; readonly sink: CableEnd | null } {
  if (cable.ends !== undefined) return cable.ends
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  return {
    source: from === null ? null : endOfParsedAddr(from.owner),
    sink: to === null ? null : endOfParsedAddr(to.target),
  }
}

/**
 * The Goal whose signals alone the cable carries: the Goal its `when` filter names, read with the rack's
 * filter parser. Null for every other filter, which lets signals of other Goals or of no Goal through.
 *
 * Null as well for a cable whose source is a Goal's own jack. That Goal is its source already, and a
 * signal of one Goal points at no other Goal, so a filter that names another Goal there lets nothing
 * through.
 */
function carriedGoalOf(cable: ReachCable, source: CableEnd | null): GoalEnd | null {
  if (source !== null && source.kind === 'goal') return null
  const filter = parseFilterExpr(cable.whenFilter)
  return filter.kind === 'goal' && filter.value !== '' ? { kind: 'goal', goalId: filter.value } : null
}

/**
 * Every module the patch names: the source and the sink of each cable, the Goal a cable carries the
 * signals of, each mounted module.
 */
function patchModules(patch: PatchReachFields): readonly CableEnd[] {
  const out: CableEnd[] = []
  for (const cable of patch.cables) {
    const { source, sink } = cableEndsOf(cable)
    if (source !== null) out.push(source)
    if (sink !== null) out.push(sink)
    const carried = carriedGoalOf(cable, source)
    if (carried !== null) out.push(carried)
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
    readonly cables: readonly EndsCable[]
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
   * of one that goes out. A cable that comes in from a source that is none of the three and carries the
   * signals of one Goal of another lane has that Goal as its far end. Null otherwise: for a cable within
   * the lane, and when the far end is an Add-on module or a module no lane holds.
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
 * end is a module of the lane and it does not carry the signals of a Goal of the lane; an end no one
 * could read counts as outside the lane, so a cable with one such end still makes a row when its other
 * end is in the lane.
 *
 * A cable that ends in the lane keeps the direction its two ends give it, whichever Goal it carries: a
 * cable from a Keeper of another lane still comes in from that Keeper.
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
      const carried = carriedGoalOf(cable, source)
      const fromLane = source !== null && laneHasModule(lane, source)
      const toLane = sink !== null && laneHasModule(lane, sink)
      const carriesLaneGoal = carried !== null && laneHasModule(lane, carried)
      if (fromLane && toLane) {
        out.push({ patch, cable, direction: 'within', peer: null, receiver: keeperOrGroupOf(sink) })
      } else if (toLane) {
        // A Goal of this lane is no far end; a Goal of another lane is, when the source names none.
        const peer = peerOf(source) ?? (carriesLaneGoal ? null : carried)
        out.push({ patch, cable, direction: 'in', peer, receiver: keeperOrGroupOf(sink) })
      } else if (fromLane || carriesLaneGoal) {
        out.push({ patch, cable, direction: 'out', peer: peerOf(sink), receiver: null })
      }
    }
  }
  return out
}
