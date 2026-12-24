/**
 * Shared Relay readers and exhaustive mappers for `Query.dashboardGate`.
 *
 * - `readDashboardGateQueue`: lightweight `DashboardGateQueueQuery` for Shell
 *   (`shell-state.ts`) reading only `approvalQueue`.
 * - `readDashboardGateSnapshot`: full `DashboardGateQuery($force, $limit, $windowMinutes)`
 *   backing `fetchDashboardGate` (`api/dashboard-gate.ts`) and Work Inbox
 *   (`workspaces/work/inbox-tab.ts`).
 *
 * All union and enum switches fail closed on `%other` / `%future added value`.
 * Both queries stay well within `GRAPHQL_GET_URL_LIMIT` (7,500B) so `apiGet`
 * reuses weak ETag / 304 responses and coalesces concurrent identical reads.
 */

import { graphql, readInlineData } from 'relay-runtime'
import type {
  DashboardGateApprovalQueuePhase,
  DashboardGateQueueQuery,
} from '../__generated__/DashboardGateQueueQuery.graphql'
import type {
  DashboardGateAuditReadStage,
  DashboardGateDecisionKind,
  DashboardGateDecisionSource,
  DashboardGatePreWorkerUnavailableCode,
  DashboardGateQuery,
} from '../__generated__/DashboardGateQuery.graphql'
import type {
  DashboardGateAdvisoryJudgment,
  DashboardGateReadSummaryStatus_status$data,
  DashboardGateReadSummaryStatus_status$key,
} from '../__generated__/DashboardGateReadSummaryStatus_status.graphql'
import type {
  DashboardGateExactAttemptQuarantineCause,
  DashboardGateExactAttemptStatus,
  DashboardGateReadExactAttempt_attempt$data,
  DashboardGateReadExactAttempt_attempt$key,
} from '../__generated__/DashboardGateReadExactAttempt_attempt.graphql'
import type {
  DashboardGateMode,
  DashboardGateReadModeStatus_mode$data,
  DashboardGateReadModeStatus_mode$key,
} from '../__generated__/DashboardGateReadModeStatus_mode.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { asNullableIsoTimestamp } from './board'
import type {
  ApprovalQueuePhase,
  DashboardGateResponse,
  GateDecisionSource,
  GateJudgeLane,
  GateJudgment,
  GateMode,
  GateModeStatus,
  HitlContextSummary,
  HitlSummaryStatus,
  KeeperApprovalContinuationChannel,
  KeeperApprovalOrigin,
  KeeperApprovalQueueItem,
  KeeperApprovalQueueRowViolation,
  KeeperApprovalQueueState,
  KeeperApprovalRule,
  KeeperApprovalRulesState,
  KeeperExactAttemptQuarantineCause,
  KeeperExactAttemptState,
  KeeperExactAttemptStatus,
  KeeperResolvedApprovalDecision,
  KeeperResolvedApprovalItem,
  KeeperResolvedApprovalPage,
  KeeperResolvedApprovalRowViolation,
  KeeperResolvedApprovalState,
  KeeperSummaryAttemptDisposition,
} from '../types/gate'

const dashboardGateReadSummaryStatusFragment = graphql`
  fragment DashboardGateReadSummaryStatus_status on DashboardGateSummaryStatus @inline {
    __typename
    ... on DashboardGateSummaryNotRequested {
      notRequested
    }
    ... on DashboardGateSummaryPending {
      pending
    }
    ... on DashboardGateSummaryAvailable {
      summary {
        summaryVersion
        generatedAt
        modelRunId
        contextSummary
        keyQuestions
        judgment
        rationale
      }
    }
    ... on DashboardGateSummaryFailed {
      reason
    }
  }
`

const dashboardGateReadExactAttemptFragment = graphql`
  fragment DashboardGateReadExactAttempt_attempt on DashboardGateExactAttempt @inline {
    __typename
    ... on DashboardGateExactAttemptUnbound {
      unbound
    }
    ... on DashboardGateExactAttemptBound {
      approvalId
      inputHash
      sequence
      slotId
      callId
      planFingerprint
      requestBodySha256
      status
      quarantineCause
    }
  }
`

const dashboardGateReadModeStatusFragment = graphql`
  fragment DashboardGateReadModeStatus_mode on DashboardGateModeStatus @inline {
    __typename
    ... on DashboardGateModeReady {
      mode
      configured
    }
    ... on DashboardGateModeUnavailable {
      mode
      configured
      readError
    }
    ... on DashboardGateModeInvalid {
      mode
      configured
      readError
    }
  }
`

const dashboardGateQueueQuery = graphql`
  query DashboardGateQueueQuery {
    dashboardGate {
      approvalQueue {
        __typename
        ... on DashboardGateApprovalQueueReady {
          items {
            approvalId
            keeperName
            toolName
            sequence
            requestedAt
            waitingSec
            phase
            waitsForPerson
            pushedToOperator
          }
        }
        ... on DashboardGateApprovalQueueUnavailable {
          code
          title
          operatorDetail
          severity
          icon
        }
      }
    }
  }
`

const dashboardGateQuery = graphql`
  query DashboardGateQuery($force: Boolean, $limit: Int, $windowMinutes: Int) {
    dashboardGate(force: $force, limit: $limit, windowMinutes: $windowMinutes) {
      generatedAt
      note
      approvalQueue {
        __typename
        ... on DashboardGateApprovalQueueReady {
          items {
            approvalId
            keeperName
            toolName
            inputHash
            sequence
            requestedAt
            waitingSec
            turnId
            taskId
            goalId
            origin {
              turnRef
              source {
                __typename
                ... on DashboardGateOriginAdmittedSources {
                  sources {
                    snapshotRef
                    admittedRevision
                    boardPostId
                  }
                }
                ... on DashboardGateOriginDirectOperation {
                  operationId
                }
                ... on DashboardGateOriginNoAdmittedSource {
                  noAdmittedSource
                }
              }
            }
            continuationChannel {
              __typename
              ... on DashboardGateChannelDashboard {
                dashboardThreadId
              }
              ... on DashboardGateChannelDiscord {
                guildId
                channelId
                parentChannelId
                threadId
                replyToMessageId
                userId
              }
              ... on DashboardGateChannelGate {
                channel
                workspaceId
                conversationId
                userId
              }
              ... on DashboardGateChannelImessage {
                chatIdentifier
                chatGuid
                userId
              }
              ... on DashboardGateChannelKeeper {
                keeperName
              }
              ... on DashboardGateChannelSlack {
                teamId
                channelId
                threadTs
                userId
                senderTeamId
                directMessagesTeamId
              }
              ... on DashboardGateChannelTelegram {
                botUserId
                chatId
                directMessagesTopicId
                messageThreadId
                telegramReplyToMessageId
                userId
              }
              ... on DashboardGateChannelUnrouted {
                reason
              }
            }
            inputJson
            inputMasked
            originalInputJson
            inputPreview
            summaryStatus {
              ...DashboardGateReadSummaryStatus_status
            }
            exactAttempt {
              ...DashboardGateReadExactAttempt_attempt
            }
            summaryAttemptDisposition {
              __typename
              ... on DashboardGateDispositionIdentityUnbound {
                operatorDetail
              }
              ... on DashboardGateDispositionInFlight {
                inFlight
              }
              ... on DashboardGateDispositionPersistenceUncertain {
                operatorDetail
              }
              ... on DashboardGateDispositionPreWorkerUnavailable {
                reasonCode
                operatorDetail
              }
              ... on DashboardGateDispositionReady {
                ready
              }
              ... on DashboardGateDispositionSettled {
                settled
              }
            }
            phase
            waitsForPerson
          }
        }
        ... on DashboardGateApprovalQueueUnavailable {
          code
          title
          operatorDetail
          severity
          icon
        }
      }
      recentResolved {
        __typename
        ... on DashboardGateRecentResolvedReady {
          items {
            approvalId
            event
            keeperName
            toolName
            heldTool
            decision
            decisionKind
            decisionReason
            resolvedAt
            turnId
            taskId
            goalId
            actor
            decisionSource
            summaryStatus {
              ...DashboardGateReadSummaryStatus_status
            }
            exactAttempt {
              ...DashboardGateReadExactAttempt_attempt
            }
          }
          page {
            returned
            matched
            limit
            windowMinutes
            truncated
            scanExhausted
          }
        }
        ... on DashboardGateRecentResolvedUnavailable {
          stage
          error
        }
      }
      approvalRules {
        __typename
        ... on DashboardGateApprovalRulesReady {
          rules {
            ruleId
            keeperName
            toolName
            requestFingerprint
            createdAt
            createdBy
            sourceApprovalId
            expiresAt
          }
        }
        ... on DashboardGateApprovalRulesUnavailable {
          error
        }
      }
      hitl {
        gateMode {
          ...DashboardGateReadModeStatus_mode
        }
        externalGateMode {
          ...DashboardGateReadModeStatus_mode
        }
        judgeLane {
          __typename
          ... on DashboardGateJudgeLaneAvailable {
            laneId
            slots
          }
          ... on DashboardGateJudgeLaneUnavailable {
            laneId
            reason
          }
        }
      }
    }
  }
`

const CURRENT_HITL_CONTEXT_SUMMARY_VERSION = 2
const SHA256_RE = /^[0-9a-f]{64}$/
const TURN_REF_RE = /^.+#-?(0|[1-9][0-9]*)$/
const OPERATION_ID_RE = /^[A-Za-z0-9_.-]{1,128}$/
const NON_NEGATIVE_INT_RE = /^(0|[1-9][0-9]*)$/
const MAX_INT64 = 9223372036854775807n
const IDENTITY_UNBOUND_DETAIL =
  'Exact-output terminalization stopped before an attempt identity was bound.'
const PERSISTENCE_UNCERTAIN_DETAIL =
  'Exact-output terminalization durability is not confirmed.'

function asNonEmptyString(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asFiniteNumber(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

function asSafeInt(value: unknown): number | null {
  return typeof value === 'number' && Number.isSafeInteger(value) ? value : null
}

function exactAttemptQuarantineSummaryReason(cause: KeeperExactAttemptQuarantineCause): string {
  return `Auto Judge exact attempt quarantined: ${cause}`
}

export function mapRelayApprovalQueuePhase(
  phase: DashboardGateApprovalQueuePhase,
): ApprovalQueuePhase | null {
  switch (phase) {
    case 'QUEUED':
      return 'queued'
    case 'JUDGING':
      return 'judging'
    case 'HUMAN_REQUIRED':
      return 'human_required'
    case 'BLOCKED':
      return 'blocked'
    default: {
      const unnamed: '%future added value' = phase
      void unnamed
      return null
    }
  }
}

export function mapRelayGateMode(mode: DashboardGateMode): GateMode | null {
  switch (mode) {
    case 'MANUAL':
      return 'manual'
    case 'AUTO_JUDGE':
      return 'auto_judge'
    case 'ALWAYS_ALLOW':
      return 'always_allow'
    default: {
      const unnamed: '%future added value' = mode
      void unnamed
      return null
    }
  }
}

export function mapRelayAdvisoryJudgment(
  judgment: DashboardGateAdvisoryJudgment,
): GateJudgment | null {
  switch (judgment) {
    case 'APPROVE':
      return 'approve'
    case 'DENY':
      return 'deny'
    case 'REQUIRE_HUMAN':
      return 'require_human'
    default: {
      const unnamed: '%future added value' = judgment
      void unnamed
      return null
    }
  }
}

export function mapRelayExactAttemptStatus(
  status: DashboardGateExactAttemptStatus,
): KeeperExactAttemptStatus | null {
  switch (status) {
    case 'DISPATCH_UNCERTAIN':
      return 'dispatch_uncertain'
    case 'RELEASED_BEFORE_DISPATCH':
      return 'released_before_dispatch'
    case 'RELEASED_RECOVERY_REQUIRED':
      return 'released_recovery_required'
    case 'QUARANTINED':
      return 'quarantined'
    case 'RESTART_QUARANTINED':
      return 'restart_quarantined'
    case 'COMPLETED':
      return 'completed'
    default: {
      const unnamed: '%future added value' = status
      void unnamed
      return null
    }
  }
}

export function mapRelayQuarantineCause(
  cause: DashboardGateExactAttemptQuarantineCause,
): KeeperExactAttemptQuarantineCause | null {
  switch (cause) {
    case 'FLOW_EXECUTION_FAILED':
      return 'flow_execution_failed'
    case 'CANCELLATION':
      return 'cancellation'
    case 'ATTEMPT_REPLAY':
      return 'attempt_replay'
    case 'DOMAIN_INVALID_OUTPUT':
      return 'domain_invalid_output'
    case 'TERMINAL_PERSISTENCE_FAILURE':
      return 'terminal_persistence_failure'
    default: {
      const unnamed: '%future added value' = cause
      void unnamed
      return null
    }
  }
}

export function mapRelayPreWorkerUnavailableCode(
  code: DashboardGatePreWorkerUnavailableCode,
): 'auto_judge_unavailable' | 'mode_state_invalid' | 'start_reserved' | null {
  switch (code) {
    case 'AUTO_JUDGE_UNAVAILABLE':
      return 'auto_judge_unavailable'
    case 'MODE_STATE_INVALID':
      return 'mode_state_invalid'
    case 'START_RESERVED':
      return 'start_reserved'
    default: {
      const unnamed: '%future added value' = code
      void unnamed
      return null
    }
  }
}

export function mapRelayDecisionKind(
  kind: DashboardGateDecisionKind,
): KeeperResolvedApprovalDecision | null {
  switch (kind) {
    case 'APPROVE':
      return 'approve'
    case 'REJECT':
      return 'reject'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

export function mapRelayDecisionSource(
  source: DashboardGateDecisionSource,
): GateDecisionSource | null {
  switch (source) {
    case 'ALWAYS_ALLOWED':
      return 'always_allowed'
    case 'AUTO_JUDGE':
      return 'auto_judge'
    case 'HUMAN_OPERATOR':
      return 'human_operator'
    default: {
      const unnamed: '%future added value' = source
      void unnamed
      return null
    }
  }
}

export function mapRelayAuditReadStage(
  stage: DashboardGateAuditReadStage,
): 'list_recent_resolved' | 'read_recent' | null {
  switch (stage) {
    case 'LIST_RECENT_RESOLVED':
      return 'list_recent_resolved'
    case 'READ_RECENT':
      return 'read_recent'
    default: {
      const unnamed: '%future added value' = stage
      void unnamed
      return null
    }
  }
}

export function readRelaySummaryStatusData(
  ref: DashboardGateReadSummaryStatus_status$key,
): DashboardGateReadSummaryStatus_status$data {
  return readInlineData(dashboardGateReadSummaryStatusFragment, ref)
}

export function readRelayExactAttemptData(
  ref: DashboardGateReadExactAttempt_attempt$key,
): DashboardGateReadExactAttempt_attempt$data {
  return readInlineData(dashboardGateReadExactAttemptFragment, ref)
}

export function readRelayModeStatusData(
  ref: DashboardGateReadModeStatus_mode$key,
): DashboardGateReadModeStatus_mode$data {
  return readInlineData(dashboardGateReadModeStatusFragment, ref)
}

export function mapRelaySummaryStatus(
  raw: DashboardGateReadSummaryStatus_status$data | null | undefined,
): HitlSummaryStatus | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'DashboardGateSummaryNotRequested':
      return { status: 'not_requested' }
    case 'DashboardGateSummaryPending':
      return { status: 'pending' }
    case 'DashboardGateSummaryAvailable': {
      const s = raw.summary
      if (!s) return null
      const summaryVersion = asSafeInt(s.summaryVersion)
      const generatedAt = asNullableIsoTimestamp(s.generatedAt)
      const modelRunId = asNonEmptyString(s.modelRunId)
      const contextSummary = asNonEmptyString(s.contextSummary)
      const judgment = mapRelayAdvisoryJudgment(s.judgment)
      const keyQuestions =
        Array.isArray(s.keyQuestions as unknown)
        && s.keyQuestions.every((value) => typeof value === 'string')
          ? [...s.keyQuestions]
          : null
      const rationale = typeof s.rationale === 'string' ? s.rationale.trim() : null
      if (
        summaryVersion !== CURRENT_HITL_CONTEXT_SUMMARY_VERSION
        || generatedAt === null
        || !modelRunId
        || !contextSummary
        || !judgment
        || keyQuestions === null
        || rationale === null
      ) {
        return null
      }
      const summary: HitlContextSummary = {
        summary_version: summaryVersion,
        generated_at: generatedAt,
        model_run_id: modelRunId,
        context_summary: contextSummary,
        key_questions: keyQuestions,
        judgment,
        rationale,
      }
      return { status: 'available', summary }
    }
    case 'DashboardGateSummaryFailed': {
      const reason = asNonEmptyString(raw.reason)
      return reason ? { status: 'failed', reason } : null
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

export function mapRelayExactAttempt(
  raw: DashboardGateReadExactAttempt_attempt$data | null | undefined,
): KeeperExactAttemptState | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'DashboardGateExactAttemptUnbound':
      return { state: 'unbound' }
    case 'DashboardGateExactAttemptBound': {
      const approvalId = asNonEmptyString(raw.approvalId)
      const inputHash = asNonEmptyString(raw.inputHash)
      const sequence = asSafeInt(raw.sequence)
      const slotId = asNonEmptyString(raw.slotId)
      const callId = asNonEmptyString(raw.callId)
      const planFingerprint = asNonEmptyString(raw.planFingerprint)
      const requestBodySha256 = asNonEmptyString(raw.requestBodySha256)
      const status = mapRelayExactAttemptStatus(raw.status)
      const quarantineCause =
        raw.quarantineCause == null ? null : mapRelayQuarantineCause(raw.quarantineCause)
      if (
        !approvalId
        || !inputHash
        || !SHA256_RE.test(inputHash)
        || sequence === null
        || sequence <= 0
        || !slotId
        || !callId
        || !planFingerprint
        || !requestBodySha256
        || !SHA256_RE.test(requestBodySha256)
        || !status
        || (status === 'quarantined' ? quarantineCause === null : raw.quarantineCause != null)
      ) {
        return null
      }
      return {
        state: 'bound',
        approval_id: approvalId,
        input_hash: inputHash,
        sequence,
        slot_id: slotId,
        call_id: callId,
        plan_fingerprint: planFingerprint,
        request_body_sha256: requestBodySha256,
        status,
        quarantine_cause: quarantineCause,
      }
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

type RelayPendingItem = Extract<
  DashboardGateQuery['response']['dashboardGate']['approvalQueue'],
  { readonly __typename: 'DashboardGateApprovalQueueReady' }
>['items'][number]

export function mapRelaySummaryAttemptDisposition(
  raw: RelayPendingItem['summaryAttemptDisposition'] | null | undefined,
): KeeperSummaryAttemptDisposition | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'DashboardGateDispositionReady':
      return { code: 'ready' }
    case 'DashboardGateDispositionInFlight':
      return { code: 'in_flight' }
    case 'DashboardGateDispositionSettled':
      return { code: 'settled' }
    case 'DashboardGateDispositionIdentityUnbound': {
      const detail = asNonEmptyString(raw.operatorDetail)
      return detail === IDENTITY_UNBOUND_DETAIL
        ? { code: 'identity_unbound', operator_detail: detail }
        : null
    }
    case 'DashboardGateDispositionPersistenceUncertain': {
      const detail = asNonEmptyString(raw.operatorDetail)
      return detail === PERSISTENCE_UNCERTAIN_DETAIL
        ? { code: 'persistence_uncertain', operator_detail: detail }
        : null
    }
    case 'DashboardGateDispositionPreWorkerUnavailable': {
      const reasonCode = mapRelayPreWorkerUnavailableCode(raw.reasonCode)
      const detail = typeof raw.operatorDetail === 'string' ? raw.operatorDetail : ''
      if (!reasonCode || detail.length === 0 || detail.trim() !== detail) return null
      return {
        code: 'pre_worker_unavailable',
        reason_code: reasonCode,
        operator_detail: detail,
      }
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

function mapRelayApprovalOrigin(
  raw: RelayPendingItem['origin'] | null | undefined,
): KeeperApprovalOrigin | null {
  if (!raw || !raw.source) return null
  const source = raw.source
  switch (source.__typename) {
    case 'DashboardGateOriginNoAdmittedSource':
      return raw.turnRef === null ? { source: { kind: 'no_admitted_source' }, turn_ref: null } : null
    case 'DashboardGateOriginDirectOperation': {
      const turnRef = asNonEmptyString(raw.turnRef)
      const opId = typeof source.operationId === 'string' ? source.operationId : ''
      if (
        !turnRef
        || !TURN_REF_RE.test(turnRef)
        || !OPERATION_ID_RE.test(opId)
        || opId === '.'
        || opId === '..'
      ) {
        return null
      }
      return { source: { kind: 'direct_operation', operation_id: opId }, turn_ref: turnRef }
    }
    case 'DashboardGateOriginAdmittedSources': {
      const turnRef = asNonEmptyString(raw.turnRef)
      if (!turnRef || !TURN_REF_RE.test(turnRef)) return null
      if (!Array.isArray(source.sources as unknown) || source.sources.length === 0) return null
      const seen = new Set<string>()
      const sources: Extract<KeeperApprovalOrigin['source'], { kind: 'admitted_sources' }>['sources'] = []
      for (const item of source.sources) {
        if (
          !item
          || typeof item.snapshotRef !== 'string'
          || !SHA256_RE.test(item.snapshotRef)
          || typeof item.admittedRevision !== 'string'
          || !NON_NEGATIVE_INT_RE.test(item.admittedRevision)
          || BigInt(item.admittedRevision) > MAX_INT64
          || (item.boardPostId !== null
            && (typeof item.boardPostId !== 'string'
              || item.boardPostId.trim() === ''
              || item.boardPostId.trim() !== item.boardPostId))
        ) {
          return null
        }
        const key = `${item.snapshotRef}@${item.admittedRevision}`
        if (seen.has(key)) return null
        seen.add(key)
        sources.push({
          snapshot_ref: item.snapshotRef,
          admitted_revision: item.admittedRevision,
          board_post_id: item.boardPostId,
        })
      }
      return { source: { kind: 'admitted_sources', sources }, turn_ref: turnRef }
    }
    default: {
      const unnamed: '%other' = source.__typename
      void unnamed
      return null
    }
  }
}

function optionalNonBlank(value: string | null | undefined): string | undefined | null {
  if (value === null || value === undefined) return undefined
  return typeof value === 'string' && value.trim() !== '' ? value : null
}

function mapRelayContinuationChannel(
  raw: RelayPendingItem['continuationChannel'] | null | undefined,
): KeeperApprovalContinuationChannel | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'DashboardGateChannelDashboard': {
      const threadId = asNonEmptyString(raw.dashboardThreadId)
      return threadId ? { kind: 'dashboard', thread_id: raw.dashboardThreadId } : null
    }
    case 'DashboardGateChannelKeeper': {
      const keeperName = asNonEmptyString(raw.keeperName)
      return keeperName ? { kind: 'keeper', keeper_name: raw.keeperName } : null
    }
    case 'DashboardGateChannelUnrouted': {
      const reason = asNonEmptyString(raw.reason)
      return reason ? { kind: 'unrouted', reason: raw.reason } : null
    }
    case 'DashboardGateChannelDiscord': {
      const channelId = asNonEmptyString(raw.channelId)
      const userId = asNonEmptyString(raw.userId)
      const guildId = optionalNonBlank(raw.guildId)
      const parentChannelId = optionalNonBlank(raw.parentChannelId)
      const threadId = optionalNonBlank(raw.threadId)
      const replyToMessageId = optionalNonBlank(raw.replyToMessageId)
      if (
        !channelId
        || !userId
        || guildId === null
        || parentChannelId === null
        || threadId === null
        || replyToMessageId === null
      ) {
        return null
      }
      return {
        kind: 'discord',
        channel_id: raw.channelId,
        user_id: raw.userId,
        ...(guildId !== undefined ? { guild_id: guildId } : {}),
        ...(parentChannelId !== undefined ? { parent_channel_id: parentChannelId } : {}),
        ...(threadId !== undefined ? { thread_id: threadId } : {}),
        ...(replyToMessageId !== undefined ? { reply_to_message_id: replyToMessageId } : {}),
      }
    }
    case 'DashboardGateChannelSlack': {
      const channelId = asNonEmptyString(raw.channelId)
      const userId = asNonEmptyString(raw.userId)
      const teamId = optionalNonBlank(raw.teamId)
      const threadTs = optionalNonBlank(raw.threadTs)
      const directMessagesTeamId = optionalNonBlank(raw.directMessagesTeamId)
      const senderTeamId = optionalNonBlank(raw.senderTeamId)
      if (
        !channelId
        || !userId
        || teamId === null
        || threadTs === null
        || directMessagesTeamId === null
        || senderTeamId === null
      ) {
        return null
      }
      return {
        kind: 'slack',
        channel_id: raw.channelId,
        user_id: raw.userId,
        ...(teamId !== undefined ? { team_id: teamId } : {}),
        ...(threadTs !== undefined ? { thread_ts: threadTs } : {}),
        ...(directMessagesTeamId !== undefined
          ? { direct_messages_team_id: directMessagesTeamId }
          : {}),
        ...(senderTeamId !== undefined ? { sender_team_id: senderTeamId } : {}),
      }
    }
    case 'DashboardGateChannelTelegram': {
      const botUserId = asNonEmptyString(raw.botUserId)
      const chatId = asNonEmptyString(raw.chatId)
      const userId = asNonEmptyString(raw.userId)
      const topicId = optionalNonBlank(raw.directMessagesTopicId)
      const messageThreadId =
        raw.messageThreadId == null ? undefined : asSafeInt(raw.messageThreadId)
      const replyToMessageId =
        raw.telegramReplyToMessageId == null ? undefined : asSafeInt(raw.telegramReplyToMessageId)
      if (
        !botUserId
        || !chatId
        || !userId
        || topicId === null
        || messageThreadId === null
        || replyToMessageId === null
      ) {
        return null
      }
      return {
        kind: 'telegram',
        bot_user_id: raw.botUserId,
        chat_id: raw.chatId,
        user_id: raw.userId,
        ...(topicId !== undefined ? { direct_messages_topic_id: topicId } : {}),
        ...(messageThreadId !== undefined ? { message_thread_id: messageThreadId } : {}),
        ...(replyToMessageId !== undefined ? { reply_to_message_id: replyToMessageId } : {}),
      }
    }
    case 'DashboardGateChannelImessage': {
      const chatIdentifier = asNonEmptyString(raw.chatIdentifier)
      const userId = asNonEmptyString(raw.userId)
      const chatGuid = optionalNonBlank(raw.chatGuid)
      if (!chatIdentifier || !userId || chatGuid === null) return null
      return {
        kind: 'imessage',
        chat_identifier: raw.chatIdentifier,
        user_id: raw.userId,
        ...(chatGuid !== undefined ? { chat_guid: chatGuid } : {}),
      }
    }
    case 'DashboardGateChannelGate': {
      const channel = asNonEmptyString(raw.channel)
      const userId = asNonEmptyString(raw.userId)
      const workspaceId = optionalNonBlank(raw.workspaceId)
      const conversationId = optionalNonBlank(raw.conversationId)
      if (!channel || !userId || workspaceId === null || conversationId === null) return null
      return {
        kind: 'gate',
        channel: raw.channel,
        user_id: raw.userId,
        ...(workspaceId !== undefined ? { workspace_id: workspaceId } : {}),
        ...(conversationId !== undefined ? { conversation_id: conversationId } : {}),
      }
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

function isValidDispositionPair(
  disposition: KeeperSummaryAttemptDisposition,
  exactAttempt: KeeperExactAttemptState,
  summaryStatus: HitlSummaryStatus,
): boolean {
  switch (disposition.code) {
    case 'ready':
      return (
        exactAttempt.state === 'unbound'
        && (summaryStatus.status === 'not_requested' || summaryStatus.status === 'pending')
      )
    case 'identity_unbound':
      return exactAttempt.state === 'unbound' && summaryStatus.status === 'pending'
    case 'pre_worker_unavailable':
      return (
        exactAttempt.state === 'unbound'
        && (summaryStatus.status === 'not_requested' || summaryStatus.status === 'pending')
      )
    case 'in_flight':
      return (
        exactAttempt.state === 'bound'
        && summaryStatus.status === 'pending'
        && (exactAttempt.status === 'dispatch_uncertain'
          || exactAttempt.status === 'released_before_dispatch')
      )
    case 'settled':
      return (
        exactAttempt.state === 'bound'
        && ((exactAttempt.status === 'completed' && summaryStatus.status === 'available')
          || (exactAttempt.status === 'quarantined'
            && exactAttempt.quarantine_cause !== null
            && summaryStatus.status === 'failed'
            && summaryStatus.reason
              === exactAttemptQuarantineSummaryReason(exactAttempt.quarantine_cause)))
      )
    case 'persistence_uncertain':
      if (exactAttempt.state === 'unbound') return summaryStatus.status === 'pending'
      if (exactAttempt.status === 'completed') return summaryStatus.status === 'available'
      if (exactAttempt.status === 'quarantined') {
        return (
          exactAttempt.quarantine_cause !== null
          && summaryStatus.status === 'failed'
          && summaryStatus.reason
            === exactAttemptQuarantineSummaryReason(exactAttempt.quarantine_cause)
        )
      }
      return (
        summaryStatus.status === 'pending'
        && (exactAttempt.status === 'dispatch_uncertain'
          || exactAttempt.status === 'released_before_dispatch'
          || exactAttempt.status === 'released_recovery_required'
          || exactAttempt.status === 'restart_quarantined')
      )
    default: {
      const _never: never = disposition
      return _never
    }
  }
}

function mapRelayPendingApprovalItem(item: RelayPendingItem): KeeperApprovalQueueItem | null {
  if (!item) return null
  const origin = mapRelayApprovalOrigin(item.origin)
  const continuationChannel = mapRelayContinuationChannel(item.continuationChannel)
  if (origin === null || continuationChannel === null) return null

  const id = asNonEmptyString(item.approvalId)
  const keeperName = asNonEmptyString(item.keeperName)
  const toolName = asNonEmptyString(item.toolName)
  const inputHash = asNonEmptyString(item.inputHash)
  const sequence = asSafeInt(item.sequence)
  if (
    !id
    || !keeperName
    || !toolName
    || !inputHash
    || !SHA256_RE.test(inputHash)
    || sequence === null
    || sequence <= 0
  ) {
    return null
  }

  const phase = mapRelayApprovalQueuePhase(item.phase)
  if (!phase) return null
  const summaryStatus = mapRelaySummaryStatus(readRelaySummaryStatusData(item.summaryStatus))
  const exactAttempt = mapRelayExactAttempt(readRelayExactAttemptData(item.exactAttempt))
  const disposition = mapRelaySummaryAttemptDisposition(item.summaryAttemptDisposition)
  if (!summaryStatus || !exactAttempt || !disposition) return null

  if (
    exactAttempt.state === 'bound'
    && (exactAttempt.approval_id !== id
      || exactAttempt.input_hash !== inputHash
      || exactAttempt.sequence !== sequence)
  ) {
    return null
  }
  if (!isValidDispositionPair(disposition, exactAttempt, summaryStatus)) return null

  let parsedInput: unknown
  if (typeof item.inputJson !== 'string') return null
  try {
    parsedInput = JSON.parse(item.inputJson)
  } catch {
    return null
  }

  const requestedAt = asNullableIsoTimestamp(asFiniteNumber(item.requestedAt))
  if (requestedAt === null) return null
  const waitingSec = asFiniteNumber(item.waitingSec)
  const turnId = item.turnId == null ? null : asSafeInt(item.turnId)
  if (item.turnId != null && turnId === null) return null

  return {
    origin,
    continuation_channel: continuationChannel,
    id,
    keeper_name: keeperName,
    tool_name: toolName,
    input_hash: inputHash,
    sequence,
    requested_at: requestedAt,
    waiting_s: waitingSec ?? undefined,
    turn_id: turnId,
    task_id: asNonEmptyString(item.taskId),
    goal_id: asNonEmptyString(item.goalId),
    input: parsedInput,
    input_preview: asNonEmptyString(item.inputPreview),
    input_masked: item.inputMasked,
    phase,
    summary_status: summaryStatus,
    exact_attempt: exactAttempt,
    summary_attempt_disposition: disposition,
  }
}

type RelayResolvedItem = Extract<
  DashboardGateQuery['response']['dashboardGate']['recentResolved'],
  { readonly __typename: 'DashboardGateRecentResolvedReady' }
>['items'][number]

function mapRelayResolvedApprovalItem(item: RelayResolvedItem): KeeperResolvedApprovalItem | null {
  if (!item) return null
  const id = asNonEmptyString(item.approvalId)
  const keeperName = asNonEmptyString(item.keeperName)
  const toolName = asNonEmptyString(item.toolName)
  const decisionRaw = asNonEmptyString(item.decision)
  const decision = mapRelayDecisionKind(item.decisionKind)
  const decisionReason =
    item.decisionReason === null
      ? null
      : typeof item.decisionReason === 'string' && item.decisionReason.trim() !== ''
        ? item.decisionReason.trim()
        : undefined
  const resolvedAt =
    typeof item.resolvedAt === 'number' && Number.isFinite(item.resolvedAt) && item.resolvedAt >= 0
      ? asNullableIsoTimestamp(item.resolvedAt)
      : null
  const turnId = item.turnId == null ? null : asSafeInt(item.turnId)
  const taskId = item.taskId == null ? null : asNonEmptyString(item.taskId)
  const goalId = item.goalId == null ? null : asNonEmptyString(item.goalId)
  const actor =
    item.actor === null
      ? null
      : typeof item.actor === 'string' && item.actor.trim() !== ''
        ? item.actor.trim()
        : undefined
  const decisionSource = mapRelayDecisionSource(item.decisionSource)
  const summaryStatus = mapRelaySummaryStatus(readRelaySummaryStatusData(item.summaryStatus))
  const exactAttempt = mapRelayExactAttempt(readRelayExactAttemptData(item.exactAttempt))

  if (
    item.event !== 'resolved'
    || !id
    || !keeperName
    || !toolName
    || !decisionRaw
    || !decision
    || decisionReason === undefined
    || (decision === 'approve' && decisionReason !== null)
    || (decision === 'reject' && decisionReason === null)
    || resolvedAt === null
    || (turnId !== null && turnId < 0)
    || (item.turnId != null && turnId === null)
    || (item.taskId != null && !taskId)
    || (item.goalId != null && !goalId)
    || actor === undefined
    || !decisionSource
    || summaryStatus === null
    || exactAttempt === null
  ) {
    return null
  }
  return {
    id,
    keeper_name: keeperName,
    tool_name: toolName,
    decision,
    decision_raw: decisionRaw,
    decision_reason: decisionReason,
    resolved_at: resolvedAt,
    turn_id: turnId,
    task_id: taskId,
    goal_id: goalId,
    actor,
    decision_source: decisionSource,
    summary_status: summaryStatus,
    exact_attempt: exactAttempt,
  }
}

type RelayApprovalRule = Extract<
  DashboardGateQuery['response']['dashboardGate']['approvalRules'],
  { readonly __typename: 'DashboardGateApprovalRulesReady' }
>['rules'][number]

function mapRelayApprovalRuleStrict(rule: RelayApprovalRule): KeeperApprovalRule | null {
  const id = asNonEmptyString(rule.ruleId)
  const keeperName = asNonEmptyString(rule.keeperName)
  const toolName = asNonEmptyString(rule.toolName)
  const requestFingerprint = typeof rule.requestFingerprint === 'string' ? rule.requestFingerprint : ''
  const createdAt = typeof rule.createdAt === 'number' ? rule.createdAt : Number.NaN
  const createdBy =
    typeof rule.createdBy === 'string' && rule.createdBy.trim() !== '' ? rule.createdBy : undefined
  const sourceApprovalId =
    typeof rule.sourceApprovalId === 'string' && rule.sourceApprovalId.trim() !== ''
      ? rule.sourceApprovalId
      : undefined
  const expiresAt =
    rule.expiresAt === null
      ? null
      : typeof rule.expiresAt === 'number' && Number.isFinite(rule.expiresAt)
        ? rule.expiresAt
        : undefined
  if (
    !id
    || !keeperName
    || !toolName
    || !SHA256_RE.test(requestFingerprint)
    || !Number.isFinite(createdAt)
    || createdAt < 0
    || createdBy === undefined
    || sourceApprovalId === undefined
    || expiresAt === undefined
    || (expiresAt !== null && expiresAt <= createdAt)
  ) {
    return null
  }
  return {
    id,
    keeper_name: keeperName,
    tool_name: toolName,
    request_fingerprint: requestFingerprint,
    created_at: createdAt,
    created_by: createdBy,
    source_approval_id: sourceApprovalId,
    expires_at: expiresAt,
  }
}

function mapRelayModeStatusStrict(
  label: string,
  raw: DashboardGateReadModeStatus_mode$data | null | undefined,
): Result<GateModeStatus, string> {
  if (!raw) return err(`${label} is not an object`)
  switch (raw.__typename) {
    case 'DashboardGateModeReady': {
      const mode = mapRelayGateMode(raw.mode)
      if (!mode || typeof raw.configured !== 'boolean') {
        return err(`${label} has an invalid mode or configured flag`)
      }
      return ok({ mode, configured: raw.configured, state: 'ready' })
    }
    case 'DashboardGateModeUnavailable': {
      const mode = mapRelayGateMode(raw.mode)
      const readError = typeof raw.readError === 'string' && raw.readError.trim() !== ''
        ? raw.readError
        : null
      if (mode !== 'auto_judge' || typeof raw.configured !== 'boolean' || readError === null) {
        return err(`${label} is not a current closed variant`)
      }
      return ok({ mode: 'auto_judge', configured: raw.configured, state: 'unavailable', read_error: readError })
    }
    case 'DashboardGateModeInvalid': {
      const mode = mapRelayGateMode(raw.mode)
      const readError = typeof raw.readError === 'string' && raw.readError.trim() !== ''
        ? raw.readError
        : null
      if (mode !== 'manual' || raw.configured !== true || readError === null) {
        return err(`${label} is not a current closed variant`)
      }
      return ok({ mode: 'manual', configured: true, state: 'invalid', read_error: readError })
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return err(`${label} is not a current closed variant`)
    }
  }
}

export function mapRelayJudgeLaneStrict(
  raw: DashboardGateQuery['response']['dashboardGate']['hitl']['judgeLane'] | null | undefined,
): Result<GateJudgeLane, string> {
  if (!raw) return err('hitl.judge_lane is not an object')
  switch (raw.__typename) {
    case 'DashboardGateJudgeLaneAvailable': {
      const laneId = asNonEmptyString(raw.laneId)
      if (!laneId) return err('hitl.judge_lane.lane_id is invalid')
      if (!Array.isArray(raw.slots as unknown)) return err('hitl.judge_lane.slots is invalid')
      const slots = raw.slots.filter(
        (slot): slot is string => typeof slot === 'string' && slot.trim() !== '',
      )
      if (slots.length === 0 || slots.length !== raw.slots.length) {
        return err('hitl.judge_lane.slots is invalid')
      }
      return ok({ status: 'available', lane_id: laneId, slots })
    }
    case 'DashboardGateJudgeLaneUnavailable': {
      const laneId = asNonEmptyString(raw.laneId)
      if (!laneId) return err('hitl.judge_lane.lane_id is invalid')
      const reason = asNonEmptyString(raw.reason)
      if (!reason) return err('hitl.judge_lane is not a current closed variant')
      return ok({ status: 'unavailable', lane_id: laneId, reason })
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return err('hitl.judge_lane is not a current closed variant')
    }
  }
}

/**
 * Map a `DashboardGateQuery` payload into the full `DashboardGateResponse`
 * contract used by `fetchDashboardGate`, preserving per-row quarantine
 * violations (#26094, #31695) and strict protocol-drift errors.
 */
export function mapRelayDashboardGateResponse(
  gate: DashboardGateQuery['response']['dashboardGate'] | null | undefined,
): Result<DashboardGateResponse, string> {
  if (!gate) return err('dashboardGate payload is missing')

  let approvalQueueState: KeeperApprovalQueueState
  let approvalQueue: KeeperApprovalQueueItem[] | null
  const approvalQueueViolations: KeeperApprovalQueueRowViolation[] = []

  const rawQueue = gate.approvalQueue
  if (!rawQueue) return err('approval_queue_state is not a current closed variant')
  switch (rawQueue.__typename) {
    case 'DashboardGateApprovalQueueUnavailable': {
      const title = asNonEmptyString(rawQueue.title)
      const detail = asNonEmptyString(rawQueue.operatorDetail)
      if (
        rawQueue.code !== 'reset_required'
        || rawQueue.severity !== 'bad'
        || rawQueue.icon !== '!'
        || !title
        || !detail
      ) {
        return err('approval_queue_state is not a current closed variant')
      }
      approvalQueueState = {
        state: 'unavailable',
        code: 'reset_required',
        title,
        operator_detail: detail,
        severity: 'bad',
        icon: '!',
      }
      approvalQueue = null
      break
    }
    case 'DashboardGateApprovalQueueReady': {
      if (!Array.isArray(rawQueue.items as unknown)) {
        return err('ready approval_queue must be an array')
      }
      approvalQueueState = { state: 'ready' }
      const accepted: KeeperApprovalQueueItem[] = []
      rawQueue.items.forEach((item, index) => {
        const normalized = mapRelayPendingApprovalItem(item)
        if (normalized !== null) {
          accepted.push(normalized)
          return
        }
        approvalQueueViolations.push({
          index,
          id: asNonEmptyString(item?.approvalId),
          keeper_name: asNonEmptyString(item?.keeperName),
          tool_name: asNonEmptyString(item?.toolName),
        })
      })
      approvalQueue = accepted
      break
    }
    default: {
      const unnamed: '%other' = rawQueue.__typename
      void unnamed
      return err('approval_queue_state is not a current closed variant')
    }
  }

  let recentResolvedState: KeeperResolvedApprovalState
  let recentResolved: KeeperResolvedApprovalItem[] | null
  let recentResolvedPage: KeeperResolvedApprovalPage | null
  const recentResolvedViolations: KeeperResolvedApprovalRowViolation[] = []

  const rawResolved = gate.recentResolved
  if (!rawResolved) return err('recent_resolved_state is not a current closed variant')
  switch (rawResolved.__typename) {
    case 'DashboardGateRecentResolvedUnavailable': {
      const stage = mapRelayAuditReadStage(rawResolved.stage)
      const errorText = asNonEmptyString(rawResolved.error)
      if (!stage || !errorText) {
        return err('recent_resolved_state is not a current closed variant')
      }
      recentResolvedState = { state: 'unavailable', stage, error: errorText }
      recentResolved = null
      recentResolvedPage = null
      break
    }
    case 'DashboardGateRecentResolvedReady': {
      if (!Array.isArray(rawResolved.items as unknown)) {
        return err('ready recent_resolved must be an array')
      }
      recentResolvedState = { state: 'ready' }
      const accepted: KeeperResolvedApprovalItem[] = []
      const sentRowCount = rawResolved.items.length
      rawResolved.items.forEach((item, index) => {
        const normalized = mapRelayResolvedApprovalItem(item)
        if (normalized !== null) {
          accepted.push(normalized)
          return
        }
        recentResolvedViolations.push({
          index,
          id: asNonEmptyString(item?.approvalId),
          keeper_name: asNonEmptyString(item?.keeperName),
          tool_name: asNonEmptyString(item?.toolName),
        })
      })
      recentResolved = accepted

      const rawPage = rawResolved.page
      const returned = rawPage ? asSafeInt(rawPage.returned) : null
      const matched = rawPage ? asSafeInt(rawPage.matched) : null
      const limit = rawPage ? asSafeInt(rawPage.limit) : null
      const windowMinutes = rawPage ? asSafeInt(rawPage.windowMinutes) : null
      const truncated = rawPage && typeof rawPage.truncated === 'boolean' ? rawPage.truncated : null
      const scanExhausted =
        rawPage && typeof rawPage.scanExhausted === 'boolean' ? rawPage.scanExhausted : null
      if (
        returned === null
        || matched === null
        || limit === null
        || windowMinutes === null
        || truncated === null
        || scanExhausted === null
        || returned < 0
        || matched < 0
        || limit < 0
        || windowMinutes <= 0
      ) {
        return err('ready recent_resolved_page is invalid')
      }
      if (returned !== sentRowCount) {
        return err('recent_resolved_page.returned does not match row count')
      }
      recentResolvedPage = {
        returned,
        matched,
        limit,
        window_minutes: windowMinutes,
        truncated,
        scan_exhausted: scanExhausted,
      }
      break
    }
    default: {
      const unnamed: '%other' = rawResolved.__typename
      void unnamed
      return err('recent_resolved_state is not a current closed variant')
    }
  }

  let approvalRulesState: KeeperApprovalRulesState
  let approvalRules: KeeperApprovalRule[]

  const rawRules = gate.approvalRules
  if (!rawRules) return err('approval_rules_state is not a current closed variant')
  switch (rawRules.__typename) {
    case 'DashboardGateApprovalRulesUnavailable': {
      const errorText = asNonEmptyString(rawRules.error)
      if (!errorText) return err('approval_rules_state is not a current closed variant')
      approvalRulesState = { state: 'unavailable', error: errorText }
      approvalRules = []
      break
    }
    case 'DashboardGateApprovalRulesReady': {
      if (!Array.isArray(rawRules.rules as unknown)) {
        return err('approval_rules must be an array')
      }
      const mappedRules: KeeperApprovalRule[] = []
      for (const rule of rawRules.rules) {
        const mapped = mapRelayApprovalRuleStrict(rule)
        if (mapped === null) {
          return err('approval_rules contains an invalid rule')
        }
        mappedRules.push(mapped)
      }
      approvalRulesState = { state: 'ready' }
      approvalRules = mappedRules
      break
    }
    default: {
      const unnamed: '%other' = rawRules.__typename
      void unnamed
      return err('approval_rules_state is not a current closed variant')
    }
  }

  const rawHitl = gate.hitl
  if (!rawHitl) return err('hitl is not the current exact object')
  const gateModeRes = mapRelayModeStatusStrict(
    'hitl.gate_mode',
    readRelayModeStatusData(rawHitl.gateMode),
  )
  if (!gateModeRes.ok) return gateModeRes
  const externalGateModeRes = mapRelayModeStatusStrict(
    'hitl.external_gate_mode',
    readRelayModeStatusData(rawHitl.externalGateMode),
  )
  if (!externalGateModeRes.ok) return externalGateModeRes
  const judgeLaneRes = mapRelayJudgeLaneStrict(rawHitl.judgeLane)
  if (!judgeLaneRes.ok) return judgeLaneRes

  return ok({
    generated_at: asNullableIsoTimestamp(gate.generatedAt) ?? undefined,
    note: asNonEmptyString(gate.note) ?? undefined,
    approval_queue: approvalQueue,
    approval_queue_state: approvalQueueState,
    approval_queue_violations: approvalQueueViolations,
    recent_resolved_violations: recentResolvedViolations,
    recent_resolved: recentResolved,
    recent_resolved_page: recentResolvedPage,
    recent_resolved_state: recentResolvedState,
    approval_rules: approvalRules,
    approval_rules_state: approvalRulesState,
    hitl: {
      gate_mode: gateModeRes.value,
      external_gate_mode: externalGateModeRes.value,
      judge_lane: judgeLaneRes.value,
    },
  })
}

export interface RelayGateQueueItem {
  readonly id: string
  readonly keeper: string
  readonly toolName: string
  readonly sequence: number
  readonly waitingSec: number | null
  readonly requestedAt: number | null
  readonly phase: ApprovalQueuePhase | null
  readonly waitsForPerson: boolean
  /** Whether the server pushes this row to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
}

export type RelayGateQueueDecodeResult =
  | { readonly ok: true; readonly rows: readonly RelayGateQueueItem[] }
  | { readonly ok: false; readonly unavailable: boolean; readonly error: string }

/**
 * Strict mapper for Shell's `DashboardGateQueueQuery` read.
 * Fails the whole queue when unavailable or
 * when any row violates `(approvalId, keeperName, toolName, sequence > 0)`.
 */
export function mapRelayDashboardGateQueue(
  approvalQueue: DashboardGateQueueQuery['response']['dashboardGate']['approvalQueue'] | null | undefined,
): RelayGateQueueDecodeResult {
  if (!approvalQueue) {
    return { ok: false, unavailable: false, error: 'Channel Gate 응답 형식이 잘못되었습니다.' }
  }
  switch (approvalQueue.__typename) {
    case 'DashboardGateApprovalQueueUnavailable': {
      const reason =
        asNonEmptyString(approvalQueue.operatorDetail)
        ?? asNonEmptyString(approvalQueue.title)
        ?? 'unavailable'
      return { ok: false, unavailable: true, error: reason }
    }
    case 'DashboardGateApprovalQueueReady': {
      if (!Array.isArray(approvalQueue.items as unknown)) {
        return { ok: false, unavailable: false, error: '응답에서 대기 목록을 확인할 수 없습니다.' }
      }
      const rows: RelayGateQueueItem[] = []
      for (const row of approvalQueue.items) {
        const id = asNonEmptyString(row?.approvalId)
        const keeper = asNonEmptyString(row?.keeperName)
        const toolName = asNonEmptyString(row?.toolName)
        const sequence = asSafeInt(row?.sequence)
        if (!id || !keeper || !toolName || sequence === null || sequence <= 0) {
          return {
            ok: false,
            unavailable: false,
            error: '대기 목록에 서버 계약과 다른 줄이 있습니다(id·keeper_name·tool_name·sequence).',
          }
        }
        rows.push({
          id,
          keeper,
          toolName,
          sequence,
          waitingSec: asFiniteNumber(row.waitingSec),
          requestedAt: asFiniteNumber(row.requestedAt),
          phase: mapRelayApprovalQueuePhase(row.phase),
          waitsForPerson: row.waitsForPerson,
          pushedToOperator: row.pushedToOperator ?? null,
        })
      }
      return { ok: true, rows }
    }
    default: {
      const unnamed: '%other' = approvalQueue.__typename
      return {
        ok: false,
        unavailable: false,
        error: `알 수 없는 Channel Gate 대기열 응답 형식입니다: ${String(unnamed)}`,
      }
    }
  }
}

export async function readDashboardGateQueue(
  opts: FetchRelayQueryOptions = {},
): Promise<Result<RelayGateQueueDecodeResult, ApiError>> {
  const res = await fetchRelaySnapshot<DashboardGateQueueQuery>(
    dashboardGateQueueQuery,
    {},
    opts,
  )
  if (!res.ok) return res
  return ok(mapRelayDashboardGateQueue(res.value?.dashboardGate?.approvalQueue))
}

export interface ReadDashboardGateSnapshotOptions extends FetchRelayQueryOptions {
  readonly force?: boolean
  readonly limit?: number
  readonly windowMinutes?: number
}

export async function readDashboardGateRaw(
  opts: ReadDashboardGateSnapshotOptions = {},
): Promise<Result<DashboardGateQuery['response']['dashboardGate'], ApiError>> {
  const variables: DashboardGateQuery['variables'] = {
    ...(opts.force !== undefined ? { force: opts.force } : {}),
    ...(opts.limit !== undefined ? { limit: opts.limit } : {}),
    ...(opts.windowMinutes !== undefined ? { windowMinutes: opts.windowMinutes } : {}),
  }
  const res = await fetchRelaySnapshot<DashboardGateQuery>(
    dashboardGateQuery,
    variables,
    {
      signal: opts.signal,
      timeoutMs: opts.timeoutMs,
      fetchImpl: opts.fetchImpl,
      environment: opts.environment,
    },
  )
  if (!res.ok) return res
  if (!res.value?.dashboardGate) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Channel Gate 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  return ok(res.value.dashboardGate)
}
