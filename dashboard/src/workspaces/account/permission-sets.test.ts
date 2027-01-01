// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ROUTE } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { MembersTab } from './members-tab'
import { wireMember, wireMembers, wirePermissionSet, wirePermissionSets } from './members.test-fixture'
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
    const wire = wirePermissionSets(
      wirePermissionSet('ps-1', { scope: { runtimes: 'all', allowed_effects: ['read_state'] } }),
    )
    const decoded = decodePermissionSetsList(wire)
    expect(decoded.sets).toHaveLength(1)
    expect(decoded.sets[0]?.scope.allowedEffects).toEqual(['read_state'])
    expect(decoded.memberPermissions).toEqual(wire.member_permissions)
    expect(decoded.effects).toEqual(wire.effects)
    expect(decoded.readOnly).toEqual(wire.read_only)
    expect(() => decodePermissionSetsList({ ...wire, effects: ['read_state', 'read_state'] })).toThrow()
    expect(() => decodePermissionSetsList(wirePermissionSets(
      wirePermissionSet('bad', { permissions: ['CanReadState', 'CanReadState'] }),
    ))).toThrow()
    expect(() => decodePermissionSetsList({ permission_sets: [] })).toThrow(/member_permissions/)
    expect(decodeCreatedPermissionSet({ permission_set_id: 'ps-2' })).toBe('ps-2')

    expect(() => decodePermissionSetsList(wirePermissionSets(
      wirePermissionSet('ps-1', { scope: { runtimes: 'all', channels: 'all', allowed_effects: 'all' } }),
    ))).toThrow(/channels/i)

    expect(() => decodePermissionSetsList(wirePermissionSets(
      wirePermissionSet('dup', { name: 'a' }),
      wirePermissionSet('dup', { name: 'b' }),
    ))).toThrow(/Duplicate/)

    for (const member of ['open_invitations', 'open_registrations', 'revocation_pending']) {
      expect(() => decodePermissionSetsList(wirePermissionSets(wirePermissionSet('ps-1', { [member]: undefined })))).toThrow()
    }
  })

  it('renders sets, disables delete when held, and supports create/revise/delete', async () => {
    let sets = [
      wirePermissionSet('ps-held', { holders: ['alice'] }),
      wirePermissionSet('ps-free', { name: '임시 묶음' }),
    ]
    const sent: Array<{ method: string; url: string; body: string | null }> = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      const body = typeof init?.body === 'string' ? init.body : null
      sent.push({ method, url, body })
      if (method === 'GET' && url === '/api/v1/auth/permission-sets') {
        return jsonResp(wirePermissionSets(...sets))
      }
      if (method === 'POST' && url === '/api/v1/auth/permission-sets') {
        sets = [...sets, wirePermissionSet('ps-new', JSON.parse(body!) as Record<string, unknown>)]
        return jsonResp({ permission_set_id: 'ps-new' })
      }
      if (method === 'PUT' && url === '/api/v1/auth/permission-sets/ps-free') {
        const saved = JSON.parse(body!) as Record<string, unknown>
        sets = sets.map((s) => (s.permission_set_id === 'ps-free' ? { ...s, ...saved } : s))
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

    // Create a new read-only set via preset.
    const nameInput = container.querySelector('[data-field="permission-set-name"]') as HTMLInputElement
    fireEvent.click(container.querySelector('[data-action="preset-read-only"]')!)
    fireEvent.input(nameInput, { target: { value: '관측 전용' } })
    fireEvent.submit(container.querySelector('[data-testid="permission-set-form"]')!)

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-new"]')).not.toBeNull()
    })
    const postCall = sent.find((c) => c.method === 'POST' && c.url === '/api/v1/auth/permission-sets')
    expect(shellToasts.value.at(-1)?.tone).toBe('success')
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

    expect(shellToasts.value.filter(toast => toast.tone === 'success')).toHaveLength(2)

    // Delete unheld ps-free with two-step confirmation.
    fireEvent.click(container.querySelector('[data-permission-set-id="ps-free"] [data-action="open-delete-permission-set"]')!)
    fireEvent.click(container.querySelector('[data-permission-set-id="ps-free"] [data-action="confirm-delete-permission-set"]')!)

    await waitFor(() => {
      expect(container.querySelector('[data-permission-set-id="ps-free"]')).toBeNull()
    })
    expect(shellToasts.value.filter(toast => toast.tone === 'success')).toHaveLength(3)
  })

  const preset = () => container.querySelector<HTMLButtonElement>('[data-action="preset-read-only"]')!
  const save = () => container.querySelector<HTMLButtonElement>('[data-action="save-permission-set"]')!
  const setName = (name: string) => fireEvent.input(container.querySelector('[data-field="permission-set-name"]')!, {
    target: { value: name },
  })
  const submit = () => fireEvent.submit(container.querySelector('[data-testid="permission-set-form"]')!)
  const click = (action: string) => fireEvent.click(container.querySelector(`[data-action="${action}"]`)!)
  const mount = async () => {
    act(() => { render(h(PermissionSetsTab, {}), { container }) })
    await waitFor(() => expect(save()?.disabled).toBe(false))
  }

  it.each([
    undefined,
    { permission: 'unlisted', effect: 'read_state' },
    { permission: 'CanReadState', effect: 'unlisted' },
  ])('keeps manual choices without inventing a read-only preset (%o)', async read_only => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResp({ ...wirePermissionSets(), read_only })))
    await mount()
    expect(preset().disabled).toBe(true)
    fireEvent.click(preset())
    expect(container.querySelector<HTMLInputElement>('[data-permission="CanVote"]')?.checked).toBe(true)
    expect(save().disabled).toBe(false)
  })

  it('uses the preset offered in this catalogue, not the labels of another server', async () => {
    const posted: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        posted.push(JSON.parse(String(init.body)))
        return jsonResp({ error: 'taken' }, 409)
      }
      return jsonResp({
        permission_sets: [], member_permissions: ['ReadHere', 'DoMore'], effects: ['look', 'change'],
        read_only: { permission: 'ReadHere', effect: 'look' },
      })
    }))
    await mount()
    fireEvent.click(preset())
    setName('observe')
    await act(async () => { submit() })
    expect(posted).toEqual([{ name: 'observe', permissions: ['ReadHere'], scope: { runtimes: 'all', allowed_effects: ['look'] } }])
  })

  it.each([
    ['accepted', 202, {}],
    ['another effect', 200, { scope: { runtimes: 'all', allowed_effects: [] } }],
    ['pending change', 200, { revocation_pending: true }],
    ['more permissions', 200, { permissions: ['CanReadState', 'CanVote'] }],
  ] as const)('checks the newly named record before claiming creation (%s)', async (_what, status, changes) => {
    const methods: string[] = []
    let made = false
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      methods.push(init?.method ?? 'GET')
      if (init?.method === 'POST') {
        made = true
        return jsonResp({ permission_set_id: 'ps-new' }, status)
      }
      return jsonResp(made ? wirePermissionSets(wirePermissionSet('ps-new', {
        name: 'observer', permissions: ['CanReadState'], scope: { runtimes: 'all', allowed_effects: ['read_state'] },
        ...changes,
      })) : wirePermissionSets())
    }))
    await mount()
    fireEvent.click(preset())
    setName('observer')
    await act(async () => { submit(); submit() })
    await waitFor(() => expect(container.querySelector('[data-permission-set-id="ps-new"]')).not.toBeNull())
    expect(shellToasts.value).toHaveLength(0)
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(container.querySelector<HTMLInputElement>('[data-field="permission-set-name"]')?.value).toBe('observer')
    expect(methods).toEqual(['GET', 'POST', 'GET'])
  })

  it.each(['revise', 'delete'] as const)('rechecks a provisional %s but blocks another write until the list is readable', async action => {
    const methods: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      methods.push(init?.method ?? 'GET')
      if (init?.method === 'PUT' || init?.method === 'DELETE') return jsonResp({ ok: true }, 202)
      if (methods.length === 3) return jsonResp({ error: 'offline' }, 503)
      return jsonResp(wirePermissionSets(wirePermissionSet('ps-existing')))
    }))
    await mount()
    if (action === 'revise') {
      click('edit-permission-set')
      setName('new name')
      await act(async () => { submit() })
    } else {
      click('open-delete-permission-set')
      await act(async () => { click('confirm-delete-permission-set') })
      expect(container.querySelector('[data-action="confirm-delete-permission-set"]')).toBeNull()
    }
    await waitFor(() => expect(container.textContent).toContain('offline'))
    expect(shellToasts.value).toHaveLength(0)
    expect(save().disabled).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-action="open-delete-permission-set"]')?.disabled).toBe(true)
    await act(async () => { submit() })
    expect(methods).toEqual(['GET', action === 'revise' ? 'PUT' : 'DELETE', 'GET'])
    fireEvent.click(container.querySelector('.refresh-btn')!)
    await waitFor(() => expect(save().disabled).toBe(false))
  })

  it('withdraws an old delete confirmation and stops an old edit when the definition changed at the same millisecond', async () => {
    const methods: string[] = []
    let current = wirePermissionSet('ps-old')
    vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      methods.push(init?.method ?? 'GET')
      return jsonResp(wirePermissionSets(current))
    }))
    await mount()
    click('edit-permission-set')
    setName('my edit')
    click('open-delete-permission-set')
    expect(container.querySelector('[data-action="confirm-delete-permission-set"]')).not.toBeNull()
    current = wirePermissionSet('ps-old', { permissions: ['CanVote'] })
    fireEvent.click(container.querySelector('.refresh-btn')!)
    await waitFor(() => expect(container.querySelector('[data-action="confirm-delete-permission-set"]')).toBeNull())
    await waitFor(() => expect(container.querySelector('[data-action="edit-permission-set"]')).not.toBeNull())
    expect(save().disabled).toBe(true)
    await act(async () => { submit() })
    expect(methods).toEqual(['GET', 'GET'])
    click('edit-permission-set')
    expect(save().disabled).toBe(false)
    expect(container.querySelector<HTMLInputElement>('[data-permission="CanVote"]')?.checked).toBe(true)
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

  it('says who still comes in with a set, and does not offer to delete it until then', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResp(wirePermissionSets(
      wirePermissionSet('ps-invited', { open_invitations: 2 }),
      wirePermissionSet('ps-listed', { open_registrations: 1 }),
      wirePermissionSet('ps-free'),
    ))))
    act(() => { render(h(PermissionSetsTab, {}), { container }) })
    const row = (id: string) => container.querySelector(`[data-permission-set-id="${id}"]`)
    await waitFor(() => expect(row('ps-free')).not.toBeNull())
    const deletable = (id: string) => !row(id)!.querySelector<HTMLButtonElement>('[data-action="open-delete-permission-set"]')!.disabled
    const block = (id: string) => row(id)!.querySelector('[data-testid="permission-set-deletion-block"]')
    for (const id of ['ps-invited', 'ps-listed']) {
      expect(deletable(id)).toBe(false)
      expect(block(id)).not.toBeNull()
    }
    expect(deletable('ps-free')).toBe(true)
    expect(block('ps-free')).toBeNull()
  })

  it('marks only the set whose last change did not reach the record', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResp(wirePermissionSets(
      wirePermissionSet('ps-pending', { revocation_pending: true }),
      wirePermissionSet('ps-fine'),
    ))))
    act(() => { render(h(PermissionSetsTab, {}), { container }) })
    await waitFor(() => expect(container.querySelector('[data-permission-set-id="ps-pending"]')).not.toBeNull())
    const marked = [...container.querySelectorAll('[data-testid="permission-set-pending"]')]
      .map((mark) => mark.closest('[data-permission-set-id]')?.getAttribute('data-permission-set-id'))
    expect(marked).toEqual(['ps-pending'])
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
        return jsonResp(wireMembers(
          wireMember('admin-dormant', { role: 'admin' }),
          wireMember('member-attached'),
          wireMember('member-free'),
          wireMember('guest-player', { role: 'player' }),
        ))
      }
      if (method === 'GET' && url === '/api/v1/auth/permission-sets') {
        return jsonResp(wirePermissionSets(wirePermissionSet('ps-ro', { name: '읽기만', holders: holdersReadOnly })))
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
    expect(playerRow.querySelector('[data-action="open-detach-permission-set"]')).toBeNull()

    // Even a single available set requires a choice.
    const free = container.querySelector('[data-member-id="member-free"]')!
    expect(free.querySelector<HTMLButtonElement>('[data-action="attach-permission-set"]')?.disabled).toBe(true)
    fireEvent.change(free.querySelector('[data-action="select-permission-set"]')!, { target: { value: 'ps-ro' } })
    await waitFor(() => expect(free.querySelector<HTMLButtonElement>('[data-action="attach-permission-set"]')?.disabled).toBe(false))
    fireEvent.click(container.querySelector('[data-member-id="member-free"] [data-action="attach-permission-set"]')!)
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="member-free"] [data-member-permission-set="ps-ro"]')).not.toBeNull()
    })
    expect(sent.find((c) => c.url === '/api/v1/auth/members/member-free/permission-set')?.body).toBe('{"permission_set_id":"ps-ro"}')

    // Detach dormant set from Admin, which waits for a second click.
    fireEvent.click(container.querySelector('[data-member-id="admin-dormant"] [data-action="open-detach-permission-set"]')!)
    expect(sent.some((c) => c.method === 'DELETE')).toBe(false)
    fireEvent.click(container.querySelector('[data-member-id="admin-dormant"] [data-action="confirm-detach-permission-set"]')!)
    await waitFor(() => {
      expect(container.querySelector('[data-member-id="admin-dormant"] [data-member-permission-set="ps-ro"]')).toBeNull()
    })
  })
})
