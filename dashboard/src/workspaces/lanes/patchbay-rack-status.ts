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
  type PatchbaySignalKind,
  type PatchbayUtility,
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
}

export interface DrawnCable {
  readonly kind: PatchbaySignalKind
  readonly gateState: PatchbayGateState
  readonly flowState: CableFlowState
}

/** The state a cable is drawn in. A simulated pulse draws it 지금 통과 중, so it counts as one here too. */
export function drawnCableState(cable: PatchbayCable, ctx: CableDrawContext, isPulsing: boolean): DrawnCable {
  const kind = classifyCableSignal(cable, ctx.utilities)
  const gateState = cableGateState(cable, ctx.utilities, ctx.gateContext)
  const flowState = classifyCableTemporalState(cable, kind, gateState, { nowSec: ctx.nowSec, isPulsing, groups: ctx.groups })
  return { kind, gateState, flowState }
}

/** Each cable's drawn state, keyed by cable id. */
export function drawnCableStates(
  cables: readonly PatchbayCable[],
  ctx: CableDrawContext,
  pulsingCableIds: ReadonlySet<string>,
): ReadonlyMap<string, CableFlowState> {
  return new Map(cables.map((cable) => [cable.id, drawnCableState(cable, ctx, pulsingCableIds.has(cable.id)).flowState]))
}

/** A chip stands for one or more cables. A closed gate speaks first, then a stall alert, then a signal now,
 *  then history, then waiting. */
const CHIP_STATE_ORDER: readonly CableFlowState[] = ['blocked', 'stalled', 'live', 'warm', 'standby']

export function chipFlowState(
  cableIds: readonly string[],
  states: ReadonlyMap<string, CableFlowState>,
): CableFlowState {
  const present = new Set<CableFlowState>()
  for (const id of cableIds) {
    const state = states.get(id)
    if (state !== undefined) present.add(state)
  }
  return CHIP_STATE_ORDER.find((state) => present.has(state)) ?? 'standby'
}

export interface PatchStatusParts {
  readonly enabled: boolean
  readonly power: string
  readonly lastPass: string
  /** Null when nothing passes now: a count of zero says nothing the reader needs. */
  readonly flowing: string | null
  /** Null when no cable is held. */
  readonly blocked: string | null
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
  return [parts.lastPass, parts.flowing, parts.blocked]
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
function sentenceShareOf(state: CableFlowState): 'flowing' | 'blocked' | 'none' {
  switch (state) {
    case 'live':
      return 'flowing'
    case 'blocked':
      return 'blocked'
    case 'stalled':
      // A stall alert is drawn as its own state. It is not a closed gate, so 차단 does not count it.
      return 'none'
    case 'warm':
    case 'standby':
      return 'none'
  }
}

/** The parts of the 상태 sentence, in the order they are read. */
export function readPatchStatus(input: PatchStatusInput): PatchStatusParts {
  let newest: number | null = null
  let passed = false
  let flowing = 0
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
    flowing: flowing === 0 ? null : `통과 중 ${flowing}`,
    blocked: blockedText,
    flowingCount: flowing,
    blockedCount: blocked.length,
  }
}
