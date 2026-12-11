/**
 * How far signals have come on a flow row of `Lanes → 목록`: what the cables between two neighbouring
 * stages are doing, and what the cables that do not run to the next stage are doing.
 *
 * A cable's place comes from the server's layout (`layout.cables`: the stage it leaves and the stage it
 * reaches), never from a jack's name. Its state is the one the rack draws it in, and several cables read as
 * one state by the order a rack chip uses (`chipFlowState`): an arrow says what a rack chip standing for the
 * same cables says.
 *
 * Each entry of the patch's cable list is counted in exactly one reading: the arrival of one stage, or one
 * side group.
 */

import {
  cableFlowStateLabel,
  formatRelativeTimeKo,
  type CableFlowState,
  type PatchbayCable,
  type PatchbayRackLayout,
  type PatchbayStageBay,
} from './patchbay-model'
import { chipFlowState } from './patchbay-rack-status'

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

/** How signals reach a stage from the stage drawn before it. */
export type FlowArrival =
  /** The first stage: nothing is drawn before it. */
  | { readonly kind: 'first' }
  /** No cable runs from the stage before to this one, so no arrow is drawn. */
  | { readonly kind: 'unlinked' }
  | ({ readonly kind: 'linked' } & FlowCableGroup)

/**
 * Where a cable that is not an arrival runs: back to an earlier stage, between two modules of one stage,
 * forward over at least one stage, or nowhere the layout places it.
 */
export type FlowSideKind = 'back' | 'within' | 'skips' | 'unplaced'

export interface FlowSide extends FlowCableGroup {
  readonly kind: FlowSideKind
}

export interface FlowHopStage {
  readonly bay: PatchbayStageBay
  readonly arrival: FlowArrival
}

export interface FlowHops {
  /** The stages in the order they are drawn: by each bay's index, as the rack draws them. */
  readonly stages: readonly FlowHopStage[]
  /** Only the kinds that hold a cable, in the order of `SIDE_RANK`. */
  readonly sides: readonly FlowSide[]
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
const SIDE_RANK: Readonly<Record<FlowSideKind, number>> = { back: 0, within: 1, skips: 2, unplaced: 3 }

/** Where a cable runs, counted in stages as they are drawn. */
type CablePlace =
  | { readonly kind: 'arrival'; readonly position: number }
  | { readonly kind: 'side'; readonly side: FlowSideKind }

function placeOf(from: number | undefined, to: number | undefined): CablePlace {
  if (from === undefined || to === undefined) return { kind: 'side', side: 'unplaced' }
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
  const state = chipFlowState(
    drawn.map(({ cable }) => cable.id),
    new Map(drawn.map(({ cable, state: drawnAs }) => [cable.id, drawnAs])),
  )
  return { state, word: signalWord(state, lastFiredAt, nowSec) }
}

function groupOf(drawn: readonly DrawnFlowCable[], input: FlowHopsInput): FlowCableGroup {
  return { cableCount: drawn.length, signal: input.enabled ? signalOf(drawn, input.nowSec) : null }
}

export function readFlowHops(input: FlowHopsInput): FlowHops {
  const ordered = [...input.layout.bays].sort((a, b) => a.index - b.index)
  const positionOf = new Map(ordered.map((bay, position) => [bay.index, position]))
  const routeOf = new Map(input.layout.cables.map((routed) => [routed.cableId, routed]))

  const arriving = new Map<number, DrawnFlowCable[]>()
  const beside = new Map<FlowSideKind, DrawnFlowCable[]>()
  for (const drawn of input.cables) {
    const routed = routeOf.get(drawn.cable.id)
    const place = routed === undefined
      ? placeOf(undefined, undefined)
      : placeOf(positionOf.get(routed.fromBay), positionOf.get(routed.toBay))
    switch (place.kind) {
      case 'arrival':
        arriving.set(place.position, [...(arriving.get(place.position) ?? []), drawn])
        break
      case 'side':
        beside.set(place.side, [...(beside.get(place.side) ?? []), drawn])
        break
    }
  }

  const arrivalAt = (position: number): FlowArrival => {
    if (position === 0) return { kind: 'first' }
    const cables = arriving.get(position)
    return cables === undefined ? { kind: 'unlinked' } : { kind: 'linked', ...groupOf(cables, input) }
  }
  const stages = ordered.map((bay, position) => ({ bay, arrival: arrivalAt(position) }))
  const sides = [...beside]
    .sort(([a], [b]) => SIDE_RANK[a] - SIDE_RANK[b])
    .map(([kind, cables]): FlowSide => ({ kind, ...groupOf(cables, input) }))
  return { stages, sides }
}
