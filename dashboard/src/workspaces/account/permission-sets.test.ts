// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ROUTE } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { MembersTab } from './members-tab'
import { PermissionSetsTab } from './permission-sets-tab'
import {
  decodeCreatedPermissionSet,
  decodePermissionSetsList,
  serializePermissionSetDraft,
} from './wire'

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

/** What the server says a set can be made of, beside the sets. */
const OFFERED = {
  member_permissions: ['CanReadState', 'CanVote'],
  effects: ['invoke_model', 'read_state'],
}

function emptyResp(status = 204): Response {
  return new Response(null, { status })
}

describe('Permission Sets wire & Dashboard UI (RFC #57350 L6)', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    viewportWidth.value = 1280
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1', csrfToken: 'csrf-tok' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('resolves /account/permission-sets as admin-only subroute', () => {
    const resolved = resolveRoute(`#${ROUTE.accountPermissionSets}`)
    expect(resolved.workspace).toBe('account')
    expect(resolved.subroute).toBe('permission-sets')
    expect(resolved.access).toBe('admin')
  })

  it('sends a set with exact key order, no repeats, sorted scope, and no channels', () => {
    const payload = serializePermissionSetDraft({
      name: '  읽기만  ',
      permissions: ['CanVote', 'CanReadState', 'CanVote', 'CanAddTask'],
      runtimes: ['rt-b', 'rt-a', 'rt-b'],
      allowedEffects: ['use_tool', 'invoke_model', 'read_state', 'invoke_model'],
    })

    expect(Object.keys(payload)).toEqual(['name', 'permissions', 'scope'])
    expect(Object.keys(payload.scope)).toEqual(['runtimes', 'allowed_effects'])
    expect('channels' in payload.scope).toBe(false)
    expect(payload).toEqual({
      name: '읽기만',
      permissions: ['CanVote', 'CanReadState', 'CanAddTask'],
      scope: {
        runtimes: ['rt-a', 'rt-b'],
        allowed_effects: ['invoke_model', 'read_state', 'use_tool'],
      },
    })

    expect(() => serializePermissionSetDraft({
      name: '   ',
      permissions: [],
      runtimes: 'all',
      allowedEffects: 'all',
    })).toThrow()

    expect(() => serializePermissionSetDraft({
      name: 'bad\nname',
      permissions: [],
      runtimes: 'all',
      allowedEffects: 'all',
    })).toThrow()

    expect(() => serializePermissionSetDraft({
      name: 'dot-rt',
      permissions: ['CanReadState'],
      runtimes: ['.'],
      allowedEffects: 'all',
    })).toThrow()

    expect(() => serializePermissionSetDraft({
      name: 'dotdot-rt',
      permissions: ['CanReadState'],
      runtimes: ['..'],
      allowedEffects: 'all',
    })).toThrow()

    const longId = 'r'.repeat(200)
    expect(serializePermissionSetDraft({
      name: 'long-rt',
      permissions: ['CanReadState'],
      runtimes: [longId],
      allowedEffects: 'all',
    }).scope.runtimes).toEqual([longId])
  })

  it('decodes permission sets strictly and rejects channels or duplicates', () => {
    const decoded = decodePermissionSetsList({
      ...OFFERED,
      permission_sets: [
        {
          permission_set_id: 'ps-1',
          name: '읽기만',
          permissions: ['CanReadState'],
          scope: { runtimes: 'all', allowed_effects: ['read_state'] },
          holders: ['member-1'],
          created_at_ms: 1_700_000_000_000,
          revised_at_ms: 1_700_000_001_000,
        },
      ],
    })
    expect(decoded.sets).toHaveLength(1)
    expect(decoded.sets[0]?.scope.allowedEffects).toEqual(['read_state'])
    expect(decoded.memberPermissions).toEqual(OFFERED.member_permissions)
    expect(decoded.effects).toEqual(OFFERED.effects)
    expect(() => decodePermissionSetsList({ permission_sets: [] })).toThrow(/member_permissions/)
    expect(decodeCreatedPermissionSet({ permission_set_id: 'ps-2' })).toBe('ps-2')

    expect(() => decodePermissionSetsList({
      ...OFFERED,
      permission_sets: [
        {
          permission_set_id: 'ps-1',
          name: 'bad',
          permissions: [],
          scope: { runtimes: 'all', channels: 'all', allowed_effects: 'all' },
          holders: [],
          created_at_ms: 1,
          revised_at_ms: 1,
        },
      ],
    })).toThrow(/channels/i)

    expect(() => decodePermissionSetsList({
      ...OFFERED,
      permission_sets: [
        {
          permission_set_id: 'dup',
          name: 'a',
          permissions: [],
          scope: { runtimes: 'all', allowed_effects: 'all' },
          holders: [],
          created_at_ms: 1,
          revised_at_ms: 1,
        },
        {
          permission_set_id: 'dup',
          name: 'b',
          permissions: [],
          scope: { runtimes: 'all', allowed_effects: 'all' },
          holders: [],
          created_at_ms: 1,
          revised_at_ms: 1,
        },
      ],
    })).toThrow(/Duplicate/)
  })

  it('renders sets, disables delete when held, and supports create/revise/delete', async () => {
    interface WireSet {
      permission_set_id: string
      name: string
      permissions: string[]
      scope: { runtimes: 'all' | string[]; allowed_effects: 'all' | string[] }
      holders: string[]
      created_at_ms: number
      revised_at_ms: number
    }
    let sets: WireSet[] = [
      {
        permission_set_id: 'ps-held',
        name: '읽기만',
        permissions: ['CanReadState'],
        scope: { runtimes: 'all', allowed_effects: ['read_state'] },
        holders: ['alice'],
        created_at_ms: 1_700_000_000_000,
        revised_at_ms: 1_700_000_000_000,
      },
      {
        permission_set_id: 'ps-free',
        name: '임시 묶음',
        permissions: ['CanReadState', 'CanVote'],
        scope: { runtimes: ['rt-1'], allowed_effects: ['read_state'] },
        holders: [],
        created_at_ms: 1_700_000_000_000,
        revised_at_ms: 1_700_000_000_000,
      },
    ]
    const sent: Array<{ method: string; url: string; body: string | null }> = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      const body = typeof init?.body === 'string' ? init.body : null
      sent.push({ method, url, body })
      if (method === 'GET' && url === '/api/v1/auth/permission-sets') {
        return jsonResp({ ...OFFERED, permission_sets: sets })
      }
      if (method === 'POST' && url === '/api/v1/auth/permission-sets') {
        const parsed = JSON.parse(body ?? '{}') as {
          name: string
          permissions: string[]
          scope: { runtimes: 'all' | string[]; allowed_effects: 'all' | string[] }
        }
        sets = [
          ...sets,
          {
            permission_set_id: 'ps-new',
            name: parsed.name,
            permissions: parsed.permissions,
            scope: parsed.scope,
            holders: [],
            created_at_ms: 1_700_000_002_000,
            revised_at_ms: 1_700_000_002_000,
          },
        ]
        return jsonResp({ permission_set_id: 'ps-new' })
      }
      if (method === 'PUT' && url === '/api/v1/auth/permission-sets/ps-free') {
        const parsed = JSON.parse(body ?? '{}') as {
          name: string
          permissions: string[]
          scope: { runtimes: 'all' | string[]; allowed_effects: 'all' | string[] }
        }
        sets = sets.map((s) => (s.permission_set_id === 'ps-free'
          ? { ...s, name: parsed.name, permissions: parsed.permissions, scope: parsed.scope }
          : s))
        return emptyResp(204)
      }
      if (method === 'DELETE' && url === '/api/v1/auth/permission-sets/ps-free') {
        sets = sets.filter((s) => s.permission_set_id !== 'ps-free')
        return emptyResp(204)
      }
      return jsonResp({ error: `unexpected ${method} ${url}` }, 404)
    }))

    act(() => { render(h(PermissionSetsTab, {}), { container }) })

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-held"]')).not.toBeNull()
    })

    // Held set delete button is disabled (RFC §8 Q6).
    const heldDel = container.querySelector('[data-permission-set-id="ps-held"] [data-action="open-delete-permission-set"]') as HTMLButtonElement
    expect(heldDel.disabled).toBe(true)

    // The form is a column, so it takes the column variant: the row variant aligns a column's children to the right.
    expect(container.querySelector('[data-testid="permission-set-form"]')!.classList.contains('ap-inline-panel--col')).toBe(true)

    // Create a new read-only set via preset.
    const nameInput = container.querySelector('[data-field="permission-set-name"]') as HTMLInputElement
    fireEvent.click(container.querySelector('[data-action="preset-read-only"]')!)
    fireEvent.input(nameInput, { target: { value: '관측 전용' } })
    fireEvent.submit(container.querySelector('[data-testid="permission-set-form"]')!)

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-new"]')).not.toBeNull()
    })
    const postCall = sent.find((c) => c.method === 'POST' && c.url === '/api/v1/auth/permission-sets')
    expect(postCall?.body).toBe(
      '{"name":"관측 전용","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":["read_state"]}}',
    )

    // Edit & revise ps-free.
    fireEvent.click(container.querySelector('[data-permission-set-id="ps-free"] [data-action="edit-permission-set"]')!)
    const editInput = container.querySelector('[data-field="permission-set-name"]') as HTMLInputElement
    expect(editInput.value).toBe('임시 묶음')
    fireEvent.input(editInput, { target: { value: '수정된 묶음' } })
    fireEvent.submit(container.querySelector('[data-testid="permission-set-form"]')!)

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-free"]')?.textContent).toContain('수정된 묶음')
    })

    // Delete unheld ps-free with two-step confirmation.
    fireEvent.click(container.querySelector('[data-permission-set-id="ps-free"] [data-action="open-delete-permission-set"]')!)
    fireEvent.click(container.querySelector('[data-permission-set-id="ps-free"] [data-action="confirm-delete-permission-set"]')!)

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-free"]')).toBeNull()
    })
  })

  it('offers the permissions and effects the server names, one this screen has no word for included', async () => {
    const sent: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        sent.push(String(init.body))
        return jsonResp({ permission_set_id: 'ps-new' })
      }
      return jsonResp({
        permission_sets: [],
        member_permissions: ['CanReadState', 'CanFromANewerServer'],
        effects: ['effect_from_a_newer_server', 'read_state'],
      })
    }))
    act(() => { render(h(PermissionSetsTab, {}), { container }) })
    await waitFor(() => expect(container.querySelector('[data-testid="permission-set-form"]')).not.toBeNull())

    fireEvent.click(container.querySelector('[data-permission="CanReadState"]')!)
    fireEvent.click(container.querySelector('input[name="ps-effect-mode"][value="only"]')!)
    fireEvent.click(container.querySelector('[data-effect="read_state"]')!)
    fireEvent.input(container.querySelector('[data-field="permission-set-name"]')!, { target: { value: '새 권한만' } })
    fireEvent.submit(container.querySelector('[data-testid="permission-set-form"]')!)

    await waitFor(() => expect(sent).toHaveLength(1))
    expect(JSON.parse(sent[0]!)).toEqual({
      name: '새 권한만',
      permissions: ['CanFromANewerServer'],
      scope: { runtimes: 'all', allowed_effects: ['effect_from_a_newer_server'] },
    })
  })

  it('draws no form to fill in while it could not read what a set can be made of', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResp({ error: 'the log is unreadable' }, 503)))
    act(() => { render(h(PermissionSetsTab, {}), { container }) })
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="permission-set-form"]')).toBeNull()
  })

  it('shows attached/dormant badges on member rows and attaches/detaches sets (hiding controls for Players)', async () => {
    let holdersReadOnly = ['member-attached', 'admin-dormant']
    const sent: Array<{ method: string; url: string; body: string | null }> = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      const body = typeof init?.body === 'string' ? init.body : null
      sent.push({ method, url, body })
      if (method === 'GET' && url === '/api/v1/auth/members') {
        return jsonResp({
          members: [
            { user_id: 'admin-dormant', identity: { provider: 'github', user_id: 1 }, role: 'admin', status: 'active', held: [] },
            { user_id: 'member-attached', identity: { provider: 'github', user_id: 2 }, role: 'member', status: 'active', held: [] },
            { user_id: 'member-free', identity: { provider: 'github', user_id: 3 }, role: 'member', status: 'active', held: [] },
            { user_id: 'guest-player', identity: { provider: 'google', sub: 'g-4' }, role: 'player', status: 'active', held: [] },
          ],
        })
      }
      if (method === 'GET' && url === '/api/v1/auth/permission-sets') {
        return jsonResp({
          ...OFFERED,
          permission_sets: [
            {
              permission_set_id: 'ps-ro',
              name: '읽기만',
              permissions: ['CanReadState'],
              scope: { runtimes: 'all', allowed_effects: ['read_state'] },
              holders: holdersReadOnly,
              created_at_ms: 1_700_000_000_000,
              revised_at_ms: 1_700_000_000_000,
            },
          ],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/members/member-free/permission-set') {
        holdersReadOnly = [...holdersReadOnly, 'member-free']
        return emptyResp(204)
      }
      if (method === 'DELETE' && url === '/api/v1/auth/members/admin-dormant/permission-set') {
        holdersReadOnly = holdersReadOnly.filter((h) => h !== 'admin-dormant')
        return emptyResp(204)
      }
      return jsonResp({ error: `unexpected ${method} ${url}` }, 404)
    }))

    act(() => { render(h(MembersTab, {}), { container }) })

    await waitFor(() => {
      expect(container.querySelector('[data-member-id="member-attached"] [data-member-permission-set="ps-ro"]')).not.toBeNull()
    })

    // Member badge
    expect(container.querySelector('[data-member-id="member-attached"] [data-member-permission-set="ps-ro"]')?.textContent?.trim()).toBe('묶음: 읽기만')
    // Admin dormant badge (RFC §2.2)
    expect(container.querySelector('[data-member-id="admin-dormant"] [data-member-permission-set="ps-ro"]')?.textContent?.trim()).toBe('묶음: 읽기만 (관리자라 쓰지 않음)')
    // Player has no badge or attach/detach controls
    const playerRow = container.querySelector('[data-member-id="guest-player"]')!
    expect(playerRow.querySelector('[data-member-permission-set]')).toBeNull()
    expect(playerRow.querySelector('[data-action="attach-permission-set"]')).toBeNull()
    expect(playerRow.querySelector('[data-action="detach-permission-set"]')).toBeNull()

    // Attach to unattached member
    fireEvent.click(container.querySelector('[data-member-id="member-free"] [data-action="attach-permission-set"]')!)
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="member-free"] [data-member-permission-set="ps-ro"]')).not.toBeNull()
    })
    expect(sent.find((c) => c.url === '/api/v1/auth/members/member-free/permission-set')?.body).toBe('{"permission_set_id":"ps-ro"}')

    // Detach dormant set from Admin
    fireEvent.click(container.querySelector('[data-member-id="admin-dormant"] [data-action="detach-permission-set"]')!)
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="admin-dormant"] [data-member-permission-set="ps-ro"]')).toBeNull()
    })
  })
})
