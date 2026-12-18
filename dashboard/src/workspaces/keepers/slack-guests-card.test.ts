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

const PERSON = { grant_id: 'guest-a', kind: 'person', team_id: 'T0AAA', slack_user_id: 'U0AAA', revocation_pending: false }
const CHANNEL = { grant_id: 'guest-b', kind: 'channel', team_id: 'T0BBB', channel_id: 'C0BBB', revocation_pending: true }

interface Sent {
  readonly url: string
  readonly method: string
  readonly csrf: string | undefined
  readonly rawBody: string | undefined
}

function guestServer(options: {
  grants?: Array<Record<string, unknown>>
  grant?: () => Response
  revoke?: (url: string) => Response
  code?: () => Response
} = {}) {
  const grants = options.grants ?? []
  const sent: Sent[] = []
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    const method = init?.method ?? 'GET'
    const headers = (init?.headers ?? {}) as Record<string, string>
    const rawBody = typeof init?.body === 'string' ? init.body : undefined
    sent.push({ url, method, csrf: headers['x-masc-csrf-token'], rawBody })
    if (url === LIST && method === 'GET') return jsonResp({ grants })
    if (url === SLACK_GUESTS_PATH && method === 'POST') {
      return options.grant ? options.grant() : jsonResp({ grant_id: 'guest-new' })
    }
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

  it('lists people and channels and marks a held revocation', async () => {
    guestServer({ grants: [PERSON, CHANNEL] })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText('Slack 손님 (2)')).toBeTruthy())
    const person = view.container.querySelector('[data-slack-guest-grant-id="guest-a"]')
    const channel = view.container.querySelector('[data-slack-guest-grant-id="guest-b"]')
    expect(person?.textContent).toContain('U0AAA')
    expect(person?.querySelector('[data-testid="slack-guest-pending"]')).toBeNull()
    expect(channel?.textContent).toContain('C0BBB')
    expect(channel?.querySelector('[data-testid="slack-guest-pending"]')?.textContent).toContain('취소 보류')
  })

  it('grants a channel with the members in the order the server reads', async () => {
    const { sent } = guestServer()
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.change(view.getByLabelText('손님 종류'), { target: { value: 'channel' } })
    fireEvent.change(view.getByLabelText('워크스페이스 ID'), { target: { value: ' T0CCC ' } })
    fireEvent.change(view.getByLabelText('채널 ID'), { target: { value: 'C0CCC' } })
    fireEvent.click(button(view.container, 'grant')!)
    await waitFor(() => expect(shellToasts.value.some(t => t.message === 'Slack 손님을 허락했습니다.')).toBe(true))
    const post = sent.find(s => s.method === 'POST')
    expect(post?.csrf).toBe(CSRF)
    expect(post?.rawBody).toBe('{"keeper":"sangsu","kind":"channel","team_id":"T0CCC","channel_id":"C0CCC"}')
    expect(sent.filter(s => s.method === 'GET')).toHaveLength(2)
  })

  it('asks for both ids before it sends anything', async () => {
    const { sent } = guestServer()
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.change(view.getByLabelText('워크스페이스 ID'), { target: { value: 'T0AAA' } })
    fireEvent.click(button(view.container, 'grant')!)
    expect(view.getByTestId('slack-guest-banner').textContent).toBe('워크스페이스 ID와 Slack 사용자 ID를 넣으세요.')
    expect(sent.some(s => s.method === 'POST')).toBe(false)
  })

  it('says a guest is already granted on 409', async () => {
    guestServer({ grant: () => jsonResp({ error: 'already granted' }, 409) })
    const view = render(html`<${SlackGuestsCard} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.change(view.getByLabelText('워크스페이스 ID'), { target: { value: 'T0AAA' } })
    fireEvent.change(view.getByLabelText('Slack 사용자 ID'), { target: { value: 'U0AAA' } })
    fireEvent.click(button(view.container, 'grant')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent).toBe('이미 허락한 손님입니다.'))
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
      .toBe('이 Keeper의 손님을 바꿀 권한이 없습니다. 개인 Keeper는 소유자, 운영 Keeper는 Admin만 바꿉니다.'))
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
    await waitFor(() => expect(view.getByTestId('keeper-slack-guests-card')).toBeTruthy())
  })

  it('hides it from an Admin on the Person Keeper of another person', () => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin', csrfToken: CSRF })
    guestServer()
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} onMutated=${vi.fn()} />`)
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
  it('refuses a row without its id member, an unknown kind or a repeated grant id', () => {
    expect(() => decodeSlackGuests({ grants: [{ ...PERSON, slack_user_id: '' }] })).toThrow()
    expect(() => decodeSlackGuests({ grants: [{ ...PERSON, kind: 'group' }] })).toThrow()
    expect(() => decodeSlackGuests({ grants: [{ ...PERSON, revocation_pending: 'no' }] })).toThrow()
    expect(() => decodeSlackGuests({ grants: [PERSON, PERSON] })).toThrow()
    expect(decodeSlackGuests({ grants: [CHANNEL] })).toEqual([
      { grantId: 'guest-b', subject: { kind: 'channel', teamId: 'T0BBB', channelId: 'C0BBB' }, revocationPending: true },
    ])
  })
})
