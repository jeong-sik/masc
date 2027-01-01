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
import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { authSession } from '../core/auth'
import { runOutboxMutation } from '../core/mutation-outbox'
import { apiMutate, decodeFailed, type ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isKeeperRequestId, isNonBlank, isRecord } from '../lib/type-guards'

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

const isUnanswered = ({ kind }: ApiError): boolean => kind === 'timeout' || kind === 'network' || kind === 'decode' || kind === 'aborted'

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

export type ToolTarget = Pick<KeeperToolApprovalRow, 'keeper' | 'toolCallId' | 'approvalId' | 'revision'>

export function toolDecisionTarget(item: ToolTarget): string {
  return JSON.stringify([item.keeper, item.toolCallId, item.approvalId, item.revision])
}

type ToolOutcome = 'settled' | 'remembered'

/** A current wait and a decision held for a later retry are mutually
 * exclusive. A reply about another call cannot retire this wait. */
export async function decideKeeperTool(
  item: ToolTarget & Pick<KeeperToolApprovalRow, 'viewerCanAnswer'>, decision: 'approve' | 'deny', fetchImpl?: typeof fetch,
): Promise<Result<ToolOutcome, ApiError>> {
  const session = authSession.peek()
  if (session.kind !== 'signed_in' || !session.accountId.trim() || item.viewerCanAnswer !== true
    || !item.keeper.trim() || !isKeeperRequestId(item.toolCallId) || !isKeeperRequestId(item.approvalId)) {
    return err({ kind: 'validation', status: null, code: 'missing_approval_target',
      message: '결정할 요청과 계정을 다시 확인하세요.', retryable: false })
  }
  const body = { name: item.keeper, approval_id: item.approvalId, tool_call_id: item.toolCallId, decision }
  return runOutboxMutation<ToolOutcome>({
    domain: 'approval', actionKind: 'tool_approval', targetId: toolDecisionTarget(item),
    expectedRevision: item.revision, payload: body,
    // A gone waiter is a definite refusal. Its displayed revision still
    // needs a new read before any surface can act on it again.
    classifyError: error => mayBeDecided(error) || error.code === 'tool_approval_not_waiting'
      ? 'reconciling' : 'rejected',
  }, async () => {
    const reply = await apiMutate<unknown>('POST', '/api/v1/keepers/tool-approval', body, {
      fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode: (raw, status) => status === 200 ? raw : null,
    })
    if (!reply.ok) return reply
    const row = reply.value
    if (!isRecord(row) || row.keeper !== body.name || row.tool_call_id !== body.tool_call_id
      || row.approval_id !== body.approval_id || row.decision !== decision || row.actor !== session.accountId
      || typeof row.settled !== 'boolean' || typeof row.remembered !== 'boolean'
      || (row.settled && row.remembered) || 'error' in row || 'error_code' in row
      || ('ok' in row && row.ok !== true) || ('success' in row && row.success !== true)) {
      return err(decodeFailed('결정 접수를 확인하지 못했습니다.', 'unconfirmed_tool_receipt'))
    }
    if (!row.settled && !row.remembered) {
      const verb = decision === 'approve' ? '승인' : '거절'
      return err({ kind: 'conflict_cas', status: 200, code: 'tool_approval_not_waiting',
        message: `대기 중인 호출이 없어 ${verb} 결정을 적용하지 못했습니다.`, retryable: false })
    }
    return ok<ToolOutcome>(row.settled ? 'settled' : 'remembered')
  })
}

export async function readKeeperToolApprovals(
  opts: FetchRelaySnapshotOptions,
): Promise<Result<readonly KeeperToolApprovalRow[], ApiError>> {
  const res = await fetchRelaySnapshot<KeeperToolApprovalsQuery>(keeperToolApprovalsQuery, {}, opts)
  if (!res.ok) return res
  // An answer without the list is a broken contract, not an empty list: an
  // operator who sees no waits would take it that nothing needs an answer.
  const waits = res.value?.keeperToolApprovals
  if (!Array.isArray(waits as unknown)) {
    return err(decodeFailed('도구 승인 응답에서 대기 목록을 확인할 수 없습니다.'))
  }
  const seenCalls = new Set<string>()
  const seenApprovals = new Set<string>()
  const rows: KeeperToolApprovalRow[] = []
  // A provider's toolCallId is opaque, including surrounding whitespace.
  for (const [index, wait] of waits.entries()) {
    if (!wait || !isNonBlank(wait.keeperName) || wait.keeperName.trim() !== wait.keeperName
      || !isKeeperRequestId(wait.toolCallId) || !isKeeperRequestId(wait.approvalId) || !isNonBlank(wait.tool)
      || typeof wait.args !== 'string' || typeof wait.question !== 'string' || typeof wait.because !== 'string'
      || !Number.isFinite(wait.askedAt) || typeof wait.viewerCanAnswer !== 'boolean'
      || (wait.timeoutSec !== null && (typeof wait.timeoutSec !== 'number'
        || !Number.isFinite(wait.timeoutSec) || wait.timeoutSec < 0))) {
      return err(decodeFailed(`도구 승인 대기 목록 ${index + 1}번째 요청의 대상과 내용을 확인할 수 없습니다.`))
    }
    const call = JSON.stringify([wait.keeperName, wait.toolCallId])
    const approval = JSON.stringify([wait.keeperName, wait.approvalId])
    if (seenCalls.has(call) || seenApprovals.has(approval)) {
      return err(decodeFailed(`도구 승인 대기 목록 ${index + 1}번째 요청이 앞선 요청과 중복됩니다.`))
    }
    seenCalls.add(call)
    seenApprovals.add(approval)
    rows.push({
      approvalId: wait.approvalId,
      toolCallId: wait.toolCallId,
      keeper: wait.keeperName,
      tool: wait.tool,
      args: wait.args,
      question: wait.question,
      because: wait.because.trim(),
      askedAt: wait.askedAt,
      timeoutSec: wait.timeoutSec,
      revision: `${wait.approvalId}:${wait.askedAt}`,
      pushedToOperator: typeof wait.pushedToOperator === 'boolean' ? wait.pushedToOperator : null,
      viewerCanAnswer: wait.viewerCanAnswer,
    })
  }
  return ok(rows)
}
