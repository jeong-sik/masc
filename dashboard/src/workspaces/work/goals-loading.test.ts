import { fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { App } from '../../app'
import * as auth from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { WorkspaceComponent, WorkspaceViewProps } from '../types'
import { workTabs } from './subroutes'

const originalGoals = workTabs.goals
const ready = () => h('h2', {}, 'Goals ready')
const props = { subroute: 'goals', onNavigate: vi.fn(), onInspect: vi.fn() }

function holdGoalsChunk() {
  let release!: (component: WorkspaceComponent) => void
  let fail!: (reason: Error) => void
  const pending = new Promise<WorkspaceComponent>((resolve, reject) => {
    release = resolve
    fail = reject
  })
  const load = vi.fn<() => Promise<WorkspaceComponent>>()
    .mockReturnValueOnce(pending)
    .mockResolvedValue(ready)
  workTabs.goals = createPreloadableLazy<WorkspaceViewProps>(load)
  const mount = vi.spyOn(workTabs.goals, 'Component')
  return { mount, load, release, fail }
}

afterEach(() => {
  workTabs.goals = originalGoals
  vi.restoreAllMocks()
  auth.resetAuthStateForTests()
  resetObserverStateForTests()
  resetShellStateForTests()
})

it('shows one loading status on the default Work route and retries a failed Goals chunk', async () => {
  const chunk = holdGoalsChunk()
  const session = makeSignedInSession()
  auth.authSession.value = session
  vi.spyOn(auth, 'bootstrapAuthSession').mockResolvedValue(session)
  vi.spyOn(globalThis, 'fetch').mockImplementation(async () => Response.json({}))
  window.location.hash = '#/work'
  resetRouterForTests('/work')

  const app = render(h(App, {}))
  const main = within(app.getByRole('main'))
  // The workspace entry has resolved and Goals itself has suspended.
  await waitFor(() => expect(chunk.mount).toHaveBeenCalled())
  expect(main.getByRole('status').textContent).toBe('워크스페이스 불러오는 중…')
  expect(chunk.load).toHaveBeenCalledTimes(1)

  chunk.fail(new Error('temporary module failure'))
  const alert = await main.findByRole('alert')
  expect(main.queryByRole('status')).toBeNull()
  fireEvent.click(within(alert).getByRole('button', { name: '다시 시도' }))
  await main.findByRole('heading', { name: 'Goals ready' })
  expect(main.queryByRole('alert')).toBeNull()
  expect(chunk.load).toHaveBeenCalledTimes(2)
})

it.each(['GoalsTab', 'WorkWorkspace'] as const)('can mount a cold %s on its own', async (entry) => {
  const chunk = holdGoalsChunk()
  const module = await import('./index')
  const view = render(h(module[entry], props))

  expect((await view.findByRole('status')).textContent).toBe('워크스페이스 불러오는 중…')
  chunk.release(ready)
  await view.findByRole('heading', { name: 'Goals ready' })
  expect(view.queryByRole('status')).toBeNull()
  expect(chunk.load).toHaveBeenCalledTimes(1)
})
