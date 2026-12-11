// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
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

type Call = { readonly url: string; readonly method: string; readonly body: unknown }

it('issues an invite, shows its link once, and revokes only after a confirmation', async () => {
  const calls: Call[] = []
  let invites = [{ name: 'minsu', expires_at: '2026-12-12T06:00:00Z', expired: false }]
  vi.stubGlobal('fetch', (async (input: RequestInfo | URL, init?: RequestInit) => {
    const call = { url: String(input), method: init?.method ?? 'GET', body: init?.body ? JSON.parse(String(init.body)) : undefined }
    calls.push(call)
    if (call.method === 'POST') {
      invites = [...invites, { name: 'jiwoo', expires_at: '2026-12-11T09:00:00Z', expired: false }]
      return json({ name: 'jiwoo', expires_at: '2026-12-11T09:00:00Z', link: 'https://play.example/play#secret' }, 201)
    }
    if (call.method === 'DELETE') {
      invites = invites.filter(invite => !call.url.endsWith('/' + invite.name))
      return json({ revoked: 'minsu' })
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
  expect(calls.filter(call => call.method === 'DELETE').map(call => call.url)).toEqual(['/api/v1/play/invites/minsu'])
  await waitFor(() => expect(view.queryByText('minsu')).toBeNull())
  expect(view.getByText('jiwoo')).toBeTruthy()
})
