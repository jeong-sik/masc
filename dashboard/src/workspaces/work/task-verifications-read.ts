/**
 * Relay/GraphQL reader for per-task verification history in Work → Tasks
 * (`Query.verificationRequests(view: ALL, taskId:, limit: 10)`).
 */
import { graphql } from 'relay-runtime'
import type { TaskVerificationsReadQuery } from '../../__generated__/TaskVerificationsReadQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'
import { readVerificationCoverage, type VerificationCoverage } from '../../lib/verification-coverage'
import type { VerificationRequestItem } from './types'
import { mapVerificationRequestRow } from './verification-request'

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

export { mapRelayReviewObservation as mapVerificationReview } from '../../lib/review-observation'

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
    coverage: readVerificationCoverage(vr),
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
