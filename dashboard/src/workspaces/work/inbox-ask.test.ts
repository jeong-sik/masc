import { act, cleanup, fireEvent, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { DEFAULT_POST_TIMEOUT_MS, WORK_READ_COALESCE_MS } from '../../config/constants'
import { rereadMountedViews, resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { h, html } from '../../lib/html'
import { inboxItemPath } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { FastApprovalStrip } from '../../shell/fast-approval-strip'
import { refreshPendingHitl, resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { answerReceipt } from '../../test-support/keeper-answer'
import {
  gqlDashboardGateData,
  gqlKeeperAsk,
  gqlKeeperAsksListData,
  isDashboardGateRead,
  isKeeperAsksOpenRead,
} from '../../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { renderInShell as render } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { stillClock } from '../../test-support/still-clock'
import { InboxTab } from './inbox-tab'

const question = (over: Record<string, unknown> = {}) => ({
  questionId: 'when',
  header: '배포',
  prompt: '언제 배포할까요?',
  mode: 'SINGLE',
  freeText: { hint: null },
  choices: [
    { choiceId: 'today', label: '오늘', description: null },
    { choiceId: 'later', label: '나중에', description: null },
  ],
  ...over,
})

const json = (payload: unknown, status = 200) =>
  new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })

/** The server: the questions it holds open, and the answers it was sent. */
let asks: Record<string, unknown>[]
let answered: unknown[]
/** What the server answers when it takes no answer. */
let refusal: (() => Promise<Response>) | null
let isListHeld: boolean
let releaseList: (() => void) | undefined
let clock: ReturnType<typeof stillClock>

const settle = () => act(async () => { for (let turn = 0; turn < 6; turn += 1) await new Promise((done) => setTimeout(done, 0)) })
const button = (name: string | RegExp, area: HTMLElement = document.body) => within(area).getByRole('button', { name })
const press = async (target: HTMLElement) => {
  // A button takes no press in the moment after its item came on screen.
  clock.pass(500)
  await act(async () => { fireEvent.click(target) })
  await settle()
}
const isPressed = (name: string, area?: HTMLElement) => button(name, area).getAttribute('aria-pressed')
const words = () => within(detail()).getAllByRole('textbox')
const write = (box: HTMLElement, value: string) => act(async () => { fireEvent.input(box, { target: { value } }) })
const detail = () => document.querySelector<HTMLElement>('.md-detail')!

async function openInbox(entityId?: string) {
  const view = render(html`<${RoutedScreen} screen=${InboxTab} entityId=${entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  await settle()
  return view
}

/** The line under the top bar, on a screen that is not the Inbox. */
async function openLine() {
  await act(() => refreshPendingHitl(undefined, { sources: ['asks'] }))
  return render(h(FastApprovalStrip, {}))
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  resetObserverStateForTests()
  resetShellStateForTests()
  resetRelayEnvironmentForTest()
  resetRouterForTests('/work/inbox')
  resourceCache.clearAll()
  clock = stillClock()
  asks = [gqlKeeperAsk({ questions: [question()] })]
  answered = []
  refusal = null
  isListHeld = false
  releaseList = undefined
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url === '/api/v1/keepers/ask-answer') {
      if (refusal) return refusal()
      const body = JSON.parse(String(init?.body)) as { name: string; ask_id: string; answers: unknown }
      answered.push(body.answers)
      asks = asks.filter((row) => row.askId !== body.ask_id || row.keeperName !== body.name)
      return json(answerReceipt(body))
    }
    if (isKeeperAsksOpenRead(url)) {
      const list = json({ data: gqlKeeperAsksListData(asks) })
      if (!isListHeld) return list
      return new Promise<Response>(resolve => { releaseList = () => resolve(list) })
    }
    if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData() })
    if (isDashboardGateRead(url)) return json({ data: gqlDashboardGateData() })
    return json({ goals: [] })
  }))
})

afterEach(() => {
  vi.useRealTimers()
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetShellStateForTests()
  resetAuthStateForTests()
})

describe('the answer to a Keeper\'s question', () => {
  it('looks beyond a cached empty list and leaves focus where the reader moved it', async () => {
    asks = []
    const first = await openInbox()
    first.unmount()
    const askId = 'just-arrived'
    asks = [gqlKeeperAsk({ askId, questions: [question()] })]
    resetRouterForTests(inboxItemPath('keeper_ask', askId))
    isListHeld = true
    await openInbox(askId)
    const elsewhere = document.body.appendChild(document.createElement('button'))
    try {
      fireEvent.pointerDown(elsewhere)
      elsewhere.focus()
      expect(releaseList).toBeDefined()
      await act(async () => { releaseList!() })
      await settle()
      expect(button('오늘', detail())).toBeTruthy()
      expect(document.activeElement).toBe(elsewhere)
    } finally {
      elsewhere.remove()
    }
  })

  it('rechecks a legacy address reached inside the Inbox before choosing its Keeper', async () => {
    const askId = 'same'
    asks = [gqlKeeperAsk({ askId, keeperName: 'studio', questions: [question()] })]
    const Screen = () => html`<${InboxTab} route=${currentRoute.value} entityId=${currentRoute.value.entityId}
      onNavigate=${navigate} onInspect=${vi.fn()} />`
    render(h(Screen, {}))
    await settle()
    expect(button('오늘', detail())).toBeTruthy()
    asks.push(gqlKeeperAsk({ askId, keeperName: 'sangsu', questions: [question()] }))
    isListHeld = true
    await act(async () => { navigate(inboxItemPath('keeper_ask', askId)) })
    await settle()
    expect(detail()?.querySelector('textarea')).toBeFalsy()
    expect(releaseList).toBeDefined()
    await act(async () => { releaseList!() })
    await settle()
    for (const name of ['studio', 'sangsu']) {
      expect(within(detail()).getByRole('link', { name }).getAttribute('href'))
        .toBe('#' + inboxItemPath('keeper_ask', askId, name))
    }
    expect(within(detail()).queryByRole('button', { name: /답변 제출/ })).toBeNull()
  })

  it('requires a Keeper on ambiguous links and keeps each draft and receipt with its own question', async () => {
    const askId = 'shared'
    const targets = ['studio', 'sangsu']
    asks = [
      ...targets.map(keeperName => gqlKeeperAsk({ keeperName, askId, questions: [question({ header: keeperName })] })),
      gqlKeeperAsk({ askId: 'third', questions: [question({ header: 'another question' })] }),
    ]
    resetRouterForTests(inboxItemPath('keeper_ask', askId))
    const legacy = await openInbox(askId)
    expect(legacy.getByRole('button', { name: /another question/ })).toBeTruthy()
    const choices = within(detail())
    expect(choices.queryByRole('button', { name: /답변 제출/ })).toBeNull()
    for (const keeper of targets) {
      expect(choices.getByRole('link', { name: keeper }).getAttribute('href'))
        .toBe('#' + inboxItemPath('keeper_ask', askId, keeper))
    }
    legacy.unmount()
    const linked = async (keeper: string) => {
      resetRouterForTests(inboxItemPath('keeper_ask', askId, keeper))
      return openInbox(askId)
    }
    const first = await linked('studio')
    await write(words()[0]!, 'only for studio')
    first.unmount()
    const second = await linked('sangsu')
    expect(words()[0]).toHaveProperty('value', '')
    await write(words()[0]!, 'only for sangsu')
    await press(button(/답변 제출/, detail()))
    expect(answered).toEqual([[{ question_id: 'when', response: { kind: 'wrote', text: 'only for sangsu' } }]])
    expect(asks.map(row => row.keeperName)).toEqual(['studio', 'sangsu'])
    second.unmount()
    await linked('studio')
    expect(words()[0]).toHaveProperty('value', 'only for studio')
    expect(detail().textContent).toContain('studio')
  })

  it('keeps an entirely unfamiliar question visible without allowing an empty submission', async () => {
    asks = [gqlKeeperAsk({ questions: [question({ mode: 'FUTURE_MODE' })] })]
    await openInbox()
    expect(within(detail()).getByRole('alert').textContent).toContain('읽지 못한 질문')
    const submit = button(/답변 제출/, detail())
    expect(submit).toHaveProperty('disabled', true)
    await press(submit)
    expect(answered).toEqual([])
  })

  it('is the same in the Inbox and on the line under the top bar, and is there when the Inbox opens again', async () => {
    const line = await openLine()
    await press(button('나중에'))
    line.unmount()

    const inbox = await openInbox()
    expect(isPressed('나중에', detail())).toBe('true')
    await write(words()[0]!, '금요일에요')
    inbox.unmount()

    await openInbox()
    expect(isPressed('나중에', detail())).toBe('true')
    expect(words()[0]).toMatchObject({ value: '금요일에요' })
  })

  it('is not asked for again in the Inbox once it was given on the line', async () => {
    const inbox = await openInbox()
    expect(words()).toHaveLength(1)
    inbox.unmount()
    const line = await openLine()
    await press(button('나중에'))
    await press(button('보내기'))
    line.unmount()
    // The Inbox has the list from before that, until it is read again.
    isListHeld = true
    await openInbox()
    expect(answered).toHaveLength(1)
    expect(document.querySelector('.wk-row-btn')).toBeNull()
    expect(document.querySelector('.md-detail textarea')).toBeNull()
  })

  it('stays under the caret when the question ends elsewhere', async () => {
    await openInbox()
    const [box] = words()
    box!.focus()
    await write(box!, '금요일에')
    asks = []
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    rereadMountedViews()
    await act(() => vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS))
    vi.useRealTimers()
    await settle()
    expect(detail().querySelector('[data-testid="inbox-over"]')).not.toBeNull()
    expect(document.activeElement).toBe(box)
    expect(box).toMatchObject({ value: '금요일에', readOnly: true, disabled: false })
  })

  it('is told in a toast when it was refused after the Inbox was closed', async () => {
    let refuse!: () => void
    refusal = () => new Promise((resolve) => { refuse = () => resolve(json({ error: 'not now' }, 400)) })
    const inbox = await openInbox()
    await press(button('오늘', detail()))
    await press(button(/답변 제출/, detail()))
    inbox.unmount()
    refuse()
    await settle()
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['error'])
  })

  it('is said to be on its way, and can be sent again when no answer to it comes', async () => {
    refusal = () => new Promise(() => {})
    await openInbox()
    await press(button('오늘', detail()))
    const status = () => document.querySelector('.wk-toolbar-end [role="status"]')
    expect(status()).toBeNull()
    clock.pass(500)
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    await act(async () => { fireEvent.click(button(/답변 제출/, detail())) })
    expect(status()).not.toBeNull()
    await act(() => vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS))
    vi.useRealTimers()
    await settle()
    expect(status()).toBeNull()
    expect(within(detail()).getByRole('alert')).toBeTruthy()

    refusal = null
    await press(button(/답변 제출/, detail()))
    expect(answered).toEqual([[{ question_id: 'when', response: { kind: 'chose', choice_ids: ['today'] } }]])
  })

  it('takes a choice and the words that go with it', async () => {
    await openInbox()
    await write(words()[0]!, '  금요일에요\n아침 9시 뒤로 ')
    await press(button('나중에', detail()))
    expect(words()[0]).toMatchObject({ value: '  금요일에요\n아침 9시 뒤로 ' })
    await press(button(/답변 제출/, detail()))
    expect(answered).toEqual([[
      { question_id: 'when', response: { kind: 'wrote', text: '나중에\n금요일에요\n아침 9시 뒤로' } },
    ]])
  })

  it('gives back what a skip set aside', async () => {
    await openInbox()
    await press(button('오늘', detail()))
    await write(words()[0]!, '점심 전에요')
    await press(button('이 질문 건너뛰기', detail()))
    expect(button('오늘', detail())).toMatchObject({ disabled: true })
    expect(words()[0]).toMatchObject({ disabled: true })

    await press(button('건너뛰기 선택됨', detail()))
    expect(isPressed('오늘', detail())).toBe('true')
    expect(words()[0]).toMatchObject({ value: '점심 전에요', disabled: false })

    await press(button('이 질문 건너뛰기', detail()))
    await press(button(/답변 제출/, detail()))
    expect(answered).toEqual([[{ question_id: 'when', response: { kind: 'skipped' } }]])
  })

  it('is not sent while a question has none, and the first of those gets the focus', async () => {
    asks = [gqlKeeperAsk({
      questions: [question(), ...['why', 'who'].map((questionId) => question({ questionId, header: questionId, prompt: `${questionId}?`, choices: [] }))],
    })]
    await openInbox()
    await press(button('오늘', detail()))
    await press(button(/답변 제출/, detail()))
    expect(answered).toEqual([])
    const [when, why, who] = within(detail()).getAllByRole('group')
    expect(document.activeElement).toBe(why)
    expect(within(detail()).getByRole('alert')).toBeTruthy()

    // Each question loses its mark as soon as it has an answer.
    const marked = () => [when, why, who].map((group) => group!.dataset.missing === 'true')
    expect(marked()).toEqual([false, true, true])
    await write(within(why!).getByRole('textbox'), '고객이 기다려요')
    expect(marked()).toEqual([false, false, true])
    await write(within(who!).getByRole('textbox'), '제가요')
    expect(within(detail()).queryByRole('alert')).toBeNull()
    await press(button(/답변 제출/, detail()))
    expect(answered).toHaveLength(1)
  })
})
