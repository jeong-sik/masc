/**
 * Shared Relay readers and exhaustive mappers for `Query.dashboardGate`.
 *
 * - `readDashboardGateQueue`: lightweight `DashboardGateQueueQuery` for Shell
 *   (`shell-state.ts`) reading only `approvalQueue`.
 * - `readApprovalRoute`: the workspace mode, shared judge and recent scoped decisions
 *   from the same snapshot as the Work Inbox.
 * - `readDashboardGateRaw`: full `DashboardGateQuery($force, $limit, $windowMinutes)`
 *   behind the Work Inbox (`workspaces/work/inbox-tab.ts`), which maps its rows itself.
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
  DashboardGateDecisionKind,
  DashboardGateDecisionSource,
  DashboardGatePreWorkerUnavailableCode,
  DashboardGateQuery,
} from '../__generated__/DashboardGateQuery.graphql'
import type {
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
import { fetchRelaySnapshot, type FetchRelaySnapshotOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type {
  ApprovalQueuePhase,
  GateDecisionSource,
  GateJudgeLane,
  GateMode,
  KeeperExactAttemptQuarantineCause,
  KeeperExactAttemptState,
  KeeperExactAttemptStatus,
  KeeperResolvedApprovalDecision,
  KeeperSummaryAttemptDisposition,
} from '../types/gate'
import { asFiniteNumber, asNonEmptyString, asSafeInt } from '../lib/json-coerce'
import { decodeFailed } from '../core/transport'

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
            decisionRoute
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
            cableHandover {
              __typename
              ... on DashboardGateCableHandoverPatchesUnread {
                patchesUnread
              }
              ... on DashboardGateCableHandoverJudgeAsks {
                patchId
                judgeId
                note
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

const SHA256_RE = /^[0-9a-f]{64}$/
const IDENTITY_UNBOUND_DETAIL =
  'Exact-output terminalization stopped before an attempt identity was bound.'
const PERSISTENCE_UNCERTAIN_DETAIL =
  'Exact-output terminalization durability is not confirmed.'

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

export function mapRelayJudgeLaneStrict(
  raw: DashboardGateQuery['response']['dashboardGate']['hitl']['judgeLane'],
): GateJudgeLane | null {
  switch (raw.__typename) {
    case 'DashboardGateJudgeLaneAvailable':
      return { status: 'available', lane_id: raw.laneId, slots: raw.slots }
    case 'DashboardGateJudgeLaneUnavailable':
      return { status: 'unavailable', lane_id: raw.laneId, reason: raw.reason }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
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
    return { ok: false, unavailable: false, error: '채널 Gate 응답 형식이 잘못되었습니다.' }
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
      const rows: RelayGateQueueItem[] = []
      for (const row of approvalQueue.items) {
        const id = asNonEmptyString(row.approvalId)
        const keeper = asNonEmptyString(row.keeperName)
        const toolName = asNonEmptyString(row.toolName)
        const sequence = asSafeInt(row.sequence)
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
        error: `알 수 없는 채널 Gate 대기열 응답 형식입니다: ${String(unnamed)}`,
      }
    }
  }
}

export interface ScopedDecision {
  readonly tool: string
  readonly source: GateDecisionSource | null
  readonly decision: KeeperResolvedApprovalDecision
  readonly resolvedAt: number
  readonly evidence?: { readonly slot: string | null; readonly reason: string | null }
}

export interface ApprovalRoute {
  readonly mode: GateMode | null
  readonly lane: GateJudgeLane | null
  readonly recent: {
    readonly byKeeper: ReadonlyMap<string, ScopedDecision>
    readonly partial: boolean
  } | null
}

type ResolvedItem = Extract<
  DashboardGateQuery['response']['dashboardGate']['recentResolved'],
  { readonly __typename: 'DashboardGateRecentResolvedReady' }
>['items'][number]

// The current first choice may differ from the slot that ran. A model that
// handed off to a person must not be credited with the person's decision.
function decisionEvidence(item: ResolvedItem, source: GateDecisionSource | null): ScopedDecision['evidence'] {
  const rejection = item.decisionKind === 'REJECT' ? asNonEmptyString(item.decisionReason) : null
  if (source !== 'auto_judge') return rejection ? { slot: null, reason: rejection } : undefined
  const attempt = item.exactAttempt && mapRelayExactAttempt(readRelayExactAttemptData(item.exactAttempt))
  const slot = attempt?.state === 'bound' && attempt.status === 'completed' && attempt.approval_id === item.approvalId
    ? attempt.slot_id : null
  const status = item.summaryStatus && readRelaySummaryStatusData(item.summaryStatus)
  const summary = status?.__typename === 'DashboardGateSummaryAvailable' ? status.summary : null
  const agrees = item.decisionKind === 'APPROVE' ? summary?.judgment === 'APPROVE' : summary?.judgment === 'DENY'
  const reason = (agrees && asNonEmptyString(summary?.rationale)) || rejection
  return slot || reason ? { slot, reason } : undefined
}

// Only scoped reviews have a heldTool. A decision identifies a Keeper and
// an action, never a triggering cable, patch or version of a rule.
function recentScopedDecisions(
  history: DashboardGateQuery['response']['dashboardGate']['recentResolved'],
  includeEvidence: boolean,
): ApprovalRoute['recent'] {
  if (history?.__typename !== 'DashboardGateRecentResolvedReady') return null
  const byKeeper = new Map<string, ScopedDecision>()
  for (const item of history.items) {
    const tool = asNonEmptyString(item.heldTool)
    if (tool === null) continue
    const keeper = asNonEmptyString(item.keeperName)
    const decision = mapRelayDecisionKind(item.decisionKind)
    const resolvedAt = asFiniteNumber(item.resolvedAt)
    if (keeper === null || decision === null || resolvedAt === null) return null
    const last = byKeeper.get(keeper)
    if (!last || last.resolvedAt < resolvedAt) {
      const source = mapRelayDecisionSource(item.decisionSource)
      const evidence = includeEvidence ? decisionEvidence(item, source) : undefined
      byKeeper.set(keeper, { tool, decision, resolvedAt, source, ...(evidence && { evidence }) })
    }
  }
  return { byKeeper, partial: history.page.truncated || history.page.scanExhausted }
}

export async function readApprovalRoute(
  { includeEvidence = false, ...opts }: FetchRelaySnapshotOptions & { includeEvidence?: boolean } = {},
): Promise<Result<ApprovalRoute, ApiError>> {
  // Don't put pending calls, turn text or model inputs in the rack or the Relay store.
  const res = await readDashboardGateRaw({ ...opts, noStore: true })
  if (!res.ok) return res
  const hitl = res.value.hitl
  if (!hitl) return err(decodeFailed('도구 승인 방식을 읽지 못했습니다.'))
  // Invalid modes also carry a recovery value. Only a ready mode is a setting.
  const mode = hitl.gateMode && readRelayModeStatusData(hitl.gateMode)
  return ok({
    mode: mode?.__typename === 'DashboardGateModeReady' ? mapRelayGateMode(mode.mode) : null,
    lane: hitl.judgeLane ? mapRelayJudgeLaneStrict(hitl.judgeLane) : null,
    recent: recentScopedDecisions(res.value.recentResolved, includeEvidence),
  })
}

export async function readDashboardGateQueue(
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<RelayGateQueueDecodeResult, ApiError>> {
  const res = await fetchRelaySnapshot<DashboardGateQueueQuery>(
    dashboardGateQueueQuery,
    {},
    opts,
  )
  if (!res.ok) return res
  return ok(mapRelayDashboardGateQueue(res.value?.dashboardGate?.approvalQueue))
}

export interface ReadDashboardGateSnapshotOptions extends FetchRelaySnapshotOptions {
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
      noStore: opts.noStore,
    },
  )
  if (!res.ok) return res
  if (!res.value?.dashboardGate) {
    return err(decodeFailed('채널 Gate 응답 형식이 잘못되었습니다.'))
  }
  return ok(res.value.dashboardGate)
}
