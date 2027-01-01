// @vitest-environment jsdom
import { cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import { html } from '../lib/html'
import { resetShellStateForTests, shellToasts } from '../shell/shell-state'
import { makeSignedInSession } from '../test-support/auth-session'
import { isWorkspacePathsRead, workspacePathsReply } from '../test-support/workspace-paths-graphql'
import { fakeBoard } from '../test-support/board-graphql'
import { graphqlOperation } from '../test-support/graphql-request'
import { renderInShell } from '../test-support/relay-shell'
import { RoutedScreen } from '../test-support/routed-screen'
import { BoardTab } from './knowledge/board-tab'
import { TasksTab } from './work/tasks-tab'

const TASK = { what: 'a Task', tab: TasksTab, subroute: 'tasks', open: '+ 새 Task', send: '생성' }
const FORMS = [
  TASK,
  { what: 'a post', tab: BoardTab, subroute: 'board', open: '+ 새 글', send: '게시' },
]

/** Answers the create that waits. */
let refuse: (() => void) | null

beforeEach(() => {
  refuse = null
  vi.stubGlobal('IntersectionObserver', undefined)
  const board = fakeBoard([])
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((input, init) => {
    if (isWorkspacePathsRead(input, init)) return Promise.resolve(workspacePathsReply('/ws'))
    const operation = graphqlOperation(input, init)
    const task = init?.method === 'POST' && String(input).endsWith('/mcp')
    if (task) {
      expect(JSON.parse(String(init?.body)).params).toMatchObject({
        name: 'masc_add_task',
        arguments: { title: 'Draft', expected_workspace: { base_path: '/ws', masc_root: '/ws/.masc' } },
      })
    }
    if (operation === 'BoardPostComposerCreateMutation' || task) {
      return new Promise((resolve) => {
        refuse = () => resolve(Response.json({ error: 'the store is closed' }, { status: 409 }))
      })
    }
    return operation?.startsWith('Board') ? board.fetch(input, init) : Promise.resolve(Response.json({ goals: [], count: 0 }))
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
  const view = renderInShell(html`<${RoutedScreen} screen=${tab} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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
  { how: 'closed', leave: (_unmount: () => void, cancel: HTMLElement) => { fireEvent.click(cancel) } },
  { how: 'left', leave: (unmount: () => void) => { unmount() } },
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
    leave(view.unmount, form.getByRole('button', { name: '취소' }))
    refuse!()
    await waitFor(() => expect(shellToasts.peek().map((toast) => toast.message).join()).toContain('the store is closed'))
  })
