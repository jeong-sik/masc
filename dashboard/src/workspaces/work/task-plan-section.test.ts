import { act, cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { renderInShell } from '../../test-support/relay-shell'
import { TaskPlanSection } from './task-plan-section'

const TASK = 'task-7'
const PREVIOUS = '이전 판'
const LATEST = '최신 판 읽기'
const RETRY = '다시 시도'

function answer(runPlan: object, location: 'TaskInspectionArchive' | 'TaskInspectionBacklog' = 'TaskInspectionBacklog') {
  return Response.json({ data: { taskInspection: { __typename: location, taskId: TASK, runPlan } } })
}

function saved(revision: string, plan: string) {
  return {
    __typename: 'TaskPlanRevision', taskId: TASK, revision, plan,
    updatedAt: '2026-11-08T14:25:26Z',
    previousRevision: revision === '0' ? null : String(BigInt(revision) - 1n),
  }
}

function draw(...answers: (Response | Promise<Response>)[]) {
  const requests: ReturnType<typeof parseGraphqlRequest>[] = []
  const options: (RequestInit | undefined)[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    requests.push(parseGraphqlRequest(input, init))
    options.push(init)
    const response = answers.shift()
    if (!response) throw new Error('unexpected read')
    return response
  }))
  const { container } = renderInShell(html`<${TaskPlanSection} taskId=${TASK} />`)
  const section = within(container).getByLabelText<HTMLDetailsElement>('작업 계획')
  return {
    section, requests, options,
    toggle: () => act(() => { section.open = !section.open }),
    click: (name: string) => fireEvent.click(within(section).getByRole('button', { name })),
    body: () => section.querySelector('pre')?.textContent,
    alert: () => within(section).getByRole('alert'),
  }
}

describe('Task plan', () => {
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

  it('reads on demand, follows the exact archive revision and refreshes without storing the text', async () => {
    const original = '  first step\n<img src="x">\n\n'
    const page = draw(
      answer(saved('9007199254740994', 'recent'), 'TaskInspectionArchive'),
      answer(saved('9007199254740993', original), 'TaskInspectionArchive'),
      answer(saved('9007199254740995', 'published later'), 'TaskInspectionArchive'),
    )
    expect(page.requests).toEqual([])
    page.toggle()
    await waitFor(() => expect(page.body()).toBe('recent'))
    page.click(PREVIOUS)
    await waitFor(() => expect(page.body()).toBe(original))
    expect(page.section.querySelector('img')).toBeNull()
    page.click(LATEST)
    await waitFor(() => expect(page.body()).toBe('published later'))
    expect(page.requests).toEqual([null, '9007199254740993', null].map(revision => ({
      op: 'TaskPlanSectionQuery', vars: { taskId: TASK, revision },
    })))
    expect(page.options.map(init => init?.cache)).toEqual(['no-store', 'no-store', 'no-store'])
  })

  it('distinguishes an unstarted run from the saved blank first revision', async () => {
    const page = draw(answer({ __typename: 'TaskPlanNotStarted', taskId: TASK }), answer(saved('0', '')))
    page.toggle()
    await waitFor(() => expect(page.section.textContent).toContain('아직 저장한 계획이 없습니다.'))
    page.click(LATEST)
    await waitFor(() => expect(page.section.textContent).toContain('이 판의 본문은 비어 있습니다.'))
    expect(page.section.textContent).toContain('0판')
    expect(within(page.section).queryByRole('button', { name: PREVIOUS })).toBeNull()
  })

  it('clears failed reads and retries the requested revision without falling back to a different one', async () => {
    const page = draw(
      answer(saved('2', 'second')),
      answer({ __typename: 'TaskPlanUnavailable', taskId: TASK, reason: 'REVISION_NOT_FOUND' }),
      answer(saved('2', 'wrong revision')),
      answer(saved('1', 'first')),
    )
    page.toggle()
    await waitFor(() => expect(page.body()).toBe('second'))
    page.click(PREVIOUS)
    await waitFor(() => expect(page.alert().textContent).toContain('요청한 판이 없습니다.'))
    expect(page.body()).toBeUndefined()
    page.click(RETRY)
    await waitFor(() => expect(page.alert().textContent).toContain('요청한 작업과 판'))
    expect(page.body()).toBeUndefined()
    page.click(RETRY)
    await waitFor(() => expect(page.body()).toBe('first'))
    expect(page.requests.map(r => r?.vars.revision)).toEqual([null, '1', '1', '1'])
  })

  it.each([
    { ...saved('2', 'wrong task'), taskId: 'task-8' },
    { ...saved('2', 'wrong predecessor'), previousRevision: '0' },
    { ...saved('2', 'broken number'), revision: '2.0' },
    { __typename: 'TaskPlanUnavailable', taskId: TASK, reason: 'UNREADABLE' },
  ])('does not display mismatched or unreadable plans: %o', async row => {
    const page = draw(answer(row))
    page.toggle()
    await waitFor(() => expect(page.alert()).toBeDefined())
    expect(page.body()).toBeUndefined()
    expect(page.section.textContent).not.toContain('아직 저장한 계획이 없습니다.')
  })

  it('aborts on close and discards a late response after reopening', async () => {
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const page = draw(pending, answer(saved('2', 'new text')), answer(saved('3', 'later text')))
    page.toggle()
    await waitFor(() => expect(page.requests).toHaveLength(1))
    page.toggle()
    expect(page.options[0]?.signal?.aborted).toBe(true)
    page.toggle()
    await waitFor(() => expect(page.body()).toBe('new text'))
    await act(async () => {
      finish(answer(saved('1', 'late text')))
      await pending
    })
    expect(page.body()).toBe('new text')
    page.toggle()
    expect(page.body()).toBeUndefined()
    page.toggle()
    await waitFor(() => expect(page.body()).toBe('later text'))
  })
})
