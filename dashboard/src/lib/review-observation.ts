// What the server last saw of a verification request's review.
//
// A row of `Query.verificationRequests` carries `review_observation`:
// `{ state, detail, actor }`. `state` is the server's own closed list
// (`review_observation` in lib/verification_requests_page.ml, one name
// per `Verification_run_registry.outcome`). Every screen that shows a review
// reads it here, so one request is named the same way wherever it appears.
//
// `detail` is the server's own text on the state: the reason of a verdict,
// why a review stopped, what the Task had become for a superseded one. It is
// null where the server wrote none.
//
// The observation describes the review, not the Task. Whether the server will
// review the request again is not in this row, so a label repeats what the
// server recorded and adds no advice of its own.
//
// The words follow the Goals tab, which calls this same field "검토".

import { asNonEmptyString } from './json-coerce'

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
  /** The Task was closed, sent back or submitted again before this review's verdict arrived. */
  | { readonly kind: 'superseded'; readonly detail: string | null }
  | { readonly kind: 'stopped'; readonly cause: ReviewStopCause; readonly detail: string | null }
  /** A state this build does not know. Kept as sent, not folded into a known one. */
  | { readonly kind: 'unrecognized'; readonly state: string; readonly detail: string | null }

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
      return '판정 전에 바뀜'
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

export type RelayVerificationReviewState =
  | 'UNOBSERVED'
  | 'RUNNING'
  | 'EXECUTION_PENDING'
  | 'APPROVED'
  | 'REJECTED'
  | 'SUPERSEDED'
  | 'UNAVAILABLE'
  | 'NOT_REVIEWED'
  | 'COMMIT_FAILED'
  | 'EXECUTION_REPAIR_REQUIRED'
  | 'FAILED'
  | 'CANCELLED'
  | '%future added value'

export interface RelayVerificationReviewInput {
  readonly state: RelayVerificationReviewState
  readonly detail?: string | null
}

/** Decode a GraphQL `VerificationReviewObservation` row into `ReviewObservation`. */
export function mapRelayReviewObservation(
  review: RelayVerificationReviewInput | null | undefined,
): ReviewObservation {
  if (!review) return { kind: 'absent' }
  const detail = asNonEmptyString(review.detail)
  switch (review.state) {
    case 'UNOBSERVED':
      return { kind: 'unobserved', detail }
    case 'RUNNING':
      return { kind: 'running', detail }
    case 'EXECUTION_PENDING':
      return { kind: 'execution_pending', detail }
    case 'APPROVED':
      return { kind: 'approved', detail }
    case 'REJECTED':
      return { kind: 'rejected', detail }
    case 'SUPERSEDED':
      return { kind: 'superseded', detail }
    case 'UNAVAILABLE':
      return { kind: 'stopped', cause: 'unavailable', detail }
    case 'NOT_REVIEWED':
      return { kind: 'stopped', cause: 'not_reviewed', detail }
    case 'COMMIT_FAILED':
      return { kind: 'stopped', cause: 'commit_failed', detail }
    case 'EXECUTION_REPAIR_REQUIRED':
      return { kind: 'stopped', cause: 'execution_repair_required', detail }
    case 'FAILED':
      return { kind: 'stopped', cause: 'failed', detail }
    case 'CANCELLED':
      return { kind: 'stopped', cause: 'cancelled', detail }
    default: {
      const unnamed: '%future added value' = review.state
      return { kind: 'unrecognized', state: String(unnamed), detail }
    }
  }
}
