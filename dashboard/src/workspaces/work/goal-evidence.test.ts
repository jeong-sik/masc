import { graphqlOperation } from '../../test-support/graphql-request'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { mutationOutbox } from '../../core/mutation-outbox'
import { h } from '../../lib/html'
import { dismissShellToast, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { routed } from '../../test-support/routed-screen'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { goalToolResult } from '../../test-support/goal-tool'
import { goal, quantityGoal, notRecorded, reported, revision } from '../../test-support/goal-measurement'
import { GoalMeasurementEntry, recordMeasurement, type MeasurementDraft } from './goal-measurement-entry'

type Fixture = Record<string, unknown>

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

const workspace = { base_path: '/selected', masc_root: '/selected/.masc' }

function replyFor(data: unknown, refusal: boolean, disposition: string | null = 'proven_pre_effect') {
  const tool = 'masc_goal_measure'
  const result = goalToolResult(tool, data)
  return refusal ? {
    ...result, isError: true,
    _meta: { 'com.github.yousleepwhen.masc/call': {
      tool, envelope: { kind: 'tool_call', tool, status: 'error' }, failure_class: 'workflow_rejection',
      ...(disposition === null ? {} : { effect_disposition: disposition }),
    } },
  } : result
}

interface MeasurementResponse {
  readonly goals: readonly Fixture[]
  readonly isError: boolean
  readonly result: Fixture
}

async function openGoal(
  goals: readonly Fixture[], goalId: string,
  measure?: (params: unknown) => MeasurementResponse,
) {
  let current = goals
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const operation = graphqlOperation(input, init)
    if (operation === 'GoalsTabGoalsQuery') {
      return Response.json({ data: { goals: { __typename: 'GoalsSnapshot', goals: current } } })
    }
    if (isWorkspacePathsRead(input, init)) return workspacePathsReply(workspace.base_path)
    if (String(input).endsWith('/mcp') && measure) {
      const rpc: { id: string; params: unknown } = JSON.parse(String(init?.body))
      const { goals: next, isError, result } = measure(rpc.params)
      current = next
      return Response.json({ jsonrpc: '2.0', id: rpc.id, result: replyFor(result, isError) })
    }
    if (operation === 'GoalsTabReadsVerificationRequestsQuery') {
      return Response.json({
        data: {
          verificationRequests: {
            total: 0,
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
    // Unsubscribe the open Goal and its materials before clearing the shared cache.
    cleanup()
    mutationOutbox.clearAll()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    for (const toast of shellToasts.peek()) dismissShellToast(toast.id)
    resourceCache.clearAll()
  })

  const saved = {
    status: 'ok', measurement_status: 'reported_only', completion_effect: 'unchanged',
    goal_at_recording: { id: 'g', criterion_revision: revision, phase: 'executing' },
    measurement: {
      id: 'measurement-1', goal_id: 'g', criterion_revision: revision, actor: 'operator',
      observed_value: '0', evidence: 'note:No parcels', recorded_at: '2026-12-08T01:00:00Z',
    },
  }
  const initial = goal('g', { measurement: notRecorded })

  async function start(measure: (params: unknown) => MeasurementResponse) {
    const { view } = await openGoal([initial], 'g', measure)
    fireEvent.click(view.getByText('측정값 기록'))
    const value = view.getByLabelText('측정값') as HTMLInputElement
    const note = view.getByLabelText('근거 메모') as HTMLTextAreaElement
    const save = view.getByRole('button', { name: '측정값 저장' }) as HTMLButtonElement
    fireEvent.change(value, { target: { value: ' 0 ' } })
    fireEvent.change(note, { target: { value: '  ' } })
    expect(save.disabled).toBe(true)
    fireEvent.change(note, { target: { value: 'No parcels' } })
    await waitFor(() => expect(save.disabled).toBe(false))
    return { view, save }
  }

  const quantity = quantityGoal('DAU')
  const period = {
    unit: 'DAU', source: 'Aggregate report', scope: 'Readers, excluding probes',
    start_at: '2026-12-01T00:00:00Z', end_at: '2026-12-02T00:00:00Z',
  }

  async function periodForm(write: (params: unknown) => MeasurementResponse) {
    const { view } = await openGoal([quantity], 'g', write)
    fireEvent.click(view.getByText('측정값 기록'))
    const enter = (label: string, value: string) => fireEvent.change(view.getByLabelText(label), { target: { value } })
    enter('기록 방식', 'value')
    enter('데이터 출처', period.source)
    enter('집계 범위', period.scope)
    enter('근거 메모', 'No parcels')
    enter('시작 시각 (UTC, 포함)', '2026-12-01T00:00')
    enter('종료 시각 (UTC, 제외)', '2026-12-01T00:00')
    const save = view.getByRole('button', { name: '측정값 저장' }) as HTMLButtonElement
    enter('측정값 (DAU)', '0')
    expect(save.disabled).toBe(true)
    enter('종료 시각 (UTC, 제외)', '2026-12-02T00:00')
    await waitFor(() => expect(save.disabled).toBe(false))
    return { view, enter, save }
  }

  it('uses the same UTC instant for the warning and the submitted window', () => {
    // Supply the stored draft directly. A browser can shorten zero seconds
    // when a datetime-local input is edited, masking the two spellings.
    const request = vi.fn()
    const form = (end: string) => h(GoalMeasurementEntry, {
      unit: period.unit, revision, current: true, busy: false, request, setDraft: vi.fn(),
      draft: {
        revision, mode: 'value', value: '', source: { kind: 'note', label: '근거 메모' },
        evidence: { note: { text: 'Aggregate', literal: false } },
        period: { start: '2026-12-01T00:00', end, source: period.source, scope: period.scope, number: '0', reason: '' },
      } satisfies MeasurementDraft,
    })
    const view = render(form('2026-12-01T00:00:00'))
    fireEvent.click(view.getByText('측정값 기록'))
    const save = view.getByRole('button', { name: '측정값 저장' }) as HTMLButtonElement
    expect(view.getByRole('alert')).toBeTruthy()
    expect(save.disabled).toBe(true)
    fireEvent.click(save)
    expect(request).not.toHaveBeenCalled()
    view.rerender(form('2026-12-01T00:00:00.500'))
    expect(view.getByRole('alert')).toBeTruthy()
    expect(save.disabled).toBe(true)
    view.rerender(form('2026-12-01T00:00:01'))
    expect(view.queryByRole('alert')).toBeNull()
    expect(save.disabled).toBe(false)
    fireEvent.click(save)
    expect(request).toHaveBeenCalledExactlyOnceWith({
      action: 'measure', criterion_revision: revision, evidence: 'note:Aggregate',
      window: { ...period, end_at: '2026-12-01T00:00:01Z', value: 0 },
    })
  })

  it.each([
    { mode: 'value', sample: { value: 0 } },
    { mode: 'unavailable', sample: { unavailable_reason: 'No identity' } },
  ])('records $mode for an explicit UTC window with evidence', async ({ mode, sample }) => {
    const window = { ...period, ...sample }
    const result = { ...saved, measurement: {
      id: 'm', goal_id: 'g', criterion_revision: revision, actor: 'operator',
      window, evidence: 'note:No parcels', recorded_at: '2026-12-02T01:00:00Z',
    } }
    const write = vi.fn(() => ({ goals: [quantity], result, isError: false }))
    const { view, enter, save } = await periodForm(write)
    if (mode === 'unavailable') {
      enter('기록 방식', mode)
      expect(save.disabled).toBe(true)
      enter('미측정 사유', 'No identity')
    }
    fireEvent.click(save)
    await waitFor(() => expect(write).toHaveBeenCalledOnce())
    expect(write).toHaveBeenCalledWith(expect.objectContaining({
      name: 'masc_goal_measure',
      arguments: { goal_id: 'g', criterion_revision: revision, window, evidence: 'note:No parcels', expected_workspace: workspace },
    }))
    await waitFor(() => expect((view.getByLabelText('기록 방식') as HTMLSelectElement).value).toBe('text'))
  })

  it('keeps the draft when the server acknowledges a different population', async () => {
    const { view, save } = await periodForm(() => ({
      goals: [quantity], isError: false,
      result: { ...saved, measurement: {
        id: 'm', goal_id: 'g', criterion_revision: revision, actor: 'operator',
        window: { ...period, value: 0, scope: 'All sessions' },
        evidence: 'note:No parcels', recorded_at: '2026-12-02T01:00:00Z',
      } },
    }))
    fireEvent.click(save)
    await view.findByText(/저장 결과를 확인하지 못했습니다/)
    expect((view.getByLabelText('집계 범위') as HTMLInputElement).value).toBe(period.scope)
  })

  it('records zero with its evidence once and rereads the measurement without advancing the Goal', async () => {
    const recorded = goal('g', { measurement: {
      ...reported({ __typename: 'EvidenceNote', reference: 'note:No parcels', text: 'No parcels' }),
      observedValue: '0', actor: 'operator',
    } })
    const write = vi.fn(() => ({ goals: [recorded], result: saved, isError: false }))
    const { view, save } = await start(write)
    fireEvent.click(save)
    fireEvent.click(save)
    await waitFor(() => expect(text(view.getByTestId('goal-latest-measurement'))).toContain('최근 측정 0'))
    expect(write).toHaveBeenCalledOnce()
    expect(write).toHaveBeenCalledWith(expect.objectContaining({
      name: 'masc_goal_measure',
      arguments: {
        goal_id: 'g', criterion_revision: revision, observed_value: '0', evidence: 'note:No parcels',
        expected_workspace: workspace,
      },
    }))
    expect(text(view.getByTestId('goal-measurement-evidence'))).toContain('No parcels')
    expect((view.getByLabelText('측정값') as HTMLInputElement).value).toBe('')
    expect(view.getByRole('button', { name: '일시정지' })).toBeTruthy()
  })

  const invalid = { status: 'error', error_code: 'validation_error', message: 'invalid observation' }
  const denied = (data: Record<string, unknown>, text: string) => ({
    ...replyFor(data, true), content: [{ type: 'text', text }],
    _meta: { 'com.github.yousleepwhen.masc/call': {
      tool: 'masc_goal_measure', failure_class: 'policy_rejection', effect_disposition: 'proven_pre_effect',
      envelope: { kind: 'tool_call', tool: 'masc_goal_measure', status: 'error' },
    } },
  })
  it.each([
    ['typed input', replyFor(invalid, true)],
    ['read-only session', denied({ effect_disposition: 'proven_pre_effect', auth_error_code: 'permission_denied' }, 'Read only')],
    ['schema validation', denied({ error: 'wrong type', validation: 'agent_core_tool_middleware',
      failure_class: 'policy_rejection', reason: 'fields', schema_shape: {} }, 'wrong type')],
  ] as const)('allows an explicit correction after a pre-write refusal from %s', async (_source, result) => {
    const send = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const { id } = JSON.parse(String(init?.body))
      return Response.json({ jsonrpc: '2.0', id, result })
    })
    vi.stubGlobal('fetch', send)
    const measure = (value: string) => recordMeasurement('g', {
      action: 'measure', criterion_revision: revision, observed_value: value, evidence: 'note:No parcels',
    }, workspace)
    expect(await measure('x')).toMatchObject({ ok: false, error: { code: 'tool_rejected' } })
    expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(false)
    expect(send).toHaveBeenCalledTimes(1)
    await measure('0')
    expect(send).toHaveBeenCalledTimes(2)
  })

  it.each([
    ['a different goal', replyFor({ ...saved, measurement: { ...saved.measurement, goal_id: 'another' } }, false)],
    ['isError with a saved measurement', { ...replyFor(saved, false), isError: true }],
    ['a refusal claiming to have saved', replyFor(saved, true)],
    ['an older server without evidence', replyFor(invalid, true, null)],
    ['a failed step after recording', replyFor(invalid, true, 'proven_post_effect')],
    ['contradictory evidence', denied({ effect_disposition: 'proven_post_effect' }, 'Read only')],
    ['a successful result declaring a failure', replyFor({ ...saved, effect_disposition: 'proven_pre_effect' }, false)],
    ['a different tool', goalToolResult('masc_goal_upsert', saved)],
    ['a missing result envelope', { isError: false, content: [{ type: 'text', text: JSON.stringify(saved) }] }],
    ['a conflicting body', { ...replyFor(saved, false), structuredContent: { status: 'error' } }],
  ] as const)('does not confirm or repeat a measurement with %s', async (_reason, result) => {
    const send = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const request = JSON.parse(String(init?.body))
      return Response.json({ jsonrpc: '2.0', id: request.id, result })
    })
    vi.stubGlobal('fetch', send)
    const measure = () => recordMeasurement('g', {
      action: 'measure', criterion_revision: revision, observed_value: '0', evidence: 'note:No parcels',
    }, workspace)
    expect(await measure()).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(true)
    expect(await measure()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
    expect(send).toHaveBeenCalledTimes(1)
  })

  it.each([
    { ...saved, ok: false }, { ...saved, error: 'failed' },
    { ...saved, measurement: { ...saved.measurement, goal_id: 'other' } },
    { ...saved, measurement: { ...saved.measurement, evidence: 'note:Earlier' } },
    { ...saved, measurement: { ...saved.measurement, observed_value: '1' } },
    { ...saved, goal_at_recording: { ...saved.goal_at_recording, criterion_revision: 'other' } },
    { ...saved, completion_effect: 'changed' },
  ])('retains the input on an unrelated measurement receipt %#', async result => {
    const { view, save } = await start(() => ({ goals: [initial], result, isError: false }))
    fireEvent.click(save)
    await view.findByText(/저장 결과를 확인하지 못했습니다/)
    expect((view.getByLabelText('측정값') as HTMLInputElement).value.trim()).toBe('0')
    expect((view.getByLabelText('근거 메모') as HTMLTextAreaElement).value).toBe('No parcels')
    expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
  })

  it.each([
    ['board', 'Board 글 ID', 'board:p-17', 'board:p-17'],
    ['task', '근거로 쓸 할 일 ID', 'task:area:7', 'task:area:7'],
    ['artifact', '산출물 상대 경로', 'artifact:a/b.txt', 'artifact:a/b.txt'],
    ['note', '근거 메모', 'board:p-17', 'note:board:p-17'],
  ])('accepts a complete %s reference and keeps notes literal', async (source, label, input, evidence) => {
    const result = { ...saved, measurement: { ...saved.measurement, evidence } }
    const write = vi.fn(() => ({ goals: [initial], result, isError: false }))
    const { view, save } = await start(write)
    fireEvent.change(view.getByLabelText('근거 유형'), { target: { value: source } })
    const field = view.getByLabelText(label)
    if (source !== 'note') {
      fireEvent.change(field, { target: { value: `${source}:` } })
      expect(save.disabled).toBe(true)
    }
    fireEvent.change(field, { target: { value: input } })
    fireEvent.click(save)
    await waitFor(() => expect(write).toHaveBeenCalledWith(expect.objectContaining({
      arguments: expect.objectContaining({ evidence }),
    })))
    await waitFor(() => expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(true))
  })

  it.each([
    ['task', '근거로 쓸 할 일 ID', 'task:까지 ID에 포함', 'task:my-id', 'task:task:my-id'],
    ['artifact', '산출물 상대 경로', 'artifact:까지 경로에 포함', 'artifact:logs/a.txt', 'artifact:artifact:logs/a.txt'],
  ])('preserves a literal %s tag while editing the name', async (source, label, choice, input, evidence) => {
    const result = { ...saved, measurement: { ...saved.measurement, evidence } }
    const write = vi.fn(() => ({ goals: [initial], result, isError: false }))
    const { view, save } = await start(write)
    const kind = view.getByLabelText('근거 유형')
    fireEvent.change(kind, { target: { value: source } })
    fireEvent.change(view.getByLabelText(label), { target: { value: input + 'x' } })
    fireEvent.click(view.getByRole('checkbox', { name: choice }))
    fireEvent.change(kind, { target: { value: 'note' } })
    fireEvent.change(kind, { target: { value: source } })
    fireEvent.change(view.getByLabelText(label), { target: { value: ` ${input} ` } })
    fireEvent.click(save)
    await waitFor(() => expect(write).toHaveBeenCalledWith(expect.objectContaining({
      arguments: expect.objectContaining({ evidence }),
    })))
    await waitFor(() => expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(true))
  })

  it.each([
    { action: 'remove the tag', from: null, inputType: 'insertText', evidence: 'task:next' },
    { action: 'paste over the whole value', from: 0, inputType: 'insertFromPaste', evidence: 'task:next' },
    { action: 'paste over the name', from: 'task:'.length, inputType: 'insertFromPaste', evidence: 'task:task:next' },
    { action: 'type after a cancelled paste', from: 0, inputType: 'insertText', evidence: 'task:task:next' },
  ])('applies the literal choice to the intended entry when I $action', async ({ from, inputType, evidence }) => {
    const result = { ...saved, measurement: { ...saved.measurement, evidence } }
    const write = vi.fn(() => ({ goals: [initial], result, isError: false }))
    const { view, save } = await start(write)
    fireEvent.change(view.getByLabelText('근거 유형'), { target: { value: 'task' } })
    const field = view.getByLabelText('근거로 쓸 할 일 ID')
    if (!(field instanceof HTMLTextAreaElement)) throw new Error('Expected a task evidence textarea')
    fireEvent.change(field, { target: { value: 'task:first' } })
    fireEvent.click(view.getByRole('checkbox', { name: 'task:까지 ID에 포함' }))
    if (from === null) {
      fireEvent.change(field, { target: { value: 'first' } })
    } else {
      field.setSelectionRange(from, field.value.length)
      expect(fireEvent.paste(field)).toBe(true)
    }
    fireEvent.input(field, { inputType, target: { value: 'task:next' } })
    fireEvent.click(save)
    await waitFor(() => expect(write).toHaveBeenCalledWith(expect.objectContaining({
      arguments: expect.objectContaining({ evidence }),
    })))
    await waitFor(() => expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(true))
  })

  it('does not submit a rejected reading under a revised criterion', async () => {
    const latest = { ...initial, criterionRevision: 'next', measurement: { ...notRecorded, criterionRevision: 'next' } }
    const write = vi.fn(() => ({ goals: [latest], result: { status: 'error', error_code: 'conflict', message: 'criterion changed' }, isError: true }))
    const { view, save } = await start(write)
    fireEvent.change(view.getByLabelText('근거 유형'), { target: { value: 'task' } })
    expect(save.disabled).toBe(true)
    fireEvent.change(view.getByLabelText('근거로 쓸 할 일 ID'), { target: { value: 'task-7' } })
    fireEvent.click(save)
    await view.findByText(/목표의 성공 기준이 바뀌었습니다/)
    expect(write).toHaveBeenCalledWith(expect.objectContaining({
      arguments: expect.objectContaining({ criterion_revision: revision, evidence: 'task:task-7' }),
    }))
    expect(view.getByDisplayValue('task-7')).toBeTruthy()
    const blocked = view.getByRole('button', { name: '측정값 저장' }) as HTMLButtonElement
    expect(blocked.disabled).toBe(true)
    fireEvent.click(blocked)
    expect(write).toHaveBeenCalledOnce()
  })

  it.each([
    ['EvidenceArtifact', { __typename: 'EvidenceArtifact', reference: 'artifact:reports/rows.txt', path: 'reports/rows.txt' }, '증거 산출물 파일 reports/rows.txt'],
    ['EvidenceNote', { __typename: 'EvidenceNote', reference: 'note:counted by hand', text: 'counted by hand' }, '증거 메모 · counted by hand'],
    ['a kind this build does not know', { __typename: 'EvidenceFuture', reference: 'future:1' }, '증거 알 수 없는 증거 종류입니다 (EvidenceFuture). 페이지를 새로고침하세요.'],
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
      [goal('g', { measurement: { __typename: 'GoalMeasurementUnavailable', detail: 'invalid JSON' } })],
      'g',
    )
    expect(measurement.getAttribute('role')).toBe('alert')
    expect(text(measurement)).toBe('측정 기록을 읽지 못했습니다 · invalid JSON')
  })

  it('names a measurement result this build does not know', async () => {
    const { measurement } = await openGoal([goal('g', { measurement: { __typename: 'GoalMeasurementFuture' } })], 'g')
    expect(text(measurement)).toBe('알 수 없는 측정 결과입니다 (GoalMeasurementFuture). 페이지를 새로고침하세요.')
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
    const section = view.getByRole('region', { name: '목표 최종 완료 확인' })
    expect(text(section)).toContain('Rows counted by the verifier')
    expect(text(within(section).getByTestId('goal-verification-run-id'))).toBe('vrun-g-wait')
    expect(within(section).queryByRole('button', { name: /최종 완료 확정/ })).toBeNull()
  })
})
