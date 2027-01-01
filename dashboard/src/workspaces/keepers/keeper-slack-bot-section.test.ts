// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { fetchGateConnectorsGql } from '../../api/gate-connectors-read'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { copyToClipboard } from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperSlackBotSection } from './keeper-slack-bot-section'
import { navigate, resolveRoute } from '../../routes/router'
import { KeeperSlackCards } from './keeper-slack-cards'
import { SLACK_REQUIRED_BOT_SCOPES } from '../runtime/slack-agent-manifest'

const { mockPushShellToast } = vi.hoisted(() => ({
  mockPushShellToast: vi.fn<(message: string, tone?: string, durationMs?: number) => number>(),
}))

vi.mock(import('../../api/gate-connectors-read'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchGateConnectorsGql: vi.fn(),
}))

vi.mock(import('../../components/common/copyable-code'), async importOriginal => ({
  ...await importOriginal(),
  copyToClipboard: vi.fn(async () => true),
}))

vi.mock(import('../../shell/shell-state'), async importOriginal => ({
  ...await importOriginal(),
  pushShellToast: mockPushShellToast,
}))

type Sent = { readonly url: string; readonly method: string; readonly body: unknown }

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function change(keeper: string, result: 'saved' | 'removed' | 'file_absent' | 'orphan_removed') {
  return {
    channel: 'slack',
    status: 'disconnected',
    slack_app_change: { keeper_name: keeper, result },
    slack_apps: { apps: result === 'saved' ? [keeperApp(keeper)] : [], stray_files: [], folder_error: null },
  }
}

function keeperApp(keeperName: string, overrides: Partial<SlackAppRow> = {}): SlackAppRow {
  return {
    keeper_name: keeperName,
    phase: 'open',
    connected: true,
    gateway_state: 'connected',
    bot_user_id: 'UBOT',
    bot_name: null,
    workspace_id: 'T0123ABC',
    workspace_name: null,
    error: null,
    granted_scopes: null,
    ...overrides,
  }
}

function slackRow(
  apps: readonly SlackAppRow[],
  overrides: Partial<GateConnectorRow> = {},
): GateConnectorRow {
  return {
    connector_id: 'slack',
    display_name: 'Slack',
    channel: 'slack',
    status: 'connected',
    error: '',
    enabled: true,
    bindings: null,
    targets: null,
    gateway: {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'connected',
      bot_token_present: null,
      trigger_policy: 'mention_or_thread',
      directory: null,
      slackApps: { apps: [...apps], stray_files: [], folder_error: null },
    },
    ...overrides,
  }
}

function answerConnector(row: GateConnectorRow): void {
  vi.mocked(fetchGateConnectorsGql).mockResolvedValue(ok([row]))
}

function recordRequests(answer: (sent: Sent, index: number) => Response | Promise<Response>): Sent[] {
  const sent: Sent[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = {
      url: String(input),
      method: init?.method ?? 'GET',
      body: init?.body ? JSON.parse(String(init.body)) : null,
    }
    sent.push(request)
    return answer(request, sent.length - 1)
  }))
  return sent
}

const APP_TOKEN = ['xapp', '1', 'synthetic'].join('-')
const BOT_TOKEN = ['xoxb', 'synthetic'].join('-')

function typeTokens(view: ReturnType<typeof render>, app: string, bot: string): void {
  fireEvent.change(view.getByTestId('keeper-slack-app-token'), { target: { value: app } })
  fireEvent.change(view.getByTestId('keeper-slack-bot-token'), { target: { value: bot } })
}

function action(view: ReturnType<typeof render>, name: string): HTMLButtonElement {
  const button = view.container.querySelector<HTMLButtonElement>(`[data-action="${name}"]`)
  if (button === null) throw new Error(`no ${name} button`)
  return button
}

describe('KeeperSlackBotSection', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchGateConnectorsGql).mockReset()
    mockPushShellToast.mockReset().mockReturnValue(1)
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    vi.unstubAllGlobals()
  })

  it('registers a bot with the Keeper and its two tokens only, rejects a bare prefix, and never shows the tokens back', async () => {
    answerConnector(slackRow([]))
    const sent = recordRequests(() => jsonResponse(change('sol', 'saved')))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    await view.findByTestId('keeper-slack-bot-none')
    fireEvent.click(action(view, 'open-form'))

    typeTokens(view, 'xapp-', BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    expect(view.getByTestId('keeper-slack-bot-form-error').textContent).toContain('xapp-')
    expect(sent).toHaveLength(0)

    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))

    await waitFor(() => expect(view.queryByTestId('keeper-slack-bot-form')).toBeNull())
    expect(sent).toEqual([{
      url: '/api/v1/gate/connector/slack/apps',
      method: 'POST',
      body: { keeper_name: 'sol', app_token: APP_TOKEN, bot_token: BOT_TOKEN },
    }])
    expect(view.getByTestId('keeper-slack-bot-feedback').textContent).toContain('sol 전용 Slack 봇을 저장했습니다')
    expect(view.container.innerHTML).not.toContain(APP_TOKEN)
    expect(view.container.innerHTML).not.toContain(BOT_TOKEN)
    await waitFor(() => expect(vi.mocked(fetchGateConnectorsGql)).toHaveBeenCalledTimes(2))
  })

  it.each([
    ['a connector read', () => jsonResponse({ channel: 'slack', status: 'connected' })],
    ['a different Keeper', () => jsonResponse(change('other', 'saved'))],
    ['a deletion', () => jsonResponse(change('sol', 'removed'))],
    ['a contradictory snapshot', () => jsonResponse({ ...change('sol', 'saved'), slack_apps: change('sol', 'removed').slack_apps })],
    ['an accepted request', () => jsonResponse(change('sol', 'saved'), 202)],
    ['an interrupted reload', () => jsonResponse({ error: `supervisor stopped ${APP_TOKEN} ${BOT_TOKEN}` }, 503)],
    ['a connection loss', () => { throw new TypeError('connection closed') }],
  ] as const)('rechecks the connector without crediting or repeating a save after %s', async (_why, reply) => {
    answerConnector(slackRow([]))
    const sent = recordRequests(reply)
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)
    await view.findByTestId('keeper-slack-bot-none')
    fireEvent.click(action(view, 'open-form'))
    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    const alert = await view.findByTestId('keeper-slack-bot-form-error')
    expect(alert.textContent).not.toContain(APP_TOKEN)
    expect(alert.textContent).not.toContain(BOT_TOKEN)
    await waitFor(() => expect(fetchGateConnectorsGql).toHaveBeenCalledTimes(2))
    expect(sent).toHaveLength(1)
    expect((view.getByTestId('keeper-slack-app-token') as HTMLInputElement).value).toBe('')
    expect((view.getByTestId('keeper-slack-bot-token') as HTMLInputElement).value).toBe('')
    expect(mockPushShellToast).not.toHaveBeenCalled()
  })

  it('names the other Keeper when the same Slack app has different tokens', async () => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    recordRequests(() => jsonResponse({
      ok: false, code: 'slack_app_already_assigned', keeper_name: 'sol',
      error: 'app assignment conflict',
    }, 409))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)
    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'open-form'))
    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    const alert = await view.findByTestId('keeper-slack-bot-form-error')
    expect(alert.textContent).toContain('sol')
    expect(alert.textContent).toContain('별도의 앱')
    expect(alert.textContent).not.toContain(BOT_TOKEN)
    expect(alert.textContent).not.toContain(APP_TOKEN)
    expect(mockPushShellToast).not.toHaveBeenCalled()
  })

  it('says which token Slack refused and keeps both typed tokens for another try', async () => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    recordRequests(() => jsonResponse({
      ok: false,
      error: 'Slack did not accept the bot token (invalid_auth); nothing was changed',
      token_check: { token: 'bot', outcome: 'refused', detail: 'invalid_auth' },
    }, 400))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'open-form'))
    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))

    const alert = await view.findByTestId('keeper-slack-bot-form-error')
    expect(alert.textContent).toContain('봇 토큰')
    expect(alert.textContent).toContain('invalid_auth')
    expect(alert.textContent).not.toContain(BOT_TOKEN)
    expect((view.getByTestId('keeper-slack-app-token') as HTMLInputElement).value).toBe(APP_TOKEN)
    expect((view.getByTestId('keeper-slack-bot-token') as HTMLInputElement).value).toBe(BOT_TOKEN)
    expect(mockPushShellToast).not.toHaveBeenCalled()
  })

  it('keeps optional private channel access out of the bot warning', async () => {
    answerConnector(slackRow([keeperApp('sangsu', { granted_scopes: [...SLACK_REQUIRED_BOT_SCOPES] })]))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    const app = await view.findByTestId('keeper-slack-bot-app')
    expect(app.querySelector('[data-testid="slack-app-missing-scopes"]')).toBeNull()
    const options = app.querySelector<HTMLDetailsElement>('[data-testid="slack-app-optional-scopes"]')
    expect(options?.open).toBe(false)
    expect(Array.from(options!.querySelectorAll('code'), node => node.textContent)).toContain('groups:read')
  })

  it.each(['removed', 'file_absent'] as const)('confirms %s only after the second click', async result => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    const sent = recordRequests(() => jsonResponse(change('sangsu', result)))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'remove'))
    expect(sent).toHaveLength(0)
    view.getByTestId('keeper-slack-bot-remove-confirm')

    fireEvent.click(action(view, 'confirm-remove'))
    const feedback = await view.findByTestId('keeper-slack-bot-feedback')
    expect(feedback.getAttribute('role')).toBe('status')
    expect(feedback.textContent).toContain(result === 'removed' ? '제거했습니다' : '이미 없었습니다')
    expect(sent).toEqual([{
      url: '/api/v1/gate/connector/slack/apps',
      method: 'DELETE',
      body: { keeper_name: 'sangsu' },
    }])
  })

  it.each([
    ['a different Keeper', () => jsonResponse(change('other', 'removed'))],
    ['orphan cleanup', () => jsonResponse(change('sangsu', 'orphan_removed'))],
    ['a remaining app', () => jsonResponse({ ...change('sangsu', 'removed'), slack_apps: change('sangsu', 'saved').slack_apps })],
    ['an accepted request', () => jsonResponse(change('sangsu', 'removed'), 202)],
    ['an empty response', () => new Response(null, { status: 204 })],
    ['an interrupted removal', () => jsonResponse({ error: 'failed' }, 500)],
  ] as const)('reads back after %s without confirming removal', async (_why, reply) => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    const sent = recordRequests(reply)
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)
    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'remove'))
    fireEvent.click(action(view, 'confirm-remove'))
    const feedback = await view.findByTestId('keeper-slack-bot-feedback')
    expect(feedback.getAttribute('role')).toBe('alert')
    await waitFor(() => expect(fetchGateConnectorsGql).toHaveBeenCalledTimes(2))
    expect(mockPushShellToast).not.toHaveBeenCalled()
    expect(sent).toHaveLength(1)
  })

  it('places role="alert" strictly on the remove-confirm warning span outside action buttons', async () => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'remove'))

    const panel = view.getByTestId('keeper-slack-bot-remove-confirm')
    expect(panel.getAttribute('role')).toBeNull()
    const alert = within(panel).getByRole('alert')
    expect(alert.tagName).toBe('SPAN')
    expect(alert.contains(action(view, 'confirm-remove'))).toBe(false)
    expect(alert.contains(action(view, 'cancel-remove'))).toBe(false)
  })

  it('places role="alert" strictly on the read-failure text span outside the retry button', async () => {
    vi.mocked(fetchGateConnectorsGql).mockResolvedValueOnce(
      err({ kind: 'server', status: 503, code: 'unavailable', message: 'slack connector offline', retryable: true }),
    )
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    const failed = await view.findByTestId('keeper-slack-bot-read-failed')
    expect(failed.getAttribute('role')).toBeNull()
    const alert = within(failed).getByRole('alert')
    const retryBtn = within(failed).getByRole('button', { name: 'Slack 전용 봇 다시 시도' })
    expect(alert.tagName).toBe('SPAN')
    expect(alert.textContent).toContain('slack connector offline')
    expect(alert.contains(retryBtn)).toBe(false)
  })

  it('reads the connector again when the section goes away mid-removal', async () => {
    answerConnector(slackRow([keeperApp('luna')]))
    const pending: { resolve?: (res: Response) => void } = {}
    const sent = recordRequests(() => new Promise<Response>((resolve) => { pending.resolve = resolve }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'remove'))
    fireEvent.click(action(view, 'confirm-remove'))
    await waitFor(() => expect(sent).toHaveLength(1))
    view.unmount()
    await act(async () => {
      pending.resolve?.(jsonResponse(change('luna', 'removed')))
    })

    await waitFor(() => expect(vi.mocked(fetchGateConnectorsGql)).toHaveBeenCalledTimes(2))
    expect(sent).toHaveLength(1)
  })

  it('keeps the last state with a retry when a refresh fails, and reads again after its own write', async () => {
    vi.mocked(fetchGateConnectorsGql)
      .mockResolvedValueOnce(ok([slackRow([keeperApp('luna')])]))
      .mockResolvedValueOnce(err({ kind: 'server', status: 503, code: 'unavailable', message: 'restarting', retryable: true }))
      .mockResolvedValue(ok([slackRow([])]))
    const sent = recordRequests(() => jsonResponse(change('luna', 'removed')))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    await view.findByTestId('keeper-slack-bot-app')
    act(() => {
      resourceCache.invalidateTopics(['gate_connector'])
    })
    const notice = await view.findByTestId('keeper-slack-bot-refresh-failed')
    expect(within(notice).getByRole('button')).toBeTruthy()

    fireEvent.click(action(view, 'remove'))
    fireEvent.click(action(view, 'confirm-remove'))

    await view.findByTestId('keeper-slack-bot-none')
    expect(view.queryByTestId('keeper-slack-bot-refresh-failed')).toBeNull()
    expect(sent).toHaveLength(1)
  })

  it('keeps the form closed while the connector is off or misconfigured', async () => {
    const base = slackRow([])
    answerConnector({ ...base, gateway: base.gateway && { ...base.gateway, enabled: false, config_state: { state: 'disabled' } } })
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    expect((await view.findByTestId('keeper-slack-bot-unavailable')).textContent).toContain('꺼져 있어')
    expect(view.getByRole('link', { name: 'Slack 연결 설정 열기 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=slack&keeper=sol')
    expect(action(view, 'open-form').disabled).toBe(true)
    view.unmount()

    resourceCache.clearAll()
    answerConnector({
      ...base,
      gateway: base.gateway && { ...base.gateway, config_state: { state: 'invalid', reason: 'slack.enabled must be a boolean' } },
    })
    const invalid = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)
    expect((await invalid.findByTestId('keeper-slack-bot-unavailable')).textContent).toContain('slack.enabled must be a boolean')
    expect(action(invalid, 'open-form').disabled).toBe(true)
  })

  it.each(['session', 'Keeper'] as const)('closes the form and drops typed tokens when the %s changes mid-save', async cause => {
    answerConnector(slackRow([]))
    const pending: { resolve?: (res: Response) => void } = {}
    recordRequests(() => new Promise<Response>((resolve) => { pending.resolve = resolve }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    await view.findByTestId('keeper-slack-bot-none')
    fireEvent.click(action(view, 'open-form'))
    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    await waitFor(() => expect((view.getByTestId('keeper-slack-app-token') as HTMLInputElement).disabled).toBe(true))

    if (cause === 'session') act(() => { bumpSessionEpoch() })
    else view.rerender(html`<${KeeperSlackBotSection} keeperName="next" />`)
    await waitFor(() => expect(view.queryByTestId('keeper-slack-bot-form')).toBeNull())

    await act(async () => {
      pending.resolve?.(jsonResponse(change('sol', 'saved')))
    })
    expect(view.queryByTestId('keeper-slack-bot-feedback')).toBeNull()
    expect(mockPushShellToast).not.toHaveBeenCalled()
    expect(view.container.innerHTML).not.toContain(APP_TOKEN)
  })

  it('opens service setup from an operator bot and copies the declared example and callback without saving or authorizing', async () => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    const example = 'search:read.users users:read'
    const callback = 'https://masc.test/api/v1/keepers/oauth/callback'
    const sent = recordRequests(({ url }) => {
      if (url.includes('/oauth/attached-tools')) return jsonResponse({ keeper: new URL(url, 'http://localhost').searchParams.get('keeper'), providers: [{
        provider: 'slack', provider_label: 'Slack', login_kept_here: true, attached: false,
        app_required: true, client_secret_required: true,
        apps: [{ account: 'default', app_state: { kind: 'none' } }],
        callback: { kind: 'https', url: callback },
        client_setup: {
          url: 'https://api.slack.com/apps',
          steps: [
            { look: 'type_in', field: 'OAuth Scopes', value: example, say: '사용자 조회' },
            { look: 'type_in', field: 'Redirect URLs', value_from: 'callback_url', say: '주소 등록' },
          ],
          limits: [],
        },
      }] })
      if (url.endsWith('/webhooks')) return jsonResponse({ keeper: 'sangsu', complete: true, connections: [] })
      if (url.includes('/graphql')) return jsonResponse({ data: { gateConnectors: [] } })
      return jsonResponse({})
    })
    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu"
      ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    openKeeperSettings('sangsu', 'connections')
    const link = await view.findByRole('link', { name: 'Slack MCP 설정 열기' })
    if (!(link instanceof HTMLAnchorElement)) throw new Error('expected a navigable service link')
    expect(link.hash).toBe('#/keepers/sangsu/config?section=oauth&provider=slack')
    act(() => { navigate(link.hash.slice(1)) })
    fireEvent.click(await view.findByRole('button', { name: 'Slack 앱 설정' }))
    const form = within(view.getByRole('form', { name: 'Slack 앱 설정' }))
    await act(async () => { fireEvent.click(form.getByRole('button', { name: 'OAuth Scopes 복사' })) })
    expect(copyToClipboard).toHaveBeenLastCalledWith(example)
    await act(async () => { fireEvent.click(form.getByRole('button', { name: 'Redirect URLs 복사' })) })
    expect(copyToClipboard).toHaveBeenLastCalledWith(callback)
    expect(form.getByLabelText<HTMLInputElement>('OAuth Scopes').value).toBe('')
    expect(sent.filter(req => req.method === 'POST' && /\/(oauth-login|oauth\/client|slack\/apps)/.test(req.url))).toEqual([])
  })

  it('shows the bot card on a Person Keeper config tab to an Admin only', async () => {
    answerConnector(slackRow([keeperApp('mina')]))
    const ownership = { kind: 'person', ownerAccountId: 'acct-owner-9' } as const
    const admin = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="mina" ownership=${ownership} onMutated=${() => {}} />`)
    openKeeperSettings('mina', 'connections')

    await admin.findByTestId('keeper-slack-bot-app')
    expect(admin.queryByRole('link', { name: 'Slack MCP 설정 열기' })).toBeNull()
    expect(admin.getByRole('link', { name: 'Slack 활동 보기' }).getAttribute('href'))
      .toBe('#/keepers?view=connectors&service=slack&keeper=mina')
    admin.unmount()

    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-worker-2', csrfToken: 'csrf-worker' })
    const worker = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="mina" ownership=${ownership} onMutated=${() => {}} />`)
    expect(worker.queryByTestId('keeper-slack-bot-card')).toBeNull()
    openKeeperSettings('mina')
    expect(worker.getByTestId('keeper-config-person-notice')).toBeTruthy()
  })

  it('tells an Admin who may not manage the people that the owner does it, once there is a bot', async () => {
    const words = '주인 등록과 초대는 이 Keeper의 소유자가 합니다.'
    answerConnector(slackRow([keeperApp('mina')]))
    const others = render(html`<${KeeperSlackCards} route=${resolveRoute('/keepers/mina/config')} keeperName="mina" canManagePeople=${false} />`)
    expect(await others.findByText(words)).toBeTruthy()
    others.unmount()
    resourceCache.clearAll()

    answerConnector(slackRow([]))
    const none = render(html`<${KeeperSlackCards} route=${resolveRoute('/keepers/mina/config')} keeperName="mina" canManagePeople=${false} />`)
    expect(await none.findByTestId('keeper-slack-bot-none')).toBeTruthy()
    expect(none.queryByText(words)).toBeNull()
  })
})
