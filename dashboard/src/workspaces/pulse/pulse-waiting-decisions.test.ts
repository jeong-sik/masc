import { describe, expect, it } from 'vitest'
import type { ReviewObservation, ReviewStopCause } from '../../lib/review-observation'
import type {
  HitlSourceStatusMap,
  PendingApprovalItem,
  PendingAskItem,
  PendingGateItem,
  PendingGoalConfirmItem,
  PendingVerificationItem,
} from '../../shell/shell-state'
import { attentionDetailLine, buildAttentionQueue, groupAttentionRows, orderAttentionRows } from './pulse-model'
import {
  buildWaitingDecisionRows,
  waitingDecisionSourceNotes,
  waitingElsewhereNote,
} from './pulse-waiting-decisions'

const T0_SEC = 1_795_000_000

const gate = (over: Partial<PendingGateItem> = {}): PendingGateItem => ({
  id: 'gate-1',
  keeper: 'sample-keeper',
  toolName: 'masc_git_push',
  phase: 'human_required',
  waitsForPerson: true,
  waitingSec: 90,
  requestedAt: T0_SEC,
  workspaceId: 'default', pushedToOperator: null,
  ...over,
})

const goal = (over: Partial<PendingGoalConfirmItem> = {}): PendingGoalConfirmItem => ({
  goalId: 'goal-1',
  title: 'Ship the release',
  updatedAt: '2026-11-25T00:00:00Z',
  workspaceId: 'default', pushedToOperator: null,
  ...over,
})

const verification = (over: Partial<PendingVerificationItem> = {}): PendingVerificationItem => ({
  requestId: 'vr-1',
  taskId: 'task-1',
  title: 'Verify the fix',
  worker: 'sample-keeper',
  waitingSinceMs: (T0_SEC + 60) * 1000,
  review: { kind: 'stopped', cause: 'not_reviewed', detail: null },
  workspaceId: 'default',
  ...over,
})

const none = { gates: [], goalConfirmations: [], verifications: [] } as const
const gateRows = (over: Partial<PendingGateItem>) => buildWaitingDecisionRows({ ...none, gates: [gate(over)] })
const verificationRows = (review: ReviewObservation) =>
  buildWaitingDecisionRows({ ...none, verifications: [verification({ review })] })

describe('workspaces/pulse waiting decisions', () => {
  it('has no rows when the shell holds no waiting decision', () => {
    expect(buildWaitingDecisionRows(none)).toEqual([])
  })

  it('lists a Channel Gate row a person has to decide as a held call, from the instant it was requested', () => {
    const [row] = gateRows({})
    expect(row).toMatchObject({
      id: 'gate:gate-1',
      kind: 'gate',
      severity: 'critical',
      keeper: 'sample-keeper',
      sinceSec: T0_SEC,
      expiresAtSec: null,
      route: '/work/inbox',
      title: 'Channel Gate 승인 요청 · masc_git_push',
    })
    expect(attentionDetailLine(row!)).toBe('sample-keeper · Auto Judge 완료 · Human 판단 필요')
    // Auto Judge stopped on the row: the call is held and nothing automatic will release it.
    expect(gateRows({ phase: 'blocked' })[0]).toMatchObject({ severity: 'critical' })
    expect(attentionDetailLine(gateRows({ phase: 'blocked' })[0]!))
      .toBe('sample-keeper · Auto Judge 종료 실패 · 재개나 Human 판단 필요')
    // The server's count of seconds is true only when it was built; no instant, no age.
    expect(gateRows({ requestedAt: null })[0]?.sinceSec).toBeNull()
  })

  it('does not list a Channel Gate row that Auto Judge is deciding', () => {
    expect(gateRows({ phase: 'judging' })).toEqual([])
  })

  it('lists a Channel Gate row no judgment has started on below the held calls', () => {
    expect(gateRows({ phase: 'queued' })[0]).toMatchObject({
      severity: 'warn',
      title: 'Channel Gate 판정 대기 · masc_git_push',
      detail: '판정 시작 대기',
    })
  })

  it('lists a Channel Gate row whose phase it does not know and says what the row carried', () => {
    for (const phase of ['unknown', 'held_for_review', '']) {
      expect(gateRows({ phase })[0]).toMatchObject({
        severity: 'warn',
        title: 'Channel Gate · masc_git_push',
        detail: `단계 확인 불가 (${phase})`,
      })
    }
  })

  it('lists a Goal waiting for confirmation without a Keeper, timed from its last change', () => {
    const [row] = buildWaitingDecisionRows({ ...none, goalConfirmations: [goal()] })
    expect(row).toMatchObject({
      id: 'goal-confirmation:goal-1',
      kind: 'goal_confirmation',
      severity: 'warn',
      keeper: null,
      sinceSec: Date.parse('2026-11-25T00:00:00Z') / 1000,
      route: '/work/inbox',
    })
    expect(row?.title).toContain('Ship the release')
    expect(attentionDetailLine(row!)).toBe('goal-1')
    for (const updatedAt of [null, '', 'yesterday', '2026-11-25 00:00:00']) {
      expect(buildWaitingDecisionRows({ ...none, goalConfirmations: [goal({ updatedAt })] })[0]?.sinceSec).toBeNull()
    }
  })

  it('lists a verification request whose review stopped before a verdict, with the reason the server gave', () => {
    const [row] = verificationRows({ kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' })
    expect(row).toMatchObject({
      id: 'verification:vr-1',
      kind: 'verification',
      severity: 'warn',
      // The submitter can be a session that is not a Keeper: it is in the detail.
      keeper: null,
      sinceSec: T0_SEC + 60,
      route: '/work/tasks',
      title: '검증이 판정 없이 멈춤 · Verify the fix',
    })
    expect(attentionDetailLine(row!)).toBe('task-1 · by=sample-keeper · 판정을 받지 못함 · no evaluator runtime')
    const causes: readonly ReviewStopCause[] = [
      'unavailable', 'not_reviewed', 'commit_failed', 'execution_repair_required', 'failed', 'cancelled',
    ]
    for (const cause of causes) {
      expect(verificationRows({ kind: 'stopped', cause, detail: null })).toHaveLength(1)
    }
    const bare = buildWaitingDecisionRows({
      ...none,
      verifications: [verification({ worker: null, waitingSinceMs: null })],
    })[0]
    expect(bare?.sinceSec).toBeNull()
    expect(attentionDetailLine(bare!)).toBe('task-1 · 판정을 받지 못함')
  })

  it('does not list a verification request that is under review or has no review recorded', () => {
    const notOnAPerson: readonly ReviewObservation[] = [
      { kind: 'absent' },
      { kind: 'unobserved', detail: null },
      { kind: 'running', detail: null },
      { kind: 'execution_pending', detail: null },
      { kind: 'approved', detail: null },
      { kind: 'rejected', detail: 'missing proof' },
      { kind: 'superseded', detail: null },
    ]
    for (const review of notOnAPerson) expect(verificationRows(review)).toEqual([])
  })

  it('says how many rows wait on a verdict and are not in the list', () => {
    expect(waitingElsewhereNote({ gates: [], verifications: [] })).toBeNull()
    // Rows that are in the list, and rows that already have a verdict, are not counted.
    expect(
      waitingElsewhereNote({
        gates: [gate(), gate({ id: 'g-q', phase: 'queued' }), gate({ id: 'g-b', phase: 'blocked' }), gate({ id: 'g-u', phase: 'unknown' })],
        verifications: [
          verification(),
          verification({ requestId: 'vr-a', review: { kind: 'approved', detail: null } }),
          verification({ requestId: 'vr-r', review: { kind: 'rejected', detail: null } }),
          verification({ requestId: 'vr-s', review: { kind: 'superseded', detail: null } }),
          verification({ requestId: 'vr-x', review: { kind: 'unrecognized', state: 'escalated', detail: null } }),
        ],
      }),
    ).toBeNull()
    expect(
      waitingElsewhereNote({
        gates: [gate({ phase: 'judging' }), gate({ id: 'g-2', phase: 'judging' }), gate({ id: 'g-3' })],
        verifications: [],
      }),
    ).toBe('목록 밖: 판정 중인 Channel Gate 2건 (「승인 · 질문」·「Task」에 있음)')
    expect(
      waitingElsewhereNote({
        gates: [gate({ phase: 'judging' })],
        verifications: [
          verification({ requestId: 'vr-1', review: { kind: 'absent' } }),
          verification({ requestId: 'vr-2', review: { kind: 'unobserved', detail: null } }),
          verification({ requestId: 'vr-3', review: { kind: 'running', detail: null } }),
          verification({ requestId: 'vr-4', review: { kind: 'execution_pending', detail: null } }),
          verification({ requestId: 'vr-5' }),
        ],
      }),
    ).toBe('목록 밖: 판정 중인 Channel Gate 1건 · 판정을 기다리는 검증 4건 (「승인 · 질문」·「Task」에 있음)')
  })

  it('lists a verification request in a review state it does not know', () => {
    expect(verificationRows({ kind: 'unrecognized', state: 'escalated', detail: null })[0]).toMatchObject({
      severity: 'warn',
      title: '검증 상태 확인 불가 · Verify the fix',
      detail: 'task-1 · by=sample-keeper · escalated',
    })
  })

  const approval = (id: string, askedAt: number, timeoutSec: number): PendingApprovalItem => ({
    approvalId: id,
    keeper: 'sample-keeper',
    toolCallId: `tc-${id}`,
    tool: 'bash',
    args: '{}',
    question: 'Run it?',
    because: '',
    askedAt,
    timeoutSec,
    workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true,
    revision: `${id}:${askedAt}`,
  })

  it('orders the shell rows with the rest of the queue: held calls first, then the longest wait', () => {
    const ask: PendingAskItem = {
      askId: 'ask-1',
      keeper: 'sample-keeper',
      prompt: 'Which branch?',
      questionCount: 1,
      askedAt: T0_SEC + 30,
      workspaceId: 'default', pushedToOperator: null,
      revision: 'a-1',
    }
    const ordered = orderAttentionRows([
      ...buildAttentionQueue({ approvals: [], asks: [ask], keepers: [] }),
      ...buildWaitingDecisionRows({
        gates: [gate({ requestedAt: T0_SEC + 500 }), gate({ id: 'gate-q', phase: 'queued', requestedAt: T0_SEC - 900 })],
        goalConfirmations: [goal({ updatedAt: null })],
        verifications: [verification()],
      }),
    ])
    expect(ordered.map((row) => row.id)).toEqual([
      'gate:gate-1',
      'gate:gate-q',
      'ask:ask-1',
      'verification:vr-1',
      'goal-confirmation:goal-1',
    ])
  })

  it('folds verifications stopped for the same cause into one entry at the place of the first', () => {
    const stopped = (id: string, cause: ReviewStopCause) =>
      verification({ requestId: id, taskId: `task-${id}`, review: { kind: 'stopped', cause, detail: null } })
    const rows = orderAttentionRows(buildWaitingDecisionRows({
      gates: [gate({ requestedAt: T0_SEC + 500 })],
      goalConfirmations: [],
      verifications: [
        stopped('a', 'not_reviewed'),
        stopped('b', 'commit_failed'),
        stopped('c', 'not_reviewed'),
        stopped('d', 'not_reviewed'),
      ],
    }))
    const entries = groupAttentionRows(rows)

    expect(entries.map((entry) => entry.kind)).toEqual(['row', 'cause', 'row'])
    const group = entries[1]
    if (group?.kind !== 'cause') throw new Error('expected a cause entry')
    expect(group.head.id).toBe('verification:a')
    expect(group.items.map((row) => row.id)).toEqual(['verification:a', 'verification:c', 'verification:d'])
    expect(entries[2]?.kind === 'row' && entries[2].item.id).toBe('verification:b')
  })

  it('keeps a held call that lapses ahead of held calls that can sit', () => {
    // Ten Gate rows two hours old, and a tool approval asked twenty seconds ago that lapses in five minutes.
    const gates = Array.from({ length: 10 }, (_, index) =>
      gate({ id: `gate-${index}`, requestedAt: T0_SEC - 7200 + index }))
    const ordered = orderAttentionRows([
      ...buildWaitingDecisionRows({ ...none, gates }),
      ...buildAttentionQueue({
        approvals: [approval('late', T0_SEC - 20, 600), approval('soon', T0_SEC - 10, 300)],
        asks: [],
        keepers: [],
      }),
    ])
    // Nearest deadline first, then the rows without one, earliest first.
    expect(ordered.slice(0, 3).map((row) => row.id)).toEqual(['approval:soon', 'approval:late', 'gate:gate-0'])
  })

  const ok: HitlSourceStatusMap = {
    approvals: { kind: 'ok' },
    asks: { kind: 'ok' },
    gate: { kind: 'ok' },
    planning: { kind: 'ok' },
    verification: { kind: 'ok' },
  }
  const nothingHeld = { approvals: 0, asks: 0, gate: 0, planning: 0, verification: 0 }

  it('says which shell source failed and which was not read whole, with the reason', () => {
    expect(waitingDecisionSourceNotes({ status: ok, reading: false, held: nothingHeld }))
      .toEqual({ errors: [], unchecked: [], loading: false })
    expect(
      waitingDecisionSourceNotes({
        status: {
          approvals: { kind: 'failed', message: 'HTTP 500' },
          asks: { kind: 'unread' },
          gate: { kind: 'failed', message: 'HTTP 503' },
          planning: { kind: 'unread' },
          verification: { kind: 'partial', message: '읽기 불가 3건' },
        },
        reading: false,
        held: nothingHeld,
      }),
    ).toEqual({
      errors: ['도구 승인 조회 실패: HTTP 500', 'Channel Gate 조회 실패: HTTP 503'],
      unchecked: ['Keeper 질문 (조회 대기)', 'Goal 확인 (조회 대기)', '검증 대기 (일부만 확인: 읽기 불가 3건)'],
      loading: false,
    })
    expect(
      waitingDecisionSourceNotes({
        status: { ...ok, verification: { kind: 'recovered', message: 'backlog 복구본' } },
        reading: false,
        held: nothingHeld,
      }).unchecked,
    ).toEqual(['검증 대기 (복구본: backlog 복구본)'])
  })

  it('reads an unread source as loading while the shell has a read out', () => {
    const unread = { ...ok, gate: { kind: 'unread' }, planning: { kind: 'unread' } } as const
    expect(waitingDecisionSourceNotes({ status: unread, reading: true, held: nothingHeld }))
      .toEqual({ errors: [], unchecked: [], loading: true })
    // A read that is out does not turn a failure or a partial read into loading.
    expect(
      waitingDecisionSourceNotes({
        status: { ...ok, gate: { kind: 'failed', message: 'HTTP 503' } },
        reading: true,
        held: nothingHeld,
      }),
    ).toEqual({ errors: ['Channel Gate 조회 실패: HTTP 503'], unchecked: [], loading: false })
  })

  it('says the rows of a failed source are the last ones read', () => {
    expect(
      waitingDecisionSourceNotes({
        status: { ...ok, gate: { kind: 'failed', message: 'HTTP 503' } },
        reading: false,
        held: { ...nothingHeld, gate: 2 },
      }).errors,
    ).toEqual(['Channel Gate 조회 실패: HTTP 503 (아래 Channel Gate 행은 마지막으로 읽은 것)'])
  })
})
