import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { h, html } from '../../lib/html'
import { resetRouterForTests } from '../../routes/router'
import { FastApprovalStrip } from '../../shell/fast-approval-strip'
import { refreshPendingHitl, resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  gqlDashboardGateData,
  gqlKeeperAsk,
  gqlKeeperAsksListData,
  isDashboardGateRead,
  isKeeperAsksOpenRead,
} from '../../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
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

async function openInbox() {
  const view = render(html`<${RoutedScreen} screen=${InboxTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url === '/api/v1/keepers/ask-answer') {
      const body = JSON.parse(String(init?.body)) as { ask_id: string; answers: unknown }
      answered.push(body.answers)
      asks = asks.filter((row) => row.askId !== body.ask_id)
      return json({ ask_id: body.ask_id, recorded: true })
    }
    if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData(asks) })
    if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData() })
    if (isDashboardGateRead(url)) return json({ data: gqlDashboardGateData() })
    return json({ goals: [] })
  }))
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetShellStateForTests()
  resetAuthStateForTests()
})

describe('the answer to a Keeper\'s question', () => {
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
