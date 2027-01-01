/**
 * Relay GraphQL readers for `Query.scheduledAutomation`.
 *
 * `SchedulesTab`, `KeeperSchedulesCard`, `AddonSchedulesCard`,
 * `QueueContextOverlayBody`, and `shell/notifications/feed` all share the exact
 * same `ScheduledAutomationPageQuery` so identical active-page reads coalesce
 * into a single in-flight `GET /graphql` request in `core/transport.ts`.
 */

import { graphql } from 'relay-runtime'
import type {
  ScheduleActorKind as RelayScheduleActorKind,
  ScheduleDispatchReceiptKind,
  ScheduleKeeperWakeDelivery,
  ScheduleKeeperWakeUrgency,
  ScheduleQueueStatus,
  ScheduleReactionStatus,
  ScheduleStatus as RelayScheduleStatus,
  ScheduleTurnDisposition,
  ScheduleWakeSettlementKind,
  ScheduleWakeStatus,
  ScheduledAutomationPageQuery,
} from '../../__generated__/ScheduledAutomationPageQuery.graphql'
import type { ScheduledAutomationDetailQuery } from '../../__generated__/ScheduledAutomationDetailQuery.graphql'
import { fetchRelaySnapshot, type FetchRelaySnapshotOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type {
  QueueStatus,
  ReactionStatus,
  ScheduleStatus,
  UnknownStatus,
} from './schedule-status'
import type {
  ScheduleActorKind,
  ScheduleDefinition,
  ScheduleDetail,
  ScheduleHoldKind,
  ScheduleProjection,
  ScheduleRepeat,
  ScheduleRow,
  ScheduleRun,
} from './schedule-observation'
import { isRecord } from '../../lib/type-guards'
import { asNonBlankStrings, asNonEmptyString, asSafeInt } from '../../lib/json-coerce'
import { decodeFailed } from '../../core/transport'

export interface ScheduledAutomationPageVars {
  readonly activeOnly: boolean
  readonly payloadTarget: string | null
  readonly cursor: string | null
}

export interface ScheduledAutomationFeedPage {
  readonly rows: readonly ScheduleRow[]
  readonly complete: boolean
}

const scheduledAutomationPageQuery = graphql`
  query ScheduledAutomationPageQuery(
    $activeOnly: Boolean
    $payloadTarget: String
    $cursor: String
  ) {
    scheduledAutomation(
      activeOnly: $activeOnly
      payloadTarget: $payloadTarget
      cursor: $cursor
    ) {
      __typename
      ... on ScheduledAutomationPage {
        payloadTargetSelector
        activeOnlySelector
        pageCursor
        requestCount
        truncated
        nextCursor
        keeperTargets
        fsm {
          activeCount
        }
        counts {
          due
        }
        wakeCounts {
          succeeded
          failed
        }
        requests {
          scheduleId
          scheduleInstanceId
          status
          dueAtIso
          nextDueAt
          nextDueAtIso
          requestedAtIso
          requestedBy {
            actorId
            kind
          }
          createdAtIso
          editedAtIso
          expiresAt
          expiresAtIso
          cancelledAtIso
          cancellation {
            cancelledBy {
              actorId
            }
            reason
          }
          recurrenceKind
          recurrenceSummary
          recurrence {
            __typename
            ... on ScheduleRecurrenceOneShot {
              oneShot
            }
            ... on ScheduleRecurrenceInterval {
              intervalSec
            }
            ... on ScheduleRecurrenceDaily {
              hour
              minute
              second
              timezone
            }
            ... on ScheduleRecurrenceCron {
              expression
              timezone
            }
          }
          payloadKind
          payloadKeeperName
          payloadTarget
          payloadSummary
          definition {
            __typename
            ... on ScheduleKeeperWakeDefinition {
              keeperName
              message
              title
              urgency
              delivery
              watch {
                __typename
                ... on ScheduleGithubRunWatch {
                  url
                }
                ... on ScheduleGithubChecksWatch {
                  url
                }
              }
            }
            ... on ScheduleLaneActDefinition {
              installationId
              actionJson
            }
            ... on ScheduleOpaquePayloadDefinition {
              kind
            }
          }
          lastWake {
            attemptId
            status
            settlementKind
            dueAtIso
            startedAtIso
            finishedAtIso
            error
            dispatchReceipt {
              kind
              rawKind
            }
            keeperReactionEvidence {
              status
              turnStartedRecordedAtIso
              turnFinishedRecordedAtIso
              eventQueueAckRecordedAtIso
              eventQueueCancelledRecordedAtIso
              turnFinishedDisposition
              reason
            }
          }
          keeperQueueEvidence {
            status
          }
          runnerHold {
            observedAtIso
            reason {
              __typename
              ... on ScheduleHoldConsumptionUnavailable {
                source
              }
              ... on ScheduleHoldPreviousOccurrenceUnconsumed {
                previousOccurrenceUnconsumed
              }
              ... on ScheduleHoldTargetIntakeFenced {
                target
              }
              ... on ScheduleHoldTargetNotStarted {
                wait
              }
              ... on ScheduleHoldWaitingUntil {
                untilIso
              }
            }
          }
        }
      }
      ... on ScheduledAutomationDetail {
        scheduleId
      }
      ... on ScheduledAutomationInvalidCursor {
        detail
      }
      ... on ScheduledAutomationInvalidId {
        detail
      }
      ... on ScheduledAutomationNotFound {
        scheduleId
      }
      ... on ScheduledAutomationUnavailable {
        detail
      }
    }
  }
`

const scheduledAutomationDetailQuery = graphql`
  query ScheduledAutomationDetailQuery($scheduleId: String!) {
    scheduledAutomation(scheduleId: $scheduleId) {
      __typename
      ... on ScheduledAutomationDetail {
        scheduleId
        wakeRetentionPerSchedule
        request {
          scheduleId
          scheduleInstanceId
          status
          dueAtIso
          nextDueAt
          nextDueAtIso
          requestedAtIso
          requestedBy {
            actorId
            kind
          }
          createdAtIso
          editedAtIso
          expiresAt
          expiresAtIso
          cancelledAtIso
          cancellation {
            cancelledBy {
              actorId
            }
            reason
          }
          recurrenceKind
          recurrenceSummary
          recurrence {
            __typename
            ... on ScheduleRecurrenceOneShot {
              oneShot
            }
            ... on ScheduleRecurrenceInterval {
              intervalSec
            }
            ... on ScheduleRecurrenceDaily {
              hour
              minute
              second
              timezone
            }
            ... on ScheduleRecurrenceCron {
              expression
              timezone
            }
          }
          payloadKind
          payloadKeeperName
          payloadTarget
          payloadSummary
          definition {
            __typename
            ... on ScheduleKeeperWakeDefinition {
              keeperName
              message
              title
              urgency
              delivery
              watch {
                __typename
                ... on ScheduleGithubRunWatch {
                  url
                }
                ... on ScheduleGithubChecksWatch {
                  url
                }
              }
            }
            ... on ScheduleLaneActDefinition {
              installationId
              actionJson
            }
            ... on ScheduleOpaquePayloadDefinition {
              kind
            }
          }
          lastWake {
            attemptId
            status
            settlementKind
            dueAtIso
            startedAtIso
            finishedAtIso
            error
            dispatchReceipt {
              kind
              rawKind
            }
            keeperReactionEvidence {
              status
              turnStartedRecordedAtIso
              turnFinishedRecordedAtIso
              eventQueueAckRecordedAtIso
              eventQueueCancelledRecordedAtIso
              turnFinishedDisposition
              reason
            }
          }
          keeperQueueEvidence {
            status
          }
          runnerHold {
            observedAtIso
            reason {
              __typename
              ... on ScheduleHoldConsumptionUnavailable {
                source
              }
              ... on ScheduleHoldPreviousOccurrenceUnconsumed {
                previousOccurrenceUnconsumed
              }
              ... on ScheduleHoldTargetIntakeFenced {
                target
              }
              ... on ScheduleHoldTargetNotStarted {
                wait
              }
              ... on ScheduleHoldWaitingUntil {
                untilIso
              }
            }
          }
        }
        wakes {
          scheduleId
          scheduleInstanceId
          attemptId
          status
          settlementKind
          dueAtIso
          startedAtIso
          finishedAtIso
          error
          dispatchReceipt {
            kind
            rawKind
          }
          keeperReactionEvidence {
            status
            turnStartedRecordedAtIso
            turnFinishedRecordedAtIso
            eventQueueAckRecordedAtIso
            eventQueueCancelledRecordedAtIso
            turnFinishedDisposition
            reason
          }
        }
        priorWakes {
          scheduleId
          scheduleInstanceId
          attemptId
          status
          settlementKind
          dueAtIso
          startedAtIso
          finishedAtIso
          error
          dispatchReceipt {
            kind
            rawKind
          }
          keeperReactionEvidence {
            status
            turnStartedRecordedAtIso
            turnFinishedRecordedAtIso
            eventQueueAckRecordedAtIso
            eventQueueCancelledRecordedAtIso
            turnFinishedDisposition
            reason
          }
        }
      }
      ... on ScheduledAutomationPage {
        requestCount
      }
      ... on ScheduledAutomationInvalidCursor {
        detail
      }
      ... on ScheduledAutomationInvalidId {
        detail
      }
      ... on ScheduledAutomationNotFound {
        scheduleId
      }
      ... on ScheduledAutomationUnavailable {
        detail
      }
    }
  }
`

type RelayPageBranch = Extract<
  ScheduledAutomationPageQuery['response']['scheduledAutomation'],
  { readonly __typename: 'ScheduledAutomationPage' }
>
type RelayScheduleRequest = RelayPageBranch['requests'][number]
type RelayLastWake = NonNullable<RelayScheduleRequest['lastWake']>

function normalizeIsoTimestamp(raw: string | null | undefined): string | null {
  if (typeof raw !== 'string') return null
  const parsed = Date.parse(raw)
  if (!Number.isFinite(parsed)) return null
  return new Date(parsed).toISOString()
}

function unixInstant(value: number | null | undefined): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : null
}

function mapRelayActorKind(kind: RelayScheduleActorKind | null | undefined): ScheduleActorKind | null {
  if (kind == null) return null
  switch (kind) {
    case 'HUMAN_OPERATOR':
      return 'human_operator'
    case 'AUTOMATED_ACTOR':
      return 'automated_actor'
    case 'SYSTEM':
      return 'system'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function mapRelayScheduleStatus(
  status: RelayScheduleStatus | null | undefined,
): ScheduleStatus | UnknownStatus | null {
  if (status == null) return null
  switch (status) {
    case 'SCHEDULED':
      return 'scheduled'
    case 'DUE':
      return 'due'
    case 'RUNNING':
      return 'running'
    case 'SUCCEEDED':
      return 'succeeded'
    case 'FAILED':
      return 'failed'
    case 'CANCELLED':
      return 'cancelled'
    case 'EXPIRED':
      return 'expired'
    default: {
      const unnamed: '%future added value' = status
      return { kind: 'unknown', raw: String(unnamed) }
    }
  }
}

function mapRelayWakeStatus(
  status: ScheduleWakeStatus | null | undefined,
): ScheduleStatus | UnknownStatus | null {
  if (status == null) return null
  switch (status) {
    case 'RUNNING':
      return 'running'
    case 'SUCCEEDED':
      return 'succeeded'
    case 'FAILED':
      return 'failed'
    default: {
      const unnamed: '%future added value' = status
      return { kind: 'unknown', raw: String(unnamed) }
    }
  }
}

function mapRelayWakeSettlementKind(
  kind: ScheduleWakeSettlementKind | null | undefined,
): string | null {
  if (kind == null) return null
  switch (kind) {
    case 'ACCEPTED':
      return 'accepted'
    case 'SCHEDULE_REJECTED':
      return 'schedule_rejected'
    case 'OCCURRENCE_REJECTED':
      return 'occurrence_rejected'
    case 'RETRYABLE_FAILURE':
      return 'retryable_failure'
    case 'PROCESS_INTERRUPTED':
      return 'process_interrupted'
    case 'UNSUPPORTED_PAYLOAD':
      return 'unsupported_payload'
    case 'CANCELLED_SCHEDULE':
      return 'cancelled_schedule'
    case 'ORPHANED_ATTEMPT':
      return 'orphaned_attempt'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function mapRelayDispatchReceiptKind(
  receipt: { readonly kind: ScheduleDispatchReceiptKind; readonly rawKind: string | null | undefined } | null | undefined,
): string | null {
  if (!receipt) return null
  switch (receipt.kind) {
    case 'KEEPER_WAKE_ENQUEUED':
      return asNonEmptyString(receipt.rawKind) ?? 'masc.keeper_wake.enqueued'
    case 'LANE_ACT_HANDED_OVER':
      return 'masc.lane_act.handed_over'
    case 'KEEPER_RECEIPT_DELIVERED':
      return 'masc.keeper_receipt.delivered'
    case 'PATCHBAY_TICK_EMITTED':
      return 'masc.patchbay.tick_emitted'
    case 'UNRECOGNIZED':
      return asNonEmptyString(receipt.rawKind)
    default: {
      const unnamed: '%future added value' = receipt.kind
      void unnamed
      return asNonEmptyString(receipt.rawKind)
    }
  }
}

function mapRelayReactionStatus(status: ScheduleReactionStatus): ReactionStatus | UnknownStatus {
  switch (status) {
    case 'CONFLICTING_TERMINAL_EVIDENCE':
      return 'conflicting_terminal_evidence'
    case 'MATCHED_TERMINAL_CANCELLED':
      return 'matched_terminal_cancelled'
    case 'MATCHED_CONSUMED_ACK':
      return 'matched_consumed_ack'
    case 'MATCHED_TURN_FINISHED':
      return 'matched_turn_finished'
    case 'MATCHED_TURN_STARTED':
      return 'matched_turn_started'
    case 'MATCHED_STIMULUS':
      return 'matched_stimulus'
    case 'NOT_FOUND':
      return 'not_found'
    case 'QUARANTINED':
      return 'quarantined'
    case 'READ_ERROR':
      return 'read_error'
    case 'MISSING_STIMULUS_ID':
      return 'missing_stimulus_id'
    case 'INVALID_STIMULUS_ID':
      return 'invalid_stimulus_id'
    case 'UNRECOGNIZED_RECEIPT':
      return 'unrecognized_receipt'
    default: {
      const unnamed: '%future added value' = status
      return { kind: 'unknown', raw: String(unnamed) }
    }
  }
}

function mapRelayQueueStatus(
  status: ScheduleQueueStatus | null | undefined,
): QueueStatus | UnknownStatus | null {
  if (status == null) return null
  switch (status) {
    case 'MATCHED_PENDING':
      return 'matched_pending'
    case 'RETAINED_TERMINAL_WAKE':
      return 'retained_terminal_wake'
    case 'WITHDRAWN_AT_CANCEL':
      return 'withdrawn_at_cancel'
    case 'NOT_FOUND':
      return 'not_found'
    case 'MATCHED_TERMINAL_COMPLETED':
      return 'matched_terminal_completed'
    case 'MATCHED_TERMINAL_CANCELLED':
      return 'matched_terminal_cancelled'
    case 'TERMINAL_PROJECTION_PENDING':
      return 'terminal_projection_pending'
    case 'TRANSFER_PROJECTION_PENDING':
      return 'transfer_projection_pending'
    case 'EVIDENCE_INVALID':
      return 'evidence_invalid'
    case 'READ_ERROR':
      return 'read_error'
    case 'UNRECOGNIZED_RECEIPT':
      return 'unrecognized_receipt'
    default: {
      const unnamed: '%future added value' = status
      return { kind: 'unknown', raw: String(unnamed) }
    }
  }
}

function mapRelayTurnDisposition(
  disposition: ScheduleTurnDisposition | null | undefined,
): string | null {
  if (disposition == null) return null
  switch (disposition) {
    case 'COMPLETED':
      return 'completed'
    case 'CHECKPOINTED':
      return 'checkpointed'
    case 'INPUT_REQUIRED':
      return 'input_required'
    case 'CANCELLED':
      return 'cancelled'
    case 'SKIPPED':
      return 'skipped'
    case 'FAILED':
      return 'failed'
    case 'RESTED':
      return 'rested'
    default: {
      const unnamed: '%future added value' = disposition
      void unnamed
      return null
    }
  }
}

function mapRelayWakeUrgency(
  urgency: ScheduleKeeperWakeUrgency | null | undefined,
): string | null {
  if (urgency == null) return null
  switch (urgency) {
    case 'IMMEDIATE':
      return 'immediate'
    case 'NORMAL':
      return 'normal'
    case 'LOW':
      return 'low'
    default: {
      const unnamed: '%future added value' = urgency
      void unnamed
      return null
    }
  }
}

function mapRelayWakeDelivery(
  delivery: ScheduleKeeperWakeDelivery | null | undefined,
): string | null {
  if (delivery == null) return null
  switch (delivery) {
    case 'QUEUE':
      return 'queue'
    case 'RECEIPT':
      return 'receipt'
    case 'PATCHBAY':
      return 'patchbay'
    default: {
      const unnamed: '%future added value' = delivery
      void unnamed
      return null
    }
  }
}

function mapRelayRecurrence(
  raw: RelayScheduleRequest['recurrence'] | null | undefined,
): ScheduleRepeat | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'ScheduleRecurrenceOneShot':
      return { kind: 'one_shot' }
    case 'ScheduleRecurrenceInterval': {
      const seconds = asSafeInt(raw.intervalSec)
      return seconds !== null ? { kind: 'interval', seconds } : null
    }
    case 'ScheduleRecurrenceDaily': {
      const hour = asSafeInt(raw.hour)
      const minute = asSafeInt(raw.minute)
      const second = asSafeInt(raw.second)
      const zone = asNonEmptyString(raw.timezone)
      return hour !== null && minute !== null && second !== null && zone
        ? { kind: 'daily', hour, minute, second, zone }
        : null
    }
    case 'ScheduleRecurrenceCron': {
      const expression = asNonEmptyString(raw.expression)
      const zone = asNonEmptyString(raw.timezone)
      return expression && zone ? { kind: 'cron', expression, zone } : null
    }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

type RelayKeeperWatch = NonNullable<
  Extract<
    RelayScheduleRequest['definition'],
    { readonly __typename: 'ScheduleKeeperWakeDefinition' }
  >['watch']
>

function mapRelayWatch(
  watch: RelayKeeperWatch | null | undefined,
): Extract<ScheduleDefinition, { readonly kind: 'keeper' }>['watch'] {
  if (!watch) return null
  switch (watch.__typename) {
    case 'ScheduleGithubRunWatch': {
      const url = asNonEmptyString(watch.url)
      return url ? { field: 'until_github_run', url } : null
    }
    case 'ScheduleGithubChecksWatch': {
      const url = asNonEmptyString(watch.url)
      return url ? { field: 'until_github_checks', url } : null
    }
    default: {
      const unnamed: '%other' = watch.__typename
      void unnamed
      return null
    }
  }
}

function mapRelayDefinition(
  raw: RelayScheduleRequest['definition'] | null | undefined,
): {
  readonly definition: ScheduleDefinition | null
  readonly message: string | null
  readonly action: unknown
} {
  if (!raw) return { definition: null, message: null, action: undefined }
  switch (raw.__typename) {
    case 'ScheduleKeeperWakeDefinition': {
      const keeper = asNonEmptyString(raw.keeperName)
      const message = typeof raw.message === 'string' ? raw.message : null
      const watch = raw.watch == null ? null : mapRelayWatch(raw.watch)
      const delivery = raw.delivery == null ? null : mapRelayWakeDelivery(raw.delivery)
      const urgency = raw.urgency == null ? null : mapRelayWakeUrgency(raw.urgency)
      if (
        !keeper
        || message === null
        || (raw.watch != null && watch === null)
        || (raw.delivery != null && delivery === null)
        || (raw.urgency != null && urgency === null)
      ) {
        return { definition: null, message, action: undefined }
      }
      return {
        definition: {
          kind: 'keeper',
          keeper,
          message,
          title: asNonEmptyString(raw.title),
          watch,
          delivery,
          urgency,
        },
        message,
        action: undefined,
      }
    }
    case 'ScheduleLaneActDefinition': {
      const installation = asNonEmptyString(raw.installationId)
      let parsedAction: unknown = undefined
      if (typeof raw.actionJson === 'string') {
        try {
          parsedAction = JSON.parse(raw.actionJson) as unknown
        } catch {
          parsedAction = undefined
        }
      }
      return {
        definition: installation && isRecord(parsedAction)
          ? { kind: 'lane', installation, action: parsedAction }
          : null,
        message: null,
        action: parsedAction,
      }
    }
    case 'ScheduleOpaquePayloadDefinition':
      return { definition: null, message: null, action: undefined }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return { definition: null, message: null, action: undefined }
    }
  }
}

function mapRelayHoldKind(
  reason: NonNullable<RelayScheduleRequest['runnerHold']>['reason'] | null | undefined,
): ScheduleHoldKind | null {
  if (!reason) return null
  switch (reason.__typename) {
    case 'ScheduleHoldConsumptionUnavailable':
      switch (reason.source) {
        case 'SCHEDULE_LEDGER': return 'schedule_ledger_unavailable'
        case 'KEEPER_QUEUE': return 'keeper_queue_unavailable'
        default: {
          const unnamed: '%future added value' = reason.source
          void unnamed
          return null
        }
      }
    case 'ScheduleHoldPreviousOccurrenceUnconsumed':
      return 'previous_occurrence_unconsumed'
    case 'ScheduleHoldTargetIntakeFenced':
      return 'target_intake_fenced'
    case 'ScheduleHoldTargetNotStarted':
      switch (reason.wait) {
        case 'TARGET_UNREAD': return 'target_unread'
        case 'NO_WORKER': return 'no_worker'
        case 'IN_QUEUE': return 'in_queue'
        default: {
          const unnamed: '%future added value' = reason.wait
          void unnamed
          return 'target_not_started'
        }
      }
    case 'ScheduleHoldWaitingUntil':
      return 'waiting_until'
    default: {
      const unnamed: '%other' = reason.__typename
      void unnamed
      return null
    }
  }
}

function mapRelayWake(wake: RelayLastWake): ScheduleRun {
  const rx = wake.keeperReactionEvidence
  return {
    attemptId: asNonEmptyString(wake.attemptId),
    status: mapRelayWakeStatus(wake.status),
    settlement: mapRelayWakeSettlementKind(wake.settlementKind),
    dueAt: normalizeIsoTimestamp(wake.dueAtIso),
    dispatchStartedAt: normalizeIsoTimestamp(wake.startedAtIso),
    dispatchFinishedAt: normalizeIsoTimestamp(wake.finishedAtIso),
    receipt: mapRelayDispatchReceiptKind(wake.dispatchReceipt),
    reaction: rx
      ? {
          status: mapRelayReactionStatus(rx.status),
          turnStartedAt: normalizeIsoTimestamp(rx.turnStartedRecordedAtIso),
          turnFinishedAt: normalizeIsoTimestamp(rx.turnFinishedRecordedAtIso),
          ackAt: normalizeIsoTimestamp(rx.eventQueueAckRecordedAtIso),
          cancelledAt: normalizeIsoTimestamp(rx.eventQueueCancelledRecordedAtIso),
          outcome: mapRelayTurnDisposition(rx.turnFinishedDisposition),
          reason: asNonEmptyString(rx.reason),
        }
      : null,
    error: asNonEmptyString(wake.error),
  }
}

function mapRelayScheduleRequest(raw: RelayScheduleRequest | null | undefined): ScheduleRow | null {
  if (!raw) return null
  const scheduleId = asNonEmptyString(raw.scheduleId)
  if (!scheduleId || raw.scheduleId !== scheduleId) return null
  const instance = asNonEmptyString(raw.scheduleInstanceId)
  const status = mapRelayScheduleStatus(raw.status)
  const { definition, message, action } = mapRelayDefinition(raw.definition)
  const holdKind = mapRelayHoldKind(raw.runnerHold?.reason)
  return {
    scheduleId,
    scheduleInstanceId: instance === raw.scheduleInstanceId ? instance : null,
    status,
    dueAt: normalizeIsoTimestamp(raw.dueAtIso),
    nextDueAt: normalizeIsoTimestamp(raw.nextDueAtIso),
    requestedAt: normalizeIsoTimestamp(raw.requestedAtIso),
    requestedBy: asNonEmptyString(raw.requestedBy?.actorId),
    requestedByKind: mapRelayActorKind(raw.requestedBy?.kind),
    createdAt: normalizeIsoTimestamp(raw.createdAtIso),
    editedAt: normalizeIsoTimestamp(raw.editedAtIso),
    expiresAt: normalizeIsoTimestamp(raw.expiresAtIso),
    expiresAtUnix: unixInstant(raw.expiresAt),
    cancellation: status === 'cancelled'
      ? {
          at: normalizeIsoTimestamp(raw.cancelledAtIso),
          by: asNonEmptyString(raw.cancellation?.cancelledBy?.actorId),
          reason: asNonEmptyString(raw.cancellation?.reason),
        }
      : null,
    recurrence: asNonEmptyString(raw.recurrenceSummary) ?? asNonEmptyString(raw.recurrenceKind),
    repeat: mapRelayRecurrence(raw.recurrence),
    definition,
    payloadKind: asNonEmptyString(raw.payloadKind),
    keeperName: asNonEmptyString(raw.payloadKeeperName),
    target: asNonEmptyString(raw.payloadTarget),
    summary: asNonEmptyString(raw.payloadSummary),
    message,
    action,
    lastWake: raw.lastWake ? mapRelayWake(raw.lastWake) : null,
    queueStatus: mapRelayQueueStatus(raw.keeperQueueEvidence?.status),
    hold: holdKind
      ? { kind: holdKind, at: normalizeIsoTimestamp(raw.runnerHold?.observedAtIso) }
      : null,
  }
}

export function parseSchedulePagePathVars(url: string): ScheduledAutomationPageVars {
  const parsed = new URL(url, 'http://local')
  const activeOnly = parsed.searchParams.get('active_only') === 'true'
  const payloadTarget = asNonEmptyString(parsed.searchParams.get('payload_target'))
  const cursor = asNonEmptyString(parsed.searchParams.get('cursor'))
  return { activeOnly, payloadTarget, cursor }
}

export function mapRelaySchedulePageResult(
  result: ScheduledAutomationPageQuery['response']['scheduledAutomation'] | null | undefined,
): ScheduleProjection {
  if (!result) {
    return { state: 'unavailable', reason: '예약 목록 응답 형식이 잘못되었습니다.' }
  }
  switch (result.__typename) {
    case 'ScheduledAutomationPage': {
      if (!Array.isArray(result.requests as unknown)) {
        return { state: 'unavailable', reason: '예약 원장을 읽지 못했습니다.' }
      }
      const rows = result.requests
        .map(mapRelayScheduleRequest)
        .filter((row): row is ScheduleRow => row !== null)
      const totalCount = asSafeInt(result.requestCount)
      const nextCursor = asNonEmptyString(result.nextCursor)
      if (rows.length !== result.requests.length || new Set(rows.map(row => row.scheduleId)).size !== rows.length
        || totalCount === null || totalCount < rows.length || result.truncated !== (totalCount > rows.length)
        || nextCursor !== result.nextCursor || (nextCursor !== null && (!result.truncated || nextCursor === result.pageCursor))) {
        return { state: 'unavailable', reason: '예약 원장의 요청이나 표시 범위를 확인할 수 없습니다.' }
      }
      return {
        state: 'available',
        rows,
        totalCount,
        truncated: result.truncated,
        nextCursor,
        keeperTargets: Array.isArray(result.keeperTargets as unknown)
          ? asNonBlankStrings(result.keeperTargets)
          : rows.flatMap((row) => (row.keeperName === null ? [] : [row.keeperName])),
        counts: {
          active: asSafeInt(result.fsm?.activeCount),
          due: asSafeInt(result.counts?.due),
          delivered: asSafeInt(result.wakeCounts?.succeeded),
          terminalWithoutSuccess: asSafeInt(result.wakeCounts?.failed),
        },
      }
    }
    case 'ScheduledAutomationInvalidCursor':
      return {
        state: 'unavailable',
        reason: asNonEmptyString(result.detail) ?? '예약 페이지 커서가 올바르지 않습니다.',
      }
    case 'ScheduledAutomationInvalidId':
      return {
        state: 'unavailable',
        reason: asNonEmptyString(result.detail) ?? '예약 식별자가 올바르지 않습니다.',
      }
    case 'ScheduledAutomationUnavailable':
      return {
        state: 'unavailable',
        reason: asNonEmptyString(result.detail) ?? '예약 원장을 읽지 못했습니다.',
      }
    case 'ScheduledAutomationNotFound':
      return { state: 'unavailable', reason: '예약 원장을 읽지 못했습니다.' }
    case 'ScheduledAutomationDetail':
      return { state: 'unavailable', reason: '예약 목록 응답 형식이 잘못되었습니다.' }
    default: {
      const unnamed: '%other' = result.__typename
      void unnamed
      return { state: 'unavailable', reason: '예약 목록 응답 형식이 잘못되었습니다.' }
    }
  }
}

export async function fetchScheduledAutomationPage(
  vars: ScheduledAutomationPageVars,
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<ScheduleProjection, ApiError>> {
  const res = await fetchRelaySnapshot<ScheduledAutomationPageQuery>(
    scheduledAutomationPageQuery,
    {
      activeOnly: vars.activeOnly,
      payloadTarget: vars.payloadTarget,
      cursor: vars.cursor,
    },
    opts,
  )
  if (!res.ok) return res
  const result = res.value?.scheduledAutomation
  if (result?.__typename === 'ScheduledAutomationPage' && (result.activeOnlySelector !== vars.activeOnly
    || result.payloadTargetSelector !== vars.payloadTarget || result.pageCursor !== vars.cursor)) {
    return err(decodeFailed('요청한 예약 목록과 응답 범위가 다릅니다.', 'schedule_scope_mismatch'))
  }
  return ok(mapRelaySchedulePageResult(result))
}

export function mapRelayScheduleFeedResult(
  result: ScheduledAutomationPageQuery['response']['scheduledAutomation'] | null | undefined,
): Result<ScheduledAutomationFeedPage, ApiError> {
  const projection = mapRelaySchedulePageResult(result)
  if (projection.state === 'unavailable') {
    return err({
      kind: 'server',
      status: 200,
      code: 'schedules_unavailable',
      message: projection.reason,
      retryable: true,
    })
  }
  if (!result || result.__typename !== 'ScheduledAutomationPage' || !Array.isArray(result.requests as unknown)) {
    return err(decodeFailed('예약 목록 응답 형식이 잘못되었습니다.'))
  }
  if (
    result.payloadTargetSelector != null
    || result.pageCursor != null
    || result.activeOnlySelector !== true
  ) {
    return err(decodeFailed('요청한 활성 예약 목록과 응답 범위가 다릅니다.', 'schedule_scope_mismatch'))
  }
  const size = projection.rows.length
  const complete = result.requests.length === size
    && result.nextCursor == null
    && result.truncated === false
    && result.requestCount === size
    && (projection.counts.active === null || projection.counts.active === size)
  return ok({ rows: projection.rows, complete })
}

export async function fetchScheduledAutomationFeedPage(
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<ScheduledAutomationFeedPage, ApiError>> {
  const res = await fetchRelaySnapshot<ScheduledAutomationPageQuery>(
    scheduledAutomationPageQuery,
    { activeOnly: true, payloadTarget: null, cursor: null },
    opts,
  )
  if (!res.ok) return res
  return mapRelayScheduleFeedResult(res.value?.scheduledAutomation)
}

export function mapRelayScheduleDetailResult(
  result: ScheduledAutomationDetailQuery['response']['scheduledAutomation'] | null | undefined,
  scheduleId: string,
  instanceId: string,
): Result<ScheduleDetail, ApiError> {
  if (!result) {
    return err(decodeFailed('회차 원장 응답 형식이 잘못되었습니다.'))
  }
  switch (result.__typename) {
    case 'ScheduledAutomationDetail': {
      const request = mapRelayScheduleRequest(result.request)
      if (
        result.scheduleId !== scheduleId
        || request?.scheduleId !== scheduleId
        || request.scheduleInstanceId !== instanceId
      ) {
        return err(decodeFailed('예약이 바뀌었습니다. 목록을 다시 읽어 주세요.', 'schedule_instance_mismatch'))
      }
      if (!Array.isArray(result.wakes as unknown)) {
        return err(decodeFailed('응답에 회차 원장이 없습니다.'))
      }
      const wakes: ScheduleRun[] = []
      for (const wake of result.wakes) {
        if (wake.scheduleId !== scheduleId || wake.scheduleInstanceId !== instanceId) {
          return err(decodeFailed('회차의 예약 식별자가 일치하지 않습니다.', 'schedule_wake_mismatch'))
        }
        wakes.push(mapRelayWake(wake))
      }
      const priorWakes: ScheduleRun[] = []
      if (Array.isArray(result.priorWakes as unknown)) {
        for (const wake of result.priorWakes) {
          if (
            wake.scheduleId !== scheduleId
            || !asNonEmptyString(wake.scheduleInstanceId)
            || wake.scheduleInstanceId === instanceId
          ) {
            return err(decodeFailed('이전 회차의 예약 식별자가 일치하지 않습니다.', 'schedule_prior_wake_mismatch'))
          }
          priorWakes.push(mapRelayWake(wake))
        }
      }
      return ok({
        request,
        wakes,
        priorWakes,
        retention: asSafeInt(result.wakeRetentionPerSchedule),
      })
    }
    case 'ScheduledAutomationNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'schedule_not_found',
        message: '이 예약은 현재 원장에 없습니다. 목록을 다시 읽어 주세요.',
        retryable: false,
      })
    case 'ScheduledAutomationInvalidId':
    case 'ScheduledAutomationInvalidCursor':
      return err({
        kind: 'server',
        status: 400,
        code: 'schedule_invalid_request',
        message: asNonEmptyString(result.detail) ?? '회차 원장을 읽지 못했습니다.',
        retryable: false,
      })
    case 'ScheduledAutomationUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'schedule_unavailable',
        message: asNonEmptyString(result.detail) ?? '회차 원장을 읽지 못했습니다.',
        retryable: true,
      })
    case 'ScheduledAutomationPage':
      return err(decodeFailed('회차 원장 응답 형식이 잘못되었습니다.'))
    default: {
      const unnamed: '%other' = result.__typename
      return err(decodeFailed(`회차 원장 응답 형식이 잘못되었습니다: ${String(unnamed)}`, 'invalid_schedule_union'))
    }
  }
}

export async function fetchScheduledAutomationDetail(
  scheduleId: string,
  instanceId: string,
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<ScheduleDetail, ApiError>> {
  const res = await fetchRelaySnapshot<ScheduledAutomationDetailQuery>(
    scheduledAutomationDetailQuery,
    { scheduleId },
    opts,
  )
  if (!res.ok) return res
  return mapRelayScheduleDetailResult(res.value?.scheduledAutomation, scheduleId, instanceId)
}
