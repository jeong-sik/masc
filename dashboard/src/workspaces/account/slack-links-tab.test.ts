// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { ROUTE } from '../../routes/paths'
import { ACCOUNT_SUBROUTES, resolveRoute, ROUTE_MANIFEST, WORKSPACE_NAV } from '../../routes/router'
import { buildPaletteCommands } from '../../shell/command-palette'
import { AccountWorkspace } from './index'
import { SLACK_LINK_CODE_PATH, SLACK_LINK_START_PATH, SLACK_LINK_UNLINK_PATH, SLACK_LINKS_PATH } from './slack-links-wire'

const LINK_CODE = 'masc-link-' + '0a'.repeat(16)
const CSRF = 'csrf-slack-1'
const SLACK_AUTHORIZE = 'https://slack.com/openid/connect/authorize?response_type=code&client_id=k&scope=openid&redirect_uri=https%3A%2F%2Fexample.org%2Fauth%2Fslack%2Flink%2Fcallback&state=s&nonce=n'

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

const LINK_A = { link_id: 'slack-link-a', team_id: 'T0AAA', slack_user_id: 'U0AAA' }
const LINK_B = { link_id: 'slack-link-b', team_id: 'T0BBB', slack_user_id: 'U0BBB' }

interface Sent {
  readonly url: string
  readonly method: string
  readonly csrf: string | undefined
  readonly body: unknown
}

/** A server that answers the list from `links`, and the start and the unlink with what the case sets. */
function slackServer(options: {
  links?: Array<typeof LINK_A>
  connect?: boolean
  list?: () => Response | Promise<Response>
  start?: () => Response
  unlink?: (linkId: string) => Response
  code?: () => Response | Promise<Response>
} = {}) {
  const links = options.links ?? []
  const sent: Sent[] = []
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    const method = init?.method ?? 'GET'
    const headers = (init?.headers ?? {}) as Record<string, string>
    const body = typeof init?.body === 'string' ? JSON.parse(init.body) as unknown : undefined
    sent.push({ url, method, csrf: headers['x-masc-csrf-token'], body })
    if (url === SLACK_LINKS_PATH && method === 'GET') {
      return options.list ? options.list() : jsonResp({ slack_links: links, connect: options.connect ?? true })
    }
    if (url === SLACK_LINK_START_PATH && method === 'POST') {
      return options.start ? options.start() : jsonResp({ authorization_url: SLACK_AUTHORIZE })
    }
    if (url === SLACK_LINK_UNLINK_PATH && method === 'POST') {
      const linkId = (body as { link_id: string }).link_id
      if (options.unlink) return options.unlink(linkId)
      const at = links.findIndex(link => link.link_id === linkId)
      if (at < 0) return jsonResp({ error: 'this person has no Slack link' }, 404)
      links.splice(at, 1)
      return new Response(null, { status: 204 })
    }
    if (url === SLACK_LINK_CODE_PATH && method === 'POST' && options.code) return options.code()
    return jsonResp({ error: `unexpected ${method} ${url}` }, 500)
  })
  return { sent, links }
}

const button = (root: ParentNode, action: string) =>
  root.querySelector<HTMLButtonElement>(`button[data-action="${action}"]`)

describe('Account → Slack (SlackLinksTab)', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ accountId: 'u-worker', role: 'worker', csrfToken: CSRF })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  async function openTab(): Promise<void> {
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'slack', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
  }

  it('is a tab of every signed-in person at /account/slack, in the routes, the navigation and the palette', () => {
    expect(ROUTE.accountSlack).toBe('/account/slack')
    expect(resolveRoute(ROUTE.accountSlack)).toMatchObject({ workspace: 'account', subroute: 'slack', access: 'public' })
    const account = WORKSPACE_NAV.find(workspace => workspace.id === 'account')!
    expect(ACCOUNT_SUBROUTES.find(tab => tab.id === 'slack')).toMatchObject({
      labelCopy: { ko: 'Slack' },
      path: '/account/slack',
      access: 'public',
    })
    expect(account.subtabs.find(tab => tab.id === 'profile')?.activeSubroutes).toContain('slack')
    expect(ROUTE_MANIFEST.find(entry => entry.id === 'account-slack')).toMatchObject({
      workspace: 'account',
      subroute: 'slack',
      path: '/account/slack',
      access: 'public',
    })
    for (const session of [makeSignedInSession({ role: 'worker' }), makePlayerSession()]) {
      const command = buildPaletteCommands(session).find(entry => entry.id === 'account:slack')!
      expect(Boolean(command.locked)).toBe(false)
      expect(command.destination).toBe('/account/slack')
    }
  })

  it('says it is loading, then lists each link with its workspace and Slack user', async () => {
    let answer!: () => void
    const ready = new Promise<void>(resolve => { answer = resolve })
    slackServer({
      list: async () => {
        await ready
        return jsonResp({ slack_links: [LINK_A, LINK_B], connect: true })
      },
    })
    await openTab()
    expect(container.querySelector('[role="status"]')?.textContent).toContain('불러오는 중')

    await act(async () => { answer() })
    await waitFor(() => expect(container.querySelectorAll('[data-slack-link-id]')).toHaveLength(2))
    const rowA = container.querySelector('[data-slack-link-id="slack-link-a"]')!
    expect(rowA.textContent).toContain('T0AAA')
    expect(rowA.textContent).toContain('U0AAA')
    expect(container.querySelector('.ap-card-title')?.textContent).toBe('Slack 계정 (2)')
    expect(button(container, 'connect')).not.toBeNull()
    expect(container.querySelector('[role="status"]')).toBeNull()
  })

  it('keeps a provisional list out of both the empty and connected states', async () => {
    slackServer({ list: () => jsonResp({ slack_links: [LINK_A], connect: true }, 202) })
    await openTab()
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-read-failed"]')).not.toBeNull())
    expect(button(container, 'connect')).toBeNull()
    expect(button(container, 'unlink')).toBeNull()
    expect(container.querySelector('[data-testid="slack-link-empty"]')).toBeNull()
  })

  it('shows a player the tab and the empty state', async () => {
    authSession.value = makePlayerSession()
    const { sent } = slackServer()
    await openTab()
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-empty"]')?.textContent)
      .toBe('연결된 Slack 계정이 없습니다.'))
    expect(container.querySelector('[data-testid="account-role-restricted"]')).toBeNull()
    expect(sent.map(request => `${request.method} ${request.url}`)).toEqual([`GET ${SLACK_LINKS_PATH}`])
  })

  it('starts a link with the CSRF header and the dashboard as the way back, then leaves for Slack and frees the tab', async () => {
    const leave = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    const { sent } = slackServer({ links: [LINK_A] })
    await openTab()
    await waitFor(() => expect(button(container, 'connect')).not.toBeNull())

    await act(async () => { fireEvent.click(button(container, 'connect')!) })
    await waitFor(() => expect(leave).toHaveBeenCalledWith(SLACK_AUTHORIZE))
    expect(sent.find(request => request.url === SLACK_LINK_START_PATH)).toEqual({
      url: SLACK_LINK_START_PATH,
      method: 'POST',
      csrf: CSRF,
      body: { return: 'dashboard' },
    })
    // A page that asks before it unloads can keep the person here: the tab must not stay busy then.
    await waitFor(() => expect(button(container, 'connect')?.disabled).toBe(false))
    expect(button(container, 'connect')?.textContent?.trim()).toBe('Slack 연결')
    expect(button(container, 'unlink')?.disabled).toBe(false)
  })

  it.each([
    ['a server without a Slack client (404)', () => jsonResp({ error: 'not configured' }, 404), '이 서버에는 Slack 연결이 설정되어 있지 않습니다.'],
    ['a server that takes no request now (503)', () => jsonResp({ error: 'accounts are off' }, 503), '지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'],
    ['a javascript: address', () => jsonResp({ authorization_url: 'javascript:alert(1)' }), 'Slack 연결을 시작하지 못했습니다: The authorization_url is not https'],
    ['an http: address', () => jsonResp({ authorization_url: 'http://slack.com/openid/connect/authorize' }), 'Slack 연결을 시작하지 못했습니다: The authorization_url is not https'],
    ['a data: address', () => jsonResp({ authorization_url: 'data:text/html,<p>x</p>' }), 'Slack 연결을 시작하지 못했습니다: The authorization_url is not https'],
  ])('does not leave when the start is refused: %s', async (_label, start, words) => {
    const leave = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    slackServer({ links: [LINK_A], start })
    await openTab()
    await waitFor(() => expect(button(container, 'connect')).not.toBeNull())

    await act(async () => { fireEvent.click(button(container, 'connect')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-banner"]')?.textContent).toBe(words))
    expect(leave).not.toHaveBeenCalled()
    expect(button(container, 'connect')?.disabled).toBe(false)
  })

  it.each([
    [202, SLACK_AUTHORIZE],
    [200, SLACK_AUTHORIZE.replace('slack.com', 'example.org')],
    [200, SLACK_AUTHORIZE.replace('/authorize', '/another')],
    [200, SLACK_AUTHORIZE + '&state=another'],
  ] as const)('stays on the page for an unconfirmed sign-in (%i, %s)', async (status, address) => {
    const leave = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    slackServer({ start: () => jsonResp({ authorization_url: address }, status) })
    await openTab()
    await waitFor(() => expect(button(container, 'connect')?.disabled).toBe(false))
    await act(async () => { fireEvent.click(button(container, 'connect')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-banner"]')).not.toBeNull())
    expect(leave).not.toHaveBeenCalled()
  })

  it('unlinks only after an inline confirmation, with the CSRF header, and reads the list again', async () => {
    const { sent } = slackServer({ links: [LINK_A, LINK_B] })
    await openTab()
    await waitFor(() => expect(container.querySelectorAll('[data-slack-link-id]')).toHaveLength(2))
    const rowA = () => container.querySelector('[data-slack-link-id="slack-link-a"]')

    await act(async () => { fireEvent.click(button(rowA()!, 'unlink')!) })
    expect(rowA()!.querySelector('[data-testid="slack-unlink-confirm"]')).not.toBeNull()
    expect(sent.some(request => request.url === SLACK_LINK_UNLINK_PATH)).toBe(false)

    const cancel = Array.from(rowA()!.querySelectorAll('button')).find(b => b.textContent?.trim() === '취소')!
    await act(async () => { fireEvent.click(cancel) })
    expect(rowA()!.querySelector('[data-testid="slack-unlink-confirm"]')).toBeNull()

    await act(async () => { fireEvent.click(button(rowA()!, 'unlink')!) })
    await act(async () => { fireEvent.click(button(rowA()!, 'confirm-unlink')!) })
    await waitFor(() => expect(container.querySelectorAll('[data-slack-link-id]')).toHaveLength(1))
    expect(rowA()).toBeNull()
    expect(sent.find(request => request.url === SLACK_LINK_UNLINK_PATH)).toEqual({
      url: SLACK_LINK_UNLINK_PATH,
      method: 'POST',
      csrf: CSRF,
      body: { link_id: 'slack-link-a' },
    })
    expect(sent.filter(request => request.url === SLACK_LINKS_PATH)).toHaveLength(2)
    expect(shellToasts.value.map(toast => toast.message)).toContain('Slack 계정 연결을 끊었습니다.')
  })

  it.each([200, 202, 503])('rechecks a possibly completed unlink without repeating it (%i)', async status => {
    let reads = 0
    let release!: (value: Response) => void
    const fresh = new Promise<Response>(resolve => { release = resolve })
    const { sent } = slackServer({
      list: () => ++reads === 1 ? jsonResp({ slack_links: [LINK_A], connect: true }) : fresh,
      unlink: () => jsonResp({ ok: true }, status),
    })
    await openTab()
    await waitFor(() => expect(button(container, 'unlink')?.disabled).toBe(false))
    await act(async () => { fireEvent.click(button(container, 'unlink')!) })
    const confirm = button(container, 'confirm-unlink')!
    await act(async () => {
      fireEvent.click(confirm)
      fireEvent.click(confirm)
    })
    await waitFor(() => expect(reads).toBe(2))
    expect(button(container, 'unlink')?.disabled).toBe(true)
    expect(container.querySelector('[data-testid="slack-link-banner"]')).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    await act(async () => { release(jsonResp({ slack_links: [LINK_B], connect: true })) })
    await waitFor(() => expect(container.querySelector('[data-slack-link-id="slack-link-b"]')).not.toBeNull())
    expect(container.querySelector('[data-slack-link-id="slack-link-a"]')).toBeNull()
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(1)
  })

  it('rechecks the link when the server cannot find it for this person', async () => {
    const { sent } = slackServer({
      links: [LINK_A],
      unlink: () => jsonResp({ error: 'this person has no Slack link slack-link-a' }, 404),
    })
    await openTab()
    await waitFor(() => expect(button(container, 'unlink')).not.toBeNull())
    await act(async () => { fireEvent.click(button(container, 'unlink')!) })
    await act(async () => { fireEvent.click(button(container, 'confirm-unlink')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-banner"]')?.textContent)
      .toBe('이 계정에서 해당 연결을 찾지 못했습니다. 목록을 다시 읽습니다.'))
    await waitFor(() => expect(sent.filter(request => request.url === SLACK_LINKS_PATH)).toHaveLength(2))
  })

  it('offers no start on a server without a Slack client, and still unlinks', async () => {
    slackServer({ links: [LINK_A], connect: false })
    await openTab()
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-not-configured"]')).not.toBeNull())
    expect(button(container, 'connect')).toBeNull()
    expect(button(container, 'unlink')).not.toBeNull()
  })

  it.each([
    ['a server that takes no request now (503)', 503, '지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'],
    ['a session that ended (401)', 401, '로그인이 끝났습니다. 다시 로그인한 뒤에 해 보세요.'],
    ['a failure of the server (500)', 500, '연결된 Slack 계정을 읽지 못했습니다: store offline'],
  ])('says why the list was not read, with no empty state and no start: %s', async (_label, status, words) => {
    slackServer({ list: () => jsonResp({ error: 'store offline' }, status) })
    await openTab()
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-read-failed"]')?.textContent).toBe(words))
    expect(container.querySelector('[data-testid="slack-link-empty"]')).toBeNull()
    expect(button(container, 'connect')).toBeNull()
  })

  it('takes a one-time code with the CSRF header and an empty body, and shows it with its warning, without a Slack client', async () => {
    const CODE = LINK_CODE
    const { sent } = slackServer({
      connect: false,
      code: () => jsonResp({ code: CODE, expires_at_ms: Date.now() + 60_000 }),
    })
    await openTab()
    await waitFor(() => expect(button(container, 'take-code')).not.toBeNull())
    expect(button(container, 'connect')).toBeNull()

    await act(async () => { fireEvent.click(button(container, 'take-code')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-code"]')).not.toBeNull())
    const shown = container.querySelector('[data-testid="slack-link-code"]')!
    expect(shown.querySelector('code')?.textContent).toBe(CODE)
    expect(shown.textContent).toContain('이 코드를 남에게 주지 마세요.')
    expect(button(container, 'take-code')?.textContent?.trim()).toBe('새 코드 받기')
    expect(sent.filter(request => request.url === SLACK_LINK_CODE_PATH)).toEqual([
      { url: SLACK_LINK_CODE_PATH, method: 'POST', csrf: CSRF, body: {} },
    ])
  })

  it.each([
    [202, LINK_CODE, 60_000],
    [200, LINK_CODE.replace('link', 'owner'), 60_000],
    [200, LINK_CODE, -1],
  ] as const)('retires the old code even when its replacement is doubtful (%i, %s, %i)', async (status, code, ttl) => {
    let issued = 0
    slackServer({ code: () => ++issued === 1
      ? jsonResp({ code: LINK_CODE, expires_at_ms: Date.now() + 60_000 })
      : jsonResp({ code, expires_at_ms: Date.now() + ttl }, status) })
    await openTab()
    await waitFor(() => expect(button(container, 'take-code')?.disabled).toBe(false))
    await act(async () => { fireEvent.click(button(container, 'take-code')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-code"]')).not.toBeNull())
    await act(async () => { fireEvent.click(button(container, 'take-code')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-banner"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="slack-link-code"]')).toBeNull()
    expect(issued).toBe(2)
  })

  it('discards a late code across pagehide without a second issue', async () => {
    let release!: (value: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const { sent } = slackServer({ code: () => pending })
    await openTab()
    await waitFor(() => expect(button(container, 'take-code')?.disabled).toBe(false))
    await act(async () => {
      fireEvent.click(button(container, 'take-code')!)
      fireEvent.click(button(container, 'take-code')!)
      window.dispatchEvent(new Event('pagehide'))
    })
    await act(async () => { release(jsonResp({ code: LINK_CODE, expires_at_ms: Date.now() + 60_000 })) })
    await waitFor(() => expect(button(container, 'take-code')?.disabled).toBe(false))
    expect(container.querySelector('[data-testid="slack-link-code"]')).toBeNull()
    expect(sent.filter(r => r.method === 'POST')).toHaveLength(1)
  })

  it('hides the code on its deadline without another network read', async () => {
    const { sent } = slackServer({ code: () => jsonResp({ code: LINK_CODE, expires_at_ms: Date.now() + 5000 }) })
    await openTab()
    await waitFor(() => expect(button(container, 'take-code')?.disabled).toBe(false))
    vi.useFakeTimers()
    try {
      await act(async () => { fireEvent.click(button(container, 'take-code')!) })
      expect(container.querySelector('[data-testid="slack-link-code"]')).not.toBeNull()
      act(() => { vi.advanceTimersByTime(5000) })
      expect(container.querySelector('[data-testid="slack-link-code"]')).toBeNull()
      expect(sent).toHaveLength(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it('says a code it could not take, and shows none', async () => {
    slackServer({ code: () => jsonResp({ error: 'accounts are off' }, 503) })
    await openTab()
    await waitFor(() => expect(button(container, 'take-code')).not.toBeNull())
    await act(async () => { fireEvent.click(button(container, 'take-code')!) })
    await waitFor(() => expect(container.querySelector('[data-testid="slack-link-banner"]')?.textContent)
      .toBe('지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'))
    expect(container.querySelector('[data-testid="slack-link-code"]')).toBeNull()
    expect(button(container, 'take-code')?.disabled).toBe(false)
  })
})
