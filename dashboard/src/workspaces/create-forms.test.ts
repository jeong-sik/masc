// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within, type RenderResult } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import { html } from '../lib/html'
import { resetShellStateForTests, shellToasts } from '../shell/shell-state'
import { makeSignedInSession } from '../test-support/auth-session'
import { graphqlOperation } from '../test-support/graphql-request'
import { RoutedScreen } from '../test-support/routed-screen'
import { BoardTab } from './knowledge/board-tab'
import { TasksTab } from './work/tasks-tab'

const TASK = { what: 'a Task', tab: TasksTab, subroute: 'tasks', open: '+ 새 Task', send: '생성', path: '/mcp' }
const FORMS = [
  TASK,
  { what: 'a post', tab: BoardTab, subroute: 'board', open: '+ 새 글', send: '게시', path: '/api/v1/tools/masc_board_post' },
]

const BOARD: Readonly<Record<string, unknown>> = {
  BoardTabPostsQuery: { boardPosts: { hasMore: false, filteredOutCount: 0, signalScanTruncated: false, posts: [] } },
  BoardTabHearthsQuery: { boardHearths: [] },
  BoardTabSubBoardsQuery: { boardSubBoards: { __typename: 'BoardSubBoardsReady', subBoards: [] } },
}

/** Answers the create that waits. */
let refuse: (() => void) | null

beforeEach(() => {
  refuse = null
  vi.stubGlobal('IntersectionObserver', undefined)
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((input, init) => {
    const url = String(input)
    if (init?.method === 'POST' && FORMS.some(({ path }) => url.endsWith(path))) {
      return new Promise((resolve) => {
        refuse = () => resolve(Response.json({ error: 'the store is closed' }, { status: 409 }))
      })
    }
    const read = BOARD[graphqlOperation(url, init) ?? '']
    return Promise.resolve(Response.json(read === undefined ? { goals: [], count: 0 } : { data: read }))
  }))
  resetShellStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  bumpSessionEpoch()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetShellStateForTests()
})

async function sent({ tab, subroute, open, send }: (typeof FORMS)[number]) {
  const view = render(html`<${RoutedScreen} screen=${tab} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  fireEvent.click(await view.findByRole('button', { name: open }))
  const form = within(view.getByRole('button', { name: send }).closest('form')!)
  for (const box of form.getAllByRole('textbox')) fireEvent.input(box, { target: { value: 'Draft' } })
  fireEvent.click(form.getByRole('button', { name: send }))
  await waitFor(() => expect(refuse).not.toBeNull())
  return { view, form }
}

it.each(FORMS)('says beside the words why the server did not make $what', async (which) => {
  const { form } = await sent(which)
  refuse!()
  expect((await form.findByRole('alert')).textContent).toContain('the store is closed')
  for (const box of form.getAllByRole<HTMLInputElement>('textbox')) expect(box.value).toBe('Draft')
  expect(shellToasts.peek()).toEqual([])
})

const LEAVES = [
  { how: 'closed', leave: (_view: RenderResult, cancel: HTMLElement) => { fireEvent.click(cancel) } },
  { how: 'left', leave: (view: RenderResult) => { view.unmount() } },
]

it('reports a late refusal outside the newly opened Task draft', async () => {
  const { view, form } = await sent(TASK)
  fireEvent.click(form.getByRole('button', { name: '취소' }))
  fireEvent.click(await view.findByRole('button', { name: TASK.open }))
  refuse!()
  await waitFor(() => expect(shellToasts.peek().map(toast => toast.message).join()).toContain('the store is closed'))
  const next = within(view.getByRole('button', { name: TASK.send }).closest('form')!)
  expect(next.queryByRole('alert')).toBeNull()
  expect(next.getByLabelText<HTMLInputElement>('제목').value).toBe('')
})

it.each(FORMS.flatMap((which) => LEAVES.map((leave) => ({ ...which, ...leave }))))(
  'tells that $what was not made after its form was $how', async ({ leave, ...which }) => {
    const { view, form } = await sent(which)
    leave(view, form.getByRole('button', { name: '취소' }))
    refuse!()
    await waitFor(() => expect(shellToasts.peek().map((toast) => toast.message).join()).toContain('the store is closed'))
  })
