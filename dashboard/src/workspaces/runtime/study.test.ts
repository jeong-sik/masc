// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { decodeLaneAddonAsksResponse } from '../../api/addon-asks'
import { addonAsks, readLaneAddonAsks } from './addon-asks-read'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observerConnected, resetObserverStateForTests, stopObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { resetAppearancePrefs, updateUserPrefs } from '../../lib/user-prefs'
import { html } from '../../lib/html'
import type { PictureId } from '../../lib/picture-names'
import { useDisplayedPicture, WorkspacePictureScope } from '../../lib/workspace-picture'
import { StudyHost } from '../../shell/study-host'
import { inboxPendingCount, resetShellStateForTests, shellToasts, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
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

function Workspace({ id }: { id: PictureId }) {
  useDisplayedPicture(id)
  return null
}
const studyInWorkspace = (id?: PictureId) => html`
  <${WorkspacePictureScope}>
    <${StudyHost} />
    ${id && html`<${Workspace} id=${id} />`}
  <//>`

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
    resetAppearancePrefs()
    stopObserverStream()
    resetObserverStateForTests()
    bumpSessionEpoch()
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
  })

  it('opens the offered scope and keeps the current answer while reading the book', async () => {
    const quote = '![원문](https://example.invalid/private) <img src="private">'
    const first = { question_id: 'q1', topic: '시점', summary: '판단한 시점을 보존합니다.', quotes: [quote] }
    const next = { question_id: 'q2', topic: '복습', summary: '놓친 내용을 다시 살펴봅니다.', quotes: ['이전 기록을 쓴다.'] }
    const third = { ...first, question_id: 'q3', summary: '수정 시점도 따로 남깁니다.' }
    open = [{ ...quiz, study_notes: [first, next, third] }]
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: /시험 범위와 노트 보기/ }))
    const panel = within(await view.findByRole('dialog'))
    const book = () => panel.getByRole('region', { name: '주제별 정리 노트' })
    const chapter = (summary: string) => within(book()).getByText(summary).closest('details')
    expect(chapter(first.summary)?.open).toBe(true)
    expect(chapter(third.summary)).toBe(chapter(first.summary))
    expect(chapter(next.summary)?.open).toBe(false)
    expect(book().querySelector('img, a')).toBeNull()
    expect(book().textContent).toContain(quote)
    fireEvent.click(panel.getByRole('button', { name: '계획' }))
    fireEvent.click(panel.getByRole('button', { name: /다음 문제/ }))
    expect(chapter(next.summary)?.open).toBe(true)
    expect(chapter(first.summary)?.open).toBe(false)
    const text = panel.getByRole<HTMLTextAreaElement>('textbox')
    fireEvent.input(text, { target: { value: '작성 중' } })
    fireEvent.click(panel.getByRole('button', { name: '노트 닫기' }))
    expect(panel.queryByRole('region', { name: '주제별 정리 노트' })).toBeNull()
    fireEvent.click(panel.getByRole('button', { name: '노트 열기' }))
    expect(panel.getByRole('textbox')).toBe(text)
    expect(text.value).toBe('작성 중')
    fireEvent.click(panel.getByRole('button', { name: '이전' }))
    expect(panel.getByRole('button', { name: '계획', pressed: true })).toBeTruthy()
    expect(sent).toEqual([])
    expect(reads).toBe(0)
  })

  it('cannot offer a book with unbound notes or private grading fields', () => {
    const notes = quiz.questions.map(({ question_id }) => ({ question_id, topic: '근거', summary: '요약', quotes: ['본문'] }))
    for (const study_notes of [notes.slice(1), [...notes].reverse(),
      [{ ...notes[0], key: ['a'] }, ...notes.slice(1)], [{ ...notes[0], quotes: [] }, ...notes.slice(1)]]) {
      expect(() => decodeLaneAddonAsksResponse({ asks: [{ ...quiz, study_notes }] })).toThrow()
    }
  })

  it('announces a new round without taking focus, resumes a draft and follows a late grade', async () => {
    open = []
    updateUserPrefs({ theme: 'cult' })
    const { notice, close } = studyEvents()
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const view = render(html`<${StudyHost}><input aria-label="진행 중인 작업" /><//>`)
      await waitFor(() => expect(addonAsks.value.kind).toBe('value'))
      const count = inboxPendingCount.value
      const outside = view.getByLabelText('진행 중인 작업')
      outside.focus()
      // The installation has a saved question while its worker is starting.
      open = [{ ...quiz, study: undefined }]
      const changedAsks = { dataset: 'dashboard_observation', topic: 'installation_asks' } as const
      await notice(changedAsks)
      await view.findByRole('button', { name: '답하기' })
      expect(view.container.querySelector('.study-guide')).toBeNull()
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
      expect(view.container.querySelector('.study-guide[data-pose=invite]')?.getAttribute('aria-hidden')).toBe('true')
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
      fireEvent.click(view.getByRole('button', { name: '오답 복습 0' }))
      outside.focus()
      graded = true
      await notice({ dataset: 'lane_addons', instance_id: 'live-7' })
      await view.findByRole('progressbar', { name: '이번 복습' })
      expect(document.activeElement).toBe(outside)
      fireEvent.click(view.getByRole('button', { name: '이번 풀이' }))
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
      const readsBeforeLayout = reads
      fireEvent.click(resumed.getByRole('button', { name: '사이드바에 고정' }))
      fireEvent.click(resumed.getByRole('button', { name: '집중 모드' }))
      fireEvent.click(resumed.getByRole('button', { name: '작업 화면으로 돌아가기' }))
      expect(view.container.querySelector('blockquote')).toBe(quote)
      expect(reads).toBe(readsBeforeLayout)
      const reference = view.container.querySelector('figcaption a')
      if (!(reference instanceof HTMLAnchorElement)) throw new Error('Expected a link to the original')
      expect(reference.getAttribute('href')).toMatch(/^#\//)
      reference.addEventListener('click', event => event.preventDefault())
      fireEvent.click(reference)
      expect(view.container.querySelector('blockquote')).toBe(quote)
      fireEvent.click(view.getByRole('button', { name: '전체 기록' }))
      expect(view.getAllByRole('progressbar').map(p => p.getAttribute('max'))).toEqual(['5', '5', '5', '5'])
      expect(sent).toHaveLength(1)
    } finally {
      await close()
    }
  })

  it('keeps question navigation out of the editor and skips completed steps, including explicit skips', async () => {
    updateUserPrefs({ theme: 'btop' })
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
    const prompt = round.getByRole('group', { name: '선택한 이유를 설명하세요.' })
    const pose = () => prompt.querySelector('.study-guide')?.getAttribute('data-pose')
    expect(pose()).toBe('ask')
    expect(round.getByRole<HTMLButtonElement>('button', { name: /다음 문제/ }).disabled).toBe(true)
    fireEvent.click(round.getByRole('button', { name: '이 질문 건너뛰기' }))
    expect(navigation.getByRole('radio', { name: /2번 문제.*건너뜀/ })).toBe(second)
    expect(pose()).toBe('skip')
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

  it('keeps the landscape and guide out of other add-on questions', async () => {
    updateUserPrefs({ theme: 'ink' })
    open = [{ ...quiz, study: undefined }]
    const view = render(html`<${StudyHost} />`)
    fireEvent.click(await view.findByRole('button', { name: '답하기' }))
    const panel = await view.findByRole('dialog')
    expect(panel.getAttribute('aria-modal')).toBe('true')
    expect(within(panel).queryByRole('button', { name: '사이드바에 고정' })).toBeNull()
    expect(within(panel).getByRole('button', { name: '사실' })).toBeTruthy()
    expect(panel.querySelector('.study-landscape, .study-guide')).toBeNull()
  })

  it('keeps the same written answer, selection and working document through pinning, focus and a phone resize', async () => {
    open = [{ ...quiz, questions: [quiz.questions[1]] }]
    const view = render(html`<${StudyHost}><textarea aria-label="작업 메모" /><//>`)
    const note = view.getByRole('textbox', { name: '작업 메모' })
    if (!(note instanceof HTMLTextAreaElement)) throw new Error('Missing workspace note')
    fireEvent.click(await view.findByRole('button', { name: '나중에' }))
    fireEvent.click(view.getByRole('button', { name: '미룬 퀴즈 열기' }))
    const panel = await view.findByRole('dialog')
    const quizView = within(panel)
    const press = (name: string) => fireEvent.click(quizView.getByRole('button', { name }))
    const text = quizView.getByRole<HTMLTextAreaElement>('textbox')
    expect(panel.hasAttribute('aria-modal')).toBe(false)
    fireEvent.input(text, { target: { value: '기억과 작업을 연결' } })
    press('사이드바에 고정')
    note.focus()
    fireEvent.input(note, { target: { value: '회의 메모' } })
    expect(fireEvent.keyDown(note, { key: 'Escape' })).toBe(true)
    expect(document.activeElement).toBe(note)
    text.focus()
    text.setSelectionRange(2, 5)
    press('집중 모드')
    expect(panel.getAttribute('aria-modal')).toBe('true')
    expect(document.body.style.overflow).toBe('hidden')
    press('작업 화면으로 돌아가기')
    expect(document.body.style.overflow).toBe('')
    expect(quizView.getByRole('button', { name: '고정 해제', pressed: true })).toBeTruthy()
    act(() => { viewportWidth.value = 320 })
    expect(panel.getAttribute('aria-modal')).toBe('true')
    press('퀴즈 크게 보기')
    expect(quizView.getByRole('button', { name: '퀴즈 줄이기', expanded: true })).toBeTruthy()
    act(() => { viewportWidth.value = 1250 })
    expect(panel.hasAttribute('aria-modal')).toBe(false)
    expect(document.activeElement).toBe(text)
    expect([text.selectionStart, text.selectionEnd]).toEqual([2, 5])
    expect(quizView.getByRole('textbox')).toBe(text)
    expect(view.getByLabelText('작업 메모')).toBe(note)
    expect(note.value).toBe('회의 메모')
    expect(fireEvent.keyDown(text, { key: 'Escape', isComposing: true })).toBe(true)
    expect(studyWindow.value?.kind).toBe('question')
    fireEvent.keyDown(text, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    const resume = view.getByRole('button', { name: '이어 풀기' })
    expect(document.activeElement).toBe(resume)
    fireEvent.click(resume)
    const reopened = within(await view.findByRole('dialog'))
    expect(reopened.getByRole<HTMLTextAreaElement>('textbox').value).toBe('기억과 작업을 연결')
    expect(reads).toBe(0)
    expect(sent).toEqual([])
  })

  it('does not take typing focus when the submitted answer is recorded in the drawer', async () => {
    open = [{ ...quiz, questions: [quiz.questions[1]] }]
    let finish!: () => void
    record = () => new Promise<Response>(resolve => {
      finish = () => {
        open = []
        resolve(json({ recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 1 }))
      }
    })
    const view = render(html`<${StudyHost}><input aria-label="작업" /><//>`)
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const dialog = within(await view.findByRole('dialog'))
    fireEvent.input(dialog.getByRole('textbox'), { target: { value: '작성한 답' } })
    const submit = dialog.getByRole('button', { name: '제출하고 풀이 보기' })
    fireEvent.click(submit)
    fireEvent.click(dialog.getByRole('button', { name: '사이드바에 고정' }))
    fireEvent.click(submit)
    const outside = view.getByLabelText('작업')
    outside.focus()
    await act(async () => finish())
    await dialog.findByRole('region', { name: '풀이와 복습' })
    expect(document.activeElement).toBe(outside)
    expect(sent).toHaveLength(1)
  })

  it('sends only the typed alternative after switching from a choice, closing and editing again', async () => {
    updateUserPrefs({ theme: 'cult' })
    open = [{ ...quiz, questions: [quiz.questions[0]] }]
    record = () => {
      open = []
      return json({ recorded: true, declaration_id: quiz.declaration_id, ask_id: quiz.ask_id, answer_count: 1 })
    }
    const view = render(studyInWorkspace())
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const round = within(await view.findByRole('dialog'))
    const group = round.getByRole('group', { name: '무엇을 기록할까요?' })
    const guide = () => group.querySelector('.study-guide')
    expect(guide()?.getAttribute('data-picture')).toBe('cult')
    expect(guide()?.getAttribute('data-pose')).toBe('ask')
    fireEvent.click(round.getByRole('button', { name: '사실' }))
    expect(guide()?.getAttribute('data-pose')).toBe('answer')
    fireEvent.click(round.getByRole('button', { name: '보기 대신 직접 입력' }))
    const field = round.getByRole('textbox')
    expect(document.activeElement).toBe(field)
    fireEvent.input(field, { target: { value: '직접 쓴 초안' } })
    if (!(field instanceof HTMLTextAreaElement)) throw new Error('expected an editable answer')
    field.setSelectionRange(1, 3)
    for (const theme of ['ink', 'dark', 'glass'] as const) {
      act(() => { updateUserPrefs({ theme }) })
      expect(guide()?.getAttribute('data-picture') ?? null).toBe(theme === 'dark' ? null : theme)
      expect(document.activeElement).toBe(field)
      expect([field.selectionStart, field.selectionEnd]).toEqual([1, 3])
    }
    const landscape = () => view.container.querySelector('.study-landscape')?.getAttribute('data-illustration')
    view.rerender(studyInWorkspace('metro'))
    expect(guide()?.getAttribute('data-picture')).toBe('metro')
    expect(landscape()).toBe('metro')
    act(() => { updateUserPrefs({ theme: 'dark', contrast: 'high' }) })
    expect(guide()).toBeNull()
    expect(landscape()).toBeUndefined()
    view.rerender(studyInWorkspace('btop'))
    expect(guide()).toBeNull()
    expect(round.getByRole('group', { name: '무엇을 기록할까요?' })).toBe(group)
    expect(document.activeElement).toBe(field)
    act(() => { updateUserPrefs({ contrast: 'normal', reduceMotion: 'on' }) })
    expect(guide()?.getAttribute('data-pose')).toBe('answer')
    expect(guide()?.getAttribute('data-picture')).toBe('btop')
    expect(landscape()).toBe('btop')
    act(() => { updateUserPrefs({ theme: 'dusk' }) })
    expect(landscape()).toBe('btop')
    view.rerender(studyInWorkspace())
    expect(landscape()).toBe('dusk')
    expect(guide()?.getAttribute('data-picture')).toBe('dusk')
    expect(document.activeElement).toBe(field)
    expect([field.value, field.selectionStart, field.selectionEnd]).toEqual(['직접 쓴 초안', 1, 3])
    expect(reads).toBe(0)
    expect(sent).toEqual([])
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
    updateUserPrefs({ theme: 'glass' })
    const owner = makeSignedInSession({ accountId: 'first' })
    authSession.value = owner
    function AccountScreen() {
      const session = authSession.value
      const inChat = session.kind === 'signed_in' && session.accountId === owner.accountId
      return studyInWorkspace(inChat ? 'ink' : undefined)
    }
    const view = render(html`<${AccountScreen} />`)
    fireEvent.click(await view.findByRole('button', { name: '나중에' }))
    expect(view.getByText('다른 설치')).toBeTruthy()
    act(() => openQuestion(decoded))
    const round = within(await view.findByRole('dialog'))
    fireEvent.click(round.getByRole('button', { name: '계획' }))
    expect(progressOf(decoded).draft.size).toBe(1)
    expect(view.container.querySelector('.study-landscape')?.getAttribute('data-illustration')).toBe('ink')
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }); bumpSessionEpoch() })
    expect(progressOf(decoded).draft.size).toBe(0)
    expect(studyWindow.value).toBeNull()
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.container.querySelector('.study-guide')).toBeNull()
    open = [quiz]
    act(() => { authSession.value = makeSignedInSession({ accountId: 'second' }); bumpSessionEpoch() })
    fireEvent.click(await view.findByRole('button', { name: '바로 풀기' }))
    const next = await view.findByRole('dialog')
    expect(next.querySelector('.study-landscape')?.getAttribute('data-illustration')).toBe('glass')
    expect(within(next).getByRole('button', { name: '계획', pressed: false })).toBeTruthy()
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
