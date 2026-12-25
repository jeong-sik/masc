// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { KeeperChatTab } from './keeper-chat-tab'
import type { KeeperRosterItem } from './types'

const KEEPER = 'scout'
const WHY = 'Keeper owner is not ready'

const keeper: KeeperRosterItem = {
  name: KEEPER,
  ownership: { kind: 'operator' },
  status: 'running',
  phase: 'idle',
  health: 'healthy',
  paused: false,
  keepalive_running: true,
  activation_mode: 'autonomous',
  runtime_id: 'claude-code',
  sandbox_profile: 'microvm',
  group: '',
  context_ratio: null,
  context_tokens: null,
  context_max: null,
  context_unavailable_reason: null,
  attention: { state: 'clear' },
  runtime_blocker_summary: null,
  last_failure: null,
  directory_issue: null,
  turns_24h: 0,
  candle_balance_milli: null,
  portrait_equipment: null,
  chat_control_token: null,
  active_turn: null,
}

interface Posted {
  readonly request_id: string
  readonly message: string
}

type Answer = (posted: Posted, signal: AbortSignal) => Response | Promise<Response>

const frame = (event: object) => new TextEncoder().encode(`data: ${JSON.stringify(event)}\n\n`)
const events = (body: BodyInit) => new Response(body, { headers: { 'Content-Type': 'text/event-stream' } })
const started = ({ request_id }: Posted) => frame(runStarted({ operationId: request_id, state: 'Running', queuedCount: 0 }))

const refused: Answer = () => Response.json({ error: WHY }, { status: 403 })
const refusedInStream: Answer = () => events(frame({ type: 'RUN_ERROR', message: WHY, code: 'owner_unavailable' }))
const answered: Answer = (posted) => events(new Blob([started(posted), frame(runFinished())]))
/** A turn that goes on until the chat lets it go. */
const running: Answer = (posted, signal) => events(new ReadableStream({
  start(controller) {
    controller.enqueue(started(posted))
    signal.addEventListener('abort', () => controller.error(signal.reason))
  },
}))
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

/** Answers each message with the next of `answers`, and a request asked for by its id with `lookUp`. */
function serve(answers: readonly Answer[], lookUp: (operationId: string) => object = () => ({})) {
  const posted: Posted[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const { pathname } = new URL(String(input), window.location.origin)
    if (pathname === '/api/v1/keepers/chat/stream') {
      const message = JSON.parse(String(init?.body)) as Posted
      posted.push(message)
      return answers[posted.length - 1]!(message, init!.signal!)
    }
    const operationId = pathname.match(/\/chat\/operations\/([^/]+)$/)?.[1]
    if (operationId) return Response.json(lookUp(decodeURIComponent(operationId)), { status: 404 })
    return Response.json({ messages: [], operations: [], rows: [], has_more: false, next_cursor: null })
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
const box = () => screen.getByLabelText<HTMLTextAreaElement>('Keeper 채팅 입력')
const rows = () => document.querySelectorAll('article.kp-msg')
const why = () => screen.findByText(WHY, { exact: false })
const write = (text: string) => fireEvent.input(box(), { target: { value: text } })
const send = (text: string) => {
  write(text)
  fireEvent.keyDown(box(), { key: 'Enter' })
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

  it('waits beside the box while another one is written there', async () => {
    const { answer, refuse } = slowRefusal()
    serve([answer])
    open()
    send('first')
    write('second')
    await act(refuse)
    const waiting = (await why()).closest<HTMLElement>('[role=alert]')!
    expect(box().value).toBe('second')

    write('')
    expect(asksBeforeLeaving()).toBe(true)
    write('second')
    fireEvent.click(within(waiting).getByRole('button'))
    expect(box().value).toBe('first\n\nsecond')
    expect(within(document.body).queryByText('first')).toBeNull()
  })

  it('is in its box when the chat was left before the refusal', async () => {
    const { answer, refuse } = slowRefusal()
    const posted = serve([running, answer])
    const chat = open()
    send('a long task')
    await waitFor(() => expect(document.querySelector('[data-role=user][data-delivery-state=Delivered]')).not.toBeNull())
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
    fireEvent.click(screen.getByRole('button', { name: '/btw 사이드 질의' }))
    const input = screen.getByPlaceholderText<HTMLInputElement>('임시 사이드 질문을 입력하세요…')
    fireEvent.input(input, { target: { value: 'what is it doing?' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    expect(input.value).toBe('')
    await why()
    expect(input.value).toBe('what is it doing?')
  })
})
