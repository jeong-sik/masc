import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { createOperationDescriptor } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import inboxGoalConfirmationsQuery from '../../__generated__/InboxGoalConfirmationsQuery.graphql'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { routed } from '../../test-support/routed-screen'
import { refreshGoalList } from './goals-tab-reads'

type Fixture = Record<string, unknown>

const revision = 'rev-current'

function goalGid(id: string): string {
  return btoa(`Goal:${id}`)
}

function reviewRun(runId: string, state: Fixture): Fixture {
  return {
    __typename: 'GoalVerificationReviewRun',
    id: btoa(`GoalVerificationReviewRun:${runId}`),
    runId,
    authorityActor: 'verifier-a',
    state,
  }
}

function completed(outcome: Fixture, decision: 'APPROVED' | 'REJECTED' | null = null, reason = ''): Fixture {
  return {
    __typename: 'GoalVerificationRunCompleted',
    evaluatorRuntime: 'runtime-x',
    evaluatedVerdict: decision === null ? null : { decision, reason },
    outcome,
  }
}

const committed: Fixture = { __typename: 'GoalVerificationOutcomeCommitted', committed: true }
const running: Fixture = { __typename: 'GoalVerificationRunRunning', running: true }

function runsPage(runs: readonly Fixture[], page: { readonly totalCount: number; readonly hasNextPage: boolean }): Fixture {
  return {
    totalCount: page.totalCount,
    edges: runs.map((node) => ({ cursor: `cursor-${String(node.runId)}`, node })),
    pageInfo: {
      endCursor: runs.length === 0 ? null : `cursor-${String(runs[runs.length - 1]?.runId)}`,
      hasNextPage: page.hasNextPage,
    },
  }
}

const noRuns = runsPage([], { totalCount: 0, hasNextPage: false })

const criterion: Fixture = {
  revision,
  title: 'Goal g',
  procedure: 'Count the rows',
  measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
}

function verdict(goalId: string, run: Fixture | null): Fixture {
  return {
    requestId: `vr-${goalId}`,
    verificationRunId: `vrun-${goalId}`,
    verificationRun:
      run ?? { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
    actor: 'verifier-a',
    evidence: { __typename: 'EvidenceUnresolvable', reference: 'All rows counted' },
    recordedAt: '2026-12-08T01:30:00Z',
    criterion,
  }
}

function refuted(goalId: string, run: Fixture | null): Fixture {
  return {
    __typename: 'GoalVerificationRecord',
    goalId,
    completion: { __typename: 'GoalProofRefuted', reason: 'Two rows missing', verdict: verdict(goalId, run) },
  }
}

function goal(id: string, parts: { readonly verification?: Fixture }): Fixture {
  return {
    id: goalGid(id),
    goalId: id,
    criterionRevision: revision,
    title: `Goal ${id}`,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    procedure: 'Count the rows',
    dueDate: null,
    priority: 1,
    phase: { kind: 'EXECUTING', resumePhase: null },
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
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision },
  }
}

/** The answer of `node(id:)` for Goal `id`, holding one page of its runs. */
function goalRuns(id: string, page: Fixture): Fixture {
  return { __typename: 'Goal', id: goalGid(id), verificationRuns: page }
}

function text(element: Element | null): string {
  return (element?.textContent ?? '').replace(/\s+/g, ' ').trim()
}

interface GraphqlCall {
  readonly operationName: string | null
  readonly variables: unknown
}

type RunsAnswer = Fixture | null | undefined

interface RunAnswers {
  /** Answers the Goal's runs query with its `node`; `undefined` answers it with an error. */
  readonly runs?: (variables: unknown) => RunsAnswer | Promise<RunsAnswer>
  readonly nextPage?: (variables: unknown) => Fixture
}

/** Holds back an answer until the test releases it. */
function heldAnswer() {
  const gate: { release?: (node: RunsAnswer) => void } = {}
  const answer = () => new Promise<RunsAnswer>((resolve) => { gate.release = resolve })
  return { gate, answer }
}

/** Lets fetch answers, Relay and React settle. */
async function flushUi(rounds = 6): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  }
}

async function renderGoals(goals: readonly Fixture[], goalId: string, answers: RunAnswers = {}) {
  const graphqlCalls: GraphqlCall[] = []
  let goalsAnswer = goals
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
    if (url.startsWith('/graphql')) {
      const params = new URL(url, 'http://dashboard.test').searchParams
      const fromBody =
        typeof init?.body === 'string'
          ? (JSON.parse(init.body) as { operationName?: unknown; variables?: unknown })
          : null
      const operationName =
        typeof fromBody?.operationName === 'string'
          ? fromBody.operationName
          : params.get('operationName')
      const rawVariables = params.get('variables')
      const variables: unknown =
        fromBody?.variables ?? (rawVariables === null ? {} : JSON.parse(rawVariables))
      if (operationName === 'GoalsTabReadsVerificationRequestsQuery') {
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
      if (operationName === 'PublishedArtifactsListQuery') {
        return Response.json({
          data: {
            publishedArtifacts: {
              __typename: 'PublishedArtifactsListing',
              publishedArtifacts: [],
              diagnostics: [],
            },
          },
        })
      }
      graphqlCalls.push({ operationName, variables })
      if (operationName === 'GoalsTabGoalsQuery') {
        return Response.json({ data: { goals: { __typename: 'GoalsSnapshot', goals: goalsAnswer } } })
      }
      if (operationName === 'GoalVerificationRunsQuery' && answers.runs) {
        const node = await answers.runs(variables)
        if (node !== undefined) return Response.json({ data: { node } })
      }
      if (operationName === 'GoalVerificationRunsListPaginationQuery' && answers.nextPage) {
        return Response.json({ data: { node: answers.nextPage(variables) } })
      }
      return Response.json({ errors: [{ message: `unexpected operation ${String(operationName)}` }] })
    }
    return Response.json({})
  }))
  const props = (entityId: string) => ({ subroute: 'goals', entityId, onNavigate: vi.fn(), onInspect: vi.fn() })
  const view = render(routed(GoalsTab, props(goalId)))
  return {
    view,
    graphqlCalls,
    /** The Goals list the server gives on the next read. */
    answerGoals: (next: readonly Fixture[]) => { goalsAnswer = next },
    showGoal: (id: string) => { view.rerender(routed(GoalsTab, props(id))) },
  }
}

async function openGoal(goals: readonly Fixture[], goalId: string, answers: RunAnswers = {}) {
  const opened = await renderGoals(goals, goalId, answers)
  const runs = await opened.view.findByTestId('goal-verification-runs')
  return { ...opened, runs }
}

function runIds(container: HTMLElement): string[] {
  return within(container).queryAllByTestId('goal-verification-run')
    .map((row) => text(row.querySelector('.wk-sub-id')))
}

/** A run row's parts. The row draws them as separate elements, so each is read alone. */
function rowParts(row: Element | undefined) {
  return {
    runId: text(row?.querySelector('.wk-sub-id') ?? null),
    status: text(row?.querySelector('.wk-badge') ?? null),
    line: text(row?.querySelector('.wk-muted-sm') ?? null),
    note: text(row?.querySelector('.wk-body-pre') ?? null),
  }
}

describe('Goals tab: a verdict reaches its run, and a Goal pages through its own runs', () => {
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

  it('shows the run that produced the verdict', async () => {
    const run = reviewRun('vrun-g', completed(committed, 'REJECTED', 'Two rows missing'))
    const { view } = await openGoal([goal('g', { verification: refuted('g', run) })], 'g')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    const proofRun = within(disclosure).getByTestId('goal-proof-run')
    expect(text(proofRun)).toContain('이 판정을 낸 실행')
    expect(rowParts(within(proofRun).getByTestId('goal-verification-run'))).toEqual({
      runId: 'vrun-g',
      status: 'committed',
      line: 'verifier-a · runtime-x · rejected',
      note: 'Two rows missing',
    })
    expect(within(disclosure).queryByTestId('goal-proof-run-dropped')).toBeNull()
  })

  it('says the run is not on the server when it reads null, naming retention and a restart', async () => {
    const { view } = await openGoal([goal('g', { verification: refuted('g', null) })], 'g')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    expect(text(within(disclosure).getByTestId('goal-verification-run-id'))).toBe('vrun-g')
    expect(text(within(disclosure).getByTestId('goal-proof-run-dropped'))).toBe(
      '이 실행 기록은 지금 서버에 없습니다. 서버는 모든 목표를 통틀어 끝난 실행을 최근 것만 보관합니다. '
        + '서버가 다시 시작한 뒤에는 검증기가 기록을 다시 올릴 때까지 비어 있을 수 있습니다.',
    )
    expect(within(disclosure).queryByTestId('goal-proof-run')).toBeNull()
  })

  it("does not draw a run that is not the verdict's run", async () => {
    // The verdict record is shared with the Inbox query, which reads the
    // verdict without its run, so a newer verdict can sit beside an older link.
    const older = reviewRun('vrun-older', completed(committed, 'APPROVED', 'Counted before'))
    const { view } = await openGoal([goal('g', { verification: refuted('g', older) })], 'g')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    expect(text(within(disclosure).getByTestId('goal-verification-run-id'))).toBe('vrun-g')
    expect(within(disclosure).queryByTestId('goal-proof-run')).toBeNull()
    expect(within(disclosure).queryByTestId('goal-proof-run-dropped')).toBeNull()
  })

  it('draws no run when the Inbox writes a newer verdict without its run', async () => {
    const run = reviewRun('vrun-g', completed(committed, 'REJECTED', 'Two rows missing'))
    const { view } = await openGoal([goal('g', { verification: refuted('g', run) })], 'g')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    expect(within(disclosure).getByTestId('goal-proof-run')).toBeTruthy()

    // The Inbox query writes the same verdict record and leaves its run link.
    const newer: Fixture = { ...verdict('g', null), requestId: 'vr-g-2', verificationRunId: 'vrun-g-2' }
    act(() => {
      getRelayEnvironment().commitPayload(createOperationDescriptor(inboxGoalConfirmationsQuery, {}), {
        planning: {
          __typename: 'PlanningSnapshot',
          goals: [goal('g', {
            verification: {
              __typename: 'GoalVerificationRecord',
              goalId: 'g',
              completion: { __typename: 'GoalProofRefuted', reason: 'Two rows missing', verdict: newer },
            },
          })],
        },
      })
    })
    await waitFor(() => expect(text(within(disclosure).getByTestId('goal-verification-run-id'))).toBe('vrun-g-2'))
    expect(within(disclosure).queryByTestId('goal-proof-run')).toBeNull()
    expect(within(disclosure).queryByTestId('goal-proof-run-dropped')).toBeNull()
  })

  it('draws no run and asks for no runs in a shared read-only session', async () => {
    // The runs sit behind the gate of the verification queue, which this
    // session does not read.
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const run = reviewRun('vrun-g', completed(committed, 'REJECTED', 'Two rows missing'))
    const { view, graphqlCalls } = await renderGoals([goal('g', { verification: refuted('g', run) })], 'g')
    const disclosure = await view.findByTestId('goal-verification-evidence-disclosure')
    expect(text(within(disclosure).getByTestId('goal-verification-run-id'))).toBe('vrun-g')
    expect(within(disclosure).queryByTestId('goal-proof-run')).toBeNull()
    expect(view.queryByTestId('goal-verification-runs')).toBeNull()
    expect(graphqlCalls.map((call) => call.operationName)).toEqual(['GoalsTabGoalsQuery'])
  })

  it("shows the run of a stale criterion's historical verdict", async () => {
    const run = reviewRun('vrun-g', completed(committed, 'APPROVED', 'Counted under the old criterion'))
    const { view } = await openGoal([goal('g', {
      verification: {
        __typename: 'GoalVerificationRecord',
        goalId: 'g',
        completion: {
          __typename: 'GoalStaleCriterion',
          historicalCompletion: { __typename: 'GoalHistoricalProofProven', verdict: verdict('g', run) },
        },
      },
    })], 'g')
    const disclosure = view.getByTestId('goal-verification-evidence-disclosure')
    const proofRun = within(disclosure).getByTestId('goal-proof-run')
    expect(rowParts(within(proofRun).getByTestId('goal-verification-run'))).toEqual({
      runId: 'vrun-g',
      status: 'committed',
      line: 'verifier-a · runtime-x · approved',
      note: 'Counted under the old criterion',
    })
  })

  const newest = reviewRun('run-3', running)
  const second = reviewRun('run-2', completed({ __typename: 'GoalVerificationOutcomeDeferred', detail: 'store busy' }))
  const oldest = reviewRun('run-1', completed({ __typename: 'GoalVerificationOutcomeFuture' }))

  /** Opens Goal g, asks for its runs, and loads the second page. */
  async function openTwoPages(g: Fixture = goal('g', {})) {
    const runsVariables: unknown[] = []
    const pageVariables: unknown[] = []
    const opened = await openGoal([g], 'g', {
      runs: (variables) => {
        runsVariables.push(variables)
        return goalRuns('g', runsPage([newest, second], { totalCount: 3, hasNextPage: true }))
      },
      nextPage: (variables) => {
        pageVariables.push(variables)
        return goalRuns('g', runsPage([oldest], { totalCount: 3, hasNextPage: false }))
      },
    })
    const { runs, graphqlCalls } = opened
    expect(runIds(runs)).toEqual([])
    expect(graphqlCalls.map((call) => call.operationName)).toEqual(['GoalsTabGoalsQuery'])

    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-3', 'run-2']))
    expect(runsVariables).toEqual([{ id: goalGid('g') }])
    expect(text(runs)).toContain('목표 검증기 실행 기록 (3)')
    const rows = within(runs).getAllByTestId('goal-verification-run')
    expect(rowParts(rows[0])).toEqual({ runId: 'run-3', status: 'running', line: 'verifier-a', note: '' })
    expect(rowParts(rows[1])).toEqual({ runId: 'run-2', status: 'deferred', line: 'verifier-a · runtime-x', note: 'store busy' })
    expect(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 새로고침' })).toBeTruthy()

    fireEvent.click(within(runs).getByRole('button', { name: '실행 기록 더 보기' }))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-3', 'run-2', 'run-1']))
    expect(pageVariables).toEqual([{ count: 5, cursor: 'cursor-run-2', id: goalGid('g') }])
    return opened
  }

  it("reads a Goal's runs when asked, then asks the server for the next page of that Goal", async () => {
    const { runs, graphqlCalls } = await openTwoPages()
    const unknownRow = within(runs).getAllByTestId('goal-verification-run')[2]
    expect(rowParts(unknownRow)).toEqual({
      runId: 'run-1',
      status: '알 수 없는 결과 (GoalVerificationOutcomeFuture)',
      line: 'verifier-a · runtime-x',
      note: '',
    })
    expect(text(unknownRow ?? null)).toContain('페이지를 새로고침하세요.')
    expect(within(runs).queryByRole('button', { name: '실행 기록 더 보기' })).toBeNull()
    expect(graphqlCalls.map((call) => call.operationName)).toEqual([
      'GoalsTabGoalsQuery',
      'GoalVerificationRunsQuery',
      'GoalVerificationRunsListPaginationQuery',
    ])
  })

  it('keeps the loaded pages when the Goal list is read again', async () => {
    // Each Goals answer also carries the Goal's first page of runs. The Goals
    // query does not ask for it. A Goals query that asked would put the list
    // back to that page on every read.
    const firstPage = runsPage([newest, second], { totalCount: 3, hasNextPage: true })
    const { view, runs, graphqlCalls, answerGoals } = await openTwoPages({ ...goal('g', {}), verificationRuns: firstPage })
    answerGoals([{ ...goal('g', {}), title: 'Goal g, read again', verificationRuns: firstPage }])
    await refreshGoalList('manual')
    // The new title shows that the second answer has been drawn.
    await waitFor(() => expect(view.queryAllByText('Goal g, read again').length).toBeGreaterThan(0))
    expect(graphqlCalls.map((call) => call.operationName)).toEqual([
      'GoalsTabGoalsQuery',
      'GoalVerificationRunsQuery',
      'GoalVerificationRunsListPaginationQuery',
      'GoalsTabGoalsQuery',
    ])
    expect(runIds(runs)).toEqual(['run-3', 'run-2', 'run-1'])
  })

  it('says so when the server holds no run of the Goal', async () => {
    const { runs } = await openGoal([goal('g', {})], 'g', { runs: () => goalRuns('g', noRuns) })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(text(runs)).toContain('목표 검증기 실행 기록 (0)'))
    expect(text(runs)).toContain('서버가 보관 중인 이 목표의 검증기 실행 기록이 없습니다.')
    expect(runIds(runs)).toEqual([])
    expect(within(runs).queryByRole('button', { name: '실행 기록 더 보기' })).toBeNull()
  })

  it('says why a read failed, and reads again when asked', async () => {
    let asked = 0
    const { runs } = await openGoal([goal('g', {})], 'g', {
      runs: () => {
        asked += 1
        return asked === 1 ? undefined : goalRuns('g', runsPage([newest], { totalCount: 1, hasNextPage: false }))
      },
    })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    expect(text(await within(runs).findByRole('alert'))).not.toBe('')
    expect(runIds(runs)).toEqual([])

    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-3']))
    expect(within(runs).queryByRole('alert')).toBeNull()
    expect(asked).toBe(2)
  })

  it('keeps the shown rows while it reads again, then shows the new first page', async () => {
    const newer = reviewRun('run-4', running)
    const held = heldAnswer()
    let asked = 0
    const { runs, graphqlCalls } = await openGoal([goal('g', {})], 'g', {
      runs: () => {
        asked += 1
        return asked === 1 ? goalRuns('g', runsPage([newest, second], { totalCount: 3, hasNextPage: true })) : held.answer()
      },
      nextPage: () => goalRuns('g', runsPage([oldest], { totalCount: 3, hasNextPage: false })),
    })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-3', 'run-2']))
    fireEvent.click(within(runs).getByRole('button', { name: '실행 기록 더 보기' }))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-3', 'run-2', 'run-1']))

    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 새로고침' }))
    await waitFor(() => expect(held.gate.release).toBeDefined())
    const reading = within(runs).getByRole('button', { name: '실행 기록 불러오는 중…' })
    expect(reading instanceof HTMLButtonElement && reading.disabled).toBe(true)
    expect(runIds(runs)).toEqual(['run-3', 'run-2', 'run-1'])

    held.gate.release?.(goalRuns('g', runsPage([newer, newest], { totalCount: 4, hasNextPage: true })))
    await waitFor(() => expect(runIds(runs)).toEqual(['run-4', 'run-3']))
    expect(text(runs)).toContain('목표 검증기 실행 기록 (4)')
    expect(within(runs).getByRole('button', { name: '실행 기록 더 보기' })).toBeTruthy()
    expect(graphqlCalls.map((call) => call.operationName)).toEqual([
      'GoalsTabGoalsQuery',
      'GoalVerificationRunsQuery',
      'GoalVerificationRunsListPaginationQuery',
      'GoalVerificationRunsQuery',
    ])
  })

  it('says so when the server finds nothing for the Goal id', async () => {
    const { runs } = await openGoal([goal('g', {})], 'g', { runs: () => null })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(text(runs)).toContain('서버가 이 목표를 찾지 못했습니다.'))
    expect(runIds(runs)).toEqual([])
  })

  it('says so when the server answers the Goal id with another kind of node', async () => {
    const { runs } = await openGoal([goal('g', {})], 'g', { runs: () => ({ __typename: 'Task', id: btoa('Task:t') }) })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(text(runs)).toContain('서버가 목표 대신 다른 것을 돌려주었습니다 (Task).'))
    expect(runIds(runs)).toEqual([])
  })

  it('draws nothing from a read that answers after another Goal is opened', async () => {
    const held = heldAnswer()
    const { view, runs, showGoal } = await openGoal([goal('g', {}), goal('h', {})], 'g', { runs: held.answer })
    fireEvent.click(within(runs).getByRole('button', { name: '목표 검증기 실행 기록 조회' }))
    await waitFor(() => expect(held.gate.release).toBeDefined())

    showGoal('h')
    await waitFor(() => expect(view.getByTestId('goal-verification-runs')).not.toBe(runs))
    held.gate.release?.(goalRuns('g', runsPage([newest], { totalCount: 1, hasNextPage: false })))
    await flushUi()
    const shown = view.getByTestId('goal-verification-runs')
    expect(runIds(shown)).toEqual([])
    expect(within(shown).getByRole('button', { name: '목표 검증기 실행 기록 조회' })).toBeTruthy()
  })
})
