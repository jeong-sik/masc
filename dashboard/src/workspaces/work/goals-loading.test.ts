import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import type { ComponentType } from 'react'
import { h } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { App } from '../../app'
import * as auth from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { resourceCache } from '../../core/resource-cache'
import type { GoalsTabProps } from './goals-tab-reads'
import { workTabs } from './subroutes'

type GoalsComponent = ComponentType<GoalsTabProps>

const originalGoals = workTabs.goals
const ready = () => h('h2', {}, 'Goals ready')
const props = { subroute: 'goals', onNavigate: vi.fn(), onInspect: vi.fn() }

function holdGoalsChunk() {
  let release!: (component: GoalsComponent) => void
  let fail!: (reason: Error) => void
  const pending = new Promise<GoalsComponent>((resolve, reject) => {
    release = resolve
    fail = reject
  })
  const load = vi.fn<() => Promise<GoalsComponent>>()
    .mockReturnValueOnce(pending)
    .mockResolvedValue(ready)
  workTabs.goals = createPreloadableLazy<GoalsTabProps>(load)
  const mount = vi.spyOn(workTabs.goals, 'Component')
  return { mount, load, release, fail }
}

// The tab's code is mounted once its Goal list has an answer.
function answerReads() {
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => String(input).startsWith('/graphql')
    ? Response.json({
        data: {
          goals: { __typename: 'GoalsSnapshot', goals: [] },
          verificationRequests: {
            total: 0,
            truncated: false,
            backlogError: null,
            backlogRecovery: null,
            awaitingUnresolvedTotal: 0,
            unreadableTotal: 0,
            requests: [],
          },
        },
      })
    : Response.json(String(input) === '/api/v1/lane-addons/asks' ? { asks: [] } : {}))
}

afterEach(() => {
  cleanup()
  workTabs.goals = originalGoals
  vi.restoreAllMocks()
  resourceCache.clearAll()
  auth.resetAuthStateForTests()
  resetObserverStateForTests()
  resetShellStateForTests()
})

it('shows one loading status on the default Work route and retries a failed Goals chunk', async () => {
  const chunk = holdGoalsChunk()
  const session = makeSignedInSession()
  auth.authSession.value = session
  vi.spyOn(auth, 'bootstrapAuthSession').mockResolvedValue(session)
  answerReads()
  window.location.hash = '#/work'
  resetRouterForTests('/work')

  const app = render(h(App, {}))
  const main = within(app.getByRole('main'))
  // The workspace entry has resolved and Goals itself has suspended.
  await waitFor(() => expect(chunk.mount).toHaveBeenCalled())
  expect(main.getByRole('status').textContent).toBe('화면을 불러오는 중…')
  expect(chunk.load).toHaveBeenCalledTimes(1)

  await act(async () => { chunk.fail(new Error('temporary module failure')) })
  const alert = await main.findByRole('alert')
  expect(main.queryByRole('status')).toBeNull()
  const retryBtn = main.getByRole('button', { name: '다시 시도' })
  expect(alert.contains(retryBtn)).toBe(false)
  await act(async () => { fireEvent.click(retryBtn) })
  await main.findByRole('heading', { name: 'Goals ready' })
  expect(main.queryByRole('alert')).toBeNull()
  expect(chunk.load).toHaveBeenCalledTimes(2)
})

it.each(['GoalsTab', 'WorkWorkspace'] as const)('can mount a cold %s on its own', async (entry) => {
  const chunk = holdGoalsChunk()
  auth.authSession.value = makeSignedInSession()
  answerReads()
  const module = await import('./index')
  const view = render(routed(module[entry], props))

  expect((await view.findByRole('status')).textContent).toBe('화면을 불러오는 중…')
  await act(async () => { chunk.release(ready) })
  await view.findByRole('heading', { name: 'Goals ready' })
  expect(view.queryByRole('status')).toBeNull()
  expect(chunk.load).toHaveBeenCalledTimes(1)
})
