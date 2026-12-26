/**
 * Whether a patch is working, in words, from the one state each cable is drawn in.
 *
 * `drawnCableState` is the only place a cable's state comes from: the overlay draws it, each chip
 * of 「이 패치가 하는 일」 names it with the overlay's own label, and the 상태 sentence counts it.
 * The server fields behind that state are read by `classifyCableTemporalState` in the model;
 * when the server's patchbay state changes, that changes, and the drawing, the chips and the
 * sentence follow together.
 */

import { everyGate, hasGate } from '../../patchbay/patchbay-gate'
import {
  cableRecordOf,
  classifyCableSignal,
  classifyCableTemporalState,
  describeCableFlow,
  evaluateGateState,
  formatRelativeTimeKo,
  humanGateLabel,
  parseOutJack,
  type CableFlowState,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbayGroup,
  type PatchbayOutJack,
  type PatchbayPatch,
  type PatchbaySignalKind,
  type PatchbayUtility,
  SILENT_JACK_WORD,
  UNDELIVERED_WORD,
} from '../../patchbay/patchbay-model'
import { groupNames, NO_PULSE } from './patchbay-rack-helpers'

type GateCable = Pick<PatchbayCable, 'fromJack' | 'gate'>

/** A GATE must fire before the output cable can apply its own condition. */
function gateConditions(cable: GateCable, utilities: readonly PatchbayUtility[]): readonly string[] {
  const owner = parseOutJack(cable.fromJack)?.owner
  const source = owner?.kind === 'utility' ? utilities.find(u => u.id === owner.id) : undefined
  const gates = [source?.kind === 'GATE' ? source.gate : null, cable.gate]
  return [...new Set(gates.flatMap(gate => (gate !== null && hasGate(gate) ? [gate.trim()] : [])))]
}

export function cableGateExpr(cable: GateCable, utilities: readonly PatchbayUtility[]): string | null {
  return everyGate(gateConditions(cable, utilities))
}

export function cableGateState(
  cable: GateCable,
  utilities: readonly PatchbayUtility[],
  gateContext: GateEvalContext,
): PatchbayGateState {
  return evaluateGateState(cableGateExpr(cable, utilities), gateContext)
}

export interface CableDrawContext {
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  readonly nowSec: number
  /** Whether something rings each out jack the server offers. A jack it does not offer is not in the map. */
  readonly producedByJack: ReadonlyMap<string, boolean>
}

export interface DrawnCable {
  readonly kind: PatchbaySignalKind
  readonly gateState: PatchbayGateState
  readonly flowState: CableFlowState
}

/** The state a cable is drawn in. Only observed dispatches can contribute a transient activity indication. */
export function drawnCableState(cable: PatchbayCable, ctx: CableDrawContext, hasNewDispatch: boolean): DrawnCable {
  const kind = classifyCableSignal(cable, ctx.utilities)
  const gateState = cableGateState(cable, ctx.utilities, ctx.gateContext)
  const flowState = classifyCableTemporalState(cable, kind, gateState, {
    nowSec: ctx.nowSec,
    hasNewDispatch,
    fromJackSilent: ctx.producedByJack.get(cable.fromJack) === false,
  })
  return { kind, gateState, flowState }
}

/** The file format keeps a tool's call port, which the runtime does not produce.
 * A positive answer from the server takes precedence over this default. */
export function inactiveOutput(jack: string, produced: ReadonlyMap<string, boolean>): boolean {
  return parseOutJack(jack)?.port.kind === 'tool_called' && produced.get(jack) !== true
}

/**
 * Whether anything can ring each sending jack. The snapshot answers for a jack outside any patch.
 * A saved cable carries the answer inside its own patch, which also covers a utility's outputs and an
 * Add-on's action completions that a cable asks for, so that answer wins for its jack.
 */
export function jackRingsFor(
  outJacks: readonly PatchbayOutJack[],
  savedCables: readonly Pick<PatchbayCable, 'fromJack' | 'fromJackProduced'>[],
): ReadonlyMap<string, boolean> {
  const rings = new Map(outJacks.map((offered) => [offered.jack, offered.produced]))
  for (const cable of savedCables) {
    if (cable.fromJackProduced !== undefined) rings.set(cable.fromJack, cable.fromJackProduced)
    else if (inactiveOutput(cable.fromJack, rings)) rings.set(cable.fromJack, false)
  }
  return rings
}

/** Each cable's drawn state, keyed by cable id. */
export function drawnCableStates(
  cables: readonly PatchbayCable[],
  ctx: CableDrawContext,
  observedIds: ReadonlySet<string>,
): ReadonlyMap<string, CableFlowState> {
  return new Map(cables.map((cable) => [cable.id, drawnCableState(cable, ctx, observedIds.has(cable.id)).flowState]))
}

/** A chip stands for one or more cables. A delivery not made speaks first, then a closed gate, then a jack
 *  nothing rings, then a signal now, then a record the server could not read, then history, then waiting. */
const CHIP_STATE_ORDER: readonly CableFlowState[] = ['undelivered', 'blocked', 'silent', 'live', 'unknown', 'warm', 'standby']

/** Several cables' states read as one, by the chip's order. No state at all reads as waiting. */
export function combinedFlowState(states: readonly CableFlowState[]): CableFlowState {
  return CHIP_STATE_ORDER.find((state) => states.includes(state)) ?? 'standby'
}

export function chipFlowState(
  cableIds: readonly string[],
  states: ReadonlyMap<string, CableFlowState>,
): CableFlowState {
  const present: CableFlowState[] = []
  for (const id of cableIds) {
    const state = states.get(id)
    if (state !== undefined) present.push(state)
  }
  return combinedFlowState(present)
}

export interface PatchStatusParts {
  readonly enabled: boolean
  readonly power: string
  readonly lastPass: string
  /** Null when nothing passes now: a count of zero says nothing the reader needs. */
  readonly flowing: string | null
  /** Null when no cable is drawn 전하지 않음. */
  readonly undelivered: string | null
  /** Null when no cable is held. */
  readonly blocked: string | null
  /** Null when every cable's sending jack can ring, or the server does not say. */
  readonly silent: string | null
  readonly flowingCount: number
  readonly blockedCount: number
}

export interface PatchStatusInput {
  readonly enabled: boolean
  readonly cables: readonly PatchbayCable[]
  readonly states: ReadonlyMap<string, CableFlowState>
  readonly utilities: readonly PatchbayUtility[]
  readonly groupNameById: ReadonlyMap<string, string>
  readonly nowSec: number
}

export const PATCH_STATUS_SEPARATOR = ' · '

/** The last pass when the server could not read the passage record. */
export const LAST_PASS_UNKNOWN = '마지막 통과 시각 모름'

/** The sentence after 켜짐 or 꺼짐: the rack prints the power word on its own so it can colour it. */
export function patchStatusTail(parts: PatchStatusParts): string {
  return [parts.lastPass, parts.flowing, parts.undelivered, parts.blocked, parts.silent]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
}

export function patchStatusSentence(parts: PatchStatusParts): string {
  return [parts.power, patchStatusTail(parts)].join(PATCH_STATUS_SEPARATOR)
}

/** Why a cable drawn 차단됨 holds its signal: the gate it waits on, in words. */
function blockedReason(cable: PatchbayCable, input: Pick<PatchStatusInput, 'utilities' | 'groupNameById'>): string {
  const conditions = gateConditions(cable, input.utilities).map(gate => humanGateLabel(gate, input.groupNameById))
  return `통과 조건 닫힘: ${conditions.join(' ∧ ')}`
}

/** The reasons a chip's cables drawn 차단됨 give, for the chip's tooltip. */
export function chipBlockedReasons(cableIds: readonly string[], input: PatchStatusInput): string[] {
  const ids = new Set(cableIds)
  return input.cables
    .filter((cable) => ids.has(cable.id) && input.states.get(cable.id) === 'blocked')
    .map((cable) => blockedReason(cable, input))
}

/** Which count of the sentence a drawn state adds to. */
function sentenceShareOf(state: CableFlowState): 'flowing' | 'undelivered' | 'blocked' | 'silent' | 'none' {
  switch (state) {
    case 'live':
      return 'flowing'
    case 'undelivered':
      return 'undelivered'
    case 'blocked':
      return 'blocked'
    case 'silent':
      return 'silent'
    case 'warm':
    case 'standby':
    case 'unknown':
      return 'none'
  }
}

/**
 * One patch's line in the patch list: on or off, the last pass, and the cables passing, not delivering,
 * blocked or from a silent jack. It leaves out why a cable is blocked; the 상태 row says that for the
 * open patch.
 */
export function patchListLine(parts: PatchStatusParts): string {
  return [
    parts.power,
    parts.lastPass,
    parts.flowing,
    parts.undelivered,
    parts.blockedCount > 0 ? `차단 ${parts.blockedCount}` : null,
    parts.silent,
  ]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
}

/** The parts of the 상태 sentence, in the order they are read. */
export function readPatchStatus(input: PatchStatusInput): PatchStatusParts {
  let newest: number | null = null
  // A cable whose record the server could not read may have passed later than any time read here.
  let unread = false
  let flowing = 0
  let undelivered = 0
  let silent = 0
  const blocked: PatchbayCable[] = []
  for (const cable of input.cables) {
    if (cableRecordOf(cable).kind === 'unread') unread = true
    if (typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt)) {
      newest = newest === null ? cable.lastFiredAt : Math.max(newest, cable.lastFiredAt)
    }
    const state = input.states.get(cable.id)
    if (state === undefined) continue
    const share = sentenceShareOf(state)
    if (share === 'flowing') flowing += 1
    if (share === 'undelivered') undelivered += 1
    if (share === 'blocked') blocked.push(cable)
    if (share === 'silent') silent += 1
  }

  const passedAgo = formatRelativeTimeKo(newest, input.nowSec)

  const first = blocked[0]
  const utilById = new Map(input.utilities.map((u) => [u.id, u]))
  const blockedText = first === undefined
    ? null
    : `차단 ${blocked.length} (${describeCableFlow(first, input.groupNameById, utilById)}: ${blockedReason(first, input)})`

  return {
    enabled: input.enabled,
    power: input.enabled ? '켜짐' : '꺼짐',
    lastPass: unread
      ? LAST_PASS_UNKNOWN
      : passedAgo !== null ? `마지막 통과 ${passedAgo}` : '마지막 통과 아직 없음',
    flowing: flowing === 0 ? null : `최근 활동 ${flowing}`,
    undelivered: undelivered === 0 ? null : `${UNDELIVERED_WORD} ${undelivered}`,
    blocked: blockedText,
    silent: silent === 0 ? null : `${SILENT_JACK_WORD} ${silent}`,
    flowingCount: flowing,
    blockedCount: blocked.length,
  }
}

/** Each saved patch's line in the patch list, by patch id. */
export function patchListLines(snapshot: {
  readonly patches: readonly PatchbayPatch[]
  readonly outJacks: readonly PatchbayOutJack[]
  readonly groups: readonly PatchbayGroup[]
}, goalPhases: ReadonlyMap<string, string>, nowSec: number): ReadonlyMap<string, string> {
  const { groups, outJacks } = snapshot
  const groupNameById = groupNames(groups)
  return new Map(snapshot.patches.map(({ id, enabled, cables, utilities }) => {
    // Each saved patch answers for its own cables' jacks, as the open one does on the rack.
    const producedByJack = jackRingsFor(outJacks, cables)
    const states = drawnCableStates(
      cables,
      { utilities, gateContext: { groups, goalPhases }, nowSec, producedByJack },
      NO_PULSE,
    )
    return [id, patchListLine(readPatchStatus({ enabled, cables, states, utilities, groupNameById, nowSec }))]
  }))
}
