// @vitest-environment happy-dom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { keeperChatDraft, keeperChatDraftScope } from './keeper-chat-draft'
import { editKeeperField, keeperEdits } from './keeper-config-edits'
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

const instructions: ConfigFieldSpec = {
  table: 'keeper', key: 'instructions', full_key: 'keeper.instructions', env: null, entity: null, kind: { type: 'text' },
  default_value: '', current_value: '', provenance: 'default', value_state: 'inherited', shipped_value: null,
  reload_scope: 'next_turn', secret: false, writable: true, description: '',
}

const asksBeforeClosing = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

it.each([
  ['forgets what waits for a Keeper once it is deleted', 200],
  ['keeps what waits for a Keeper that could not be deleted', 503],
])('%s', async (_what, status) => {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
    Response.json({}, { status: String(input).includes('/agents/purge') ? status : 200 })))
  const keeper = keeperRosterRows([{ name: 'alpha', ownership: { kind: 'operator' } }])[0]!
  keeperChatDraft(keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())).text.value = 'half a message'
  editKeeperField('alpha', instructions, { text: 'half a sentence', remove: false })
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
  expect(Object.keys(keeperEdits('alpha'))).toHaveLength(status === 200 ? 0 : 1)
})
