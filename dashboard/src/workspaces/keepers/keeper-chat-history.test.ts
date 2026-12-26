// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { markStreamGap } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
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
