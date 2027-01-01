// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, registerWorkspaceTargets, resetAuthStateForTests } from '../../core/auth'
import { markStreamGap, observerConnected, startObserverStream, stopObserverStream } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { chatResponse, runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const KEEPER = 'scout'
const WHY = 'Keeper owner is not ready'

const [keeper] = keeperRosterRows([{ name: KEEPER, ownership: { kind: 'operator' } }])

interface Posted {
  readonly reply_mode?: 'side_question'
  readonly request_id: string
  readonly message: string
  readonly user_blocks?: readonly { readonly attachment_id?: string }[]
}

type Answer = (posted: Posted, signal: AbortSignal) => Response | Promise<Response>

const frame = (event: object) => new TextEncoder().encode(`data: ${JSON.stringify(event)}\n\n`)
const events = (body: BodyInit) => new Response(body, { headers: { 'Content-Type': 'text/event-stream' } })
const started = ({ request_id }: Posted) => frame(runStarted({ operationId: request_id, state: 'Running', queuedCount: 0 }))

const refused: Answer = () => Response.json({ error: WHY }, { status: 403 })
const refusedInStream: Answer = () => events(frame({ type: 'RUN_ERROR', message: WHY, code: 'owner_unavailable' }))
const answered: Answer = (posted) => chatResponse([started(posted), frame(runFinished())])
/** A turn that goes on until the chat lets it go. */
const running: Answer = (posted, signal) => events(new ReadableStream({
  start(controller) {
    controller.enqueue(started(posted))
    signal.addEventListener('abort', () => controller.error(signal.reason))
  },
}))
/** The message waits for the running turn to end. */
const queued: Answer = ({ request_id }) =>
  events(frame(runStarted({ operationId: request_id, state: 'Queued', queuedCount: 1 })))
/** After these the server may hold the message. */
const UNSURE: readonly (readonly [string, Answer])[] = [
  ['got no answer', () => { throw new TypeError('Failed to fetch') }],
  ['met a store that failed', () => events(frame({ type: 'RUN_ERROR', message: WHY, code: 'store_commit_unknown' }))],
  ['was answered by a proxy', () => new Response('<h1>502 Bad Gateway</h1>', { status: 502 })],
]

/** The server takes its time to refuse the message, until `refuse` is called. */
function slowRefusal() {
  let resolve!: (response: Response) => void
  const promise = new Promise<Response>((answer) => { resolve = answer })
  const answer: Answer = () => promise
  return { answer, refuse: async () => resolve(Response.json({ error: WHY }, { status: 403 })) }
}

interface Waiting {
  readonly id: string
  readonly message: string
  readonly writer: string | null
  readonly attachments?: readonly object[]
  readonly user_blocks?: readonly object[]
  readonly turn_instructions?: string
  readonly reply_mode?: 'side_question'
}

const waitingRow = ({ id, writer, attachments = [], ...input }: Waiting, index: number) => ({
  schema: 'masc.keeper_chat_operation.v1',
  operation_id: id,
  sequence: String(index + 1),
  created_at: 1,
  state: 'Queued',
  source: { dashboard_sender: writer, person_caller: null },
  input: { ...input, attachments },
})

/** What the server tells every tab about the runs of its Keepers. */
let observer: ReadableStreamDefaultController<Uint8Array>

/** Answers each message with the next of `answers`, and a request asked for by its id with `lookUp`. */
function serve(
  answers: readonly Answer[],
  lookUp: (operationId: string) => object = () => ({}),
  queue: Waiting[] = [],
  messages: readonly object[] = [],
  answerCancel?: (id: string) => Response | Promise<Response>,
) {
  const posted: Posted[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const { pathname, searchParams } = new URL(String(input), window.location.origin)
    if (pathname === '/api/v1/auth/events') {
      return new Response(new ReadableStream({ start: (controller) => { observer = controller } }), { headers: observerHeaders })
    }
    if (pathname.endsWith('/chat/operations')) {
      return Response.json({
        schema: 'masc.keeper_chat_operations.list.v1',
        state: 'Queued',
        operations: searchParams.has('after_sequence') ? [] : queue.map(waitingRow),
      })
    }
    const cancelled = pathname.match(/\/chat\/operations\/([^/]+)\/cancel$/)?.[1]
    if (cancelled) {
      queue.splice(queue.findIndex(({ id }) => id === cancelled), 1)
      if (answerCancel) return answerCancel(cancelled)
      return Response.json({
        schema: 'masc.keeper_chat_operation.v1', keeper_name: KEEPER, mutation: 'cancel',
        operation_id: cancelled, state: 'Cancelled', completed_at: 2,
      })
    }
    if (pathname === '/api/v1/keepers/chat/stream') {
      const message = JSON.parse(String(init?.body)) as Posted
      posted.push(message)
      return answers[posted.length - 1]!(message, init!.signal!)
    }
    const operationId = pathname.match(/\/chat\/operations\/([^/]+)$/)?.[1]
    if (operationId) {
      const found = lookUp(decodeURIComponent(operationId))
      return Response.json(found, { status: 'state' in found ? 200 : 404 })
    }
    return Response.json({ messages, rows: [], has_more: false, next_cursor: null })
  }))
  return posted
}

/** The server read the Keeper's requests, and this one is not among them. */
const neverReceived = (operationId: string) => ({
  schema: 'masc.keeper_chat_operation.error.v1',
  error: 'unknown_operation',
  message: 'The operation was not found.',
  incident_id: 'incident-1',
  absent_operation: { keeper_name: KEEPER, operation_id: operationId },
})

const open = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
const box = () => screen.getByLabelText<HTMLTextAreaElement>(KEEPER_CHAT_INPUT_LABEL)
const rows = () => document.querySelectorAll<HTMLElement>('article.kp-msg')
const rowOf = (text: string) => [...rows()].find((row) => row.textContent?.includes(text))
const why = () => screen.findByText(WHY, { exact: false })
/** The Keeper reads a message of this tab. */
const delivered = () => waitFor(() =>
  expect(document.querySelector('[data-role=user][data-delivery-state=Delivered]')).not.toBeNull())
const write = (text: string) => fireEvent.input(box(), { target: { value: text } })
const send = (text: string) => {
  write(text)
  fireEvent.keyDown(box(), { key: 'Enter' })
}
const openWaiting = async () => fireEvent.click(await screen.findByTestId('chat-queue-toggle'))
const cancelWaiting = async () => {
  await openWaiting()
  fireEvent.click(await screen.findByRole('button', { name: '취소' }))
  await waitFor(() => expect(screen.queryByTestId('chat-queue-strip')).toBeNull())
}
const toggleSideQuestion = () => fireEvent.click(screen.getByRole('button', { name: '/btw 사이드 질의' }))
const sideBox = () => screen.queryByPlaceholderText<HTMLInputElement>('옆 창에서 물어볼 내용을 입력하세요…')
const openSideQuestion = () => {
  toggleSideQuestion()
  return sideBox()!
}
const askBeside = (question: string) => {
  const input = openSideQuestion()
  fireEvent.input(input, { target: { value: question } })
  fireEvent.keyDown(input, { key: 'Enter' })
  return input
}
const asksBeforeLeaving = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

beforeEach(() => {
  bumpSessionEpoch()
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

describe('a chat message the server did not take', () => {
  it.each([
    ['the request is refused', refused],
    ['the response opens with an error', refusedInStream],
  ])('is in its box again when %s, and goes out as the same request', async (_when, refusal) => {
    const posted = serve([refusal, answered])
    open()
    send('first')
    await why()
    expect(box().value).toBe('first')
    expect(rows()).toHaveLength(0)

    fireEvent.keyDown(box(), { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]).toMatchObject({ request_id: posted[0]!.request_id, message: 'first' })
    expect(box().value).toBe('')
    expect(rows()[0]!.textContent).toContain('first')
    expect(screen.queryByText(WHY, { exact: false })).toBeNull()
  })

  it('goes out as another request once it is changed', async () => {
    const posted = serve([refused, answered])
    open()
    send('first')
    await why()
    send('first, corrected')
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]!.request_id).not.toBe(posted[0]!.request_id)
  })

  it('goes out as another request once its box was emptied, also with the same words', async () => {
    const posted = serve([refused, answered])
    open()
    send('first')
    await why()
    write('')
    send('first')
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]!.request_id).not.toBe(posted[0]!.request_id)
  })

  it('waits beside the box while another one is written there', async () => {
    const { answer, refuse } = slowRefusal()
    serve([answer])
    open()
    send('first')
    write('second')
    await act(refuse)
    const alert = (await why()).closest<HTMLElement>('[role=alert]')!
    const waiting = alert.closest<HTMLElement>('.kp-unsent')!
    expect(box().value).toBe('second')

    write('')
    expect(asksBeforeLeaving()).toBe(true)
    write('second')
    const restoreBtn = within(waiting).getByRole('button', { name: '입력칸으로 되돌리기' })
    expect(alert.contains(restoreBtn)).toBe(false)
    fireEvent.click(restoreBtn)
    expect(box().value).toBe('first\n\nsecond')
    expect(within(document.body).queryByText('first')).toBeNull()
  })

  it('is in its box when the chat was left before the refusal', async () => {
    const { answer, refuse } = slowRefusal()
    const posted = serve([running, answer])
    const chat = open()
    send('a long task')
    await delivered()
    send('next')
    await waitFor(() => expect(posted).toHaveLength(2))
    chat.unmount()
    await act(refuse)
    open()
    expect(box().value).toBe('next')
    await why()
  })

  it.each(UNSURE)('is in its box again when it %s and the server says it never had it', async (_what, answer) => {
    serve([answer], neverReceived)
    open()
    send('first')
    await waitFor(() => expect(box().value).toBe('first'))
    expect(rows()).toHaveLength(0)
  })

  it.each(UNSURE)('stays in the conversation when it %s and the server cannot tell', async (_what, answer) => {
    serve([answer], (operationId) => ({ ...neverReceived(operationId), absent_operation: undefined }))
    open()
    send('first')
    await screen.findAllByText('수락 여부 확인 중', { exact: false })
    expect(box().value).toBe('')
    expect(rows()[0]!.textContent).toContain('first')
    expect(asksBeforeLeaving()).toBe(true)
  })

  it('goes back to the side-question input when it was asked there', async () => {
    serve([refused])
    open()
    const input = askBeside('what is it doing?')
    expect(input.value).toBe('')
    await why()
    expect(input.value).toBe('what is it doing?')
  })

  it.each(UNSURE)('is asked beside again as the same request when it %s', async (_what, answer) => {
    const posted = serve([answer, answered])
    open()
    const input = askBeside('what is it doing?')
    await waitFor(() => expect(input.value).toBe('what is it doing?'))
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]!.request_id).toBe(posted[0]!.request_id)
  })

  it('is asked beside again as another request once its box was emptied', async () => {
    const posted = serve([refused, answered])
    open()
    const input = askBeside('what is it doing?')
    await waitFor(() => expect(input.value).toBe('what is it doing?'))
    fireEvent.input(input, { target: { value: '' } })
    fireEvent.input(input, { target: { value: 'what is it doing?' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]!.request_id).not.toBe(posted[0]!.request_id)
  })

  it('is asked beside again as another request once the Keeper failed to answer it', async () => {
    const failed: Answer = (posted) => chatResponse([started(posted), frame({ type: 'RUN_ERROR', message: WHY })])
    const posted = serve([failed, answered])
    open()
    const input = askBeside('what is it doing?')
    await waitFor(() => expect(input.value).toBe('what is it doing?'))
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(2))
    expect(posted[1]!.request_id).not.toBe(posted[0]!.request_id)
  })

  it('opens the side-question box again when that was closed, and leaves the focus where it is', async () => {
    const { answer, refuse } = slowRefusal()
    serve([answer])
    open()
    askBeside('what is it doing?')
    toggleSideQuestion()
    expect(sideBox()).toBeNull()
    box().focus()
    await refuse()
    await why()
    expect(sideBox()!.value).toBe('what is it doing?')
    expect(document.activeElement).toBe(box())
  })
})

describe('a side question that is being written', () => {
  it('waits in its box while the chat is away', () => {
    serve([])
    const first = open()
    fireEvent.input(openSideQuestion(), { target: { value: 'what is' } })
    first.unmount()
    expect(asksBeforeLeaving()).toBe(true)
    open()
    expect(sideBox()!.value).toBe('what is')
    expect(document.activeElement).not.toBe(sideBox())
  })

  it('takes no pasted file, which the message beside it would get', () => {
    serve([])
    open()
    // The message box refuses an empty file by its name, so this test uploads nothing.
    const paste = { clipboardData: { files: [new File([], 'plan.txt', { type: 'text/plain' })] } }
    fireEvent.paste(openSideQuestion(), paste)
    expect(screen.queryByText('plan.txt', { exact: false })).toBeNull()
    fireEvent.paste(box(), paste)
    expect(screen.getByText('plan.txt', { exact: false })).toBeTruthy()
  })
})

describe('a waiting message that is cancelled', () => {
  const ME = makeSignedInSession().accountId

  it.each([{}, { keeper_name: 'other' }, { operation_id: 'different' }, { mutation: 'move_to_end' },
    { state: 'Queued' }, { ok: false }, { completed_at: null }, { error: 'store busy' },
  ])('does not turn an unconfirmed cancellation into a new draft %j', async (patch) => {
    const queue: Waiting[] = []
    const answerCancel = vi.fn((id: string) => Response.json(Object.keys(patch).length === 0 ? patch : {
      schema: 'masc.keeper_chat_operation.v1', keeper_name: KEEPER, mutation: 'cancel',
      operation_id: id, state: 'Cancelled', completed_at: 2, ...patch,
    }))
    const posts = serve([running, (message, signal) => {
      queue.push({ id: message.request_id, message: message.message, writer: ME })
      return queued(message, signal)
    }], undefined, queue, [], answerCancel)
    open()
    send('first turn')
    await delivered()
    send('queued message')
    await openWaiting()
    fireEvent.click(await screen.findByRole('button', { name: '취소' }))
    await screen.findByTestId('chat-queue-mutation-error')
    // The next queue read is empty. Absence cannot establish how the message left.
    await waitFor(() => expect(screen.queryByTestId('chat-queue-toggle')).toBeNull())
    expect(screen.getByTestId('chat-queue-mutation-error')).toBeTruthy()
    expect(answerCancel).toHaveBeenCalledTimes(1)
    expect(rowOf('queued message')).toBeDefined()
    expect(box().value).toBe('')
    expect(posts).toHaveLength(2)
  })
  const FILE = `att_${'a'.repeat(64)}`
  const NOTE = { id: FILE, data: `/api/v1/attachments/${FILE}`, mime_type: 'text/plain', name: 'note.txt', size: 13 }

  it('returns the message and files when the cancellation reaches the open stream before the POST answer', async () => {
    let controller!: ReadableStreamDefaultController<Uint8Array>
    let finish!: (response: Response) => void
    const reply = new Promise<Response>((resolve) => { finish = resolve })
    const answerCancel = vi.fn(() => reply)
    const queue: Waiting[] = []
    const posted = serve([(message) => {
      queue.push({ id: message.request_id, message: message.message, writer: ME, attachments: [NOTE] })
      return events(new ReadableStream<Uint8Array>({ start: (stream) => {
        controller = stream
        stream.enqueue(frame(runStarted({ operationId: message.request_id, state: 'Queued', queuedCount: 1 })))
      } }))
    }], undefined, queue, [], answerCancel)
    const watching = startObserverStream({ autoReconnect: false })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      open()
      send('waiting on another turn')
      const user = () => rowOf('waiting on another turn')
      await waitFor(() => expect(user()?.dataset.deliveryState).toBe('Queued'))
      await act(async () => observer.enqueue(frame({
        type: 'keeper_waiting_inventory_changed', keeper_name: KEEPER, queue_kind: 'chat_operation',
      })))
      await openWaiting()
      fireEvent.click(await screen.findByRole('button', { name: '취소' }))
      await waitFor(() => expect(answerCancel).toHaveBeenCalledTimes(1))
      await act(async () => {
        controller.enqueue(frame(runFinished('cancelled')))
        controller.close()
      })
      await waitFor(() => expect(user()?.dataset.deliveryState).toBe('Failed'))
      expect(box().value).toBe('')
      finish(Response.json({
        schema: 'masc.keeper_chat_operation.v1', keeper_name: KEEPER, mutation: 'cancel',
        operation_id: posted[0]!.request_id, state: 'Cancelled', completed_at: 2,
      }))
      await waitFor(() => expect(box().value).toBe('waiting on another turn'))
      expect(user()).toBeUndefined()
      expect(screen.getByText('note.txt')).toBeTruthy()
      expect(posted).toHaveLength(1)
    } finally {
      finish(Response.json({}))
      stopObserverStream()
      await watching
    }
  })

  it('is in the box of its writer again with its files, and goes out as another request', async () => {
    const posted = serve([answered], undefined, [{
      id: 'op-waiting', message: 'look at this', writer: ME, attachments: [NOTE],
      turn_instructions: 'Answer briefly.',
      user_blocks: [{ type: 'text', text: 'look at this' }, { type: 'attachment', attachment_id: FILE }],
    }])
    open()
    await cancelWaiting()
    expect(box().value).toBe('look at this')
    expect(document.activeElement).toBe(box())
    expect(screen.getByText('note.txt')).toBeTruthy()

    fireEvent.keyDown(box(), { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(1))
    expect(posted[0]!.message).toBe('look at this')
    expect(posted[0]!.request_id).not.toBe('op-waiting')
    expect(posted[0]!.user_blocks?.map((block) => block.attachment_id)).toContain(FILE)
  })

  it('leaves the conversation it was sent from', async () => {
    const queue: Waiting[] = []
    const posted = serve([running, (message, signal) => {
      queue.push({ id: message.request_id, message: message.message, writer: ME })
      return queued(message, signal)
    }], undefined, queue)
    open()
    send('a long task')
    await delivered()
    send('next')
    await waitFor(() => expect(posted).toHaveLength(2))
    await cancelWaiting()
    expect(box().value).toBe('next')
    expect(rowOf('next')).toBeUndefined()
    expect(rowOf('a long task')).toBeDefined()
  })

  it.each(['acct-someone-else', null])('is not put in the box of another reader (writer: %s)', async (writer) => {
    serve([], undefined, [{ id: 'op-waiting', message: 'from somebody', writer }])
    open()
    await cancelWaiting()
    expect(box().value).toBe('')
    expect(screen.queryByText('from somebody')).toBeNull()
  })

  it('keeps an ambiguous caption separate from the files until its writer chooses to include it', async () => {
    const posted = serve([answered], undefined, [{
      id: 'with-caption', writer: ME, message: '이 파일에서 표만 확인해 주세요', attachments: [NOTE],
      user_blocks: [{ type: 'document', attachment_id: FILE }],
    }])
    open()
    await cancelWaiting()
    expect(box().value).toBe('')
    expect(screen.getByText('note.txt')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: '문구 넣기' }))
    expect(box().value).toBe('이 파일에서 표만 확인해 주세요')
    fireEvent.keyDown(box(), { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(1))
    expect(posted[0]!.request_id).not.toBe('with-caption')
    expect(posted[0]!.message).toBe('이 파일에서 표만 확인해 주세요')
    expect(posted[0]!.user_blocks?.map(b => b.attachment_id)).toContain(FILE)
  })

  it.each([
    { reason: 'a corrupt attachment', attachments: [NOTE, {}], user_blocks: [] },
    { reason: 'an unmatched reference', attachments: [NOTE], user_blocks: [{ type: 'image', attachment_id: 'missing' }] },
    { reason: 'an unrecognized block', attachments: [NOTE], user_blocks: [{ type: 'other' }] },
    { reason: 'inline bytes with a stored-looking id', attachments: [{ ...NOTE, data: 'YQ==' }], user_blocks: [] },
    { reason: 'a duplicate file', attachments: [NOTE, NOTE], user_blocks: [] },
    { reason: 'a remote image', attachments: [], user_blocks: [{ type: 'image', url: 'https://example.invalid/p.png' }] },
    { reason: 'unrepresentable words', attachments: [], user_blocks: [{ type: 'text', text: 'other words' }] },
  ])('keeps the rest of the queue usable with $reason and never restores a partial draft', async ({ attachments, user_blocks }) => {
    const queue = [
      { id: 'bad', writer: ME, message: 'do not drop the rest', attachments, user_blocks },
      { id: 'good', writer: ME, message: 'the other message' },
    ]
    const confirm = vi.fn().mockReturnValueOnce(false).mockReturnValueOnce(true)
    vi.stubGlobal('confirm', confirm)
    serve([], undefined, queue)
    open()
    await openWaiting()
    const drop = await screen.findByRole('button', { name: '복원 없이 취소' })
    expect(screen.getByRole('button', { name: '취소' })).toBeTruthy()
    fireEvent.click(drop)
    expect(confirm).toHaveBeenCalledTimes(1)
    expect(queue.map(q => q.id)).toEqual(['bad', 'good'])
    fireEvent.click(drop)
    await waitFor(() => expect(screen.queryByRole('button', { name: '복원 없이 취소' })).toBeNull())
    expect(queue.map(q => q.id)).toEqual(['good'])
    expect(screen.queryByText('note.txt')).toBeNull()
    expect(box().value).toBe('')
    const cancel = await screen.findByRole<HTMLButtonElement>('button', { name: '취소' })
    await waitFor(() => expect(cancel.disabled).toBe(false))
    fireEvent.click(cancel)
    await waitFor(() => expect(box().value).toBe('the other message'))
    expect(confirm).toHaveBeenCalledTimes(2)
  })

  it('restores the authored file order instead of the attachment lookup order', async () => {
    const second = `att_${'b'.repeat(64)}`
    const posted = serve([answered], undefined, [{
      id: 'two-files', writer: ME, message: 'compare', attachments: [
        { ...NOTE, id: second, data: `/api/v1/attachments/${second}`, name: 'other.txt' }, NOTE,
      ],
      user_blocks: [{ type: 'text', text: 'compare' }, { type: 'attachment', attachment_id: FILE },
        { type: 'document', attachment_id: second }],
    }])
    open()
    await cancelWaiting()
    fireEvent.keyDown(box(), { key: 'Enter' })
    await waitFor(() => expect(posted).toHaveLength(1))
    expect(posted[0]!.user_blocks?.map(b => b.attachment_id)).toEqual([undefined, FILE, second])
  })

  it('has no words again when it was files alone, which the server puts in words of its own', async () => {
    serve([], undefined, [{
      id: 'op-waiting', message: `[attachment attached: ${FILE}]`, writer: ME, attachments: [NOTE],
      user_blocks: [{ type: 'attachment', attachment_id: FILE }],
    }])
    open()
    await cancelWaiting()
    expect(screen.getByText('note.txt')).toBeTruthy()
    expect(box().value).toBe('')
  })

  it('shows its picture from the address of its workspace', async () => {
    registerWorkspaceTargets([{ id: 'default', label: 'Alpha', baseUrl: '/ws/alpha' }])
    serve([], undefined, [{
      id: 'op-waiting', message: 'look at this', writer: ME,
      attachments: [{ ...NOTE, mime_type: 'image/png', name: 'plan.png' }],
    }])
    open()
    await cancelWaiting()
    expect(document.querySelector('.att-chip-thumb')!.getAttribute('src')).toBe(`/ws/alpha/api/v1/attachments/${FILE}`)
  })

  it('has the words that were sent when the server masked a part of them', async () => {
    const queue: Waiting[] = []
    const posted = serve([running, (message, signal) => {
      queue.push({ id: message.request_id, message: 'the code is [REDACTED]', writer: ME })
      return queued(message, signal)
    }], undefined, queue)
    open()
    send('a long task')
    await delivered()
    send('the code is 1234')
    await waitFor(() => expect(posted).toHaveLength(2))
    await cancelWaiting()
    expect(box().value).toBe('the code is 1234')
  })

  it('stays in the conversation alone when the Keeper has read it', async () => {
    serve([], undefined, [{ id: 'op-waiting', message: 'clean up', writer: ME }], [{
      id: 'row-1', role: 'user', content: 'clean up', ts: 1,
      delivery_key: { kind: 'operation', operation_id: 'op-waiting' }, transcript_slot: { kind: 'accepted_user' },
    }])
    open()
    await waitFor(() => expect(rows()).toHaveLength(1))
    await cancelWaiting()
    expect(box().value).toBe('')
    expect(rows()).toHaveLength(1)
  })

  it('stays in the conversation when the Keeper has read it from this tab', async () => {
    const queue: Waiting[] = []
    serve([(message, signal) => {
      queue.push({ id: message.request_id, message: message.message, writer: ME })
      return running(message, signal)
    }], undefined, queue)
    open()
    send('clean up')
    await delivered()
    act(() => markStreamGap('test'))
    await cancelWaiting()
    expect(box().value).toBe('')
    expect(rowOf('clean up')).toBeDefined()
  })

  it('says so in the tab that sent it when somebody cancels it elsewhere', async () => {
    const posted = serve([running, queued])
    const watching = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    open()
    send('a long task')
    await delivered()
    send('next')
    await waitFor(() => expect(rowOf('next')?.dataset.deliveryState).toBe('Queued'))
    await act(async () => observer.enqueue(frame({
      type: 'keeper_chat_operation_event',
      name: KEEPER,
      operation_id: posted[1]!.request_id,
      ag_ui_event: runFinished('cancelled'),
      ts_unix: 1,
    })))
    await waitFor(() => expect(rowOf('next')?.dataset.deliveryState).toBe('Failed'))
    stopObserverStream()
    await watching
  })

  it('does not come back to the conversation once the server tells its end', async () => {
    const queue: Waiting[] = []
    let state = 'Queued'
    serve([(message) => {
      queue.push({ id: message.request_id, message: message.message, writer: ME })
      throw new TypeError('Failed to fetch')
    }], (operation_id) => ({ schema: 'masc.keeper_chat_operation.v1', operation_id, state }), queue)
    open()
    send('next')
    await cancelWaiting()
    state = 'Cancelled'
    act(() => markStreamGap('test'))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(box().value).toBe('next')
    expect(rows()).toHaveLength(0)
  })

  it('keeps a normal queued draft even when its id and custom instructions resemble /btw', async () => {
    serve([], undefined, [{
      id: 'btw-ordinary', message: 'full message', writer: ME,
      turn_instructions: 'Answer concisely as an ephemeral /btw side-query.',
    }])
    open()
    await cancelWaiting()
    expect(box().value).toBe('full message')
    expect(sideBox()).toBeNull()
  })

  it('is in the side-question box again when it was asked beside the conversation', async () => {
    serve([], undefined, [{ id: 'op-side', message: 'what is\nit doing?', writer: ME, reply_mode: 'side_question' }])
    open()
    write('half a message')
    await cancelWaiting()
    expect(sideBox()!.value).toBe('what is it doing?')
    expect(document.activeElement).toBe(sideBox())
    expect(box().value).toBe('half a message')
  })

  it('is in the side-question box again when another one was asked there since', async () => {
    const queue: Waiting[] = []
    const wait: Answer = (posted, signal) => {
      queue.push({ id: posted.request_id, message: posted.message, writer: ME, reply_mode: posted.reply_mode })
      return running(posted, signal)
    }
    const posted = serve([wait, running], undefined, queue)
    open()
    send('/btw what is it doing?')
    await waitFor(() => expect(posted).toHaveLength(1))
    send('/btw what is next?')
    await waitFor(() => expect(posted).toHaveLength(2))
    act(() => markStreamGap('test'))
    await cancelWaiting()
    expect(sideBox()!.value).toBe('what is it doing?')
  })

  it('goes back to the side-question input alone when it was asked there', async () => {
    const queue: Waiting[] = []
    let stream!: ReadableStreamDefaultController
    serve([({ request_id, message, reply_mode }) => {
      queue.push({ id: request_id, message, writer: ME, reply_mode })
      return events(new ReadableStream({
        start(controller) {
          stream = controller
          controller.enqueue(frame(runStarted({ operationId: request_id, state: 'Queued', queuedCount: 1 })))
        },
      }))
    }], undefined, queue)
    open()
    const input = askBeside('what is it doing?')
    await waitFor(() => expect(queue).toHaveLength(1))
    act(() => markStreamGap('test'))
    await cancelWaiting()
    await act(async () => stream.enqueue(frame(runFinished('cancelled'))))
    await waitFor(() => expect(input.value).toBe('what is it doing?'))
    expect(box().value).toBe('')
  })

  it('does not take the focus from somebody who writes elsewhere by then', async () => {
    serve([], undefined, [{ id: 'op-waiting', message: 'look at this', writer: ME }])
    open()
    await openWaiting()
    const input = openSideQuestion()
    const cancel = await screen.findByRole('button', { name: '취소' })
    cancel.focus()
    fireEvent.click(cancel)
    input.focus()
    await waitFor(() => expect(box().value).toBe('look at this'))
    expect(document.activeElement).toBe(input)
  })

  it('does not put a file in the box that is there already', async () => {
    serve([], undefined, ['first', 'second'].map((message) => ({ id: `op-${message}`, message, writer: ME, attachments: [NOTE] })))
    open()
    await openWaiting()
    fireEvent.click(screen.getAllByRole('button', { name: '취소' })[0]!)
    await waitFor(() => expect(box().value).toBe('first'))
    await waitFor(() => expect(screen.getByRole<HTMLButtonElement>('button', { name: '취소' }).disabled).toBe(false))
    fireEvent.click(screen.getByRole('button', { name: '취소' }))
    fireEvent.click(await screen.findByRole('button', { name: '입력칸으로 되돌리기' }))
    expect(box().value).toBe('second\n\nfirst')
    expect(screen.getAllByText('note.txt')).toHaveLength(1)
  })

  it('waits beside the box while another one is written there, until it is discarded', async () => {
    serve([], undefined, [{ id: 'op-waiting', message: 'first', writer: ME }])
    open()
    await screen.findByTestId('chat-queue-toggle')
    write('second')
    await cancelWaiting()
    expect(box().value).toBe('second')
    const status = screen.getByText('first').closest<HTMLElement>('[role=status]')!
    const waiting = status.closest<HTMLElement>('.kp-unsent')!
    const discardBtn = within(waiting).getByRole('button', { name: '지우기' })
    expect(status.contains(discardBtn)).toBe(false)
    fireEvent.click(discardBtn)
    expect(screen.queryByText('first')).toBeNull()
    expect(box().value).toBe('second')
  })
})
