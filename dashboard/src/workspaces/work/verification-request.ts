import type { TaskVerificationsReadQuery } from '../../__generated__/TaskVerificationsReadQuery.graphql'
import { asNonEmptyString } from '../../lib/json-coerce'
import { mapRelayReviewObservation, type ReviewObservation } from '../../lib/review-observation'
import type { VerificationLines, VerificationRequestItem } from './types'

type Request = TaskVerificationsReadQuery['response']['verificationRequests']['requests'][number]

export function mapVerificationReview(review: Request['review']): ReviewObservation {
  return mapRelayReviewObservation(review)
}

function verificationLines(lines: readonly string[], error: string | null | undefined): VerificationLines {
  if (error !== null) return { kind: 'unavailable', reason: asNonEmptyString(error) }
  return Array.isArray(lines) && lines.every(line => typeof line === 'string')
    ? { kind: 'reported', lines }
    : { kind: 'unavailable', reason: null }
}

/** Goals and task history read the same two independent evidence lists.
 * The aggregate error joins both messages and cannot identify a list. */
export function mapVerificationRequestRow(row: Request): VerificationRequestItem | null {
  const requestId = asNonEmptyString(row?.requestId)
  const taskId = asNonEmptyString(row?.taskId)
  const submittedBy = asNonEmptyString(row?.submittedBy)
  if (!requestId || requestId !== row.requestId || !taskId || taskId !== row.taskId || !submittedBy) return null
  return {
    requestId,
    taskId,
    taskTitle: asNonEmptyString(row.taskTitle) ?? taskId,
    submittedBy,
    createdAt: row.createdAt,
    completionContract: verificationLines(row.completionContract, null),
    requiredArtifacts: verificationLines(row.requiredArtifacts, row.requiredArtifactsError),
    submittedEvidence: verificationLines(row.submittedEvidence, row.submittedEvidenceError),
    evidenceProjectionError: row.requiredArtifactsError == null && row.submittedEvidenceError == null
      ? asNonEmptyString(row.evidenceProjectionError) : null,
    review: mapVerificationReview(row.review),
  }
}
