// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { html } from '../../../lib/html'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { Guide, type Citation } from './guide'
import type { Draft } from './question-target'
import type { District, RecordView, Scene } from './scene'

const reviewed = (text: string, sources = [1]) => Response.json({
  text, sources, selected: sources, runtime_id: 'one', selector_runtime_ids: ['picker'], reviewer_runtime_id: 'judge',
})

const runningTurn = {
  place: 'turn', keeper: 'han', state: 'waiting', version: 'same', key: 'one-turn', title: '한', line: '기다리는 중', at: 10, href: '#han',
} satisfies RecordView

function page(seq: number, options: {
  connected?: boolean
  turn?: RecordView | null
  draft?: Draft
  keeperObserved?: boolean
  turnDistrict?: District
  point?: (citation: Citation | null) => void
} = {}) {
  const { connected = true, turn = runningTurn, draft = null, keeperObserved = true, point = vi.fn() } = options
  const empty: District = { state: 'ready', note: null, records: [] }
  const scene: Scene = {
    board: empty, candle: empty, goal: empty, task: empty,
    turn: options.turnDistrict ?? {
      ...empty, records: turn ? [turn] : [],
      observedKeepers: new Set(keeperObserved ? [runningTurn.keeper] : []),
    },
    memory: { ...empty, records: [{
      place: 'memory', state: 'added', address: { seq }, version: String(seq), key: `memory:${seq}`, title: `기록 ${seq}`, line: '추가', at: seq, href: '#memory',
    }] },
  }
  return html`<${Guide} scene=${scene} pick=${null} draft=${draft} compose=${vi.fn()} theme="촛불지" speaker="사관" connected=${connected} lost=${!connected} point=${point} />`
}

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

function openObservation() {
  authSession.value = makeSignedInSession({ csrfToken: 'this-reader' })
  const cancel = vi.fn()
  let writer!: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start(controller) { writer = controller }, cancel })
  const provider = vi.fn<typeof fetch>(async () => new Response(body, {
    headers: { 'content-type': 'text/event-stream; charset=utf-8' },
  }))
  vi.stubGlobal('fetch', provider)
  const point = vi.fn<(citation: Citation | null) => void>()
  const view = render(page(1, { point }))
  const send = (event: string, data: unknown) => {
    const encoded = new TextEncoder().encode(`event: ${event}\r\ndata: ${JSON.stringify(data)}\r\n\r\n`)
    // Even a Hangul character can straddle the transport boundary.
    for (const byte of encoded) writer.enqueue(Uint8Array.of(byte))
  }
  fireEvent.click(view.getByRole('button', { name: '지금 해설' }))
  return { provider, point, view, send, cancel, writer }
}

it('keeps one POST open through selection, the seat wait and review, pointing only to reviewed evidence', async () => {
  const { view, send, point, provider } = openObservation()
  const status = () => view.getByRole('status', { name: '해설 진행 상황' })
  const stop = view.getByRole('button', { name: '중단' })
  stop.focus()
  const pending = async (stage: string, activity: string) => {
    await act(async () => { send('progress', { stage, activity }) })
    expect(view.container.querySelector('article')).toBeNull()
    expect(point).not.toHaveBeenCalled()
    expect(document.activeElement).toBe(stop)
    return status().textContent
  }
  const selection = await pending('select', 'requesting')
  const waiting = await pending('narrate', 'waiting')
  const drafting = await pending('narrate', 'requesting')
  const review = await pending('review', 'requesting')
  expect(new Set([selection, waiting, drafting, review]).size).toBe(4)
  const answer: unknown = await reviewed('실제로 검토한 해설').json()
  await act(async () => { send('answer', answer) })
  expect(view.getByText('실제로 검토한 해설').closest('article')).not.toBeNull()
  expect(point.mock.calls.at(-1)?.[0]?.source.key).toBe(runningTurn.key)
  expect(view.queryByRole('button', { name: '중단' })).toBeNull()
  expect(provider).toHaveBeenCalledTimes(1)
  const init = provider.mock.calls[0]?.[1]
  expect(init?.method).toBe('POST')
  expect(init?.cache).toBe('no-store')
  expect(new Headers(init?.headers).get('accept')).toBe('text/event-stream')
  expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('this-reader')
})

it.each(['stop', 'account'] as const)('cancels the response reader on %s while a slot is occupied', async reason => {
  const { view, send, provider, cancel, point } = openObservation()
  await act(async () => { send('progress', { stage: 'review', activity: 'waiting' }) })
  await act(async () => {
    if (reason === 'stop') fireEvent.click(view.getByRole('button', { name: '중단' }))
    else bumpSessionEpoch()
  })
  expect(provider.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
  expect(cancel).toHaveBeenCalledTimes(1)
  expect(view.queryByRole('status', { name: '해설 진행 상황' })).toBeNull()
  expect(view.queryByRole('alert')).toBeNull()
  expect(point).not.toHaveBeenCalled()
  expect(provider).toHaveBeenCalledTimes(1)
})

it.each(['refusal', 'missing result', 'wrong source'] as const)('withholds an incomplete observation on %s without a second POST', async reason => {
  const { view, send, writer, provider, point } = openObservation()
  await act(async () => {
    send('progress', { stage: 'review', activity: 'requesting' })
    if (reason === 'refusal') send('refused', { status: 409, body: { message: '검토에서 보류했습니다.' } })
    if (reason === 'wrong source') send('answer', await reviewed('근거가 없는 답', [99]).json())
    writer.close()
  })
  const problem = view.getByRole('alert')
  if (reason === 'refusal') expect(problem.textContent).toBe('검토에서 보류했습니다.')
  expect(view.container.querySelector('article')).toBeNull()
  expect(point).not.toHaveBeenCalled()
  expect(provider).toHaveBeenCalledTimes(1)
})

it('never starts an old scene request with a replacement administrator session', async () => {
  vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
  authSession.value = makeSignedInSession()
  const provider = vi.fn<typeof fetch>(async () => reviewed('관측'))
  vi.stubGlobal('fetch', provider)
  const view = render(page(1))
  fireEvent.click(view.getByRole('button', { name: '실시간 해설 켜기' }))
  act(() => {
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ accountId: 'next-admin' })
  })
  await act(async () => { await vi.advanceTimersByTimeAsync(65_000) })
  expect(provider).not.toHaveBeenCalled()
})

it('moves the map back to the first citation of a new edition even when it is the same person', async () => {
  vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
  authSession.value = makeSignedInSession()
  const point = vi.fn<(citation: Citation | null) => void>()
  const empty: District = { state: 'ready', note: null, records: [] }
  const keeper: RecordView = { place: 'turn', keeper: 'dawn', state: 'waiting', version: 'same', key: 'dawn', title: 'dawn', line: '준비', at: 12, href: '#dawn' }
  function show(id: string) {
    const scene: Scene = {
      board: empty, candle: empty, goal: empty, memory: empty,
      turn: { ...empty, records: [keeper] },
      task: { ...empty, records: [{ place: 'task', state: 'InProgress', version: id, key: id, title: id, line: '진행', at: 15, href: '#task' }] },
    }
    return html`<${Guide} scene=${scene} pick=${null} draft=${null} compose=${vi.fn()} theme="항구" speaker="안내자" connected=${true} lost=${false} point=${point} />`
  }
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => reviewed('이곳의 일', [1, 2])))
  const view = render(show('task-a'))
  fireEvent.click(view.getByRole('button', { name: '실시간 해설 켜기' }))
  await act(async () => { await vi.advanceTimersByTimeAsync(1) })
  fireEvent.click(view.getByRole('button', { name: '근거 2 지도에서 보기' }))
  expect(point.mock.calls.at(-1)?.[0]?.source.key).toBe('task-a')
  view.rerender(show('task-b'))
  await act(async () => { await vi.advanceTimersByTimeAsync(65_000) })
  expect(point.mock.calls.at(-1)?.[0]).toEqual({ source: keeper, number: 1 })
})

it('coalesces changes while busy, ignores token previews and pauses on lost streams and invalid answers', async () => {
  vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
  const advance = async () => act(async () => { await vi.advanceTimersByTimeAsync(65_000) })
  authSession.value = makeSignedInSession()
  const sent: { evidence: { kind: string; seq?: number }[] }[] = []
  let release!: (response: Response) => void
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    sent.push(JSON.parse(String(init?.body)))
    return new Promise<Response>(resolve => { release = resolve })
  }))
  const view = render(page(1))
  fireEvent.click(view.getByRole('button', { name: '실시간 해설 켜기' }))
  await advance()
  view.rerender(page(2))
  view.rerender(page(3))
  await advance()
  expect(sent).toHaveLength(1)
  const answer = () => reviewed('관측')
  await act(async () => { release(answer()) })
  await advance()
  expect(sent).toHaveLength(2)
  expect(sent[1]?.evidence).toContainEqual({ kind: 'memory', seq: 3 })
  await act(async () => { release(answer()) })
  view.rerender(page(3, { turn: { ...runningTurn, line: '답변 수신 중', at: 11 } }))
  await advance()
  view.rerender(page(4, { connected: false }))
  await advance()
  expect(sent).toHaveLength(2)
  expect(view.getByText('관측')).toBeTruthy()
  view.rerender(page(4))
  await advance()
  expect(sent).toHaveLength(3)
  await act(async () => { release(Response.json({ text: '누락', sources: [], runtime_id: 'one' })) })
  await advance()
  expect(sent).toHaveLength(3)
  const restart = view.getByRole('button', { name: '실시간 해설 켜기' })
  expect(restart.getAttribute('aria-pressed')).toBe('false')
  fireEvent.click(restart)
  await advance()
  expect(sent).toHaveLength(4)
  expect(sent[3]?.evidence).toContainEqual({ kind: 'memory', seq: 4 })
  fireEvent.click(view.getByRole('button', { name: '중단' }))
  await act(async () => { release(reviewed('취소한 답')) })
  view.rerender(page(5))
  await advance()
  expect(sent).toHaveLength(4)
  expect(view.getByText('관측')).toBeTruthy()
  view.rerender(page(5, { turn: { ...runningTurn, key: 'next-turn' } }))
  expect(view.getByText('관측')).toBeTruthy()
  expect(view.queryByRole('button', { name: '근거 1 지도에서 보기' })).toBeNull()
  expect(view.queryByText('취소한 답')).toBeNull()
})

it('compares a cited activity with the latest read without revising the answer or asking again', async () => {
  authSession.value = makeSignedInSession()
  let answer!: (response: Response) => void
  const provider = vi.fn<typeof fetch>(() => new Promise(resolve => { answer = resolve }))
  vi.stubGlobal('fetch', provider)
  const point = vi.fn<(citation: Citation | null) => void>()
  const view = render(page(1, { point }))
  fireEvent.click(view.getByRole('button', { name: '지금 해설' }))
  const tool: RecordView = { ...runningTurn, state: 'tool', version: 'opened', line: '파일 읽는 중' }
  view.rerender(page(1, { point, turn: tool }))
  await act(async () => { answer(reviewed('응답을 기다리고 있었습니다.')) })
  const activity = view.getByLabelText('한 턴 활동')
  const observations = () => Array.from(activity.querySelectorAll('dd'), dd => dd.textContent)
  expect(observations()).toEqual([runningTurn.line, tool.line])
  expect(point.mock.calls.at(-1)?.[0]?.source).toBe(runningTurn)
  const marker = view.getByRole('button', { name: '근거 1 지도에서 보기' })
  marker.focus()
  const later = { ...tool, version: 'next-call', line: '다른 도구 실행 중' }
  view.rerender(page(1, { point, turn: later }))
  expect(observations()).toEqual([runningTurn.line, later.line])
  expect(document.activeElement).toBe(marker)
  // A reconnect or a pending roster read cannot advertise a live comparison.
  view.rerender(page(1, { point, connected: false, turn: later }))
  expect(observations()).toEqual([runningTurn.line])
  view.rerender(page(1, { point, turnDistrict: {
    state: 'stale', note: null, records: [], reportRead: { records: [later] },
  } }))
  expect(observations()).toEqual([runningTurn.line])
  expect(marker.getAttribute('aria-disabled')).toBe('true')
  // A change to the timestamp or display copy is not an activity transition.
  view.rerender(page(1, { point, turn: { ...runningTurn, line: 'Waiting', at: 900 } }))
  expect(observations()).toEqual([runningTurn.line])
  expect(marker.getAttribute('aria-disabled')).toBe('false')
  view.rerender(page(1, { point, turn: { ...tool, next: 'task:new' } }))
  expect(activity.isConnected).toBe(false)
  expect(point.mock.calls.at(-1)?.[0]).toBeNull()
  expect(provider).toHaveBeenCalledTimes(1)
})

it('shows a dated report when a cited turn ends during the request, if the Keeper is still visible', async () => {
  authSession.value = makeSignedInSession()
  let release!: (response: Response) => void
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(() => new Promise(resolve => { release = resolve })))
  const point = vi.fn<(citation: Citation | null) => void>()
  const view = render(page(1, { point }))
  fireEvent.click(view.getByRole('button', { name: '지금 해설' }))
  const usingTool: RecordView = { ...runningTurn, state: 'tool', version: JSON.stringify([['tool', 'Read', 'open', 'tool-1']]) }
  view.rerender(page(1, { point, turn: usingTool }))
  view.rerender(page(1, { point, turn: null }))
  await act(async () => { release(reviewed('도구 이전 관측', [1, 2])) })
  expect(view.getByText('도구 이전 관측')).toBeTruthy()
  expect(view.getByRole('link', { name: /Keeper/ }).getAttribute('href')).toBe('#han')
  expect(view.queryByRole('button', { name: '근거 1 지도에서 보기' })).toBeNull()
  expect(view.getByRole('button', { name: '근거 2 지도에서 보기' })).toBeTruthy()
  expect(point.mock.calls.at(-1)?.[0]).toMatchObject({ number: 2, source: { key: 'memory:1' } })

  view.rerender(page(1, { point, turn: null, keeperObserved: false }))
  expect(view.queryByText('도구 이전 관측')).toBeNull()
  expect(point.mock.calls.at(-1)?.[0]).toBeNull()
})

it('holds a manual citation during refresh and moves it to a live source when that turn ends', async () => {
  authSession.value = makeSignedInSession()
  const point = vi.fn<(citation: Citation | null) => void>()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => reviewed('관측 유지', [2, 1])))
  const view = render(page(1, { point }))
  await act(async () => { fireEvent.click(view.getByRole('button', { name: '지금 해설' })) })
  const report = view.getByText('관측 유지').closest('article')!
  const details = report.querySelector('details')!
  details.open = true
  const pin = () => point.mock.calls.at(-1)?.[0]?.source.key
  expect(pin()).toBe('memory:1')
  fireEvent.click(view.getByRole('button', { name: '근거 2 지도에서 보기' }))
  expect(pin()).toBe(runningTurn.key)
  const stale: District = { state: 'stale', note: null, records: [] }
  view.rerender(page(1, { point, turnDistrict: {
    ...stale, reportRead: { records: [runningTurn], observedKeepers: new Set([runningTurn.keeper]) },
  } }))
  expect(view.getByText('관측 유지').closest('article')).toBe(report)
  expect(details.open).toBe(true)
  expect(pin()).toBe(runningTurn.key)
  view.rerender(page(1, { point }))
  expect(pin()).toBe(runningTurn.key)
  view.rerender(page(1, { point, turn: null }))
  expect(view.getByText('관측 유지').closest('article')).toBe(report)
  expect(pin()).toBe('memory:1')
  view.rerender(page(1, { point, turnDistrict: stale }))
  expect(view.queryByText('관측 유지')).toBeNull()
  expect(pin()).toBeUndefined()
})

it('keeps a question bound through tool activity and blocks it when its task link changes', () => {
  authSession.value = makeSignedInSession()
  const turn = { ...runningTurn, next: 'task:task-a' }
  const draft: Draft = { words: '어떤 일을 하고 있어?', target: { pick: { place: 'turn', key: turn.key }, records: [turn] } }
  const view = render(page(1, { turn, draft }))
  const send = () => view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement
  expect(send().disabled).toBe(false)
  const usingTool: RecordView = { ...turn, state: 'tool', version: JSON.stringify([['tool', 'Read', 'open', 'tool-1']]) }
  view.rerender(page(1, { turn: usingTool, draft }))
  expect(send().disabled).toBe(false)
  view.rerender(page(1, { turn: { ...usingTool, next: 'task:task-b' }, draft }))
  expect(send().disabled).toBe(true)
})

it('refreshes after a non-leading withdrawal or state change and ignores ordering and copy', async () => {
  vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
  const advance = async () => act(async () => { await vi.advanceTimersByTimeAsync(65_000) })
  authSession.value = makeSignedInSession()
  const sent: { evidence: { seq?: number; title?: string; state?: string }[] }[] = []
  const point = vi.fn()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    const body = JSON.parse(String(init?.body))
    sent.push(body)
    const selected = body.evidence.findIndex((row: { seq?: number; title?: string }) =>
      sent.length === 1 ? row.seq === 9 : row.title === 'second')
    return reviewed(`관측 ${sent.length}`, [selected + 1])
  }))
  const empty: District = { state: 'ready', note: null, records: [] }
  function show(revisions: number[], phase: 'Executing' | 'Completed', caption: string) {
    const scene: Scene = {
      board: empty, candle: empty, task: empty, turn: empty,
      memory: { ...empty, records: revisions.map((n): RecordView => ({
        place: 'memory', state: 'added', address: { seq: n }, version: String(n), key: `memory:${n}`, title: `r${n}`, line: '추가', at: n, href: `#${n}`,
      })) },
      goal: { ...empty, records: [
        { place: 'goal', state: 'Completed', version: 'a', key: 'goal:a', title: 'first', line: caption, at: null, href: '#a' },
        { place: 'goal', state: phase, version: 'b', key: 'goal:b', title: 'second', line: 'Goal', at: null, href: '#b' },
      ] },
    }
    return html`<${Guide} scene=${scene} pick=${null} draft=${null} compose=${vi.fn()}
      theme="항구" speaker="안내자" connected=${true} lost=${false} point=${point} />`
  }
  const view = render(show([10, 9, 8], 'Executing', '완료'))
  fireEvent.click(view.getByRole('button', { name: '실시간 해설 켜기' }))
  await advance()
  expect(view.getByText('관측 1')).toBeTruthy()
  view.rerender(show([10, 8], 'Executing', '완료'))
  expect(view.queryByText('관측 1')).toBeNull()
  await advance()
  expect(sent[1]?.evidence.map(row => row.seq)).not.toContain(9)
  expect(view.getByText('관측 2')).toBeTruthy()
  view.rerender(show([8, 10], 'Executing', 'done'))
  await advance()
  expect(sent).toHaveLength(2)
  view.rerender(show([8, 10], 'Completed', 'done'))
  expect(view.queryByText('관측 2')).toBeNull()
  await advance()
  expect(sent[2]?.evidence.find(row => row.title === 'second')?.state).toBe('completed')
  expect(view.getByText('관측 3')).toBeTruthy()
})
