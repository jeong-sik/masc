// @vitest-environment jsdom

import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { html } from '../../lib/html'
import type { GateConnectorGateway } from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'
import { SLACK_AGENT_BOT_SCOPES } from './slack-agent-manifest'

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
          granted_scopes: null,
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
          granted_scopes: null,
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
          granted_scopes: null,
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
    expect(view.container.querySelector('form')).toBeNull()
    expect(view.queryAllByTestId('slack-app-keeper-link')).toHaveLength(0)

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

  it('links an Admin from each Keeper app to that Keeper\'s bot settings', () => {
    const view = render(html`<${GateConnectorStatus} gateway=${sampleSlackGateway()} canAdmin=${true} />`)
    expect(view.getAllByTestId('slack-app-keeper-link').map((link) => link.getAttribute('href'))).toEqual([
      '#/keepers/sangsu/config?section=slack-bot',
      '#/keepers/luna/config?section=slack-bot',
    ])
  })

  it('names the manifest scopes a Slack app lacks, and says nothing for an app whose scopes are unknown', () => {
    const base = sampleSlackGateway()
    const apps = base.slackApps?.apps ?? []
    const granted = SLACK_AGENT_BOT_SCOPES.filter((scope) => scope !== 'groups:read')
    const gateway: GateConnectorGateway = {
      ...base,
      slackApps: base.slackApps && {
        ...base.slackApps,
        apps: apps.map((app) => (app.keeper_name === 'sangsu' ? { ...app, granted_scopes: [...granted] } : app)),
      },
    }

    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const notes = view.getAllByTestId('slack-app-row').map(
      (row) => row.querySelector('[data-testid="slack-app-missing-scopes"]')?.textContent ?? null,
    )
    expect(notes[0]).toBeNull()
    expect(notes[1]).toContain('groups:read')
    expect(notes[2]).toBeNull()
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
            granted_scopes: null,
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
            granted_scopes: null,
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
            granted_scopes: null,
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


})
