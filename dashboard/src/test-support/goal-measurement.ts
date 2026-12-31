type Fixture = Record<string, unknown>

export const revision = 'rev-current'

export function goal(id: string, parts: { readonly measurement: Fixture; readonly phase?: string; readonly verification?: Fixture }): Fixture {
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
    linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 0, archived: 0 },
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

export function reported(evidence: Fixture): Fixture {
  return {
    __typename: 'GoalMeasurementReported',
    criterionRevision: revision,
    observedValue: '3',
    actor: 'keeper-a',
    recordedAt: '2026-12-08T01:00:00Z',
    evidence,
  }
}

export const notRecorded: Fixture = { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision }

export function quantityGoal(unit: string, measurement: Fixture = notRecorded) {
  return {
    ...goal('g', { measurement }),
    measure: { __typename: 'GoalQuantityMeasure', unit, direction: 'AT_LEAST', target: 10 },
  }
}
