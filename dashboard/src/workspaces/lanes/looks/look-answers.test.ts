// @vitest-environment happy-dom
// A look has the questions while it stands on the screen, and the line under the top bar has the approvals.
import { signal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toolReceipt } from '../../../test-support/keeper-decision'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { askTarget } from '../../../api/keeper-ask-target'
import { h } from '../../../lib/html'
import { FastApprovalStrip } from '../../../shell/fast-approval-strip'
import {
  hitlSourceStatus, pendingApprovals, pendingAsks, resetShellStateForTests, shellToasts, type PendingAskItem,
} from '../../../shell/shell-state'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { answerReceipt } from '../../../test-support/keeper-answer'
import { stillClock } from '../../../test-support/still-clock'
import { lineOrders } from '../../../flow-views/line-order'
import type { Candle } from '../../../flow-views/candle'
import type { LaneLook } from './look-stage'
import type { MoveQuestion, MoveWords } from './lane-moves'
import type { LookStage, Thing } from '../../../flow-views/look'
// The frame loads this one late. Loaded here, its time is not taken from a test.
import './look-card-ask'
import { LookFrame } from './look-frame'
import type { FlowScene } from '../../../flow-views/scene'

const NOW = 1_800_000_000
const QUESTION: Thing = { kind: 'ask', id: askTarget({ askId: 'ask-1', keeper: 'ada' }) }
const ask = (more: Partial<PendingAskItem> = {}): PendingAskItem => ({
  askId: 'ask-1', keeper: 'ada', askedAt: NOW - 300, context: null, prompt: '어느 쪽으로 갈까요?', questionCount: 1,
  questions: [{
    questionId: 'q', header: '길', prompt: '어느 쪽으로 갈까요?', mode: 'single', freeTextHint: null,
    choices: [{ choiceId: 'l', label: '왼쪽', description: null }, { choiceId: 'r', label: '오른쪽', description: null }],
  }],
  revision: '1', returnsTo: 'KEEPER', pushedToOperator: null, viewerCanAnswer: true, workspaceId: 'default', ...more,
})
const APPROVAL = {
  approvalId: 'ap-1', keeper: 'librarian', toolCallId: 'tc-1', tool: 'bash', args: '{}', question: 'Run it?', because: '',
  askedAt: 1_700_000_000, timeoutSec: 300, workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true, revision: 'ap-1:1',
}
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
const RECORDED = () => json(answerReceipt({ name: 'ada', ask_id: 'ask-1', answers: [{ question_id: 'q' }] }))
const REFUSED = () => json({ ask_id: 'ask-1', state: 'keeper_shutting_down', recorded: false }, 503)

let posted: string[]
/** Gives the server's reply to the answer that is on its way. */
let reply: (response: Response) => void

async function look() {
  const stages: LookStage[] = []
  const entry: LaneLook = {
    id: 'ink', order: lineOrders.lowVolume,
    loadCards: async () => '',
    name: '시험', ground: 'black', ink: 'white', accent: 'gold', small: '',
    load: async () => ({
      css: '', fonts: [],
      mount: (stage) => { stages.push(stage); return { draw: () => false, box: () => ({ x: 1, y: 1, width: 9, height: 9 }) } },
    }),
  }
  const scene = signal<FlowScene>({
    dayStartsAt: NOW - 86_400, keepers: [], groups: [], flows: [], diskPct: null, laying: [],
    asks: [{ id: QUESTION.id, keeper: 'ada', askedAt: NOW - 300, text: '어느 쪽으로 갈까요?', questionCount: 1, canAnswer: true }],
  })
  const question = signal<MoveQuestion | null>(null)
  const moves = {
    laying: signal<FlowScene['laying']>([]), question, words: signal<readonly MoveWords[]>([]), dismissWords: vi.fn(),
    switching: signal<ReadonlyMap<string, boolean>>(new Map()), refusal: () => null,
    connect: vi.fn(), move: vi.fn(), unplug: vi.fn(), switchFlow: vi.fn(),
  }
  const view = render(h(LookFrame, {
    look: entry, scene, clock: signal(NOW), candles: signal<ReadonlyMap<string, Candle>>(new Map()), moves,
    canWrite: true, until: { keepers: null, flows: null }, onFail: vi.fn(),
  }))
  await waitFor(() => expect(stages).toHaveLength(1))
  return { question, leave: view.unmount, press: () => act(() => { stages[0]?.hand.open(QUESTION) }) }
}

const button = (name: string) => screen.getByRole<HTMLButtonElement>('button', { name })
const line = () => screen.queryByTestId('fast-approval-strip')
const send = () => act(async () => { fireEvent.click(button('보내기')) })
const key = (init: KeyboardEventInit) => act(async () => { fireEvent.keyDown(document.activeElement ?? document.body, init) })

describe('answers in a look', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    pendingAsks.value = [ask()]
    hitlSourceStatus.value = { ...hitlSourceStatus.peek(), asks: { kind: 'ok' } }
    posted = []
    vi.stubGlobal('fetch', vi.fn(async (input: unknown, init?: RequestInit) => {
      if (init?.method !== 'POST') return json({ error: 'not served here' }, 404)
      posted.push(String(input))
      return String(input).endsWith('/ask-answer')
        ? new Promise<Response>((resolve) => { reply = resolve })
        : json(toolReceipt(JSON.parse(String(init?.body))))
    }))
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetShellStateForTests()
  })

  it('lets no letter pressed at an open question decide the approval on the line', async () => {
    render(h(FastApprovalStrip, {}))
    const { press, question } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    button('오른쪽').focus()
    const clock = stillClock()
    act(() => { pendingApprovals.value = [APPROVAL] })
    clock.pass(1_000)
    await key({ key: 'y', code: 'KeyY' })
    await key({ key: 'N', code: 'KeyN', shiftKey: true })
    act(() => {
      question.value = { at: QUESTION, text: '무엇을 받을까요?', confirm: null, answer: vi.fn(), cancel: vi.fn(), options: [{ id: 'a', label: '새 글', detail: null }] }
    })
    expect(document.activeElement).toBe(screen.getByRole('dialog', { name: '무엇을 받을까요?' }))
    await key({ key: 'y', code: 'KeyY' })
    expect(posted).toEqual([])
    await key({ key: 'y', code: 'KeyY', altKey: true })
    expect(posted).toEqual(['/api/v1/keepers/tool-approval'])
  })

  it('leaves the letters to the approval once the card is closed', async () => {
    render(h(FastApprovalStrip, {}))
    const { press } = await look()
    press()
    press()
    const clock = stillClock()
    act(() => { pendingApprovals.value = [APPROVAL] })
    clock.pass(1_000)
    await key({ key: 'y', code: 'KeyY' })
    expect(posted).toEqual(['/api/v1/keepers/tool-approval'])
  })

  it('goes on with an answer on the line when the look is gone, and in the look again', async () => {
    render(h(FastApprovalStrip, {}))
    const first = await look()
    expect(line()).toBeNull()
    first.press()
    fireEvent.click(button('오른쪽'))
    first.leave()
    expect(button('오른쪽').getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(button('왼쪽'))
    const second = await look()
    second.press()
    expect(button('왼쪽').getAttribute('aria-pressed')).toBe('true')
    expect(button('보내기').disabled).toBe(false)
  })

  it('begins with nothing for the next person', async () => {
    const { press } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    act(() => { bumpSessionEpoch() })
    expect(button('오른쪽').getAttribute('aria-pressed')).toBe('false')
    expect(button('보내기').disabled).toBe(true)
  })

  it('tells a refused answer in its card, and keeps the answer', async () => {
    const { press } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    await send()
    await act(async () => { reply(REFUSED()) })
    expect(within(screen.getByRole('dialog')).getByRole('alert').textContent).not.toBe('')
    expect(shellToasts.value).toEqual([])
    expect(button('보내기').disabled).toBe(false)
  })

  it.each(['the card was closed', 'the look is gone'])('tells a refused answer in a toast when %s', async (how) => {
    const { press, leave } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    await send()
    if (how === 'the look is gone') leave()
    else press()
    await act(async () => { reply(REFUSED()) })
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['error'])
  })

  it('puts the card away with the question once the answer is recorded', async () => {
    const { press } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    await send()
    await act(async () => { reply(RECORDED()) })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(pendingAsks.value).toEqual([])
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['success'])
  })

  it.each([
    ['is recorded', RECORDED, 0, ['success']], ['is refused', REFUSED, 1, []],
  ] as const)('says once that an answer %s to a person who left meanwhile and is back at the card', async (_how, answer, cards, toasts) => {
    const first = await look()
    first.press()
    fireEvent.click(button('오른쪽'))
    await send()
    first.leave()
    const second = await look()
    second.press()
    expect(button('보내는 중').disabled).toBe(true)
    await act(async () => { reply(answer()) })
    expect(screen.queryAllByRole('dialog')).toHaveLength(cards)
    expect(screen.queryAllByRole('alert')).toHaveLength(cards)
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(toasts)
  })

  it('sends nothing while one of the questions could not be read', async () => {
    pendingAsks.value = [ask({ questionCount: 2 })]
    const { press } = await look()
    press()
    fireEvent.click(button('오른쪽'))
    expect(button('보내기').disabled).toBe(true)
    expect(within(screen.getByRole('dialog')).getByRole('alert').textContent).not.toBe('')
  })
})
