// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { fetchGateConnectorsGql } from '../../api/gate-connectors-read'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperSlackBotSection } from './keeper-slack-bot-section'
import { SLACK_AGENT_BOT_SCOPES } from '../runtime/slack-agent-manifest'

const { mockPushShellToast } = vi.hoisted(() => ({
  mockPushShellToast: vi.fn<(message: string, tone?: string, durationMs?: number) => number>(),
}))

vi.mock(import('../../api/gate-connectors-read'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchGateConnectorsGql: vi.fn(),
}))

vi.mock('../../shell/shell-state', () => ({
  pushShellToast: mockPushShellToast,
}))

type Sent = { readonly url: string; readonly method: string; readonly body: unknown }

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function keeperApp(keeperName: string, overrides: Partial<SlackAppRow> = {}): SlackAppRow {
  return {
    kind: 'keeper',
    keeper_name: keeperName,
    phase: 'open',
    connected: true,
    gateway_state: 'connected',
    bot_user_id: 'UBOT',
    bot_name: null,
    workspace_id: 'T0123ABC',
    workspace_name: null,
    error: null,
    remaining_channels: [],
    remaining_direct_messages: [],
    granted_scopes: null,
    ...overrides,
  }
}

const LUNA_ROWS_REMAIN = keeperApp('luna', {
  phase: 'rows_remain',
  connected: false,
  gateway_state: 'disconnected',
  bot_user_id: null,
  workspace_id: null,
  error: 'shared-app binding rows still name this Keeper',
  remaining_channels: ['C045OPS99'],
  remaining_direct_messages: ['T0123ABC'],
  granted_scopes: null,
})

function slackRow(
  apps: readonly SlackAppRow[],
  overrides: Partial<GateConnectorRow> = {},
): GateConnectorRow {
  return {
    connector_id: 'slack',
    display_name: 'Slack',
    channel: 'slack',
    status: 'connected',
    connected: true,
    error: '',
    binding_store_read_ok: true,
    enabled: true,
    bindings: { kind: 'read', rows: [{ channel_id: 'C045OPS99', keeper_name: 'luna' }] },
    targets: null,
    directMessages: {
      workspaceId: 'T0123ABC',
      rows: { kind: 'read', rows: [{ team_id: 'T0123ABC', keeper_name: 'luna' }] },
    },
    gateway: {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'connected',
      bot_token_present: true,
      app_token_present: true,
      trigger_policy: 'mention_or_thread',
      last_ready_at: '2026-12-13T10:00:00Z',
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

  it('registers a bot with the shared rows released by default, rejects a bare prefix, and never shows the tokens back', async () => {
    answerConnector(slackRow([]))
    const sent = recordRequests(() => jsonResponse({ ok: true }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    await view.findByTestId('keeper-slack-bot-none')
    fireEvent.click(action(view, 'open-form'))
    expect((view.getByTestId('keeper-slack-unbind-shared') as HTMLInputElement).checked).toBe(true)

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
      body: { keeper_name: 'sol', app_token: APP_TOKEN, bot_token: BOT_TOKEN, unbind_shared: true },
    }])
    expect(view.getByTestId('keeper-slack-bot-feedback').textContent).toContain('sol 전용 Slack 봇을 저장했습니다')
    expect(view.container.innerHTML).not.toContain(APP_TOKEN)
    expect(view.container.innerHTML).not.toContain(BOT_TOKEN)
    await waitFor(() => expect(vi.mocked(fetchGateConnectorsGql)).toHaveBeenCalledTimes(2))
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

  it('names the manifest scopes the bot token lacks under the bot', async () => {
    const granted = SLACK_AGENT_BOT_SCOPES.filter((scope) => scope !== 'groups:read')
    answerConnector(slackRow([keeperApp('sangsu', { granted_scopes: [...granted] })]))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    const app = await view.findByTestId('keeper-slack-bot-app')
    expect(app.querySelector('[data-testid="slack-app-missing-scopes"]')?.textContent).toContain('groups:read')
  })

  it('removes a bot only after the second click', async () => {
    answerConnector(slackRow([keeperApp('sangsu')]))
    const sent = recordRequests(() => jsonResponse({ ok: true }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sangsu" />`)

    await view.findByTestId('keeper-slack-bot-app')
    fireEvent.click(action(view, 'remove'))
    expect(sent).toHaveLength(0)
    view.getByTestId('keeper-slack-bot-remove-confirm')

    fireEvent.click(action(view, 'confirm-remove'))
    await waitFor(() => expect(view.getByTestId('keeper-slack-bot-feedback').textContent).toContain('제거했습니다'))
    expect(sent).toEqual([{
      url: '/api/v1/gate/connector/slack/apps',
      method: 'DELETE',
      body: { keeper_name: 'sangsu' },
    }])
  })

  it('releases the live overlapping shared rows in order, counting a row gone or moved to another Keeper as free', async () => {
    answerConnector(slackRow([{ ...LUNA_ROWS_REMAIN, remaining_channels: ['C045OPS99', 'C077MOVED'] }], {
      bindings: {
        kind: 'read',
        rows: [
          { channel_id: 'C045OPS99', keeper_name: 'luna' },
          { channel_id: 'C077MOVED', keeper_name: 'luna' },
        ],
      },
    }))
    const sent = recordRequests((_, index) => {
      if (index === 0) return jsonResponse({ ok: false, error: 'binding not found' }, 404)
      if (index === 1) return jsonResponse({ ok: false, error: 'binding changed' }, 409)
      return jsonResponse({ ok: true })
    })
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    expect((await view.findByTestId('keeper-slack-bot-overlap')).textContent).toContain('C045OPS99')
    fireEvent.click(action(view, 'release-overlap'))

    await waitFor(() => expect(view.getByTestId('keeper-slack-bot-feedback').textContent)
      .toContain('1건을 해제했습니다. 2건은 이미 풀려 있었습니다.'))
    expect(sent.map((request) => request.body)).toEqual([
      { channel_id: 'C045OPS99', keeper_name: 'luna' },
      { channel_id: 'C077MOVED', keeper_name: 'luna' },
      { target_kind: 'direct_messages', target_id: 'T0123ABC', keeper_name: 'luna' },
    ])
    expect(sent.every((request) => request.url === '/api/v1/gate/connector/unbind?name=slack')).toBe(true)
  })

  it('stops at a row the server refuses, says which, and reads the connector again after a partial release', async () => {
    answerConnector(slackRow([LUNA_ROWS_REMAIN]))
    const sent = recordRequests((_, index) =>
      index === 0 ? jsonResponse({ ok: true }) : jsonResponse({ ok: false, error: 'store locked' }, 500))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    await view.findByTestId('keeper-slack-bot-overlap')
    fireEvent.click(action(view, 'release-overlap'))

    await waitFor(() => expect(view.getByTestId('keeper-slack-bot-feedback').textContent)
      .toContain('공용 연결(DM T0123ABC) 해제 실패'))
    expect(sent).toHaveLength(2)
    await waitFor(() => expect(vi.mocked(fetchGateConnectorsGql)).toHaveBeenCalledTimes(2))
  })

  it('reads the connector again when the section goes away mid-release', async () => {
    answerConnector(slackRow([LUNA_ROWS_REMAIN]))
    const pending: { resolve?: (res: Response) => void } = {}
    const sent = recordRequests(() => new Promise<Response>((resolve) => { pending.resolve = resolve }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    await view.findByTestId('keeper-slack-bot-overlap')
    fireEvent.click(action(view, 'release-overlap'))
    await waitFor(() => expect(sent).toHaveLength(1))
    view.unmount()
    await act(async () => {
      pending.resolve?.(jsonResponse({ ok: true }))
    })

    await waitFor(() => expect(vi.mocked(fetchGateConnectorsGql)).toHaveBeenCalledTimes(2))
    expect(sent).toHaveLength(1)
  })

  it('keeps the last state with a retry when a refresh fails, and reads again after its own write', async () => {
    vi.mocked(fetchGateConnectorsGql)
      .mockResolvedValueOnce(ok([slackRow([LUNA_ROWS_REMAIN])]))
      .mockResolvedValueOnce(err({ kind: 'server', status: 503, code: 'unavailable', message: 'restarting', retryable: true }))
      .mockResolvedValue(ok([slackRow([keeperApp('luna')], {
        bindings: { kind: 'read', rows: [] },
        directMessages: { workspaceId: 'T0123ABC', rows: { kind: 'read', rows: [] } },
      })]))
    const sent = recordRequests(() => jsonResponse({ ok: true }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    await view.findByTestId('keeper-slack-bot-overlap')
    act(() => {
      resourceCache.invalidateTopics(['gate_connector'])
    })
    const notice = await view.findByTestId('keeper-slack-bot-refresh-failed')
    expect(within(notice).getByRole('button')).toBeTruthy()

    fireEvent.click(action(view, 'release-overlap'))

    await waitFor(() => expect(view.getByTestId('keeper-slack-bot-app').getAttribute('data-phase')).toBe('open'))
    expect(view.queryByTestId('keeper-slack-bot-refresh-failed')).toBeNull()
    expect(sent).toHaveLength(2)
  })

  it('offers no release once the live shared rows are gone, and says to apply the tokens again', async () => {
    answerConnector(slackRow([LUNA_ROWS_REMAIN], {
      bindings: { kind: 'read', rows: [] },
      directMessages: { workspaceId: 'T0123ABC', rows: { kind: 'read', rows: [] } },
    }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="luna" />`)

    expect((await view.findByTestId('keeper-slack-bot-overlap')).textContent).toContain('토큰을 다시 적용하면')
    expect(view.container.querySelector('[data-action="release-overlap"]')).toBeNull()
    expect(action(view, 'open-form').textContent?.trim()).toBe('토큰 교체')
  })

  it('keeps the form closed while the connector is off or misconfigured', async () => {
    const base = slackRow([])
    answerConnector({ ...base, gateway: base.gateway && { ...base.gateway, enabled: false, config_state: { state: 'disabled' } } })
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    expect((await view.findByTestId('keeper-slack-bot-unavailable')).textContent).toContain('꺼져 있어')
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

  it('closes the form and drops the typed tokens when the session changes mid-save', async () => {
    answerConnector(slackRow([]))
    const pending: { resolve?: (res: Response) => void } = {}
    recordRequests(() => new Promise<Response>((resolve) => { pending.resolve = resolve }))
    const view = render(html`<${KeeperSlackBotSection} keeperName="sol" />`)

    await view.findByTestId('keeper-slack-bot-none')
    fireEvent.click(action(view, 'open-form'))
    typeTokens(view, APP_TOKEN, BOT_TOKEN)
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    await waitFor(() => expect((view.getByTestId('keeper-slack-app-token') as HTMLInputElement).disabled).toBe(true))

    act(() => {
      bumpSessionEpoch()
    })
    await waitFor(() => expect(view.queryByTestId('keeper-slack-bot-form')).toBeNull())

    await act(async () => {
      pending.resolve?.(jsonResponse({ ok: true }))
    })
    expect(view.queryByTestId('keeper-slack-bot-feedback')).toBeNull()
    expect(mockPushShellToast).not.toHaveBeenCalled()
    expect(view.container.innerHTML).not.toContain(APP_TOKEN)
  })

  it('shows the bot card on a Person Keeper config tab to an Admin only', async () => {
    answerConnector(slackRow([keeperApp('mina')]))
    const ownership = { kind: 'person', ownerAccountId: 'acct-owner-9' } as const
    const admin = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="mina" ownership=${ownership} onMutated=${() => {}} />`)

    await admin.findByTestId('keeper-slack-bot-app')
    expect(admin.getByTestId('keeper-config-person-slack-bot')).toBeTruthy()
    admin.unmount()

    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-worker-2', csrfToken: 'csrf-worker' })
    const worker = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="mina" ownership=${ownership} onMutated=${() => {}} />`)
    expect(worker.getByTestId('keeper-config-person-notice')).toBeTruthy()
    expect(worker.queryByTestId('keeper-config-person-slack-bot')).toBeNull()
  })
})
