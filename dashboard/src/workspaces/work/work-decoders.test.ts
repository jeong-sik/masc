import { describe, expect, it } from 'vitest'
import {
  gateDispositionText,
  gatePhaseLabel,
  readInboxDashboardGate,
  toolApprovalTimeoutText,
} from './inbox-tab'
import {
  gqlDashboardGateData,
  gqlDashboardGateHitl,
  gqlDashboardGatePendingItem,
  gqlDashboardGateResolvedItem,
} from '../../test-support/gate-graphql'
import { decodeTaskItem, decodeVerificationRequestItem, toolApprovalTimeout } from './types'
import {
  mapRelayGoalActivity,
  mapRelayGoalToItem,
  mapRelayTaskLifecycleTypename,
  mapRelayWorkGoalToItem,
  type RelayGoalFullShape,
  type RelayGoalWorkFieldsShape,
} from './planning-relay'

const relayCoreGoal: RelayGoalFullShape = {
  goalId: 'g1',
  criterionRevision: 'rev-1',
  title: 'Goal one',
  measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Done' },
  procedure: 'Verify',
  dueDate: null,
  priority: 1,
  phase: { kind: 'EXECUTING', resumePhase: null },
  lastReviewNote: null,
  createdAt: '2026-11-26T00:00:00Z',
  updatedAt: '2026-11-26T00:00:00Z',
  criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
  verification: {
    __typename: 'GoalVerificationRecord',
    completion: { __typename: 'GoalCompletionIdle', idle: true },
  },
}

function mapWorkGoal(overrides: Partial<RelayGoalWorkFieldsShape> = {}) {
  return mapRelayWorkGoalToItem(relayCoreGoal, {
    linkedTaskSummary: { total: 0 },
    tasks: [],
    pendingApprovalCount: 0,
    activity: {
      __typename: 'GoalActivityUnavailable',
      unavailable: true,
      detail: 'No timestamp candidate parsed for this goal',
    },
    ...overrides,
  })
}

describe('Work › submitted Task verification evidence', () => {
  const request = { request_id: 'verification-1', task_id: 'task-1' }

  it('preserves complete lists and distinguishes an omitted list from a malformed list', () => {
    const observation = decodeVerificationRequestItem({ ...request, submitted_evidence: [], required_artifacts: ['one', 2] })!
    expect(observation.completionContract).toEqual({ kind: 'unreported' })
    expect(observation.requiredArtifacts.kind).toBe('unavailable')
    expect(observation.submittedEvidence).toEqual({ kind: 'reported', lines: [] })
  })

  it('keeps a confirmed empty evidence list when the artifact projection alone failed', () => {
    const observation = decodeVerificationRequestItem({ ...request,
      required_artifacts: [], required_artifacts_error: 'unreadable',
      submitted_evidence: [], submitted_evidence_error: null, evidence_projection_error: 'unreadable',
    })!
    expect(observation.requiredArtifacts).toEqual({ kind: 'unavailable', reason: 'unreadable' })
    expect(observation.submittedEvidence).toEqual({ kind: 'reported', lines: [] })
    expect(observation.evidenceProjectionError).toBeNull()
  })

  it('keeps known evidence and leaves indeterminate empty fields unknown on aggregate-only responses', () => {
    const observation = decodeVerificationRequestItem({ ...request,
      required_artifacts: [], submitted_evidence: ['artifact:report.txt'], evidence_projection_error: 'unreadable',
    })!
    expect(observation.requiredArtifacts).toEqual({ kind: 'unavailable', reason: null })
    expect(observation.submittedEvidence).toEqual({ kind: 'reported', lines: ['artifact:report.txt'] })
    expect(observation.evidenceProjectionError).toBe('unreadable')
  })
})

describe('Work › what the server saw of a verification request\'s review', () => {
  const request = { request_id: 'verification-1', task_id: 'task-1' }

  it('reads the review through the shared decoder, with the server\'s reason', () => {
    expect(decodeVerificationRequestItem({ ...request,
      review_observation: { state: 'rejected', detail: 'Missing regression test', actor: 'code-reviewer' } })!.review)
      .toEqual({ kind: 'rejected', detail: 'Missing regression test' })
    expect(decodeVerificationRequestItem({ ...request,
      review_observation: { state: 'not_reviewed', detail: '', actor: '' } })!.review)
      .toEqual({ kind: 'stopped', cause: 'not_reviewed', detail: null })
  })

  it('reads a row with no observation as absent, not as a review the server has no record of', () => {
    expect(decodeVerificationRequestItem(request)!.review).toEqual({ kind: 'absent' })
    expect(decodeVerificationRequestItem({ ...request, review_observation: 'running' })!.review).toEqual({ kind: 'absent' })
  })
})

describe('Work › Relay Goals fields', () => {
  it('reads pending approvals and how long the goal has been idle', () => {
    const goal = mapWorkGoal({
      pendingApprovalCount: 3,
      activity: {
        __typename: 'GoalActivityObserved',
        source: 'RUNTIME',
        lastActivityAt: '2026-11-26T01:00:00Z',
        stagnationSeconds: 5400,
      },
    })
    expect(goal.pendingApprovalCount).toBe(3)
    expect(goal.activity).toEqual({
      kind: 'observed',
      source: 'runtime',
      lastActivityAt: '2026-11-26T01:00:00Z',
      stagnationSeconds: 5400,
    })
  })

  it('keeps a server that found no activity apart from core-only degraded goals', () => {
    const none = mapWorkGoal({
      activity: {
        __typename: 'GoalActivityUnavailable',
        unavailable: true,
        detail: 'No timestamp candidate parsed for this goal',
      },
    })
    expect(none.activity).toEqual({
      kind: 'unavailable',
      detail: 'No timestamp candidate parsed for this goal',
    })
    const coreOnly = mapRelayGoalToItem(relayCoreGoal)
    expect(coreOnly.activity).toEqual({ kind: 'unknown' })
    expect(coreOnly.pendingApprovalCount).toBeNull()
  })

  it('does not invent an activity source or a negative count', () => {
    expect(
      mapRelayGoalActivity({
        __typename: 'GoalActivityObserved',
        source: 'TELEPATHY',
        lastActivityAt: '2026-11-26T01:00:00Z',
        stagnationSeconds: 10,
      }),
    ).toEqual({ kind: 'unknown' })
    expect(
      mapRelayGoalActivity({
        __typename: 'GoalActivityObserved',
        source: 'TASK',
        lastActivityAt: '2026-11-26T01:00:00Z',
        stagnationSeconds: -5,
      }),
    ).toEqual({ kind: 'unknown' })
    expect(mapWorkGoal({ pendingApprovalCount: -1 }).pendingApprovalCount).toBeNull()
    expect(mapWorkGoal({ pendingApprovalCount: 0 }).pendingApprovalCount).toBe(0)
    expect(mapWorkGoal({ linkedTaskSummary: { total: -1 } }).linkedTaskCount).toEqual({
      kind: 'absent',
    })
  })

  it('maps every Task lifecycle typename and rejects unknown types', () => {
    expect(mapRelayTaskLifecycleTypename('TaskTodo')).toBe('Todo')
    expect(mapRelayTaskLifecycleTypename('TaskClaimed')).toBe('Claimed')
    expect(mapRelayTaskLifecycleTypename('TaskInProgress')).toBe('InProgress')
    expect(mapRelayTaskLifecycleTypename('TaskAwaitingVerification')).toBe('AwaitingVerification')
    expect(mapRelayTaskLifecycleTypename('TaskDone')).toBe('Done')
    expect(mapRelayTaskLifecycleTypename('TaskCancelled')).toBe('Cancelled')
    expect(() => mapRelayTaskLifecycleTypename('%future added value')).toThrow()
  })
})

describe('Work › Tasks handoff_context', () => {
  const task = (handoff: unknown) => decodeTaskItem({ id: 't1', title: 'T', status: 'todo', handoff_context: handoff })

  it('reads why the task was released and the next step', () => {
    const decoded = task({ summary: 's', reason: 'blocked on review', next_step: 'rerun CI', failure_mode: 'ci_red', evidence_refs: ['run/1'] })
    expect(decoded?.handoff).toMatchObject({
      kind: 'readable',
      context: { reason: 'blocked on review', next_step: 'rerun CI', failure_mode: 'ci_red', evidence_refs: ['run/1'] },
    })
  })

  it('separates no note from a stored note it cannot read', () => {
    expect(task(undefined)?.handoff).toEqual({ kind: 'absent' })
    expect(task({ summary: 42 })?.handoff).toEqual({ kind: 'unreadable' })
  })
})

describe('Work › Tasks flaw_rejections', () => {
  const task = (rows: unknown) => decodeTaskItem({ id: 't1', title: 'T', status: 'in_progress', flaw_rejections: rows })
  const flaw = (id: string) => ({ id, description: `fix ${id}` })
  const row = (verificationId: string, progress: unknown, flaws = [flaw('alt-text')]) => ({
    verification_id: verificationId,
    authority: { kind: 'system_llm_agent', actor: 'judge-1' },
    flaws,
    progress,
    rejected_at: '2026-12-17T01:00:00Z',
  })

  it('reads the stored chain, oldest first, with the baseline a rejection did not shrink from', () => {
    const decoded = task([
      row('vr-1', { kind: 'first' }, [flaw('alt-text'), flaw('contrast')]),
      row('vr-2', { kind: 'shrunk' }),
      row('vr-3', { kind: 'not_shrinking', previous: [flaw('alt-text')] }, [flaw('alt-text'), flaw('focus-order')]),
    ])
    expect(decoded?.flawRejections).toEqual({
      kind: 'read',
      rows: [
        {
          verificationId: 'vr-1', authorityKind: 'system_llm_agent', authorityActor: 'judge-1',
          flaws: [flaw('alt-text'), flaw('contrast')], progress: { kind: 'first' }, rejectedAt: '2026-12-17T01:00:00Z',
        },
        {
          verificationId: 'vr-2', authorityKind: 'system_llm_agent', authorityActor: 'judge-1',
          flaws: [flaw('alt-text')], progress: { kind: 'shrunk' }, rejectedAt: '2026-12-17T01:00:00Z',
        },
        {
          verificationId: 'vr-3', authorityKind: 'system_llm_agent', authorityActor: 'judge-1',
          flaws: [flaw('alt-text'), flaw('focus-order')],
          progress: { kind: 'not_shrinking', previous: [flaw('alt-text')] },
          rejectedAt: '2026-12-17T01:00:00Z',
        },
      ],
    })
  })

  it('reads a Task the server wrote without the key, and an empty list, as no rejection', () => {
    expect(task(undefined)?.flawRejections).toEqual({ kind: 'read', rows: [] })
    expect(task([])?.flawRejections).toEqual({ kind: 'read', rows: [] })
  })

  it('says the whole list is unreadable when one row does not read, so no chain is shown short', () => {
    const unreadable = { kind: 'unreadable' }
    expect(task({})?.flawRejections).toEqual(unreadable)
    expect(task([row('vr-1', { kind: 'first' }), row('vr-2', { kind: 'worse' })])?.flawRejections).toEqual(unreadable)
    expect(task([row('vr-1', { kind: 'not_shrinking' })])?.flawRejections).toEqual(unreadable)
    expect(task([row('vr-1', { kind: 'first' }, [])])?.flawRejections).toEqual(unreadable)
    expect(task([{ ...row('vr-1', { kind: 'first' }), authority: { kind: 'robot', actor: 'r' } }])?.flawRejections)
      .toEqual(unreadable)
    expect(task([row('vr-1', { kind: 'first' }, [{ id: 'alt-text', description: ' \t\n' }])])?.flawRejections)
      .toEqual(unreadable)
  })

  // The server calls a text blank by OCaml's String.trim, which keeps a no-break or an ideographic space.
  it('reads a text the server kept although a wider trim would call it blank', () => {
    const kept = '\u3000'
    const decoded = task([{ ...row('vr-1', { kind: 'first' }, [{ id: 'alt-text', description: kept }]) }])
    expect(decoded?.flawRejections).toEqual({
      kind: 'read',
      rows: [
        {
          verificationId: 'vr-1', authorityKind: 'system_llm_agent', authorityActor: 'judge-1',
          flaws: [{ id: 'alt-text', description: kept }], progress: { kind: 'first' }, rejectedAt: '2026-12-17T01:00:00Z',
        },
      ],
    })
  })
})

describe('Inbox › tool approval timeout', () => {
  const askedAt = 1_800_000_000

  it('counts down from asked_at + timeout_sec with the given now', () => {
    expect(toolApprovalTimeout({ askedAt, timeoutSec: 300 }, (askedAt + 60) * 1000))
      .toEqual({ kind: 'pending', timeoutSec: 300, remainingSec: 240 })
    expect(toolApprovalTimeout({ askedAt, timeoutSec: 300 }, (askedAt + 400) * 1000))
      .toEqual({ kind: 'expired', timeoutSec: 300, overdueSec: 100 })
  })

  it('reports unknown when the row has no readable asked_at or timeout', () => {
    expect(toolApprovalTimeout({ askedAt: null, timeoutSec: 300 }, 0)).toEqual({ kind: 'unknown' })
    expect(toolApprovalTimeout({ askedAt, timeoutSec: null }, 0)).toEqual({ kind: 'unknown' })
    expect(toolApprovalTimeoutText({ askedAt: null, timeoutSec: 300 }, 0)).toBe('대기 한도 확인 불가')
  })
})

describe('Inbox › gate payload', () => {
  const queueRow = (extra: Record<string, unknown>) =>
    gqlDashboardGatePendingItem({ approvalId: 'ap1', keeperName: 'k', toolName: 'bash', sequence: 3, ...extra })

  async function decodeGatePayload(
    overrides: Parameters<typeof gqlDashboardGateData>[0] = {},
  ) {
    const mockFetch: typeof fetch = async () =>
      new Response(JSON.stringify({ data: gqlDashboardGateData(overrides) }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    const res = await readInboxDashboardGate(undefined, mockFetch)
    if (!res.ok) throw new Error(res.error.message)
    return res.value
  }

  it('missing or unknown phase is not human_required', async () => {
    const gate = await decodeGatePayload({
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueReady',
        items: [queueRow({ phase: 'FUTURE_PHASE' })],
      },
    })
    expect(gate.pending[0]?.phase).toBeNull()
    expect(gatePhaseLabel(gate.pending[0]?.phase ?? null)).not.toContain('Human required')
  })

  it('reads a current phase and the Auto Judge disposition', async () => {
    const gate = await decodeGatePayload({
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueReady',
        items: [queueRow({
          phase: 'BLOCKED',
          summaryAttemptDisposition: {
            __typename: 'DashboardGateDispositionPreWorkerUnavailable',
            reasonCode: 'AUTO_JUDGE_UNAVAILABLE',
            operatorDetail: 'judge lane down',
          },
        })],
      },
    })
    const row = gate.pending[0]
    expect(row?.phase).toBe('blocked')
    expect(row && gateDispositionText(row.disposition)).toBe('pre_worker_unavailable · judge lane down')
    expect(gateDispositionText(null)).toBe('확인 불가')
  })

  it('missing or unknown decision_source is not a human decision', async () => {
    const gate = await decodeGatePayload({
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [
          gqlDashboardGateResolvedItem({
            approvalId: 'r1',
            keeperName: 'k',
            toolName: 'bash',
            decisionKind: 'APPROVE',
            decisionReason: null,
            resolvedAt: 1_795_700_000,
            decisionSource: 'FUTURE_SOURCE',
          }),
          gqlDashboardGateResolvedItem({
            approvalId: 'r2',
            keeperName: 'k',
            toolName: 'bash',
            decisionKind: 'APPROVE',
            decisionReason: null,
            resolvedAt: 1_795_700_000,
            decisionSource: 'AUTO_JUDGE',
          }),
        ],
        page: { returned: 2, matched: 2, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
      },
    })
    expect(gate.resolved.map((row) => row.decisionSource)).toEqual([null, 'auto_judge'])
  })

  it('reads a queue row without a sequence as an unreadable queue, not revision 1', async () => {
    const valid = await decodeGatePayload({
      approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [queueRow({})] },
    })
    expect(valid.pending[0]?.sequence).toBe(3)
    const gate = await decodeGatePayload({
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueReady',
        items: [queueRow({}), queueRow({ approvalId: 'ap2', sequence: null })],
      },
    })
    expect(gate.pending).toEqual([])
    expect(gate.queueError).toContain('sequence')
    for (const sequence of [0, -1]) {
      const bad = await decodeGatePayload({
        approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [queueRow({ sequence })] },
      })
      expect(bad.pending).toEqual([])
      expect(bad.queueError).toContain('sequence')
    }
  })

  it('reads an audit row without its tool, decision or time as an unreadable history', async () => {
    const good = gqlDashboardGateResolvedItem({
      approvalId: 'r1',
      keeperName: 'k',
      toolName: 'bash',
      decisionKind: 'REJECT',
      decisionReason: 'too wide',
      resolvedAt: 1_795_700_000,
    })
    const ok = await decodeGatePayload({
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [good],
        page: { returned: 1, matched: 1, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
      },
    })
    expect(ok.resolved[0]).toMatchObject({ toolName: 'bash', decision: 'reject', resolvedAt: new Date(1_795_700_000_000).toISOString() })
    for (const broken of [
      { toolName: null },
      { decisionKind: 'MAYBE' },
      { resolvedAt: 'yesterday' },
      { resolvedAt: -1 },
      { decisionReason: null },
      { decisionKind: 'APPROVE', decisionReason: 'looks fine' },
    ]) {
      const gate = await decodeGatePayload({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [good, { ...good, approvalId: 'r2', ...broken }],
          page: { returned: 2, matched: 2, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
        },
      })
      expect(gate.resolved).toEqual([])
      expect(gate.auditError).not.toBeNull()
    }
  })

  it('reads an unavailable judge lane and its reason', async () => {
    const gate = await decodeGatePayload({
      hitl: gqlDashboardGateHitl({
        judgeLane: {
          __typename: 'DashboardGateJudgeLaneUnavailable',
          laneId: 'hitl_summary',
          reason: 'registry not published',
        },
      }),
    })
    expect(gate.judgeLane).toEqual({ status: 'unavailable', lane_id: 'hitl_summary', reason: 'registry not published' })
    const malformedLane = await decodeGatePayload({
      hitl: gqlDashboardGateHitl({
        judgeLane: { __typename: 'UnknownLaneVariant' },
      }),
    })
    expect(malformedLane.judgeLane).toBeNull()
  })
})
