import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { callMcpToolViaCore, readWorkspacePrecondition } from './types'
import { GoalEditor } from './goal-editor'
import type { EditableGoal, GoalEditorTarget } from './goal-editor-fields'

vi.mock('./types', async (importOriginal) => ({
  ...await importOriginal<typeof import('./types')>(),
  readWorkspacePrecondition: vi.fn(),
  callMcpToolViaCore: vi.fn(),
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

function receipt(action: 'created' | 'updated', id: string) {
  const parsed = { status: 'ok', goal_id: id, action, goal: { id, title: goal.title } }
  return ok({ rawText: JSON.stringify(parsed), parsed })
}

function openEditor(target: GoalEditorTarget) {
  const saved = vi.fn()
  const close = vi.fn()
  const refresh = vi.fn()
  const formFor = (latest: EditableGoal | null) => html`
    <${GoalEditor} target=${target} latest=${latest} epoch=${currentSessionEpoch()}
      onClose=${close} onSaved=${saved} onRefresh=${refresh} />
  `
  const view = render(formFor(target.kind === 'edit' ? target.goal : null))
  const receive = (latest: EditableGoal | null) => view.rerender(formFor(latest))
  const form = view.container.querySelector('form')
  if (!form) throw new Error('missing goal editor')
  const input = (label: string | RegExp, value: string) => {
    fireEvent.input(view.getByLabelText(label), { target: { value } })
  }
  return { ...view, saved, close, refresh, input, receive, submit: () => fireEvent.submit(form) }
}

describe('Goal editor', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.mocked(readWorkspacePrecondition).mockResolvedValue(ok(paths))
    vi.mocked(callMcpToolViaCore).mockResolvedValue(receipt('updated', goal.id))
  })

  afterEach(() => {
    cleanup()
    vi.resetAllMocks()
    resetAuthStateForTests()
  })

  it('creates one dated Goal with an explicit zero but refuses a blank number', async () => {
    vi.mocked(callMcpToolViaCore).mockResolvedValue(receipt('created', 'new'))
    const editor = openEditor({ kind: 'create', id: 'new' })
    editor.input('제목', goal.title)
    editor.input('측정 방법', goal.procedure)
    editor.input(/마감일/, '2028-02-29')
    fireEvent.change(editor.getByLabelText('성공 조건 유형'), { target: { value: 'quantity' } })
    editor.input('단위', 'ms')
    editor.input('목표 수치', '')
    editor.submit()
    expect(readWorkspacePrecondition).not.toHaveBeenCalled()
    expect(callMcpToolViaCore).not.toHaveBeenCalled()
    editor.input('목표 수치', '0')
    fireEvent.change(editor.getByLabelText('방향'), { target: { value: 'at_most' } })
    editor.submit()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith('new', goal.title))
    expect(callMcpToolViaCore).toHaveBeenCalledTimes(1)
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).not.toHaveBeenCalled()
    editor.input(/마감일/, '')
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledWith(goal.id, goal.title))
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
      id: goal.id, expected_workspace: paths, expected_goal: expected, measure,
    })
  })

  it('keeps the changed condition on refusal and checks the identity on a later receipt', async () => {
    vi.mocked(callMcpToolViaCore)
      .mockResolvedValueOnce(err({ kind: 'validation', status: 200, code: 'tool_rejected', message: 'changed', retryable: false }))
      .mockResolvedValueOnce(receipt('updated', 'other'))
    const editor = openEditor({ kind: 'edit', goal })
    fireEvent.change(editor.getByLabelText('성공 조건 유형'), { target: { value: 'count' } })
    editor.input('셀 항목', '매장')
    editor.input('목표 개수', '12')
    editor.submit()
    await waitFor(() => expect(editor.refresh).toHaveBeenCalledTimes(1))
    expect(editor.getByDisplayValue('매장')).toBeTruthy()
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).not.toHaveBeenCalled()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).not.toHaveBeenCalled()
    fireEvent.click(editor.getByRole('button', { name: mine ? '겹친 칸에 내 입력 유지' : '겹친 칸에 새 값 사용' }))
    expect(editor.getByDisplayValue(mine ? 'ms' : 'requests')).toBeTruthy()
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
      expect(callMcpToolViaCore).not.toHaveBeenCalled()
      fireEvent.click(editor.getByRole('button', { name: '겹친 칸에 내 입력 유지' }))
    }
    editor.submit()
    await waitFor(() => expect(editor.saved).toHaveBeenCalledTimes(1))
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).toHaveBeenCalledWith('masc_goal_upsert', {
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
    expect(callMcpToolViaCore).not.toHaveBeenCalled()
    expect(editor.saved).not.toHaveBeenCalled()
  })
})
