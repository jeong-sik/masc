// @vitest-environment happy-dom
/** The question card over a look, with the bar of the shell above it, as they are on the Lanes screen. */
import { signal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { h } from '../../../lib/html'
import { FastApprovalStrip } from '../../../shell/fast-approval-strip'
import {
  hitlSourceStatus, pendingApprovals, pendingAsks, resetShellStateForTests, shellToasts, type PendingApprovalItem, type PendingAskItem,
} from '../../../shell/shell-state'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { stillClock } from '../../../test-support/still-clock'
import type { LookEntry } from './catalogue'
import type { LaneMoves, MoveQuestion } from './lane-moves'
import type { LookStage } from './look'
import { resetAskAnsweringForTests } from './look-asks'
// The frame loads this one late. Loaded here, its time is not taken from a test.
import './look-card-ask'
import { LookFrame } from './look-frame'

const NOW = 1_800_000_000
const ask: PendingAskItem = {
  askId: 'ask-1', keeper: 'ada', askedAt: NOW - 300, context: null, prompt: '어느 쪽으로 갈까요?', questionCount: 1,
  questions: [{
    questionId: 'q', header: '길', prompt: '어느 쪽으로 갈까요?', mode: 'single', freeTextHint: null,
    choices: [{ choiceId: 'l', label: '왼쪽', description: null }, { choiceId: 'r', label: '오른쪽', description: null }],
  }],
  revision: '1', returnsTo: 'KEEPER', pushedToOperator: null, viewerCanAnswer: true, workspaceId: 'default',
}
const approval = {
  approvalId: 'ap-1', keeper: 'librarian', toolCallId: 'tc-1', tool: 'bash', args: '{}', question: 'Run it?', because: '',
  askedAt: 1_700_000_000, timeoutSec: 300, workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true, revision: 'ap-1:1',
} as unknown as PendingApprovalItem

let posted: string[] = []
let answerOfServer: () => Response | Promise<Response>
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })

async function lanes() {
  const stages: LookStage[] = []
  const look: LookEntry = {
    name: '시험', ground: 'black', ink: 'white', accent: 'gold', small: '',
    load: async () => ({
      css: '', fonts: [],
      mount: (stage: LookStage) => { stages.push(stage); return { draw: () => false, box: () => ({ x: 1, y: 1, width: 9, height: 9 }) } },
    }),
  } as unknown as LookEntry
  const question = signal<MoveQuestion | null>(null)
  const moves = {
    laying: signal([]), question, words: signal([]), dismissWords: () => {}, switching: signal(new Map()),
    refusal: () => null, connect: () => {}, move: () => {}, unplug: () => {}, switchFlow: () => {},
  } as unknown as LaneMoves
  const scene = signal({
    dayStartsAt: NOW - 86_400, keepers: [], groups: [], flows: [], diskPct: null, laying: [],
    asks: [{ id: 'ask-1', keeper: 'ada', askedAt: NOW - 300, text: '어느 쪽으로 갈까요?', questionCount: 1, canAnswer: true }],
  })
  const view = render(h(LookFrame, {
    look, scene, clock: signal(NOW), candles: signal(new Map()), moves, canWrite: true,
    until: { keepers: null, flows: null }, onFail: () => {},
  }))
  await waitFor(() => expect(stages).toHaveLength(1))
  return { question, leave: view.unmount, pressAsk: () => act(() => { stages[0]!.hand.open({ kind: 'ask', id: 'ask-1' }) }) }
}

const button = (name: string) => screen.getByRole<HTMLButtonElement>('button', { name })
const letter = (more: KeyboardEventInit = {}) =>
  act(async () => { fireEvent.keyDown(document.activeElement!, { key: 'y', code: 'KeyY', ...more }) })
/** An approval takes the bar and has been there long enough to be decided. */
function approvalArrives() {
  const clock = stillClock()
  act(() => { pendingApprovals.value = [approval] })
  clock.pass(1_000)
}

describe('the question card of a look', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resetAskAnsweringForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    posted = []
    answerOfServer = () => json({ ask_id: 'ask-1', recorded: true })
    pendingAsks.value = [ask]
    hitlSourceStatus.value = { ...hitlSourceStatus.peek(), asks: { kind: 'ok' } }
    vi.stubGlobal('fetch', vi.fn(async (url: unknown, init?: RequestInit) => {
      if (init?.method !== 'POST') return json({}, 404)
      posted.push(String(url))
      return String(url).endsWith('/ask-answer') ? answerOfServer() : json({ settled: true })
    }))
  })
  afterEach(() => { cleanup(); vi.restoreAllMocks(); vi.unstubAllGlobals(); resetAuthStateForTests(); resetShellStateForTests() })

  it('keeps a letter pressed in it from an approval on the bar, which Alt still decides', async () => {
    render(h(FastApprovalStrip, {}))
    const { pressAsk } = await lanes()
    pressAsk()
    fireEvent.click(button('오른쪽'))
    button('오른쪽').focus()
    approvalArrives()
    await letter()
    expect(posted).toEqual([])
    await letter({ altKey: true })
    expect(posted).toEqual(['/api/v1/keepers/tool-approval'])
  })

  it('keeps a letter pressed in the question of a move from an approval on the bar', async () => {
    render(h(FastApprovalStrip, {}))
    const { question } = await lanes()
    act(() => {
      question.value = { at: { kind: 'ask', id: 'ask-1' }, text: '바꿀까요?', confirm: null, options: [], answer: () => {}, cancel: () => {} }
    })
    approvalArrives()
    expect(screen.getByRole('dialog', { name: '바꿀까요?' }).contains(document.activeElement)).toBe(true)
    await letter()
    expect(posted).toEqual([])
  })

  it('leaves the letters to the approval once it is closed', async () => {
    render(h(FastApprovalStrip, {}))
    const { pressAsk } = await lanes()
    pressAsk()
    pressAsk()
    approvalArrives()
    await letter()
    expect(posted).toEqual(['/api/v1/keepers/tool-approval'])
  })

  it('has what was put down when the person comes back to the screen, and not for another session', async () => {
    const first = await lanes()
    first.pressAsk()
    fireEvent.click(button('오른쪽'))
    first.leave()
    const second = await lanes()
    second.pressAsk()
    expect(button('오른쪽').getAttribute('aria-pressed')).toBe('true')
    expect(button('보내기').disabled).toBe(false)
    second.leave()
    act(() => { bumpSessionEpoch() })
    const third = await lanes()
    third.pressAsk()
    expect(button('오른쪽').getAttribute('aria-pressed')).toBe('false')
    expect(button('보내기').disabled).toBe(true)
  })

  it.each(['the card stays open', 'the card was closed', 'the screen was left'])('says why an answer was refused when %s', async (how) => {
    let refuse: (answer: Response) => void = () => {}
    answerOfServer = () => new Promise((resolve) => { refuse = resolve })
    const { pressAsk, leave } = await lanes()
    pressAsk()
    fireEvent.click(button('오른쪽'))
    await act(async () => { fireEvent.click(button('보내기')) })
    if (how === 'the card was closed') pressAsk()
    if (how === 'the screen was left') leave()
    await act(async () => { refuse(json({ ask_id: 'ask-1', state: 'keeper_shutting_down', recorded: false }, 503)) })
    expect(posted).toEqual(['/api/v1/keepers/ask-answer'])
    const inCard = how === 'the card stays open'
    expect(screen.queryAllByRole('alert')).toHaveLength(inCard ? 1 : 0)
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(inCard ? [] : ['error'])
  })

  it('closes when its answer is recorded after the person left the screen and came back', async () => {
    let record: (answer: Response) => void = () => {}
    answerOfServer = () => new Promise((resolve) => { record = resolve })
    const first = await lanes()
    first.pressAsk()
    fireEvent.click(button('오른쪽'))
    await act(async () => { fireEvent.click(button('보내기')) })
    first.leave()
    const second = await lanes()
    second.pressAsk()
    expect(button('보내는 중').disabled).toBe(true)
    await act(async () => { record(json({ ask_id: 'ask-1', recorded: true })) })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['success'])
  })
})
