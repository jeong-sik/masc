// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor, within } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { observerConnected, startObserverStream } from '../../core/observer'
import { decodeChatJournalPage, reconstructJournalReply } from './chat-reply-journal'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { finishObserver, makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('a reply whose stream was cut', () => {
  setUpKeeperScreens()

  it('reconstructs cut-reply chat events respecting Cut_reply monotonic ownership & event_error', () => {
    const recovered = reconstructJournalReply([
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'stale attempt ', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 1 } },
      { kind: 'runtime_attempt_started' },
      // Late superseded chunk from closed (0, 1) must be dropped without wiping attempt 2
      { kind: 'text_delta', text: 'late stale', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 1 } },
      { kind: 'text_delta', text: 'final ', owner: { kind: 'observed_response', contentGeneration: 1, streamScope: 0 } },
      // Older generation chunk arriving after (1, 0) must be dropped without wiping 'final '
      { kind: 'text_delta', text: 'out-of-order', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 2 } },
      { kind: 'text_delta', text: 'answer', owner: { kind: 'observed_response', contentGeneration: 1, streamScope: 0 } },
      { kind: 'run_finished' },
    ])
    expect(recovered).toEqual({
      text: 'final answer', finished: true, lastRunFinished: true, error: null, executionId: null,
    })

    // Server journal tag `event_error` must decode as error and fail recovery
    const errPage = decodeChatJournalPage(
      {
        has_more: false,
        events: [
          { event: { type: 'run_started' } },
          { event: { type: 'batch_bound', operation_id: 'op-err-1', execution_id: 'op-batch-leader' } },
          { event: { type: 'batch_bound', operation_id: 'other-op', execution_id: 'other-batch' } },
          { event: { type: 'event_error', detail: 'provider_timeout' } },
        ],
      },
      'op-err-1',
    )
    expect(reconstructJournalReply(errPage.events)).toEqual({
      text: '',
      finished: false,
      lastRunFinished: false,
      error: 'provider_timeout',
      executionId: 'op-batch-leader',
    })
  })

  it('reads a journal text row by its response, and one without as server text', () => {
    const page = decodeChatJournalPage(
      {
        has_more: false,
        events: [
          { event: { type: 'text_delta', delta: 'observed', response: { content_generation: 2, stream_scope: 1 } } },
          { event: { type: 'text_delta', delta: 'server' } },
        ],
      },
      'op-owner',
    )
    expect(page.events).toEqual([
      { kind: 'text_delta', text: 'observed', owner: { kind: 'observed_response', contentGeneration: 2, streamScope: 1 } },
      { kind: 'text_delta', text: 'server', owner: { kind: 'server_text' } },
    ])
    // A bare stream_scope is the older journal format, and a response that
    // does not read is no owner: the page is refused, not read as server text.
    for (const event of [
      { type: 'text_delta', delta: 'older', stream_scope: 3 },
      { type: 'text_delta', delta: 'broken', response: { content_generation: 2 } },
      { type: 'text_delta', delta: 'negative', response: { content_generation: -1, stream_scope: 0 } },
    ]) {
      expect(() => decodeChatJournalPage({ has_more: false, events: [{ event }] }, 'op-owner')).toThrow()
    }
  })

  it('recovers the last continuation after a checkpoint turn ends', () => {
    const owner = { kind: 'server_text' as const }
    expect(reconstructJournalReply([
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'checkpoint', owner },
      { kind: 'run_finished' },
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'partial continuation', owner },
      { kind: 'error', detail: 'continuation failed' },
    ])).toEqual({
      text: 'partial continuation', finished: false, lastRunFinished: false, error: 'continuation failed', executionId: null,
    })
  })

  it('reads a reply from the journal when its stream is cut', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exactOperation) return json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id: decodeURIComponent(exactOperation[1]!),
        state: 'Running',
      })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        // Cut mid-stream without RUN_FINISHED!
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial' })}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/chat/events')) {
        return json({
          schema: 'masc.keeper_chat_events.v2',
          has_more: false,
          next_since_seq: 1,
          events: [
            { event: { type: 'RUN_STARTED' } },
            { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Full recovered reply', response: { content_generation: 0, stream_scope: 0 } } },
          ],
        })
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Trigger cut stream' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => expect(chat.container.textContent).toContain('Full recovered reply'))
  })

  it('reconciles pre-acceptance main-turn transport drop against /chat/events and converges to Cut_recovered when server persisted it', async () => {
    let submittedOpId: string | null = null
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exactOperation) return json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id: decodeURIComponent(exactOperation[1]!),
        state: 'Succeeded',
      })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        submittedOpId = typeof body.request_id === 'string' ? body.request_id : null
        throw new TypeError('network reset before first frame')
      }
      if (url.includes('/chat/events')) {
        expect(submittedOpId).toBeTruthy()
        expect(url).toContain(`operation_id=${encodeURIComponent(submittedOpId!)}`)
        return json({
          schema: 'masc.keeper_chat_events.v2',
          has_more: false,
          events: [
            { event: { type: 'RUN_STARTED' } },
            { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Persisted before drop', response: { content_generation: 0, stream_scope: 0 } } },
            { event: { type: 'RUN_FINISHED' } },
          ],
        })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Check persistence' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => {
      expect(chat.container.textContent).toContain('Persisted before drop')
      expect(chat.container.textContent).toContain('복구됨')
    })
    expect(chat.container.textContent).not.toContain('전송 실패')
    chat.unmount()
  })

  it('reopens an ACK-less original by exact request ID before any history row exists', async () => {
    let submittedOpId: string | undefined
    let postCount = 0
    let observedState: 'Queued' | 'Succeeded' | undefined
    const requestedIds: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
        status, headers: { 'Content-Type': 'application/json' },
      })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        requestedIds.push(decodeURIComponent(exact[1]!))
        return observedState
          ? json({ schema: 'masc.keeper_chat_operation.v1', operation_id: submittedOpId, state: observedState })
          : json({ code: 'unknown_operation' }, 404)
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        postCount += 1
        submittedOpId = JSON.parse(String(init?.body)).request_id as string
        return new Response('', { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/chat/events')) return json({ code: 'journal_offline' }, 503)
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const keeper = makeRosterKeeper({ name: 'ack-loss-original-fixture' })
    const mount = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const first = mount()
    const input = first.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Original request after ACK loss' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(submittedOpId).toBeTruthy()
      expect(requestedIds).toEqual([submittedOpId])
      expect(first.container.textContent).toContain('수락 여부 확인 중')
    })
    expect(first.container.textContent).not.toContain('전송 실패')
    expect(first.container.querySelector('article.kp-msg[data-delivery-state="Failed"]')).toBeNull()
    first.unmount()

    observedState = 'Queued'
    const reopened = mount()
    await waitFor(() => {
      expect(requestedIds).toEqual([submittedOpId, submittedOpId])
      expect(reopened.container.textContent).toContain('Original request after ACK loss')
      expect(reopened.container.textContent).toContain('전송 대기')
    })
    expect(postCount).toBe(1)
    expect(mockFetch.mock.calls.some(([url]) => String(url).includes('/chat/events'))).toBe(false)
    reopened.unmount()

    observedState = 'Succeeded'
    const finished = mount()
    await waitFor(() => {
      expect(requestedIds).toEqual([submittedOpId, submittedOpId, submittedOpId])
      expect(finished.container.querySelector('article.kp-msg[data-delivery-state="Delivered"]')).not.toBeNull()
      expect(finished.container.textContent).not.toContain('전송 대기')
    })
    expect(finished.container.textContent).not.toContain('복구됨')
    finished.unmount()

    const beforeHistory = mount()
    expect(beforeHistory.getByText('Original request after ACK loss')).toBeTruthy()
    expect(beforeHistory.container.querySelector('article.kp-msg[data-delivery-state="Delivered"]')).not.toBeNull()
    expect(postCount).toBe(1)
    beforeHistory.unmount()
    bumpSessionEpoch()
  })

  it('reconciles truncated follow-up enqueue via /chat/operations and distinguishes confirmed HTTP rejection', async () => {
    const enc = new TextEncoder()
    let releaseMain!: () => void
    let streamCount = 0
    let followUpOpId: string | null = null
    const onMutated = vi.fn()

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) {
        if (followUpOpId && !url.includes('after_sequence=')) {
          return json({
            schema: 'masc.keeper_chat_operations.list.v1',
            state: 'Queued',
            operations: [{
              schema: 'masc.keeper_chat_operation.v1',
              operation_id: followUpOpId,
              sequence: '1',
              created_at: 100,
              state: 'Queued',
              input: {
                schema: 'masc.keeper_chat_operation.input.v1',
                message: 'Follow-up persisted',
                user_blocks: [{ type: 'text', text: 'Follow-up persisted' }],
                turn_instructions: null,
                surface_context: null,
                attachments: [],
              },
            }],
          })
        }
        return json(queuedOperations())
      }
      if (url.includes('/chat/events')) {
        return json({ schema: 'masc.keeper_chat_events.v2', has_more: false, events: [] })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(enc.encode(`data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working...' })}\n\n`))
                releaseMain = () => {
                  c.enqueue(enc.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                  c.close()
                }
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        if (streamCount === 2) {
          // Server persisted followUpOpId into the queue, but proxy dropped SSE before ACCEPTED
          followUpOpId = typeof body.request_id === 'string' ? body.request_id : null
          return new Response(new ReadableStream({ start(c) { c.close() } }), {
            status: 200,
            headers: { 'Content-Type': 'text/event-stream' },
          })
        }
        // Confirmed HTTP 503 rejection on third submit
        return Response.json({ error: 'queue limit reached' }, { status: 429 })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${onMutated} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement

    // 1. Start main streaming turn
    fireEvent.input(input, { target: { value: 'Long running turn' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(chat.container.textContent).toContain('Working...'))

    // 2. Submit queued follow-up whose SSE drops before ACCEPTED, but server queued it
    fireEvent.input(input, { target: { value: 'Follow-up persisted' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(onMutated).toHaveBeenCalled()
      expect(chat.container.textContent).toContain('Follow-up persisted')
      expect(chat.container.textContent).toContain('전송 대기')
    })
    expect(chat.container.textContent).not.toContain('전송 실패')

    // 3. Another queued follow-up explicitly rejected with HTTP 429 goes back to the box
    fireEvent.input(input, { target: { value: 'Follow-up rejected' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(chat.container.textContent).toContain('queue limit reached')
      expect(input.value).toBe('Follow-up rejected')
    })

    releaseMain()
    chat.unmount()
  })

  it('skips in-flight queued follow-up during observer delivery polls and clears uncertainty on acceptance or rejection', async () => {
    const enc = new TextEncoder()
    const frame = (event: object) => enc.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
      status, headers: { 'Content-Type': 'application/json' },
    })
    const countMatches = (haystack: string, needle: string) =>
      haystack.split(needle).length - 1

    let observerCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    let releaseMain: (() => void) | undefined
    let resolveFollowUp1!: (res: Response) => void
    let resolveFollowUp2!: (res: Response) => void
    let streamCount = 0
    let followUp1OpId: string | null = null
    let followUp2OpId: string | null = null
    let historyCalls = 0
    let queueCalls = 0
    const exactOpLookups: string[] = []
    const keeper = makeRosterKeeper({ name: 'in-flight-followup-fixture' })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observerCtrl = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        historyCalls += 1
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        exactOpLookups.push(decodeURIComponent(exact[1]!))
        return json({ code: 'unknown_operation' }, 404)
      }
      if (url.includes('/chat/operations')) {
        queueCalls += 1
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working on active turn...' }))
                releaseMain = () => {
                  c.enqueue(frame(runFinished()))
                  c.close()
                }
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        if (streamCount === 2) {
          followUp1OpId = typeof body.request_id === 'string' ? body.request_id : null
          return new Promise<Response>((resolve) => { resolveFollowUp1 = resolve })
        }
        followUp2OpId = typeof body.request_id === 'string' ? body.request_id : null
        return new Promise<Response>((resolve) => { resolveFollowUp2 = resolve })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const observerStream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    let chat: ReturnType<typeof render> | undefined
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      await waitFor(() => expect(historyCalls).toBeGreaterThanOrEqual(1))
      await waitFor(() => expect(queueCalls).toBeGreaterThanOrEqual(1))

      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement

      // 1. Start active streaming turn
      fireEvent.input(input, { target: { value: 'Active streaming turn' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(chat!.container.textContent).toContain('Working on active turn...'))

      // 2. Submit queued follow-up with POST held pending
      fireEvent.input(input, { target: { value: 'Slow follow-up' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUp1OpId).toBeTruthy())

      // 3. Observer emits chat_appended + queue-changing waiting_changed while POST is still in flight
      const historyBeforeEvents = historyCalls
      const queueBeforeEvents = queueCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      observerCtrl!.enqueue(frame({
        type: 'keeper_waiting_inventory_changed',
        keeper_name: keeper.name,
        queue_kind: 'chat_operation',
      }))
      await waitFor(() => {
        expect(historyCalls).toBeGreaterThan(historyBeforeEvents)
        expect(queueCalls).toBeGreaterThan(queueBeforeEvents)
      })
      expect(exactOpLookups).not.toContain(followUp1OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')
      expect(chat.container.querySelector('article.kp-msg[data-delivery-state="Confirming_delivery"]')).toBeNull()

      // 4. Resolve POST with RUN_STARTED (state: Queued)
      resolveFollowUp1(
        new Response(
          `data: ${JSON.stringify(runStarted({ operationId: followUp1OpId!, state: 'Queued', queuedCount: 1 }))}\n\n`,
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        ),
      )
      await waitFor(() => {
        expect(chat!.container.textContent).toContain('Slow follow-up')
        expect(chat!.container.textContent).toContain('전송 대기')
      })
      expect(exactOpLookups).not.toContain(followUp1OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')

      // 5. Subsequent empty history refresh keeps 0 uncertainty notices and no confirming assistant bubble
      const historyBeforePostAccept = historyCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      await waitFor(() => expect(historyCalls).toBeGreaterThan(historyBeforePostAccept))
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).toContain('Slow follow-up')
      expect(chat.container.textContent).toContain('전송 대기')
      expect(chat.container.textContent).not.toContain('전송 확인 중')

      // 6. Rejected in-flight follow-up POST also avoids premature delivery poll and goes back to the box
      fireEvent.input(input, { target: { value: 'Rejected slow follow-up' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUp2OpId).toBeTruthy())

      const historyBeforeRejectEvents = historyCalls
      const queueBeforeRejectEvents = queueCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      observerCtrl!.enqueue(frame({
        type: 'keeper_waiting_inventory_changed',
        keeper_name: keeper.name,
        queue_kind: 'chat_operation',
      }))
      await waitFor(() => {
        expect(historyCalls).toBeGreaterThan(historyBeforeRejectEvents)
        expect(queueCalls).toBeGreaterThan(queueBeforeRejectEvents)
      })
      expect(exactOpLookups).not.toContain(followUp2OpId)

      resolveFollowUp2(Response.json({ error: 'queue limit reached' }, { status: 429 }))
      await waitFor(() => {
        expect(chat!.container.textContent).toContain('queue limit reached')
        expect(input.value).toBe('Rejected slow follow-up')
      })
      expect(exactOpLookups).not.toContain(followUp2OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')
    } finally {
      releaseMain?.()
      await finishObserver(observerCtrl, observerStream)
      chat?.unmount()
      bumpSessionEpoch()
    }
  })

  it('preserves in-flight guard across tab reopen and starts delivery recovery once POST drops without ACK', async () => {
    const enc = new TextEncoder()
    const frame = (event: object) => enc.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
      status, headers: { 'Content-Type': 'application/json' },
    })

    let streamClosed = false
    let releaseMain: (() => void) | undefined
    let resolveFollowUp!: (res: Response) => void
    let streamCount = 0
    let followUpOpId: string | null = null
    let historyCalls = 0
    const exactOpLookups: string[] = []
    const keeper = makeRosterKeeper({ name: 'in-flight-reopen-fixture' })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        historyCalls += 1
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        exactOpLookups.push(decodeURIComponent(exact[1]!))
        return json({ schema: 'masc.keeper_chat_operation.v1', operation_id: followUpOpId, state: 'Queued' })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Streaming turn...' }))
                releaseMain = () => {
                  if (streamClosed) return
                  streamClosed = true
                  c.enqueue(frame(runFinished()))
                  c.close()
                }
              },
              cancel() {
                streamClosed = true
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        followUpOpId = typeof body.request_id === 'string' ? body.request_id : null
        return new Promise<Response>((resolve) => { resolveFollowUp = resolve })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const mount = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const first = mount()
    let reopened: ReturnType<typeof render> | undefined
    try {
      const input = first.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Main turn' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(first.container.textContent).toContain('Streaming turn...'))

      fireEvent.input(input, { target: { value: 'Follow-up across reopen' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUpOpId).toBeTruthy())

      // Unmount and reopen tab while queued follow-up POST is STILL in flight
      first.unmount()
      const historyBeforeReopen = historyCalls
      reopened = mount()
      await waitFor(() => expect(historyCalls).toBeGreaterThan(historyBeforeReopen))

      // Reopened tab must NOT poll /chat/operations/<followUpOpId> while POST is still in flight
      expect(exactOpLookups).not.toContain(followUpOpId)
      expect(reopened.container.textContent).not.toContain('수락 여부 확인 중')

      // Once POST drops with empty SSE (no ACK), reopened tab immediately recovers by operation ID
      resolveFollowUp(new Response('', { status: 200, headers: { 'Content-Type': 'text/event-stream' } }))
      await waitFor(() => {
        expect(exactOpLookups).toContain(followUpOpId)
        expect(reopened!.container.textContent).toContain('Follow-up across reopen')
        expect(reopened!.container.textContent).toContain('전송 대기')
      })
      expect(reopened.container.textContent).not.toContain('수락 여부 확인 중')
    } finally {
      releaseMain?.()
      reopened?.unmount()
      bumpSessionEpoch()
    }
  })

  it('draws no late frame after the words that the journal had of a cut reply', async () => {
    const rafQueue = new Map<number, FrameRequestCallback>()
    let nextRafId = 1
    const scheduleFrame = vi.spyOn(globalThis, 'requestAnimationFrame').mockImplementation((cb: FrameRequestCallback) => {
      const id = nextRafId++
      rafQueue.set(id, cb)
      return id
    })
    const cancelFrame = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation((id: number) => {
      rafQueue.delete(id)
    })

    try {
      const encoder = new TextEncoder()
      const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const json = (data: unknown) =>
          new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
        if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
        const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
        if (exactOperation) return json({
          schema: 'masc.keeper_chat_operation.v1',
          operation_id: decodeURIComponent(exactOperation[1]!),
          state: 'Running',
        })
        if (url.includes('/chat/operations')) return json(queuedOperations())
        if (url.includes('/api/v1/keepers/chat/stream')) {
          const { request_id } = JSON.parse(String(init?.body)) as { request_id: string }
          // Emit acceptance and text, then EOF with a scheduled rAF and no run end.
          const sse = [
            runStarted({ operationId: request_id, state: 'Running', queuedCount: 0 }),
            { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial tail', response: { content_generation: 0, stream_scope: 0 } },
          ].map((frame) => `data: ${JSON.stringify(frame)}\n\n`).join('')
          const body = new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(encoder.encode(sse))
              controller.close()
            },
          })
          return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
        }
        if (url.includes('/chat/events')) {
          return json({
            schema: 'masc.keeper_chat_events.v2',
            has_more: false,
            next_since_seq: 1,
            events: [
              { event: { type: 'RUN_STARTED' } },
              { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial tail recovered', response: { content_generation: 0, stream_scope: 0 } } },
            ],
          })
        }
        return json({ rows: [] })
      })
      vi.stubGlobal('fetch', mockFetch)

      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Trigger cut with pending rAF' } })
      fireEvent.keyDown(input, { key: 'Enter' })

      await waitFor(() => expect(chat.container.textContent).toContain('Partial tail recovered'))

      // Fire any leftover rAF callbacks (there should be none for the cut stream).
      for (const cb of [...rafQueue.values()]) {
        cb(performance.now())
      }
      rafQueue.clear()

      expect(chat.container.textContent).toContain('Partial tail recovered')
      expect(chat.container.textContent).not.toContain('Partial tail recoveredPartial tail')
      chat.unmount()
    } finally {
      scheduleFrame.mockRestore()
      cancelFrame.mockRestore()
    }
  })

  it.each(['streamed', 'recovered'] as const)('binds an already open %s reply to its unique stored answer', async (delivery) => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    const turnRef = 'live-evidence#2'
    const batchOperationId = 'op-live-evidence-batch'
    const storedId = 'stored-live-evidence-answer'
    const answerText = 'The answer from this live request'
    const savedAnswerText = 'The answer as recorded in the chat journal'
    const baseline = { id: 'prior', role: 'assistant', content: 'Previous stored answer', ts: 1 }
    const heldHistory: ((messages: object[]) => void)[] = []
    const evidenceReads: { path: string; replyId: string | null }[] = []
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let holdHistory = false
    let memberOperationId: string | undefined
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const history = (messages: object[]) => Response.json({ messages: [baseline, ...messages] })
    const settled = (id: string, operationId: string, turn: string, content = id) => ({
      id, role: 'assistant', content, ts: 2, turn_ref: turn,
      delivery_key: { kind: 'operation', operation_id: operationId },
      transcript_slot: { kind: 'terminal_result' },
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(controller) { observer = controller } }), { headers: observerHeaders })
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        if (!holdHistory) return history([])
        return new Promise<Response>((resolve) => heldHistory.push((messages) => resolve(history(messages))))
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      if (url.pathname.includes('/chat/operations/')) return Response.json({
        schema: 'masc.keeper_chat_operation.v1', operation_id: memberOperationId,
        state: 'Succeeded', outcome_ref: turnRef, batch_execution_id: batchOperationId,
      })
      if (url.pathname.endsWith('/chat/events')) return Response.json({
        schema: 'masc.keeper_chat_events.v2', has_more: false, next_since_seq: 1,
        events: [
          { event: { type: 'TEXT_MESSAGE_CONTENT', delta: answerText, response: { content_generation: 0, stream_scope: 0 } } },
          { event: { type: 'RUN_FINISHED' } },
        ],
      })
      if (url.pathname === '/api/v1/keepers/chat/stream') {
        const operationId: string = JSON.parse(String(init?.body)).request_id
        memberOperationId = operationId
        holdHistory = true
        return new Response(new ReadableStream({
          start(controller) {
            if (delivery === 'recovered') {
              controller.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial answer' }))
            } else {
              controller.enqueue(frame({
                type: 'CUSTOM', name: 'masc.KEEPER_CHAT_BATCH_BOUND',
                value: { operation_id: operationId, execution_id: batchOperationId },
              }))
              controller.enqueue(frame({
                type: 'CUSTOM', name: 'masc.KEEPER_REPLY_DETAILS',
                value: { reply: answerText, turn_outcome: 'visible_reply', turn_ref: turnRef },
              }))
              controller.enqueue(frame(runFinished()))
            }
            controller.close()
          },
        }), { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/reply-evidence') || url.pathname.endsWith('/provider-input')) {
        const replyId = url.searchParams.get('reply_id')
        evidenceReads.push({ path: url.pathname, replyId })
        if (replyId !== storedId) return Response.json({}, { status: 404 })
        return Response.json({
          schema: 'masc.keeper-reply-evidence.v1', keeper: keeper.name, reply_id: storedId,
          turn_ref: turnRef, status: 'captured',
          manifest: {
            dashboard_surface: '/api/v1/keepers/:name/provider-input',
            schema: 'masc.provider-input-manifest.v1', keeper: keeper.name,
            trace_id: 'live-evidence', absolute_turn: 2, turn_ref: turnRef,
            runtime_profile: 'local', captured_at: 2, parts: [],
            wire: { phase: 'Pre_dispatch_serialization', capture_id: 'capture-live', provider: 'ollama',
              model: 'model-for-stored-answer', http_codec: 'chat', stream: false, body_bytes: 10,
              body_sha256: 'a'.repeat(64) },
            reply_request: { node_id: 'request-for-stored-answer' },
          },
        })
      }
      return Response.json({ rows: [] })
    }))

    const observerStream = startObserverStream({ autoReconnect: false })
    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    try {
      await chat.findByText(baseline.content)
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
      fireEvent.input(input, { target: { value: 'Check the current answer' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(heldHistory).toHaveLength(1))
      await chat.findByText(answerText, { selector: 'article .kp-msg-body p' })
      const trigger = (text: string) => within(chat.getByText(text, { selector: 'article .kp-msg-body p' }).closest('article')!)
        .getByTestId('chat-reply-evidence')
      const transient = trigger(answerText)
      fireEvent.click(transient)
      const pane = await chat.findByTestId('keeper-reply-evidence')
      await within(pane).findByText('저장된 답변을 확인하는 중…')
      await waitFor(() => expect(document.activeElement).toBe(within(pane).getByRole('heading', { level: 2 })))
      const close = within(pane).getByRole('button', { name: '닫기' })
      close.focus()
      expect(evidenceReads).toEqual([])

      const member = settled('another-answer-on-this-turn', memberOperationId!, turnRef)
      const previous = settled('answer-from-another-turn', batchOperationId, 'live-evidence#1')
      const announceHistory = () => observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      await act(async () => heldHistory[0]!([member, previous]))
      await chat.findByText(previous.content)
      expect(evidenceReads).toEqual([])

      const stored = settled(storedId, batchOperationId, turnRef, savedAnswerText)
      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(2))
      const duplicate = settled('duplicate-terminal-answer', batchOperationId, turnRef)
      await act(async () => heldHistory[1]!([member, previous, stored, duplicate]))
      await chat.findByText(duplicate.content)
      expect(evidenceReads).toEqual([])

      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(3))
      await act(async () => heldHistory[2]!([member, previous, stored]))
      await within(pane).findByText('model-for-stored-answer')
      expect(chat.getByTestId('keeper-reply-evidence')).toBe(pane)
      expect(document.activeElement).toBe(close)
      expect(pane.querySelector('blockquote')?.textContent).toBe(savedAnswerText)
      expect(evidenceReads).toEqual([{ path: `/api/v1/keepers/${keeper.name}/reply-evidence`, replyId: storedId }])
      const canonical = trigger(savedAnswerText)
      expect(canonical).not.toBe(transient)
      expect(canonical.getAttribute('aria-expanded')).toBe('true')

      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(4))
      await act(async () => heldHistory[3]!([member, previous]))
      await waitFor(() => expect(canonical.isConnected).toBe(false))
      expect(within(pane).getByText('model-for-stored-answer')).toBeTruthy()
      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(5))
      await act(async () => heldHistory[4]!([member, previous, stored]))
      await chat.findByText(savedAnswerText, { selector: 'article .kp-msg-body p' })
      const replacement = trigger(savedAnswerText)
      expect(replacement.getAttribute('aria-expanded')).toBe('true')
      expect(evidenceReads).toHaveLength(1)
      fireEvent.keyDown(close, { key: 'Escape' })
      expect(chat.queryByTestId('keeper-reply-evidence')).toBeNull()
      expect(document.activeElement).toBe(replacement)
    } finally {
      chat.unmount()
      await finishObserver(observer, observerStream)
    }
  })
})
