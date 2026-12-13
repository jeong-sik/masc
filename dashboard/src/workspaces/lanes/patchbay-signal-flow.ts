/**
 * Pure deterministic electric signal-propagation simulator for the Patchbay
 * `PULSE` trigger.
 *
 * Traces downstream edges across `Switch`, `Gate`, and `Join` utilities (and
 * optionally across async `Group` / `Keeper` / `Addon` feedback boundaries)
 * visiting each cable at most once so cyclic graphs always terminate cleanly
 * in O(|E|) without imposing arbitrary numeric hop caps.
 */

import {
  classifyCableSignal,
  evaluateGateState,
  moduleAddrKey,
  parseInJack,
  parseOutJack,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbaySignalKind,
  type PatchbayUtility,
} from './patchbay-model'

export const PULSE_HOP_STAGGER_MS = 220
export const PULSE_HOP_DURATION_MS = 640

export interface SignalHop {
  readonly cableId: string
  readonly fromJack: string
  readonly toJack: string
  readonly hopIndex: number
  readonly delayMs: number
  readonly durationMs: number
  readonly kind: PatchbaySignalKind
  readonly targetModule: string | null
  readonly blockedByGate: boolean
}

export interface SignalWave {
  readonly waveId: number
  readonly originJack: string
  readonly hops: readonly SignalHop[]
  readonly reachedJacks: readonly string[]
  readonly reachedModules: readonly string[]
  readonly blockedUtilities: readonly string[]
  readonly cycleEdgesDetected: readonly string[]
  readonly totalDurationMs: number
}

export interface TraceSignalOptions {
  readonly waveId?: number
  readonly gateContext?: GateEvalContext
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

function downstreamCablesFromTarget(
  toJack: string,
  cables: readonly PatchbayCable[],
  utilById: ReadonlyMap<string, PatchbayUtility>,
  gateContext: GateEvalContext | undefined,
  crossAsyncBoundaries: boolean,
  blockedUtilities: Set<string>,
): readonly PatchbayCable[] {
  const parsed = parseInJack(toJack)
  if (parsed === null) return []

  if (parsed.target.kind === 'utility') {
    const util = utilById.get(parsed.target.id)
    if (util === undefined) return []
    const prefix = `utility:${util.id}.out.`

    if (util.kind === 'GATE') {
      if (gateContext !== undefined && evaluateGateState(util.gate, gateContext) === 'closed') {
        blockedUtilities.add(util.id)
        return []
      }
      return cables.filter((c) => c.fromJack === `${prefix}fire`)
    }

    if (util.kind === 'JOIN' || 'fusionPreset' in util) {
      return cables.filter((c) => c.fromJack === `${prefix}fire`)
    }

    // SWITCH fans out to every wired branch so the operator sees every live downstream leg.
    return cables.filter((c) => c.fromJack.startsWith(`${prefix}branch:`))
  }

  if (!crossAsyncBoundaries) return []

  const targetKey = moduleAddrKey(parsed.target)
  return cables.filter((c) => {
    const src = parseOutJack(c.fromJack)
    return src !== null && moduleAddrKey(src.owner) === targetKey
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
  const crossAsyncBoundaries = options.crossAsyncBoundaries ?? true
  const silentJacks = options.silentJacks ?? new Set<string>()
  const utilById = new Map(utilities.map((u) => [u.id, u]))

  const visitedCables = new Set<string>()
  const cycleEdges = new Set<string>()
  const reachedJacks = new Set<string>([originJack])
  const reachedModules = new Set<string>()
  const blockedUtilities = new Set<string>()
  const originParsed = parseOutJack(originJack)
  if (originParsed !== null) {
    reachedModules.add(moduleAddrKey(originParsed.owner))
  }

  const queue: QueueNode[] = []
  for (const cable of seeds) {
    if (silentJacks.has(cable.fromJack)) continue
    if (!visitedCables.has(cable.id)) {
      visitedCables.add(cable.id)
      reachedJacks.add(cable.fromJack)
      const seedOrigin = parseOutJack(cable.fromJack)
      if (seedOrigin !== null) reachedModules.add(moduleAddrKey(seedOrigin.owner))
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
    const cableGateClosed =
      options.gateContext !== undefined
      && cable.gate !== null
      && cable.gate.trim().length > 0
      && evaluateGateState(cable.gate, options.gateContext) === 'closed'

    const delayMs = hopIndex * staggerMs
    const kind = classifyCableSignal(cable, utilities)
    hops.push({
      cableId: cable.id,
      fromJack: cable.fromJack,
      toJack: cable.toJack,
      hopIndex,
      delayMs,
      durationMs,
      kind,
      targetModule,
      blockedByGate: cableGateClosed,
    })

    const endMs = delayMs + durationMs
    if (endMs > maxEndMs) maxEndMs = endMs
    reachedJacks.add(cable.fromJack)

    if (cableGateClosed) continue

    reachedJacks.add(cable.toJack)
    if (targetModule !== null) reachedModules.add(targetModule)

    const nextCables = downstreamCablesFromTarget(
      cable.toJack,
      cables,
      utilById,
      options.gateContext,
      crossAsyncBoundaries,
      blockedUtilities,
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
    blockedUtilities: [...blockedUtilities],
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
 * Trace a pulse originating from multiple `Out` jacks simultaneously (for
 * example, a specific webhook port jack plus the installation's `.out.all`
 * wildcard jack when a live Poke fires).
 */
export function traceSignalFlowMulti(
  originJacks: readonly string[],
  cables: readonly PatchbayCable[],
  utilities: readonly PatchbayUtility[],
  options: TraceSignalOptions = {},
): SignalWave {
  const cleaned = originJacks.filter((j) => j.length > 0)
  const originSet = new Set(cleaned)
  const seeds = cables.filter((c) => originSet.has(c.fromJack))
  return runWave(cleaned[0] ?? '', seeds, cables, utilities, options)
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
  return traceCablePulseMulti([cableId], cables, utilities, options)
}

/**
 * Trace a pulse originating simultaneously across one or more specific cables
 * (e.g. when live server traffic advances `lastFiredAt` on multiple wires).
 */
export function traceCablePulseMulti(
  cableIds: readonly string[],
  cables: readonly PatchbayCable[],
  utilities: readonly PatchbayUtility[],
  options: TraceSignalOptions = {},
): SignalWave {
  const idSet = new Set(cableIds)
  const seeds = cables.filter((c) => idSet.has(c.id))
  if (seeds.length === 0) {
    return {
      waveId: options.waveId ?? 1,
      originJack: '',
      hops: [],
      reachedJacks: [],
      reachedModules: [],
      blockedUtilities: [],
      cycleEdgesDetected: [],
      totalDurationMs: 0,
    }
  }
  return runWave(seeds[0]!.fromJack, seeds, cables, utilities, options)
}
