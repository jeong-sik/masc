// The registry exists so a review that produced no verdict is visible. These
// cases pin that the Relay mapper never turns such a row into something
// healthier than it is, and that each outcome's cause survives into the one
// column the panel shows.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { RelayTransportError, resetRelayEnvironmentForTest } from '../core/relay-environment'
import type { DashboardVerificationRunsQuery$data } from '../__generated__/DashboardVerificationRunsQuery.graphql'
import {
  fetchVerificationRuns,
  mapRelayVerificationRunsResponse,
  type DashboardVerificationRunsResponse,
  type VerificationRunRecord,
} from './dashboard-verification-runs'

type RelayRun = Extract<
  DashboardVerificationRunsQuery$data['verificationRuns'],
  { readonly __typename: 'VerificationRunsSnapshot' }
>['runs'][number]
type RelayCompletedState = Extract<RelayRun['state'], { readonly __typename: 'VerificationRunCompleted' }>
type RelayOutcome = RelayCompletedState['outcome']
type RelayTool = RelayCompletedState['tools'][number]

function onlyRun(parsed: DashboardVerificationRunsResponse): VerificationRunRecord {
  expect(parsed.runs).toHaveLength(1)
  const [run] = parsed.runs
  if (!run) throw new Error('expected exactly one run')
  return run
}

function makeCompletedRun(
  overrides: {
    verificationId?: string
    taskId?: string
    producer?: string
    authorityKind?: 'SYSTEM_LLM_AGENT' | 'HUMAN_OPERATOR'
    authorityActor?: string
    startedAt?: number
    elapsedSeconds?: number
    evaluatorRuntime?: string | null
    tools?: readonly RelayTool[]
    outcome?: RelayOutcome
  } = {},
): RelayRun {
  return {
    verificationId: overrides.verificationId ?? 'vrf-24b43c36',
    taskId: overrides.taskId ?? 'task-136',
    producer: overrides.producer ?? 'keeper-exampleorg-agent',
    authorityKind: overrides.authorityKind ?? 'SYSTEM_LLM_AGENT',
    authorityActor: overrides.authorityActor ?? 'system-llm-agent-473b608e',
    startedAt: overrides.startedAt ?? 1_754_000_000,
    state: {
      __typename: 'VerificationRunCompleted',
      elapsedSeconds: overrides.elapsedSeconds ?? 2.5,
      evaluatorRuntime: overrides.evaluatorRuntime === undefined ? 'judge-runtime' : overrides.evaluatorRuntime,
      tools: overrides.tools ?? [],
      outcome: overrides.outcome ?? { __typename: 'VerificationOutcomeApproved', reason: '' },
    },
  }
}

function snapshot(
  runs: readonly RelayRun[],
  generatedAt = '2026-08-05T00:00:00Z',
): DashboardVerificationRunsQuery$data {
  return {
    verificationRuns: {
      __typename: 'VerificationRunsSnapshot' as const,
      generatedAt,
      runs,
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

describe('mapRelayVerificationRunsResponse', () => {
  it('maps a running review without terminal fields', () => {
    const runningRun: RelayRun = {
      verificationId: 'vrf-run-1',
      taskId: 'task-1',
      producer: 'keeper-a',
      authorityKind: 'SYSTEM_LLM_AGENT',
      authorityActor: 'verifier-1',
      startedAt: 1_754_000_000,
      state: { __typename: 'VerificationRunRunning', running: true },
    }
    const parsed = mapRelayVerificationRunsResponse(snapshot([runningRun]))
    expect(onlyRun(parsed)).toMatchObject({
      verificationId: 'vrf-run-1',
      status: 'running',
      elapsedSeconds: undefined,
      tools: undefined,
      cause: undefined,
    })
  })

  it.each([
    ['execution_pending', 'VerificationOutcomeExecutionPending'],
    ['execution_repair_required', 'VerificationOutcomeExecutionRepairRequired'],
  ] as const)('preserves %s without rejecting the response', (status, typename) => {
    const parsed = mapRelayVerificationRunsResponse(
      snapshot(
        [makeCompletedRun({ outcome: { __typename: typename, detail: 'original execution observation' } })],
        '2026-10-26T10:00:00Z',
      ),
    )
    expect(onlyRun(parsed)).toMatchObject({ status, cause: 'original execution observation' })
  })

  it('maps a completed review onto the record shape', () => {
    const parsed = mapRelayVerificationRunsResponse(snapshot([makeCompletedRun()]))
    expect(parsed.count).toBe(1)
    expect(parsed.generatedAt).toBe('2026-08-05T00:00:00Z')
    expect(onlyRun(parsed)).toMatchObject({
      verificationId: 'vrf-24b43c36',
      taskId: 'task-136',
      producer: 'keeper-exampleorg-agent',
      authorityActor: 'system-llm-agent-473b608e',
      status: 'approved',
      elapsedSeconds: 2.5,
      evaluatorRuntime: 'judge-runtime',
      cause: '',
    })
  })

  it('parses inputJson and maps all tool dispositions', () => {
    const parsed = mapRelayVerificationRunsResponse(
      snapshot([
        makeCompletedRun({
          tools: [
            {
              toolName: 'report_review_verdict',
              inputJson: JSON.stringify({ verdict: 'APPROVE' }),
              disposition: 'COMPLETED',
              outputExcerpt: 'Completion verdict recorded: APPROVE',
              outputTruncated: false,
              durationMs: 1.25,
              finishedAt: 1_786_000_002.25,
            },
            {
              toolName: 'deferred_tool',
              inputJson: 'null',
              disposition: 'DEFERRED',
              outputExcerpt: 'waiting',
              outputTruncated: false,
              durationMs: 0,
              finishedAt: 1_786_000_003,
            },
            {
              toolName: 'failed_tool',
              inputJson: '[1,2]',
              disposition: 'FAILED',
              outputExcerpt: 'err',
              outputTruncated: true,
              durationMs: 4,
              finishedAt: 1_786_000_004,
            },
          ],
        }),
      ]),
    )
    expect(onlyRun(parsed).tools).toEqual([
      {
        toolName: 'report_review_verdict',
        input: { verdict: 'APPROVE' },
        disposition: 'completed',
        outputExcerpt: 'Completion verdict recorded: APPROVE',
        outputTruncated: false,
        durationMs: 1.25,
        finishedAt: 1_786_000_002.25,
      },
      {
        toolName: 'deferred_tool',
        input: null,
        disposition: 'deferred',
        outputExcerpt: 'waiting',
        outputTruncated: false,
        durationMs: 0,
        finishedAt: 1_786_000_003,
      },
      {
        toolName: 'failed_tool',
        input: [1, 2],
        disposition: 'failed',
        outputExcerpt: 'err',
        outputTruncated: true,
        durationMs: 4,
        finishedAt: 1_786_000_004,
      },
    ])
  })

  it('keeps a tool call whose words the reader may not read', () => {
    const parsed = mapRelayVerificationRunsResponse(
      snapshot([
        makeCompletedRun({
          tools: [
            {
              toolName: 'read_file',
              inputJson: null,
              disposition: 'COMPLETED',
              outputExcerpt: null,
              outputTruncated: false,
              durationMs: 3,
              finishedAt: 1_786_000_005,
            },
          ],
        }),
      ]),
    )
    expect(onlyRun(parsed).tools).toEqual([
      {
        toolName: 'read_file',
        disposition: 'completed',
        outputTruncated: false,
        durationMs: 3,
        finishedAt: 1_786_000_005,
      },
    ])
  })

  it('decodes all terminal verification outcome union arms with their required payloads', () => {
    const cases: Array<{ status: string; outcome: RelayOutcome; cause: string; gate?: string; stage?: string }> = [
      { status: 'approved', outcome: { __typename: 'VerificationOutcomeApproved', reason: 'ran the suite: 9355/9355' }, cause: 'ran the suite: 9355/9355' },
      { status: 'rejected', outcome: { __typename: 'VerificationOutcomeRejected', reason: 'proof did not establish completion' }, cause: 'proof did not establish completion' },
      { status: 'infrastructure_unavailable', outcome: { __typename: 'VerificationOutcomeInfrastructureUnavailable', stage: 'REVIEW_PREPARATION', detail: 'repository unavailable' }, cause: 'repository unavailable', stage: 'review_preparation' },
      { status: 'infrastructure_unavailable', outcome: { __typename: 'VerificationOutcomeInfrastructureUnavailable', stage: 'LOOKUP_SURFACE', detail: 'producer metadata unavailable' }, cause: 'producer metadata unavailable', stage: 'lookup_surface' },
      { status: 'not_reviewed', outcome: { __typename: 'VerificationOutcomeNotReviewed', gate: 'EVALUATOR_UNAVAILABLE', detail: 'no runtime' }, cause: 'no runtime', gate: 'EVALUATOR_UNAVAILABLE' },
      { status: 'commit_failed', outcome: { __typename: 'VerificationOutcomeCommitFailed', detail: 'commit refused' }, cause: 'commit refused' },
      { status: 'execution_pending', outcome: { __typename: 'VerificationOutcomeExecutionPending', detail: 'still pending' }, cause: 'still pending' },
      { status: 'execution_repair_required', outcome: { __typename: 'VerificationOutcomeExecutionRepairRequired', detail: 'repair needed' }, cause: 'repair needed' },
      { status: 'raised', outcome: { __typename: 'VerificationOutcomeRaised', detail: 'unexpected evaluator error' }, cause: 'unexpected evaluator error' },
      { status: 'review_cancelled', outcome: { __typename: 'VerificationOutcomeReviewCancelled', detail: 'review fiber cancelled: owner stopped' }, cause: 'review fiber cancelled: owner stopped' },
      { status: 'superseded_by', outcome: { __typename: 'VerificationOutcomeSuperseded', authority: 'Cancelled by operator' }, cause: 'Cancelled by operator' },
    ]
    for (const entry of cases) {
      const parsed = mapRelayVerificationRunsResponse(snapshot([makeCompletedRun({ outcome: entry.outcome })]))
      const run = onlyRun(parsed)
      expect(run.status).toBe(entry.status)
      expect(run.cause).toBe(entry.cause)
      if (entry.gate !== undefined) expect(run.gate).toBe(entry.gate)
      if (entry.stage !== undefined) expect(run.infrastructureStage).toBe(entry.stage)
    }
  })

  it('rejects unknown union typenames and future enum values as non-retryable decode errors', () => {
    const assertDecodeError = (fn: () => unknown, pattern: RegExp) => {
      try {
        fn()
        throw new Error('expected RelayTransportError')
      } catch (err) {
        expect(err).toBeInstanceOf(RelayTransportError)
        const transportErr = err as RelayTransportError
        expect(transportErr.apiError.kind).toBe('decode')
        expect(transportErr.apiError.retryable).toBe(false)
        expect(transportErr.message).toMatch(pattern)
      }
    }

    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([
        makeCompletedRun({
          outcome: {
            __typename: 'VerificationOutcomeInfrastructureUnavailable',
            stage: '%future added value',
            detail: 'unknown',
          },
        }),
      ])),
      /stage has unknown value/,
    )
    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([
        makeCompletedRun({
          outcome: { __typename: '%other' } as RelayOutcome,
        }),
      ])),
      /outcome has unknown typename/,
    )
    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([
        {
          ...makeCompletedRun(),
          state: { __typename: '%other' } as RelayRun['state'],
        },
      ])),
      /state has unknown typename/,
    )
    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([
        makeCompletedRun({
          tools: [{
            toolName: 't',
            inputJson: '{}',
            disposition: '%future added value',
            outputExcerpt: '',
            outputTruncated: false,
            durationMs: 1,
            finishedAt: 1,
          }],
        }),
      ])),
      /disposition has unknown value/,
    )
    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([
        makeCompletedRun({
          tools: [{
            toolName: 't',
            inputJson: '{bad-json',
            disposition: 'COMPLETED',
            outputExcerpt: '',
            outputTruncated: false,
            durationMs: 1,
            finishedAt: 1,
          }],
        }),
      ])),
      /inputJson is not valid JSON/,
    )
    assertDecodeError(
      () => mapRelayVerificationRunsResponse(snapshot([makeCompletedRun({ verificationId: '' })])),
      /verificationId must be a non-empty string/,
    )
  })
})

describe('fetchVerificationRuns', () => {
  it('queries Query.verificationRuns via GET /graphql and returns mapped runs', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(
        JSON.stringify({
          data: snapshot([makeCompletedRun({ outcome: { __typename: 'VerificationOutcomeApproved', reason: 'ok' } })]),
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchVerificationRuns()
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const calledUrl = String(fetchMock.mock.calls[0]?.[0] ?? '')
    expect(calledUrl.startsWith('/graphql?query=')).toBe(true)
    expect(calledUrl).toContain('operationName=DashboardVerificationRunsQuery')
    expect(result.count).toBe(1)
    expect(onlyRun(result).cause).toBe('ok')
  })

  it('honors an already-aborted AbortSignal without hitting the network', async () => {
    const fetchMock = vi.fn()
    vi.stubGlobal('fetch', fetchMock)
    const ctrl = new AbortController()
    ctrl.abort()

    await expect(fetchVerificationRuns({ signal: ctrl.signal })).rejects.toBeInstanceOf(RelayTransportError)
    expect(fetchMock).not.toHaveBeenCalled()
  })
})
