// @vitest-environment jsdom

import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import type { GateConnectorGateway } from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'

const originalFetch = globalThis.fetch

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function sampleSlackGateway(): GateConnectorGateway {
  return {
    enabled: true,
    config_state: { state: 'enabled' },
    gateway_state: 'disconnected',
    bot_token_present: false,
    app_token_present: false,
    trigger_policy: 'mention_or_thread',
    last_ready_at: '',
    directory: null,
    slackApps: {
      apps: [
        {
          kind: 'shared',
          keeper_name: null,
          phase: 'not_configured',
          connected: false,
          gateway_state: 'disconnected',
          bot_user_id: null,
          bot_name: null,
          workspace_id: null,
          workspace_name: null,
          error: null,
          remaining_channels: [],
          remaining_direct_messages: [],
        },
        {
          kind: 'keeper',
          keeper_name: 'sangsu',
          phase: 'open',
          connected: true,
          gateway_state: 'connected',
          bot_user_id: 'USANGSU',
          bot_name: null,
          workspace_id: 'T123',
          workspace_name: null,
          error: null,
          remaining_channels: [],
          remaining_direct_messages: [],
        },
        {
          kind: 'keeper',
          keeper_name: 'luna',
          phase: 'rows_remain',
          connected: false,
          gateway_state: 'disconnected',
          bot_user_id: null,
          bot_name: null,
          workspace_id: null,
          workspace_name: null,
          error: 'shared-app binding rows still name this Keeper (channels C123)',
          remaining_channels: ['C123'],
          remaining_direct_messages: ['T123'],
        },
      ],
      stray_files: ['ghost.toml'],
      folder_error: null,
    },
  }
}

describe('GateConnectorStatus', () => {
  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
  })

  it('renders per-app Slack rows, remaining shared bindings, stray files, and updated agent_view setup guide', () => {
    const gateway = sampleSlackGateway()

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const status = view.getByTestId('gate-connector-status')
    expect(status.textContent).toContain('게이트웨이 연결됨')
    expect(status.textContent).not.toContain('게이트웨이 끊김')
    expect(status.textContent).toContain('전용 앱 활성')
    expect(status.textContent).not.toContain('봇 토큰 없음')

    const rows = view.getAllByTestId('slack-app-row')
    expect(rows).toHaveLength(3)
    expect(rows[0]?.textContent).toContain('공유 앱 (env)')
    expect(rows[0]?.textContent).toContain('미설정')
    expect(rows[1]?.textContent).toContain('전용 앱 · sangsu')
    expect(rows[1]?.textContent).toContain('연결됨')
    expect(rows[1]?.textContent).toContain('팀 T123 · 봇 USANGSU')
    expect(rows[2]?.textContent).toContain('전용 앱 · luna')
    expect(rows[2]?.textContent).toContain('공유 바인딩 제거 필요: 채널 C123 / DM T123')
    expect(status.textContent).toContain('ghost.toml')

    const guide = view.getByTestId('slack-agent-setup-guide')
    const guideText = guide.textContent ?? ''
    expect(guideText).toContain('features.agent_view')
    expect(guideText).toContain('reactions:read')
    expect(guideText).toContain('.masc/connectors/slack/apps/<keeper>.toml')
    expect(guideText).not.toContain('&lt;keeper&gt;')

    const pre = guide.querySelector('pre')
    expect(pre).not.toBeNull()
    const manifest = JSON.parse(pre?.textContent ?? '{}') as {
      readonly features?: { readonly app_home?: { readonly agent_tasks_enabled?: boolean } }
      readonly oauth_config?: { readonly scopes?: { readonly bot?: readonly string[] } }
    }
    expect(manifest.features?.app_home?.agent_tasks_enabled).toBe(true)
    expect(manifest.oauth_config?.scopes?.bot).toContain('files:read')
    expect(manifest.oauth_config?.scopes?.bot).toContain('files:write')
  })

  it('names the workspace and bot of a Slack app, keeping the ids on hover', () => {
    const base = sampleSlackGateway()
    const apps = base.slackApps?.apps ?? []
    const gateway: GateConnectorGateway = {
      ...base,
      slackApps: base.slackApps && {
        ...base.slackApps,
        apps: apps.map((app) =>
          app.keeper_name === 'sangsu' ? { ...app, workspace_name: 'Acme Labs', bot_name: 'sangsu-bot' } : app,
        ),
      },
    }

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const meta = view.getAllByTestId('slack-app-row')[1]?.querySelector('[data-testid="slack-app-meta"]')
    expect(meta?.textContent).toBe('팀 Acme Labs · 봇 sangsu-bot')
    expect(Array.from(meta?.querySelectorAll('span') ?? []).map((span) => span.getAttribute('title'))).toEqual([
      'T123',
      'USANGSU',
    ])
  })

  it('hides Slack app mutation form and delete buttons for non-admin sessions', () => {
    const view = render(
      html`<${GateConnectorStatus} gateway=${sampleSlackGateway()} canAdmin=${false} keeperNames=${['sangsu', 'luna', 'sol']} />`,
    )
    expect(view.queryByTestId('slack-app-upsert-form')).toBeNull()
    expect(view.queryAllByTestId('slack-app-delete-btn')).toHaveLength(0)
    expect(view.queryAllByTestId('slack-app-rotate-btn')).toHaveLength(0)
  })

  it('submits admin upsert form with unbind_shared, clears password inputs, never echoes tokens, and refreshes', async () => {
    const calls: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      calls.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ channel: 'slack', status: 'disconnected' }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          onMutated=${onMutated}
        />
      `,
    )

    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    const unbindCheckbox = view.getByTestId('slack-app-unbind-shared-checkbox') as HTMLInputElement
    const form = view.getByTestId('slack-app-upsert-form')

    expect(appInput.type).toBe('password')
    expect(botInput.type).toBe('password')

    const syntheticBotToken = ['xoxb', 'secret-new-token'].join('-')
    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: 'xapp-1-secret-new-token' } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.click(unbindCheckbox)
    fireEvent.submit(form)

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(calls).toEqual([
      {
        url: '/api/v1/gate/connector/slack/apps',
        method: 'POST',
        body: {
          keeper_name: 'sol',
          app_token: 'xapp-1-secret-new-token',
          bot_token: syntheticBotToken,
          unbind_shared: true,
        },
      },
    ])
    expect(appInput.value).toBe('')
    expect(botInput.value).toBe('')

    const feedback = view.getByTestId('slack-app-mutation-feedback')
    expect(feedback.textContent).toContain('sol')
    expect(feedback.textContent).not.toContain('xapp-1-secret-new-token')
    expect(feedback.textContent).not.toContain(syntheticBotToken)
    expect(view.container.textContent).not.toContain('xapp-1-secret-new-token')
    expect(view.container.textContent).not.toContain(syntheticBotToken)
  })

  it('validates token prefixes and surfaces server conflict errors without exposing entered tokens', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse({ ok: false, error: 'shared-app binding rows still name this Keeper (channels C123)' }, 409),
    )
    globalThis.fetch = fetchMock as unknown as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['luna']}
          onMutated=${onMutated}
        />
      `,
    )

    const validBotToken = ['xoxb', 'valid-secret'].join('-')
    fireEvent.change(view.getByTestId('slack-app-keeper-select'), { target: { value: 'luna' } })
    fireEvent.change(view.getByTestId('slack-app-token-input'), { target: { value: 'bad-prefix-secret' } })
    fireEvent.change(view.getByTestId('slack-bot-token-input'), { target: { value: validBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    const clientAlert = await view.findByTestId('slack-app-mutation-feedback')
    expect(clientAlert.getAttribute('role')).toBe('alert')
    expect(clientAlert.textContent).toContain('xapp-')
    expect(clientAlert.textContent).not.toContain('bad-prefix-secret')
    expect(fetchMock).not.toHaveBeenCalled()

    fireEvent.change(view.getByTestId('slack-app-token-input'), { target: { value: 'xapp-valid-secret' } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    await waitFor(() => {
      const serverAlert = view.getByTestId('slack-app-mutation-feedback')
      expect(serverAlert.getAttribute('role')).toBe('alert')
      expect(serverAlert.textContent).toContain('C123')
      expect(serverAlert.textContent).not.toContain('xapp-valid-secret')
      expect(serverAlert.textContent).not.toContain(validBotToken)
    })
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('says which token Slack refused and keeps both typed tokens for another try', async () => {
    const fetchMock = vi.fn(async () =>
      jsonResponse(
        {
          ok: false,
          error: 'Slack did not accept the bot token (invalid_auth); nothing was changed',
          token_check: { token: 'bot', outcome: 'refused', detail: 'invalid_auth' },
        },
        400,
      ),
    )
    globalThis.fetch = fetchMock as unknown as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['luna']}
          onMutated=${onMutated}
        />
      `,
    )

    const typedBotToken = ['xoxb', 'mistyped-secret'].join('-')
    fireEvent.change(view.getByTestId('slack-app-keeper-select'), { target: { value: 'luna' } })
    fireEvent.change(view.getByTestId('slack-app-token-input'), { target: { value: 'xapp-valid-secret' } })
    fireEvent.change(view.getByTestId('slack-bot-token-input'), { target: { value: typedBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    await waitFor(() => {
      const alert = view.getByTestId('slack-app-mutation-feedback')
      expect(alert.getAttribute('role')).toBe('alert')
      expect(alert.textContent).toContain('봇 토큰')
      expect(alert.textContent).toContain('invalid_auth')
      expect(alert.textContent).not.toContain(typedBotToken)
    })
    expect((view.getByTestId('slack-app-token-input') as HTMLInputElement).value).toBe('xapp-valid-secret')
    expect((view.getByTestId('slack-bot-token-input') as HTMLInputElement).value).toBe(typedBotToken)
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('requires confirmation before calling DELETE /api/v1/gate/connector/slack/apps and refreshes on success', async () => {
    const deletes: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/gate/connector/slack/apps' && init?.method === 'DELETE') {
        deletes.push(init.body ? JSON.parse(String(init.body)) : null)
        return jsonResponse({ channel: 'slack', status: 'disconnected' }, 200)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna']}
          onMutated=${onMutated}
        />
      `,
    )

    const deleteButtons = view.getAllByTestId('slack-app-delete-btn')
    expect(deleteButtons).toHaveLength(2)

    fireEvent.click(deleteButtons[0]!)
    expect(deletes).toHaveLength(0)

    fireEvent.click(view.getByTestId('slack-app-delete-cancel'))
    expect(view.queryByTestId('slack-app-delete-confirm')).toBeNull()
    expect(deletes).toHaveLength(0)

    fireEvent.click(view.getAllByTestId('slack-app-delete-btn')[0]!)
    fireEvent.click(view.getByTestId('slack-app-delete-confirm'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(deletes).toEqual([{ keeper_name: 'sangsu' }])
    expect(view.getByTestId('slack-app-mutation-feedback').textContent).toContain('sangsu')
  })

  it('shows neutral shared-app status when keeper apps exist but none are open yet', () => {
    const gateway: GateConnectorGateway = {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'disconnected',
      bot_token_present: false,
      app_token_present: false,
      trigger_policy: 'mention_or_thread',
      last_ready_at: '',
      directory: null,
      slackApps: {
        apps: [
          {
            kind: 'shared',
            keeper_name: null,
            phase: 'not_configured',
            connected: false,
            gateway_state: 'disconnected',
            bot_user_id: null,
            bot_name: null,
            workspace_id: null,
            workspace_name: null,
            error: null,
            remaining_channels: [],
            remaining_direct_messages: [],
          },
          {
            kind: 'keeper',
            keeper_name: 'sangsu',
            phase: 'verifying',
            connected: false,
            gateway_state: 'awaiting_hello',
            bot_user_id: null,
            bot_name: null,
            workspace_id: null,
            workspace_name: null,
            error: null,
            remaining_channels: [],
            remaining_direct_messages: [],
          },
        ],
        stray_files: [],
        folder_error: null,
      },
    }

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const status = view.getByTestId('gate-connector-status')
    expect(status.textContent).toContain('게이트웨이 확인 중')
    expect(status.textContent).toContain('공유 앱 미설정')
    expect(status.textContent).not.toContain('봇 토큰 없음')
  })

  it('shows an unused shared app as not set up, not as a missing token, when no keeper app exists', () => {
    const gateway: GateConnectorGateway = {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'disconnected',
      bot_token_present: false,
      app_token_present: false,
      trigger_policy: 'mention_or_thread',
      last_ready_at: '',
      directory: null,
      slackApps: {
        apps: [
          {
            kind: 'shared',
            keeper_name: null,
            phase: 'not_configured',
            connected: false,
            gateway_state: 'disconnected',
            bot_user_id: null,
            bot_name: null,
            workspace_id: null,
            workspace_name: null,
            error: null,
            remaining_channels: [],
            remaining_direct_messages: [],
          },
        ],
        stray_files: [],
        folder_error: null,
      },
    }

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const status = view.getByTestId('gate-connector-status')
    expect(status.textContent).toContain('게이트웨이 미설정')
    expect(status.textContent).toContain('공유 앱 미설정')
    expect(status.textContent).not.toContain('봇 토큰 없음')
    expect(status.textContent).not.toContain('앱 토큰 없음')
    expect(status.textContent).not.toContain('READY')
  })

  it('still names the missing token when only one shared token is set', () => {
    const sample = sampleSlackGateway()
    const gateway: GateConnectorGateway = {
      ...sample,
      bot_token_present: true,
      app_token_present: false,
      slackApps: sample.slackApps && {
        ...sample.slackApps,
        apps: sample.slackApps.apps.map((app) =>
          app.kind === 'shared'
            ? { ...app, phase: 'refused' as const, error: 'SLACK_APP_TOKEN is unset or empty' }
            : app,
        ),
      },
    }

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    expect(view.getByTestId('gate-connector-status').textContent).toContain('앱 토큰 없음')
  })

  it('shows a switched-off connector as off, not as an unused shared app', () => {
    const sample = sampleSlackGateway()
    const gateway: GateConnectorGateway = {
      ...sample,
      enabled: false,
      config_state: { state: 'disabled' },
      slackApps: sample.slackApps && {
        ...sample.slackApps,
        apps: sample.slackApps.apps
          .filter((app) => app.kind === 'shared')
          .map((app) => ({ ...app, error: 'Slack connector disabled by [slack] enabled=false' })),
      },
    }

    const status = render(html`<${GateConnectorStatus} gateway=${gateway} />`).getByTestId(
      'gate-connector-status',
    )
    expect(status.textContent).toContain('게이트웨이 꺼짐')
    expect(status.textContent).toContain('커넥터 꺼짐')
    expect(status.textContent).not.toContain('공유 앱 미설정')
    expect(status.textContent).not.toContain('봇 토큰 없음')
  })

  it('shows an invalid configuration as an error on both startup (closed) and stdio (not_configured) shapes', () => {
    const sample = sampleSlackGateway()
    const reason = 'slack.enabled must be a boolean'
    const startupGateway: GateConnectorGateway = {
      ...sample,
      enabled: false,
      config_state: { state: 'invalid', reason },
      slackApps: sample.slackApps && {
        ...sample.slackApps,
        apps: sample.slackApps.apps
          .filter((app) => app.kind === 'shared')
          .map((app) => ({ ...app, phase: 'closed' as const, error: reason })),
      },
    }
    const startupStatus = render(html`<${GateConnectorStatus} gateway=${startupGateway} />`).getByTestId(
      'gate-connector-status',
    )
    expect(startupStatus.textContent).toContain('게이트웨이 설정 오류')
    expect(startupStatus.textContent).toContain(reason)
    expect(startupStatus.textContent).not.toContain('꺼짐')
    expect(startupStatus.textContent).not.toContain('공유 앱 미설정')
    expect(startupStatus.textContent).not.toContain('봇 토큰 없음')

    const stdioGateway: GateConnectorGateway = {
      ...startupGateway,
      slackApps: startupGateway.slackApps && {
        ...startupGateway.slackApps,
        apps: startupGateway.slackApps.apps.map((app) => ({ ...app, phase: 'not_configured' as const })),
      },
    }
    const stdioStatus = render(html`<${GateConnectorStatus} gateway=${stdioGateway} />`).getAllByTestId(
      'gate-connector-status',
    )[1]!
    expect(stdioStatus.textContent).toContain('게이트웨이 설정 오류')
    expect(stdioStatus.textContent).toContain(reason)
    expect(stdioStatus.textContent).not.toContain('꺼짐')
    expect(stdioStatus.textContent).not.toContain('공유 앱 미설정')
  })

  it('shows a rejected trigger policy as a config error, not a missing bot token, when no shared tokens are set', () => {
    const sample = sampleSlackGateway()
    const reason = 'invalid Slack trigger policy'
    const gateway: GateConnectorGateway = {
      ...sample,
      enabled: true,
      config_state: { state: 'invalid', reason },
      bot_token_present: false,
      app_token_present: false,
      slackApps: sample.slackApps && {
        ...sample.slackApps,
        apps: sample.slackApps.apps
          .filter((app) => app.kind === 'shared')
          .map((app) => ({ ...app, phase: 'closed' as const, error: reason })),
      },
    }

    const status = render(html`<${GateConnectorStatus} gateway=${gateway} />`).getByTestId(
      'gate-connector-status',
    )
    expect(status.textContent).toContain('게이트웨이 설정 오류')
    expect(status.textContent).toContain(reason)
    expect(status.textContent).not.toContain('봇 토큰 없음')
    expect(status.textContent).not.toContain('꺼짐')
    expect(status.textContent).not.toContain('공유 앱 미설정')
  })

  it('clears typed tokens when switching target keeper via select or rotate button', () => {
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
        />
      `,
    )

    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    const syntheticBotToken = ['xoxb', 'switch-clear-test'].join('-')

    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: 'xapp-1-switch-clear' } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    expect(appInput.value).toBe('xapp-1-switch-clear')
    expect(botInput.value).toBe(syntheticBotToken)

    // Switching keeper via <select> clears both secret inputs.
    fireEvent.change(keeperSelect, { target: { value: 'luna' } })
    expect(appInput.value).toBe('')
    expect(botInput.value).toBe('')

    // Clicking "토큰 교체" on another keeper also clears both secret inputs.
    fireEvent.change(appInput, { target: { value: 'xapp-2-rotate-clear' } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.click(view.getAllByTestId('slack-app-rotate-btn')[0]!)
    expect(keeperSelect.value).toBe('sangsu')
    expect(appInput.value).toBe('')
    expect(botInput.value).toBe('')
  })

  it('resets busy state and secret inputs when sessionEpoch changes during an in-flight mutation', async () => {
    const pending: { resolve?: (res: Response) => void } = {}
    globalThis.fetch = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          pending.resolve = resolve
        }),
    ) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${GateConnectorStatus}
          gateway=${sampleSlackGateway()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          onMutated=${onMutated}
        />
      `,
    )

    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    const syntheticBotToken = ['xoxb', 'inflight-epoch-test'].join('-')

    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: 'xapp-1-inflight' } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    await waitFor(() => expect(appInput.disabled).toBe(true))

    // Workspace or admin account switch bumps sessionEpoch while canAdmin stays true.
    act(() => {
      bumpSessionEpoch()
    })

    await waitFor(() => {
      expect(appInput.disabled).toBe(false)
      expect(appInput.value).toBe('')
      expect(botInput.value).toBe('')
      expect(keeperSelect.value).toBe('')
    })

    // Late resolution from the stale epoch must not invoke onMutated or re-lock busy.
    pending.resolve?.(jsonResponse({ channel: 'slack', status: 'connected' }, 200))
    await Promise.resolve()
    expect(onMutated).not.toHaveBeenCalled()
    expect(appInput.disabled).toBe(false)
  })
})
