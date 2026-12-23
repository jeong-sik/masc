// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { makeAccount, makeExample, makeKeeper, makeService } from '../../test-support/model-settings'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { callWords } from '../runtime/call-words'
import { callNames, loadCallNames } from '../runtime/model-names'
import { runtimeAttemptLabel } from './chat-stream-notices'
import { KeeperHeader } from './keeper-header'
import { assignedWords, nextAccount } from './keeper-model-words'
import { KeeperRoster } from './keeper-roster'
import type { KeeperRosterItem } from './types'

const CALL = 'codex_work.sol'
const LOGIN = 'somebody@example.com'

const SETTINGS = makeExample({
  services: [makeService('codex', [makeAccount('codex_work', 0, { label: 'work', login: LOGIN })], { label: 'Codex' })],
  keepers: [
    makeKeeper('planner', 'main', { followsDefault: true, next: { order: 'main', step: 0, account: 'codex_work' } }),
    makeKeeper('reviewer', 'review'),
    // Two that are not on an order: a lane of its own, and the default the file gives the old way.
    makeKeeper('on-lane', null, { outsideOrders: true }),
    makeKeeper('on-default', null, { followsDefault: true, outsideOrders: true }),
    makeKeeper('empty', null),
  ],
})

const RUNTIME = {
  id: CALL, state: 'ready', state_reasons: [], provider_id: 'codex_work', model: 'sol', declared_reasoning_effort: 'high',
}

function keeper(name: string, over: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name, ownership: { kind: 'operator' }, status: 'running', phase: 'idle', health: 'healthy', paused: false, keepalive_running: true,
    activation_mode: 'autonomous', runtime_id: 'main', sandbox_profile: 'microvm', group: 'code', context_ratio: 0.4, context_tokens: 80_000,
    context_max: 200_000, context_unavailable_reason: null, attention: { state: 'clear' }, runtime_blocker_summary: null, last_failure: null,
    directory_issue: null, turns_24h: 3, candle_balance_milli: null, portrait_equipment: null, chat_control_token: null, active_turn: null,
    ...over,
  }
}

const inTurn = {
  lane: 'chat_operation', started_at_unix: 10,
  preview: {
    status_text: '', activity: 'waiting', open_activities: null, preparation: null, work_context: null,
    text_tail: '', last_tool: null, last_failure: null, runtime_id: CALL, updated_at_unix: 11, revision: null,
  },
} satisfies KeeperRosterItem['active_turn']

const mine = keeper('mine', { ownership: { kind: 'person', ownerAccountId: 'account-1' }, runtime_id: CALL })

function serve() {
  const fetched = vi.fn(async (url: RequestInfo | URL) => {
    if (String(url).includes('modelsScreenQuery')) return Response.json({ data: { modelSettings: SETTINGS } })
    if (isRuntimeResolvedGqlUrl(String(url))) return Response.json(runtimeResolvedGqlBody({ runtimes: [RUNTIME] }))
    return Response.json({ default: 'auto', overrides: [], restore_error: null })
  })
  vi.stubGlobal('fetch', fetched)
  return fetched
}

beforeEach(() => {
  resetShellStateForTests()
  resetPortraitCacheForTests()
  resetObserverStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})

const rowOf = (item: KeeperRosterItem) => render(html`
  <${KeeperRoster} roster=${observedValue([item])} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />
`).container.querySelector(`[data-keeper="${item.name}"] .kp-roster-state [title]`)?.getAttribute('title')

function headerOf(item: KeeperRosterItem) {
  const view = render(html`<${KeeperHeader} keeper=${item} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
  fireEvent.click(view.getByTestId('keeper-meta-menu'))
  return view
}

it('names the model and account of a call, the order of a Keeper that is not in a turn, and the model a person picked', async () => {
  serve()
  await loadCallNames('mount')
  expect(callWords(callNames.value, CALL)).toBe('sol high · Codex 「work」')
  expect(runtimeAttemptLabel({ runtimeId: CALL, attemptIndex: 2 }, callNames.value)).toBe('sol high · Codex 「work」 · 다시 시도 #2')
  expect(rowOf(keeper('planner'))).toContain('「main」 순서')
  expect(rowOf(keeper('reviewer', { active_turn: inTurn }))).toContain('sol high · Codex 「work」')
  expect(rowOf(mine)).toContain('sol high · Codex 「work」')
  expect(assignedWords(callNames.value, keeper('new', { runtime_id: null }))).toBeNull()
})

it('says in the header what is called now, by which order, and who answers next in the words of the Models screen', async () => {
  serve()
  await loadCallNames('mount')
  const view = headerOf(keeper('planner', { active_turn: inTurn }))
  expect(view.getByTestId('keeper-model-now').textContent).toBe('지금 부르는 모델sol high · Codex 「work」')
  expect(view.getByTestId('keeper-goes-by').textContent).toBe('모델 순서「main」 순서')
  expect((await view.findByText(/계정을 씁니다/)).textContent).toContain('다음 턴은 sol medium 모델을 부릅니다. Codex 「work」 계정을 씁니다.')
})

it.each(['on-lane', 'on-default'])('says of a Keeper given its model the old way that it is on no order, and not the id it goes by: %s', async (name) => {
  serve()
  await loadCallNames('mount')
  const old = keeper(name, { runtime_id: CALL })
  expect(rowOf(old)).toBe('순서를 쓰지 않습니다')
  const view = headerOf(old)
  expect(view.getByTestId('keeper-goes-by').textContent).toBe('모델 순서순서를 쓰지 않습니다')
  expect(view.container.textContent).not.toContain(CALL)
  expect(assignedWords(callNames.value, keeper('empty', { runtime_id: CALL }))).toBeNull()
})

it('gives the account of the next turn with its login, and none where nobody is ready', async () => {
  serve()
  await loadCallNames('mount')
  const account = { id: 'codex_work', label: `Codex 「work」 · ${LOGIN}` }
  expect(nextAccount(callNames.value, keeper('planner'))).toEqual(account)
  expect(nextAccount(callNames.value, mine)).toEqual(account)
  expect(nextAccount(callNames.value, keeper('reviewer', { runtime_id: 'review' }))).toBeNull()
})

it('names no account to a session that is no administrator, not even from an earlier read', async () => {
  const fetched = serve()
  await loadCallNames('mount')
  authSession.value = makeSignedInSession({ role: 'worker' })
  expect(callNames.value).toBeNull()
  expect(rowOf(keeper('planner', { active_turn: inTurn }))).toContain(CALL)
  expect(rowOf(keeper('planner'))).toBe('')
  const view = headerOf(keeper('planner'))
  expect(view.queryByTestId('keeper-goes-by')).toBeNull()
  expect(view.container.textContent).not.toContain('work」')

  fetched.mockClear()
  await loadCallNames('mount')
  authSession.value = makePlayerSession()
  await loadCallNames('mount')
  expect(fetched.mock.calls.filter(([url]) => /modelsScreenQuery|RuntimeResolvedQuery/.test(String(url)))).toEqual([])
})
