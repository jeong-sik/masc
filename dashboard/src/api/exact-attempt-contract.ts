import type {
  KeeperExactAttemptQuarantineCause,
  KeeperExactAttemptState,
  KeeperExactAttemptStatus,
  KeeperSummaryAttemptDisposition,
} from '../types/gate'

export type PreWorkerUnavailableReasonCode = Extract<
  KeeperSummaryAttemptDisposition,
  { readonly code: 'pre_worker_unavailable' }
>['reason_code']

/** Lowercase 64-hex SHA-256 digest required on bound exact-attempt wire rows. */
export const EXACT_ATTEMPT_SHA256_RE = /^[0-9a-f]{64}$/

export const IDENTITY_UNBOUND_DETAIL =
  'Exact-output terminalization stopped before an attempt identity was bound.'

export const PERSISTENCE_UNCERTAIN_DETAIL =
  'Exact-output terminalization durability is not confirmed.'

export interface BoundExactAttemptFields {
  readonly approvalId: string | null
  readonly inputHash: string | null
  readonly sequence: number | null | undefined
  readonly slotId: string | null
  readonly callId: string | null
  readonly planFingerprint: string | null
  readonly requestBodySha256: string | null
  readonly status: KeeperExactAttemptStatus | null
  readonly quarantineCause: KeeperExactAttemptQuarantineCause | null
  readonly hasRawQuarantineCause: boolean
}

/** Validate the shared fail-closed invariants of a bound exact-attempt record
 *  across both REST (`api/board.ts`) and Relay (`api/dashboard-gate-read.ts`). */
export function validateBoundExactAttempt(
  fields: BoundExactAttemptFields,
): Extract<KeeperExactAttemptState, { readonly state: 'bound' }> | null {
  const {
    approvalId,
    inputHash,
    sequence,
    slotId,
    callId,
    planFingerprint,
    requestBodySha256,
    status,
    quarantineCause,
    hasRawQuarantineCause,
  } = fields
  if (
    !approvalId
    || !inputHash
    || !EXACT_ATTEMPT_SHA256_RE.test(inputHash)
    || typeof sequence !== 'number'
    || !Number.isSafeInteger(sequence)
    || sequence <= 0
    || !slotId
    || !callId
    || !planFingerprint
    || !requestBodySha256
    || !EXACT_ATTEMPT_SHA256_RE.test(requestBodySha256)
    || !status
    || (status === 'quarantined' ? quarantineCause === null : hasRawQuarantineCause)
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

export function validateExactDetailDisposition(
  code: 'identity_unbound' | 'persistence_uncertain',
  detail: string | null,
): Extract<KeeperSummaryAttemptDisposition, { readonly code: 'identity_unbound' | 'persistence_uncertain' }> | null {
  const expectedDetail =
    code === 'identity_unbound' ? IDENTITY_UNBOUND_DETAIL : PERSISTENCE_UNCERTAIN_DETAIL
  return detail === expectedDetail ? { code, operator_detail: detail } : null
}

export function validatePreWorkerUnavailable(
  reasonCode: PreWorkerUnavailableReasonCode | null,
  rawDetail: unknown,
): Extract<KeeperSummaryAttemptDisposition, { readonly code: 'pre_worker_unavailable' }> | null {
  if (
    !reasonCode
    || typeof rawDetail !== 'string'
    || rawDetail.length === 0
    || rawDetail.trim() !== rawDetail
  ) {
    return null
  }
  return {
    code: 'pre_worker_unavailable',
    reason_code: reasonCode,
    operator_detail: rawDetail,
  }
}
