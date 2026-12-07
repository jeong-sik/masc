import { describe, expect, it } from 'vitest'
import {
  decodeGatePayload,
  decodeToolApprovals,
  gateDispositionText,
  gatePhaseLabel,
  toolApprovalTimeoutText,
} from './inbox-tab'
import { decodeTaskItem, decodeVerificationRequestItem, toolApprovalTimeout } from './types'
import {
  mapRelayGoalActivity,
  mapRelayGoalToItem,
  mapRelayTaskStatusKind,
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
  criterionReview: { state: 'UNCHECKED', reason: null, detail: null },
  verification: {
    __typename: 'GoalVerificationRecord',
    goalId: 'g1',
    completion: { __typename: 'GoalCompletionIdle', idle: true },
  },
}

function mapWorkGoal(overrides: Partial<RelayGoalWorkFieldsShape> = {}) {
  return mapRelayWorkGoalToItem(relayCoreGoal, {
    linkedTaskCount: 0,
    linkedTasks: [],
    pendingApprovalCount: 0,
    activity: { __typename: 'GoalActivityUnavailable', unavailable: true },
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
    const none = mapWorkGoal({ activity: { __typename: 'GoalActivityUnavailable', unavailable: true } })
    expect(none.activity).toEqual({ kind: 'unavailable' })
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
    expect(mapWorkGoal({ linkedTaskCount: -1 }).linkedTaskCount).toEqual({ kind: 'absent' })
  })

  it('maps every TaskStatusKind enum value and rejects unknown tokens', () => {
    expect(mapRelayTaskStatusKind('TODO')).toBe('Todo')
    expect(mapRelayTaskStatusKind('CLAIMED')).toBe('Claimed')
    expect(mapRelayTaskStatusKind('IN_PROGRESS')).toBe('InProgress')
    expect(mapRelayTaskStatusKind('AWAITING_VERIFICATION')).toBe('AwaitingVerification')
    expect(mapRelayTaskStatusKind('DONE')).toBe('Done')
    expect(mapRelayTaskStatusKind('CANCELLED')).toBe('Cancelled')
    expect(() => mapRelayTaskStatusKind('%future added value')).toThrow()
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

  it('keeps a missing asked_at as null instead of the epoch', () => {
    const [row] = decodeToolApprovals({
      pending: [{ keeper: 'k', tool_call_id: 'c1', approval_id: 'a1', tool: 'bash', args: '{}', question: 'q', because: '', timeout_sec: 120 }],
    })
    expect(row?.askedAt).toBeNull()
    expect(row?.timeoutSec).toBe(120)
  })
})

describe('Inbox › gate payload', () => {
  const queueRow = (extra: Record<string, unknown>) => ({ id: 'ap1', keeper_name: 'k', tool_name: 'bash', sequence: 3, ...extra })
  const payload = (extra: Record<string, unknown>) => ({
    approval_queue_state: { state: 'ready' },
    approval_queue: [],
    recent_resolved_state: { state: 'ready' },
    recent_resolved: [],
    ...extra,
  })

  it('missing phase is not human_required', () => {
    const gate = decodeGatePayload(payload({ approval_queue: [queueRow({})] }))
    expect(gate.pending[0]?.phase).toBeNull()
    expect(gatePhaseLabel(gate.pending[0]?.phase ?? null)).not.toContain('Human required')
  })

  it('reads a current phase and the Auto Judge disposition', () => {
    const gate = decodeGatePayload(payload({
      approval_queue: [queueRow({
        phase: 'blocked',
        summary_attempt_disposition: {
          code: 'pre_worker_unavailable',
          reason_code: 'auto_judge_unavailable',
          operator_detail: 'judge lane down',
        },
      })],
    }))
    const row = gate.pending[0]
    expect(row?.phase).toBe('blocked')
    expect(row && gateDispositionText(row.disposition)).toBe('pre_worker_unavailable · judge lane down')
    expect(gateDispositionText(null)).toBe('확인 불가')
  })

  it('missing decision_source is not a human decision', () => {
    const gate = decodeGatePayload(payload({
      recent_resolved: [
        { id: 'r1', keeper_name: 'k', tool_name: 'bash', decision_kind: 'approve', decision_reason: null, resolved_at: 1_795_700_000 },
        { id: 'r2', keeper_name: 'k', tool_name: 'bash', decision_kind: 'approve', decision_reason: null, resolved_at: 1_795_700_000, decision_source: 'auto_judge' },
      ],
    }))
    expect(gate.resolved.map((row) => row.decisionSource)).toEqual([null, 'auto_judge'])
  })

  it('reads a queue row without a sequence as an unreadable queue, not revision 1', () => {
    expect(decodeGatePayload(payload({ approval_queue: [queueRow({})] })).pending[0]?.sequence).toBe(3)
    const gate = decodeGatePayload(payload({ approval_queue: [queueRow({}), queueRow({ id: 'ap2', sequence: undefined })] }))
    expect(gate.pending).toEqual([])
    expect(gate.queueError).toContain('sequence')
    for (const sequence of [0, -1]) {
      const bad = decodeGatePayload(payload({ approval_queue: [queueRow({ sequence })] }))
      expect(bad.pending).toEqual([])
      expect(bad.queueError).toContain('sequence')
    }
  })

  it('reads an audit row without its tool, decision or time as an unreadable history', () => {
    const good = { id: 'r1', keeper_name: 'k', tool_name: 'bash', decision_kind: 'reject', decision_reason: 'too wide', resolved_at: 1_795_700_000 }
    const ok = decodeGatePayload(payload({ recent_resolved: [good] }))
    expect(ok.resolved[0]).toMatchObject({ toolName: 'bash', decision: 'reject', resolvedAt: new Date(1_795_700_000_000).toISOString() })
    for (const broken of [
      { tool_name: undefined }, { decision_kind: 'maybe' }, { resolved_at: 'yesterday' }, { resolved_at: -1 },
      { decision_reason: null }, { decision_kind: 'approve', decision_reason: 'looks fine' },
    ]) {
      const gate = decodeGatePayload(payload({ recent_resolved: [good, { ...good, id: 'r2', ...broken }] }))
      expect(gate.resolved).toEqual([])
      expect(gate.auditError).not.toBeNull()
    }
  })

  it('reads an unavailable judge lane and its reason', () => {
    const gate = decodeGatePayload(payload({
      hitl: { judge_lane: { status: 'unavailable', lane_id: 'hitl_summary', reason: 'registry not published' } },
    }))
    expect(gate.judgeLane).toEqual({ status: 'unavailable', lane_id: 'hitl_summary', reason: 'registry not published' })
    expect(decodeGatePayload(payload({})).judgeLane).toBeNull()
  })
})
