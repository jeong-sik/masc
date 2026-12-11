/**
 * The 흐름 section of `Lanes → 목록`: one row per saved patch.
 *
 * A flow is a patch file, nothing else. Its name and kind come from the patch, its stages from the layout the
 * server works out for it, and its state sentence from `readPatchStatus`, the same sentence the rack prints for
 * the patch it shows. The row of a switched-off patch leaves out that reading's passing and held counts, as its
 * arrows do, while the rack keeps them. The tracks a row is drawn in (the modules its cables join, one line
 * each), the modules no cable touches, the arrow in front of a stage and the cables that join no two
 * neighbouring stages come from `lanes-flow-hops.ts`.
 *
 * Each module on a stage carries the lamp the list already has for it: a Keeper's ACT lamp from the roster, a
 * group's busy members and inbox from the patchbay read, an Add-on's rack lamp. A module the patch names and
 * its source does not hold is said to be missing, once that source has been read.
 *
 * A Keeper or a group a cable of the patch woke also says how many of those wakes are still in a Keeper's
 * queue, when the snapshot's reader asked (`withQueuedWakes`). A cable's last pass says the wake was sent, not
 * that a turn read it.
 */

import type { GoalItem } from '../work/types'
import { modulesOf, type Rack, type RackLamp } from '../runtime/addon-rack'
import { LANE_ARCHETYPE_META } from './lane-identity'
import { readFlowHops, type FlowArrival, type FlowCableGroup, type FlowSide } from './lanes-flow-hops'
import type { LaneActivity } from './lanes-model'
import {
  flowQueued,
  queuedByReceiver,
  queuedErrorOf,
  receiverKey,
  unreadQueuesOf,
  type FlowQueued,
} from './lanes-flow-queued'
import {
  evaluateGateState,
  humanModuleTitle,
  parseModuleAddr,
  type GateEvalContext,
  type PatchbayGateState,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayPlacedModule,
  type PatchbayRefusedFile,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from './patchbay-model'
import { drawnCableState, jackRingsFor, readPatchStatus, type PatchStatusParts } from './patchbay-rack-status'

/** What a module on a flow's stage shows beside its name. */
export type FlowStationLamp =
  /** `name` is the Keeper's own name. `listed` is false when the roster was read and does not hold the Keeper. */
  | { readonly kind: 'keeper'; readonly name: string; readonly activity: LaneActivity; readonly listed: boolean }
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
  /** The wakes the patch's cables sent to this module that are still queued; null when none is known. */
  readonly queued: FlowQueued | null
}

/** A station before the queued wakes are counted for it. */
type BareStation = Pick<FlowStation, 'address' | 'title' | 'lamp'>

/** One stage of a track, left to right as the rack draws it. */
export interface FlowStage {
  readonly key: string
  /** What the cables from the stage before are doing: the arrow drawn in front of this stage. */
  readonly arrival: FlowArrival
  readonly stations: readonly FlowStation[]
}

/** The modules of a flow that its cables join, directly or through one another: one line of the row. */
export interface FlowTrack {
  readonly key: string
  readonly stages: readonly FlowStage[]
  /** The track's cables that do not run from one of its stages to the next, by where they run. */
  readonly sides: readonly FlowSide[]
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
  /** One track for each run of modules that shares no cable with another. Empty when the server sent no layout. */
  readonly tracks: readonly FlowTrack[]
  /** The modules no cable of the patch touches, as the rack reads them. Empty without a layout. */
  readonly loose: readonly FlowStation[]
  /** The cables the layout does not place; null when there is none, and without a layout. */
  readonly unplaced: FlowCableGroup | null
  /** Modules the patch names that their source does not hold, in words. */
  readonly missing: readonly string[]
  /**
   * Queued wakes of the patch that no module the row draws receives: the patch has no layout, or the layout
   * does not hold the cable's receiving module. Null when there is none.
   */
  readonly queuedElsewhere: FlowQueued | null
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
  /** Why the queued wakes could not be read; null when they were read or the reader did not ask. */
  readonly queuedError: string | null
  /** Keepers whose queue the server could not read: a wake sent to one may be waiting without a mark. */
  readonly unreadQueues: readonly string[]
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
): BareStation {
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
          name: addr.name,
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
    // These source modules have no lamp of their own on the list.
    case 'fusion':
    case 'domain':
    case 'goal':
    case 'tool':
    case 'schedule':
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
    case 'FUSION_INPUT': case 'FUSION_PANEL': case 'FUSION_JUDGE': case 'FUSION_FINAL': case 'FUSION_OUTPUT':
    case 'SWITCH':
      return { kind: 'none' }
  }
}

function missingText(station: BareStation): string | null {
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
  const queued = queuedByReceiver(patch, input.snapshot.queuedWakes)
  // The receivers a station was drawn for. What is left over is said on the row.
  const drawnReceivers = new Set<string>()
  const stationQueued = (address: string): FlowQueued | null => {
    const addr = parseModuleAddr(address)
    const key = addr === null ? null : receiverKey(addr)
    if (key === null) return null
    drawnReceivers.add(key)
    return flowQueued(queued.byReceiver.get(key) ?? [], input.nowSec)
  }
  const stationAt = (placed: PatchbayPlacedModule): FlowStation => ({
    ...stationOf(placed.address, input, groupById, utilById, groupNameById, gateContext),
    queued: stationQueued(placed.address),
  })
  const tracks: FlowTrack[] = (hops?.tracks ?? []).map((track) => ({
    key: track.key,
    stages: track.stages.map(({ bay, arrival }) => ({ key: bay.bayId, arrival, stations: bay.modules.map(stationAt) })),
    sides: track.sides,
  }))
  const loose = (hops?.loose ?? []).map(stationAt)
  const missing = [
    ...new Set(
      [...tracks.flatMap((track) => track.stages.flatMap((stage) => stage.stations)), ...loose]
        .map(missingText)
        .filter((text) => text !== null),
    ),
  ]
  const queuedElsewhere = flowQueued(
    [
      ...queued.unplaced,
      ...[...queued.byReceiver].flatMap(([key, wakes]) => (drawnReceivers.has(key) ? [] : wakes)),
    ],
    input.nowSec,
  )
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
    tracks,
    loose,
    unplaced: hops?.unplaced ?? null,
    missing,
    queuedElsewhere,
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
    queuedError: queuedErrorOf(snapshot.queuedWakes),
    unreadQueues: unreadQueuesOf(snapshot.queuedWakes),
  }
}
