// @vitest-environment happy-dom
import { toolReceipt } from '../test-support/keeper-decision'
import { act, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../core/auth'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { h } from '../lib/html'
import { currentRoute, navigate, resetRouterForTests } from '../routes/router'
import { makeSignedInSession } from '../test-support/auth-session'
import { answerReceipt } from '../test-support/keeper-answer'
import { gqlKeeperAsk, gqlKeeperAsksListData, isKeeperAsksOpenRead } from '../test-support/gate-graphql'
import { renderInShell } from '../test-support/relay-shell'
import { routed } from '../test-support/routed-screen'
import { stillClock } from '../test-support/still-clock'
import { InboxTab } from '../workspaces/work/inbox-tab'
import { FastApprovalStrip } from './fast-approval-strip'
import {
  asksOnStage,
  pendingApprovals,
  pendingAsks,
  refreshPendingHitl,
  resetShellStateForTests,
  shellToasts,
  visibleInboxAsk,
} from './shell-state'

const SCREEN = '/observability/pulse'

const question = (over: Record<string, unknown> = {}) => ({
  questionId: 'q1',
  header: '배포',
  prompt: '지금 배포할까요?',
  mode: 'SINGLE',
  freeText: { hint: null },
  choices: [
    { choiceId: 'c1', label: '배포', description: null },
    { choiceId: 'c2', label: '보류', description: null },
  ],
  ...over,
})
const ask = (over: Record<string, unknown> = {}) => gqlKeeperAsk({ questions: [question()], pushedToOperator: null, ...over })
const secondAsk = ask({ askId: 'ask-2', keeperName: 'writer' })
const APPROVAL = {
  approvalId: 'ap-1', keeper: 'librarian', toolCallId: 'tc-1', tool: 'bash', args: '{}', question: 'Run it?',
  because: '', askedAt: 1_700_000_000, timeoutSec: 300, workspaceId: 'default', pushedToOperator: null,
  viewerCanAnswer: true, revision: 'ap-1:1',
}
const CHOSE_FIRST = { question_id: 'q1', response: { kind: 'chose', choice_ids: ['c1'] } }

const json = (payload: unknown, status = 200) =>
  new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })

/** The server: the questions it holds open, whether it can read them, how often they were read, and what was posted. */
let asks: Record<string, unknown>[]
let readable: boolean
let reads: number
let posted: { readonly path: string; readonly body: Record<string, unknown> }[]
/** How it takes an answer. It records one unless a test says otherwise. */
let takeAnswer: () => Response | Promise<Response>

/** Reads the open questions the way the shell does. */
const readAsks = () => act(() => refreshPendingHitl(undefined, { sources: ['asks'] }))

async function show(...rows: Record<string, unknown>[]) {
  asks = rows
  await readAsks()
  render(h(FastApprovalStrip, {}))
}

const line = () => screen.queryByTestId('fast-approval-strip')
const form = () => screen.queryByRole('region', { name: /의 질문$/ })
const opener = () => screen.getByRole('button', { name: /Shift\+J$/ })
const button = (name: string, area: HTMLElement | null = line()) => within(area!).queryByRole('button', { name })
const press = (target: HTMLElement | null) => act(async () => { fireEvent.click(target!) })
const key = (target: Element | Window, init: KeyboardEventInit) => act(async () => { fireEvent.keyDown(target, init) })
const SHIFT_J = { key: 'J', code: 'KeyJ', shiftKey: true }
const inboxShows = (askId: string | null) =>
  act(() => { visibleInboxAsk.value = askId === null ? null : { askId, keeper: 'sangsu', epoch: sessionEpoch.peek() } })
const tones = () => shellToasts.value.map((toast) => toast.tone)

/** Keeps each answer on its way until the test gives the server's reply to it. */
function holdAnswers() {
  const waiting = new Map<unknown, (reply: Response) => void>()
  takeAnswer = () => new Promise((resolve) => { waiting.set(posted.at(-1)!.body.ask_id, resolve) })
  return {
    record: (askId: string) => act(async () => {
      asks = asks.filter((row) => row.askId !== askId)
      waiting.get(askId)!(json(answerReceipt(posted.find(post => post.body.ask_id === askId)?.body)))
    }),
    refuse: (askId: string) => act(async () => {
      waiting.get(askId)!(json({ ask_id: askId, state: 'keeper_shutting_down', recorded: false }, 503))
    }),
  }
}

async function openForm(): Promise<HTMLElement> {
  await press(opener())
  return screen.findByRole('region', { name: /의 질문$/ })
}

// The form is a file of its own, read here once so that no test waits for it.
beforeAll(async () => { await import('./ask-strip-panel') }, 60_000)

beforeEach(() => {
  resetAuthStateForTests()
  resetShellStateForTests()
  resetRelayEnvironmentForTest()
  resetRouterForTests(SCREEN)
  authSession.value = makeSignedInSession({ role: 'admin' })
  asks = []
  readable = true
  reads = 0
  posted = []
  takeAnswer = () => {
    const { ask_id } = posted.at(-1)!.body
    asks = asks.filter((row) => row.askId !== ask_id)
    return json(answerReceipt(posted.at(-1)!.body))
  }
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isKeeperAsksOpenRead(url)) {
      reads += 1
      return readable ? json({ data: gqlKeeperAsksListData(asks) }) : json({ error: 'unavailable' }, 503)
    }
    if (init?.method !== 'POST') return json({ error: 'not served here' }, 404)
    posted.push({ path: url, body: JSON.parse(String(init.body)) as Record<string, unknown> })
    return url.endsWith('/ask-answer') ? takeAnswer() : json(toolReceipt(posted.at(-1)!.body))
  }))
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resetAuthStateForTests()
  resetShellStateForTests()
})

describe('a question on the line under the top bar', () => {
  it('sends the marked choice on the second press, on the screen the operator is on', async () => {
    await show(ask(), secondAsk)
    expect(button('보내기')).toBeNull()
    await press(button('배포'))
    expect(button('배포')?.getAttribute('aria-pressed')).toBe('true')
    expect(posted).toEqual([])

    await press(button('보내기'))
    expect(posted).toEqual([{
      path: '/api/v1/keepers/ask-answer',
      body: { name: 'sangsu', ask_id: 'ask-1', answers: [CHOSE_FIRST] },
    }])
    expect(currentRoute.value.path).toBe(SCREEN)
    expect(shellToasts.value.map((toast) => toast.tone)).toEqual(['success'])
    // The next question has the line, with nothing marked for it.
    expect(line()?.textContent).toContain('writer')
    expect(button('보내기')).toBeNull()

    await press(button('보류'))
    await press(button('보내기'))
    expect(posted.at(-1)?.body).toMatchObject({ name: 'writer', ask_id: 'ask-2' })
    expect(line()).toBeNull()
  })

  it('leaves an answered question at once, also when the questions cannot be read again', async () => {
    await show(ask(), secondAsk)
    takeAnswer = () => {
      readable = false
      return json(answerReceipt(posted.at(-1)!.body))
    }
    await press(button('배포'))
    await press(button('보내기'))
    expect(line()?.textContent).toContain('writer')
  })

  it('shows what a choice commits to, and who hears the answer, before it is sent', async () => {
    await show(ask({
      returnsTo: 'SLACK_CONVERSATION',
      questions: [question({ choices: [{ choiceId: 'c1', label: '배포', description: '운영 서버를 바꿉니다' }] })],
    }))
    expect(line()?.textContent).not.toContain('운영 서버를 바꿉니다')
    await press(button('배포'))
    const told = document.getElementById(button('보내기')!.getAttribute('aria-describedby')!)
    expect(told?.textContent).toContain('운영 서버를 바꿉니다')
    expect(told?.textContent).toContain('Slack')
  })

  it('opens the whole question in place, and keeps what is put down while it is closed and on another screen', async () => {
    await show(ask({
      questions: [question({ mode: 'MULTI' }), question({ questionId: 'q2', header: '이유', prompt: '이유는요?', choices: [] })],
    }))
    const answerButton = opener()
    expect(button('배포')).toBeNull()
    expect(answerButton.getAttribute('aria-expanded')).toBe('false')
    let panel = await openForm()
    expect(opener()).toBe(answerButton)
    expect(answerButton.getAttribute('aria-expanded')).toBe('true')
    expect(answerButton.getAttribute('aria-controls')).toBe(panel.id)
    expect(document.activeElement).toBe(panel)
    await press(button('배포', panel))
    expect(button('보내기', panel)).toHaveProperty('disabled', true)
    fireEvent.input(within(panel).getAllByRole('textbox')[1]!, { target: { value: '준비됐습니다' } })

    await key(within(panel).getAllByRole('textbox')[1]!, { key: 'Escape' })
    expect(form()).toBeNull()
    expect(document.activeElement).toBe(answerButton)

    act(() => { navigate('/lanes') })
    await key(window, SHIFT_J)
    panel = form()!
    await press(button('보내기', panel))
    expect(posted.map((post) => post.body)).toEqual([{
      name: 'sangsu',
      ask_id: 'ask-1',
      answers: [CHOSE_FIRST, { question_id: 'q2', response: { kind: 'wrote', text: '준비됐습니다' } }],
    }])
    expect(currentRoute.value.path).toBe('/lanes')
    expect(line()).toBeNull()
  })

  it('closes the form on its button, and on Escape after a press elsewhere on the page', async () => {
    await show(ask())
    await openForm()
    await press(opener())
    expect(form()).toBeNull()
    expect(document.activeElement).toBe(opener())

    await openForm()
    opener().blur()
    await key(document.body, { key: 'Escape' })
    expect(form()).toBeNull()
  })

  it('moves the focus to the next question after an answer from the form', async () => {
    await show(ask(), secondAsk)
    const panel = await openForm()
    await press(button('배포', panel))
    button('보내기', panel)!.focus()
    await press(button('보내기', panel))
    expect(line()?.textContent).toContain('writer')
    expect(document.activeElement).toBe(opener())
  })

  it.each([
    ['the Keeper is shutting down', { status: 503, body: { ask_id: 'ask-1', state: 'keeper_shutting_down', recorded: false } }],
    ['the server cannot confirm the recording', { status: 500, body: { ask_id: 'ask-1', state: 'recording_unconfirmed', recorded: true } }],
    ['the receipt is for another question', { status: 200, body: { ask_id: 'ask-9', recorded: true } }],
    ['the server names no reason for a conflict', { status: 409, body: { error: 'conflict' } }],
    ['the server refuses the answer', { status: 400, body: { error: 'bad answer' } }],
    ['the connection is lost', null],
  ])('says so in the form, keeps the choice and reads the questions again when %s', async (_why, refusal) => {
    await show(ask())
    const record = takeAnswer
    takeAnswer = () => {
      if (refusal === null) throw new TypeError('connection lost')
      return json(refusal.body, refusal.status)
    }
    await press(button('배포'))
    const readsBefore = reads
    button('보내기')!.focus()
    await press(button('보내기'))
    await vi.waitFor(() => expect(form()).not.toBeNull())
    expect(within(form()!).getByRole('alert').textContent).not.toBe('')
    expect(document.activeElement).toBe(form())
    expect(shellToasts.value).toEqual([])
    expect(reads).toBeGreaterThan(readsBefore)

    // The same answer can be sent again from there.
    expect(button('배포', form())?.getAttribute('aria-pressed')).toBe('true')
    takeAnswer = record
    await press(button('보내기', form()))
    expect(posted.map((post) => post.body)).toEqual(Array(2).fill({ name: 'sangsu', ask_id: 'ask-1', answers: [CHOSE_FIRST] }))
    expect(line()).toBeNull()
  })

  it.each([
    ['answered', true],
    ['withdrawn', false],
  ])('says so in the form, keeps the choice and takes no other answer when the question was %s before', async (state, recorded) => {
    await show(ask(), secondAsk)
    takeAnswer = () => {
      asks = [secondAsk]
      return json({ ask_id: 'ask-1', state, recorded }, 409)
    }
    await press(button('배포'))
    const readsBefore = reads
    await press(button('보내기'))
    await vi.waitFor(() => expect(form()).not.toBeNull())
    expect(within(form()!).getByRole('alert').textContent).not.toBe('')
    expect(reads).toBeGreaterThan(readsBefore)
    expect(button('배포', form())).toMatchObject({ disabled: true })
    expect(button('배포', form())?.getAttribute('aria-pressed')).toBe('true')
    expect(button('보내기', form())).toMatchObject({ disabled: true })

    await press(opener())
    expect(line()?.textContent).toContain('writer')
  })

  it('keeps a half-written answer on screen when the question is answered elsewhere', async () => {
    await show(ask())
    const panel = await openForm()
    fireEvent.input(within(panel).getByRole('textbox'), { target: { value: '내일이 낫' } })
    asks = []
    await readAsks()
    expect(within(form()!).getByRole('textbox')).toMatchObject({ value: '내일이 낫', disabled: true })
    expect(within(form()!).getByRole('alert').textContent).not.toBe('')
    expect(button('보내기', form())).toMatchObject({ disabled: true })

    await press(opener())
    expect(line()).toBeNull()
  })

  it('drops the form and its answer when the session changes', async () => {
    await show(ask())
    await press(button('배포', await openForm()))
    act(() => { bumpSessionEpoch() })
    expect(form()).toBeNull()
    expect(button('배포')?.getAttribute('aria-pressed')).toBe('false')
  })

  it('leaves the next session alone when an answer of the session before comes back', async () => {
    await show(ask())
    let finish!: (reply: Response) => void
    takeAnswer = () => new Promise((resolve) => { finish = resolve })
    await press(button('배포'))
    await press(button('보내기'))
    expect(button('배포')).toMatchObject({ disabled: true })

    act(() => { bumpSessionEpoch() })
    expect(button('배포')).toMatchObject({ disabled: false })
    const readsBefore = reads
    await act(async () => { finish(json(answerReceipt(posted.at(-1)!.body))) })
    expect(pendingAsks.value).toHaveLength(1)
    expect(shellToasts.value).toEqual([])
    expect(form()).toBeNull()
    expect(reads).toBe(readsBefore)
  })

  it('shows a question this session may not answer without taking an answer, after one it may answer', async () => {
    const locked = ask({ viewerCanAnswer: false })
    await show(locked, secondAsk)
    expect(line()?.textContent).toContain('writer')

    asks = [locked]
    await readAsks()
    expect(button('배포')).toBeNull()
    const panel = await openForm()
    expect(panel.textContent).toContain('지금 배포할까요?')
    expect(button('배포', panel)).toMatchObject({ disabled: true })
    expect(button('보내기', panel)).toBeNull()
  })

  it('takes the current right to answer even when the form stayed open across a read', async () => {
    await show(ask())
    const panel = await openForm()
    await press(button('배포', panel))
    asks = [ask({ viewerCanAnswer: false })]
    await readAsks()
    expect(button('보내기', panel)).toBeNull()
    expect(button('배포', panel)).toMatchObject({ disabled: true })
    expect(posted).toEqual([])
  })

  it('leaves the question the Inbox shows to the Inbox, and keeps what was put down for it here', async () => {
    await show(ask(), secondAsk)
    const panel = await openForm()
    panel.blur()
    inboxShows('ask-1')
    expect(form()).toBeNull()
    expect(line()?.textContent).toContain('writer')

    inboxShows(null)
    expect(form()).toBeNull()
    await press(button('배포'))
    inboxShows('ask-1')
    expect(line()?.textContent).toContain('writer')
    inboxShows(null)
    expect(button('배포')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('keeps the open form when the Inbox moves to its question while the operator is in it', async () => {
    await show(ask(), secondAsk)
    const panel = await openForm()
    const box = within(panel).getByRole('textbox')
    box.focus()
    fireEvent.input(box, { target: { value: '내일이 낫' } })
    inboxShows('ask-1')
    expect(form()).toBe(panel)
    expect(box).toMatchObject({ value: '내일이 낫', disabled: false })
    expect(document.activeElement).toBe(box)

    // Once it is closed, the question is the Inbox's.
    await press(opener())
    expect(form()).toBeNull()
    expect(line()?.textContent).toContain('writer')
  })

  it.each([
    ['words', async (panel: HTMLElement) => { fireEvent.input(within(panel).getByRole('textbox'), { target: { value: '내일이 낫' } }) }],
    ['a skip', (panel: HTMLElement) => press(button('이 질문 건너뛰기', panel))],
  ])('sends %s from the form only, where they can be read', async (_what, putDown) => {
    await show(ask())
    expect(button('배포')).not.toBeNull()
    await putDown(await openForm())
    await press(opener())
    expect(form()).toBeNull()
    expect(button('배포')).toBeNull()
    expect(button('보내기')).toBeNull()

    await press(button('보내기', await openForm()))
    expect(posted).toHaveLength(1)
  })

  it('leaves the focus in the form of another question when an answer sent before is recorded', async () => {
    await show(ask(), secondAsk)
    const answers = holdAnswers()
    await press(button('배포'))
    await press(button('보내기'))
    inboxShows('ask-1')
    const panel = await openForm()
    const box = within(panel).getByRole('textbox')
    box.focus()

    await answers.record('ask-1')
    expect(tones()).toEqual(['success'])
    expect(form()).toBe(panel)
    expect(document.activeElement).toBe(box)
  })

  it('tells a refused answer also while the form of another question is open, and in its own form later', async () => {
    await show(ask(), secondAsk)
    const answers = holdAnswers()
    await press(button('배포'))
    await press(button('보내기'))
    inboxShows('ask-1')
    const panel = await openForm()

    await answers.refuse('ask-1')
    expect(tones()).toEqual(['error'])
    expect(form()).toBe(panel)
    expect(within(panel).queryByRole('alert')).toBeNull()

    await press(opener())
    inboxShows(null)
    expect(button('배포')?.getAttribute('aria-pressed')).toBe('true')
    expect(within(await openForm()).getByRole('alert').textContent).not.toBe('')
  })

  it('keeps two answers on their way apart', async () => {
    await show(ask(), secondAsk)
    const answers = holdAnswers()
    await press(button('배포'))
    await press(button('보내기'))
    inboxShows('ask-1')
    await press(button('보류'))
    await press(button('보내기'))

    // The Inbox has a form of its own for the refused question, so none opens here.
    await answers.refuse('ask-1')
    expect(tones()).toEqual(['error'])
    expect(form()).toBeNull()
    expect(line()?.textContent).toContain('writer')
    expect(button('보내기')).toMatchObject({ disabled: true })

    await answers.record('ask-2')
    expect(tones()).toEqual(['error', 'success'])
    inboxShows(null)
    expect(button('배포')).toMatchObject({ disabled: false })
    expect(within(await openForm()).getByRole('alert').textContent).not.toBe('')
  })

  it('sends one answer for a double press, also when an older mark waits on the next question', async () => {
    await show(ask(), secondAsk)
    inboxShows('ask-1')
    await press(button('보류'))
    inboxShows(null)
    await press(button('배포'))
    for (const detail of [1, 2]) await act(async () => { fireEvent.click(button('보내기')!, { detail }) })
    expect(posted.map((post) => post.body.ask_id)).toEqual(['ask-1'])
    expect(line()?.textContent).toContain('writer')
    expect(button('보류')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('keeps the focus on the line after an answer sent from it', async () => {
    await show(ask(), secondAsk)
    await press(button('배포'))
    button('보내기')!.focus()
    await press(button('보내기'))
    expect(line()?.textContent).toContain('writer')
    expect(document.activeElement).toBe(line())
  })

  it('leaves the focus where the operator went while the answer was on its way', async () => {
    await show(ask())
    const answers = holdAnswers()
    const elsewhere = document.body.appendChild(document.createElement('input'))
    await press(button('배포'))
    button('보내기')!.focus()
    await press(button('보내기'))
    elsewhere.focus()
    await answers.refuse('ask-1')
    expect(form()).not.toBeNull()
    expect(document.activeElement).toBe(elsewhere)
    elsewhere.remove()
  })

  it('goes on taking the answer while the session cannot be read', async () => {
    await show(ask())
    const box = within(await openForm()).getByRole('textbox')
    fireEvent.input(box, { target: { value: '내일이 낫' } })
    authSession.value = { kind: 'unavailable', reason: 'restarting' }
    await readAsks()
    expect(pendingAsks.value).toEqual([])
    expect(within(form()!).queryByRole('alert')).toBeNull()
    expect(box).toMatchObject({ value: '내일이 낫', disabled: false })
  })

  it('keeps the keys pressed in the form from the screen behind it', async () => {
    await show(ask())
    const panel = await openForm()
    const heard = vi.fn()
    window.addEventListener('keydown', heard)
    for (const pressed of ['ArrowDown', 'End', 'j', 'Enter']) await key(panel, { key: pressed })
    window.removeEventListener('keydown', heard)
    expect(heard).not.toHaveBeenCalled()

    await key(panel, SHIFT_J)
    expect(form()).toBeNull()
  })

  it('takes a held key for one press', async () => {
    await show(ask())
    await key(window, SHIFT_J)
    for (let repeats = 0; repeats < 3; repeats += 1) await key(form() ?? window, { ...SHIFT_J, repeat: true })
    expect(form()).not.toBeNull()
    expect(fireEvent.keyDown(opener(), { key: 'Enter', repeat: true })).toBe(false)
  })

  it('leaves an Escape pressed in the side drawer to the drawer', async () => {
    await show(ask())
    await openForm()
    const closeDrawer = vi.fn()
    render(h(QuickPeekDrawer, { open: true, mode: 'push', title: '알림', onClose: closeDrawer, children: null }))
    await key(screen.getByRole('button', { name: '닫기' }), { key: 'Escape' })
    expect(closeDrawer).toHaveBeenCalledTimes(1)
    expect(form()).not.toBeNull()
  })

  it('tells on the line that the Keeper wrote an explanation', async () => {
    await show(ask())
    const without = opener().textContent
    asks = [ask({ context: '심사는 목요일에 끝납니다.' })]
    await readAsks()
    expect(opener().textContent).not.toBe(without)
    expect((await openForm()).textContent).toContain('심사는 목요일에 끝납니다.')
  })

  it.each([
    ['another question follows', [question(), question({ questionId: 'q2' })]],
    ['more than one choice may be taken', [question({ mode: 'MULTI' })]],
  ])('keeps the choices for the form when %s', async (_why, questions) => {
    await show(ask({ questions }))
    expect(line()).not.toBeNull()
    expect(button('배포')).toBeNull()
  })

  it('sends nothing while one of the questions could not be read', async () => {
    await show(ask({ questions: [question(), question({ questionId: 'q2', mode: 'A_LATER_KIND' })] }))
    const panel = await openForm()
    await press(button('배포', panel))
    expect(button('보내기', panel)).toHaveProperty('disabled', true)
    expect(within(panel).getByRole('alert').textContent).toContain('읽지 못한 질문')
  })

  it('puts the choices in the form when they leave no room to read the question', async () => {
    vi.spyOn(HTMLElement.prototype, 'scrollWidth', 'get').mockReturnValue(900)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(120)
    await show(ask())
    expect(button('배포')).toBeNull()
    expect(button('배포', await openForm())).not.toBeNull()
  })

  it('gives the line to a tool approval over an open form, and no letter meant for the form decides it', async () => {
    await show(ask())
    const panel = await openForm()
    await press(button('배포', panel))
    const clock = stillClock()
    act(() => { pendingApprovals.value = [APPROVAL] })
    expect(line()?.textContent).toContain('bash')
    expect(form()).toBe(panel)
    clock.pass(1_000)

    await key(panel, { key: 'y', code: 'KeyY' })
    expect(posted).toEqual([])
    await key(document.body, { key: 'y', code: 'KeyY' })
    expect(posted).toEqual([{
      path: '/api/v1/keepers/tool-approval',
      body: { name: 'librarian', tool_call_id: 'tc-1', approval_id: 'ap-1', decision: 'approve' },
    }])
    // The question has the line again, with its form and its answer as they were.
    expect(pendingApprovals.value).toEqual([])
    expect(form()).toBe(panel)
    expect(button('배포', panel)?.getAttribute('aria-pressed')).toBe('true')
  })

  it.each(['choice', 'submit'])('does not approve a tool from the Inbox %s button', async (action) => {
    const askId = 'inbox-key-target'
    await show(ask({ askId }))
    const { container } = renderInShell(routed(InboxTab, { subroute: 'inbox', onNavigate: vi.fn(), onInspect: vi.fn() }))
    // Only one question is queued. Its badge and submit label vary by locale.
    const row = await within(container).findByRole('listitem')
    await press(within(row).getByRole('button'))
    expect(visibleInboxAsk.peek()?.askId).toBe(askId)
    const clock = stillClock()
    act(() => { pendingApprovals.value = [APPROVAL] })
    clock.pass(1_000)
    const answer = container.querySelector<HTMLElement>(`[data-request-id="${askId}"]`)
    if (!answer) throw new Error('The selected question has no answer action')
    const target = action === 'choice'
      ? within(container).getByRole('button', { name: question().choices[0]!.label })
      : within(answer).getByRole('button')
    await key(target, { key: 'y', code: 'KeyY' })
    expect(posted).toEqual([])
    await key(document.body, { key: 'y', code: 'KeyY' })
    expect(posted).toEqual([{
      path: '/api/v1/keepers/tool-approval',
      body: { name: APPROVAL.keeper, tool_call_id: APPROVAL.toolCallId, approval_id: APPROVAL.approvalId, decision: 'approve' },
    }])
  })

  it('leaves the questions to a look that shows them, keeps the approvals, and has all back when the look is gone', async () => {
    const lookShows = (epoch: number | null) => act(() => { asksOnStage.value = epoch === null ? null : { epoch } })
    await show(ask())
    await press(button('배포', await openForm()))
    await lookShows(sessionEpoch.peek())
    expect(line()).toBeNull()
    expect(form()).toBeNull()
    await key(document.body, SHIFT_J)
    expect(form()).toBeNull()
    expect(currentRoute.value.path).toBe(SCREEN)

    const approval = {
      approvalId: 'ap-1', keeper: 'librarian', toolCallId: 'tc-1', tool: 'bash', args: '{}', question: 'Run it?',
      because: '', askedAt: 1_700_000_000, timeoutSec: 300, workspaceId: 'default', pushedToOperator: null,
      viewerCanAnswer: true, revision: 'ap-1:1',
    }
    act(() => { pendingApprovals.value = [approval] })
    expect(line()?.textContent).toContain('bash')
    expect(form()).toBeNull()
    act(() => { pendingApprovals.value = [] })

    await lookShows(sessionEpoch.peek() - 1)
    expect(form()).not.toBeNull()
    await lookShows(null)
    expect(button('배포', form())?.getAttribute('aria-pressed')).toBe('true')
    expect(posted).toEqual([])
  })

  it('tells a refused answer in a toast when a look has come meanwhile', async () => {
    const answers = holdAnswers()
    await show(ask())
    await press(button('배포'))
    await press(button('보내기'))
    await act(() => { asksOnStage.value = { epoch: sessionEpoch.peek() } })
    await answers.refuse('ask-1')
    expect(line()).toBeNull()
    expect(tones()).toEqual(['error'])
  })
})
