import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  registerWorkspaceTargets,
  resetAuthStateForTests,
  selectWorkspace,
} from './auth'
import {
  MutationOutbox,
  buildOutboxFingerprint,
  canonicalizePayload,
  classifyOutboxApiError,
  currentOutboxAccountKey,
  digestPayload,
  mutationOutbox,
  type OutboxMutationDomain,
} from './mutation-outbox'
import { ResourceCache } from './resource-cache'
import { SERVER_BOOTING_CODE } from './server-boot'
import { bumpPermissionRevision, type ApiError } from './transport'
import { resolveGateApproval } from '../api/dashboard-gate'
import { scheduleTarget } from '../lib/schedule-target'
import { pruneSchedules } from '../api/dashboard-schedule'
import { err, ok, type Result } from '../lib/result'
import { makeSignedInSession } from '../test-support/auth-session'
import { askTarget } from '../api/keeper-asks'
import { sendAskAnswer } from '../workspaces/work/ask-answer'
import { recordMeasurement } from '../workspaces/work/goal-measurement-entry'
import { addScheduleNote } from '../workspaces/work/schedule-notes'
import { writeSchedule } from '../workspaces/work/schedule-write'
import { deleteTask } from '../workspaces/work/task-deletion'
import { cancelTask, linkGoal } from '../workspaces/work/task-operation'

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function makeError(overrides: Partial<ApiError>): ApiError {
  return {
    kind: 'network',
    status: null,
    code: 'network_error',
    message: 'connection lost',
    retryable: true,
    ...overrides,
  }
}

describe('core/mutation-outbox', () => {
  let outbox: MutationOutbox
  let clockMs: number

  beforeEach(() => {
    clockMs = 1_700_000_000_000
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin', csrfToken: 'csrf-a' })
    mutationOutbox.clearAll()
    outbox = new MutationOutbox(() => clockMs)
  })

  afterEach(() => {
    outbox.dispose()
    mutationOutbox.clearAll()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('unlocks only attempts observed before the read even when a retry has the same payload and clock time', async () => {
    const submit = (targetId: string, confirmRetry = false) => outbox.submit(
      { domain: 'approval', actionKind: 'ask_answer', targetId, payload: { value: 'yes' }, confirmRetry },
      async () => err(makeError({})),
    )
    const before = outbox.captureRead('approval', ['ask_answer'])
    await submit('a')
    await submit('b')
    const first = outbox.captureRead('approval', ['ask_answer', 'gate_resolve'])
    expect(before.release(['ask_answer'], ['a', 'b'])).toBe(0)
    expect(first.release(['gate_resolve'], ['a'])).toBe(0)
    expect(first.release(['ask_answer'], ['no such row'])).toBe(0)
    expect(await submit('a')).toMatchObject({ outcome: 'blocked_reconciling' })
    await submit('a', true)
    expect(first.release(['ask_answer'], ['a', 'b'])).toBe(1)
    expect(await submit('a')).toMatchObject({ outcome: 'blocked_reconciling' })
    expect(outbox.isTargetReconciling('approval', 'b')).toBe(false)
    const fresh = outbox.captureRead('approval', ['ask_answer'])
    expect(fresh.release(['ask_answer'], ['a'])).toBe(1)
    expect(await submit('a')).toMatchObject({ outcome: 'reconciling' })
  })

  it('produces deterministic canonical fingerprints independent of object key order', () => {
    const a = { z: 1, nested: { b: 'two', a: 'one' }, skipped: undefined }
    const b = { nested: { a: 'one', b: 'two' }, z: 1 }
    expect(canonicalizePayload(a)).toBe(canonicalizePayload(b))
    expect(digestPayload(a)).toBe(digestPayload(b))

    const accountKey = currentOutboxAccountKey()
    const fp1 = buildOutboxFingerprint({
      accountKey,
      sessionEpoch: 1,
      domain: 'approval',
      actionKind: 'gate_resolve',
      targetId: 'gate-1',
      payloadDigest: digestPayload(a),
    })
    const fp2 = buildOutboxFingerprint({
      accountKey,
      sessionEpoch: 1,
      domain: 'approval',
      actionKind: 'gate_resolve',
      targetId: 'gate-1',
      payloadDigest: digestPayload(b),
    })
    const fpDifferentEpoch = buildOutboxFingerprint({
      accountKey,
      sessionEpoch: 2,
      domain: 'approval',
      actionKind: 'gate_resolve',
      targetId: 'gate-1',
      payloadDigest: digestPayload(a),
    })
    expect(fp1).toBe(fp2)
    expect(fp1).not.toBe(fpDifferentEpoch)
  })

  it('(a) deduplicates rapid double-clicks while in flight with zero duplicate network writes', async () => {
    const flight = deferred<Result<{ approved: true }, ApiError>>()
    const execute = vi.fn(() => flight.promise)

    const p1 = outbox.submit(
      {
        domain: 'approval',
        actionKind: 'gate_resolve',
        targetId: 'gate-42',
        payload: { id: 'gate-42', decision: 'approve' },
      },
      execute,
    )
    const p2 = outbox.submit(
      {
        domain: 'approval',
        actionKind: 'gate_resolve',
        targetId: 'gate-42',
        payload: { decision: 'approve', id: 'gate-42' },
      },
      execute,
    )

    expect(execute).toHaveBeenCalledTimes(1)
    expect(outbox.isTargetInFlight('approval', 'gate-42')).toBe(true)
    expect(outbox.inFlightEntries.value).toHaveLength(1)
    expect(outbox.entryForTarget('approval', 'gate-42')?.state.kind).toBe('in_flight')

    clockMs += 50
    flight.resolve(ok({ approved: true }))
    const [r1, r2] = await Promise.all([p1, p2])

    expect(r1.ok).toBe(true)
    expect(r2.ok).toBe(true)
    if (r1.ok && r2.ok) {
      expect(r1.deduplicated).toBe(false)
      expect(r2.deduplicated).toBe(true)
      expect(r1.value).toEqual({ approved: true })
      expect(r2.value).toEqual({ approved: true })
      expect(r1.entry.state.kind).toBe('confirmed')
    }
    expect(execute).toHaveBeenCalledTimes(1)
    expect(outbox.isTargetInFlight('approval', 'gate-42')).toBe(false)
  })

  it('(a) blocks conflicting concurrent actions on the same target while allowing distinct targets', async () => {
    const approveFlight = deferred<Result<{ decision: string }, ApiError>>()
    const otherTargetFlight = deferred<Result<{ decision: string }, ApiError>>()
    const execApprove = vi.fn(() => approveFlight.promise)
    const execReject = vi.fn(async () => ok({ decision: 'reject' }))
    const execOther = vi.fn(() => otherTargetFlight.promise)

    const pApprove = outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-1', payload: { decision: 'approve' } },
      execApprove,
    )
    const pRejectSameTarget = outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-1', payload: { decision: 'reject' } },
      execReject,
    )
    const pOtherTarget = outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-2', payload: { decision: 'approve' } },
      execOther,
    )

    const blocked = await pRejectSameTarget
    expect(blocked.ok).toBe(false)
    if (!blocked.ok) {
      expect(blocked.outcome).toBe('blocked_in_flight')
      expect(blocked.error.code).toBe('outbox_target_in_flight')
    }
    expect(execReject).not.toHaveBeenCalled()
    expect(execApprove).toHaveBeenCalledTimes(1)
    expect(execOther).toHaveBeenCalledTimes(1)

    approveFlight.resolve(ok({ decision: 'approve' }))
    otherTargetFlight.resolve(ok({ decision: 'approve' }))
    expect((await pApprove).ok).toBe(true)
    expect((await pOtherTarget).ok).toBe(true)
  })

  it.each<OutboxMutationDomain>(['approval', 'task', 'goal', 'schedule', 'board_pin'])(
    '(b) NEVER auto-resends %s on reconnect after transport loss and keeps explicit reconciling state',
    async (domain) => {
      const execute = vi.fn<() => Promise<Result<string, ApiError>>>(async () =>
        err(makeError({ kind: 'network', code: 'network_error', message: 'offline' })),
      )
      const needsRead = vi.fn()
      const disposeReconnect = outbox.installReconnectObserver(needsRead)

      try {
        const first = await outbox.submit(
          {
            domain,
            actionKind: `${domain}_write`,
            targetId: `${domain}-item-1`,
            expectedRevision: 'rev-1',
            payload: { op: domain },
          },
          execute,
        )
        expect(first.ok).toBe(false)
        if (!first.ok) {
          expect(first.outcome).toBe('reconciling')
          expect(first.entry?.state.kind).toBe('reconciling')
          if (first.entry?.state.kind === 'reconciling') {
            expect(first.entry.state.reconnectObserved).toBe(false)
          }
        }
        expect(execute).toHaveBeenCalledTimes(1)
        expect(outbox.isTargetReconciling(domain, `${domain}-item-1`)).toBe(true)

        // Trigger both direct handleReconnect() and browser `online` event
        clockMs += 1_000
        const observed = outbox.handleReconnect(needsRead)
        expect(observed).toHaveLength(1)
        expect(observed[0]?.state.kind).toBe('reconciling')
        if (observed[0]?.state.kind === 'reconciling') {
          expect(observed[0].state.reconnectObserved).toBe(true)
        }
        if (typeof window !== 'undefined') {
          window.dispatchEvent(new Event('online'))
        }

        // ABSOLUTE INVARIANT: ZERO auto-resends on reconnect!
        expect(execute).toHaveBeenCalledTimes(1)
        expect(needsRead).toHaveBeenCalled()
        expect(outbox.isTargetReconciling(domain, `${domain}-item-1`)).toBe(true)

        // Unconfirmed retry without authoritative server re-read or explicit confirmation is blocked
        const blockedRetry = await outbox.submit(
          {
            domain,
            actionKind: `${domain}_write`,
            targetId: `${domain}-item-1`,
            expectedRevision: 'rev-1',
            payload: { op: domain },
          },
          execute,
        )
        expect(blockedRetry.ok).toBe(false)
        if (!blockedRetry.ok) {
          expect(blockedRetry.outcome).toBe('blocked_reconciling')
          expect(blockedRetry.error.code).toBe('outbox_reconciling')
        }
        expect(execute).toHaveBeenCalledTimes(1)

        // Authoritative server re-read reveals state did not apply -> clears lock so user may retry
        expect(
          outbox.reconcileByObservedRevision(domain, `${domain}-item-1`, 'rev-1', {
            authoritativeRead: true,
          }),
        ).toBe('cleared_not_applied')
        expect(outbox.isTargetReconciling(domain, `${domain}-item-1`)).toBe(false)

        execute.mockResolvedValueOnce(ok('applied'))
        const deliberateRetry = await outbox.submit(
          {
            domain,
            actionKind: `${domain}_write`,
            targetId: `${domain}-item-1`,
            expectedRevision: 'rev-1',
            payload: { op: domain },
          },
          execute,
        )
        expect(deliberateRetry.ok).toBe(true)
        expect(execute).toHaveBeenCalledTimes(2)
      } finally {
        disposeReconnect()
      }
    },
  )

  it('(b) reconciles Board Pin by observed revision when server already applied the toggle', async () => {
    const execute = vi.fn<() => Promise<Result<boolean, ApiError>>>(async () =>
      err(makeError({ kind: 'timeout', status: null, code: 'request_timeout', message: 'timed out' })),
    )

    const outcome = await outbox.submit(
      {
        domain: 'board_pin',
        actionKind: 'set_board_post_pinned',
        targetId: 'post-77',
        expectedRevision: 'pinned:false',
        payload: { postId: 'post-77', pinned: true },
      },
      execute,
    )
    expect(outcome.ok).toBe(false)
    if (!outcome.ok) expect(outcome.outcome).toBe('reconciling')

    // Authoritative server re-read observes pinned:true (revision moved past pinned:false)
    expect(
      outbox.reconcileByObservedRevision('board_pin', 'post-77', 'pinned:true', {
        authoritativeRead: true,
      }),
    ).toBe('confirmed_moved')
    expect(outbox.isTargetReconciling('board_pin', 'post-77')).toBe(false)
    expect(outbox.entryForTarget('board_pin', 'post-77')?.state.kind).toBe('confirmed')
  })

  it('(b) allows explicit user confirmRetry: true past a reconciling entry when user deliberately confirms', async () => {
    const execute = vi.fn<() => Promise<Result<string, ApiError>>>()
      .mockResolvedValueOnce(err(makeError({ kind: 'server', status: 502, code: 'bad_gateway', message: '502' })))
      .mockResolvedValueOnce(ok('committed'))

    const first = await outbox.submit(
      { domain: 'schedule', actionKind: 'schedule_create', targetId: 'sched-9', payload: { id: 'sched-9' } },
      execute,
    )
    expect(first.ok).toBe(false)
    if (!first.ok) expect(first.outcome).toBe('reconciling')

    const second = await outbox.submit(
      {
        domain: 'schedule',
        actionKind: 'schedule_create',
        targetId: 'sched-9',
        payload: { id: 'sched-9' },
        confirmRetry: true,
      },
      execute,
    )
    expect(second.ok).toBe(true)
    expect(execute).toHaveBeenCalledTimes(2)
  })

  it('(c) surfaces confirmed 4xx and typed pre-effect refusals as honest rejected state (never reconciling)', async () => {
    const rejectedCases: ApiError[] = [
      makeError({ kind: 'validation', status: 400, code: 'bad_request', retryable: false }),
      makeError({ kind: 'unauthorized', status: 401, code: 'unauthorized', retryable: false }),
      makeError({ kind: 'forbidden', status: 403, code: 'forbidden', retryable: false }),
      makeError({ kind: 'csrf_rejected', status: 403, code: 'csrf_invalid', retryable: false }),
      makeError({ kind: 'not_found', status: 404, code: 'not_found', retryable: false }),
      makeError({ kind: 'conflict_cas', status: 409, code: 'conflict_cas', retryable: false }),
      makeError({ kind: 'validation', status: 422, code: 'unprocessable', retryable: false }),
      makeError({ kind: 'server', status: 503, code: SERVER_BOOTING_CODE, retryable: true }),
      makeError({ kind: 'server', status: 503, code: 'tool_approval_review_pending', retryable: true }),
    ]

    for (const [idx, error] of rejectedCases.entries()) {
      expect(classifyOutboxApiError(error)).toBe('rejected')
      const res = await outbox.submit(
        { domain: 'task', actionKind: 'task_cancel', targetId: `task-${idx}`, payload: { idx } },
        async () => err(error),
      )
      expect(res.ok).toBe(false)
      if (!res.ok) {
        expect(res.outcome).toBe('rejected')
        expect(res.entry?.state.kind).toBe('rejected')
      }
      expect(outbox.isTargetReconciling('task', `task-${idx}`)).toBe(false)
    }

    // Unknown outcomes MUST classify as reconciling (including HTTP 408 timeout and generic 500/503)
    const reconcilingCases: ApiError[] = [
      makeError({ kind: 'network', status: null }),
      makeError({ kind: 'timeout', status: null }),
      makeError({ kind: 'validation', status: 408, code: 'request_timeout', retryable: true }),
      makeError({ kind: 'server', status: 500, code: 'internal_error', retryable: true }),
      makeError({ kind: 'server', status: 503, code: 'service_unavailable', retryable: true }),
      makeError({ kind: 'decode', status: 200, code: 'invalid_json', retryable: false }),
      makeError({ kind: 'aborted', status: null, code: 'aborted', retryable: false }),
    ]
    for (const error of reconcilingCases) {
      expect(classifyOutboxApiError(error)).toBe('reconciling')
    }
  })

  it('(d) isolates outbox across account switch, role change, workspace switch, and sessionEpoch bump with zero cross-account bleed', async () => {
    const accountAFlight = deferred<Result<string, ApiError>>()

    // Account A leaves one write in_flight and one write reconciling
    const pendingA = outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-shared', payload: { decision: 'approve' } },
      () => accountAFlight.promise,
    )
    const reconcilingA = await outbox.submit(
      { domain: 'task', actionKind: 'task_cancel', targetId: 'task-shared', payload: { reason: 'done' } },
      async () => err(makeError({ kind: 'network', message: 'drop' })),
    )
    expect(reconcilingA.ok).toBe(false)
    expect(outbox.entries.value).toHaveLength(2)
    expect(outbox.hasReconciling()).toBe(true)

    // Switch to Account B (even without manual bumpSessionEpoch, authSession transition isolates immediately)
    authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'admin', csrfToken: 'csrf-b' })
    expect(outbox.entries.value).toHaveLength(0)
    expect(outbox.hasReconciling()).toBe(false)
    expect(outbox.isTargetInFlight('approval', 'gate-shared')).toBe(false)
    expect(outbox.isTargetReconciling('task', 'task-shared')).toBe(false)

    // Account A's in-flight write settles late: MUST be dropped as epoch_stale with ZERO bleed into Account B
    accountAFlight.resolve(ok('late-a'))
    const settledA = await pendingA
    expect(settledA.ok).toBe(false)
    if (!settledA.ok) expect(settledA.outcome).toBe('epoch_stale')
    expect(outbox.entries.value).toHaveLength(0)

    // Reconnect under Account B sees ZERO reconciling entries from Account A
    const reconnectSeen = vi.fn()
    expect(outbox.handleReconnect(reconnectSeen)).toEqual([])
    expect(reconnectSeen).not.toHaveBeenCalled()

    // Account B can cleanly submit on the same target IDs without interference from Account A
    const bResult = await outbox.submit(
      { domain: 'task', actionKind: 'task_cancel', targetId: 'task-shared', payload: { reason: 'done' } },
      async () => ok('b-cancelled'),
    )
    expect(bResult.ok).toBe(true)
    expect(outbox.entries.value).toHaveLength(1)

    // sessionEpoch bump clears Account B's outbox immediately
    bumpSessionEpoch()
    expect(outbox.entries.value).toHaveLength(0)

    // Role change (admin -> worker) isolates outbox
    await outbox.submit(
      { domain: 'goal', actionKind: 'goal_pause', targetId: 'g-1', payload: { action: 'pause' } },
      async () => err(makeError({ kind: 'timeout' })),
    )
    expect(outbox.hasReconciling('goal')).toBe(true)
    authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'worker', csrfToken: 'csrf-b' })
    expect(outbox.entries.value).toHaveLength(0)

    // Workspace switch isolates outbox
    registerWorkspaceTargets([
      { id: 'default', label: 'Default' },
      { id: 'ws-2', label: 'Second' },
    ])
    await outbox.submit(
      { domain: 'board_pin', actionKind: 'set_board_post_pinned', targetId: 'p-1', payload: { pinned: true } },
      async () => err(makeError({ kind: 'network' })),
    )
    expect(outbox.hasReconciling('board_pin')).toBe(true)
    // Transient same-epoch 503 (`unavailable`) MUST preserve active reconciling locks
    authSession.value = { kind: 'unavailable', reason: 'HTTP 503' }
    expect(outbox.hasReconciling('board_pin')).toBe(true)
    expect(outbox.isTargetReconciling('board_pin', 'p-1')).toBe(true)

    // Returning from `unavailable` to a different account clears immediately
    authSession.value = makeSignedInSession({ accountId: 'acct-c', role: 'worker', csrfToken: 'csrf-c' })
    expect(outbox.entries.value).toHaveLength(0)

    // Permission revision bump clears outbox reactively
    await outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-perm', payload: { decision: 'approve' } },
      async () => err(makeError({ kind: 'network' })),
    )
    expect(outbox.hasReconciling('approval')).toBe(true)
    bumpPermissionRevision()
    expect(outbox.entries.value).toHaveLength(0)

    // Action-kind-scoped reconcileDomain does NOT over-clear sibling sources sharing a domain
    await outbox.submit(
      { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-only', payload: { decision: 'approve' } },
      async () => err(makeError({ kind: 'network' })),
    )
    await outbox.submit(
      { domain: 'approval', actionKind: 'ask_answer', targetId: 'ask-only', payload: { answers: [] } },
      async () => err(makeError({ kind: 'network' })),
    )
    expect(outbox.reconcileDomain('approval', 'not_applied', { actionKinds: ['ask_answer'] })).toBe(1)
    expect(outbox.isTargetReconciling('approval', 'ask-only')).toBe(false)
    expect(outbox.isTargetReconciling('approval', 'gate-only')).toBe(true)

    // Pre-write read (readStartedAt earlier than entry.updatedAt) MUST NOT unlock reconciling entries
    const gateEntry = outbox.entryForTarget('approval', 'gate-only')!
    expect(
      outbox.reconcileDomain('approval', 'not_applied', {
        actionKinds: ['gate_resolve'],
        readStartedAt: gateEntry.updatedAt - 1,
      }),
    ).toBe(0)
    expect(outbox.isTargetReconciling('approval', 'gate-only')).toBe(true)

    // Filtered/paginated read (targetIds excluding off-page target) MUST NOT unlock off-page target
    expect(
      outbox.reconcileDomain('approval', 'not_applied', {
        actionKinds: ['gate_resolve'],
        readStartedAt: gateEntry.updatedAt,
        targetIds: ['other-gate'],
      }),
    ).toBe(0)
    expect(outbox.isTargetReconciling('approval', 'gate-only')).toBe(true)

    // Post-write read observing the target DOES reconcile cleanly
    expect(
      outbox.reconcileDomain('approval', 'not_applied', {
        actionKinds: ['gate_resolve'],
        readStartedAt: gateEntry.updatedAt,
        targetIds: ['gate-only'],
      }),
    ).toBe(1)
    expect(outbox.isTargetReconciling('approval', 'gate-only')).toBe(false)

    selectWorkspace('ws-2')
    expect(outbox.entries.value).toHaveLength(0)
  })

  it('wires Approval/Gate, Task, Goal, and Schedule write helpers through the shared Tier-2 outbox', async () => {
    const gateGate = deferred<Response>()
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/dashboard/gate/resolve') return gateGate.promise
      if (url === '/api/v1/dashboard/tasks/cancel') {
        return new Response(JSON.stringify({ ok: true, task_id: 't-1', action: 'cancel', noop: false }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      if (url === '/api/v1/tasks/t-2/link-goal') {
        return new Response(JSON.stringify({ error: 'Already_assigned' }), {
          status: 409,
          headers: { 'content-type': 'application/json' },
        })
      }
      if (url === '/api/v1/dashboard/tasks/delete') {
        return Promise.reject(new TypeError('Failed to fetch'))
      }
      if (url === '/mcp') {
        return new Response(
          JSON.stringify({
            jsonrpc: '2.0',
            id: 'ignored',
            result: { content: [{ type: 'text', text: '{"status":"ok"}' }] },
          }),
          { status: 502, headers: { 'content-type': 'application/json' } },
        )
      }
      if (url === '/api/v1/tools/masc_schedule_note_add') {
        return new Response(JSON.stringify({ error: 'denied' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        })
      }
      if (url === '/api/v1/keepers/ask-answer') {
        return Promise.reject(new TypeError('network down'))
      }
      if (url.startsWith('/api/v1/dashboard/schedule/prune')) {
        return Promise.reject(new TypeError('network down'))
      }
      if (url === '/api/v1/tools/masc_schedule_cancel') {
        return Promise.reject(new TypeError('network down'))
      }
      throw new Error(`unexpected url: ${url}`)
    })
    vi.stubGlobal('fetch', fetchMock)

    // 1. Gate Approval double-click dedupe -> only 1 POST
    const g1 = resolveGateApproval('gate-99', { decision: 'approve', rememberRule: false })
    const g2 = resolveGateApproval('gate-99', { decision: 'approve', rememberRule: false })
    expect(mutationOutbox.isTargetInFlight('approval', 'gate-99')).toBe(true)
    gateGate.resolve(
      new Response(
        JSON.stringify({
          ok: true,
          id: 'gate-99',
          decision: 'approve',
          rule_id: null,
          rule_expires_at: null,
          audit_receipts: [
            {
              event: 'resolved',
              recorded: true,
            },
          ],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    )
    const [gr1, gr2] = await Promise.all([g1, g2])
    expect(gr1.id).toBe('gate-99')
    expect(gr2.id).toBe('gate-99')
    expect(fetchMock.mock.calls.filter(([u]) => String(u) === '/api/v1/dashboard/gate/resolve')).toHaveLength(1)

    // 2. Task operations: confirmed, 409 rejected, network drop reconciling
    const ws = { base_path: '/ws', masc_root: '/ws/.masc' }
    const cancelled = await cancelTask('t-1', '', ws)
    expect(cancelled.ok).toBe(true)
    expect(mutationOutbox.entryForTarget('task', 't-1')?.state.kind).toBe('confirmed')

    const linked = await linkGoal('t-2', 'g-1', ws)
    expect(linked.ok).toBe(false)
    expect(mutationOutbox.entryForTarget('task', 't-2')?.state.kind).toBe('rejected')

    const deleted = await deleteTask('t-3', ws)
    expect(deleted.ok).toBe(false)
    expect(mutationOutbox.isTargetReconciling('task', 't-3')).toBe(true)
    // Re-calling deleteTask without reconciling must NOT send a 2nd network call
    const blockedDelete = await deleteTask('t-3', ws)
    expect(blockedDelete.ok).toBe(false)
    expect(fetchMock.mock.calls.filter(([u]) => String(u) === '/api/v1/dashboard/tasks/delete')).toHaveLength(1)

    // 3. Goal measurement 502 -> reconciling
    const measured = await recordMeasurement(
      'g-9',
      { action: 'measure', criterion_revision: 'rev-1', observed_value: '10', evidence: 'note:ok' },
      ws,
    )
    expect(measured.ok).toBe(false)
    expect(mutationOutbox.isTargetReconciling('goal', 'g-9')).toBe(true)

    // 4. Schedule note 403 -> rejected; prune & cancel network drop -> reconciling
    const noteRes = await addScheduleNote({
      schedule_id: 's-1',
      expected_schedule_instance_id: 'inst-1',
      submission_id: 'sub-1',
      body: 'memo',
    })
    expect(noteRes.ok).toBe(false)
    expect(mutationOutbox.entryForTarget('schedule', 's-1:sub-1')?.state.kind).toBe('rejected')

    await expect(pruneSchedules({ kind: 'selected', scheduleId: 's-2', instanceId: 'inst-2' })).rejects.toThrow()
    expect(mutationOutbox.isTargetReconciling('schedule', scheduleTarget('s-2', 'inst-2'))).toBe(true)

    const cancelSched = await writeSchedule(
      'cancel',
      {
        scheduleId: 's-3',
        scheduleInstanceId: 'inst-3',
        status: 'scheduled',
        definition: null,
      } as Parameters<typeof writeSchedule>[1],
      {},
    )
    expect(cancelSched.ok).toBe(false)
    expect(mutationOutbox.isTargetReconciling('schedule', scheduleTarget('s-3', 'inst-3'))).toBe(true)

    // 5. Ask answer network drop -> reconciling
    const ask = { askId: 'ask-1', keeper: 'k1' }
    const askRes = await sendAskAnswer(ask, [{ question_id: 'choice', response: { kind: 'skipped' } }])
    expect(askRes.kind).toBe('unsure')
    expect(mutationOutbox.isTargetReconciling('approval', askTarget(ask))).toBe(true)

    // Reconnect NEVER resends ANY of the reconciling writes
    const callsBeforeReconnect = fetchMock.mock.calls.length
    mutationOutbox.handleReconnect()
    expect(fetchMock.mock.calls.length).toBe(callsBeforeReconnect)
  })

  it('blocks reconcileByObservedRevision when readStartedAt predates reconciling settlement and blocks stale/coalesced ResourceCache reads', async () => {
    let clock = 1_000
    const outbox = new MutationOutbox(() => clock)
    const cache = new ResourceCache(() => clock)
    try {
      // 1. reconcileByObservedRevision with readStartedAt guards pre-write reads
      clock = 2_000
      await outbox.submit(
        {
          domain: 'board_pin',
          actionKind: 'set_board_post_pinned',
          targetId: 'post-stale',
          expectedRevision: 'pinned:false',
          payload: { postId: 'post-stale', pinned: true },
        },
        async () => err(makeError({ kind: 'network' })),
      )
      expect(
        outbox.reconcileByObservedRevision('board_pin', 'post-stale', 'pinned:true', {
          authoritativeRead: true,
          readStartedAt: 1_999,
        }),
      ).toBe('unchanged')
      expect(outbox.isTargetReconciling('board_pin', 'post-stale')).toBe(true)

      expect(
        outbox.reconcileByObservedRevision('board_pin', 'post-stale', 'pinned:false', {
          authoritativeRead: true,
          readStartedAt: 2_000,
        }),
      ).toBe('cleared_not_applied')
      expect(outbox.isTargetReconciling('board_pin', 'post-stale')).toBe(false)

      // 2. ResourceCache TTL cache hit keeps old readStartedAt and MUST NOT unlock reconciling entries
      clock = 3_000
      await cache.fetch('inbox:gate', async () => ok({ items: [] }), { ttlMs: 8_000, reason: 'mount' })
      clock = 3_500
      await outbox.submit(
        { domain: 'approval', actionKind: 'gate_resolve', targetId: 'g-ttl', payload: { decision: 'approve' } },
        async () => err(makeError({ kind: 'network' })),
      )
      clock = 4_000
      const ttlHit = await cache.fetch('inbox:gate', async () => ok({ items: [] }), { ttlMs: 8_000, reason: 'mount' })
      expect(ttlHit.kind).toBe('value')
      expect(cache.readStartedAt('inbox:gate')).toBe(3_000)
      expect(
        outbox.reconcileDomain('approval', 'not_applied', {
          actionKinds: ['gate_resolve'],
          readStartedAt: cache.readStartedAt('inbox:gate')!,
        }),
      ).toBe(0)
      expect(outbox.isTargetReconciling('approval', 'g-ttl')).toBe(true)

      // 3. Coalesced pre-write in-flight read keeps pre-write readStartedAt and MUST NOT unlock
      clock = 5_000
      const preWriteFlight = deferred<Result<{ items: readonly string[] }, ApiError>>()
      const p1 = cache.fetch('goals:list', async () => preWriteFlight.promise, { ttlMs: 8_000, reason: 'mount' })
      clock = 5_200
      await outbox.submit(
        { domain: 'goal', actionKind: 'goal_measure', targetId: 'goal-1', payload: { v: 1 } },
        async () => err(makeError({ kind: 'network' })),
      )
      clock = 5_400
      const p2 = cache.fetch('goals:list', async () => ok({ items: ['should-not-run'] }), { ttlMs: 8_000, reason: 'sse' })
      preWriteFlight.resolve(ok({ items: [] }))
      await Promise.all([p1, p2])
      expect(cache.readStartedAt('goals:list')).toBe(5_000)
      expect(
        outbox.reconcileDomain('goal', 'not_applied', {
          readStartedAt: cache.readStartedAt('goals:list')!,
        }),
      ).toBe(0)
      expect(outbox.isTargetReconciling('goal', 'goal-1')).toBe(true)

      // 4. Fresh manual post-write read advances readStartedAt and unlocks cleanly
      clock = 6_000
      await cache.fetch('goals:list', async () => ok({ items: [] }), { ttlMs: 8_000, reason: 'manual' })
      expect(cache.readStartedAt('goals:list')).toBe(6_000)
      expect(
        outbox.reconcileDomain('goal', 'not_applied', {
          readStartedAt: cache.readStartedAt('goals:list')!,
        }),
      ).toBe(1)
      expect(outbox.isTargetReconciling('goal', 'goal-1')).toBe(false)
    } finally {
      outbox.dispose()
      cache.dispose()
    }
  })
})
