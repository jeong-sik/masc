import { describe, expect, it, vi } from 'vitest'
import {
  hitlSourceStatus,
  pendingApprovals,
  refreshPendingHitl,
  resetShellStateForTests,
  submitFastToolApproval,
} from './shell-state'
import { authSession, resetAuthStateForTests } from '../core/auth'
import {
  gqlDashboardGateQueueData,
  gqlKeeperAsksListData,
  isDashboardGateQueueRead,
} from '../test-support/gate-graphql'
import { keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'

describe('pending approvals in the Shell', () => {
  it('fails the gate source on a row without its fields, and keeps an approval the server did not confirm', async () => {
    resetAuthStateForTests()
    resetShellStateForTests()
    authSession.value = {
      kind: 'signed_in',
      accountId: 'acct-admin-1',
      email: null,
      displayName: 'Operator',
      role: 'admin',
      csrfToken: 'csrf-hitl-1',
      authMethods: { google: false, github: false, local_operator: true },
      workspaceId: 'default',
    }
    const malformedGateFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (d: unknown) => new Response(JSON.stringify(d), { status: 200, headers: { 'content-type': 'application/json' } })
      if (isDashboardGateQueueRead(url)) {
        return json({
          data: gqlDashboardGateQueueData([
            { approvalId: 'g1', keeperName: 'k', toolName: 'bash', sequence: 0, requestedAt: 1_800_000_000, waitingSec: 0, phase: 'QUEUED', waitsForPerson: false },
          ]),
        })
      }
      if (url.startsWith('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            verificationRequests: {
              truncated: false,
              backlogError: null,
              backlogRecovery: null,
              awaitingUnresolvedTotal: 0,
              unreadableTotal: 0,
              requests: [],
            },
            ...keeperToolApprovalsData(),
            ...gqlKeeperAsksListData(),
          },
        })
      }
      return json({})
    })
    await refreshPendingHitl(malformedGateFetch as unknown as typeof fetch)
    expect(hitlSourceStatus.value.gate.kind).toBe('failed')

    const item = {
      approvalId: 'ap-1',
      keeper: 'sangsu',
      toolCallId: 'tc-1',
      tool: 'bash',
      args: '{}',
      question: 'Run?',
      because: 'guard',
      askedAt: 1700000000,
      timeoutSec: 600,
      workspaceId: 'default', pushedToOperator: null,
      revision: '1', viewerCanAnswer: true,
    }
    pendingApprovals.value = [item]
    const unconfirmedFetch = vi.fn(async () =>
      new Response(JSON.stringify({ settled: false, remembered: false }), { status: 200, headers: { 'content-type': 'application/json' } }),
    )
    const badReceipt = await submitFastToolApproval(item, 'approve', unconfirmedFetch as unknown as typeof fetch)
    expect(badReceipt.ok).toBe(false)
    expect(pendingApprovals.value).toHaveLength(1)

    const refused = await submitFastToolApproval(item, 'deny', async () =>
      Response.json({ error: 'refused', code: 'tool_approval_reviewer_unauthorized' }, { status: 403 }))
    expect(refused.ok).toBe(false)
    expect(refused.message).toContain('권한이 없습니다')
    expect(pendingApprovals.value).toEqual([item])

    const rememberedFetch = vi.fn(async () =>
      new Response(JSON.stringify({ settled: false, remembered: true }), { status: 200, headers: { 'content-type': 'application/json' } }),
    )
    const okReceipt = await submitFastToolApproval(item, 'approve', rememberedFetch as unknown as typeof fetch)
    expect(okReceipt.ok).toBe(true)
    expect(pendingApprovals.value).toHaveLength(0)
  })
})
