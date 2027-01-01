// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { answer, answering, NO_CONTENT, RECORDED_SINCE_MS, wireCredentials, wirePerson, wireSession, writes } from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { wireAccess, wireMember, wireMembers, wirePermissionSet, wirePermissionSets } from './members.test-fixture'
import { endedWords, formatUtcTime, HELD_WORDS, THIS_BROWSER_ENDS_WORDS } from './words'

const ME = 'u-admin'
const MEMBER = 'u-member'
const END_ALL = (id: string) => `POST /api/v1/auth/members/${id}/end-credentials`
const DISABLE = (id: string) => `POST /api/v1/auth/members/${id}/disable`
const DELETE = (id: string) => `DELETE /api/v1/auth/members/${id}`
const ACCESS = (id: string) => `GET /api/v1/auth/members/${id}/access`
const ATTACH = (id: string) => `POST /api/v1/auth/members/${id}/permission-set`
const DETACH = (id: string) => `DELETE /api/v1/auth/members/${id}/permission-set`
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

describe('Account → 구성원', () => {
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
    bumpSessionEpoch()
    container.remove()
    vi.restoreAllMocks()
  })

  const action = (id: string, name: string) =>
    container.querySelector<HTMLButtonElement>(`[data-member-id="${id}"] [data-action="${name}"]`)
  const press = (id: string, name: string) => act(async () => { fireEvent.click(action(id, name)!) })

  async function openWith(answers: Parameters<typeof answering>[0] = {}) {
    const sent = answering({
      'GET /api/v1/auth/members': () => answer(wireMembers(
        wireMember(ME, { role: 'admin' }),
        wireMember(MEMBER),
        wireMember('u-stopped', { status: 'disabled' }),
      )),
      'GET /api/v1/auth/permission-sets': () => answer(wirePermissionSets()),
      [ACCESS(ME)]: () => answer(wireAccess()),
      [ACCESS(MEMBER)]: () => answer(wireAccess()),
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

  it.each([
    ['another member', () => answer({ user_id: ME, status: 'disabled' })],
    ['the old status', () => answer({ user_id: MEMBER, status: 'active' })],
    ['a conflicting error', () => answer({ user_id: MEMBER, status: 'disabled', error: 'failed' })],
    ['an interim answer', () => answer({ user_id: MEMBER, status: 'disabled' }, 202)],
    ['a lost answer', async () => { throw new Error('connection closed') }],
  ] as const)('rechecks a disable with %s and sends it only once', async (_what, respond) => {
    let disabled = false
    const sent = await openWith({
      'GET /api/v1/auth/members': () => answer(wireMembers(wireMember(MEMBER, { status: disabled ? 'disabled' : 'active' }))),
      [DISABLE(MEMBER)]: () => { disabled = true; return respond() },
    })
    await press(MEMBER, 'open-disable')
    const submit = action(MEMBER, 'confirm-disable')!
    await act(async () => { fireEvent.click(submit); fireEvent.click(submit) })
    await waitFor(() => expect(action(MEMBER, 'enable')).not.toBeNull())
    expect(writes(sent)).toEqual([DISABLE(MEMBER)])
    expect(shellToasts.value.at(-1)).toMatchObject({ tone: 'warning' })
    expect(shellToasts.value.some(toast => toast.tone === 'success')).toBe(false)
  })

  it('distinguishes ending a different member’s credentials from a measured count of zero', async () => {
    const sent = await openWith({
      [END_ALL(MEMBER)]: () => answer({ user_id: ME, ended_sessions: 0, ended_pats: 0 }),
    })
    await press(MEMBER, 'open-end-credentials')
    await press(MEMBER, 'confirm-end-credentials')
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('warning'))
    expect(writes(sent)).toEqual([END_ALL(MEMBER)])
    expect(action(MEMBER, 'confirm-end-credentials')).toBeNull()
  })

  it('keeps an unknown credential end locked through failed and interim reads', async () => {
    let sentEnd = false, membersReady = false, credentialsReady = false
    const current = wireCredentials({
      people: [wirePerson(MEMBER)],
      sessions: [wireSession('after-the-request', { user_id: MEMBER })],
    })
    const sent = await openWith({
      'GET /api/v1/auth/members': () => sentEnd && !membersReady
        ? answer({ error: 'members unavailable' }, 503)
        : answer(wireMembers(wireMember(MEMBER), wireMember(ME, { role: 'admin' }))),
      'GET /api/v1/auth/credentials': () => answer(current, credentialsReady ? 200 : 202),
      [END_ALL(MEMBER)]: () => { sentEnd = true; throw new Error('response lost') },
    })
    const refresh = () => act(async () => {
      fireEvent.click(container.querySelector('[data-testid="account-members-tab"] .refresh-btn')!)
    })
    await press(MEMBER, 'open-end-credentials')
    await press(MEMBER, 'confirm-end-credentials')
    await waitFor(() => expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(true))
    expect(action(ME, 'open-end-credentials')?.disabled).toBe(false)
    await press(MEMBER, 'open-end-credentials')
    expect(action(MEMBER, 'confirm-end-credentials')).toBeNull()
    membersReady = true
    await refresh()
    await waitFor(() => expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(true))
    credentialsReady = true
    await refresh()
    await waitFor(() => expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(false))
    expect(shellToasts.value.at(-1)).toMatchObject({ tone: 'info', message: expect.stringContaining('로그인 1개') })
    expect(action(MEMBER, 'confirm-end-credentials')).toBeNull()
    expect(writes(sent)).toEqual([END_ALL(MEMBER)])
  })

  it.each(['before', 'after'] as const)('preserves the per-member lock on leaving %s an uncertain answer', async when => {
    let arrive!: (reply: Response) => void
    const reply = new Promise<Response>(resolve => { arrive = resolve })
    let reads = 0
    const sent = await openWith({
      'GET /api/v1/auth/pats': () => answer({ recorded_since_ms: RECORDED_SINCE_MS, pats: [] }),
      'GET /api/v1/auth/credentials': () => { reads++; return answer({ error: 'not ready' }, 503) },
      [END_ALL(MEMBER)]: () => reply,
    })
    const visit = async (subroute: 'members' | 'pats') => {
      await act(async () => {
        render(routed(AccountWorkspace, { subroute, onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
      })
      if (subroute === 'pats') expect(container.querySelector('[data-testid="account-members-tab"]')).toBeNull()
      else await waitFor(() => expect(action(MEMBER, 'open-end-credentials')).not.toBeNull())
    }
    const fail = () => act(async () => { arrive(answer(null, 202)) })
    await press(MEMBER, 'open-end-credentials')
    await press(MEMBER, 'confirm-end-credentials')
    if (when === 'after') {
      await fail()
      await waitFor(() => expect(reads).toBe(1))
    }
    await visit('pats')
    await visit('members')
    expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(true)
    if (when === 'before') await fail()
    await waitFor(() => expect(reads).toBe(when === 'before' ? 1 : 2))
    await waitFor(() => expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(true))
    expect(action(ME, 'open-disable')?.disabled).toBe(false)
    await press(MEMBER, 'open-end-credentials')
    expect(action(MEMBER, 'confirm-end-credentials')).toBeNull()
    expect(writes(sent)).toEqual([END_ALL(MEMBER)])
    // Even the same account in another session starts fresh.
    await visit('pats')
    await act(async () => { bumpSessionEpoch() })
    const prior = reads
    await visit('members')
    expect(action(MEMBER, 'open-end-credentials')?.disabled).toBe(false)
    expect(reads).toBe(prior)
  })

  it('does not report a grant on a member role or a deletion on 200', async () => {
    const sent = await openWith({
      [`POST /api/v1/auth/members/${MEMBER}/grant-admin`]: () => answer({ user_id: MEMBER, role: 'member' }),
      [DELETE(MEMBER)]: () => answer(null),
    })
    for (const step of ['grant-admin', 'delete']) {
      await press(MEMBER, 'open-' + step)
      await press(MEMBER, 'confirm-' + step)
      await waitFor(() => expect(action(MEMBER, 'open-' + step)?.disabled).toBe(false))
    }
    expect(writes(sent)).toEqual([`POST /api/v1/auth/members/${MEMBER}/grant-admin`, DELETE(MEMBER)])
    expect(shellToasts.value.map(toast => toast.tone)).toEqual(['warning', 'warning'])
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

  const pickCause = (cause: string) => act(async () => {
    fireEvent.change(container.querySelector('[data-testid="revoke-admin-form"] select')!, { target: { value: cause } })
  })

  it('warns that taking an Admin down ends their sign-ins only when the cause does that', async () => {
    await openWith()
    await press(ME, 'open-revoke-admin')
    const warning = () => container.querySelector('[data-testid="revoke-admin-ends-credentials"]')
    await pickCause('operational')
    expect(warning()).toBeNull()
    await pickCause('security_incident')
    expect(warning()).not.toBeNull()
  })

  /** What the server answers when `rows` are its people and `sets` its permission sets. */
  const having = (rows: readonly ReturnType<typeof wireMember>[], ...sets: readonly ReturnType<typeof wirePermissionSet>[]) => ({
    'GET /api/v1/auth/members': () => answer(wireMembers(wireMember(ME, { role: 'admin' }), ...rows)),
    'GET /api/v1/auth/permission-sets': () => answer(wirePermissionSets(...sets)),
  })
  const row = (id: string) => container.querySelector(`[data-member-id="${id}"]`)!

  it('says that this browser is signed out too only before an Admin stops their own account', async () => {
    await openWith()
    for (const question of ['open-disable', 'open-end-credentials', 'open-delete']) {
      for (const [id, own] of [[ME, true], [MEMBER, false]] as const) {
        await press(id, question)
        expect(row(id).textContent?.includes(THIS_BROWSER_ENDS_WORDS), `${question} ${id}`).toBe(own)
      }
    }
  })

  it('says who let a person in, and when they were last there', async () => {
    const used = RECORDED_SINCE_MS + 60_000
    await openWith(having([
      wireMember(MEMBER, { let_in_by: 'u-inviter', last_used_at_ms: used }),
      wireMember('u-founder', { let_in_by: null, last_used_at_ms: null }),
    ]))
    const joined = (id: string) => row(id).querySelector('[data-testid="member-joined"]')!
    const lastUse = (id: string) => row(id).querySelector('[data-testid="member-last-use"]')?.textContent
    expect(joined(MEMBER).querySelector('.ap-short-id code')?.getAttribute('title')).toBe('u-inviter')
    expect(joined('u-founder').querySelector('.ap-short-id')).toBeNull()
    expect(lastUse(MEMBER)).toContain(formatUtcTime(used))
    expect(lastUse('u-founder')).toContain(formatUtcTime(RECORDED_SINCE_MS))
  })

  it('requires an explicit first permission set and abandons the choice after an unconfirmed change', async () => {
    const sent = await openWith({
      ...having([wireMember(MEMBER)], wirePermissionSet('ps-first'), wirePermissionSet('ps-picked')),
      [ATTACH(MEMBER)]: () => new Response(null, { status: 202 }),
    })
    const selector = () => row(MEMBER).querySelector<HTMLSelectElement>('[data-action="select-permission-set"]')!
    expect(selector().value).toBe('')
    expect(action(MEMBER, 'attach-permission-set')?.disabled).toBe(true)
    await act(async () => { fireEvent.change(selector(), { target: { value: 'ps-picked' } }) })
    await press(MEMBER, 'attach-permission-set')
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('warning'))
    expect(writes(sent)).toEqual([ATTACH(MEMBER)])
    expect(sent.find(({ route }) => route === ATTACH(MEMBER))?.body).toBe('{"permission_set_id":"ps-picked"}')
    await waitFor(() => expect(selector().value).toBe(''))
    expect(action(MEMBER, 'attach-permission-set')?.disabled).toBe(true)
  })

  it('does not confirm a revocation under a different cause', async () => {
    const revoke = `POST /api/v1/auth/members/${MEMBER}/revoke-admin`
    const sent = await openWith({
      ...having([wireMember(MEMBER, { role: 'admin' })]),
      [revoke]: () => answer({ user_id: MEMBER, role: 'member', cause: 'operational' }),
    })
    await press(MEMBER, 'open-revoke-admin')
    await pickCause('security_incident')
    await act(async () => { fireEvent.submit(container.querySelector('[data-testid="revoke-admin-form"]')!) })
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('warning'))
    expect(writes(sent)).toEqual([revoke])
  })

  it('replaces the set of a person in one request', async () => {
    const sent = await openWith({
      ...having([wireMember(MEMBER)], wirePermissionSet('ps-held', { holders: [MEMBER] }), wirePermissionSet('ps-other')),
      [ATTACH(MEMBER)]: () => new Response(null, { status: NO_CONTENT }),
    })
    const picker = row(MEMBER).querySelector<HTMLSelectElement>('[data-action="select-permission-set"]')!
    expect(picker.value).toBe('ps-held')
    expect(action(MEMBER, 'attach-permission-set')?.disabled).toBe(true)
    await act(async () => { fireEvent.change(picker, { target: { value: 'ps-other' } }) })
    await press(MEMBER, 'attach-permission-set')
    await waitFor(() => expect(writes(sent)).toEqual([ATTACH(MEMBER)]))
    expect(sent.find(({ route }) => route === ATTACH(MEMBER))?.body).toBe('{"permission_set_id":"ps-other"}')
  })

  // Without their set a person has every permission of the role again.
  it('takes a set off only after the confirmation', async () => {
    const sent = await openWith({
      ...having([wireMember(MEMBER)], wirePermissionSet('ps-held', { holders: [MEMBER] })),
      [DETACH(MEMBER)]: () => new Response(null, { status: NO_CONTENT }),
    })
    await press(MEMBER, 'open-detach-permission-set')
    expect(writes(sent)).toEqual([])
    await press(MEMBER, 'confirm-detach-permission-set')
    await waitFor(() => expect(writes(sent)).toEqual([DETACH(MEMBER)]))
  })

  // The two blocks below end only when the server takes the same change again. Nothing else offers it.
  it('writes a set again that did not reach the record, also for somebody who holds it', async () => {
    const sent = await openWith({
      ...having([wireMember(MEMBER, { held: ['policy_revoke'] })], wirePermissionSet('ps-held', { holders: [MEMBER] })),
      [ATTACH(MEMBER)]: () => new Response(null, { status: NO_CONTENT }),
    })
    expect(row(MEMBER).querySelector('[data-held="policy_revoke"]')?.textContent).toContain(HELD_WORDS.policy_revoke)
    await press(MEMBER, 'attach-permission-set')
    await waitFor(() => expect(writes(sent)).toEqual([ATTACH(MEMBER)]))
    expect(sent.find(({ route }) => route === ATTACH(MEMBER))?.body).toBe('{"permission_set_id":"ps-held"}')
  })

  it('takes somebody down again who is held by a revocation and is no Admin', async () => {
    const revoke = `POST /api/v1/auth/members/${MEMBER}/revoke-admin`
    const sent = await openWith({
      ...having([wireMember(MEMBER, { held: ['revoke'] }), wireMember('u-plain')]),
      [revoke]: () => answer({ user_id: MEMBER, role: 'member', cause: 'operational' }),
    })
    expect(action('u-plain', 'open-revoke-admin')).toBeNull()
    await press(MEMBER, 'open-revoke-admin')
    await pickCause('operational')
    await act(async () => { fireEvent.submit(container.querySelector('[data-testid="revoke-admin-form"]')!) })
    await waitFor(() => expect(writes(sent)).toEqual([revoke]))
  })

  describe('what an end takes along and what it leaves', () => {
    const shown = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)?.textContent
    /** Opens the confirmation and gives back what it lists. */
    const lists = async (open: 'open-disable' | 'open-delete', id = MEMBER) => {
      await press(id, open)
      await waitFor(() => expect(shown('member-leaving-ends')).toBeDefined())
      return { ends: shown('member-leaving-ends')!, stays: shown('member-leaving-stays')! }
    }
    const numbers = (text: string) => (text.match(/\d+/g) ?? []).map(Number).sort((left, right) => left - right)
    /** Everything a person can have, each in a number of its own. */
    const HAS_EVERYTHING = wireAccess({
      runtimes: [{
        runtime_id: 'rt-1',
        provider_account_id: 'pa-0',
        effects: ['invoke_model'],
        lent_to: ['g-1', 'g-2'].map((id) => ({ grant_id: id, user_id: 'u-friend', effects: ['invoke_model'], expires_at_ms: null })),
      }],
      open_pats: 3,
      slack_accounts: 4,
      slack_guests: [{ keeper: 'keeper-of-the-person', guests: 5 }],
      open_invitations: 6,
      open_registrations: 7,
      patches: Array.from({ length: 8 }, (_, i) => `patch-${i}`),
      // Nine of ten: the last one is on its way out already.
      provider_accounts: Array.from({ length: 10 }, (_, i) => (
        { provider_account_id: `pa-${i}`, kind: 'key', integration_id: 'int-1', removal: i === 9 ? 'begun' : null }
      )),
      keepers: [{ engine_name: 'keeper-of-the-person', runtime_id: 'rt-1' }],
    })
    const ENDS = [2, 3, 4, 5, 6]
    const STAYS = [1, 7, 8, 9]

    it.each([
      ['disable', DISABLE(MEMBER), 'open-disable', 'confirm-disable'],
      ['delete', DELETE(MEMBER), 'open-delete', 'confirm-delete'],
    ] as const)('is on the screen before a %s', async (_what, request, open, confirm) => {
      const sent = await openWith({
        [ACCESS(MEMBER)]: () => answer(HAS_EVERYTHING),
        [request]: () => request === DELETE(MEMBER) ? new Response(null, { status: NO_CONTENT }) : answer({ user_id: MEMBER, status: 'disabled' }),
      })
      const { ends, stays } = await lists(open)
      expect(numbers(ends)).toEqual(ENDS)
      expect(numbers(stays)).toEqual(STAYS)
      expect(stays).toContain('keeper-of-the-person')
      expect(writes(sent)).toEqual([])
      await press(MEMBER, confirm)
      await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('success'))
      expect(writes(sent)).toEqual([request])
    })

    // The guests, the loans and the Slack accounts of a disabled person come back when the person does.
    it('does not call an end what only waits while a person is disabled', async () => {
      await openWith({ [ACCESS(MEMBER)]: () => answer(HAS_EVERYTHING) })
      const { ends: disabled } = await lists('open-disable')
      const { ends: deleted } = await lists('open-delete')
      expect(disabled).not.toBe(deleted)
    })

    // The server counts no Slack account and no guest for a person who does not act, and a deletion ends theirs for good.
    it('does not say that deleting a disabled person ends nothing', async () => {
      await openWith({
        [ACCESS('u-stopped')]: () => answer(wireAccess({ user_id: 'u-stopped', status: 'disabled', acts: false })),
      })
      const { ends, stays: nothing } = await lists('open-delete', 'u-stopped')
      expect(ends).not.toBe(nothing)
    })

    it('does not stand in the way of the end when it cannot be read, and says so', async () => {
      const sent = await openWith({
        [ACCESS(MEMBER)]: () => answer({ error: 'the zone is uncertain' }, 503),
        [DISABLE(MEMBER)]: () => answer({ user_id: MEMBER, status: 'disabled' }),
      })
      await press(MEMBER, 'open-disable')
      await waitFor(() => expect(shown('member-leaving')).toContain('the zone is uncertain'))
      expect(shown('member-leaving-stays')).toBeUndefined()
      await press(MEMBER, 'confirm-disable')
      await waitFor(() => expect(writes(sent)).toEqual([DISABLE(MEMBER)]))
    })

    it('does not count patches the server could not read as none', async () => {
      let patches: readonly string[] | null = null
      await openWith({ [ACCESS(MEMBER)]: () => answer(wireAccess({ patches })) })
      const { stays: unread } = await lists('open-disable')
      patches = []
      const { stays: none } = await lists('open-delete')
      expect(unread).not.toBe(none)
    })
  })
})
