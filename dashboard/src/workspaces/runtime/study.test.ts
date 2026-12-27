// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { decodeLaneAddonAsksResponse } from '../../api/addon-asks'
import { addonAsks, readLaneAddonAsks } from './addon-asks-read'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observerConnected, resetObserverStateForTests, stopObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { StudyHost } from '../../shell/study-host'
import { inboxPendingCount, resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlScheduledAutomationPageData } from '../../test-support/gate-graphql'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { SCHEDULE_CREATE_TOOL_PATH } from './addon-schedules-card'
import { StudyControl, studyInstallation } from './study-control'
import type { LaneAddonInstanceRow } from './types'
import { loadStudy } from './study-results'
import { address, rows, studyEvents } from './study.test-fixture'
import { openQuestion, progressOf, studyWindow } from './study-session'

const base = { mode: 'single', free_text: { allowed: true } }
const quiz = {
  declaration_id: 'study-a', title: '설계 퀴즈', ask_id: 's01-ask', asked_at: 100, context: null, study: address,
  questions: [
    { ...base, question_id: 'q1', header: '기록', prompt: '무엇을 기록할까요?', mode: 'multi',
      choices: [{ choice_id: 'a', label: '사실', description: null }, { choice_id: 'b', label: '계획', description: null }] },
    { ...base, question_id: 'q2', header: '이유', prompt: '선택한 이유를 설명하세요.', choices: [] },
    { ...base, question_id: 'q3', header: '복습', prompt: '어떤 자료를 볼까요?', choices: [] },
  ],
}
const decoded = decodeLaneAddonAsksResponse({ asks: [quiz] }).asks[0]!

const instance = { instance_id: address.instance_id, runtime_presence: 'live', configuration: { id: quiz.declaration_id }, stopping: false }
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value),
  { status, headers: { 'content-type': 'application/json' } })

describe('an operator in another workspace tab', () => {
  const originalFetch = globalThis.fetch
  let open: readonly unknown[]
  const resolvePath = '/api/v1/lane-addons/asks?declaration_id=study-a&ask_id=s01-ask'
  let resolved: unknown
  let sent: unknown[]
  let record: () => Response | Promise<Response>
  let graded: boolean
  let changed: boolean
  let reads: number
  let nextList: Promise<Response> | null

  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    open = [quiz]
    resolved = { declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, study: null, resolution: null }
    sent = []
    reads = 0
    nextList = null
    changed = false
    graded = false
    record = () => {
      open = []
      return json({ recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 3, told: null })
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input)
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'ScheduledAutomationPageQuery') return json({ data: gqlScheduledAutomationPageData([], {
        activeOnlySelector: false, payloadTargetSelector: gql.vars.payloadTarget,
      }) })
      if (path === SCHEDULE_CREATE_TOOL_PATH) {
        sent.push(JSON.parse(String(init?.body)))
        return json({ ok: true, data: { schedule_id: 'first' } })
      }
      if (path === '/api/v1/lane-addons/ask-answer') {
        sent.push(JSON.parse(String(init?.body)))
        return record()
      }
      if (path === '/api/v1/lane-addons/asks') return nextList ?? json({ asks: open })
      if (path === resolvePath) return json(resolved)
      if (path === '/api/v1/lane-addons?instance_id=live-7') {
        reads++
        return json({ instances: [changed ? { ...instance, configuration: { id: 'other' } } : instance], rows: graded ? rows : [] })
      }
      return json({}, 404)
    }) as typeof fetch
  })
  afterEach(() => {
    cleanup()
    stopObserverStream()
    resetObserverStateForTests()
    bumpSessionEpoch()
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
  })

  it('announces a new round without taking focus, resumes a draft and follows a late grade', async () => {
    open = []
    const { notice, close } = studyEvents()
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const view = render(html`<input aria-label="진행 중인 작업" /><${StudyHost} />`)
      await waitFor(() => expect(addonAsks.value.kind).toBe('value'))
      const count = inboxPendingCount.value
      const outside = view.getByLabelText('진행 중인 작업')
      outside.focus()
      // The installation has a saved question while its worker is starting.
      open = [{ ...quiz, study: undefined }]
      const changedAsks = { dataset: 'dashboard_observation', topic: 'installation_asks' } as const
      await notice(changedAsks)
      await view.findByRole('button', { name: '답하기' })
      let finish!: (response: Response) => void
      nextList = new Promise<Response>(resolve => { finish = resolve })
      await notice(changedAsks)
      const checking = await view.findByRole('button', { name: '질문 확인 중…' })
      expect(checking instanceof HTMLButtonElement && checking.disabled).toBe(true)
      fireEvent.click(checking)
      expect(studyWindow.peek()).toBeNull()
      open = [quiz]
      nextList = null
      await act(async () => { finish(json({ asks: open })) })
      const start = await view.findByRole('button', { name: '바로 풀기' })
      expect(document.activeElement).toBe(outside)
      expect(inboxPendingCount.value).toBe(count + 1)
      // A different installation posts a reading while this question waits.
      // The proposed answer must still be available without reopening the rack.
      const inboxReads = () => vi.mocked(globalThis.fetch).mock.calls.filter(([url]) => String(url) === '/api/v1/lane-addons/asks').length
      const before = inboxReads()
      await notice({ dataset: 'lane_addons', instance_id: 'other-worker' })
      expect(inboxReads()).toBe(before)
      expect(start.hasAttribute('disabled')).toBe(false)
      fireEvent.click(start)
      const round = within(await view.findByRole('dialog'))
      expect(reads).toBe(0)
      expect(round.queryByRole('button', { name: '제출하고 풀이 보기' })).toBeNull()
      fireEvent.click(round.getByRole('button', { name: '계획' }))
      fireEvent.click(round.getByRole('button', { name: '사실' }))
      fireEvent.click(round.getByRole('button', { name: /다음 문제/ }))
      fireEvent.input(round.getByRole('textbox'), { target: { value: ' facts, I think ' } })
      fireEvent.click(round.getByRole('button', { name: '나중에 계속' }))
      expect(sent).toEqual([])
      // Changes in who can see a question take effect even if nobody answered.
      open = []
      await notice({ dataset: 'lane_addon_declarations' })
      await waitFor(() => expect(inboxPendingCount.value).toBe(count))
      expect(view.queryByRole('button', { name: '이어 풀기' })).toBeNull()
      open = [quiz]
      await notice({ dataset: 'lane_addon_declarations' })
      fireEvent.click(await view.findByRole('button', { name: '이어 풀기' }))
      const resumed = within(await view.findByRole('dialog'))
      expect(resumed.getByRole<HTMLTextAreaElement>('textbox').value).toBe(' facts, I think ')
      fireEvent.click(resumed.getByRole('button', { name: /다음 문제/ }))
      fireEvent.click(resumed.getByRole('button', { name: '이 질문 건너뛰기' }))
      fireEvent.click(resumed.getByRole('button', { name: '제출하고 풀이 보기' }))
      await view.findByText(/이 회차의 풀이가 도착하면/)
      expect(view.getByRole('dialog').contains(document.activeElement)).toBe(true)
      expect(sent).toEqual([{ declaration_id: 'study-a', ask_id: 's01-ask', answers: [
        { question_id: 'q1', response: { kind: 'chose', choice_ids: ['a', 'b'] } },
        { question_id: 'q2', response: { kind: 'wrote', text: 'facts, I think' } },
        { question_id: 'q3', response: { kind: 'skipped' } },
      ] }])
      expect(inboxPendingCount.value).toBe(count)
      graded = true
      await notice({ dataset: 'lane_addons', instance_id: 'live-7' })
      const total = await view.findByText('누적 정답')
      expect(total.nextElementSibling?.textContent).toBe('2 / 5')
      expect(view.getByRole('status', { name: '이번 회차' }).textContent).toContain('1 / 2')
      expect(view.getByRole('status', { name: '이번 회차' }).textContent).toContain('무효 1')
      expect(view.getByText('Plans · Facts')).toBeTruthy()
      expect(view.getByText(/the quote is gone/)).toBeTruthy()
      fireEvent.click(view.getByRole('button', { name: /오답 복습/ }))
      expect(view.container.querySelector('blockquote')).toBeNull()
      fireEvent.click(view.getByRole('button', { name: '답과 근거 보기' }))
      const quote = view.container.querySelector('blockquote')
      expect(quote?.textContent).toBeTruthy()
      expect(view.container.querySelector('figcaption a')?.getAttribute('href')).toMatch(/^#\//)
      fireEvent.click(view.getByRole('button', { name: '전체 기록' }))
      expect(view.getAllByRole('progressbar').map(p => p.getAttribute('max'))).toEqual(['5', '5', '5', '5'])
      expect(sent).toHaveLength(1)
    } finally {
      await close()
    }
  })

  function studySource(): LaneAddonInstanceRow {
    return {
      ...instance, runtime_presence: 'live', configuration: { id: quiz.declaration_id, revision: 'v1' },
      package: { presentation: { study: address, description: null, readings: [] } },
      binding: { timezone: 'Asia/Seoul' }, addon_id: 'quiz', title: quiz.title, incarnation: 'worker-1',
      run_id: 'study', revision: 'v1', observation_seq: 1, rows_count: 0, action_schema: null, phase: { kind: 'attached' },
    }
  }

  it('copies only the plan chosen at opening and keeps it across a worker change', async () => {
    const source = studySource()
    const send = vi.fn()
    const onChanged = vi.fn()
    const controls = (instance: LaneAddonInstanceRow) => html`<${StudyControl}
      study=${studyInstallation(instance, quiz.declaration_id, [])} instance=${instance}
      send=${send} refresh=${vi.fn()} unavailable=${null} canAdmin onChanged=${onChanged} />`
    const view = render(controls(source))
    await view.findByTestId('addon-schedules-empty')
    const round = within(view.getByRole('region', { name: 'World 학습' }))
    fireEvent.click(round.getByRole('button', { name: '직접 설명하기' }))
    fireEvent.input(round.getByLabelText('문제 수'), { target: { value: '4' } })
    const hours = round.getByLabelText('처음 읽을 기간 (시간)')
    fireEvent.input(hours, { target: { value: '-1' } })
    const create = view.getByRole('button', { name: '출제 예약하기' })
    fireEvent.click(create)
    expect(view.queryByTestId('addon-schedule-form')).toBeNull()
    fireEvent.input(hours, { target: { value: '48' } })
    fireEvent.click(create)
    fireEvent.click(round.getByRole('button', { name: '오답 다시 풀기' }))
    fireEvent.input(round.getByLabelText('문제 수'), { target: { value: '2' } })
    view.rerender(controls({ ...source, incarnation: 'worker-2' }))
    const scheduled = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(scheduled.getByRole('button', { name: '직접 설명하기', pressed: true })).toBeTruthy()
    expect(scheduled.getByLabelText<HTMLInputElement>('문제 수').value).toBe('4')
    expect(scheduled.getByLabelText<HTMLInputElement>('처음 읽을 기간 (시간)').value).toBe('48')
    expect(sent).toEqual([])
    await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 등록' })))
    expect(onChanged).toHaveBeenCalledOnce()
    expect(sent).toEqual([expect.objectContaining({
      installation_id: quiz.declaration_id, recurrence_timezone: 'Asia/Seoul', recurrence_kind: 'cron',
      action: { kind: 'compose', mode: 'explain', questions: 4, initial_window_hours: 48 },
    })])
    fireEvent.click(view.getByRole('button', { name: '출제 예약하기' }))
    const review = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(review.queryByLabelText('처음 읽을 기간 (시간)')).toBeNull()
    expect(review.getByLabelText<HTMLInputElement>('문제 수').value).toBe('2')
    await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 등록' })))
    expect(sent[1]).toMatchObject({ action: { kind: 'compose', mode: 'review', questions: 2 } })
    expect(sent).toHaveLength(2)
    expect(send).not.toHaveBeenCalled()
  })

  it('drops unsaved question and schedule settings on account or installation change', async () => {
    const controls = (id: string) => {
      const source = { ...studySource(), configuration: { id, revision: 'v1' } }
      return html`<${StudyControl} study=${studyInstallation(source, id, [])} instance=${source} unavailable=${null}
        send=${vi.fn()} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`
    }
    const view = render(controls('first'))
    for (const change of ['installation', 'account']) {
      await view.findByTestId('addon-schedules-empty')
      fireEvent.click(view.getByRole('button', { name: '한 가지 고르기' }))
      fireEvent.click(view.getByRole('button', { name: '출제 예약하기' }))
      fireEvent.input(view.getByLabelText('예약 id'), { target: { value: 'private-draft' } })
      if (change === 'installation') view.rerender(controls('second'))
      else await act(async () => { bumpSessionEpoch() })
      expect(view.queryByTestId('addon-schedule-form')).toBeNull()
      expect(view.getByRole('button', { name: '섞어 풀기', pressed: true })).toBeTruthy()
      expect(sent).toEqual([])
    }
  })

  it('can request a review without reading records while the initial window needs correction', async () => {
    const source = studySource()
    const study = studyInstallation(source, quiz.declaration_id, [])
    const send = vi.fn(async (action: Record<string, unknown>) => ({
      kind: 'accepted', requestId: 'retry-misses', receipt: {
        action, state: 'confirmed', instance_id: source.instance_id, incarnation: source.incarnation,
        request_id: 'retry-misses', result: { review: 'empty' },
      },
    } as const))
    const view = render(html`<${StudyControl} study=${study} instance=${source} unavailable=${null} send=${send} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`)
    fireEvent.input(view.getByLabelText('처음 읽을 기간 (시간)'), { target: { value: '-1' } })
    fireEvent.click(view.getByRole('button', { name: '지금 출제' }))
    expect(send).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '놓친 문제 다시 받기' }))
    await view.findByText('지금 다시 낼 수 있는 문제가 없습니다.')
    expect(send).toHaveBeenCalledExactlyOnceWith({ kind: 'compose', mode: 'review', questions: 3 })
    fireEvent.click(view.getByRole('button', { name: '오답 다시 풀기' }))
    expect(view.queryByRole('button', { name: '지금 출제' })).toBeNull()
    fireEvent.input(view.getByLabelText('문제 수'), { target: { value: '0' } })
    fireEvent.click(view.getByRole('button', { name: '놓친 문제 다시 받기' }))
    expect(send).toHaveBeenCalledTimes(1)
  })

  it.each(['outcome_unknown', 'unconfirmed'])('leaves %s visible without resending or locking a future command', async (state) => {
    const source = studySource()
    const study = studyInstallation(source, quiz.declaration_id, [])
    expect(study?.kind).toBe('study')
    const send = vi.fn(async (action: Record<string, unknown>) => {
      if (state === 'unconfirmed') return { kind: 'unconfirmed', requestId: 'lost' } as const
      return { kind: 'accepted', requestId: 'lost', receipt: {
        action, state, instance_id: source.instance_id, incarnation: source.incarnation, request_id: 'lost',
      } } as const
    })
    const view = render(html`<${StudyControl} study=${study} instance=${source} unavailable=${null} send=${send} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`)
    const newRound = within(view.container).getByRole<HTMLButtonElement>('button', { name: '지금 출제' })
    fireEvent.click(newRound)
    const prepare = await view.findByRole('button', { name: /새 회차 준비/ })
    expect(newRound.disabled).toBe(true)
    expect(send).toHaveBeenCalledTimes(1)
    fireEvent.click(prepare)
    expect(view.getByText('lost')).toBeTruthy()
    expect(newRound.disabled).toBe(false)
    expect(send).toHaveBeenCalledTimes(1)
  })

  it('keeps question navigation out of the editor and skips completed steps, including explicit skips', async () => {
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    const navigation = within(round.getByRole('radiogroup', { name: '문제 이동' }))
    const first = navigation.getByRole('radio', { name: '1번 문제' })
    first.focus()
    fireEvent.keyDown(first, { key: 'ArrowRight' })
    const second = navigation.getByRole('radio', { name: '2번 문제' })
    expect(document.activeElement).toBe(second)
    const answer = round.getByRole('textbox')
    answer.focus()
    fireEvent.input(answer, { target: { value: '   ' } })
    fireEvent.keyDown(answer, { key: 'ArrowRight' })
    expect(navigation.getByRole('radio', { checked: true })).toBe(second)
    expect(navigation.getByRole('radio', { name: '2번 문제' })).toBe(second)
    expect(round.getByRole<HTMLButtonElement>('button', { name: /다음 문제/ }).disabled).toBe(true)
    fireEvent.click(round.getByRole('button', { name: '이 질문 건너뛰기' }))
    expect(navigation.getByRole('radio', { name: /2번 문제.*건너뜀/ })).toBe(second)
    second.focus()
    fireEvent.keyDown(second, { key: 'Home' })
    fireEvent.click(round.getByRole('button', { name: '계획' }))
    fireEvent.click(round.getByRole('button', { name: /다음 문제/ }))
    expect(navigation.getByRole('radio', { name: '3번 문제', checked: true })).toBeTruthy()
    expect(progressOf(decoded).draft.get('q2')?.isSkipped).toBe(true)
    fireEvent.click(second)
    fireEvent.click(round.getByRole('button', { name: '건너뛰기 선택됨' }))
    expect(round.getByRole<HTMLTextAreaElement>('textbox').value).toBe('   ')
    expect(round.queryByRole('button', { name: '제출하고 풀이 보기' })).toBeNull()
    expect(sent).toHaveLength(0)
  })

  it('sends only the typed alternative after switching from a choice, closing and editing again', async () => {
    open = [{ ...quiz, questions: [quiz.questions[0]] }]
    record = () => {
      open = []
      return json({ recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 1 })
    }
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    fireEvent.click(round.getByRole('button', { name: '사실' }))
    fireEvent.click(round.getByRole('button', { name: '보기 대신 직접 입력' }))
    const field = round.getByRole('textbox')
    expect(document.activeElement).toBe(field)
    fireEvent.input(field, { target: { value: '직접 쓴 초안' } })
    expect(progressOf(decoded).draft.get('q1')?.choiceIds).toEqual([])
    fireEvent.click(round.getByRole('button', { name: '나중에 계속' }))
    fireEvent.click(await view.findByRole('button', { name: '이어 풀기' }))
    const resumed = within(await view.findByRole('dialog'))
    const editor = resumed.getByRole<HTMLTextAreaElement>('textbox')
    expect(editor.value).toBe('직접 쓴 초안')
    fireEvent.input(editor, { target: { value: '' } })
    expect(resumed.getByRole('textbox')).toBe(editor)
    expect(resumed.queryByRole('button', { name: '제출하고 풀이 보기' })).toBeNull()
    fireEvent.input(editor, { target: { value: '수정한 답' } })
    fireEvent.click(resumed.getByRole('button', { name: '제출하고 풀이 보기' }))
    await view.findByText(/이 회차의 풀이가 도착하면/)
    expect(sent).toEqual([{ declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answers: [
      { question_id: 'q1', response: { kind: 'wrote', text: '수정한 답' } },
    ] }])
  })

  it('keeps a written answer editable during a list refresh and never submits to another installation', async () => {
    const question = { ...quiz, questions: [quiz.questions[1]] }
    open = [question]
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    const text = round.getByRole<HTMLTextAreaElement>('textbox')
    text.focus()
    const canLeave = () => window.dispatchEvent(new Event('beforeunload', { cancelable: true }))
    expect(canLeave()).toBe(true)
    fireEvent.input(text, { target: { value: '그' } })
    expect(canLeave()).toBe(false)
    fireEvent.input(text, { target: { value: '   ' } })
    expect(canLeave()).toBe(true)
    fireEvent.input(text, { target: { value: '그' } })
    const send = round.getByRole<HTMLButtonElement>('button', { name: '제출하고 풀이 보기' })
    let finish!: (response: Response) => void
    nextList = new Promise<Response>((resolve) => { finish = resolve })
    act(() => { void readLaneAddonAsks('manual') })
    expect(send.disabled).toBe(true)
    expect(text.disabled).toBe(false)
    expect(document.activeElement).toBe(text)
    fireEvent.input(text, { target: { value: '근거' } })
    const other = { ...question, declaration_id: 'second' }
    await act(async () => { finish(json({ asks: [other, question] })) })
    await waitFor(() => expect(send.disabled).toBe(false))
    expect(text.value).toBe('근거')
    expect(document.activeElement).toBe(text)
    nextList = null
    open = [other]
    await act(async () => { await readLaneAddonAsks('manual') })
    expect(text.readOnly).toBe(true)
    expect(canLeave()).toBe(true)
    expect(document.activeElement).toBe(text)
    expect(send.disabled).toBe(true)
    fireEvent.click(send)
    expect(sent).toEqual([])
  })

  it('acknowledges a recorded answer when the dialog was closed and another round is waiting', async () => {
    const other = { ...quiz, declaration_id: 'b', title: '다음 퀴즈' }
    open = [{ ...quiz, questions: [quiz.questions[1]] }, other]
    let finish!: () => void
    record = () => new Promise<Response>(resolve => {
      finish = () => {
        open = [other]
        resolve(json({ recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 1 }))
      }
    })
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const dialog = within(await view.findByRole('dialog'))
    fireEvent.input(dialog.getByRole('textbox'), { target: { value: '보낸 답' } })
    fireEvent.click(dialog.getByRole('button', { name: '제출하고 풀이 보기' }))
    fireEvent.click(dialog.getByRole('button', { name: '닫기' }))
    await waitFor(() => expect(sent).toHaveLength(1))
    await act(async () => { finish() })
    await view.findByText(other.title)
    expect(view.queryByRole('dialog')).toBeNull()
    expect(shellToasts.peek()).toContainEqual(expect.objectContaining({ tone: 'success', message: '답을 기록했습니다.' }))
    expect(sent).toHaveLength(1)
  })

  it('follows the new worker only when the same installation still owns the answered ask', async () => {
    const target = { address, declarationId: quiz.declaration_id, askId: quiz.ask_id, title: quiz.title }
    const current = { ...address, instance_id: 'live-8' }
    let resolution = 'open'
    let newReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      switch (String(input)) {
        case '/api/v1/lane-addons?instance_id=live-7':
          return json({ instances: [{ ...instance, runtime_presence: 'retained' }], rows })
        case resolvePath:
          return json({ declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, study: current, resolution: { state: resolution } })
        case '/api/v1/lane-addons?instance_id=live-8':
          newReads++
          return json({ instances: [{ ...instance, instance_id: current.instance_id }],
            rows: rows.map(row => ({ ...row, lane_id: row.lane_id.replace('live-7/', 'live-8/') })) })
        default: return json({}, 404)
      }
    }) as typeof fetch
    expect((await loadStudy(target, 'manual')).kind).toBe('failed')
    expect(newReads).toBe(0)
    resolution = 'answered'
    expect(await loadStudy(target, 'manual')).toMatchObject({ kind: 'value',
      data: { address: current, results: { measures: { score: { n: 2, d: 5 } } } } })
    expect(newReads).toBe(1)
  })

  it('defers only the named installation and drops private drafts at a session change', async () => {
    open = [quiz, { ...quiz, declaration_id: 'study-b', title: '다른 설치' }]
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '나중에' }))
    expect(view.getByText('다른 설치')).toBeTruthy()
    act(() => openQuestion(decoded))
    const round = within(await view.findByRole('dialog'))
    fireEvent.click(round.getByRole('button', { name: '계획' }))
    expect(progressOf(decoded).draft.size).toBe(1)
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }); bumpSessionEpoch() })
    expect(progressOf(decoded).draft.size).toBe(0)
    expect(studyWindow.value).toBeNull()
    expect(view.queryByRole('dialog')).toBeNull()
    expect(sent).toEqual([])
  })

  it.each(['answered', 'withdrawn', 'unobserved'])('checks a missing receipt against the exact %s question without replaying the POST', async state => {
    const one = { ...quiz, questions: [quiz.questions[1]] }
    open = [one]
    graded = true
    const answered = { declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, study: address, resolution: { state: 'answered' } }
    record = () => {
      open = []
      const other = { ...answered, declaration_id: 'other' }
      resolved = state === 'unobserved' ? other : { ...answered, resolution: { state } }
      return json({ message: 'response lost' }, 503)
    }
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    fireEvent.input(round.getByRole('textbox'), { target: { value: '내 답' } })
    fireEvent.click(round.getByRole('button', { name: '제출하고 풀이 보기' }))
    if (state !== 'answered') {
      await view.findByText(/확인할 수 있는 풀이가 없습니다/)
      expect(sent).toHaveLength(1)
      expect(reads).toBe(0)
      expect(progressOf(decoded).draft.size).toBe(1)
      if (state === 'withdrawn') return
      resolved = answered
      fireEvent.click(view.getByRole('button', { name: '저장된 풀이 확인' }))
    }
    await view.findByRole('status', { name: '이번 회차' })
    expect(sent).toHaveLength(1)
    expect(progressOf(decoded).draft.size).toBe(0)
  })

  it('keeps an unrecorded draft until the list recovers and the operator resubmits', async () => {
    open = [{ ...quiz, questions: [quiz.questions[1]] }]
    const ids = { declaration_id: quiz.declaration_id, ask_id: quiz.ask_id }
    record = () => {
      nextList = Promise.resolve(json({ message: 'question list unavailable' }, 500))
      resolved = { ...ids, study: null, resolution: { state: 'open' } }
      return json({ message: 'connection lost' }, 503)
    }
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const dialog = within(await view.findByRole('dialog'))
    const submit = () => dialog.getByRole<HTMLButtonElement>('button', { name: '제출하고 풀이 보기' })
    fireEvent.input(dialog.getByRole('textbox'), { target: { value: '기록 대기 중인 답' } })
    fireEvent.click(submit())
    await dialog.findByText(/아직 답이 기록되지 않았습니다/)
    expect(submit().disabled).toBe(true)
    expect(sent).toHaveLength(1)
    expect(reads).toBe(0)
    nextList = null
    fireEvent.click(dialog.getByRole('button', { name: '다시 읽기' }))
    await waitFor(() => expect(submit().disabled).toBe(false))
    expect(dialog.getByRole<HTMLTextAreaElement>('textbox').value).toBe('기록 대기 중인 답')
    expect(sent).toHaveLength(1)
    record = () => {
      open = []
      graded = true
      return json({ ...ids, recorded: true, answer_count: 1, told: null })
    }
    fireEvent.click(submit())
    await view.findByRole('status', { name: '이번 회차' })
    expect(sent).toHaveLength(2)
    expect(sent[1]).toEqual(sent[0])
    expect(progressOf(decoded).draft.size).toBe(0)
  })

  it('refuses an invitation that advertises both a stopped and a live worker', () => {
    const study = { state: 'waiting_for_worker', ...address }
    expect(() => decodeLaneAddonAsksResponse({ asks: [{ ...quiz, study }] })).toThrow()
  })

  it('rejects a package worker without a package or alongside a study address', () => {
    const row = { ...quiz, answer_instance_id: 'worker' }
    for (const invalid of [row, { ...row, study: undefined },
      { ...row, study: undefined, addon_id: 'lab', answer_instance_id: ' ' }]) {
      expect(() => decodeLaneAddonAsksResponse({ asks: [invalid] })).toThrow()
    }
  })

  it.each(['confirmed', 'lost'])('keeps the quiz open when its worker stops before submission and the reply is %s', async (reply) => {
    open = [{ ...quiz, questions: [quiz.questions[1]] }]
    const receipt = { declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, resolution: { state: 'answered' } }
    record = () => {
      open = []
      resolved = { ...receipt, study: null }
      if (reply === 'confirmed') return json({
        recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 1, told: null,
      })
      nextList = Promise.resolve(json({ message: 'another installation is unreadable' }, 500))
      return json({ message: 'connection lost' }, 503)
    }
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const dialog = within(await view.findByRole('dialog'))
    const input = dialog.getByRole<HTMLTextAreaElement>('textbox')
    fireEvent.input(input, { target: { value: '내 답' } })
    const state = reply === 'confirmed' ? 'disabled' : 'waiting_for_worker'
    const settingsUrl = '#/lanes/addons/study-a?view=settings'
    open = [{ ...quiz, study: { state }, questions: [quiz.questions[1]] }]
    await act(async () => { await readLaneAddonAsks('manual') })
    expect(input.value).toBe('내 답')
    const settings = dialog.queryByRole('link', { name: '연결과 설정' })
    if (state === 'disabled') {
      if (!settings) throw new Error('Missing link to the disabled installation')
      expect(settings.getAttribute('href')).toBe(settingsUrl)
      fireEvent.click(settings)
      expect(studyWindow.peek()).toBeNull()
      fireEvent.click(await view.findByRole('button', { name: '이어 풀기' }))
    } else expect(settings).toBeNull()
    const resumed = within(await view.findByRole('dialog'))
    expect(resumed.getByRole<HTMLTextAreaElement>('textbox').value).toBe('내 답')
    fireEvent.click(resumed.getByRole('button', { name: '제출하고 풀이 보기' }))
    await view.findByText(/답을 기록했습니다. 워커가 연결되면/)
    expect(view.getByRole('link', { name: '연결과 설정' }).getAttribute('href')).toBe(settingsUrl)
    expect(reads).toBe(0)
    expect(progressOf(decoded).draft.size).toBe(0)
    expect(view.queryByRole('button', { name: '제출하고 풀이 보기' })).toBeNull()
    resolved = { ...receipt, study: address }
    graded = true
    fireEvent.click(view.getByRole('button', { name: '다시 읽기' }))
    await view.findByRole('status', { name: '이번 회차' })
    expect(reads).toBe(1)
    expect(sent).toHaveLength(1)
  })

  it('keeps a refused draft, rejects a receipt for another installation, and refuses another installation’s grade', async () => {
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    for (let i = 0; i < quiz.questions.length; i++) {
      fireEvent.click(round.getByRole('button', { name: '이 질문 건너뛰기' }))
      if (i + 1 < quiz.questions.length) fireEvent.click(round.getByRole('button', { name: /다음 문제/ }))
    }
    const submit = () => round.getByRole<HTMLButtonElement>('button', { name: '제출하고 풀이 보기' })
    const save = record
    record = () => json({ message: 'unavailable' }, 503)
    fireEvent.click(submit())
    await round.findByRole('alert')
    await waitFor(() => expect(submit().disabled).toBe(false))
    expect(progressOf(decoded).draft.size).toBe(3)
    record = () => json({ recorded: true, declaration_id: 'other', ask_id: quiz.ask_id, answer_count: 3 })
    fireEvent.click(submit())
    await round.findByText(/이 질문에 기록됐는지/)
    expect(reads).toBe(0)
    record = save
    changed = true
    graded = true
    await waitFor(() => expect(submit().disabled).toBe(false))
    fireEvent.click(submit())
    await view.findByText(/설치가 바뀌었습니다/)
    expect(view.queryByText('누적 정답')).toBeNull()
    expect(sent).toHaveLength(3)
  })
})
