/**
 * Typed Relay GraphQL transport boundary for the rack and Add-ons.
 *
 * Uses compiled Relay artifacts (`Query.patchbay`, `Query.patchbayDraft` and
 * the closed-sum `Mutation` operations) over `core/relay-environment.ts` (`GET /graphql` with ETag 304
 * revalidation for reads, `POST /graphql` with CSRF header for mutations).
 * Zero unsafe `as T` casts; unknown enum `%future added value` fails closed.
 */

import { graphql, readInlineData } from 'relay-runtime'
import { patchPlanner, rehearseDraft, type PatchPlanner, type Rehearse } from '../api/patchbay-plan-wire'
import { fetchCablePassages } from '../api/patchbay-cable-passages'
import { readApprovalRoute, type ApprovalRoute } from '../api/dashboard-gate-read'
import type { PatchbayRelayCancelCheckRunMutation } from '../__generated__/PatchbayRelayCancelCheckRunMutation.graphql'
import type { PatchbayDockQuery } from '../__generated__/PatchbayDockQuery.graphql'
import type { PatchbayDockTargetsQuery } from '../__generated__/PatchbayDockTargetsQuery.graphql'
import type { PatchbayRelayDeleteKeeperGroupMutation } from '../__generated__/PatchbayRelayDeleteKeeperGroupMutation.graphql'
import type { PatchbayRelayDeletePatchMutation } from '../__generated__/PatchbayRelayDeletePatchMutation.graphql'
import type { PatchbayRelayDraftQuery } from '../__generated__/PatchbayRelayDraftQuery.graphql'
import type {
  PatchbayLaneArchetype,
  PatchbayRelayGenerateLaneCoverMutation,
} from '../__generated__/PatchbayRelayGenerateLaneCoverMutation.graphql'
import patchbayGroupFragment, {
  type PatchbayRelayGroup_group$data,
  type PatchbayRelayGroup_group$key,
} from '../__generated__/PatchbayRelayGroup_group.graphql'
import patchbayPatchFragment, {
  type PatchbayRelayPatch_patch$data,
  type PatchbayRelayPatch_patch$key,
  type PatchbayWakeMode as RelayWakeMode,
} from '../__generated__/PatchbayRelayPatch_patch.graphql'
import type {
  PatchbayRelayQuery,
  PatchbayTemplateCategory as RelayTemplateCategory,
  PatchbayTemplateOutputBinding as RelayTemplateOutputBinding,
} from '../__generated__/PatchbayRelayQuery.graphql'
import type { PatchbayRelayReseatQuery } from '../__generated__/PatchbayRelayReseatQuery.graphql'
import type { PatchbayRelaySaveKeeperGroupMutation } from '../__generated__/PatchbayRelaySaveKeeperGroupMutation.graphql'
import type { PatchbayRelaySavePatchMutation } from '../__generated__/PatchbayRelaySavePatchMutation.graphql'
import { fetchRelayQuery } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isBlank, splitInJack, splitOutJack, type JackParts } from '../lib/patchbay-address'
import { commitPatchbayMutation, failClosedDecode, getPatchbayEnvironment } from '../api/patchbay-environment'
import { setKeeperGroup } from '../api/patchbay-relay'
import { decodeCablePassages, type ReadCablePassages } from './cable-passages'
import { passageEvidence, type PassageEvidence } from './passage-evidence'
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
import { WAKE_OPTIONS } from './patchbay-model'
import type {
  LaneArchetype,
  PatchbayAddonPort,
  PatchbayCable,
  PatchbayCableGeometry,
  PatchbayCableWaiting,
  PatchbayCheckRun,
  PatchbayCheckRunCanceller,
  PatchbayCheckRunEnding,
  PatchbayCheckRunProgress,
  PatchbayCheckRuns,
  PatchbayGroup,
  PatchbayGroupCheck,
  PatchbayGroupMember,
  PatchbayMemberStatus,
  PatchbayModelSeat,
  PatchbayModuleKind,
  PatchbayOutJack,
  PatchbayPatch,
  PatchbayRackLayout,
  PatchbayRefusedFile,
  PatchbayShutGuestPathReason,
  PatchbaySnapshot,
  LocalOutput,
  SignalFields,
  SignalFilter,
  PatchbayTemplateCard,
  PatchbayTemplateCategory,
  PatchbayTemplateOutputBinding,
  PatchbayToolPort,
  PatchbayUndelivered,
  PatchbayUnresolvedKeeper,
  PatchbayUnresolvedStatus,
  PatchbayUtility,
  PatchbayUtilityKind,
  PatchbayWakeMode,
} from './patchbay-model'
import { decodeUndeliveredReason } from '../lib/patchbay-delivery'
import { decodeWalkRefusal, type WalkRefusal } from './patchbay-walk-law'

export type SavePatchOutcome =
  | { readonly kind: 'revision_conflict'; readonly id: string }
  | { readonly kind: 'saved'; readonly patch: PatchbayPatch }
  | { readonly kind: 'validation_failure'; readonly reason: string }
  /** The patch is switched on and breaks the walk laws. Nothing was written. */
  | { readonly kind: 'walk_refused'; readonly refusals: readonly WalkRefusal[] }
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
  | { readonly kind: 'revision_conflict'; readonly id: string }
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

export interface GenerateLaneCoverInput {
  readonly title: string
  readonly archetype: LaneArchetype | null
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
  /** Left out, the server keeps the list the file holds. A new group from a
   *  template sends the template's list. */
  readonly requiredIdentities?: readonly string[]
  /** Left out, the server keeps the checks the file defines. A new group from
   *  a template sends the template's checks. */
  readonly checks?: readonly PatchbayGroupCheck[]
}

/** What the server did with an operator's stop request. A requested stop shows on the run once the server
 *  announces the patchbay change. */
export type CancelCheckRunOutcome = 'stop_requested' | 'already_ended' | 'unknown_run'

export interface PatchbayTransport {
  /** Available in personal sessions. Calling this client never saves a patch. */
  readonly planner?: PatchPlanner
  readonly rehearse?: Rehearse
  readonly loadSnapshot: (signal: AbortSignal) => Promise<Result<PatchbaySnapshot, ApiError>>
  /** Shared Gate policy, independent of the patch document and its editable cables. */
  readonly approvalRoute?: (signal: AbortSignal, isAdmin: boolean) => Promise<Result<ApprovalRoute, ApiError>>
  /** `createOnly` is true for a patch that was never saved: the server then
   *  refuses the save when the id is already used, and replaces nothing. */
  readonly savePatch: (id: string, toml: string, createOnly: boolean, expectedRevision?: string) => Promise<Result<SavePatchOutcome, ApiError>>
  readonly deletePatch: (id: string, expectedRevision: string) => Promise<Result<DeletePatchOutcome, ApiError>>
  readonly saveGroup: (input: SaveGroupInput) => Promise<Result<SaveGroupOutcome, ApiError>>
  readonly deleteGroup: (id: string) => Promise<Result<DeleteGroupOutcome, ApiError>>
  readonly setKeeperGroup?: typeof setKeeperGroup
  /** Asks a group check run to stop, as the operator. A transport without it shows runs without a stop button. */
  readonly cancelCheckRun?: (runId: string) => Promise<Result<CancelCheckRunOutcome, ApiError>>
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
  /** The newest lines the passage record holds for a saved patch's cable. A transport without it shows no log. */
  readonly cablePassages?: ReadCablePassages
  readonly passageEvidence?: PassageEvidence
}

const patchbayRelayGroupFragment = graphql`
  fragment PatchbayRelayGroup_group on PatchbayGroup @inline {
    id
    name
    description
    instructions
    goals
    requiredIdentities
    members {
      name
      status
    }
    outJacks {
      jack
      produced
    }
    checks {
      name
      runner
      harnessSha256
      timeoutSec
      argv
      steps
    }
    checkRuns {
      __typename
      ... on PatchbayCheckRunsListing {
        unreadableRows
        endVerified
        runs {
          id
          check
          keeper
          task
          runner
          artifacts
          startedAt
          timeoutSec
          status {
            __typename
            ... on PatchbayCheckRunRunning {
              stopRequestedBy
            }
            ... on PatchbayCheckRunEnded {
              endedAt
              ending
              failedSteps
              progress
              sentence
            }
          }
        }
      }
      ... on PatchbayCheckRunsUnavailable {
        reason
      }
    }
  }
`

const patchbayRelayPatchFragment = graphql`
  fragment PatchbayRelayPatch_patch on PatchbayPatch @inline {
    id
    revision
    name
    description
    enabled
    authority {
      __typename
      editable
      deletable
      ... on PatchbayOwnedPatch {
        owner
        mine
      }
    }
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
      panelPreset
      minAnswered
      modelSeat {
        order
        instructions
        webTools
        maxOutputTokens
        timeoutS
      }
      gate
      branches {
        branch
        whenFilter
      }
    }
    outsideText {
      keeper
      writers
      ask
    }
    walks {
      id
      keeper
      tools
      memory
      review
      sites
      runtime
      instructions
    }
    judges {
      id
      order
      instructions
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
      members
      review
      judge
      lastSubjectKey
      lastFiredAt
      passage {
        undelivered {
          reason
          lastAt
        }
        recentDeliveries {
          startsAt
          deliveredCount
        }
        waiting {
          rowCount
          oldestAt
          turns {
            keeperName
            startedAt
          }
        }
      }
    }
    selfRunningLoop {
      patchId
      cableId
      keeperName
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
      shutGuestPaths {
        keeperName
        reason
        patchId
      }
      templates {
        templateId
        patch {
          ...PatchbayRelayPatch_patch
        }
        groups {
          id
          name
          description
          instructions
          goals
          requiredIdentities
          checks {
            name
            runner
            harnessSha256
            timeoutSec
            argv
            steps
          }
        }
        card {
          order
          category
          shortLabel
          summary
          outputBinding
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
        exampleInput
        signalCases {
          canNameActor
          filters
          references
        }
      }
      localSignals {
        output
        signalCases {
          canNameActor
          filters
          references
        }
      }
      goalThroughput {
        linkedGoalIds
      }
      passageRecord {
        readError
        unreadQueues
        oldestAt
        unreadableLineCount
      }
      configuredKeeperNames
      outsideTextWriters
      outsideTextEffects
      outsideTextReadable
      outsideTextProblems
      walkToolNames
      walkSiteToolNames
      walkMemoryNames
      walkHostKeeperNames
      aiCoverAvailable
    }
  }
`

const patchbaySavePatchMutation = graphql`
  mutation PatchbayRelaySavePatchMutation($id: String!, $toml: String!, $createOnly: Boolean!, $expectedRevision: String) {
    savePatch(id: $id, toml: $toml, createOnly: $createOnly, expectedRevision: $expectedRevision) {
      __typename
      ... on SavePatchSuccess {
        patch {
          ...PatchbayRelayPatch_patch
        }
      }
      ... on PatchAlreadyExists {
        id
      }
      ... on PatchRevisionConflict {
        id
      }
      ... on PatchValidationFailure {
        reason
      }
      ... on PatchWalkLawFailure {
        refusals {
          law
          walk
          keeper
        }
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
  mutation PatchbayRelayDeletePatchMutation($id: String!, $expectedRevision: String!) {
    deletePatch(id: $id, expectedRevision: $expectedRevision) {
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
      ... on PatchRevisionConflict {
        id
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
    $requiredIdentities: [String!]
    $checks: [PatchbayGroupCheckInput!]
  ) {
    saveKeeperGroup(
      id: $id
      createOnly: $createOnly
      name: $name
      description: $description
      instructions: $instructions
      goals: $goals
      requiredIdentities: $requiredIdentities
      checks: $checks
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

const patchbayCancelCheckRunMutation = graphql`
  mutation PatchbayRelayCancelCheckRunMutation($runId: String!) {
    cancelCheckRun(runId: $runId)
  }
`

const patchbayGenerateLaneCoverMutation = graphql`
  mutation PatchbayRelayGenerateLaneCoverMutation(
    $archetype: PatchbayLaneArchetype
    $title: String!
  ) {
    generateLaneCover(archetype: $archetype, title: $title) {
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

function mapMemberStatus(raw: string): PatchbayMemberStatus {
  if (raw === 'IDLE' || raw === 'BUSY' || raw === 'STOPPED') return raw
  throw new Error(`Unknown PatchbayMemberStatus: ${raw}`)
}

function mapCheckRunCanceller(raw: string): PatchbayCheckRunCanceller {
  if (raw === 'KEEPER' || raw === 'OPERATOR') return raw
  throw new Error(`Unknown PatchbayCheckRunCanceller: ${raw}`)
}

function mapCheckRunEnding(raw: string): PatchbayCheckRunEnding {
  switch (raw) {
    case 'PASSED':
    case 'FAILED':
    case 'STOPPED':
    case 'NO_VERDICT':
    case 'TIMED_OUT':
    case 'BOX_FAILED':
    case 'COMMAND_UNREACHED':
    case 'CANCELLED_BY_KEEPER':
    case 'CANCELLED_BY_OPERATOR':
    case 'INTERRUPTED':
    case 'RUN_RAISED':
      return raw
    default:
      throw new Error(`Unknown PatchbayCheckRunEnding: ${raw}`)
  }
}

function mapCheckRunProgress(raw: string): PatchbayCheckRunProgress {
  switch (raw) {
    case 'FIRST':
    case 'SHRUNK':
    case 'NOT_SHRINKING':
    case 'UNREAD':
      return raw
    default:
      throw new Error(`Unknown PatchbayCheckRunProgress: ${raw}`)
  }
}

function mapUnresolvedStatus(raw: string): PatchbayUnresolvedStatus {
  if (raw === 'MISSING_GROUP' || raw === 'INVALID_REFERENCE' || raw === 'UNREADABLE_GROUP') {
    return raw
  }
  throw new Error(`Unknown PatchbayUnresolvedStatus: ${raw}`)
}

function mapShutGuestPathReason(raw: string): PatchbayShutGuestPathReason {
  if (raw === 'NOT_WIRED' || raw === 'TURNED_OFF' || raw === 'NOT_VOUCHED' || raw === 'WRITER_FILTERED') {
    return raw
  }
  throw new Error(`Unknown PatchbayShutGuestPathReason: ${raw}`)
}

function mapUtilityKind(raw: string): PatchbayUtilityKind {
  switch (raw) {
    case 'GATE': case 'SWITCH':
    case 'PANEL_INPUT': case 'MODEL': case 'COLLECT': case 'COMPARE': case 'PANEL_OUTPUT':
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
    case 'PANEL':
    case 'BOARD':
    case 'SCHEDULE':
    case 'ADDON':
    case 'TOOL':
    case 'UTILITY':
    case 'WALK':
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

function mapWakeMode(raw: RelayWakeMode): PatchbayWakeMode {
  // This assignment checks every editor mode against Relay. Returning raw
  // checks that the editor handles every known value added to the schema.
  const options: readonly { mode: Exclude<RelayWakeMode, '%future added value'> }[] = WAKE_OPTIONS
  if (raw !== '%future added value' && options.some(option => option.mode === raw)) return raw
  throw new Error(`Unknown PatchbayWakeMode: ${raw}`)
}

function mapLaneArchetype(raw: PatchbayRelayPatch_patch$data['archetype']): LaneArchetype | null {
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
    default: {
      const unlisted: '%future added value' = raw
      throw new Error(`Unknown PatchbayLaneArchetype: ${unlisted}`)
    }
  }
}

// A name the schema adds fails to compile at `unlisted` until it is mapped; a name newer than
// these artifacts arrives as `%future added value` and fails closed.
function mapTemplateCategory(raw: RelayTemplateCategory): PatchbayTemplateCategory {
  switch (raw) {
    case 'STARTER':
      return 'starter'
    case 'TOOLS_ADDONS':
      return 'tools_addons'
    case 'OPERATIONS':
      return 'operations'
    case 'PIPELINE':
      return 'pipeline'
    case '%future added value':
      throw new Error(`Unknown PatchbayTemplateCategory: ${raw}`)
    default: {
      const unlisted: never = raw
      throw new Error(`Unknown PatchbayTemplateCategory: ${String(unlisted)}`)
    }
  }
}

function mapTemplateOutputBinding(raw: RelayTemplateOutputBinding | null | undefined): PatchbayTemplateOutputBinding | null {
  switch (raw) {
    case null:
    case undefined:
      return null
    case 'CHOSEN_INSTALLATION':
      return 'chosen_installation'
    case '%future added value':
      throw new Error(`Unknown PatchbayTemplateOutputBinding: ${raw}`)
    default: {
      const unlisted: never = raw
      throw new Error(`Unknown PatchbayTemplateOutputBinding: ${String(unlisted)}`)
    }
  }
}

type RelayTemplateCard = NonNullable<PatchbayRelayQuery['response']['patchbay']['templates'][number]['card']>

function mapTemplateCard(card: RelayTemplateCard | null | undefined): PatchbayTemplateCard | null {
  if (card === null || card === undefined) return null
  return {
    order: card.order,
    category: mapTemplateCategory(card.category),
    shortLabel: card.shortLabel,
    summary: card.summary,
    outputBinding: mapTemplateOutputBinding(card.outputBinding),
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

/** The port of a jack in a module's list. The server writes every jack of those lists whole. */
function portOf(jack: string, parts: JackParts | null): string {
  if (parts === null) throw new Error(`Patchbay jack without a module and a port: ${jack}`)
  return parts.port
}
const outPortOf = (jack: string) => portOf(jack, splitOutJack(jack))
const inPortOf = (jack: string) => portOf(jack, splitInJack(jack))

function mapOutJack(j: { readonly jack: string; readonly produced: boolean }): PatchbayOutJack {
  return { jack: j.jack, produced: j.produced }
}

type RelaySnapshot = PatchbayRelayQuery['response']['patchbay']
type RelaySignal = RelaySnapshot['outJacks'][number]['signalCases'][number]

function exampleInput(raw: RelaySnapshot['outJacks'][number]['exampleInput']): PatchbayOutJack['exampleInput'] {
  switch (raw) {
    case 'TASK': return 'task'
    case 'VERDICT': return 'verdict'
    case 'WORK': return 'work'
    case 'GOAL': return 'goal'
    case 'CHECK': return 'check'
    case 'MEMBER': return 'member'
    case 'APPROVAL': return 'approval'
    case 'MEMBER_APPROVAL': return 'member_approval'
    case 'FIXED': return 'fixed'
    case null: case undefined: case '%future added value': return null
  }
}

function mapSignalFilter(field: RelaySignal['filters'][number] | RelaySignal['references'][number]): SignalFilter | null {
  switch (field) {
    case 'TOOL_NAME': return 'tool'
    case 'GOAL_ID': return 'goal'
    case 'VERDICT_APPROVED': return 'verdict_approved'
    case 'VERDICT_REJECTED': return 'verdict_rejected'
    case 'TASK': return 'has_ref_task'
    case 'GOAL': return 'has_ref_goal'
    case 'VERIFICATION': return 'has_ref_verification'
    case 'ADDON_OUTPUT': return 'has_ref_addon_output'
    case 'EXACT_REQUEST': return 'has_ref_exact_request'
    case 'BOARD_POST': return 'has_ref_board_post'
    case 'PANEL_RUN': return 'has_ref_panel_run'
    case 'SCHEDULE_OCCURRENCE': return 'has_ref_schedule_occurrence'
    case 'WALK_RESULT': return 'has_ref_walk_result'
    case 'CHECK': return 'has_ref_check'
    case '%future added value': return null
  }
}

function mapSignalFields(fields: RelaySignal): SignalFields {
  const filters = [...fields.filters, ...fields.references].map(mapSignalFilter)
    .filter((item): item is SignalFilter => item != null)
  return { canNameActor: fields.canNameActor, filters }
}

// A group and a template group read the same check fields.
interface RelayGroupCheck {
  readonly name: string
  readonly runner: string | null | undefined
  readonly harnessSha256: string | null | undefined
  readonly timeoutSec: number | null | undefined
  readonly argv: readonly string[]
  readonly steps: readonly string[]
}

function mapGroupCheck(c: RelayGroupCheck): PatchbayGroupCheck {
  return {
    name: c.name,
    runner: c.runner ?? null,
    harnessSha256: c.harnessSha256 ?? null,
    timeoutSec: c.timeoutSec ?? null,
    argv: [...c.argv],
    steps: [...c.steps],
  }
}

type RelayCheckRuns = PatchbayRelayGroup_group$data['checkRuns']
type RelayCheckRun = Extract<RelayCheckRuns, { readonly __typename: 'PatchbayCheckRunsListing' }>['runs'][number]

function mapCheckRun(run: RelayCheckRun): PatchbayCheckRun {
  const status = run.status
  const common = {
    id: run.id,
    check: run.check,
    keeper: run.keeper,
    task: run.task,
    runner: run.runner,
    artifacts: run.artifacts == null ? null : [...run.artifacts],
    startedAt: run.startedAt,
    timeoutSec: run.timeoutSec,
  }
  switch (status.__typename) {
    case 'PatchbayCheckRunRunning':
      return {
        ...common,
        status: {
          kind: 'running',
          stopRequestedBy: status.stopRequestedBy == null ? null : mapCheckRunCanceller(status.stopRequestedBy),
        },
      }
    case 'PatchbayCheckRunEnded':
      return {
        ...common,
        status: {
          kind: 'ended',
          endedAt: status.endedAt,
          ending: mapCheckRunEnding(status.ending),
          failedSteps: [...status.failedSteps],
          progress: status.progress == null ? null : mapCheckRunProgress(status.progress),
          sentence: status.sentence ?? null,
        },
      }
    default:
      throw new Error(`Unknown PatchbayCheckRunStatus: ${status.__typename}`)
  }
}

function mapCheckRuns(runs: RelayCheckRuns): PatchbayCheckRuns {
  switch (runs.__typename) {
    case 'PatchbayCheckRunsListing':
      return {
        kind: 'listing',
        runs: runs.runs.map(mapCheckRun),
        unreadableRows: runs.unreadableRows,
        endVerified: runs.endVerified,
      }
    case 'PatchbayCheckRunsUnavailable':
      return { kind: 'unavailable', reason: runs.reason }
    default:
      throw new Error(`Unknown PatchbayCheckRuns: ${runs.__typename}`)
  }
}

function mapGroup(g: PatchbayRelayGroup_group$data): PatchbayGroup {
  const members: PatchbayGroupMember[] = g.members.map((m) => ({
    name: m.name,
    status: mapMemberStatus(m.status),
  }))
  return {
    id: g.id,
    name: g.name,
    description: g.description,
    instructions: g.instructions,
    goals: [...g.goals],
    requiredIdentities: [...g.requiredIdentities],
    members,
    outJacks: g.outJacks.map(mapOutJack),
    checks: g.checks.map(mapGroupCheck),
    checkRuns: mapCheckRuns(g.checkRuns),
  }
}

/** Null when the server did not read the passage record, or a queue the cable added a row to. */
function mapCableWaiting(
  passage: PatchbayRelayPatch_patch$data['cables'][number]['passage'],
): PatchbayCableWaiting | null {
  const waiting = passage?.waiting
  if (waiting === null || waiting === undefined) return null
  return { rowCount: waiting.rowCount, oldestAt: waiting.oldestAt ?? null }
}

/** Null when the server did not read the passage record. */
function mapCableUndelivered(
  passage: PatchbayRelayPatch_patch$data['cables'][number]['passage'],
): readonly PatchbayUndelivered[] | null {
  if (passage === null || passage === undefined) return null
  return passage.undelivered.map((one) => {
    const reason = decodeUndeliveredReason(one.reason)
    if (!reason.ok) throw new Error(reason.error)
    return { reason: reason.value, lastAt: one.lastAt }
  })
}

function mapAuthority(authority: PatchbayRelayPatch_patch$data['authority']): Pick<PatchbayPatch, 'operatorAuthority' | 'access'> {
  const { __typename, editable, deletable, owner, mine } = authority
  if (typeof editable !== 'boolean' || typeof deletable !== 'boolean') throw new Error('Missing Patchbay permissions')
  switch (__typename) {
    case 'PatchbayOperatorPatch':
    case 'PatchbaySharedPatch':
      return { operatorAuthority: __typename === 'PatchbayOperatorPatch', access: { editable, deletable, owner: null } }
    case 'PatchbayOwnedPatch':
      if (typeof owner !== 'string' || typeof mine !== 'boolean') throw new Error('Missing Patchbay owner')
      return { operatorAuthority: false, access: { editable, deletable, owner: { id: owner, mine } } }
    default:
      throw new Error(`Unknown PatchbayPatchAuthority: ${__typename}`)
  }
}

type RelayUtility = PatchbayRelayPatch_patch$data['utilities'][number]

/** A partial reply cannot safely be written back as a seat using default values. */
function mapModelSeat({ id, modelSeat }: RelayUtility): PatchbayModelSeat {
  if (modelSeat == null) throw new Error(`Missing model at seat ${id}`)
  const { order, instructions, webTools, maxOutputTokens, timeoutS } = modelSeat
  if (typeof instructions !== 'string' || isBlank(instructions) || typeof webTools !== 'boolean'
    || order === undefined || (order !== null && isBlank(order))
    || maxOutputTokens === undefined || timeoutS === undefined) {
    throw new Error(`Incomplete model at seat ${id}`)
  }
  return { order, instructions, webTools, maxOutputTokens, timeoutS }
}

function mapPatch(p: PatchbayRelayPatch_patch$data): PatchbayPatch {
  const utilities: PatchbayUtility[] = p.utilities.map((u) => {
    const fields = {
      id: u.id,
      gate: u.gate ?? null,
      branches: u.branches.map((b) => `${b.branch}=${b.whenFilter}`),
    }
    const kind = mapUtilityKind(u.kind)
    switch (kind) {
      case 'GATE': case 'SWITCH':
        if (u.panelPreset != null || u.modelSeat != null || u.minAnswered != null) {
          throw new Error(`Unexpected model graph binding at control ${u.id}`)
        }
        return { ...fields, kind }
      case 'PANEL_INPUT': case 'PANEL_OUTPUT':
        if (!u.panelPreset || u.minAnswered != null || u.modelSeat != null) throw new Error(`Invalid panel boundary ${u.id}`)
        return { ...fields, kind, panelPreset: u.panelPreset }
      case 'MODEL': case 'COMPARE':
        if (!u.panelPreset || u.minAnswered != null) throw new Error(`Invalid model binding for ${u.id}`)
        return { ...fields, kind, panelPreset: u.panelPreset, modelSeat: mapModelSeat(u) }
      case 'COLLECT': {
        const { minAnswered } = u
        if (!u.panelPreset || u.modelSeat != null || minAnswered == null || !Number.isInteger(minAnswered) || minAnswered < 1) {
          throw new Error(`Invalid collector ${u.id}`)
        }
        return { ...fields, kind, panelPreset: u.panelPreset, minAnswered }
      }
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
    members: c.members ? [...c.members] : null,
    review: c.review ?? null,
    judge: c.judge ?? null,
    lastSubjectKey: c.lastSubjectKey ?? null,
    lastFiredAt: c.lastFiredAt ?? null,
    fromJackProduced: c.fromJackProduced,
    waiting: mapCableWaiting(c.passage),
    turns: c.passage?.waiting?.turns.map(({ keeperName, startedAt }) => ({ keeperName, startedAt })) ?? null,
    undelivered: mapCableUndelivered(c.passage),
    recentDeliveries: c.passage?.recentDeliveries.map(({ startsAt, deliveredCount }) => ({ startsAt, deliveredCount })) ?? null,
  }))
  return {
    id: p.id,
    revision: p.revision,
    name: p.name,
    description: p.description,
    enabled: p.enabled,
    ...mapAuthority(p.authority),
    archetype: mapLaneArchetype(p.archetype),
    cover: p.cover ?? null,
    mounted: [...p.mounted],
    bays: p.bays.map((bay) => ({ bayId: bay.bayId, title: bay.title, modules: [...bay.modules] })),
    ...(p.layout !== null && p.layout !== undefined ? { layout: mapLayout(p.layout) } : {}),
    selfRunningLoop:
      p.selfRunningLoop === null || p.selfRunningLoop === undefined
        ? null
        : p.selfRunningLoop.map((step) => ({
            patchId: step.patchId,
            cableId: step.cableId,
            keeperName: step.keeperName ?? null,
          })),
    toml: p.toml,
    utilities,
    outsideText: p.outsideText.map((rule) => ({
      keeper: rule.keeper,
      writers: [...rule.writers],
      ask: [...rule.ask],
    })),
    walks: p.walks.map((w) => ({
      id: w.id,
      keeper: w.keeper,
      tools: [...w.tools],
      memory: w.memory,
      review: w.review ?? null,
      sites: [...w.sites],
      runtime: w.runtime ?? null,
      instructions: w.instructions,
    })),
    judges: p.judges.map((judge) => ({ id: judge.id, order: judge.order ?? null, instructions: judge.instructions })),
    cables,
  }
}

function mapRefused(f: { readonly idOrFile: string; readonly reason: string; readonly detail: string }): PatchbayRefusedFile {
  return {
    idOrFile: f.idOrFile,
    reason: f.reason,
    detail: f.detail.length > 0 ? f.detail : null,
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
    outPorts: t.outPorts.map(outPortOf),
  }))
  const availableAddons: PatchbayAddonPort[] = data.availableAddons.map((a) => ({
    runId: a.runId,
    installationId: a.installationId,
    title: a.title,
    enabled: a.enabled,
    outputs: [...a.outputs],
    actions: [...a.actions],
    inPorts: a.inPorts.map(inPortOf),
    outPorts: a.outPorts.map(outPortOf),
    outJacks: a.outJacks.map(mapOutJack),
  }))
  return {
    groups,
    refusedGroups: data.refusedGroups.map(mapRefused),
    unresolvedKeepers,
    patches,
    refusedPatches: data.refusedPatches.map(mapRefused),
    shutGuestPaths: data.shutGuestPaths.map((path) => ({
      keeperName: path.keeperName,
      reason: mapShutGuestPathReason(path.reason),
      patchId: path.patchId ?? null,
    })),
    templates: data.templates.map((template) => ({
      templateId: template.templateId,
      patch: mapPatch(readInlineData<PatchbayRelayPatch_patch$key>(patchbayPatchFragment, template.patch)),
      groups: template.groups.map((group) => ({
        id: group.id,
        name: group.name,
        description: group.description,
        instructions: group.instructions,
        goals: [...group.goals],
        requiredIdentities: [...group.requiredIdentities],
        checks: group.checks.map(mapGroupCheck),
      })),
      card: mapTemplateCard(template.card),
    })),
    refusedTemplates: data.refusedTemplates.map(mapRefused),
    availableTools,
    availableAddons,
    outJacks: data.outJacks.map(j => ({
      ...mapOutJack(j), signalCases: j.signalCases.map(mapSignalFields), exampleInput: exampleInput(j.exampleInput),
    })),
    localSignals: new Map<LocalOutput, readonly SignalFields[]>(data.localSignals.flatMap(({ output, signalCases }) =>
      output === '%future added value' ? [] : [[output, signalCases.map(mapSignalFields)] as const])),
    configuredKeeperNames: [...data.configuredKeeperNames],
    outsideTextPolicy: {
      readable: data.outsideTextReadable,
      problems: [...data.outsideTextProblems],
      writers: [...data.outsideTextWriters],
      effects: [...data.outsideTextEffects],
    },
    walkVocabulary: {
      tools: [...data.walkToolNames],
      siteTools: [...data.walkSiteToolNames],
      memories: [...data.walkMemoryNames],
      hostKeepers: [...data.walkHostKeeperNames],
    },
    aiCoverAvailable: data.aiCoverAvailable,
    goalThroughput: {
      linkedGoalIds: [...data.goalThroughput.linkedGoalIds],
    },
    passageReadError: data.passageRecord.readError ?? null,
    passageUnreadQueues: [...data.passageRecord.unreadQueues],
    passageOldestAt: data.passageRecord.oldestAt ?? null,
    passageUnreadableLines: data.passageRecord.unreadableLineCount ?? null,
  }
}

export const defaultPatchbayTransport: PatchbayTransport = {
  planner: patchPlanner,
  rehearse: rehearseDraft,
  approvalRoute: (signal, isAdmin) => readApprovalRoute({ signal, includeEvidence: isAdmin }),
  passageEvidence,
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

  async savePatch(id, toml, createOnly, expectedRevision) {
    const res = await commitPatchbayMutation<PatchbayRelaySavePatchMutation>(
      patchbaySavePatchMutation,
      { id, toml, createOnly, expectedRevision },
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
        case 'PatchRevisionConflict':
          return ok({ kind: 'revision_conflict', id: payload.id })
        case 'PatchValidationFailure':
          return ok({ kind: 'validation_failure', reason: payload.reason })
        case 'PatchWalkLawFailure': {
          const refusals: WalkRefusal[] = []
          for (const raw of payload.refusals) {
            const refusal = decodeWalkRefusal(raw)
            if (!refusal.ok) return err(failClosedDecode(refusal.error))
            refusals.push(refusal.value)
          }
          return ok({ kind: 'walk_refused', refusals })
        }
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

  async deletePatch(id, expectedRevision) {
    const res = await commitPatchbayMutation<PatchbayRelayDeletePatchMutation>(
      patchbayDeletePatchMutation, { id, expectedRevision },
    )
    if (!res.ok) return res
    const payload = res.value.deletePatch
    switch (payload.__typename) {
      case 'DeletePatchSuccess':
        return ok({ kind: 'deleted', id: payload.id })
      case 'PatchNotFound':
        return ok({ kind: 'not_found', id: payload.id })
      case 'PatchAuthorityDenied':
        return ok({ kind: 'authority_denied', reason: payload.reason })
      case 'PatchRevisionConflict':
        return ok({ kind: 'revision_conflict', id: payload.id })
      case 'PatchValidationFailure':
        return ok({ kind: 'validation_failure', reason: payload.reason })
      case 'PatchStorageFailure':
        return ok({ kind: 'storage_failure', reason: payload.reason })
      default:
        return err(failClosedDecode(`Unknown DeletePatchResult: ${payload.__typename}`))
    }
  },

  async saveGroup(input) {
    const res = await commitPatchbayMutation<PatchbayRelaySaveKeeperGroupMutation>(patchbaySaveKeeperGroupMutation, {
      id: input.id,
      createOnly: input.createOnly,
      name: input.name,
      description: input.description,
      instructions: input.instructions,
      goals: [...input.goals],
      ...(input.requiredIdentities === undefined ? {} : { requiredIdentities: [...input.requiredIdentities] }),
      ...(input.checks === undefined
        ? {}
        : {
            checks: input.checks.map((check) => ({
              name: check.name,
              runner: check.runner,
              harnessSha256: check.harnessSha256,
              timeoutSec: check.timeoutSec,
              argv: [...check.argv],
              steps: [...check.steps],
            })),
          }),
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
    const res = await commitPatchbayMutation<PatchbayRelayDeleteKeeperGroupMutation>(patchbayDeleteKeeperGroupMutation, { id })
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

  setKeeperGroup,

  async cancelCheckRun(runId) {
    const res = await commitPatchbayMutation<PatchbayRelayCancelCheckRunMutation>(patchbayCancelCheckRunMutation, { runId })
    if (!res.ok) return res
    const answer = res.value.cancelCheckRun
    switch (answer) {
      case 'STOP_REQUESTED':
        return ok('stop_requested')
      case 'ALREADY_ENDED':
        return ok('already_ended')
      case 'UNKNOWN_RUN':
        return ok('unknown_run')
      default:
        return err(failClosedDecode(`Unknown CheckRunCancel: ${answer}`))
    }
  },

  async generateLaneCover(input) {
    const res = await commitPatchbayMutation<PatchbayRelayGenerateLaneCoverMutation>(
      patchbayGenerateLaneCoverMutation,
      {
        archetype: toGraphqlLaneArchetype(input.archetype),
        title: input.title,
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

  async cablePassages(patchId, cableId, fromJack, toJack, limit, signal, historyForEvent, request) {
    const res = await fetchCablePassages({
      patchId, cableId, fromJack, toJack, limit, historyForEvent: historyForEvent ?? null,
      page: request?.page ?? null, earlier: request?.earlier ?? null,
      pinnedKeeper: request?.pinnedKeeper ?? null,
    }, signal)
    if (!res.ok) return res
    const outcome = decodeCablePassages(res.value.patchbayCablePassages)
    return outcome.ok ? outcome : err(failClosedDecode(outcome.error))
  },
}
