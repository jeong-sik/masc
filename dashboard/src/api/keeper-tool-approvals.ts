/**
 * The open tool-approval waits of Keepers (`Query.keeperToolApprovals`).
 *
 * Shell and Inbox each list the waits an operator can answer, and Pulse lists
 * the Shell's. Both read this one query, so the lists are built from the same
 * rows. The server drops the waits of Keepers the signed-in session may not
 * read, so an empty list means no readable wait is open.
 */

import { graphql } from 'relay-runtime'
import type { KeeperToolApprovalsQuery } from '../__generated__/KeeperToolApprovalsQuery.graphql'
import { fetchRelaySnapshot, type FetchRelaySnapshotOptions } from '../core/relay-environment'
import { SERVER_BOOTING_CODE } from '../core/server-boot'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { decodeFailed } from '../core/transport'

/** A review refusal leaves the question unanswered. Other failures may have no receipt. */
export function toolApprovalRefusalMessage({ status, code }: ApiError): string | null {
  if (status === 403 && code === 'tool_approval_reviewer_unauthorized') {
    return '이 도구 요청을 승인하거나 거절할 권한이 없습니다.'
  }
  if (status === 503 && code === 'tool_approval_review_pending') {
    return '권한을 확인할 수 없어 결정을 적용하지 않았습니다. 잠시 후 다시 시도해 주세요.'
  }
  return null
}

const isUnanswered = ({ kind }: ApiError): boolean => kind === 'timeout' || kind === 'network' || kind === 'decode'

/**
 * Whether a person's decision that did not come through may stand all the same: when no readable answer came back, and
 * when the server failed after it had saved it (`Delivery_failed` in keeper_approval_queue_resolve.ml). A server that is
 * still starting, or that says why it refused, has taken nothing.
 */
export function mayBeDecided(error: ApiError): boolean {
  return isUnanswered(error)
    || (error.kind === 'server' && error.code !== SERVER_BOOTING_CODE && toolApprovalRefusalMessage(error) === null)
}

/** What to say of a decision that did not come through. */
export function decisionFailureText(label: string, error: ApiError): string {
  return mayBeDecided(error)
    ? `${label} 결과를 확인하지 못했습니다. 요청이 남아 있으면 다시 결정하세요.${isUnanswered(error) ? '' : ` (${error.message})`}`
    : `${label} 실패: ${toolApprovalRefusalMessage(error) ?? error.message}`
}

const keeperToolApprovalsQuery = graphql`
  query KeeperToolApprovalsQuery {
    keeperToolApprovals {
      approvalId
      toolCallId
      keeperName
      tool
      args
      question
      because
      askedAt
      timeoutSec
      pushedToOperator
      viewerCanAnswer
    }
  }
`

export interface KeeperToolApprovalRow {
  readonly approvalId: string
  readonly toolCallId: string
  readonly keeper: string
  readonly tool: string
  /** The call's arguments exactly as the Keeper sent them. */
  readonly args: string
  readonly question: string
  /** Why the call was held; empty when the server gave no reason. */
  readonly because: string
  /** Seconds since the epoch on the registry clock. */
  readonly askedAt: number
  /** Seconds after `askedAt` at which the wait times out, or null for durable waits with no wall-clock expiry. */
  readonly timeoutSec: number | null
  /** Changes when the wait is replaced by another with the same id. */
  readonly revision: string
  /** Whether the server pushes this wait to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
  /** Whether the server lets this session answer it: an Admin for an Operator Keeper, only the owner for a Person's Keeper. */
  readonly viewerCanAnswer: boolean
}

export async function readKeeperToolApprovals(
  opts: FetchRelaySnapshotOptions,
): Promise<Result<readonly KeeperToolApprovalRow[], ApiError>> {
  const res = await fetchRelaySnapshot<KeeperToolApprovalsQuery>(keeperToolApprovalsQuery, {}, opts)
  if (!res.ok) return res
  // An answer without the list is a broken contract, not an empty list: an
  // operator who sees no waits would take it that nothing needs an answer.
  if (!Array.isArray(res.value.keeperToolApprovals)) {
    return err(decodeFailed('도구 승인 응답에서 대기 목록을 확인할 수 없습니다.'))
  }
  return ok(
    res.value.keeperToolApprovals.map((wait) => ({
      approvalId: wait.approvalId,
      toolCallId: wait.toolCallId,
      keeper: wait.keeperName,
      tool: wait.tool,
      args: wait.args,
      question: wait.question,
      because: wait.because.trim(),
      askedAt: wait.askedAt,
      timeoutSec: wait.timeoutSec ?? null,
      revision: `${wait.approvalId}:${wait.askedAt}`,
      pushedToOperator: wait.pushedToOperator ?? null,
      viewerCanAnswer: wait.viewerCanAnswer,
    })),
  )
}
