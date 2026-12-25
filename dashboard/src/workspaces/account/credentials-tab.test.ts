// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests, type AuthSession } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import {
  answer,
  answering,
  NO_CONTENT,
  RECORDED_SINCE_MS,
  UNUSED,
  wireCredentials,
  wirePat,
  wirePlayerCredential,
  wireServiceCredential,
  wireSession,
  writes,
} from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { formatUtcTime, standingStatusWords } from './words'

const HERE = wireSession('s-here', { user_id: 'u-admin', current: true })
const SESSION = wireSession('s-1', { user_id: 'u-member' })
const PAT = wirePat('p-1', { user_id: 'u-member' })

describe('Account → 로그인과 토큰 (CredentialsTab)', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ accountId: 'u-admin', role: 'admin' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  const mount = () => act(async () => {
    render(routed(AccountWorkspace, { subroute: 'credentials', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
  })
  const person = (id: string) => container.querySelector(`[data-person-id="${id}"]`)
  const endButton = (attribute: string, id: string) =>
    container.querySelector<HTMLButtonElement>(`[${attribute}="${id}"] [data-action="end"]`)
  const press = (button: HTMLButtonElement | null) => act(async () => { fireEvent.click(button!) })

  /** The server holds `left`, and each answer to a list shows what it holds then. */
  async function openWith(
    left: { now: Readonly<Record<string, unknown>> },
    answers: Readonly<Record<string, () => Response>> = {},
  ) {
    const sent = answering({ 'GET /api/v1/auth/credentials': () => answer(wireCredentials(left.now)), ...answers })
    await mount()
    await waitFor(() => expect(container.querySelector('[data-testid="account-service-credentials"]')).not.toBeNull())
    return sent
  }

  it.each<[string, () => AuthSession]>([
    ['Worker', () => makeSignedInSession({ role: 'worker' })],
    ['Player', makePlayerSession],
  ])('is locked for a %s before any read', async (_role, session) => {
    authSession.value = session()
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
    await mount()
    expect(container.querySelector('[data-testid="account-admin-locked"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="account-credentials-tab"]')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('ends a session of somebody and reads the list again', async () => {
    const left = { now: { sessions: [HERE, SESSION] } }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/sessions/s-1': () => {
        left.now = { sessions: [HERE] }
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(endButton('data-session-id', 's-1'))
    await waitFor(() => expect(person('u-member')).toBeNull())
    expect(person('u-admin')).not.toBeNull()
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/sessions/s-1'])
  })

  it('ends a token of somebody and reads the list again', async () => {
    const left = { now: { sessions: [HERE], pats: [PAT] } as Readonly<Record<string, unknown>> }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/pats/p-1': () => {
        left.now = { sessions: [HERE] }
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(endButton('data-pat-id', 'p-1'))
    await waitFor(() => expect(person('u-member')).toBeNull())
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/pats/p-1'])
  })

  it('says that a token was not ended, and keeps its row', async () => {
    await openWith({ now: { pats: [PAT] } }, {
      'DELETE /api/v1/auth/pats/p-1': () => answer({ error: 'the log takes no records' }, 503),
    })
    await press(endButton('data-pat-id', 'p-1'))
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('the log takes no records'))
    await waitFor(() => expect(endButton('data-pat-id', 'p-1')?.disabled).toBe(false))
  })

  it('shows this browser, Service credentials and players without an action', async () => {
    await openWith({
      now: {
        sessions: [HERE],
        service_credentials: [wireServiceCredential('c-service')],
        player_credentials: [wirePlayerCredential('c-player')],
      },
    })
    for (const row of ['[data-session-id="s-here"]', '[data-credential-id="c-service"]', '[data-credential-id="c-player"]']) {
      expect(container.querySelector(row)).not.toBeNull()
      expect(container.querySelector(`${row} [data-action]`)).toBeNull()
    }
  })

  it('marks what does not act any more because the server gave up its end', async () => {
    const pending = { status: 'revocation_pending' }
    await openWith({
      now: {
        sessions: [{ ...SESSION, ...pending }],
        service_credentials: [wireServiceCredential('c-service', pending), wireServiceCredential('c-open')],
        player_credentials: [wirePlayerCredential('c-player', pending)],
      },
    })
    const row = (id: string) => container.querySelector(`[data-session-id="${id}"], [data-credential-id="${id}"]`)
    const mark = standingStatusWords('revocation_pending')!
    for (const id of ['s-1', 'c-service', 'c-player']) expect(row(id)?.textContent).toContain(mark)
    expect(row('c-open')?.textContent).not.toContain(mark)
  })

  it('says since when each unused credential was not used', async () => {
    await openWith({
      now: {
        sessions: [{ ...SESSION, ...UNUSED }],
        pats: [{ ...PAT, ...UNUSED }],
        service_credentials: [wireServiceCredential('c-service', UNUSED)],
        player_credentials: [wirePlayerCredential('c-player', UNUSED)],
      },
    })
    const rows = [...container.querySelectorAll('[data-session-id], [data-pat-id], [data-credential-id]')]
    expect(rows).toHaveLength(4)
    for (const row of rows) expect(row.textContent).toContain(formatUtcTime(RECORDED_SINCE_MS))
  })
})
