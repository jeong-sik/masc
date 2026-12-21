import { describe, expect, it, vi } from 'vitest'
import DashboardGateQueryNode from '../__generated__/DashboardGateQuery.graphql'
import DashboardGateQueueQueryNode from '../__generated__/DashboardGateQueueQuery.graphql'
import {
  GRAPHQL_GET_URL_LIMIT,
  buildGraphqlGetPath,
} from '../core/graphql-request'
import { persistedText } from '../test-support/persisted-documents'
import {
  mapRelayAdvisoryJudgment,
  mapRelayApprovalQueuePhase,
  mapRelayAuditReadStage,
  mapRelayDashboardGateQueue,
  mapRelayDashboardGateResponse,
  mapRelayDecisionKind,
  mapRelayDecisionSource,
  mapRelayExactAttempt,
  mapRelayExactAttemptStatus,
  mapRelayGateMode,
  mapRelayJudgeLaneStrict,
  mapRelayPreWorkerUnavailableCode,
  mapRelayQuarantineCause,
  mapRelaySummaryAttemptDisposition,
  mapRelaySummaryStatus,
  readDashboardGateQueue,
  readDashboardGateRaw,
} from './dashboard-gate-read'
import {
  gqlDashboardGateData,
  gqlDashboardGatePendingItem,
  gqlDashboardGateResolvedItem,
  gqlDashboardGateQueueData,
  gqlDashboardGateQueueUnavailableData,
  parseGateGraphqlRequest,
} from '../test-support/gate-graphql'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('Query.dashboardGate Relay contract', () => {
  it('keeps both Relay GET URLs within GRAPHQL_GET_URL_LIMIT with zero bare id selections', () => {
    const queueText = persistedText(DashboardGateQueueQueryNode)
    const fullText = persistedText(DashboardGateQueryNode)
    expect(queueText.length).toBeGreaterThan(0)
    expect(fullText.length).toBeGreaterThan(0)

    const queuePath = buildGraphqlGetPath({ kind: 'text', text: queueText }, {}, 'DashboardGateQueueQuery')
    const fullPath = buildGraphqlGetPath(
      { kind: 'text', text: fullText },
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
    expect(mapRelayAdvisoryJudgment('%future added value')).toBeNull()
    expect(mapRelayExactAttemptStatus('%future added value')).toBeNull()
    expect(mapRelayQuarantineCause('%future added value')).toBeNull()
    expect(mapRelayPreWorkerUnavailableCode('%future added value')).toBeNull()
    expect(mapRelayDecisionKind('%future added value')).toBeNull()
    expect(mapRelayDecisionSource('%future added value')).toBeNull()
    expect(mapRelayAuditReadStage('%future added value')).toBeNull()
  })

  it('fails closed on %other for DashboardGate unions', () => {
    expect(
      mapRelaySummaryStatus({
        __typename: '%other',
        ' $fragmentType': 'DashboardGateReadSummaryStatus_status',
      }),
    ).toBeNull()
    expect(
      mapRelayExactAttempt({
        __typename: '%other',
        ' $fragmentType': 'DashboardGateReadExactAttempt_attempt',
      }),
    ).toBeNull()
    expect(mapRelaySummaryAttemptDisposition({ __typename: '%other' })).toBeNull()
    expect(mapRelayJudgeLaneStrict({ __typename: '%other' })).toEqual({
      ok: false,
      error: 'hitl.judge_lane is not a current closed variant',
    })
    expect(mapRelayDashboardGateQueue({ __typename: '%other' })).toMatchObject({
      ok: false,
      unavailable: false,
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

  it('forwards force, limit, and windowMinutes variables and decodes all continuation channels & origins', async () => {
    let seenVars: Record<string, unknown> = {}
    const sha = 'a'.repeat(64)
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      seenVars = parseGateGraphqlRequest(input, init)?.vars ?? {}
      return jsonResponse({
        data: gqlDashboardGateData({
          approvalQueue: {
            __typename: 'DashboardGateApprovalQueueReady',
            items: [
              gqlDashboardGatePendingItem({
                approvalId: 'appr-telegram',
                origin: {
                  turnRef: 'trace-1#4',
                  source: {
                    __typename: 'DashboardGateOriginDirectOperation',
                    operationId: 'op-123',
                  },
                },
                continuationChannel: {
                  __typename: 'DashboardGateChannelTelegram',
                  botUserId: '100',
                  chatId: '200',
                  directMessagesTopicId: '300',
                  messageThreadId: 7,
                  telegramReplyToMessageId: 9,
                  userId: '400',
                },
              }),
              gqlDashboardGatePendingItem({
                approvalId: 'appr-gate',
                origin: {
                  turnRef: 'trace-2#8',
                  source: {
                    __typename: 'DashboardGateOriginAdmittedSources',
                    sources: [
                      {
                        snapshotRef: sha,
                        admittedRevision: '42',
                        boardPostId: 'post-9',
                      },
                    ],
                  },
                },
                continuationChannel: {
                  __typename: 'DashboardGateChannelGate',
                  channel: 'webhook',
                  workspaceId: 'ws-1',
                  conversationId: 'conv-1',
                  userId: 'u-1',
                },
              }),
            ],
          },
        }),
      })
    })

    const raw = await readDashboardGateRaw({
      force: true,
      limit: 10,
      windowMinutes: 60,
      fetchImpl: fetchMock as unknown as typeof fetch,
    })
    expect(seenVars).toEqual({ force: true, limit: 10, windowMinutes: 60 })
    expect(raw.ok).toBe(true)
    if (!raw.ok) return

    const mapped = mapRelayDashboardGateResponse(raw.value)
    expect(mapped.ok).toBe(true)
    if (!mapped.ok) return
    expect(mapped.value.approval_queue).toHaveLength(2)
    expect(mapped.value.approval_queue?.[0]?.origin).toEqual({
      source: { kind: 'direct_operation', operation_id: 'op-123' },
      turn_ref: 'trace-1#4',
    })
    expect(mapped.value.approval_queue?.[0]?.continuation_channel).toEqual({
      kind: 'telegram',
      bot_user_id: '100',
      chat_id: '200',
      user_id: '400',
      direct_messages_topic_id: '300',
      message_thread_id: 7,
      reply_to_message_id: 9,
    })
    expect(mapped.value.approval_queue?.[1]?.origin).toEqual({
      source: {
        kind: 'admitted_sources',
        sources: [{ snapshot_ref: sha, admitted_revision: '42', board_post_id: 'post-9' }],
      },
      turn_ref: 'trace-2#8',
    })
    expect(mapped.value.approval_queue?.[1]?.continuation_channel).toEqual({
      kind: 'gate',
      channel: 'webhook',
      user_id: 'u-1',
      workspace_id: 'ws-1',
      conversation_id: 'conv-1',
    })
  })
})

describe('Gate row isolation', () => {
  it.each([
    ['pending null', null, undefined],
    ['resolved null', undefined, null],
    ['pending out of range date', gqlDashboardGatePendingItem({ requestedAt: 1e20 }), undefined],
    ['resolved out of range date', undefined, gqlDashboardGateResolvedItem({ resolvedAt: 1e20 })],
    ['pending unexpected optional value', gqlDashboardGatePendingItem({
      continuationChannel: {
        __typename: 'DashboardGateChannelGate',
        channel: 'webhook',
        workspaceId: 123,
        conversationId: 'conv-1',
        userId: 'u-1',
      },
    }), undefined],
    ['pending unexpected source', gqlDashboardGatePendingItem({
      origin: {
        turnRef: 'trace-1#4',
        source: { __typename: 'DashboardGateOriginAdmittedSources', sources: [null] },
      },
    }), undefined],
  ] as const)('keeps the valid row alongside %s', async (_, pending, resolved) => {
    const queue = [gqlDashboardGatePendingItem(), ...(pending === undefined ? [] : [pending])]
    const history = [gqlDashboardGateResolvedItem(), ...(resolved === undefined ? [] : [resolved])]
    const data = gqlDashboardGateData({
      approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: queue },
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: history,
        page: {
          returned: history.length,
          matched: history.length,
          limit: 20,
          windowMinutes: 1440,
          truncated: false,
          scanExhausted: false,
        },
      },
    })
    const raw = await readDashboardGateRaw({
      fetchImpl: vi.fn(async () => jsonResponse({ data })) as unknown as typeof fetch,
    })
    expect(raw.ok).toBe(true)
    if (!raw.ok) return
    expect(mapRelayDashboardGateResponse(raw.value)).toMatchObject({
      ok: true,
      value: {
        approval_queue: [{ id: 'appr-1' }],
        recent_resolved: [{ id: 'appr-current' }],
        approval_queue_violations: pending === undefined ? [] : [{ index: 1 }],
        recent_resolved_violations: resolved === undefined ? [] : [{ index: 1 }],
      },
    })
  })
})
