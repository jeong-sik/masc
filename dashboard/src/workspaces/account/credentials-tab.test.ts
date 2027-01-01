// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests, type AuthSession } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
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
  wirePerson,
  wirePlayerCredential,
  wireServiceCredential,
  wireSession,
  wireSlackGuest,
  wireSlackGuestCount,
  writes,
} from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { formatIdentity } from './wire'
import { formatUtcTime, standingStatusWords } from './words'

const MEMBER = { provider: 'google', sub: 'the-member' } as const
const PEOPLE = [wirePerson('u-admin', { role: 'admin' }), wirePerson('u-member', { identity: MEMBER })]
const HERE = wireSession('s-here', { user_id: 'u-admin', current: true })
const PROGRAM = 'the program that used it last'
const SESSION = wireSession('s-1', { user_id: 'u-member', client: PROGRAM })
const TOKEN_NAME = 'on the laptop'
const PAT = wirePat('p-1', { user_id: 'u-member', name: TOKEN_NAME })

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
  const question = () => container.querySelector('[data-testid="confirm-end"]')
  const confirmButton = () => container.querySelector<HTMLButtonElement>('[data-action="confirm-end"]')
  const cancelButton = () => container.querySelector<HTMLButtonElement>('[data-action="cancel-end"]')

  /** The server holds `left`, and each answer to a list shows what it holds then. */
  async function openWith(
    left: { now: Readonly<Record<string, unknown>> },
    answers: Readonly<Record<string, () => Response>> = {},
  ) {
    const sent = answering({
      'GET /api/v1/auth/credentials': () => answer(wireCredentials({ people: PEOPLE, ...left.now })),
      ...answers,
    })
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

  it('ends a session of somebody only after the confirmation, and reads the list again', async () => {
    const left = { now: { sessions: [HERE, SESSION] } }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/sessions/s-1': () => {
        left.now = { sessions: [HERE] }
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(endButton('data-session-id', 's-1'))
    expect(writes(sent)).toEqual([])
    await press(confirmButton())
    await waitFor(() => expect(person('u-member')).toBeNull())
    expect(person('u-admin')).not.toBeNull()
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/sessions/s-1'])
    expect(shellToasts.value.at(-1)?.message).toContain(formatIdentity(MEMBER))
  })

  it('ends nothing when the question is refused', async () => {
    const sent = await openWith({ now: { pats: [PAT] } })
    await press(endButton('data-pat-id', 'p-1'))
    await press(cancelButton())
    expect(question()).toBeNull()
    expect(endButton('data-pat-id', 'p-1')).not.toBeNull()
    expect(writes(sent)).toEqual([])
  })

  it('ends a token of somebody only after the confirmation, and reads the list again', async () => {
    const left = { now: { sessions: [HERE], pats: [PAT] } as Readonly<Record<string, unknown>> }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/pats/p-1': () => {
        left.now = { sessions: [HERE] }
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(endButton('data-pat-id', 'p-1'))
    expect(writes(sent)).toEqual([])
    await press(confirmButton())
    await waitFor(() => expect(person('u-member')).toBeNull())
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/pats/p-1'])
  })

  it('says whose each one is, and asks about that one of that person', async () => {
    await openWith({ now: { sessions: [HERE, SESSION], pats: [PAT] } })
    const member = formatIdentity(MEMBER)
    expect(person('u-member')?.textContent).toContain(member)
    expect(person('u-admin')?.textContent).not.toContain(member)
    await press(endButton('data-pat-id', 'p-1'))
    expect(question()?.textContent).toContain(member)
    expect(question()?.textContent).toContain(TOKEN_NAME)
    // Another row asks in place of it.
    await press(endButton('data-session-id', 's-1'))
    expect(container.querySelectorAll('[data-testid="confirm-end"]')).toHaveLength(1)
    expect(question()?.textContent).toContain(member)
    expect(question()?.textContent).toContain(PROGRAM)
    expect(question()?.textContent).not.toContain(TOKEN_NAME)
  })

  it('scopes role="alert" on the inline confirm warning text without wrapping confirm or cancel buttons', async () => {
    await openWith({ now: { pats: [PAT] } })
    await press(endButton('data-pat-id', 'p-1'))
    const panel = question()!
    expect(panel.getAttribute('role')).toBeNull()
    const alertEl = panel.querySelector('[role="alert"]')
    expect(alertEl?.tagName).toBe('SPAN')
    expect(alertEl?.textContent).toContain(TOKEN_NAME)
    const confirmBtn = panel.querySelector('[data-action="confirm-end"]')!
    const cancelBtn = panel.querySelector('[data-action="cancel-end"]')!
    expect(confirmBtn.closest('[role="alert"]')).toBeNull()
    expect(cancelBtn.closest('[role="alert"]')).toBeNull()
  })

  it('keeps what it has read when it cannot be read again, and says why', async () => {
    await openWith({ now: { pats: [PAT] } })
    answering({ 'GET /api/v1/auth/credentials': () => answer({ error: 'the server is away' }, 503) })
    await press(container.querySelector<HTMLButtonElement>('[data-testid="account-credentials-tab"] .refresh-btn'))
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('the server is away'))
    expect(endButton('data-pat-id', 'p-1')).not.toBeNull()
  })

  it('says that a token was not ended, and keeps its row', async () => {
    await openWith({ now: { pats: [PAT] } }, {
      'DELETE /api/v1/auth/pats/p-1': () => answer({ error: 'the log takes no records' }, 503),
    })
    await press(endButton('data-pat-id', 'p-1'))
    await press(confirmButton())
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('the log takes no records'))
    await waitFor(() => expect(endButton('data-pat-id', 'p-1')?.disabled).toBe(false))
  })

  const GUEST = wireSlackGuest('g-1', { keeper: 'operator-keeper' })
  const END_GUEST = 'DELETE /api/v1/auth/keepers/slack-guests/g-1?keeper=operator-keeper'

  it.each([
    [404, { error: 'no grant' }],
    [409, { error: 'gone', code: 'pat_already_revoked', pat_id: 'g-1' }],
    [202, null],
  ] as const)('does not present a missing or unconfirmed Slack guest as ended (%i)', async (status, body) => {
    const left = { now: { slack_guests: [GUEST] } }
    const sent = await openWith(left, {
      [END_GUEST]: () => {
        left.now = { slack_guests: [GUEST, wireSlackGuest('g-2')] }
        return answer(body, status)
      },
    })
    await press(endButton('data-guest-id', 'g-1'))
    await press(confirmButton())
    await waitFor(() => expect(endButton('data-guest-id', 'g-2')).not.toBeNull())
    expect(endButton('data-guest-id', 'g-1')).not.toBeNull()
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([END_GUEST])
  })

  it('ends a Slack guest of an Operator Keeper only after the confirmation, and reads the list again', async () => {
    const left = { now: { slack_guests: [GUEST] } as Readonly<Record<string, unknown>> }
    const sent = await openWith(left, {
      [END_GUEST]: () => {
        left.now = {}
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(endButton('data-guest-id', 'g-1'))
    expect(writes(sent)).toEqual([])
    expect(container.textContent).toContain('멘션 허용 목록')
    await press(confirmButton())
    await waitFor(() => expect(container.querySelector('[data-guest-id="g-1"]')).toBeNull())
    expect(writes(sent)).toEqual([END_GUEST])
  })

  // The guest that was asked for is gone, so the list is another one, and the same person may still stand in it.
  it('reads the list again, and says so, when another grant of the same guest did not end', async () => {
    const left = { now: { slack_guests: [GUEST, wireSlackGuest('g-older', { keeper: 'operator-keeper' })] } }
    await openWith(left, {
      [END_GUEST]: () => {
        left.now = { slack_guests: left.now.slack_guests.slice(1) }
        return answer({ error: 'the log takes no records', code: 'slack_guest_older_grants_left' }, 503)
      },
    })
    await press(endButton('data-guest-id', 'g-1'))
    await press(confirmButton())
    await waitFor(() => expect(container.querySelector('[data-guest-id="g-1"]')).toBeNull())
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(endButton('data-guest-id', 'g-older')).not.toBeNull()
  })

  it('shows this browser, Service credentials, players and the guests of a person\'s Keeper without an action', async () => {
    await openWith({
      now: {
        sessions: [HERE],
        service_credentials: [wireServiceCredential('c-service')],
        player_credentials: [wirePlayerCredential('c-player')],
        slack_guests: [wireSlackGuestCount('keeper-of-a-person', 'u-member', 2)],
      },
    })
    for (const row of [
      '[data-session-id="s-here"]',
      '[data-credential-id="c-service"]',
      '[data-credential-id="c-player"]',
      '[data-guests-of="keeper-of-a-person"]',
    ]) {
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
        slack_guests: [{ ...GUEST, ...pending }],
      },
    })
    const row = (id: string) =>
      container.querySelector(`[data-session-id="${id}"], [data-credential-id="${id}"], [data-guest-id="${id}"]`)
    const mark = standingStatusWords('revocation_pending')!
    for (const id of ['s-1', 'c-service', 'c-player', 'g-1']) expect(row(id)?.textContent).toContain(mark)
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
