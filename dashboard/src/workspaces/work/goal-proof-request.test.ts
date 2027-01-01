// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { mutationOutbox } from '../../core/mutation-outbox'
import { dismissShellToast, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { routed } from '../../test-support/routed-screen'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { expectedVerification, proofFailure, proofReceipt, type ProofRequest } from './goal-proof-request'
import { goalListKey } from './goals-tab-reads'
import { submitGoalTransition } from './goal-transition-write'

const id = 'goal-one'
const when = '2026-12-07T00:00:00Z'
const revision = 'criterion-current'
const expected = { phase: 'executing', criterion_revision: revision } as const
const workspace = { base_path: '/test', masc_root: '/test/.masc' }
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
function goal(completion: typeof previous | typeof idle, goalId = id) {
  return {
    id: btoa(`Goal:${goalId}`), goalId, criterionRevision: revision, title: criterion.title, measure,
    procedure: criterion.procedure, dueDate: null, priority: 1, lastReviewNote: null,
    phase: { kind: 'EXECUTING', resumePhase: null }, createdAt: when, updatedAt: when,
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: { __typename: 'GoalVerificationRecord', goalId, completion },
    linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 1, archived: 0 }, tasks: [task], pendingApprovalCount: 0,
    activity: { __typename: 'GoalActivityUnavailable', unavailable: true, detail: 'No activity' },
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision },
  }
}

const deferred = { status: 'deferred', durable_retry: true, detail: 'internal outbox diagnostic' }

function transitionReply(fields: Record<string, unknown>, effect_delivery: unknown) {
  const data = { ...fields, effect_delivery }
  return { ok: true, message: JSON.stringify(data), result: {
    disposition: 'completed', tool_name: 'masc_goal_transition', data,
  } }
}

function receipt(refs: readonly string[], goalId = id, delivery: unknown = { status: 'delivered' }) {
  return transitionReply({
    status: 'ok', goal_id: goalId, action: 'request_complete',
    goal: { id: goalId, phase: 'verifying' },
    verification: {
      goal_id: goalId, completion: { state: 'proof_pending', request_id: 'next', criterion: { revision } },
      submitted_evidence: refs.map(reference => ({ kind: 'collaboration', reference, content_omitted: true })),
    },
  }, delivery)
}

const calls: Record<string, unknown>[] = []
let answer: () => Response | Promise<Response>
let paths: () => Response | Promise<Response>
let observedRevision: string
beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession()
  calls.length = 0
  observedRevision = revision
  paths = () => workspacePathsReply(workspace.base_path)
  answer = () => Response.json(receipt([]))
})
afterEach(() => {
  cleanup()
  mutationOutbox.clearAll()
  vi.unstubAllGlobals()
  for (const toast of shellToasts.peek()) dismissShellToast(toast.id)
  resourceCache.clearAll()
  resetAuthStateForTests()
})

function snapshot(completion: typeof previous | typeof idle, droppedFor?: string) {
  const first = { ...goal(completion), criterionRevision: observedRevision }
  return Response.json({ data: { goals: { __typename: 'GoalsSnapshot',
    goals: [
      droppedFor === undefined ? first
        : { ...first, phase: { kind: 'DROPPED', resumePhase: null }, lastReviewNote: droppedFor },
      { ...goal(idle, 'goal-two'), title: 'Another goal', priority: 2 },
    ],
  } } })
}

async function open(completion: typeof previous | typeof idle = idle, lookup?: (params: unknown) => unknown) {
  let readGoals: () => Response | Promise<Response> = () => snapshot(completion)
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const operation = graphqlOperation(input, init)
    if (operation === 'GoalsTabGoalsQuery') return readGoals()
    if (operation === 'GoalsTabReadsVerificationRequestsQuery') {
      return Response.json({ data: { verificationRequests: {
        total: 0,
        truncated: false, backlogError: null, backlogRecovery: null,
        awaitingUnresolvedTotal: 0, unreadableTotal: 0, requests: [],
      } } })
    }
    if (isWorkspacePathsRead(input, init)) return paths()
    if (String(input).endsWith('/mcp') && lookup) {
      const rpc: { id: string; params: unknown } = JSON.parse(String(init?.body))
      return Response.json({ jsonrpc: '2.0', id: rpc.id, result: {
        isError: false, content: [{ type: 'text', text: JSON.stringify(lookup(rpc.params)) }],
      } })
    }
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
  return { section, submit, view, onRead: (read: typeof readGoals) => { readGoals = read } }
}

it('submits selected Board and Task sources once, keeping the phase note out of the proof', async () => {
  const { section, submit } = await open()
  const posts = section.getByLabelText('Board 글 ID (Direct 제외)')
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
  expect((section.getByLabelText('단계 전환 메모') as HTMLInputElement).value).toBe('pause only')
  expect(calls).toHaveLength(1)
})

function phaseReply(action: string, goal: Record<string, unknown>, noop: boolean, delivery: unknown = { status: 'delivered' }) {
  return Response.json(transitionReply({
    status: 'ok', goal_id: id, action, noop, goal: { id, ...goal },
  }, delivery))
}

it.each(['phase', 'proof'] as const)('keeps the saved %s and reports a pending outbox without asking for a retry', async kind => {
  const { section, submit, view } = await open()
  const task = () => view.getByLabelText('할 일 ID') as HTMLTextAreaElement
  const note = () => view.getByLabelText('단계 전환 메모') as HTMLInputElement
  fireEvent.change(task(), { target: { value: 't1' } })
  fireEvent.input(note(), { target: { value: 'wait' } })
  if (kind === 'proof') {
    answer = () => Response.json(receipt(['task:t1'], id, deferred))
    fireEvent.click(submit)
  } else {
    answer = () => phaseReply('pause', { phase: 'paused', resume_phase: 'executing', last_review_note: 'wait' }, false, deferred)
    fireEvent.click(section.getByRole('button', { name: '일시정지' }))
  }
  await view.findByText(/후속 기록은 서버가 다시 전달/)
  expect(shellToasts.peek().map(t => t.tone)).toEqual(['warning'])
  expect(view.container.textContent).not.toContain(deferred.detail)
  expect(task().value).toBe(kind === 'proof' ? '' : 't1')
  expect(note().value).toBe(kind === 'phase' ? '' : 'wait')
  expect(calls).toHaveLength(1)
})

it.each(['pending', 'other-goal', 'other-phase'])(
  'holds a Goal with an uncertain receipt until the next accepted list (%s)', async kind => {
    const { section, submit, view, onRead } = await open()
    let finish!: (value: Response) => void
    onRead(() => new Promise(resolve => { finish = resolve }))
    if (kind === 'other-phase') {
      answer = () => phaseReply('pause', { phase: 'dropped' }, false)
      fireEvent.click(section.getByRole('button', { name: '일시정지' }))
    } else {
      answer = () => kind === 'pending'
        ? Response.json(receipt(['task:t1']), { status: 202 })
        : Response.json(receipt(['task:t1'], 'another'))
      fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 't1' } })
      fireEvent.click(submit)
    }
    await waitFor(() => expect(finish).toBeTypeOf('function'))
    expect(mutationOutbox.isTargetReconciling('goal', id)).toBe(true)
    expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
    if (kind !== 'other-phase') expect(view.getByLabelText('할 일 ID')).toHaveProperty('value', 't1')
    // Even another screen cannot send a different operation on the same Goal.
    const blocked = await submitGoalTransition(
      { id, phase: 'Executing', resumePhase: null, criterionRevision: revision },
      { action: 'block' }, workspace,
    )
    expect(blocked).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
    await act(async () => { finish(snapshot(idle)) })
    await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', id)).toBe(false))
    expect(calls).toHaveLength(1)
  },
)

it('preserves proof sources on an unconfirmed delivery and never repeats the write', async () => {
  const { section, submit, view } = await open()
  fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 't1' } })
  answer = () => Response.json(receipt(['task:t1'], id, { ...deferred, durable_retry: false }))
  fireEvent.click(submit)
  await view.findByText(/검증 접수를 확인하지 못했습니다/)
  expect((view.getByLabelText('할 일 ID') as HTMLTextAreaElement).value).toBe('t1')
  expect(shellToasts.peek().map(t => t.tone)).toEqual(['error'])
  expect(calls).toHaveLength(1)
})

it('requires a reason only for dropping and keeps proof input independent of a pause', async () => {
  const { section, view } = await open()
  const note = section.getByLabelText('단계 전환 메모')
  const drop = section.getByRole('button', { name: /중단/ }) as HTMLButtonElement
  expect(drop.disabled).toBe(true)
  fireEvent.input(note, { target: { value: '    ' } })
  fireEvent.click(drop)
  expect(calls).toEqual([])
  fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 'task-7' } })
  answer = () => phaseReply('pause', { phase: 'paused', resume_phase: 'executing' }, false)
  fireEvent.click(section.getByRole('button', { name: '일시정지' }))
  await waitFor(() => expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(true))
  expect(calls).toEqual([{ goal_id: id, action: 'pause', expected_workspace: workspace }])
  expect((view.getByLabelText('할 일 ID') as HTMLTextAreaElement).value).toBe('task-7')
})

it('keeps the typed reason when another operator already dropped the Goal', async () => {
  const { section, view, onRead } = await open()
  const typed = '  이 요청은 취소합니다  '
  fireEvent.input(section.getByLabelText('단계 전환 메모'), { target: { value: typed } })
  onRead(() => snapshot(idle, '상담에서 합의함'))
  answer = () => phaseReply('drop', { phase: 'dropped', last_review_note: '상담에서 합의함' }, true)
  fireEvent.click(section.getByRole('button', { name: /중단/ }))
  await view.findByText(/입력한 사유는 저장되지 않았습니다/)
  await view.findByRole('button', { name: '다시 열기' })
  expect(calls).toEqual([{ goal_id: id, action: 'drop', note: typed.trim(), expected_workspace: workspace }])
  expect((view.getByLabelText('단계 전환 메모') as HTMLInputElement).value).toBe(typed)
  expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
})

it.each(['dropped', 'unavailable', 'unchanged'] as const)(
  'rereads after a lost reply before offering another change (%s)', async outcome => {
    const { section, view, onRead } = await open()
    const typed = '확인된 사유'
    fireEvent.input(section.getByLabelText('단계 전환 메모'), { target: { value: typed } })
    let finish!: (response: Response) => void
    onRead(() => new Promise<Response>(resolve => { finish = resolve }))
    answer = () => {
      if (outcome === 'unavailable') return new Response(null, { status: 504 })
      throw new TypeError('connection lost after sending the request')
    }
    const drop = () => view.getByRole('button', { name: /중단/ }) as HTMLButtonElement
    fireEvent.click(drop())
    await waitFor(() => expect(finish).toBeTypeOf('function'))
    await waitFor(() => expect((view.getByLabelText('단계 전환 메모') as HTMLInputElement).disabled).toBe(false))
    expect(drop().disabled).toBe(true)
    fireEvent.click(drop())
    expect(calls).toHaveLength(1)
    await act(async () => {
      if (outcome === 'unavailable') finish(new Response(null, { status: 503 }))
      else finish(snapshot(idle, outcome === 'dropped' ? typed : undefined))
    })
    await waitFor(() => expect(resourceCache.isFetching(goalListKey)).toBe(false))
    if (outcome === 'dropped') {
      await view.findByRole('button', { name: '다시 열기' })
      expect(view.queryByRole('button', { name: /중단/ })).toBeNull()
    } else {
      await waitFor(() => expect(drop().disabled).toBe(outcome === 'unavailable'))
      if (outcome === 'unavailable') fireEvent.click(drop())
    }
    expect((view.getByLabelText('단계 전환 메모') as HTMLInputElement).value).toBe(typed)
    expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
    expect(calls).toEqual([{ goal_id: id, action: 'drop', note: typed, expected_workspace: workspace }])
  },
)

it.each([false, true])('settles only the original Goal’s matching reason after navigation (saved=%s)', async saved => {
  let finish!: (response: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  const { view } = await open()
  const note = () => view.getByLabelText('단계 전환 메모') as HTMLInputElement
  const select = async (name: string) => {
    fireEvent.click(view.getByText(name))
    await view.findByRole('heading', { name })
  }
  await select('Another goal')
  fireEvent.input(note(), { target: { value: 'second' } })
  await select(criterion.title)
  expect(note().value).toBe('')
  fireEvent.input(note(), { target: { value: ' first ' } })
  fireEvent.click(within(view.getByRole('region', { name: '목표 단계 전환' })).getByRole('button', { name: '차단' }))
  await waitFor(() => expect(calls).toHaveLength(1))
  await select('Another goal')
  expect(note().value).toBe('second')
  await act(async () => finish(phaseReply('block', {
    phase: 'blocked', resume_phase: 'executing', last_review_note: saved ? 'first' : 'unrelated',
  }, false)))
  await waitFor(() => expect(shellToasts.peek().some(t => t.tone === (saved ? 'success' : 'error'))).toBe(true))
  expect(calls).toEqual([{ goal_id: id, action: 'block', note: 'first', expected_workspace: workspace }])
  expect(note().value).toBe('second')
  await select(criterion.title)
  expect(note().value).toBe(saved ? '' : ' first ')
})

it('does not carry a reason or an old response into a new session', async () => {
  let finish!: (response: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  const { section, view } = await open()
  fireEvent.input(section.getByLabelText('단계 전환 메모'), { target: { value: 'original' } })
  fireEvent.click(section.getByRole('button', { name: /중단/ }))
  await waitFor(() => expect(calls).toHaveLength(1))
  await act(async () => {
    bumpSessionEpoch()
    finish(phaseReply('drop', { phase: 'dropped', last_review_note: 'original' }, false))
  })
  await waitFor(() => expect((view.getByLabelText('단계 전환 메모') as HTMLInputElement).value).toBe(''))
  expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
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

it('looks up only the matching prior snapshot on demand and preserves it by omission', async () => {
  const reads: unknown[] = []
  let requestId = 'previous'
  let refs = ['board:prior', 'task:another']
  const { section, submit } = await open(previous, params => {
    reads.push(params)
    return { status: 'ok', goals: [{
      id, phase: 'executing', criterion_revision: revision,
      verification: { goal_id: id,
        completion: { state: 'proof_refuted', verdict: { request_id: requestId, criterion: { revision } } },
        submitted_evidence: refs.map(reference => ({ kind: 'collaboration', reference })),
      },
    }] }
  })
  const lookup = section.getByRole('button', { name: '이전 근거 확인' })
  expect(reads).toEqual([])
  fireEvent.click(lookup)
  const list = await section.findByRole('list', { name: '이전 요청에 보관한 근거' })
  expect(within(list).getAllByRole('listitem').map(item => item.textContent)).toEqual(refs)
  expect(reads).toEqual([expect.objectContaining({ name: 'masc_goal_list', arguments: { goal_id: id } })])
  requestId = 'changed'
  refs = ['board:not-the-original']
  fireEvent.click(lookup)
  await section.findByRole('alert')
  expect(section.queryByText(refs[0]!)).toBeNull()
  expect(section.queryByText('board:prior')).toBeNull()
  expect(calls).toEqual([])
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(1))
  expect(calls[0]?.expected_verification).toEqual({ ...expected, request_id: 'previous' })
  expect(calls[0]).not.toHaveProperty('evidence_refs')
})

function sourceRefusal(errorCode: string, code: string, detail: string, reference?: string) {
  return JSON.stringify({ status: 'error', error_code: errorCode, message: JSON.stringify({ code, detail, reference }) })
}

it('distinguishes source refusals in typed errors and preserves unrelated errors', () => {
  expect(proofFailure(sourceRefusal('permission_denied', 'verification_source_access_denied', 'source detail'))).toContain('권한')
  expect(proofFailure(sourceRefusal('internal_error', 'verification_source_storage_failed', 'source detail'))).toContain('저장소')
  expect(proofFailure(sourceRefusal('validation_error', 'verification_source_invalid_request', 'source detail'))).toContain('형식')
  const unrelated = sourceRefusal('internal_error', 'other', 'source detail')
  expect(proofFailure(unrelated)).toBe(unrelated)
  expect(proofFailure('Goal changed')).toBe('Goal changed')
  const refs = ['board:17', 'task:7']
  const denied = (ref?: string) => sourceRefusal('permission_denied', 'verification_source_access_denied', 'source detail', ref)
  expect(proofFailure(denied('board:17'), refs)).toContain('board:17')
  expect(proofFailure(denied('board:other'), refs)).toBe(proofFailure(denied(), refs))
  const shared = sourceRefusal('internal_error', 'verification_source_storage_failed', 'source detail')
  expect(proofFailure(shared, refs)).toBe(proofFailure(shared))
})

it('keeps denied sources for correction without sending them to a pause action', async () => {
  const { section, submit, view } = await open()
  const input = section.getByLabelText('할 일 ID') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: 'known\nunknown' } })
  const refusal = sourceRefusal(
    'not_found', 'verification_source_unavailable',
    'referenced Task was not found in the primary backlog; no approval history or deletion is inferred',
    'task:unknown',
  )
  answer = () => Response.json({ ok: false, message: refusal }, { status: 400 })
  fireEvent.click(submit)
  await view.findByText(/찾을 수 없는 검증 근거.*task:unknown/)
  expect(shellToasts.peek()).toContainEqual(expect.objectContaining({
    tone: 'error', message: expect.stringContaining('Review the sale · 찾을 수 없는 검증 근거'),
  }))
  await waitFor(() => expect(submit.disabled).toBe(false))
  expect(input.value).toBe('known\nunknown')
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
  paths = () => new Promise(resolve => { finish = resolve })
  const { submit } = await open()
  fireEvent.click(submit)
  await waitFor(() => expect(finish).toBeTypeOf('function'))
  await act(async () => { bumpSessionEpoch(); finish(workspacePathsReply(workspace.base_path)) })
  expect(calls).toEqual([])
  expect(shellToasts.peek().some(toast => toast.message.includes(criterion.title))).toBe(false)
})

it('names the unsent request when the selection changes during the workspace read', async () => {
  let finish!: (response: Response) => void
  paths = () => new Promise(resolve => { finish = resolve })
  const { submit, view } = await open()
  fireEvent.click(submit)
  await waitFor(() => expect(finish).toBeTypeOf('function'))
  fireEvent.keyDown(window, { key: 'End' })
  await view.findByRole('heading', { name: 'Another goal' })
  await act(async () => finish(workspacePathsReply(workspace.base_path)))
  await waitFor(() => expect(shellToasts.peek()).toContainEqual(expect.objectContaining({
    tone: 'error', message: 'Review the sale · 선택한 목표가 바뀌어 요청을 보내지 않았습니다.',
  })))
  expect(calls).toEqual([])
  expect(view.queryByText(/요청을 보내지 않았습니다/)).toBeNull()
})

it.each([false, true])('reports the original goal’s response after selecting another (accepted=%s)', async accepted => {
  let finish!: (response: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  const { section, submit, view } = await open()
  fireEvent.change(section.getByLabelText('할 일 ID'), { target: { value: 'task-7' } })
  fireEvent.click(submit)
  await waitFor(() => expect(calls).toHaveLength(1))
  fireEvent.click(view.getByText('Another goal'))
  await view.findByRole('heading', { name: 'Another goal' })
  expect((view.getByLabelText('할 일 ID') as HTMLTextAreaElement).value).toBe('')
  await act(async () => finish(accepted
    ? Response.json(receipt(['task:task-7']))
    : Response.json({ ok: false, message: 'Source unavailable' }, { status: 400 })))
  await waitFor(() => expect(shellToasts.peek()).toContainEqual(expect.objectContaining({
    tone: accepted ? 'success' : 'error',
    message: accepted ? 'Review the sale · 완료 검증 요청을 보냈습니다.' : 'Review the sale · Source unavailable',
  })))
  expect(calls.map(call => call.goal_id)).toEqual([id])
  expect(view.queryByText('Source unavailable')).toBeNull()
  fireEvent.click(view.getByText(criterion.title))
  await view.findByRole('heading', { name: criterion.title })
  expect((view.getByLabelText('할 일 ID') as HTMLTextAreaElement).value).toBe(accepted ? '' : 'task-7')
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
  expect(proofReceipt(receipt(refs), id, request)).toEqual({ requestId: 'next', delivery: 'delivered' })
  const success = receipt(refs)
  expect(proofReceipt({ ...success, result: { ...success.result, data: { ...success.result.data, noop: false } } },
    id, request)).toBeNull()
  expect(proofReceipt(receipt(refs, 'another'), id, request)).toBeNull()
  expect(proofReceipt(receipt(['board:17', 'board:17']), id, request)).toBeNull()
  expect(proofReceipt(receipt(refs), id, {
    ...request, expected_verification: { ...expected, criterion_revision: 'another' },
  })).toBeNull()
  expect(proofReceipt({ ok: true, message: 'malformed' }, id, request)).toBeNull()
})
