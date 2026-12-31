// @vitest-environment jsdom
import { act, cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { chooseChatPicture } from '../../test-support/chat-pictures'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeepersWorkspace } from './index'
import { loadKeeperRosterSource } from './keeper-roster-read'

const keeper = (name: string, group: string | null) => ({
  name, group, phase: 'running', status: 'running', health: 'healthy', paused: false, keepalive_running: true,
  ownership: { kind: 'operator' }, runtime_id: 'main', activation_mode: 'autonomous', attention: { state: 'clear' },
})

beforeEach(() => {
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetShellStateForTests()
  bumpSessionEpoch()
  viewportWidth.value = 1280
  authSession.value = makeSignedInSession({ role: 'admin' })
  resetRouterForTests('/keepers')
  // jsdom lays nothing out: the virtual list needs a height to keep its rows.
  vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
  vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(260)
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resetAuthStateForTests()
  resetShellStateForTests()
  resetRouterForTests()
})

it('opens with the first Keeper of the list while none is chosen, and stays with it when another comes before it', async () => {
  let keepers = [keeper('ada', null), keeper('moe', 'art'), keeper('zoe', 'art')]
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers }))
    if (isKeepersTurnsGqlUrl(url, init)) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
    return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
  }))
  resetRouterForTests('/keepers?scope=operator')
  const screen = () => html`<${RoutedScreen} screen=${KeepersWorkspace} subroute=${currentRoute.value.subroute}
    entityId=${currentRoute.value.entityId} entityTab=${currentRoute.value.entityTab} onNavigate=${navigate} onInspect=${vi.fn()} />`
  const view = render(screen())
  const names = () => [...view.container.querySelectorAll<HTMLElement>('.kp-roster-row')].map((row) => row.dataset.keeper)
  const shown = () => view.container.querySelector<HTMLElement>('.kp-roster-row[data-selected="true"]')?.dataset.keeper
  await waitFor(() => expect(names()).toEqual(['moe', 'zoe', 'ada']))
  expect(shown()).toBe('moe')

  keepers = [keeper('ada', 'art'), keeper('moe', 'art'), keeper('zoe', 'art')]
  await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
  await waitFor(() => expect(names()).toEqual(['ada', 'moe', 'zoe']))
  expect(shown()).toBe('moe')

  await view.findByRole('button', { name: /^대화 그림/ })
  chooseChatPicture('lodge')
  expect(currentRoute.value.path).toBe('/keepers/moe/chat')
  expect(currentRoute.value.query).toEqual({ scope: 'operator', chatPicture: 'lodge' })
  view.rerender(screen())
  expect(shown()).toBe('moe')
  keepers = keepers.filter(item => item.name !== 'moe')
  await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
  await waitFor(() => expect(names()).toEqual(['ada', 'zoe']))
  expect(shown()).toBeUndefined()
  expect(view.queryByRole('button', { name: /^대화 그림/ })).toBeNull()
})
