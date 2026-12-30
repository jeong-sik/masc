import { describe, expect, it, vi } from 'vitest'
import DashboardGateQueryNode from '../__generated__/DashboardGateQuery.graphql'
import DashboardGateQueueQueryNode from '../__generated__/DashboardGateQueueQuery.graphql'
import {
  GRAPHQL_GET_URL_LIMIT,
  buildGraphqlGetPath,
} from '../core/relay-environment'
import {
  mapRelayApprovalQueuePhase,
  mapRelayDashboardGateQueue,
  mapRelayDecisionKind,
  mapRelayDecisionSource,
  mapRelayExactAttempt,
  mapRelayExactAttemptStatus,
  mapRelayGateMode,
  mapRelayJudgeLaneStrict,
  mapRelayPreWorkerUnavailableCode,
  mapRelayQuarantineCause,
  mapRelaySummaryAttemptDisposition,
  readApprovalRoute,
  readDashboardGateQueue,
  readDashboardGateRaw,
} from './dashboard-gate-read'
import {
  IDENTITY_UNBOUND_DETAIL,
  PERSISTENCE_UNCERTAIN_DETAIL,
} from './exact-attempt-contract'
import { parseGraphqlRequest } from '../test-support/graphql-request'
import {
  gqlDashboardGateData,
  gqlDashboardGateHitl,
  gqlDashboardGateQueueData,
  gqlDashboardGateQueueUnavailableData,
  gqlDashboardGateResolvedItem,
} from '../test-support/gate-graphql'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('Query.dashboardGate Relay contract', () => {
  it('keeps both Relay GET URLs within GRAPHQL_GET_URL_LIMIT with zero bare id selections', () => {
    const queueText = DashboardGateQueueQueryNode.params.text ?? ''
    const fullText = DashboardGateQueryNode.params.text ?? ''
    expect(queueText.length).toBeGreaterThan(0)
    expect(fullText.length).toBeGreaterThan(0)

    const queuePath = buildGraphqlGetPath(queueText, {}, 'DashboardGateQueueQuery')
    const fullPath = buildGraphqlGetPath(
      fullText,
      { force: true, limit: 50, windowMinutes: 1440 },
      'DashboardGateQuery',
    )
    expect(queuePath.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    expect(fullPath.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)

    // Non-Node DashboardGate objects must never select bare `id`.
    expect(queueText).not.toMatch(/\bid\b/)
    expect(fullText).not.toMatch(/\bid\b/)
  })

  it('fails closed on %future added value for every DashboardGate enum', () => {
    expect(mapRelayApprovalQueuePhase('%future added value')).toBeNull()
    expect(mapRelayGateMode('%future added value')).toBeNull()
    expect(mapRelayExactAttemptStatus('%future added value')).toBeNull()
    expect(mapRelayQuarantineCause('%future added value')).toBeNull()
    expect(mapRelayPreWorkerUnavailableCode('%future added value')).toBeNull()
    expect(mapRelayDecisionKind('%future added value')).toBeNull()
    expect(mapRelayDecisionSource('%future added value')).toBeNull()
  })

  it('fails closed on %other for DashboardGate unions', () => {
    expect(
      mapRelayExactAttempt({
        __typename: '%other',
        ' $fragmentType': 'DashboardGateReadExactAttempt_attempt',
      }),
    ).toBeNull()
    expect(mapRelaySummaryAttemptDisposition({ __typename: '%other' })).toBeNull()
    expect(mapRelayJudgeLaneStrict({ __typename: '%other' })).toBeNull()
    expect(mapRelayDashboardGateQueue({ __typename: '%other' })).toMatchObject({
      ok: false,
      unavailable: false,
    })
  })

  type BoundAttempt = Extract<
    NonNullable<Parameters<typeof mapRelayExactAttempt>[0]>,
    { readonly __typename: 'DashboardGateExactAttemptBound' }
  >
  const boundAttempt: BoundAttempt = {
    __typename: 'DashboardGateExactAttemptBound',
    ' $fragmentType': 'DashboardGateReadExactAttempt_attempt',
    approvalId: 'approval-1',
    inputHash: 'a'.repeat(64),
    sequence: 7,
    slotId: 'judge.slot',
    callId: 'call-1',
    planFingerprint: 'plan-1',
    requestBodySha256: 'c'.repeat(64),
    status: 'COMPLETED',
    quarantineCause: null,
  }

  it('reads the judge attempt a retry has to name', () => {
    const bound = {
      state: 'bound', approval_id: 'approval-1', input_hash: 'a'.repeat(64), sequence: 7, slot_id: 'judge.slot',
      call_id: 'call-1', plan_fingerprint: 'plan-1', request_body_sha256: 'c'.repeat(64),
    }
    expect(mapRelayExactAttempt(boundAttempt)).toEqual({ ...bound, status: 'completed', quarantine_cause: null })
    expect(mapRelayExactAttempt({ ...boundAttempt, status: 'QUARANTINED', quarantineCause: 'DOMAIN_INVALID_OUTPUT' }))
      .toMatchObject({ status: 'quarantined', quarantine_cause: 'domain_invalid_output' })
  })

  it.each([
    ['a sequence that never started', { sequence: 0 }],
    ['a short input hash', { inputHash: 'a'.repeat(63) }],
    ['an uppercase input hash', { inputHash: 'A'.repeat(64) }],
    ['a request hash that is not one', { requestBodySha256: 'body' }],
    ['no slot', { slotId: ' ' }],
    ['a quarantine without its cause', { status: 'QUARANTINED' }],
    ['a cause without a quarantine', { quarantineCause: 'DOMAIN_INVALID_OUTPUT' }],
    ['a future unknown cause without a quarantine', { quarantineCause: '%future added value' }],
  ] satisfies readonly (readonly [string, Partial<BoundAttempt>])[])('does not offer a retry of a judge attempt with %s', (_name, change) => {
    expect(mapRelayExactAttempt({ ...boundAttempt, ...change })).toBeNull()
  })

  it('enforces canonical detail strings and untrimmed pre-worker rejection on Relay dispositions', () => {
    expect(mapRelaySummaryAttemptDisposition({
      __typename: 'DashboardGateDispositionIdentityUnbound',
      operatorDetail: IDENTITY_UNBOUND_DETAIL,
    })).toEqual({ code: 'identity_unbound', operator_detail: IDENTITY_UNBOUND_DETAIL })
    expect(mapRelaySummaryAttemptDisposition({
      __typename: 'DashboardGateDispositionIdentityUnbound',
      operatorDetail: PERSISTENCE_UNCERTAIN_DETAIL,
    })).toBeNull()
    expect(mapRelaySummaryAttemptDisposition({
      __typename: 'DashboardGateDispositionPersistenceUncertain',
      operatorDetail: PERSISTENCE_UNCERTAIN_DETAIL,
    })).toEqual({ code: 'persistence_uncertain', operator_detail: PERSISTENCE_UNCERTAIN_DETAIL })
    expect(mapRelaySummaryAttemptDisposition({
      __typename: 'DashboardGateDispositionPreWorkerUnavailable',
      reasonCode: 'START_RESERVED',
      operatorDetail: ' reserved ',
    })).toBeNull()
    expect(mapRelaySummaryAttemptDisposition({
      __typename: 'DashboardGateDispositionPreWorkerUnavailable',
      reasonCode: 'START_RESERVED',
      operatorDetail: 'reserved',
    })).toEqual({
      code: 'pre_worker_unavailable',
      reason_code: 'start_reserved',
      operator_detail: 'reserved',
    })
  })

  it('reads DashboardGateQueueQuery ready and unavailable states cleanly', async () => {
    const readyFetch = vi.fn(async () =>
      jsonResponse({
        data: gqlDashboardGateQueueData([
          {
            approvalId: 'gate-1',
            keeperName: 'sangsu',
            toolName: 'masc_git_push',
            sequence: 2,
            requestedAt: 1_800_000_000.5,
            waitingSec: 42,
            phase: 'HUMAN_REQUIRED',
            waitsForPerson: true,
            pushedToOperator: true,
          },
        ]),
      }),
    )
    const ready = await readDashboardGateQueue({ fetchImpl: readyFetch as unknown as typeof fetch })
    expect(ready.ok).toBe(true)
    if (ready.ok) {
      expect(ready.value).toEqual({
        ok: true,
        rows: [
          {
            id: 'gate-1',
            keeper: 'sangsu',
            toolName: 'masc_git_push',
            sequence: 2,
            requestedAt: 1_800_000_000.5,
            waitingSec: 42,
            phase: 'human_required',
            waitsForPerson: true,
            pushedToOperator: true,
          },
        ],
      })
    }

    const unavailFetch = vi.fn(async () =>
      jsonResponse({ data: gqlDashboardGateQueueUnavailableData('gate store locked') }),
    )
    const unavail = await readDashboardGateQueue({
      fetchImpl: unavailFetch as unknown as typeof fetch,
    })
    expect(unavail.ok).toBe(true)
    if (unavail.ok) {
      expect(unavail.value).toEqual({
        ok: false,
        unavailable: true,
        error: 'gate store locked',
      })
    }
  })

  it('reads the latest scoped decision per Keeper and never uses a recovery mode as a setting', async () => {
    const lane = { __typename: 'DashboardGateJudgeLaneAvailable', laneId: 'judge-order', slots: ['first', 'next'] }
    const posted = {
      keeperName: 'desk', heldTool: 'post', decisionSource: 'AUTO_JUDGE', resolvedAt: 1_800_000_080,
      approvalId: boundAttempt.approvalId, exactAttempt: boundAttempt,
      summaryStatus: {
        __typename: 'DashboardGateSummaryAvailable',
        summary: {
          summaryVersion: 1, generatedAt: 1_800_000_079, modelRunId: 'run',
          contextSummary: 'not for the rack', keyQuestions: [], judgment: 'APPROVE', rationale: 'permitted here',
        },
      },
    }
    const recentResolved = {
      __typename: 'DashboardGateRecentResolvedReady',
      items: [
        gqlDashboardGateResolvedItem({ ...posted, resolvedAt: posted.resolvedAt - 1, decisionKind: 'REJECT' }),
        gqlDashboardGateResolvedItem(posted),
        gqlDashboardGateResolvedItem({ ...posted, resolvedAt: posted.resolvedAt + 1, heldTool: null, decisionKind: 'REJECT' }),
        gqlDashboardGateResolvedItem({ ...posted, keeperName: 'other', decisionSource: 'HUMAN_OPERATOR' }),
      ],
      page: { returned: 4, matched: 5, limit: 4, windowMinutes: 1440, truncated: true, scanExhausted: false },
    }
    const read = (gateMode: unknown, judgeLane: unknown = lane, includeEvidence = false) => readApprovalRoute({
      includeEvidence,
      fetchImpl: vi.fn<typeof fetch>().mockResolvedValue(jsonResponse({
        data: gqlDashboardGateData({ hitl: gqlDashboardGateHitl({ gateMode, judgeLane }), recentResolved }),
      })),
    })
    const ready = { __typename: 'DashboardGateModeReady', mode: 'ALWAYS_ALLOW', configured: true }
    expect(await read(ready)).toEqual({ ok: true, value: {
      mode: 'always_allow', lane: { status: 'available', lane_id: lane.laneId, slots: lane.slots },
      recent: { partial: true, byKeeper: new Map([
        ['desk', { tool: 'post', decision: 'approve', source: 'auto_judge', resolvedAt: posted.resolvedAt }],
        ['other', { tool: 'post', decision: 'approve', source: 'human_operator', resolvedAt: posted.resolvedAt }],
      ]) },
    } })
    const admin = await read(ready, lane, true)
    if (!admin.ok) throw new Error(admin.error.message)
    const decisions = admin.value.recent?.byKeeper
    expect(decisions?.get('desk')?.evidence).toEqual({ slot: boundAttempt.slotId, reason: 'permitted here' })
    expect(decisions?.get('other')?.evidence).toBeUndefined()
    const replaced = { ...posted, approvalId: 'different', summaryStatus: { __typename: 'DashboardGateSummaryPending', pending: true } }
    recentResolved.items[1] = gqlDashboardGateResolvedItem(replaced)
    const retry = await read(ready, lane, true)
    if (!retry.ok) throw new Error(retry.error.message)
    expect(retry.value.recent?.byKeeper.get('desk')?.evidence).toBeUndefined()

    for (const gateMode of [
      { __typename: 'DashboardGateModeInvalid', mode: 'MANUAL', configured: true, readError: 'invalid' },
      { __typename: 'DashboardGateModeUnavailable', mode: 'AUTO_JUDGE', configured: true, readError: 'offline' },
      { ...ready, mode: 'FUTURE' },
    ]) {
      expect(await read(gateMode)).toMatchObject({ ok: true, value: { mode: null } })
    }
    expect(await read(ready, { __typename: 'DashboardGateJudgeLaneUnavailable', laneId: lane.laneId, reason: 'offline' }))
      .toMatchObject({ ok: true, value: { lane: { status: 'unavailable', reason: 'offline' } } })
  })

  it('forwards the force, limit, and windowMinutes variables', async () => {
    let seenVars: Record<string, unknown> = {}
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      seenVars = parseGraphqlRequest(input, init)?.vars ?? {}
      return jsonResponse({ data: gqlDashboardGateData() })
    })
    const raw = await readDashboardGateRaw({
      force: true,
      limit: 10,
      windowMinutes: 60,
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenVars).toEqual({ force: true, limit: 10, windowMinutes: 60 })
    expect(raw.ok).toBe(true)
  })
})
