// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resourceCache } from '../../core/resource-cache'
import { isCanonicalUuidV7 } from '../../lib/uuid'
import { isRecord } from '../../lib/type-guards'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { routed } from '../../test-support/routed-screen'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { pendingCreation } from './task-creation'
import { TasksTab } from './tasks-tab'

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  resetShellStateForTests()
  mutationOutbox.clearAll()
  sessionStorage.clear()
  vi.unstubAllGlobals()
})

const workspace = { base_path: '/ws', masc_root: '/ws/.masc' }
type Issue = 'unproven' | 'after commit' | 'receipt and refusal' | 'lost' | 'wrong request' | 'wrong workspace' | 'wrong title' | 'wrong tool' | 'deferred' | 'runtime' | 'conflicting content'
type Receipt = 'not_observed' | 'recorded' | 'ambiguous' | 'wrong workspace' | 'wrong request' | 'inconsistent' | 'unavailable'

async function openDraft({ rejectFirst = false, replyAfter, issue, status, paths }: {
  rejectFirst?: boolean; replyAfter?: Promise<void>; issue?: Issue; status?: () => Receipt; paths?: Promise<void>
} = {}) {
  authSession.value = makeSignedInSession({ role: 'worker' })
  bumpSessionEpoch()
  const writes: unknown[] = []
  const requestIds: unknown[] = []
  const lookups: unknown[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const url = String(input)
    if (isWorkspacePathsRead(input, init)) {
      if (paths) await paths
      return workspacePathsReply('/ws')
    }
    if (init?.method === 'POST' && url.endsWith('/mcp')) {
      const body: unknown = JSON.parse(String(init.body))
      if (!isRecord(body) || !isRecord(body.params) || body.method !== 'tools/call'
        || !isRecord(body.params.arguments)) throw new Error('missing task arguments')
      const { name } = body.params
      const { creation_request_id, expected_workspace, ...args } = body.params.arguments
      const reply = (data: unknown, failure?: string, disposition?: string) => {
        const tool = name === 'masc_add_task' && issue === 'wrong tool' ? 'masc_tasks' : name
        const envelope = { kind: 'tool_call', tool, status: failure ? 'error' : 'ok' }
        const meta = { tool, envelope, failure_class: failure, effect_disposition: disposition }
        const text = name === 'masc_add_task' && issue === 'conflicting content' ? '{"ok":false}' : JSON.stringify(data)
        return Response.json({ jsonrpc: '2.0', id: body.id, result: {
          resultType: name === 'masc_add_task' && issue === 'deferred' ? 'input_required' : 'complete',
          isError: !!failure, content: [{ type: 'text', text }], structuredContent: data,
          _meta: { 'com.github.yousleepwhen.masc/call': meta },
        } })
      }
      if (name === 'masc_tasks') {
        lookups.push(body.params.arguments)
        const reading = status?.() ?? 'not_observed'
        if (reading === 'unavailable') throw new TypeError('unavailable')
        return reply({
          ok: true, backlog_version: 2,
          creation_request_id: reading === 'wrong request' ? 'other' : creation_request_id,
          workspace: reading === 'wrong workspace' ? { ...workspace, base_path: '/other' } : workspace,
          creation_receipt: {
            state: reading === 'not_observed' || reading === 'ambiguous' ? reading : 'recorded',
            task_ids: reading === 'ambiguous' || reading === 'inconsistent' ? ['task-7', 'task-8']
              : reading === 'not_observed' ? [] : ['task-7'],
          },
        })
      }
      if (name !== 'masc_add_task') throw new Error('unexpected mutation')
      requestIds.push(creation_request_id)
      writes.push(args)
      if (replyAfter !== undefined) await replyAfter
      if (issue === 'lost') throw new TypeError('reply lost')
      if (issue === 'runtime') return reply({ error: 'writer interrupted' }, 'runtime_failure')
      if (issue === 'unproven') return reply({ error: 'goal closed' }, 'workflow_rejection')
      if (issue === 'after commit') return reply({ error: 'delayed' }, 'workflow_rejection', 'proven_post_effect')
      if (issue === 'receipt and refusal') return reply({ error: 'closed', creation_request_id, task_id: 'task-7' },
        'workflow_rejection', 'proven_pre_effect')
      if (rejectFirst && writes.length === 1) return reply({ error: 'goal closed' }, 'workflow_rejection', 'proven_pre_effect')
      return reply({
        ok: true, task_id: 'task-7',
        creation_request_id: issue === 'wrong request' ? 'other' : creation_request_id,
        workspace: issue === 'wrong workspace' ? { ...workspace, masc_root: '/elsewhere' } : expected_workspace,
        title: issue === 'wrong title' ? 'other' : args.title, description: args.description,
        priority: args.priority, goal_id: args.goal_id ?? null, predecessor_task_id: null,
      })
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
  return { view, form, type, writes, open, lookups, requestIds }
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

it.each(['unproven', 'after commit', 'receipt and refusal', 'lost', 'wrong request', 'wrong workspace', 'wrong title', 'wrong tool', 'deferred', 'runtime', 'conflicting content'] as const)(
  'checks only the original request when the creation reply is %s', async issue => {
    let state: Receipt = 'not_observed'
    const { view, form, writes, lookups, requestIds } = await openDraft({ issue, status: () => state })
    const create = () => form.getByRole('button', { name: '생성' }) as HTMLButtonElement
    fireEvent.click(create())
    const check = () => view.getByRole('button', { name: '생성 결과 다시 확인' })
    await waitFor(() => expect(check()).toBeTruthy())
    expect(writes).toEqual([base])
    expect(requestIds).toHaveLength(1)
    expect(isCanonicalUuidV7(requestIds[0])).toBe(true)
    expect(lookups).toEqual([{ expected_workspace: workspace, creation_request_id: requestIds[0] }])
    expect(create().disabled).toBe(true)
    fireEvent.submit(create().closest('form')!)
    expect(writes).toHaveLength(1)
    state = 'recorded'
    fireEvent.click(check())
    await waitFor(() => expect(view.queryByLabelText('제목')).toBeNull())
    expect(lookups).toEqual([lookups[0], lookups[0]])
    expect(writes).toHaveLength(1)
    expect(pendingCreation()).toBeNull()
  },
)

it('keeps ambiguous or incomplete creation evidence across navigation without resending or storing the draft', async () => {
  let state: Receipt = 'ambiguous'
  const { view, form, writes, lookups, requestIds } = await openDraft({ issue: 'lost', status: () => state })
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  await view.findByText(/task-7, task-8/)
  expect(Object.values(sessionStorage)).toContain(requestIds[0])
  expect(JSON.stringify(sessionStorage)).not.toContain(base.title)
  view.unmount()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'worker', accountId: 'someone-else' })
  expect(pendingCreation()).toBeNull()
  authSession.value = makeSignedInSession({ role: 'worker' })
  const next = render(routed(TasksTab, { subroute: 'tasks', onNavigate: vi.fn(), onInspect: vi.fn() }))
  for (const result of ['wrong workspace', 'wrong request', 'inconsistent', 'unavailable'] as const) {
    state = result
    const calls = lookups.length
    fireEvent.click(await next.findByRole('button', { name: '생성 결과 다시 확인' }))
    await waitFor(() => expect(lookups).toHaveLength(calls + 1))
    await waitFor(() => expect(pendingCreation()?.busy).toBe(false))
    expect(pendingCreation()?.id).toBe(requestIds[0])
    expect(writes).toHaveLength(1)
  }
  fireEvent.click(await next.findByRole('button', { name: '이 요청 확인 중단' }))
  expect(pendingCreation()?.id).toBe(requestIds[0])
  fireEvent.click(next.getByRole('button', { name: '중복 가능성을 확인하고 기록 닫기' }))
  expect(pendingCreation()).toBeNull()
  expect(writes).toHaveLength(1)
})

it('does not start a creation if the form closed during the workspace read', async () => {
  let resume!: () => void
  const paths = new Promise<void>(resolve => { resume = resolve })
  const { view, form, writes } = await openDraft({ paths })
  fireEvent.click(form.getByRole('button', { name: '생성' }))
  fireEvent.click(form.getByRole('button', { name: '취소' }))
  resume()
  await waitFor(() => expect(resourceCache.peek('work:workspace-precondition')?.kind).toBe('value'))
  expect(writes).toHaveLength(0)
  expect(pendingCreation()).toBeNull()
  expect(view.queryByLabelText('제목')).toBeNull()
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
