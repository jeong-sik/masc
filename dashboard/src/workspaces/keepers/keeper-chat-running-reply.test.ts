// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { markStreamGap, observerConnected, startObserverStream, stopObserverStream } from '../../core/observer'
import { html } from '../../lib/html'
import type { KeeperRunAcceptance } from '../../lib/keeper-chat-stream-contract'
import { makeSignedInSession } from '../../test-support/auth-session'
import { setDocumentHidden } from '../../test-support/document-hidden'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { chatFrame, chatResponse, runFinished, runStarted, turnStarted } from '../../test-support/keeper-run-frames'
import { KeeperChatTab } from './keeper-chat-tab'

const KEEPER = 'scout'
const OPERATION = 'op-1'
const [keeper] = keeperRosterRows([{ name: KEEPER, ownership: { kind: 'operator' } }])

const row = (id: string, role: string, content: string, slot: string, operation_id = OPERATION, kind = 'operation') => ({
  id,
  role,
  content,
  ts: 1,
  delivery_key: { kind, operation_id, ...(kind === 'operation_native' ? { continuation_id: 'run-1' } : {}) },
  transcript_slot: { kind: slot },
})
const asked = (operationId = OPERATION) => row(`asked-${operationId}`, 'user', `Plan for ${operationId}?`, 'accepted_user', operationId)
const answered = (content: string) => row('answer', 'assistant', content, 'terminal_result')

/** The journal of a turn so far: the turn's start is event 0, and each word it said is an event of its own. */
const journalOf = (...events: readonly (string | object)[]) => Response.json({
  events: [{ type: 'run_started' }, ...events.map((event) => (
    typeof event === 'string' ? { type: 'text_delta', delta: event } : event
  ))].map((event, seq) => ({ seq, event })),
  has_more: false,
  next_since_seq: events.length,
  next_since_offset: 1,
})
const attempt = (attempt_index: number) => ({ type: 'agent_core_runtime_attempt_started', attempt_index })
const toolEvent = { type: 'tool_event' }
const unreadable = () => Response.json({ error: 'busy' }, { status: 503 })

/** What the server answers each time that the message with this id is sent. */
type Answer = (operationId: string, signal: AbortSignal) => Response
/** The request is taken in this state, and `frames` follow. The response stays open. */
const streams = (state: KeeperRunAcceptance['state'], ...frames: readonly ReturnType<typeof chatFrame>[]): Answer =>
  (operationId, signal) => chatResponse([chatFrame(runStarted({ operationId, state, queuedCount: 0 })), ...frames], signal)

let observer: ReadableStreamDefaultController<Uint8Array>
let watching: Promise<unknown>

function serve(server: {
  history: readonly object[]
  state?: string
  readonly executionId?: string
  journal: () => Response | Promise<Response>
  readonly answers?: readonly Answer[]
}) {
  const journalReads: string[] = []
  let sent = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const { pathname, searchParams } = new URL(String(input), window.location.origin)
    if (pathname === '/api/v1/auth/events') {
      return new Response(new ReadableStream({ start: (controller) => { observer = controller } }), { headers: observerHeaders })
    }
    if (pathname.endsWith('/chat/history/page')) {
      return Response.json({ messages: server.history, has_more: false, next_cursor: null })
    }
    if (pathname === '/api/v1/keepers/chat/stream') {
      const { request_id } = JSON.parse(String(init?.body)) as { readonly request_id: string }
      return server.answers![sent++]!(request_id, init!.signal!)
    }
    if (pathname.endsWith('/chat/events')) {
      journalReads.push(searchParams.get('operation_id')!)
      return server.journal()
    }
    const operation_id = /\/chat\/operations\/([^/]+)$/.exec(pathname)?.[1]
    if (operation_id) {
      return Response.json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id,
        state: server.state ?? 'Running',
        batch_execution_id: server.executionId,
      })
    }
    return Response.json({ messages: [], operations: [], rows: [] })
  }))
  return { journalReads }
}

async function open() {
  watching = startObserverStream({ autoReconnect: false })
  await waitFor(() => expect(observerConnected.value).toBe(true))
  render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
}

/** The observer's copy of an event at `seq` of a request's journal, or of one that is not in the journal. */
async function hear(seq: number | null, ag_ui_event: object, operation_id = OPERATION) {
  const position = seq === null ? {} : { seq, frame_index: 0 }
  const event = { type: 'keeper_chat_operation_event', name: KEEPER, operation_id, ...position, ag_ui_event, ts_unix: 1 }
  await act(async () => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(event)}\n\n`)))
}
const said = (delta: string) => ({ type: 'TEXT_MESSAGE_CONTENT', delta })
const attemptStarted = (attempt_index: number) => ({
  ...turnStarted(), name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: { attempt_index },
})
/** A tool call is known by its place in the stream. */
const called = (toolCallName: string, toolCallBlockIndex = 0) => ({
  type: 'TOOL_CALL_START', toolCallName, metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex } },
})

const tools = () => screen.queryAllByTestId('chat-tool-card').map((card) => card.querySelector('summary')!.textContent)
const failed = () => document.querySelector('article[data-role=assistant][data-delivery-state=Failed]')
const replies = () => Array.from(
  document.querySelectorAll('article[data-role=assistant] .kp-msg-body'),
  (body) => body.textContent!.trim(),
)
const send = (message: string) => {
  const box = screen.getByLabelText<HTMLTextAreaElement>('Keeper 채팅 입력')
  fireEvent.input(box, { target: { value: message } })
  fireEvent.keyDown(box, { key: 'Enter' })
}
const settled = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })

beforeEach(() => {
  bumpSessionEpoch()
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(async () => {
  cleanup()
  setDocumentHidden(false)
  stopObserverStream()
  await watching
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

describe('a reply that is still being written', () => {
  it('is shown from its start when the chat is opened, and goes on from there', async () => {
    serve({ history: [asked()], journal: () => journalOf('The plan ', 'has ') })
    await open()
    await waitFor(() => expect(replies()).toEqual(['The plan has']))
    await hear(2, said('has '))
    await hear(3, said('three steps'))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('waits for its first words when they were said before its events came here', async () => {
    let answer!: (response: Response) => void
    serve({ history: [], journal: () => new Promise((resolve) => { answer = resolve }) })
    await open()
    await hear(3, said('three '))
    await hear(4, said('steps'))
    await waitFor(() => expect(answer).toBeDefined())
    await settled()
    expect(replies()).toEqual([])
    await act(async () => answer(journalOf('The plan ', 'has ', 'three ')))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('shows the tools that it called while its first words were read', async () => {
    let answer!: (response: Response) => void
    serve({ history: [], journal: () => new Promise((resolve) => { answer = resolve }) })
    await open()
    await hear(2, called('Read'))
    await hear(3, said('has '))
    await waitFor(() => expect(answer).toBeDefined())
    await act(async () => answer(journalOf('The plan ', toolEvent, 'has ', toolEvent, 'three ')))
    await waitFor(() => expect(replies()).toEqual(['The plan has three']))
    expect(tools()).toEqual([expect.stringContaining('Read')])
    // These two were on their way while the journal was read.
    await hear(4, called('Grep', 1))
    await hear(5, said('three '))
    await waitFor(() => expect(tools()).toEqual([expect.stringContaining('Read'), expect.stringContaining('Grep')]))
    await settled()
    expect(replies()).toEqual(['The plan has three'])
    await hear(6, said('steps'))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('gets the words that were said while the connection was down', async () => {
    serve({ history: [], journal: () => journalOf('The plan ', 'has ', 'three ') })
    await open()
    await hear(0, turnStarted())
    await hear(1, said('The plan '))
    await waitFor(() => expect(replies()).toEqual(['The plan']))
    act(() => markStreamGap('test'))
    await hear(4, said('steps'))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('starts over when it was tried again while the connection was down', async () => {
    serve({ history: [], journal: () => journalOf(attempt(1), 'A first try', toolEvent, attempt(2)) })
    await open()
    await hear(0, turnStarted())
    await hear(1, attemptStarted(1))
    await hear(2, said('A first try'))
    await hear(3, called('Read'))
    await waitFor(() => expect(replies()).toEqual(['A first try']))
    expect(tools()).toEqual([expect.stringContaining('Read')])
    act(() => markStreamGap('test'))
    await waitFor(() => expect(replies()).not.toContain('A first try'))
    expect(tools()).toEqual([])
    await hear(5, said('The plan'))
    await waitFor(() => expect(replies()).toEqual(['The plan']))
  })

  it('says that it was cancelled while the connection was down', async () => {
    const server = { history: [asked()], state: 'Running', journal: () => journalOf('The plan ') }
    serve(server)
    await open()
    await waitFor(() => expect(replies()).toEqual(['The plan']))
    server.state = 'Cancelled'
    act(() => markStreamGap('test'))
    await waitFor(() => expect(failed()).not.toBeNull())
    expect(replies()).toEqual(['The plan'])
  })

  it('goes on after its tab was hidden', async () => {
    const { journalReads } = serve({
      history: [],
      journal: unreadable,
      answers: [
        streams('Running', chatFrame(said('The plan '), '1:0')),
        streams('Running', chatFrame(said('The plan '), '1:0'), chatFrame(said('has three steps'), '2:0')),
      ],
    })
    await open()
    send('Plan it')
    await waitFor(() => expect(replies()).toEqual(['The plan']))
    act(() => setDocumentHidden(true))
    await settled()
    expect(replies()).toEqual(['The plan'])
    act(() => setDocumentHidden(false))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
    expect(journalReads).toEqual([])
  })

  it('says that it was cancelled while its tab was hidden', async () => {
    const earlier = row('earlier', 'assistant', 'Hello', 'terminal_result', 'op-0')
    serve({
      history: [earlier],
      state: 'Queued',
      journal: () => journalOf(),
      answers: [streams('Queued'), streams('Cancelled', chatFrame(runFinished('cancelled')))],
    })
    await open()
    send('Plan it')
    await waitFor(() => expect(document.querySelector('[data-role=user][data-delivery-state=Queued]')).not.toBeNull())
    act(() => setDocumentHidden(true))
    act(() => setDocumentHidden(false))
    await waitFor(() => expect(failed()).not.toBeNull())
  })

  it.each(['cannot be read', 'may not be read'])('is shown from where its events begin when the journal %s', async (why) => {
    if (why === 'may not be read') authSession.value = makeSignedInSession({ role: 'worker' })
    serve({ history: [asked()], journal: unreadable })
    await open()
    await hear(3, said('three '))
    await hear(4, said('steps'))
    await waitFor(() => expect(replies()).toEqual(['three steps']))
  })

  it('gives way to the stored answer when it ended while the connection was down', async () => {
    const server = { history: [asked()] as readonly object[], state: 'Running', journal: () => journalOf('The plan ') }
    serve(server)
    await open()
    await waitFor(() => expect(replies()).toEqual(['The plan']))
    server.state = 'Succeeded'
    server.history = [asked(), answered('The plan has three steps')]
    act(() => markStreamGap('test'))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
    await hear(null, runFinished())
    await settled()
    expect(replies()).toEqual(['The plan has three steps'])
  })

  it('does not repeat the words that were stored when the request stopped for an approval', async () => {
    const waiting = row('words', 'assistant', 'May I delete it?', 'terminal_result', OPERATION, 'operation_native')
    const server = { history: [asked(), waiting], state: 'Queued', journal: () => journalOf('May I delete it?') }
    const { journalReads } = serve(server)
    await open()
    await screen.findByText('May I delete it?')
    await settled()
    expect(replies()).toEqual(['May I delete it?'])
    expect(journalReads).toEqual([])
    await hear(3, turnStarted())
    await hear(4, said('Deleted.'))
    await waitFor(() => expect(replies()).toEqual(['May I delete it?', 'Deleted.']))
    server.state = 'Running'
    server.journal = () => journalOf('May I delete it?', { type: 'run_finished' }, { type: 'run_started' }, 'Deleted.')
    act(() => markStreamGap('test'))
    await waitFor(() => expect(journalReads).toHaveLength(1))
    await settled()
    expect(replies()).toEqual(['May I delete it?', 'Deleted.'])
  })

  it('is one reply when it answers two questions at once', async () => {
    serve({
      history: [asked(), asked('op-2')], executionId: OPERATION, journal: () => journalOf('Both ', 'plans '),
    })
    await open()
    await waitFor(() => expect(replies()).toEqual(['Both plans']))
    for (const operationId of [OPERATION, 'op-2']) await hear(3, said('are ready'), operationId)
    await waitFor(() => expect(replies()).toEqual(['Both plans are ready']))
    await settled()
    expect(replies()).toEqual(['Both plans are ready'])
  })
})
