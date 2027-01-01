// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import * as clipboard from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import * as observer from '../../core/observer'
import { keeperPath, patchbayPath, ROUTE } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests, resolveRoute } from '../../routes/router'
import { hitlSourceStatus, pendingGateApprovals, resetShellStateForTests, shellToasts, type PendingGateItem } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { KeeperConfigTab } from './keeper-config-tab'
import { SlackGuestsCard } from './slack-guests-card'
import { decodeSlackGuestCode, decodeSlackGuests, listSlackGuests, SLACK_GUEST_CODES_PATH, SLACK_GUESTS_PATH, SLACK_PROFILES_PATH } from './slack-guests-wire'

const cardRoute = resolveRoute('/keepers/sangsu/config')
const CSRF = 'csrf-slack-guest-1'
const future = Date.now() + 60 * 60 * 1000
const pending = { invitation_id: 'guest-a', issued_at_ms: Date.now(), expires_at_ms: future }
const OWNER_CODE = 'masc-owner-' + 'ab'.repeat(16)
const issued = { ...pending, code: 'masc-guest-' + 'ac'.repeat(16), app_name: '상수 (Acme)' }
const LIST = `${SLACK_GUESTS_PATH}?keeper=sangsu`

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

const PERSON = { grant_id: 'guest-a', team_id: 'T0AAA', slack_user_id: 'U0AAA', let_in_at_ms: Date.UTC(2026, 11, 20, 3), revocation_pending: false }
const MENTIONS = { channels: [{ id: 'C0CHAT', name: 'general' }], members: ['U0PARTNER'] }
const OWNER = { state: 'active', team_id: 'T0BBB', slack_user_id: 'U0OWNER' }

interface Sent {
  readonly url: string
  readonly method: string
  readonly csrf: string | undefined
  readonly rawBody: string | undefined
}

function guestServer(options: {
  list?: () => Response | Promise<Response>
  grants?: Array<Record<string, unknown>>
  owner?: Record<string, unknown>
  revoke?: (url: string) => Response
  invitations?: Array<Record<string, unknown>>
  withdraw?: (url: string) => Response
  code?: () => Response | Promise<Response>
  register?: () => Response
  ownerCode?: () => Response
  /** Slack's own answer. It is asked beside the list, so [sent] leaves it out. */
  profiles?: () => Response
} = {}) {
  const grants = options.grants ?? []
  const owner = options.owner ?? OWNER
  const sent: Sent[] = []
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    const method = init?.method ?? 'GET'
    const headers = (init?.headers ?? {}) as Record<string, string>
    const rawBody = typeof init?.body === 'string' ? init.body : undefined
    if (url === `${SLACK_PROFILES_PATH}?keeper=sangsu`) return options.profiles?.() ?? jsonResp({ profiles: [] })
    sent.push({ url, method, csrf: headers['x-masc-csrf-token'], rawBody })
    if (url === LIST && method === 'GET') {
      if (options.list) return options.list()
      return jsonResp({ grants, owner, invitations: options.invitations ?? [] })
    }
    if (url === '/auth/slack/link/start' && method === 'POST' && options.register) return options.register()
    if (url === '/auth/slack/link/owner-code' && method === 'POST' && options.ownerCode) return options.ownerCode()
    if (url === SLACK_GUEST_CODES_PATH && method === 'POST') {
      return options.code ? options.code() : jsonResp({ ...pending, code: issued.code })
    }
    if (url.startsWith(`${SLACK_GUEST_CODES_PATH}/`) && method === 'DELETE' && options.withdraw) {
      return options.withdraw(url)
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

function watchChanges() {
  const listeners = new Set<observer.ObserverListener>()
  const reconnects = new Set<() => void>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(listener => {
    reconnects.add(listener)
    return () => { reconnects.delete(listener) }
  })
  return {
    changed(topic = 'gate_connector') {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic }
      for (const listener of listeners) listener({ data, id: null, event: 'message', raw: '' })
    },
    reconnect() {
      for (const listener of reconnects) listener()
    },
  }
}

// Unsubscribe the mounted panel before resetting the session. A reset
// otherwise looks like another user signing in and starts a new list read.
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  resetAuthStateForTests()
  resetShellStateForTests()
  resetRouterForTests()
})

describe('Keeper Config → who a Keeper answers in Slack (SlackGuestsCard)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-owner', csrfToken: CSRF })
  })

  it('keeps each invited account visible when its name is absent or unreadable', async () => {
    guestServer({ grants: [
      { ...PERSON, display_name: '김손님' },
      { ...PERSON, grant_id: 'guest-b', slack_user_id: 'U0BBB', display_name: null },
    ] })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-name').textContent).toBe('김손님'))
    expect(view.container.querySelector('a[href*="/memory"]')).toBeNull()
    expect(view.getByText('U0AAA')).toBeTruthy()
    expect(view.getByText('U0BBB')).toBeTruthy()
    expect(view.container.querySelectorAll('[data-action="revoke"]')).toHaveLength(2)
  })

  it('lists the guest who was let in last first', async () => {
    guestServer({ grants: [
      { ...PERSON, let_in_at_ms: 2 },
      { ...PERSON, grant_id: 'guest-b', slack_user_id: 'U0BBB', let_in_at_ms: 1 },
      { ...PERSON, grant_id: 'guest-c', slack_user_id: 'U0CCC', let_in_at_ms: 3 },
    ] })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getAllByText(/^U0(AAA|BBB|CCC)$/).map(id => id.textContent)).toEqual(['U0CCC', 'U0AAA', 'U0BBB']))
  })

  it('says who the owner, the guests and the members of the channel list are, beside their IDs', async () => {
    const { changed } = watchChanges()
    const profiles = vi.fn(() => jsonResp({ profiles: [
      { slack_user_id: 'U0OWNER', team_id: 'T0BBB', display_name: 'mina', real_name: '이주인', handle: 'mina.lee', bot: false },
      { slack_user_id: 'U0AAA', team_id: 'T0AAA', real_name: '김손님', handle: 'guest.kim', bot: false },
      { slack_user_id: 'W0BOT', team_id: 'T0BBB', display_name: '알림이', bot: true },
    ] }))
    guestServer({ profiles, list: () => jsonResp({
      owner: OWNER, invitations: [],
      grants: [{ ...PERSON, display_name: '예전 이름' }],
      guest_path: {
        state: 'open', patch_id: 'guests', asks: [], reviewed: true,
        mention_list: { channels: [{ id: 'C0CHAT', name: 'general' }, { id: 'C0NEW' }], members: ['W0BOT', 'U0PARTNER'] },
      },
    }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getAllByTestId('slack-guest-name').map(name => name.textContent)).toEqual(['mina', '김손님', '알림이']))
    const owner = view.getByTestId('slack-owner')
    for (const known of ['이주인', '@mina.lee', 'U0OWNER', 'T0BBB']) expect(owner.textContent).toContain(known)
    const guest = view.getByText('U0AAA').closest('li')!
    for (const known of ['@guest.kim', 'T0AAA']) expect(guest.textContent).toContain(known)
    expect(guest.querySelector('time')?.getAttribute('datetime')).toBe(new Date(PERSON.let_in_at_ms).toISOString())
    const list = view.getByTestId('slack-guest-mentions')
    for (const known of ['#general', 'C0NEW', 'W0BOT', 'U0PARTNER']) expect(list.textContent).toContain(known)
    // One of the four has no name anywhere, so the card says why it is a bare ID.
    expect(view.getByTestId('slack-names-unread')).toBeTruthy()
    // A notice that changes nobody rereads the list and leaves Slack alone.
    act(() => changed())
    await act(async () => {})
    expect(profiles).toHaveBeenCalledTimes(1)
  })

  it('drops the names once the app that gave them is not the registered one', async () => {
    const { changed } = watchChanges()
    let state = 'active'
    guestServer({
      list: () => jsonResp({ owner: { ...OWNER, state }, grants: [PERSON], invitations: [] }),
      profiles: () => jsonResp({ profiles: [
        { slack_user_id: 'U0AAA', team_id: 'T0AAA', real_name: '김손님', bot: false },
        { slack_user_id: 'U0OWNER', team_id: 'T0ELSE', real_name: '다른 사람', bot: false },
      ] }),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    // The name of an account in another workspace is not the owner's.
    await waitFor(() => expect(view.getAllByTestId('slack-guest-name').map(name => name.textContent)).toEqual(['김손님']))
    expect(view.getByTestId('slack-names-unread')).toBeTruthy()
    state = 'app_changed'
    act(() => changed())
    await waitFor(() => expect(view.queryByTestId('slack-guest-name')).toBeNull())
    expect(view.getByText('U0AAA')).toBeTruthy()
  })

  it('keeps the people and their removal when Slack does not answer', async () => {
    guestServer({ grants: [{ ...PERSON, display_name: '김손님' }], profiles: () => jsonResp({ error: 'down' }, 503) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-names-unread')).toBeTruthy())
    expect(view.getByTestId('slack-guest-name').textContent).toBe('김손님')
    expect(view.getByTestId('slack-owner').textContent).toContain('U0OWNER')
    expect(button(view.container, 'revoke')).not.toBeNull()
  })

  it('stays out of the way while the Keeper has no bot, and shows the people an earlier bot left', async () => {
    let former = 0
    const { sent } = guestServer({ list: () => jsonResp({
      owner: { state: 'unregistered' }, grants: [], invitations: [], guest_path: { state: 'not_wired' }, former_guest_count: former,
      former_guests: former === 0 ? [] : [{ grant_id: 'old-a', team_id: 'T0AAA', slack_user_id: 'U0OLD' }],
    }) })
    const without = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" noBot=${true} />`)
    await waitFor(() => expect(sent).toHaveLength(1))
    await act(async () => {})
    expect(without.container.textContent).toBe('')
    without.rerender(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" noBot=${false} />`)
    expect(button(without.container, 'take-owner-code')).not.toBeNull()
    without.unmount()

    former = 1
    const left = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" noBot=${true} />`)
    expect((await left.findByTestId('slack-former-guest')).textContent).toContain('U0OLD')
  })

  it('lists the people to invite again and takes one off the list', async () => {
    const { sent } = guestServer({ list: () => jsonResp({
      owner: OWNER, grants: [], invitations: [], guest_path: { state: 'open', asks: [], reviewed: true }, former_guest_count: 1,
      former_guests: [{ grant_id: 'old-a', team_id: 'T0AAA', slack_user_id: 'U0OLD' }],
    }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-former-guest').textContent).toContain('U0OLD'))
    expect(view.getByTestId('slack-guest-status').textContent).toContain('1명에게 새 코드')
    fireEvent.click(button(view.container, 'revoke')!)
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(sent.some(r => r.method === 'DELETE' && r.url.includes('old-a'))).toBe(true))
  })

  it.each([
    { access: 'invitation', grants: [PERSON], mentionList: null },
    { access: 'mention list only', grants: [], mentionList: MENTIONS },
  ])('links to pending approvals and clears the link on decision for $access', async ({ grants, mentionList }) => {
    const wait = (id: string, more: Partial<PendingGateItem> = {}): PendingGateItem => ({
      id, keeper: 'sangsu', toolName: 'outside_text', phase: 'human_required', waitsForPerson: true,
      waitingSec: null, requestedAt: Date.now() / 1000 - 35 * 60, workspaceId: 'w', pushedToOperator: null, ...more,
    })
    guestServer({ list: () => jsonResp({
      owner: OWNER, grants, invitations: [],
      guest_path: { state: 'open', patch_id: 'guests', mention_list: mentionList, asks: ['hands_off'], reviewed: false },
    }) })
    if (mentionList) authSession.value = makeSignedInSession({ role: 'admin', csrfToken: CSRF })
    const route = resolveRoute(mentionList ? '/keepers/sangsu/config?section=connections'
      : '/keepers/person-123/config?scope=personal&section=connections')
    const view = render(html`<${SlackGuestsCard} route=${route} keeperName="sangsu"
      ownership=${mentionList ? { kind: 'operator' } : { kind: 'person', ownerAccountId: 'acct-owner' }} />`)
    const memory = await view.findByRole('link', { name: /기억 확인/ }) as HTMLAnchorElement
    expect(memory.hash).toBe(mentionList ? '#/keepers/sangsu/memory' : '#/keepers/person-123/memory?scope=personal')
    expect(memory.target).toBe('_blank')
    const status = () => view.getByTestId('slack-guest-status')
    const openChat = () => button(view.container, 'open-approvals')
    await waitFor(() => expect(status().dataset.tone).toBe('neutral'))
    act(() => {
      hitlSourceStatus.value = { ...hitlSourceStatus.value, approvals: { kind: 'ok' }, gate: { kind: 'ok' } }
    })
    expect(status().dataset.tone).toBe('ok')
    // Another Keeper's wait, and one that the Auto Judge still reads, hold no work of this Keeper for a person.
    act(() => { pendingGateApprovals.value = [wait('other', { keeper: 'desk' }), wait('judged', { phase: 'judging' })] })
    expect(status().dataset.tone).toBe('ok')
    expect(openChat()).toBeNull()

    act(() => { pendingGateApprovals.value = [wait('later', { requestedAt: Date.now() / 1000 - 60 }), wait('first')] })
    expect(status().dataset.tone).toBe('warn')
    expect(status().textContent).toContain('2건')
    expect(status().textContent).toContain('35분')
    act(() => { navigate(keeperPath('other', 'config')) })
    fireEvent.click(openChat()!)
    expect(currentRoute.value).toMatchObject(mentionList
      ? { path: keeperPath('sangsu', 'chat') }
      : { path: keeperPath('person-123', 'chat'), query: { scope: 'personal' } })

    act(() => {
      hitlSourceStatus.value = { ...hitlSourceStatus.value, gate: { kind: 'failed', message: 'unavailable' } }
    })
    expect(status().textContent).toContain('2건')
    act(() => { pendingGateApprovals.value = [] })
    expect(status().dataset.tone).toBe('warn')
    expect(status().textContent).toContain('승인 대기 목록을 확인하지 못했습니다.')
    expect(openChat()).toBeNull()
    act(() => { hitlSourceStatus.value = { ...hitlSourceStatus.value, gate: { kind: 'ok' } } })
    expect(status().dataset.tone).toBe('ok')
  })

  it('shows which calls wait for a person and whether answers are reviewed', async () => {
    let guest_path: unknown = { state: 'open', asks: ['hands_off'], reviewed: true }
    guestServer({ list: () => jsonResp({ owner: OWNER, grants: [PERSON], invitations: [], guest_path }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    const check = (key: string) => view.container.querySelector<HTMLElement>(`[data-guest-check="${key}"]`)
    const tone = (key: string) => check(key)?.querySelector<HTMLElement>('.rack-wh-pill')?.dataset.tone
    await waitFor(() => expect(check('asks')?.textContent).toContain(approvalRuleLabel('hands_off')))
    expect(tone('review')).toBe('ok')

    // Rules that cannot be read hold every call that leaves the conversation, so this is no "none".
    guest_path = { state: 'open', asks: null, reviewed: false }
    fireEvent.click(button(view.container, 'reload')!)
    await waitFor(() => expect(tone('asks')).toBe('warn'))
    expect(tone('review')).toBeUndefined()

    guest_path = { state: 'off', patch_id: 'guests' }
    fireEvent.click(button(view.container, 'reload')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-status').textContent).toContain('guests'))
    expect(check('asks')).toBeNull()
  })

  it('copies a message a guest can follow, with the code on its own line', async () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    guestServer({ code: () => jsonResp(issued) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(button(view.container, 'copy-invitation')).toBeTruthy())
    fireEvent.click(button(view.container, 'copy-invitation')!)
    await waitFor(() => expect(copy).toHaveBeenCalledTimes(1))
    const text = copy.mock.calls[0]![0]
    expect(text.split('\n')).toContain(issued.code)
    expect(text.split('\n').filter(line => line.includes('상수 (Acme)'))).toHaveLength(2)
    expect(text).not.toContain('sangsu')
    expect(view.queryByTestId('slack-app-name-unread')).toBeNull()
  })

  it('says so when the invitation can only name the Keeper', async () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    guestServer({ code: () => jsonResp({ ...issued, app_name: null }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-app-name-unread')).toBeTruthy())
    fireEvent.click(button(view.container, 'copy-invitation')!)
    await waitFor(() => expect(copy).toHaveBeenCalledTimes(1))
    expect(copy.mock.calls[0]![0]).toContain('sangsu')
  })

  it('opens the Rack separately without issuing a code or exposing one in the link', async () => {
    const { sent } = guestServer({ code: () => jsonResp(issued) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    const rack = () => view.getByRole('link')
    await waitFor(() => expect(button(view.container, 'take-code')).toBeTruthy())
    expect(rack().getAttribute('href')).toBe(`#${patchbayPath()}`)
    expect(view.getByTestId('slack-guest-dashboard').querySelector('a')).toBeNull()
    expect(rack().getAttribute('target')).toBe('_blank')
    expect(rack().getAttribute('rel')?.split(' ')).toEqual(expect.arrayContaining(['noopener', 'noreferrer']))
    // Exercise the link without letting happy-dom navigate away from the test.
    rack().addEventListener('click', event => event.preventDefault(), { once: true })
    fireEvent.click(rack())
    expect(sent.map(r => r.method)).toEqual(['GET'])
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-code')).toBeTruthy())
    expect(rack().getAttribute('href')).toBe(`#${patchbayPath()}`)
    expect(sent.filter(r => r.method === 'POST').map(r => r.url)).toEqual([SLACK_GUEST_CODES_PATH])
  })

  it('ends a code invitation and leaves the separate mention list visible and editable', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: CSRF })
    let invited = true
    const { sent } = guestServer({
      list: () => jsonResp({
        owner: OWNER, grants: invited ? [PERSON] : [], invitations: [],
        guest_path: { state: 'open', patch_id: 'partner-requests', mention_list: MENTIONS, asks: [], reviewed: true },
      }),
      revoke: () => {
        invited = false
        return new Response(null, { status: 204 })
      },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" ownership=${{ kind: 'operator' }} />`)
    await view.findByText(PERSON.slack_user_id)
    const dashboardLinks = view.getByTestId('slack-guest-dashboard').querySelectorAll('a')
    expect(Array.from(dashboardLinks, link => link.getAttribute('href'))).toEqual([
      '#' + ROUTE.accountMembers, '#' + ROUTE.accountInvites,
    ])
    dashboardLinks.forEach(link => {
      link.addEventListener('click', event => event.preventDefault(), { once: true })
      fireEvent.click(link)
    })
    fireEvent.click(button(view.container, 'revoke')!)
    expect(view.getByTestId('slack-guest-revoke-confirm').textContent).toContain('멘션 허용 목록')
    expect(sent.map(r => r.method)).toEqual(['GET'])
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await view.findByTestId('slack-guest-empty')
    expect(view.queryByText(PERSON.slack_user_id)).toBeNull()
    expect(view.getByTestId('slack-guest-status').textContent).toContain('직접 멘션')
    expect(view.getByTestId('slack-guest-mentions').querySelector('a')?.getAttribute('href')).toBe(`#${patchbayPath('partner-requests')}`)
    expect(sent.filter(r => r.method !== 'GET').map(r => r.url)).toEqual([`${SLACK_GUESTS_PATH}/guest-a?keeper=sangsu`])
  })

  it('registers the owner only for the named Keeper and never sends a Slack ID', async () => {
    const { sent } = guestServer({ owner: { state: 'unregistered' } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    expect(view.getByRole('heading', { name: 'Slack에서 말 걸 수 있는 사람' })).toBeTruthy()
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
    const { sent } = guestServer({ owner: { ...OWNER, state }, grants: [{ ...PERSON, display_name: '다른 앱' }], invitations: [pending] })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'withdraw')).toBeTruthy())
    expect(view.queryByTestId('slack-guest-name')).toBeNull()
    expect(Boolean(button(view.container, 'register-owner'))).toBe(register)
    expect(button(view.container, 'take-code')).toBeNull()
    fireEvent.click(button(view.container, 'revoke')!)
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(sent.some(r => r.method === 'DELETE' && r.url.includes(PERSON.grant_id))).toBe(true))
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(0)
  })

  it('refreshes the owner when an installation changes during code issue', async () => {
    const owner = { ...OWNER }
    const { sent } = guestServer({ owner, code: () => {
      owner.state = 'app_changed'
      return jsonResp({ code: 'slack_owner_installation_changed', error: '주인 인증을 확인해 주세요.' }, 503)
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    expect(button(view.container, 'take-code')).toBeNull()
    expect(sent.filter(r => r.method === 'GET' && r.url === LIST)).toHaveLength(2)
  })

  it.each([
    { code: 'slack_keeper_app_unavailable', error: '이 Keeper의 Slack 앱 연결을 확인해 주세요.' },
    { code: 'slack_keeper_login_unavailable', error: '이 Keeper의 앱에는 Slack 로그인이 설정되어 있지 않아요.' },
  ])('shows the remedy for $code and keeps owner authentication available', async ({ code, error }) => {
    guestServer({ owner: { state: 'unregistered' }, register: () => jsonResp({ code, error }, 503) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    expect(await view.findByText(error)).toBeTruthy()
    expect(button(view.container, 'register-owner')?.disabled).toBe(false)
    expect(button(view.container, 'take-code')).toBeNull()
  })

  it('keeps unrelated service failures separate from Slack app setup', async () => {
    guestServer({ owner: { state: 'suspended' }, register: () => jsonResp({ error: 'unavailable' }, 503) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    expect(await view.findByText(/잠시 뒤에 다시 해 보세요/)).toBeTruthy()
    expect(button(view.container, 'take-code')).toBeNull()
  })

  it.each([OWNER, { state: 'another' }])('retires a registration error when a second tab completes registration as $state', async registered => {
    const events = watchChanges()
    const owner = { state: 'unregistered' }
    guestServer({ owner, register: () => jsonResp({ code: 'slack_keeper_login_unavailable', error: '설정 확인' }, 503) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    await view.findByTestId('slack-guest-banner')
    await act(async () => { events.changed() })
    expect(view.getByTestId('slack-guest-banner')).toBeTruthy()
    Object.assign(owner, registered)
    await act(async () => { events.changed() })
    expect(view.queryByTestId('slack-guest-banner')).toBeNull()
    expect(button(view.container, 'register-owner')).toBeNull()
    expect(Boolean(button(view.container, 'take-code'))).toBe(registered.state === 'active')
  })

  it('retires a failed owner code when another tab completes registration', async () => {
    const events = watchChanges()
    const owner = { state: 'unregistered' }
    guestServer({ owner, ownerCode: () => jsonResp({ code: 'slack_keeper_app_unavailable', error: '설정 확인' }, 503) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-owner-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-owner-code')!)
    await view.findByTestId('slack-guest-banner')
    Object.assign(owner, OWNER)
    await act(async () => { events.changed() })
    expect(view.queryByTestId('slack-guest-banner')).toBeNull()
  })

  it('can retry the first registration after a refusal if the manager still has access', async () => {
    const { sent } = guestServer({
      owner: { state: 'unregistered' }, register: () => jsonResp({ error: 'forbidden' }, 403),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent).toContain('관리할 권한'))
    await waitFor(() => expect(button(view.container, 'register-owner')?.disabled).toBe(false))
    expect(button(view.container, 'take-code')).toBeNull()
    expect(sent.filter(r => r.method === 'GET' && r.url === LIST)).toHaveLength(2)
  })

  it('drops registration controls when the Keeper can no longer be managed', async () => {
    let allowed = true
    const refused = () => jsonResp({ error: 'forbidden' }, 403)
    const { sent } = guestServer({
      list: () => allowed ? jsonResp({ owner: { state: 'unregistered' }, grants: [], invitations: [] }) : refused(),
      register: () => { allowed = false; return refused() },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')).toBeTruthy())
    fireEvent.click(button(view.container, 'register-owner')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-read-failed')).toBeTruthy())
    expect(button(view.container, 'register-owner')).toBeNull()
    expect(button(view.container, 'take-code')).toBeNull()
    expect(sent.filter(r => r.method === 'POST').map(r => r.url)).toEqual(['/auth/slack/link/start'])
    expect(view.getByTestId('slack-guest-read-failed').textContent).toContain('관리할 권한')
    expect(view.queryByTestId('slack-guest-banner')).toBeNull()
  })

  it.each([
    [202, OWNER_CODE],
    [200, issued.code],
  ] as const)('declines an unconfirmed or foreign owner code (%i)', async (status, code) => {
    const { sent } = guestServer({
      owner: { state: 'suspended' },
      ownerCode: () => jsonResp({ code, expires_at_ms: future }, status),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-owner-code')?.disabled).toBe(false))
    await act(async () => { fireEvent.click(button(view.container, 'take-owner-code')!) })
    expect(view.container.textContent).not.toContain(code)
    expect(view.queryByTestId('slack-owner-code')).toBeNull()
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(1)
  })

  it('never redirects a restored page for a sign-in started before pagehide', async () => {
    const leave = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    const url = 'https://slack.com/openid/connect/authorize?response_type=code&client_id=k&scope=openid&redirect_uri=https%3A%2F%2Fexample.org%2Fauth%2Fslack%2Flink%2Fcallback&state=s&nonce=n'
    const { sent } = guestServer({
      owner: { state: 'unregistered' },
      register: () => jsonResp({ authorization_url: url }),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'register-owner')?.disabled).toBe(false))
    await act(async () => {
      fireEvent.click(button(view.container, 'register-owner')!)
      window.dispatchEvent(new Event('pagehide'))
    })
    expect(leave).not.toHaveBeenCalled()
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(1)
    await act(async () => { fireEvent.click(button(view.container, 'register-owner')!) })
    expect(leave).toHaveBeenCalledTimes(1)
    expect(leave).toHaveBeenCalledWith(url)
  })

  it('registers the owner with a code for the named Keeper', async () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const { sent } = guestServer({
      owner: { state: 'unregistered' },
      ownerCode: () => jsonResp({ code: OWNER_CODE, expires_at_ms: future }),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-owner-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-owner-code')!)
    const panel = await view.findByTestId('slack-owner-code')
    expect(panel.querySelector('code')?.textContent).toBe(OWNER_CODE)
    expect(panel.textContent).toContain(`${new Date(future).toLocaleString()}까지 한 번 쓸 수 있습니다.`)
    expect(sent.filter(r => r.method === 'POST')).toEqual([{
      url: '/auth/slack/link/owner-code', method: 'POST', csrf: CSRF, rawBody: '{"keeper":"sangsu"}',
    }])
    fireEvent.click(button(panel, 'copy-code')!)
    expect(copy).toHaveBeenCalledWith(OWNER_CODE)
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toBe('코드를 복사했습니다.'))
    fireEvent.click(button(view.container, 'reload')!)
    await waitFor(() => expect(button(view.container, 'take-owner-code')).toBeTruthy())
    expect(view.queryByTestId('slack-owner-code')).toBeNull()
  })

  it.each([
    { status: 403, body: { error: 'forbidden' }, told: '이 Keeper를 관리할 권한을 확인해 주세요.' },
    {
      status: 503,
      body: { code: 'slack_keeper_app_unavailable', error: '이 Keeper의 Slack 앱 연결을 확인해 주세요.' },
      told: '이 Keeper의 Slack 앱 연결을 확인해 주세요.',
    },
  ])('says why no owner code was made ($status)', async ({ status, body, told }) => {
    guestServer({ owner: { state: 'suspended' }, ownerCode: () => jsonResp(body, status) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-owner-code')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-owner-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent).toBe(told))
    expect(view.queryByTestId('slack-owner-code')).toBeNull()
  })

  it.each(['partner-requests', undefined])('keeps guest management private and links another admin to the open patch %s', async editorPatch => {
    const asAdmin = (accountId: string) => makeSignedInSession({ role: 'admin', accountId, csrfToken: CSRF })
    authSession.value = asAdmin('acct-owner')
    const switchAccount = (account: string) => act(async () => {
      authSession.value = asAdmin(account)
      sessionEpoch.value += 1
    })
    const { sent } = guestServer({ list: () => {
      const session = authSession.peek()
      return session.kind === 'signed_in' && session.accountId === 'acct-owner'
        ? jsonResp({ owner: OWNER, grants: [PERSON], invitations: [pending] })
        : jsonResp({ owner: { state: 'another' }, grants: [], invitations: [], editor_patch_id: editorPatch,
            former_guests: [PERSON], former_guest_count: 1 })
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" ownership=${{ kind: 'operator' }} />`)
    await view.findByText(PERSON.slack_user_id)
    expect(view.getByTestId('slack-invitation')).toBeTruthy()
    await switchAccount('acct-second-admin')
    const link = await view.findByRole('link', { name: /내 로그인 방식과 계정 ID 확인/ })
    expect(link.getAttribute('href')).toBe('#/account/profile')
    expect(link.getAttribute('target')).toBe('_blank')
    expect(view.getByRole('link', { name: /Patchbay 열기/ }).getAttribute('href')).toBe(`#${patchbayPath(editorPatch)}`)
    expect(view.getByTestId('slack-guest-status').getAttribute('data-tone')).toBe('neutral')
    expect(view.queryByTestId('slack-guest-empty')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(view.queryByTestId('slack-former-guest')).toBeNull()
    expect(view.container.textContent).not.toContain(PERSON.slack_user_id)
    expect(view.container.textContent).not.toContain(OWNER.slack_user_id)
    expect(button(view.container, 'take-code')).toBeNull()
    expect(button(view.container, 'register-owner')).toBeNull()
    expect(button(view.container, 'take-owner-code')).toBeNull()
    expect(button(view.container, 'revoke')).toBeNull()

    await switchAccount('acct-owner')
    await view.findByText(PERSON.slack_user_id)
    expect(view.getByTestId('slack-invitation')).toBeTruthy()
    expect(button(view.container, 'revoke')).toBeTruthy()
    expect(view.queryByRole('link', { name: /내 로그인 방식과 계정 ID 확인/ })).toBeNull()
    expect(sent.map(r => r.method)).toEqual(['GET', 'GET', 'GET'])
  })

  it('marks a held invitation so it can still be revoked', async () => {
    guestServer({ grants: [{ ...PERSON, revocation_pending: true }] })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-pending')).toBeTruthy())
    expect(button(view.container, 'revoke')).toBeTruthy()
  })

  it('allows the owner to retry a code after the guest path is repaired', async () => {
    const said = 'Patchbay의 「설정 오류」에 나온 패치를 고친 뒤'
    const refused = () => jsonResp({ error: 'the guest path is not open', code: 'guest_path_patches_refused' }, 409)
    const { sent } = guestServer({ code: vi.fn(() => jsonResp(issued)).mockImplementationOnce(refused) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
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

  it.each([
    [202, issued.code],
    [200, OWNER_CODE],
  ] as const)('rechecks the guest invitation without exposing an unconfirmed or foreign code (%i)', async (status, code) => {
    const invitations: typeof pending[] = []
    const { sent } = guestServer({ invitations, code: () => {
      invitations.push(pending)
      return jsonResp({ ...issued, code }, status)
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect((await view.findByTestId('slack-invitation')).textContent).toContain(pending.invitation_id)
    expect(view.container.textContent).not.toContain(code)
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'GET'])
  })

  it('makes a guest code of this Keeper and shows it with the instant it ends', async () => {
    const { sent } = guestServer()
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-code').textContent).toContain(issued.code))
    expect(view.getByTestId('slack-guest-code').textContent)
      .toContain(`${new Date(future).toLocaleString()}까지 한 번 쓸 수 있습니다.`)
    expect(button(view.container, 'take-code')?.textContent?.trim()).toBe('새 코드 만들기')
    const post = sent.find(s => s.method === 'POST')
    expect(post?.url).toBe(SLACK_GUEST_CODES_PATH)
    expect(post?.csrf).toBe(CSRF)
    expect(post?.rawBody).toBe('{"keeper":"sangsu"}')
  })

  it('says who may make a code on 403 and shows none', async () => {
    guestServer({ code: () => jsonResp({ error: 'forbidden' }, 403) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByTestId('slack-guest-empty')).toBeTruthy())
    fireEvent.click(button(view.container, 'take-code')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent)
      .toBe('현재 이 Keeper에 등록된 Slack 주인만 여기서 손님을 관리할 수 있습니다.'))
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
  })

  it('withdraws one pending reference separately from a grant with the same ID', async () => {
    const { sent } = guestServer({
      grants: [PERSON], code: () => jsonResp(issued), withdraw: () => new Response(null, { status: 204 }),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByText('주인과 손님 1명에게 답합니다.')
    fireEvent.click(button(view.container, 'take-code')!)
    expect((await view.findByTestId('slack-guest-code')).textContent).toContain(issued.code)
    expect(view.getByTestId('slack-invitation').textContent).not.toContain(issued.code)
    expect(view.getByTestId('slack-invitation').querySelectorAll('time')).toHaveLength(2)
    fireEvent.click(button(view.container, 'withdraw')!)
    expect(button(view.container, 'confirm-revoke')).toBeNull()
    expect(sent.filter(s => s.method === 'DELETE')).toHaveLength(0)
    fireEvent.click(button(view.container, 'confirm-withdraw')!)
    await waitFor(() => expect(shellToasts.value.some(t => t.message === '초대 코드를 폐기했습니다.')).toBe(true))
    await view.findByText('주인과 손님 1명에게 답합니다.')
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(sent.filter(s => s.method === 'DELETE')).toEqual([{
      url: `${SLACK_GUEST_CODES_PATH}/guest-a?keeper=sangsu`, method: 'DELETE', csrf: CSRF, rawBody: undefined,
    }])
    expect(JSON.stringify(sent)).not.toContain(issued.code)
  })

  it('copies only on request and lets the owner hide the secret without cancelling', async () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const { sent } = guestServer({ code: () => jsonResp(issued) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    expect(copy).not.toHaveBeenCalled()
    fireEvent.click(button(view.container, 'copy-code')!)
    expect(copy).toHaveBeenCalledWith(issued.code)
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toBe('코드를 복사했습니다.'))
    fireEvent.click(button(view.container, 'hide-code')!)
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(button(view.container, 'withdraw')).toBeTruthy()
    expect(sent.filter(s => s.method === 'DELETE')).toHaveLength(0)
  })

  it('identifies the issued invitation among equal times after hiding the code and reloading', async () => {
    const other = { ...pending, invitation_id: 'another-invitation' }
    const invitations = [other]
    const { sent } = guestServer({
      invitations,
      code: () => {
        invitations.push(pending)
        return jsonResp(issued)
      },
      withdraw: () => {
        invitations.pop()
        return new Response(null, { status: 204 })
      },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-invitation')
    fireEvent.click(button(view.container, 'take-code')!)
    const panel = await view.findByTestId('slack-guest-code')
    expect(panel.textContent).toContain(issued.invitation_id)
    expect(panel.querySelector('code')?.textContent).toBe(issued.code)
    fireEvent.click(button(panel, 'hide-code')!)
    fireEvent.click(button(view.container, 'reload')!)
    const target = (await view.findByText(issued.invitation_id)).closest('li')!
    expect(view.getByText(other.invitation_id).closest('li')).not.toBe(target)
    expect(view.container.textContent).not.toContain(issued.code)
    fireEvent.click(button(target, 'withdraw')!)
    const confirmation = view.getByTestId('slack-guest-withdraw-confirm')
    expect(confirmation.textContent).toContain(issued.invitation_id)
    fireEvent.click(button(confirmation, 'confirm-withdraw')!)
    expect((await view.findByTestId('slack-invitation')).textContent).toContain(other.invitation_id)
    expect(sent.filter(s => s.method === 'DELETE').map(s => s.url))
      .toEqual([`${SLACK_GUEST_CODES_PATH}/${issued.invitation_id}?keeper=sangsu`])
  })

  it.each(['withdraw', 'take-code'])('drops the revealed code and owner controls on a 401 during %s', async action => {
    const unauthorized = () => jsonResp({ error: 'unauthorized' }, 401)
    const { sent } = guestServer({
      grants: [PERSON],
      code: vi.fn(unauthorized).mockReturnValueOnce(jsonResp(issued)),
      withdraw: unauthorized,
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByText('주인과 손님 1명에게 답합니다.')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    fireEvent.click(button(view.container, action)!)
    if (action === 'withdraw') fireEvent.click(button(view.container, 'confirm-withdraw')!)
    await view.findByTestId('slack-guest-read-failed')
    expect(view.container.textContent).not.toContain(issued.code)
    expect(view.queryByTestId('slack-guest-code-panel')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(view.queryByTestId('slack-guest-withdraw-confirm')).toBeNull()
    expect(button(view.container, 'revoke')).toBeNull()
    expect(sent.filter(s => s.url === LIST && s.method === 'GET')).toHaveLength(1)
  })

  it('reads the resulting grant when redemption won the race', async () => {
    const invitations = [pending]
    const grants: Array<typeof PERSON> = []
    guestServer({ invitations, grants, withdraw: () => {
      invitations.pop()
      grants.push(PERSON)
      return jsonResp({ error: 'no such invitation' }, 404)
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-invitation')
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    fireEvent.click(button(view.container, 'withdraw')!)
    fireEvent.click(button(view.container, 'confirm-withdraw')!)
    await view.findByText('주인과 손님 1명에게 답합니다.')
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(view.getByTestId('slack-guest-banner').textContent).toContain('이미 사용')
    expect(shellToasts.value).toHaveLength(0)
  })

  it.each([
    ['guest_path_patch_not_saved', '서버 로그'],
    ['guest_invitation_reference_failed', '초대 관리 ID'],
  ])('shows the reason when %s confirms that issuance stopped', async (code, reason) => {
    const { sent } = guestServer({ code: () => jsonResp({ code, error: 'issuance refused' }, 500) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    expect((await view.findByTestId('slack-guest-banner')).textContent).toContain(reason)
    expect(button(view.container, 'take-code')?.disabled).toBe(false)
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST'])
  })

  it('keeps guests visible but does not issue until the list of unused invitations is readable', async () => {
    const { sent } = guestServer({
      list: () => jsonResp({ owner: OWNER, grants: [PERSON], invitations: null }),
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    expect((await view.findByTestId('slack-invitations-unread')).textContent).toContain('읽지 못했습니다')
    expect(view.container.textContent).toContain(PERSON.slack_user_id)
    expect(button(view.container, 'take-code')?.disabled).toBe(true)
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(sent.map(r => r.method)).toEqual(['GET'])
  })

  it.each(['lost', 'not saved'] as const)('holds a second issue after %s until a read returns actual references', async result => {
    let reads = 0
    const { sent } = guestServer({
      list: () => {
        reads++
        const invitations = reads === 2 ? null : reads === 1 ? [] : [pending]
        return jsonResp({ owner: OWNER, grants: [PERSON], invitations })
      },
      code: () => {
        if (result === 'lost') throw new TypeError('answer lost after saving')
        return jsonResp({ code: 'guest_invitation_not_saved', error: 'the invitation was not saved' }, 500)
      },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(button(view.container, 'take-code')?.disabled).toBe(false))
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect(await view.findByTestId('slack-invitations-unread')).toBeTruthy()
    expect(view.getByTestId('slack-guest-banner').textContent).toContain(result === 'lost' ? '확인' : '저장하지 못해')
    expect(button(view.container, 'take-code')?.disabled).toBe(true)
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'GET'])
    await act(async () => { fireEvent.click(button(view.container, 'reload')!) })
    expect((await view.findByTestId('slack-invitation')).textContent).toContain(pending.invitation_id)
    expect(button(view.container, 'take-code')?.disabled).toBe(false)
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'GET', 'GET'])
  })

  it.each(['lost', 'partial', 'unclassified 500'] as const)('reads the saved reference after a %s issue response without issuing again', async failure => {
    const invitations: typeof pending[] = []
    const { sent } = guestServer({ invitations, code: () => {
      invitations.push(pending)
      if (failure === 'lost') throw new TypeError('connection closed')
      if (failure === 'unclassified 500') return jsonResp({ error: 'upstream response lost' }, 500)
      return jsonResp({ code: issued.code, expires_at_ms: future })
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect(view.getByTestId('slack-invitation').textContent).toContain(pending.invitation_id)
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(view.container.textContent).not.toContain(issued.code)
    expect(view.getByTestId('slack-guest-banner').textContent).toContain('확인')
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'GET'])
  })

  it('drops the code after a lost withdrawal, even with another reader still waiting for the old list', async () => {
    let resolve!: (response: Response) => void
    const old = new Promise<Response>(done => { resolve = done })
    const list = vi.fn((): Response | Promise<Response> => jsonResp({ owner: OWNER, grants: [], invitations: [] }))
      .mockImplementationOnce(() => jsonResp({ owner: OWNER, grants: [], invitations: [] }))
      .mockImplementationOnce(() => old)
    const { sent } = guestServer({
      list, code: () => jsonResp(issued), withdraw: () => { throw new TypeError('response lost') },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    const before = listSlackGuests('sangsu')
    fireEvent.click(button(view.container, 'withdraw')!)
    await act(async () => { fireEvent.click(button(view.container, 'confirm-withdraw')!) })
    resolve(jsonResp({ owner: OWNER, grants: [], invitations: [pending] }))
    await act(async () => {
      expect(await before).toMatchObject({ ok: true, value: { invitations: [{ invitationId: pending.invitation_id }] } })
    })
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(view.getByTestId('slack-guest-empty')).toBeTruthy()
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'GET', 'DELETE', 'GET'])
    expect(shellToasts.value).toHaveLength(0)
  })

  it.each([503, 202])('shows a pending revocation after HTTP %i without claiming success or repeating it', async status => {
    const guest = { ...PERSON }
    const { sent } = guestServer({ grants: [guest], revoke: () => {
      guest.revocation_pending = true
      return jsonResp({}, status)
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByText(PERSON.slack_user_id)
    fireEvent.click(button(view.container, 'revoke')!)
    await act(async () => { fireEvent.click(button(view.container, 'confirm-revoke')!) })
    expect(view.getByTestId('slack-guest-pending')).toBeTruthy()
    expect(view.getByTestId('slack-guest-banner').textContent).toContain('확인')
    expect(shellToasts.value).toHaveLength(0)
    expect(sent.map(r => r.method)).toEqual(['GET', 'DELETE', 'GET'])
  })

  it('shows the older grant that a half-done removal left, with its own button', async () => {
    let left = false
    const former = { grant_id: 'g-older', team_id: PERSON.team_id, slack_user_id: PERSON.slack_user_id }
    const { sent } = guestServer({
      list: () => jsonResp(left
        ? { owner: OWNER, grants: [], invitations: [], former_guests: [former], former_guest_count: 1 }
        : { owner: OWNER, grants: [PERSON], invitations: [] }),
      revoke: () => { left = true; return jsonResp({ code: 'slack_guest_older_grants_left', error: 'not written' }, 503) },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByText(PERSON.slack_user_id)
    fireEvent.click(button(view.container, 'revoke')!)
    await act(async () => { fireEvent.click(button(view.container, 'confirm-revoke')!) })
    const row = await view.findByTestId('slack-former-guest')
    expect(view.getByTestId('slack-guest-banner').textContent).toContain('예전 허락이 남았습니다')
    expect(shellToasts.value).toHaveLength(0)
    fireEvent.click(button(row, 'revoke')!)
    await act(async () => { fireEvent.click(button(view.container, 'confirm-revoke')!) })
    expect(sent.filter(r => r.method === 'DELETE').map(r => r.url.includes('g-older'))).toEqual([false, true])
  })

  it('leaves only a manual read when withdrawal and its fresh list both lose their responses', async () => {
    let online = true
    const { sent } = guestServer({
      list: () => {
        if (!online) throw new TypeError('offline')
        return jsonResp({ owner: OWNER, grants: [], invitations: [] })
      },
      code: () => jsonResp(issued),
      withdraw: () => { online = false; throw new TypeError('offline') },
    })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    fireEvent.click(button(view.container, 'withdraw')!)
    await act(async () => { fireEvent.click(button(view.container, 'confirm-withdraw')!) })
    expect(view.getByTestId('slack-guest-read-failed')).toBeTruthy()
    expect(view.queryByTestId('slack-guest-code-panel')).toBeNull()
    expect(button(view.container, 'withdraw')).toBeNull()
    online = true
    fireEvent.click(button(view.container, 'reload')!)
    await view.findByTestId('slack-guest-empty')
    expect(sent.map(r => r.method)).toEqual(['GET', 'POST', 'DELETE', 'GET', 'GET'])
  })

  it('clears a revealed code on an account change even on the same Keeper', async () => {
    const { sent } = guestServer({ code: () => jsonResp(issued) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    act(() => { sessionEpoch.value += 1 })
    await waitFor(() => expect(sent.filter(s => s.method === 'GET')).toHaveLength(2))
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
  })

  it('removes a one-time secret at its deadline without a network poll', async () => {
    const { sent } = guestServer({ code: () => jsonResp({ ...issued, issued_at_ms: 1, expires_at_ms: 5000 }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    vi.useFakeTimers()
    try {
      vi.setSystemTime(1000)
      await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
      expect(view.getByTestId('slack-guest-code')).toBeTruthy()
      act(() => { vi.advanceTimersByTime(4000) })
      expect(view.queryByTestId('slack-guest-code')).toBeNull()
      expect(view.queryByTestId('slack-invitation')).toBeNull()
      expect(sent.filter(s => s.method === 'GET')).toHaveLength(1)
    } finally {
      vi.useRealTimers()
    }
  })

  it('expires pending references one deadline at a time even without a visible code', async () => {
    const now = Date.now()
    const first = { ...pending, issued_at_ms: now, expires_at_ms: now + 1000 }
    const second = { ...first, invitation_id: 'later', expires_at_ms: now + 3000 }
    const { sent } = guestServer({ invitations: [first, second] })
    vi.useFakeTimers({ now })
    try {
      let view!: ReturnType<typeof render>
      await act(async () => { view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`) })
      const firstRow = view.getByText(first.invitation_id).closest('li')!
      fireEvent.click(button(firstRow, 'withdraw')!)
      act(() => { vi.advanceTimersByTime(1000) })
      expect(view.queryByTestId('slack-guest-withdraw-confirm')).toBeNull()
      expect(view.getByTestId('slack-invitation').textContent).toContain(second.invitation_id)
      act(() => { vi.advanceTimersByTime(2000) })
      expect(view.queryByTestId('slack-invitation')).toBeNull()
      expect(sent).toHaveLength(1)
    } finally {
      vi.useRealTimers()
    }
  })

  it('keeps only the matching pending code on connector notices and removes it after DM redemption', async () => {
    const events = watchChanges()
    const invitations: typeof pending[] = []
    const grants: Array<typeof PERSON & { display_name?: string }> = []
    const { sent } = guestServer({ invitations, grants, code: () => {
      invitations.push(pending)
      return jsonResp(issued)
    } })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    await view.findByTestId('slack-guest-code')
    const reads = () => sent.filter(s => s.url === LIST).length
    await act(async () => { events.changed('keeper_row') })
    expect(reads()).toBe(1)
    await act(async () => { events.changed(); events.changed() })
    expect(reads()).toBe(2)
    expect(view.getByTestId('slack-guest-code').textContent).toContain(issued.code)
    invitations.pop()
    grants.push(PERSON)
    await act(async () => { events.changed() })
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(button(view.container, 'revoke')).toBeTruthy()
    expect(view.queryByTestId('slack-guest-name')).toBeNull()
    grants[0] = { ...PERSON, display_name: '김손님' }
    await act(async () => { events.changed() })
    expect(view.getByTestId('slack-guest-name').textContent).toBe('김손님')
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(view.getByText(PERSON.slack_user_id)).toBeTruthy()
    view.unmount()
    await act(async () => { events.reconnect(); events.changed() })
    expect(reads()).toBe(4)
  })

  it('ignores a late read that predates redemption and catches up on reconnect', async () => {
    const events = watchChanges()
    let finish!: (response: Response) => void
    const slow = new Promise<Response>(resolve => { finish = resolve })
    const old = () => jsonResp({ owner: OWNER, grants: [], invitations: [pending] })
    const list = vi.fn((): Response | Promise<Response> => jsonResp({ owner: OWNER, grants: [PERSON], invitations: [] }))
      .mockImplementationOnce(old).mockImplementationOnce(() => slow)
    guestServer({ list })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-invitation')
    await act(async () => { events.changed() })
    expect(list).toHaveBeenCalledTimes(2)
    await act(async () => { events.reconnect() })
    expect(button(view.container, 'revoke')).toBeTruthy()
    await act(async () => { finish(old()) })
    expect(view.queryByTestId('slack-invitation')).toBeNull()
    expect(button(view.container, 'revoke')).toBeTruthy()
  })

  it('waits for a previous panel to finish issuing before checking the same Keeper', async () => {
    let finish!: (response: Response) => void
    const invitations: typeof pending[] = []
    const { sent } = guestServer({ invitations, code: () => new Promise(resolve => { finish = resolve }) })
    const card = () => render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    const first = card()
    await first.findByTestId('slack-guest-empty')
    await act(async () => { fireEvent.click(button(first.container, 'take-code')!) })
    first.unmount()
    const next = card()
    await act(async () => {})
    expect(button(next.container, 'take-code')).toBeNull()
    expect(sent.map(request => request.method)).toEqual(['GET', 'POST'])
    invitations.push(pending)
    await act(async () => { finish(jsonResp(issued)) })
    expect((await next.findByTestId('slack-invitation')).textContent).toContain(pending.invitation_id)
    expect(button(next.container, 'copy-code')).toBeNull()
    expect(next.container.textContent).not.toContain(issued.code)
    expect(sent.map(request => request.method)).toEqual(['GET', 'POST', 'GET'])
  })

  it('reads a change during issuance after the write, without restoring a consumed code', async () => {
    const events = watchChanges()
    let finish!: (response: Response) => void
    const grants: typeof PERSON[] = []
    const { sent } = guestServer({ grants, code: () => new Promise(resolve => { finish = resolve }) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    fireEvent.click(button(view.container, 'take-code')!)
    grants.push(PERSON)
    await act(async () => { events.changed() })
    expect(sent.filter(s => s.method === 'GET')).toHaveLength(1)
    await act(async () => { finish(jsonResp(issued)) })
    expect(button(view.container, 'revoke')).toBeTruthy()
    expect(view.queryByTestId('slack-guest-code')).toBeNull()
    expect(view.queryByTestId('slack-invitation')).toBeNull()
  })

  it('discards a read begun before issue and clears the code if its app is replaced', async () => {
    const events = watchChanges()
    let finish!: (response: Response) => void
    const older = new Promise<Response>(resolve => { finish = resolve })
    const owner = { ...OWNER }
    const beforeIssue = () => jsonResp({ owner: OWNER, grants: [], invitations: [] })
    const list = vi.fn((): Response | Promise<Response> => jsonResp({ owner, grants: [], invitations: [pending] }))
      .mockImplementationOnce(beforeIssue).mockImplementationOnce(() => older)
    guestServer({ list, code: () => jsonResp(issued) })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await view.findByTestId('slack-guest-empty')
    await act(async () => { events.changed() })
    await act(async () => { fireEvent.click(button(view.container, 'take-code')!) })
    expect(list).toHaveBeenCalledTimes(3)
    await act(async () => { finish(beforeIssue()) })
    expect(view.getByTestId('slack-guest-code').textContent).toContain(issued.code)
    owner.state = 'app_changed'
    await act(async () => { events.changed() })
    expect(button(view.container, 'copy-code')).toBeNull()
    expect(button(view.container, 'withdraw')).toBeTruthy()
    expect(button(view.container, 'register-owner')).toBeTruthy()
  })

  it('revokes after a confirmation, by the grant id in the path', async () => {
    const { sent } = guestServer({ grants: [PERSON] })
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText('주인과 손님 1명에게 답합니다.')).toBeTruthy())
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
    const view = render(html`<${SlackGuestsCard} route=${cardRoute} keeperName="sangsu" />`)
    await waitFor(() => expect(view.getByText('주인과 손님 1명에게 답합니다.')).toBeTruthy())
    fireEvent.click(button(view.container, 'revoke')!)
    fireEvent.click(button(view.container, 'confirm-revoke')!)
    await waitFor(() => expect(view.getByTestId('slack-guest-banner').textContent).toBe('이 허락은 이미 없습니다. 목록을 다시 읽습니다.'))
    await waitFor(() => expect(sent.filter(s => s.method === 'GET')).toHaveLength(2))
  })
})

describe('who sees the card of who a Keeper answers in Slack', () => {
  it.each(['worker', 'admin'] as const)('lets the %s owning a personal Keeper manage codes without offering an operator list', async role => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role, accountId: 'acct-owner', csrfToken: CSRF })
    const { sent } = guestServer({ list: () => jsonResp({
      owner: OWNER, grants: [PERSON], invitations: [],
      guest_path: { state: 'open', patch_id: 'my-guests', mention_list: null, asks: [], reviewed: false },
    }) })
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} onMutated=${vi.fn()} />`)
    openKeeperSettings('sangsu', 'connections')
    await view.findByText(PERSON.slack_user_id)
    expect(button(view.container, 'take-code')).toBeTruthy()
    expect(view.queryByTestId('slack-guest-mentions')).toBeNull()
    fireEvent.click(button(view.container, 'revoke')!)
    expect(view.getByTestId('slack-guest-revoke-confirm').textContent).not.toContain('멘션 허용 목록')
    expect(sent.some(request => request.method === 'DELETE')).toBe(false)
  })

  it('hides it from an Admin on the Person Keeper of another person', () => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin', csrfToken: CSRF })
    guestServer()
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} onMutated=${vi.fn()} />`)
    openKeeperSettings('sangsu', 'connections')
    expect(view.queryByTestId('keeper-slack-guests-card')).toBeNull()
  })
})

describe('decodeSlackGuestCode', () => {
  it('requires the code, its management reference and whole timestamps together', () => {
    expect(() => decodeSlackGuestCode(pending)).toThrow()
    expect(() => decodeSlackGuestCode({ ...issued, code: '' })).toThrow()
    expect(() => decodeSlackGuestCode({ ...issued, expires_at_ms: future + 0.5 })).toThrow()
    expect(() => decodeSlackGuestCode({ ...issued, issued_at_ms: pending.issued_at_ms + 0.5 })).toThrow()
    expect(() => decodeSlackGuestCode({ code: issued.code, expires_at_ms: future })).toThrow()
    expect(decodeSlackGuestCode(issued).invitation.invitationId).toBe(pending.invitation_id)
  })
})

describe('decodeSlackGuests', () => {
  it('rejects ambiguous, private or unscoped invitation rows', () => {
    const decode = (invitations: unknown, owner: unknown = OWNER) => decodeSlackGuests({ owner, grants: [], invitations })
    expect(() => decode([issued])).toThrow()
    expect(() => decode([pending, pending])).toThrow()
    expect(() => decode([{ ...pending, expires_at_ms: pending.issued_at_ms }])).toThrow()
    expect(() => decode([pending], { state: 'another' })).toThrow()
    expect(() => decodeSlackGuestCode({ ...issued, code: issued.invitation_id })).toThrow()
    expect(() => decodeSlackGuests({ owner: OWNER, grants: [] })).toThrow()
  })

  it('refuses an open path that does not say what holds a guest', () => {
    const read = (guest_path: unknown) => () => decodeSlackGuests({ owner: OWNER, grants: [], invitations: [], guest_path })
    expect(read({ state: 'open', asks: null, reviewed: false })).not.toThrow()
    expect(read({ state: 'open' })).toThrow()
    expect(read({ state: 'open', reviewed: true })).toThrow()
    expect(read({ state: 'open', asks: [], reviewed: null })).toThrow()
    expect(read({ state: 'open', asks: [1], reviewed: true })).toThrow()
  })

  it('refuses unknown owners, duplicate grants and grants without an active owner', () => {
    expect(() => decodeSlackGuests({ invitations: [], owner: { state: 'unexpected' }, grants: [] })).toThrow()
    expect(() => decodeSlackGuests({ invitations: [], owner: OWNER, grants: [PERSON, PERSON] })).toThrow()
    expect(() => decodeSlackGuests({ invitations: [], owner: { state: 'another' }, grants: [PERSON] })).toThrow()
    expect(() => decodeSlackGuests({ invitations: [], owner: OWNER, grants: [{ ...PERSON, slack_user_id: '' }] })).toThrow()
  })
})
