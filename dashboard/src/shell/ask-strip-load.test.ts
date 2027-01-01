// @vitest-environment happy-dom
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { h } from '../lib/html'
import { currentRoute, resetRouterForTests } from '../routes/router'
import { makeSignedInSession } from '../test-support/auth-session'
import { makePendingAsk } from '../test-support/pending-ask'
import { FastApprovalStrip } from './fast-approval-strip'
import { pendingAsks, resetShellStateForTests, shellToasts } from './shell-state'

vi.mock('./ask-strip-panel', () => { throw new Error('the server has no such file') })

const SCREEN = '/observability/pulse'

beforeEach(() => {
  resetAuthStateForTests()
  resetShellStateForTests()
  resetRouterForTests(SCREEN)
  authSession.value = makeSignedInSession({ role: 'admin' })
  pendingAsks.value = [makePendingAsk({ askId: 'ask-7' })]
})

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
  resetShellStateForTests()
})

it('opens the question in the Inbox when the form cannot be loaded', async () => {
  const view = render(h(FastApprovalStrip, {}))
  await act(async () => { fireEvent.click(view.getByRole('button', { name: /Shift\+J$/ })) })
  await waitFor(() => expect(currentRoute.value.path).toBe('/work/inbox/ask-7'))
  expect(currentRoute.value.query.keeper).toBe('sangsu')
})

it('tells a refused answer on the screen the operator is on, and keeps the choice, when the form cannot be loaded', async () => {
  vi.stubGlobal('fetch', vi.fn(async () =>
    Response.json({ ask_id: 'ask-7', state: 'keeper_shutting_down', recorded: false }, { status: 503 })))
  const view = render(h(FastApprovalStrip, {}))
  const press = (name: string) => act(async () => { fireEvent.click(view.getByRole('button', { name })) })
  await press('배포')
  await press('보내기')
  await waitFor(() => expect(shellToasts.value.map((toast) => toast.tone)).toEqual(['error']))
  expect(currentRoute.value.path).toBe(SCREEN)
  expect(view.getByRole('button', { name: '배포' }).getAttribute('aria-pressed')).toBe('true')
  expect(view.getByRole('button', { name: '보내기' })).toMatchObject({ disabled: false })
})
