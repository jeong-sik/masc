// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, releaseAllViewStreams, resetAuthStateForTests, resetObserverStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { addonSettingsPath } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { Studio } from './addon-role-panel.test-fixture'
import { RuntimeWorkspace } from './index'

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resetObserverStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  releaseAllViewStreams()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function openSettings(studio: Studio, id: string) {
  const privateReads: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
    const url = new URL(input, location.href)
    if (isLaneAddonsRelayUrl(url.href)) return Response.json(laneAddonsRelayData(studio.worker, { url: url.href, init }))
    const op = url.searchParams.get('operationName') ?? ''
    if (['dashboardRuntimeConfigRawQuery', 'RuntimeResolvedQuery'].includes(op)
      || url.pathname === '/api/v1/lane-addons/operator' || url.pathname.startsWith('/api/v1/runtime/config/raw')) {
      privateReads.push(op || url.pathname)
      return Response.json(studio.deliver(url.pathname, op, JSON.parse(String(init?.body ?? '{}'))))
    }
    return Response.json({})
  }))
  resetRouterForTests(addonSettingsPath(id))
  render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId=${id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  return privateReads
}

it('opens reviewer selection on the addressed plugin settings page and saves only after confirmation', async () => {
  const studio = new Studio()
  openSettings(studio, 'atlas')
  fireEvent.click(await screen.findByRole('button', { name: '＋ 둘 다' }, { timeout: 8000 }))
  expect(screen.getByRole('button', { name: /담당자 연결/ })).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: '변경 내용 확인' }))
  const save = await screen.findByRole('button', { name: '배정 저장' })
  expect(studio.wrote).toEqual([])
  fireEvent.click(save)
  await screen.findByText(/배정을 저장하고 실행 설정을 확인/)
  expect(studio.wrote).toEqual(['runtime', 'panel'])
  expect(studio.plan.outline).toHaveLength(3)
})

it('never falls back to another active installation when the settings address is missing', async () => {
  const reads = openSettings(new Studio(), 'removed')
  await screen.findByTestId('addon-address-missing', {}, { timeout: 8000 })
  expect(screen.queryByRole('region', { name: '역할별 모델' })).toBeNull()
  expect(reads).toEqual([])
})
