// @vitest-environment happy-dom
import { act, cleanup, fireEvent, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { designAskLink, designBoardPath, entityPath, ROUTE } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { StudyHost } from '../../shell/study-host'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio } from '../../test-support/design-worker'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { renderInShell } from '../../test-support/relay-shell'
import { routed } from '../../test-support/routed-screen'
import { DesignBoard } from '../design-board/design-board'
import { InboxTab } from './inbox-tab'

/** A question of another Add-on, as `GET /api/v1/lane-addons/asks` lists it. */
const quiz = {
  declaration_id: 'quiz', title: 'Operator Quiz', ask_id: 'slow-bread:3', asked_at: 1_798_000_100, context: null,
  questions: [{ question_id: 'q', header: '오늘의 문제', prompt: '무엇이 참인가요?', mode: 'single', free_text: {}, choices: [] }],
}

beforeEach(() => {
  resetRouterForTests(ROUTE.workInbox)
  authSession.value = makeSignedInSession({ role: 'admin' })
  const studio = designStudio({
    installation: 'studio',
    designs: [{
      design: 'slow-bread', brief: '빵집 첫 화면', owner: 'bakery', frames: ['390'],
      drafts: [aDraft(2, []), aDraft(1, [])], rounds: [aRound('slow-bread', 3, {}, [1, 2])],
    }],
  })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    if (parseGraphqlRequest(input, init)?.op === 'InboxGoalsQuery') {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    const reply = await studio.fetch(url, init)
    if (reply === undefined) return Response.json({})
    if (url !== '/api/v1/lane-addons/asks') return reply
    const { asks } = await reply.json() as { readonly asks: readonly unknown[] }
    return Response.json({ asks: [...asks, quiz] })
  }))
})

afterEach(() => {
  cleanup()
  // What was put off for later is forgotten with the session.
  bumpSessionEpoch()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetShellStateForTests()
  resetRouterForTests()
  resetAuthStateForTests()
})

it('opens the exact design board from the shell without reading observations or offering a blind answer', async () => {
  renderInShell(html`<${StudyHost} />`)
  const link = await screen.findByRole('link', { name: '그림 보고 고르기' })
  expect(link.getAttribute('href')).toBe(`#${designAskLink('studio', 'slow-bread:3')}`)
  expect(screen.queryByRole('button', { name: '답하기' })).toBeNull()
  expect(vi.mocked(globalThis.fetch).mock.calls.some(([url]) => isLaneAddonsRelayUrl(String(url)))).toBe(false)
})

it('offers only the other questions while the board has one open, and that one again to whoever leaves it', async () => {
  resetRouterForTests(designAskLink('studio', 'slow-bread:3'))
  renderInShell(html`<div><${StudyHost} />${routed(DesignBoard, { installationId: 'studio' })}</div>`)
  await screen.findByRole('button', { name: '말로 하기' })

  const later = await screen.findByRole('button', { name: '나중에' })
  expect(document.querySelector('.study-bar')?.textContent).toContain('Operator Quiz')
  expect(screen.queryByRole('link', { name: '그림 보고 고르기' })).toBeNull()
  expect(screen.queryByRole('link', { name: /^전체/ })).toBeNull()
  fireEvent.click(later)
  expect(document.querySelector('.study-bar')).toBeNull()

  act(() => { navigate(designBoardPath('studio')) })
  const link = await screen.findByRole('link', { name: '그림 보고 고르기' })
  expect(link.getAttribute('href')).toBe(`#${designAskLink('studio', 'slow-bread:3')}`)
  expect(screen.getByRole('link', { name: /^전체/ }).textContent).toBe('전체 2')
})

it('leads from the question of a design studio to its board, and from another Add-on\'s to that Add-on', async () => {
  const onNavigate = vi.fn()
  renderInShell(routed(InboxTab, { subroute: 'inbox', onNavigate, onInspect: vi.fn() }))

  const drafts = await screen.findByRole('link', { name: /^디자인 고르기/ })
  await waitFor(() => expect(drafts.textContent).toContain('그림 보고 고르기'))
  fireEvent.click(drafts)
  expect(onNavigate).toHaveBeenLastCalledWith(designAskLink('studio', 'slow-bread:3'))

  // Both Add-ons ask under the same id.
  fireEvent.click(screen.getByRole('link', { name: /^오늘의 문제/ }))
  expect(onNavigate).toHaveBeenLastCalledWith(entityPath(ROUTE.lanesAddons, 'quiz'))
})
