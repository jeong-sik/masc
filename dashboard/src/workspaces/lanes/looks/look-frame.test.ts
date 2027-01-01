// @vitest-environment happy-dom
import { signal } from '@preact/signals-react'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { answerReceipt } from '../../../test-support/keeper-answer'
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ReactElement } from 'react'
import { askTarget } from '../../../api/keeper-ask-target'
import { h, html } from '../../../lib/html'
import { useShellArtwork, WorkspacePictureScope } from '../../../lib/workspace-picture'
import { chatPictureOf, resolveRoute } from '../../../routes/router'
import { asksOnStage, hitlSourceStatus, pendingAsks, type PendingAskItem } from '../../../shell/shell-state'
import { lineOrders } from '../../../flow-views/line-order'
import type { Candle } from '../../../flow-views/candle'
import type { MoveQuestion, MoveWords } from './lane-moves'
import { NoGpu, type Drawing, type LookModule, type LookStage, type Thing } from '../../../flow-views/look'
// The frame loads this one late. Loaded here, its time is not taken from a test.
import './look-card-ask'
import { LookFrame } from './look-frame'
import type { LaneLook, LookFailure } from './look-stage'
import type { FlowScene, SceneFlow, SceneKeeper } from '../../../flow-views/scene'

const NOW = 1_800_000_000
const day = Array.from({ length: 48 }, () => 0)

const keeper = (name: string, more: Partial<SceneKeeper> = {}): SceneKeeper => ({
  name, group: null, activity: 'idle', turnStartedAt: null, turnUntil: null, doing: null, tool: null, task: null, tail: null,
  backlog: 0, queued: [], scheduled: 0, contextPct: null, turns: day, ...more,
})
const flow = (id: string): SceneFlow => {
  const passage = { day, delivered: 3, lastAt: NOW - 60, waiting: { count: 0, oldestAt: null, takenBy: [] }, lost: null }
  const from = { key: 'domain:board', kind: 'other' as const, title: '게시판', keepers: [] }
  const to = { key: 'keeper:ada', kind: 'keeper' as const, title: 'ada', keepers: ['ada'] }
  return {
    id, name: `${id} 흐름`, description: '', on: true, owner: 'shared', canChange: true, holdsRules: false, tint: 0, ...passage,
    lines: [{ id: `${id}|1`, from, to, events: [{ key: 'post', title: '새 글', produced: true }], ...passage }],
    receivers: [{ end: to, ...passage }],
  }
}
const ask = (askId: string): PendingAskItem => ({
  askId, keeper: 'ada', askedAt: NOW - 300, context: null, prompt: '어느 쪽으로 갈까요?', questionCount: 1,
  questions: [{
    questionId: 'q', header: '길', prompt: '어느 쪽으로 갈까요?', mode: 'single', freeTextHint: null,
    choices: [{ choiceId: 'l', label: '왼쪽', description: null }, { choiceId: 'r', label: '오른쪽', description: null }],
  }],
  revision: '1', returnsTo: 'KEEPER', pushedToOperator: null, viewerCanAnswer: true, workspaceId: 'w',
})
const sceneOf = (more: Partial<FlowScene> = {}): FlowScene => ({
  dayStartsAt: NOW - 86_400, keepers: [keeper('ada', { activity: 'turning', turnStartedAt: NOW - 125 }), keeper('bo')],
  groups: [], flows: [flow('news')], diskPct: null, laying: [],
  asks: [{ id: askTarget(ask('ask-1')), keeper: 'ada', askedAt: NOW - 300, text: '어느 쪽으로 갈까요?', questionCount: 1, canAnswer: true }],
  ...more,
})

let wordsSaid = 0
const say = (more: Partial<MoveWords>): MoveWords => {
  wordsSaid += 1
  return { id: wordsSaid, at: BO, flow: null, text: '이었습니다.', tone: 'done', why: null, undo: null, ...more }
}

const ADA: Thing = { kind: 'keeper', id: 'ada' }
const BO: Thing = { kind: 'keeper', id: 'bo' }
const NEWS: Thing = { kind: 'flow', id: 'news' }

/** A look that draws nothing and tells the test what it was given. */
function fakeLook(name: string, over: Partial<Drawing> = {}, cards?: string) {
  const stages: LookStage[] = []
  const module: LookModule = {
    css: '', fonts: [],
    mount: (stage) => {
      stages.push(stage)
      return { draw: () => false, box: () => ({ x: 10, y: 10, width: 20, height: 20 }), ...over }
    },
  }
  const entry: LaneLook = { id: 'quiet', order: lineOrders.configured, name, ground: 'black', ink: 'white', accent: 'gold', small: '', load: async () => module, loadCards: async () => cards ?? '' }
  return { entry, stages, stage: () => { const last = stages.at(-1); if (last === undefined) throw new Error('not mounted'); return last } }
}

function setUp(first: LaneLook, beside?: ReactElement) {
  const scene = signal(sceneOf())
  const clock = signal(NOW)
  const candles = signal<ReadonlyMap<string, Candle>>(new Map())
  const question = signal<MoveQuestion | null>(null)
  const words = signal<readonly MoveWords[]>([])
  const moves = {
    laying: signal<FlowScene['laying']>([]), question, words,
    dismissWords: (id: number) => { words.value = words.value.filter((one) => one.id !== id) },
    switching: signal<ReadonlyMap<string, boolean>>(new Map()),
    refusal: vi.fn((_from: unknown, name: string) => (name === 'ada' ? '이미 연결됨' : null)),
    connect: vi.fn(), move: vi.fn(), unplug: vi.fn(), switchFlow: vi.fn(),
  }
  const onFail = vi.fn<(why: LookFailure) => void>()
  const element = (look: LaneLook, canWrite = true) => {
    const frame = h(LookFrame, { look, scene, clock, candles, moves, canWrite, until: { keepers: null, flows: null }, onFail })
    return beside ? html`<${WorkspacePictureScope}>${beside}${frame}<//>` : frame
  }
  const view = render(element(first))
  return { scene, clock, question, words, moves, onFail, unmount: view.unmount, wear: (look: LaneLook, canWrite = true) => view.rerender(element(look, canWrite)) }
}

async function opened(over: Partial<Drawing> = {}) {
  const look = fakeLook('시험', over)
  const at = setUp(look.entry)
  await waitFor(() => expect(look.stages).toHaveLength(1))
  return { ...at, ...look, press: (thing: Thing) => act(() => { look.stage().hand.open(thing) }) }
}

const key = (name: string) => fireEvent.keyDown(document.activeElement ?? document.body, { key: name })
const list = () => screen.getByRole('listbox')

describe('LookFrame', () => {
  beforeEach(() => {
    pendingAsks.value = [ask('ask-1')]
    hitlSourceStatus.value = { ...hitlSourceStatus.peek(), asks: { kind: 'ok' } }
  })
  afterEach(() => { cleanup(); resetAuthStateForTests(); vi.restoreAllMocks(); vi.unstubAllGlobals() })

  it('adopts scoped card styles and removes only the sheet belonging to the frame', async () => {
    const prior = document.adoptedStyleSheets
    const other = new CSSStyleSheet()
    document.adoptedStyleSheets = [...prior, other]
    const replace = vi.spyOn(CSSStyleSheet.prototype, 'replaceSync')
    const cards = '.lk-card { background: gold; }'
    const { unmount } = setUp(fakeLook('시험', {}, cards).entry)
    try {
      const frame = screen.getByTestId('lanes-look')
      await waitFor(() => expect(document.adoptedStyleSheets).toHaveLength(prior.length + 2))
      expect(replace).toHaveBeenCalledWith(`.lk-frame:where([id="${frame.id}"]){${cards}}`)
      expect(frame.querySelector('style')).toBeNull()
      unmount()
      expect(document.adoptedStyleSheets).toEqual([...prior, other])
    } finally {
      unmount()
      document.adoptedStyleSheets = prior
    }
  })

  it('lights the open card first, then what the keyboard reached, then what the pointer is on', async () => {
    const { stage, press } = await opened()
    act(() => { stage().hand.point(BO) })
    await waitFor(() => expect(stage().lit.value).toEqual(BO))
    act(() => { list().focus() })
    expect(stage().lit.value).toEqual({ kind: 'ask', id: askTarget(ask('ask-1')) })
    press(NEWS)
    expect(stage().lit.value).toEqual(NEWS)
    key('Escape')
    expect(stage().lit.value).toEqual({ kind: 'ask', id: askTarget(ask('ask-1')) })
    act(() => { list().blur() })
    expect(stage().lit.value).toEqual(BO)
  })

  it('closes a card on a second press of its thing, on a press elsewhere and when its thing is gone', async () => {
    const { press, scene } = await opened()
    press(ADA)
    expect(screen.getByRole('dialog', { name: 'ada' })).toBeTruthy()
    press(ADA)
    expect(screen.queryByRole('dialog')).toBeNull()

    press(ADA)
    fireEvent.pointerDown(document.body)
    fireEvent.click(document.body)
    expect(screen.queryByRole('dialog')).toBeNull()

    press(ADA)
    act(() => { scene.value = sceneOf({ keepers: [keeper('bo')] }) })
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('keeps the card on a press inside it, and changes it on a press on another thing', async () => {
    const { press } = await opened()
    press(ADA)
    const card = screen.getByRole('dialog')
    fireEvent.pointerDown(card)
    fireEvent.click(card)
    expect(screen.getByRole('dialog', { name: 'ada' })).toBeTruthy()
    fireEvent.pointerDown(document.body)
    press(BO)
    fireEvent.click(document.body)
    expect(screen.getByRole('dialog', { name: 'bo' })).toBeTruthy()
  })

  it('walks through questions, flows and Keepers, shows each, opens one and comes back to it', async () => {
    const reveal = vi.fn()
    const { stage } = await opened({ reveal })
    act(() => { list().focus() })
    key('ArrowDown')
    expect(stage().lit.value).toEqual(NEWS)
    key('End')
    expect(stage().lit.value).toEqual(BO)
    expect(reveal.mock.calls.map(([thing]) => thing)).toEqual([{ kind: 'ask', id: askTarget(ask('ask-1')) }, NEWS, BO])
    key('Enter')
    expect(document.activeElement).toBe(screen.getByRole('dialog', { name: 'bo' }))
    key('Escape')
    expect(document.activeElement).toBe(list())
    expect(stage().lit.value).toEqual(BO)
  })

  it('goes to a name that is typed, and from group to group', async () => {
    const { stage, scene } = await opened()
    act(() => { scene.value = sceneOf({ keepers: [keeper('ada'), keeper('bo'), keeper('brim')] }) })
    act(() => { list().focus() })
    key('b')
    expect(stage().lit.value).toEqual(BO)
    key('r')
    expect(stage().lit.value).toEqual({ kind: 'keeper', id: 'brim' })
    key('PageUp')
    expect(stage().lit.value).toEqual(ADA)
    key('PageUp')
    expect(stage().lit.value).toEqual(NEWS)
    key('PageDown')
    expect(stage().lit.value).toEqual(ADA)
  })

  it('stays where the keyboard was when things before it come and go', async () => {
    const { stage, scene } = await opened()
    act(() => { list().focus() })
    key('End')
    act(() => { scene.value = sceneOf({ asks: [], keepers: [keeper('aa'), keeper('ab'), keeper('bo'), keeper('cy')] }) })
    expect(stage().lit.value).toEqual(BO)
    key('ArrowDown')
    expect(stage().lit.value).toEqual({ kind: 'keeper', id: 'cy' })
  })

  it('goes to a neighbour when its thing is gone, and back when the thing is back', async () => {
    const { stage, scene } = await opened()
    act(() => { list().focus() })
    key('ArrowDown')
    act(() => { scene.value = sceneOf({ asks: null, flows: null }) })
    expect(stage().lit.value).toEqual(ADA)
    act(() => { scene.value = sceneOf() })
    expect(stage().lit.value).toEqual(NEWS)
  })

  it('keeps Tab in the card, and gives the ring back to a key but not to a hand', async () => {
    const { press } = await opened()
    act(() => { list().focus() })
    key('End')
    key('Enter')
    const link = within(screen.getByRole('dialog')).getByRole('link')
    act(() => { link.focus() })
    key('Tab')
    expect(screen.getByRole('dialog').contains(document.activeElement)).toBe(true)
    fireEvent.pointerDown(document.body)
    fireEvent.click(document.body)
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(screen.getByTestId('lanes-look'))
    act(() => { list().focus() })
    fireEvent.pointerDown(document.body)
    press(ADA)
    key('Escape')
    expect(document.activeElement).toBe(list())
  })

  it('withdraws connection edits from the mounted drawing and its open card together', async () => {
    const { entry, stage, stages, wear, press, scene, moves } = await opened()
    press(NEWS)
    expect(screen.getByRole('switch')).toBeTruthy()
    wear(entry, false)
    expect(stage().hand.edits).toBeUndefined()
    expect(stage().scene.peek().flows?.[0]?.canChange).toBe(false)
    expect(stage().scene.peek().asks?.[0]?.canAnswer).toBe(true)
    expect(scene.peek().flows?.[0]?.canChange).toBe(true)
    expect(screen.queryByRole('switch')).toBeNull()
    expect(screen.queryByRole('button', { name: '받는 곳 옮기기' })).toBeNull()
    wear(entry)
    expect(stages).toHaveLength(1)
    expect(stage().scene.peek().flows?.[0]?.canChange).toBe(true)
    expect(stage().hand.edits).toBeDefined()
    fireEvent.click(screen.getByRole('switch'))
    expect(moves.switchFlow).toHaveBeenCalledExactlyOnceWith('news', false)
  })

  it('leaves the questions to the look only while it stands there and shows them', async () => {
    const { scene, stage } = await opened()
    await waitFor(() => expect(asksOnStage.value).not.toBeNull())
    expect(stage().scene.peek().asks?.[0]?.canAnswer).toBe(true)
    act(() => { scene.value = { ...scene.value, asks: scene.value.asks?.map(ask => ({ ...ask, canAnswer: false })) ?? null } })
    expect(stage().scene.peek().asks?.[0]?.canAnswer).toBe(false)
    act(() => { scene.value = sceneOf({ asks: null }) })
    expect(asksOnStage.value).toBeNull()
    act(() => { scene.value = sceneOf() })
    expect(asksOnStage.value).not.toBeNull()
    cleanup()
    expect(asksOnStage.value).toBeNull()
  })

  it('lays a line without a drag, to a Keeper that can take it', async () => {
    const { press, moves } = await opened()
    press(NEWS)
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 잇기' }))
    const choices = screen.getByRole('group', { name: '이을 Keeper' })
    expect(within(choices).getByRole<HTMLButtonElement>('button', { name: /ada/ }).disabled).toBe(true)
    fireEvent.click(within(choices).getByRole('button', { name: /bo/ }))
    expect(moves.connect).toHaveBeenCalledWith(NEWS, 'bo')
  })

  it('leaves the chooser on Escape before the card', async () => {
    const { press } = await opened()
    press(NEWS)
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 잇기' }))
    key('Escape')
    expect(screen.queryByRole('group', { name: '이을 Keeper' })).toBeNull()
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Keeper 잇기' }))
    key('Escape')
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('returns to the move button on Escape and closes the card on the next Escape', async () => {
    const { press, moves } = await opened()
    press(NEWS)
    fireEvent.click(screen.getByRole('button', { name: '받는 곳 옮기기' }))
    expect(document.activeElement).toBe(screen.getByRole('textbox', { name: 'Keeper 이름' }))
    key('Escape')
    expect(document.activeElement).toBe(screen.getByRole('button', { name: '받는 곳 옮기기' }))
    key('Escape')
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(moves.move).not.toHaveBeenCalled()
  })

  it('never sends a broad search or a disabled exact match to the first available Keeper', async () => {
    const { press, moves, scene } = await opened()
    act(() => { scene.value = sceneOf({ keepers: [keeper('ada'), keeper('ada-review'), keeper('ada-edit')] }) })
    press(NEWS)
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 잇기' }))
    const field = screen.getByRole('textbox')
    for (const value of ['a', 'ada', 'ada-']) {
      fireEvent.input(field, { target: { value } })
      key('Enter')
    }
    fireEvent.input(field, { target: { value: 'ada-edit' } })
    fireEvent.keyDown(field, { key: 'Enter', isComposing: true, keyCode: 229 })
    fireEvent.keyDown(field, { key: 'Enter', repeat: true })
    expect(moves.connect).not.toHaveBeenCalled()
    key('Enter')
    expect(moves.connect).toHaveBeenCalledExactlyOnceWith(NEWS, 'ada-edit')
  })

  it('leaves a switch where the hand put it until the server has answered', async () => {
    const { press, moves } = await opened()
    press(NEWS)
    const at = () => screen.getByRole('switch').getAttribute('aria-checked')
    fireEvent.click(screen.getByRole('switch'))
    expect(moves.switchFlow).toHaveBeenCalledWith('news', false)
    act(() => { moves.switching.value = new Map([['news', false]]) })
    expect(at()).toBe('false')
    act(() => { moves.switching.value = new Map() })
    expect(at()).toBe('true')
  })

  it('takes a second press on the switch of a look for the other way', async () => {
    const { stage, moves } = await opened()
    act(() => { stage().hand.edits!.switchFlow('news', false) })
    moves.switching.value = new Map([['news', false]])
    act(() => { stage().hand.edits!.switchFlow('news', false) })
    expect(moves.switchFlow.mock.calls).toEqual([['news', false], ['news', true]])
  })

  it('asks the question of a move in place of the card, and cancels it on Escape', async () => {
    const { press, question, stage } = await opened()
    const answer = vi.fn()
    const cancel = vi.fn(() => { question.value = null })
    const put = (confirm: string | null) => act(() => {
      question.value = {
        at: BO, text: '무엇을 받을까요?', confirm, answer, cancel,
        options: [{ id: 'a', label: '새 글', detail: null }, { id: 'b', label: '댓글', detail: null }],
      }
    })
    press(NEWS)
    put(null)
    expect(screen.getByRole('dialog', { name: '무엇을 받을까요?' })).toBeTruthy()
    expect(stage().lit.value).toEqual(BO)
    fireEvent.click(screen.getByRole('button', { name: '댓글' }))
    expect(answer).toHaveBeenLastCalledWith(['b'])
    put('떼기')
    // What was not touched is not taken along.
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '떼기' }).disabled).toBe(true)
    fireEvent.click(screen.getByRole('checkbox', { name: '새 글' }))
    fireEvent.click(screen.getByRole('button', { name: '떼기' }))
    expect(answer).toHaveBeenLastCalledWith(['a'])
    key('Escape')
    expect(cancel).toHaveBeenCalled()
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('keeps the question that the release of a drag brought up', async () => {
    const { stage, question, moves } = await opened()
    moves.connect.mockImplementation(() => {
      question.value = { at: BO, text: '무엇을 받을까요?', confirm: null, answer: vi.fn(), cancel: () => { question.value = null }, options: [{ id: 'a', label: '새 글', detail: null }] }
    })
    fireEvent.pointerDown(document.body)
    act(() => { stage().hand.edits!.connect(NEWS, 'bo') })
    fireEvent.click(document.body)
    expect(screen.getByRole('dialog', { name: '무엇을 받을까요?' })).toBeTruthy()
    fireEvent.pointerDown(document.body)
    fireEvent.click(document.body)
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('puts the question of a move away for what is pressed next', async () => {
    const { press, question } = await opened()
    const cancel = vi.fn(() => { question.value = null })
    act(() => {
      question.value = { at: BO, text: '무엇을 받을까요?', confirm: null, answer: vi.fn(), cancel, options: [{ id: 'a', label: '새 글', detail: null }] }
    })
    fireEvent.pointerDown(document.body)
    press(ADA)
    fireEvent.click(document.body)
    expect(cancel).toHaveBeenCalledTimes(1)
    expect(screen.getAllByRole('dialog').map((card) => card.getAttribute('aria-label'))).toEqual(['ada'])
  })

  it('says the words of a move once, however often the flows are read, and longer while something is on them', async () => {
    const { press, words } = await opened()
    vi.useFakeTimers()
    try {
      const first = say({ undo: vi.fn() })
      act(() => { words.value = [first] })
      act(() => { vi.advanceTimersByTime(5_000) })
      for (let read = 0; read < 3; read += 1) {
        act(() => { words.value = [{ ...first, undo: null }] })
        act(() => { vi.advanceTimersByTime(2_000) })
      }
      press(ADA)
      act(() => { vi.advanceTimersByTime(2_000) })
      expect(words.value).toEqual([])

      const refused = say({ tone: 'refused' })
      act(() => { words.value = [refused] })
      act(() => { vi.advanceTimersByTime(4_000) })
      const back = say({ undo: vi.fn() })
      act(() => { words.value = [refused, back] })
      act(() => { vi.advanceTimersByTime(3_000) })
      expect(words.value).toEqual([back])
      act(() => { screen.getByRole('button', { name: '되돌리기' }).focus() })
      act(() => { vi.advanceTimersByTime(60_000) })
      expect(words.value).toEqual([back])
      act(() => { screen.getByRole('dialog').focus() })
      act(() => { vi.advanceTimersByTime(13_000) })
      expect(words.value).toEqual([])
    } finally { vi.useRealTimers() }
  })

  it('offers the way back beside what was done', async () => {
    const { words } = await opened()
    const undo = vi.fn(() => { words.value = [] })
    act(() => { words.value = [say({ undo })] })
    fireEvent.click(screen.getByRole('button', { name: '되돌리기' }))
    expect(undo).toHaveBeenCalledTimes(1)
  })

  it('takes the way back along into the card that is opened next', async () => {
    const { press, words } = await opened()
    act(() => { words.value = [say({ undo: vi.fn() })] })
    press({ kind: 'keeper', id: 'ada' })
    const back = screen.getByRole('button', { name: '되돌리기' })
    act(() => { back.focus() })
    key('Tab')
    expect(screen.getByRole('dialog').contains(document.activeElement)).toBe(true)
    fireEvent.pointerDown(back)
    fireEvent.click(back)
    expect(screen.getByRole('dialog', { name: 'ada' })).toBeTruthy()
  })

  it('sends the answer put down for a question, and keeps what was put down while its card is closed', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent = vi.fn(async (input: unknown, init?: RequestInit) => Response.json(
      String(input).endsWith('/keepers/ask-answer') ? answerReceipt(JSON.parse(String(init?.body))) : { ok: true },
    ))
    vi.stubGlobal('fetch', sent)
    const { press } = await opened()
    const question: Thing = { kind: 'ask', id: askTarget(ask('ask-1')) }
    press(question)
    const send = () => screen.getByRole<HTMLButtonElement>('button', { name: '보내기' })
    expect(send().disabled).toBe(true)
    fireEvent.click(screen.getByRole('button', { name: '오른쪽' }))
    press(question)
    press(question)
    expect(send().disabled).toBe(false)
    await act(async () => { fireEvent.click(send()) })
    await waitFor(() => expect(pendingAsks.peek()).toHaveLength(0))
    const calls = sent.mock.calls.filter(([url]) => String(url).includes('/keepers/ask-answer'))
    expect(calls).toHaveLength(1)
    expect(JSON.parse(String(calls[0]?.[1]?.body))).toMatchObject({
      name: 'ada', ask_id: 'ask-1', answers: [{ question_id: 'q', response: { kind: 'chose', choice_ids: ['r'] } }],
    })
  })

  it('keeps the drawing, open card and its stylesheet together until the replacement theme is ready', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const one = fakeLook('하나', {}, '.lk-card { color: teal }')
    const two = fakeLook('둘', {}, '.lk-card { color: coral }')
    const next: LaneLook = { ...two.entry, id: 'lodge' }
    const seen = vi.fn()
    function InShell() {
      seen(useShellArtwork())
      return null
    }
    const { wear, onFail } = setUp(one.entry, html`<${InShell} />`)
    await waitFor(() => expect(one.stages).toHaveLength(1))
    await waitFor(() => expect(seen).toHaveBeenLastCalledWith(one.entry.id))
    act(() => { one.stage().hand.open(ADA) })
    const card = screen.getByRole('dialog')
    const destination = () => resolveRoute(within(card).getByRole<HTMLAnchorElement>('link').hash)
    const firstSheet = document.adoptedStyleSheets.at(-1)!
    wear({ ...next, loadCards: () => Promise.reject(new Error('theme unavailable')) })
    await screen.findByRole('button', { name: '새로고침' })
    expect(screen.getByRole('dialog')).toBe(card)
    expect(screen.getByTestId('lanes-look').getAttribute('aria-label')).toBe(one.entry.name)
    expect(document.adoptedStyleSheets).toContain(firstSheet)
    expect(one.stage().signal.aborted).toBe(false)
    expect(two.stages).toHaveLength(0)
    expect(onFail).not.toHaveBeenCalled()
    expect(chatPictureOf(destination().query)).toBe(one.entry.id)
    expect(seen).not.toHaveBeenCalledWith(next.id)
    const path = destination().path
    wear(next)
    await waitFor(() => expect(two.stages).toHaveLength(1))
    expect(screen.getByRole('dialog')).toBe(card)
    expect(destination().path).toBe(path)
    expect(chatPictureOf(destination().query)).toBe(next.id)
    expect(seen).toHaveBeenLastCalledWith(next.id)
    expect(screen.getByTestId('lanes-look').getAttribute('aria-label')).toBe(two.entry.name)
    expect(one.stage().signal.aborted).toBe(true)
    expect(document.adoptedStyleSheets).not.toContain(firstSheet)
  })

  it('ends the look before the next one draws, and keeps it when the next one cannot be read', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const one = fakeLook('하나')
    const two = fakeLook('둘')
    const { wear, onFail } = setUp(one.entry)
    await waitFor(() => expect(one.stages).toHaveLength(1))
    wear({ ...two.entry, load: () => Promise.reject(new Error('gone')) })
    expect(await screen.findByRole('button', { name: '새로고침' })).toBeTruthy()
    expect(one.stage().signal.aborted).toBe(false)
    expect(onFail).not.toHaveBeenCalled()

    let endedBefore: boolean | null = null
    const load = async (): Promise<LookModule> => {
      const module = await two.entry.load()
      return { ...module, mount: (stage) => { endedBefore = one.stage().signal.aborted; return module.mount(stage) } }
    }
    wear({ ...two.entry, load })
    await waitFor(() => expect(two.stages).toHaveLength(1))
    expect(endedBefore).toBe(true)
    expect(screen.queryByRole('button', { name: '새로고침' })).toBeNull()
  })

  it.each([
    ['files', () => Promise.reject(new Error('gone'))],
    ['gpu', async () => ({ css: '', fonts: [], mount: () => { throw new NoGpu('webgl2') } })],
    ['drawing', async () => ({ css: '', fonts: [], mount: () => { throw new Error('broken') } })],
  ] as const)('says why no look is on the stage: %s', async (why, load) => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const { onFail } = setUp({ ...fakeLook('고장').entry, load })
    await waitFor(() => expect(onFail).toHaveBeenCalledWith(why))
  })
})
