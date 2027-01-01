// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import * as identifiers from '../../lib/uuid'
import { authSession, bumpSessionEpoch, registerWorkspaceTargets, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { answer, answering, writes } from './credentials.test-fixture'
import { wirePermissionSet, wirePermissionSets } from './members.test-fixture'
import { AccountWorkspace } from './index'

const REQUEST_ID = '0198a4b0-0000-7000-8000-000000000001'
const ADMIN = 'u-admin'
const INVITES = '/api/v1/auth/invites'
const ALLOW = '/api/v1/auth/allowlist'
const SET = { permission_set_id: 'read', name: 'Read' }
const LINK = '/accounts/invite#' + 'a1'.repeat(32)
const INVITE = {
  invite_id: REQUEST_ID, role: 'member', issuer: { kind: 'admin', user_id: ADMIN },
  status: 'open', permission_set: SET, expires_at_ms: Date.now() + 60_000,
}
const ISSUED = { invite_id: INVITE.invite_id, role: INVITE.role, expires_at_ms: INVITE.expires_at_ms, link: LINK }
const ENTRY = {
  registration_id: 'reg-new', registrar: ADMIN, status: 'open',
  identity: { provider: 'google', sub: 'person-1' }, permission_set: SET,
}

describe('Invitation and allowlist changes', () => {
  let container: HTMLDivElement
  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    vi.spyOn(identifiers, 'tryUuidV7').mockReturnValue(REQUEST_ID)
    authSession.value = makeSignedInSession({ accountId: ADMIN, role: 'admin' })
  })
  afterEach(() => {
    render(null, { container })
    container.remove()
    bumpSessionEpoch()
    sessionStorage.clear()
    vi.restoreAllMocks()
  })

  const form = () => container.querySelector('form')!
  const submit = () => form().querySelector<HTMLButtonElement>('button[type="submit"]')!
  const alert = () => container.querySelector('[role="alert"]')
  const link = () => container.querySelector('[data-testid="issued-invite-link"] code')
  const identifier = () => form().querySelector<HTMLInputElement>('input')!
  const send = () => act(async () => {
    fireEvent.submit(form())
    fireEvent.submit(form())
  })
  async function open(subroute: 'invites' | 'allowlist', answers: Record<string, () => Response | Promise<Response>>) {
    const sent = answering({
      'GET /api/v1/auth/permission-sets': () => answer(wirePermissionSets(wirePermissionSet('read'))),
      ...answers,
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute, onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(form().querySelector('option[value="read"]')).not.toBeNull())
    await act(async () => {
      fireEvent.change(form().querySelector('[name="permission_set_id"]')!, { target: { value: 'read' } })
      if (subroute === 'allowlist') fireEvent.input(identifier(), { target: { value: 'person-1' } })
    })
    return sent
  }

  it('shows the one-time link only after a matching fresh row, then retires it on confirmed revocation', async () => {
    let reads = 0
    let release!: (answer: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => ++reads === 2 ? pending : answer({ invites: [] }),
      [`POST ${INVITES}`]: () => answer(ISSUED),
      [`DELETE ${INVITES}/${REQUEST_ID}`]: () => new Response(null, { status: 204 }),
    })
    await send()
    await waitFor(() => expect(reads).toBe(2))
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(submit().disabled).toBe(true)
    await act(async () => { release(answer({ invites: [INVITE] })) })
    await waitFor(() => expect(link()?.textContent).toBe(window.location.origin + LINK))
    expect(shellToasts.value.at(-1)?.tone).toBe('success')
    await act(async () => { fireEvent.click(container.querySelector('[data-invite-id] > button')!) })
    await waitFor(() => expect(link()).toBeNull())
    expect(writes(sent)).toEqual([`POST ${INVITES}`, `DELETE ${INVITES}/${REQUEST_ID}`])
    expect(submit().disabled).toBe(false)
  })

  it.each([
    ['provisional', 202, ISSUED, INVITE],
    ['different attempt', 200, { ...ISSUED, invite_id: 'inv-other' }, INVITE],
    ['role in answer', 200, { ...ISSUED, role: 'admin' }, INVITE],
    ['different site', 200, { ...ISSUED, link: 'https://example.org' + LINK }, INVITE],
    ['unrestricted', 200, ISSUED, { ...INVITE, permission_set: null }],
    ['different issuer', 200, ISSUED, { ...INVITE, issuer: { kind: 'admin', user_id: 'other' } }],
    ['different expiry', 200, ISSUED, { ...INVITE, expires_at_ms: INVITE.expires_at_ms + 1 }],
    ['different status', 200, ISSUED, { ...INVITE, status: 'revoked' }],
  ] as const)('does not reveal a link under a doubtful grant (%s)', async (_what, status, issued, row) => {
    let created = false
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => answer({ invites: created ? [row] : [] }),
      [`POST ${INVITES}`]: () => { created = true; return answer(issued, status) },
    })
    await send()
    await waitFor(() => expect(container.querySelector(`[data-invite-id="${REQUEST_ID}"]`)).not.toBeNull())
    expect(alert()).not.toBeNull()
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([`POST ${INVITES}`])
  })

  it('compares the latest row when a refresh supersedes the confirmation read', async () => {
    let reads = 0
    let release!: (answer: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => {
        reads++
        if (reads === 2) return pending
        return answer({ invites: reads === 1 ? [] : [{ ...INVITE, status: 'revoked' }] })
      },
      [`POST ${INVITES}`]: () => answer(ISSUED),
    })
    await send()
    await waitFor(() => expect(reads).toBe(2))
    await act(async () => { fireEvent.click(container.querySelector('section .refresh-btn')!) })
    await waitFor(() => expect(reads).toBe(3))
    await act(async () => { release(answer({ invites: [INVITE] })) })
    await waitFor(() => expect(alert()).not.toBeNull())
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([`POST ${INVITES}`])
  })

  const reopen = async () => {
    await act(async () => { render(null, { container }) })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'invites', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
  }

  it.each(['stay', 'reopen', 'restore'] as const)('retains a timed-out attempt through an empty read until it appears (%s)', async mode => {
    let saved = false
    let late!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { late = resolve })
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => answer({ invites: saved ? [INVITE] : [] }),
      [`POST ${INVITES}`]: () => pending,
    })
    vi.useFakeTimers()
    try {
      await send()
      await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS) })
    } finally {
      vi.useRealTimers()
    }
    await waitFor(() => expect(container.querySelector('[data-testid="invite-waiting"]')).not.toBeNull())
    expect(sent.filter(r => r.route === `GET ${INVITES}`)).toHaveLength(2)
    if (mode === 'restore') {
      await act(async () => { render(null, { container }); bumpSessionEpoch() })
    }
    if (mode !== 'stay') await reopen()
    expect(submit().disabled).toBe(true)
    expect(container.querySelector('[data-testid="invite-waiting"]')?.textContent).toContain(REQUEST_ID)
    await send()
    expect(writes(sent)).toEqual([`POST ${INVITES}`])
    saved = true
    await act(async () => { late(answer(ISSUED)) })
    expect(link()).toBeNull()
    expect(submit().disabled).toBe(true)
    await act(async () => { fireEvent.click(container.querySelector('section .refresh-btn')!) })
    await waitFor(() => expect(submit().disabled).toBe(false))
    expect(container.querySelector('[data-testid="invite-waiting"]')).toBeNull()
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([`POST ${INVITES}`])
  })

  it('retries only on explicit choice with the old address and grant, even when the form remounted', async () => {
    let requests = 0
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => answer({ invites: requests === 2 ? [INVITE] : [] }),
      [`POST ${INVITES}`]: () => {
        if (++requests === 1) throw new TypeError('response lost')
        return answer({ code: 'invite_already_issued', error: 'issued', invite_id: REQUEST_ID }, 409)
      },
    })
    await send()
    await reopen()
    expect(requests).toBe(1)
    const retry = container.querySelector<HTMLButtonElement>('[data-action="retry-issue"]')!
    expect(retry.disabled).toBe(false)
    await act(async () => { fireEvent.click(retry); fireEvent.click(retry) })
    await waitFor(() => expect(submit().disabled).toBe(false))
    const bodies = sent.filter(row => row.route === `POST ${INVITES}`).map(row => row.body)
    const body = JSON.stringify({ role: 'member', permission_set_id: 'read', request_id: REQUEST_ID })
    expect(bodies).toEqual([body, body])
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
  })

  it('does not guess a public origin from a mounted API', async () => {
    registerWorkspaceTargets([{ id: 'default', label: 'Other server', baseUrl: '/ws/other' }])
    let saved = false
    await open('invites', {
      'GET /ws/other/api/v1/auth/permission-sets': () => answer(wirePermissionSets(wirePermissionSet('read'))),
      [`GET /ws/other${INVITES}`]: () => answer({ invites: saved ? [INVITE] : [] }),
      [`POST /ws/other${INVITES}`]: () => { saved = true; return answer(ISSUED) },
    })
    await send()
    await waitFor(() => expect(link()?.textContent).toBe(LINK))
    expect(container.querySelector('[data-testid="issued-invite-link"]')?.textContent).not.toContain(window.location.origin)
  })

  it('requires a fresh read before accepting another issue after reopening', async () => {
    let saved = false
    let release!: (answer: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const sent = await open('invites', {
      [`GET ${INVITES}`]: () => answer({ invites: saved ? [INVITE] : [] }),
      [`POST ${INVITES}`]: () => pending,
    })
    await send()
    await act(async () => { render(null, { container }) })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'invites', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    expect(submit().disabled).toBe(true)
    await send()
    saved = true
    await act(async () => { release(answer(ISSUED)) })
    await waitFor(() => expect(container.querySelector(`[data-invite-id="${REQUEST_ID}"]`)).not.toBeNull())
    expect(link()).toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(submit().disabled).toBe(false)
    expect(writes(sent)).toEqual([`POST ${INVITES}`])
  })

  it('does not reveal an invitation after pagehide during confirmation', async () => {
    let created = false
    let release!: (value: Response) => void
    const fresh = new Promise<Response>(resolve => { release = resolve })
    await open('invites', {
      [`GET ${INVITES}`]: () => created ? fresh : answer({ invites: [] }),
      [`POST ${INVITES}`]: () => { created = true; return answer(ISSUED) },
    })
    await send()
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
      release(answer({ invites: [INVITE] }))
    })
    await waitFor(() => expect(alert()).not.toBeNull())
    expect(link()).toBeNull()
    expect(submit().disabled).toBe(false)
  })

  it.each([
    ['correct', 200, ENTRY, true],
    ['pending', 202, ENTRY, false],
    ['another identity', 200, { ...ENTRY, identity: { provider: 'google', sub: 'person-2' } }, false],
    ['another registrar', 200, { ...ENTRY, registrar: 'other' }, false],
    ['missing permission set', 200, { ...ENTRY, permission_set: null }, false],
    ['used', 200, { ...ENTRY, status: 'consumed', user_id: 'new-user' }, false],
  ] as const)('clears the identity only after confirming its registration (%s)', async (_what, status, row, matched) => {
    let created = false
    const sent = await open('allowlist', {
      [`GET ${ALLOW}`]: () => answer({ registrations: created ? [row] : [] }),
      [`POST ${ALLOW}`]: () => {
        created = true
        return answer({ registration_id: ENTRY.registration_id, previously_deleted: false }, status)
      },
    })
    await send()
    await waitFor(() => expect(container.querySelector('[data-allowlist-id="reg-new"]')).not.toBeNull())
    expect(identifier().value).toBe(matched ? '' : 'person-1')
    expect(shellToasts.value.some(item => item.tone === 'success')).toBe(matched)
    expect(alert() === null).toBe(matched)
    expect(writes(sent)).toEqual([`POST ${ALLOW}`])
  })

  it.each([
    ['allowlist', ALLOW, 'registrations', ENTRY, 'reg-new'],
    ['invites', INVITES, 'invites', INVITE, REQUEST_ID],
  ] as const)('blocks a repeat after a doubtful removal and a failed read (%s)', async (tab, path, key, row, id) => {
    let reads = 0
    const sent = await open(tab, {
      [`GET ${path}`]: () => ++reads === 2 ? answer({ error: 'offline' }, 503) : answer({ [key]: [row] }),
      [`DELETE ${path}/${id}`]: () => answer({ ok: true }, 202),
    })
    const remove = () => container.querySelector<HTMLButtonElement>('li.ap-acct-row > button')!
    await act(async () => { fireEvent.click(remove()) })
    await waitFor(() => expect(alert()?.textContent).toContain('offline'))
    expect(submit().disabled).toBe(true)
    expect(remove().disabled).toBe(true)
    await act(async () => { fireEvent.click(remove()) })
    expect(writes(sent)).toEqual([`DELETE ${path}/${id}`])
    expect(shellToasts.value).toHaveLength(0)
    await act(async () => { fireEvent.click(container.querySelector('section .refresh-btn')!) })
    await waitFor(() => expect(remove().disabled).toBe(false))
  })
})
