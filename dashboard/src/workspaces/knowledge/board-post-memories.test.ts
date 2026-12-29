// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { BoardPostMemories } from './board-post-memories'

function answerWith(answer: () => unknown): void {
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    if (graphqlOperation(input, init) !== 'BoardPostMemoriesQuery') return new Response('', { status: 404 })
    return new Response(JSON.stringify(answer()), { headers: { 'Content-Type': 'application/json' } })
  }))
}

const memory = (keeper: string, claim: string) => ({ keeper, memoryId: `sha256:${claim}`, claim, firstSeen: 1_796_200_000 })

const answer = {
  data: {
    boardPostMemories: {
      unreadableKeepers: ['dave'],
      groups: [
        { postId: 'p/1', title: 'Release plan', createdAt: 1_796_200_000,
          memories: [memory('alice', 'the release is on Friday'), memory('bob', 'v2 ships this week')] },
        { postId: 'p2', title: 'Second post', createdAt: 1_796_100_000,
          memories: [memory('alice', 'second a'), memory('carol', 'second c')] },
      ],
    },
  },
}

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('puts what each Keeper remembers under the post it came from, and links to that post', async () => {
  answerWith(() => answer)
  render(html`<${BoardPostMemories} />`)

  const first = (await screen.findByText('Release plan')).closest('details')!
  const rememberedBy = (keeper: string) =>
    within(first).getByRole('region', { name: keeper, hidden: true }).textContent
  expect(rememberedBy('alice')).toContain('the release is on Friday')
  expect(rememberedBy('bob')).toContain('v2 ships this week')
  expect(first.querySelector('a')?.getAttribute('href')).toBe('#/knowledge/board/p%2F1')
  expect(screen.getByText('Second post').closest('details')!.textContent).not.toContain('v2 ships this week')
  expect(screen.getByRole('status').textContent).toContain('dave')
})

it('reads again after a failed read', async () => {
  let fails = true
  answerWith(() => fails ? { errors: [{ message: 'Board posts cannot be read' }] } : answer)
  render(html`<${BoardPostMemories} />`)

  const alert = await screen.findByRole('alert')
  expect(alert.textContent).toContain('Board posts cannot be read')
  const reload = screen.getByRole('button', { name: '다시 불러오기' })
  expect(alert.contains(reload)).toBe(false)
  fails = false
  fireEvent.click(reload)
  await waitFor(() => { expect(screen.queryByRole('alert')).toBeNull() })
  expect(screen.getByText('Release plan')).toBeTruthy()
})

const afterDelete = {
  data: { boardPostMemories: { ...answer.data.boardPostMemories, groups: answer.data.boardPostMemories.groups.slice(1) } },
}

it('drops a deleted post when the Board says it changed', async () => {
  let emit!: observer.ObserverListener
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => { emit = listener; return () => {} })
  let current: unknown = answer
  answerWith(() => current)
  render(html`<${BoardPostMemories} />`)
  await screen.findByText('Release plan')

  current = afterDelete
  // The one form a Board notice has when it reaches the dashboard, for any change.
  const notice = observer.observerFrame('message', JSON.stringify({
    jsonrpc: '2.0', method: 'notifications/board', params: { type: 'board_changed', event_type: 'board.changed' },
  }))
  act(() => {
    // The observer marks what is filed under the notice stale before it calls listeners.
    resourceCache.invalidateTopics(observer.extractObserverTopics(notice))
    emit(notice)
    emit(notice)
  })
  await waitFor(() => { expect(screen.queryByText('Release plan')).toBeNull() })
  expect(screen.getByText('Second post')).toBeTruthy()
  expect(fetch).toHaveBeenCalledTimes(2)
})

it('reads again when the stream comes back after a gap', async () => {
  let reconnected!: observer.ReconnectListener
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => { reconnected = listener; return () => {} })
  let current: unknown = answer
  answerWith(() => current)
  render(html`<${BoardPostMemories} />`)
  await screen.findByText('Release plan')

  current = afterDelete
  act(() => {
    observer.markStreamGap('stream_dropped')
    reconnected()
  })
  await waitFor(() => { expect(screen.queryByText('Release plan')).toBeNull() })
})
