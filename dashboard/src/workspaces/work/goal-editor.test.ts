import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { goalToolResult } from '../../test-support/goal-tool'
import { mutationOutbox } from '../../core/mutation-outbox'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { callMcpToolResult, readWorkspacePrecondition } from './types'
import { newGoalTarget, pendingGoalCreation } from './goal-creation'
import { GoalEditor } from './goal-editor'
import type { EditableGoal, GoalEditorTarget } from './goal-editor-fields'

vi.mock('./types', async (importOriginal) => ({
  ...await importOriginal<typeof import('./types')>(),
  readWorkspacePrecondition: vi.fn(),
  callMcpToolResult: vi.fn(),
}))

const paths = { base_path: '/ws', masc_root: '/ws/.masc' }
const goal = {
  id: 'goal-one', title: 'Latency', criterionRevision: 'rev-one', priority: 3, dueDate: '2028-02-29',
  phase: 'Paused', resumePhase: 'Verifying', procedure: 'Read the published measurements',
  measure: { kind: 'quantity', direction: 'at_most', target: 0, unit: 'ms' },
} as const
const expected = {
  criterion_revision: 'rev-one', priority: 3, due_date: '2028-02-29', phase: 'paused', resume_phase: 'verifying',
}

function receipt(
  action: 'created' | 'updated', id: string, row: Record<string, unknown> = {},
  extra: Record<string, unknown> = {}, tool: 'masc_goal_upsert' | 'masc_goal_measure' = 'masc_goal_upsert',
) {
  const parsed = {
    status: 'ok', goal_id: id, action,
    goal: {
      id, title: goal.title, procedure: goal.procedure, measure: goal.measure,
      priority: goal.priority, due_date: goal.dueDate, criterion_revision: goal.criterionRevision, ...row,
    },
    event_recordings: [{ event_type: 'goal_' + action, event_id: 'one', status: 'recorded' }],
    ...extra,
  }
  return ok({ rawText: JSON.stringify(parsed), parsed, result: goalToolResult(tool, parsed) })
}

function recoveryRecords() {
  return Array.from({ length: sessionStorage.length }, (_, i) => sessionStorage.key(i))
    .filter((key): key is string => key !== null && key.startsWith('masc.goal.creation:'))
}

const submitted = {
  title: 'Box inventory', procedure: 'Count all boxes', measure: { kind: 'done_when', condition: 'All recorded' },
  priority: 2, due_date: null,
}

function lookup(id: string, goals: readonly Record<string, unknown>[], found = true, workspace = paths) {
  const tool = 'masc_goal_list'
  const parsed = found ? { status: 'ok', count: goals.length, goals }
    : { status: 'error', error_code: 'not_found', message: 'goal not found' }
  const rawText = JSON.stringify(parsed)
  const result = {
    isError: !found, structuredContent: parsed, content: [{ type: 'text', text: rawText }],
    _meta: { 'com.github.yousleepwhen.masc/call': {
      tool, envelope: { kind: 'tool_call', tool, status: found ? 'ok' : 'error' },
      ...(!found ? { failure_class: 'policy_rejection' } : {}),
      metadata: { goal_lookup: { goal_id: id, workspace, found } },
    } },
  }
  return found ? ok({ rawText, parsed, result })
    : err({ kind: 'validation' as const, status: 200, code: 'tool_rejected', message: 'not found',
      retryable: false, body: result })
}

function rejectedEdit() {
  const tool = 'masc_goal_upsert'
  const parsed = { status: 'error', error_code: 'conflict', message: 'changed' }
  return err({ kind: 'validation' as const, status: 200, code: 'tool_rejected', message: 'changed',
    retryable: false, body: {
      isError: true, content: [{ type: 'text', text: JSON.stringify(parsed) }], structuredContent: parsed,
      _meta: { 'com.github.yousleepwhen.masc/call': {
        tool, failure_class: 'workflow_rejection', effect_disposition: 'proven_pre_effect',
        envelope: { kind: 'tool_call', tool, status: 'error' },
      } },
    } })
}

function openEditor(target: GoalEditorTarget) {
  let current = target.kind === 'edit' ? target.goal : null
  vi.mocked(callMcpToolResult).mockImplementation(async (_name, args) => {
    if (!current) throw new Error('expected an explicit creation receipt')
    const revision = 'title' in args || 'procedure' in args || 'measure' in args ? 'revised' : current.criterionRevision
    return receipt('updated', current.id, {
      title: args.title ?? current.title, measure: args.measure ?? current.measure,
      procedure: args.procedure ?? current.procedure, priority: args.priority ?? current.priority,
      due_date: 'due_date' in args ? args.due_date : current.dueDate, criterion_revision: revision,
    })
  })
  const saved = vi.fn()
  const close = vi.fn()
  const openStored = vi.fn()
  const refresh = vi.fn()
  const formFor = (latest: EditableGoal | null) => html`
    <${GoalEditor} target=${target} latest=${latest} epoch=${currentSessionEpoch()}
      onClose=${close} onSaved=${saved} onOpenStored=${openStored} onRefresh=${refresh} />
  `
  const view = render(formFor(target.kind === 'edit' ? target.goal : null))
  const receive = (latest: EditableGoal | null) => {
    current = latest
    view.rerender(formFor(latest))
  }
  const form = view.container.querySelector('form')
  if (!form) throw new Error('missing goal editor')
  const input = (label: string | RegExp, value: string) => {
    fireEvent.input(view.getByLabelText(label), { target: { value } })
  }
  return { ...view, saved, close, openStored, refresh, input, receive, submit: () => fireEvent.submit(form) }
}

describe('Goal editor', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.mocked(readWorkspacePrecondition).mockResolvedValue(ok(paths))
  })

  afterEach(() => {
    cleanup()
    bumpSessionEpoch()
    for (const key of recoveryRecords()) sessionStorage.removeItem(key)
    mutationOutbox.clearAll()
    vi.resetAllMocks()
    resetAuthStateForTests()
  })

  async function loseCreation() {
    const target = newGoalTarget()
    if (target.kind !== 'create') throw new Error('expected a creation')
    const editor = openEditor(target)
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(err({
      kind: 'network', status: null, code: null, message: 'lost', retryable: true,
    }))
    editor.input('제목', submitted.title)
    editor.input('측정 방법', submitted.procedure)
    editor.input('완료 조건', submitted.measure.condition)
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledOnce())
    expect(editor.saved).not.toHaveBeenCalled()
    expect(mutationOutbox.isTargetReconciling('goal', target.id)).toBe(true)
    const [record] = recoveryRecords()
    expect(record && sessionStorage.getItem(record)).toBe(target.id)
    return { editor, id: target.id }
  }

  const recheck = (editor: ReturnType<typeof openEditor>) =>
    fireEvent.click(editor.getByRole('button', { name: '저장 여부 확인' }))

  it('keeps the draft on close and retries the same ID only after an authoritative absence', async () => {
    const { editor, id } = await loseCreation()
    fireEvent.click(editor.getByRole('button', { name: '닫기' }))
    expect(editor.close).toHaveBeenCalledOnce()
    editor.unmount()
    const next = openEditor(newGoalTarget())
    expect(next.getByDisplayValue(submitted.title)).toBeTruthy()
    expect(next.getByDisplayValue(submitted.measure.condition)).toBeTruthy()
    const save = next.getByRole('button', { name: '목표 저장' }) as HTMLButtonElement
    expect(save.disabled).toBe(true)
    next.submit()
    expect(callMcpToolResult).toHaveBeenCalledTimes(1)
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(lookup(id, [], false))
    recheck(next)
    await waitFor(() => expect(save.disabled).toBe(false))
    expect(callMcpToolResult).toHaveBeenLastCalledWith('masc_goal_list', { goal_id: id, expected_workspace: paths })
    expect(mutationOutbox.isTargetReconciling('goal', id)).toBe(false)
    expect(callMcpToolResult).toHaveBeenCalledTimes(2)
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(receipt('created', id, submitted))
    next.submit()
    await waitFor(() => expect(next.saved).toHaveBeenCalledWith(id, submitted.title, 'recorded'))
    expect(callMcpToolResult).toHaveBeenLastCalledWith('masc_goal_upsert', {
      ...submitted, id, if_absent: true, expected_workspace: paths,
    })
    expect(pendingGoalCreation()).toBeNull()
  })

  it('keeps the request ID after discarding the text when the first save finishes late', async () => {
    const { editor, id } = await loseCreation()
    const call = vi.mocked(callMcpToolResult)
    let stored = false
    const read = async () => stored
      ? lookup(id, [{ ...submitted, id, criterion_revision: 'r1' }])
      : lookup(id, [], false)
    call.mockImplementation(read)
    recheck(editor)
    const discard = await editor.findByRole('button', { name: '초안 버리기' })
    stored = true
    fireEvent.click(discard)
    expect(editor.close).toHaveBeenCalledOnce()
    editor.unmount()
    expect(pendingGoalCreation()).toMatchObject({ id, draft: null, expected: null, phase: 'waiting' })
    expect(recoveryRecords().map(key => sessionStorage.getItem(key))).toEqual([id])
    expect(newGoalTarget()).toEqual({ kind: 'create', id })
    const next = openEditor(newGoalTarget())
    expect(next.queryByDisplayValue(submitted.title)).toBeNull()
    expect(next.getByRole('button', { name: '목표 저장' })).toHaveProperty('disabled', true)
    call.mockImplementation(read)
    recheck(next)
    fireEvent.click(await next.findByRole('button', { name: '저장된 목표 열기' }))
    expect(next.openStored).toHaveBeenCalledWith(id)
    expect(next.saved).not.toHaveBeenCalled()
    expect(call.mock.calls.map(([name]) => name)).toEqual(['masc_goal_upsert', 'masc_goal_list', 'masc_goal_list'])
    expect(call.mock.calls.slice(1).map(([, args]) => args.goal_id)).toEqual([id, id])
    expect(pendingGoalCreation()).toBeNull()
  })

  it('keeps checking the original ID after partial, unrelated and unavailable answers', async () => {
    const { editor, id } = await loseCreation()
    const row = { ...submitted, id, criterion_revision: 'r1' }
    const calls = vi.mocked(callMcpToolResult)
    for (const answer of [
      lookup(id, []), lookup(id, [row, row]), lookup('another', [], false),
      lookup(id, [], false, { ...paths, masc_root: '/other/.masc' }),
      lookup(id, [{ ...row, id: 'other' }]),
      err({ kind: 'network' as const, status: null, code: null, message: 'lost', retryable: true }),
    ]) {
      calls.mockResolvedValueOnce(answer)
      await act(async () => { recheck(editor) })
      expect(pendingGoalCreation()?.phase).toBe('waiting')
      expect(mutationOutbox.isTargetReconciling('goal', id)).toBe(true)
      editor.submit()
      expect(editor.saved).not.toHaveBeenCalled()
    }
    calls.mockResolvedValueOnce(lookup(id, [row]))
    recheck(editor)
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith(id, submitted.title, 'unknown'))
    expect(pendingGoalCreation()).toBeNull()
    expect(calls.mock.calls.filter(([name]) => name === 'masc_goal_upsert')).toHaveLength(1)
  })

  it('offers a different saved Goal for inspection without crediting the draft or overwriting it', async () => {
    const { editor, id } = await loseCreation()
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(lookup(id, [
      { ...submitted, id, criterion_revision: 'r1', procedure: 'Count other boxes' },
    ]))
    recheck(editor)
    const open = await editor.findByRole('button', { name: '저장된 목표 열기' })
    expect(editor.getByDisplayValue(submitted.procedure)).toBeTruthy()
    editor.submit()
    fireEvent.click(open)
    expect(editor.saved).not.toHaveBeenCalled()
    expect(editor.openStored).toHaveBeenCalledWith(id)
    expect(callMcpToolResult).toHaveBeenCalledTimes(2)
  })

  it('does not release a lost create on a late read from a closed screen', async () => {
    const { editor, id } = await loseCreation()
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    const calls = vi.mocked(callMcpToolResult)
    calls.mockImplementationOnce(async () => { await held; return lookup(id, [], false) })
    recheck(editor)
    await waitFor(() => expect(calls).toHaveBeenCalledTimes(2))
    editor.unmount()
    const next = openEditor(newGoalTarget())
    await act(async () => { finish() })
    expect(pendingGoalCreation()?.phase).toBe('waiting')
    expect(mutationOutbox.isTargetReconciling('goal', id)).toBe(true)
    vi.mocked(readWorkspacePrecondition).mockResolvedValueOnce(ok({ ...paths, base_path: '/another' }))
    await act(async () => { recheck(next) })
    expect(calls).toHaveBeenCalledTimes(2)
    expect(next.getByDisplayValue(submitted.title)).toBeTruthy()
    expect(next.getByRole('button', { name: '목표 저장' })).toHaveProperty('disabled', true)
  })

  it('retires the draft on an epoch change and isolates the tab marker by account', async () => {
    const { editor, id } = await loseCreation()
    editor.unmount()
    bumpSessionEpoch()
    expect(pendingGoalCreation()).toMatchObject({ id, draft: null, phase: 'waiting' })
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'other' })
    expect(pendingGoalCreation()).toBeNull()
    const fresh = openEditor(newGoalTarget())
    expect(fresh.queryByDisplayValue(submitted.title)).toBeNull()
    expect(fresh.queryByRole('button', { name: '저장 여부 확인' })).toBeNull()
  })

  it('creates one dated Goal with an explicit zero but refuses a blank number', async () => {
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(receipt('created', 'new', { priority: 2 }))
    const editor = openEditor({ kind: 'create', id: 'new' })
    editor.input('제목', goal.title)
    editor.input('측정 방법', goal.procedure)
    editor.input(/마감일/, '2028-02-29')
    fireEvent.change(editor.getByLabelText('성공 조건 유형'), { target: { value: 'quantity' } })
    editor.input('단위', 'ms')
    editor.input('목표 수치', '')
    editor.submit()
    expect(readWorkspacePrecondition).not.toHaveBeenCalled()
    expect(callMcpToolResult).not.toHaveBeenCalled()
    editor.input('목표 수치', '0')
    fireEvent.change(editor.getByLabelText('방향'), { target: { value: 'at_most' } })
    editor.submit()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith('new', goal.title, 'recorded'))
    expect(callMcpToolResult).toHaveBeenCalledTimes(1)
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: 'new', if_absent: true, expected_workspace: paths, title: goal.title, measure: goal.measure,
      procedure: goal.procedure, priority: 2, due_date: goal.dueDate,
    })
  })

  it.each([
    goal.measure,
    { ...goal.measure, unit: ' ms ' },
    { kind: 'count', noun: ' requests ', total: 12 },
    { kind: 'done_when', condition: ' Published ' },
  ] as const)('clears only the deadline and keeps the suspended Goal’s measure %j', async measure => {
    const editor = openEditor({ kind: 'edit', goal: { ...goal, measure } })
    editor.submit()
    expect(readWorkspacePrecondition).not.toHaveBeenCalled()
    expect(callMcpToolResult).not.toHaveBeenCalled()
    editor.input(/마감일/, '')
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith(goal.id, goal.title, 'recorded'))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, expected_goal: expected, due_date: null,
    })
  })

  it.each([
    ['목표 수치', '2', { ...goal.measure, unit: ' ms ', target: 2 }],
    ['단위', ' seconds ', { ...goal.measure, unit: 'seconds' }],
  ] as const)('normalizes only the edited quantity field (%s)', async (field, value, measure) => {
    const editor = openEditor({ kind: 'edit', goal: { ...goal, measure: { ...goal.measure, unit: ' ms ' } } })
    editor.input(field, value)
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, expected_goal: expected, measure,
    })
  })

  it.each([
    { title: 'unrelated' }, { procedure: 'other' }, { measure: { ...goal.measure, target: 1 } },
    { priority: 1 }, { due_date: goal.dueDate }, { criterion_revision: 'other' },
  ])('requires the edited deadline and all retained fields to agree (%j)', async patch => {
    const editor = openEditor({ kind: 'edit', goal })
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(receipt('updated', goal.id, { due_date: null, ...patch }))
    editor.input(/마감일/, '')
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(1))
    expect(editor.saved).not.toHaveBeenCalled()
    expect(editor.getByLabelText(/마감일/)).toHaveProperty('value', '')
    expect(mutationOutbox.isTargetReconciling('goal', goal.id)).toBe(true)
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(2))
    expect(callMcpToolResult).toHaveBeenCalledTimes(1)
  })

  it.each(['same revision', 'wrong tool', 'error'])('keeps an unconfirmed title edit (%s)', async problem => {
    const editor = openEditor({ kind: 'edit', goal })
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(receipt('updated', goal.id, {
      title: 'Changed', criterion_revision: problem === 'same revision' ? goal.criterionRevision : 'new',
    }, problem === 'error' ? { error: 'failed' } : {}, problem === 'wrong tool' ? 'masc_goal_measure' : 'masc_goal_upsert'))
    editor.input('제목', 'Changed')
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(1))
    expect(editor.saved).not.toHaveBeenCalled()
    expect(editor.getByDisplayValue('Changed')).toBeTruthy()
    expect(mutationOutbox.isTargetReconciling('goal', goal.id)).toBe(true)
  })

  it.each([
    { events: [{ event_type: 'goal_updated', event_id: 'e', status: 'failed', durable_retry: true, error: 'later' }], outcome: 'deferred' },
    { events: [], outcome: 'unknown' },
    { events: [{ event_type: 'goal_created', event_id: 'e', status: 'recorded' }], outcome: 'unknown' },
  ])('keeps a committed edit separate from its event delivery %#', async ({ events, outcome }) => {
    const editor = openEditor({ kind: 'edit', goal })
    vi.mocked(callMcpToolResult).mockResolvedValueOnce(receipt('updated', goal.id, { due_date: null }, { event_recordings: events }))
    editor.input(/마감일/, '')
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith(goal.id, goal.title, outcome))
    expect(mutationOutbox.entryForTarget('goal', goal.id)?.state.kind).toBe('confirmed')
  })

  it('keeps the changed condition on refusal and checks the identity on a later receipt', async () => {
    vi.mocked(callMcpToolResult)
      .mockResolvedValueOnce(rejectedEdit())
      .mockResolvedValueOnce(receipt('updated', 'other'))
    const editor = openEditor({ kind: 'edit', goal })
    fireEvent.change(editor.getByLabelText('성공 조건 유형'), { target: { value: 'count' } })
    editor.input('셀 항목', '매장')
    editor.input('목표 개수', '12')
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(1))
    expect(editor.getByDisplayValue('매장')).toBeTruthy()
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, expected_goal: expected,
      measure: { kind: 'count', noun: '매장', total: 12 },
    })
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(2))
    expect(editor.saved).not.toHaveBeenCalled()
    expect(editor.close).not.toHaveBeenCalled()
  })

  it('preserves typed fields while adopting the new deadline and resume phase before saving', async () => {
    const editor = openEditor({ kind: 'edit', goal })
    editor.input('제목', 'My title')
    editor.receive(null)
    editor.submit()
    expect(readWorkspacePrecondition).not.toHaveBeenCalled()
    editor.receive({ ...goal, dueDate: null, resumePhase: 'Executing' })
    editor.submit()
    expect(readWorkspacePrecondition).not.toHaveBeenCalled()
    fireEvent.click(editor.getByRole('button', { name: '내 입력을 두고 새 값 반영' }))
    expect(editor.getByDisplayValue('My title')).toBeTruthy()
    expect(callMcpToolResult).not.toHaveBeenCalled()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, title: 'My title',
      expected_goal: { ...expected, due_date: null, resume_phase: 'executing' },
    })
  })

  it.each([true, false])('lets the editor decide which complete measure to keep (mine=%s)', async mine => {
    const editor = openEditor({ kind: 'edit', goal })
    editor.input('목표 수치', '2')
    editor.input(/마감일/, '')
    editor.receive({
      ...goal, criterionRevision: 'rev-two', priority: 1,
      measure: { kind: 'count', noun: 'requests', total: 20 },
    })
    editor.submit()
    expect(callMcpToolResult).not.toHaveBeenCalled()
    fireEvent.click(editor.getByRole('button', { name: mine ? '겹친 칸에 내 입력 유지' : '겹친 칸에 새 값 사용' }))
    expect(editor.getByDisplayValue(mine ? 'ms' : 'requests')).toBeTruthy()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, due_date: null,
      expected_goal: { ...expected, criterion_revision: 'rev-two', priority: 1 },
      ...(mine ? { measure: { ...goal.measure, target: 2 } } : {}),
    })
  })

  it('adopts a new unit exactly when only the deadline was edited', async () => {
    const editor = openEditor({ kind: 'edit', goal })
    editor.input(/마감일/, '')
    editor.receive({ ...goal, criterionRevision: 'rev-two', measure: { ...goal.measure, unit: ' s ' } })
    fireEvent.click(editor.getByRole('button', { name: '내 입력을 두고 새 값 반영' }))
    expect(editor.queryByRole('status')).toBeNull()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, due_date: null,
      expected_goal: { ...expected, criterion_revision: 'rev-two' },
    })
  })

  it('keeps the complete original quantity when two revisions compete with a numeric edit', async () => {
    const measure = { ...goal.measure, unit: ' ms ' }
    const editor = openEditor({ kind: 'edit', goal: { ...goal, measure } })
    editor.input('목표 수치', '2')
    for (const [criterionRevision, unit] of [['rev-two', ' s '], ['rev-three', ' ms']] as const) {
      editor.receive({ ...goal, criterionRevision, measure: { ...goal.measure, unit } })
      editor.submit()
      expect(callMcpToolResult).not.toHaveBeenCalled()
      fireEvent.click(editor.getByRole('button', { name: '겹친 칸에 내 입력 유지' }))
    }
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, measure: { ...measure, target: 2 },
      expected_goal: { ...expected, criterion_revision: 'rev-three' },
    })
  })

  it('uses the accepted count as the source of the next edit, including its original noun', async () => {
    const editor = openEditor({ kind: 'edit', goal })
    editor.input('목표 수치', '2')
    const count = { kind: 'count', noun: ' 매장 ', total: 10 } as const
    editor.receive({ ...goal, criterionRevision: 'rev-two', measure: count })
    fireEvent.click(editor.getByRole('button', { name: '겹친 칸에 새 값 사용' }))
    editor.input('목표 개수', '12')
    editor.receive({ ...goal, criterionRevision: 'rev-three', measure: { ...count, noun: '지점' } })
    fireEvent.click(editor.getByRole('button', { name: '겹친 칸에 내 입력 유지' }))
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolResult).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, measure: { ...count, total: 12 },
      expected_goal: { ...expected, criterion_revision: 'rev-three' },
    })
  })

  it('does not send the previous account’s edits after the workspace read', async () => {
    vi.mocked(readWorkspacePrecondition).mockImplementationOnce(async () => {
      bumpSessionEpoch()
      return ok(paths)
    })
    const editor = openEditor({ kind: 'edit', goal })
    editor.input('제목', 'Changed title')
    await act(async () => { editor.submit() })
    expect(readWorkspacePrecondition).toHaveBeenCalledTimes(1)
    expect(callMcpToolResult).not.toHaveBeenCalled()
    expect(editor.saved).not.toHaveBeenCalled()
  })
})
