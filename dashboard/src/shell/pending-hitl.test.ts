import { toolReceipt } from '../test-support/keeper-decision'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { FastApprovalStrip } from './fast-approval-strip'
import { mutationOutbox } from '../core/mutation-outbox'
import { toolDecisionPhase, toolDecisionTarget } from './inbox-decisions'
import {
  historicalIncidents,
  hitlLoading,
  hitlSourceStatus,
  pendingApprovals,
  refreshPendingHitl,
  resetShellStateForTests,
  shellToasts,
  submitFastToolApproval,
} from './shell-state'
import { readKeeperToolApprovals } from '../api/keeper-tool-approvals'
import { keeperPortraitUrl } from '../components/keeper-badge'
import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { h } from '../lib/html'
import { resetPortraitCacheForTests } from '../lib/portrait-cache'
import { makeSignedInSession, withWorkspaceRead } from '../test-support/auth-session'
import {
  gqlDashboardGateQueueData,
  gqlKeeperAsksListData,
  isDashboardGateQueueRead,
} from '../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'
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
  revision: 'ap-1:1700000000', viewerCanAnswer: true,
}

// The badge reads its image on the first render. It never reads the approval queue.
function installStripFetch(approvalFetch: typeof fetch) {
  const fetchImpl: typeof fetch = async (input, init) => {
    if (init?.method === 'GET' && String(input) === keeperPortraitUrl(item.keeper)) {
      return new Response(null, { status: 404 })
    }
    return approvalFetch(input, init)
  }
  vi.stubGlobal('fetch', fetchImpl)
}

afterEach(() => {
  cleanup()
  resetPortraitCacheForTests()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  resetShellStateForTests()
  resetAuthStateForTests()
})

describe('pending approvals in the Shell', () => {
  it('only reopens the returned tool approval revision and does not repeat a decision', async () => {
    authSession.value = makeSignedInSession()
    const send = vi.fn(async () => ({
      ok: false as const, error: { kind: 'network' as const, status: null, code: 'lost', message: 'lost', retryable: true },
    }))
    const submit = (revision: string) => mutationOutbox.submit({
      domain: 'approval', actionKind: 'tool_approval',
      targetId: toolDecisionTarget({ ...item, revision }), payload: { decision: 'approve' },
    }, send)
    const other = 'ap-1:1700000001'
    await submit(item.revision)
    await submit(other)
    await refreshPendingHitl(async () => Response.json({
      data: keeperToolApprovalsData([{ keeperName: item.keeper, askedAt: item.askedAt }]),
    }), { sources: ['approvals'] })
    expect(send).toHaveBeenCalledTimes(2)
    expect(await submit(other)).toMatchObject({ outcome: 'blocked_reconciling' })
    expect(await submit(item.revision)).toMatchObject({ outcome: 'reconciling' })
    expect(send).toHaveBeenCalledTimes(3)
  })

  it.each([
    ['another Keeper', { keeper: 'waiting-elsewhere' }, 200],
    ['another tool call', { tool_call_id: 'tc-2' }, 200],
    ['another approval', { approval_id: 'ap-2' }, 200],
    ['another operator', { actor: 'another' }, 200],
    ['no operator', { actor: undefined }, 200],
    ['the opposite decision', { decision: 'deny' }, 200],
    ['both outcomes', { remembered: true }, 200],
    ['a partial reply', { remembered: undefined }, 200],
    ['a conflicting refusal', { ok: false }, 200],
    ['an accepted request', {}, 202],
  ] as const)('keeps the call pending on %s and rechecks before another decision', async (_case, patch, status) => {
    authSession.value = makeSignedInSession({ accountId: 'operator-2' })
    mutationOutbox.clearAll()
    pendingApprovals.value = [item]
    const writes: unknown[] = []
    let reads = 0
    let answer!: (res: Response) => void
    const waiting = new Promise<Response>(resolve => { answer = resolve })
    const fetchImpl: typeof fetch = async (input, init) => {
      if (isKeeperToolApprovalsRead(String(input))) {
        reads++
        return waiting
      }
      const body = JSON.parse(String(init?.body))
      writes.push(body)
      return Response.json({ ...toolReceipt(body, 'settled', 'operator-2'), ...patch }, { status })
    }
    const result = await submitFastToolApproval(item, 'approve', fetchImpl)
    expect(result).toMatchObject({ ok: false, rechecking: true })
    expect(pendingApprovals.value).toEqual([item])
    expect(toolDecisionPhase(item)).toBe('rechecking')
    expect(mutationOutbox.isTargetReconciling('approval', toolDecisionTarget(item))).toBe(true)
    expect((await submitFastToolApproval(item, 'deny', fetchImpl)).ok).toBe(false)
    expect(writes).toEqual([{ name: 'sangsu', tool_call_id: 'tc-1', approval_id: 'ap-1', decision: 'approve' }])
    expect(shellToasts.value.some(t => t.tone === 'success')).toBe(false)
    answer(Response.json({ data: keeperToolApprovalsData([{ ...item, keeperName: item.keeper }]) }))
    await vi.waitFor(() => expect(toolDecisionPhase(item)).toBeUndefined())
    expect(mutationOutbox.isTargetReconciling('approval', toolDecisionTarget(item))).toBe(false)
    expect(reads).toBe(1)
    expect(writes).toHaveLength(1)
  })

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
              total: 0,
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
    const badReceipt = await submitFastToolApproval(item, 'approve', async input =>
      isKeeperToolApprovalsRead(String(input))
        ? Response.json({ data: {} })
        : Response.json({ settled: false, remembered: false }))
    expect(badReceipt.ok).toBe(false)
    await vi.waitFor(() => expect(hitlSourceStatus.value.approvals.kind).toBe('failed'))
    expect(pendingApprovals.value).toEqual([item])
    expect(toolDecisionPhase(item)).toBe('rechecking')
    await refreshPendingHitl(async () => Response.json({
      data: keeperToolApprovalsData([{ ...item, keeperName: item.keeper }]),
    }), { sources: ['approvals'] })
    expect(pendingApprovals.value).toEqual([item])

    expect(toolDecisionPhase(item)).toBeUndefined()
    const refused = await submitFastToolApproval(item, 'deny', withWorkspaceRead(authSession.peek(), async () =>
      Response.json({ error: 'refused', code: 'tool_approval_reviewer_unauthorized' }, { status: 403 })))
    expect(refused).toMatchObject({ ok: false, tone: 'error' })
    expect(pendingApprovals.value).toEqual([item])

    const rememberedFetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) =>
      Response.json(toolReceipt(JSON.parse(String(init?.body)), 'remembered')),
    )
    const okReceipt = await submitFastToolApproval(item, 'approve', rememberedFetch as unknown as typeof fetch)
    expect(okReceipt.ok).toBe(true)
    expect(pendingApprovals.value).toHaveLength(0)
  })

  it.each([false, true])('checks the queue after a timeout and accepts a new press only if still pending (%s)', async stillPending => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let sent = 0
    const reads: boolean[] = []
    installStripFetch(async (input, init) => {
      if (init?.method === 'POST') {
        sent += 1
        return sent === 1 ? new Promise<Response>(() => {}) : Response.json(toolReceipt(JSON.parse(String(init.body))))
      }
      reads.push(isKeeperToolApprovalsRead(String(input)))
      return Response.json({ data: keeperToolApprovalsData(stillPending ? [{ ...item, keeperName: item.keeper }] : []) })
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
    expect(reads).toEqual([])
    await wait(1)
    expect(sent).toBe(1)
    expect(reads).toEqual([true])
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['warning'])
    expect(historicalIncidents.value[0]).toMatchObject({
      source: 'approvals', severity: 'warn', detail: shellToasts.value[0]?.message,
    })
    expect(pendingApprovals.value).toEqual(stillPending ? [item] : [])
    await pressY()
    expect(sent).toBe(stillPending ? 2 : 1)
  })

  it('claims a tool before a second call and keeps a new session locked when the old receipt arrives', async () => {
    authSession.value = makeSignedInSession()
    pendingApprovals.value = [item]
    const hold = () => {
      let finish!: (reply: Response) => void
      const reply = new Promise<Response>(resolve => { finish = resolve })
      const fetchImpl = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => reply)
      return { fetchImpl, finish: () => finish(Response.json(toolReceipt(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))))) }
    }
    const old = hold()
    const next = hold()
    const duplicate = vi.fn(async () => Response.error())
    const before = submitFastToolApproval(item, 'deny', old.fetchImpl)
    try {
      const second = submitFastToolApproval(item, 'approve', duplicate)
      expect((await second).ok).toBe(false)
      expect(duplicate).not.toHaveBeenCalled()
      bumpSessionEpoch()
      pendingApprovals.value = [{ ...item }]
      const current = submitFastToolApproval(item, 'approve', next.fetchImpl)
      old.finish()
      expect((await before).ok).toBe(false)
      expect(pendingApprovals.value).toEqual([item])
      expect((await submitFastToolApproval(item, 'deny', duplicate)).ok).toBe(false)
      expect(duplicate).not.toHaveBeenCalled()
      next.finish()
      expect((await current).ok).toBe(true)
      expect(pendingApprovals.value).toEqual([])
      expect(old.fetchImpl).toHaveBeenCalledOnce()
      expect(next.fetchImpl).toHaveBeenCalledOnce()
    } finally {
      old.finish()
      next.finish()
    }
  })

  it('blocks a second press while rechecking and retries only the read after a failed lookup', async () => {
    authSession.value = makeSignedInSession()
    pendingApprovals.value = [item]
    let release!: (reply: Response) => void
    const slow = new Promise<Response>(resolve => { release = resolve })
    const decisions: unknown[] = []
    let reads = 0
    const fetchImpl: typeof fetch = async (input, init) => {
      if (isKeeperToolApprovalsRead(String(input))) {
        reads += 1
        if (reads === 1) return slow
        return Response.json({ data: keeperToolApprovalsData([{ ...item, keeperName: item.keeper }]) })
      }
      decisions.push(JSON.parse(String(init?.body)))
      return decisions.length === 1
        ? Response.json({ error: 'delivery failed' }, { status: 503 })
        : Response.json(toolReceipt(decisions.at(-1)))
    }
    installStripFetch(fetchImpl)
    const clock = stillClock()
    const view = render(h(FastApprovalStrip, {}))
    clock.pass(1_000)
    const press = (key: 'y' | 'n') => act(async () => {
      fireEvent.keyDown(document.body, { key, code: 'Key' + key.toUpperCase() })
    })
    await press('y')
    await vi.waitFor(() => expect(reads).toBe(1))
    await press('y')
    await press('n')
    expect((await submitFastToolApproval(item, 'approve', fetchImpl)).ok).toBe(false)
    expect(decisions).toHaveLength(1)
    await act(async () => { release(Response.json({ data: {} })) })
    const retry = await view.findByRole('button', { name: '승인 목록 다시 읽기' })
    await press('y')
    expect(decisions).toHaveLength(1)
    await act(async () => { fireEvent.click(retry) })
    await vi.waitFor(() => expect(pendingApprovals.value).toEqual([item]))
    expect(reads).toBe(2)
    expect(decisions).toHaveLength(1)
    clock.pass(1_000)
    await press('n')
    expect(decisions).toMatchObject([{ decision: 'approve' }, { decision: 'deny' }])
    await vi.waitFor(() => expect(pendingApprovals.value).toEqual([]))
  })

  it.each([false, true])('ignores an older read shared with Inbox after a possible save (observer notice: %s)', async notice => {
    authSession.value = makeSignedInSession()
    pendingApprovals.value = [item]
    let releaseOlder!: () => void
    let releaseRecheck!: () => void
    const older = new Promise<void>(resolve => { releaseOlder = resolve })
    const recheck = new Promise<void>(resolve => { releaseRecheck = resolve })
    let posts = 0
    let reads = 0
    const fetchImpl: typeof fetch = async (input, init) => {
      if (init?.method === 'POST') {
        posts += 1
        return Response.json({ error: 'delivery failed' }, { status: 503 })
      }
      if (!isKeeperToolApprovalsRead(String(input))) throw new Error('unexpected read')
      reads += 1
      if (reads === 1) {
        await older
        return Response.json({ data: keeperToolApprovalsData([{ approvalId: item.approvalId }]) })
      }
      if (reads === 2) await recheck
      return Response.json({ data: keeperToolApprovalsData() })
    }
    const shell = refreshPendingHitl(fetchImpl, { sources: ['approvals'] })
    await vi.waitFor(() => expect(reads).toBe(1))
    const inbox = readKeeperToolApprovals({ fetchImpl })
    try {
      const result = await submitFastToolApproval(item, 'deny', fetchImpl)
      expect(result.ok).toBe(false)
      expect(historicalIncidents.value[0]).toMatchObject({
        source: 'approvals', severity: 'warn', detail: result.message,
      })
      await vi.waitFor(() => expect(reads).toBe(2))
      expect(pendingApprovals.value).toEqual([item])
      expect(toolDecisionPhase(item)).toBe('rechecking')
      const frame = notice ? refreshPendingHitl(fetchImpl, { sources: ['approvals'] }) : undefined
      releaseRecheck()
      await vi.waitFor(() => expect(hitlLoading.value).toBe(false))
      await frame
      expect(pendingApprovals.value).toEqual([])
    } finally {
      releaseRecheck()
      releaseOlder()
      await Promise.all([shell, inbox])
    }
    expect(hitlLoading.value).toBe(false)
    expect(pendingApprovals.value).toEqual([])
    expect(reads).toBe(notice ? 3 : 2)
    expect(posts).toBe(1)
  })

  it('records an explicit refusal without resending or rechecking the decision', async () => {
    authSession.value = makeSignedInSession()
    pendingApprovals.value = [item]
    const methods: (string | undefined)[] = []
    const result = await submitFastToolApproval(item, 'deny', async (_input, init) => {
      methods.push(init?.method)
      return Response.json({ code: 'tool_approval_review_pending', error: 'pending' }, { status: 503 })
    })
    expect(result.ok).toBe(false)
    expect(historicalIncidents.value[0]).toMatchObject({
      source: 'approvals', severity: 'error', detail: result.message,
    })
    expect(pendingApprovals.value).toEqual([item])
    expect(methods).toEqual(['POST'])
  })
})
