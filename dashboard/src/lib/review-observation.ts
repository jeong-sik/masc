// What the server last saw of a verification request's review.
//
// A row of `/api/v1/verification/requests` carries `review_observation`:
// `{ state, detail, actor }`. `state` is the server's own closed list
// (`review_observation` in lib/dashboard/dashboard_verification.ml, one name
// per `Verification_run_registry.outcome`). Every screen that shows a review
// reads it here, so one request is named the same way wherever it appears.
//
// `detail` is the server's own text on the state: the reason of a verdict,
// why a review stopped, the authority that closed a superseded one. It is
// null where the server wrote none.
//
// The observation describes the review, not the Task. Whether the server will
// review the request again is not in this row, so a label repeats what the
// server recorded and adds no advice of its own.
//
// The words follow the Goals tab, which calls this same field "검토".

/** The outcomes of `Verification_run_registry.outcome`
 *  (lib/verification_run_registry.mli) that end a review with no decision
 *  committed. */
export type ReviewStopCause =
  /** The server could not prepare the review or reach what the reviewer reads. */
  | 'unavailable'
  /** The reviewer gave no verdict, for one when no verifier runtime could run. */
  | 'not_reviewed'
  /** A verdict was reached and could not be stored. */
  | 'commit_failed'
  /** The record of the reviewer's run has to be repaired first. */
  | 'execution_repair_required'
  /** The review raised an error. */
  | 'failed'
  /** The review was cancelled while it ran. */
  | 'cancelled'

export type ReviewObservation =
  /** The row carried no observation. */
  | { readonly kind: 'absent' }
  /** The server holds no review run for this request. */
  | { readonly kind: 'unobserved'; readonly detail: string | null }
  | { readonly kind: 'running'; readonly detail: string | null }
  /** The reviewer's run has not returned its result; the server watches that same run. */
  | { readonly kind: 'execution_pending'; readonly detail: string | null }
  | { readonly kind: 'approved'; readonly detail: string | null }
  | { readonly kind: 'rejected'; readonly detail: string | null }
  /** Another authority closed the Task before this review's verdict arrived. */
  | { readonly kind: 'superseded'; readonly detail: string | null }
  | { readonly kind: 'stopped'; readonly cause: ReviewStopCause; readonly detail: string | null }
  /** A state this build does not know. Kept as sent, not folded into a known one. */
  | { readonly kind: 'unrecognized'; readonly state: string; readonly detail: string | null }

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function nonEmpty(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

export function decodeReviewObservation(raw: unknown): ReviewObservation {
  if (!isRecord(raw)) return { kind: 'absent' }
  const state = nonEmpty(raw.state)
  if (state === null) return { kind: 'absent' }
  const detail = nonEmpty(raw.detail)
  switch (state) {
    case 'unobserved':
    case 'running':
    case 'execution_pending':
    case 'approved':
    case 'rejected':
    case 'superseded':
      return { kind: state, detail }
    case 'unavailable':
    case 'not_reviewed':
    case 'commit_failed':
    case 'execution_repair_required':
    case 'failed':
    case 'cancelled':
      return { kind: 'stopped', cause: state, detail }
    default:
      return { kind: 'unrecognized', state, detail }
  }
}

function stopCauseLabel(cause: ReviewStopCause): string {
  switch (cause) {
    case 'unavailable':
      return '검토할 수 없었음'
    case 'not_reviewed':
      return '판정을 받지 못함'
    case 'commit_failed':
      return '판정을 저장하지 못함'
    case 'execution_repair_required':
      return '검토 실행 기록 복구 필요'
    case 'failed':
      return '검토 중 오류'
    case 'cancelled':
      return '검토가 취소됨'
  }
}

/** What a row says of the review, or null when the row carried no observation. */
export function reviewObservationLabel(observation: ReviewObservation): string | null {
  switch (observation.kind) {
    case 'absent':
      return null
    case 'unobserved':
      return '검토 기록 없음'
    case 'running':
      return '검토 중'
    case 'execution_pending':
      return '검토 실행 결과 대기'
    case 'approved':
      return '승인됨'
    case 'rejected':
      return '반려됨'
    case 'superseded':
      return '다른 판정이 먼저 닫음'
    case 'stopped':
      return stopCauseLabel(observation.cause)
    case 'unrecognized':
      return observation.state
  }
}

/** The server's own words on the state, when the row carries them. */
export function reviewObservationDetail(observation: ReviewObservation): string | null {
  return observation.kind === 'absent' ? null : observation.detail
}
