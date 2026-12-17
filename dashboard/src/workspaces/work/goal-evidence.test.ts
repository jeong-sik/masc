import { fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'

type Fixture = Record<string, unknown>

const revision = 'rev-current'

function goal(id: string, parts: { readonly measurement: Fixture; readonly phase?: string; readonly verification?: Fixture }): Fixture {
  return {
    id: btoa(`Goal:${id}`),
    goalId: id,
    criterionRevision: revision,
    title: `Goal ${id}`,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    procedure: 'Count the rows',
    dueDate: null,
    priority: 1,
    phase: { kind: parts.phase ?? 'EXECUTING', resumePhase: null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: parts.verification ?? {
      __typename: 'GoalVerificationRecord',
      goalId: id,
      completion: { __typename: 'GoalCompletionIdle', idle: true },
    },
    linkedTaskSummary: { total: 0 },
    tasks: [],
    pendingApprovalCount: 0,
    activity: {
      __typename: 'GoalActivityUnavailable',
      unavailable: true,
      detail: 'No timestamp candidate parsed for this goal',
    },
    measurement: parts.measurement,
  }
}

function reported(evidence: Fixture): Fixture {
  return {
    __typename: 'GoalMeasurementReported',
    criterionRevision: revision,
    observedValue: '3',
    actor: 'keeper-a',
    recordedAt: '2026-12-08T01:00:00Z',
    evidence,
  }
}

const notRecorded: Fixture = { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision }

function verdict(goalId: string, evidence: string): Fixture {
  return {
    requestId: `vr-${goalId}`,
    verificationRunId: `vrun-${goalId}`,
    verificationRun: { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
    actor: 'verifier-a',
    evidence: { __typename: 'EvidenceUnresolvable', reference: evidence },
    recordedAt: '2026-12-08T01:30:00Z',
    criterion: {
      revision,
      title: `Goal ${goalId}`,
      procedure: 'Count the rows',
      measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    },
  }
}

function text(element: Element | null): string {
  return (element?.textContent ?? '').replace(/\s+/g, ' ').trim()
}

async function openGoal(goals: readonly Fixture[], goalId: string) {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
    const body = typeof init?.body === 'string' ? init.body : ''
    if (url.startsWith('/graphql') && (url.includes('GoalsTabGoalsQuery') || body.includes('GoalsTabGoalsQuery'))) {
      return Response.json({ data: { goals: { __typename: 'GoalsSnapshot', goals } } })
    }
    if (url.startsWith('/graphql') && (url.includes('GoalsTabReadsVerificationRequestsQuery') || body.includes('GoalsTabReadsVerificationRequestsQuery'))) {
      return Response.json({
        data: {
          verificationRequests: {
            truncated: false,
            backlogError: null,
            backlogRecovery: null,
            awaitingUnresolvedTotal: 0,
            unreadableTotal: 0,
            requests: [],
          },
        },
      })
    }
    return Response.json({})
  }))
  const onNavigate = vi.fn()
  const { GoalsTab } = await import('./index')
  const view = render(routed(GoalsTab, { subroute: 'goals', entityId: goalId, onNavigate, onInspect: vi.fn() }))
  const measurement = await view.findByTestId('goal-latest-measurement')
  return { view, measurement, onNavigate }
}

describe('Goals tab: the latest measurement and its evidence', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
  })

  it.each([
    ['EvidenceArtifact', { __typename: 'EvidenceArtifact', reference: 'artifact:reports/rows.txt', path: 'reports/rows.txt' }, '증거 산출물 파일 reports/rows.txt'],
    ['EvidenceNote', { __typename: 'EvidenceNote', reference: 'note:counted by hand', text: 'counted by hand' }, '증거 메모 · counted by hand'],
    ['EvidenceFusionRun', { __typename: 'EvidenceFusionRun', reference: 'fusion:run-9', runId: 'run-9' }, '증거 Fusion 실행 run-9'],
    ['a kind this build does not know', { __typename: 'EvidenceFuture', reference: 'future:1' }, '증거 이 화면이 모르는 증거 종류입니다 (EvidenceFuture)'],
  ])('draws %s evidence as text', async (_kind, evidence, expected) => {
    const { measurement } = await openGoal([goal('g', { measurement: reported(evidence) })], 'g')
    expect(text(measurement)).toContain('최근 측정 3')
    expect(text(measurement)).toContain(`keeper-a ·`)
    expect(text(measurement)).toContain(`기준 버전 ${revision}`)
    expect(text(within(measurement).getByTestId('goal-measurement-evidence'))).toBe(expected)
    expect(within(measurement).queryByRole('button')).toBeNull()
  })

  it.each([
    ['EvidenceBoardPost', { __typename: 'EvidenceBoardPost', reference: 'board:post-17', postId: 'post-17' }, 'Board 글 post-17 →', '/knowledge/board/post-17'],
    ['EvidenceTask', { __typename: 'EvidenceTask', reference: 'task:task-7', taskId: 'task-7' }, 'Task task-7 →', '/work/tasks/task-7'],
  ])('links %s evidence to its screen', async (_kind, evidence, label, path) => {
    const { measurement, onNavigate } = await openGoal([goal('g', { measurement: reported(evidence) })], 'g')
    fireEvent.click(within(measurement).getByRole('button', { name: label }))
    expect(onNavigate).toHaveBeenCalledWith(path)
  })

  it('says nothing was measured under the current criterion', async () => {
    const { measurement } = await openGoal([goal('g', { measurement: notRecorded })], 'g')
    expect(text(measurement)).toContain('지금 기준으로 잰 기록이 없습니다.')
    expect(text(measurement.querySelector('.wk-muted-sm'))).toBe(`기준 버전 ${revision}`)
    expect(within(measurement).queryByTestId('goal-measurement-evidence')).toBeNull()
  })

  it('says the measurement record could not be read, with the reason', async () => {
    const { measurement } = await openGoal(
      [goal('g', { measurement: { __typename: 'GoalMeasurementUnavailable', reason: 'SOURCE_UNAVAILABLE', detail: 'invalid JSON' } })],
      'g',
    )
    expect(measurement.getAttribute('role')).toBe('alert')
    expect(text(measurement)).toBe('측정 기록을 읽지 못했습니다 · invalid JSON')
  })

  it('names a measurement result this build does not know', async () => {
    const { measurement } = await openGoal([goal('g', { measurement: { __typename: 'GoalMeasurementFuture' } })], 'g')
    expect(text(measurement)).toBe('이 화면이 모르는 측정 결과입니다 (GoalMeasurementFuture)')
  })

  it('shows who confirmed a completed Goal, when, and the verification run', async () => {
    const { view } = await openGoal([goal('g-done', {
      measurement: notRecorded,
      phase: 'COMPLETED',
      verification: {
        __typename: 'GoalVerificationRecord',
        goalId: 'g-done',
        completion: {
          __typename: 'GoalHumanConfirmed',
          operatorId: 'operator-kim',
          confirmedAt: '2026-12-08T02:00:00Z',
          timing: { __typename: 'GoalConfirmationCompletedTiming', creationToProofSeconds: 60, proofToConfirmationSeconds: 1800 },
          verdict: verdict('g-done', 'All rows counted'),
        },
      },
    })], 'g-done')
    const confirmedBy = view.getByTestId('goal-confirmed-by')
    expect(text(confirmedBy.querySelector('.wk-kv-k'))).toBe('완료 확인')
    expect(text(confirmedBy.querySelector('.wk-kv-v'))).toMatch(/^operator-kim · /)
    expect(confirmedBy.querySelector('time')?.dateTime).toBe('2026-12-08T02:00:00.000Z')
    expect(text(view.getByTestId('goal-verification-run-id'))).toBe('vrun-g-done')
  })

  it('lets a member read the verdict evidence of a Goal awaiting confirmation; only an admin confirms', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const { view } = await openGoal([goal('g-wait', {
      measurement: notRecorded,
      phase: 'AWAITING_CONFIRMATION',
      verification: {
        __typename: 'GoalVerificationRecord',
        goalId: 'g-wait',
        completion: {
          __typename: 'GoalProofProven',
          timing: { __typename: 'GoalConfirmationAwaitingTiming', creationToProofSeconds: 60, provenAt: '2026-12-08T01:30:00Z' },
          verdict: verdict('g-wait', 'Rows counted by the verifier'),
        },
      },
    })], 'g-wait')
    expect(text(view.getByTestId('goal-confirm-admin-locked'))).toBe('최종 완료 확정은 관리자만 할 수 있습니다.')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    expect(text(disclosure)).toContain('Rows counted by the verifier')
    expect(text(within(disclosure).getByTestId('goal-verification-run-id'))).toBe('vrun-g-wait')
    expect(view.queryByRole('button', { name: /최종 완료 확정/ })).toBeNull()
  })
})
