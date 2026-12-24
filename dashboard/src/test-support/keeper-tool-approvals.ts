/**
 * Test doubles for `Query.keeperToolApprovals`.
 *
 * Relay sends a query as `GET /graphql?query=…&operationName=…`, so a fetch
 * stub tells this read from the others by the operation name in the URL.
 */
import { parseGraphqlRequest } from './graphql-request'

import type { KeeperToolApprovalsQuery$data } from '../__generated__/KeeperToolApprovalsQuery.graphql'

type Wait = KeeperToolApprovalsQuery$data['keeperToolApprovals'][number]

/** The fields of a wait a test sets; the rest take `keeperToolApprovalWait` defaults. */
export type KeeperToolApprovalWaitFields = Partial<Wait>

export function isKeeperToolApprovalsRead(url: string): boolean {
  return parseGraphqlRequest(url)?.op === 'KeeperToolApprovalsQuery'
}

/** A wait as the server lists it, with the fields a test does not care about filled in. */
export function keeperToolApprovalWait(overrides: KeeperToolApprovalWaitFields = {}): Wait {
  return {
    approvalId: 'ap-1',
    toolCallId: 'tc-1',
    keeperName: 'keeper-1',
    tool: 'tool',
    args: '{}',
    question: '',
    because: '',
    askedAt: 1_700_000_000,
    timeoutSec: 600,
    pushedToOperator: false, viewerCanAnswer: true,
    ...overrides,
  }
}

// The compiler adds Node.id to the normalization selection even when a
// component does not read it. Include it only on the transport payload.
function approvalNode(fields: KeeperToolApprovalWaitFields) {
  const wait = keeperToolApprovalWait(fields)
  const id = Buffer.from(`KeeperToolApproval:${wait.approvalId}`).toString('base64')
  return { ...wait, id }
}

/** The `data` of a `/graphql` answer that lists `waits`. */
export function keeperToolApprovalsData(waits: readonly KeeperToolApprovalWaitFields[] = []): {
  keeperToolApprovals: readonly Wait[]
} {
  return { keeperToolApprovals: waits.map(approvalNode) }
}
