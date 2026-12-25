// @vitest-environment happy-dom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { keeperChatDraft, keeperChatDraftScope } from './keeper-chat-draft'
import { KeeperHeader } from './keeper-header'

beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-delete' })
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

const asksBeforeClosing = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

it.each([
  ['forgets what waits for a Keeper once it is deleted', 200],
  ['keeps what waits for a Keeper that could not be deleted', 503],
])('%s', async (_what, status) => {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
    Response.json({}, { status: String(input).includes('/agents/purge') ? status : 200 })))
  const keeper = keeperRosterRows([{ name: 'alpha', ownership: { kind: 'operator' } }])[0]!
  keeperChatDraft(keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())).text.value = 'half a message'
  expect(asksBeforeClosing()).toBe(true)

  const onDeleted = vi.fn()
  const view = render(html`
    <${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${onDeleted} />
  `)
  fireEvent.click(view.getByTestId('keeper-actions-menu'))
  fireEvent.click(view.getByRole('menuitem', { name: /^삭제/ }))
  fireEvent.input(view.getByLabelText('삭제 확인 Keeper 이름'), { target: { value: 'alpha' } })
  fireEvent.click(view.getByRole('button', { name: '영구 삭제 실행' }))

  if (status === 200) await vi.waitFor(() => expect(onDeleted).toHaveBeenCalled())
  else await view.findAllByRole('alert')
  expect(asksBeforeClosing()).toBe(status !== 200)
})
