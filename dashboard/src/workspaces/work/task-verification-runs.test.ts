import { cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { renderInShell } from '../../test-support/relay-shell'
import { taskGid, taskHistoryDisclosure, toggleTaskHistory } from '../../test-support/task-history'
import { TaskHistorySection } from './task-history-section'
import { TaskVerificationRuns } from './task-verification-runs'

// The button is the Goal's too. A first read that fails, and the rows that
// stay while a reread is out, are in goal-verification-runs.test.ts.

const TASK = 'task-7'
const ASK = '검증기 실행 기록 조회'
const REREAD = '검증기 실행 기록 새로고침'
const MORE = '실행 기록 더 보기'
const NO_RUNS = '서버가 보관 중인 이 Task의 검증기 실행 기록이 없습니다.'

type Fixture = Record<string, unknown>

function run(verificationId: string, state: Fixture) {
  return {
    __typename: 'VerificationRun',
    id: btoa(`VerificationRun:${verificationId}`),
    verificationId,
    authorityActor: 'verifier-1',
    state,
  }
}

const running: Fixture = { __typename: 'VerificationRunRunning', running: true }
const ended = (outcome: Fixture): Fixture => ({
  __typename: 'VerificationRunCompleted',
  evaluatorRuntime: 'runtime-x',
  outcome,
})

/** The Task, holding one page of its runs. */
function taskWith(
  runs: readonly ReturnType<typeof run>[],
  page = { totalCount: runs.length, hasNextPage: false },
): Fixture {
  const edges = runs.map((node) => ({ cursor: `after-${node.verificationId}`, node }))
  return {
    __typename: 'Task',
    id: taskGid(TASK),
    verificationRuns: {
      totalCount: page.totalCount,
      edges,
      pageInfo: { endCursor: edges.at(-1)?.cursor ?? null, hasNextPage: page.hasNextPage },
    },
  }
}

const firstRead = (task: Fixture): Fixture => ({
  data: { taskInspection: { __typename: 'TaskInspectionBacklog', task } },
})
/** The server could not look for the Task. */
const unread: Fixture = { data: { taskInspection: { __typename: 'TaskInspectionUnavailable' } } }

/** Draws the section above the Task's history, as the detail does; each read takes the next of `answers`, and a read past the last one fails the test. */
function drawSection(answers: readonly Fixture[]) {
  const left = [...answers]
  const reads: ReturnType<typeof parseGraphqlRequest>[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    reads.push(parseGraphqlRequest(input, init))
    const answer = left.shift()
    if (answer === undefined) throw new Error(`no answer left for read ${reads.length}`)
    return Response.json(answer)
  }))
  const detail = renderInShell(html`
    <div>
      <${TaskVerificationRuns} taskId=${TASK} />
      <${TaskHistorySection} taskId=${TASK} />
    </div>
  `)
  const section = within(detail.getByTestId('task-verification-runs'))
  return {
    ...section,
    detail: detail.container,
    reads,
    press: (name: string) => { fireEvent.click(section.getByRole('button', { name })) },
    rows: () => section.queryAllByTestId('task-verification-run').map((row) => row.textContent ?? ''),
    shown: () => section.queryAllByTestId('task-verification-run').map((row) => row.querySelector('.wk-sub-id')?.textContent),
  }
}

describe('Task verifier runs', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it("reads the Task's runs when asked, then the next page of that Task", async () => {
    const section = drawSection([
      firstRead(taskWith(
        [run('vr-3', running), run('vr-2', ended({ __typename: 'VerificationOutcomeApproved', reason: 'Tests pass' }))],
        { totalCount: 3, hasNextPage: true },
      )),
      { data: { node: taskWith(
        [run('vr-1', ended({ __typename: 'VerificationOutcomeRejected', reason: 'No test' }))],
        { totalCount: 3, hasNextPage: false },
      ) } },
    ])
    expect(section.reads).toEqual([])

    section.press(ASK)
    await waitFor(() => expect(section.shown()).toEqual(['vr-3', 'vr-2']))
    section.press(MORE)
    await waitFor(() => expect(section.shown()).toEqual(['vr-3', 'vr-2', 'vr-1']))

    expect(section.reads).toEqual([
      { op: 'TaskVerificationRunsQuery', vars: { taskId: TASK } },
      { op: 'TaskVerificationRunsListPaginationQuery', vars: { count: 5, cursor: 'after-vr-2', id: taskGid(TASK) } },
    ])
    expect(section.queryByRole('button', { name: MORE })).toBeNull()
  })

  it('keeps the shown runs when the next page fails, and says why', async () => {
    const section = drawSection([
      firstRead(taskWith([run('vr-2', running)], { totalCount: 2, hasNextPage: true })),
      { data: { node: null }, errors: [{ message: 'verification_runs store down' }] },
    ])
    section.press(ASK)
    await waitFor(() => expect(section.shown()).toEqual(['vr-2']))
    section.press(MORE)
    expect((await section.findByRole('alert')).textContent).toContain('verification_runs store down')
    expect(section.shown()).toEqual(['vr-2'])
  })

  it('keeps the shown runs when a reread cannot find out where the Task is, and says why', async () => {
    const section = drawSection([
      firstRead(taskWith([run('vr-1', running)])),
      unread,
      firstRead(taskWith([run('vr-2', running), run('vr-1', running)])),
    ])
    section.press(ASK)
    await waitFor(() => expect(section.shown()).toEqual(['vr-1']))
    section.press(REREAD)
    await section.findByRole('alert')
    expect(section.shown()).toEqual(['vr-1'])
    section.press(REREAD)
    await waitFor(() => expect(section.shown()).toEqual(['vr-2', 'vr-1']))
    expect(section.queryByRole('alert')).toBeNull()
  })

  // Both sections read the Task by the same id, so they share the store's record of the answer.
  it("keeps the shown runs when the history's read cannot find out where the Task is", async () => {
    const section = drawSection([firstRead(taskWith([run('vr-1', running)])), unread])
    section.press(ASK)
    await waitFor(() => expect(section.shown()).toEqual(['vr-1']))
    toggleTaskHistory(section.detail)
    await within(taskHistoryDisclosure(section.detail)).findByRole('alert')
    expect(section.shown()).toEqual(['vr-1'])
  })

  it.each([
    [
      { __typename: 'VerificationOutcomeNotReviewed', gate: 'EVALUATOR_UNAVAILABLE', detail: 'no runtime' },
      ['not_reviewed', 'EVALUATOR_UNAVAILABLE', 'no runtime'],
    ],
    [{ __typename: 'VerificationOutcomeSuperseded', authority: 'operator' }, ['superseded_by', 'operator']],
    // An outcome a newer server names is shown under that name.
    [{ __typename: 'VerificationOutcomeFromANewerServer' }, ['VerificationOutcomeFromANewerServer']],
  ])('shows how a review without a verdict ended: %o', async (outcome, said) => {
    const section = drawSection([firstRead(taskWith([run('vr-1', ended(outcome))]))])
    section.press(ASK)
    await waitFor(() => expect(section.rows()).toHaveLength(1))
    for (const part of ['verifier-1', 'runtime-x', ...said]) expect(section.rows()[0]).toContain(part)
  })

  it('says so when the server holds no run of the Task', async () => {
    const section = drawSection([firstRead(taskWith([]))])
    section.press(ASK)
    await waitFor(() => expect(section.queryByText(NO_RUNS)).not.toBeNull())
    expect(section.rows()).toEqual([])
  })

  it('says why the server has no Task instead of showing it without a run', async () => {
    const section = drawSection([
      { data: { taskInspection: { __typename: 'TaskInspectionInvalidRequest', detail: 'task_id is required' } } },
    ])
    section.press(ASK)
    expect((await section.findByRole('status')).textContent).toContain('task_id is required')
    expect(section.queryByText(NO_RUNS)).toBeNull()
  })
})
