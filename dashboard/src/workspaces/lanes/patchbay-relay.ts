/**
 * Typed Relay GraphQL transport boundary for `PatchbayRack`.
 *
 * Uses compiled Relay artifacts (`Query.patchbay`, `Query.patchbayDraft` and
 * the closed-sum `Mutation` operations) over `core/relay-environment.ts` (`GET /graphql` with ETag 304
 * revalidation for reads, `POST /graphql` with CSRF header for mutations).
 * Zero unsafe `as T` casts; unknown enum `%future added value` fails closed.
 */

import {
  commitMutation,
  Environment,
  graphql,
  readInlineData,
  RecordSource,
  Store,
  type GraphQLTaggedNode,
  type MutationParameters,
} from 'relay-runtime'
import type { PatchbayCableWakesQuery } from '../../__generated__/PatchbayCableWakesQuery.graphql'
import type { PatchbayQueuedWakesQuery } from '../../__generated__/PatchbayQueuedWakesQuery.graphql'
import type { PatchbayDockQuery } from '../../__generated__/PatchbayDockQuery.graphql'
import type { PatchbayDockTargetsQuery } from '../../__generated__/PatchbayDockTargetsQuery.graphql'
import type { PatchbayRelayDeleteKeeperGroupMutation } from '../../__generated__/PatchbayRelayDeleteKeeperGroupMutation.graphql'
import type { PatchbayRelayDeletePatchMutation } from '../../__generated__/PatchbayRelayDeletePatchMutation.graphql'
import type { PatchbayRelayDraftQuery } from '../../__generated__/PatchbayRelayDraftQuery.graphql'
import type {
  PatchbayLaneArchetype,
  PatchbayRelayGenerateLaneCoverMutation,
} from '../../__generated__/PatchbayRelayGenerateLaneCoverMutation.graphql'
import patchbayGroupFragment, {
  type PatchbayRelayGroup_group$data,
  type PatchbayRelayGroup_group$key,
} from '../../__generated__/PatchbayRelayGroup_group.graphql'
import patchbayPatchFragment, {
  type PatchbayRelayPatch_patch$data,
  type PatchbayRelayPatch_patch$key,
} from '../../__generated__/PatchbayRelayPatch_patch.graphql'
import type { PatchbayRelayQuery } from '../../__generated__/PatchbayRelayQuery.graphql'
import type { PatchbayRelayReseatQuery } from '../../__generated__/PatchbayRelayReseatQuery.graphql'
import type { PatchbayRelaySaveKeeperGroupMutation } from '../../__generated__/PatchbayRelaySaveKeeperGroupMutation.graphql'
import type { PatchbayRelaySavePatchMutation } from '../../__generated__/PatchbayRelaySavePatchMutation.graphql'
import type { PatchbayRelaySetKeeperGroupMutation } from '../../__generated__/PatchbayRelaySetKeeperGroupMutation.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import {
  fetchRelayQuery,
  getRelayEnvironment,
  RelayTransportError,
} from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { decodeCableWakes, patchbayCableWakesQuery, type ReadCableWakes } from './patchbay-cable-wakes'
import { decodeQueuedWakes, patchbayQueuedWakesQuery, type ReadQueuedWakes } from './patchbay-queued-wakes'
import {
  decodeDockOutcome,
  decodeDockTargetsOutcome,
  dockAnswerInput,
  dockSubjectInput,
  dockTargetInput,
  patchbayDockQuery,
  patchbayDockTargetsQuery,
  type DockAnswer,
  type DockOutcome,
  type DockSubject,
  type DockTarget,
  type DockTargetsOutcome,
} from './patchbay-dock'
import type {
  LaneArchetype,
  PatchbayAddonPort,
  PatchbayCable,
  PatchbayCableGeometry,
  PatchbayGroup,
  PatchbayGroupMember,
  PatchbayInboxItem,
  PatchbayInsert,
  PatchbayJoinProgress,
  PatchbayMemberStatus,
  PatchbayModuleKind,
  PatchbayOutJack,
  PatchbayPatch,
  PatchbayPendingDelivery,
  PatchbayRackLayout,
  PatchbayRefusedFile,
  PatchbaySnapshot,
  PatchbayToolPort,
  PatchbayUnresolvedKeeper,
  PatchbayUnresolvedStatus,
  PatchbayUtility,
  PatchbayUtilityKind,
  PatchbayWakeMode,
} from './patchbay-model'

export type SavePatchOutcome =
  | { readonly kind: 'saved'; readonly patch: PatchbayPatch }
  | { readonly kind: 'validation_failure'; readonly reason: string }
  | { readonly kind: 'authority_denied'; readonly reason: string }
  /** `createOnly` found a patch file that already holds the id. Nothing was written. */
  | { readonly kind: 'already_exists'; readonly id: string }
  /** The server could not read or write its patches directory or file. Nothing was written. */
  | { readonly kind: 'storage_failure'; readonly reason: string }

/** The editor's unsaved patch document, as it is sent to the server. */
export interface PatchbayDraftDocument {
  readonly id: string
  readonly toml: string
}

/** The editor's unsaved document as the server reads it. */
export type DraftViewOutcome =
  | { readonly kind: 'viewed'; readonly patch: PatchbayPatch }
  | { readonly kind: 'validation_failure'; readonly reason: string }

export type DeletePatchOutcome =
  | { readonly kind: 'deleted'; readonly id: string }
  | { readonly kind: 'not_found'; readonly id: string }
  | { readonly kind: 'authority_denied'; readonly reason: string }
  | { readonly kind: 'validation_failure'; readonly reason: string }
  | { readonly kind: 'storage_failure'; readonly reason: string }

export type SaveGroupOutcome =
  | { readonly kind: 'saved'; readonly group: PatchbayGroup }
  | { readonly kind: 'validation_failure'; readonly reason: string }
  | { readonly kind: 'authority_denied'; readonly reason: string }

export type DeleteGroupOutcome =
  | { readonly kind: 'deleted'; readonly id: string }
  | { readonly kind: 'not_found'; readonly id: string }
  | { readonly kind: 'group_has_members'; readonly id: string; readonly members: readonly string[] }
  | { readonly kind: 'validation_failure'; readonly reason: string }
  | { readonly kind: 'authority_denied'; readonly reason: string }

export type SetKeeperGroupOutcome =
  | { readonly kind: 'updated'; readonly keeperName: string; readonly groupId: string | null }
  | { readonly kind: 'group_not_found'; readonly reason: string }
  | { readonly kind: 'keeper_not_found'; readonly reason: string }
  | { readonly kind: 'validation_failure'; readonly reason: string }

export interface GenerateLaneCoverInput {
  readonly title: string
  readonly archetype: LaneArchetype | null
  readonly topic: string | null
}

export type GenerateLaneCoverOutcome =
  | { readonly kind: 'generated'; readonly coverUrl: string; readonly runtimeId: string }
  | { readonly kind: 'unavailable'; readonly reason: string }
  | { readonly kind: 'validation_failure'; readonly reason: string }

export interface SaveGroupInput {
  readonly id: string
  /** A new group must not replace a file created after the last read. */
  readonly createOnly: boolean
  readonly name: string
  readonly description: string
  readonly instructions: string
  readonly goals: readonly string[]
}

export interface PatchbayTransport {
  readonly loadSnapshot: (signal: AbortSignal) => Promise<Result<PatchbaySnapshot, ApiError>>
  /** `createOnly` is true for a patch that was never saved: the server then
   *  refuses the save when the id is already used, and replaces nothing. */
  readonly savePatch: (id: string, toml: string, createOnly: boolean) => Promise<Result<SavePatchOutcome, ApiError>>
  readonly deletePatch: (id: string) => Promise<Result<DeletePatchOutcome, ApiError>>
  readonly saveGroup: (input: SaveGroupInput) => Promise<Result<SaveGroupOutcome, ApiError>>
  readonly deleteGroup: (id: string) => Promise<Result<DeleteGroupOutcome, ApiError>>
  readonly setKeeperGroup?: (keeperName: string, groupId: string | null) => Promise<Result<SetKeeperGroupOutcome, ApiError>>
  readonly generateLaneCover?: (input: GenerateLaneCoverInput) => Promise<Result<GenerateLaneCoverOutcome, ApiError>>
  /** Reads an unsaved document as a patch, laid out on its stages. Nothing is
   *  stored. A transport without it can show only what is already stored. */
  readonly viewDraft?: (id: string, toml: string, signal: AbortSignal) => Promise<Result<DraftViewOutcome, ApiError>>
  /** Puts the module `occupant` in every place the unsaved document `draft`
   *  names the module `seat`. Nothing is stored: the answer is the document
   *  after the change, or why the server does not read it as a patch. */
  readonly reseat?: (
    draft: PatchbayDraftDocument,
    seat: string,
    occupant: string,
    signal: AbortSignal,
  ) => Promise<Result<DraftViewOutcome, ApiError>>
  /** Works out one drop on the unsaved document `draft`. Nothing is stored:
   *  a docked answer carries the document after the drop. `answers` are the
   *  answers to the questions an earlier call for the same drop came back with. */
  readonly dock?: (
    draft: PatchbayDraftDocument,
    subject: DockSubject,
    target: DockTarget,
    answers: readonly DockAnswer[],
    signal: AbortSignal,
  ) => Promise<Result<DockOutcome, ApiError>>
  /** Says which of `targets` take what is dragged over `draft`, in the order sent. */
  readonly dockTargets?: (
    draft: PatchbayDraftDocument,
    subject: DockSubject,
    targets: readonly DockTarget[],
    signal: AbortSignal,
  ) => Promise<Result<DockTargetsOutcome, ApiError>>
  /** The newest Keeper wakes a saved patch's cable asked for. A transport without it shows no wake log. */
  readonly cableWakes?: ReadCableWakes
  /** The saved cables' wakes still in a Keeper's queue. A transport without it marks no wake as waiting. */
  readonly queuedWakes?: ReadQueuedWakes
}

const patchbayRelayGroupFragment = graphql`
  fragment PatchbayRelayGroup_group on PatchbayGroup @inline {
    id
    name
    description
    instructions
    goals
    members {
      name
      status
    }
    inboxDepth
    inboxItems {
      itemId
      eventId
      source
      subjectKey
      fact
      wake
      excludeActor
      cableId
      patchId
    }
    outJacks {
      jack
      produced
    }
  }
`

const patchbayRelayPatchFragment = graphql`
  fragment PatchbayRelayPatch_patch on PatchbayPatch @inline {
    id
    name
    description
    enabled
    operatorAuthority
    archetype
    cover
    mounted
    bays {
      bayId
      title
      modules
    }
    layout {
      bays {
        index
        bayId
        title
        pinned
        modules {
          address
          kind
          slotIndex
        }
      }
      cables {
        cableId
        geometry
        fromBay
        fromSlot
        toBay
        toSlot
      }
    }
    toml
    utilities {
      id
      kind
      fusionPreset
      fusionMember
      slots
      gate
      branches {
        branch
        whenFilter
      }
      joinProgress {
        subjectKey
        arrived
        total
        arrivedSlots
      }
    }
    cables {
      id
      fromJack
      fromJackProduced
      toJack
      wake
      whenFilter
      excludeActor
      gate
      lastDigest
      lastSubjectKey
      lastFiredAt
    }
    inserts {
      id
      targetScope
      point
      handlerAddon
      gate
    }
  }
`

/** A `PatchbayDraftResult` as a query hands it over. */
type DraftResultPayload =
  | { readonly __typename: 'PatchbayDraftView'; readonly patch: PatchbayRelayPatch_patch$key }
  | { readonly __typename: 'PatchValidationFailure'; readonly reason: string }
  | { readonly __typename: '%other' }

/** Reads a `PatchbayDraftResult`: the document as a patch, or why it is not
 *  one. `field` names the query field in the error of a payload that cannot be read. */
function draftViewOutcome(payload: DraftResultPayload, field: string): Result<DraftViewOutcome, ApiError> {
  try {
    switch (payload.__typename) {
      case 'PatchbayDraftView':
        return ok({
          kind: 'viewed',
          patch: mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, payload.patch)),
        })
      case 'PatchValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown PatchbayDraftResult: ${payload.__typename}`))
    }
  } catch (cause) {
    return err(failClosedDecode(cause instanceof Error ? cause.message : `Invalid ${field} payload`, cause))
  }
}

const patchbayRelayDraftQuery = graphql`
  query PatchbayRelayDraftQuery($patchId: String!, $toml: String!) {
    patchbayDraft(patchId: $patchId, toml: $toml) {
      __typename
      ... on PatchbayDraftView {
        patch {
          ...PatchbayRelayPatch_patch
        }
      }
      ... on PatchValidationFailure {
        reason
      }
    }
  }
`

const patchbayRelayReseatQuery = graphql`
  query PatchbayRelayReseatQuery($patchId: String!, $toml: String!, $seat: String!, $occupant: String!) {
    patchbayReseat(patchId: $patchId, toml: $toml, seat: $seat, occupant: $occupant) {
      __typename
      ... on PatchbayDraftView {
        patch {
          ...PatchbayRelayPatch_patch
        }
      }
      ... on PatchValidationFailure {
        reason
      }
    }
  }
`

const patchbayRelayQuery = graphql`
  query PatchbayRelayQuery {
    patchbay {
      groups {
        ...PatchbayRelayGroup_group
      }
      refusedGroups {
        idOrFile
        reason
        detail
      }
      unresolvedKeepers {
        keeperName
        rawGroup
        status
        detail
      }
      patches {
        ...PatchbayRelayPatch_patch
      }
      refusedPatches {
        idOrFile
        reason
        detail
      }
      templates {
        templateId
        patch {
          ...PatchbayRelayPatch_patch
        }
      }
      refusedTemplates {
        idOrFile
        reason
        detail
      }
      availableTools {
        toolName
        category
        outPorts
      }
      availableAddons {
        runId
        installationId
        enabled
        title
        outputs
        actions
        inPorts
        outPorts
        outJacks {
          jack
          produced
        }
      }
      outJacks {
        jack
        produced
      }
      goalThroughput {
        linkedGoalIds
      }
      state {
        __typename
        ... on PatchbayStateAbsent {
          absent
        }
        ... on PatchbayStateLoaded {
          loaded
        }
        ... on PatchbayStateMalformed {
          detail
        }
        ... on PatchbayStateUnreadable {
          detail
        }
      }
      pendingDeliveries {
        deliveryId
        patchId
        cableId
        fromJack
        toJack
        plannedAt
        eventId
        target
        status
        detail
      }
      configuredKeeperNames
      aiCoverAvailable
    }
  }
`

const patchbaySavePatchMutation = graphql`
  mutation PatchbayRelaySavePatchMutation($id: String!, $toml: String!, $createOnly: Boolean!) {
    savePatch(id: $id, toml: $toml, createOnly: $createOnly) {
      __typename
      ... on SavePatchSuccess {
        patch {
          ...PatchbayRelayPatch_patch
        }
      }
      ... on PatchAlreadyExists {
        id
      }
      ... on PatchValidationFailure {
        reason
      }
      ... on PatchAuthorityDenied {
        reason
      }
      ... on PatchStorageFailure {
        reason
      }
    }
  }
`

const patchbayDeletePatchMutation = graphql`
  mutation PatchbayRelayDeletePatchMutation($id: String!) {
    deletePatch(id: $id) {
      __typename
      ... on DeletePatchSuccess {
        id
      }
      ... on PatchNotFound {
        id
      }
      ... on PatchAuthorityDenied {
        reason
      }
      ... on PatchValidationFailure {
        reason
      }
      ... on PatchStorageFailure {
        reason
      }
    }
  }
`

const patchbaySaveKeeperGroupMutation = graphql`
  mutation PatchbayRelaySaveKeeperGroupMutation(
    $id: String!
    $createOnly: Boolean!
    $name: String!
    $description: String!
    $instructions: String!
    $goals: [String!]!
  ) {
    saveKeeperGroup(
      id: $id
      createOnly: $createOnly
      name: $name
      description: $description
      instructions: $instructions
      goals: $goals
    ) {
      __typename
      ... on SaveKeeperGroupSuccess {
        group {
          ...PatchbayRelayGroup_group
        }
      }
      ... on KeeperGroupValidationFailure {
        reason
      }
    }
  }
`

const patchbayDeleteKeeperGroupMutation = graphql`
  mutation PatchbayRelayDeleteKeeperGroupMutation($id: String!) {
    deleteKeeperGroup(id: $id) {
      __typename
      ... on DeleteKeeperGroupSuccess {
        id
      }
      ... on GroupHasMembers {
        id
        members
      }
      ... on KeeperGroupNotFound {
        id
      }
      ... on KeeperGroupValidationFailure {
        reason
      }
    }
  }
`

const patchbaySetKeeperGroupMutation = graphql`
  mutation PatchbayRelaySetKeeperGroupMutation($groupId: String, $keeperName: String!) {
    setKeeperGroup(groupId: $groupId, keeperName: $keeperName) {
      __typename
      ... on SetKeeperGroupSuccess {
        keeperName
        groupId
      }
      ... on KeeperGroupNotFound {
        id
      }
      ... on KeeperProfileNotFound {
        keeperName
      }
      ... on KeeperGroupValidationFailure {
        reason
      }
    }
  }
`

const patchbayGenerateLaneCoverMutation = graphql`
  mutation PatchbayRelayGenerateLaneCoverMutation(
    $archetype: PatchbayLaneArchetype
    $title: String!
    $topic: String
  ) {
    generateLaneCover(archetype: $archetype, title: $title, topic: $topic) {
      __typename
      ... on GenerateLaneCoverSuccess {
        coverUrl
        runtimeId
      }
      ... on LaneCoverGeneratorUnavailable {
        reason
      }
      ... on LaneCoverValidationFailure {
        reason
      }
    }
  }
`

// Keep local references live so TS `noUnusedLocals` treats the compiler-transformed
// tagged fragment literals identically to the imported fragment artifacts.
void patchbayRelayGroupFragment
void patchbayRelayPatchFragment

function failClosedDecode(message: string, cause?: unknown): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
    ...(cause !== undefined ? { cause } : {}),
  }
}

function mapMemberStatus(raw: string): PatchbayMemberStatus {
  if (raw === 'IDLE' || raw === 'BUSY') return raw
  throw new Error(`Unknown PatchbayMemberStatus: ${raw}`)
}

function mapUnresolvedStatus(raw: string): PatchbayUnresolvedStatus {
  if (raw === 'MISSING_GROUP' || raw === 'INVALID_REFERENCE' || raw === 'UNREADABLE_GROUP') {
    return raw
  }
  throw new Error(`Unknown PatchbayUnresolvedStatus: ${raw}`)
}

function mapUtilityKind(raw: string): PatchbayUtilityKind {
  switch (raw) {
    case 'JOIN': case 'GATE': case 'SWITCH':
    case 'FUSION_INPUT': case 'FUSION_PANEL': case 'FUSION_JUDGE': case 'FUSION_FINAL': case 'FUSION_OUTPUT':
      return raw
  }
  throw new Error(`Unknown PatchbayUtilityKind: ${raw}`)
}

function mapModuleKind(raw: string): PatchbayModuleKind {
  switch (raw) {
    case 'KEEPER':
    case 'GROUP':
    case 'GOAL':
    case 'TASKS':
    case 'VERIFIER':
    case 'FUSION':
    case 'BOARD':
    case 'SCHEDULE':
    case 'ADDON':
    case 'TOOL':
    case 'UTILITY':
      return raw
    default:
      throw new Error(`Unknown PatchbayModuleKind: ${raw}`)
  }
}

function mapCableGeometry(raw: string): PatchbayCableGeometry {
  if (raw === 'FORWARD' || raw === 'INTRA_BAY' || raw === 'FEEDBACK') return raw
  throw new Error(`Unknown PatchbayCableGeometry: ${raw}`)
}

function mapLayout(layout: NonNullable<PatchbayRelayPatch_patch$data['layout']>): PatchbayRackLayout {
  return {
    bays: layout.bays.map((bay) => ({
      index: bay.index,
      bayId: bay.bayId,
      title: bay.title,
      pinned: bay.pinned,
      modules: bay.modules.map((placed) => ({
        address: placed.address,
        kind: mapModuleKind(placed.kind),
        slotIndex: placed.slotIndex,
      })),
    })),
    cables: layout.cables.map((routed) => ({
      cableId: routed.cableId,
      geometry: mapCableGeometry(routed.geometry),
      fromBay: routed.fromBay,
      fromSlot: routed.fromSlot,
      toBay: routed.toBay,
      toSlot: routed.toSlot,
    })),
  }
}

function mapWakeMode(raw: string): PatchbayWakeMode {
  if (raw === 'NOW' || raw === 'STEER' || raw === 'AT_TICK' || raw === 'CARRY') return raw
  throw new Error(`Unknown PatchbayWakeMode: ${raw}`)
}

function mapLaneArchetype(raw: string | null | undefined): LaneArchetype | null {
  if (raw === null || raw === undefined) return null
  switch (raw) {
    case 'GOAL':
      return 'goal'
    case 'PIPELINE':
      return 'pipeline'
    case 'WATCH':
      return 'watch'
    case 'SOLO':
      return 'solo'
    default:
      throw new Error(`Unknown PatchbayLaneArchetype: ${raw}`)
  }
}

function toGraphqlLaneArchetype(raw: LaneArchetype | null): PatchbayLaneArchetype | null {
  if (raw === null) return null
  switch (raw) {
    case 'goal':
      return 'GOAL'
    case 'pipeline':
      return 'PIPELINE'
    case 'watch':
      return 'WATCH'
    case 'solo':
      return 'SOLO'
  }
}

/**
 * Normalizes a canonical full jack address (`tool:x.out.succeeded`) or bare
 * port name (`succeeded`) to the bare port suffix for UI jack construction.
 */
export function normalizeOutPortSuffix(raw: string): string {
  const marker = raw.lastIndexOf('.out.')
  return marker >= 0 ? raw.slice(marker + 5) : raw
}

export function normalizeInPortSuffix(raw: string): string {
  const marker = raw.lastIndexOf('.in.')
  return marker >= 0 ? raw.slice(marker + 4) : raw
}

function mapOutJack(j: { readonly jack: string; readonly produced: boolean }): PatchbayOutJack {
  return { jack: j.jack, produced: j.produced }
}

function mapGroup(g: PatchbayRelayGroup_group$data): PatchbayGroup {
  const members: PatchbayGroupMember[] = g.members.map((m) => ({
    name: m.name,
    status: mapMemberStatus(m.status),
  }))
  const inboxItems: PatchbayInboxItem[] = g.inboxItems.map((it) => ({
    eventId: it.eventId,
    patchId: it.patchId,
    subjectKey: it.subjectKey,
    cableId: it.cableId,
    actor: it.excludeActor ?? null,
  }))
  return {
    id: g.id,
    name: g.name,
    description: g.description,
    instructions: g.instructions,
    goals: [...g.goals],
    members,
    inboxDepth: g.inboxDepth,
    inboxItems,
    outJacks: g.outJacks.map(mapOutJack),
  }
}

function mapPatch(p: PatchbayRelayPatch_patch$data): PatchbayPatch {
  const utilities: PatchbayUtility[] = p.utilities.map((u) => {
    const slots = [...u.slots]
    const joinProgress: PatchbayJoinProgress[] = u.joinProgress.map((jp) => ({
      subjectKey: jp.subjectKey,
      arrivedSlots: [...jp.arrivedSlots],
      requiredSlots: slots,
      arrivedCount: jp.arrived,
      requiredCount: jp.total,
    }))
    const fields = {
      id: u.id,
      slots,
      gate: u.gate ?? null,
      branches: u.branches.map((b) => `${b.branch}=${b.whenFilter}`),
      joinProgress,
    }
    const kind = mapUtilityKind(u.kind)
    switch (kind) {
      case 'JOIN': case 'GATE': case 'SWITCH': return { ...fields, kind }
      case 'FUSION_INPUT': case 'FUSION_FINAL': case 'FUSION_OUTPUT':
        if (!u.fusionPreset || u.fusionMember != null) throw new Error(`Invalid Fusion binding for ${u.id}`)
        return { ...fields, kind, fusionPreset: u.fusionPreset }
      case 'FUSION_PANEL': case 'FUSION_JUDGE':
        if (!u.fusionPreset || !u.fusionMember) throw new Error(`Missing named Fusion seat for ${u.id}`)
        return { ...fields, kind, fusionPreset: u.fusionPreset, fusionMember: u.fusionMember }
    }
  })
  const cables: PatchbayCable[] = p.cables.map((c) => ({
    id: c.id,
    fromJack: c.fromJack,
    toJack: c.toJack,
    wake: mapWakeMode(c.wake),
    whenFilter: c.whenFilter,
    excludeActor: c.excludeActor,
    gate: c.gate ?? null,
    lastDigest: c.lastDigest ?? null,
    lastSubjectKey: c.lastSubjectKey ?? null,
    lastFiredAt: c.lastFiredAt ?? null,
    fromJackProduced: c.fromJackProduced,
  }))
  const inserts: PatchbayInsert[] = p.inserts.map((ins) => ({
    id: ins.id,
    scope: ins.targetScope,
    point: ins.point,
    addon: ins.handlerAddon ?? null,
    gate: ins.gate ?? null,
  }))
  return {
    id: p.id,
    name: p.name,
    description: p.description,
    enabled: p.enabled,
    operatorAuthority: p.operatorAuthority,
    archetype: mapLaneArchetype(p.archetype),
    cover: p.cover ?? null,
    mounted: [...p.mounted],
    bays: p.bays.map((bay) => ({ bayId: bay.bayId, title: bay.title, modules: [...bay.modules] })),
    ...(p.layout !== null && p.layout !== undefined ? { layout: mapLayout(p.layout) } : {}),
    toml: p.toml,
    utilities,
    cables,
    inserts,
  }
}

function mapRefused(f: { readonly idOrFile: string; readonly reason: string; readonly detail: string }): PatchbayRefusedFile {
  return {
    idOrFile: f.idOrFile,
    reason: f.reason,
    detail: f.detail.length > 0 ? f.detail : null,
  }
}

/** The snapshot's error banner text: the load failure detail, or null when the state loaded or was absent. */
function patchbayStateErrorOf(state: PatchbayRelayQuery['response']['patchbay']['state']): string | null {
  switch (state.__typename) {
    case 'PatchbayStateMalformed':
    case 'PatchbayStateUnreadable':
      return state.detail
    case 'PatchbayStateAbsent':
    case 'PatchbayStateLoaded':
      return null
    default:
      return `Unknown patchbay state (${state.__typename})`
  }
}

function mapPendingDelivery(
  row: NonNullable<PatchbayRelayQuery['response']['patchbay']['pendingDeliveries']>[number],
): PatchbayPendingDelivery {
  const { status } = row
  switch (status) {
    case 'READY':
    case 'RECEIVER_REFUSED':
    case 'AWAITING_RECEIPT':
    case 'OUTCOME_UNKNOWN':
    case 'AUTHORITY_UNVERIFIED':
    case 'AUTHORITY_UNAVAILABLE':
    case 'AUTHORITY_CHANGED':
    case 'WORKER_NOT_READY':
    case 'REQUEST_TARGET_CONFLICT':
      return { ...row, status, fromJack: row.fromJack ?? null, toJack: row.toJack ?? null, detail: row.detail ?? null }
    default:
      throw new Error(`Unknown PatchbayDeliveryStatus: ${status}`)
  }
}

function mapRelaySnapshot(data: PatchbayRelayQuery['response']['patchbay']): PatchbaySnapshot {
  const groups = data.groups.map((ref) =>
    mapGroup(readInlineData<PatchbayRelayGroup_group$key>(patchbayGroupFragment, ref)),
  )
  const patches = data.patches.map((ref) =>
    mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, ref)),
  )
  const unresolvedKeepers: PatchbayUnresolvedKeeper[] = data.unresolvedKeepers.map((u) => ({
    keeperName: u.keeperName,
    groupRef: u.rawGroup,
    status: mapUnresolvedStatus(u.status),
    detail: u.detail ?? null,
  }))
  const availableTools: PatchbayToolPort[] = data.availableTools.map((t) => ({
    toolName: t.toolName,
    category: t.category,
    outPorts: t.outPorts.map(normalizeOutPortSuffix),
  }))
  const availableAddons: PatchbayAddonPort[] = data.availableAddons.map((a) => ({
    runId: a.runId,
    installationId: a.installationId,
    outputs: [...a.outputs],
    actions: [...a.actions],
    inPorts: a.inPorts.map(normalizeInPortSuffix),
    outPorts: a.outPorts.map(normalizeOutPortSuffix),
    outJacks: a.outJacks.map(mapOutJack),
  }))
  return {
    groups,
    refusedGroups: data.refusedGroups.map(mapRefused),
    unresolvedKeepers,
    patches,
    refusedPatches: data.refusedPatches.map(mapRefused),
    templates: data.templates.map((template) => ({
      templateId: template.templateId,
      patch: mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, template.patch)),
    })),
    refusedTemplates: data.refusedTemplates.map(mapRefused),
    availableTools,
    availableAddons,
    outJacks: data.outJacks.map(mapOutJack),
    configuredKeeperNames: [...data.configuredKeeperNames],
    aiCoverAvailable: data.aiCoverAvailable,
    goalThroughput: {
      linkedGoalIds: [...data.goalThroughput.linkedGoalIds],
    },
    stateError: patchbayStateErrorOf(data.state),
    pendingDeliveries: data.pendingDeliveries?.map(mapPendingDelivery) ?? null,
  }
}

let cachedBaseEnv: Environment | null = null
let cachedPatchbayEnv: Environment | null = null

/**
 * Returns an epoch-scoped Relay `Environment` sharing `core/relay-environment`'s
 * network layer (`GET /graphql` with ETag 304 for reads, `POST /graphql` for
 * mutations) whose `getDataID` scopes non-`Node` `Patchbay*` records by parent
 * path. `PatchbayCable`, `PatchbayUtility`, `PatchbayInsert`, `PatchbayPatch`,
 * and `PatchbayGroup` carry local slug `id: String!` fields that may legitimately
 * repeat across patches or between a patch and a group.
 */
function getPatchbayEnvironment(): Environment {
  const base = getRelayEnvironment()
  if (cachedPatchbayEnv !== null && cachedBaseEnv === base) {
    return cachedPatchbayEnv
  }
  cachedBaseEnv = base
  cachedPatchbayEnv = new Environment({
    network: base.getNetwork(),
    store: new Store(new RecordSource()),
    getDataID: () => undefined,
  })
  return cachedPatchbayEnv
}

function commitRelayMutation<TMutation extends MutationParameters>(
  mutation: GraphQLTaggedNode,
  variables: TMutation['variables'],
): Promise<Result<TMutation['response'], ApiError>> {
  const startEpoch = currentSessionEpoch()
  const environment = getPatchbayEnvironment()
  return new Promise<Result<TMutation['response'], ApiError>>((resolvePromise) => {
    commitMutation<TMutation>(environment, {
      mutation,
      variables,
      onCompleted(response, errors) {
        if (!isEpochCurrent(startEpoch)) {
          resolvePromise(
            err({
              kind: 'epoch_stale',
              status: null,
              code: 'epoch_stale',
              message: 'Session changed during mutation',
              retryable: false,
            }),
          )
          return
        }
        if (errors && errors.length > 0) {
          resolvePromise(
            err({
              kind: 'server',
              status: 200,
              code: 'graphql_error',
              message: errors[0]?.message ?? 'GraphQL mutation error',
              retryable: false,
            }),
          )
          return
        }
        resolvePromise(ok(response))
      },
      onError(error) {
        if (error instanceof RelayTransportError) {
          resolvePromise(err(error.apiError))
          return
        }
        resolvePromise(
          err({
            kind: 'decode',
            status: null,
            code: 'relay_error',
            message: error.message,
            retryable: false,
            cause: error,
          }),
        )
      },
    })
  })
}

export const defaultPatchbayTransport: PatchbayTransport = {
  async loadSnapshot(signal) {
    const res = await fetchRelayQuery<PatchbayRelayQuery>(
      patchbayRelayQuery,
      {},
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    try {
      return ok(mapRelaySnapshot(res.value.patchbay))
    } catch (cause) {
      return err(failClosedDecode(cause instanceof Error ? cause.message : 'Invalid patchbay payload', cause))
    }
  },

  async savePatch(id, toml, createOnly) {
    const res = await commitRelayMutation<PatchbayRelaySavePatchMutation>(
      patchbaySavePatchMutation,
      { id, toml, createOnly },
    )
    if (!res.ok) return res
    const payload = res.value.savePatch
    try {
      switch (payload.__typename) {
        case 'SavePatchSuccess':
          return ok({
            kind: 'saved',
            patch: mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, payload.patch)),
          })
        case 'PatchValidationFailure':
          return ok({ kind: 'validation_failure', reason: payload.reason })
        case 'PatchAuthorityDenied':
          return ok({ kind: 'authority_denied', reason: payload.reason })
        case 'PatchAlreadyExists':
          return ok({ kind: 'already_exists', id: payload.id })
        case 'PatchStorageFailure':
          return ok({ kind: 'storage_failure', reason: payload.reason })
        default:
          return err(failClosedDecode(`Unknown SavePatchResult: ${payload.__typename}`))
      }
    } catch (cause) {
      return err(failClosedDecode(cause instanceof Error ? cause.message : 'Invalid savePatch payload', cause))
    }
  },

  async deletePatch(id) {
    const res = await commitRelayMutation<PatchbayRelayDeletePatchMutation>(patchbayDeletePatchMutation, { id })
    if (!res.ok) return res
    const payload = res.value.deletePatch
    switch (payload.__typename) {
      case 'DeletePatchSuccess':
        return ok({ kind: 'deleted', id: payload.id })
      case 'PatchNotFound':
        return ok({ kind: 'not_found', id: payload.id })
      case 'PatchAuthorityDenied':
        return ok({ kind: 'authority_denied', reason: payload.reason })
      case 'PatchValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      case 'PatchStorageFailure':
        return ok({ kind: 'storage_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown DeletePatchResult: ${payload.__typename}`))
    }
  },

  async saveGroup(input) {
    const res = await commitRelayMutation<PatchbayRelaySaveKeeperGroupMutation>(patchbaySaveKeeperGroupMutation, {
      id: input.id,
      createOnly: input.createOnly,
      name: input.name,
      description: input.description,
      instructions: input.instructions,
      goals: [...input.goals],
    })
    if (!res.ok) return res
    const payload = res.value.saveKeeperGroup
    try {
      switch (payload.__typename) {
        case 'SaveKeeperGroupSuccess':
          return ok({
            kind: 'saved',
            group: mapGroup(readInlineData<PatchbayRelayGroup_group$key>(patchbayGroupFragment, payload.group)),
          })
        case 'KeeperGroupValidationFailure':
          return ok({ kind: 'validation_failure', reason: payload.reason })
        default:
          return err(failClosedDecode(`Unknown SaveKeeperGroupResult: ${payload.__typename}`))
      }
    } catch (cause) {
      return err(failClosedDecode(cause instanceof Error ? cause.message : 'Invalid saveKeeperGroup payload', cause))
    }
  },

  async deleteGroup(id) {
    const res = await commitRelayMutation<PatchbayRelayDeleteKeeperGroupMutation>(patchbayDeleteKeeperGroupMutation, { id })
    if (!res.ok) return res
    const payload = res.value.deleteKeeperGroup
    switch (payload.__typename) {
      case 'DeleteKeeperGroupSuccess':
        return ok({ kind: 'deleted', id: payload.id })
      case 'GroupHasMembers':
        return ok({ kind: 'group_has_members', id: payload.id, members: [...payload.members] })
      case 'KeeperGroupNotFound':
        return ok({ kind: 'not_found', id: payload.id })
      case 'KeeperGroupValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown DeleteKeeperGroupResult: ${payload.__typename}`))
    }
  },

  async setKeeperGroup(keeperName, groupId) {
    const res = await commitRelayMutation<PatchbayRelaySetKeeperGroupMutation>(
      patchbaySetKeeperGroupMutation,
      { groupId, keeperName },
    )
    if (!res.ok) return res
    const payload = res.value.setKeeperGroup
    switch (payload.__typename) {
      case 'SetKeeperGroupSuccess':
        return ok({
          kind: 'updated',
          keeperName: payload.keeperName,
          groupId: payload.groupId ?? null,
        })
      case 'KeeperGroupNotFound':
        return ok({ kind: 'group_not_found', reason: `그룹을 찾을 수 없습니다: ${payload.id}` })
      case 'KeeperProfileNotFound':
        return ok({ kind: 'keeper_not_found', reason: `Keeper를 찾을 수 없습니다: ${payload.keeperName}` })
      case 'KeeperGroupValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown SetKeeperGroupResult: ${payload.__typename}`))
    }
  },

  async generateLaneCover(input) {
    const res = await commitRelayMutation<PatchbayRelayGenerateLaneCoverMutation>(
      patchbayGenerateLaneCoverMutation,
      {
        archetype: toGraphqlLaneArchetype(input.archetype),
        title: input.title,
        topic: input.topic,
      },
    )
    if (!res.ok) return res
    const payload = res.value.generateLaneCover
    switch (payload.__typename) {
      case 'GenerateLaneCoverSuccess':
        return ok({
          kind: 'generated',
          coverUrl: payload.coverUrl,
          runtimeId: payload.runtimeId,
        })
      case 'LaneCoverGeneratorUnavailable':
        return ok({ kind: 'unavailable', reason: payload.reason })
      case 'LaneCoverValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown GenerateLaneCoverResult: ${payload.__typename}`))
    }
  },

  async viewDraft(id, toml, signal) {
    const res = await fetchRelayQuery<PatchbayRelayDraftQuery>(
      patchbayRelayDraftQuery,
      { patchId: id, toml },
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    return draftViewOutcome(res.value.patchbayDraft, 'patchbayDraft')
  },

  async reseat(draft, seat, occupant, signal) {
    const res = await fetchRelayQuery<PatchbayRelayReseatQuery>(
      patchbayRelayReseatQuery,
      { patchId: draft.id, toml: draft.toml, seat, occupant },
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    return draftViewOutcome(res.value.patchbayReseat, 'patchbayReseat')
  },

  async dock(draft, subject, target, answers, signal) {
    const res = await fetchRelayQuery<PatchbayDockQuery>(
      patchbayDockQuery,
      {
        patchId: draft.id,
        toml: draft.toml,
        subject: dockSubjectInput(subject),
        target: dockTargetInput(target),
        answers: answers.map(dockAnswerInput),
      },
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    try {
      const outcome = decodeDockOutcome(res.value.patchbayDock, (patch) =>
        mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, patch)),
      )
      return outcome.ok ? outcome : err(failClosedDecode(outcome.error))
    } catch (cause) {
      return err(failClosedDecode(cause instanceof Error ? cause.message : 'Invalid patchbayDock payload', cause))
    }
  },

  async dockTargets(draft, subject, targets, signal) {
    const res = await fetchRelayQuery<PatchbayDockTargetsQuery>(
      patchbayDockTargetsQuery,
      {
        patchId: draft.id,
        toml: draft.toml,
        subject: dockSubjectInput(subject),
        targets: targets.map(dockTargetInput),
      },
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    const outcome = decodeDockTargetsOutcome(res.value.patchbayDockTargets)
    return outcome.ok ? outcome : err(failClosedDecode(outcome.error))
  },

  async cableWakes(patchId, cableId, limit, signal) {
    const res = await fetchRelayQuery<PatchbayCableWakesQuery>(
      patchbayCableWakesQuery,
      { patchId, cableId, limit },
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    const outcome = decodeCableWakes(res.value.patchbayCableWakes)
    return outcome.ok ? outcome : err(failClosedDecode(outcome.error))
  },

  async queuedWakes(signal) {
    const res = await fetchRelayQuery<PatchbayQueuedWakesQuery>(
      patchbayQueuedWakesQuery,
      {},
      { signal, environment: getPatchbayEnvironment() },
    )
    if (!res.ok) return res
    // The flow rows' snapshot read waits on this one, so an answer of another shape must come back as a
    // failed read. Thrown, it would take the snapshot down with it.
    try {
      const outcome = decodeQueuedWakes(res.value.patchbayQueuedWakes)
      return outcome.ok ? outcome : err(failClosedDecode(outcome.error))
    } catch (cause) {
      return err(failClosedDecode(cause instanceof Error ? cause.message : 'Invalid queued wakes payload', cause))
    }
  },
}
