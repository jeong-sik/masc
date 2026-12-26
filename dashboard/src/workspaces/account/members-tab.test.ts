// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { answer, answering, writes } from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { endedWords } from './words'

const ME = 'u-admin'
const MEMBER = 'u-member'
const END_ALL = (id: string) => `POST /api/v1/auth/members/${id}/end-credentials`
const DISABLE = (id: string) => `POST /api/v1/auth/members/${id}/disable`
const HEALTH = () => answer({ account_mode: 'Multi_account', auth_methods: { google: true, github: true, local_operator: false } })
/** What the server answers a browser whose session goes on. */
const SIGNED_IN = {
  'GET /health': HEALTH,
  'GET /auth/session': () => answer({ user_id: ME, csrf_token: 'csrf-1' }),
  'GET /api/v1/auth/whoami': () => answer({ principal: { kind: 'human', id: ME }, role: 'admin' }),
}
/** What the server answers a browser whose session has ended. */
const SIGNED_OUT = {
  'GET /health': HEALTH,
  'GET /auth/session': () => answer({ error: 'no session' }, 401),
  'GET /api/v1/auth/whoami': () => answer({ error: 'no session' }, 401),
}

const person = (id: string, role: string, status = 'active') =>
  ({ user_id: id, identity: { provider: 'github', user_id: 1 }, role, status, held: [] })

describe('Account → 구성원: what ends the sign-ins and tokens of a person', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ accountId: ME, role: 'admin' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  const action = (id: string, name: string) =>
    container.querySelector<HTMLButtonElement>(`[data-member-id="${id}"] [data-action="${name}"]`)
  const press = (id: string, name: string) => act(async () => { fireEvent.click(action(id, name)!) })

  async function openWith(answers: Parameters<typeof answering>[0] = {}) {
    const sent = answering({
      'GET /api/v1/auth/members': () =>
        answer({ members: [person(ME, 'admin'), person(MEMBER, 'member'), person('u-stopped', 'member', 'disabled')] }),
      'GET /api/v1/auth/permission-sets': () => answer({ permission_sets: [], member_permissions: [], effects: [] }),
      ...answers,
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'members', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(container.querySelector(`[data-member-id="${MEMBER}"]`)).not.toBeNull())
    return sent
  }

  it('disables a person only after the confirmation', async () => {
    const sent = await openWith({ [DISABLE(MEMBER)]: () => answer({ user_id: MEMBER, status: 'disabled' }) })
    await press(MEMBER, 'open-disable')
    expect(writes(sent)).toEqual([])
    await press(MEMBER, 'confirm-disable')
    await waitFor(() => expect(writes(sent)).toEqual([DISABLE(MEMBER)]))
  })

  it('ends everything of a person only after the confirmation, and says how much it was', async () => {
    const sent = await openWith({
      [END_ALL(MEMBER)]: () => answer({ user_id: MEMBER, ended_sessions: 3, ended_pats: 2 }),
    })
    await press(MEMBER, 'open-end-credentials')
    expect(writes(sent)).toEqual([])
    await press(MEMBER, 'confirm-end-credentials')
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain(endedWords({ sessions: 3, pats: 2 })))
    expect(writes(sent)).toEqual([END_ALL(MEMBER)])
    expect(authSession.value.kind).toBe('signed_in')
  })

  it('has nothing to end for a person who is disabled', async () => {
    await openWith()
    expect(action('u-stopped', 'enable')).not.toBeNull()
    expect(action('u-stopped', 'open-end-credentials')).toBeNull()
  })

  it('says what ended when it stopped half way, and lets the Admin go on', async () => {
    await openWith({
      [END_ALL(MEMBER)]: () => answer({ error: 'the log takes no records', ended_sessions: 0, ended_pats: 2 }, 503),
    })
    await press(MEMBER, 'open-end-credentials')
    await press(MEMBER, 'confirm-end-credentials')
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('the log takes no records'))
    expect(container.querySelector('[role="alert"]')?.textContent).toContain(endedWords({ sessions: 0, pats: 2 }))
    await waitFor(() => expect(action(MEMBER, 'confirm-end-credentials')?.disabled).toBe(false))
  })

  it('keeps the tab, and says why, when an Admin may not disable themselves', async () => {
    await openWith({ ...SIGNED_IN, [DISABLE(ME)]: () => answer({ error: 'no active Admin would be left' }, 409) })
    await press(ME, 'open-disable')
    await press(ME, 'confirm-disable')
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('no active Admin would be left'))
    await waitFor(() => expect(action(ME, 'confirm-disable')?.disabled).toBe(false))
    expect(authSession.value.kind).toBe('signed_in')
  })

  const expectSignedOut = async () => {
    await waitFor(() => expect(container.querySelector('[data-testid="account-members-tab"]')).toBeNull())
    expect(authSession.value.kind).not.toBe('signed_in')
  }

  it.each([
    ['ends everything of their own', 'end-credentials', END_ALL(ME), { user_id: ME, ended_sessions: 1, ended_pats: 0 }],
    ['disables themselves', 'disable', DISABLE(ME), { user_id: ME, status: 'disabled' }],
  ])('does not go on as signed in after an Admin %s', async (_what, name, request, body) => {
    await openWith({ ...SIGNED_OUT, [request]: () => answer(body) })
    await press(ME, `open-${name}`)
    await press(ME, `confirm-${name}`)
    await expectSignedOut()
  })

  it('does not go on as signed in when the answer comes after the Admin left the tab', async () => {
    let arrive!: (res: Response) => void
    await openWith({ ...SIGNED_OUT, [END_ALL(ME)]: () => new Promise((resolve) => { arrive = resolve }) })
    await press(ME, 'open-end-credentials')
    await press(ME, 'confirm-end-credentials')
    await act(async () => { render(null, { container }) })
    await act(async () => { arrive(answer({ user_id: ME, ended_sessions: 1, ended_pats: 0 })) })
    await waitFor(() => expect(authSession.value.kind).not.toBe('signed_in'))
  })

  // An end that stopped half way may have ended the session of this browser first. A person whose own stop was not
  // recorded is blocked until it is.
  it.each([
    ['ending everything', 'end-credentials', END_ALL(ME), { ended_sessions: 1, ended_pats: 0 }],
    ['disabling', 'disable', DISABLE(ME), {}],
  ])('says that %s failed, also when the session of this browser is gone', async (_what, name, request, ended) => {
    await openWith({ ...SIGNED_OUT, [request]: () => answer({ error: 'the log takes no records', ...ended }, 503) })
    await press(ME, `open-${name}`)
    await press(ME, `confirm-${name}`)
    await expectSignedOut()
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('the log takes no records'))
  })

  it('warns that disabling or deleting own account also signs out this browser', async () => {
    await openWith()
    await press(ME, 'open-disable')
    expect(container.querySelector(`[data-member-id="${ME}"]`)?.textContent).toContain('이 브라우저에서도 로그아웃됩니다.')
    await press(ME, 'open-delete')
    expect(container.querySelector(`[data-member-id="${ME}"] [data-testid="delete-member-confirm"]`)?.textContent)
      .toContain('이 브라우저에서도 로그아웃됩니다.')
    await press(MEMBER, 'open-disable')
    expect(container.querySelector(`[data-member-id="${MEMBER}"]`)?.textContent).not.toContain('이 브라우저에서도 로그아웃됩니다.')
    await press(MEMBER, 'open-delete')
    expect(container.querySelector(`[data-member-id="${MEMBER}"] [data-testid="delete-member-confirm"]`)?.textContent)
      .not.toContain('이 브라우저에서도 로그아웃됩니다.')
  })

  it('warns that taking an Admin down ends their sign-ins only when the cause does that', async () => {
    await openWith()
    await press(ME, 'open-revoke-admin')
    const cause = container.querySelector<HTMLSelectElement>('[data-testid="revoke-admin-form"] select')!
    const warning = () => container.querySelector('[data-testid="revoke-admin-ends-credentials"]')
    await act(async () => { fireEvent.change(cause, { target: { value: 'operational' } }) })
    expect(warning()).toBeNull()
    await act(async () => { fireEvent.change(cause, { target: { value: 'security_incident' } }) })
    expect(warning()).not.toBeNull()
  })
})
