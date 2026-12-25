// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { AccountWorkspace } from './index'
import { accessPath, decodeMemberAccess, toolAnswerWords } from './member-access'
import { decodeMembersList } from './wire'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

const MEMBER_ACCESS = {
  user_id: 'u-member-3',
  role: 'member',
  status: 'active',
  held: [],
  acts: true,
  permissions: [
    { name: 'CanReadState', held: true, tools: ['masc_status', 'masc_tasks'] },
    { name: 'CanAdmin', held: false, tools: ['masc_keeper_down'] },
  ],
  runtimes: [{ runtime_id: 'rt-1', provider_account_id: 'pa-1', effects: ['invoke_model', 'use_tool'] }],
  keepers: [{ engine_name: 'grimja', runtime_id: 'rt-1' }, { engine_name: 'idle-one', runtime_id: null }],
  open_pats: 2,
}

describe('one person access', () => {
  it('decodes the answer of the access route', () => {
    const access = decodeMemberAccess({
      ...MEMBER_ACCESS,
      tool: { name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin' },
    })
    expect(access.acts).toBe(true)
    expect(access.permissions.map((row) => [row.name, row.held, row.tools.length])).toEqual([
      ['CanReadState', true, 2],
      ['CanAdmin', false, 1],
    ])
    expect(access.runtimes[0]?.effects).toEqual(['invoke_model', 'use_tool'])
    expect(access.keepers[1]?.runtimeId).toBeNull()
    expect(access.openPats).toBe(2)
    expect(access.tool).toEqual({ name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin' })
    expect(decodeMemberAccess(MEMBER_ACCESS).tool).toBeNull()
  })

  it('refuses an answer whose shape is wrong', () => {
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, acts: 'yes' })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, open_pats: -1 })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, permissions: [{ name: 'CanVote', held: true, tools: [3] }] })).toThrow()
    expect(() => decodeMemberAccess({ ...MEMBER_ACCESS, keepers: [{ engine_name: '', runtime_id: null }] })).toThrow()
  })

  it('keeps an answer it does not know as unrecognised', () => {
    const access = decodeMemberAccess({ ...MEMBER_ACCESS, tool: { name: 'x', answer: 'maybe', permission: null } })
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
    const [player] = decodeMembersList({
      members: [{ user_id: 'u-p', identity: { provider: 'google', sub: 's' }, role: 'player', status: 'active', held: [] }],
    })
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
        return jsonResp({
          members: [
            { user_id: 'u-admin-1', identity: { provider: 'google', sub: 'sub-admin-1' }, role: 'admin', status: 'active', held: [] },
            { user_id: 'u-member-3', identity: { provider: 'github', user_id: 999 }, role: 'member', status: 'active', held: [] },
          ],
        })
      }
      if (url === '/api/v1/auth/members/u-member-3/access') return jsonResp(MEMBER_ACCESS)
      if (url === '/api/v1/auth/members/u-member-3/access?tool=masc_keeper_down') {
        return jsonResp({ ...MEMBER_ACCESS, tool: { name: 'masc_keeper_down', answer: 'outside_role', permission: 'CanAdmin' } })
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
        return jsonResp({
          members: [
            { user_id: 'u-admin-1', identity: { provider: 'google', sub: 'sub-admin-1' }, role: 'admin', status: 'active', held: [] },
          ],
        })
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
})
