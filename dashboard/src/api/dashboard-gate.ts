// MASC Dashboard — Gate / HITL transport and normalization boundary.

import { ApiRequestError, valueOrThrow } from './core'
import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { runOutboxMutation } from '../core/mutation-outbox'
import { apiMutate, type ApiError } from '../core/transport'
import type { Result } from '../lib/result'
import { decodeGateDecisionRoute, gateResolvePath, type GateDecisionPath, type GateDecisionRoute } from '../lib/gate-decision-route'
import { asInt, asString } from '../lib/json-coerce'
import { isCount, isNonBlank, isRecord } from '../lib/type-guards'
import {
  asNullableIsoTimestamp,
  normalizeKeeperApprovalQueueItem,
  normalizeHitlSummaryStatus,
  normalizeKeeperExactAttempt,
} from './board'
import { normalizeKeeperResolvedApprovalDecision } from '../lib/keeper-approval-decision'
import { normalizeKeeperApprovalAuditReceipt } from '../lib/keeper-approval-audit'
import type {
  KeeperApprovalQueueItem,
  KeeperResolvedApprovalItem,
  KeeperAutoJudgeRearmExpectation,
  GateDecisionSource,
  GateMode,
  KeeperApprovalAuditReceipt,
} from '../types'

/** Every Gate mode the server names (`Keeper_gate_mode.t`), in the order a
 *  screen lists them. */
export const GATE_MODES: readonly GateMode[] = ['manual', 'auto_judge', 'always_allow']

export function normalizeGateModeValue(raw: unknown): GateMode | null {
  return GATE_MODES.find((mode) => mode === raw) ?? null
}

function hasExactKeys(raw: Record<string, unknown>, expected: string[]): boolean {
  const keys = Object.keys(raw).sort()
  const sortedExpected = [...expected].sort()
  return keys.length === sortedExpected.length
    && keys.every((key, index) => key === sortedExpected[index])
}

export function normalizeGateDecisionSource(raw: unknown): GateDecisionSource | null {
  return raw === 'always_allowed' || raw === 'auto_judge' || raw === 'human_operator'
    ? raw
    : null
}

/** Decode one resolved-history row.  Every field below carries its own
 *  validity check, so a missing key is already rejected here; an exact-key
 *  gate would add only "reject a key I do not know yet", which on a
 *  read-only projection turns a rolling deploy into a blank Gate (#31695). */
function normalizeKeeperResolvedApprovalItem(raw: unknown): KeeperResolvedApprovalItem | null {
  if (!isRecord(raw)) return null
  const id = asString(raw.id, '').trim()
  const keeperName = asString(raw.keeper_name, '').trim()
  const toolName = asString(raw.tool_name, '').trim()
  const decisionRaw = typeof raw.decision === 'string' ? raw.decision.trim() : ''
  const decision = normalizeKeeperResolvedApprovalDecision(
    typeof raw.decision_kind === 'string' ? raw.decision_kind : null,
  )
  const decisionReason = raw.decision_reason === null
    ? null
    : typeof raw.decision_reason === 'string' && raw.decision_reason.trim() !== ''
      ? raw.decision_reason.trim()
      : undefined
  const resolvedAt = asNullableIsoTimestamp(raw.resolved_at)
  const turnId = raw.turn_id === null ? null : asInt(raw.turn_id)
  const taskId = raw.task_id === null || isNonBlank(raw.task_id) ? raw.task_id : undefined
  const goalId = raw.goal_id === null || isNonBlank(raw.goal_id) ? raw.goal_id : undefined
  const actor = raw.actor === null
    ? null
    : typeof raw.actor === 'string' && raw.actor.trim() !== ''
      ? raw.actor.trim()
      : undefined
  const decisionSource = normalizeGateDecisionSource(raw.decision_source)
  const summaryStatus = normalizeHitlSummaryStatus(raw.summary_status)
  const exactAttempt = normalizeKeeperExactAttempt(raw.exact_attempt)
  if (
    raw.event !== 'resolved'
    || !id
    || !keeperName
    || !toolName
    || !decisionRaw
    || !decision
    || decisionReason === undefined
    || (decision === 'approve' && decisionReason !== null)
    || (decision === 'reject' && decisionReason === null)
    || resolvedAt === null
    || (turnId !== null && (turnId === undefined || turnId < 0))
    || taskId === undefined
    || goalId === undefined
    || actor === undefined
    || !decisionSource
    || summaryStatus === null
    || exactAttempt === null
  ) return null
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

/** Viewer and scheduler facts belong to the timeline, never to shared queue events. */
export interface GateTimelinePending extends KeeperApprovalQueueItem {
  readonly decisionRoute: GateDecisionRoute
  readonly waitsForPerson: boolean
}

function timelinePending(raw: unknown): GateTimelinePending | null {
  if (!isRecord(raw)) return null
  const { decision_route, waits_for_person, ...entry } = raw
  if (typeof waits_for_person !== 'boolean' || !('decision_route' in raw)) return null
  const item = normalizeKeeperApprovalQueueItem(entry)
  return item && { ...item, decisionRoute: decodeGateDecisionRoute(decision_route), waitsForPerson: waits_for_person }
}

/** What the connector timeline shows of the Gate. */
export interface GateTimeline {
  /** The requests that wait. Null when unavailable or malformed. */
  readonly queue: readonly GateTimelinePending[] | null
  /** The decisions of the last `windowMinutes`. `partial`: a cap on rows came
   *  first, so older ones in that time are missing. Null when unavailable or malformed. */
  readonly resolved: {
    readonly rows: readonly KeeperResolvedApprovalItem[]
    readonly windowMinutes: number
    readonly partial: boolean
  } | null
  /** A row that cannot be read is in neither list. It must not hide the others
   *  (#26094, #31695). */
  readonly rowsLeftOut: boolean
}

export function decodeGateTimeline(raw: Record<string, unknown>): GateTimeline {
  let rowsLeftOut = false
  const accept = <Row>(rows: readonly unknown[], decode: (row: unknown) => Row | null) => {
    const accepted = rows.map(decode).filter(row => row !== null)
    if (accepted.length < rows.length) rowsLeftOut = true
    return accepted
  }
  const { approval_queue: waiting, recent_resolved: decided, recent_resolved_page: page } = raw
  const queue = Array.isArray(waiting) ? accept(waiting, timelinePending) : null
  if (!Array.isArray(decided) || !isRecord(page) || !isCount(page.window_minutes)
    || typeof page.truncated !== 'boolean' || typeof page.scan_exhausted !== 'boolean') {
    return { queue, resolved: null, rowsLeftOut }
  }
  const rows = accept(decided, normalizeKeeperResolvedApprovalItem)
  return {
    queue, rowsLeftOut,
    resolved: { rows, windowMinutes: page.window_minutes, partial: page.truncated || page.scan_exhausted },
  }
}

export type GateApprovalResolution =
  | { decision: 'approve'; rememberRule: boolean; ruleExpiresAt?: number }
  | { decision: 'reject'; reason: string }

export interface ResolveGateApprovalResponse {
  ok: true
  id: string
  decision: 'approve' | 'reject'
  rule_id: string | null
  rule_expires_at: number | null
  audit_receipts: KeeperApprovalAuditReceipt[]
}

export interface DeleteGateApprovalRuleResponse {
  ok: true
  id: string
  audit: KeeperApprovalAuditReceipt
}

function gateMutationProtocolDrift(path: string, detail: string): never {
  throw new ApiRequestError({
    method: 'POST',
    path,
    detail: `invalid Gate mutation response: ${detail}`,
    errorCode: 'protocol_drift',
  })
}

export function decodeResolveGateApprovalResponse(
  raw: unknown,
  requestedId: string,
  requestedDecision: 'approve' | 'reject',
  path: GateDecisionPath = gateResolvePath,
): ResolveGateApprovalResponse {
  if (!isRecord(raw) || !hasExactKeys(raw, [
    'ok',
    'id',
    'decision',
    'rule_id',
    'rule_expires_at',
    'audit_receipts',
  ])) return gateMutationProtocolDrift(path, 'fields must be exact')
  if (raw.ok !== true || raw.id !== requestedId || raw.decision !== requestedDecision) {
    return gateMutationProtocolDrift(path, 'committed identity does not match the request')
  }
  const ruleId = raw.rule_id === null
    ? null
    : typeof raw.rule_id === 'string' && raw.rule_id.trim() !== ''
      ? raw.rule_id
      : gateMutationProtocolDrift(path, 'rule_id must be null or non-blank')
  const ruleExpiresAt = raw.rule_expires_at === null
    ? null
    : typeof raw.rule_expires_at === 'number' && Number.isFinite(raw.rule_expires_at)
      ? raw.rule_expires_at
      : gateMutationProtocolDrift(path, 'rule_expires_at must be null or finite')
  if (ruleId === null && ruleExpiresAt !== null) {
    return gateMutationProtocolDrift(path, 'expiry requires a remembered rule')
  }
  if (!Array.isArray(raw.audit_receipts)) {
    return gateMutationProtocolDrift(path, 'audit_receipts must be an array')
  }
  const auditReceipts = raw.audit_receipts.map(normalizeKeeperApprovalAuditReceipt)
  if (auditReceipts.some(receipt => receipt === null)) {
    return gateMutationProtocolDrift(path, 'audit_receipts contains an invalid receipt')
  }
  const actualEvents = (auditReceipts as KeeperApprovalAuditReceipt[])
    .map(receipt => receipt.event)
  const isResolutionOnly = actualEvents.length === 1 && actualEvents[0] === 'resolved'
  const isRedelivery = actualEvents.length === 0
  const isRedeliveryRuleChange = ruleId !== null
    && actualEvents.length === 1
    && (actualEvents[0] === 'rule_created' || actualEvents[0] === 'rule_renewed')
  const isRuleChangeAndResolution = ruleId !== null
    && actualEvents.length === 2
    && (actualEvents[0] === 'rule_created' || actualEvents[0] === 'rule_renewed')
    && actualEvents[1] === 'resolved'
  if (!isResolutionOnly && !isRuleChangeAndResolution && !isRedelivery && !isRedeliveryRuleChange) {
    return gateMutationProtocolDrift(path, 'audit_receipts do not match the committed mutation')
  }
  return {
    ok: true,
    id: requestedId,
    decision: requestedDecision,
    rule_id: ruleId,
    rule_expires_at: ruleExpiresAt,
    audit_receipts: auditReceipts as KeeperApprovalAuditReceipt[],
  }
}

function decodeDeleteGateApprovalRuleResponse(
  raw: unknown,
  requestedId: string,
): DeleteGateApprovalRuleResponse {
  const path = '/api/v1/dashboard/gate/rules/delete'
  if (!isRecord(raw) || !hasExactKeys(raw, ['ok', 'id', 'audit'])) {
    return gateMutationProtocolDrift(path, 'fields must be exact')
  }
  const audit = normalizeKeeperApprovalAuditReceipt(raw.audit)
  if (
    raw.ok !== true
    || raw.id !== requestedId
    || audit === null
    || audit.event !== 'rule_deleted'
  ) {
    return gateMutationProtocolDrift(path, 'committed identity or audit receipt is invalid')
  }
  return { ok: true, id: raw.id, audit }
}

function gateValueOrThrow<T>(path: string, result: Result<T, ApiError>): T {
  // Preserve typed `ApiRequestError` (e.g. `protocol_drift`) thrown by strict
  // response decoders while keeping the outbox entry in `reconciling`.
  if (!result.ok && result.error.cause instanceof ApiRequestError) {
    throw result.error.cause
  }
  return valueOrThrow('POST', path, result, DEFAULT_POST_TIMEOUT_MS)
}

export async function resolveGateApproval(
  id: string,
  resolution: GateApprovalResolution,
  path: GateDecisionPath = gateResolvePath,
): Promise<ResolveGateApprovalResponse> {
  const body = {
    id,
    decision: resolution.decision,
    remember_rule: resolution.decision === 'approve' ? resolution.rememberRule : false,
    reason: resolution.decision === 'reject' ? resolution.reason : undefined,
    rule_expires_at: resolution.decision === 'approve' ? resolution.ruleExpiresAt : undefined,
  }
  const result = await runOutboxMutation(
    {
      domain: 'approval',
      actionKind: 'gate_resolve',
      targetId: id,
      payload: { path, ...body },
    },
    () =>
      apiMutate<ResolveGateApprovalResponse>('POST', path, body, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => decodeResolveGateApprovalResponse(raw, id, resolution.decision, path),
      }),
  )
  return gateValueOrThrow(path, result)
}

export async function retryGateAutoJudge(
  id: string,
  expected: KeeperAutoJudgeRearmExpectation,
): Promise<{ ok: boolean; id: string }> {
  const path = '/api/v1/dashboard/gate/retry'
  const body = { id, ...expected }
  const result = await runOutboxMutation(
    {
      domain: 'approval',
      actionKind: 'gate_retry',
      targetId: id,
      expectedRevision: `${expected.sequence}:${expected.input_hash}`,
      payload: body,
    },
    () =>
      apiMutate<{ ok: boolean; id: string }>('POST', path, body, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => {
          if (typeof raw !== 'object' || raw === null) throw new Error('응답이 JSON 형식이 아닙니다.')
          return raw as { ok: boolean; id: string }
        },
      }),
  )
  return gateValueOrThrow(path, result)
}

export async function deleteGateApprovalRule(
  id: string,
): Promise<DeleteGateApprovalRuleResponse> {
  const path = '/api/v1/dashboard/gate/rules/delete'
  const result = await runOutboxMutation(
    {
      domain: 'approval',
      actionKind: 'gate_rule_delete',
      targetId: id,
      payload: { id },
    },
    () =>
      apiMutate<DeleteGateApprovalRuleResponse>('POST', path, { id }, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => decodeDeleteGateApprovalRuleResponse(raw, id),
      }),
  )
  return gateValueOrThrow(path, result)
}

export interface SetGateModeResponse {
  ok: boolean
  mode: GateMode
  previous_mode: GateMode | null
  actor: string
  changed_at: string
  recovery_status: 'completed' | 'partial' | 'failed' | 'not_requested'
  recovery_error: string | null
  started: number
  queued: number
  recovery_failure_count: number
  recovery_failures: GateModeRecoveryFailure[]
  recovery_blockers: GateModeRecoveryBlocker[]
  replaced_read_error?: string
}

export interface GateModeRecoveryFailure {
  keeper_name: string
  approval_id: string | null
  operator_detail: string
}

/** Closed wire projection of the server's typed Auto Judge drain blocker. */
export type GateModeRecoveryBlockerKind =
  | 'owner_at_capacity'
  | 'entry_changed'
  | 'entry_missing'
  | 'start_failed'
  | 'mode_manual'
  | 'mode_always_allow'

/** Why one owner's recovery drain stopped short. `reason` is present only
    for `start_failed`. */
export interface GateModeRecoveryBlocker {
  keeper_name: string
  kind: GateModeRecoveryBlockerKind
  approval_ids: string[]
  reason: string | null
}

const GATE_MODE_RECOVERY_BLOCKER_KINDS: ReadonlySet<string> = new Set<GateModeRecoveryBlockerKind>([
  'owner_at_capacity',
  'entry_changed',
  'entry_missing',
  'start_failed',
  'mode_manual',
  'mode_always_allow',
])

function isGateModeRecoveryBlockerKind(raw: unknown): raw is GateModeRecoveryBlockerKind {
  return typeof raw === 'string' && GATE_MODE_RECOVERY_BLOCKER_KINDS.has(raw)
}

const SET_GATE_MODE_RESPONSE_FIELDS = new Set([
  'ok',
  'mode',
  'previous_mode',
  'actor',
  'changed_at',
  'recovery_status',
  'recovery_error',
  'started',
  'queued',
  'recovery_failure_count',
  'recovery_failures',
  'recovery_blockers',
  'replaced_read_error',
])

function gateModeProtocolDrift(detail: string): never {
  throw new ApiRequestError({
    method: 'POST',
    path: '/api/v1/dashboard/gate/mode',
    detail: `invalid Gate mode response: ${detail}`,
    errorCode: 'protocol_drift',
  })
}

function nonNegativeSafeInteger(raw: unknown, field: string): number {
  if (typeof raw !== 'number' || !Number.isSafeInteger(raw) || raw < 0) {
    return gateModeProtocolDrift(`${field} must be a non-negative safe integer`)
  }
  return raw
}

function decodeSetGateModeResponse(raw: unknown, requestedMode: GateMode): SetGateModeResponse {
  if (!isRecord(raw)) return gateModeProtocolDrift('expected an object')
  const unknownField = Object.keys(raw).find(field => !SET_GATE_MODE_RESPONSE_FIELDS.has(field))
  if (unknownField) return gateModeProtocolDrift(`unknown field ${unknownField}`)
  if (raw.ok !== true) return gateModeProtocolDrift('ok must be true')

  const mode = normalizeGateModeValue(raw.mode)
  if (!mode) return gateModeProtocolDrift('mode is invalid')
  if (mode !== requestedMode) {
    return gateModeProtocolDrift(`mode does not match requested mode ${requestedMode}`)
  }

  const previousMode = raw.previous_mode === null
    ? null
    : normalizeGateModeValue(raw.previous_mode)
  if (previousMode === null && raw.previous_mode !== null) {
    return gateModeProtocolDrift('previous_mode must be null or a Gate mode')
  }

  const actor = typeof raw.actor === 'string' ? raw.actor.trim() : ''
  if (!actor) return gateModeProtocolDrift('actor must be a non-empty string')
  const changedAt = typeof raw.changed_at === 'string' ? raw.changed_at.trim() : ''
  if (!changedAt) return gateModeProtocolDrift('changed_at must be a non-empty string')

  const status = raw.recovery_status
  if (
    status !== 'completed'
    && status !== 'partial'
    && status !== 'failed'
    && status !== 'not_requested'
  ) {
    return gateModeProtocolDrift('recovery_status is invalid')
  }
  const recoveryError = raw.recovery_error === null
    ? null
    : typeof raw.recovery_error === 'string' && raw.recovery_error.trim() !== ''
      ? raw.recovery_error
      : gateModeProtocolDrift('recovery_error must be null or a non-empty string')
  const started = nonNegativeSafeInteger(raw.started, 'started')
  const queued = nonNegativeSafeInteger(raw.queued, 'queued')
  const recoveryFailureCount =
    nonNegativeSafeInteger(raw.recovery_failure_count, 'recovery_failure_count')
  if (!Array.isArray(raw.recovery_failures)) {
    return gateModeProtocolDrift('recovery_failures must be an array')
  }
  const recoveryFailures = raw.recovery_failures.map((failure, index) => {
    if (!isRecord(failure)) {
      return gateModeProtocolDrift(`recovery_failures[${index}] must be an object`)
    }
    const fields = Object.keys(failure)
    if (
      fields.length !== 3
      || !fields.includes('keeper_name')
      || !fields.includes('approval_id')
      || !fields.includes('operator_detail')
    ) {
      return gateModeProtocolDrift(
        `recovery_failures[${index}] fields must be exact`,
      )
    }
    const keeperName =
      typeof failure.keeper_name === 'string' ? failure.keeper_name.trim() : ''
    const approvalId =
      failure.approval_id === null
        ? null
        : typeof failure.approval_id === 'string' && failure.approval_id.trim() !== ''
          ? failure.approval_id
          : gateModeProtocolDrift(
              `recovery_failures[${index}].approval_id must be null or non-empty`,
            )
    const operatorDetail =
      typeof failure.operator_detail === 'string'
        ? failure.operator_detail.trim()
        : ''
    if (!keeperName || !operatorDetail) {
      return gateModeProtocolDrift(
        `recovery_failures[${index}] strings must be non-empty`,
      )
    }
    return {
      keeper_name: keeperName,
      approval_id: approvalId,
      operator_detail: operatorDetail,
    }
  })
  if (recoveryFailures.length !== recoveryFailureCount) {
    return gateModeProtocolDrift(
      'recovery_failure_count must equal recovery_failures length',
    )
  }
  if (!Array.isArray(raw.recovery_blockers)) {
    return gateModeProtocolDrift('recovery_blockers must be an array')
  }
  const recoveryBlockers = raw.recovery_blockers.map((blocker, index): GateModeRecoveryBlocker => {
    if (!isRecord(blocker)) {
      return gateModeProtocolDrift(`recovery_blockers[${index}] must be an object`)
    }
    const fields = Object.keys(blocker)
    if (
      fields.length !== 4
      || !fields.includes('keeper_name')
      || !fields.includes('kind')
      || !fields.includes('approval_ids')
      || !fields.includes('reason')
    ) {
      return gateModeProtocolDrift(`recovery_blockers[${index}] fields must be exact`)
    }
    const keeperName =
      typeof blocker.keeper_name === 'string' ? blocker.keeper_name.trim() : ''
    if (!keeperName) {
      return gateModeProtocolDrift(`recovery_blockers[${index}].keeper_name must be non-empty`)
    }
    const kind = blocker.kind
    if (!isGateModeRecoveryBlockerKind(kind)) {
      return gateModeProtocolDrift(`recovery_blockers[${index}].kind is invalid`)
    }
    if (
      !Array.isArray(blocker.approval_ids)
      || !blocker.approval_ids.every(id => typeof id === 'string' && id.trim() !== '')
    ) {
      return gateModeProtocolDrift(
        `recovery_blockers[${index}].approval_ids must be non-empty strings`,
      )
    }
    const approvalIds = blocker.approval_ids as string[]
    const reason = blocker.reason
    if (kind === 'start_failed') {
      if (typeof reason !== 'string' || reason.trim() === '') {
        return gateModeProtocolDrift(
          `recovery_blockers[${index}].reason must be non-empty for start_failed`,
        )
      }
      return { keeper_name: keeperName, kind, approval_ids: approvalIds, reason }
    }
    if (reason !== null) {
      return gateModeProtocolDrift(
        `recovery_blockers[${index}].reason must be null for ${kind}`,
      )
    }
    return { keeper_name: keeperName, kind, approval_ids: approvalIds, reason: null }
  })

  if (
    status === 'completed'
    && (mode === 'manual' || recoveryError !== null || recoveryFailureCount !== 0)
  ) {
    return gateModeProtocolDrift(
      'completed recovery requires a mode that starts the judge and no owner failures',
    )
  }
  if (
    status === 'partial'
    && (mode === 'manual' || recoveryError !== null || recoveryFailureCount === 0)
  ) {
    return gateModeProtocolDrift(
      'partial recovery requires a mode that starts the judge and owner failures',
    )
  }
  if (status === 'failed'
      && (mode === 'manual' || recoveryError === null
        || started !== 0 || queued !== 0 || recoveryFailureCount !== 0
        || recoveryBlockers.length !== 0)) {
    return gateModeProtocolDrift(
      'failed recovery requires a mode that starts the judge, an error, and zero outcomes',
    )
  }
  if (status === 'not_requested'
      && (mode !== 'manual' || recoveryError !== null
        || started !== 0 || queued !== 0 || recoveryFailureCount !== 0
        || recoveryBlockers.length !== 0)) {
    return gateModeProtocolDrift(
      'not_requested recovery requires manual mode and zero outcomes',
    )
  }

  const replacedReadError = raw.replaced_read_error
  if (replacedReadError !== undefined
      && (typeof replacedReadError !== 'string' || replacedReadError.trim() === '')) {
    return gateModeProtocolDrift('replaced_read_error must be a non-empty string when present')
  }

  return {
    ok: true,
    mode,
    previous_mode: previousMode,
    actor,
    changed_at: changedAt,
    recovery_status: status,
    recovery_error: recoveryError,
    started,
    queued,
    recovery_failure_count: recoveryFailureCount,
    recovery_failures: recoveryFailures,
    recovery_blockers: recoveryBlockers,
    ...(typeof replacedReadError === 'string'
      ? { replaced_read_error: replacedReadError }
      : {}),
  }
}

export const gateModeTarget = { gate_mode: 'workspace', gate_external_mode: 'external' } as const

export async function setGateMode(mode: GateMode): Promise<SetGateModeResponse> {
  const path = '/api/v1/dashboard/gate/mode'
  const result = await runOutboxMutation(
    {
      domain: 'approval',
      actionKind: 'gate_mode',
      targetId: gateModeTarget.gate_mode,
      payload: { mode },
    },
    () =>
      apiMutate<SetGateModeResponse>('POST', path, { mode }, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => decodeSetGateModeResponse(raw, mode),
      }),
  )
  return gateValueOrThrow(path, result)
}

/** The external-services lane. Same request and response contract as
 *  `setGateMode`; a different switch on the server, so opening the workspace
 *  lane never opens writes into an attached outside service. */
export async function setExternalGateMode(mode: GateMode): Promise<SetGateModeResponse> {
  const path = '/api/v1/dashboard/gate/external-mode'
  const result = await runOutboxMutation(
    {
      domain: 'approval',
      actionKind: 'gate_external_mode',
      targetId: gateModeTarget.gate_external_mode,
      payload: { mode },
    },
    () =>
      apiMutate<SetGateModeResponse>('POST', path, { mode }, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => decodeSetGateModeResponse(raw, mode),
      }),
  )
  return gateValueOrThrow(path, result)
}
