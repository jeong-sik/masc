import { describe, expect, it, vi } from 'vitest'
import {
  decodeKeeperAsksWire,
  isOpenKeeperAskRow,
} from './hitl-decoders'
import {
  hitlSourceStatus,
  parseKeeperAsksPayload,
  pendingApprovals,
  refreshPendingHitl,
  resetShellStateForTests,
  submitFastToolApproval,
} from '../shell/shell-state'
import { authSession, resetAuthStateForTests } from '../core/auth'
import {
  gqlDashboardGateQueueData,
  gqlKeeperAsksListData,
  isDashboardGateQueueRead,
} from '../test-support/gate-graphql'
import { keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'

describe('Shared HITL wire decoders (SSOT)', () => {
  it('filters answered/resolved/closed/withdrawn/expired asks via closed-set SSOT', () => {
    expect(isOpenKeeperAskRow({ ask_id: 'a1' })).toBe(true)
    expect(isOpenKeeperAskRow({ ask_id: 'a2', state: 'open' })).toBe(true)
    expect(isOpenKeeperAskRow({ ask_id: 'a3', resolution: { state: 'open' } })).toBe(true)
    expect(isOpenKeeperAskRow({ ask_id: 'a4', resolution: { state: 'answered' } })).toBe(false)
    expect(isOpenKeeperAskRow({ ask_id: 'a5', resolution: { state: 'withdrawn' } })).toBe(false)
    expect(isOpenKeeperAskRow({ ask_id: 'a6', state: 'CLOSED' })).toBe(false)
    expect(isOpenKeeperAskRow({ ask_id: 'a7', state: 'expired' })).toBe(false)

    const openShellAsks = parseKeeperAsksPayload(
      {
        asks: [
          { ask_id: 'open-1', keeper: 'alpha', question: 'Deploy?' },
          { ask_id: 'done-1', keeper: 'alpha', question: 'Done', resolution: { state: 'answered' } },
          { ask_id: 'exp-1', keeper: 'alpha', question: 'Old', state: 'expired' },
        ],
      },
      'ws-1',
    )
    expect(openShellAsks.map((a) => a.askId)).toEqual(['open-1'])
  })

  it('enforces strict Channel Gate queue contract across Inbox and Shell and rejects unconfirmed fast approvals', async () => {
    expect(decodeKeeperAsksWire({ asks: [{ ask_id: 'a1', keeper: 'k1', questions: [{ question_id: 'q1', prompt: 'ok?' }] }, { ask_id: 'a2' }] })).toMatchObject({
      ok: true,
      asks: [{ askId: 'a1', keeper: 'k1', promptSummary: 'ok?' }],
    })
    expect(decodeKeeperAsksWire({ open: [] }).ok).toBe(false)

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
      revision: '1',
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
