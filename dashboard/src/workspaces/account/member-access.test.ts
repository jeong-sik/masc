// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { WORLD_LIVE_PATH } from '../../routes/paths'
import { routed } from '../../test-support/routed-screen'
import { answer, answering } from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { accessPath, decodeMemberAccess, OWN_ACCESS_PATH, permissionWords, toolAnswerWords } from './member-access'
import { wireAccess, wireMember, wireMembers } from './members.test-fixture'
import { decodeMembersList } from './wire'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

const MEMBER_ACCESS = wireAccess({
  user_id: 'u-member-3',
  world_access: { read_memory: 'allowed', ask_observer: 'outside_role' },
  permissions: [
    { name: 'CanReadState', held: true, tools: ['masc_status', 'masc_tasks'] },
    { name: 'CanAdmin', held: false, tools: ['masc_keeper_down'] },
  ],
  runtimes: [{ runtime_id: 'rt-1', provider_account_id: 'pa-1', effects: ['invoke_model', 'use_tool'], lent_to: [] }],
  keepers: [{ engine_name: 'grimja', runtime_id: 'rt-1' }, { engine_name: 'idle-one', runtime_id: null }],
  open_pats: 2,
})

describe('one person access', () => {
  it('decodes the answer of the access route', () => {
    const access = decodeMemberAccess({
      ...MEMBER_ACCESS,
      tool: { name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin', keeper: 'none' },
    })
    expect(access.acts).toBe(true)
    expect(access.permissions.map((row) => [row.name, row.held, row.tools.length])).toEqual([
      ['CanReadState', true, 2],
      ['CanAdmin', false, 1],
    ])
    expect(access.runtimes[0]?.effects).toEqual(['invoke_model', 'use_tool'])
    expect(access.keepers[1]?.runtimeId).toBeNull()
    expect(access.openPats).toBe(2)
    expect(access.tool).toEqual({ name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin', keeper: 'none' })
    expect(decodeMemberAccess(MEMBER_ACCESS).tool).toBeNull()
  })

  it('does not read an allowed answer that depends on the Keeper as a plain yes', () => {
    const words = (keeper: string | null) => toolAnswerWords(decodeMemberAccess({
      ...MEMBER_ACCESS,
      tool: { name: 'x', answer: 'allowed', permission: 'CanReadState', keeper },
    }).tool!)
    const plain = words('none')
    const unknown = words('a condition of a newer server')
    expect(unknown).not.toBe(plain)
    // What the server sends beside `none`, and null for a tool whose row says nothing of Keepers.
    for (const keeper of [
      'own_keeper',
      'own_or_operator_keeper',
      'any_keeper',
      'operator_keeper_admin_session',
      'readable_keeper',
      'resolved_keeper',
      null,
    ]) {
      expect(words(keeper)).not.toBe(plain)
      expect(words(keeper)).not.toBe(unknown)
    }
  })

  it('keeps patches that the server could not read apart from none', () => {
    expect(decodeMemberAccess({ ...MEMBER_ACCESS, patches: null }).patches).toBeNull()
    expect(decodeMemberAccess(MEMBER_ACCESS).patches).toEqual([])
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, patches: undefined })).toThrow()
  })

  it('refuses an answer whose shape is wrong', () => {
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, acts: 'yes' })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, open_pats: -1 })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, permissions: [{ name: 'CanVote', held: true, tools: [3] }] })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, keepers: [{ engine_name: '', runtime_id: null }] })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, open_invitations: undefined })).toThrow()
  })

  it('keeps an answer it does not know as unrecognised', () => {
    const access = decodeMemberAccess({ ...MEMBER_ACCESS, tool: { name: 'x', answer: 'maybe', permission: null, keeper: 'none' } })
    expect(access.tool?.answer).toBe('unrecognised')
    expect(toolAnswerWords(access.tool!)).toContain('알 수 없는')
  })

  it('decodes permission_set and outside_permission_set tool answer', () => {
    const narrowed = decodeMemberAccess({
      ...MEMBER_ACCESS,
      permission_set: {
        permission_set_id: 'ps-1',
        name: '읽기만',
        applied: true,
        narrowed_permissions: ['CanAddTask', 'CanClaimTask'],
      },
      tool: {
        name: 'masc_add_task',
        answer: 'outside_permission_set',
        permission: 'CanAddTask',
        permission_set_name: '읽기만',
        keeper: 'none',
      },
    })
    expect(narrowed.permissionSet).toEqual({
      permissionSetId: 'ps-1',
      name: '읽기만',
      applied: true,
      narrowedPermissions: ['CanAddTask', 'CanClaimTask'],
    })
    expect(narrowed.tool).toEqual({
      name: 'masc_add_task',
      answer: 'outside_permission_set',
      permission: 'CanAddTask',
      permissionSetName: '읽기만',
      keeper: 'none',
    })
    expect(toolAnswerWords(narrowed.tool!)).toContain('읽기만')
    expect(toolAnswerWords(narrowed.tool!)).toContain('CanAddTask')

    const dormantAdmin = decodeMemberAccess({
      ...MEMBER_ACCESS,
      role: 'admin',
      permission_set: {
        permission_set_id: 'ps-1',
        name: '읽기만',
        applied: false,
        narrowed_permissions: [],
      },
    })
    expect(dormantAdmin.permissionSet?.applied).toBe(false)
    expect(decodeMemberAccess({ ...MEMBER_ACCESS, permission_set: null }).permissionSet).toBeNull()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, permission_set: { name: 'x' } })).toThrow()
  })

  it('reads a Player as a Player', () => {
    const { members: [player] } = decodeMembersList(wireMembers(wireMember('u-p', { role: 'player' })))
    expect(player?.role).toBe('player')
  })

  it('escapes the id and the tool in the path', () => {
    expect(accessPath('u 1/2')).toBe('/api/v1/auth/members/u%201%2F2/access')
    expect(accessPath('u-1', 'a&b')).toBe('/api/v1/auth/members/u-1/access?tool=a%26b')
  })
})

describe('Members tab shows one person access', () => {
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

  it('opens the access of a row and asks about one tool', async () => {
    const calls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = init?.method ?? 'GET'
      calls.push(`${method} ${url}`)
      if (url === '/api/v1/auth/members' && method === 'GET') {
        return jsonResp(wireMembers(wireMember('u-admin-1', { role: 'admin' }), wireMember('u-member-3')))
      }
      if (url === '/api/v1/auth/members/u-member-3/access') return jsonResp(MEMBER_ACCESS)
      if (url === '/api/v1/auth/members/u-member-3/access?tool=masc_keeper_down') {
        return jsonResp({
          ...MEMBER_ACCESS,
          world_access: { read_memory: 'outside_permission_set', ask_observer: 'outside_role' },
          permissions: [{ name: 'CanReadState', held: false, tools: ['masc_status'] }],
          tool: { name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin', keeper: 'none' },
        })
      }
      if (url === '/api/v1/auth/members/u-member-3/access?tool=masc_status') return jsonResp({
        ...MEMBER_ACCESS, user_id: 'someone-else',
        tool: { name: 'masc_status', answer: 'allowed', permission: 'CanReadState', keeper: 'none' },
      })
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
      render(routed(AccountWorkspace, { subroute: 'members', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="u-member-3"]')).not.toBeNull()
    })
    const row = container.querySelector('[data-member-id="u-member-3"]')!
    expect(row.querySelector('[data-role="member"]')?.textContent).toContain('구성원')
    expect(row.querySelector('[data-testid="member-access"]')).toBeNull()
    expect(calls.some((c) => c.includes('/access'))).toBe(false)

    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="toggle-access"]')!)
    })
    await waitFor(() => {
      expect(row.querySelector('[data-testid="member-access-permissions"]')).not.toBeNull()
    })
    expect(row.querySelector('[data-permission="CanReadState"]')?.getAttribute('data-held')).toBe('yes')
    expect(row.querySelector('[data-permission="CanAdmin"]')?.getAttribute('data-held')).toBe('no')
    expect(row.querySelector('[data-testid="member-access-runtimes"]')?.textContent).toContain('rt-1')
    expect(row.querySelector('[data-testid="member-access-keepers"]')?.textContent).toContain('grimja')
    expect(row.querySelector('[data-testid="member-access-pats"]')?.textContent).toContain('2')
    expect(row.querySelector('[data-testid="world-access"] dd')?.getAttribute('data-decision')).toBe('allowed')

    const form = row.querySelector('[data-testid="member-access-tool-form"]')!
    const input = form.querySelector('input') as HTMLInputElement
    await act(async () => {
      fireEvent.input(input, { target: { value: 'masc_keeper_down' } })
    })
    await act(async () => {
      fireEvent.submit(form)
    })
    await waitFor(() => {
      expect(row.querySelector('[data-testid="member-access-tool-answer"]')).not.toBeNull()
    })
    const answer = row.querySelector('[data-testid="member-access-tool-answer"]')!
    expect(answer.getAttribute('data-answer')).toBe('outside_role')
    expect(answer.textContent).toContain('CanAdmin')
    expect(row.querySelector('[data-permission="CanReadState"]')?.getAttribute('data-held')).toBe('no')
    expect(row.querySelector('[data-testid="world-access"] dd')?.getAttribute('data-decision')).toBe('outside_permission_set')
    fireEvent.input(input, { target: { value: 'masc_status' } })
    expect(row.querySelector('[data-testid="member-access-tool-answer"]')).toBeNull()
    await act(async () => { fireEvent.submit(form) })
    await waitFor(() => expect(row.querySelector('[data-testid="member-access"] [role="alert"]')).not.toBeNull())
    expect(row.querySelector('[data-testid="world-access"]')).toBeNull()
    expect(row.querySelector('[data-testid="member-access-tool-answer"]')).toBeNull()

    // The same button closes it again.
    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="toggle-access"]')!)
    })
    expect(row.querySelector('[data-testid="member-access"]')).toBeNull()
  })

  it('shows dormant permission set notice on an Admin', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = init?.method ?? 'GET'
      if (url === '/api/v1/auth/members' && method === 'GET') {
        return jsonResp(wireMembers(wireMember('u-admin-1', { role: 'admin' })))
      }
      if (url === '/api/v1/auth/members/u-admin-1/access') {
        return jsonResp({
          ...MEMBER_ACCESS,
          user_id: 'u-admin-1',
          role: 'admin',
          permission_set: {
            permission_set_id: 'ps-1',
            name: '읽기만',
            applied: false,
            narrowed_permissions: [],
          },
        })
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
      render(routed(AccountWorkspace, { subroute: 'members', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="u-admin-1"]')).not.toBeNull()
    })
    const row = container.querySelector('[data-member-id="u-admin-1"]')!
    await act(async () => {
      fireEvent.click(row.querySelector('[data-action="toggle-access"]')!)
    })
    await waitFor(() => {
      expect(row.querySelector('[data-testid="member-access-permission-set"]')).not.toBeNull()
    })
    const banner = row.querySelector('[data-testid="member-access-permission-set"]')!
    expect(banner.getAttribute('data-applied')).toBe('no')
    expect(banner.textContent).toContain('읽기만')
    expect(banner.textContent).toContain('붙어 있으나 Admin 이라 쓰지 않음')
  })

  it('shows a model outside the permission set as closed, and who else uses which one', async () => {
    answering({
      'GET /api/v1/auth/members': () => answer(wireMembers(wireMember('u-member'))),
      'GET /api/v1/auth/members/u-member/access': () => answer(wireAccess({
        runtimes: [
          {
            runtime_id: 'rt-open',
            provider_account_id: 'pa-1',
            effects: ['invoke_model'],
            lent_to: [{ grant_id: 'g-1', user_id: 'u-borrower', effects: ['invoke_model'], expires_at_ms: null }],
          },
          { runtime_id: 'rt-closed', provider_account_id: 'pa-1', effects: [], outside_permission_set: true, lent_to: [] },
        ],
        borrowed_runtimes: [{ runtime_id: 'rt-borrowed', lender: 'u-lender', effects: ['invoke_model'], expires_at_ms: null }],
      })),
    })
    authSession.value = makeSignedInSession({ role: 'admin' })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'members', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(container.querySelector('[data-action="toggle-access"]')).not.toBeNull())
    await act(async () => { fireEvent.click(container.querySelector('[data-action="toggle-access"]')!) })
    const owned = await waitFor(() => {
      const cell = container.querySelector('[data-testid="member-access-runtimes"]')
      expect(cell).not.toBeNull()
      return cell!
    })
    expect(owned.querySelector('[data-outside-permission-set="yes"]')?.textContent).toContain('rt-closed')
    expect(owned.querySelector('[data-outside-permission-set="no"]')?.textContent).toContain('rt-open')
    const wholeIds = (cell: Element | null) => [...cell!.querySelectorAll('.ap-short-id code')].map((id) => id.getAttribute('title'))
    expect(wholeIds(owned)).toEqual(['u-borrower'])
    const borrowed = container.querySelector('[data-testid="member-access-borrowed"]')
    expect(borrowed?.textContent).toContain('rt-borrowed')
    expect(wholeIds(borrowed)).toEqual(['u-lender'])
  })
})

describe('프로필 tells a person how far they are narrowed', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  const open = async (role: 'admin' | 'worker', access: () => Response) => {
    const sent = answering({ [`GET ${OWN_ACCESS_PATH}`]: access })
    authSession.value = makeSignedInSession({ role, accountId: 'u-member' })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    return sent
  }
  const shown = () => container.querySelector('[data-testid="profile-permission-set"]')

  it.each([
    ['allowed', '#' + WORLD_LIVE_PATH],
    ['outside_permission_set', null],
    ['unknown_to_the_dashboard', null],
  ])('offers the current reader a way to the World only for a positive decision (%s)', async (decision, href) => {
    const sent = await open('worker', () => answer(wireAccess({
      world_access: { read_memory: decision, ask_observer: 'outside_role' },
    })))
    await waitFor(() => expect(container.querySelector('[data-testid="world-access"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="world-access"] a')?.getAttribute('href') ?? null).toBe(href)
    expect(sent.filter(({ route }) => route === 'GET ' + OWN_ACCESS_PATH)).toHaveLength(1)
  })

  it('names the set of a Member and what it closes', async () => {
    await open('worker', () => answer(wireAccess({
      permission_set: { permission_set_id: 'ps-1', name: '읽기만', applied: true, narrowed_permissions: ['CanVote'] },
      runtimes: [
        { runtime_id: 'rt-closed', provider_account_id: 'pa-1', effects: [], outside_permission_set: true, lent_to: [] },
        { runtime_id: 'rt-open', provider_account_id: 'pa-1', effects: ['invoke_model'], lent_to: [] },
      ],
    })))
    await waitFor(() => expect(shown()).not.toBeNull())
    expect(shown()?.textContent).toContain('읽기만')
    expect(shown()?.textContent).toContain(permissionWords('CanVote'))
    expect(shown()?.textContent).toContain('rt-closed')
    expect(shown()?.textContent).not.toContain('rt-open')
  })

  it('says nothing to a Member whom nothing narrows', async () => {
    await open('worker', () => answer(wireAccess()))
    await waitFor(() => expect(container.querySelector('[data-testid="account-profile-tab"]')).not.toBeNull())
    expect(shown()).toBeNull()
  })

  // Somebody whose every request is refused must not be told that nothing is wrong.
  it('says that it could not read it, and keeps the rest of the screen', async () => {
    await open('worker', () => answer({ error: 'the zone is uncertain' }, 503))
    await waitFor(() => expect(container.textContent).toContain('the zone is uncertain'))
    expect(container.querySelector('[data-testid="account-profile-tab"]')).not.toBeNull()
  })

  it('does not ask for an Admin, whom no set narrows', async () => {
    const sent = await open('admin', () => answer(wireAccess()))
    expect(sent.map(({ route }) => route)).not.toContain(`GET ${OWN_ACCESS_PATH}`)
  })
})
