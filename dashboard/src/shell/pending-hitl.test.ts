import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { FastApprovalStrip } from './fast-approval-strip'
import {
  hitlSourceStatus,
  historicalIncidents,
  pendingApprovals,
  refreshPendingHitl,
  resetShellStateForTests,
  shellToasts,
  submitFastToolApproval,
} from './shell-state'
import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { h } from '../lib/html'
import { makeSignedInSession } from '../test-support/auth-session'
import {
  gqlDashboardGateQueueData,
  gqlKeeperAsksListData,
  isDashboardGateQueueRead,
} from '../test-support/gate-graphql'
import { graphqlOperation } from '../test-support/graphql-request'
import { keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'
import { stillClock } from '../test-support/still-clock'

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

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  resetShellStateForTests()
  resetAuthStateForTests()
})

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

  it('takes another decision on the line once the first got no answer in time, and does not call that a failure', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let sent = 0
    vi.stubGlobal('fetch', (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') sent += 1
      return new Promise<Response>(() => {})
    })
    const clock = stillClock()
    pendingApprovals.value = [item]
    render(h(FastApprovalStrip, {}))
    clock.pass(1_000)
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const pressY = () => act(async () => { fireEvent.keyDown(document.body, { key: 'y', code: 'KeyY' }) })
    const wait = (ms: number) => act(() => vi.advanceTimersByTimeAsync(ms))

    await pressY()
    await wait(DEFAULT_POST_TIMEOUT_MS - 1)
    await pressY()
    expect(sent).toBe(1)
    await wait(1)
    expect(shellToasts.value.map(({ tone, message }) => [tone, message.includes('실패')])).toEqual([['error', false]])
    expect(pendingApprovals.value).toEqual([item])
    await pressY()
    expect(sent).toBe(2)
  })

  it('looks once whether a decision without an answer was taken, and tells the same of it everywhere', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        sent.push('decision')
        return new Promise<Response>(() => {})
      }
      const read = graphqlOperation(input, init)
      if (read === null) return new Response(null, { status: 404 })
      sent.push(read)
      // The server took the decision, and its answer was lost.
      return Response.json({ data: keeperToolApprovalsData([]) })
    })
    const clock = stillClock()
    pendingApprovals.value = [item]
    const { container } = render(h(FastApprovalStrip, {}))
    clock.pass(1_000)
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    await act(async () => { fireEvent.keyDown(document.body, { key: 'y', code: 'KeyY' }) })
    await act(() => vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS))
    vi.useRealTimers()

    await waitFor(() => expect(container.querySelector('[data-testid="fast-approval-strip"]')).toBeNull())
    expect(sent).toEqual(['decision', 'KeeperToolApprovalsQuery'])
    expect(historicalIncidents.value.map((incident) => incident.detail)).toEqual(shellToasts.value.map((toast) => toast.message))
  })
})
