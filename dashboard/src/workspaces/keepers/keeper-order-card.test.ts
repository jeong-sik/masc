// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { glm, makeAccount, makeExample, makeKeeper, makeOrder, makeService, makeSettings, opus } from '../../test-support/model-settings'
import type { ModelSettings } from '../models/model-types'
import { modelsLine } from '../models/models-read'
import { KeeperOrderCard } from './keeper-order-card'

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf' })
})

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  modelsLine.clear()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})

/** `saved` is what the settings are once something was written. */
function serve(settings: ModelSettings, saved = settings) {
  const sent: unknown[] = []
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    if (String(url).includes('/api/v1/runtime/models')) {
      sent.push(JSON.parse(String(init?.body)))
      return json({ ok: true, revision: 'r2', undo: [{ change: 'assign', keepers: ['planner'], order: null }], keys_left: [], warnings: [] })
    }
    return json(String(url).includes('modelsScreenQuery') ? { data: { modelSettings: sent.length > 0 ? saved : settings } } : {})
  }))
  return sent
}

const words = (element: HTMLElement) => element.textContent?.replace(/\s+/g, ' ').trim()
const openList = async (view: ReturnType<typeof render>) => {
  const opener = await view.findByRole('button', { name: '다른 순서로 바꾸기' })
  fireEvent.click(opener)
  return { opener, list: within(view.getByRole('group', { name: '다른 순서' })) }
}

it('says the order in use, lists the others on demand, and saves the one that is pressed at once with a way back', async () => {
  const sent = serve(makeExample())
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  expect(words(await view.findByRole('group', { name: '모델 순서' }))).toBe('기본 순서를 따름 (main)1. sol medium2. opus high3. glm다른 순서로 바꾸기')
  expect(view.queryByText('review')).toBeNull()

  const { opener, list } = await openList(view)
  expect(list.getAllByRole('button').map(words)).toEqual(['review1. opus high'])
  fireEvent.click(list.getByRole('button'))
  await waitFor(() => expect(sent).toEqual([{ expected_revision: 'r1', changes: [{ change: 'assign', keepers: ['planner'], order: 'review' }] }]))
  expect(view.queryByRole('group', { name: '다른 순서' })).toBeNull()
  expect(document.activeElement).toBe(opener)
  expect((await view.findByTestId('models-undo')).textContent).toContain('planner Keeper를 「review」 순서로 옮겼습니다.')
})

it('keeps the spare order visible and assigns an unused order after unfolding it', async () => {
  const example = makeExample({ spareOrder: 'backup' })
  const orders = [...example.orders, makeOrder('old', [opus]), makeOrder('backup', [opus]), makeOrder('older', [glm])]
  const sent = serve({ ...example, orders })
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  const { list } = await openList(view)
  expect(list.getByRole('button', { name: /^backup/ })).toBeTruthy()
  expect(list.queryByRole('button', { name: /^older/ })).toBeNull()
  fireEvent.click(list.getByRole('button', { expanded: false }))
  fireEvent.click(list.getByRole('button', { name: /^older/ }))
  await waitFor(() => expect(sent).toEqual([{ expected_revision: 'r1', changes: [{ change: 'assign', keepers: ['planner'], order: 'older' }] }]))
})

it('has a Keeper with an order of its own follow the default again without naming one', async () => {
  const sent = serve(makeExample())
  const view = render(html`<${KeeperOrderCard} keeperName="reviewer" />`)
  const { list } = await openList(view)
  fireEvent.click(list.getByRole('button', { name: /^기본 순서를 따름/ }))
  await waitFor(() => expect(sent).toMatchObject([{ changes: [{ change: 'assign', keepers: ['reviewer'], order: null }] }]))
})

it('offers the orders to a Keeper that is on none', async () => {
  serve(makeExample({ keepers: [makeKeeper('planner', null)] }))
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  expect(words(await view.findByRole('group', { name: '모델 순서' }))).toBe('쓰는 순서가 없습니다.순서 고르기')
})

it('leads to the Models screen while there is no order, and offers to read again what it could not read', async () => {
  serve(makeSettings({ defaultOrder: null, keepers: makeExample().keepers }))
  const empty = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  expect(await empty.findByText(/아직 모델 순서가 없습니다/)).toBeTruthy()
  expect(empty.getByRole('link', { name: /모델 화면에서 고치기/ }).getAttribute('href')).toBe('#/models')
  empty.unmount()

  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  vi.stubGlobal('fetch', vi.fn(async () => json({ errors: [{ message: 'no settings' }] })))
  const failed = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  expect((await failed.findByRole('alert')).textContent).toContain('no settings')
  expect(failed.getByRole('button', { name: '다시 불러오기' })).toBeTruthy()
})

it('says that the server refuses the settings above the way to a first order, and what answered last', async () => {
  const lastAnswered = { runtimeId: 'claude.opus', model: 'opus', effort: 'high', at: 0 }
  serve(makeSettings({ defaultOrder: null, running: false, refusal: 'no order is called "main"', keepers: [makeKeeper('planner', null, { followsDefault: true, lastAnswered })] }))
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  expect(await view.findByText('서버가 이 설정을 받지 않아서 응답하지 않습니다.')).toBeTruthy()
  expect(view.getByText(/^마지막 응답: .*opus high$/)).toBeTruthy()
  expect(view.getByText(/아직 모델 순서가 없습니다/)).toBeTruthy()
})

it.each<[string, boolean, number]>([
  ['takes a save back with U while the line about it is there', false, 2],
  ['leaves U alone once that line is closed, as nothing says any more what it would take back', true, 1],
])('%s', async (_, isClosed, writes) => {
  const sent = serve(makeExample(), makeExample({ revision: 'r2', keepers: [makeKeeper('planner', 'review')] }))
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  const { list } = await openList(view)
  fireEvent.click(list.getByRole('button'))
  const line = await view.findByTestId('models-undo')
  await waitFor(() => expect(within(line).getByRole('button', { name: /^되돌리기/ }).getAttribute('aria-disabled')).toBe('false'))
  if (isClosed) fireEvent.click(within(line).getByRole('button', { name: '닫기' }))
  fireEvent.keyDown(document.body, { key: 'u', code: 'KeyU' })
  await waitFor(() => expect(modelsLine.now.value).toBeNull())
  expect(sent).toHaveLength(writes)
})

it('reads again when an account that rests is due back', async () => {
  vi.useFakeTimers({ shouldAdvanceTime: true })
  const settings = makeExample()
  const at = Date.parse(settings.generatedAt) / 1000 + 120
  const resting = makeAccount('a', 0, { standing: { state: 'DEFERRED', cause: 'WINDOW', until: { at, by: 'PROVIDER' } } })
  serve({ ...settings, services: [makeService('codex', [resting])] })
  const reads = () => vi.mocked(fetch).mock.calls.filter(([url]) => String(url).includes('modelsScreenQuery')).length
  const view = render(html`<${KeeperOrderCard} keeperName="planner" />`)
  await view.findByRole('group', { name: '모델 순서' })
  await vi.advanceTimersByTimeAsync(110_000)
  expect(reads()).toBe(1)
  await vi.advanceTimersByTimeAsync(15_000)
  expect(reads()).toBe(2)
})
