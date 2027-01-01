/**
 * Relay/GraphQL reader for per-task verification history in Work → Tasks
 * (`Query.verificationRequests(view: ALL, taskId:, limit: 10)`).
 */
import { graphql } from 'relay-runtime'
import type { TaskVerificationsReadQuery } from '../../__generated__/TaskVerificationsReadQuery.graphql'
import { fetchRelayQuery, fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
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

export { mapVerificationReview } from './verification-request'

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
  noStore = false,
): Promise<Result<TaskVerificationReport, ApiError>> {
  const res = noStore
    ? await fetchRelaySnapshot<TaskVerificationsReadQuery>(taskVerificationsReadQuery, { taskId }, { signal, noStore })
    : await fetchRelayQuery<TaskVerificationsReadQuery>(taskVerificationsReadQuery, { taskId }, { signal })
  if (!res.ok) return res
  const page = res.value?.verificationRequests
  if (!Array.isArray(page?.requests)) return err(decodeFailed('검증 이력을 읽을 수 없습니다.'))
  if (noStore && (page.backlogError !== null || page.backlogRecovery !== null
    || !Number.isSafeInteger(page.total) || page.total < page.requests.length
    || page.truncated !== (page.total > page.requests.length))) {
    return err(decodeFailed('검증 이력의 조회 범위를 확인할 수 없습니다.'))
  }
  return ok(mapTaskVerificationsResponse(res.value, taskId))
}
