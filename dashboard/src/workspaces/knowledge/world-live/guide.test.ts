// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { html } from '../../../lib/html'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { Guide, type Citation } from './guide'
import type { District, RecordView, Scene } from './scene'

function page(seq: number, connected = true, preview = '기다리는 중') {
  const empty: District = { state: 'ready', note: null, records: [] }
  const scene: Scene = {
    board: empty, candle: empty, goal: empty, task: empty,
    turn: { ...empty, records: [{ place: 'turn', key: 'one-turn', title: 'han', line: preview, at: 10, href: '#han' }] },
    memory: { ...empty, records: [{
      place: 'memory', key: `memory:${seq}`, title: `기록 ${seq}`, line: '추가', at: seq, href: '#memory',
    }] },
  }
  return html`<${Guide} scene=${scene} pick=${null} theme="촛불지" speaker="사관" connected=${connected} lost=${!connected} point=${vi.fn()} />`
}

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('never starts an old scene request with a replacement administrator session', async () => {
  vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] })
  authSession.value = makeSignedInSession()
  const provider = vi.fn<typeof fetch>(async () => Response.json({ text: '관측', sources: [1], runtime_id: 'one' }))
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
  const keeper: RecordView = { place: 'turn', key: 'dawn', title: 'dawn', line: '준비', at: 12, href: '#dawn' }
  function show(id: string) {
    const scene: Scene = {
      board: empty, candle: empty, goal: empty, memory: empty,
      turn: { ...empty, records: [keeper] },
      task: { ...empty, records: [{ place: 'task', key: id, title: id, line: '진행', at: 15, href: '#task' }] },
    }
    return html`<${Guide} scene=${scene} pick=${null} theme="항구" speaker="안내자" connected=${true} lost=${false} point=${point} />`
  }
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => Response.json({
    text: '이곳의 일', sources: [1, 2], runtime_id: 'one',
  })))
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
  const sent: string[] = []
  let release!: (response: Response) => void
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    sent.push(String(init?.body))
    return new Promise<Response>(resolve => { release = resolve })
  }))
  const view = render(page(1))
  fireEvent.click(view.getByRole('button', { name: '실시간 해설 켜기' }))
  await advance()
  view.rerender(page(2))
  view.rerender(page(3))
  await advance()
  expect(sent).toHaveLength(1)
  const answer = () => Response.json({ text: '관측', sources: [1], runtime_id: 'one' })
  await act(async () => { release(answer()) })
  await advance()
  expect(sent).toHaveLength(2)
  expect(sent[1]).toContain('기록 3')
  await act(async () => { release(answer()) })
  view.rerender(page(3, true, '답변 수신 중'))
  await advance()
  view.rerender(page(4, false))
  await advance()
  expect(sent).toHaveLength(2)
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
  expect(sent[3]).toContain('기록 4')
  fireEvent.click(view.getByRole('button', { name: '중단' }))
  await act(async () => { release(answer()) })
  view.rerender(page(5))
  await advance()
  expect(sent).toHaveLength(4)
  expect(view.queryByText('관측')).toBeNull()
})
