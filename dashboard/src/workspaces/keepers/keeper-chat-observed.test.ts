// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { runFinished, turnStarted } from '../../test-support/keeper-run-frames'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { observedFailed, observedValue } from '../../core/resource-cache'
import { bumpSessionEpoch } from '../../core/auth'
import { observerConnected, startObserverStream } from '../../core/observer'
import { loadKeeperRoster, readKeeperRosterSources } from './keeper-roster-read'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { finishObserver, makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('a reply that another request started', () => {
  setUpKeeperScreens()

  it('follows an external chat through queue, live preview, and stored replies across observer reconnect', async () => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let browserSend: ReadableStreamDefaultController<Uint8Array> | undefined
    let browserOperationId: string | undefined
    let holdHistory = false
    const heldHistoryReads: { signal?: AbortSignal | null; release: () => void }[] = []
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown) => new Response(JSON.stringify(data), {
      headers: { 'Content-Type': 'application/json' },
    })
    const stream = (ready: (controller: ReadableStreamDefaultController<Uint8Array>) => void, headers = { 'Content-Type': 'text/event-stream' }) =>
      new Response(new ReadableStream({ start: ready }), {
        headers,
      })
    let queue = queuedOperations()
    const messages: object[] = [{ id: 'before', role: 'assistant', content: 'Stored before opening', ts: 1 }]
    let queueReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return stream((c) => { observer = c }, observerHeaders)
      if (url.includes('/chat/history/page')) {
        const response = json({ messages })
        if (holdHistory) return new Promise<Response>((resolve) => {
          heldHistoryReads.push({ signal: init?.signal, release: () => resolve(response) })
        })
        return response
      }
      if (url.includes('/chat/operations')) {
        queueReads++
        return json(url.includes('after_sequence=') ? queuedOperations() : queue)
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        browserOperationId = JSON.parse(String(init?.body)).request_id
        return stream((c) => { browserSend = c })
      }
      return json({ rows: [] })
    }))

    const initialObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Stored before opening')).toBeTruthy())
    const waitingChange = (keeperName: string) => frame({
      type: 'keeper_waiting_inventory_changed', keeper_name: keeperName, queue_kind: 'chat_operation',
    })
    queue = queuedOperations([2], () => 'TUI request')
    observer!.enqueue(waitingChange('other-keeper'))
    observer!.enqueue(frame({ type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'owner', preview: {
        status_text: 'Processing request', activity: 'tool', text_tail: '', updated_at_unix: 2, revision: 1,
      } },
    }))
    await waitFor(() => expect(view.container.querySelector('.kp-turn-progress-active')).toBeTruthy())
    expect(view.queryByTestId('chat-live-turn-card')).toBeNull()
    expect(view.queryByText('TUI request')).toBeNull()

    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => expect(view.container.textContent).toContain('TUI request'))

    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Browser request' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(browserSend).toBeDefined())
    const beforeQueueChange = queueReads
    queue = queuedOperations()
    messages.push({ id: 'external-reply', role: 'assistant', content: 'Reply from the TUI turn', ts: 4 })
    observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => {
      expect(queueReads).toBeGreaterThan(beforeQueueChange)
      expect(view.queryByText('TUI request')).toBeNull()
      expect(view.queryByText('Reply from the TUI turn')).toBeTruthy()
    })

    const executionId = 'op-batch-leader'
    browserSend!.enqueue(frame({ type: 'CUSTOM', name: 'masc.KEEPER_CHAT_BATCH_BOUND',
      value: { operation_id: browserOperationId, execution_id: executionId },
    }))
    browserSend!.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Shared batch reply' }))
    await waitFor(() => expect(view.queryByText('Shared batch reply')).toBeTruthy())
    messages.push(
      { id: 'browser-user', role: 'user', content: 'Browser request', ts: 5,
        delivery_key: { kind: 'operation', operation_id: browserOperationId },
        transcript_slot: { kind: 'accepted_user' } },
      { id: 'batch-assistant', role: 'assistant', content: 'Shared batch reply', ts: 6,
        delivery_key: { kind: 'operation', operation_id: executionId },
        transcript_slot: { kind: 'terminal_result' } },
      { id: 'another-external', role: 'assistant', content: 'New external reply during batch', ts: 7 },
    )
    observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
    await waitFor(() => {
      expect(view.queryByText('New external reply during batch')).toBeTruthy()
      expect(view.queryAllByText('Shared batch reply')).toHaveLength(1)
      const replies = Array.from(view.container.querySelectorAll('.kp-msg-body'), (body) => body.textContent?.trim())
      expect(replies).toContain('Shared batch reply')
      expect(replies.indexOf('Shared batch reply')).toBeLessThan(replies.indexOf('New external reply during batch'))
    })

    browserSend!.enqueue(frame(runFinished()))
    browserSend!.close()
    await waitFor(() => {
      expect(getActiveViewStreamKey()).toBeNull()
      expect(view.queryAllByText('Shared batch reply')).toHaveLength(1)
      expect(view.queryAllByText('Browser request')).toHaveLength(1)
      const replies = Array.from(view.container.querySelectorAll('.kp-msg-body'), (body) => body.textContent?.trim())
      expect(replies).toContain('Shared batch reply')
      expect(replies.indexOf('Shared batch reply')).toBeLessThan(replies.indexOf('New external reply during batch'))
    })

    holdHistory = true
    const historyAppend = frame({ type: 'keeper_chat_appended', name: keeper.name })
    observer!.enqueue(historyAppend)
    await waitFor(() => expect(heldHistoryReads).toHaveLength(1))
    const queueReadsBeforeGap = queueReads
    observer!.enqueue(historyAppend)
    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => expect(queueReads).toBeGreaterThan(queueReadsBeforeGap))
    expect(heldHistoryReads).toHaveLength(1)

    holdHistory = false
    await finishObserver(observer, initialObserver)
    await waitFor(() => expect(observerConnected.value).toBe(false))
    messages.push({ id: 'missed-failure', role: 'request_failure', content: 'External request failed while disconnected', ts: 8 })
    const recoveredObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(view.queryByText('External request failed while disconnected')).toBeTruthy())
    expect(heldHistoryReads[0]?.signal?.aborted).toBe(true)
    await act(async () => heldHistoryReads[0]?.release())
    expect(view.queryByText('External request failed while disconnected')).toBeTruthy()
    view.unmount()
    await finishObserver(observer, recoveredObserver)
  })

  it('retains an owner preview as historical after a lifecycle edge, failed read and stream gap', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let rows: readonly object[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersTurnsGqlUrl(String(input))) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: rows }))
      if (isKeepersRosterGqlUrl(String(input))) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const props = { keeper, onInspect: vi.fn(), onMutated: vi.fn() }
    const view = render(html`<${KeeperChatTab} ...${props} turnSnapshot=${read} />`)
    const readRows = async (next: readonly object[]) => {
      rows = next
      await loadKeeperRoster('manual')
      view.rerender(html`<${KeeperChatTab} ...${props} turnSnapshot=${readKeeperRosterSources().turns} />`)
    }
    const send = (event: object) =>
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ name: keeper.name, ...event })}\n\n`))
    const preview = (revision: number) => ({
      type: 'keeper_turn_preview_changed', observation: {
        owner_key: 'A', preview: { revision, status_text: 'seen ' + revision, text_tail: 'seen ' + revision, activity: 'waiting', updated_at_unix: 123 },
      },
    })
    const live = () => view.container.querySelector('.kp-turn-progress-active')?.getAttribute('data-live')
    send(preview(1))
    await waitFor(() => expect(live()).toBe('true'))
    const atUnix = 1_700_000_502
    send({ type: 'keeper_turn_succeeded', elapsed_ms: 3000, ts_unix: atUnix })
    expect(view.container.querySelector('.kp-turn-worked')).toBeNull()
    send({ type: 'keeper_turn_changed' })
    await waitFor(() => expect(live()).toBe('false'))
    const failed = observedFailed({ kind: 'server', status: 503, code: 'read_unavailable', message: 'unavailable', retryable: true })
    view.rerender(html`<${KeeperChatTab} ...${props} turnSnapshot=${failed} />`)
    expect(view.container.textContent).toContain('seen 1')
    send(preview(1))
    send({ type: 'keeper_turn_succeeded', elapsed_ms: 1000, ts_unix: atUnix - 30 })
    send(preview(2))
    await waitFor(() => expect(live()).toBe('true'))
    await readRows([{ keeper_name: keeper.name, status: 'ok', turn: {
      owner_key: 'A', lane: 'chat', started_at_unix: Date.now() / 1000 - 15, preview_observed_through: 1,
    } }])
    expect(view.getByRole('timer')).toBeTruthy()
    await readRows([{ keeper_name: keeper.name, status: 'unavailable', turn: null }])
    expect(live()).toBe('false')
    expect(view.container.textContent).toContain('seen 2')
    await readRows([])
    expect(view.getByRole('timer')).toBeTruthy()
    expect(live()).toBe('false')
    await finishObserver(observer, stream)
    await waitFor(() => expect(live()).toBe('false'))
    expect(view.container.textContent).toContain('seen 2')
    await readRows([{ keeper_name: keeper.name, status: 'ok', turn: null }])
    expect(live()).toBeUndefined()
    expect(view.container.querySelector('.kp-turn-worked')).toBeNull()
  })

  it('streams observer keeper_chat_operation_event live (text, thinking, tools), deduplicates seq/local streams, and reconciles cleanly', async () => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let directStreamCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    let directOpId = ''
    let chatStreamPosts = 0
    let historyReads = 0
    const messages: object[] = [{ id: 'hist-0', role: 'assistant', content: 'Earlier reply', ts: 1 }]
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (name: string, operationId: string, agUiEvent: object, seq?: number, frameIndex = 0) => frame({
      type: 'keeper_chat_operation_event',
      name,
      operation_id: operationId,
      ...(seq !== undefined ? { seq, frame_index: frameIndex } : {}),
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_700,
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        historyReads += 1
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        chatStreamPosts += 1
        directOpId = JSON.parse(String(init?.body)).request_id
        return new Response(new ReadableStream({ start: (c) => { directStreamCtrl = c } }), {
          headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      return Response.json({ rows: [] })
    }))

    const obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Earlier reply')).toBeTruthy())

    try {
      // 1. Lone RUN_FINISHED for unknown operation refreshes history without spawning an empty ghost bubble
      const beforeLoneFinishReads = historyReads
      observer.enqueue(opEvent(keeper.name, 'op-lone-finish', runFinished(), 9))
      await waitFor(() => expect(historyReads).toBeGreaterThan(beforeLoneFinishReads))
      expect(view.container.querySelectorAll('article.kp-msg[data-role="assistant"]')).toHaveLength(1)

      // 2. External turn (no POST /chat/stream!) streams thinking, tools, and chunked text live
      observer.enqueue(frame({
        type: 'keeper_turn_preview_changed',
        name: keeper.name,
        observation: {
          owner_key: 'ext-owner',
          preview: { status_text: 'External running', activity: 'streaming', text_tail: 'partial', updated_at_unix: 10, revision: 1 },
        },
      }))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', turnStarted(), 0))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'REASONING_MESSAGE_CONTENT',
        messageId: 'keeper-reasoning-keeper-operation-run-op-ext-1-0-0-0',
        delta: 'Checking repository state',
        metadata: { masc: { reasoningResponse: { content_generation: 0, stream_scope: 0 }, thinkingBlockIndex: 0 } },
      }, 1))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_START',
        toolCallName: 'Read',
        toolCallId: 'tc-obs-1',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 2))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_ARGS',
        toolCallId: 'tc-obs-1',
        delta: '{"path":"README.md"}',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 3))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_END',
        toolCallId: 'tc-obs-1',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 4))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Hello ' }, 5))
      // The same position again must NOT double-append; the second frame of
      // event 5 (position 5:1) is a new frame and applies.
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Hello ' }, 5))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'from TUI!' }, 5, 1))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'from TUI!' }, 5, 1))

      await waitFor(() => {
        expect(view.container.textContent).toContain('Checking repository state')
        expect(view.container.textContent).toContain('Read')
        expect(view.container.textContent).toContain('Hello from TUI!')
      })
      expect(chatStreamPosts).toBe(0)
      // Live turn card hides while the observer assistant bubble is actively streaming
      expect(view.queryByTestId('chat-live-turn-card')).toBeNull()
      // Exact dedup: text appears once, not doubled
      const liveBodies = Array.from(
        view.container.querySelectorAll('article.kp-msg[data-role="assistant"] .kp-msg-body'),
        (el) => el.textContent?.trim(),
      )
      expect(liveBodies).toEqual(['Earlier reply', 'Hello from TUI!'])

      // 3. RUN_FINISHED + history refresh reconciles cleanly into ONE persisted assistant entry
      messages.push({
        id: 'persisted-ext-1',
        role: 'assistant',
        content: 'Hello from TUI!',
        ts: 11,
        delivery_key: { kind: 'operation', operation_id: 'op-ext-1' },
        transcript_slot: { kind: 'terminal_result' },
      })
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', runFinished(), 7))
      await waitFor(() => {
        expect(view.queryAllByText('Hello from TUI!')).toHaveLength(1)
        const badges = Array.from(view.container.querySelectorAll('.kp-msg .kp-pill'), (p) => p.textContent?.trim())
        expect(badges).not.toContain('생성 중')
        expect(view.container.querySelector('article.kp-msg[data-delivery-state="Streaming"]')).toBeNull()
      })
      // Late/replayed frame after terminal/persisted settlement must NOT duplicate or resurrect
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Late ghost' }, 8))
      await new Promise((r) => setTimeout(r, 20))
      expect(view.queryByText(/Late ghost/)).toBeNull()
      expect(view.queryAllByText('Hello from TUI!')).toHaveLength(1)

      // 4. Direct POST /chat/stream + simultaneous observer frames (own opId, batch executionId, follower op) must NOT double-append
      const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Direct browser message' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(directStreamCtrl).toBeDefined())
      const batchExecId = 'op-shared-batch-exec'
      directStreamCtrl!.enqueue(frame({
        type: 'CUSTOM',
        name: 'masc.KEEPER_CHAT_BATCH_BOUND',
        value: { operation_id: directOpId, execution_id: batchExecId },
      }))
      directStreamCtrl!.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }))

      // Simultaneous observer broadcasts for directOpId, batchExecId, and coalesced follower op
      observer.enqueue(opEvent(keeper.name, directOpId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }, 1))
      observer.enqueue(opEvent(keeper.name, batchExecId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }, 1))
      observer.enqueue(opEvent(keeper.name, 'op-coalesced-follower', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_CHAT_BATCH_BOUND',
        value: { operation_id: 'op-coalesced-follower', execution_id: batchExecId },
      }, 0))
      observer.enqueue(opEvent(keeper.name, 'op-coalesced-follower', {
        type: 'TEXT_MESSAGE_CONTENT',
        delta: 'Direct reply once',
      }, 1))

      await waitFor(() => expect(view.queryByText('Direct reply once')).toBeTruthy())
      expect(view.queryAllByText('Direct reply once')).toHaveLength(1)

      messages.push(
        {
          id: 'persisted-direct-user',
          role: 'user',
          content: 'Direct browser message',
          ts: 12,
          delivery_key: { kind: 'operation', operation_id: directOpId },
          transcript_slot: { kind: 'accepted_user' },
        },
        {
          id: 'persisted-direct-asst',
          role: 'assistant',
          content: 'Direct reply once',
          ts: 13,
          delivery_key: { kind: 'operation', operation_id: batchExecId },
          transcript_slot: { kind: 'terminal_result' },
        },
      )
      directStreamCtrl!.enqueue(frame(runFinished()))
      directStreamCtrl!.close()
      await waitFor(() => expect(getActiveViewStreamKey()).toBeNull())
      // Even a late buffered observer frame for directOpId after direct stream closed must NOT duplicate
      observer.enqueue(opEvent(keeper.name, directOpId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Buffered duplicate' }, 2))
      await new Promise((r) => setTimeout(r, 20))
      expect(view.queryByText(/Buffered duplicate/)).toBeNull()
      expect(view.queryAllByText('Direct reply once')).toHaveLength(1)

      // 5. RUN_ERROR on an active observer stream marks the entry Failed with errorDetail and refreshes history
      const beforeErrReads = historyReads
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', turnStarted(), 0))
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial before failure' }, 1))
      await waitFor(() => expect(view.queryByText('Partial before failure')).toBeTruthy())
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', { type: 'RUN_ERROR', message: 'Provider overloaded' }, 2))
      await waitFor(() => {
        expect(view.queryByText('Provider overloaded')).toBeTruthy()
        expect(historyReads).toBeGreaterThan(beforeErrReads)
      })
    } finally {
      view.unmount()
      await finishObserver(observer, obsPromise)
    }
  })

  it('isolates observer chat streams across keeper switches and sessionEpoch changes', async () => {
    const keeperA = makeRosterKeeper({ name: 'keeper-alpha' })
    const keeperB = makeRosterKeeper({ name: 'keeper-beta' })
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (name: string, operationId: string, agUiEvent: object, seq: number) => frame({
      type: 'keeper_chat_operation_event',
      name,
      operation_id: operationId,
      seq,
      frame_index: 0,
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_800,
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        return Response.json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      return Response.json({ rows: [] })
    }))

    let obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const onInspect = vi.fn()
    const onMutated = vi.fn()
    const view = render(html`<${KeeperChatTab} keeper=${keeperA} onInspect=${onInspect} onMutated=${onMutated} />`)

    try {
      // Stream on keeper-alpha
      observer.enqueue(opEvent('keeper-alpha', 'op-alpha-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Alpha live text' }, 1))
      await waitFor(() => expect(view.queryByText('Alpha live text')).toBeTruthy())

      // Switch to keeper-beta -> alpha stream must clear and further alpha events must NOT bleed into beta
      view.rerender(html`<${KeeperChatTab} keeper=${keeperB} onInspect=${onInspect} onMutated=${onMutated} />`)
      await waitFor(() => expect(view.queryByText('Alpha live text')).toBeNull())
      observer.enqueue(opEvent('keeper-alpha', 'op-alpha-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Alpha bleed' }, 2))
      observer.enqueue(opEvent('keeper-beta', 'op-beta-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Beta epoch 1' }, 1))
      await waitFor(() => expect(view.queryByText('Beta epoch 1')).toBeTruthy())
      expect(view.queryByText(/Alpha bleed/)).toBeNull()

      // Bump sessionEpoch -> clears observer streams & seenSeqs so the next epoch starts cleanly
      act(() => { bumpSessionEpoch() })
      await obsPromise
      await waitFor(() => expect(view.queryByText('Beta epoch 1')).toBeNull())
      obsPromise = startObserverStream({ autoReconnect: false })
      await waitFor(() => expect(observerConnected.value).toBe(true))
      observer.enqueue(opEvent('keeper-beta', 'op-beta-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Beta epoch 2' }, 1))
      await waitFor(() => expect(view.queryByText('Beta epoch 2')).toBeTruthy())
    } finally {
      view.unmount()
      try { observer.close() } catch { /* already closed on epoch abort */ }
      await obsPromise
    }
  })

  it('retires observer bubble cleanly for terminal_effect_settled / tool-only connector turns without leaking discarded prose', async () => {
    const keeper = makeRosterKeeper({ name: 'connector-keeper' })
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (operationId: string, agUiEvent: object, seq: number) => frame({
      type: 'keeper_chat_operation_event',
      name: keeper.name,
      operation_id: operationId,
      seq,
      frame_index: 0,
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_900,
    })

    let historyMessages: Record<string, unknown>[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        return Response.json({ messages: historyMessages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      return Response.json({ rows: [] })
    }))

    const obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    try {
      observer.enqueue(opEvent('op-discord-tool-only', turnStarted(), 0))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'TOOL_CALL_START',
        toolCallId: 'srv-tc-surf',
        toolCallName: 'masc_surface_post',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0, providerToolCallId: 'tc-surf' } },
      }, 1))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_TOOL_RESULT_READY',
        value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'tc-surf', executionId: 'exec-surf-1', isError: false },
      }, 2))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_REPLY_DETAILS',
        value: { reply: 'discarded internal diagnostic prose', turn_outcome: 'external_effect_completed', turn_ref: 'tr-1' },
      }, 3))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED',
        value: { target: { kind: 'discord', channel_id: 'c-1' } },
      }, 4))

      await waitFor(() => expect(view.queryAllByText(/masc_surface_post/).length).toBe(1))
      expect(view.queryByText(/discarded internal diagnostic prose/)).toBeNull()

      // History now holds ONLY the persisted tool row + a newer user turn (no assistant row for op-discord-tool-only)
      historyMessages = [
        {
          id: 'u-discord-1',
          role: 'user',
          content: 'Discord question',
          ts: 100,
          delivery_key: { kind: 'operation', operation_id: 'op-discord-tool-only' },
          transcript_slot: { kind: 'accepted_user' },
        },
        {
          id: 'tool-discord-1',
          role: 'tool',
          content: '{"ok":true}',
          ts: 101,
          tool_call_name: 'masc_surface_post',
          execution_id: 'exec-surf-1',
          delivery_key: { kind: 'operation', operation_id: 'op-discord-tool-only' },
          transcript_slot: { kind: 'tool_delivery', ordinal: 0 },
        },
        {
          id: 'u-newer-2',
          role: 'user',
          content: 'Later follow-up message',
          ts: 102,
        },
      ]
      observer.enqueue(opEvent('op-discord-tool-only', runFinished(), 5))

      await waitFor(() => {
        expect(view.queryByText('Later follow-up message')).toBeTruthy()
        expect(view.queryAllByText(/masc_surface_post/).length).toBe(1)
      })
      // Persisted tool row stays BEFORE the later follow-up (not pinned at bottom by a ghost bubble)
      const fullText = view.container.textContent ?? ''
      expect(fullText.indexOf('masc_surface_post')).toBeLessThan(fullText.indexOf('Later follow-up message'))
      expect(fullText).not.toContain('discarded internal diagnostic prose')
    } finally {
      view.unmount()
      await finishObserver(observer, obsPromise)
    }
  })
})
