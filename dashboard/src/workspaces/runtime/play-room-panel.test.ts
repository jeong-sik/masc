// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, registerWorkspaceTargets } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { PlayRoomPanel } from './play-room-panel'

beforeEach(() => {
  registerWorkspaceTargets([])
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

const encoder = new TextEncoder()

function playEvents() {
  let source!: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller } })
  return {
    response: new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }),
    change(change: string) {
      source.enqueue(encoder.encode('event: play\ndata: ' + JSON.stringify({ change }) + '\n\n'))
    },
  }
}

const json = (value: unknown, status = 200) =>
  new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } })

const message = (id: number, who: string, text: string) =>
  ({ id, at: 1_765_000_000 + id, who, speaker: who === 'kim' ? 'keeper' : 'participant', machine: 'dos', text })

const page = (messages: unknown[], hasMore = false) => ({
  viewer: 'operator',
  messages,
  members: [{ name: 'kim', speaker: 'keeper', machine: 'dos', seen_at: 1 }],
  has_more: hasMore,
  presence_seconds: 60,
})

type Call = { readonly url: string; readonly method: string; readonly body: unknown }

function stubRoom(answer: (call: Call) => Response, events = playEvents()) {
  const calls: Call[] = []
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url.includes('/api/v1/play/events')) return events.response
    const call = { url, method: init?.method ?? 'GET', body: init?.body ? JSON.parse(String(init.body)) : undefined }
    calls.push(call)
    return answer(call)
  }) satisfies typeof fetch)
  return { calls, events }
}

function renderPanel() {
  return render(html`<${PlayRoomPanel} machine="dos" label="DOS" epoch=${currentSessionEpoch()} />`)
}

it('reads the room when the stream opens and again when the room changes', async () => {
  const pages = [page([message(1, 'kim', '안녕하세요')]), page([message(1, 'kim', '안녕하세요'), message(2, 'operator', '왼쪽으로')])]
  const { calls, events } = stubRoom(() => json(pages.shift()))
  const view = renderPanel()
  await act(async () => { events.change('snapshot') })
  const log = await view.findByRole('list', { name: 'DOS 대화 기록' })
  expect(within(log).getByText('kim')).toBeTruthy()
  expect(view.getByText('함께 보는 사람: kim (Keeper)')).toBeTruthy()

  await act(async () => { events.change('machine') })
  expect(calls).toHaveLength(1)
  await act(async () => { events.change('room') })
  await waitFor(() => expect(within(log).getByText('operator (나)')).toBeTruthy())
  expect(calls.map(call => call.url)).toEqual(['/api/v1/play/room', '/api/v1/play/room'])
})

it('sends a line once even when the same text is sent again after a failure', async () => {
  let fail = true
  const { calls, events } = stubRoom(call => {
    if (call.method === 'GET') return json(page([]))
    if (fail) { fail = false; return json({ error: { code: 'room_unavailable', message: 'busy' } }, 503) }
    return json(page([message(3, 'operator', '같이 해요')]))
  })
  const view = renderPanel()
  await act(async () => { events.change('snapshot') })
  await view.findByText('아직 대화가 없습니다.')
  const input = view.getByLabelText('DOS 대화 입력')
  fireEvent.change(input, { target: { value: '같이 해요' } })
  fireEvent.keyDown(input, { key: 'Enter' })
  await view.findByText(/보내지 못했습니다/)
  fireEvent.click(view.getByRole('button', { name: '대화 보내기' }))
  await view.findByText('operator (나)')

  const posts = calls.filter(call => call.method === 'POST').map(call => call.body as Record<string, unknown>)
  expect(posts).toHaveLength(2)
  expect(posts[0]).toMatchObject({ action: 'say', machine: 'dos', text: '같이 해요' })
  expect(posts[1]!.message_id).toBe(posts[0]!.message_id)
  expect(posts[1]!.client_id).toBe(posts[0]!.client_id)
  expect((input as HTMLTextAreaElement).value).toBe('')
})

it('says the room is unreadable when its answer has the wrong shape', async () => {
  const { events } = stubRoom(() => json({ messages: 'none' }))
  const view = renderPanel()
  await act(async () => { events.change('snapshot') })
  expect((await view.findByRole('alert')).textContent).toContain('대화 응답의 형식을 읽을 수 없습니다.')
})
