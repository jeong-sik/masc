/**
 * Relay/GraphQL reader for per-task verification history in Work → Tasks
 * (`Query.verificationRequests(view: ALL, taskId:, limit: 10)`).
 */
import { graphql } from 'relay-runtime'
import type { TaskVerificationsReadQuery } from '../../__generated__/TaskVerificationsReadQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'
import type { ReviewObservation } from '../../lib/review-observation'
import type { VerificationCoverage } from '../../lib/verification-coverage'
import { type VerificationLines, type VerificationRequestItem } from './types'
import { asCount, asNonEmptyString } from '../../lib/json-coerce'

export interface TaskVerificationReport {
  readonly rows: readonly VerificationRequestItem[]
  readonly coverage: VerificationCoverage
  readonly malformedRows: number
}

const taskVerificationsReadQuery = graphql`
  query TaskVerificationsReadQuery($taskId: String!) {
    verificationRequests(view: ALL, taskId: $taskId, limit: 10) {
      total
      truncated
      backlogError
      backlogRecovery
      awaitingUnresolvedTotal
      unreadableTotal
      requests {
        requestId
        taskId
        taskTitle
        createdAt
        submittedBy
        completionContract
        requiredArtifacts
        submittedEvidence
        requiredArtifactsError
        submittedEvidenceError
        evidenceProjectionError
        review {
          state
          detail
          actor
        }
      }
    }
  }
`

export type RelayTaskVerificationResult =
  TaskVerificationsReadQuery['response']['verificationRequests']
export type RelayTaskVerificationRow =
  RelayTaskVerificationResult['requests'][number]
export type RelayTaskVerificationReview =
  RelayTaskVerificationRow['review']

function verificationLines(lines: readonly string[], error: string | null | undefined): VerificationLines {
  return error == null ? { kind: 'reported', lines } : { kind: 'unavailable', reason: asNonEmptyString(error) }
}

export function mapVerificationReview(review: RelayTaskVerificationReview): ReviewObservation {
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

function mapVerificationRequestRow(row: RelayTaskVerificationRow): VerificationRequestItem | null {
  const requestId = asNonEmptyString(row.requestId)
  const taskId = asNonEmptyString(row.taskId)
  if (!requestId || !taskId) return null
  return {
    requestId,
    taskId,
    taskTitle: row.taskTitle,
    submittedBy: row.submittedBy,
    createdAt: row.createdAt,
    completionContract: { kind: 'reported', lines: row.completionContract },
    requiredArtifacts: verificationLines(row.requiredArtifacts, row.requiredArtifactsError),
    submittedEvidence: verificationLines(row.submittedEvidence, row.submittedEvidenceError),
    // Each list above says its own error, so the one for both has nothing to add.
    evidenceProjectionError: null,
    review: mapVerificationReview(row.review),
  }
}

function mapVerificationCoverage(vr: RelayTaskVerificationResult): VerificationCoverage {
  return {
    backlogError: asNonEmptyString(vr.backlogError),
    backlogRecovery: asNonEmptyString(vr.backlogRecovery),
    unreadableTotal: asCount(vr.unreadableTotal),
    unresolvedTotal: asCount(vr.awaitingUnresolvedTotal),
    total: asCount(vr.total),
    truncated: vr.truncated,
  }
}

export function mapTaskVerificationsResponse(
  { verificationRequests: vr }: TaskVerificationsReadQuery['response'],
  expectedTaskId: string,
): TaskVerificationReport {
  const rows: VerificationRequestItem[] = []
  for (const row of vr.requests) {
    const item = mapVerificationRequestRow(row)
    if (item?.taskId === expectedTaskId) rows.push(item)
  }
  return {
    rows,
    coverage: mapVerificationCoverage(vr),
    malformedRows: vr.requests.length - rows.length,
  }
}

export async function fetchTaskVerifications(
  taskId: string,
  signal?: AbortSignal,
): Promise<Result<TaskVerificationReport, ApiError>> {
  const res = await fetchRelayQuery<TaskVerificationsReadQuery>(
    taskVerificationsReadQuery,
    { taskId },
    signal ? { signal } : undefined,
  )
  return res.ok ? ok(mapTaskVerificationsResponse(res.value, taskId)) : res
}
