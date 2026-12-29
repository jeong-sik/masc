/**
 * Pure deterministic electric signal-propagation simulator for the Patchbay
 * `PULSE` trigger.
 *
 * Traces downstream edges across `Switch` and `Gate` utilities (and
 * optionally across async `Group` / `Keeper` / `Addon` feedback boundaries)
 * visiting each cable at most once so cyclic graphs always terminate cleanly
 * in O(|E|) without imposing arbitrary numeric hop caps.
 */

import { moduleAddrKey } from '../../lib/patchbay-address'
import {
  cableSignature,
  classifyCableSignal,
  evaluateGateState,
  parseInJack,
  parseOutJack,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbaySignalKind,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'

export const PULSE_HOP_STAGGER_MS = 220
export const PULSE_HOP_DURATION_MS = 640

export type PreviewGateStop = Exclude<PatchbayGateState, 'open'>

export interface SignalHop {
  readonly cableId: string
  readonly route: string
  readonly hopIndex: number
  readonly delayMs: number
  readonly durationMs: number
  readonly kind: PatchbaySignalKind
  readonly targetModule: string | null
  readonly gateState: PatchbayGateState
  /** Where the simulation ends on this cable. An example may assume an unknown condition. */
  readonly stop: PreviewGateStop | null
}

export interface SignalWave {
  readonly waveId: number
  readonly originJack: string
  readonly hops: readonly SignalHop[]
  readonly reachedJacks: readonly string[]
  readonly reachedModules: readonly string[]
  readonly stoppedUtilities: ReadonlyMap<string, PreviewGateStop>
  readonly cycleEdgesDetected: readonly string[]
  readonly totalDurationMs: number
}

export interface TraceSignalOptions {
  readonly waveId?: number
  readonly gateContext?: GateEvalContext
  /** Preset examples show the shape of a route through unassigned inputs. */
  readonly assumeUnknown?: boolean
  /** Continue simulated wave out of reached async modules (`group:`, `keeper:`, `addon:`). */
  readonly crossAsyncBoundaries?: boolean
  /** Out jacks the server says nothing rings: a wave does not leave a module through them. */
  readonly silentJacks?: ReadonlySet<string>
  readonly staggerMs?: number
  readonly durationMs?: number
}

interface QueueNode {
  readonly cable: PatchbayCable
  readonly hopIndex: number
}

export function previewGateState(raw: string | null, context?: GateEvalContext): PatchbayGateState {
  return raw?.trim() && context ? evaluateGateState(raw, { ...context, approvalClear: 'dynamic' }) : 'open'
}

function previewGateStop(state: PatchbayGateState, assumeUnknown: boolean | undefined): PreviewGateStop | null {
  return state === 'closed' || (state === 'dynamic' && !assumeUnknown) ? state : null
}

function downstreamCablesFromTarget(
  toJack: string,
  cables: readonly PatchbayCable[],
  utilById: ReadonlyMap<string, PatchbayUtility>,
  options: TraceSignalOptions,
  stoppedUtilities: Map<string, PreviewGateStop>,
): readonly PatchbayCable[] {
  const parsed = parseInJack(toJack)
  if (parsed === null) return []

  if (parsed.target.kind === 'utility') {
    const util = utilById.get(parsed.target.id)
    if (util === undefined) return []
    const leavingBy = (port: 'utility_fire' | 'switch_branch') => cables.filter((c) => {
      const from = parseOutJack(c.fromJack)
      return from?.owner.kind === 'utility' && from.owner.id === util.id && from.port.kind === port
    })

    if (util.kind === 'GATE') {
      const stop = previewGateStop(previewGateState(util.gate, options.gateContext), options.assumeUnknown)
      if (stop !== null) {
        stoppedUtilities.set(util.id, stop)
        return []
      }
      return leavingBy('utility_fire')
    }

    if ('fusionPreset' in util) {
      return leavingBy('utility_fire')
    }

    // SWITCH fans out to every wired branch so the operator sees every live downstream leg.
    return leavingBy('switch_branch')
  }

  if (options.crossAsyncBoundaries === false) return []
  // A reply leaves the channel turn, and a tool call runs inside its turn: neither starts another one.
  if (parsed.port.kind === 'connector_reply' || parsed.port.kind === 'tool_run') return []
  // A connector turn also emits ordinary turn events. Only messages from the channel can open one, and only someone's
  // channel post can call the owner.
  const connectorTurn = parsed.port.kind === 'connector_turn'

  const targetKey = moduleAddrKey(parsed.target)
  return cables.filter((c) => {
    const src = parseOutJack(c.fromJack)
    if (src === null || moduleAddrKey(src.owner) !== targetKey) return false
    if (src.port.kind === 'connector_message' || src.port.kind === 'owner_mention') return false
    if (src.port.kind === 'connector_answer') return connectorTurn
    return true
  })
}

function runWave(
  originJack: string,
  seeds: readonly PatchbayCable[],
  cables: readonly PatchbayCable[],
  utilities: readonly PatchbayUtility[],
  options: TraceSignalOptions = {},
): SignalWave {
  const waveId = options.waveId ?? 1
  const staggerMs = options.staggerMs ?? PULSE_HOP_STAGGER_MS
  const durationMs = options.durationMs ?? PULSE_HOP_DURATION_MS
  const silentJacks = options.silentJacks ?? new Set<string>()
  const utilById = new Map(utilities.map((u) => [u.id, u]))

  const visitedCables = new Set<string>()
  const cycleEdges = new Set<string>()
  const reachedJacks = new Set<string>([originJack])
  const reachedModules = new Set<string>()
  const stoppedUtilities = new Map<string, PreviewGateStop>()
  const originParsed = parseOutJack(originJack)
  if (originParsed !== null) {
    reachedModules.add(moduleAddrKey(originParsed.owner))
  }

  const queue: QueueNode[] = []
  for (const cable of seeds) {
    if (silentJacks.has(cable.fromJack)) continue
    if (!visitedCables.has(cable.id)) {
      visitedCables.add(cable.id)
      queue.push({ cable, hopIndex: 0 })
    }
  }

  const hops: SignalHop[] = []
  let maxEndMs = 0

  while (queue.length > 0) {
    const current = queue.shift()!
    const { cable, hopIndex } = current
    const parsedTo = parseInJack(cable.toJack)
    const targetModule = parsedTo !== null ? moduleAddrKey(parsedTo.target) : null
    const gateState = previewGateState(cable.gate, options.gateContext)
    const stop = previewGateStop(gateState, options.assumeUnknown)

    const delayMs = hopIndex * staggerMs
    const kind = classifyCableSignal(cable, utilities)
    hops.push({
      cableId: cable.id,
      route: cableSignature(cable),
      hopIndex,
      delayMs,
      durationMs,
      kind,
      targetModule,
      gateState,
      stop,
    })

    const endMs = delayMs + durationMs
    if (endMs > maxEndMs) maxEndMs = endMs
    reachedJacks.add(cable.fromJack)

    if (stop !== null) continue

    reachedJacks.add(cable.toJack)
    if (targetModule !== null) reachedModules.add(targetModule)

    const nextCables = downstreamCablesFromTarget(
      cable.toJack,
      cables,
      utilById,
      options,
      stoppedUtilities,
    )
    for (const next of nextCables) {
      if (silentJacks.has(next.fromJack)) continue
      if (visitedCables.has(next.id)) {
        cycleEdges.add(next.id)
        continue
      }
      visitedCables.add(next.id)
      queue.push({ cable: next, hopIndex: hopIndex + 1 })
    }
  }

  return {
    waveId,
    originJack,
    hops,
    reachedJacks: [...reachedJacks],
    reachedModules: [...reachedModules],
    stoppedUtilities,
    cycleEdgesDetected: [...cycleEdges],
    totalDurationMs: hops.length === 0 ? 360 : maxEndMs + 180,
  }
}

/**
 * Trace a pulse originating from an `Out` jack across the patch graph.
 */
export function traceSignalFlow(
  originJack: string,
  cables: readonly PatchbayCable[],
  utilities: readonly PatchbayUtility[],
  options: TraceSignalOptions = {},
): SignalWave {
  const seeds = cables.filter((c) => c.fromJack === originJack)
  return runWave(originJack, seeds, cables, utilities, options)
}

/**
 * Trace a pulse originating directly along a specific cable.
 */
export function traceCablePulse(
  cableId: string,
  cables: readonly PatchbayCable[],
  utilities: readonly PatchbayUtility[],
  options: TraceSignalOptions = {},
): SignalWave {
  const seed = cables.find((c) => c.id === cableId)
  if (seed === undefined) {
    return {
      waveId: options.waveId ?? 1,
      originJack: '',
      hops: [],
      reachedJacks: [],
      reachedModules: [],
      stoppedUtilities: new Map(),
      cycleEdgesDetected: [],
      totalDurationMs: 0,
    }
  }
  return runWave(seed.fromJack, [seed], cables, utilities, options)
}
