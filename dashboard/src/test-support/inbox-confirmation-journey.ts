type Fixture = Record<string, unknown>

const revision = 'rev-current'

const idle: Fixture = { __typename: 'GoalCompletionIdle', idle: true }

const nodeId = (goalId: string) => btoa(`Goal:${goalId}`)

function verdict(goalId: string): Fixture {
  return {
    requestId: `vr-${goalId}`,
    verificationRunId: `vrun-${goalId}`,
    verificationRun: { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
    actor: 'verifier-a',
    evidence: { __typename: 'EvidenceUnresolvable', reference: `Rows of ${goalId} counted` },
    recordedAt: '2026-12-08T01:30:00Z',
    criterion: {
      revision,
      title: `Goal ${goalId}`,
      procedure: 'Count the rows',
      measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    },
  }
}

const proven = (goalId: string, provenAt = '2026-12-08T01:30:00Z'): Fixture => ({
  __typename: 'GoalProofProven',
  timing: { __typename: 'GoalConfirmationAwaitingTiming', creationToProofSeconds: 60, provenAt },
  verdict: verdict(goalId),
})

const confirmed = (goalId: string): Fixture => ({
  __typename: 'GoalHumanConfirmed',
  operatorId: 'operator-kim',
  confirmedAt: '2026-12-08T02:00:00Z',
  timing: { __typename: 'GoalConfirmationCompletedTiming', creationToProofSeconds: 60, proofToConfirmationSeconds: 1800 },
  verdict: verdict(goalId),
})

type Phase = 'EXECUTING' | 'PAUSED' | 'AWAITING_CONFIRMATION' | 'COMPLETED'

function goal(goalId: string, phase: Phase, completion: Fixture) {
  return {
    __typename: 'Goal',
    id: nodeId(goalId),
    goalId,
    criterionRevision: revision,
    title: `Goal ${goalId}`,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    procedure: 'Count the rows',
    dueDate: null,
    priority: 1,
    phase: { kind: phase, resumePhase: phase === 'PAUSED' ? 'EXECUTING' : null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    pushedToOperator: null,
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: { __typename: 'GoalVerificationRecord', goalId, completion },
    linkedTaskSummary: { total: 0 },
    tasks: [],
    pendingApprovalCount: 0,
    activity: { __typename: 'GoalActivityUnavailable', unavailable: true, detail: 'No activity' },
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision },
  }
}

export { confirmed, goal, idle, nodeId, proven, revision, type Fixture }
