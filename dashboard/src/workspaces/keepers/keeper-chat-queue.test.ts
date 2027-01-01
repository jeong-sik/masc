// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { observerConnected, startObserverStream } from '../../core/observer'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { finishObserver, makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the queue of a Keeper chat', () => {
  setUpKeeperScreens()

  it('shows requests beyond the first queue page and keeps the previous rows when refresh fails', async () => {
    let queueUnavailable = false
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        const cursor = url.searchParams.get('after_sequence')
        if (queueUnavailable && cursor === '100') return Response.json({ error: 'queue unavailable' }, { status: 503 })
        if (cursor === '101') return Response.json(queuedOperations())
        if (cursor === '100') return Response.json(queuedOperations([101]))
        return Response.json(queuedOperations(Array.from({ length: 100 }, (_, index) => index + 1)))
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    })
    vi.stubGlobal('fetch', mockFetch)
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    // 101 queued operations start collapsed to a 1-line summary bar; expand to inspect all pages
    await chat.findByText('대화 대기열 101건')
    expect(mockFetch.mock.calls.map(([input]) => String(input))).toContain(
      '/api/v1/keepers/code-reviewer-sister/chat/operations?state=queued&after_sequence=100',
    )
    fireEvent.click(chat.getByTestId('chat-queue-toggle'))
    await chat.findByText('Pending request 101')

    queueUnavailable = true
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await chat.findByText('이전에 조회한 대기열입니다.')
    expect(chat.getByText('Pending request 101')).toBeTruthy()
    expect(chat.getAllByRole('button', { name: '취소' }).every(button => button.hasAttribute('disabled'))).toBe(true)

    queueUnavailable = false
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await waitFor(() => {
      expect(chat.getAllByRole('button', { name: '취소' }).every(button => !button.hasAttribute('disabled'))).toBe(true)
    })
    expect(chat.getByText('Pending request 101')).toBeTruthy()
  })

  it('offers a queue retry after an initial read fails without hiding chat history', async () => {
    let queueUnavailable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        return queueUnavailable
          ? Response.json({ error: 'queue unavailable' }, { status: 503 })
          : Response.json(queuedOperations(url.searchParams.has('after_sequence') ? [] : [7]))
      }
      return Response.json({
        messages: [{ id: 'history', role: 'user', content: 'Saved chat history', ts: 1 }],
        has_more: false,
        next_cursor: null,
      })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await chat.findByText('Saved chat history')
    await chat.findByText('대기열을 불러오지 못했습니다.')

    queueUnavailable = false
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await chat.findByText('Pending request 7')
    expect(chat.getByText('Saved chat history')).toBeTruthy()
  })

  it('discards queue rows when the workspace session changes with the same Keeper name', async () => {
    let respondToNewWorkspace!: (response: Response) => void
    const nextWorkspace = new Promise<Response>((resolve) => {
      respondToNewWorkspace = resolve
    })
    let changed = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        if (url.searchParams.has('after_sequence')) return Response.json(queuedOperations())
        return changed ? nextWorkspace : Response.json(queuedOperations([1]))
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await chat.findByText('Pending request 1')

    act(() => {
      changed = true
      bumpSessionEpoch()
    })
    await waitFor(() => expect(chat.queryByText('Pending request 1')).toBeNull())
    expect(chat.queryByRole('button', { name: '취소' })).toBeNull()
    respondToNewWorkspace(Response.json(queuedOperations([2])))
    await chat.findByText('Pending request 2')
  })

  it('keeps the previous Keeper queue hidden if the next Keeper read fails in the same session', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/next-keeper/chat/operations')) {
        return Response.json({ error: 'queue unavailable' }, { status: 503 })
      }
      if (url.pathname.endsWith('/chat/operations')) {
        return Response.json(queuedOperations(url.searchParams.has('after_sequence') ? [] : [1]))
      }
      return Response.json({ messages: [], rows: [] })
    }))
    const onInspect = vi.fn()
    const onMutated = vi.fn()
    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${onInspect} onMutated=${onMutated} />`,
    )
    await chat.findByText('Pending request 1')

    const keeper = makeRosterKeeper({ name: 'next-keeper' })
    chat.rerender(html`<${KeeperChatTab} keeper=${keeper} onInspect=${onInspect} onMutated=${onMutated} />`)
    expect(chat.queryByText('Pending request 1')).toBeNull()
    await chat.findByText('대기열을 불러오지 못했습니다.')
    expect(chat.queryByText('Pending request 1')).toBeNull()
    expect(chat.queryByRole('button', { name: '취소' })).toBeNull()
  })

  it('replaces a pending queue read while leaving the concurrent history read in flight', async () => {
    const held = new Map<string, {
      signal: AbortSignal | null | undefined
      respond: (response: Response) => void
    }>()
    let queueCount = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        if (url.searchParams.has('after_sequence')) return Response.json(queuedOperations())
        queueCount += 1
        if (queueCount === 1) return Response.json(queuedOperations([1]))
        if (queueCount === 2) return new Promise<Response>((respond) => held.set('queue', { signal: init?.signal, respond }))
        return Response.json(queuedOperations([7]))
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        return new Promise<Response>((respond) => held.set('history', { signal: init?.signal, respond }))
      }
      return Response.json({ rows: [] })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const refreshBtn = await chat.findByRole('button', { name: '대기열 새로고침' })
    fireEvent.click(refreshBtn)
    await waitFor(() => expect(held.size).toBe(2))

    fireEvent.click(refreshBtn)
    await chat.findByText(/Pending request 7/)
    expect(held.get('queue')?.signal?.aborted).toBe(true)
    expect(held.get('history')?.signal?.aborted).toBe(false)

    await act(async () => {
      held.get('queue')?.respond(Response.json(queuedOperations([5])))
      held.get('history')?.respond(Response.json({
        messages: [{ id: 'history', role: 'user', content: 'Saved chat history', ts: 1 }],
      }))
    })
    await chat.findByText('Saved chat history')
    expect(chat.queryByText(/Pending request 5/)).toBeNull()
    expect(chat.getByText(/Pending request 7/)).toBeTruthy()
  })

  it('says that what waits could not be read, and keeps the list from before as such', async () => {
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    const row = {
      keeper_name: 'code-reviewer-sister', source: 'event_queue_pending', waiting_on: 'board_signal',
      what: 'Board 알림 대기', next_action: '', since: null, due_at: null,
      detail: { source_ref: 'c'.repeat(64), source_incarnation: '1' },
    }
    const list = (rows: readonly object[]) => Response.json({ total_row_count: rows.length, oldest_age_seconds: null, rows })
    // One row without what it waits on makes the whole list unreadable.
    const answers = [
      () => list([row, { ...row, waiting_on: undefined }]),
      () => list([row]),
      () => Response.json({ error: 'inventory is away' }, { status: 500 }),
      () => Response.json({ error: 'not yours' }, { status: 403 }),
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observer = c } }), { headers: observerHeaders })
      }
      if (url.includes('/waiting-inventory')) return answers.shift()!()
      if (url.includes('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    }))
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const change = () => observer!.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
        type: 'keeper_waiting_inventory_changed', keeper_name: 'code-reviewer-sister', queue_kind: 'event_queue',
      })}\n\n`))
      const problem = () => chat.queryByTestId('chat-waiting-problem')?.textContent?.trim()
      const strip = () => chat.queryByTestId('chat-waiting-strip')

      await waitFor(() => expect(problem()).toMatch(/^기다리는 일을 읽지 못했습니다/))
      expect(strip()).toBeNull()
      change()
      await waitFor(() => expect(strip()?.textContent).toContain('Board 알림 대기'))
      expect(problem()).toBeUndefined()
      expect(strip()?.querySelector('button')).toBeTruthy()
      change()
      await waitFor(() => expect(problem()).toBe('기다리는 일을 읽지 못했습니다: inventory is away 아래는 그 전에 읽은 목록입니다.'))
      expect(strip()?.textContent).toContain('Board 알림 대기')
      // The previous inventory can be read but cannot authorize a write.
      expect(strip()?.querySelector('button')).toBeNull()
      // A manual read can recover even if no further change is announced.
      // Who may no longer read the list does not keep it.
      fireEvent.click(chat.getByRole('button', { name: '대기 목록 다시 읽기' }))
      await waitFor(() => expect(strip()).toBeNull())
      expect(problem()).toBe('기다리는 일을 읽지 못했습니다: not yours')
    } finally {
      await finishObserver(observer, stream)
    }
  })

  it.each(['refused', 'not confirmed'])('waits for a post-write list after a %s cancellation, ignoring an older read', async outcome => {
    const keeper = makeRosterKeeper()
    const event = (id: string) => ({ source_ref: id.repeat(64), source_incarnation: '1' })
    const list = (ids: string[]) => {
      const members = ids.map(event)
      const rows = ids.length ? [{
        keeper_name: keeper.name, source: 'event_queue_pending', waiting_on: 'board_signal',
        what: 'Board 알림 대기', next_action: '', since: null, due_at: null,
        detail: { ...members[0], group_count: members.length, group_members: members },
      }] : []
      return Response.json({ rows, total_row_count: rows.length, oldest_age_seconds: null })
    }
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let finishSecond!: (response: Response) => void
    let reads = 0
    let finishOldRead!: (response: Response) => void
    let finishLatest!: (response: Response) => void
    let oldSignal: AbortSignal | null | undefined
    const sent: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observer = c } }), { headers: observerHeaders })
      }
      if (url.includes('/waiting-inventory')) {
        switch (++reads) {
          case 1: return list(['a', 'b', 'c'])
          case 2:
            oldSignal = init?.signal
            return new Promise<Response>(resolve => { finishOldRead = resolve })
          case 3: return new Promise<Response>(resolve => { finishLatest = resolve })
          default: return list([])
        }
      }
      if (url.endsWith('/events/operator')) {
        const operation = JSON.parse(String(init?.body))
        sent.push(operation.source_ref)
        if (sent.length === 2) return new Promise<Response>(resolve => { finishSecond = resolve })
        return Response.json({
          schema: 'keeper_event_queue.operator.result.v1', keeper_name: keeper.name, ok: true, operation,
          result: { status: 'applied', transition_id: 'transition-' + sent.length }, audit: { recorded: true },
        })
      }
      if (url.includes('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    }))
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const strip = await chat.findByTestId('chat-waiting-strip')
      const button = () => strip.querySelector('button')!
      fireEvent.click(button())
      await waitFor(() => expect(sent).toEqual([event('a').source_ref, event('b').source_ref]))
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
        type: 'keeper_waiting_inventory_changed', keeper_name: keeper.name, queue_kind: 'event_queue',
      })}\n\n`))
      await waitFor(() => expect(reads).toBe(2))
      await act(async () => {
        finishSecond(outcome === 'refused' ? Response.json({ error: 'busy' }, { status: 409 }) : Response.json({}))
      })
      await waitFor(() => expect(reads).toBe(3))
      expect(oldSignal?.aborted).toBe(true)
      expect(button().disabled).toBe(true)
      fireEvent.click(button())
      await act(async () => { finishOldRead(list(['a', 'b', 'c'])) })
      expect(button().disabled).toBe(true)
      fireEvent.click(button())
      expect(sent).toHaveLength(2)
      await act(async () => { finishLatest(list(['c'])) })
      await waitFor(() => expect(button().disabled).toBe(false))
      fireEvent.click(button())
      await waitFor(() => expect(chat.queryByTestId('chat-waiting-strip')).toBeNull())
      expect(sent).toEqual(['a', 'b', 'c'].map(id => event(id).source_ref))
    } finally {
      await finishObserver(observer, stream)
    }
  })

  it('does not flash an empty queue strip open during background observer queue refreshes', async () => {
    let observerCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    const encoder = new TextEncoder()
    let queueCalls = 0
    let resolveSecondQueue!: (r: Response) => void
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observerCtrl = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/operations')) {
        queueCalls += 1
        if (queueCalls === 1) return Response.json(queuedOperations())
        return new Promise<Response>((resolve) => { resolveSecondQueue = resolve })
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null, rows: [] })
    }))

    // Connect observer BEFORE mounting KeeperChatTab so queueCalls=2 is triggered strictly by the SSE frame.
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      await waitFor(() => expect(queueCalls).toBe(1))
      await waitFor(() => expect(chat.container.querySelector('.kp-queue-strip')).toBeNull())

      observerCtrl!.enqueue(encoder.encode(
        `data: ${JSON.stringify({
          type: 'keeper_waiting_inventory_changed',
          keeper_name: 'code-reviewer-sister',
          queue_kind: 'chat_operation',
        })}\n\n`,
      ))
      await waitFor(() => expect(queueCalls).toBe(2))
      // Queue strip stays closed (0px) while refreshing an empty queue in the background.
      expect(chat.container.querySelector('.kp-queue-strip')).toBeNull()
      resolveSecondQueue(Response.json(queuedOperations()))
      await waitFor(() => expect(chat.container.querySelector('.kp-queue-strip')).toBeNull())
    } finally {
      await finishObserver(observerCtrl, stream)
    }
  })

  it.each([
    { button: '맨 앞으로', patch: { request_id: 'another' }, acknowledged: false },
    { button: '맨 앞으로', patch: { prioritized: false }, acknowledged: false },
    { button: '맨 앞으로', patch: { signalled: true }, acknowledged: false },
    { button: '맨 앞으로', patch: { keeper_name: 'other' }, acknowledged: false },
    { button: '맨 앞으로', patch: {}, acknowledged: true },
    { button: '뒤로', patch: { mutation: 'cancel' }, acknowledged: false },
    { button: '뒤로', patch: { state: 'Running' }, acknowledged: false },
    { button: '뒤로', patch: { sequence: '1' }, acknowledged: false },
    { button: '뒤로', patch: { sequence: '2' }, acknowledged: false },
    { button: '뒤로', patch: { sequence: '03' }, acknowledged: false },
    { button: '뒤로', patch: { sequence: '9223372036854775808' }, acknowledged: false },
    { button: '뒤로', patch: {}, acknowledged: true },
  ])('checks $button against the submitted operation and rereads without replaying %j', async ({ button, patch, acknowledged }) => {
    const keeper = makeRosterKeeper()
    const writes: string[] = []
    const queue = queuedOperations([1, 2])
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname, searchParams } = new URL(String(input), 'http://localhost')
      if (pathname.endsWith('/chat/operations')) {
        return Response.json(searchParams.has('after_sequence') || writes.length ? queuedOperations() : queue)
      }
      if (pathname.endsWith('/turn/run-next')) {
        writes.push(JSON.parse(String(init?.body)).request_id)
        return Response.json({
          keeper_name: keeper.name, prioritized: true, request_id: 'queued-1', signalled: false, detail: 'queued', ...patch,
        })
      }
      if (pathname.endsWith('/queued-1/move-to-end')) {
        writes.push('queued-1')
        return Response.json({ ...queue.operations[0], keeper_name: keeper.name, mutation: 'move_to_end', sequence: '3', ...patch })
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    })
    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click(await chat.findByTestId('chat-queue-toggle'))
    fireEvent.click(chat.getAllByRole('button', { name: button })[0]!)
    await waitFor(() => expect(chat.queryByTestId('chat-queue-toggle')).toBeNull())
    expect(writes).toEqual(['queued-1'])
    expect(chat.queryByTestId('chat-queue-mutation-error') !== null).toBe(!acknowledged)
  })

  it('allows queueing follow-up messages mid-stream, bare /btw, and run-next on queued items', async () => {
    const streamCalls: Record<string, unknown>[] = []
    const runNextCalls: Record<string, unknown>[] = []
    let releaseFirstStream: () => void = () => {}
    let firstAborted = false
    const encoder = new TextEncoder()

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return new Response(JSON.stringify({ messages: [], has_more: false, next_cursor: null }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/chat/operations')) {
        const body = url.includes('after_sequence=')
          ? queuedOperations([])
          : queuedOperations([1], () => 'Queued task')
        return new Response(JSON.stringify(body), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/turn/run-next')) {
        runNextCalls.push(JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>)
        return new Response(JSON.stringify({
          keeper_name: 'code-reviewer-sister', request_id: 'queued-1',
          prioritized: true, signalled: false, detail: 'queued with priority',
        }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamCalls.push(parsed)
        if (streamCalls.length === 1) {
          init?.signal?.addEventListener('abort', () => { firstAborted = true })
          const body = new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(encoder.encode(
                `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'First partial' })}\n\n`,
              ))
              releaseFirstStream = () => {
                controller.enqueue(encoder.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                controller.close()
              }
            },
          })
          return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
        }
        const acceptSse = `data: ${JSON.stringify(
          runStarted({ operationId: String(parsed.request_id), state: 'Queued', queuedCount: 2 }),
        )}\n\n`
        return new Response(acceptSse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText, getByRole, findByRole, findByTestId } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    // 1. Expand default-collapsed queue strip, then run-next triggers POST /api/v1/keepers/turn/run-next
    fireEvent.click(await findByTestId('chat-queue-toggle'))
    const runNextBtn = await findByRole('button', { name: '맨 앞으로' })
    fireEvent.click(runNextBtn)
    await waitFor(() => expect(runNextCalls.length).toBe(1))
    expect(runNextCalls[0]).toEqual({ name: 'code-reviewer-sister', request_id: 'queued-1' })

    // 2. Start streaming first turn
    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First turn' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(container.textContent).toContain('First partial'))

    // 3. Queue a second message while first turn is STILL streaming (must NOT abort first stream)
    fireEvent.input(input, { target: { value: 'Follow-up queued mid-stream' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamCalls.length).toBe(2))
    await waitFor(() => expect(getByRole('button', { name: '보내기 ↵' }).hasAttribute('disabled')).toBe(false))
    expect(streamCalls[1]!.message).toBe('Follow-up queued mid-stream')
    expect(firstAborted).toBe(false)

    // 4. Bare `/btw` opens the side-query box instead of sending `/btw` to Keeper
    fireEvent.input(input, { target: { value: '/btw' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(container.textContent).toContain('질문과 답변은 Keeper 대화에 기록됩니다.'))
    expect(streamCalls.length).toBe(2)

    releaseFirstStream()
    await waitFor(() => expect(getActiveViewStreamKey()).toBeNull())
  })
})
