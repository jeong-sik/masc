// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeeperConfigTab } from './keeper-config-tab'
import { SlackGuestsCard } from './slack-guests-card'
import { decodeSlackGuestCode, decodeSlackGuests, SLACK_GUEST_CODES_PATH, SLACK_GUESTS_PATH } from './slack-guests-wire'

const CSRF = 'csrf-slack-guest-1'
const LIST = `${SLACK_GUESTS_PATH}?keeper=sangsu`

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

const PERSON = { grant_id: 'guest-a', team_id: 'T0AAA', slack_user_id: 'U0AAA', revocation_pending: false }
const OWNER = { state: 'active', team_id: 'T0BBB', slack_user_id: 'U0OWNER' }

interface Sent {
  readonly url: string
  readonly method: string
  readonly csrf: string | undefined
  readonly rawBody: string | undefined
}

function guestServer(options: {
  grants?: Array<Record<string, unknown>>
  owner?: Record<string, unknown>
  revoke?: (url: string) => Response
  code?: () => Response
  register?: () => Response
} = {}) {
  const grants = options.grants ?? []
  const owner = options.owner ?? OWNER
  const sent: Sent[] = []
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    const method = init?.method ?? 'GET'
    const headers = (init?.headers ?? {}) as Record<string, string>
    const rawBody = typeof init?.body === 'string' ? init.body : undefined
    sent.push({ url, method, csrf: headers['x-masc-csrf-token'], rawBody })
    if (url === LIST && method === 'GET') {
      return jsonResp({ grants, owner })
    }
    if (url === '/auth/slack/link/start' && method === 'POST' && options.register) return options.register()
    if (url === SLACK_GUEST_CODES_PATH && method === 'POST') {
      return options.code ? options.code() : jsonResp({ code: 'c0de-guest', expires_at_ms: 1_797_292_800_000 })
    }
    if (url.startsWith(`${SLACK_GUESTS_PATH}/`) && method === 'DELETE') {
      return options.revoke ? options.revoke(url) : new Response(null, { status: 204 })
    }
    return jsonResp({ error: `unexpected ${method} ${url}` }, 500)
  })
  return { sent }
}

const button = (root: ParentNode, action: string) =>
  root.querySelector<HTMLButtonElement>(`button[data-action="${action}"]`)

describe('Keeper Config → Slack 손님 (SlackGuestsCard)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-owner', csrfToken: CSRF })
  })
  afterEach(() => {
    vi.restoreAllMocks()
    resetAuthStateForTests()
    resetShellStateForTests()
  })

  it('keeps each invited account visible when its name is absent or unreadable', async () => {
    guestServer({ grants: [
      { ...PERSON, display_name: '김손님' },
      { ...PERSON, grant_id: 'guest-b', slack_user_id: 'U0BBB', display_name: null },
    ] })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-name').textContent).toBe('김손님'))
    expect(view.getByText('U0AAA')).toBeTruthy()
    expect(view.getByText('U0BBB')).toBeTruthy()
    expect(view.container.querySelectorAll('[data-action="revoke"]')).toHaveLength(2)
  })

  it('registers the owner only for the named Keeper and never sends a Slack ID', async () => {
    const { sent } = guestServer({ owner: { state: 'unregistered' } })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    expect(button(view.container, 'take-code')).toBeNull()
    fireEvent.click(button(view.container, 'register-owner')!)
    await waitFor(() => expect(sent.find(r => r.method === 'POST')).toMatchObject({
      url: '/auth/slack/link/start', csrf: CSRF, rawBody: '{"keeper":"sangsu"}',
    }))
  })

  it.each([
    ['app_changed', true],
    ['workspace_changed', false],
    ['disconnected', false],
  ] as const)('keeps removal controls and blocks new invitations when %s', async (state, register) => {
    const { sent } = guestServer({ owner: { ...OWNER, state }, grants: [{ ...PERSON, display_name: '다른 앱' }] })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'revoke')).toBeTruthy())
    expect(view.queryByTestId('slack-guest-name')).toBeNull()
    expect(Boolean(button(view.container, 'register-owner'))).toBe(register)
    expect(button(view.container, 'take-code')).toBeNull()
    fireEvent.click(button(view.container, 'revoke')!)
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(sent.some(r => r.method === 'DELETE' && r.url.includes(PERSON.grant_id))).toBe(true))
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(0)
  })

  it.each([
    { code: 'slack_keeper_app_unavailable', error: '이 Keeper의 Slack 앱 연결을 확인해 주세요.' },
    { code: 'slack_keeper_login_unavailable', error: '서버 관리자에게 이 Keeper의 Slack 앱 로그인 설정을 요청해 주세요.' },
  ])('shows the remedy for $code and keeps owner authentication available', async ({ code, error }) => {
    guestServer({ owner: { state: 'unregistered' }, register: () => jsonResp({ code, error }, 503) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    expect(await view.findByText(error)).toBeTruthy()
    expect(button(view.container, 'register-owner')?.disabled).toBe(false)
    expect(button(view.container, 'take-code')).toBeNull()
  })

  it('keeps unrelated service failures separate from Slack app setup', async () => {
    guestServer({ owner: { state: 'suspended' }, register: () => jsonResp({ error: 'unavailable' }, 503) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    expect(await view.findByText(/잠시 뒤에 다시 해 보세요/)).toBeTruthy()
    expect(button(view.container, 'take-code')).toBeNull()
  })

  it('does not offer ownership or guest management to a second manager', async () => {
    guestServer({ owner: { state: 'another' } })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText(/다른 관리자/)).toBeTruthy())
    expect(button(view.container, 'take-code')).toBeNull()
    expect(button(view.container, 'register-owner')).toBeNull()
  })

  it('marks a held invitation so it can still be revoked', async () => {
    guestServer({ grants: [{ ...PERSON, revocation_pending: true }] })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-pending')).toBeTruthy())
    expect(button(view.container, 'revoke')).toBeTruthy()
  })

  it('allows the owner to retry a code after the guest path is repaired', async () => {
    const said = '패치베이의 「설정 오류」에 나온 패치를 고친 뒤'
    const refused = () => jsonResp({ error: 'the guest path is not open', code: 'guest_path_patches_refused' }, 409)
    const { sent } = guestServer({ code: vi.fn(() => jsonResp({ code: 'c0de-guest', expires_at_ms: 1_797_292_800_000 })).mockImplementationOnce(refused) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    const banner = () => view.getByTestId('slack-guest-banner').textContent
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(banner()).toContain('손님 코드를 만들지 못했습니다'))
    expect(banner()).toContain(said)
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    expect(view.queryByTestId('slack-guest-banner')).toBeNull()
    expect(sent.filter(r => r.method === 'POST').map(r => r.url))
      .toEqual([SLACK_GUEST_CODES_PATH, SLACK_GUEST_CODES_PATH])
  })

  it('makes a guest code of this Keeper and shows it with the instant it ends', async () => {
    const { sent } = guestServer()
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-code').textContent).toContain('c0de-guest'))
    expect(view.getByTestId('slack-guest-code').textContent)
      .toContain(`${new Date(1_797_292_800_000).toLocaleString()}까지 한 번 쓸 수 있습니다.`)
    expect(button(view.container, 'take-code')?.textContent?.trim()).toBe('새 코드 만들기')
    const post = sent.find(s => s.method === 'POST')
    expect(post?.url).toBe(SLACK_GUEST_CODES_PATH)
    expect(post?.csrf).toBe(CSRF)
    expect(post?.rawBody).toBe('{"keeper":"sangsu"}')
  })

  it('says who may make a code on 403 and shows none', async () => {
    guestServer({ code: () => jsonResp({ error: 'forbidden' }, 403) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent)
      .toBe('현재 이 Keeper에 등록된 Slack 주인만 손님을 관리할 수 있습니다.'))
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
  })

  it('revokes after a confirmation, by the grant id in the path', async () => {
    const { sent } = guestServer({ grants: [PERSON] })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText('Slack 손님 (1)')).toBeTruthy())
    fireEvent.click(button(view.container, 'revoke')!)
    expect(view.getByTestId('slack-guest-revoke-confirm')).toBeTruthy()
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(shellToasts.value.some(t => t.message === 'Slack 손님 허락을 취소했습니다.')).toBe(true))
    const del = sent.find(s => s.method === 'DELETE')
    expect(del?.url).toBe(`${SLACK_GUESTS_PATH}/guest-a?keeper=sangsu`)
    expect(del?.csrf).toBe(CSRF)
    expect(del?.rawBody).toBeUndefined()
  })

  it('reads again when the grant is already gone', async () => {
    const { sent } = guestServer({ grants: [PERSON], revoke: () => jsonResp({ error: 'no such grant' }, 404) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText('Slack 손님 (1)')).toBeTruthy())
    fireEvent.click(button(view.container, 'revoke')!)
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent).toBe('이 허락은 이미 없습니다. 목록을 다시 읽습니다.'))
    await waitFor(() => expect(sent.filter(s => s.method === 'GET')).toHaveLength(2))
  })
})

describe('who sees the Slack 손님 card in Keeper Config', () => {
  afterEach(() => {
    vi.restoreAllMocks()
    resetAuthStateForTests()
    resetShellStateForTests()
  })

  it('shows it to the owner of a Person Keeper', async () => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-owner', csrfToken: CSRF })
    guestServer()
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} onMutated=${vi.fn()} />`)
    fireEvent.click(view.getByTestId('keeper-config-mode-connections'))
    await waitFor(() => expect(view.getByTestId('keeper-slack-guests-card')).toBeTruthy())
  })

  it('hides it from an Admin on the Person Keeper of another person', () => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin', csrfToken: CSRF })
    guestServer()
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} onMutated=${vi.fn()} />`)
    fireEvent.click(view.getByTestId('keeper-config-mode-connections'))
    expect(view.queryByTestId('keeper-slack-guests-card')).toBeNull()
  })
})

describe('decodeSlackGuestCode', () => {
  it('refuses an answer without a code or a whole expires_at_ms', () => {
    expect(() => decodeSlackGuestCode({ expires_at_ms: 1 })).toThrow()
    expect(() => decodeSlackGuestCode({ code: '', expires_at_ms: 1 })).toThrow()
    expect(() => decodeSlackGuestCode({ code: 'c', expires_at_ms: 1.5 })).toThrow()
    expect(decodeSlackGuestCode({ code: 'c', expires_at_ms: 2 })).toEqual({ code: 'c', expiresAtMs: 2 })
  })
})

describe('decodeSlackGuests', () => {
  it('refuses unknown owners, duplicate grants and grants without an active owner', () => {
    expect(() => decodeSlackGuests({ owner: { state: 'unexpected' }, grants: [] })).toThrow()
    expect(() => decodeSlackGuests({ owner: OWNER, grants: [PERSON, PERSON] })).toThrow()
    expect(() => decodeSlackGuests({ owner: { state: 'another' }, grants: [PERSON] })).toThrow()
    expect(() => decodeSlackGuests({ owner: OWNER, grants: [{ ...PERSON, slack_user_id: '' }] })).toThrow()
  })
})
