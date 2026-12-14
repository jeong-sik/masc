/**
 * Relay/GraphQL reader for per-task verification history in Work → Tasks
 * (`Query.verificationRequests(view: ALL, taskId:, limit: 10)`).
 */
import { graphql } from 'relay-runtime'
import type { TaskVerificationsReadQuery } from '../../__generated__/TaskVerificationsReadQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { ReviewObservation } from '../../lib/review-observation'
import type { VerificationCoverage } from '../../lib/verification-coverage'
import {
  asNonEmptyString,
  asString,
  type VerificationLines,
  type VerificationRequestItem,
} from './types'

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

function isStringArray(v: unknown): v is readonly string[] {
  return Array.isArray(v) && v.every((item) => typeof item === 'string')
}

function safeNonNegInt(v: unknown): number | null {
  return typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 ? v : null
}

function decodeVerificationLines(
  raw: unknown,
  error?: unknown,
  aggregateError?: string | null,
): VerificationLines {
  if (error != null) return { kind: 'unavailable', reason: asNonEmptyString(error) }
  if (raw == null) return { kind: 'unreported' }
  if (!isStringArray(raw)) {
    return { kind: 'unavailable', reason: '목록의 형식이 잘못되었습니다.' }
  }
  // Earlier servers reported one error for both lists and returned [] for a failed read.
  if (raw.length === 0 && error === undefined && aggregateError) {
    return { kind: 'unavailable', reason: null }
  }
  return { kind: 'reported', lines: raw }
}

export function mapVerificationReview(
  review: RelayTaskVerificationReview | null | undefined,
): ReviewObservation {
  if (!review || typeof review !== 'object') return { kind: 'absent' }
  if (typeof (review.state as unknown) !== 'string' || review.state.trim().length === 0) {
    return { kind: 'absent' }
  }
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
      return { kind: 'unrecognized', state: String(unnamed).trim(), detail }
    }
  }
}

function mapVerificationRequestRow(
  row: RelayTaskVerificationRow | null | undefined,
): VerificationRequestItem | null {
  if (!row || typeof row !== 'object') return null
  const requestId = asNonEmptyString(row.requestId)
  const taskId = asNonEmptyString(row.taskId)
  if (!requestId || !taskId) return null
  const aggregateError = asNonEmptyString(row.evidenceProjectionError)
  return {
    requestId,
    taskId,
    taskTitle: asString(row.taskTitle, taskId),
    submittedBy: asString(row.submittedBy, 'unknown'),
    createdAt: typeof row.createdAt === 'string' || typeof row.createdAt === 'number'
      ? row.createdAt
      : null,
    completionContract: decodeVerificationLines(row.completionContract),
    requiredArtifacts: decodeVerificationLines(
      row.requiredArtifacts,
      row.requiredArtifactsError,
      aggregateError,
    ),
    submittedEvidence: decodeVerificationLines(
      row.submittedEvidence,
      row.submittedEvidenceError,
      aggregateError,
    ),
    evidenceProjectionError:
      row.requiredArtifactsError === undefined || row.submittedEvidenceError === undefined
        ? aggregateError
        : null,
    review: mapVerificationReview(row.review),
  }
}

function mapVerificationCoverage(vr: RelayTaskVerificationResult): VerificationCoverage {
  return {
    backlogError: asNonEmptyString(vr.backlogError),
    backlogRecovery: asNonEmptyString(vr.backlogRecovery),
    unreadableTotal: safeNonNegInt(vr.unreadableTotal),
    unresolvedTotal: safeNonNegInt(vr.awaitingUnresolvedTotal),
    total: safeNonNegInt(vr.total),
    truncated: vr.truncated === true,
  }
}

export function mapTaskVerificationsResponse(
  data: TaskVerificationsReadQuery['response'] | null | undefined,
  expectedTaskId: string,
): Result<TaskVerificationReport, ApiError> {
  const vr = data?.verificationRequests
  if (!vr || typeof vr !== 'object' || !Array.isArray(vr.requests as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: '응답에 검증 이력이 없습니다',
      retryable: false,
    })
  }
  const rows: VerificationRequestItem[] = []
  for (const row of vr.requests) {
    const item = mapVerificationRequestRow(row)
    if (item?.taskId === expectedTaskId) rows.push(item)
  }
  return ok({
    rows,
    coverage: mapVerificationCoverage(vr),
    malformedRows: vr.requests.length - rows.length,
  })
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
  return res.ok ? mapTaskVerificationsResponse(res.value, taskId) : res
}
