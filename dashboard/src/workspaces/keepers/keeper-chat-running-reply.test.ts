// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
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
import { isKeepersTurnsGqlUrl } from '../../test-support/keepers-graphql'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const KEEPER = 'scout'
const OPERATION = 'op-1'
const keeper = keeperRosterRows([{ name: KEEPER, ownership: { kind: 'operator' } }])[0]!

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
/** What a turn asked before its request stopped for an approval, as the server stores it. */
const QUESTION = 'May I delete it?'
const TURN = 'trace-1#3'
const waiting = { ...row('words', 'assistant', QUESTION, 'terminal_result', OPERATION, 'operation_native'), turn_ref: TURN }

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
type Frames = readonly ReturnType<typeof chatFrame>[]
const taken = (operationId: string, state: KeeperRunAcceptance['state']) =>
  chatFrame(runStarted({ operationId, state, queuedCount: 0 }))
/** The request is taken in this state, and `frames` follow. The response stays open. */
const streams = (state: KeeperRunAcceptance['state'], ...frames: Frames): Answer =>
  (operationId, signal) => chatResponse([taken(operationId, state), ...frames], signal)
/** The same, and the connection breaks after the last of `frames`. The Keeper goes on. */
const breaksOff = (state: KeeperRunAcceptance['state'], ...frames: Frames): Answer =>
  (operationId) => chatResponse([taken(operationId, state), ...frames])

let observer: ReadableStreamDefaultController<Uint8Array>
let watching: Promise<unknown>

function serve(server: {
  history: readonly object[]
  state?: string
  readonly executionId?: string
  journal: () => Response | Promise<Response>
  readonly answers?: readonly Answer[]
  readonly turns?: () => Promise<Response>
}) {
  const journalReads: string[] = []
  /** The ids of the messages that this tab sent. */
  const sent: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const { pathname, searchParams } = new URL(String(input), window.location.origin)
    if (pathname === '/api/v1/auth/events') {
      return new Response(new ReadableStream({ start: (controller) => { observer = controller } }), { headers: observerHeaders })
    }
    if (server.turns && isKeepersTurnsGqlUrl(String(input), init)) return server.turns()
    if (pathname.endsWith('/chat/history/page')) {
      return Response.json({ messages: server.history, has_more: false, next_cursor: null })
    }
    if (pathname === '/api/v1/keepers/chat/stream') {
      const { request_id } = JSON.parse(String(init?.body)) as { readonly request_id: string }
      return server.answers![sent.push(request_id) - 1]!(request_id, init!.signal!)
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
  return { journalReads, sent }
}

async function open(shown = keeper) {
  watching = startObserverStream({ autoReconnect: false })
  await waitFor(() => expect(observerConnected.value).toBe(true))
  render(html`<${KeeperChatTab} keeper=${shown} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
}

const observe = (event: object) => act(async () => observer.enqueue(chatFrame(event)))
/** The observer's copy of an event at `seq` of a request's journal, or of one that is not in the journal. */
const hear = (seq: number | null, ag_ui_event: object, operation_id = OPERATION) => observe({
  type: 'keeper_chat_operation_event', name: KEEPER, operation_id, ag_ui_event, ts_unix: 1,
  ...(seq === null ? {} : { seq, frame_index: 0 }),
})
/** Somebody wrote to the recorded conversation. */
const appended = () => observe({ type: 'keeper_chat_appended', name: KEEPER })
const said = (delta: string) => ({ type: 'TEXT_MESSAGE_CONTENT', delta })
const attemptStarted = (attempt_index: number) => ({
  ...turnStarted(), name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: { attempt_index },
})
/** A tool call is known by its place in the stream. */
const called = (toolCallName: string, toolCallBlockIndex = 0) => ({
  type: 'TOOL_CALL_START', toolCallName, metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex } },
})
/** The end of a run that waits for an approval. The server has stored its words before it says so. */
const stoppedForApproval = {
  ...turnStarted(),
  name: 'masc.KEEPER_REPLY_DETAILS',
  value: { reply: QUESTION, turn_ref: TURN, turn_outcome: 'external_effect_pending' },
}

const tools = () => screen.queryAllByTestId('chat-tool-card').map((card) => card.querySelector('summary')!.textContent)
const failed = () => document.querySelector('article[data-role=assistant][data-delivery-state=Failed]')
const replies = () => Array.from(
  document.querySelectorAll('article[data-role=assistant] .kp-msg-body'),
  (body) => body.textContent!.trim(),
)
/** What the chat shows of the question, whole or in part. */
const questions = () => replies().filter((reply) => QUESTION.startsWith(reply))
const box = () => screen.getByLabelText<HTMLTextAreaElement>(KEEPER_CHAT_INPUT_LABEL)
const send = (message: string, key: { readonly metaKey?: boolean } = {}) => {
  fireEvent.input(box(), { target: { value: message } })
  fireEvent.keyDown(box(), { key: 'Enter', ...key })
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
    await waitFor(() => {
      expect(replies()).toEqual(['A first try'])
      expect(tools()).toEqual([expect.stringContaining('Read')])
    })
    act(() => markStreamGap('test'))
    await waitFor(() => expect(replies()).not.toContain('A first try'))
    expect(tools()).toEqual([])
    await hear(5, said('The plan'))
    await waitFor(() => expect(replies()).toEqual(['The plan']))
  })

  it('starts over with the next read when the journal could not be read at once', async () => {
    const server = { history: [], journal: unreadable }
    serve(server)
    await open()
    await hear(0, turnStarted())
    await hear(1, attemptStarted(1))
    await hear(2, said('A first try'))
    await hear(3, called('Read'))
    act(() => markStreamGap('test'))
    await hear(5, said(' The plan'))
    await waitFor(() => {
      expect(replies()).toEqual(['A first try The plan'])
      expect(tools()).toEqual([expect.stringContaining('Read')])
    })
    server.journal = () => journalOf(attempt(1), 'A first try', toolEvent, attempt(2), 'The plan')
    act(() => markStreamGap('test'))
    await waitFor(() => {
      expect(replies()).toEqual(['The plan'])
      expect(tools()).toEqual([])
    })
  })

  it('gets its first words when the journal can be read again', async () => {
    const server = { history: [asked()], journal: unreadable }
    serve(server)
    await open()
    await hear(3, said('three steps'))
    await waitFor(() => expect(replies()).toEqual(['three steps']))
    server.journal = () => journalOf('The plan ', 'has ', 'three steps')
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('goes on in its row when its own connection breaks', async () => {
    const { sent } = serve({
      history: [],
      journal: () => journalOf('The plan ', toolEvent, 'has '),
      answers: [breaksOff('Running', chatFrame(said('The plan '), '1:0'), chatFrame(called('Read'), '2:0'))],
    })
    await open()
    send('Plan it')
    await waitFor(() => expect(replies()).toEqual(['The plan has']))
    // The observer's copy of a call that is drawn already comes after the connection broke.
    await hear(2, called('Read'), sent[0])
    await hear(4, said('three steps'), sent[0])
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
    expect(tools()).toEqual([expect.stringContaining('Read')])
  })

  it('goes on once the server is back when its connection broke because that was away', async () => {
    const server = {
      history: [], journal: unreadable, answers: [breaksOff('Running', chatFrame(said('The plan '), '1:0'))],
    }
    const { journalReads } = serve(server)
    await open()
    send('Plan it')
    await waitFor(() => expect(journalReads).toHaveLength(1))
    await settled()
    expect(failed()).toBeNull()
    server.journal = () => journalOf('The plan ', 'has three steps')
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
  })

  it('no longer waits when its turn began after its connection broke', async () => {
    serve({ history: [], journal: () => journalOf(), answers: [breaksOff('Queued')] })
    await open()
    send('Plan it')
    await waitFor(() => expect(document.querySelector('[data-role=user][data-delivery-state=Delivered]')).not.toBeNull())
  })

  it('is drawn when its turn comes after a steer went first', async () => {
    const { sent } = serve({
      history: [],
      state: 'Queued',
      journal: () => journalOf(),
      turns: async () => unreadable(),
      answers: [streams('Queued'), streams('Running')],
    })
    await open({ ...keeper, chat_control_token: 'token' })
    send('Plan it')
    await waitFor(() => expect(document.querySelector('[data-role=user][data-delivery-state=Queued]')).not.toBeNull())
    send('Look at this first', { metaKey: true })
    await waitFor(() => expect(sent).toHaveLength(2))
    await hear(0, turnStarted(), sent[0])
    await hear(1, said('The plan has three steps'), sent[0])
    await waitFor(() => expect(replies()).toContain('The plan has three steps'))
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

  it('goes on when a steer could not leave its tab before that was hidden', async () => {
    let answerTurns!: () => void
    const isAnswered = new Promise<void>((resolve) => { answerTurns = resolve })
    serve({
      history: [],
      journal: unreadable,
      turns: () => isAnswered.then(unreadable),
      answers: [
        streams('Running', chatFrame(said('The plan '), '1:0')),
        streams('Running', chatFrame(said('has three steps'), '2:0')),
      ],
    })
    await open({ ...keeper, chat_control_token: 'token' })
    send('Plan it')
    await waitFor(() => expect(replies()).toEqual(['The plan']))
    send('Make it shorter', { metaKey: true })
    act(() => setDocumentHidden(true))
    await act(async () => answerTurns())
    await within(box().parentElement!).findByRole('alert')
    act(() => setDocumentHidden(false))
    await waitFor(() => expect(replies()).toEqual(['The plan has three steps']))
    expect(box().value).toBe('Make it shorter')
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
    const server = { history: [asked(), waiting], state: 'Queued', journal: () => journalOf(QUESTION) }
    const { journalReads } = serve(server)
    await open()
    await screen.findByText(QUESTION)
    await settled()
    expect(replies()).toEqual([QUESTION])
    expect(journalReads).toEqual([])
    await hear(3, turnStarted())
    await hear(4, said('Deleted.'))
    await waitFor(() => expect(replies()).toEqual([QUESTION, 'Deleted.']))
    server.state = 'Running'
    server.journal = () => journalOf(QUESTION, { type: 'run_finished' }, { type: 'run_started' }, 'Deleted.')
    act(() => markStreamGap('test'))
    await waitFor(() => expect(journalReads).toHaveLength(1))
    await settled()
    expect(replies()).toEqual([QUESTION, 'Deleted.'])
  })

  it('does not repeat them when the request stopped while the connection was down', async () => {
    const server = { history: [asked()], state: 'Running', journal: () => journalOf('May I ') }
    serve(server)
    await open()
    await waitFor(() => expect(questions()).toEqual(['May I']))
    server.state = 'Queued'
    server.history = [asked(), waiting]
    act(() => markStreamGap('test'))
    await waitFor(() => expect(questions()).toEqual([QUESTION]))
  })

  it('does not repeat them when the request stopped while its journal was read', async () => {
    let answer!: (response: Response) => void
    const server = {
      history: [asked()],
      journal: () => new Promise<Response>((resolve) => { answer = resolve }),
    }
    serve(server)
    await open()
    await waitFor(() => expect(answer).toBeDefined())
    server.history = [asked(), waiting]
    await appended()
    await screen.findByText(QUESTION)
    await hear(2, called('Read'))
    await hear(3, stoppedForApproval)
    await settled()
    await act(async () => answer(journalOf('May I ')))
    await waitFor(() => expect(tools()).toEqual([expect.stringContaining('Read')]))
    await waitFor(() => expect(questions()).toEqual([QUESTION]))
  })

  it('does not repeat them when the request stopped while its tab was hidden', async () => {
    const server = {
      history: [] as readonly object[],
      journal: unreadable,
      answers: [
        streams('Running', chatFrame(said('May I '), '1:0')),
        streams('Queued', chatFrame(said('May I '), '1:0'), chatFrame(said('delete it?'), '2:0'), chatFrame(stoppedForApproval, '3:0')),
      ],
    }
    serve(server)
    await open()
    send('Tidy up')
    await waitFor(() => expect(questions()).toEqual(['May I']))
    act(() => setDocumentHidden(true))
    server.history = [waiting]
    await appended()
    await screen.findByText(QUESTION)
    act(() => setDocumentHidden(false))
    await waitFor(() => expect(questions()).toEqual([QUESTION]))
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
