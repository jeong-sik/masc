import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../fixtures/observer/headers'
import { App } from '../app'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { resetObserverStateForTests } from '../core/observer'
import { apiGet } from '../core/transport'
import { h } from '../lib/html'
import { ROUTE, settingsSearchPath } from '../routes/paths'
import { currentRoute, navigate, routeAddress } from '../routes/router'
// The account screen is there with this file, so that no wait below is spent on loading it.
import '../workspaces/account'
import { resetShellStateForTests } from './shell-state'

const SCREEN = settingsSearchPath('slack')

/** The account that the browser's cookie names, as the server sees it. */
let account: string | null
/** The account that the key signs in. */
let keyAccount: string

const address = () => routeAddress(currentRoute.value)
const signedIn = () => waitFor(() => expect(authSession.value.kind).toBe('signed_in'))
const gate = () => screen.findByTestId('route-gate-auth-required')
const press = (testId: string) => fireEvent.click(screen.getByTestId(testId))
const pressOnGate = async () => fireEvent.click(within(await gate()).getByRole('button'))
const pressInMenu = async (testId: string) => {
  await gate()
  press('account-workspace-switcher')
  press(testId)
}
const signInWithKey = async () => {
  const form = await screen.findByTestId('local-operator-login-form')
  fireEvent.input(form.querySelector('input')!, { target: { value: 'local-key' } })
  fireEvent.submit(form)
  await signedIn()
}
/** A link to the sign-in page of the server leads out of the page that the test holds. */
const stay = (event: Event) => event.preventDefault()

beforeEach(() => {
  account = null
  keyAccount = 'acct-1'
  window.sessionStorage.clear()
  resetAuthStateForTests()
  resetObserverStateForTests()
  resetShellStateForTests()
  navigate(SCREEN)
  document.addEventListener('click', stay)
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
    const { pathname } = new URL(input instanceof Request ? input.url : input, window.location.origin)
    if (pathname === '/health') {
      return Response.json({
        account_mode: 'Multi_account', auth_methods: { google: true, github: false, local_operator: true },
      })
    }
    if (pathname === '/api/v1/auth/local-login') account = keyAccount
    if (account === null) return Response.json({ error: 'the route needs a credential' }, { status: 401 })
    switch (pathname) {
      case '/auth/session':
        return Response.json({ user_id: account, csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      case '/api/v1/auth/whoami':
        return Response.json({ principal: { kind: 'human', id: account }, role: 'admin' })
      case '/api/v1/auth/events':
        return new Response(new ReadableStream<Uint8Array>(), { headers: observerHeaders })
      case '/auth/logout':
        account = null
        return Response.json({ ok: true })
      case '/api/v1/auth/local-login':
        return Response.json({ ok: true })
      default:
        return Response.json({ error: 'not answered in this test' }, { status: 500 })
    }
  })
})

afterEach(() => {
  document.removeEventListener('click', stay)
  vi.restoreAllMocks()
})

describe('the screen that somebody signed in from', () => {
  it.each([
    ['that screen', pressOnGate],
    ['the account menu', () => pressInMenu('switcher-local-login-btn')],
  ])('comes back after a sign-in with the key, reached from %s', async (_label, lead) => {
    render(h(App, {}))
    await lead()
    await signInWithKey()
    await waitFor(() => expect(address()).toBe(SCREEN))
  })

  it.each([
    ['that screen', async () => { await pressOnGate(); fireEvent.click(await screen.findByTestId('account-oauth-signin-link')) }],
    ['the account menu', () => pressInMenu('switcher-signin-link')],
  ])('comes back after a sign-in on the page of the server, reached from %s', async (_label, lead) => {
    const { unmount } = render(h(App, {}))
    await lead()
    unmount()
    resetAuthStateForTests()
    account = 'acct-1'
    navigate(ROUTE.account)
    render(h(App, {}))
    await waitFor(() => expect(address()).toBe(SCREEN))
  })
})

it('a request that the server refuses because the login has ended asks for a sign-in', async () => {
  account = 'acct-1'
  render(h(App, {}))
  await signedIn()
  account = null
  await act(() => apiGet('/api/v1/anything'))
  await gate()
  expect(address()).toBe(SCREEN)
})

it.each([
  ['opens again for them', 'acct-1', SCREEN],
  ['stays closed for the next person', 'acct-2', ROUTE.account],
])('the screen of somebody whose login has ended %s', async (_label, next, end) => {
  account = 'acct-1'
  render(h(App, {}))
  await signedIn()
  account = null
  await act(() => apiGet('/api/v1/anything'))
  await pressOnGate()
  keyAccount = next
  await signInWithKey()
  expect(address()).toBe(end)
})

it('signing out ends at the sign-in, and the next person stays there', async () => {
  account = 'acct-1'
  render(h(App, {}))
  await signedIn()
  press('account-workspace-switcher')
  fireEvent.click(screen.getByRole('button', { name: /sign out|로그아웃/i }))
  await screen.findByTestId('account-signin-gate')
  await signInWithKey()
  await screen.findByTestId('account-profile-tab')
  expect(address()).toBe(ROUTE.account)
})
