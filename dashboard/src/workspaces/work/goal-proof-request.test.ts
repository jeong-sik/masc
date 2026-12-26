// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { dismissShellToast, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { routed } from '../../test-support/routed-screen'
import { expectedVerification, proofReceipt, type ProofRequest } from './goal-proof-request'

const id = 'goal-one'
const when = '2026-12-07T00:00:00Z'
const revision = 'criterion-current'
const expected = { phase: 'executing', criterion_revision: revision } as const
const workspace = { base_path: '/test', masc_root: '/test/.masc' }
const paths = { effective_base_path: workspace.base_path, effective_masc_root: workspace.masc_root }
const measure = { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' }
const criterion = { revision, title: 'Review the sale', measure, procedure: 'Read the Board entry' }
const previous = {
  __typename: 'GoalProofRefuted', reason: 'Missing the source',
  verdict: {
    requestId: 'previous', verificationRunId: 'review', actor: 'judge', recordedAt: when, criterion,
    evidence: { __typename: 'EvidenceUnresolvable', reference: 'old' },
    verificationRun: { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
  },
}
const idle = { __typename: 'GoalCompletionIdle', idle: true }
const task = {
  id: btoa('Task:task-7'), taskId: 'task-7', title: 'Collect receipts', priority: 1,
  lifecycle: { __typename: 'TaskDone', assigneeName: 'seller' },
}
function goal(completion: typeof previous | typeof idle) {
  return {
    id: btoa(`Goal:${id}`), goalId: id, criterionRevision: revision, title: criterion.title, measure,
    procedure: criterion.procedure, dueDate: null, priority: 1, lastReviewNote: null,
    phase: { kind: 'EXECUTING', resumePhase: null }, createdAt: when, updatedAt: when,
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: { __typename: 'GoalVerificationRecord', goalId: id, completion },
    linkedTaskSummary: { total: 1 }, tasks: [task], pendingApprovalCount: 0,
    activity: { __typename: 'GoalActivityUnavailable', unavailable: true, detail: 'No activity' },
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision },
  }
}

function receipt(refs: readonly string[], goalId = id) {
  return { ok: true, message: JSON.stringify({
    status: 'ok', goal_id: goalId, action: 'request_complete',
    goal: { id: goalId, phase: 'verifying' },
    verification: {
      goal_id: goalId, completion: { state: 'proof_pending', request_id: 'next', criterion: { revision } },
      submitted_evidence: refs.map(reference => ({ kind: 'collaboration', reference, content_omitted: true })),
    },
  }) }
}

const calls: Record<string, unknown>[] = []
let answer: () => Response | Promise<Response>
let health: () => Response | Promise<Response>
let observedRevision: string
beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession()
  calls.length = 0
  observedRevision = revision
  health = () => Response.json({ paths })
  answer = () => Response.json(receipt([]))
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  for (const toast of shellToasts.peek()) dismissShellToast(toast.id)
  resourceCache.clearAll()
  resetAuthStateForTests()
})

async function open(completion: typeof previous | typeof idle = idle) {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const operation = graphqlOperation(input, init)
    if (operation === 'GoalsTabGoalsQuery') {
      return Response.json({ data: { goals: { __typename: 'GoalsSnapshot',
        goals: [
          { ...goal(completion), criterionRevision: observedRevision },
          { ...goal(idle), id: btoa('Goal:goal-two'), goalId: 'goal-two', title: 'Another goal', priority: 2 },
        ],
      } } })
    }
    if (operation === 'GoalsTabReadsVerificationRequestsQuery') {
      return Response.json({ data: { verificationRequests: {
        truncated: false, backlogError: null, backlogRecovery: null,
        awaitingUnresolvedTotal: 0, unreadableTotal: 0, requests: [],
      } } })
    }
    if (String(input).endsWith('/health')) return health()
    if (String(input).endsWith('/api/v1/tools/masc_goal_transition')) {
      calls.push(JSON.parse(String(init?.body)))
      return answer()
    }
    return Response.json({})
  }))
  const view = render(routed(GoalsTab, { subroute: 'goals', entityId: id, onNavigate: vi.fn(), onInspect: vi.fn() }))
  const section = within(await view.findByRole('region', { name: '목표 단계 전환' }))
  const submit = section.getByRole('button', { name: '완료 검증 요청' }) as HTMLButtonElement
  await waitFor(() => expect(submit.disabled).toBe(false))
  fireEvent.click(section.getByText(/검증 근거 선택/))
  return { section, submit, view }
}

it('submits selected Board and Task sources once, keeping the phase note out of the proof', async () => {
  const { section, submit } = await open()
  const posts = section.getByLabelText('공개 Board 글 ID')
  fireEvent.change(posts, { target: { value: ' p-17\np-17\n\np:19 ' } })
  fireEvent.click(section.getByRole('button', { name: /Collect receipts/ }))
  fireEvent.input(section.getByLabelText('단계 전환 메모'), { target: { value: 'pause only' } })
  const refs = ['board:p-17', 'board:p:19', 'task:task-7']
  let finish!: (response: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  fireEvent.click(submit)
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(1))
  expect(calls[0]).toEqual({
    action: 'request_complete', goal_id: id, evidence_refs: refs,
    expected_verification: expected, expected_workspace: workspace,
  })
  expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
  await act(async () => finish(Response.json(receipt([...refs].reverse()))))
  await waitFor(() => expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(true))
  expect(calls).toHaveLength(1)
})

it.each([false, true])('distinguishes reusing the previous snapshot from removing it (clear=%s)', async clear => {
  const { section, submit } = await open(previous)
  if (clear) fireEvent.click(section.getByLabelText('이번에는 이전 근거 제외'))
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(1))
  expect(calls[0]?.expected_verification).toEqual({ ...expected, request_id: 'previous' })
  if (clear) expect(calls[0]?.evidence_refs).toEqual([])
  else expect(calls[0]).not.toHaveProperty('evidence_refs')
})

it('keeps denied sources for correction without sending them to a pause action', async () => {
  const { section, submit, view } = await open()
  const input = section.getByLabelText('할 일 ID') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: 'unknown' } })
  answer = () => Response.json({ ok: false, message: 'Source unavailable' }, { status: 400 })
  fireEvent.click(submit)
  await view.findByText('Source unavailable')
  await waitFor(() => expect(submit.disabled).toBe(false))
  expect(input.value).toBe('unknown')
  expect(calls).toHaveLength(1)
  fireEvent.input(section.getByLabelText('단계 전환 메모'), { target: { value: 'Wait for the post' } })
  fireEvent.click(section.getByRole('button', { name: '일시정지' }))
  await waitFor(() => expect(calls).toHaveLength(2))
  expect(calls[1]).toEqual({ goal_id: id, action: 'pause', note: 'Wait for the post', expected_workspace: workspace })
})

it('does not claim success for missing evidence even with a successful HTTP response', async () => {
  const { section, submit, view } = await open()
  fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 'task-7' } })
  fireEvent.click(submit)
  await view.findByText('검증 접수를 확인하지 못했습니다. 다시 보내기 전에 목표의 검증 기록을 확인해 주세요.')
  expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
  expect(calls).toHaveLength(1)
})

it('never transfers a rejected selection to a new criterion on the same Goal', async () => {
  const { section, submit, view } = await open()
  fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 'task-7' } })
  answer = () => {
    observedRevision = 'different'
    return Response.json({ ok: false, message: 'Goal changed' }, { status: 400 })
  }
  fireEvent.click(submit)
  const reset = await view.findByRole('button', { name: '선택 초기화' })
  fireEvent.click(submit)
  expect(submit.disabled).toBe(true)
  expect(calls).toHaveLength(1)
  fireEvent.click(reset)
  await waitFor(() => expect(submit.disabled).toBe(false))
  answer = () => Response.json({ ok: false, message: 'Source unavailable' }, { status: 400 })
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(2))
  expect(calls[1]?.expected_verification).toEqual({ ...expected, criterion_revision: 'different' })
  expect(calls[1]).not.toHaveProperty('evidence_refs')
})

it('does not submit after a session change while reading workspace identity', async () => {
  let finish!: (response: Response) => void
  health = () => new Promise(resolve => { finish = resolve })
  const { submit } = await open()
  fireEvent.click(submit)
  await waitFor(() => expect(finish).toBeTypeOf('function'))
  await act(async () => { bumpSessionEpoch(); finish(Response.json({ paths })) })
  expect(calls).toEqual([])
})

it('reports a failed request for the original goal after selecting another', async () => {
  let finish!: (response: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  const { submit, view } = await open()
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(1))
  fireEvent.click(view.getByText('Another goal'))
  await act(async () => finish(Response.json({ ok: false, message: 'Source unavailable' }, { status: 400 })))
  expect(shellToasts.peek()).toContainEqual(expect.objectContaining({
    tone: 'error', message: 'Review the sale · Source unavailable',
  }))
})

it('carries a stale proof id under the new criterion and refuses an unreadable record', () => {
  const base = { phase: 'Executing', criterionRevision: revision } as const
  expect(expectedVerification({ ...base, verification: { state: 'stale', historical: {
    state: 'pending', requestedAt: when, requestId: 'old',
    criterion: { ...criterion, revision: 'old-criterion', measure: { kind: 'done_when', condition: 'Old' } },
  } } })).toEqual({ ...expected, request_id: 'old' })
  expect(expectedVerification({ ...base, verification: { state: 'unreadable', detail: 'bad' } })).toBeNull()
  expect(expectedVerification({ ...base, verification: null })).toBeNull()
})

it('checks the receipt against the Goal, the criterion and all submitted references', () => {
  const refs = ['board:17', 'task:7']
  const request: ProofRequest = { action: 'request_complete', expected_verification: expected, evidence_refs: refs }
  expect(proofReceipt(receipt(refs), id, request)).toBe('next')
  expect(proofReceipt(receipt(refs, 'another'), id, request)).toBeNull()
  expect(proofReceipt(receipt(['board:17', 'board:17']), id, request)).toBeNull()
  expect(proofReceipt(receipt(refs), id, {
    ...request, expected_verification: { ...expected, criterion_revision: 'another' },
  })).toBeNull()
  expect(proofReceipt({ ok: true, message: 'malformed' }, id, request)).toBeNull()
})
