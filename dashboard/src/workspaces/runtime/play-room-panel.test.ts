// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, registerWorkspaceTargets } from '../../core/auth'
import type { ObserverFrame } from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { PlayRoomPanel } from './play-room-panel'

const listeners = vi.hoisted(() => ({
  frames: new Set<(frame: ObserverFrame) => void>(),
  reconnect: new Set<() => void>(),
  resync: new Set<(reason: string) => void>(),
}))

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      listeners.frames.add(listener)
      return () => { listeners.frames.delete(listener) }
    },
    subscribeObserverReconnect: (listener: () => void) => {
      listeners.reconnect.add(listener)
      return () => { listeners.reconnect.delete(listener) }
    },
    subscribeObserverResync: (listener: (reason: string) => void) => {
      listeners.resync.add(listener)
      return () => { listeners.resync.delete(listener) }
    },
  }
})

beforeEach(() => {
  registerWorkspaceTargets([])
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

function announce(dataset: string) {
  const data = { type: 'workspace_dataset_changed', dataset, machine: 'dos', ts_unix: 1 }
  for (const listener of listeners.frames) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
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

function confirmed(call: Call, id: number) {
  const { client_id, message_id, machine, text } = call.body as {
    client_id: string; message_id: string; machine: string; text: string
  }
  const who = 'operator'
  return {
    ...page([{ ...message(id, who, text), machine }]),
    posted: { who, row_id: id, client_id, message_id, machine, text },
  }
}

function stubRoom(answer: (call: Call) => Response | Promise<Response>) {
  const calls: Call[] = []
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const call = { url: String(input), method: init?.method ?? 'GET', body: init?.body ? JSON.parse(String(init.body)) : undefined }
    calls.push(call)
    return answer(call)
  }) satisfies typeof fetch)
  return calls
}

function renderPanel() {
  return render(html`<${PlayRoomPanel} machine="dos" label="DOS" epoch=${currentSessionEpoch()} />`)
}

it('reads the room when it opens and again only when the room changes', async () => {
  const pages = [page([message(1, 'kim', '안녕하세요')]), page([message(1, 'kim', '안녕하세요'), message(2, 'operator', '왼쪽으로')])]
  const calls = stubRoom(() => json(pages.shift()))
  const view = renderPanel()
  const log = await view.findByRole('list', { name: 'DOS 대화 기록' })
  expect(within(log).getByText('kim')).toBeTruthy()
  expect(view.getByText('함께 보는 사람: kim (Keeper)')).toBeTruthy()

  await act(async () => { announce('machine_live') })
  expect(calls).toHaveLength(1)
  await act(async () => { announce('play_room') })
  await waitFor(() => expect(within(log).getByText('operator (나)')).toBeTruthy())
  expect(calls.map(call => call.url)).toEqual(['/api/v1/play/room', '/api/v1/play/room'])
  expect(calls.some(call => call.url.includes('/api/v1/play/events'))).toBe(false)
})

it('reads once more after a read that was running when the room changed', async () => {
  let releaseFirst!: () => void
  const first = new Promise<void>(resolve => { releaseFirst = resolve })
  const pages = [page([message(1, 'kim', '하나')]), page([message(1, 'kim', '하나'), message(2, 'kim', '둘')])]
  const calls = stubRoom(async () => {
    const answer = pages.shift()
    if (calls.length === 1) await first
    return json(answer)
  })
  const view = renderPanel()
  await waitFor(() => expect(calls).toHaveLength(1))
  await act(async () => { announce('play_room') })
  expect(calls).toHaveLength(1)
  await act(async () => { releaseFirst() })
  await waitFor(() => expect(calls).toHaveLength(2))
  expect(await view.findByText('둘')).toBeTruthy()
})

it('sends a line once even when the same text is sent again after a failure', async () => {
  let fail = true
  const calls = stubRoom(call => {
    if (call.method === 'GET') return json(page([]))
    if (fail) { fail = false; return json({ error: { code: 'room_unavailable', message: 'busy' } }, 503) }
    return json(confirmed(call, 3))
  })
  const view = renderPanel()
  await view.findByText('아직 대화가 없습니다.')
  const input = view.getByLabelText('DOS 대화 입력') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: '같이 해요' } })
  fireEvent.keyDown(input, { key: 'Enter' })
  await view.findByText(/전송 결과를 확인하지 못했습니다/)
  fireEvent.click(view.getByRole('button', { name: '이전 전송 확인' }))
  await view.findByText('operator (나)')

  const posts = calls.filter(call => call.method === 'POST').map(call => call.body as Record<string, unknown>)
  expect(posts).toHaveLength(2)
  expect(posts[0]).toMatchObject({ action: 'say', machine: 'dos', text: '같이 해요' })
  expect(posts[1]!.message_id).toBe(posts[0]!.message_id)
  expect(posts[1]!.client_id).toBe(posts[0]!.client_id)
  expect(input.value).toBe('')
})

it('settles the original send outside the latest page before sending a new draft', async () => {
  let attempt = 0
  const calls = stubRoom(call => {
    if (call.method === 'GET') return json(page([]))
    const reply = confirmed(call, 3)
    switch (++attempt) {
      case 1: return json(page(reply.messages))
      case 2: return json(reply, 408)
      case 3: return json(reply, 202)
      case 4: return json({ ...reply, posted: { ...reply.posted, machine: 'msx' } })
      case 5: return json({ ...reply, posted: { ...reply.posted, text: '다른 글' } })
      case 6: return json({ ...reply, posted: { ...reply.posted, row_id: 2 } })
      case 7: return json({ ...reply, viewer: 'someone-else' })
      case 8: return json({ ...reply, messages: [message(3, 'kim', '첫 줄')] })
      case 9: return json({ ...reply, messages: [message(7, 'kim', '새 소식'), message(3, 'kim', '오래된 소식')], has_more: true })
      case 10: return json({ ...reply, messages: [message(7, 'kim', '새 소식')], has_more: true })
      default: return json(confirmed(call, 8))
    }
  })
  const view = renderPanel()
  await view.findByText('아직 대화가 없습니다.')
  const input = view.getByLabelText('DOS 대화 입력') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: '첫 줄' } })
  fireEvent.keyDown(input, { key: 'Enter' })
  await view.findByText(/전송 결과를 확인하지 못했습니다/)
  expect(input.value).toBe('첫 줄')
  fireEvent.change(input, { target: { value: '' } })
  for (let next = 2; next <= 10; ++next) {
    if (next === 3) fireEvent.change(input, { target: { value: '다음 줄' } })
    const retry = view.getByRole('button', { name: '이전 전송 확인' }) as HTMLButtonElement
    expect(retry.disabled).toBe(false)
    await act(async () => { fireEvent.click(retry) })
    await waitFor(() => expect(attempt).toBe(next))
    expect(calls.at(-1)!.body).toEqual(calls[1]!.body)
    if (next < 10) expect(view.queryByRole('list')).toBeNull()
  }
  expect(await view.findByText('새 소식')).toBeTruthy()
  expect(input.value).toBe('다음 줄')
  fireEvent.click(view.getByRole('button', { name: '대화 보내기' }))
  expect(await view.findByText('다음 줄', { selector: 'li div' })).toBeTruthy()
  expect(calls.at(-1)!.body).not.toMatchObject({ message_id: (calls[1]!.body as { message_id: string }).message_id })
  expect(input.value).toBe('')
})

it('keeps what was typed while a send was on its way', async () => {
  let releasePost!: () => void
  const posted = new Promise<void>(resolve => { releasePost = resolve })
  stubRoom(async call => {
    if (call.method === 'GET') return json(page([]))
    await posted
    return json(confirmed(call, 4))
  })
  const view = renderPanel()
  await view.findByText('아직 대화가 없습니다.')
  const input = view.getByLabelText('DOS 대화 입력') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: '첫 줄' } })
  fireEvent.keyDown(input, { key: 'Enter' })
  fireEvent.change(input, { target: { value: '둘째 줄' } })
  await act(async () => { releasePost() })
  await view.findByText('operator (나)')
  expect(input.value).toBe('둘째 줄')
})

it('says the room is unreadable when its answer has the wrong shape', async () => {
  stubRoom(() => json({ messages: 'none' }))
  const view = renderPanel()
  expect((await view.findByRole('alert')).textContent).toContain('대화 응답의 형식을 읽을 수 없습니다.')
})

it('keeps the read conversation and says why a later read failed until one succeeds', async () => {
  const answers = [
    json(page([message(1, 'kim', '안녕하세요')])),
    json({ error: { code: 'room_unavailable', message: 'busy' } }, 503),
    json(page([message(1, 'kim', '안녕하세요'), message(2, 'kim', '다시 왔어요')])),
  ]
  const calls = stubRoom(() => answers.shift()!)
  const view = renderPanel()
  const log = await view.findByRole('list', { name: 'DOS 대화 기록' })
  expect(view.queryByRole('alert')).toBeNull()

  await act(async () => { announce('play_room') })
  expect((await view.findByRole('alert')).textContent).toContain('새 대화를 읽지 못해')
  expect(within(log).getByText('안녕하세요')).toBeTruthy()

  fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
  expect(await view.findByText('다시 왔어요')).toBeTruthy()
  expect(view.queryByRole('alert')).toBeNull()
  expect(calls).toHaveLength(3)
})

it('retries a send on the machine it was first sent from after the viewer switched machines', async () => {
  let fail = true
  const calls = stubRoom(call => {
    if (call.method === 'GET') return json(page([]))
    if (fail) { fail = false; return json({ error: { code: 'room_unavailable', message: 'busy' } }, 503) }
    return json(confirmed(call, 5))
  })
  const view = renderPanel()
  await view.findByText('아직 대화가 없습니다.')
  const input = view.getByLabelText('DOS 대화 입력') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: '같이 해요' } })
  fireEvent.keyDown(input, { key: 'Enter' })
  await view.findByText(/전송 결과를 확인하지 못했습니다/)

  view.rerender(html`<${PlayRoomPanel} machine="msx" label="MSX" epoch=${currentSessionEpoch()} />`)
  const moved = view.getByLabelText('MSX 대화 입력') as HTMLTextAreaElement
  expect(moved.value).toBe('같이 해요')
  fireEvent.keyDown(moved, { key: 'Enter' })
  await view.findByText('operator (나)')

  const posts = calls.filter(call => call.method === 'POST').map(call => call.body as Record<string, unknown>)
  expect(posts.map(post => post.machine)).toEqual(['dos', 'dos'])
  expect(posts[1]!.message_id).toBe(posts[0]!.message_id)
})

it('blocks same-tick double send/readOlder, aborts pending readOlder on unmount, and avoids post-unmount state writes', async () => {
  let resolvePost!: (res: Response) => void
  let resolveOlder!: (res: Response) => void
  let olderSignal: AbortSignal | undefined
  let postCount = 0
  let olderCount = 0
  const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})

  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const method = init?.method ?? 'GET'
    if (method === 'POST') {
      postCount += 1
      return new Promise<Response>((resolve) => { resolvePost = resolve })
    }
    if (url.includes('?before=')) {
      olderCount += 1
      olderSignal = init?.signal ?? undefined
      return new Promise<Response>((resolve) => { resolveOlder = resolve })
    }
    return json(page([message(10, 'kim', '최신 글')], true))
  }) satisfies typeof fetch)

  try {
    const view = renderPanel()
    const olderBtn = await view.findByRole('button', { name: '이전 대화' })
    const input = view.getByLabelText('DOS 대화 입력') as HTMLTextAreaElement
    fireEvent.change(input, { target: { value: '동시 전송' } })
    const sendBtn = view.getByRole('button', { name: '대화 보내기' })

    // Same-tick double-clicks on Send and Read Older each send only 1 request
    act(() => {
      sendBtn.click()
      sendBtn.click()
      olderBtn.click()
      olderBtn.click()
    })
    await waitFor(() => {
      expect(postCount).toBe(1)
      expect(olderCount).toBe(1)
    })

    // Unmounting while both requests are pending aborts readOlder and settles cleanly
    view.unmount()
    expect(olderSignal?.aborted).toBe(true)

    await act(async () => {
      resolveOlder(json(page([message(9, 'kim', '이전 글')], false)))
      resolvePost(json(page([message(10, 'kim', '최신 글'), message(11, 'operator', '동시 전송')], false)))
      await Promise.resolve()
    })
    expect(errorSpy).not.toHaveBeenCalled()
  } finally {
    errorSpy.mockRestore()
  }
})
