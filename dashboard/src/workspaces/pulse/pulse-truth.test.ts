import { describe, expect, it } from 'vitest'
import { completeCoverage } from '../../test-support/pulse-graphql'
import { GoalSourceUnavailableError } from '../../api/dashboard-goals'
import {
  mapRelayPulseGoals,
  mapRelayPulseShell,
} from './pulse-data'
import { buildAttentionQueue, formatApprovalExpiry } from './pulse-model'
import type { PendingApprovalItem } from '../../shell/shell-state'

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
    expect(() => mapRelayPulseGoals({ __typename: '%other' })).toThrow()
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
        linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 4, done: 2, awaitingVerification: 1, keeperNames: ['alpha', 'beta'] },
        pendingApprovalCount: 3,
      }],
    })
    expect(decoded.state).toBe('ready')
    if (decoded.state === 'ready') {
      expect(decoded.pending_approval_total).toBe(3)
      expect(decoded.goals).toHaveLength(1)
      expect(decoded.goals[0]!.pending_approval_count).toBe(3)
      expect(decoded.goals[0]!.task_counts).toEqual({
        kind: 'counted', total: 4, done: 2, awaiting_verification: 1, keeper_names: ['alpha', 'beta'],
      })
    }
  })

  it('keeps the other goals when the server could not count the Tasks of one', () => {
    const goal = (goalId: string) => ({
      goalId, title: goalId, phase: { kind: 'EXECUTING' }, updatedAt: '2026-12-07T00:00:00Z',
      pendingApprovalCount: 0,
    })
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot',
      pendingApprovalsTotal: 0,
      goals: [
        { ...goal('g-1'), linkedTaskSummary: { __typename: 'GoalLinkedTasksUncounted', detail: 'row unread' } },
        { ...goal('g-2'), linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 3, done: 1, awaitingVerification: 0, keeperNames: [] } },
      ],
    })
    expect(decoded.state === 'ready' && decoded.goals.map((row) => row.task_counts)).toEqual([
      { kind: 'uncounted', detail: 'row unread' },
      { kind: 'counted', total: 3, done: 1, awaiting_verification: 0, keeper_names: [] },
    ])
  })

  it('distinguishes a lost roster from no Keepers and isolates contradictory counts', () => {
    const goal = (id: string, keeperNames: readonly string[] | null, done = 1) => ({
      goalId: id, title: id, phase: { kind: 'EXECUTING' }, updatedAt: '', pendingApprovalCount: 0,
      linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted' as const, total: 2, done, awaitingVerification: 1, keeperNames },
    })
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0,
      goals: [goal('lost', null), goal('empty', []), goal('bad', ['alpha', ' ']), goal('duplicate', ['alpha', 'alpha']), goal('over', [], 2)],
    })
    expect(decoded.state === 'ready' && decoded.goals.map(({ task_counts: row }) =>
      row.kind === 'counted' ? [row.total, row.keeper_names] : row.kind))
      .toEqual([[2, null], [2, []], [2, null], [2, null], 'uncounted'])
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
        linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 0, done: 0, awaitingVerification: 0, keeperNames: [] },
        pendingApprovalCount: 0,
      }],
    })
    expect(decoded.state === 'ready' && decoded.goals[0]!.phase).toBeNull()
  })
})

describe('tool approvals', () => {
  const approval = (over: Partial<PendingApprovalItem>): PendingApprovalItem => ({
    approvalId: 'ap', toolCallId: 'tc', keeper: 'k', tool: 'bash', args: '{}', question: 'Run?',
    because: '', askedAt: NOW - 30, timeoutSec: 300, workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true, revision: 'ap:1',
    ...over,
  })

  it('shows why a call was held and when it times out', () => {
    const [item] = buildAttentionQueue({
      approvals: [approval({ because: 'writes outside sandbox' })],
      asks: [],
      keepers: [],
    })
    expect(item!.detail).toContain('writes outside sandbox')
    expect(item!.sinceSec).toBe(NOW - 30)
    expect(item!.expiresAtSec).toBe(NOW + 270)
    expect(formatApprovalExpiry(-5)).toBe('만료 시각 지남')
  })

  it('leaves the timeout unknown when the call has no asked time, and says no reason when none was given', () => {
    const [item] = buildAttentionQueue({
      approvals: [approval({ askedAt: null })],
      asks: [],
      keepers: [],
    })
    expect(item!.expiresAtSec).toBeNull()
    expect(item!.detail).toBe('Run?')
  })
})


describe('mapRelayPulseShell', () => {
  it('maps full DashboardShell fields including counts, scorecard24h, and groups', () => {
    const res = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: '0.12.0' },
      scorecard24h: {
        tasksDone24h: 4,
        tasksAwaitingVerification: 2,
        tasksInProgress: 3,
        unansweredRejections: 1,
        oldestUnansweredRejectionAt: '2026-12-06T22:00:00Z',
        turns24h: 320,
        turns24hCoverage: completeCoverage(320, 5),
        verificationsPassed24h: 7,
        verificationsRejected24h: 2,
      },
      keeperDirectory: { configuredKeepers: 5, groups: [
        { group: 'Core', keeperCount: 2, keepers: ['alpha', 'beta'] },
        { group: null, keeperCount: 1, keepers: ['gamma'] },
      ] },
    })
    expect(res).toEqual({
      ok: true,
      value: {
        generated_at: '2026-12-07T00:00:00Z',
        project: 'masc',
        version: '0.12.0',
        configured_keepers: 5,
        scorecard: {
          tasks_done_24h: 4,
          tasks_awaiting_verification: 2,
          tasks_in_progress: 3,
          unanswered_rejections: 1,
          oldest_unanswered_rejection_at: '2026-12-06T22:00:00Z',
          turns_24h: 320,
          turns_coverage: completeCoverage(320, 5),
          verifications_passed_24h: 7,
          verifications_rejected_24h: 2,
        },
        groups: [
          { group: 'Core', keeper_count: 2, keepers: ['alpha', 'beta'] },
          { group: null, keeper_count: 1, keepers: ['gamma'] },
        ],
      },
    })
  })

  it('keeps a number the server could not count null and fails closed on invalid groups or null shell', () => {
    const uncounted = {
      tasksDone24h: null,
      tasksAwaitingVerification: null,
      tasksInProgress: null,
      unansweredRejections: null,
      oldestUnansweredRejectionAt: null,
      turns24h: null,
      turns24hCoverage: null,
      verificationsPassed24h: null,
      verificationsRejected24h: null,
    }
    const notCounted = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      scorecard24h: uncounted,
      keeperDirectory: { configuredKeepers: 0, groups: [] },
    })
    expect(notCounted.ok).toBe(true)
    if (notCounted.ok) {
      expect(notCounted.value.scorecard.unanswered_rejections).toBeNull()
      expect(notCounted.value.scorecard.oldest_unanswered_rejection_at).toBeNull()
      expect(notCounted.value.scorecard.turns_24h).toBeNull()
    }

    const noRoster = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      scorecard24h: { ...uncounted, tasksDone24h: 3 },
      keeperDirectory: null,
    })
    expect(noRoster).toMatchObject({
      ok: true,
      value: { groups: null, configured_keepers: null, scorecard: { tasks_done_24h: 3, turns_coverage: null } },
    })
    if (notCounted.ok) {
      expect(notCounted.value.groups).toEqual([])
      expect(notCounted.value.configured_keepers).toBe(0)
    }

    const readTurns = (turns24h: number | null) => mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      scorecard24h: {
        ...uncounted, turns24h,
        turns24hCoverage: { ...completeCoverage(0), targetKeepers: 2 },
      },
      keeperDirectory: { configuredKeepers: 2, groups: [] },
    })
    expect(readTurns(null)).toMatchObject({
      ok: true,
      value: { scorecard: { turns_24h: null, turns_coverage: { observedTurns: 0, observedKeepers: 1 } } },
    })
    expect(readTurns(0).ok).toBe(false)

    const mismatchedGroup = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      scorecard24h: uncounted,
      keeperDirectory: { configuredKeepers: 0, groups: [{ group: 'Core', keeperCount: 2, keepers: ['alpha'] }] },
    })
    expect(mismatchedGroup.ok).toBe(false)
    if (!mismatchedGroup.ok) expect(mismatchedGroup.error.code).toBe('invalid_dashboard_shell')

    const blankGroupName = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      scorecard24h: uncounted,
      keeperDirectory: { configuredKeepers: 0, groups: [{ group: '   ', keeperCount: 1, keepers: ['alpha'] }] },
    })
    expect(blankGroupName.ok).toBe(false)

    expect(mapRelayPulseShell(null).ok).toBe(false)
  })
})
