// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { buildChatStreamRequestBody } from './chat-submit'
import { fetchKeeperChatControl, loadKeeperRoster, readKeeperRosterSources } from './keeper-roster-read'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('Queue and Steer from the composer', () => {
  setUpKeeperScreens()

  it('builds Origin_bare Queue vs Steer (running-turn interrupt target) vs /btw payloads accurately', () => {
    const queued = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Check PR #5',
      operationId: 'op-queue-1',
      mode: { kind: 'queue' },
    })
    expect(queued).toEqual({
      request_id: 'op-queue-1',
      name: 'code-reviewer-sister',
      message: 'Check PR #5',
    })
    expect('channel' in queued).toBe(false)
    expect('admission_intent' in queued).toBe(false)

    const steered = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Pivot to tests',
      operationId: 'op-steer-9',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: { kind: 'operation', operationId: 'exec-running-4' } },
    })
    expect('channel' in steered).toBe(false)
    // The steer targets the RUNNING turn's execution id, never its own request id.
    expect(steered.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: null,
      operation_id: 'exec-running-4',
    })

    const steeredIdle = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Start now',
      operationId: 'op-steer-10',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: null },
    })
    // Nothing running: target is null (server treats it as "no exact interrupt target").
    expect(steeredIdle.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: null,
      operation_id: null,
    })

    const steeredAutonomous = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'The PR already merged',
      operationId: 'op-steer-11',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: { kind: 'autonomous_turn', interruptToken: 'turn-tok-7' } },
    })
    // An autonomous turn is named by the Owner's turn token, never by an operation.
    expect(steeredAutonomous.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: 'turn-tok-7',
      operation_id: null,
    })

    const btw = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Which commit?',
      operationId: 'op-btw-2',
      mode: { kind: 'btw' },
    })
    expect(btw.reply_mode).toBe('side_question')
    expect(btw).not.toHaveProperty('turn_instructions')
  })

  it.each([
    'same', 'replaced', 'failed', 'row unavailable', 'row absent',
  ] as const)('settles the Steer control read before submitting (%s)', async scenario => {
    let workspace = 'old'
    let submitting = false
    let release!: () => void
    const full = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    const writes: Record<string, unknown>[] = []
    const alpha = makeRosterKeeper({ name: 'alpha', chat_control_token: null })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        requests.push('listing')
        if (workspace === 'new') await full
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, keepers: [alpha] }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        if (submitting && scenario === 'failed') return Response.json({}, { status: 503 })
        const status = submitting && scenario === 'row unavailable' ? 'unavailable' : 'ok'
        const rows = submitting && scenario === 'row absent' ? [] : [
          { keeper_name: 'alpha', status, turn: null, chat_control_token: workspace === 'new' ? 'new-token' : null },
        ]
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: rows }))
      }
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return new Response(`data: ${JSON.stringify(runFinished())}\n\n`, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })
    }))
    await loadKeeperRoster('manual')
    const view = render(html`<${KeeperChatTab} keeper=${alpha} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    requests.length = 0
    submitting = true
    if (scenario === 'replaced' || scenario === 'failed') workspace = 'new'
    fireEvent.input(input, { target: { value: 'intent from old workspace' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    try {
      if (scenario === 'replaced') {
        await waitFor(() => expect(requests).toEqual(['turns', 'listing']))
        expect(readKeeperRosterSources().turns.kind).not.toBe('value')
        release()
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        const { roster, turns } = readKeeperRosterSources()
        expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
        expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new-token')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
        expect(requests).toEqual(['turns', 'listing'])
      } else if (scenario === 'same') {
        await waitFor(() => expect(writes).toHaveLength(1))
        expect(writes[0]!.admission_intent).toBeUndefined()
        expect(requests).toEqual(['turns'])
      } else {
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
        expect(requests).toEqual(['turns'])
      }
    } finally {
      release()
    }
  })

  // A cached control token keeps a Steer working when the turn read fails, as
  // it did before the Steer read the turn row. A read that shows the workspace
  // was replaced still stops the old draft.
  it.each(['replaced', 'failed'] as const)('Steer with a cached control token when the turn read is %s', async scenario => {
    let workspace = 'old'
    let submitting = false
    let release!: () => void
    const full = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    const writes: Record<string, unknown>[] = []
    const alpha = makeRosterKeeper({ name: 'alpha', chat_control_token: 'old-token' })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        requests.push('listing')
        if (workspace === 'new') await full
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, keepers: [alpha] }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        if (submitting && scenario === 'failed') return Response.json({}, { status: 503 })
        const rows = [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: workspace === 'new' ? 'new-token' : 'old-token' }]
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: rows }))
      }
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return new Response(`data: ${JSON.stringify(runFinished())}\n\n`, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })
    }))
    await loadKeeperRoster('manual')
    const view = render(html`<${KeeperChatTab} keeper=${alpha} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    requests.length = 0
    submitting = true
    if (scenario === 'replaced') workspace = 'new'
    fireEvent.input(input, { target: { value: 'intent from old workspace' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    try {
      if (scenario === 'replaced') {
        await waitFor(() => expect(requests).toEqual(['turns', 'listing']))
        release()
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
      } else {
        await waitFor(() => expect(writes).toHaveLength(1))
        expect(writes[0]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'old-token',
          interrupt_token: null,
          operation_id: null,
        })
      }
    } finally {
      release()
      view.unmount()
    }
  })

  it.each([null, 'scoped'])('binds Steer to its initial listing with turns instance %s', async instance => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeKeepersTurnsGqlEnvelope({
      ...(instance ? { observer_instance_id: instance } : {}),
      keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: 'token' }],
    }))))
    const token = await fetchKeeperChatControl('alpha')
    expect(token).toEqual(instance
      ? { ok: false, error: 'workspace_unconfirmed' }
      : { ok: true, value: { controlToken: 'token', autonomousTurnToken: null } })
  })

  it.each([
    ['autonomous', 'turn-tok-1'],
    ['chat_operation', null],
    ['maintenance', null],
    ['unknown_lane', null],
  ] as const)('keeps the Steer turn token only for an autonomous turn (lane %s)', async (lane, expected) => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeKeepersTurnsGqlEnvelope({
      keepers: [{
        keeper_name: 'alpha', status: 'ok', chat_control_token: 'token',
        turn: { lane, interrupt_token: 'turn-tok-1', owner_key: 'k', started_at_unix: 1 },
      }],
    }))))
    const control = await fetchKeeperChatControl('alpha')
    expect(control).toEqual(
      lane === 'unknown_lane'
        ? { ok: false, error: 'turns_unread' }
        : { ok: true, value: { controlToken: 'token', autonomousTurnToken: expected } },
    )
  })

  it('dispatches Queue (Enter) vs Steer (⌘↵) with separate operation IDs', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return new Response(JSON.stringify({ messages: [], has_more: false, next_cursor: null }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/chat/operations')) {
        return new Response(JSON.stringify(queuedOperations()), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Ack!' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    // Hangul IME composition Enter must NOT submit mid-composition (P1-6)
    fireEvent.input(input, { target: { value: '한글 조합중' } })
    fireEvent.keyDown(input, { key: 'Enter', isComposing: true })
    expect(streamBodies.length).toBe(0)

    fireEvent.input(input, { target: { value: 'Normal follow-up' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    // Rapid duplicate Enter while in-flight must be ignored (P1-6 double-submit guard)
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => expect(streamBodies.length).toBe(1))
    expect(streamBodies[0]!.admission_intent).toBeUndefined()
    expect('channel' in streamBodies[0]!).toBe(false)
    // Wait for first reply to finish and composer to re-enable
    await waitFor(() => {
      expect(container.textContent).toContain('Ack!')
      expect(getActiveViewStreamKey()).toBeNull()
    })

    fireEvent.input(input, { target: { value: 'Urgent steer' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    await waitFor(() => expect(streamBodies.length).toBe(2))
    const steerBody = streamBodies[1]!
    // The first turn already finished, so nothing is running: the steer carries no
    // interrupt target (null) — not its own request id.
    expect(steerBody.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-tok-1',
      interrupt_token: null,
      operation_id: null,
    })
  })

  it('steer (⌘↵) mid-stream targets the running batch execution id, not its own operation id', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let firstController: ReadableStreamDefaultController<Uint8Array> | undefined
    const frame = (event: object) => `data: ${JSON.stringify(event)}\n\n`
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        if (streamBodies.length === 1) {
          // First turn: batch-bound to its own request id via the server's CUSTOM
          // envelope (the tab drops a frame bound to another member), first delta
          // rendered, then the stream stays open (still running).
          const firstSse =
            frame({
              type: 'CUSTOM',
              name: 'masc.KEEPER_CHAT_BATCH_BOUND',
              value: { operation_id: parsed.request_id, execution_id: 'exec-live-1' },
            }) +
            frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working hard' })
          return new Response(
            new ReadableStream<Uint8Array>({
              start: (controller) => {
                firstController = controller
                controller.enqueue(new TextEncoder().encode(firstSse))
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Steered!' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First question' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamBodies.length).toBe(1))
    // Batch-bound + first delta rendered: sendingOperationRef now holds exec-live-1.
    await waitFor(() => expect(container.textContent).toContain('Working hard'))
    const scheduleFrame = vi.spyOn(globalThis, 'requestAnimationFrame').mockReturnValue(1)
    const cancelFrame = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation(() => {})
    firstController!.enqueue(new TextEncoder().encode(
      frame({ type: 'TEXT_MESSAGE_CONTENT', delta: ' and still writing' }),
    ))
    await waitFor(() => expect(scheduleFrame).toHaveBeenCalledTimes(1))
    expect(container.textContent).not.toContain('and still writing')

    fireEvent.input(input, { target: { value: 'Urgent pivot' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    await waitFor(() => expect(streamBodies.length).toBe(2))
    const steerBody = streamBodies[1]!
    // The steer targets the RUNNING turn's batch execution id — not the new message's own id.
    expect(steerBody.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-tok-1',
      interrupt_token: null,
      operation_id: 'exec-live-1',
    })
    // Neither the new message's own request id nor the running turn's request id.
    expect(steerBody.request_id).not.toBe('exec-live-1')
    expect(streamBodies[0]!.request_id).not.toBe('exec-live-1')

    try {
      firstController?.close()
    } catch {
      // already cancelled by the steer abort
    }
    await waitFor(() => expect(container.textContent).toContain('Steered!'))
    await waitFor(() => expect(container.textContent).toContain('Working hard and still writing'))
    expect(cancelFrame).toHaveBeenCalledWith(1)
  })

  it('steer (⌘↵) without a control token leaves the running stream and its slot alone', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let firstController: ReadableStreamDefaultController<Uint8Array> | undefined
    let firstSignal: AbortSignal | null | undefined
    const frame = (event: object) => `data: ${JSON.stringify(event)}\n\n`
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        firstSignal = init?.signal
        const firstSse =
          frame({
            type: 'CUSTOM',
            name: 'masc.KEEPER_CHAT_BATCH_BOUND',
            value: { operation_id: parsed.request_id, execution_id: 'exec-live-1' },
          }) + frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Still working' })
        return new Response(
          new ReadableStream<Uint8Array>({
            start: (controller) => {
              firstController = controller
              controller.enqueue(new TextEncoder().encode(firstSse))
            },
          }),
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      // Query.keeperTurns: the roster carries no control token for this keeper.
      if (isKeepersTurnsGqlUrl(url, init)) {
        return json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return json({ keepers: [], messages: [], operations: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper({ chat_control_token: null })} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First question' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamBodies.length).toBe(1))
    await waitFor(() => expect(container.textContent).toContain('Still working'))
    const runningSignal = firstSignal

    fireEvent.input(input, { target: { value: 'Urgent pivot' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    // The token lookup fails: the Steer is refused with its draft kept, and the
    // running turn's stream is neither aborted nor replaced by a second POST.
    await waitFor(() => expect(container.textContent).toContain('control token'))
    expect(streamBodies.length).toBe(1)
    expect(runningSignal?.aborted).toBe(false)
    expect((input as HTMLTextAreaElement).value).toBe('Urgent pivot')
    expect(container.textContent).toContain('Still working')

    await act(async () => { firstController!.close() })
  })

  describe('Steer on a running autonomous turn', () => {
    const AUTO_TOKEN = '0190a3e2-7b1c-4d2e-9f00-123456789abc'
    const turnsBody = (keeperName: string, lane: string) => makeKeepersTurnsGqlEnvelope({
      keepers: [{
        keeper_name: keeperName, status: 'ok', chat_control_token: 'ctrl-auto',
        turn: { lane, interrupt_token: AUTO_TOKEN, owner_key: 'k', started_at_unix: 1 },
      }],
    })

    it.each([
      ['autonomous', AUTO_TOKEN],
      ['chat_operation', null],
    ] as const)('names the turn token only when the turn row is %s', async (lane, expected) => {
      const keeper = makeRosterKeeper({ chat_control_token: null })
      const bodies: Record<string, unknown>[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(turnsBody(keeper.name, lane))
        if (path === '/api/v1/keepers/chat/stream') {
          bodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'The PR already merged' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        await waitFor(() => expect(bodies).toHaveLength(1))
        expect(bodies[0]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'ctrl-auto',
          interrupt_token: expected,
          operation_id: null,
        })
      } finally {
        view.unmount()
      }
    })

    // The incident the RFC starts from: Enter queued a message behind a long
    // autonomous turn, and a later Steer named only that queued message, which
    // is not running, so nothing was cut.
    it('cuts the autonomous turn while this tab\'s own earlier message waits queued', async () => {
      const keeper = makeRosterKeeper({ chat_control_token: 'ctrl-auto' })
      const bodies: Record<string, unknown>[] = []
      let firstStream: ReadableStreamDefaultController<Uint8Array> | null = null
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(turnsBody(keeper.name, 'autonomous'))
        if (path === '/api/v1/keepers/chat/stream') {
          const body = JSON.parse(String(init?.body)) as Record<string, unknown>
          bodies.push(body)
          if (bodies.length === 1) {
            const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))}\n\n`
            return new Response(new ReadableStream<Uint8Array>({
              start: (controller) => {
                firstStream = controller
                controller.enqueue(new TextEncoder().encode(frame))
              },
            }), { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
          }
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'first via Enter' } })
        fireEvent.keyDown(input, { key: 'Enter' })
        await waitFor(() => expect(view.container.textContent).toContain('전송 대기'))
        fireEvent.input(input, { target: { value: 'The PR already merged' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        await waitFor(() => expect(bodies).toHaveLength(2))
        expect(bodies[1]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'ctrl-auto',
          interrupt_token: AUTO_TOKEN,
          operation_id: null,
        })
      } finally {
        try { (firstStream as ReadableStreamDefaultController<Uint8Array> | null)?.close() } catch { /* already aborted */ }
        view.unmount()
      }
    })

    it('does not send the draft a second time when Enter is pressed during the Steer read', async () => {
      const keeper = makeRosterKeeper({ chat_control_token: 'ctrl-auto' })
      const bodies: Record<string, unknown>[] = []
      let releaseTurns!: () => void
      const turnsGate = new Promise<void>((resolve) => { releaseTurns = resolve })
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) {
          await turnsGate
          return Response.json(turnsBody(keeper.name, 'autonomous'))
        }
        if (path === '/api/v1/keepers/chat/stream') {
          bodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'cut it' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        fireEvent.keyDown(input, { key: 'Enter' })
        await act(async () => releaseTurns())
        await waitFor(() => expect(bodies).toHaveLength(1))
        await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
        expect(bodies).toHaveLength(1)
        expect((bodies[0]!.admission_intent as Record<string, unknown>).interrupt_token).toBe(AUTO_TOKEN)
      } finally {
        view.unmount()
      }
    })
  })

  it('does not send a pending Steer after leaving the Keeper chat', async () => {
    let releaseTurns!: () => void
    const waitForTurns = new Promise<void>((resolve) => { releaseTurns = resolve })
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeepersTurnsGqlUrl(url)) {
        await waitForTurns
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return new Response(JSON.stringify({ keepers: [], messages: [], operations: [] }), {
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)
    const view = render(html`<${KeeperChatTab}
      keeper=${makeRosterKeeper({ chat_control_token: null })} onInspect=${vi.fn()} onMutated=${vi.fn()}
    />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Steer current Keeper' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    await waitFor(() => expect(mockFetch.mock.calls.some(([url]) => isKeepersTurnsGqlUrl(String(url)))).toBe(true))
    view.unmount()
    await act(async () => releaseTurns())
    expect(mockFetch.mock.calls.some(([url]) => String(url).includes('/api/v1/keepers/chat/stream'))).toBe(false)
  })
})
