// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { isRecord } from '../../lib/type-guards'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { routed } from '../../test-support/routed-screen'
import { TasksTab } from './tasks-tab'

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  resetShellStateForTests()
  vi.unstubAllGlobals()
})

async function openDraft({ rejectFirst = false, replyAfter }: { rejectFirst?: boolean; replyAfter?: Promise<void> } = {}) {
  authSession.value = makeSignedInSession({ role: 'worker' })
  bumpSessionEpoch()
  const writes: unknown[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const url = String(input)
    if (init?.method === 'POST' && url.endsWith('/mcp')) {
      const body: unknown = JSON.parse(String(init.body))
      if (!isRecord(body) || !isRecord(body.params) || body.method !== 'tools/call'
        || body.params.name !== 'masc_add_task') throw new Error('Expected one task creation')
      writes.push(body.params.arguments)
      if (replyAfter !== undefined) await replyAfter
      const isError = rejectFirst && writes.length === 1
      const text = JSON.stringify(isError ? { error: 'goal closed' } : { ok: true, task_id: 'task-7' })
      return Response.json({ jsonrpc: '2.0', id: body.id, result: { isError, content: [{ type: 'text', text }] } })
    }
    if (graphqlOperation(url, init) === 'TaskSourcesPlanningQuery') {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    return Response.json({ data: { tasks: {
      __typename: 'TasksSnapshot', currentTasks: [],
      backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
    } } })
  }))
  const view = render(routed(TasksTab, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn() }))
  const open = async () => {
    fireEvent.click(await view.findByRole('button', { name: '+ 새 Task' }))
    const form = within(view.getByRole('button', { name: '생성' }).closest('form')!)
    fireEvent.click(form.getByText('완료 조건과 필요한 증거 (선택)'))
    return form
  }
  const form = await open()
  const type = (label: string, value: string) => fireEvent.input(form.getByLabelText(label), { target: { value } })
  type('제목', '  월간 보고  ')
  type('설명', '통계와 첨부')
  type('우선순위', '3')
  return { view, form, type, writes, open }
}

const base = { title: '월간 보고', description: '통계와 첨부', priority: 3 }

it.each([
  { completion: ' \n\u3000 \u00a0', evidence: '\t\ufeff', request: base },
  { completion: '집계 완료', evidence: '', request: { ...base, contract: { completion_contract: ['집계 완료'] } } },
  { completion: '', evidence: '원본, 사본\n\n화면', request: { ...base, contract: { required_evidence: ['원본, 사본', '화면'] } } },
])('sends only the stated requirements for $completion and $evidence', async ({ completion, evidence, request }) => {
  const { view, form, type, writes } = await openDraft()
  type('완료 조건', completion)
  type('필요한 증거', evidence)
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
  expect(writes).toEqual([request])
})

it('discards a cancelled draft and its error before sending a new title without hidden requirements', async () => {
  const { view, form, type, writes } = await openDraft()
  type('제목', '  ')
  type('완료 조건', '지난달 집계')
  type('필요한 증거', '표')
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  expect(form.getByRole('alert').textContent).toContain('제목')
  fireEvent.click(form.getByRole('button', { name: '취소' }))
  fireEvent.click(await view.findByRole('button', { name: '+ 새 Task' }))
  const next = within(view.getByRole('button', { name: '생성' }).closest('form')!)
  expect(next.queryByRole('alert')).toBeNull()
  fireEvent.input(next.getByLabelText('제목'), { target: { value: '새 일' } })
  fireEvent.click(next.getByRole('button', { name: '생성' }))
  await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
  expect(writes).toEqual([{ title: '새 일', description: '', priority: 2 }])
})

it('does not copy an earlier priority into a new draft when success arrives after cancellation', async () => {
  let answer!: () => void
  const replyAfter = new Promise<void>(resolve => { answer = resolve })
  const { view, form, type, writes } = await openDraft({ replyAfter })
  type('완료 조건', '지난달 집계')
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  await waitFor(() => expect(writes).toHaveLength(1))
  fireEvent.click(form.getByRole('button', { name: '취소' }))
  fireEvent.click(await view.findByRole('button', { name: '+ 새 Task' }))
  answer()
  const submit = await view.findByRole('button', { name: '생성' })
  fireEvent.input(view.getByLabelText('제목'), { target: { value: '다른 일' } })
  fireEvent.click(submit)
  await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
  expect(writes).toEqual([
    { ...base, contract: { completion_contract: ['지난달 집계'] } },
    { title: '다른 일', description: '', priority: 2 },
  ])
})

it('keeps a temporarily closed draft and shows the saved counts before sending', async () => {
  const { view, type, writes } = await openDraft()
  type('완료 조건', '지난달 집계\n \n지난주 집계')
  type('필요한 증거', '표')
  fireEvent.click(view.getByRole('button', { name: '닫기' }))
  fireEvent.click(await view.findByRole('button', { name: '+ 새 Task' }))
  fireEvent.click(view.getByText('완료 조건 2개 · 필요한 증거 1개'))
  expect(view.getByLabelText('필요한 증거')).toHaveProperty('value', '표')
  fireEvent.click(view.getByRole('button', { name: '생성' }))
  await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
  expect(writes).toEqual([{ ...base, contract: {
    completion_contract: ['지난달 집계', '지난주 집계'], required_evidence: ['표'],
  } }])
})

it('keeps the caret after a refusal, sends an edited draft once and clears both fields on success', async () => {
  let answer!: () => void
  const replyAfter = new Promise<void>(resolve => { answer = resolve })
  const { view, form, type, writes, open } = await openDraft({ rejectFirst: true, replyAfter })
  type('완료 조건', '  숫자 일치  \n\n누락, 중복 없음')
  type('필요한 증거', '표')
  const description = form.getByLabelText<HTMLTextAreaElement>('설명')
  description.focus()
  description.setSelectionRange(1, 3)
  const send = () => fireEvent.keyDown(description, { key: 'Enter', ctrlKey: true })
  send()
  await waitFor(() => expect(writes).toHaveLength(1))
  expect(description.readOnly).toBe(true)
  expect(description.disabled).toBe(false)
  expect(document.activeElement).toBe(description)
  send()
  answer()
  await waitFor(() => expect(form.getByRole('alert').textContent).toContain('goal closed'))
  expect(document.activeElement).toBe(description)
  expect(description.readOnly).toBe(false)
  expect([description.selectionStart, description.selectionEnd]).toEqual([1, 3])
  const original = { completion_contract: ['숫자 일치', '누락, 중복 없음'], required_evidence: ['표'] }
  expect(writes).toEqual([{ ...base, contract: original }])
  expect(form.getByLabelText<HTMLTextAreaElement>('필요한 증거').value).toBe('표')
  type('필요한 증거', '표\n 원자료 ')
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
  expect(writes[1]).toEqual({ ...base, contract: { ...original, required_evidence: ['표', '원자료'] } })
  expect(writes).toHaveLength(2)
  const next = await open()
  for (const name of ['완료 조건', '필요한 증거']) expect(next.getByLabelText<HTMLTextAreaElement>(name).value).toBe('')
})
