// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { markStreamGap } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { chatFrame, runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const [keeper] = keeperRosterRows([{ name: 'scout', ownership: { kind: 'operator' } }])
const page = (...messages: readonly object[]) => Response.json({ messages, has_more: false, next_cursor: null })
const pageBeforeOthers = (...messages: readonly object[]) => Response.json({ messages, has_more: true, next_cursor: 'older' })
const busy = () => Response.json({ error: 'the store is busy' }, { status: 500 })
const ANSWER = { id: 'row-1', role: 'assistant', content: 'An answer from before', ts: 1 }
const OLDER_ANSWER = { id: 'row-0', role: 'assistant', content: 'An answer from long before', ts: 0 }

/** What the server answers when the newest page is asked for, and the one before it. */
let history: () => Response
let earlier: () => Response
let newestReads: number

beforeEach(() => {
  bumpSessionEpoch()
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  newestReads = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const { pathname, searchParams } = new URL(String(input), window.location.origin)
    if (!pathname.endsWith('/chat/history/page')) return Response.json({ messages: [], rows: [] })
    if (searchParams.has('cursor')) return earlier()
    newestReads += 1
    return history()
  }))
})

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

const open = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
const invitation = () => screen.queryByText('대화를 시작하세요', { exact: false })

it('does not take a conversation that could not be read for an empty one, and reads it again', async () => {
  history = busy
  open()
  await screen.findByText('the store is busy', { exact: false })
  expect(invitation()).toBeNull()

  history = () => page(ANSWER)
  fireEvent.click(screen.getByRole('button', { name: '대화 기록 다시 읽기' }))
  await screen.findByText(ANSWER.content)
  expect(screen.queryByText('the store is busy', { exact: false })).toBeNull()
})

it('invites to a conversation that is empty', async () => {
  history = () => page()
  open()
  await vi.waitFor(() => expect(invitation()).not.toBeNull())
})

it('says that an older page could not be read until that page is read', async () => {
  history = () => pageBeforeOthers(ANSWER)
  earlier = busy
  open()
  fireEvent.click(await screen.findByRole('button', { name: '이전 대화 불러오기' }))
  await screen.findByText('the store is busy', { exact: false })

  const before = newestReads
  act(() => markStreamGap('test'))
  await waitFor(() => expect(newestReads).toBeGreaterThan(before))
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
  screen.getByText('the store is busy', { exact: false })

  earlier = () => page(OLDER_ANSWER)
  fireEvent.click(screen.getByRole('button', { name: '이전 대화 다시 읽기' }))
  await screen.findByText(OLDER_ANSWER.content)
  expect(screen.queryByText('the store is busy', { exact: false })).toBeNull()
})

it('does not take a conversation for an empty one when its newest page has only hidden broadcasts', async () => {
  history = () => pageBeforeOthers()
  earlier = () => page(ANSWER)
  open()
  const button = await screen.findByRole('button', { name: '이전 대화 불러오기' })
  expect(invitation()).toBeNull()
  fireEvent.click(button)
  await screen.findByText(ANSWER.content)
})

describe('rows that came while the chat was open', () => {
  const QUESTION = 'Why is the build red?'
  const REPLY = 'A test was renamed.'
  /** More tool calls than the newest page has rows. */
  const TOOL_CALLS = 45

  /** What the server has stored, oldest first. */
  let stored: object[]
  let operationId: string
  let run: ReadableStreamDefaultController<Uint8Array> | undefined

  const line = (index: number) => ({ id: `line-${index}`, role: 'assistant', content: `Line ${index}`, ts: index })
  /** The stored lines from the first to the last of these, as the chat shows them. */
  const lines = (first: number, last: number) =>
    Array.from({ length: last - first + 1 }, (_, index) => `Line ${first + index}`)
  const storeLines = (first: number, last: number) => {
    for (let index = first; index <= last; index += 1) stored.push(line(index))
  }
  const ofTurn = (id: string, slot: object, row: object) => ({
    id, ts: 2000, delivery_key: { kind: 'operation', operation_id: operationId }, transcript_slot: slot, ...row,
  })
  const storeQuestion = () => stored.push(ofTurn('asked', { kind: 'accepted_user' }, { role: 'user', content: QUESTION }))
  /** The server stores the tool calls of a turn and its answer in one go, when the turn ends. */
  const storeEnd = () => {
    for (let ordinal = 0; ordinal < TOOL_CALLS; ordinal += 1) {
      stored.push(ofTurn(`tool-${ordinal}`, { kind: 'tool_delivery', ordinal }, {
        role: 'tool', content: '{"ok":true}', tool_call_name: 'Read', execution_id: `exec-${ordinal}`,
      }))
    }
    stored.push(ofTurn('answer', { kind: 'terminal_result' }, { role: 'assistant', content: REPLY }))
  }

  /** The page of `stored` that a request asks for. A cursor is the place of the first row after the page. */
  const pageOf = (query: URLSearchParams) => {
    const end = Number(query.get('cursor') ?? stored.length)
    const start = Math.max(0, end - Number(query.get('limit')))
    return Response.json({
      messages: stored.slice(start, end), has_more: start > 0, next_cursor: start > 0 ? String(start) : null,
    })
  }
  let readBefore: (query: URLSearchParams) => Response | Promise<Response>

  beforeEach(() => {
    stored = []
    run = undefined
    readBefore = pageOf
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.has('cursor')) return readBefore(searchParams)
        newestReads += 1
        return pageOf(searchParams)
      }
      if (pathname === '/api/v1/keepers/chat/stream') {
        operationId = (JSON.parse(String(init?.body)) as { readonly request_id: string }).request_id
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            run = controller
            controller.enqueue(chatFrame(runStarted({ operationId, state: 'Running', queuedCount: 0 })))
          },
        })
        return new Response(body, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))
  })

  /** The words of the questions and the answers on screen, from the top. */
  const words = () => Array.from(document.querySelectorAll('article .kp-msg-body'), (body) => body.textContent!.trim())
  const send = (text: string) => {
    const box = screen.getByLabelText<HTMLTextAreaElement>(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(box, { target: { value: text } })
    fireEvent.keyDown(box, { key: 'Enter' })
  }
  const finishTurn = async () => {
    storeEnd()
    await act(async () => {
      run!.enqueue(chatFrame({ type: 'TEXT_MESSAGE_CONTENT', delta: REPLY }))
      run!.enqueue(chatFrame(runFinished()))
      run!.close()
    })
  }
  /** The live stream had a gap, so the chat reads its newest rows once more. */
  const readAgain = async () => {
    const before = newestReads
    act(() => markStreamGap('test'))
    await waitFor(() => expect(newestReads).toBeGreaterThan(before))
    await act(async () => {})
  }
  const earlierButton = () => screen.queryByRole<HTMLButtonElement>('button', { name: '이전 대화 불러오기' })
  const readToTheStart = async () => {
    for (let button = earlierButton(); button !== null; button = earlierButton()) {
      fireEvent.click(button)
      await waitFor(() => expect(earlierButton()?.disabled ?? false).toBe(false))
    }
  }

  it.each([
    { before: 60, isRead: true },
    { before: 60, isRead: false },
    { before: 0, isRead: true },
    { before: 0, isRead: false },
  ])('show a question once, above its answer ($before rows before it, read meanwhile: $isRead)', async ({ before, isRead }) => {
    storeLines(1, before)
    open()
    await waitFor(() => expect(words()).toEqual(lines(Math.max(1, before - 39), before)))
    send(QUESTION)
    await waitFor(() => expect(run).toBeDefined())
    storeQuestion()
    if (isRead) await readAgain()

    await finishTurn()
    const tools = await screen.findByText('도구 활동', { exact: false })
    expect(words()).toEqual([...lines(Math.max(1, before - 39), before), QUESTION, REPLY])
    expect(tools.textContent).toBe(`도구 활동 · ${TOOL_CALLS}건`)

    await readToTheStart()
    expect(words()).toEqual([...lines(1, before), QUESTION, REPLY])
  })

  it('keeps one question before a long answer while its page is unreadable and after it returns', async () => {
    storeLines(1, 1)
    open()
    await screen.findByText('Line 1')
    send(QUESTION)
    await waitFor(() => expect(run).toBeDefined())
    storeQuestion()
    readBefore = () => Response.json({ error: 'Conversation history I/O error' }, { status: 500 })
    await finishTurn()
    await waitFor(() => expect(words()).toEqual([QUESTION, REPLY]))

    // A reconnect retires the first request for the earlier page. Its late answer cannot add rows.
    let answerLate: (() => void) | undefined
    readBefore = () => new Promise<Response>((resolve) => { answerLate = () => resolve(page(OLDER_ANSWER)) })
    fireEvent.click(earlierButton()!)
    await waitFor(() => expect(answerLate).toBeDefined())
    readBefore = pageOf
    await readAgain()
    await waitFor(() => expect(earlierButton()?.disabled).toBe(false))
    await readToTheStart()
    await act(async () => { answerLate!() })
    expect(words()).toEqual(['Line 1', QUESTION, REPLY])
    expect(screen.getByText('도구 활동', { exact: false }).textContent).toBe(`도구 활동 · ${TOOL_CALLS}건`)
  })

  it('are all shown when they are more than the chat draws at first', async () => {
    storeLines(1, 60)
    open()
    await waitFor(() => expect(words()).toEqual(lines(21, 60)))
    storeLines(61, 190)
    await readAgain()
    await waitFor(() => expect(words()).toEqual(lines(21, 190)))
  })

  it('wait together while the server is busy, and are shown once it answers', async () => {
    storeLines(1, 60)
    open()
    await waitFor(() => expect(words()).toEqual(lines(21, 60)))
    storeLines(61, 160)
    readBefore = () => Response.json({ error: 'the server is busy' }, { status: 503 })
    await readAgain()
    await screen.findByText('the server is busy', { exact: false })
    expect(words()).toEqual(lines(21, 60))

    readBefore = pageOf
    fireEvent.click(screen.getByRole('button', { name: '대화 기록 다시 읽기' }))
    await waitFor(() => expect(words()).toEqual(lines(21, 160)))
    expect(screen.queryByText('the server is busy', { exact: false })).toBeNull()
  })

  it('go on from the newest ones when one of the others is broken', async () => {
    storeLines(1, 60)
    open()
    await waitFor(() => expect(words()).toEqual(lines(21, 60)))
    storeLines(61, 160)
    // The server refuses the page of a broken row at every read.
    readBefore = () => Response.json({ error: 'Unreadable conversation row at byte 4096' }, { status: 500 })
    await readAgain()
    await waitFor(() => expect(words()).toEqual(lines(121, 160)))

    storeLines(161, 170)
    await readAgain()
    await waitFor(() => expect(words()).toEqual(lines(121, 170)))
  })

  it('can load the missing rows from the new tail once the file is readable again', async () => {
    storeLines(1, 60)
    open()
    await waitFor(() => expect(words()).toEqual(lines(21, 60)))
    storeLines(61, 160)
    readBefore = () => Response.json({ error: 'Conversation history could not be read: I/O error' }, { status: 500 })
    await readAgain()
    await waitFor(() => expect(words()).toEqual(lines(121, 160)))

    readBefore = pageOf
    await readToTheStart()
    expect(words()).toEqual(lines(1, 160))
  })

  it('take the place of the old ones when they are too many to read, and lead back in order', async () => {
    storeLines(1, 60)
    open()
    await waitFor(() => expect(words()).toEqual(lines(21, 60)))
    storeLines(61, 1400)
    await readAgain()
    await waitFor(() => expect(words()).toEqual(lines(1361, 1400)))
    fireEvent.click(earlierButton()!)
    await waitFor(() => expect(words()).toEqual(lines(1321, 1400)))
  })
})
