import { computed } from '@preact/signals-react'
import { graphql } from 'relay-runtime'
import type {
  KeepersApiLinkedTasksQuery,
  KeepersApiLinkedTasksQuery$data,
} from '../../__generated__/KeepersApiLinkedTasksQuery.graphql'
import type {
  KeepersApiRosterQuery,
  KeepersApiRosterQuery$data,
} from '../../__generated__/KeepersApiRosterQuery.graphql'
import type {
  KeepersApiToolApprovalModesQuery,
  KeepersApiToolApprovalModesQuery$data,
} from '../../__generated__/KeepersApiToolApprovalModesQuery.graphql'
import type {
  KeepersApiTurnsQuery,
  KeepersApiTurnsQuery$data,
} from '../../__generated__/KeepersApiTurnsQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import type { KeeperActivationMode } from '../../lib/keeper-activation-mode'
import { keeperGroupName } from '../../lib/keeper-group'
import { decodeOAuthClientSetup } from '../../lib/oauth-client-setup'
import { decodeProviderApps } from '../../lib/oauth-provider-apps'
import { isSseResponse, readSse } from '../../lib/sse-reader'
/**
 * Keepers Workspace — Epoch-fenced RBAC API & AG-UI SSE transport layer.
 *
 * Uses ONLY Layer 3 `src/core/*` primitives (`apiGet`, `apiGetV2`, `apiMutate`,
 * `apiMutateV2`, `resourceCache`, `authSession`, `sessionEpoch`, `currentSessionEpoch`,
 * `isEpochCurrent`, `getActiveCsrfToken`).
 *
 * Wire Envelopes strictly matched to #36:
 * - V2Envelope (`apiGetV2` / `apiMutateV2`): `/candle/ledger`, `/config/schema`, `/config/patch`, `/infra/sandboxes/:k`
 * - Flat JSON (`apiGet` / `apiMutate`): all `/keepers/*`, `/gate/keepers`, `/dashboard/agents/purge`, `/voice/transcribe`
 */

import { type ChatFramePosition, observerFramePosition } from '../../lib/keeper-chat-frame-position'
import { decodeDiscordReplyOrigin } from './discord-reply'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import {
  listingScopeChanged,
  readKeeperRosterPages,
  sameKeeperListingScope,
  type KeeperRosterPageSlice,
} from './keeper-roster-pages'
import {
  decodeKeeperReplyEvidence,
  decodeKeeperReplyEvidencePart,
  decodeProviderInputPart,
  decodeReplyProviderInputPart,
  decodeProviderInputSnapshot,
  keeperProviderInputManifestPath,
  keeperProviderInputPartPath,
  type ReplyEvidence,
  type ProviderInputPart,
  type ReplyProviderInputPart,
  type ProviderInputSnapshot,
} from '../../api/dashboard-provider-input'
import {
  contextSeverityTone,
  decodeKeeperLaneFailures,
  decodeKeeperTerminalFailure,
  decodeKeeperPathRest,
  decodeKeeperAttention,
  formatMilliCandleObserved,
} from '../../api/keeper-diagnostics'
import { err, ok, type Result } from '../../lib/result'
import { readRetractionRecovery, recoveryMessage, type RetractionRecovery } from './keeper-retraction-recovery'
import { decodeTurnRecordLookup, decodeTurnRecordsResponse, type TurnRecordEntry, type TurnRecordsResponse } from '../../api/dashboard-turn-records'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  getActiveCsrfToken,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from '../../core/auth'
import { fetchRelayQuery, fetchRelaySnapshot } from '../../core/relay-environment'
import {
  apiGet,
  apiGetV2,
  apiMutate,
  type ApiError,
} from '../../core/transport'
import { keeperRosterSources } from '../../core/observer'
import { acquireViewStream } from '../../core/view-stream-slot'
import {
  formatObserved,
  observedAbsent,
  observedLoading,
  observedValue,
  resourceCache,
  type FetchReason,
  type Observed,
} from '../../core/resource-cache'
import { readCandleAccountRevision } from '../../lib/candle-observation'
import { isKeeperEquipment, isPortraitItem, isPortraitSlot, readKeeperPortrait, type KeeperEquipment, type KeeperPortraitStyle, type KeeperScene } from '../../lib/keeper-portrait'
import { recordedToolOutcome } from '../../lib/recorded-tool-outcome'

/**
 * Maps a recorded keeper tool-call row to a UI status pill tone using the
 * shared `recordedToolOutcome` SSOT (`disposition` first, falling back to
 * `wire_outcome` when `disposition` is absent).
 */
export function recordedToolOutcomeTone(
  entry: { readonly disposition?: string; readonly wire_outcome?: string },
  hydratedError = false,
): 'ok' | 'warn' | 'bad' {
  if (hydratedError) return 'bad'
  const normalized: Record<string, unknown> = {}
  if (entry.disposition !== undefined) normalized.disposition = entry.disposition
  if (entry.wire_outcome !== undefined) normalized.wire_outcome = entry.wire_outcome
  const outcome = recordedToolOutcome(normalized)
  if (outcome === 'failed' || outcome === 'malformed') return 'bad'
  if (outcome === 'deferred' || outcome === 'unsettled') return 'warn'
  return 'ok'
}
import {
  decodeQueuedChatOperationPage,
  queuedChatOperationsPath,
  readQueuedChatOperations,
} from '../../lib/keeper-chat-queue'
import { randomUuid } from '../../lib/uuid'
import { decodeTelemetryFreshnessMetadata } from '../../api/dashboard-shared'
import { asSafeInt } from '../work/types'
import {
  decodeAttachmentRef,
  dedupeAttachments,
  toAttachmentWirePayload,
  type AttachmentRef,
} from '../../api/attachments'
import { isWorkspaceMediaPath, isWorkspaceRasterMime } from '../../lib/keeper-media'
import { decodeToolPresentation } from './tool-result-presentation'
import { decodeKeeperChatDeliveryProvenance } from '../../keeper-delivery-provenance'
import {
  dedupeHistoryToolRows,
  formatNativeCompletionSummary,
  formatNativeProgressLabel,
} from './chat-blocks'
import { decodeOpenActivities } from './turn-open-work'
import {
  decodeRecentTurns,
  decodeTurnPreparation,
  decodeTurnWorkContext,
  decodeWaitingSummary,
  decodeWaitingUnavailable,
  waitingRowDetailLines,
} from './turn-context'
import { KeeperChatStreamEventSchema, keeperChatEventFields } from '../../schemas/sse'
import type {
  KeeperInteractiveReceipt,
  KeeperInterruptSkipped,
  KeeperProviderRetry,
  KeeperRunAcceptance,
  KeeperRunOutcome,
} from '../../lib/keeper-chat-stream-contract'
import type {
  CandleBalanceRow,
  CandleLedgerEventRow,
  ChatEntryKind,
  ChatHistoryPage,
  ChatJournalCursor,
  ChatJournalEvent,
  ChatJournalPage,
  ChatJournalTextOwner,
  ChatSpeakerAuthority,
  ChatSurface,
  ChatToolBlock,
  ChatTranscriptEntry,
  ConnectorLocation,
  RetainedChatImage,
  CheckpointInventoryData,
  KeeperAttachedAccount,
  KeeperAttachedProvider,
  KeeperActiveTurn,
  KeeperActiveTurnPreview,
  KeeperCandleLedgerData,
  KeeperCatalogItem,
  KeeperDeclaration,
  KeeperItemsData,
  KeeperToolResultResponse,
  KeeperWaitingInventoryData,
  KeeperWaitingRow,
  KeeperLaneFailure,
  KeeperLinkedTasksData,
  KeeperMemoryFactsData,
  KeeperMemoryJournalData,
  KeeperMemoryJournalEntry,
  KeeperMemoryOsInternalsData,
  KeeperOperatorNoteData,
  KeeperOwnership,
  KeeperPathRest,
  KeeperPreparationRequirement,
  KeeperRetainedProjection,
  KeeperRosterItem,
  KeeperSandboxData,
  KeeperToolApprovalModesData,
  KeeperToolCallEntry,
  KeeperToolCallsData,
  KeeperToolSource,
  KeeperToolStatsData,
  KeeperWaitingSummary,
  KeeperWaitingUnavailable,
  MemoryActPayload,
  OrdinaryMemoryBranch,
  QueuedChatOperation,
  RawTraceTurnItem,
  RosterMode,
  SourceBoundMemoryBranch,
} from './types'

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function asStr(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

function asNum(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null
}

// ── Shared Formatters ────────────────────────────────────────────────────

export function formatCandleMilli(raw: string | number | null | undefined): Observed<string> {
  return formatMilliCandleObserved(raw)
}

export function observeRosterContextPct(item: KeeperRosterItem): Observed<number> {
  if (typeof item.context_ratio === 'number' && Number.isFinite(item.context_ratio)) {
    return observedValue(Math.max(0, Math.min(100, Math.round(item.context_ratio * 100))))
  }
  if (
    item.context_provenance === 'estimated'
    && typeof item.estimated_context_ratio === 'number'
    && Number.isFinite(item.estimated_context_ratio)
  ) {
    return observedValue(Math.max(0, Math.min(100, Math.round(item.estimated_context_ratio * 100))))
  }
  if (item.context_unavailable_reason) {
    return observedAbsent(item.context_unavailable_reason)
  }
  return observedAbsent()
}

/**
 * The color of a Keeper's context pill: how full the context is, and no color
 * when it was not read. The header and the roster show the same Keeper, so
 * they take the color from here.
 */
export function contextPillTone(context: Observed<number>): 'ok' | 'warn' | 'bad' | undefined {
  if (context.kind !== 'value') return undefined
  const tone = contextSeverityTone(context.data)
  return tone === 'absent' ? undefined : tone
}

export function formatContextDetail(item: Pick<
  KeeperRosterItem,
  'context_ratio' | 'context_tokens' | 'context_max' | 'context_provenance' | 'estimated_context_ratio' | 'context_unavailable_reason'
>): { readonly label: string; readonly tooltip: string; readonly estimated: boolean } {
  if (typeof item.context_ratio === 'number' && Number.isFinite(item.context_ratio)) {
    const pct = Math.max(0, Math.min(100, Math.round(item.context_ratio * 100)))
    const tok = item.context_tokens != null && item.context_max != null
      ? `${item.context_tokens.toLocaleString('en-US')} / ${item.context_max.toLocaleString('en-US')} tok`
      : `측정됨 (${pct}%)`
    return { label: `${pct}%`, tooltip: tok, estimated: false }
  }
  if (
    item.context_provenance === 'estimated'
    && typeof item.estimated_context_ratio === 'number'
    && Number.isFinite(item.estimated_context_ratio)
  ) {
    const pct = Math.max(0, Math.min(100, Math.round(item.estimated_context_ratio * 100)))
    return {
      label: `~${pct}%`,
      tooltip: `추정 컨텍스트 비율 (~${pct}%)${item.context_unavailable_reason ? ` · ${item.context_unavailable_reason}` : ''}`,
      estimated: true,
    }
  }
  const reason = item.context_unavailable_reason
  return {
    label: '없음',
    tooltip: reason ? `컨텍스트 미측정 (${reason})` : '컨텍스트 미측정',
    estimated: false,
  }
}

export function isKeeperPathResting(
  k: Pick<KeeperRosterItem, 'runtime_path_rest' | 'paused' | 'keepalive_running' | 'health' | 'phase'>,
): boolean {
  if (k.runtime_path_rest?.status !== 'resting') return false
  if (k.paused || !k.keepalive_running) return false
  const h = k.health.toLowerCase()
  const p = k.phase.toLowerCase()
  return h !== 'offline' && p !== 'offline' && p !== 'stopped' && p !== 'paused'
}

/**
 * Builds the portrait preview URL matching live OCaml server contract:
 * - `preview`: single bare portrait item ID (`Keeper_portrait_item.of_id`, e.g. `?size=256&preview=crown`)
 * - `style`: an optional rendering override. Omit for the Keeper's generated style.
 * - `expected_equipment`: complete slot map (`Keeper_portrait_equipment.of_json`)
 */
export function buildPortraitPreviewUrl(
  keeper: string,
  size = 256,
  previewItemId?: string | null,
  expectedEquipment?: KeeperEquipment | null,
  style?: KeeperPortraitStyle | null,
  scene?: KeeperScene | null,
): string {
  const params = new URLSearchParams({ size: String(size) })
  const trimmedPreview = typeof previewItemId === 'string' ? previewItemId.trim() : ''
  if (trimmedPreview.length > 0) {
    params.set('preview', trimmedPreview)
  }
  if (style != null) params.set('style', style)
  if (scene != null) params.set('scene', scene)
  if (expectedEquipment) {
    params.set('expected_equipment', JSON.stringify(expectedEquipment))
  }
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/portrait.png?${params.toString()}`
}

// ── Roster Loader & Pure Sorter ──────────────────────────────────────────

interface TurnListItem {
  readonly keeper_name: string
  readonly status: 'ok' | 'unavailable'
  readonly chat_control_token: string | null
  readonly active: KeeperRosterItem['active_turn']
  /** The running turn's interrupt token, kept only when the Owner names the
   * turn `autonomous`. A Steer may cut that turn; a chat operation another
   * client sent and a maintenance run are never Steer targets. */
  readonly autonomous_interrupt_token: string | null
  readonly waiting: KeeperWaitingSummary | KeeperWaitingUnavailable | null
}

function decodePathRest(raw: unknown): KeeperPathRest | null {
  return decodeKeeperPathRest(raw)
}

function decodeLaneFailures(raw: unknown): readonly KeeperLaneFailure[] {
  return decodeKeeperLaneFailures(raw)
}

function decodeTurnPreview(raw: unknown): KeeperActiveTurnPreview | null {
  if (!isRecord(raw)) return null
  if (typeof raw.status_text !== 'string') return null
  const activity = asStr(raw.activity)
  const updatedAt = asNum(raw.updated_at_unix)
  if (!activity || updatedAt === null) return null
  const statusText = raw.status_text
  const textTail = typeof raw.text_tail === 'string' ? raw.text_tail : ''
  const lastTool = asStr(raw.last_tool)
  const revision = asNum(raw.revision)
  return {
    status_text: statusText,
    activity,
    open_activities: decodeOpenActivities(raw.open_activities),
    preparation: decodeTurnPreparation(raw.preparation),
    work_context: decodeTurnWorkContext(raw.work_context),
    text_tail: textTail,
    last_tool: lastTool,
    last_failure: asStr(raw.last_failure),
    runtime_id: asStr(raw.runtime_id),
    updated_at_unix: updatedAt,
    revision: revision !== null && Number.isInteger(revision) && revision >= 1 ? revision : null,
  }
}

const keepersApiRosterQuery = graphql`
  query KeepersApiRosterQuery($fresh: Boolean, $name: String, $offset: Int) {
    keepers(fresh: $fresh, name: $name, offset: $offset) {
      observerInstanceId
      total
      limit
      truncated
      offset
      nextOffset
      rosterRevision
      candle {
        __typename
        ... on KeeperCandleReady {
          status
        }
        ... on KeeperCandleOff {
          status
        }
        ... on KeeperCandleDisabled {
          status
        }
      }
      keepers {
        __typename
        ... on KeeperRosterReady {
          name
          group
          ownership {
            kind
            ownerAccountId
          }
          meta {
            sandboxProfile
          }
          status
          phase
          health
          paused
          keepaliveRunning
          activationMode
          runtimeId
          context {
            contextRatio
            contextTokens
            contextMax
            provenance
            estimatedContextRatio
            metricsUnavailableReason
          }
          attention {
            state
            summary
          }
          runtimeBlockerSummary
          runtimeBlockerSignature
          runtimePathRest {
            status
            runtimeId
            releaseAt
            releaseBasis
          }
          operatorDisposition
          operatorDispositionReason
          failingSince
          nextAction
          runtimeLaneObservationJson
          lastFailure {
            cause
            atUnix
          }
          recentTurns {
            knownSince
            slots {
              startsAt
              ok
              rested
              failed
              scheduled
              reacted
              chat
              own
              unknown
            }
          }
          portrait {
            __typename
            ... on KeeperPortraitReady {
              equipment {
                face
                neck
                head
                hand
                base
                back
              }
            }
            ... on KeeperPortraitUnavailable {
              reason
            }
          }
          candleBalanceMilli
          candleAccountRevision
        }
        ... on KeeperRosterDeclared {
          name
          group
          ownership {
            kind
            ownerAccountId
          }
          status
          phase
          keepaliveRunning
          attention {
            state
            summary
          }
          preparationRequirements
          portrait {
            __typename
            ... on KeeperPortraitReady {
              equipment {
                face
                neck
                head
                hand
                base
                back
              }
            }
            ... on KeeperPortraitUnavailable {
              reason
            }
          }
          candleBalanceMilli
          candleAccountRevision
        }
        ... on KeeperRosterUnreadable {
          name
          group
          ownership {
            kind
            ownerAccountId
          }
          keepaliveRunning
          effectiveMetaError {
            message
          }
          persistedMeta {
            sandboxProfile
          }
          persistedActivationMode
          portrait {
            __typename
            ... on KeeperPortraitReady {
              equipment {
                face
                neck
                head
                hand
                base
                back
              }
            }
            ... on KeeperPortraitUnavailable {
              reason
            }
          }
          candleBalanceMilli
          candleAccountRevision
        }
      }
    }
  }
`

const keepersApiTurnsQuery = graphql`
  query KeepersApiTurnsQuery {
    keeperTurns {
      observerInstanceId
      waitingErrors {
        source
        waitingOn
        what
        wakeProducer
        nextAction
      }
      keepers {
        __typename
        ... on KeeperTurnReady {
          keeperName
          chatControlToken
          turn {
            lane
            turnRef
            startedAtUnix
            interruptToken
            ownerKey
            previewObservedThrough
            preview {
              statusText
              runtimeId
              activity
              openActivities {
                __typename
                ... on KeeperTurnOpenResponse {
                  channel
                  prefill {
                    processedTokens
                    totalTokens
                  }
                  startedAtUnix
                  sinceUnix
                }
                ... on KeeperTurnOpenTool {
                  toolUseId
                  name
                  stage
                  startedAtUnix
                  sinceUnix
                  cohort {
                    batchIndex
                    batchSize
                    concurrent
                  }
                  reach
                }
              }
              textTail
              lastTool
              lastFailure
              updatedAtUnix
              revision
              preparation {
                phase
                startedAtUnix
                state
              }
              workContext {
                taskId
                startReasons
              }
            }
          }
          waiting {
            state
            waitingCount
            stateHoldingCount
            sources {
              source
              count
            }
            dueAt
            waitingHeads {
              source
              what
              dueAt
              nextAction
            }
          }
        }
        ... on KeeperTurnUnavailable {
          keeperName
          detail
          waiting {
            state
            waitingCount
            stateHoldingCount
            sources {
              source
              count
            }
            dueAt
            waitingHeads {
              source
              what
              dueAt
              nextAction
            }
          }
        }
      }
    }
  }
`

function decodeError(code: string, message: string): ApiError {
  return { kind: 'decode', status: 200, code, message, retryable: false }
}

function parseJsonStringOrNull(raw: string | null | undefined): unknown {
  if (typeof raw !== 'string' || raw.trim().length === 0) return null
  try {
    return JSON.parse(raw) as unknown
  } catch {
    return null
  }
}

function mapRelayOwnership(
  raw: { readonly kind: 'OPERATOR' | 'PERSON' | 'UNKNOWN' | '%future added value'; readonly ownerAccountId: string | null | undefined },
): Result<KeeperOwnership, ApiError> {
  switch (raw.kind) {
    case 'OPERATOR':
      return ok(OPERATOR_OWNERSHIP)
    case 'PERSON': {
      const ownerAccountId = asStr(raw.ownerAccountId)
      return ok(ownerAccountId ? { kind: 'person', ownerAccountId } : UNKNOWN_OWNERSHIP)
    }
    case 'UNKNOWN':
      return ok(UNKNOWN_OWNERSHIP)
    default: {
      const unknownKind: '%future added value' = raw.kind
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperOwnershipKind 값: ${String(unknownKind)}`))
    }
  }
}

function mapRelayAttention(
  raw: { readonly state: 'CLEAR' | 'RETRYING' | 'BLOCKED' | '%future added value'; readonly summary: string | null | undefined },
): Result<KeeperRosterItem['attention'], ApiError> {
  switch (raw.state) {
    case 'CLEAR':
      return ok(decodeKeeperAttention({ state: 'clear', summary: raw.summary }))
    case 'RETRYING':
      return ok(decodeKeeperAttention({ state: 'retrying', summary: raw.summary }))
    case 'BLOCKED':
      return ok(decodeKeeperAttention({ state: 'blocked', summary: raw.summary }))
    default: {
      const unknownState: '%future added value' = raw.state
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperAttentionState 값: ${String(unknownState)}`))
    }
  }
}

function mapRelayContextProvenance(
  raw: 'MEASURED' | 'ESTIMATED' | 'UNAVAILABLE' | '%future added value',
): Result<'measured' | 'estimated' | 'unavailable', ApiError> {
  switch (raw) {
    case 'MEASURED':
      return ok('measured')
    case 'ESTIMATED':
      return ok('estimated')
    case 'UNAVAILABLE':
      return ok('unavailable')
    default: {
      const unknownProv: '%future added value' = raw
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperContextProvenance 값: ${String(unknownProv)}`))
    }
  }
}

function mapRelayPathRestStatus(
  raw: 'SERVING' | 'RESTING' | '%future added value',
): Result<'serving' | 'resting', ApiError> {
  switch (raw) {
    case 'SERVING':
      return ok('serving')
    case 'RESTING':
      return ok('resting')
    default: {
      const unknownStatus: '%future added value' = raw
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperPathRestStatus 값: ${String(unknownStatus)}`))
    }
  }
}

function mapRelayPreparationRequirement(
  raw: 'RUNTIME_CHECK_REQUIRED' | 'SANDBOX_CHECK_REQUIRED' | 'DECLARATION_INVALID' | '%future added value',
): Result<KeeperPreparationRequirement, ApiError> {
  switch (raw) {
    case 'RUNTIME_CHECK_REQUIRED':
      return ok('runtime_check_required')
    case 'SANDBOX_CHECK_REQUIRED':
      return ok('sandbox_check_required')
    case 'DECLARATION_INVALID':
      return ok('declaration_invalid')
    default: {
      const unknownReq: '%future added value' = raw
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperPreparationRequirement 값: ${String(unknownReq)}`))
    }
  }
}

function mapRelayPortrait(
  portrait:
    | { readonly __typename: 'KeeperPortraitReady'; readonly equipment: { readonly face: string; readonly neck: string; readonly head: string; readonly hand: string; readonly base: string; readonly back: string } }
    | { readonly __typename: 'KeeperPortraitUnavailable'; readonly reason: string }
    | { readonly __typename: '%other' },
): Result<KeeperEquipment | null, ApiError> {
  switch (portrait.__typename) {
    case 'KeeperPortraitReady':
      return ok(isKeeperEquipment(portrait.equipment) ? portrait.equipment : null)
    case 'KeeperPortraitUnavailable':
      return ok(null)
    default: {
      const unknownPortrait: '%other' = portrait.__typename
      return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperPortraitReading 분기: ${String(unknownPortrait)}`))
    }
  }
}

function mapRelayTurnLane(
  raw: 'AUTONOMOUS' | 'CHAT_OPERATION' | 'MAINTENANCE' | '%future added value',
): Result<'autonomous' | 'chat_operation' | 'maintenance', ApiError> {
  switch (raw) {
    case 'AUTONOMOUS':
      return ok('autonomous')
    case 'CHAT_OPERATION':
      return ok('chat_operation')
    case 'MAINTENANCE':
      return ok('maintenance')
    default: {
      const unknownLane: '%future added value' = raw
      return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnLane 값: ${String(unknownLane)}`))
    }
  }
}

function mapRelayTurnActivity(
  raw: 'PREPARING' | 'AWAITING_RESPONSE' | 'RECEIVING_RESPONSE' | 'TOOL_OBSERVED' | 'FAILED' | '%future added value',
): Result<string, ApiError> {
  switch (raw) {
    case 'PREPARING':
      return ok('preparing')
    case 'AWAITING_RESPONSE':
      return ok('awaiting_response')
    case 'RECEIVING_RESPONSE':
      return ok('receiving_response')
    case 'TOOL_OBSERVED':
      return ok('tool_observed')
    case 'FAILED':
      return ok('failed')
    default: {
      const unknownActivity: '%future added value' = raw
      return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnActivity 값: ${String(unknownActivity)}`))
    }
  }
}

function mapRelayPreparationPhase(
  raw: 'TASK' | 'WORLD' | 'CONTEXT' | 'PROMPT' | 'TOOLS' | 'SKILLS' | 'LANE_INPUTS' | 'WORKSPACE_MEMORY' | 'WIKI' | '%future added value',
): Result<string, ApiError> {
  switch (raw) {
    case 'TASK':
      return ok('task')
    case 'WORLD':
      return ok('world')
    case 'CONTEXT':
      return ok('context')
    case 'PROMPT':
      return ok('prompt')
    case 'TOOLS':
      return ok('tools')
    case 'SKILLS':
      return ok('skills')
    case 'LANE_INPUTS':
      return ok('lane_inputs')
    case 'WORKSPACE_MEMORY':
      return ok('workspace_memory')
    case 'WIKI':
      return ok('wiki')
    default: {
      const unknownPhase: '%future added value' = raw
      return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnPreparationPhase 값: ${String(unknownPhase)}`))
    }
  }
}

function mapRelayPreparationState(
  raw: 'ACTIVE' | 'PREPARED' | 'REJECTED' | 'RAISED' | 'CANCELLED' | '%future added value',
): Result<'active' | 'prepared' | 'rejected' | 'raised' | 'cancelled', ApiError> {
  switch (raw) {
    case 'ACTIVE':
      return ok('active')
    case 'PREPARED':
      return ok('prepared')
    case 'REJECTED':
      return ok('rejected')
    case 'RAISED':
      return ok('raised')
    case 'CANCELLED':
      return ok('cancelled')
    default: {
      const unknownState: '%future added value' = raw
      return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnPreparationState 값: ${String(unknownState)}`))
    }
  }
}

function mapRelayWaitingState(
  raw: 'IDLE' | 'BUSY' | 'WAITING' | 'DEFERRED' | '%future added value',
): Result<KeeperWaitingSummary['state'], ApiError> {
  switch (raw) {
    case 'IDLE':
      return ok('idle')
    case 'BUSY':
      return ok('busy')
    case 'WAITING':
      return ok('waiting')
    case 'DEFERRED':
      return ok('deferred')
    default: {
      const unknownState: '%future added value' = raw
      return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnWaitingState 값: ${String(unknownState)}`))
    }
  }
}

type RelayTurnWaiting = NonNullable<
  Extract<KeepersApiTurnsQuery$data['keeperTurns']['keepers'][number], { readonly __typename: 'KeeperTurnReady' }>['waiting']
>

function mapRelayTurnWaiting(raw: RelayTurnWaiting | null | undefined): Result<KeeperWaitingSummary | null, ApiError> {
  if (!raw) return ok(null)
  const stateRes = mapRelayWaitingState(raw.state)
  if (!stateRes.ok) return stateRes
  const sources: Record<string, number> = {}
  for (const entry of raw.sources) {
    sources[entry.source] = entry.count
  }
  return ok(decodeWaitingSummary({
    state: stateRes.value,
    waiting_count: raw.waitingCount,
    state_holding_count: raw.stateHoldingCount,
    sources,
    due_at: raw.dueAt,
    waiting_heads: raw.waitingHeads.map((head) => ({
      source: head.source,
      what: head.what,
      next_action: head.nextAction,
      due_at: head.dueAt,
    })),
  }))
}

type RelayTurnPreview = NonNullable<
  NonNullable<
    Extract<KeepersApiTurnsQuery$data['keeperTurns']['keepers'][number], { readonly __typename: 'KeeperTurnReady' }>['turn']
  >['preview']
>

function mapRelayTurnPreview(raw: RelayTurnPreview | null | undefined): Result<KeeperActiveTurnPreview | null, ApiError> {
  if (!raw) return ok(null)
  const activityRes = mapRelayTurnActivity(raw.activity)
  if (!activityRes.ok) return activityRes
  const updatedAt = asNum(raw.updatedAtUnix)
  if (typeof raw.statusText !== 'string' || updatedAt === null) return ok(null)

  const openWire: Record<string, unknown>[] = []
  for (const entry of raw.openActivities) {
    switch (entry.__typename) {
      case 'KeeperTurnOpenResponse': {
        let channel: 'none' | 'thinking' | 'text'
        let prefill: { readonly processed_tokens: number; readonly total_tokens: number } | undefined
        switch (entry.channel) {
          case 'NO_CONTENT':
            channel = 'none'
            break
          case 'PREFILL':
            channel = 'none'
            prefill = entry.prefill
              ? {
                  processed_tokens: entry.prefill.processedTokens,
                  total_tokens: entry.prefill.totalTokens,
                }
              : undefined
            break
          case 'THINKING':
            channel = 'thinking'
            break
          case 'TEXT':
            channel = 'text'
            break
          default: {
            const unknownChannel: '%future added value' = entry.channel
            return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnResponseChannel 값: ${String(unknownChannel)}`))
          }
        }
        openWire.push({
          kind: 'response',
          channel,
          ...(prefill !== undefined ? { prefill } : {}),
          started_at_unix: entry.startedAtUnix,
          since_unix: entry.sinceUnix,
        })
        break
      }
      case 'KeeperTurnOpenTool': {
        let stage: 'requested' | 'executing'
        switch (entry.stage) {
          case 'REQUESTED':
            stage = 'requested'
            break
          case 'EXECUTING':
            stage = 'executing'
            break
          default: {
            const unknownStage: '%future added value' = entry.stage
            return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnToolStage 값: ${String(unknownStage)}`))
          }
        }
        openWire.push({
          kind: 'tool',
          tool_use_id: entry.toolUseId,
          name: entry.name,
          stage,
          started_at_unix: entry.startedAtUnix,
          since_unix: entry.sinceUnix,
          cohort: entry.cohort
            ? {
                batch_index: entry.cohort.batchIndex,
                batch_size: entry.cohort.batchSize,
                concurrent: entry.cohort.concurrent,
              }
            : null,
          reach: entry.reach,
        })
        break
      }
      default: {
        const unknownOpen: '%other' = entry.__typename
        return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnOpenActivity 분기: ${String(unknownOpen)}`))
      }
    }
  }

  let preparation = null
  if (raw.preparation) {
    const phaseRes = mapRelayPreparationPhase(raw.preparation.phase)
    if (!phaseRes.ok) return phaseRes
    const stateRes = mapRelayPreparationState(raw.preparation.state)
    if (!stateRes.ok) return stateRes
    preparation = decodeTurnPreparation({
      phase: phaseRes.value,
      state: stateRes.value,
      started_at_unix: raw.preparation.startedAtUnix,
    })
  }

  const workContext = raw.workContext
    ? decodeTurnWorkContext({
        task_id: raw.workContext.taskId,
        start_reasons: raw.workContext.startReasons,
      })
    : null

  const revision = asNum(raw.revision)
  return ok({
    status_text: raw.statusText,
    activity: activityRes.value,
    open_activities: decodeOpenActivities(openWire),
    preparation,
    work_context: workContext,
    text_tail: typeof raw.textTail === 'string' ? raw.textTail : '',
    last_tool: asStr(raw.lastTool),
    last_failure: asStr(raw.lastFailure),
    runtime_id: asStr(raw.runtimeId),
    updated_at_unix: updatedAt,
    revision: revision !== null && Number.isInteger(revision) && revision >= 1 ? revision : null,
  })
}

export function mapRelayKeeperTurnsSnapshot(
  snapshot: KeepersApiTurnsQuery$data['keeperTurns'] | null | undefined,
  readOrder: number,
): Result<KeeperTurns, ApiError> {
  if (!snapshot || !Array.isArray(snapshot.keepers as unknown) || !Array.isArray(snapshot.waitingErrors as unknown)) {
    return err(decodeError('invalid_keeper_turns', 'Query.keeperTurns 응답 형식이 잘못되었습니다.'))
  }
  const waitingUnavailable = decodeWaitingUnavailable(
    snapshot.waitingErrors.map((entry) => ({
      source: entry.source,
      waiting_on: entry.waitingOn,
      what: entry.what,
      wake_producer: entry.wakeProducer,
      next_action: entry.nextAction,
    })),
  )
  const map = new Map<string, TurnListItem>()
  for (const row of snapshot.keepers) {
    if (!isRecord(row)) {
      return err(decodeError('invalid_keeper_turns', 'Query.keeperTurns: Keeper 턴 행 형식이 잘못되었습니다.'))
    }
    switch (row.__typename) {
      case 'KeeperTurnReady': {
        const name = asStr(row.keeperName)
        if (!name) continue
        let active: KeeperActiveTurn | null = null
        let autonomousInterruptToken: string | null = null
        if (row.turn) {
          const laneRes = mapRelayTurnLane(row.turn.lane)
          if (!laneRes.ok) return laneRes
          const previewRes = mapRelayTurnPreview(row.turn.preview)
          if (!previewRes.ok) return previewRes
          active = {
            lane: laneRes.value,
            turn_ref: asStr(row.turn.turnRef),
            owner_key: asStr(row.turn.ownerKey),
            preview_observed_through: asNum(row.turn.previewObservedThrough),
            started_at_unix: asNum(row.turn.startedAtUnix) ?? 0,
            preview: previewRes.value,
          }
          if (laneRes.value === 'autonomous') {
            autonomousInterruptToken = asStr(row.turn.interruptToken)
          }
        }
        const waitingRes = waitingUnavailable
          ? ok(waitingUnavailable)
          : mapRelayTurnWaiting(row.waiting)
        if (!waitingRes.ok) return waitingRes
        map.set(name, {
          keeper_name: name,
          status: 'ok',
          chat_control_token: asStr(row.chatControlToken),
          active,
          autonomous_interrupt_token: autonomousInterruptToken,
          waiting: waitingRes.value,
        })
        break
      }
      case 'KeeperTurnUnavailable': {
        const name = asStr(row.keeperName)
        if (!name) continue
        const waitingRes = waitingUnavailable
          ? ok(waitingUnavailable)
          : mapRelayTurnWaiting(row.waiting)
        if (!waitingRes.ok) return waitingRes
        map.set(name, {
          keeper_name: name,
          status: 'unavailable',
          chat_control_token: null,
          active: null,
          autonomous_interrupt_token: null,
          waiting: waitingRes.value,
        })
        break
      }
      default: {
        const unknownRow: '%other' = row.__typename
        return err(decodeError('invalid_keeper_turns', `Query.keeperTurns: 알 수 없는 KeeperTurnEntry 분기: ${String(unknownRow)}`))
      }
    }
  }
  return ok({
    observerInstance: asStr(snapshot.observerInstanceId),
    rows: map,
    readOrder,
  })
}

export function mapRelayKeeperRosterPage(
  page: KeepersApiRosterQuery$data['keepers'] | null | undefined,
  readOrder: number,
): Result<KeeperRosterPageSlice, ApiError> {
  if (!page || !Array.isArray(page.keepers as unknown)) {
    return err(decodeError('invalid_keeper_roster', 'Query.keepers 응답 형식이 잘못되었습니다.'))
  }
  let hasCandleProjection = false
  if (page.candle !== null && page.candle !== undefined) {
    switch (page.candle.__typename) {
      case 'KeeperCandleReady':
      case 'KeeperCandleOff':
      case 'KeeperCandleDisabled':
        hasCandleProjection = true
        break
      default: {
        const unknownCandle: '%other' = page.candle.__typename
        return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperCandleObservation 분기: ${String(unknownCandle)}`))
      }
    }
  }

  const rows: KeeperRosterItem[] = []
  for (const row of page.keepers) {
    if (!isRecord(row)) {
      return err(decodeError('invalid_keeper_roster', 'Query.keepers: Keeper 행 형식이 잘못되었습니다.'))
    }
    switch (row.__typename) {
      case 'KeeperRosterReady': {
        const name = asStr(row.name)
        if (!name) continue
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const provRes = mapRelayContextProvenance(row.context.provenance)
        if (!provRes.ok) return provRes
        const attRes = mapRelayAttention(row.attention)
        if (!attRes.ok) return attRes
        const restStatusRes = mapRelayPathRestStatus(row.runtimePathRest.status)
        if (!restStatusRes.ok) return restStatusRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const lf = row.lastFailure && asStr(row.lastFailure.cause)
          ? { cause: asStr(row.lastFailure.cause)!, at_unix: asNum(row.lastFailure.atUnix) }
          : null
        const turnsBreakdown = row.recentTurns
          ? decodeRecentTurns({
              known_since: row.recentTurns.knownSince,
              slots: row.recentTurns.slots.map((slot) => ({
                starts_at: slot.startsAt,
                ok: slot.ok,
                rested: slot.rested,
                failed: slot.failed,
                scheduled: slot.scheduled,
                reacted: slot.reacted,
                chat: slot.chat,
                own: slot.own,
                unknown: slot.unknown,
              })),
            })
          : null
        const turns24h = turnsBreakdown === null
          ? null
          : turnsBreakdown.ok + turnsBreakdown.rested + turnsBreakdown.failed
        const laneObs = parseJsonStringOrNull(row.runtimeLaneObservationJson)
        rows.push({
          name,
          declaration: null,
          ownership: ownershipRes.value,
          status: asStr(row.status) ?? 'unknown',
          phase: asStr(row.phase) ?? 'idle',
          health: asStr(row.health) ?? 'unknown',
          paused: row.paused === true,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: asStr(row.activationMode) ?? 'manual',
          runtime_id: asStr(row.runtimeId) ?? 'unassigned',
          sandbox_profile: asStr(row.meta.sandboxProfile),
          group: keeperGroupName(row.group),
          context_ratio: asNum(row.context.contextRatio),
          context_tokens: asNum(row.context.contextTokens),
          context_max: asNum(row.context.contextMax),
          context_provenance: provRes.value,
          estimated_context_ratio: asNum(row.context.estimatedContextRatio),
          context_unavailable_reason: asStr(row.context.metricsUnavailableReason),
          attention: attRes.value,
          runtime_blocker_summary: asStr(row.runtimeBlockerSummary),
          runtime_blocker_signature: asStr(row.runtimeBlockerSignature),
          runtime_blocker_class: null,
          runtime_path_rest: decodePathRest({
            status: restStatusRes.value,
            runtime_id: row.runtimePathRest.runtimeId,
            release_at: row.runtimePathRest.releaseAt,
            release_basis: row.runtimePathRest.releaseBasis,
          }),
          operator_disposition: asStr(row.operatorDisposition),
          operator_disposition_reason: asStr(row.operatorDispositionReason),
          failing_since: asNum(row.failingSince),
          next_action: asStr(row.nextAction),
          runtime_lane_failures: decodeLaneFailures(laneObs),
          last_terminal_failure: decodeKeeperTerminalFailure(laneObs),
          last_failure: lf,
          directory_issue: null,
          turns_24h: turns24h,
          turns_24h_breakdown: turnsBreakdown,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      case 'KeeperRosterDeclared': {
        const name = asStr(row.name)
        if (!name) continue
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const attRes = mapRelayAttention(row.attention)
        if (!attRes.ok) return attRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const requirements: KeeperPreparationRequirement[] = []
        for (const req of row.preparationRequirements) {
          const reqRes = mapRelayPreparationRequirement(req)
          if (!reqRes.ok) return reqRes
          requirements.push(reqRes.value)
        }
        rows.push({
          name,
          declaration: { requirements },
          ownership: ownershipRes.value,
          status: asStr(row.status) ?? 'unknown',
          phase: asStr(row.phase) ?? 'idle',
          health: 'unknown',
          paused: false,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: 'manual',
          runtime_id: 'unassigned',
          sandbox_profile: null,
          group: keeperGroupName(row.group),
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          attention: attRes.value,
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          runtime_blocker_class: null,
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          next_action: null,
          runtime_lane_failures: [],
          last_terminal_failure: null,
          last_failure: null,
          directory_issue: null,
          turns_24h: null,
          turns_24h_breakdown: null,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      case 'KeeperRosterUnreadable': {
        const name = asStr(row.name)
        if (!name) continue
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const issue = asStr(row.effectiveMetaError.message)
        rows.push({
          name,
          declaration: null,
          ownership: ownershipRes.value,
          status: 'unknown',
          phase: issue ? 'error' : 'idle',
          health: issue ? 'failing' : 'unknown',
          paused: false,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: asStr(row.persistedActivationMode) ?? 'manual',
          runtime_id: 'unassigned',
          sandbox_profile: row.persistedMeta ? asStr(row.persistedMeta.sandboxProfile) : null,
          group: keeperGroupName(row.group),
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          attention: issue !== null ? { state: 'blocked', summary: issue } : { state: 'clear' },
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          runtime_blocker_class: null,
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          next_action: null,
          runtime_lane_failures: [],
          last_terminal_failure: null,
          last_failure: null,
          directory_issue: issue,
          turns_24h: null,
          turns_24h_breakdown: null,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      default: {
        const unknownRow: '%other' = row.__typename
        return err(decodeError('invalid_keeper_roster', `Query.keepers: 알 수 없는 KeeperRosterRow 분기: ${String(unknownRow)}`))
      }
    }
  }

  const total = asSafeInt(page.total)
  const listing: KeeperListing = {
    rows,
    total: total !== null && total >= 0 ? total : undefined,
    truncated: typeof page.truncated === 'boolean' ? page.truncated : undefined,
    observerInstance: asStr(page.observerInstanceId),
    hasCandleProjection,
    readOrder,
  }
  return ok({
    listing,
    revision: page.rosterRevision ?? undefined,
    offset: page.offset ?? undefined,
    limit: page.limit,
    next: page.nextOffset ?? undefined,
  })
}

const OPERATOR_OWNERSHIP: KeeperOwnership = Object.freeze({ kind: 'operator' })
const UNKNOWN_OWNERSHIP: KeeperOwnership = Object.freeze({ kind: 'unknown' })

export function decodeKeeperOwnership(raw: Record<string, unknown>): KeeperOwnership {
  const ownership = raw.ownership
  if (ownership !== undefined) {
    if (isRecord(ownership)) {
      const kind = asStr(ownership.kind)
      if (kind === 'operator') return OPERATOR_OWNERSHIP
      if (kind === 'person') {
        const ownerAccountId =
          asStr(ownership.owner_account_id)
          ?? asStr(ownership.owner_id)
          ?? (ownership.owner_account_id === undefined && ownership.owner_id === undefined
            ? asStr(raw.owner_account_id) ?? asStr(raw.owner_id)
            : null)
        return ownerAccountId ? { kind: 'person', ownerAccountId } : UNKNOWN_OWNERSHIP
      }
      return UNKNOWN_OWNERSHIP
    }
    const kind = asStr(ownership)
    if (kind === 'operator') return OPERATOR_OWNERSHIP
    if (kind === 'person') {
      const ownerAccountId = asStr(raw.owner_account_id) ?? asStr(raw.owner_id)
      return ownerAccountId ? { kind: 'person', ownerAccountId } : UNKNOWN_OWNERSHIP
    }
    return UNKNOWN_OWNERSHIP
  }
  const kind = asStr(raw.owner_kind)
  if (kind === 'operator') return OPERATOR_OWNERSHIP
  if (kind === 'person') {
    const ownerAccountId = asStr(raw.owner_account_id) ?? asStr(raw.owner_id)
    return ownerAccountId ? { kind: 'person', ownerAccountId } : UNKNOWN_OWNERSHIP
  }
  return UNKNOWN_OWNERSHIP
}

function decodePreparationRequirement(raw: unknown): KeeperPreparationRequirement {
  switch (raw) {
    case 'runtime_check_required':
    case 'sandbox_check_required':
    case 'declaration_invalid':
      return raw
    default:
      throw new Error(`Unknown Keeper preparation requirement: ${JSON.stringify(raw)}`)
  }
}

/** A row the server built for a Keeper declared in config that has never
 *  started (`Keeper_declared_roster.to_json`). `false` says the same thing as
 *  the key being absent. */
function decodeKeeperDeclaration(raw: Record<string, unknown>): KeeperDeclaration | null {
  const flag = raw.declaration_only
  if (flag === undefined || flag === false) return null
  if (flag !== true) throw new Error(`Keeper row declaration_only is not a boolean: ${JSON.stringify(flag)}`)
  if (!Array.isArray(raw.preparation_requirements)) {
    throw new Error('Keeper declaration row has no preparation_requirements list')
  }
  return { requirements: raw.preparation_requirements.map(decodePreparationRequirement) }
}

export function decodeKeeperRoster(gateRaw: unknown): KeeperRosterItem[] {
  const list = isRecord(gateRaw) && Array.isArray(gateRaw.keepers) ? gateRaw.keepers : []
  const items: KeeperRosterItem[] = []
  for (const raw of list) {
    if (!isRecord(raw)) continue
    const name = asStr(raw.name)
    if (!name) continue
    const meta = isRecord(raw.meta) ? raw.meta : null
    const issue = isRecord(raw.effective_meta_error) ? asStr(raw.effective_meta_error.message) : null
    const lf = isRecord(raw.last_failure) && asStr(raw.last_failure.cause)
      ? { cause: asStr(raw.last_failure.cause)!, at_unix: asNum(raw.last_failure.at_unix) }
      : null

    const turnsBreakdown = decodeRecentTurns(raw.recent_turns)
    const turns24h = turnsBreakdown === null
      ? null
      : turnsBreakdown.ok + turnsBreakdown.rested + turnsBreakdown.failed

    let portraitEquipment: KeeperEquipment | null = null
    if (isRecord(raw.portrait) && raw.portrait.state === 'ready' && isKeeperEquipment(raw.portrait.equipment)) {
      portraitEquipment = raw.portrait.equipment
    }

    const candleVal = typeof raw.candle_balance_milli === 'string' || typeof raw.candle_balance_milli === 'number'
      ? raw.candle_balance_milli
      : null
    const ctxProvRaw = asStr(raw.context_provenance)
    const contextProvenance = ctxProvRaw === 'measured' || ctxProvRaw === 'estimated' || ctxProvRaw === 'unavailable'
      ? ctxProvRaw
      : null
    const pathRest = decodePathRest(raw.runtime_path_rest)
    const laneFailures = decodeLaneFailures(raw.runtime_lane_observation)
    const ownership = decodeKeeperOwnership(raw)
    const declaration = decodeKeeperDeclaration(raw)

    items.push({
      name,
      declaration,
      ownership,
      status: asStr(raw.status) ?? 'unknown',
      phase: asStr(raw.phase) ?? (issue ? 'error' : 'idle'),
      health: asStr(raw.health) ?? (issue ? 'failing' : 'unknown'),
      paused: raw.paused === true,
      keepalive_running: raw.keepalive_running === true,
      activation_mode: asStr(raw.activation_mode) ?? 'manual',
      runtime_id: asStr(raw.runtime_id) ?? 'unassigned',
      sandbox_profile: meta ? asStr(meta.sandbox_profile) : null,
      group: raw.group === null || typeof raw.group === 'string' ? keeperGroupName(raw.group) : undefined,
      context_ratio: asNum(raw.context_ratio),
      context_tokens: asNum(raw.context_tokens),
      context_max: asNum(raw.context_max),
      context_provenance: contextProvenance,
      estimated_context_ratio: asNum(raw.estimated_context_ratio),
      context_unavailable_reason: asStr(raw.context_metrics_unavailable_reason),
      attention: issue !== null ? { state: 'blocked', summary: issue } : decodeKeeperAttention(raw.attention),
      runtime_blocker_summary: asStr(raw.runtime_blocker_summary),
      runtime_blocker_signature: asStr(raw.runtime_blocker_signature),
      runtime_blocker_class: asStr(raw.runtime_blocker_class),
      runtime_path_rest: pathRest,
      operator_disposition: asStr(raw.operator_disposition),
      operator_disposition_reason: asStr(raw.operator_disposition_reason),
      failing_since: asNum(raw.failing_since),
      next_action: asStr(raw.next_action),
      runtime_lane_failures: laneFailures,
      last_terminal_failure: decodeKeeperTerminalFailure(raw.runtime_lane_observation),
      last_failure: lf,
      directory_issue: issue,
      turns_24h: turns24h,
      turns_24h_breakdown: turnsBreakdown,
      candle_balance_milli: candleVal,
      candle_account_revision: readCandleAccountRevision(raw.candle_account_revision),
      portrait_equipment: portraitEquipment,
      chat_control_token: null,
      waiting_summary: null,
      active_turn: null,
    })
  }
  return items
}

export function needsRosterAttention(k: KeeperRosterItem): boolean {
  return k.attention.state === 'blocked'
}

export function filterAndSortRoster(
  items: readonly KeeperRosterItem[],
  mode: RosterMode,
  query: string,
): readonly KeeperRosterItem[] {
  const q = query.trim().toLowerCase()
  const filtered = q.length === 0
    ? [...items]
    : items.filter((k) =>
        k.name.toLowerCase().includes(q)
        || (k.group?.toLowerCase().includes(q) ?? false)
        || k.runtime_id.toLowerCase().includes(q)
        || k.health.toLowerCase().includes(q)
        || (k.runtime_blocker_summary?.toLowerCase().includes(q) ?? false),
      )

  if (mode === 'attention') {
    const scored = filtered.map((item) => {
      const score = needsRosterAttention(item) ? 0 : isKeeperPathResting(item) ? 1 : item.paused ? 2 : 3
      const ctx = item.context_ratio !== null
        ? item.context_ratio
        : item.context_provenance === 'estimated' && item.estimated_context_ratio != null
          ? item.estimated_context_ratio
          : -1
      return { item, score, ctx }
    })
    scored.sort((a, b) => {
      if (a.score !== b.score) return a.score - b.score
      return b.ctx - a.ctx || a.item.name.localeCompare(b.item.name)
    })
    return scored.map((entry) => entry.item)
  }
  if (mode === 'wall24h') {
    return filtered.sort((a, b) => {
      const diff = (b.turns_24h ?? -1) - (a.turns_24h ?? -1)
      return diff !== 0 ? diff : a.name.localeCompare(b.name)
    })
  }
  return filtered.sort((a, b) => {
    const c = (a.group ?? '').localeCompare(b.group ?? '')
    return c !== 0 ? c : a.name.localeCompare(b.name)
  })
}

export type KeeperRosterSource = keyof typeof keeperRosterSources

export interface KeeperListing {
  readonly rows: readonly KeeperRosterItem[]
  readonly total?: number
  readonly truncated?: boolean
  readonly rosterRevision?: string
  readonly observerInstance: string | null
  readonly hasCandleProjection: boolean
  readonly readOrder: number
}

let keeperReadOrder = 0

export { sameKeeperListingScope }

interface KeeperTurns {
  readonly observerInstance: string | null
  readonly rows: ReadonlyMap<string, TurnListItem>
  readonly readOrder: number
}

function displacedKeeperSource(listing?: Observed<KeeperListing>, turns?: Observed<KeeperTurns>) {
  if (listing?.kind !== 'value' || turns?.kind !== 'value') return null
  const listed = listing.data
  const active = turns.data
  if (!listed.observerInstance || !active.observerInstance || listed.observerInstance === active.observerInstance) return null
  return listed.readOrder < active.readOrder
    ? { source: 'listing' as const, expected: active.observerInstance, previous: listed.observerInstance, readOrder: active.readOrder }
    : { source: 'turns' as const, expected: listed.observerInstance, readOrder: listed.readOrder }
}

function withinKeeperInstance<T extends { readonly observerInstance: string | null }>(
  result: Result<T, ApiError>, expected?: string,
): Result<T, ApiError> {
  if (expected === undefined || !result.ok || result.value.observerInstance === expected) return result
  return err({ kind: 'conflict_cas', status: null, code: 'keeper_observer_changed',
    message: 'Keeper 목록과 턴을 조회한 워크스페이스가 달라졌습니다.', retryable: false })
}

function loadKeeperTurns(reason: FetchReason, expected?: string) {
  return resourceCache.fetch<KeeperTurns>(
    keeperRosterSources.turns,
    async (signal) => {
      const readOrder = ++keeperReadOrder
      const res = await fetchRelaySnapshot<KeepersApiTurnsQuery>(
        keepersApiTurnsQuery,
        {},
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      const result = res.ok
        ? mapRelayKeeperTurnsSnapshot(res.value.keeperTurns, readOrder)
        : res
      return withinKeeperInstance(result, expected)
    },
    { ttlMs: 10_000, topics: [keeperRosterSources.turns], reason },
  )
}

const visibleKeeperListing = computed(() => {
  const listing = resourceCache.observe<KeeperListing>(keeperRosterSources.listing).value
  const turns = resourceCache.observe<KeeperTurns>(keeperRosterSources.turns).value
  return displacedKeeperSource(listing, turns)?.source === 'listing' ? observedLoading<KeeperListing>() : listing
})
const listingInstance = computed(() => {
  const listing = visibleKeeperListing.value
  return listing.kind === 'value' ? listing.data.observerInstance : undefined
})
const listingTurns = computed<Observed<ReadonlyMap<string, TurnListItem>>>(() => {
  const turns = resourceCache.observe<KeeperTurns>(keeperRosterSources.turns).value
  if (turns.kind !== 'value') return turns
  return turns.data.observerInstance === listingInstance.value
    ? { ...turns, data: turns.data.rows } : observedLoading()
})

export function readKeeperRosterSources() {
  return {
    roster: visibleKeeperListing.value,
    turns: listingTurns.value,
  }
}

export function keeperRowName(data: unknown): string | null {
  const payload = observerEventPayload(data)
  return payload ? asStr(payload.name) : null
}

export function keeperMemoryEvidenceChanged(event: string, data: unknown, keeper: string): boolean {
  const payload = observerEventPayload(data)
  if (!payload) return false
  switch (payload.type ?? event) {
    case 'keeper_turn_succeeded': return payload.name === keeper
    case 'workspace_dataset_changed': return payload.dataset === 'memory_health' && payload.keeper === keeper
    default: return false
  }
}

export type KeeperRosterRead = 'settled' | 'scope_changed'

function preserveRowOwnership(
  prevRow: KeeperRosterItem | undefined,
  nextRow: KeeperRosterItem,
): KeeperRosterItem {
  if (
    prevRow !== undefined
    && prevRow.ownership !== nextRow.ownership
    && keeperOwnershipKey(prevRow.ownership) === keeperOwnershipKey(nextRow.ownership)
  ) {
    return { ...nextRow, ownership: prevRow.ownership }
  }
  return nextRow
}

function fetchKeeperListing(
  reason: FetchReason, keeperName: string | null = null, recovery?: { expected: string; previous: string },
) {
  const key = keeperRosterSources.listing
  const previous = resourceCache.peek<KeeperListing>(key)
  return resourceCache.fetch<KeeperListing>(key, async (signal) => {
    const readRosterPage = async (
      vars: { readonly fresh?: boolean; readonly name?: string; readonly offset?: number },
      readOrder: number,
    ): Promise<Result<KeeperRosterPageSlice, ApiError>> => {
      const res = await fetchRelaySnapshot<KeepersApiRosterQuery>(
        keepersApiRosterQuery,
        vars,
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!res.ok) return res
      return mapRelayKeeperRosterPage(res.value.keepers, readOrder)
    }
    if (keeperName && previous?.kind === 'value' && previous.data.observerInstance && !previous.refreshError) {
      const index = previous.data.rows.findIndex(row => row.name === keeperName)
      if (index >= 0) {
        const readOrder = ++keeperReadOrder
        const result = await readRosterPage({ name: keeperName }, readOrder)
        if (!result.ok && result.error.kind !== 'not_found') return result
        if (result.ok) {
          const next = result.value.listing
          if (!sameKeeperListingScope(previous.data, next)) {
            // A retryable full-read failure must not retain another workspace
            // or an earlier operator's Candle projection.
            return err(listingScopeChanged)
          }
          if (next.rows.length === 1 && next.rows[0]?.name === keeperName) {
            const rows = [...previous.data.rows]
            rows[index] = preserveRowOwnership(rows[index], next.rows[0])
            // The named response describes one Keeper, never roster coverage.
            return ok({ ...previous.data, rows, readOrder: next.readOrder })
          }
        }
      }
    }
    // The complete endpoint owns membership, order and truncation. A
    // disappeared or previously unlisted name must reconcile there.
    const fresh = reason === 'sse' || reason === 'manual' ? true : undefined
    const readOrder = ++keeperReadOrder
    const rawFull = await readKeeperRosterPages(
      signal,
      (offset) => readRosterPage(
        {
          ...(fresh !== undefined ? { fresh } : {}),
          ...(offset !== undefined ? { offset } : {}),
        },
        readOrder,
      ),
      previous?.kind === 'value' ? previous.data : undefined,
    )
    const full = rawFull.ok && previous?.kind === 'value'
      ? (() => {
          const prevByName = new Map(previous.data.rows.map((row) => [row.name, row]))
          let changed = false
          const rows = rawFull.value.rows.map((row) => {
            const nextRow = preserveRowOwnership(prevByName.get(row.name), row)
            if (nextRow !== row) changed = true
            return nextRow
          })
          return changed ? ok({ ...rawFull.value, rows }) : rawFull
        })()
      : rawFull
    // Server capture order may differ from client launch order. An independent
    // full read can confirm the first listing's owner and retire the old turns.
    if (recovery && full.ok && full.value.observerInstance === recovery.previous) return full
    return withinKeeperInstance(full, recovery?.expected)
  }, { ttlMs: 10_000, topics: [key, 'keeper_row_changed'], reason, retainOnRetryableError: true })
}

async function settleKeeperRoster(epoch: number): Promise<KeeperRosterRead> {
  let recoveredThrough = 0
  while (isEpochCurrent(epoch)) {
    const displaced = displacedKeeperSource(resourceCache.peek(keeperRosterSources.listing),
      resourceCache.peek(keeperRosterSources.turns))
    if (!displaced || displaced.readOrder <= recoveredThrough) break
    recoveredThrough = displaced.readOrder
    resourceCache.clearKey(keeperRosterSources[displaced.source])
    const replacement = displaced.source === 'listing'
      ? await fetchKeeperListing('sse', null, displaced)
      : await loadKeeperTurns('sse', displaced.expected)
    // The full read can confirm its original owner, or a newer observation
    // can arrive while it runs. A failed read leaves the old answer retired.
    if (replacement.kind !== 'value') break
  }
  return recoveredThrough === 0 ? 'settled' : 'scope_changed'
}

export async function loadKeeperRosterSource(
  source: KeeperRosterSource, reason: FetchReason, keeperName: string | null = null,
): Promise<KeeperRosterRead> {
  const epoch = currentSessionEpoch()
  const key = keeperRosterSources.listing
  const previous = resourceCache.peek<KeeperListing>(key)
  const result = source === 'turns' ? await loadKeeperTurns(reason) : await fetchKeeperListing(reason, keeperName)
  if (!isEpochCurrent(epoch)) return 'settled'
  if (source === 'listing' && result.kind === 'failed' && result.error === listingScopeChanged) {
    // A view that joined the named read during a remount shares its refusal.
    if (resourceCache.peek(key) === result) resourceCache.clearKey(keeperRosterSources.turns)
    await Promise.all([loadKeeperRosterSource('listing', 'sse'), loadKeeperRosterSource('turns', 'sse')])
    return 'scope_changed'
  }

  const listing = resourceCache.peek<KeeperListing>(key)
  const turns = resourceCache.peek<KeeperTurns>(keeperRosterSources.turns)
  if (source === 'listing' && result === listing && previous?.kind === 'value' && listing?.kind === 'value'
    && !sameKeeperListingScope(previous.data, listing.data) && !displacedKeeperSource(listing, turns)
    && (turns?.kind !== 'value' || !listing.data.observerInstance
      || previous.data.hasCandleProjection !== listing.data.hasCandleProjection
      || turns.data.observerInstance !== listing.data.observerInstance)) {
    resourceCache.clearKey(keeperRosterSources.turns)
    await loadKeeperTurns('sse', listing.data.observerInstance ?? undefined)
    await settleKeeperRoster(epoch)
    return 'scope_changed'
  }
  return settleKeeperRoster(epoch)
}

export async function loadKeeperRoster(reason: FetchReason = 'mount'): Promise<void> {
  if (reason === 'sse') {
    resourceCache.invalidateKey(keeperRosterSources.listing)
    resourceCache.invalidateKey(keeperRosterSources.turns)
  }
  await Promise.all([loadKeeperRosterSource('listing', reason), loadKeeperRosterSource('turns', reason)])
}

export interface KeeperChatControl {
  readonly controlToken: string | null
  /** Set only while the Keeper runs an autonomous turn, as read just now. */
  readonly autonomousTurnToken: string | null
}

/** Why the turn row did not confirm the Steer control:
 * - `workspace_unconfirmed`: the workspace moved, or this Keeper is not in it.
 * - `turns_unread`: the turn read failed or is stale, or the server could not
 *   read this Keeper's row. The workspace has not been shown to change. */
export type KeeperChatControlError = 'workspace_unconfirmed' | 'turns_unread'

export async function fetchKeeperChatControl(keeperName: string): Promise<Result<KeeperChatControl, KeeperChatControlError>> {
  const epoch = currentSessionEpoch()
  const expected = listingInstance.peek()
  const outcome = await loadKeeperRosterSource('turns', 'manual')
  if (outcome === 'scope_changed' || !isEpochCurrent(epoch) || listingInstance.peek() !== expected) {
    return err('workspace_unconfirmed')
  }
  const turns = resourceCache.peek<KeeperTurns>(keeperRosterSources.turns)
  if (turns?.kind !== 'value' || turns.stale) return err('turns_unread')
  // A scoped token belongs to the listing the operator acted on. Older
  // servers can supply an unscoped token before the first listing is read.
  if (turns.data.observerInstance !== (expected ?? null)) return err('workspace_unconfirmed')
  const row = turns.data.rows.get(keeperName)
  if (turns.data.observerInstance !== null && row === undefined) return err('workspace_unconfirmed')
  if (turns.data.observerInstance !== null && row?.status !== 'ok') return err('turns_unread')
  return ok({
    controlToken: row?.chat_control_token ?? null,
    autonomousTurnToken: row?.autonomous_interrupt_token ?? null,
  })
}

const keepersApiToolApprovalModesQuery = graphql`
  query KeepersApiToolApprovalModesQuery {
    keeperToolApprovalModes {
      defaultMode
      overrides {
        keeper
        mode
      }
      restoreError
    }
  }
`

function relayDecodeFailed(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
  }
}

type RelayToolApprovalMode = KeepersApiToolApprovalModesQuery$data['keeperToolApprovalModes']['defaultMode']

function mapToolApprovalMode(mode: RelayToolApprovalMode): 'auto' | 'yolo' | null {
  switch (mode) {
    case 'AUTO':
      return 'auto'
    case 'YOLO':
      return 'yolo'
    default: {
      const _: '%future added value' = mode
      void _
      return null
    }
  }
}

export function decodeToolApprovalModes(
  raw: KeepersApiToolApprovalModesQuery$data['keeperToolApprovalModes'],
): Result<KeeperToolApprovalModesData, string> {
  if (raw == null || typeof raw !== 'object' || !Array.isArray(raw.overrides)) {
    return err('도구 승인 모드 응답에 overrides 목록이 없습니다.')
  }
  const defaultMode = mapToolApprovalMode(raw.defaultMode)
  if (defaultMode === null) {
    return err(`알 수 없는 기본 도구 승인 모드입니다: ${String(raw.defaultMode)}`)
  }
  const overrides: Record<string, string> = {}
  for (const row of raw.overrides) {
    if (row == null || typeof row !== 'object') return err('도구 승인 모드 override 항목이 객체가 아닙니다.')
    const k = asStr(row.keeper)
    const m = mapToolApprovalMode(row.mode)
    if (!k || m === null) {
      return err(`유효하지 않은 도구 승인 모드 override 항목입니다: ${String(row.keeper)}`)
    }
    overrides[k] = m
  }
  return ok({
    defaultMode,
    overrides,
    restoreError: asStr(raw.restoreError),
  })
}

export async function loadKeeperToolApprovalModes(
  reason: FetchReason = 'mount',
): Promise<Observed<KeeperToolApprovalModesData>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return observedAbsent('signed_out')
  }
  return resourceCache.fetch<KeeperToolApprovalModesData>(
    'keepers:tool-approval-modes',
    async (signal) => {
      const res = await fetchRelayQuery<KeepersApiToolApprovalModesQuery>(
        keepersApiToolApprovalModesQuery,
        {},
        { signal },
      )
      if (!res.ok) return res
      const decoded = decodeToolApprovalModes(res.value.keeperToolApprovalModes)
      return decoded.ok ? decoded : err(relayDecodeFailed(decoded.error))
    },
    {
      ttlMs: 15_000,
      topics: ['keeper_tool_approval_mode_changed', 'keeper_tool_approval_waits_changed', 'tool_approval'],
      reason,
    },
  )
}

// ── Lifecycle Mutations ──────────────────────────────────────────────────

export function bootKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/boot`, {})
}

export function shutdownKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/shutdown`, {})
}

export function pauseKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/directive`, {
    action: 'pause',
  })
}

export function resumeKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/directive`, {
    action: 'resume',
    operator_operation_id: `dashboard-resume-${randomUuid()}`,
  })
}

export async function updateKeeperActivationModeAction(
  name: string,
  activationMode: KeeperActivationMode,
) {
  const configPath = `/api/v1/keepers/${encodeURIComponent(name)}/config`
  const config = await apiGet<Record<string, unknown>>(configPath)
  if (!config.ok) return config
  const expectedRevision = config.value['config_revision']
  if (expectedRevision === undefined) {
    return err({
      kind: 'decode',
      status: null,
      code: null,
      message: 'Keeper 설정 개정 정보를 읽지 못했습니다.',
      retryable: false,
    })
  }
  return apiMutate<Record<string, unknown>>('POST', configPath, {
    activation_mode: activationMode,
    expected_config_revision: expectedRevision,
  })
}

export function interruptKeeperTurnAction(name: string, operationId?: string) {
  return apiMutate<Record<string, unknown>>('POST', '/api/v1/keepers/turn/interrupt', {
    name,
    ...(operationId ? { request_id: operationId } : {}),
  })
}

export function deleteKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', '/api/v1/dashboard/agents/purge', {
    agent_name: name,
  })
}

export function clearKeeperHistoryAction(name: string, reason: string, preserveSystemPrompt = true) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/clear`, {
    reason,
    preserve_system_prompt: preserveSystemPrompt,
  })
}

export function resetKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/reset`, {})
}

// ── Chat History, Queued Ops, Cut-Reply Journal & Origin_bare AG-UI SSE ──

function stringifyPayloadField(val: unknown): string | undefined {
  if (val === undefined || val === null) return undefined
  if (typeof val === 'string') return val
  return JSON.stringify(val, null, 2)
}

function mapTraceToolStatus(raw: string | null): string | undefined {
  if (!raw) return undefined
  if (raw === 'ok') return 'completed'
  if (raw === 'err') return 'error'
  if (raw === 'pending') return 'running'
  return raw
}

function decodeAttachmentArray(raw: unknown): readonly AttachmentRef[] {
  if (!Array.isArray(raw)) return []
  const out: AttachmentRef[] = []
  for (const item of raw) {
    const decoded = decodeAttachmentRef(item)
    if (decoded) out.push(decoded)
  }
  return out
}

function decodeHistoryBlocks(rawBlocks: unknown): {
  readonly thinking: readonly string[]
  readonly redactedThinking: boolean
  readonly toolCalls: readonly ChatToolBlock[]
  readonly attachments: readonly AttachmentRef[]
} {
  if (!Array.isArray(rawBlocks)) {
    return { thinking: [], redactedThinking: false, toolCalls: [], attachments: [] }
  }
  const thinking: string[] = []
  let redactedThinking = false
  const toolCalls: ChatToolBlock[] = []
  const attachments: AttachmentRef[] = []

  for (const block of rawBlocks) {
    if (!isRecord(block)) continue
    const t = asStr(block.t)
    if (t === 'thinking') {
      if (block.redacted === true) {
        redactedThinking = true
      } else if (typeof block.content === 'string' && block.content.trim()) {
        thinking.push(block.content.trim())
      }
    } else if (t === 'attachment' || t === 'image') {
      const att = decodeAttachmentRef(block)
      if (att) attachments.push(att)
    } else if (t === 'trace' && Array.isArray(block.trace)) {
      for (const step of block.trace) {
        if (!isRecord(step)) continue
        const kind = asStr(step.kind)
        if (kind === 'think') {
          if (step.content_withheld === true) {
            redactedThinking = true
          } else if (typeof step.text === 'string' && step.text.trim()) {
            thinking.push(step.text.trim())
          }
        } else if (kind === 'reason') {
          const text = typeof step.text === 'string' ? step.text.trim() : ''
          const detail = typeof step.detail === 'string' ? step.detail.trim() : ''
          const combined = [text, detail].filter(Boolean).join('\n')
          if (combined) thinking.push(combined)
        } else if (kind === 'tool') {
          const name = asStr(step.name) ?? 'tool'
          const stepAtts = decodeAttachmentArray(step.attachments)
          if (stepAtts.length > 0) attachments.push(...stepAtts)
          toolCalls.push({
            id: asStr(step.tool_call_id) ?? undefined,
            executionId: asStr(step.execution_id) ?? undefined,
            name,
            args: stringifyPayloadField(step.args),
            result: stringifyPayloadField(step.result),
            ...(asStr(step.execution_id) && step.result != null ? { tracePreview: true as const } : {}),
            status: mapTraceToolStatus(asStr(step.status)),
            duration: asStr(step.dur) ?? undefined,
            ...(stepAtts.length > 0 ? { attachments: stepAtts } : {}),
          })
        }
      }
    }
  }
  return { thinking, redactedThinking, toolCalls, attachments }
}

function decodeToolBlocks(raw: Record<string, unknown>): readonly ChatToolBlock[] | undefined {
  const out: ChatToolBlock[] = []
  if (Array.isArray(raw.tool_calls)) {
    for (const tc of raw.tool_calls) {
      if (!isRecord(tc)) continue
      const name = asStr(tc.name) ?? asStr(tc.tool_name) ?? asStr(tc.tool) ?? 'tool'
      const argsVal = tc.args ?? tc.input ?? tc.arguments
      const resVal = tc.result ?? tc.output
      out.push({
        id: asStr(tc.id) ?? asStr(tc.tool_call_id) ?? undefined,
        executionId: asStr(tc.execution_id) ?? undefined,
        name,
        args: stringifyPayloadField(argsVal),
        result: stringifyPayloadField(resVal),
        status: mapTraceToolStatus(asStr(tc.status) ?? asStr(tc.outcome)),
        duration: asStr(tc.dur) ?? undefined,
      })
    }
  } else {
    const toolName = asStr(raw.tool_call_name) ?? asStr(raw.tool_name)
    if (toolName && (raw.tool_input !== undefined || raw.tool_output !== undefined || raw.tool_result !== undefined)) {
      const argsVal = raw.tool_input ?? raw.args
      const resVal = raw.tool_output ?? raw.tool_result ?? raw.output
      out.push({
        id: asStr(raw.tool_call_id) ?? undefined,
        executionId: asStr(raw.execution_id) ?? undefined,
        name: toolName,
        args: stringifyPayloadField(argsVal),
        result: stringifyPayloadField(resVal),
        status: mapTraceToolStatus(asStr(raw.status)),
      })
    }
  }
  return out.length > 0 ? out : undefined
}

function skipAnsiEscape(raw: string, offset: number): number {
  const len = raw.length
  if (offset + 1 >= len || raw.charCodeAt(offset) !== 0x1b) return offset + 1
  const next = raw.charCodeAt(offset + 1)
  if (next === 0x5b /* '[' */) {
    let i = offset + 2
    while (i < len) {
      const b = raw.charCodeAt(i)
      if (b >= 0x40 && b <= 0x7e) return i + 1
      if (b >= 0x20 && b <= 0x3f) {
        i++
      } else {
        return i
      }
    }
    return len
  }
  if (next === 0x5d /* ']' */ || next === 0x5f /* '_' */) {
    let i = offset + 2
    while (i < len) {
      const b = raw.charCodeAt(i)
      if (b === 0x07) return i + 1
      if (b === 0x1b && i + 1 < len && raw.charCodeAt(i + 1) === 0x5c /* '\\' */) return i + 2
      i++
    }
    return len
  }
  return offset + 1
}

function isDisallowedControlCodePoint(cp: number): boolean {
  return (
    cp < 0x20
    || cp === 0x7f
    || (cp >= 0x80 && cp <= 0x9f)
    || cp === 0x061c
    || cp === 0x200e
    || cp === 0x200f
    || cp === 0x2028
    || cp === 0x2029
    || (cp >= 0x202a && cp <= 0x202e)
    || (cp >= 0x2066 && cp <= 0x2069)
    || (cp >= 0xe0000 && cp <= 0xe007f)
  )
}

/** Strip ANSI escape sequences, C0/DEL/C1 controls, line separators, and bidi/tag
 *  spoofing invisibles, then trim. Returns null when nothing displayable remains. */
export function sanitizeConnectorLabel(raw: string): string | null {
  let out = ''
  let i = 0
  while (i < raw.length) {
    const unit = raw.charCodeAt(i)
    if (unit === 0x1b) {
      i = skipAnsiEscape(raw, i)
      continue
    }
    const cp = raw.codePointAt(i)
    if (cp === undefined) break
    const step = cp > 0xffff ? 2 : 1
    if (!isDisallowedControlCodePoint(cp)) {
      out += raw.slice(i, i + step)
    }
    i += step
  }
  const trimmed = out.trim()
  return trimmed.length > 0 ? trimmed : null
}

type OptionalLocationField =
  | { readonly ok: true; readonly value: string | null }
  | { readonly ok: false }

function decodeOptionalLocationName(raw: unknown): OptionalLocationField {
  if (raw === undefined || raw === null) return { ok: true, value: null }
  if (typeof raw !== 'string') return { ok: false }
  return { ok: true, value: sanitizeConnectorLabel(raw) }
}

function decodeConnectorLocationFields(raw: Record<string, unknown>): ConnectorLocation | null {
  const server = decodeOptionalLocationName(raw.server_name)
  if (!server.ok) return null
  const channel = decodeOptionalLocationName(raw.channel_name)
  if (!channel.ok) return null
  return { serverName: server.value, channelName: channel.value }
}

export function decodeChatSurface(raw: unknown): ChatSurface | null {
  if (raw === undefined || raw === null) return null
  if (typeof raw === 'string') {
    const label = sanitizeConnectorLabel(raw)
    switch (label) {
      case 'dashboard': return { kind: 'dashboard' }
      case 'agent': return { kind: 'agent' }
      case 'broadcast': return { kind: 'broadcast' }
      case 'discord': return { kind: 'discord', location: { serverName: null, channelName: null } }
      case 'slack': return { kind: 'slack', location: { serverName: null, channelName: null } }
      case 'telegram': return { kind: 'telegram', location: { serverName: null, channelName: null } }
      case 'webhook': return { kind: 'webhook', source: null }
      default: return null
    }
  }
  if (!isRecord(raw) || typeof raw.kind !== 'string') return null
  switch (raw.kind) {
    case 'dashboard': return { kind: 'dashboard' }
    case 'agent': return { kind: 'agent' }
    case 'broadcast': return { kind: 'broadcast' }
    case 'discord': {
      const location = decodeConnectorLocationFields(raw)
      return location ? { kind: 'discord', location } : null
    }
    case 'slack': {
      const location = decodeConnectorLocationFields(raw)
      return location ? { kind: 'slack', location } : null
    }
    case 'webhook': {
      const source = decodeOptionalLocationName(raw.source)
      return source.ok ? { kind: 'webhook', source: source.value } : null
    }
    case 'gate': {
      if (typeof raw.label !== 'string') return null
      const label = sanitizeConnectorLabel(raw.label)
      if (!label) return null
      const location = decodeConnectorLocationFields(raw)
      if (!location) return null
      if (label === 'telegram') return { kind: 'telegram', location }
      return { kind: 'gate', label, location }
    }
    default:
      return null
  }
}

function formatConnectorParts(
  name: string,
  location: ConnectorLocation,
  hashChannel: boolean,
): string {
  const parts: string[] = [name]
  const server = location.serverName ? sanitizeConnectorLabel(location.serverName) : null
  const channel = location.channelName ? sanitizeConnectorLabel(location.channelName) : null
  if (server) parts.push(server)
  if (channel) parts.push(hashChannel ? `#${channel}` : channel)
  return parts.join(' · ')
}

export function formatChatSurfaceLabel(surface: ChatSurface): string | null {
  switch (surface.kind) {
    case 'dashboard':
      return null
    case 'agent':
      return 'agent'
    case 'broadcast':
      return 'broadcast'
    case 'discord':
      return formatConnectorParts('Discord', surface.location, true)
    case 'slack':
      return formatConnectorParts('Slack', surface.location, true)
    case 'telegram':
      return formatConnectorParts('Telegram', surface.location, false)
    case 'webhook': {
      const source = surface.source ? sanitizeConnectorLabel(surface.source) : null
      return source ? `webhook:${source}` : 'webhook'
    }
    case 'gate': {
      const label = sanitizeConnectorLabel(surface.label)
      if (!label) return null
      return formatConnectorParts(label, surface.location, true)
    }
  }
}

export function decodeHistoryRow(raw: unknown): ChatTranscriptEntry | null {
  if (!isRecord(raw)) return null
  const id = asStr(raw.id)
  if (!id) return null
  const roleRaw = asStr(raw.role)
  const role: ChatTranscriptEntry['role'] =
    roleRaw === 'user' || roleRaw === 'assistant' || roleRaw === 'system' || roleRaw === 'tool' || roleRaw === 'request_failure'
      ? roleRaw
      : 'assistant'
  const content = typeof raw.content === 'string' ? raw.content : ''
  const retainedImages = Array.isArray(raw.blocks) ? raw.blocks.flatMap((block) =>
    isRecord(block) && block.t === 'image' && isWorkspaceMediaPath(block.src)
      ? [{ path: block.src, caption: asStr(block.cap) ?? undefined, workspaceEpoch: currentSessionEpoch() }] : [],
  ) : []
  const ts = asNum(raw.ts) ?? Date.now() / 1000
  const decodedBlocks = decodeHistoryBlocks(raw.blocks)
  const directAttachments = decodeAttachmentArray(raw.attachments)
  const mergedAttachments = dedupeAttachments([...directAttachments, ...decodedBlocks.attachments])
  const rawThinking = asStr(raw.thinking) ?? asStr(raw.reasoning) ?? asStr(raw.reasoning_content) ?? undefined
  const thinkingParts: string[] = []
  if (rawThinking) thinkingParts.push(rawThinking)
  for (const part of decodedBlocks.thinking) {
    if (!thinkingParts.includes(part)) thinkingParts.push(part)
  }
  const thinking = thinkingParts.length > 0
    ? thinkingParts.join('\n\n')
    : decodedBlocks.redactedThinking
      ? '[추론 내용 비공개 (redacted)]'
      : undefined
  const directToolCalls = decodeToolBlocks(raw) ?? []
  const mergedToolCalls: ChatToolBlock[] = [...directToolCalls]
  if (decodedBlocks.toolCalls.length > 0) {
    const seenExecIds = new Set<string>()
    const seenIdNames = new Set<string>()
    for (let i = 0; i < mergedToolCalls.length; i++) {
      const existing = mergedToolCalls[i]!
      if (existing.executionId) seenExecIds.add(existing.executionId)
      if (existing.id) seenIdNames.add(`${existing.id}\0${existing.name}`)
    }
    for (let i = 0; i < decodedBlocks.toolCalls.length; i++) {
      const bt = decodedBlocks.toolCalls[i]!
      const idNameKey = bt.id ? `${bt.id}\0${bt.name}` : null
      if ((bt.executionId && seenExecIds.has(bt.executionId)) || (idNameKey !== null && seenIdNames.has(idNameKey))) {
        continue
      }
      mergedToolCalls.push(bt)
      if (bt.executionId) seenExecIds.add(bt.executionId)
      if (idNameKey !== null) seenIdNames.add(idNameKey)
    }
  }
  const toolCalls = mergedToolCalls.length > 0 ? mergedToolCalls : undefined
  const autonomousTurn =
    raw.autonomous === true
    || isRecord(raw.autonomous_turn)
    || asStr(raw.source) === 'autonomous'
    || asStr(raw.turn_kind) === 'autonomous'
    || (isRecord(raw.metadata) && (raw.metadata.autonomous === true || asStr(raw.metadata.turn_kind) === 'autonomous'))
  const rawMemory = Array.isArray(raw.memory_recall)
    ? raw.memory_recall
    : Array.isArray(raw.recalled_facts)
      ? raw.recalled_facts
      : null
  const memoryItems = rawMemory
    ? rawMemory
        .map((item) => {
          if (typeof item === 'string') return item.trim()
          if (isRecord(item) && typeof item.claim === 'string') return item.claim.trim()
          return JSON.stringify(item)
        })
        .filter(Boolean)
    : undefined
  const kindRaw = asStr(raw.kind)
  const kind: ChatEntryKind | undefined =
    kindRaw === 'tool_call' || kindRaw === 'tool_result' || kindRaw === 'memory_recall' || kindRaw === 'autonomous' || kindRaw === 'system_internal' || kindRaw === 'chat'
      ? kindRaw
      : autonomousTurn
        ? 'autonomous'
        : memoryItems && memoryItems.length > 0 && !content.trim()
          ? 'memory_recall'
          : role === 'tool'
            ? 'tool_result'
            : undefined
  const speakerAuthorityRaw = asStr(raw.speaker_authority)?.toLowerCase()
  const speakerAuthority: ChatSpeakerAuthority | null =
    speakerAuthorityRaw === 'owner'
      || speakerAuthorityRaw === 'keeper'
      || speakerAuthorityRaw === 'external'
      || speakerAuthorityRaw === 'agent_session'
      ? speakerAuthorityRaw
      : null
  const speakerName = asStr(raw.speaker_name)
  const speakerId = asStr(raw.speaker_id)
  const speakerLabel = role === 'user'
    ? speakerName ?? speakerId ?? (speakerAuthority === 'owner' ? 'Operator' : undefined)
    : undefined
  const surface = decodeChatSurface(raw.surface)
  return {
    id,
    role,
    speakerLabel,
    content,
    attachments: mergedAttachments.length > 0 ? mergedAttachments : undefined,
    retainedImages: retainedImages.length > 0 ? retainedImages : undefined,
    thinking,
    ts,
    deliveryProvenance: decodeKeeperChatDeliveryProvenance(raw.delivery_key, raw.transcript_slot).value ?? undefined,
    turnRef: asStr(raw.turn_ref) ?? undefined,
    executionId: asStr(raw.execution_id) ?? undefined,
    toolName: asStr(raw.tool_call_name) ?? asStr(raw.tool_name) ?? undefined,
    kind,
    toolCalls,
    memoryItems: memoryItems && memoryItems.length > 0 ? memoryItems : undefined,
    autonomousTurn: autonomousTurn || undefined,
    deliveryState: 'Delivered',
    speakerAuthority,
    speakerName,
    speakerId,
    surface,
    discordReplyOrigin: role === 'user' && speakerAuthority === 'external' && surface?.kind === 'discord'
      ? decodeDiscordReplyOrigin(raw.surface, raw.external_message_id)
      : null,
  }
}

export function fetchKeeperWaitingInventoryApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperWaitingInventoryData | null, ApiError>> {
  return apiGet<KeeperWaitingInventoryData | null>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/waiting-inventory`,
    {
      signal,
      decode: (raw) => {
        const body = isRecord(raw) && isRecord(raw.data) ? raw.data : raw
        if (!isRecord(body)) return null
        const rowsRaw = Array.isArray(body.rows) ? body.rows : []
        const rows: KeeperWaitingRow[] = []
        for (const item of rowsRaw) {
          if (!isRecord(item)) continue
          const source = asStr(item.source)
          const waitingOn = asStr(item.waiting_on)
          if (!source || !waitingOn) continue
          rows.push({
            keeper_name: asStr(item.keeper_name),
            source,
            waiting_on: waitingOn,
            what: typeof item.what === 'string' ? item.what : '',
            wake_producer: asStr(item.wake_producer) ?? '',
            since: asNum(item.since),
            due_at: asNum(item.due_at),
            next_action: typeof item.next_action === 'string' ? item.next_action : '',
            detail_lines: waitingRowDetailLines(item.detail),
          })
        }
        return {
          schema: asStr(body.schema) ?? 'masc.keeper_waiting_inventory',
          keeper_count: asNum(body.keeper_count) ?? 0,
          waiting_keeper_count: asNum(body.waiting_keeper_count) ?? 0,
          row_count: asNum(body.row_count) ?? rows.length,
          total_row_count: asNum(body.total_row_count) ?? rows.length,
          oldest_age_seconds: asNum(body.oldest_age_seconds),
          rows,
        }
      },
    },
  )
}

export type KeeperObserverChatSignal =
  | {
      readonly kind: 'turn_preview'
      readonly ownerKey: string | null
      readonly preview: KeeperActiveTurnPreview
    }
  | { readonly kind: 'turn_changed' }
  | { readonly kind: 'turn_succeeded'; readonly elapsedMs: number; readonly atUnix: number }
  | { readonly kind: 'chat_appended' }
  | { readonly kind: 'waiting_changed'; readonly queueChanged: boolean }
  | {
      readonly kind: 'chat_operation_event'
      readonly operationId: string
      readonly position: ChatFramePosition | null
      readonly agUiEvent: Record<string, unknown>
    }

/**
 * Pure extractor for shared Observer SSE frames scoped to a single Keeper's
 * Chat view. Handles both flat event records and JSON-RPC `params` envelopes,
 * matching the live OCaml broadcast shapes (`server_turn_preview_broadcast.ml`).
 */
// A shared Observer frame carries its event flat or in a JSON-RPC `params` envelope.
function observerEventPayload(data: unknown): Record<string, unknown> | null {
  return isRecord(data) ? (isRecord(data.params) ? data.params : data) : null
}

function observerEventKeeper(payload: Record<string, unknown>): string | null {
  return asStr(payload.keeper_name) ?? asStr(payload.keeper) ?? asStr(payload.name) ?? asStr(payload.agent_name)
}

export interface KeeperTurnPreviewEvent {
  readonly keeperName: string
  readonly ownerKey: string
  readonly preview: KeeperActiveTurnPreview
}

/**
 * A turn preview from a shared Observer frame, with the Keeper and the turn
 * it belongs to. For a caller that follows every Keeper;
 * `parseKeeperLiveObserverEvent` is the one for a single Keeper's Chat view.
 */
export function parseKeeperTurnPreviewEvent(eventName: string, data: unknown): KeeperTurnPreviewEvent | null {
  const payload = observerEventPayload(data)
  const keeperName = payload ? observerEventKeeper(payload) : null
  if (keeperName === null) return null
  const signal = parseKeeperLiveObserverEvent(eventName, data, keeperName)
  // A preview that names no turn cannot be laid over one.
  return signal?.kind === 'turn_preview' && signal.ownerKey !== null
    ? { keeperName, ownerKey: signal.ownerKey, preview: signal.preview }
    : null
}

export function parseKeeperLiveObserverEvent(
  eventName: string,
  data: unknown,
  keeperName: string,
): KeeperObserverChatSignal | null {
  const payload = observerEventPayload(data)
  const eventType =
    (payload ? (asStr(payload.type) ?? asStr(payload.event_type) ?? asStr(payload.event)) : null)
    ?? (eventName !== 'message' ? eventName : null)
  if (!eventType) return null

  const rowKeeper = payload ? observerEventKeeper(payload) : null

  // A refresh can only be caused by an event addressed to this Keeper.
  if (rowKeeper !== keeperName) return null

  if (eventType === 'keeper_waiting_inventory_changed') {
    return { kind: 'waiting_changed', queueChanged: payload?.queue_kind === 'chat_operation' }
  }
  if (eventType === 'keeper_chat_appended') {
    if (payload) {
      if (!decodeOptionalLocationName(payload.server_name).ok) return null
      if (!decodeOptionalLocationName(payload.channel_name).ok) return null
    }
    return { kind: 'chat_appended' }
  }
  if (eventType === 'keeper_chat_operation_event' && payload) {
    const operationId = asStr(payload.operation_id)
    const agUiEvent = isRecord(payload.ag_ui_event) ? payload.ag_ui_event : null
    if (!operationId || !agUiEvent || !asStr(agUiEvent.type)) return null
    const position = observerFramePosition(payload.seq, payload.frame_index)
    if (!position.ok) return null
    return { kind: 'chat_operation_event', operationId, position: position.position, agUiEvent }
  }
  if (eventType === 'keeper_turn_succeeded' && payload) {
    const elapsedMs = asNum(payload.elapsed_ms)
    const atUnix = asNum(payload.ts_unix)
    if (elapsedMs === null || !Number.isInteger(elapsedMs) || elapsedMs < 0
      || atUnix === null || atUnix <= 0 || !Number.isFinite(new Date(atUnix * 1000).getTime())) return null
    return { kind: 'turn_succeeded', elapsedMs, atUnix }
  }
  if (eventType === 'keeper_turn_changed') return { kind: 'turn_changed' }
  if (eventType === 'keeper_turn_preview_changed' && payload) {
    const obs = isRecord(payload.observation) ? payload.observation : null
    const previewRaw =
      (obs && isRecord(obs.preview) ? obs.preview : null)
      ?? (isRecord(payload.preview) ? payload.preview : null)
    const preview = decodeTurnPreview(previewRaw)
    if (preview) {
      const ownerKey = (obs ? asStr(obs.owner_key) : null) ?? asStr(payload.owner_key)
      return { kind: 'turn_preview', ownerKey, preview }
    }
    return null
  }
  return null
}

export interface FetchKeeperToolResultOptions {
  readonly offset?: number
  readonly sourceId?: string
}

export function fetchKeeperToolResultApi(
  keeper: string,
  executionId: string,
  maxBytes = 16_384,
  signal?: AbortSignal,
  opts?: FetchKeeperToolResultOptions,
): Promise<Result<KeeperToolResultResponse, ApiError>> {
  const epoch = currentSessionEpoch()
  const params = new URLSearchParams({
    execution_id: executionId,
    max_bytes: String(maxBytes),
  })
  const requestedOffset = opts?.offset !== undefined && Number.isFinite(opts.offset) && opts.offset >= 0
    ? Math.trunc(opts.offset) : undefined
  if (requestedOffset !== undefined) params.set('offset', String(requestedOffset))
  if (opts?.sourceId && opts.sourceId.trim().length > 0) {
    params.set('source_id', opts.sourceId.trim())
  }
  return apiGet<KeeperToolResultResponse>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/tool-result?${params.toString()}`,
    {
      signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        const body = isRecord(raw) && isRecord(raw.data) ? raw.data : raw
        if (!isRecord(body)) throw new Error('Invalid tool-result payload')
        const state = asStr(body.state)
        if (body.keeper !== keeper || body.execution_id !== executionId) {
          throw new Error('다른 Keeper 또는 실행의 결과가 반환되었습니다.')
        }
        if (state === 'pending') {
          return { state: 'pending', executionId }
        }
        if (state === 'unavailable') {
          return {
            state: 'unavailable',
            executionId,
            reason: asStr(body.reason) ?? 'unavailable',
          }
        }
        if (state === 'page' && isRecord(body.page)) {
          if (body.page.ok === false) {
            return {
              state: 'unavailable',
              executionId,
              reason: asStr(body.page.error) ?? 'page_read_failed',
            }
          }
          const rawContent = typeof body.page.content === 'string' ? body.page.content : ''
          const encoding = asStr(body.page.encoding) ?? 'utf-8'
          const recordedBytes = asNum(body.recorded_bytes) ?? rawContent.length
          const offset = body.page.offset
          if (offset !== (requestedOffset ?? 0)) throw new Error('요청한 결과 페이지의 위치가 다릅니다.')
          if (params.has('source_id') && body.source_id !== opts?.sourceId) {
            throw new Error('요청한 원본 결과가 변경되었습니다.')
          }
          const totalBytes = asNum(body.page.total_bytes) ?? recordedBytes
          const nextOffset = asNum(body.page.next_offset) ?? (offset + rawContent.length)
          const sourceId = asStr(body.source_id) ?? undefined
          const bodySha256 = asStr(body.body_sha256) ?? asStr(body.page.sha256) ?? undefined
          const content =
            encoding === 'base64'
              ? `[binary/base64 · ${recordedBytes.toLocaleString('en-US')}B]`
              : rawContent
          return {
            state: 'page',
            executionId,
            sourceId,
            bodySha256,
            presentationPage: decodeToolPresentation(body, keeper, executionId, epoch, opts?.offset ?? 0),
            offset,
            nextOffset,
            encoding,
            content,
            isError: body.is_error === true,
            recordedBytes,
            totalBytes,
            eof: body.page.eof !== false,
          }
        }
        throw new Error(`Unknown tool-result state: ${String(state)}`)
      },
    },
  )
}

export function fetchKeeperChatHistoryPageApi(
  keeper: string,
  cursor?: string,
  limit = 40,
  signal?: AbortSignal,
): Promise<Result<ChatHistoryPage, ApiError>> {
  const params = new URLSearchParams({ limit: String(limit) })
  if (cursor) params.set('cursor', cursor)
  return apiGet<ChatHistoryPage>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/history/page?${params.toString()}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.messages)) {
          throw new Error('Invalid chat history page')
        }
        const decoded = raw.messages
          .map(decodeHistoryRow)
          .filter((m): m is ChatTranscriptEntry => m !== null)
        const messages = dedupeHistoryToolRows(decoded)
        return {
          messages,
          hasMore: raw.has_more === true,
          nextCursor: typeof raw.next_cursor === 'string' && raw.next_cursor.trim() ? raw.next_cursor : null,
        }
      },
    },
  )
}

function decodeQueuedChatOperation(raw: unknown): QueuedChatOperation {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_chat_operation.v1' || raw.state !== 'Queued') {
    throw new Error('Expected a queued Keeper chat operation')
  }
  const operationId = asStr(raw.operation_id)
  const sequence = asStr(raw.sequence)
  const createdAt = asNum(raw.created_at)
  const input = raw.input
  if (
    !operationId || sequence === null || !/^\d+$/.test(sequence)
    || createdAt === null || createdAt < 0
    || !isRecord(input) || typeof input.message !== 'string'
  ) {
    throw new Error('Queued Keeper chat operation has an invalid contract')
  }
  return { operationId, sequence, createdAt, message: input.message, state: raw.state }
}

export function fetchQueuedChatOperations(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<readonly QueuedChatOperation[], ApiError>> {
  const startEpoch = currentSessionEpoch()
  return readQueuedChatOperations<QueuedChatOperation, ApiError>((cursor) => {
    if (!isEpochCurrent(startEpoch)) {
      return Promise.resolve(err({
        kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false,
      }))
    }
    return apiGet(queuedChatOperationsPath(keeper, cursor), {
      signal,
      decode: (raw) => decodeQueuedChatOperationPage(raw, cursor, decodeQueuedChatOperation),
    })
  })
}

export function cancelQueuedChatOperation(keeper: string, operationId: string) {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}/cancel`,
    {},
  )
}

export function moveQueuedChatOperationToEndApi(keeper: string, operationId: string) {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}/move-to-end`,
    {},
  )
}

export function runQueuedChatOperationNext(
  keeper: string,
  operationId: string,
  interruptToken?: string | null,
): Promise<Result<unknown, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessAdmin(curSession)) {
    return Promise.resolve(err({
      kind: 'forbidden',
      status: null,
      code: 'admin_only',
      message: '지금 실행(/api/v1/keepers/turn/run-next)은 관리자 전용입니다.',
      retryable: false,
    }))
  }
  const payload: Record<string, unknown> = {
    name: keeper,
    request_id: operationId,
  }
  if (interruptToken) {
    payload.interrupt_token = interruptToken
  }
  return apiMutate<unknown>('POST', '/api/v1/keepers/turn/run-next', payload)
}

function decodeResponseOwner(raw: unknown): ResponseOwner | null {
  if (!isRecord(raw)) return null
  const contentGeneration = asNum(raw.content_generation)
  const streamScope = asNum(raw.stream_scope)
  return contentGeneration !== null && Number.isSafeInteger(contentGeneration) && contentGeneration >= 0
    && streamScope !== null && Number.isSafeInteger(streamScope) && streamScope >= 0
    ? { contentGeneration, streamScope }
    : null
}

// lib/masc_tui/protocol/wire_chat_journal.ml [decode_journal_text_owner]: the
// row's response, or server text without one. A bare stream_scope is the
// older journal format and an unreadable response is no owner: both refuse
// the page rather than read model text as server text.
function decodeJournalTextOwner(raw: Record<string, unknown>): ChatJournalTextOwner {
  if ('stream_scope' in raw) {
    throw new Error('Keeper chat journal text names a bare stream_scope, an older format')
  }
  const field = 'response' in raw ? raw.response : 'textResponse' in raw ? raw.textResponse : undefined
  if (field === undefined) return { kind: 'server_text' }
  const owner = decodeResponseOwner(field)
  if (owner === null) throw new Error('Keeper chat journal text has an unreadable response')
  return { kind: 'observed_response', ...owner }
}

export function decodeChatJournalPage(raw: unknown, operationId: string): ChatJournalPage {
  if (!isRecord(raw) || !Array.isArray(raw.events)) {
    throw new Error('Invalid chat journal page')
  }
  const events: ChatJournalEvent[] = []
  for (const item of raw.events) {
    if (!isRecord(item)) continue
    const ev = isRecord(item.event) ? item.event : item
    const type = asStr(ev.type) ?? asStr(item.kind) ?? ''
    if (type === 'RUN_STARTED' || type === 'run_started') {
      events.push({ kind: 'run_started' })
    } else if (type === 'batch_bound') {
      const executionId = asStr(ev.execution_id)
      if (executionId && asStr(ev.operation_id) === operationId) {
        events.push({ kind: 'batch_bound', executionId })
      }
    } else if (
      type === 'agent_core_runtime_attempt_started'
      || (type === 'CUSTOM' && asStr(ev.name) === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED')
    ) {
      events.push({ kind: 'runtime_attempt_started' })
    } else if (type === 'TEXT_MESSAGE_CONTENT' || type === 'text_delta') {
      const text = typeof ev.delta === 'string' ? ev.delta : typeof ev.text === 'string' ? ev.text : ''
      events.push({ kind: 'text_delta', text, owner: decodeJournalTextOwner(ev) })
    } else if (type === 'RUN_FINISHED' || type === 'run_finished') {
      events.push({ kind: 'run_finished' })
    } else if (type === 'RUN_ERROR' || type === 'error' || type === 'event_error') {
      events.push({ kind: 'error', detail: asStr(ev.message) ?? asStr(ev.detail) ?? 'stream error' })
    } else {
      events.push({ kind: 'other' })
    }
  }
  const hasMore = raw.has_more === true
  const nextSeq = asNum(raw.next_since_seq)
  const nextOffset = asNum(raw.next_since_offset)
  const next: ChatJournalCursor | null = hasMore && nextSeq !== null && nextOffset !== null
    ? { lastSeq: nextSeq, nextOffset }
    : null
  if (hasMore && next === null) {
    throw new Error('Keeper chat journal page has no continuation cursor')
  }
  return { operationId, events, next }
}

interface ResponseOwner {
  readonly contentGeneration: number
  readonly streamScope: number
}

interface CutReplyOwnership {
  readonly admitted: ResponseOwner | null
  readonly closed: ResponseOwner | null
}

const FRESH_OWNERSHIP: CutReplyOwnership = {
  admitted: null,
  closed: null,
}

function ownerOrder(a: ResponseOwner, b: ResponseOwner): number {
  if (a.contentGeneration !== b.contentGeneration) {
    return a.contentGeneration - b.contentGeneration
  }
  return a.streamScope - b.streamScope
}

function admitOwner(
  ownership: CutReplyOwnership,
  owner: ChatJournalTextOwner,
): { readonly accept: true; readonly ownership: CutReplyOwnership } | { readonly accept: false } {
  if (owner.kind === 'server_text') return { accept: true, ownership }
  const candidate: ResponseOwner = {
    contentGeneration: owner.contentGeneration,
    streamScope: owner.streamScope,
  }
  const closedOut = ownership.closed !== null && ownerOrder(candidate, ownership.closed) <= 0
  const precedesCurrent = ownership.admitted !== null && ownerOrder(candidate, ownership.admitted) < 0
  if (closedOut || precedesCurrent) {
    return { accept: false }
  }
  return {
    accept: true,
    ownership: { ...ownership, admitted: candidate },
  }
}

function retireAttempt(ownership: CutReplyOwnership): CutReplyOwnership {
  let closed = ownership.closed
  if (ownership.admitted !== null) {
    if (closed === null || ownerOrder(closed, ownership.admitted) < 0) {
      closed = ownership.admitted
    }
  }
  return { admitted: null, closed }
}

/**
 * Reconstructs the winning reply text from `/keepers/:k/chat/events` journal events.
 * Exact port of `lib/masc_tui/store/cut_reply.ml:7-102` monotonic response ownership:
 * - tracks `{ admitted, closed }`
 * - retires attempts monotonically on `runtime_attempt_started`
 * - drops late/superseded `observed_response` frames without wiping newer text
 * - folds all turns; a journal turn end does not settle the operation.
 */
export function reconstructJournalReply(events: readonly ChatJournalEvent[]): {
  readonly text: string
  readonly finished: boolean
  readonly error: string | null
  readonly executionId: string | null
} {
  let pieces: string[] = []
  let ownership: CutReplyOwnership = FRESH_OWNERSHIP
  let executionId: string | null = null
  let finished = false
  let error: string | null = null

  for (const ev of events) {
    switch (ev.kind) {
      case 'run_started':
        pieces = []
        ownership = FRESH_OWNERSHIP
        finished = false
        error = null
        break
      case 'batch_bound':
        executionId = ev.executionId
        break
      case 'runtime_attempt_started':
        pieces = []
        ownership = retireAttempt(ownership)
        break
      case 'text_delta': {
        const res = admitOwner(ownership, ev.owner)
        if (res.accept) {
          pieces.push(ev.text)
          ownership = res.ownership
        }
        break
      }
      case 'run_finished':
        finished = true
        error = null
        break
      case 'error':
        finished = false
        error = ev.detail
        break
      case 'other':
        break
    }
  }
  return { text: pieces.join(''), finished, error, executionId }
}

export type RecoveredChatOperationState = 'Queued' | 'Running' | 'Succeeded' | 'Failed' | 'Cancelled'

type RecoveredChatOperation = {
  readonly state: RecoveredChatOperationState
  readonly failureDetail: string | null
  readonly turnRef: string | null
}

function decodeRecoveredChatOperation(
  raw: unknown,
  operationId: string,
): RecoveredChatOperation & { readonly executionId: string | null } {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_chat_operation.v1' || raw.operation_id !== operationId) {
    throw new Error('Expected the exact Keeper chat operation')
  }
  switch (raw.state) {
    case 'Queued':
    case 'Running':
    case 'Succeeded':
    case 'Failed':
    case 'Cancelled':
      return {
        state: raw.state,
        failureDetail: asStr(raw.failure_detail),
        // A successful Keeper operation records the turn of its committed reply.
        turnRef: raw.state === 'Succeeded' ? asStr(raw.outcome_ref) : null,
        executionId: asStr(raw.batch_execution_id),
      }
    default:
      throw new Error('Unknown Keeper chat operation state')
  }
}

export async function recoverCutReplyFromJournal(
  keeper: string,
  operationId: string,
  options?: { readonly signal?: AbortSignal; readonly statusFirst?: boolean; readonly ownership?: KeeperOwnership },
): Promise<Result<ReturnType<typeof reconstructJournalReply> & RecoveredChatOperation, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessKeeperPrivateContent(options?.ownership, curSession)) {
    const person = options?.ownership?.kind === 'person'
    const unknownOwnership = !options?.ownership || options.ownership.kind === 'unknown'
    return err({
      kind: 'forbidden',
      status: null,
      code: unknownOwnership ? 'ownership_unknown' : person ? 'owner_only' : 'admin_only',
      message: unknownOwnership
        ? 'Keeper 소유권을 확인할 수 없어 대화 저널 복구(/chat/events)가 차단되었습니다.'
        : person
          ? '개인 Keeper의 대화 저널 복구(/chat/events)는 소유자 전용입니다.'
          : '대화 저널 복구(/chat/events)는 관리자 전용입니다.',
      retryable: false,
    })
  }
  // Observe settlement before reading the journal. If the record was still
  // open, even the final turn on the page cannot prove operation success.
  const keeperPath = `/api/v1/keepers/${encodeURIComponent(keeper)}/chat`
  const operation = await apiGet(
    `${keeperPath}/operations/${encodeURIComponent(operationId)}`,
    { signal: options?.signal, decode: (raw) => decodeRecoveredChatOperation(raw, operationId) },
  )
  if (!operation.ok) return operation
  if (options?.statusFirst && (operation.value.state === 'Queued' || operation.value.state === 'Running')) {
    return ok({ ...reconstructJournalReply([]), ...operation.value })
  }
  const allEvents: ChatJournalEvent[] = []
  let cursor: ChatJournalCursor | null = null
  let journalComplete = true

  while (true) {
    const params = new URLSearchParams({
      operation_id: operationId,
      limit: '2000',
    })
    if (cursor) {
      params.set('since_seq', String(cursor.lastSeq))
      params.set('since_offset', String(cursor.nextOffset))
    }
    const res = await apiGet<ChatJournalPage>(
      `${keeperPath}/events?${params.toString()}`,
      { signal: options?.signal, decode: (raw) => decodeChatJournalPage(raw, operationId) },
    )
    if (!res.ok) {
      if (res.error.kind === 'epoch_stale' || res.error.kind === 'aborted') return res
      if (options?.statusFirst || operation.value.state === 'Failed' || operation.value.state === 'Cancelled') {
        journalComplete = false
        break
      }
      return res
    }
    allEvents.push(...res.value.events)
    const next = res.value.next
    if (!next) break
    if (cursor && (next.lastSeq <= cursor.lastSeq || next.nextOffset <= cursor.nextOffset)) {
      if (options?.statusFirst) {
        journalComplete = false
        break
      }
      return err({
        kind: 'decode', status: null, code: 'chat_journal_cursor_stalled',
        message: 'Keeper chat journal did not advance', retryable: false,
      })
    }
    cursor = next
  }

  const reply = reconstructJournalReply(allEvents)
  return ok({
    ...reply,
    finished: journalComplete && reply.finished,
    ...operation.value,
    executionId: operation.value.executionId ?? reply.executionId,
  })
}

/** What a ⌘↵ Steer cuts: this tab's own running request, or the autonomous
 * turn the Owner published with `interrupt_token`. */
export type SteerTarget =
  | { readonly kind: 'operation'; readonly operationId: string }
  | { readonly kind: 'autonomous_turn'; readonly interruptToken: string }

export type ChatSubmitMode =
  | { readonly kind: 'queue' }
  | { readonly kind: 'steer'; readonly controlToken: string; readonly target: SteerTarget | null }
  | { readonly kind: 'btw' }

/**
 * Builds the `Origin_bare` POST payload for `/api/v1/keepers/chat/stream`.
 * Strictly omits `channel` (`Origin_bare`), attaches `admission_intent` for `⌘↵` Steer
 * targeting this tab's running request by operation id (the batch execution id once bound)
 * or the Keeper's autonomous turn by its interrupt token (`null` when neither runs — the new
 * message's own id never matches a running turn), and adds concise `/btw` turn instructions.
 */
export function buildChatStreamRequestBody(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
}): Record<string, unknown> {
  const body: Record<string, unknown> = {
    request_id: params.operationId,
    name: params.keeper,
    message: params.message,
  }
  if (params.mode.kind === 'steer') {
    body.admission_intent = {
      kind: 'interactive',
      control_token: params.mode.controlToken,
      // ⌘↵ must interrupt the RUNNING turn. The new message's own id never
      // matches a running operation, so without a live turn the target is null
      // (the server treats it as "no exact interrupt target" and just queues).
      // The server takes at most one of the two targets.
      interrupt_token: params.mode.target?.kind === 'autonomous_turn' ? params.mode.target.interruptToken : null,
      operation_id: params.mode.target?.kind === 'operation' ? params.mode.target.operationId : null,
    }
  } else if (params.mode.kind === 'btw') {
    body.turn_instructions = 'Answer concisely as an ephemeral /btw side-query.'
  }
  if (params.attachments && params.attachments.length > 0) {
    const userBlocks: Record<string, unknown>[] = []
    if (params.message.trim().length > 0) {
      userBlocks.push({ type: 'text', text: params.message })
    }
    for (const ref of params.attachments) {
      userBlocks.push({ type: 'attachment', attachment_id: ref.attachment_id || ref.id })
    }
    body.user_blocks = userBlocks
    body.attachments = params.attachments.map(toAttachmentWirePayload)
  }
  return body
}

export interface StreamAttachmentEvent {
  readonly attachment: AttachmentRef
  readonly role?: 'user' | 'assistant' | 'tool'
  readonly toolCallId?: string
  readonly blockIndex?: number
}

export interface StreamKeeperChatCallbacks {
  readonly onBatchBound?: (operationId: string, executionId: string) => void
  readonly onAccepted?: (info: {
    readonly operationId: string
    readonly state: string
    readonly queuedCount: number
    readonly controlToken: string | null
    /** Set when an interrupt-and-send could not interrupt the running turn. */
    readonly interruptProblem: string | null
  }) => void
  /** A turn of the run started (masc.KEEPER_TURN_STARTED). */
  readonly onTurnStarted?: () => void
  /** A new runtime attempt replaces what the previous one streamed. `null`
   *  when the event's payload did not pass the stream contract. */
  readonly onAttemptStarted?: (attempt: KeeperStreamAttempt | null) => void
  /** The provider answered with a retryable failure and the runtime waits
   *  before trying again. */
  readonly onProviderRetry?: (retry: KeeperProviderRetry) => void
  /** The stream broke its contract. `quarantinedStreamKey` names the tool
   *  occurrence the server set aside, when there is one. */
  readonly onStreamProtocolError?: (info: {
    readonly message: string
    readonly quarantinedStreamKey?: string
  }) => void
  /** The turn stopped at a continuation checkpoint and will go on later. */
  readonly onContinuationCheckpoint?: (message: string | null) => void
  readonly onModelActivity?: (channel: 'thinking' | 'text') => void
  readonly onTextDelta?: (delta: string) => void
  readonly onAttachment?: (event: StreamAttachmentEvent) => void
  readonly onRetainedImages?: (images: readonly RetainedChatImage[]) => void
  readonly onThinkingDelta?: (delta: string, blockKey?: string) => void
  readonly onThinkingSnapshot?: (snapshot: string, blockKey?: string) => void
  readonly onToolStart?: (toolName: string, toolCallId?: string, streamKey?: string) => void
  readonly onToolAdmitted?: (toolName: string, toolCallId?: string, streamKey?: string) => void
  readonly onToolArgsDelta?: (toolCallId: string, delta: string, streamKey?: string) => void
  readonly onToolArgsSnapshot?: (toolCallId: string, snapshot: string, streamKey?: string) => void
  readonly onToolEnd?: (toolCallId?: string, streamKey?: string) => void
  readonly onToolResultReady?: (info: {
    readonly executionId: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly isError?: boolean
  }) => void
  readonly onToolResult?: (toolCallId: string, content: string, streamKey?: string) => void
  readonly onNativeToolProgress?: (info: {
    readonly toolName?: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly progressLabel: string
  }) => void
  readonly onNativeToolEnd?: (info: {
    readonly toolName?: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly status: 'completed' | 'error'
    readonly summary?: string
  }) => void
  readonly onToolApprovalRequested?: (info: {
    readonly toolCallId: string
    readonly toolName: string
    readonly args?: string
    readonly question?: string
    readonly because?: string
  }) => void
  readonly onToolApprovalSettled?: (info: {
    readonly toolCallId: string
    readonly toolName?: string
    readonly outcome: string
  }) => void
  readonly onExternalEffectCompleted?: () => void
  readonly onReplyDetails?: (reply: string, turnRef: string | null, turnOutcome?: string | null) => void
  readonly onFinished?: () => void
  /** The run ended cancelled: the operation was cancelled while queued,
   *  before its first turn or between a continuation's turns. */
  readonly onCancelled?: () => void
  readonly onError?: (message: string) => void
}

export type KeeperStreamAttempt = {
  readonly runtimeId: string | null
  readonly attemptIndex: number | null
}

/** CUSTOM events whose payload the chat reads through the shared stream
 *  contract (`KeeperChatStreamEventSchema`) instead of field by field. */
const CONTRACT_NOTICE_EVENTS: ReadonlySet<string> = new Set([
  'masc.KEEPER_RUNTIME_ATTEMPT_STARTED',
  'masc.KEEPER_PROVIDER_RETRY',
  'masc.KEEPER_STREAM_PROTOCOL_ERROR',
  'masc.KEEPER_CONTINUATION_CHECKPOINT',
])

function protocolErrorMessage(value: {
  readonly kind?: string
  readonly reason?: string
  readonly event_type?: string
}): string {
  return [value.kind ?? 'stream protocol error', value.event_type ? `event=${value.event_type}` : '', value.reason ?? '']
    .filter((part) => part.trim() !== '')
    .join(' · ')
}

/** Reads one of `CONTRACT_NOTICE_EVENTS` through the shared contract. A
 *  payload that fails it is itself a protocol problem and is shown as one;
 *  an attempt start still resets the reply, since the server did start one. */
export function dispatchContractNotice(
  name: string,
  event: unknown,
  callbacks: StreamKeeperChatCallbacks,
): void {
  const result = KeeperChatStreamEventSchema.safeParse(event)
  if (!result.success) {
    if (name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') callbacks.onAttemptStarted?.(null)
    callbacks.onStreamProtocolError?.({ message: `${name}: payload outside the stream contract` })
    return
  }
  const decoded = result.data
  if (decoded.type !== 'CUSTOM') return
  switch (decoded.name) {
    case 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED':
      callbacks.onAttemptStarted?.({
        runtimeId: decoded.value?.runtime_id ?? null,
        attemptIndex: decoded.value?.attempt_index ?? null,
      })
      return
    case 'masc.KEEPER_PROVIDER_RETRY':
      callbacks.onProviderRetry?.(decoded.value)
      return
    case 'masc.KEEPER_STREAM_PROTOCOL_ERROR': {
      const occurrence = decoded.value.quarantined_occurrence
      callbacks.onStreamProtocolError?.({
        message: protocolErrorMessage(decoded.value),
        quarantinedStreamKey: occurrence
          ? `occ:${occurrence.toolStreamScope}:${occurrence.toolCallBlockIndex}`
          : undefined,
      })
      return
    }
    case 'masc.KEEPER_CONTINUATION_CHECKPOINT':
      callbacks.onContinuationCheckpoint?.(decoded.value.message ?? null)
      return
    default:
      return
  }
}

/** The operator-facing problem of an interrupt-and-send, or `null` when the
 *  interrupt went through or none was asked for. */
function interruptProblemOf(interactive: KeeperInteractiveReceipt): string | null {
  const error = interactive.interruptError
  if (error) return `${error.message} (${error.code})`
  // The operation is admitted in every outcome; only the interrupt differs
  // (Keeper_owner.Submit_interactive_operation).
  switch (interactive.outcome) {
    case 'stale_control':
      return '실행 중인 턴이 이미 바뀌어서 끊지 않았어요. 메시지는 접수돼 차례를 기다려요.'
    case 'paused':
      return '지금은 턴을 새로 받지 않는 상태라 끊지 않았어요. 메시지는 접수됐어요.'
    case 'applied':
      return interactive.interruptSkipped === undefined ? null : interruptSkippedText(interactive.interruptSkipped)
    case 'replayed':
      return null
  }
}

/** Why a Steer cut nothing, from the server's typed reason. */
function interruptSkippedText(reason: KeeperInterruptSkipped): string {
  switch (reason) {
    case 'not_current':
      return 'Steer 가 가리킨 턴이 지금 도는 턴이 아니라서 끊지 않았어요. 메시지는 접수돼 차례대로 실행돼요.'
    case 'settling':
      return '끊으려던 턴이 이미 마무리 중이라 끊지 않았어요. 메시지는 접수돼 차례대로 실행돼요.'
    case 'maintenance_running':
      return '지금은 정리 작업이 돌고 있어 끊지 않았어요. 메시지는 접수돼 차례대로 실행돼요.'
    case 'held_by_autonomous_turn':
      return '지금은 자율 턴이 돌고 있어 끊지 않았어요. 메시지는 접수돼 차례대로 실행돼요.'
  }
}

/** The acceptance a Keeper chat response opens with: RUN_STARTED's
 *  metadata.masc. `null` when the frame is not such a RUN_STARTED. */
function runAcceptanceOf(frame: Record<string, unknown>): KeeperRunAcceptance | null {
  const head = KeeperChatStreamEventSchema.safeParse(frame)
  return head.success && head.data.type === 'RUN_STARTED' ? head.data.metadata?.masc ?? null : null
}

/** How a RUN_FINISHED ended the run, or `null` when it is outside the contract. */
function runOutcomeOf(frame: Record<string, unknown>): KeeperRunOutcome | null {
  const end = KeeperChatStreamEventSchema.safeParse(frame)
  return end.success && end.data.type === 'RUN_FINISHED' ? end.data.outcome : null
}

function extractToolOccurrenceKey(rec: Record<string, unknown>): string | undefined {
  const scope = asNum(rec.toolStreamScope)
  const blockIndex = asNum(rec.toolCallBlockIndex)
  if (scope !== null && blockIndex !== null && Number.isInteger(scope) && Number.isInteger(blockIndex)) {
    return `occ:${scope}:${blockIndex}`
  }
  return undefined
}

function prefixNativeStreamKey(key: string | undefined): string | undefined {
  return key ? `native:${key}` : undefined
}

function prefixNativeToolCallId(id: string | null): string | undefined {
  return id ? `native:${id}` : undefined
}

function extractThinkingBlockKey(val: Record<string, unknown>): string {
  const idx = asNum(val.index) ?? 0
  const resp = isRecord(val.response) ? val.response : null
  const cg = resp ? (asNum(resp.content_generation) ?? 0) : 0
  const ss = resp ? (asNum(resp.stream_scope) ?? 0) : 0
  return `${cg}:${ss}:${idx}`
}

function buildChatStreamHeaders(): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: 'text/event-stream',
    'Content-Type': 'application/json',
  }
  const csrf = getActiveCsrfToken()
  if (csrf) headers['x-masc-csrf-token'] = csrf
  return headers
}

/**
 * Enqueues a follow-up Keeper chat operation via `POST /api/v1/keepers/chat/stream`
 * WITHOUT preempting the active Layer 3 `view-stream-slot` SSE stream.
 * Reads only until the response's `RUN_STARTED`, which carries the acceptance (or
 * `RUN_ERROR`), and closes immediately; the server durably retains the accepted
 * operation in the Keeper queue.
 */
export async function enqueueKeeperChat(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
}): Promise<{
  readonly accepted: boolean
  readonly rejected: boolean
  readonly state: string | null
  readonly controlToken: string | null
  readonly error: string | null
}> {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (params.signal?.aborted) {
    return { accepted: false, rejected: false, state: null, controlToken: null, error: 'aborted' }
  }

  const controller = new AbortController()
  const onParentAbort = () => controller.abort(params.signal?.reason)
  params.signal?.addEventListener('abort', onParentAbort, { once: true })
  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch && !controller.signal.aborted) {
      controller.abort('session_epoch_changed')
    }
  })

  try {
    const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/keepers/chat/stream'), {
      method: 'POST',
      credentials: 'same-origin',
      headers: buildChatStreamHeaders(),
      body: JSON.stringify(buildChatStreamRequestBody(params)),
      signal: controller.signal,
    })

    if (!isEpochCurrent(startEpoch)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'session_epoch_changed' }
    }
    if (!res.ok) {
      const txt = await res.text().catch(() => `HTTP ${res.status}`)
      return { accepted: false, rejected: true, state: null, controlToken: null, error: txt.trim() || `HTTP ${res.status}` }
    }
    if (!isSseResponse(res)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'SSE 스트림을 받을 수 없습니다.' }
    }

    let result: {
      readonly accepted: boolean
      readonly rejected: boolean
      readonly state: string | null
      readonly controlToken: string | null
      readonly error: string | null
    } | null = null

    const inspectFrame = (_name: string, dataLine: string) => {
      let ev: Record<string, unknown>
      try {
        const parsed = JSON.parse(dataLine)
        if (!isRecord(parsed)) return
        ev = parsed
      } catch {
        return
      }
      const evType = asStr(ev.type)
      if (evType === 'RUN_ERROR') {
        result = {
          accepted: false,
          rejected: true,
          state: null,
          controlToken: null,
          error: asStr(ev.message) ?? '전송 오류',
        }
        return
      }
      if (evType === 'RUN_STARTED') {
        const acceptance = runAcceptanceOf(ev)
        result = acceptance === null
          ? {
              accepted: false,
              rejected: false,
              state: null,
              controlToken: null,
              error: 'RUN_STARTED without the acceptance',
            }
          : {
              accepted: true,
              rejected: false,
              state: acceptance.state,
              controlToken: acceptance.interactive?.chatControlToken ?? null,
              error: null,
            }
      }
    }

    await readSse(res.body, inspectFrame, { signal: controller.signal, until: () => result !== null })
    if (result !== null) {
      if (!controller.signal.aborted) controller.abort('accepted_close')
      return result
    }
    if (!isEpochCurrent(startEpoch)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'session_epoch_changed' }
    }
    return { accepted: false, rejected: false, state: null, controlToken: null, error: 'acceptance_unconfirmed' }
  } catch (e) {
    if (controller.signal.aborted) {
      const reason = controller.signal.reason
      return {
        accepted: false,
        rejected: false,
        state: null,
        controlToken: null,
        error: reason === 'session_epoch_changed' ? 'session_epoch_changed' : 'aborted',
      }
    }
    return {
      accepted: false,
      rejected: false,
      state: null,
      controlToken: null,
      error: e instanceof Error ? e.message : String(e),
    }
  } finally {
    params.signal?.removeEventListener('abort', onParentAbort)
    unsubEpoch()
  }
}

export interface ChatStreamFrameDispatcher {
  readonly dispatch: (parsed: Record<string, unknown>) => { readonly terminal: boolean }
  readonly isTerminal: () => boolean
}

/**
 * Single shared AG-UI frame dispatcher used by both direct
 * `POST /api/v1/keepers/chat/stream` responses and observer-broadcast
 * `keeper_chat_operation_event` frames. Maintains monotonic response ownership
 * for retained media and tracks terminal lifecycle transitions.
 */
export function createChatStreamFrameDispatcher(params: {
  readonly operationId: string
  readonly startEpoch: number
  readonly callbacks: StreamKeeperChatCallbacks
}): ChatStreamFrameDispatcher {
  let terminal = false
  let mediaOwnership = FRESH_OWNERSHIP
  const completedMedia = new Map<string, RetainedChatImage>()
  const emittedAttachments = new Set<string>()

  const admitTextOwner = (owner: ChatJournalTextOwner) => {
    const admitted = admitOwner(mediaOwnership, owner)
    if (!admitted.accept) return false
    mediaOwnership = admitted.ownership
    return true
  }
  // Frames that name a response; one whose response does not read is dropped.
  const admitResponse = (owner: ResponseOwner | null) =>
    owner !== null && admitTextOwner({ kind: 'observed_response', ...owner })

  const dispatch = (frame: Record<string, unknown>): { readonly terminal: boolean } => {
    if (terminal) return { terminal: true }
    // The stream fields ride in metadata.masc; the readers below take them
    // from the top, where keeperChatEventFields puts them.
    const parsed = keeperChatEventFields(frame)
    const type = asStr(parsed.type)
    if (type === 'RUN_STARTED') {
      // The response head: how the server took the request. Only a direct
      // response has one; the observer gets the operation's frames.
      const acceptance = runAcceptanceOf(frame)
      if (acceptance === null) {
        terminal = true
        params.callbacks.onError?.('RUN_STARTED without the acceptance')
        return { terminal }
      }
      params.callbacks.onAccepted?.({
        operationId: acceptance.operationId,
        state: acceptance.state,
        queuedCount: acceptance.queuedCount,
        controlToken: acceptance.interactive?.chatControlToken ?? null,
        interruptProblem: acceptance.interactive ? interruptProblemOf(acceptance.interactive) : null,
      })
    } else if (type === 'TEXT_MESSAGE_CONTENT' && typeof parsed.delta === 'string') {
      // A delta without textResponse is the server's own text.
      const admitted = parsed.textResponse === undefined
        ? admitTextOwner({ kind: 'server_text' })
        : admitResponse(decodeResponseOwner(parsed.textResponse))
      if (!admitted) return { terminal }
      params.callbacks.onTextDelta?.(parsed.delta)
    } else if (type === 'REASONING_MESSAGE_CONTENT' && typeof parsed.delta === 'string') {
      // The reasoning's response and thinking block ride in metadata.masc;
      // the other REASONING_* frames only open and close it.
      const thought = { index: parsed.thinkingBlockIndex, response: parsed.reasoningResponse }
      if (!admitResponse(decodeResponseOwner(thought.response))) return { terminal }
      params.callbacks.onThinkingDelta?.(parsed.delta, extractThinkingBlockKey(thought))
    } else if (type === 'TOOL_CALL_START') {
      params.callbacks.onToolStart?.(
        asStr(parsed.toolCallName) ?? 'tool',
        asStr(parsed.toolCallId) ?? undefined,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'TOOL_CALL_ARGS') {
      if (typeof parsed.delta === 'string') {
        params.callbacks.onToolArgsDelta?.(
          asStr(parsed.toolCallId) ?? '', parsed.delta, extractToolOccurrenceKey(parsed))
      }
    } else if (type === 'TOOL_CALL_END') {
      params.callbacks.onToolEnd?.(
        asStr(parsed.toolCallId) ?? undefined,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'TOOL_CALL_RESULT') {
      const rawContent = typeof parsed.content === 'string'
        ? parsed.content
        : parsed.result !== undefined
          ? JSON.stringify(parsed.result, null, 2)
          : ''
      params.callbacks.onToolResult?.(
        asStr(parsed.toolCallId) ?? '',
        rawContent,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'RUN_FINISHED') {
      // The end of the run, built from the operation record.
      terminal = true
      const outcome = runOutcomeOf(frame)
      if (outcome === null) params.callbacks.onError?.('RUN_FINISHED outside the stream contract')
      else if (outcome.type === 'cancelled') params.callbacks.onCancelled?.()
      else params.callbacks.onFinished?.()
    } else if (type === 'RUN_ERROR') {
      terminal = true
      params.callbacks.onError?.(asStr(parsed.message) ?? 'Turn error')
    } else if (type === 'CUSTOM') {
      const name = asStr(parsed.name)
      const val = isRecord(parsed.value) ? parsed.value : null
      if (name !== null && CONTRACT_NOTICE_EVENTS.has(name)) {
        if (name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') mediaOwnership = retireAttempt(mediaOwnership)
        dispatchContractNotice(name, frame, params.callbacks)
      } else if (name === 'masc.KEEPER_TURN_STARTED') {
        params.callbacks.onTurnStarted?.()
        // masc.KEEPER_TURN_FINISHED and masc.KEEPER_TURN_FAILED end a turn,
        // not the run: a continuation turn can follow. The run's end is the
        // RUN_FINISHED or RUN_ERROR above, so they draw nothing here.
      } else if (name === 'masc.KEEPER_STREAM_MESSAGE_START' && val) {
        admitResponse(decodeResponseOwner(val))
      } else if (name === 'masc.KEEPER_MODEL_CONTENT_ACTIVITY' && val) {
        const ch = asStr(val.channel)
        if (ch === 'thinking' || ch === 'text') {
          params.callbacks.onModelActivity?.(ch)
        }
      } else if (name === 'masc.KEEPER_THINKING_SNAPSHOT' && val && typeof val.snapshot === 'string') {
        if (!admitResponse(decodeResponseOwner(val.response))) return { terminal }
        params.callbacks.onThinkingSnapshot?.(val.snapshot, extractThinkingBlockKey(val))
      } else if (name === 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED' && val && typeof val.snapshot === 'string') {
        // The value names the call as TOOL_CALL_ARGS's metadata.masc does; the
        // provider's id is the one the tool rows carry.
        params.callbacks.onToolArgsSnapshot?.(
          asStr(val.providerToolCallId) ?? '', val.snapshot, extractToolOccurrenceKey(val))
      } else if (name === 'masc.KEEPER_TOOL_CALL_ADMITTED' && val) {
        const admittedName = asStr(val.toolCallName)
        if (admittedName) {
          params.callbacks.onToolAdmitted?.(
            admittedName,
            asStr(val.toolCallId) ?? undefined,
            extractToolOccurrenceKey(val),
          )
        }
      } else if (name === 'masc.KEEPER_TOOL_RESULT_READY' && val) {
        const executionId = asStr(val.executionId) ?? asStr(val.execution_id)
        if (executionId) {
          params.callbacks.onToolResultReady?.({
            executionId,
            toolCallId: asStr(val.toolCallId) ?? undefined,
            streamKey: extractToolOccurrenceKey(val),
            isError: typeof val.isError === 'boolean' ? val.isError : undefined,
          })
        }
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_START' && val) {
        params.callbacks.onToolStart?.(
          asStr(val.toolCallName) ?? 'native_tool',
          prefixNativeToolCallId(asStr(val.toolCallId)),
          prefixNativeStreamKey(extractToolOccurrenceKey(val)),
        )
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_PROGRESS' && val && isRecord(val.progress)) {
        const progressLabel = formatNativeProgressLabel(val.progress)
        if (progressLabel) {
          params.callbacks.onNativeToolProgress?.({
            toolName: asStr(val.toolCallName) ?? undefined,
            toolCallId: prefixNativeToolCallId(asStr(val.toolCallId)),
            streamKey: prefixNativeStreamKey(extractToolOccurrenceKey(val)),
            progressLabel,
          })
        }
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_END' && val) {
        const completion = isRecord(val.completion) ? formatNativeCompletionSummary(val.completion) : { status: 'completed' as const }
        params.callbacks.onNativeToolEnd?.({
          toolName: asStr(val.toolCallName) ?? undefined,
          toolCallId: prefixNativeToolCallId(asStr(val.toolCallId)),
          streamKey: prefixNativeStreamKey(extractToolOccurrenceKey(val)),
          status: completion.status,
          summary: completion.summary,
        })
      } else if (name === 'masc.KEEPER_TOOL_APPROVAL_REQUESTED' && val) {
        const tcId = asStr(val.tool_call_id) ?? ''
        params.callbacks.onToolApprovalRequested?.({
          toolCallId: tcId,
          toolName: asStr(val.tool_call_name) ?? 'tool',
          args: typeof val.args === 'string' && val.args.trim() ? val.args : undefined,
          question: asStr(val.question) ?? undefined,
          because: asStr(val.because) ?? undefined,
        })
      } else if (name === 'masc.KEEPER_TOOL_APPROVAL_SETTLED' && val) {
        const tcId = asStr(val.tool_call_id) ?? ''
        const outcome = asStr(val.outcome) ?? ''
        if (outcome) {
          params.callbacks.onToolApprovalSettled?.({
            toolCallId: tcId,
            toolName: asStr(val.tool_call_name) ?? undefined,
            outcome,
          })
        }
      } else if (name === 'masc.KEEPER_CHAT_BATCH_BOUND' && val) {
        const operationId = asStr(val.operation_id)
        const executionId = asStr(val.execution_id)
        if (operationId && executionId) params.callbacks.onBatchBound?.(operationId, executionId)
      } else if (name === 'masc.KEEPER_ATTACHMENT' && val) {
        const attachment = decodeAttachmentRef(val)
        if (attachment) {
          const hasResponseOwner = isRecord(val.response)
          const ownerAdmitted = !hasResponseOwner || admitResponse(decodeResponseOwner(val.response))
          if (ownerAdmitted) {
            const roleRaw = asStr(val.role)
            const role: 'user' | 'assistant' | 'tool' | undefined =
              roleRaw === 'user' || roleRaw === 'assistant' || roleRaw === 'tool' ? roleRaw : undefined
            const toolCallId = asStr(val.tool_call_id) ?? asStr(val.toolCallId) ?? undefined
            const blockIndexRaw = asNum(val.block_index)
            const blockIndex = blockIndexRaw !== null && Number.isSafeInteger(blockIndexRaw) && blockIndexRaw >= 0
              ? blockIndexRaw
              : undefined
            const dedupeKey = `${role ?? 'assistant'}:${toolCallId ?? ''}:${attachment.attachment_id || attachment.url}`
            if (!emittedAttachments.has(dedupeKey)) {
              emittedAttachments.add(dedupeKey)
              params.callbacks.onAttachment?.({ attachment, role, toolCallId, blockIndex })
            }
          }
        }
      } else if (name === 'masc.KEEPER_MEDIA_DELTA' && val
        && isWorkspaceMediaPath(val.media_ref) && isWorkspaceRasterMime(val.media_type)
        && val.source_type === 'base64') {
        const index = asNum(val.index)
        const owner = decodeResponseOwner(val.response)
        if (index !== null && Number.isSafeInteger(index) && index >= 0
          && owner !== null && admitResponse(owner)) {
          const key = `${owner.contentGeneration}:${owner.streamScope}:${index}`
          if (!completedMedia.has(key)) {
            completedMedia.set(key, { path: val.media_ref, workspaceEpoch: params.startEpoch })
            params.callbacks.onRetainedImages?.([...completedMedia.values()])
          }
        }
      } else if (name === 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED') {
        params.callbacks.onExternalEffectCompleted?.()
      } else if (name === 'masc.KEEPER_REPLY_DETAILS' && val && typeof val.reply === 'string') {
        params.callbacks.onReplyDetails?.(val.reply, asStr(val.turn_ref), asStr(val.turn_outcome))
      }
    }
    return { terminal }
  }

  // A response to a settled operation still ends with the run end built from
  // its record, after the replay, so a stream that closes without one was
  // cut: the caller reads the journal.
  return {
    dispatch,
    isTerminal: () => terminal,
  }
}

/**
 * Mode-aware, epoch-fenced, 2+1 SSE slot-managed AG-UI chat client
 * (`POST /api/v1/keepers/chat/stream`). Acquires Layer 3 `acquireViewStream`
 * for main chat turns so at most one persistent view/chat SSE stream is live,
 * while ephemeral `/btw` side-queries run on their own abort controller so
 * they never preempt an active main chat turn.
 */
export async function streamKeeperChat(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
  readonly onRequestStarted?: () => void
  readonly callbacks: StreamKeeperChatCallbacks
}): Promise<{ readonly terminal: boolean; readonly error: string | null }> {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (params.signal?.aborted) {
    return { terminal: false, error: 'aborted' }
  }

  const streamKey = `keeper-chat:${params.keeper}:${params.mode.kind}:${params.operationId}`
  const headers = buildChatStreamHeaders()

  const executeStream = (slotSignal?: AbortSignal): {
    readonly promise: Promise<{ readonly terminal: boolean; readonly error: string | null }>
    readonly abort: () => void
  } => {
    const controller = new AbortController()
    const abortMerged = () =>
      controller.abort(slotSignal?.aborted ? slotSignal.reason : params.signal?.reason)
    slotSignal?.addEventListener('abort', abortMerged, { once: true })
    params.signal?.addEventListener('abort', abortMerged, { once: true })
    const unsubEpoch = sessionEpoch.subscribe((ep) => {
      if (ep !== startEpoch && !controller.signal.aborted) {
        controller.abort('session_epoch_changed')
      }
    })

    const promise = (async () => {
      try {
        const body = JSON.stringify(buildChatStreamRequestBody(params))
        params.onRequestStarted?.()
        const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/keepers/chat/stream'), {
          method: 'POST',
          credentials: 'same-origin',
          headers,
          body,
          signal: controller.signal,
        })

        if (!isEpochCurrent(startEpoch)) {
          return { terminal: false, error: 'session_epoch_changed' }
        }
        if (!res.ok) {
          const txt = await res.text().catch(() => `HTTP ${res.status}`)
          const msg = txt.trim() || `HTTP ${res.status}`
          params.callbacks.onError?.(msg)
          return { terminal: true, error: msg }
        }
        if (!isSseResponse(res)) {
          return { terminal: false, error: 'SSE 스트림을 받을 수 없습니다.' }
        }

        const dispatcher = createChatStreamFrameDispatcher({
          operationId: params.operationId,
          startEpoch,
          callbacks: params.callbacks,
        })

        await readSse(res.body, (_name, data) => {
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
          let parsed: unknown
          try { parsed = JSON.parse(data) } catch { return }
          if (isRecord(parsed)) dispatcher.dispatch(parsed)
        }, { signal: controller.signal, until: () => dispatcher.isTerminal() })

        return { terminal: dispatcher.isTerminal(), error: null }
      } catch (cause) {
        const msg = cause instanceof Error ? cause.message : String(cause)
        return { terminal: false, error: msg }
      } finally {
        unsubEpoch()
        slotSignal?.removeEventListener('abort', abortMerged)
        params.signal?.removeEventListener('abort', abortMerged)
      }
    })()

    return {
      promise,
      abort: () => {
        if (!controller.signal.aborted) controller.abort('view_stream_released')
      },
    }
  }

  if (params.mode.kind === 'btw') {
    return executeStream().promise
  }

  let runPromise: Promise<{ readonly terminal: boolean; readonly error: string | null }> | null = null

  const handle = acquireViewStream(streamKey, (slotSignal) => {
    // Guard against visibilitychange re-POSTing a mutation; if hidden aborted
    // the stream, caller recovers from /chat/events journal instead.
    if (runPromise !== null) return
    const run = executeStream(slotSignal)
    runPromise = run.promise
    return run.abort
  })

  try {
    if (!runPromise) {
      return { terminal: false, error: 'tab_hidden' }
    }
    return await runPromise
  } finally {
    handle.release()
  }
}

// ── Debug Companion: Turn Records, Tool Calls, Prompt, Provider Input, Raw Traces, Checkpoints ──

export function fetchKeeperTurnRecordsApi(keeper: string, limit = 60): Promise<Result<TurnRecordsResponse, ApiError>> {
  return apiGet<TurnRecordsResponse>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/turn-records?limit=${limit}`,
    {
      // The turn inspector's decoder: one reading of the record the server
      // writes, with its usage scope and input provenance.
      decode: (raw) => {
        const decoded = decodeTurnRecordsResponse(raw)
        if (!decoded) throw new Error('유효하지 않은 keeper turn record payload')
        return decoded
      },
    },
  )
}

export function fetchKeeperTurnRecordApi(keeper: string, turnRef: string): Promise<Result<TurnRecordEntry, ApiError>> {
  return apiGet<TurnRecordEntry>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/turn-records?turn_ref=${encodeURIComponent(turnRef)}`,
    {
      decode: (raw) => {
        const record = decodeTurnRecordLookup(raw, keeper, turnRef)
        if (!record) throw new Error('유효하지 않은 keeper turn record lookup payload')
        return record
      },
    },
  )
}

function retainedProjection(raw: Record<string, unknown>): KeeperRetainedProjection | null {
  const diagnostics = raw.projection_diagnostics
  if (!isRecord(diagnostics) || diagnostics.cache_state !== 'stale') return null
  return { lastSuccessAt: asStr(diagnostics.last_success_at), reason: asStr(diagnostics.stale_reason) }
}

function decodeToolSource(raw: Record<string, unknown>): KeeperToolSource {
  const freshness = decodeTelemetryFreshnessMetadata(raw)
  return { ...freshness, health: freshness.health ?? 'unknown', retained: retainedProjection(raw) }
}

export function fetchKeeperToolCallsApi(
  keeper: string, limit = 50, signal?: AbortSignal, scope: 'single' | 'workspace' = 'single',
): Promise<Result<KeeperToolCallsData, ApiError>> {
  return apiGet<KeeperToolCallsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/tool-calls?limit=${limit}`,
    {
      signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.entries)) throw new Error('도구 호출 응답에 entries가 없습니다.')
        const rec = raw
        const list = raw.entries
        // A combined history must not assign a missing owner to the Keeper
        // it happened to request. Keep older single-Keeper previews readable.
        if (scope === 'workspace' && (rec.keeper !== keeper || list.some(item =>
          !isRecord(item) || item.keeper !== keeper ||
          (item.record_kind !== 'tool_call' && item.record_kind !== 'composition_run' && item.record_kind !== 'lifecycle_event')))) {
          throw new Error('Keeper 또는 도구 기록의 출처가 일치하지 않습니다.')
        }
        const entries: KeeperToolCallEntry[] = []
        for (const item of list) {
          if (!isRecord(item)) continue
          const rk = item.record_kind
          entries.push({
            ts: asNum(item.ts) ?? 0,
            record_kind: rk === 'composition_run' || rk === 'lifecycle_event' ? rk : 'tool_call',
            keeper: asStr(item.keeper) ?? keeper,
            tool: asStr(item.tool) ?? 'unknown',
            duration_ms: asNum(item.duration_ms) ?? 0,
            // Keep presence and spelling intact for recordedToolOutcome.
            // Dropping a malformed decision can promote an approval to success.
            wire_outcome: !Object.hasOwn(item, 'wire_outcome') ? 'unknown'
              : typeof item.wire_outcome === 'string' ? item.wire_outcome : 'malformed',
            ...(Object.hasOwn(item, 'disposition') && {
              disposition: item.disposition === 'completed' || item.disposition === 'deferred' || item.disposition === 'failed'
                ? item.disposition : 'malformed',
            }),
            failure_class: asStr(item.failure_class) ?? undefined,
            execution_id: asStr(item.execution_id) ?? undefined,
            ...(item.has_mcp_view === true && { hasMcpView: true }),
            trace_id: asStr(item.trace_id) ?? undefined,
            turn: asNum(item.turn) ?? undefined,
            task_id: asStr(item.task_id) ?? undefined,
            model: asStr(item.model) ?? undefined,
            result_bytes: asNum(item.result_bytes) ?? undefined,
            truncated_to: asNum(item.truncated_to) ?? undefined,
            input: item.input,
            output: item.output,
          })
        }
        return {
          keeper: asStr(rec.keeper) ?? keeper,
          count: asNum(rec.count) ?? entries.length,
          ...decodeToolSource(rec),
          entries,
        }
      },
    },
  )
}

export function fetchKeeperToolStatsApi(keeper: string, windowHours = 24, signal?: AbortSignal): Promise<Result<KeeperToolStatsData, ApiError>> {
  return apiGet<KeeperToolStatsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/tool-stats?window_hours=${windowHours}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.tools)) throw new Error('도구 통계 응답에 tools가 없습니다.')
        const rec = raw
        const tools = raw.tools.filter(isRecord).map((t) => ({
          name: asStr(t.name) ?? 'unknown',
          call_count: asNum(t.call_count) ?? 0,
          success_count: asNum(t.success_count) ?? 0,
          failure_count: asNum(t.failure_count) ?? 0,
          avg_duration_ms: asNum(t.avg_duration_ms) ?? 0,
          p95_duration_ms: asNum(t.p95_duration_ms) ?? 0,
        }))
        return {
          keeper: asStr(rec.keeper) ?? keeper,
          window_hours: asNum(rec.window_hours) ?? windowHours,
          total_entries: asNum(rec.total_entries) ?? tools.reduce((total, tool) => total + tool.call_count, 0),
          ...decodeToolSource(rec),
          tools,
        }
      },
    },
  )
}

export function fetchKeeperProviderInputApi(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<ProviderInputSnapshot, ApiError>> {
  return apiGet<ProviderInputSnapshot>(
    keeperProviderInputManifestPath(keeper, turnRef),
    {
      signal,
      decode: (raw) => {
        const snapshot = decodeProviderInputSnapshot(raw)
        if (snapshot === null || snapshot.keeper !== keeper || snapshot.turnRef !== turnRef) {
          throw new Error('provider-input manifest does not match the requested keeper and turn')
        }
        return snapshot
      },
    },
  )
}

const replyMessageOriginHeaders = {
  accept: 'application/vnd.masc.reply-message-origin+json, application/json',
}

const exactReplyManifestHeaders = {
  Accept: `application/vnd.masc.reply-wire-message-rows+json, ${replyMessageOriginHeaders.accept}`,
}

export function fetchKeeperReplyEvidenceApi(
  keeper: string,
  replyId: string,
  signal?: AbortSignal,
): Promise<Result<ReplyEvidence, ApiError>> {
  const query = new URLSearchParams({ reply_id: replyId })
  return apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/reply-evidence?${query}`, {
    signal,
    headers: exactReplyManifestHeaders,
    decode: raw => {
      const evidence = decodeKeeperReplyEvidence(raw, keeper, replyId)
      if (evidence === null) throw new Error('the request evidence does not match the selected reply')
      return evidence
    },
  })
}

export function fetchKeeperReplyEvidencePartApi(
  keeper: string,
  replyId: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
): Promise<Result<ReplyProviderInputPart, ApiError>> {
  const query = new URLSearchParams({ reply_id: replyId, index: String(part.index) })
  return apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/reply-evidence/part?${query}`, {
    signal,
    headers: replyMessageOriginHeaders,
    decode: raw => {
      const content = decodeKeeperReplyEvidencePart(raw, { keeper, replyId, turnRef, part })
      if (content === null) throw new Error('the saved input does not match the selected reply')
      return content
    },
  })
}

/** One part's text; the decoder checks it is the part the manifest named, byte for byte. */
export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
): Promise<Result<string, ApiError>>
export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal: AbortSignal | undefined,
  replyEvidence: true,
): Promise<Result<ReplyProviderInputPart, ApiError>>
export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
  replyEvidence = false,
): Promise<Result<string | ReplyProviderInputPart, ApiError>> {
  return apiGet<string | ReplyProviderInputPart>(
    keeperProviderInputPartPath(keeper, turnRef, part.index, replyEvidence),
    {
      signal,
      decode: (raw) => {
        const expected = { keeper, turnRef, part }
        const content = replyEvidence ? decodeReplyProviderInputPart(raw, expected) : decodeProviderInputPart(raw, expected)
        if (content === null) throw new Error(`provider-input part ${part.index} does not match the manifest`)
        return content
      },
    },
  )
}

export function fetchKeeperRawTracesApi(keeper: string, limit = 15): Promise<Result<readonly RawTraceTurnItem[], ApiError>> {
  return apiGet<readonly RawTraceTurnItem[]>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/raw-traces?limit=${limit}`,
    {
      decode: (raw) => {
        const list = isRecord(raw) && Array.isArray(raw.turns) ? raw.turns : []
        return list.filter(isRecord).map((t) => {
          const census = isRecord(t.census) ? t.census : null
          return {
            file: asStr(t.file) ?? '',
            trace_id: asStr(t.trace_id),
            bytes: asNum(t.bytes) ?? 0,
            records: census && census.state === 'whole_file' ? asNum(census.records) : null,
            modified_at: asNum(t.modified_at) ?? 0,
          }
        }).filter((t) => t.file.length > 0)
      },
    },
  )
}

export function fetchKeeperRawTracePageApi(keeper: string, file: string, limit = 30) {
  const qs = new URLSearchParams({ file, limit: String(limit) })
  return apiGet<Record<string, unknown>>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/raw-trace?${qs.toString()}`,
  )
}

export function fetchKeeperCheckpointsApi(keeper: string): Promise<Result<CheckpointInventoryData, ApiError>> {
  return apiGet<CheckpointInventoryData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/checkpoints`,
    {
      decode: (raw) => {
        const rec = isRecord(raw) ? raw : {}
        const mapSnap = (s: unknown) => {
          if (!isRecord(s)) return null
          const sid = asStr(s.snapshot_id)
          if (!sid) return null
          return {
            snapshot_id: sid,
            message_count: asNum(s.message_count) ?? 0,
            created_at: asNum(s.created_at) ?? 0,
            latest_preview: asStr(s.latest_preview),
          }
        }
        const st = rec.current_status
        return {
          keeper: asStr(rec.keeper) ?? keeper,
          trace_id: asStr(rec.trace_id) ?? '',
          current_status: st === 'available' || st === 'unavailable' ? st : 'missing',
          current: mapSnap(rec.current),
          history: Array.isArray(rec.history)
            ? rec.history.map(mapSnap).filter((x): x is NonNullable<typeof x> => x !== null)
            : [],
        }
      },
    },
  )
}

// ── Memory OS 3-Way Discriminated Parser (#36) & Recovery Actions ────────

export function parseOrdinaryMemoryBranch(raw: unknown): OrdinaryMemoryBranch {
  if (!isRecord(raw)) return { state: 'read_error', read_error: 'invalid_ordinary_memory_payload' }
  if (typeof raw.read_error === 'string' && raw.read_error.trim().length > 0) {
    return { state: 'read_error', read_error: raw.read_error }
  }
  if (raw.present === false) {
    return { state: 'absent' }
  }
  if (raw.present === true) {
    const facts = Array.isArray(raw.facts)
      ? raw.facts.filter(isRecord).map((f) => ({
          memory_id: asStr(f.memory_id) ?? '',
          claim: typeof f.claim === 'string' ? f.claim : '',
          category: asStr(f.category) ?? 'general',
          first_seen: asNum(f.first_seen) ?? 0,
          last_seen: asNum(f.last_seen) ?? 0,
        }))
      : []
    const supportInvalidations = Array.isArray(raw.support_invalidations)
      ? raw.support_invalidations.filter(isRecord).map((inv) => ({
          memory_id: asStr(inv.memory_id) ?? '',
          claim: typeof inv.claim === 'string' ? inv.claim : '',
          missing_premise_ids: Array.isArray(inv.missing_premise_ids)
            ? inv.missing_premise_ids.filter((x): x is string => typeof x === 'string')
            : [],
        }))
      : []
    return {
      state: 'present',
      revision: asNum(raw.revision) ?? 0,
      snapshot_sha256: asStr(raw.snapshot_sha256) ?? '',
      updated_at: asNum(raw.updated_at) ?? 0,
      facts,
      support_invalidations: supportInvalidations,
    }
  }
  return { state: 'read_error', read_error: 'unrecognized_ordinary_memory_discriminant' }
}

export function parseSourceBoundMemoryBranch(raw: unknown): SourceBoundMemoryBranch {
  if (!isRecord(raw)) return { state: 'read_error', read_error: 'invalid_source_bound_payload' }
  if (typeof raw.read_error === 'string' && raw.read_error.trim().length > 0) {
    return { state: 'read_error', read_error: raw.read_error }
  }
  if (raw.present === false) {
    return { state: 'absent' }
  }
  if (raw.present === true) {
    const facts = Array.isArray(raw.facts)
      ? raw.facts.filter(isRecord).map((f) => ({
          claim: typeof f.claim === 'string' ? f.claim : '',
          first_seen: asNum(f.first_seen) ?? 0,
          path: asStr(f.path) ?? '',
          sha256: asStr(f.sha256) ?? '',
        }))
      : []
    const invalidations = Array.isArray(raw.invalidations)
      ? raw.invalidations.filter(isRecord).map((inv) => ({
          source_path: asStr(inv.source_path) ?? '',
          invalidated_at: asNum(inv.invalidated_at) ?? 0,
          reason: asStr(inv.reason) ?? 'source_changed',
        }))
      : []
    return {
      state: 'present',
      revision: asNum(raw.revision) ?? 0,
      updated_at: asNum(raw.updated_at) ?? 0,
      facts,
      invalidations,
    }
  }
  return { state: 'read_error', read_error: 'unrecognized_source_bound_discriminant' }
}

export function decodeKeeperMemoryFacts(raw: unknown, keeper: string): KeeperMemoryFactsData {
  const rec = isRecord(raw) ? raw : {}
  return {
    keeper: asStr(rec.keeper) ?? keeper,
    ordinary: parseOrdinaryMemoryBranch(rec.ordinary),
    source_bound: parseSourceBoundMemoryBranch(rec.source_bound),
    events_unreadable_lines: asNum(rec.events_unreadable_lines) ?? 0,
    events_read_error: asStr(rec.events_read_error),
  }
}

export function fetchKeeperMemoryFactsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryFactsData, ApiError>> {
  return apiGet<KeeperMemoryFactsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-facts`,
    { signal, decode: (raw) => decodeKeeperMemoryFacts(raw, keeper) },
  )
}

function decodeKeeperMemoryCompaction(raw: unknown): KeeperMemoryOsInternalsData['compaction'] {
  if (!isRecord(raw) || typeof raw.present !== 'boolean') {
    throw new Error('Memory OS 응답의 compaction 상태가 올바르지 않습니다.')
  }
  const count = (field: string) => {
    const value = asSafeInt(raw[field])
    if (value === null || value < 0) {
      throw new Error(`Memory OS 응답의 compaction.${field} 값이 올바르지 않습니다.`)
    }
    return value
  }
  const nullableText = (field: string) => {
    const rawValue = raw[field]
    if (rawValue === null) return null
    const value = asStr(rawValue)
    if (value === null) {
      throw new Error(`Memory OS 응답의 compaction.${field} 값이 올바르지 않습니다.`)
    }
    return value
  }
  return {
    present: raw.present,
    epoch_count: count('epoch_count'),
    archived_turns_count: count('archived_turns_count'),
    anchor_bytes: count('anchor_bytes'),
    latest_epoch_id: raw.latest_epoch_id === null ? null : count('latest_epoch_id'),
    covers_through_turn: nullableText('covers_through_turn'),
    archived_epochs_through: raw.archived_epochs_through === null ? null : count('archived_epochs_through'),
    observations_count: count('observations_count'),
    read_error: nullableText('read_error'),
  }
}

export function fetchKeeperMemoryOsInternalsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryOsInternalsData, ApiError>> {
  return apiGet<KeeperMemoryOsInternalsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-os-internals`,
    {
      signal,
      decode: (raw) => {
        const rec = isRecord(raw) ? raw : {}
        const canon = isRecord(rec.canonical_turns) ? rec.canonical_turns : {}
        const dig = isRecord(rec.memory_digest) ? rec.memory_digest : {}
        const molt = isRecord(rec.librarian_molt) ? rec.librarian_molt : {}
        const availableActs = Array.isArray(molt.available_acts)
          ? molt.available_acts.map((a) => (typeof a === 'string' ? a : isRecord(a) ? (asStr(a.action) ?? JSON.stringify(a)) : String(a)))
          : []
        return {
          keeper: asStr(rec.keeper) ?? keeper,
          compaction: decodeKeeperMemoryCompaction(rec.compaction),
          canonical_turns: {
            present: canon.present === true,
            turn_count: asNum(canon.turn_count) ?? 0,
            latest_turn_id: asStr(canon.latest_turn_id),
            compaction_watermark_seq: asNum(canon.compaction_watermark_seq),
            compaction_watermark_epoch: asNum(canon.compaction_watermark_epoch),
            history_resets_count: asNum(canon.history_resets_count) ?? 0,
            read_error: asStr(canon.read_error),
          },
          memory_digest: {
            present: dig.present === true,
            revision: asNum(dig.revision),
            digest_sha256: asStr(dig.digest_sha256),
            bytes: asNum(dig.bytes) ?? 0,
            fact_count: asNum(dig.fact_count) ?? 0,
            derived_count: asNum(dig.derived_count) ?? 0,
          },
          librarian_molt: {
            writer_kind: asStr(molt.writer_kind) ?? 'unknown',
            writer_state: molt.writer_state ?? null,
            pending_molt: molt.pending_molt ?? null,
            available_acts: availableActs,
          },
        }
      },
    },
  )
}

export function fetchKeeperMemoryJournalApi(
  keeper: string,
  limit = 50,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryJournalData, ApiError>> {
  return apiGet<KeeperMemoryJournalData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-journal?activity=1&limit=${limit}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.entries) || !raw.entries.every(isRecord)) {
          throw new Error('메모리 저널 응답에 유효한 entries가 없습니다.')
        }
        const entries: KeeperMemoryJournalEntry[] = raw.entries.map((e) => {
          const source = isRecord(e.source) ? e.source : null
          const change = isRecord(e.change) ? e.change : null
          const asCount = (v: unknown): number =>
            Array.isArray(v) ? v.length : (asNum(v) ?? 0)
          return {
            structural_id: asStr(e.structural_id) ?? '',
            ok: e.ok === true,
            error: asStr(e.error) ?? undefined,
            recorded_at: asNum(e.recorded_at) ?? undefined,
            revision: asNum(e.revision) ?? undefined,
            source_kind: source ? (asStr(source.kind) ?? undefined) : undefined,
            added: change ? asCount(change.added) : undefined,
            removed: change ? asCount(change.removed) : undefined,
            retained: change ? (asNum(change.retained) ?? 0) : undefined,
            invalidated: change ? asCount(change.invalidated) : undefined,
          }
        })
        const actRaw = isRecord(raw.activity) ? raw.activity : null
        const activity = actRaw
          ? {
              events: Array.isArray(actRaw.events)
                ? actRaw.events.filter(isRecord).map((ev) => ({
                    identity: asStr(ev.identity) ?? '',
                    recorded_at: asNum(ev.recorded_at) ?? 0,
                    revision: asNum(ev.revision) ?? 0,
                    kind: asStr(ev.kind) ?? 'unknown',
                    reason: asStr(ev.reason),
                  }))
                : [],
              notes: Array.isArray(actRaw.notes)
                ? actRaw.notes.filter((n): n is string => typeof n === 'string')
                : [],
            }
          : null
        return {
          keeper: asStr(raw.keeper) ?? keeper,
          returned: asNum(raw.returned) ?? entries.length,
          undecodable_lines: asNum(raw.undecodable_lines) ?? 0,
          entries,
          activity,
        }
      },
    },
  )
}

export function postKeeperMemoryAct(keeper: string, payload: MemoryActPayload, signal?: AbortSignal) {
  return apiMutate<Record<string, unknown>>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/act`,
    payload,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true || raw.keeper !== keeper || raw.action !== payload.action) {
          throw new Error('메모리 복구 결과를 확인할 수 없습니다.')
        }
        return raw
      },
    },
  )
}

type MemoryRetractionReceipt = {
  readonly memoryId: string
  readonly outcome: 'retracted' | 'not_current'
}

export async function postKeeperMemoryRetractions(
  keeper: string,
  retractions: readonly { readonly memory_id: string; readonly reason: string }[],
  planId = `dashboard-retract-${randomUuid()}`,
  signal?: AbortSignal,
): Promise<Result<readonly MemoryRetractionReceipt[], ApiError & { readonly recovery?: RetractionRecovery }>> {
  const result = await apiMutate<readonly MemoryRetractionReceipt[]>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/retractions`,
    {
      plan_id: planId,
      retractions,
    },
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true || raw.keeper !== keeper || raw.plan_id !== planId
          || !Array.isArray(raw.retractions) || raw.retractions.length !== retractions.length) {
          throw new Error('메모리 철회 결과를 확인할 수 없습니다.')
        }
        return raw.retractions.map((row, index): MemoryRetractionReceipt => {
          if (!isRecord(row) || typeof row.memory_id !== 'string' || row.memory_id !== retractions[index]?.memory_id
            || (row.outcome !== 'retracted' && row.outcome !== 'not_current')) {
            throw new Error('메모리 철회 응답에 확인 가능한 결과가 없습니다.')
          }
          return { memoryId: row.memory_id, outcome: row.outcome }
        })
      },
    },
  )
  if (result.ok || retractions.length !== 1 || !retractions[0]) return result
  const recovery = readRetractionRecovery(result.error, keeper, planId, retractions[0].memory_id)
  if (!recovery) return result
  return err({ ...result.error, recovery, message: recoveryMessage(recovery), retryable: false })
}

// ── Portrait & Candle (V2Envelope + Flat /items + MCP purchase/equip) ────

function exactLedgerAmount(value: unknown): string | null {
  if (typeof value === 'string' && /^\d+$/.test(value)) return value
  if (typeof value === 'number' && Number.isSafeInteger(value) && value >= 0) return String(value)
  return null
}

function describeCandleEvent(event: Record<string, unknown>): string {
  const amount = exactLedgerAmount(event.amount_milli)
  switch (event.kind) {
    case 'purchased':
      return [asStr(event.item), amount === null ? '가격 미확인' : `${formatObserved(formatCandleMilli(amount))} C`,
        event.equipped === true ? '착용' : null].filter(Boolean).join(' · ')
    case 'equipped':
      return [asStr(event.slot), asStr(event.choice)].filter(Boolean).join(' · ')
    default:
      return asStr(event.item) ?? asStr(event.goal_id)
        ?? (amount === null ? asStr(event.reason) ?? '' : `${amount} mC`)
  }
}

export function fetchKeeperCandleLedgerApi(
  keeper: string,
  limit = 100,
  signal?: AbortSignal,
): Promise<Result<KeeperCandleLedgerData, ApiError>> {
  return apiGetV2<KeeperCandleLedgerData>(
    `/api/v1/candle/ledger?keeper=${encodeURIComponent(keeper)}&limit=${limit}`,
    {
      signal,
      decode: (raw) => {
        const rec = isRecord(raw) ? raw : {}
        const balanceError = asStr(rec.balance_error)
        const policy = isRecord(rec.policy) ? rec.policy : {}
        const halfLife = isRecord(policy.half_life) ? policy.half_life : {}
        const supply = isRecord(rec.supply) ? rec.supply : {}
        const strMilli = (v: unknown) =>
          typeof v === 'string' && v.trim() ? v.trim() : typeof v === 'number' ? String(Math.trunc(v)) : '0'
        const balances = Array.isArray(rec.balances) ? rec.balances.filter(isRecord) : []
        const balRaw = balances.find((b) => asStr(b.keeper) === keeper) ?? null
        const balance: CandleBalanceRow | null = balRaw && !balanceError
          ? {
              keeper: asStr(balRaw.keeper) ?? keeper,
              balance_milli: exactLedgerAmount(balRaw.balance_milli),
              decayed_milli: strMilli(balRaw.decayed_milli),
              last_event_unix: asNum(balRaw.last_event_unix),
              owned_items: Array.isArray(balRaw.owned_items)
                ? balRaw.owned_items.filter((x): x is string => typeof x === 'string')
                : [],
            }
          : null

        const recentEvents: CandleLedgerEventRow[] = Array.isArray(rec.recent_events)
          ? rec.recent_events.filter(isRecord).map((ev) => ({
              seq: asNum(ev.seq) ?? 0,
              at_unix: asNum(ev.at_unix) ?? 0,
              at_rfc3339: asStr(ev.at_rfc3339) ?? '',
              kind: asStr(ev.kind) ?? 'event',
              summary: describeCandleEvent(ev),
            }))
          : []

        const cfg = policy.configuration
        return {
          ledger_state: rec.ledger_state === 'present' ? 'present' : 'missing',
          total_events: asNum(rec.total_events) ?? 0,
          policy_configuration: cfg === 'enabled' ? 'enabled' : cfg === 'disabled' ? 'disabled' : 'off',
          disabled_reason: asStr(policy.disabled_reason),
          pricing_mode: asStr(policy.pricing_mode) ?? 'off',
          half_life_hours: asNum(halfLife.half_life_hours),
          balance_error: balanceError,
          supply: balanceError ? null : {
            issued_milli: strMilli(supply.issued_milli),
            burned_milli: strMilli(supply.burned_milli),
            circulating_milli: strMilli(supply.circulating_milli),
          },
          balance,
          recent_events: recentEvents,
        }
      },
    },
  )
}

export function fetchKeeperItemsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperItemsData, ApiError>> {
  return apiGet<KeeperItemsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/items`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.keeper !== keeper) throw new Error('Keeper 아이템 응답을 확인할 수 없습니다.')
        const status = raw.status
        if (status === 'off') return { status, portrait: readKeeperPortrait(raw.portrait) }
        if (status === 'disabled' && typeof raw.reason === 'string') {
          return { status, reason: raw.reason, portrait: readKeeperPortrait(raw.portrait) }
        }
        if (status !== 'ready' || !isKeeperEquipment(raw.equipment) || !Array.isArray(raw.owned_items)
          || !raw.owned_items.every((id): id is string => typeof id === 'string')
          || !Array.isArray(raw.catalog) || typeof raw.balance_milli !== 'string' || !/^\d+$/.test(raw.balance_milli)) {
          throw new Error('Keeper 지갑 응답을 확인할 수 없습니다.')
        }
        const catalog: KeeperCatalogItem[] = raw.catalog.map((item: unknown) => {
          if (!isRecord(item) || !isPortraitSlot(item.slot) || !isPortraitItem(item.slot, item.id)) throw new Error('알 수 없는 장신구입니다.')
          const { id, slot, price_status } = item
          if (price_status === 'unpriced') return { id, slot, price_status, price_milli: null }
          if (price_status === 'priced' && typeof item.price_milli === 'string' && /^\d+$/.test(item.price_milli)) {
            return { id, slot, price_status, price_milli: item.price_milli }
          }
          throw new Error('장신구 가격을 확인할 수 없습니다.')
        })
        return {
          status,
          equipment: raw.equipment,
          balance_milli: raw.balance_milli,
          owned_items: raw.owned_items,
          catalog,
        }
      },
    },
  )
}

// Note: `keeper_candle_purchase` and `keeper_candle_equip` are Keeper-autonomous
// tools guarded by server wallet policy (`lib/mcp_server_eio_execute.ml:510-519`);
// operators cannot spoof a Keeper wallet over HTTP/MCP. Portrait try-on uses
// `GET /api/v1/keepers/:name/portrait.png?size=256&preview=<item_id>`.

// ── Work & Sandbox ───────────────────────────────────────────────────────

const keepersApiLinkedTasksQuery = graphql`
  query KeepersApiLinkedTasksQuery {
    tasks {
      __typename
      ... on TasksSnapshot {
        backlog {
          todo
          claimed
          inProgress
          awaitingVerification
          done
          cancelled
        }
        currentTasks {
          id
          taskId
          title
          priority
          goalId
          lastTransitionAt
          lifecycle {
            __typename
            ... on TaskTodo {
              todo
            }
            ... on TaskClaimed {
              assignee
            }
            ... on TaskInProgress {
              assignee
            }
            ... on TaskAwaitingVerification {
              assignee
            }
            ... on TaskDone {
              assignee
            }
            ... on TaskCancelled {
              cancelledBy
            }
          }
        }
      }
      ... on TasksBacklogUnavailable {
        detail
      }
    }
  }
`

type RelayTasksResult = KeepersApiLinkedTasksQuery$data['tasks']
type RelayLinkedTask = Extract<RelayTasksResult, { readonly __typename: 'TasksSnapshot' }>['currentTasks'][number]
type RelayLinkedTaskLifecycle = RelayLinkedTask['lifecycle']

function mapLinkedTaskLifecycle(
  lifecycle: RelayLinkedTaskLifecycle,
): Result<{ readonly status: string; readonly assignee: string | null }, string> {
  if (lifecycle == null || typeof lifecycle !== 'object') {
    return err('작업 lifecycle 필드가 올바르지 않습니다.')
  }
  switch (lifecycle.__typename) {
    case 'TaskTodo':
      return ok({ status: 'Todo', assignee: null })
    case 'TaskClaimed':
      return ok({ status: 'Claimed', assignee: asStr(lifecycle.assignee) })
    case 'TaskInProgress':
      return ok({ status: 'InProgress', assignee: asStr(lifecycle.assignee) })
    case 'TaskAwaitingVerification':
      return ok({ status: 'AwaitingVerification', assignee: asStr(lifecycle.assignee) })
    case 'TaskDone':
      return ok({ status: 'Done', assignee: asStr(lifecycle.assignee) })
    case 'TaskCancelled':
      return ok({ status: 'Cancelled', assignee: null })
    default: {
      const _: '%other' = lifecycle.__typename
      return err(`알 수 없는 TaskLifecycle 분기입니다: ${String(_)}`)
    }
  }
}

export function decodeKeeperLinkedTasks(
  payload: RelayTasksResult,
  keeper: string,
): Result<KeeperLinkedTasksData, ApiError> {
  if (payload == null || typeof payload !== 'object') {
    return err(relayDecodeFailed('작업 목록 응답 형식이 올바르지 않습니다.'))
  }
  switch (payload.__typename) {
    case 'TasksSnapshot': {
      if (!Array.isArray(payload.currentTasks)) {
        return err(relayDecodeFailed('작업 목록 응답에 currentTasks가 없습니다.'))
      }
      const tasks: KeeperLinkedTasksData['tasks'][number][] = []
      for (const task of payload.currentTasks) {
        if (task == null || typeof task !== 'object') {
          return err(relayDecodeFailed('작업 항목 형식이 올바르지 않습니다.'))
        }
        const lifecycle = mapLinkedTaskLifecycle(task.lifecycle)
        if (!lifecycle.ok) return err(relayDecodeFailed(lifecycle.error))
        if (lifecycle.value.assignee !== keeper) continue
        const taskId = asStr(task.taskId)
        if (!taskId) continue
        tasks.push({
          id: taskId,
          title: typeof task.title === 'string' ? task.title : '',
          status: lifecycle.value.status,
          priority: asNum(task.priority) ?? 0,
          goal_id: asStr(task.goalId),
          updated_at: asStr(task.lastTransitionAt),
        })
      }
      const backlog = payload.backlog
      let total: number | null = null
      if (backlog != null && typeof backlog === 'object') {
        const counts = [
          asSafeInt(backlog.todo),
          asSafeInt(backlog.claimed),
          asSafeInt(backlog.inProgress),
          asSafeInt(backlog.awaitingVerification),
          asSafeInt(backlog.done),
          asSafeInt(backlog.cancelled),
        ]
        if (counts.every((n): n is number => n !== null && n >= 0)) {
          total = counts.reduce((sum, n) => sum + n, 0)
        }
      }
      const shown = payload.currentTasks.length
      return ok({
        tasks,
        workspaceScope: total !== null && shown >= 0 && total >= shown ? { total, shown } : null,
        retained: null,
      })
    }
    case 'TasksBacklogUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'tasks_backlog_unavailable',
        message: asStr(payload.detail) ?? '작업 백로그를 읽을 수 없습니다.',
        retryable: true,
      })
    default: {
      const _: '%other' = payload.__typename
      return err(relayDecodeFailed(`알 수 없는 TasksResult 분기입니다: ${String(_)}`))
    }
  }
}

export async function fetchKeeperLinkedTasksApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperLinkedTasksData, ApiError>> {
  const res = await fetchRelayQuery<KeepersApiLinkedTasksQuery>(
    keepersApiLinkedTasksQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  return decodeKeeperLinkedTasks(res.value.tasks, keeper)
}

function decodeKeeperOperatorNote(raw: unknown, keeper: string): KeeperOperatorNoteData {
  if (!isRecord(raw) || raw.keeper !== keeper || typeof raw.pending !== 'boolean'
    || !isRecord(raw.note) || typeof raw.note.text !== 'string') {
    throw new Error('운영자 노트 응답을 확인할 수 없습니다.')
  }
  return {
    keeper,
    pending: raw.pending,
    text: raw.note.text,
    created_by: asStr(raw.note.created_by) ?? '',
    created_at: asNum(raw.note.created_at) ?? 0,
    consumed_turn: asNum(raw.note.consumed_turn),
  }
}

export function fetchKeeperOperatorNoteApi(keeper: string, signal?: AbortSignal): Promise<Result<KeeperOperatorNoteData, ApiError>> {
  return apiGet<KeeperOperatorNoteData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/operator-note`,
    { signal, decode: (raw) => decodeKeeperOperatorNote(raw, keeper) },
  )
}

export function saveKeeperOperatorNoteApi(keeper: string, text: string, signal?: AbortSignal): Promise<Result<KeeperOperatorNoteData, ApiError>> {
  return apiMutate<KeeperOperatorNoteData>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/operator-note`,
    { text },
    { signal, decode: (raw) => decodeKeeperOperatorNote(raw, keeper) },
  )
}

export async function fetchKeeperSandboxApi(keeper: string, signal?: AbortSignal): Promise<Result<KeeperSandboxData | 'pending' | null, ApiError>> {
  const result = await apiGetV2<KeeperSandboxData>(
    `/api/v1/infra/sandboxes/${encodeURIComponent(keeper)}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.keeper !== keeper || !isRecord(raw.sandbox)) {
          throw new Error('Invalid sandbox observation for this Keeper')
        }
        const probe = isRecord(raw.probe_state) ? raw.probe_state : {}
        const sb = raw.sandbox
        return {
          keeper,
          probe_kind: asStr(probe.kind) ?? 'unknown',
          backend: asStr(sb.backend) ?? asStr(sb.kind) ?? asStr(sb.sandbox_profile) ?? 'observed',
          summary: sb,
        }
      },
    },
  )
  if (!result.ok && result.error.status === 503 && result.error.code === 'sandbox_probe_pending') {
    return ok('pending' as const)
  }
  if (!result.ok && result.error.status === 404 && result.error.code === 'sandbox_telemetry_missing') {
    return ok(null)
  }
  if (!result.ok && result.error.kind === 'forbidden') {
    return err({
      ...result.error,
      message: '이 Keeper의 샌드박스 상태는 소유자 또는 관리자만 조회할 수 있습니다 (403).',
    })
  }
  return result
}

// ── Schema Config CAS & Secrets / OAuth Identity (#36) ───────────────────

export interface KeeperAttachedToolsSnapshot {
  readonly providers: readonly KeeperAttachedProvider[]
  readonly callbackUrl: string | null
}

function decodeKeeperAttachedAccounts(raw: unknown): readonly KeeperAttachedAccount[] {
  if (!Array.isArray(raw)) return []
  return raw.filter(isRecord).flatMap((entry): KeeperAttachedAccount[] => {
    const account = asStr(entry.account)
    if (!account) return []
    const problem = asStr(entry.problem)
    if (problem) return [{ kind: 'unreadable', account, problem }]
    return typeof entry.tool_count === 'number' && Number.isInteger(entry.tool_count) && entry.tool_count >= 0
      ? [{ kind: 'held', account, toolCount: entry.tool_count }]
      : [{ kind: 'unreadable', account, problem: '도구 수를 읽지 못했습니다.' }]
  })
}

function decodeKeeperAttachedProviders(raw: unknown): readonly KeeperAttachedProvider[] {
  const list = isRecord(raw) && Array.isArray(raw.providers) ? raw.providers : []
  return list.filter(isRecord).map((p) => {
    const cb = isRecord(p.callback) ? p.callback : null
    return {
      provider: asStr(p.provider) ?? '',
      provider_label: asStr(p.provider_label) ?? asStr(p.provider) ?? '',
      keywords: Array.isArray(p.keywords)
        ? p.keywords.filter((x): x is string => typeof x === 'string')
        : undefined,
      attached: p.attached === true,
      enabled: typeof p.enabled === 'boolean' ? p.enabled : undefined,
      tools: Array.isArray(p.tools)
        ? p.tools.filter((x): x is string => typeof x === 'string')
        : undefined,
      accounts: decodeKeeperAttachedAccounts(p.accounts),
      accounts_problem: asStr(p.accounts_problem) ?? undefined,
      problem: asStr(p.problem) ?? undefined,
      switch_problem: asStr(p.switch_problem) ?? undefined,
      callback_url: cb ? (asStr(cb.url) ?? undefined) : undefined,
      callback_problem: cb ? (asStr(cb.problem) ?? undefined) : undefined,
      client_setup: decodeOAuthClientSetup(p.client_setup),
      several_accounts: p.several_accounts === true,
      apps: decodeProviderApps(p.apps),
      apps_problem: asStr(p.apps_problem) ?? undefined,
    }
  }).filter((p) => p.provider.length > 0)
}

export function fetchKeeperOAuthAttachedToolsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperAttachedToolsSnapshot, ApiError>> {
  return apiGet<KeeperAttachedToolsSnapshot>(
    `/api/v1/keepers/oauth/attached-tools?keeper=${encodeURIComponent(keeper)}`,
    {
      signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        const callback = isRecord(raw) && isRecord(raw.callback) ? raw.callback : null
        return {
          providers: decodeKeeperAttachedProviders(raw),
          callbackUrl: callback ? asStr(callback.url) : null,
        }
      },
    },
  )
}

export function mutateKeeperSecretApi(
  keeper: string,
  payload:
    | { readonly action: 'set_env'; readonly scope: 'keeper' | 'shared'; readonly name: string; readonly value: string }
    | { readonly action: 'delete_env'; readonly scope: 'keeper' | 'shared'; readonly name: string },
) {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/secrets`,
    payload,
  )
}
