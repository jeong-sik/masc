import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { HarnessCorrections } from './harness-corrections'

const first = 'a'.repeat(64)
const second = 'b'.repeat(64)

const recorded = (change: Record<string, unknown> = {}) => Response.json({
  ok: true, state: 'recorded', notes_hash: first, verdict: 'reject',
  shares_submitted_note: false, follow_up: 'completed', ...change,
})

function judgment(notesHash: string, taskId: string, decision: 'APPROVE' | 'REJECT' | null = null, sharesSubmittedNote = false) {
  return {
    verdict: {
      notesHash, taskId, taskTitle: '로그 확인', agentName: 'haru', evaluatorRuntime: 'judge',
      timestamp: 1770000000, decision: 'REJECT', reason: `${taskId}의 근거가 부족합니다.`,
    },
    latestReadableLabel: decision && { decision, timestamp: 1770000001, sharesSubmittedNote },
  }
}

const original = judgment(first, 'task-one', 'APPROVE')
const other = judgment(second, 'task-two')
function history(recent = [original, other], unreadableRecordCount = 0) {
  return Response.json({ data: { harnessCorrections: { recent, unreadableRecordCount } } })
}

function preview(submittedNote: string | null) {
  return Response.json({ data: { harnessCorrections: { submittedNote } } })
}

const shareName = '이 글을 다음 심사 예시에 함께 보내기'

function pending() {
  let resolve!: (response: Response) => void
  const promise = new Promise<Response>(done => { resolve = done })
  return { promise, resolve }
}

function serve(...responses: (Response | Promise<Response>)[]) {
  const read = vi.fn<(init?: RequestInit) => void>()
  const notes = vi.fn<(variables: unknown, init?: RequestInit) => void>()
  const write = vi.fn<(body: unknown) => void>()
  const principal = { kind: 'human', id: makeSignedInSession().accountId }
  const whoami = vi.fn(() => Response.json({ principal, role: 'admin' }))
  const fetch = vi.fn<typeof globalThis.fetch>(async (input, init) => {
    if (String(input).endsWith('/api/v1/auth/whoami')) return whoami()
    const operation = parseGraphqlRequest(input, init)
    if (operation?.op === 'HarnessCorrectionsQuery') {
      read(init)
    } else if (operation?.op === 'HarnessSubmissionQuery') {
      notes(operation.vars, init)
    } else if (String(input).endsWith('/api/v1/dashboard/harness-label') && init?.method === 'POST') {
      write(JSON.parse(String(init.body)))
    } else {
      throw new Error('unexpected request')
    }
    const response = responses.shift()
    if (!response) throw new Error('unexpected additional request')
    return response
  })
  vi.stubGlobal('fetch', fetch)
  return { read, notes, write, fetch, whoami, principal }
}

function button(name: string) {
  return screen.getByRole<HTMLButtonElement>('button', { name })
}

function trigger() {
  return html`<${HarnessCorrections} />`
}

function open() {
  render(trigger())
  fireEvent.click(button('모델 판정 바로잡기'))
}

async function draft() {
  fireEvent.click(await screen.findByRole('radio', { name: '반려' }))
  const reason = screen.getByRole<HTMLTextAreaElement>('textbox', { name: /판정 이유/ })
  fireEvent.input(reason, { target: { value: '  다시 확인함  ' } })
  return button('판정 기록')
}

describe('reviewing a model decision in Tasks', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it.each([
    makeSignedInSession({ role: 'worker' }), makePlayerSession(),
    makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' }),
  ])('keeps the admin action and request out of a restricted session %#', session => {
    const { fetch } = serve()
    authSession.value = session
    render(trigger())
    expect(screen.queryByRole('button')).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('requests only on open, switches submissions and sends the human verdict itself once', async () => {
    const save = pending()
    const { read, write, fetch } = serve(history(), save.promise, history([judgment(second, 'task-two', 'REJECT'), original]))
    render(trigger())
    expect(fetch).not.toHaveBeenCalled()
    fireEvent.click(button('모델 판정 바로잡기'))
    expect(await screen.findByText(/관리자 판정 · 승인/)).toBeTruthy()
    expect(screen.getByText('task-one의 근거가 부족합니다.')).toBeTruthy()
    expect(button('판정 기록').disabled).toBe(true)
    const reason = screen.getByRole<HTMLTextAreaElement>('textbox')
    fireEvent.input(reason, { target: { value: '다른 제출의 이유' } })
    fireEvent.click(screen.getByRole('radio', { name: '승인' }))
    fireEvent.change(screen.getByRole('combobox'), { target: { value: second } })
    expect(screen.getByText('task-two의 근거가 부족합니다.')).toBeTruthy()
    expect(screen.getByText(/최근 1,000줄에 읽을 수 있는 판정 없음/)).toBeTruthy()
    expect(reason.value).toBe('')
    expect(screen.queryByRole('radio', { checked: true })).toBeNull()
    fireEvent.click(screen.getByRole('radio', { name: '반려' }))
    fireEvent.input(reason, { target: { value: '   ' } })
    expect(button('판정 기록').disabled).toBe(true)
    fireEvent.input(reason, { target: { value: '  실행 결과 없음  ' } })
    const form = button('판정 기록').form!
    act(() => { fireEvent.submit(form); fireEvent.submit(form) })
    await waitFor(() => expect(write).toHaveBeenCalledTimes(1))
    expect(write).toHaveBeenCalledWith({ notes_hash: second, verdict: 'reject', reason: '실행 결과 없음' })
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(screen.getByRole('dialog')).toBeTruthy()
    save.resolve(recorded({ notes_hash: second }))
    expect(await screen.findByText(/다시 읽은 판정과 일치/)).toBeTruthy()
    expect(screen.getByText(/관리자 판정 · 반려/)).toBeTruthy()
    expect(button('판정 기록').disabled).toBe(true)
    expect(read.mock.calls.map(([init]) => init?.cache)).toEqual(['no-store', 'no-store'])
    expect(fetch).toHaveBeenCalledTimes(3)
  })

  it.each([
    { notes_hash: second }, { verdict: 'approve' }, { shares_submitted_note: true },
    { ok: false }, { error: 'not recorded' }, { state: 'pending' }, { follow_up: null },
  ])('preserves the draft on a conflicting write result %j', async patch => {
    const { read, write } = serve(history(), recorded(patch), history())
    open()
    fireEvent.click(await draft())
    expect(await screen.findByText(/저장 결과를 확인할 수 없습니다/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: '판정 기록' })).toBeNull()
    expect(read).toHaveBeenCalledTimes(1)
    fireEvent.click(button('판정 다시 읽기'))
    const restored = await screen.findByRole<HTMLTextAreaElement>('textbox')
    expect(restored.value).toBe('  다시 확인함  ')
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('reports a committed label even if the follow-up failed', async () => {
    const { read, write } = serve(history(), recorded({ follow_up: 'unconfirmed' }), history())
    open()
    fireEvent.click(await draft())
    expect(await screen.findByText(/판정을 기록했습니다.*후속 처리 결과/)).toBeTruthy()
    await waitFor(() => expect(read).toHaveBeenCalledTimes(2))
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('loads a single preview on demand, shares the exact text and lets the next label withdraw it', async () => {
    const text = '자료 수집 완료.\n표 이름은 "새벽"입니다. '
    const withNote = judgment(first, 'task-one', 'REJECT', true)
    const { notes, write } = serve(history(), preview(text), recorded({ shares_submitted_note: true }), history([withNote]),
      recorded(), history([judgment(first, 'task-one', 'REJECT')]))
    open()
    const save = await draft()
    expect(notes).not.toHaveBeenCalled()
    fireEvent.click(button('제출문 확인'))
    const share = await screen.findByRole<HTMLInputElement>('checkbox', { name: shareName })
    expect(share.checked).toBe(false)
    expect(notes).toHaveBeenCalledWith({ key: first }, expect.objectContaining({ cache: 'no-store' }))
    expect(document.querySelector('blockquote')?.textContent).toBe(text)
    fireEvent.click(share)
    fireEvent.click(save)
    expect(await screen.findByText(/이전 판정은 제출문을 공유/)).toBeTruthy()
    expect(write).toHaveBeenCalledWith({ notes_hash: first, verdict: 'reject', reason: '다시 확인함', shared_note: text })
    expect(screen.queryByRole('checkbox')).toBeNull()
    fireEvent.click(await draft())
    await waitFor(() => expect(write).toHaveBeenCalledTimes(2))
    expect(write).toHaveBeenLastCalledWith({ notes_hash: first, verdict: 'reject', reason: '다시 확인함' })
    expect(await screen.findByText(/다시 읽은 판정과 일치/)).toBeTruthy()
    expect(screen.queryByText(/이전 판정은 제출문을 공유/)).toBeNull()
    expect(notes).toHaveBeenCalledTimes(1)
  })

  it.each([false, true])('forgets a checked quote on collapse even if reopened (%s)', async reopen => {
    const text = '내용이 같은 제출문'
    const { write } = serve(history(), preview(text), ...(reopen ? [preview(text)] : []),
      recorded(), history())
    open()
    const save = await draft()
    const toggle = button('제출문 확인')
    toggle.focus()
    fireEvent.click(toggle)
    fireEvent.click(await screen.findByRole('checkbox', { name: shareName }))
    const collapse = button('선택 해제하고 접기')
    collapse.focus()
    fireEvent.click(collapse)
    expect(document.activeElement).toBe(button('제출문 확인'))
    expect(screen.queryByText(text)).toBeNull()
    if (reopen) {
      fireEvent.click(button('제출문 확인'))
      expect((await screen.findByRole<HTMLInputElement>('checkbox', { name: shareName })).checked).toBe(false)
    }
    fireEvent.click(save)
    await waitFor(() => expect(write).toHaveBeenCalledTimes(1))
    expect(write).toHaveBeenCalledWith({ notes_hash: first, verdict: 'reject', reason: '다시 확인함' })
  })

  it('drops a delayed preview and a checked quotation when the submission changes', async () => {
    const late = pending()
    const { notes, write } = serve(history(), late.promise, preview('두 번째 글'), recorded(), history())
    open()
    await draft()
    fireEvent.click(button('제출문 확인'))
    await waitFor(() => expect(notes).toHaveBeenCalledTimes(1))
    expect(button('판정 기록').disabled).toBe(true)
    fireEvent.change(screen.getByRole('combobox'), { target: { value: second } })
    fireEvent.click(button('제출문 확인'))
    fireEvent.click(await screen.findByRole('checkbox', { name: shareName }))
    await act(async () => { late.resolve(preview('첫 번째 글')) })
    expect(screen.queryByText('첫 번째 글')).toBeNull()
    expect(screen.getByText('두 번째 글')).toBeTruthy()
    expect(notes.mock.calls.map(([key]) => key)).toEqual([{ key: first }, { key: second }])
    fireEvent.change(screen.getByRole('combobox'), { target: { value: first } })
    expect(screen.queryByRole('checkbox')).toBeNull()
    fireEvent.click(await draft())
    await waitFor(() => expect(write).toHaveBeenCalledTimes(1))
    expect(write).toHaveBeenCalledWith({ notes_hash: first, verdict: 'reject', reason: '다시 확인함' })
    await screen.findByText(/최근에 읽은 판정은 다릅니다/)
  })

  it('refuses stale quotes, preserves the private draft and requires a fresh selection', async () => {
    const { write } = serve(history(), preview('확인한 제출문'), Response.json({}, { status: 409 }), history())
    open()
    const save = await draft()
    fireEvent.click(button('제출문 확인'))
    fireEvent.click(await screen.findByRole('checkbox'))
    fireEvent.click(save)
    await screen.findByText(/선택한 글과 제출문이 일치하지 않아/)
    expect(screen.queryByText('확인한 제출문')).toBeNull()
    expect(screen.queryByRole('button', { name: '판정 기록' })).toBeNull()
    fireEvent.click(button('판정 다시 읽기'))
    expect((await screen.findByRole<HTMLTextAreaElement>('textbox')).value).toBe('  다시 확인함  ')
    expect(screen.queryByRole('checkbox')).toBeNull()
    expect(button('판정 기록').disabled).toBe(true)
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('distinguishes a failed read from no note and still records a decision on its own', async () => {
    const { write } = serve(history(), Response.json({ errors: [{ message: 'source missing' }] }),
      preview(null), recorded(), history())
    open()
    const save = await draft()
    fireEvent.click(button('제출문 확인'))
    fireEvent.click(await screen.findByRole('button', { name: '제출문 다시 읽기' }))
    await screen.findByText(/읽을 수 있는 제출 노트가 없습니다/)
    expect(screen.queryByRole('checkbox')).toBeNull()
    fireEvent.click(save)
    await screen.findByText(/최근에 읽은 판정은 다릅니다/)
    expect(write).toHaveBeenCalledWith({ notes_hash: first, verdict: 'reject', reason: '다시 확인함' })
  })

  it('does not treat a matching verdict as a matching sharing choice', async () => {
    serve(history(), preview('선택한 글'), recorded({ shares_submitted_note: true }), history([judgment(first, 'task-one', 'REJECT')]))
    open()
    const save = await draft()
    fireEvent.click(button('제출문 확인'))
    fireEvent.click(await screen.findByRole('checkbox'))
    fireEvent.click(save)
    expect(await screen.findByText(/제출문 공유 선택은 다릅니다/)).toBeTruthy()
  })

  it('removes the judgment and draft when the preview loses access', async () => {
    const { write } = serve(history(), Response.json({}, { status: 403 }))
    open()
    await draft()
    fireEvent.click(button('제출문 확인'))
    expect((await screen.findByRole('alert')).textContent).toContain('관리자 권한')
    expect(screen.queryByRole('textbox')).toBeNull()
    expect(screen.queryByText('task-one의 근거가 부족합니다.')).toBeNull()
    expect(write).not.toHaveBeenCalled()
  })

  it('warns when some records are unreadable, even if all recent verdicts are gone', async () => {
    const { write } = serve(history([], 3))
    open()
    expect((await screen.findByRole('alert')).textContent).toContain('3줄')
    expect(screen.getByText(/읽을 수 있는 모델 판정이 없습니다/)).toBeTruthy()
    expect(screen.queryByRole('radio')).toBeNull()
    expect(write).not.toHaveBeenCalled()
  })

  it('keeps an accepted label distinct from a failed read and a different latest label', async () => {
    const { write } = serve(history(), recorded(), Response.json({}, { status: 503 }), history())
    open()
    fireEvent.click(await draft())
    expect((await screen.findByRole('alert')).textContent).toContain('판정 폴더')
    expect(screen.getByText(/반려 판정을 기록했습니다/)).toBeTruthy()
    expect(screen.queryByRole('combobox')).toBeNull()
    fireEvent.click(button('판정 다시 읽기'))
    expect(await screen.findByText(/최근에 읽은 판정은 다릅니다/)).toBeTruthy()
    expect(screen.getByText(/관리자 판정 · 승인/)).toBeTruthy()
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('never transfers a saved correction to the next submission when the first leaves the window', async () => {
    const { write } = serve(history(), recorded(), history([other]))
    open()
    fireEvent.click(await draft())
    expect(await screen.findByText(/이 제출의 판정을 확인할 수 없습니다/)).toBeTruthy()
    expect(screen.queryByRole('radio')).toBeNull()
    fireEvent.change(screen.getByRole('combobox'), { target: { value: second } })
    expect(screen.getByText('task-two의 근거가 부족합니다.')).toBeTruthy()
    expect(button('판정 기록').disabled).toBe(true)
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('keeps the draft after a refused save and never reposts an uncertain one', async () => {
    const { write } = serve(history(), Response.json({}, { status: 400 }), Response.json({}), history([other, original]))
    open()
    fireEvent.click(await draft())
    expect((await screen.findByRole('alert')).textContent).toContain('거절')
    expect(screen.getByRole<HTMLTextAreaElement>('textbox').value).toBe('  다시 확인함  ')
    fireEvent.click(button('판정 기록'))
    expect(await screen.findByText(/저장 결과를 확인할 수 없습니다/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: '판정 기록' })).toBeNull()
    fireEvent.click(button('판정 다시 읽기'))
    const restored = await screen.findByRole<HTMLTextAreaElement>('textbox')
    expect(restored.value).toBe('  다시 확인함  ')
    expect(screen.getByText('task-one의 근거가 부족합니다.')).toBeTruthy()
    expect(button('판정 기록').disabled).toBe(true)
    expect(write).toHaveBeenCalledTimes(2)
  })

  it('hides the draft and the private decision if the write loses access', async () => {
    serve(history(), Response.json({}, { status: 403 }))
    open()
    fireEvent.click(await draft())
    expect((await screen.findByRole('alert')).textContent).toContain('관리자 권한')
    expect(screen.queryByRole('textbox')).toBeNull()
    expect(screen.queryByText('task-one의 근거가 부족합니다.')).toBeNull()
  })

  it('retains only confirmation when access is lost after an accepted write', async () => {
    const { write, whoami } = serve(history(), recorded(), Response.json({}, { status: 403 }))
    open()
    fireEvent.click(await draft())
    const notice = await screen.findByRole('alert')
    expect(notice.textContent).toContain('저장은 완료')
    expect(notice.textContent).toContain('관리자 권한')
    const panel = screen.getByRole('dialog')
    expect(panel.textContent).not.toContain('반려')
    expect(panel.textContent).not.toContain('task-one')
    expect(panel.querySelector('textarea')).toBeNull()
    await waitFor(() => expect(whoami).toHaveBeenCalledTimes(1))
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('withdraws the entire dialog on a confirmed role change after a saved correction', async () => {
    const { principal, whoami, write } = serve(history(), recorded(), Response.json({}, { status: 403 }))
    whoami.mockReturnValueOnce(Response.json({ principal, role: 'worker' }))
    open()
    fireEvent.click(await draft())
    await waitFor(() => expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' }))
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(screen.queryByRole('button', { name: '모델 판정 바로잡기' })).toBeNull()
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('lets the operator check a change without replacing an open draft or posting it', async () => {
    const frames = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
      frames.add(listener)
      return () => { frames.delete(listener) }
    })
    const { read, write } = serve(history(), history([other, judgment(first, 'task-one', 'REJECT')]))
    open()
    await draft()
    const notice = (dataset: string) => act(() => {
      const data = { type: 'workspace_dataset_changed', dataset }
      for (const listener of frames) listener({ data, raw: '', event: 'message', id: null })
    })
    notice('backlog')
    expect(screen.queryByText('판정 다시 읽기')).toBeNull()
    notice('harness_verdicts')
    expect(read).toHaveBeenCalledTimes(1)
    expect(button('판정 기록').disabled).toBe(false)
    fireEvent.click(button('판정 다시 읽기'))
    await screen.findByText(/관리자 판정 · 반려/)
    expect(screen.getByRole<HTMLTextAreaElement>('textbox').value).toBe('  다시 확인함  ')
    expect(button('판정 기록').disabled).toBe(true)
    expect(write).not.toHaveBeenCalled()
    fireEvent.click(button('닫기'))
    expect(frames.size).toBe(0)
  })

  it('discards the old read on close and on account change', async () => {
    const firstRead = pending()
    const { read } = serve(firstRead.promise, history([other]))
    open()
    await waitFor(() => expect(read).toHaveBeenCalledTimes(1))
    fireEvent.click(button('닫기'))
    await waitFor(() => expect(read.mock.calls[0]?.[0]?.signal?.aborted).toBe(true))
    fireEvent.click(button('모델 판정 바로잡기'))
    await screen.findByText('task-two의 근거가 부족합니다.')
    await act(async () => { firstRead.resolve(history()) })
    expect(screen.queryByText('task-one의 근거가 부족합니다.')).toBeNull()
    act(() => { bumpSessionEpoch() })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(screen.queryByText('task-two의 근거가 부족합니다.')).toBeNull()
  })

  it('does not start a read in the next workspace after a delayed save', async () => {
    const delayed = pending()
    const { read, write } = serve(history(), delayed.promise)
    open()
    fireEvent.click(await draft())
    await waitFor(() => expect(write).toHaveBeenCalledTimes(1))
    act(() => { bumpSessionEpoch() })
    await act(async () => { delayed.resolve(recorded()) })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(read).toHaveBeenCalledTimes(1)
  })
})
