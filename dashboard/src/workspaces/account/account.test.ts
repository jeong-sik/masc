// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { render, act, fireEvent, waitFor, within } from '@testing-library/react'
import { observerHeaders } from '../../../fixtures/observer/headers'
import {
  activeWorkspaceId,
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  sessionEpoch,
  workspaceTargets,
} from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts, viewportWidth } from '../../shell/shell-state'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { answer, answering } from './credentials.test-fixture'
import * as identifiers from '../../lib/uuid'
import { AllowlistTab } from './allowlist-tab'
import { AccountWorkspace } from './index'
import { PersonalKeyForm } from './personal-key-form'
import { wireMember, wireMembers, wirePermissionSet, wirePermissionSets } from './members.test-fixture'
import {
  decodeAllowlist,
  decodeInvitesList,
  decodeMembersList,
  decodePatsList,
  decodeWhoami,
  formatIdentity,
  formatIdentityProviderName,
  grantAdminMember,
  registerAllowlist,
  revokeAdminMember,
} from './wire'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

describe('Unified /account wire parsers & workspace surface', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    viewportWidth.value = 1280
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('decodes PATs, Members (including local_operator), Invites, Allowlist (OAuth-only) and enforces strict closed-sum revoke-admin cause', async () => {
    const { pats } = decodePatsList({
      recorded_since_ms: 1_700_000_000_000,
      pats: [{
        pat_id: 'pat-1',
        name: 'laptop',
        scope: { runtimes: 'all', channels: ['direct'], allowed_effects: ['read_state'] },
        issued_at_ms: 1_700_000_000_000,
        expires_at_ms: null,
        status: 'open',
        last_used_at_ms: null,
        client: null,
      }],
    })
    expect(pats).toHaveLength(1)
    expect(pats[0]?.id).toBe('pat-1')

    const { members } = decodeMembersList(wireMembers(
      wireMember('u-1', { identity: { provider: 'github', user_id: 42 }, role: 'admin' }),
      wireMember('local-operator', { identity: { provider: 'local_operator' }, role: 'admin' }),
    ))
    expect(members[0]?.identity).toEqual({ provider: 'github', userId: 42 })
    expect(members[1]?.identity).toEqual({ provider: 'local_operator' })
    expect(formatIdentity({ provider: 'local_operator' })).toBe('Local Operator')

    expect(decodeWhoami({ principal: { kind: 'human', id: 'u-player' }, role: 'player' })).toMatchObject({
      id: 'u-player',
      role: 'player',
    })

    const invites = decodeInvitesList({
      invites: [{
        invite_id: 'inv-1',
        role: 'member',
        permission_set: null,
        issuer: { kind: 'local_operator' },
        expires_at_ms: 1_800_000_000_000,
        status: 'open',
      }],
    })
    expect(invites[0]?.status).toEqual({ kind: 'open' })

    const allowlist = decodeAllowlist({
      registrations: [
        {
          registration_id: 'reg-1',
          identity: { provider: 'google', sub: '10987654321' },
          permission_set: null,
          registrar: 'u-1',
          status: 'open',
        },
      ],
    })
    expect(allowlist).toHaveLength(1)
    expect(allowlist[0]?.identity).toEqual({ provider: 'google', sub: '10987654321' })
    expect(() => registerAllowlist({ provider: 'local_operator' } as never, null)).toThrow(/Unsupported allowlist provider/)

    // Strict closed-sum cause validation on revokeAdminMember
    expect(() => revokeAdminMember('u-1', 'arbitrary' as never)).toThrow(/Invalid revoke-admin cause/)

    authSession.value = makeSignedInSession({
      accountId: 'u-admin',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-xyz',
      authMethods: AUTH_METHODS,
    })
    const fetchMock = vi.fn<typeof fetch>(async () =>
      jsonResp({ user_id: 'u-2', role: 'member', cause: 'security_incident' }),
    )
    const res = await revokeAdminMember('u-2', 'security_incident', fetchMock)
    expect(res.ok).toBe(true)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(url).toBe('/api/v1/auth/members/u-2/revoke-admin')
    expect(init?.method).toBe('POST')
    expect(init?.body).toBe(JSON.stringify({ cause: 'security_incident' }))
    expect((init?.headers as Record<string, string>)['x-masc-csrf-token']).toBe('csrf-xyz')

    const grantMock = vi.fn<typeof fetch>(async () => jsonResp({ user_id: 'u-3', role: 'admin' }))
    const granted = await grantAdminMember('u-3', grantMock)
    expect(granted.ok).toBe(true)
    const [grantUrl, grantInit] = grantMock.mock.calls[0]!
    expect(grantUrl).toBe('/api/v1/auth/members/u-3/grant-admin')
    expect(grantInit?.method).toBe('POST')
    expect((grantInit?.headers as Record<string, string>)['x-masc-csrf-token']).toBe('csrf-xyz')
  })

  it('renders CSP-safe top-level OAuth sign-in link in signed_out mode when local_operator is false (zero form POSTs)', async () => {
    authSession.value = makeSignedOutSession(AUTH_METHODS)

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    const gate = container.querySelector('[data-testid="account-signin-gate"]')
    expect(gate).not.toBeNull()
    expect(gate?.querySelector('form')).toBeNull()
    const link = gate?.querySelector('[data-testid="account-oauth-signin-link"]') as HTMLAnchorElement | null
    expect(link).not.toBeNull()
    expect(link?.getAttribute('href')).toBe('/?return_to=%2Fdashboard%23%2Faccount')
    expect(link?.getAttribute('data-oauth-providers')).toBe('google,github')
    // A signed-out session reads no provider accounts.
    expect(container.querySelector('[data-testid="account-provider-accounts"]')).toBeNull()
  })

  it('wires loopback Local Operator sign-in form when authMethods.local_operator is true and transitions to signed_in Admin', async () => {
    authSession.value = makeSignedOutSession({ google: false, github: false, local_operator: true })

    const calls: Array<{ url: string; method: string; body?: string; credentials?: RequestCredentials }> = []
    let attempt = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = init?.method ?? 'GET'
      calls.push({
        url,
        method,
        body: typeof init?.body === 'string' ? init.body : undefined,
        credentials: init?.credentials,
      })
      if (url === '/api/v1/auth/local-login' && method === 'POST') {
        attempt += 1
        if (attempt === 1) return jsonResp({ error: 'invalid_local_operator_key' }, 401)
        return jsonResp({ ok: true })
      }
      if (url === '/health') {
        return jsonResp({
          account_mode: 'Multi_account',
          auth_methods: { google: false, github: false, local_operator: true },
        })
      }
      if (url === '/auth/session') {
        return jsonResp({
          user_id: 'local-operator',
          csrf_token: 'csrf-local-1',
          expires_at_ms: Date.now() + 3_600_000,
        })
      }
      if (url === '/api/v1/auth/whoami') {
        return jsonResp({
          principal: { kind: 'human', id: 'local-operator' },
          role: 'admin',
        })
      }
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      return jsonResp({}, 404)
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    const form = container.querySelector('[data-testid="local-operator-login-form"]') as HTMLFormElement | null
    expect(form).not.toBeNull()
    const input = form?.querySelector('input[type="password"]') as HTMLInputElement

    // 1. Failed key surfaces inline error
    await act(async () => {
      fireEvent.input(input, { target: { value: 'wrong-local-val' } })
    })
    await act(async () => {
      fireEvent.submit(form!)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="local-operator-login-error"]')?.textContent)
        .toContain('invalid_local_operator_key')
    })
    expect(calls[0]).toEqual({
      url: '/api/v1/auth/local-login',
      method: 'POST',
      body: JSON.stringify({ key: 'wrong-local-val' }),
      credentials: 'same-origin',
    })

    // 2. Valid key sets HttpOnly cookie and bootstraps signed_in Admin
    await act(async () => {
      fireEvent.input(input, { target: { value: 'loopback-valid-val' } })
    })
    await act(async () => {
      fireEvent.submit(form!)
    })
    await waitFor(() => {
      expect(authSession.value).toMatchObject({
        kind: 'signed_in',
        accountId: 'local-operator',
        role: 'admin',
      })
    })
    expect(container.querySelector('[data-testid="account-profile-tab"]')).not.toBeNull()
  })

  it('blocks non-Admin Workers from Admin tabs and Players from PATs with zero speculative 403 fetches', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-w',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'members',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    expect(container.querySelector('[data-testid="account-admin-locked"]')).not.toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()

    // Player is denied Personal Access Tokens tab with zero fetches
    authSession.value = makePlayerSession()
    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'pats',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })
    expect(container.querySelector('[data-testid="account-role-restricted"]')).not.toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()

    // Player is denied the provider accounts tab with zero fetches
    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'providers',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })
    expect(container.querySelector('[data-testid="account-role-restricted"]')?.textContent).toContain('내 모델 계정')
    expect(container.querySelector('[data-testid="account-provider-accounts"]')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('allows Admins to inspect members and send disable / revoke-admin / delete mutations', async () => {
    const calls: Array<{ url: string; method: string; body?: string }> = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = init?.method ?? 'GET'
      calls.push({ url, method, body: typeof init?.body === 'string' ? init.body : undefined })
      if (url === '/api/v1/auth/members' && method === 'GET') {
        return jsonResp(wireMembers(
          wireMember('u-admin-1', { role: 'admin' }),
          wireMember('u-admin-2', { role: 'admin' }),
          wireMember('u-unknown-status', { status: 'quarantined_future_state' }),
        ))
      }
      if (url.endsWith('/revoke-admin')) {
        return jsonResp({ user_id: 'u-admin-2', role: 'member', cause: 'operational' })
      }
      if (url.endsWith('/disable')) {
        return jsonResp({ user_id: 'u-admin-2', status: 'disabled' })
      }
      if (method === 'DELETE') {
        return new Response(null, { status: 204 })
      }
      return jsonResp({}, 404)
    })

    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'members',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-member-id="u-admin-2"]')).not.toBeNull()
    })
    const row2 = container.querySelector('[data-member-id="u-admin-2"]')!

    // Open Revoke Admin form -> confirm button stays disabled until closed-sum cause chosen
    await act(async () => {
      fireEvent.click(row2.querySelector('[data-action="open-revoke-admin"]')!)
    })
    const form = row2.querySelector('[data-testid="revoke-admin-form"]')!
    const submitBtn = form.querySelector('button[type="submit"]') as HTMLButtonElement
    expect(submitBtn.disabled).toBe(true)

    const select = form.querySelector('select') as HTMLSelectElement
    await act(async () => {
      fireEvent.change(select, { target: { value: 'operational' } })
    })
    expect(submitBtn.disabled).toBe(false)

    await act(async () => {
      fireEvent.submit(form)
    })

    const revokeCall = calls.find((c) => c.url === '/api/v1/auth/members/u-admin-2/revoke-admin')
    expect(revokeCall?.method).toBe('POST')
    expect(revokeCall?.body).toBe(JSON.stringify({ cause: 'operational' }))

    // Unrecognised member status renders neither Disable nor Enable
    const rowUnknown = container.querySelector('[data-member-id="u-unknown-status"]')!
    expect(rowUnknown.querySelector('[data-action="open-disable"]')).toBeNull()
    expect(rowUnknown.querySelector('[data-action="enable"]')).toBeNull()
  })

  it('asks for a second click before making a Member an Admin', async () => {
    const calls: Array<{ url: string; method: string }> = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = init?.method ?? 'GET'
      calls.push({ url, method })
      if (url === '/api/v1/auth/members' && method === 'GET') {
        return jsonResp(wireMembers(wireMember('u-admin-1', { role: 'admin' }), wireMember('u-member-3')))
      }
      if (url.endsWith('/grant-admin')) {
        return jsonResp({ user_id: 'u-member-3', role: 'admin' })
      }
      return jsonResp({}, 404)
    })

    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'members',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-member-id="u-member-3"]')).not.toBeNull()
    })
    const row = container.querySelector('[data-member-id="u-member-3"]')!
    const grantCalls = () => calls.filter((c) => c.url === '/api/v1/auth/members/u-member-3/grant-admin')

    // The first click opens the confirmation and sends nothing
    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="open-grant-admin"]')!)
    })
    expect(row.querySelector('[data-testid="grant-admin-confirm"]')).not.toBeNull()
    expect(grantCalls()).toHaveLength(0)

    // Opening Delete on the same row closes the grant confirmation
    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="open-delete"]')!)
    })
    expect(row.querySelector('[data-testid="grant-admin-confirm"]')).toBeNull()
    expect(row.querySelector('[data-testid="delete-member-confirm"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="open-grant-admin"]')!)
    })
    expect(row.querySelector('[data-testid="delete-member-confirm"]')).toBeNull()
    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="confirm-grant-admin"]')!)
    })
    expect(grantCalls()).toEqual([{ url: '/api/v1/auth/members/u-member-3/grant-admin', method: 'POST' }])
  })

  /** Answers what the 초대 tab reads. */
  const serveInvites = (...invites: readonly unknown[]) =>
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) =>
      jsonResp(String(input).endsWith('/permission-sets') ? wirePermissionSets() : { invites }))

  it('allows revoking expired invites in InvitesTab', async () => {
    serveInvites({
      invite_id: 'inv-expired-1',
      role: 'member',
      permission_set: null,
      issuer: { kind: 'local_operator' },
      expires_at_ms: 1_700_000_000_000,
      status: 'expired',
    })

    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'invites',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-invite-id="inv-expired-1"]')).not.toBeNull()
    })
    const row = container.querySelector('[data-invite-id="inv-expired-1"]')!
    expect(row.textContent).toContain('해지')
  })

  it("lists a Player's invite, and lets an Admin revoke one whose issuer is no longer an Admin", async () => {
    serveInvites(
      {
        invite_id: 'inv-player-1',
        role: 'player',
        permission_set: null,
        issuer: { kind: 'admin', user_id: 'u-admin-1' },
        expires_at_ms: 1_700_000_000_000,
        status: 'open',
      },
      {
        invite_id: 'inv-left-behind-1',
        role: 'admin',
        permission_set: null,
        issuer: { kind: 'admin', user_id: 'u-former-admin' },
        expires_at_ms: 1_700_000_000_000,
        status: 'issuer_ended',
      },
    )
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'invites', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-invite-id="inv-player-1"]')).not.toBeNull()
    })
    const leftBehind = container.querySelector('[data-invite-id="inv-left-behind-1"]')!
    expect([...leftBehind.querySelectorAll('button')].some((button) => button.textContent?.trim() === '해지')).toBe(true)
  })

  it('keeps the whole ID of who issued an invite and who used it reachable, not only its short form', async () => {
    const issuer = '8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9'
    const joined = 'e800c7177c88f00d2a8cf1b7e63e6d53aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    serveInvites({
      invite_id: 'inv-used-1',
      role: 'member',
      permission_set: null,
      issuer: { kind: 'admin', user_id: issuer },
      expires_at_ms: 1_700_000_000_000,
      status: 'consumed',
      user_id: joined,
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'invites', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-invite-id="inv-used-1"]')).not.toBeNull()
    })
    const row = container.querySelector('[data-invite-id="inv-used-1"]')!
    const holders = [...row.querySelectorAll('.ap-short-id code')].map((code) => code.getAttribute('title'))
    // The invite's own ID, the account that used it, and the one that issued it each carry the whole value.
    expect(holders).toContain(issuer)
    expect(holders).toContain(joined)
    // The status is the word alone: the ID is not folded into its text.
    expect(row.textContent).toContain('사용됨')
    expect(row.textContent).not.toContain('사용됨 (')
    expect([...row.querySelectorAll('.ap-copy')].map((b) => b.getAttribute('aria-label'))).toEqual(
      expect.arrayContaining([`발급자 ID 복사: ${issuer}`, `사용한 계정 ID 복사: ${joined}`]),
    )
  })

  it.each([
    ['invites', '[data-invite-id="inv-1"]'],
    ['allowlist', '[data-allowlist-id="reg-1"]'],
  ])('offers no form in %s while the server has no way to sign in, and keeps the list', async (subroute, row) => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp({
      invites: [{
        invite_id: 'inv-1',
        role: 'member',
        permission_set: null,
        issuer: { kind: 'local_operator' },
        expires_at_ms: 1_800_000_000_000,
        status: 'open',
      }],
      registrations: [{
        registration_id: 'reg-1',
        identity: { provider: 'google', sub: '10987654321' },
        permission_set: null,
        registrar: 'u-admin-1',
        status: 'open',
      }],
    }))
    const show = (authMethods: { readonly google: boolean; readonly github: boolean }) => act(async () => {
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: { ...authMethods, local_operator: true } })
      render(routed(AccountWorkspace, { subroute, onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await show({ google: false, github: false })
    await waitFor(() => expect(container.querySelector(row)).not.toBeNull())
    expect(container.querySelector('form')).toBeNull()
    expect(container.querySelector('[data-testid="no-sign-in-yet"]')).not.toBeNull()

    await show({ google: false, github: true })
    expect(container.querySelector('form')).not.toBeNull()
    expect(container.querySelector('[data-testid="no-sign-in-yet"]')).toBeNull()
  })

  describe('letting somebody in with a permission set', () => {
    const observer = { read_memory: 'allowed', ask_observer: 'outside_role' }
    const blocked = { read_memory: 'outside_permission_set', ask_observer: 'outside_role' }
    const admin = { read_memory: 'allowed', ask_observer: 'allowed' }
    const catalog = (access: unknown = blocked) => ({
      ...wirePermissionSets(wirePermissionSet('ps-1', {
        name: '월드 읽기', permissions: ['CanReadState'], revocation_pending: true, world_access: access,
      })),
      world_access: { admin, member: observer },
    })
    const decisions = () => Array.from(container.querySelectorAll('[data-testid="world-access"] dd'),
      item => item.getAttribute('data-decision'))
    const REQUEST_ID = '0198a4b0-0000-7000-8000-000000000001'
    const SET = { permission_set_id: 'ps-1', name: '읽기만' }
    const INVITE = {
      invite_id: 'inv-1',
      role: 'member',
      permission_set: SET,
      issuer: { kind: 'admin', user_id: 'u-admin-1' },
      expires_at_ms: 1_800_000_000_000,
      status: 'open',
    }
    const ENTRY = {
      registration_id: 'reg-1',
      identity: { provider: 'google', sub: '10987654321' },
      permission_set: SET,
      registrar: 'u-admin-1',
      status: 'open',
    }

    const open = async (subroute: string, permissions: () => Response = () => answer(catalog())) => {
      vi.spyOn(identifiers, 'tryUuidV7').mockReturnValue(REQUEST_ID)
      const saved: unknown[] = []
      const sent = answering({
        'GET /api/v1/auth/permission-sets': permissions,
        'GET /api/v1/auth/invites': () => answer({ invites: [INVITE, ...saved] }),
        'POST /api/v1/auth/invites': (): Response => {
          const { role, request_id } = JSON.parse(sent.at(-1)!.body!)
          saved.push({ ...INVITE, role, invite_id: request_id, permission_set: role === 'member' ? SET : null })
          return answer({ invite_id: request_id, role, expires_at_ms: INVITE.expires_at_ms, link: '/accounts/invite#token-of-inv-1' })
        },
        'GET /api/v1/auth/allowlist': () => answer({ registrations: [ENTRY] }),
        'POST /api/v1/auth/allowlist': () => answer({ registration_id: 'reg-1', previously_deleted: false }),
      })
      authSession.value = makeSignedInSession({ accountId: 'u-admin-1', role: 'admin' })
      await act(async () => {
        render(routed(AccountWorkspace, { subroute, onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
      })
      await waitFor(() => expect(container.querySelector('option[value="ps-1"]')).not.toBeNull())
      return () => sent.filter(({ route }) => route.startsWith('POST ')).map(({ body }) => body)
    }
    const choose = (name: string, value: string) => act(async () => {
      fireEvent.change(container.querySelector(`select[name="${name}"]`)!, { target: { value } })
    })
    const submit = () => act(async () => { fireEvent.submit(container.querySelector('form')!) })

    it('sends the set with an invitation, and shows it on the row', async () => {
      const posted = await open('invites')
      expect(decisions()).toEqual(['allowed', 'outside_role'])
      await choose('permission_set_id', 'ps-1')
      expect(decisions()).toEqual(['outside_permission_set', 'outside_role'])
      expect(posted()).toEqual([])
      await submit()
      await waitFor(() => expect(posted()).toEqual([JSON.stringify({ role: 'member', permission_set_id: 'ps-1', request_id: REQUEST_ID })]))
      expect(container.querySelector(`[data-invite-id="${REQUEST_ID}"] [data-entry-permission-set="ps-1"]`)).not.toBeNull()
    })

    // The server refuses an Admin invitation that names a set.
    it('sends no set with an Admin invitation, also when one was chosen before', async () => {
      const posted = await open('invites')
      await choose('permission_set_id', 'ps-1')
      await choose('role', 'admin')
      expect(decisions()).toEqual(['allowed', 'allowed'])
      await choose('role', 'member')
      expect(decisions()).toEqual(['outside_permission_set', 'outside_role'])
      await choose('role', 'admin')
      await submit()
      await waitFor(() => expect(posted()).toEqual([JSON.stringify({ role: 'admin', request_id: REQUEST_ID })]))
    })

    it('sends the set with an allowlist entry, and shows it on the row', async () => {
      const posted = await open('allowlist')
      await choose('permission_set_id', 'ps-1')
      expect(decisions()).toEqual(['outside_permission_set', 'outside_role'])
      await act(async () => {
        fireEvent.input(container.querySelector('form input')!, { target: { value: '10987654321' } })
      })
      await submit()
      await waitFor(() =>
        expect(posted()).toEqual(['{"provider":"google","sub":"10987654321","permission_set_id":"ps-1"}']))
      expect(container.querySelector('[data-allowlist-id="reg-1"] [data-entry-permission-set="ps-1"]')).not.toBeNull()
    })

    it('keeps the selected id without showing unrestricted access when the list fails or loses that set', async () => {
      let next = () => answer(catalog())
      const posted = await open('invites', () => next())
      await choose('permission_set_id', 'ps-1')
      const refresh = async (response: unknown, status = 200) => {
        next = () => answer(response, status)
        await act(async () => { fireEvent.click(container.querySelector('form section button')!) })
        expect((container.querySelector('select[name="permission_set_id"]') as HTMLSelectElement).value).toBe('ps-1')
      }
      await refresh({ error: 'unavailable' }, 503)
      expect(decisions()).toEqual([])
      await submit()
      await refresh({ ...catalog(), permission_sets: [] })
      expect(decisions()).toEqual([])
      await submit()
      expect(posted()).toEqual([])
      await refresh(catalog({ ...blocked, read_memory: 'future_decision' }))
      expect(decisions()).toEqual(['unrecognised', 'outside_role'])
      await refresh(wirePermissionSets(wirePermissionSet('ps-1')))
      expect(decisions()).toEqual([])
      expect(posted()).toEqual([])
      await submit()
      await waitFor(() => expect(posted()).toEqual([JSON.stringify({ role: 'member', permission_set_id: 'ps-1', request_id: REQUEST_ID })]))
    })
  })

  it('renders cross-tab account_changed banner cleanly', async () => {
    authSession.value = {
      kind: 'account_changed',
      previousAccountId: 'u-old',
      nextAccountId: 'u-new',
      authMethods: AUTH_METHODS,
    }

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    const banner = container.querySelector<HTMLElement>('[data-testid="account-changed-banner"]')
    expect(banner).not.toBeNull()
    expect(banner?.getAttribute('role')).toBeNull()
    expect(banner?.textContent).toContain('u-old')
    expect(banner?.textContent).toContain('u-new')
    const changedAlert = banner?.querySelector('[role="alert"]')
    const reloadBtn = banner?.querySelector('button')
    expect(changedAlert).not.toBeNull()
    expect(reloadBtn).not.toBeNull()
    expect(changedAlert?.contains(reloadBtn!)).toBe(false)

    // Unavailable banner also keeps its reconnect button outside role="alert".
    authSession.value = { kind: 'unavailable', reason: 'network unreachable' }
    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })
    const unavailable = container.querySelector<HTMLElement>('[data-testid="account-unavailable"]')
    expect(unavailable).not.toBeNull()
    expect(unavailable?.getAttribute('role')).toBeNull()
    const unavailableAlert = unavailable?.querySelector('[role="alert"]')
    const reconnectBtn = unavailable?.querySelector('button')
    expect(unavailableAlert).not.toBeNull()
    expect(unavailableAlert?.textContent).toContain('network unreachable')
    expect(reconnectBtn).not.toBeNull()
    expect(unavailableAlert?.contains(reconnectBtn!)).toBe(false)
  })

  it('reads the provider whoami names, and the profile tab shows it', async () => {
    const human = { kind: 'human', id: 'u-worker-1' }
    expect(decodeWhoami({ principal: human, role: 'worker', identity_provider: 'google' }).identityProvider).toBe('google')
    expect(decodeWhoami({ principal: human, role: 'worker', identity_provider: 'github' }).identityProvider).toBe('github')
    expect(decodeWhoami({ principal: human, role: 'worker', identity_provider: 'local_operator' }).identityProvider)
      .toBe('local_operator')
    expect(decodeWhoami({ principal: human, role: 'worker', identity_provider: 'a-provider-of-a-newer-server' }).identityProvider)
      .toBe('unrecognised')
    expect(decodeWhoami({ principal: human, role: 'worker' }).identityProvider).toBeNull()
    expect(decodeWhoami({ principal: human, role: 'worker', identity_provider: null }).identityProvider).toBeNull()
    expect(() => decodeWhoami({ principal: human, role: 'worker', identity_provider: 7 })).toThrow()
    expect(() => decodeWhoami({ principal: human, role: 'worker', identity_provider: '' })).toThrow()

    expect(formatIdentityProviderName('google')).toBe('Google')
    expect(formatIdentityProviderName('github')).toBe('GitHub')
    expect(formatIdentityProviderName('local_operator')).toBe('Local Operator')
    expect(formatIdentityProviderName('unrecognised')).toBe('Unknown provider')
    expect(formatIdentityProviderName(null)).toBe('—')

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.endsWith('/api/v1/auth/whoami')) {
        return jsonResp({ principal: human, role: 'worker', identity_provider: 'github' })
      }
      if (url.endsWith('/api/v1/auth/events')) {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-worker-1',
      displayName: 'Worker One',
      role: 'worker',
      csrfToken: 'csrf-worker',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="profile-sign-in"]')?.textContent).toBe('GitHub')
    })
  })

  it('shows the account ID once and short when the display name is the account ID, and keeps session internals folded', async () => {
    const opaque = '8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9'
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.endsWith('/api/v1/auth/events')) {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: opaque,
      displayName: opaque,
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    const tab = container.querySelector('[data-testid="account-profile-tab"]')!
    const labels = [...tab.querySelectorAll('dl > div > dt')].map((dt) => dt.textContent)
    // The same 64 characters were drawn twice, as the name and as the account ID.
    expect(labels).not.toContain('이름')
    expect(labels.filter((label) => label === '계정 ID')).toHaveLength(1)
    expect(tab.querySelector('.ap-short-id code')!.textContent).toBe('8bde6559…')
  })

  it('manages Multi-Workspace Targets in ProfileSessionsTab (rejects cross-origin, adds/switches same-origin)', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/auth/whoami' || url.endsWith('/api/v1/auth/whoami')) {
        return jsonResp({ principal: { kind: 'human', id: 'u-admin-1' }, role: 'admin' })
      }
      if (url.endsWith('/api/v1/auth/events')) {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, {
        subroute: 'profile',
        onNavigate: vi.fn(),
        onInspect: vi.fn(),
      }), { container })
    })

    expect(container.querySelector('[data-testid="account-profile-tab"]')).not.toBeNull()

    // Reject cross-origin URLs fail-closed (matching resolveWorkspaceUrl)
    const labelInput = container.querySelector('input[placeholder="예: 스테이징 MASC"]') as HTMLInputElement
    const urlInput = container.querySelector('input[placeholder="/workspace-b"]') as HTMLInputElement
    await act(async () => {
      fireEvent.input(labelInput, { target: { value: 'Cross Origin' } })
      fireEvent.input(urlInput, { target: { value: 'https://evil.example.com' } })
    })
    await act(async () => {
      fireEvent.submit(labelInput.closest('form')!)
    })
    expect(workspaceTargets.value.some((t) => t.id === 'cross-origin')).toBe(false)
    expect(labelInput.closest('section')!.querySelector('[role="alert"]')?.textContent).toContain('이 사이트 안의 주소만')

    // Add a same-origin path prefix target & switch to it -> bumps sessionEpoch
    const beforeEpoch = sessionEpoch.value
    await act(async () => {
      fireEvent.input(labelInput, { target: { value: 'Prod Lab' } })
      fireEvent.input(urlInput, { target: { value: '/prod-lab' } })
    })
    await act(async () => {
      fireEvent.submit(labelInput.closest('form')!)
    })

    expect(workspaceTargets.value.some((t) => t.id === 'prod-lab' && t.baseUrl === '/prod-lab')).toBe(true)
    expect(container.textContent).toContain(`${window.location.origin}/prod-lab`)
    const switchBtn = container.querySelector('[data-ws-row="prod-lab"] button') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(switchBtn)
    })
    expect(activeWorkspaceId.value).toBe('prod-lab')
    expect(sessionEpoch.value).toBeGreaterThan(beforeEpoch)
  })

  it.each([
    '/\\evil.example',
    '/\\/evil.example',
    '/\t/evil.example',
    '/.//evil.example',
    '/ws/..//evil.example',
    `${window.location.origin}//evil.example/ws`,
    'staging.example.com',
    'localhost:8935/ws',
  ])('does not register a workspace whose path prefix leads to another host: %j', async (baseUrl) => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/auth/whoami' || url.endsWith('/api/v1/auth/whoami')) {
        return jsonResp({ principal: { kind: 'human', id: 'u-admin-1' }, role: 'admin' })
      }
      if (url.endsWith('/api/v1/auth/events')) {
        return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    const labelInput = container.querySelector('input[placeholder="예: 스테이징 MASC"]') as HTMLInputElement
    const urlInput = container.querySelector('input[placeholder="/workspace-b"]') as HTMLInputElement
    await act(async () => {
      fireEvent.input(labelInput, { target: { value: 'Off Host' } })
      fireEvent.input(urlInput, { target: { value: baseUrl } })
    })
    await act(async () => {
      fireEvent.submit(labelInput.closest('form')!)
    })

    expect(workspaceTargets.value.some((t) => t.id === 'off-host')).toBe(false)
    expect(labelInput.closest('section')!.querySelector('[role="alert"]')?.textContent).toContain('이 사이트 안의 주소만')
  })

  it('suppresses false empty copy on PAT read failure and aborts in-flight PAT reads on unmount', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acc-pat-err',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-pat',
      authMethods: { google: true, github: false, local_operator: false },
    })
    vi.stubGlobal('fetch', vi.fn(async () =>
      new Response(JSON.stringify({ error: 'pat store offline' }), {
        status: 500,
        headers: { 'content-type': 'application/json' },
      }),
    ))
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'pats', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('pat store offline'))
    expect(container.textContent).not.toContain('발급된 Personal Access Token이 없습니다.')

    let capturedSignal: AbortSignal | undefined
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      capturedSignal = init?.signal ?? undefined
      return new Promise<Response>(() => {})
    }))
    await act(async () => { render(null, { container }) })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'pats', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(capturedSignal).toBeDefined())
    expect(capturedSignal?.aborted).toBe(false)
    await act(async () => { render(null, { container }) })
    expect(capturedSignal?.aborted).toBe(true)
  })

  it('transitions to account_changed banner instead of rendering mixed identity when whoami returns another account', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'admin-alice-0001',
      displayName: 'admin-alice-0001',
      role: 'admin',
      csrfToken: 'csrf-alice',
      authMethods: AUTH_METHODS,
    })
    const beforeEpoch = sessionEpoch.value
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/auth/whoami') {
        return jsonResp({
          principal: { kind: 'human', id: 'member-bob-0002' },
          role: 'worker',
        })
      }
      return jsonResp({})
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(authSession.value.kind).toBe('account_changed')
    })
    expect(sessionEpoch.value).toBeGreaterThan(beforeEpoch)
    expect(authSession.value).toMatchObject({
      kind: 'account_changed',
      previousAccountId: 'admin-alice-0001',
      nextAccountId: 'member-bob-0002',
    })
    const banner = container.querySelector('[data-testid="account-changed-banner"]')
    expect(banner).not.toBeNull()
    expect(banner?.textContent).toContain('admin-alice-0001')
    expect(banner?.textContent).toContain('member-bob-0002')
    expect(container.querySelector('[data-testid="account-profile-tab"]')).toBeNull()
  })

  it('leaves a refused profile only on explicit sign-out with the freshly checked cookie', async () => {
    const session = makeSignedInSession()
    authSession.value = session
    const writes: [string, string | null, RequestCredentials | undefined][] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const path = String(input)
      if (path === '/api/v1/auth/whoami') return jsonResp({ error: 'private refusal' }, 403)
      if (path === '/auth/session') return jsonResp({ user_id: session.accountId, csrf_token: 'logout-only' })
      if (init?.method === 'POST' && path === '/auth/logout') {
        writes.push([path, new Headers(init.headers).get('x-masc-csrf-token'), init.credentials])
        return writes.length === 1 ? jsonResp({}, 403) : new Response(null, { status: 204 })
      }
      return jsonResp({})
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    const gate = await within(container).findByTestId('route-gate-access-denied')
    expect(container.querySelector('[data-testid="account-profile-tab"]')).toBeNull()
    expect(gate.textContent).not.toContain('private refusal')
    expect(writes).toEqual([])
    const logout = within(gate).getByRole('button', { name: '로그아웃' })
    await act(async () => { fireEvent.click(logout); fireEvent.click(logout) })
    expect(writes).toEqual([['/auth/logout', 'logout-only', 'same-origin']])
    expect(authSession.peek().kind).toBe('access_denied')
    await act(async () => { fireEvent.click(logout) })
    await within(container).findByTestId('account-signin-gate')
    expect(authSession.peek().kind).toBe('signed_out')
    expect(writes).toHaveLength(2)
  })

  it('asks for a sign-in on a 401 whoami and reconciles same-account admin demotion', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'admin-alice-0001',
      displayName: 'admin-alice-0001',
      role: 'admin',
      csrfToken: 'csrf-alice',
      authMethods: AUTH_METHODS,
    })
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp({ error: 'unauthorized' }, 401))

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="account-signin-gate"]')).not.toBeNull()
    })
    expect(authSession.value.kind).toBe('signed_out')

    // Same-account demotion: updates role and bumps epoch without looping
    await act(async () => { render(null, { container }) })
    authSession.value = makeSignedInSession({
      accountId: 'admin-alice-0001',
      displayName: 'admin-alice-0001',
      role: 'admin',
      csrfToken: 'csrf-alice',
      authMethods: AUTH_METHODS,
    })
    const demotionEpoch = sessionEpoch.value
    let whoamiCalls = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/auth/whoami') {
        whoamiCalls += 1
        return jsonResp({
          principal: { kind: 'human', id: 'admin-alice-0001' },
          role: 'worker',
        })
      }
      return jsonResp({})
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(authSession.value).toMatchObject({
        kind: 'signed_in',
        accountId: 'admin-alice-0001',
        role: 'worker',
      })
    })
    expect(sessionEpoch.value).toBe(demotionEpoch + 1)
    await waitFor(() => {
      expect(whoamiCalls).toBe(2)
    })
    // Wait briefly to ensure no spurious re-fetch loop occurs after role settles
    await new Promise((resolve) => setTimeout(resolve, 40))
    expect(whoamiCalls).toBe(2)
  })

  it('prevents repeated Enter, restores focus to the next row, and keeps per-item busy state on concurrent AllowlistTab removals', async () => {
    let entries = [
      {
        registration_id: 'reg-a',
        identity: { provider: 'google', sub: '1111111111' },
        permission_set: null,
        registrar: 'u-admin-1',
        status: 'open',
      },
      {
        registration_id: 'reg-b',
        identity: { provider: 'google', sub: '2222222222' },
        permission_set: null,
        registrar: 'u-admin-1',
        status: 'open',
      },
      {
        registration_id: 'reg-c',
        identity: { provider: 'google', sub: '3333333333' },
        permission_set: null,
        registrar: 'u-admin-1',
        status: 'open',
      },
    ]
    const pendingDeletes = new Map<string, () => void>()
    const deleteCalls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url.endsWith('/permission-sets')) return jsonResp(wirePermissionSets())
      if (url.endsWith('/allowlist') && method === 'GET') return jsonResp({ registrations: entries })
      if (url.includes('/allowlist/') && method === 'DELETE') {
        const id = decodeURIComponent(url.split('/allowlist/')[1]!)
        deleteCalls.push(id)
        return await new Promise<Response>((resolve) => {
          pendingDeletes.set(id, () => {
            entries = entries.filter((entry) => entry.registration_id !== id)
            resolve(new Response(null, { status: 204 }))
          })
        })
      }
      return jsonResp({})
    })

    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'allowlist', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    const btnOf = (id: string) => container.querySelector<HTMLButtonElement>(`[data-allowlist-id="${id}"] button`)
    await waitFor(() => expect(btnOf('reg-a')).not.toBeNull())

    // Repeated Enter is prevented so holding Enter cannot chain-delete rows.
    const repeatedEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    btnOf('reg-a')!.dispatchEvent(repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)

    // Removing reg-a while focused restores focus to reg-b once removal + reload finish.
    btnOf('reg-a')!.focus()
    expect(document.activeElement).toBe(btnOf('reg-a'))
    fireEvent.click(btnOf('reg-a')!)
    await waitFor(() => expect(pendingDeletes.has('reg-a')).toBe(true))
    expect(btnOf('reg-a')!.disabled).toBe(true)
    expect(btnOf('reg-a')!.getAttribute('aria-busy')).toBe('true')
    expect(btnOf('reg-b')!.disabled).toBe(false)
    await act(async () => { pendingDeletes.get('reg-a')!() })
    await waitFor(() => {
      expect(btnOf('reg-a')).toBeNull()
      expect(btnOf('reg-b')).not.toBeNull()
      expect(document.activeElement).toBe(btnOf('reg-b'))
    })

    // Concurrent removals of reg-b and reg-c maintain independent per-item busy state.
    fireEvent.click(btnOf('reg-b')!)
    fireEvent.click(btnOf('reg-c')!)
    await waitFor(() => expect(pendingDeletes.has('reg-b') && pendingDeletes.has('reg-c')).toBe(true))
    expect(btnOf('reg-b')!.disabled).toBe(true)
    expect(btnOf('reg-b')!.getAttribute('aria-busy')).toBe('true')
    expect(btnOf('reg-c')!.disabled).toBe(true)
    expect(btnOf('reg-c')!.getAttribute('aria-busy')).toBe('true')

    // Completing reg-b must not clear reg-c's busy state while reg-c is still in flight.
    await act(async () => { pendingDeletes.get('reg-b')!() })
    await waitFor(() => {
      expect(btnOf('reg-b')).toBeNull()
      expect(btnOf('reg-c')).not.toBeNull()
    })
    expect(btnOf('reg-c')!.disabled).toBe(true)
    expect(btnOf('reg-c')!.getAttribute('aria-busy')).toBe('true')

    await act(async () => { pendingDeletes.get('reg-c')!() })
    await waitFor(() => expect(btnOf('reg-c')).toBeNull())
    expect(deleteCalls).toEqual(['reg-a', 'reg-b', 'reg-c'])
  })

  it('prevents repeated Enter, restores focus to the next row, and keeps per-item busy state on concurrent InvitesTab revocations', async () => {
    let invites = [
      {
        invite_id: 'inv-a',
        role: 'member',
        permission_set: null,
        issuer: { kind: 'local_operator' },
        expires_at_ms: 1_800_000_000_000,
        status: 'open',
      },
      {
        invite_id: 'inv-b',
        role: 'member',
        permission_set: null,
        issuer: { kind: 'local_operator' },
        expires_at_ms: 1_800_000_000_000,
        status: 'open',
      },
      {
        invite_id: 'inv-c',
        role: 'member',
        permission_set: null,
        issuer: { kind: 'local_operator' },
        expires_at_ms: 1_800_000_000_000,
        status: 'open',
      },
    ]
    const pendingRevokes = new Map<string, () => void>()
    const revokeCalls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url.endsWith('/permission-sets')) return jsonResp(wirePermissionSets())
      if (url.endsWith('/invites') && method === 'GET') return jsonResp({ invites })
      if (url.includes('/invites/') && method === 'DELETE') {
        const id = decodeURIComponent(url.split('/invites/')[1]!)
        revokeCalls.push(id)
        return await new Promise<Response>((resolve) => {
          pendingRevokes.set(id, () => {
            invites = invites.filter((inv) => inv.invite_id !== id)
            resolve(new Response(null, { status: 204 }))
          })
        })
      }
      return jsonResp({})
    })

    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'invites', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    const btnOf = (id: string) => container.querySelector<HTMLButtonElement>(`[data-invite-id="${id}"] > button`)
    await waitFor(() => expect(btnOf('inv-a')).not.toBeNull())

    const repeatedEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    btnOf('inv-a')!.dispatchEvent(repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)

    btnOf('inv-a')!.focus()
    expect(document.activeElement).toBe(btnOf('inv-a'))
    fireEvent.click(btnOf('inv-a')!)
    await waitFor(() => expect(pendingRevokes.has('inv-a')).toBe(true))
    expect(btnOf('inv-a')!.disabled).toBe(true)
    expect(btnOf('inv-a')!.getAttribute('aria-busy')).toBe('true')
    expect(btnOf('inv-b')!.disabled).toBe(false)
    await act(async () => { pendingRevokes.get('inv-a')!() })
    await waitFor(() => {
      expect(btnOf('inv-a')).toBeNull()
      expect(btnOf('inv-b')).not.toBeNull()
      expect(document.activeElement).toBe(btnOf('inv-b'))
    })

    fireEvent.click(btnOf('inv-b')!)
    fireEvent.click(btnOf('inv-c')!)
    await waitFor(() => expect(pendingRevokes.has('inv-b') && pendingRevokes.has('inv-c')).toBe(true))
    expect(btnOf('inv-b')!.disabled).toBe(true)
    expect(btnOf('inv-b')!.getAttribute('aria-busy')).toBe('true')
    expect(btnOf('inv-c')!.disabled).toBe(true)
    expect(btnOf('inv-c')!.getAttribute('aria-busy')).toBe('true')

    await act(async () => { pendingRevokes.get('inv-b')!() })
    await waitFor(() => {
      expect(btnOf('inv-b')).toBeNull()
      expect(btnOf('inv-c')).not.toBeNull()
    })
    expect(btnOf('inv-c')!.disabled).toBe(true)
    expect(btnOf('inv-c')!.getAttribute('aria-busy')).toBe('true')

    await act(async () => { pendingRevokes.get('inv-c')!() })
    await waitFor(() => expect(btnOf('inv-c')).toBeNull())
    expect(revokeCalls).toEqual(['inv-a', 'inv-b', 'inv-c'])
  })

  it('PersonalKeyForm links transport failure via aria-describedby without marking input aria-invalid', () => {
    render(
      routed(
        () => PersonalKeyForm({
          service: 'OpenAI',
          secret: '',
          saving: false,
          failure: '서버에 연결할 수 없습니다.',
          onSecret: vi.fn(),
          onClose: vi.fn(),
          onSubmit: vi.fn(),
        }),
        {},
      ),
      { container },
    )
    const input = container.querySelector<HTMLInputElement>('input[type="password"]')!
    const alert = container.querySelector<HTMLElement>('[role="alert"]')!
    expect(input).not.toBeNull()
    expect(alert.textContent).toContain('서버에 연결할 수 없습니다.')
    expect(input.getAttribute('aria-invalid')).toBeNull()
    expect(input.getAttribute('aria-describedby')).toBe(alert.id)
  })

  it('AllowlistTab blocks same-tick double-submit and clears submitting when sessionEpoch advances', async () => {
    let resolvePost: ((res: Response) => void) | null = null
    let postCount = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url.endsWith('/permission-sets')) return jsonResp(wirePermissionSets())
      if (url.endsWith('/allowlist') && method === 'GET') return jsonResp({ registrations: [] })
      if (url.endsWith('/allowlist') && method === 'POST') {
        postCount += 1
        return new Promise<Response>((resolve) => { resolvePost = resolve })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(routed(AllowlistTab, {}), { container })
    })
    const form = await waitFor(() => {
      const el = container.querySelector<HTMLFormElement>('form')
      expect(el).not.toBeNull()
      return el!
    })
    const idInput = form.querySelector<HTMLInputElement>('input')!
    const submitBtn = form.querySelector<HTMLButtonElement>('button[type="submit"]')!
    fireEvent.input(idInput, { target: { value: '1234567890' } })

    // Same-tick double-submit fires only one POST
    fireEvent.submit(form)
    fireEvent.submit(form)
    await waitFor(() => expect(resolvePost).not.toBeNull())
    expect(postCount).toBe(1)
    expect(submitBtn.disabled).toBe(true)

    // Advancing sessionEpoch immediately resets submitting in-place without remounting
    act(() => { bumpSessionEpoch() })
    await waitFor(() => {
      expect(submitBtn.isConnected).toBe(true)
      expect(submitBtn.disabled).toBe(false)
    })
    await act(async () => {
      resolvePost!(jsonResp({ registration_id: 'reg-stale', previously_deleted: false }))
    })
    expect(postCount).toBe(1)
  })

  it('AccountWorkspace remounts AllowlistTab on sessionEpoch advance (key=${epoch}) and drops pre-bump submission', async () => {
    let resolvePost: ((res: Response) => void) | null = null
    let postCount = 0
    let allowlistGetCount = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url.endsWith('/permission-sets')) return jsonResp(wirePermissionSets())
      if (url.endsWith('/allowlist') && method === 'GET') {
        allowlistGetCount += 1
        return jsonResp({ registrations: [] })
      }
      if (url.endsWith('/allowlist') && method === 'POST') {
        postCount += 1
        return new Promise<Response>((resolve) => { resolvePost = resolve })
      }
      return jsonResp({})
    })
    authSession.value = makeSignedInSession({
      accountId: 'u-admin-1',
      displayName: 'Admin One',
      role: 'admin',
      csrfToken: 'csrf-admin',
      authMethods: AUTH_METHODS,
    })

    await act(async () => {
      render(
        routed(AccountWorkspace, { subroute: 'allowlist', onNavigate: vi.fn(), onInspect: vi.fn() }),
        { container },
      )
    })
    const firstForm = await waitFor(() => {
      const el = container.querySelector<HTMLFormElement>('form')
      expect(el).not.toBeNull()
      return el!
    })
    const firstInput = firstForm.querySelector<HTMLInputElement>('input')!
    const firstSubmit = firstForm.querySelector<HTMLButtonElement>('button[type="submit"]')!
    fireEvent.input(firstInput, { target: { value: '1234567890' } })
    fireEvent.submit(firstForm)
    await waitFor(() => expect(resolvePost).not.toBeNull())
    expect(postCount).toBe(1)
    expect(firstSubmit.disabled).toBe(true)

    // Advancing sessionEpoch remounts AllowlistTab via key=${epoch} with clean form state.
    act(() => { bumpSessionEpoch() })
    const nextForm = await waitFor(() => {
      const el = container.querySelector<HTMLFormElement>('form')
      expect(el).not.toBeNull()
      expect(el).not.toBe(firstForm)
      return el!
    })
    expect(firstForm.isConnected).toBe(false)
    expect(firstSubmit.isConnected).toBe(false)
    const nextInput = nextForm.querySelector<HTMLInputElement>('input')!
    const nextSubmit = nextForm.querySelector<HTMLButtonElement>('button[type="submit"]')!
    expect(nextInput.value).toBe('')
    expect(nextSubmit.disabled).toBe(false)
    await waitFor(() => expect(allowlistGetCount).toBeGreaterThanOrEqual(2))

    // Late reply from the pre-bump submission is dropped without reloading or toasting the remounted tab.
    const getsAfterRemount = allowlistGetCount
    const toastsAfterRemount = shellToasts.value.length
    await act(async () => {
      resolvePost!(jsonResp({ registration_id: 'reg-stale', previously_deleted: false }))
      await new Promise((r) => setTimeout(r, 0))
    })
    expect(postCount).toBe(1)
    expect(allowlistGetCount).toBe(getsAfterRemount)
    expect(shellToasts.value).toHaveLength(toastsAfterRemount)
    expect(nextSubmit.disabled).toBe(false)
  })
})
