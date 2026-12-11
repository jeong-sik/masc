/**
 * The 흐름 section of `Lanes → 목록`: one row per saved patch.
 *
 * A flow is a patch file, nothing else. Its name and kind come from the patch, its stages from the layout the
 * server works out for it, and its state sentence from `readPatchStatus`, the same sentence the rack prints for
 * the patch it shows. The row of a switched-off patch leaves out that reading's passing and held counts, as its
 * arrows do, while the rack keeps them. The arrow in front of a stage and the cables that join no two
 * neighbouring stages come from `lanes-flow-hops.ts`.
 *
 * Each module on a stage carries the lamp the list already has for it: a Keeper's ACT lamp from the roster, a
 * group's busy members and inbox from the patchbay read, an Add-on's rack lamp. A module the patch names and
 * its source does not hold is said to be missing, once that source has been read.
 */

import type { GoalItem } from '../work/types'
import { modulesOf, type Rack, type RackLamp } from '../runtime/addon-rack'
import { LANE_ARCHETYPE_META } from './lane-identity'
import { readFlowHops, type FlowArrival, type FlowSide } from './lanes-flow-hops'
import type { LaneActivity } from './lanes-model'
import {
  evaluateGateState,
  humanModuleTitle,
  parseModuleAddr,
  type GateEvalContext,
  type PatchbayGateState,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayRefusedFile,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from './patchbay-model'
import { drawnCableState, jackRingsFor, readPatchStatus, type PatchStatusParts } from './patchbay-rack-status'

/** What a module on a flow's stage shows beside its name. */
export type FlowStationLamp =
  /** `listed` is false when the roster was read and does not hold the Keeper. */
  | { readonly kind: 'keeper'; readonly activity: LaneActivity; readonly listed: boolean }
  | { readonly kind: 'group'; readonly busy: number; readonly members: number; readonly inbox: number }
  | { readonly kind: 'missing_group' }
  /** `lamp` is null when the rack was read and holds no such Add-on, `unread` while it was not read. */
  | { readonly kind: 'addon'; readonly lamp: RackLamp | null | 'unread' }
  | { readonly kind: 'join'; readonly waiting: number }
  | { readonly kind: 'gate'; readonly state: PatchbayGateState }
  | { readonly kind: 'none' }

export interface FlowStation {
  readonly address: string
  readonly title: string
  readonly lamp: FlowStationLamp
}

/** One stage of a flow, left to right as the rack draws it. */
export interface FlowStage {
  readonly key: string
  /** What the cables from the stage before are doing: the arrow drawn in front of this stage. */
  readonly arrival: FlowArrival
  readonly stations: readonly FlowStation[]
}

export interface FlowRow {
  readonly id: string
  readonly name: string
  /** The kind the patch names, in the words the rack uses; null when it names none. */
  readonly kindLabel: string | null
  readonly enabled: boolean
  readonly status: PatchStatusParts
  /** What the newest signal on any of its cables was about (a Task id, a Goal id…); null when none was kept. */
  readonly lastSubjectKey: string | null
  /** Empty when the server sent no layout for the patch. */
  readonly stages: readonly FlowStage[]
  /** The cables that do not run from one stage to the next, by where they run. Empty without a layout. */
  readonly sides: readonly FlowSide[]
  /** Modules the patch names that their source does not hold, in words. */
  readonly missing: readonly string[]
}

export interface FlowList {
  /** Patches switched on, in the order the server lists them. */
  readonly on: readonly FlowRow[]
  /** Patches switched off: they wake nobody, so the list folds them. */
  readonly off: readonly FlowRow[]
  /** Patch files the server could not read, and the folder itself when it could not list it. */
  readonly refused: readonly PatchbayRefusedFile[]
  /** Why the server could not read what each cable last fired for; null when it read the record. */
  readonly firingsError: string | null
}

export interface FlowListInput {
  readonly snapshot: PatchbaySnapshot
  /** The ACT lamp of each Keeper the roster lists; null while the roster is not read. */
  readonly activityByKeeper: ReadonlyMap<string, LaneActivity> | null
  /** The Add-on rack; null while it is not read. */
  readonly rack: Rack | null
  readonly goals: readonly GoalItem[]
  readonly nowSec: number
}

function addonLamp(rack: Rack | null, runId: string, installationId: string): RackLamp | null | 'unread' {
  if (rack === null) return 'unread'
  const found = modulesOf(rack).find((mod) => mod.installationId === installationId && mod.runId === runId)
  return found === undefined ? null : found.lamp
}

function stationOf(
  address: string,
  input: FlowListInput,
  groupById: ReadonlyMap<string, PatchbayGroup>,
  utilById: ReadonlyMap<string, PatchbayUtility>,
  groupNameById: ReadonlyMap<string, string>,
  gateContext: GateEvalContext,
): FlowStation {
  const addr = parseModuleAddr(address)
  if (addr === null) return { address, title: address, lamp: { kind: 'none' } }
  const title = humanModuleTitle(addr, groupNameById, utilById)
  switch (addr.kind) {
    case 'keeper': {
      const activity = input.activityByKeeper?.get(addr.name)
      return {
        address,
        title,
        lamp: {
          kind: 'keeper',
          activity: activity ?? 'unobserved',
          listed: input.activityByKeeper === null || activity !== undefined,
        },
      }
    }
    case 'group': {
      const group = groupById.get(addr.id)
      if (group === undefined) return { address, title, lamp: { kind: 'missing_group' } }
      return {
        address,
        title,
        lamp: {
          kind: 'group',
          busy: group.members.filter((m) => m.status === 'BUSY').length,
          members: group.members.length,
          inbox: group.inboxDepth,
        },
      }
    }
    case 'addon':
      return { address, title, lamp: { kind: 'addon', lamp: addonLamp(input.rack, addr.runId, addr.installationId) } }
    case 'utility':
      return { address, title, lamp: utilityLamp(utilById.get(addr.id), gateContext) }
    // A domain source or a tool has no lamp of its own on the list.
    case 'domain':
    case 'tool':
      return { address, title, lamp: { kind: 'none' } }
  }
}

function utilityLamp(util: PatchbayUtility | undefined, gateContext: GateEvalContext): FlowStationLamp {
  if (util === undefined) return { kind: 'none' }
  switch (util.kind) {
    case 'JOIN':
      return { kind: 'join', waiting: util.joinProgress.length }
    case 'GATE':
      return { kind: 'gate', state: evaluateGateState(util.gate, gateContext) }
    case 'SWITCH':
      return { kind: 'none' }
  }
}

function missingText(station: FlowStation): string | null {
  switch (station.lamp.kind) {
    case 'keeper':
      return station.lamp.listed ? null : `목록에 없는 Keeper ${station.title}`
    case 'missing_group':
      return `없는 그룹 ${station.title}`
    case 'addon':
      return station.lamp.lamp === null ? `없는 Add-on ${station.title}` : null
    case 'group':
    case 'join':
    case 'gate':
    case 'none':
      return null
  }
}

function newestSubject(patch: PatchbayPatch): string | null {
  let newestAt: number | null = null
  let subject: string | null = null
  for (const cable of patch.cables) {
    const at = cable.lastFiredAt
    if (typeof at !== 'number' || !Number.isFinite(at)) continue
    if (newestAt !== null && at <= newestAt) continue
    newestAt = at
    const key = cable.lastSubjectKey?.trim() ?? ''
    subject = key === '' ? null : key
  }
  return subject
}

function rowOf(
  patch: PatchbayPatch,
  input: FlowListInput,
  groupById: ReadonlyMap<string, PatchbayGroup>,
  groupNameById: ReadonlyMap<string, string>,
  gateContext: GateEvalContext,
): FlowRow {
  const utilById = new Map(patch.utilities.map((u) => [u.id, u]))
  const drawContext = {
    utilities: patch.utilities,
    gateContext,
    groups: input.snapshot.groups,
    nowSec: input.nowSec,
    // Each saved patch answers for its own cables' jacks, as the rack's patch list reads them.
    producedByJack: jackRingsFor(input.snapshot.outJacks, patch.cables),
  }
  // Each cable with the state the rack draws it in. The arrows read the pairs, the status sentence the map.
  const drawn = patch.cables.map((cable) => ({ cable, state: drawnCableState(cable, drawContext, false).flowState }))
  const states = new Map(drawn.map(({ cable, state }) => [cable.id, state]))
  const hops = patch.layout === undefined
    ? null
    : readFlowHops({ layout: patch.layout, cables: drawn, enabled: patch.enabled, nowSec: input.nowSec })
  const stages: FlowStage[] = (hops?.stages ?? []).map(({ bay, arrival }) => ({
    key: bay.bayId,
    arrival,
    stations: [...bay.modules]
      .sort((a, b) => a.slotIndex - b.slotIndex)
      .map((placed) => stationOf(placed.address, input, groupById, utilById, groupNameById, gateContext)),
  }))
  const missing = [
    ...new Set(stages.flatMap((stage) => stage.stations.map(missingText)).filter((text) => text !== null)),
  ]
  return {
    id: patch.id,
    name: patch.name.trim() === '' ? patch.id : patch.name,
    kindLabel: patch.archetype ? LANE_ARCHETYPE_META[patch.archetype].label : null,
    enabled: patch.enabled,
    status: readPatchStatus({
      enabled: patch.enabled,
      cables: patch.cables,
      states,
      utilities: patch.utilities,
      groupNameById,
      nowSec: input.nowSec,
    }),
    lastSubjectKey: newestSubject(patch),
    stages,
    sides: hops?.sides ?? [],
    missing,
  }
}

export function buildFlowList(input: FlowListInput): FlowList {
  const { snapshot } = input
  const groupById = new Map(snapshot.groups.map((g) => [g.id, g]))
  const groupNameById = new Map(snapshot.groups.map((g) => [g.id, g.name]))
  const gateContext: GateEvalContext = {
    groups: snapshot.groups,
    goalPhases: new Map(input.goals.map((g) => [g.id, g.phase])),
  }
  const rows = snapshot.patches.map((patch) => rowOf(patch, input, groupById, groupNameById, gateContext))
  return {
    on: rows.filter((row) => row.enabled),
    off: rows.filter((row) => !row.enabled),
    refused: snapshot.refusedPatches,
    firingsError: snapshot.stateError,
  }
}
