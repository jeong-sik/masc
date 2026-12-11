import { describe, expect, it } from 'vitest'
import { GoalSourceUnavailableError } from '../../api/dashboard-goals'
import { mapRelayPulseGoals, pulseApprovalsOf } from './pulse-data'
import { buildAttentionQueue, formatApprovalExpiry } from './pulse-model'

const NOW = 1_700_000_000

const UNAVAILABLE_QUEUE = {
  state: 'unavailable',
  code: 'reset_required',
  title: 'Gate durable queue unavailable · runtime reset required',
  operator_detail: 'pending.jsonl line 3 unreadable',
  severity: 'bad',
  icon: '!',
}

describe('mapRelayPulseGoals', () => {
  it('an unavailable approval queue is not zero approvals', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'ApprovalQueueUnavailable',
      title: UNAVAILABLE_QUEUE.title,
      operatorDetail: UNAVAILABLE_QUEUE.operator_detail,
    })
    expect(decoded).toEqual({
      state: 'approval_queue_unavailable',
      title: UNAVAILABLE_QUEUE.title,
      detail: UNAVAILABLE_QUEUE.operator_detail,
    })
  })

  it('rejects an unknown GoalsResult union member', () => {
    expect(() => mapRelayPulseGoals({ __typename: '%future added value' })).toThrow()
  })

  it('throws the goal source failure instead of reading it as an empty list', () => {
    expect(() =>
      mapRelayPulseGoals({ __typename: 'GoalTaskLinksUnavailable', detail: 'links unreadable' }),
    ).toThrow(GoalSourceUnavailableError)
  })

  it('maps GoalsSnapshot pending approvals, task counts, and keepers', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot',
      pendingApprovalsTotal: 3,
      goals: [{
        goalId: 'g-1',
        title: 'Primary',
        phase: { kind: 'EXECUTING' },
        updatedAt: '2026-12-07T00:00:00Z',
        linkedTaskSummary: { total: 4, done: 2, awaitingVerification: 1 },
        pendingApprovalCount: 3,
        linkedKeeperNames: ['alpha', '  ', 'beta'],
      }],
    })
    expect(decoded.state).toBe('ready')
    if (decoded.state === 'ready') {
      expect(decoded.pending_approval_total).toBe(3)
      expect(decoded.goals).toHaveLength(1)
      expect(decoded.goals[0]!.pending_approval_count).toBe(3)
      expect(decoded.goals[0]!.task_count).toBe(4)
      expect(decoded.goals[0]!.task_done_count).toBe(2)
      expect(decoded.goals[0]!.awaiting_verification_count).toBe(1)
      expect(decoded.goals[0]!.linked_keeper_names).toEqual(['alpha', 'beta'])
      expect(decoded.goals[0]!.sub_goal_count).toBe(0)
    }
  })

  it('keeps an unknown phase enum token as null instead of Executing', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot',
      pendingApprovalsTotal: 0,
      goals: [{
        goalId: 'g-1',
        title: 'Future phase',
        phase: { kind: '%future added value' },
        updatedAt: '2026-12-07T00:00:00Z',
        linkedTaskSummary: { total: 0, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0,
        linkedKeeperNames: [],
      }],
    })
    expect(decoded.state === 'ready' && decoded.goals[0]!.phase).toBeNull()
  })
})

describe('tool approvals', () => {
  it('keeps because and timeout, and an empty because as null', () => {
    const decoded = pulseApprovalsOf([
      { approvalId: 'ap', toolCallId: 'tc', keeper: 'k', tool: 'bash', args: '{}', question: 'Run?', because: 'writes outside sandbox', askedAt: NOW - 30, timeoutSec: 300, revision: 'ap:1' },
      { approvalId: 'ap2', toolCallId: 'tc2', keeper: 'k', tool: 'bash', args: '{}', question: 'Run?', because: '', askedAt: NOW - 30, timeoutSec: 600, revision: 'ap2:1' },
    ])
    expect(decoded.map((d) => [d.because, d.timeout_sec])).toEqual([['writes outside sandbox', 300], [null, 600]])
  })

  it('shows why a call was held and when it times out', () => {
    const [item] = buildAttentionQueue({
      approvals: [{ approval_id: 'ap', keeper: 'k', tool_call_id: 'tc', tool: 'bash', question: 'Run?', because: 'writes outside sandbox', asked_at: NOW - 30, timeout_sec: 300 }],
      asks: [],
      keepers: [],
    })
    expect(item!.detail).toContain('writes outside sandbox')
    expect(item!.sinceSec).toBe(NOW - 30)
    expect(item!.expiresAtSec).toBe(NOW + 270)
    expect(formatApprovalExpiry(-5)).toBe('만료 시각 지남')
  })

  it('leaves the timeout unknown when asked_at or timeout_sec is missing', () => {
    const [item] = buildAttentionQueue({
      approvals: [{ approval_id: 'ap', keeper: 'k', tool_call_id: 'tc', tool: 'bash', question: 'Run?', because: null, asked_at: NOW - 30, timeout_sec: null }],
      asks: [],
      keepers: [],
    })
    expect(item!.expiresAtSec).toBeNull()
    expect(item!.detail).toBe('Run?')
  })
})
