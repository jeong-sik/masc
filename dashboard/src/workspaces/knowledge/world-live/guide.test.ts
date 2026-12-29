// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { html } from '../../../lib/html'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { Guide } from './guide'
import type { District, Scene } from './scene'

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
