import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, releaseAllViewStreams, resetAuthStateForTests, resetObserverStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { addonSettingsPath } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
// The page loads this once it is asked for. Read here, that is no part of what a test waits for.
import './addon-role-panel'
import { Studio } from './addon-role-panel.test-fixture'
import { modelsLine } from '../models/models-read'
import { RuntimeWorkspace } from './index'

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resetObserverStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  modelsLine.clear()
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
    const answer = studio.deliver(url.pathname, op, JSON.parse(String(init?.body ?? '{}')))
    if (answer !== null) {
      privateReads.push(op || url.pathname)
      return Response.json(answer)
    }
    return Response.json({})
  }))
  resetRouterForTests(addonSettingsPath(id))
  render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="addons" entityId=${id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  return privateReads
}

it('opens the reviewers on the addressed plugin settings page, and saves the ones that are chosen', async () => {
  const studio = new Studio()
  openSettings(studio, 'atlas')
  const outline = within(await screen.findByRole('region', { name: '설계 검수' }, { timeout: 8000 }))
  fireEvent.click(outline.getByRole('radio', { name: '2명 모두 통과' }))
  fireEvent.click(outline.getByRole('button', { name: '「설계 검수」 2번 검수자 모델 고르기' }))
  expect(screen.getByRole('button', { name: /담당자 연결/ })).toBeTruthy()
  const form = within(await screen.findByTestId('models-step-editor'))
  fireEvent.click(form.getByRole('option', { name: /^claude-sonnet-5-6/ }))
  expect(studio.wrote).toEqual([])
  fireEvent.click(form.getByRole('button', { name: /^저장/ }))
  const assign = outline.getByRole('button', { name: '설계 검수 지금 모델로 배정' })
  await waitFor(() => expect(assign.getAttribute('aria-disabled')).toBe('false'))
  expect(studio.wrote).toEqual(['models'])
  fireEvent.click(assign)
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel']))
  expect(studio.plan.outline).toHaveLength(2)
})

it('never falls back to another active installation when the settings address is missing', async () => {
  const reads = openSettings(new Studio(), 'removed')
  await screen.findByTestId('addon-address-missing', {}, { timeout: 8000 })
  expect(screen.queryByRole('region', { name: '역할별 모델' })).toBeNull()
  expect(reads).toEqual([])
})
