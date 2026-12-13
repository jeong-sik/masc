/**
 * Whether a patch is working, in words, from the one state each cable is drawn in.
 *
 * `drawnCableState` is the only place a cable's state comes from: the overlay draws it, each chip
 * of 「이 패치가 하는 일」 names it with the overlay's own label, and the 상태 sentence counts it.
 * The server fields behind that state are read by `classifyCableTemporalState` and
 * `cableHasPassed` in the model; when the server's patchbay state changes, those change, and
 * the drawing, the chips and the sentence follow together.
 */

import {
  cableHasPassed,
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
  type PatchbaySignalKind,
  type PatchbayUtility,
  SILENT_JACK_WORD,
} from './patchbay-model'

/** The gate a cable passes: its own, or that of the GATE utility it leaves. Null when nothing gates it. */
export function cableGateExpr(
  cable: Pick<PatchbayCable, 'fromJack' | 'gate'>,
  utilities: readonly PatchbayUtility[],
): string | null {
  if (cable.gate !== null && cable.gate.trim().length > 0) return cable.gate
  const out = parseOutJack(cable.fromJack)
  if (out?.owner.kind !== 'utility') return null
  const utilityId = out.owner.id
  const util = utilities.find((u) => u.id === utilityId)
  return util?.kind === 'GATE' ? util.gate : null
}

export function cableGateState(
  cable: Pick<PatchbayCable, 'fromJack' | 'gate'>,
  utilities: readonly PatchbayUtility[],
  gateContext: GateEvalContext,
): PatchbayGateState {
  return evaluateGateState(cableGateExpr(cable, utilities), gateContext)
}

export interface CableDrawContext {
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  readonly groups: readonly PatchbayGroup[]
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
    groups: ctx.groups,
    fromJackSilent: ctx.producedByJack.get(cable.fromJack) === false,
  })
  return { kind, gateState, flowState }
}

/** The file format includes observers the runtime cannot yet produce.
 * A positive answer from the server takes precedence over these defaults. */
export function inactiveOutput(jack: string, produced: ReadonlyMap<string, boolean>): boolean {
  const parsed = parseOutJack(jack)
  return (parsed?.port.kind === 'tool_called' || (parsed?.owner.kind === 'domain' && parsed.owner.source === 'board'))
    && produced.get(jack) !== true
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

/** A chip stands for one or more cables. A closed gate speaks first, then a stall alert, then a jack nothing
 *  rings, then a signal now, then history, then waiting. */
const CHIP_STATE_ORDER: readonly CableFlowState[] = ['blocked', 'stalled', 'silent', 'live', 'warm', 'standby']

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

/** The sentence after 켜짐 or 꺼짐: the rack prints the power word on its own so it can colour it. */
export function patchStatusTail(parts: PatchStatusParts): string {
  return [parts.lastPass, parts.flowing, parts.blocked, parts.silent]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
}

export function patchStatusSentence(parts: PatchStatusParts): string {
  return [parts.power, patchStatusTail(parts)].join(PATCH_STATUS_SEPARATOR)
}

/** Why a cable drawn 차단됨 holds its signal: the gate it waits on, in words. */
function blockedReason(cable: PatchbayCable, input: Pick<PatchStatusInput, 'utilities' | 'groupNameById'>): string {
  return `통과 조건 닫힘: ${humanGateLabel(cableGateExpr(cable, input.utilities), input.groupNameById)}`
}

/** The reasons a chip's cables drawn 차단됨 give, for the chip's tooltip. */
export function chipBlockedReasons(cableIds: readonly string[], input: PatchStatusInput): string[] {
  const ids = new Set(cableIds)
  return input.cables
    .filter((cable) => ids.has(cable.id) && input.states.get(cable.id) === 'blocked')
    .map((cable) => blockedReason(cable, input))
}

/** Which count of the sentence a drawn state adds to. */
function sentenceShareOf(state: CableFlowState): 'flowing' | 'blocked' | 'silent' | 'none' {
  switch (state) {
    case 'live':
      return 'flowing'
    case 'blocked':
      return 'blocked'
    case 'stalled':
      // A stall alert is drawn as its own state. It is not a closed gate, so 차단 does not count it.
      return 'none'
    case 'silent':
      return 'silent'
    case 'warm':
    case 'standby':
      return 'none'
  }
}

/**
 * One patch's line in the patch list: on or off, the last pass, and the cables passing, blocked or
 * from a silent jack. It leaves out why a cable is blocked; the 상태 row says that for the open patch.
 */
export function patchListLine(parts: PatchStatusParts): string {
  return [
    parts.power,
    parts.lastPass,
    parts.flowing,
    parts.blockedCount > 0 ? `차단 ${parts.blockedCount}` : null,
    parts.silent,
  ]
    .filter((part): part is string => part !== null)
    .join(PATCH_STATUS_SEPARATOR)
}

/** The parts of the 상태 sentence, in the order they are read. */
export function readPatchStatus(input: PatchStatusInput): PatchStatusParts {
  let newest: number | null = null
  let passed = false
  let flowing = 0
  let silent = 0
  const blocked: PatchbayCable[] = []
  for (const cable of input.cables) {
    if (typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt)) {
      newest = newest === null ? cable.lastFiredAt : Math.max(newest, cable.lastFiredAt)
    }
    if (cableHasPassed(cable)) passed = true
    const state = input.states.get(cable.id)
    if (state === undefined) continue
    const share = sentenceShareOf(state)
    if (share === 'flowing') flowing += 1
    if (share === 'blocked') blocked.push(cable)
    if (share === 'silent') silent += 1
  }

  const passedAgo = formatRelativeTimeKo(newest, input.nowSec)
  const lastPass = passedAgo !== null
    ? `마지막 통과 ${passedAgo}`
    : passed ? '마지막 통과 시각 모름' : '마지막 통과 아직 없음'

  const first = blocked[0]
  const utilById = new Map(input.utilities.map((u) => [u.id, u]))
  const blockedText = first === undefined
    ? null
    : `차단 ${blocked.length} (${describeCableFlow(first, input.groupNameById, utilById)}: ${blockedReason(first, input)})`

  return {
    enabled: input.enabled,
    power: input.enabled ? '켜짐' : '꺼짐',
    lastPass,
    flowing: flowing === 0 ? null : `최근 활동 ${flowing}`,
    blocked: blockedText,
    silent: silent === 0 ? null : `${SILENT_JACK_WORD} ${silent}`,
    flowingCount: flowing,
    blockedCount: blocked.length,
  }
}
