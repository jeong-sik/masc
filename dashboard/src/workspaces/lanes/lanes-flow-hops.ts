/**
 * How far signals have come on a flow row of `Lanes → 목록`: the patch's modules as tracks, what the cables
 * between two neighbouring stages of a track are doing, and what the cables that do not run to the next
 * stage are doing.
 *
 * A track holds the modules the patch's cables join, directly or through one another. A patch that runs three
 * hand-offs side by side has three tracks, so an arrow never stands for cables that join pairs of modules
 * with nothing between them. A module no cable touches is on no track: it is listed apart, as loose.
 *
 * A cable's place comes from the server's layout (`layout.cables`: the bay and slot it leaves and the bay and
 * slot it reaches), never from a jack's name. Its state is the one the rack draws it in, and several cables
 * read as one state by the order a rack chip uses (`combinedFlowState`): an arrow says what a rack chip
 * standing for the same cables says.
 *
 * Each entry of the patch's cable list is counted in exactly one reading: the arrival of one stage, one side
 * group of one track, or the cables the layout does not place.
 */

import {
  cableFlowStateLabel,
  formatRelativeTimeKo,
  type CableFlowState,
  type PatchbayCable,
  type PatchbayPlacedModule,
  type PatchbayRackLayout,
  type PatchbayStageBay,
} from './patchbay-model'
import { combinedFlowState } from './patchbay-rack-status'

/** A cable with the state the rack draws it in. */
export interface DrawnFlowCable {
  readonly cable: PatchbayCable
  readonly state: CableFlowState
}

/** What several cables are doing, as one state and its word. */
export interface FlowSignal {
  readonly state: CableFlowState
  /**
   * The rack's word for the state. Cables that hold history and nothing else (`warm`) say when a signal
   * last passed instead, when the server kept the time.
   */
  readonly word: string
}

/** Several cables read as one. */
export interface FlowCableGroup {
  readonly cableCount: number
  /** Null on a patch that is switched off: no signal can pass it, so its cables say nothing about one. */
  readonly signal: FlowSignal | null
}

/** How signals reach a stage from the stage drawn before it on the same track. */
export type FlowArrival =
  /** The first stage of a track: nothing is drawn before it. */
  | { readonly kind: 'first' }
  /** No cable runs from the stage before to this one, so no arrow is drawn. */
  | { readonly kind: 'unlinked' }
  | ({ readonly kind: 'linked' } & FlowCableGroup)

/**
 * Where a cable of a track that is not an arrival runs: back to an earlier stage, between two modules of one
 * stage, or forward over at least one stage of the track.
 */
export type FlowSideKind = 'back' | 'within' | 'skips'

export interface FlowSide extends FlowCableGroup {
  readonly kind: FlowSideKind
}

export interface FlowHopStage {
  /** The bay with the track's modules only, by slot. */
  readonly bay: PatchbayStageBay
  readonly arrival: FlowArrival
}

export interface FlowHopTrack {
  /** The address of the module the track starts at. No two tracks hold the same module. */
  readonly key: string
  /** The bays that hold a module of the track, in the order they are drawn: by each bay's index. */
  readonly stages: readonly FlowHopStage[]
  /** Only the kinds that hold a cable, in the order of `SIDE_RANK`. */
  readonly sides: readonly FlowSide[]
}

export interface FlowHops {
  /** In the order the rack reads the module each track starts at: by bay, then by slot. */
  readonly tracks: readonly FlowHopTrack[]
  /** The modules no cable of the patch touches, in the order the rack reads them. */
  readonly loose: readonly PatchbayPlacedModule[]
  /** The cables the layout does not route, or routes to a slot that holds no module. Null when none. */
  readonly unplaced: FlowCableGroup | null
}

export interface FlowHopsInput {
  readonly layout: PatchbayRackLayout
  /** Every cable of the patch, each with its state. */
  readonly cables: readonly DrawnFlowCable[]
  /** Whether the patch is switched on. */
  readonly enabled: boolean
  readonly nowSec: number
}

/** The order the side groups are listed in. Every kind has a rank, so none can be left off the list. */
const SIDE_RANK: Readonly<Record<FlowSideKind, number>> = { back: 0, within: 1, skips: 2 }

/** A module where the layout seats it. */
interface Seat {
  readonly bay: PatchbayStageBay
  readonly placed: PatchbayPlacedModule
}

/** A cable whose two ends the layout seats. */
interface SeatedCable {
  readonly drawn: DrawnFlowCable
  readonly from: Seat
  readonly to: Seat
}

const seatKey = (bayIndex: number, slotIndex: number): string => `${bayIndex}:${slotIndex}`

/** Where a cable runs, counted in the stages of its track as they are drawn. */
type CablePlace =
  | { readonly kind: 'arrival'; readonly position: number }
  | { readonly kind: 'side'; readonly side: FlowSideKind }

function placeOf(from: number, to: number): CablePlace {
  if (to === from + 1) return { kind: 'arrival', position: to }
  if (to > from) return { kind: 'side', side: 'skips' }
  if (to === from) return { kind: 'side', side: 'within' }
  return { kind: 'side', side: 'back' }
}

function signalWord(state: CableFlowState, lastFiredAt: number | null, nowSec: number): string {
  switch (state) {
    // A cable can have passed a signal the server kept no time for; then the rack's word stands.
    case 'warm':
      return formatRelativeTimeKo(lastFiredAt, nowSec) ?? cableFlowStateLabel(state)
    case 'live':
    case 'standby':
    case 'silent':
    case 'blocked':
    case 'stalled':
      return cableFlowStateLabel(state)
  }
}

function signalOf(drawn: readonly DrawnFlowCable[], nowSec: number): FlowSignal {
  let lastFiredAt: number | null = null
  for (const { cable } of drawn) {
    const at = cable.lastFiredAt
    if (typeof at !== 'number' || !Number.isFinite(at)) continue
    if (lastFiredAt === null || at > lastFiredAt) lastFiredAt = at
  }
  // The rack's own order for several cables, read from the states these cables came with.
  const state = combinedFlowState(drawn.map((one) => one.state))
  return { state, word: signalWord(state, lastFiredAt, nowSec) }
}

function groupOf(drawn: readonly DrawnFlowCable[], input: FlowHopsInput): FlowCableGroup {
  return { cableCount: drawn.length, signal: input.enabled ? signalOf(drawn, input.nowSec) : null }
}

/** One track: its bays as stages, and each of its cables as an arrival or a side group. */
function trackOf(
  start: Seat,
  members: readonly Seat[],
  cables: readonly SeatedCable[],
  input: FlowHopsInput,
): FlowHopTrack {
  const bays = [...new Set(members.map((seat) => seat.bay))].sort((a, b) => a.index - b.index)
  /** How many of the track's bays are drawn before a seat's bay: the stage the seat is on. */
  const stageOf = (seat: Seat): number => bays.filter((bay) => bay.index < seat.bay.index).length

  const arriving = new Map<number, DrawnFlowCable[]>()
  const beside = new Map<FlowSideKind, DrawnFlowCable[]>()
  for (const { drawn, from, to } of cables) {
    const place = placeOf(stageOf(from), stageOf(to))
    switch (place.kind) {
      case 'arrival':
        arriving.set(place.position, [...(arriving.get(place.position) ?? []), drawn])
        break
      case 'side':
        beside.set(place.side, [...(beside.get(place.side) ?? []), drawn])
        break
    }
  }

  const arrivalAt = (stage: number): FlowArrival => {
    if (stage === 0) return { kind: 'first' }
    const reaching = arriving.get(stage)
    return reaching === undefined ? { kind: 'unlinked' } : { kind: 'linked', ...groupOf(reaching, input) }
  }
  const stages = bays.map((bay, stage) => ({
    bay: {
      ...bay,
      modules: members
        .filter((seat) => seat.bay === bay)
        .map((seat) => seat.placed)
        .sort((a, b) => a.slotIndex - b.slotIndex),
    },
    arrival: arrivalAt(stage),
  }))
  const sides = [...beside]
    .sort(([a], [b]) => SIDE_RANK[a] - SIDE_RANK[b])
    .map(([kind, sideCables]): FlowSide => ({ kind, ...groupOf(sideCables, input) }))
  return { key: start.placed.address, stages, sides }
}

export function readFlowHops(input: FlowHopsInput): FlowHops {
  // Every module in the order the rack reads them: by bay, then by slot.
  const seats: Seat[] = [...input.layout.bays]
    .sort((a, b) => a.index - b.index)
    .flatMap((bay) =>
      [...bay.modules].sort((a, b) => a.slotIndex - b.slotIndex).map((placed) => ({ bay, placed })))
  const seatAt = new Map(seats.map((seat) => [seatKey(seat.bay.index, seat.placed.slotIndex), seat]))
  const routeOf = new Map(input.layout.cables.map((routed) => [routed.cableId, routed]))

  const seated: SeatedCable[] = []
  const unplaced: DrawnFlowCable[] = []
  /** The seats a cable joins each seat to, whichever way the cable runs. */
  const joined = new Map<Seat, Seat[]>()
  const join = (a: Seat, b: Seat) => joined.set(a, [...(joined.get(a) ?? []), b])
  for (const drawn of input.cables) {
    const routed = routeOf.get(drawn.cable.id)
    const from = routed === undefined ? undefined : seatAt.get(seatKey(routed.fromBay, routed.fromSlot))
    const to = routed === undefined ? undefined : seatAt.get(seatKey(routed.toBay, routed.toSlot))
    if (from === undefined || to === undefined) {
      unplaced.push(drawn)
      continue
    }
    seated.push({ drawn, from, to })
    join(from, to)
    join(to, from)
  }

  const onTrack = new Set<Seat>()
  const tracks: FlowHopTrack[] = []
  const loose: PatchbayPlacedModule[] = []
  for (const start of seats) {
    if (onTrack.has(start)) continue
    if (!joined.has(start)) {
      loose.push(start.placed)
      continue
    }
    onTrack.add(start)
    const members = [start]
    // `members` grows while it is read: each seat a cable joins to one already on the track is added.
    for (const seat of members) {
      for (const other of joined.get(seat) ?? []) {
        if (onTrack.has(other)) continue
        onTrack.add(other)
        members.push(other)
      }
    }
    // A cable joins two seats of one track, so its sending end says which track it is on.
    tracks.push(trackOf(start, members, seated.filter((cable) => members.includes(cable.from)), input))
  }
  return { tracks, loose, unplaced: unplaced.length === 0 ? null : groupOf(unplaced, input) }
}
