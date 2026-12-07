import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { RelayTransportError, resetRelayEnvironmentForTest } from '../core/relay-environment'
import type { DashboardGoalVerificationRunsQuery$data } from '../__generated__/DashboardGoalVerificationRunsQuery.graphql'
import {
  fetchGoalVerificationRuns,
  mapRelayGoalVerificationRunsResponse,
} from './dashboard-goal-verification-runs'

type RelayRow = DashboardGoalVerificationRunsQuery$data['goalVerificationRuns']['rows'][number]
type RelayReviewRow = Extract<RelayRow, { readonly __typename: 'GoalVerificationReviewRun' }>
type RelayCompletedState = Extract<RelayReviewRow['state'], { readonly __typename: 'GoalVerificationRunCompleted' }>
type RelayOutcome = RelayCompletedState['outcome']
type RelayScanSkipped = Extract<RelayRow, { readonly __typename: 'GoalVerificationScanSkipped' }>

function makeReviewRow(
  overrides: {
    runId?: string
    goalId?: string
    requestId?: string
    reviewKind?: RelayReviewRow['reviewKind']
    criterion?: RelayReviewRow['criterion']
    state?: RelayReviewRow['state']
    outcome?: RelayOutcome
    evaluatedVerdict?: RelayCompletedState['evaluatedVerdict']
    evaluatorRuntime?: string | null
    tools?: RelayCompletedState['tools']
  } = {},
): RelayReviewRow {
  return {
    __typename: 'GoalVerificationReviewRun',
    runId: overrides.runId ?? '019f-goal-run',
    goalId: overrides.goalId ?? 'goal-a',
    requestId: overrides.requestId ?? 'request-a',
    criterion: overrides.criterion ?? {
      revision: 'rev-1',
      title: 'Verify three services',
      procedure: 'Check every service health endpoint.',
      measure: { __typename: 'GoalCountMeasure', noun: 'services', total: 3 },
    },
    reviewKind: overrides.reviewKind ?? 'PROOF',
    authorityActor: 'verifier_exact',
    startedAt: 1_786_000_000,
    state: overrides.state ?? {
      __typename: 'GoalVerificationRunCompleted',
      elapsedSeconds: 1.25,
      evaluatorRuntime: overrides.evaluatorRuntime === undefined ? 'reviewer-runtime' : overrides.evaluatorRuntime,
      evaluatedVerdict: overrides.evaluatedVerdict === undefined
        ? { decision: 'APPROVED', reason: 'three services verified' }
        : overrides.evaluatedVerdict,
      tools: overrides.tools ?? [{
        toolName: 'verification_read_file',
        inputJson: JSON.stringify({ producer: 'builder', file_path: 'artifacts/proof.txt' }),
        disposition: 'COMPLETED',
        outputExcerpt: 'proof bytes',
        outputTruncated: false,
        durationMs: 3,
        finishedAt: 1_786_000_001,
      }],
      outcome: overrides.outcome ?? { __typename: 'GoalVerificationOutcomeCommitted', committed: true },
    },
  }
}

function makeScanSkippedRow(
  overrides: Partial<RelayScanSkipped['unavailable']> = {},
  runId = '019f-scan',
): RelayScanSkipped {
  return {
    __typename: 'GoalVerificationScanSkipped',
    runId,
    startedAt: 1_786_000_002,
    unavailable: {
      reason: 'SCHEMA_REJECTED',
      field: 'criterion_revision',
      file: '/work/.masc/goals.json',
      mirror: { status: 'MIRROR_DECODES', goalCount: 97 },
      resetStep: 'REPAIR_FIELD',
      ...overrides,
    },
  }
}

function snapshot(
  rows: readonly RelayRow[],
  generatedAt = '2026-08-21T00:00:00Z',
): DashboardGoalVerificationRunsQuery$data {
  return {
    goalVerificationRuns: {
      generatedAt,
      rows,
    },
  }
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resetRelayEnvironmentForTest()
})

describe('mapRelayGoalVerificationRunsResponse', () => {
  it('keeps a non-breaking-space Goal ID beside another run', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(
      snapshot([makeReviewRow({ goalId: '\u00a0' }), makeReviewRow({ runId: 'other-run', goalId: 'goal-a' })]),
    )
    expect(parsed.runs.map(run => run.goalId)).toEqual(['\u00a0', 'goal-a'])
  })

  it.each(['', ' \t'])('rejects an empty Goal ID %s', goalId => {
    expect(() =>
      mapRelayGoalVerificationRunsResponse(snapshot([makeReviewRow({ goalId })])),
    ).toThrow('goalId')
  })

  it('preserves a legacy padded nonblank Goal ID in the run record', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(snapshot([makeReviewRow({ goalId: ' goal-a ' })]))
    expect(parsed.runs[0]?.goalId).toBe(' goal-a ')
  })

  it('keeps the Goal identity, proof kind, runtime, and parsed tool evidence', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(snapshot([makeReviewRow()]))
    expect(parsed.runs[0]).toMatchObject({
      goalId: 'goal-a',
      reviewKind: 'proof',
      status: 'committed',
      evaluatorRuntime: 'reviewer-runtime',
      tools: [{
        toolName: 'verification_read_file',
        input: { producer: 'builder', file_path: 'artifacts/proof.txt' },
        disposition: 'completed',
      }],
    })
  })

  it('maps quantity and done_when GoalCriterion measures', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(snapshot([
      makeReviewRow({
        runId: 'q-run',
        criterion: {
          revision: 'r2',
          title: 'Latency',
          procedure: 'Measure p95',
          measure: { __typename: 'GoalQuantityMeasure', unit: 'ms', direction: 'AT_MOST', target: 150 },
        },
      }),
      makeReviewRow({
        runId: 'd-run',
        criterion: {
          revision: 'r3',
          title: 'Docs',
          procedure: 'Inspect README',
          measure: { __typename: 'GoalDoneWhenMeasure', condition: 'All examples run' },
        },
      }),
    ]))
    expect(parsed.runs[0]?.criterion.measure).toEqual({ kind: 'quantity', unit: 'ms', direction: 'at_most', target: 150 })
    expect(parsed.runs[1]?.criterion.measure).toEqual({ kind: 'done_when', condition: 'All examples run' })
  })

  it('keeps a deferred run with null evaluatedVerdict and its recorded explanation', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(
      snapshot([
        makeReviewRow({
          outcome: { __typename: 'GoalVerificationOutcomeDeferred', detail: 'linked task has no performer tree' },
          evaluatedVerdict: null,
          tools: [],
        }),
      ]),
    )
    expect(parsed.runs[0]).toMatchObject({
      status: 'deferred',
      evaluatedVerdict: null,
      detail: 'linked task has no performer tree',
    })
  })

  it.each([
    ['superseded', 'GoalVerificationOutcomeSuperseded'],
    ['review_cancelled', 'GoalVerificationOutcomeReviewCancelled'],
    ['raised', 'GoalVerificationOutcomeRaised'],
  ] as const)('retains a %s run and its evaluated evidence', (status, typename) => {
    const parsed = mapRelayGoalVerificationRunsResponse(
      snapshot([
        makeReviewRow({
          outcome: { __typename: typename, detail: 'new proof request replaced the old one' },
        }),
      ]),
    )
    expect(parsed.runs[0]).toMatchObject({
      status,
      requestId: 'request-a',
      criterion: { measure: { kind: 'count', noun: 'services', total: 3 } },
      evaluatedVerdict: { decision: 'approved', reason: 'three services verified' },
    })
  })

  it.each([
    { __typename: 'GoalVerificationOutcomeReviewed', reviewed: true },
    { __typename: 'GoalVerificationOutcomeCommitted', committed: true },
  ] as const)('rejects $outcome.__typename without an evaluated verdict', outcome => {
    expect(() =>
      mapRelayGoalVerificationRunsResponse(snapshot([makeReviewRow({ outcome, evaluatedVerdict: null })])),
    ).toThrow('requires an evaluated verdict')
  })

  it('keeps a skipped scan beside the reviews with the GoalStoreUnavailable members', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(
      snapshot([makeReviewRow(), makeScanSkippedRow()]),
    )
    expect(parsed.runs).toHaveLength(1)
    expect(parsed.skippedScans).toEqual([{
      runId: '019f-scan',
      startedAt: 1_786_000_002,
      reason: 'schema_rejected',
      field: 'criterion_revision',
      file: '/work/.masc/goals.json',
      mirror: { status: 'mirror_decodes', goalCount: 97 },
      resetStep: 'repair_field',
    }])
    expect(parsed.count).toBe(2)
  })

  it('keeps observed nonregular primary and mirror statuses distinct from I/O errors', () => {
    const parsed = mapRelayGoalVerificationRunsResponse(
      snapshot([
        makeScanSkippedRow({
          reason: 'NONREGULAR',
          field: null,
          mirror: { status: 'MIRROR_NONREGULAR', goalCount: null },
          resetStep: 'INSPECT_PATH',
        }, 'scan-special'),
      ]),
    )
    expect(parsed.skippedScans[0]).toMatchObject({
      reason: 'nonregular',
      mirror: { status: 'mirror_nonregular', goalCount: null },
      resetStep: 'inspect_path',
    })
  })

  it.each([
    [{ reason: 'NONREGULAR', field: 'unexpected', mirror: { status: 'MIRROR_NONREGULAR', goalCount: null }, resetStep: 'INSPECT_PATH' }, 'nonregular carries a field'],
    [{ reason: 'NONREGULAR', field: null, mirror: { status: 'MIRROR_NONREGULAR', goalCount: 1 }, resetStep: 'INSPECT_PATH' }, 'mirror_nonregular carries a goalCount'],
  ] as const)('rejects inconsistent skipped-scan members', (patch, message) => {
    expect(() =>
      mapRelayGoalVerificationRunsResponse(snapshot([makeScanSkippedRow(patch)])),
    ).toThrow(message)
  })

  it('rejects unknown row typenames and future enum values as non-retryable decode errors', () => {
    const assertNonRetryableDecode = (fn: () => unknown, pattern: RegExp) => {
      try {
        fn()
        throw new Error('expected RelayTransportError')
      } catch (err) {
        expect(err).toBeInstanceOf(RelayTransportError)
        const relayErr = err as RelayTransportError
        expect(relayErr.apiError.kind).toBe('decode')
        expect(relayErr.apiError.retryable).toBe(false)
        expect(relayErr.message).toMatch(pattern)
      }
    }

    assertNonRetryableDecode(
      () => mapRelayGoalVerificationRunsResponse(snapshot([{ __typename: '%other' } as RelayRow])),
      /unknown typename/,
    )
    assertNonRetryableDecode(
      () => mapRelayGoalVerificationRunsResponse(snapshot([makeReviewRow({ reviewKind: '%future added value' })])),
      /reviewKind has unknown value/,
    )
    assertNonRetryableDecode(
      () => mapRelayGoalVerificationRunsResponse(snapshot([
        makeReviewRow({ evaluatedVerdict: { decision: '%future added value', reason: 'x' } }),
      ])),
      /decision has unknown value/,
    )
  })
})

describe('fetchGoalVerificationRuns', () => {
  it('queries Query.goalVerificationRuns via GET /graphql', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(
        JSON.stringify({ data: snapshot([]) }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchGoalVerificationRuns()
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const calledUrl = String(fetchMock.mock.calls[0]?.[0] ?? '')
    expect(calledUrl.startsWith('/graphql?query=')).toBe(true)
    expect(calledUrl).toContain('operationName=DashboardGoalVerificationRunsQuery')
    expect(result).toEqual({ runs: [], skippedScans: [], count: 0, generatedAt: '2026-08-21T00:00:00Z' })
  })
})
