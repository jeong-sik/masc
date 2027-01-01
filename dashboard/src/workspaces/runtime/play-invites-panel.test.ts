// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, registerWorkspaceTargets } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { PlayInvitesPanel } from './play-invites-panel'

beforeEach(() => {
  registerWorkspaceTargets([])
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

const json = (value: unknown, status = 200) =>
  new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } })

const revision = 'a'.repeat(64)
const expected = '/api/v1/play/invites/minsu?expected_revision='

type Call = { readonly url: string; readonly method: string; readonly body: unknown }

it('issues an invite, shows its link once, and revokes only after a confirmation', async () => {
  const calls: Call[] = []
  let invites = [{ name: 'minsu', revision, expires_at: '2026-12-12T06:00:00Z', expired: false }]
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const call = { url: String(input), method: init?.method ?? 'GET', body: init?.body ? JSON.parse(String(init.body)) : undefined }
    calls.push(call)
    if (call.method === 'POST') {
      invites = [...invites, { name: 'jiwoo', revision: 'b'.repeat(64), expires_at: '2026-12-11T09:00:00Z', expired: false }]
      return json({ name: 'jiwoo', hours: 3, expires_at: '2026-12-11T09:00:00Z', link: 'https://play.example/play#secret' }, 201)
    }
    if (call.method === 'DELETE') {
      invites = invites.filter(invite => !call.url.startsWith('/api/v1/play/invites/' + invite.name + '?'))
      return json({ name: 'minsu', revision, revoked: true, released_controller: false })
    }
    return json({ invites, controller: null })
  }) satisfies typeof fetch)

  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  const details = view.container.querySelector('details')!
  details.open = true
  fireEvent(details, new Event('toggle'))
  await view.findByText('minsu')

  fireEvent.change(view.getByLabelText('초대할 사람 이름'), { target: { value: ' jiwoo ' } })
  fireEvent.change(view.getByLabelText('유효 시간(시간)'), { target: { value: '3' } })
  fireEvent.click(view.getByRole('button', { name: '초대 링크 만들기' }))
  const link = await view.findByLabelText('초대 링크')
  expect((link as HTMLInputElement).value).toBe('https://play.example/play#secret')
  expect(calls.find(call => call.method === 'POST')!.body).toEqual({ name: 'jiwoo', hours: 3 })
  await waitFor(() => expect(view.getByText('jiwoo')).toBeTruthy())

  const minsu = view.getByText('minsu').closest('li')!
  fireEvent.click(within(minsu).getByRole('button', { name: '초대 취소' }))
  expect(calls.some(call => call.method === 'DELETE')).toBe(false)
  fireEvent.click(within(minsu).getByRole('button', { name: '취소 확정' }))
  await view.findByText('minsu 초대를 취소했습니다.')
  expect(calls.filter(call => call.method === 'DELETE').map(call => call.url)).toEqual([expected + revision])
  await waitFor(() => expect(view.queryByText('minsu')).toBeNull())
  expect(view.getByText('jiwoo')).toBeTruthy()
})

it('puts one button on a name, the live invite\'s, and says when the controller was not let go', async () => {
  const calls: Call[] = []
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    calls.push({ url: String(input), method: init?.method ?? 'GET', body: undefined })
    if (init?.method === 'DELETE') {
      return json({ name: 'minsu', revision, revoked: true, released_controller: false, release_error: 'worker unavailable' })
    }
    return json({ controller: null, invites: [
      { name: 'minsu', revision, expires_at: '2026-12-10T06:00:00Z', expired: true },
      { name: 'minsu', revision, expires_at: '2026-12-12T06:00:00Z', expired: false },
    ] })
  }) satisfies typeof fetch)

  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  const details = view.container.querySelector('details')!
  details.open = true
  fireEvent(details, new Event('toggle'))
  const rows = await view.findAllByText('minsu')
  expect(rows).toHaveLength(2)
  expect(view.getAllByRole('button', { name: /초대 취소|목록에서 지우기/ })).toHaveLength(1)
  expect(within(rows[1]!.closest('li')!).getByRole('button', { name: '초대 취소' })).toBeTruthy()

  fireEvent.click(view.getByRole('button', { name: '초대 취소' }))
  fireEvent.click(view.getByRole('button', { name: '취소 확정' }))
  await view.findByText('minsu 초대는 취소했지만 DOS 조종권을 놓지 못했습니다: worker unavailable')
  expect(view.getByRole('button', { name: 'minsu 님의 조종권 다시 놓기' })).toBeTruthy()
})

it('reads the list each time it opens, after a failed issue, and drops a release nothing is left to release', async () => {
  const calls: Call[] = []
  const gets = [
    () => json({ error: { code: 'unavailable', message: 'down' } }, 503),
    () => json({ controller: null, invites: [] }),
    () => json({ controller: null, invites: [{ name: 'minsu', revision, expires_at: '2026-12-12T06:00:00Z', expired: false }] }),
    () => json({ controller: null, invites: [] }),
    () => json({ controller: null, invites: [] }),
  ]
  const deletes = [
    () => json({ name: 'minsu', revision, revoked: true, released_controller: false, release_error: 'worker unavailable' }),
    () => json({ code: 'no_such_invite', name: 'minsu', revision: 'none', error: 'no invite is named minsu' }, 404),
  ]
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const method = init?.method ?? 'GET'
    calls.push({ url: String(input), method, body: undefined })
    if (method === 'POST') return json({ error: { code: 'conflict', message: 'name in use' } }, 409)
    if (method === 'DELETE') return deletes.shift()!()
    return gets.shift()!()
  }) satisfies typeof fetch)

  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  const details = view.container.querySelector('details')!
  // jsdom fires `toggle` itself when `open` changes, after the current task.
  const toggle = async (open: boolean) => {
    await act(async () => {
      details.open = open
      await new Promise(resolve => setTimeout(resolve, 0))
    })
  }
  await toggle(true)
  await view.findByText(/초대 목록을 읽지 못했습니다/)
  await toggle(false)
  await toggle(true)
  await view.findByText('열린 초대가 없습니다.')

  fireEvent.change(view.getByLabelText('초대할 사람 이름'), { target: { value: 'minsu' } })
  fireEvent.click(view.getByRole('button', { name: '초대 링크 만들기' }))
  await view.findByText(/초대를 만들지 못했습니다/)
  await view.findByText('minsu')

  fireEvent.click(view.getByRole('button', { name: '초대 취소' }))
  fireEvent.click(view.getByRole('button', { name: '취소 확정' }))
  fireEvent.click(await view.findByRole('button', { name: 'minsu 님의 조종권 다시 놓기' }))
  await view.findByText('minsu 이름으로 열린 초대도 쥔 조종권도 없습니다.')
  expect(view.queryByRole('button', { name: 'minsu 님의 조종권 다시 놓기' })).toBeNull()
  expect(calls.filter(call => call.method === 'GET')).toHaveLength(5)
  expect(calls.filter(call => call.method === 'DELETE').map(call => call.url)).toEqual([expected + revision, expected + 'none'])
})

it.each([
  [200, {}], [202, {}], [201, { name: 'other' }], [201, { hours: 5 }],
  [201, { expires_at: '2027-02-31T00:00:00Z' }], [201, { link: 'https://play.example/play' }],
  [201, { link: 'https://play.example/a#link' }], [201, { error: 'declined' }],
] as const)('never offers an unconfirmed link, and rechecks issuance without resending %#', async (status, fields) => {
  let issued = 0
  let rechecked = false
  vi.stubGlobal('fetch', vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') {
      issued++
      return json({
        name: 'minsu', hours: 24, expires_at: '2027-02-12T06:00:00Z',
        link: 'https://play.example/play#secret', ...fields,
      }, status)
    }
    rechecked = issued > 0
    return json({ invites: [] })
  }))
  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  view.container.querySelector('details')!.open = true
  await view.findByText('열린 초대가 없습니다.')
  fireEvent.change(view.getByLabelText('초대할 사람 이름'), { target: { value: 'minsu' } })
  fireEvent.click(view.getByRole('button', { name: '초대 링크 만들기' }))
  await view.findByText(/초대가 만들어졌는지 확인하지 못했습니다/)
  await waitFor(() => expect(rechecked).toBe(true))
  expect(view.queryByLabelText('초대 링크')).toBeNull()
  expect(issued).toBe(1)
})

it.each([
  [200, { name: 'other' }], [200, { revision: 'b'.repeat(64) }], [200, { revoked: false }],
  [202, {}], [200, { released_controller: true, release_error: 'still held' }],
  [404, { error: 'route missing' }],
] as const)('does not credit an unrelated or incomplete deletion %#', async (status, fields) => {
  const deletions: string[] = []
  let readBack = false
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'DELETE') {
      deletions.push(String(input))
      return json({ name: 'minsu', revision, revoked: true, released_controller: false, ...fields }, status)
    }
    readBack = deletions.length > 0
    return json({ invites: [{ name: 'minsu', revision, expires_at: '2027-02-12T06:00:00Z', expired: false }] })
  }))
  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  view.container.querySelector('details')!.open = true
  fireEvent.click(await view.findByRole('button', { name: '초대 취소' }))
  fireEvent.click(view.getByRole('button', { name: '취소 확정' }))
  await view.findByText(/초대 취소 결과를 확인하지 못했습니다/)
  await waitFor(() => expect(readBack).toBe(true))
  expect(deletions).toEqual([expected + revision])
  expect(view.queryByRole('button', { name: /조종권 다시 놓기/ })).toBeNull()
})

it('does not reuse a confirmation for another invitation with the same name and expiry', async () => {
  const latest = 'c'.repeat(64)
  const deletes: string[] = []
  let seen = revision
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'DELETE') {
      deletes.push(String(input))
      return json({ code: 'revision_conflict', error: 'set changed' }, 409)
    }
    return json({ invites: [{ name: 'minsu', revision: seen, expires_at: '2027-02-12T06:00:00Z', expired: false }] })
  }))
  const view = render(html`<${PlayInvitesPanel} epoch=${currentSessionEpoch()} />`)
  const details = view.container.querySelector('details')!
  details.open = true
  fireEvent.click(await view.findByRole('button', { name: '초대 취소' }))
  expect(view.getByRole('button', { name: '취소 확정' })).toBeTruthy()
  seen = latest
  fireEvent(details, new Event('toggle'))
  await waitFor(() => expect(view.queryByRole('button', { name: '취소 확정' })).toBeNull())
  expect(deletes).toEqual([])
  fireEvent.click(view.getByRole('button', { name: '초대 취소' }))
  fireEvent.click(view.getByRole('button', { name: '취소 확정' }))
  await view.findByText(/목록이 바뀌어 처리하지 않았습니다/)
  expect(deletes).toEqual([expected + latest])
})
