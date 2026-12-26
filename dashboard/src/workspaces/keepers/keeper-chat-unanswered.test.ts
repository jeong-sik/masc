// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { markStreamGap } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { chatFrame, runStarted } from '../../test-support/keeper-run-frames'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const KEEPER = 'scout'
const OPERATION = 'op-1'
const FIRST_PART = 'The plan has'
const SAID = `${FIRST_PART} three steps`
const APPROVAL_QUESTION = 'May I delete it?'
const STOP_ROW = 'Keeper request failed: operator interrupted the turn'
const FAILURE = 'Keeper request failed: the server restarted before this request finished.'

const [keeper] = keeperRosterRows([{ name: KEEPER, ownership: { kind: 'operator' } }])

/** The row the server stores for a request that ended without an answer. */
const ended = (failure_kind: string, slot = 'terminal_result', operation_id = OPERATION) => ({
  id: `row-${slot}-${operation_id}`,
  role: 'request_failure',
  content: failure_kind === 'cancelled' ? STOP_ROW : FAILURE,
  ts: 3,
  turn_ref: 'trace#1',
  failure_kind,
  delivery_key: { kind: 'operation', operation_id },
  transcript_slot: { kind: slot },
})
/** An answer that the server stored. */
const answered = (operation_id: string) => ({
  id: `row-answer-${operation_id}`,
  role: 'assistant',
  content: SAID,
  ts: 2,
  turn_ref: 'trace#1',
  delivery_key: { kind: 'operation', operation_id },
  transcript_slot: { kind: 'terminal_result' },
})
/** What the Keeper had said when the request stopped for an approval. The request goes on after it. */
const waited = {
  id: 'row-waited',
  role: 'assistant',
  content: APPROVAL_QUESTION,
  ts: 2,
  turn_ref: 'trace#0',
  delivery_key: { kind: 'operation_native', operation_id: OPERATION, continuation_id: 'run-1' },
  transcript_slot: { kind: 'terminal_result' },
}
/** The server's copy of the question. Its words tell it from the copy that this screen drew when it was sent. */
const STORED_QUESTION = 'What is the plan, as stored?'
const asked = (operation_id = OPERATION) => ({
  id: `row-asked-${operation_id}`,
  role: 'user',
  content: STORED_QUESTION,
  ts: 1,
  delivery_key: { kind: 'operation', operation_id },
  transcript_slot: { kind: 'accepted_user' },
})

const json = (body: unknown) => Response.json(body)
/** A response with these events, and with a last one as soon as that is known. */
const frames = (list: readonly object[], last?: Promise<object>) => new Response(new ReadableStream({
  async start(controller) {
    controller.enqueue(new TextEncoder().encode(list.map((frame) => `data: ${JSON.stringify(frame)}\n\n`).join('')))
    if (last) controller.enqueue(chatFrame(await last))
    controller.close()
  },
}), { headers: { 'Content-Type': 'text/event-stream' } })
const says = (delta: string) => ({ type: 'TEXT_MESSAGE_CONTENT', delta })
const RUN_STOPPED = { type: 'RUN_ERROR', message: 'The run ended.', code: 'Turn_cancelled' }
const RUN_FAILED = { type: 'RUN_ERROR', message: 'The run ended.', code: 'Turn_exception' }

function serve(server: {
  /** `sent` is the request that was sent, once there is one. */
  readonly history: (sent: string | null) => readonly object[]
  /** What the run of that request streams after its start. */
  readonly run?: readonly object[]
  /** What it ends with, when that comes later than the rest. */
  readonly end?: Promise<object>
  readonly state?: () => string
  /** The request whose run answered this one too. */
  readonly executionId?: string
  /** `since` is the last event of the page before, or null for the first page. */
  readonly journal?: (since: string | null) => Response
}) {
  let sent: string | null = null
  let historyReads = 0
  const journalReads: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const { pathname, searchParams } = new URL(String(input), window.location.origin)
    if (pathname === '/api/v1/keepers/chat/stream') {
      const { request_id } = JSON.parse(String(init?.body)) as { request_id: string }
      sent = request_id
      const { executionId } = server
      return frames([
        runStarted({ operationId: request_id, state: 'Running', queuedCount: 0 }),
        ...executionId === undefined ? [] : [{
          type: 'CUSTOM',
          name: 'masc.KEEPER_CHAT_BATCH_BOUND',
          value: { operation_id: request_id, execution_id: executionId },
        }],
        ...server.run!,
      ], server.end)
    }
    if (pathname.endsWith('/chat/history/page')) {
      historyReads += 1
      return json({ messages: server.history(sent), has_more: false, next_cursor: null })
    }
    if (pathname.endsWith('/chat/events')) {
      journalReads.push(searchParams.get('operation_id')!)
      return server.journal!(searchParams.get('since_seq'))
    }
    const operation_id = /\/chat\/operations\/([^/]+)$/.exec(pathname)?.[1]
    if (operation_id) {
      return json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id,
        state: server.state?.() ?? 'Failed',
        batch_execution_id: server.executionId,
      })
    }
    return json({ messages: [], operations: [], rows: [] })
  }))
  return { journalReads, historyReads: () => historyReads }
}

const STARTED = { type: 'run_started' }
const FINISHED = { type: 'run_finished' }
const CUT = { type: 'event_error', message: 'cut' }
const word = (delta: string) => ({ type: 'text_delta', delta })
/** A page of a journal. `next` is where the page after it begins. */
const journalPage = (events: readonly object[], next: { next_since_seq?: number; next_since_offset?: number } = {}) => json({
  events: events.map((event, seq) => ({ seq, event })),
  has_more: next.next_since_seq !== undefined,
  ...next,
})
/** The journal of a request that ended without an answer, after its turn had said `words`. */
const said = (...words: readonly string[]) => journalPage([STARTED, ...words.map(word), CUT])

const open = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
const send = (text: string) => {
  const box = screen.getByLabelText<HTMLTextAreaElement>(KEEPER_CHAT_INPUT_LABEL)
  fireEvent.input(box, { target: { value: text } })
  fireEvent.keyDown(box, { key: 'Enter' })
}
const rowOf = async (text: string) => (await screen.findByText(text)).closest('article')!
/** Time for an answer that would change the screen to do so. */
const settled = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })

beforeEach(() => {
  bumpSessionEpoch()
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  localStorage.clear()
  vi.unstubAllGlobals()
})

/** The live stream had a gap, so the chat reads its history once more. */
async function readAgain(historyReads: () => number) {
  const before = historyReads()
  act(() => markStreamGap('test'))
  await waitFor(() => expect(historyReads()).toBeGreaterThan(before))
  await act(async () => {})
}

describe('what a turn without an answer had said', () => {
  it('stays in its place when a person stopped it, and the stop is no failure', async () => {
    const { journalReads } = serve({
      history: (sent) => sent === null ? [] : [asked(sent), ended('cancelled', 'terminal_result', sent)],
      run: [says(SAID), RUN_STOPPED],
    })
    open()
    send('What is the plan?')
    await screen.findByText(STORED_QUESTION)
    const row = await rowOf(SAID)
    within(row).getByRole('status')
    expect(row.textContent).not.toContain(STOP_ROW)
    expect(row.textContent).not.toContain('The run ended.')
    expect(document.querySelectorAll('article')).toHaveLength(2)
    expect(journalReads).toEqual([])
  })

  it('stays in its place when it failed, with the reason under it', async () => {
    const { journalReads } = serve({
      history: (sent) => sent === null ? [] : [asked(sent), ended('server_unavailable', 'terminal_result', sent)],
      run: [says(SAID), RUN_FAILED],
    })
    open()
    send('What is the plan?')
    await screen.findByText(STORED_QUESTION)
    const row = await rowOf(SAID)
    expect(row.textContent).toContain(FAILURE)
    expect(row.textContent).not.toContain('The run ended.')
    expect(document.querySelectorAll('article')).toHaveLength(2)
    expect(journalReads).toEqual([])
  })

  it.each(['cancelled', 'server_unavailable'])('is read back once when the chat is opened afterwards (%s)', async (kind) => {
    const { journalReads, historyReads } = serve({
      history: () => [asked(), ended(kind), ended(kind, 'settled_failure')],
      journal: () => said(SAID),
    })
    open()
    await rowOf(SAID)
    await readAgain(historyReads)
    expect(screen.getAllByText(SAID)).toHaveLength(1)
    expect(journalReads).toEqual([OPERATION])
  })

  it('leaves the row as it is when the turn had said nothing', async () => {
    const { journalReads, historyReads } = serve({
      history: () => [asked(), ended('server_unavailable')],
      journal: () => said(),
    })
    open()
    await screen.findByText(FAILURE)
    await readAgain(historyReads)
    expect(document.querySelector('[data-role=request_failure]')!.textContent).toContain(FAILURE)
    expect(journalReads).toEqual([OPERATION])
  })

  it('is asked for again after the journal could not be read', async () => {
    const answers = [() => Response.json({ error: 'busy' }, { status: 503 }), () => said(SAID)]
    const { journalReads, historyReads } = serve({
      history: () => [asked(), ended('server_unavailable')],
      journal: () => answers[journalReads.length - 1]!(),
    })
    open()
    await screen.findByText(FAILURE)
    await waitFor(() => expect(journalReads).toEqual([OPERATION]))
    await waitFor(async () => {
      await readAgain(historyReads)
      expect(journalReads).toEqual([OPERATION, OPERATION])
    })
    await rowOf(SAID)
  })

  it('is asked for again when the journal could be read only in part', async () => {
    let isBusy = true
    const { historyReads } = serve({
      history: () => [asked(), ended('cancelled')],
      journal: (since) => since === null
        ? journalPage([STARTED, word(FIRST_PART)], { next_since_seq: 1, next_since_offset: 1 })
        : isBusy ? Response.json({ error: 'busy' }, { status: 503 }) : journalPage([word(' three steps'), CUT]),
    })
    open()
    await rowOf(FIRST_PART)
    isBusy = false
    await readAgain(historyReads)
    await rowOf(SAID)
  })

  it('is read back whole, without the call that was running, when this screen had lost the stream', async () => {
    let isStopped = false
    const { journalReads, historyReads } = serve({
      history: (sent) => sent === null ? []
        : isStopped ? [asked(sent), ended('cancelled', 'terminal_result', sent)] : [asked(sent)],
      run: [
        says(FIRST_PART),
        { type: 'TOOL_CALL_START', toolCallName: 'Read', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
      ],
      state: () => isStopped ? 'Cancelled' : 'Running',
      journal: () => said(isStopped ? SAID : FIRST_PART),
    })
    open()
    send('What is the plan?')
    await screen.findByTestId('chat-tool-card')
    await waitFor(() => expect(journalReads).toHaveLength(1))
    isStopped = true
    await readAgain(historyReads)
    within(await rowOf(SAID)).getByRole('status')
    expect(screen.queryByText(FIRST_PART)).toBeNull()
    expect(screen.queryByTestId('chat-tool-card')).toBeNull()
  })

  it('stands once when the turn was answering several messages', async () => {
    const { journalReads } = serve({
      history: () => [asked(), asked('op-2'), ended('cancelled'), ended('cancelled', 'terminal_result', 'op-2')],
      executionId: OPERATION,
      journal: () => said(SAID),
    })
    open()
    await rowOf(SAID)
    await waitFor(() => expect(new Set(journalReads)).toEqual(new Set([OPERATION, 'op-2'])))
    await settled()
    expect(screen.getAllByText(SAID)).toHaveLength(1)
  })

  it('stays when the turn was answering several messages and their ends were read before the run ended here', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    let end!: (event: object) => void
    const { historyReads } = serve({
      history: (sent) => sent === null ? [] : [
        asked(), asked(sent), ended('server_unavailable'), ended('server_unavailable', 'terminal_result', sent),
      ],
      executionId: OPERATION,
      run: [says(SAID)],
      end: new Promise((resolve) => { end = resolve }),
    })
    open()
    send('What is the plan?')
    await rowOf(SAID)
    await readAgain(historyReads)
    await screen.findByText(FAILURE)
    const before = historyReads()
    await act(async () => end(RUN_FAILED))
    await waitFor(() => expect(historyReads()).toBeGreaterThan(before))
    await settled()
    expect((await rowOf(SAID)).textContent).toContain(FAILURE)
  })

  it('is not repeated under an answer that is there and could not be delivered', async () => {
    let end!: (event: object) => void
    const { historyReads } = serve({
      history: (sent) => sent === null ? [] : [asked(sent), answered(sent), ended('delivery_failed', 'settled_failure', sent)],
      run: [says(SAID)],
      end: new Promise((resolve) => { end = resolve }),
    })
    open()
    send('What is the plan?')
    await rowOf(SAID)
    // The server stores both rows before the run ends here.
    await readAgain(historyReads)
    await screen.findByText(FAILURE)
    expect(screen.getAllByText(SAID)).toHaveLength(1)
    const before = historyReads()
    await act(async () => end(RUN_FAILED))
    await waitFor(() => expect(historyReads()).toBeGreaterThan(before))
    await settled()
    expect(screen.getAllByText(SAID)).toHaveLength(1)
  })

  it('has a row of its own after the words that were said before an approval', async () => {
    serve({
      history: () => [asked(), waited, ended('cancelled')],
      journal: () => journalPage([STARTED, word(APPROVAL_QUESTION), FINISHED, STARTED, word(SAID), CUT]),
    })
    open()
    const row = await rowOf(SAID)
    expect(row).not.toBe(await rowOf(APPROVAL_QUESTION))
  })

  it('does not repeat the words that were said before an approval when nothing came after them', async () => {
    const { journalReads } = serve({
      history: () => [asked(), waited, ended('cancelled')],
      journal: () => journalPage([STARTED, word(APPROVAL_QUESTION), FINISHED, CUT]),
    })
    open()
    await waitFor(() => expect(journalReads).toEqual([OPERATION]))
    await settled()
    expect(screen.getAllByText(APPROVAL_QUESTION)).toHaveLength(1)
  })

  it('stays when the broadcasts are shown, also for someone who may not read the journal', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const { historyReads } = serve({
      history: (sent) => sent === null ? [] : [asked(sent), ended('cancelled', 'terminal_result', sent)],
      run: [says(SAID), RUN_STOPPED],
    })
    open()
    send('What is the plan?')
    await screen.findByText(STORED_QUESTION)
    await rowOf(SAID)
    const before = historyReads()
    fireEvent.click(screen.getByTestId('chat-display-menu'))
    fireEvent.click(screen.getByTestId('chat-toggle-broadcast'))
    await waitFor(() => expect(historyReads()).toBeGreaterThan(before))
    await settled()
    await rowOf(SAID)
  })

  it('is not asked for by someone who may not read it', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const { journalReads } = serve({ history: () => [asked(), ended('server_unavailable')] })
    open()
    await screen.findByText(FAILURE)
    expect(journalReads).toEqual([])
  })
})
