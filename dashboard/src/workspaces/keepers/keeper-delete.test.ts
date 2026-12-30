// @vitest-environment happy-dom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { observerConnected, startObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { resetRouterForTests } from '../../routes/router'
import { viewportWidth } from '../../shell/shell-state'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeepersWorkspace } from './index'
import { finishObserver, makeRosterKeeper } from './keeper-screens.test-fixture'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { keeperChatDraft, keeperChatDraftScope } from './keeper-chat-draft'
import { editKeeperField, keeperEdits } from './keeper-config-edits'
import { KeeperDeletionRecords } from './keeper-deletion-records'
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

const accepted = {
  ok: true, accepted: true, target_kind: 'keeper', keeper_name: 'alpha', operation_id: 'op-1',
}
const runtime = (kind: 'delivered' | 'pending' | 'delivery_failed', id = 'op-1', name = 'alpha') => ({
  completed: kind === 'delivered', can_retry: kind !== 'delivered',
  phase: 'finalized', failure: kind === 'delivery_failed' ? 'cleanup failed' : null,
  operation: {
    keeper_name: name, operation_id: id,
    phase: { kind: 'finalized', evidence: { completion: { action: 'dashboard_keeper_purged', kind } } },
  },
})
const removed = {
  kind: 'configuration_removal', keeper_name: 'alpha', operation_id: 'op-1',
  source_path: '/keepers/alpha.toml', source_sha256: 'ab'.repeat(32),
  state: { kind: 'removed', error: null },
}
const inventory = (operations: unknown[] = [], configuration: unknown[] = []) => ({
  operations, configuration_removals: configuration, errors: [], configuration_errors: [],
})

it.each(['delivered', 'delivery_failed'] as const)(
  'checks deletion records on the phone after the Keeper header disappears (%s)',
  async (outcome) => {
    const originalWidth = viewportWidth.peek()
    viewportWidth.value = 390
    resetRouterForTests('/keepers/alpha/chat')
    const keeper = makeRosterKeeper({ name: 'alpha' })
    const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
    const draft = keeperChatDraft(scope)
    draft.text.value = 'unsent message'
    const navigate = vi.fn()
    let rows = [keeper]
    let records = inventory()
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let reads = 0
    let posts = 0
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const path = new URL(url, 'http://localhost').pathname
      if (path === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }), {
          headers: observerHeaders,
        })
      }
      if (isKeepersRosterGqlUrl(url, init)) {
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: 'room', keepers: rows }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'room', keepers: [] }))
      }
      if (path === '/api/v1/dashboard/agents/purge') {
        posts++
        return Response.json(accepted, { status: 202 })
      }
      if (path === '/api/v1/dashboard/keepers/deletions') {
        reads++
        return Response.json(records)
      }
      return Response.json({ rows: [], messages: [] })
    })
    const stream = startObserverStream({ autoReconnect: false })
    try {
      await vi.waitFor(() => expect(observerConnected.peek()).toBe(true))
      const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="alpha" entityTab="chat"
        onNavigate=${navigate} onInspect=${vi.fn()} />`)
      const actions = await view.findByTestId('keeper-actions-menu')
      await vi.waitFor(() => expect(reads).toBe(1))
      fireEvent.click(actions)
      fireEvent.click(view.getByRole('menuitem', { name: /^삭제/ }))
      fireEvent.input(view.getByLabelText('삭제 확인 Keeper 이름'), { target: { value: 'alpha' } })
      fireEvent.click(view.getByRole('button', { name: '영구 삭제 실행' }))
      await vi.waitFor(() => expect(reads).toBe(2))

      rows = []
      observer?.enqueue(new TextEncoder().encode('data: {"type":"keeper_roster_changed"}\n\n'))
      await vi.waitFor(() => expect(view.queryByTestId('keeper-actions-menu')).toBeNull())
      expect(draft.text.peek()).toBe('unsent message')
      expect(navigate).not.toHaveBeenCalled()
      const panel = view.getByTestId('keeper-deletions')
      expect(panel.closest('.kp-stage')).not.toBeNull()

      records = inventory([runtime(outcome)])
      fireEvent.click(within(panel).getByRole('button', { name: '다시 불러오기' }))
      if (outcome === 'delivered') {
        await vi.waitFor(() => expect(navigate).toHaveBeenCalledWith('/keepers'))
        expect(draft.text.peek()).toBe('')
      } else {
        await within(panel).findByRole('button', { name: '남은 정리 재시도' })
        expect(draft.text.peek()).toBe('unsent message')
        expect(navigate).not.toHaveBeenCalled()
      }
      expect(posts).toBe(1)
    } finally {
      cleanup()
      await finishObserver(observer, stream)
      resourceCache.clearAll()
      resetRouterForTests()
      viewportWidth.value = originalWidth
    }
  },
)

function deleting(
  receipt: unknown,
  read: () => Response | Promise<Response>,
  status = 202,
) {
  const posts: unknown[] = []
  const reads = vi.fn(read)
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = new URL(String(input), 'http://localhost').pathname
    if (path === '/api/v1/dashboard/agents/purge') {
      posts.push(JSON.parse(String(init?.body)))
      return Response.json(receipt, { status })
    }
    if (path === '/api/v1/dashboard/keepers/deletions') return reads()
    return Response.json({})
  }))
  const keeper = keeperRosterRows([{ name: 'alpha', ownership: { kind: 'operator' } }])[0]!
  const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
  const draft = keeperChatDraft(scope)
  draft.text.value = 'half a message'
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

  const checkPending = () => {
    expect(onDeleted).not.toHaveBeenCalled()
    expect(asksBeforeClosing()).toBe(true)
    expect(keeperChatDraft(scope).text.peek()).toBe('half a message')
    expect(keeperEdits('alpha')[instructions.full_key]?.text).toBe('half a sentence')
    expect(posts).toEqual([{ agent_name: 'alpha', expected_target_kind: 'keeper' }])
  }
  return { view, onDeleted, posts, reads, scope, draft, checkPending }
}

it.each([
  { receipt: {}, status: 200 },
  { receipt: {}, status: 503 },
  { receipt: { ...accepted, keeper_name: 'other' }, status: 202 },
  { receipt: { ...accepted, operation_id: ' ' }, status: 202 },
  { receipt: { ...accepted, accepted: false }, status: 200 },
  { receipt: { ...accepted, target_kind: 'agent' }, status: 200 },
])('keeps drafts on refusal or an unconfirmed submission $receipt', async ({ receipt, status }) => {
  const { view, checkPending, reads } = deleting(receipt, () => Response.json(inventory()), status)
  await view.findAllByRole('alert')
  checkPending()
  expect(reads).not.toHaveBeenCalled()
})

it.each([
  inventory(),
  inventory([runtime('delivery_failed')]),
  inventory([runtime('delivered', 'another')]),
  inventory([runtime('delivered', 'op-1', 'another')]),
  inventory([runtime('delivered'), runtime('pending')]),
  inventory([runtime('delivered'), runtime('delivered')]),
  inventory([], [removed]),
  inventory([{ ...runtime('delivered'), failure: 'not removed' }]),
  { ...inventory([runtime('delivered')]), errors: [{ keeper_name: 'alpha', operation_id: 'op-1', error: 'unreadable' }] },
])('does not discard drafts when deletion cannot be established for this operation %j', async records => {
  const { view, checkPending } = deleting(accepted, () => Response.json(records))
  const button = await view.findByRole('button', { name: '삭제 기록 다시 확인' })
  await vi.waitFor(() => expect(button.hasAttribute('disabled')).toBe(false))
  checkPending()
})

it('rechecks a pending cleanup without a second delete and forgets only after delivery', async () => {
  let records = inventory([runtime('pending')])
  const { view, checkPending, posts, reads, onDeleted, scope } = deleting(accepted, () => Response.json(records))
  const again = await view.findByRole('button', { name: '삭제 기록 다시 확인' })
  await vi.waitFor(() => expect(again.hasAttribute('disabled')).toBe(false))
  checkPending()
  records = inventory([runtime('delivered')])
  fireEvent.click(again)
  await vi.waitFor(() => expect(onDeleted).toHaveBeenCalledTimes(1))
  expect(posts).toHaveLength(1)
  expect(reads).toHaveBeenCalledTimes(2)
  expect(asksBeforeClosing()).toBe(false)
  expect(keeperChatDraft(scope).text.peek()).toBe('')
  expect(Object.keys(keeperEdits('alpha'))).toHaveLength(0)
})

it('uses the matching configuration removal record even after a failed read', async () => {
  let offline = true
  const { view, checkPending, posts, onDeleted } = deleting(
    { ...accepted, operation_kind: 'configuration_removal' },
    () => offline ? Response.json({}, { status: 503 }) : Response.json(inventory([], [removed])),
    200,
  )
  const again = await view.findByRole('button', { name: '삭제 기록 다시 확인' })
  await vi.waitFor(() => expect(again.hasAttribute('disabled')).toBe(false))
  checkPending()
  offline = false
  fireEvent.click(again)
  await vi.waitFor(() => expect(onDeleted).toHaveBeenCalledTimes(1))
  expect(posts).toHaveLength(1)
  expect(asksBeforeClosing()).toBe(false)
})

it('settles the captured draft when the roster reads the completed operation after the header left', async () => {
  let records = inventory([runtime('pending')])
  const { view, checkPending, posts, reads } = deleting(accepted, () => Response.json(records))
  const button = await view.findByRole('button', { name: '삭제 기록 다시 확인' })
  await vi.waitFor(() => expect(button.hasAttribute('disabled')).toBe(false))
  checkPending()
  view.unmount()
  records = inventory([runtime('delivered')])
  render(html`<${KeeperDeletionRecords} revision=${1} />`)
  await vi.waitFor(() => expect(asksBeforeClosing()).toBe(false))
  expect(posts).toHaveLength(1)
  expect(reads).toHaveBeenCalledTimes(2)
})

it('does not consume the next session’s drafts from an earlier deletion', async () => {
  let records = inventory([runtime('pending')])
  const { view } = deleting(accepted, () => Response.json(records))
  const button = await view.findByRole('button', { name: '삭제 기록 다시 확인' })
  await vi.waitFor(() => expect(button.hasAttribute('disabled')).toBe(false))
  view.unmount()
  bumpSessionEpoch()
  const keeper = keeperRosterRows([{ name: 'alpha', ownership: { kind: 'operator' } }])[0]!
  const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
  keeperChatDraft(scope).text.value = 'half a message'
  editKeeperField('alpha', instructions, { text: 'half a sentence', remove: false })
  records = inventory([runtime('delivered')])
  const roster = render(html`<${KeeperDeletionRecords} revision=${2} />`)
  await roster.findByTestId('keeper-deletions')
  expect(asksBeforeClosing()).toBe(true)
  expect(keeperChatDraft(scope).text.peek()).toBe('half a message')
  expect(keeperEdits('alpha')[instructions.full_key]?.text).toBe('half a sentence')
})

it('retains edits and a message changed after submitting even if cleanup finishes', async () => {
  let finish!: (response: Response) => void
  const answer = new Promise<Response>(resolve => { finish = resolve })
  const { reads, draft, onDeleted, scope } = deleting(accepted, () => answer)
  await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1))
  draft.text.value = 'a later message'
  editKeeperField('alpha', instructions, { text: 'a later sentence', remove: false })
  finish(Response.json(inventory([runtime('delivered')])))
  await vi.waitFor(() => expect(onDeleted).toHaveBeenCalledTimes(1))
  expect(keeperChatDraft(scope).text.peek()).toBe('a later message')
  expect(keeperEdits('alpha')[instructions.full_key]?.text).toBe('a later sentence')
  expect(asksBeforeClosing()).toBe(true)
})
