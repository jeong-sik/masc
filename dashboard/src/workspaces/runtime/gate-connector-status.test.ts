// @vitest-environment jsdom

import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { html } from '../../lib/html'
import type { GateConnectorGateway, SlackAppRow } from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'
import { SLACK_AGENT_BOT_SCOPES } from './slack-agent-manifest'

function keeperApp(keeper_name: string, overrides: Partial<SlackAppRow> = {}): SlackAppRow {
  return {
    keeper_name,
    phase: 'open',
    connected: true,
    gateway_state: 'connected',
    bot_user_id: 'USANGSU',
    bot_name: null,
    workspace_id: 'T123',
    workspace_name: null,
    error: null,
    granted_scopes: null,
    ...overrides,
  }
}

// Slack as the server reports it: no bot socket of its own, one app per Keeper.
function slackGateway(apps: readonly SlackAppRow[], overrides: Partial<GateConnectorGateway> = {}): GateConnectorGateway {
  return {
    enabled: true,
    config_state: { state: 'enabled' },
    gateway_state: 'disconnected',
    bot_token_present: null,
    trigger_policy: 'mention_or_thread',
    last_ready_at: '',
    directory: null,
    slackApps: { apps: [...apps], stray_files: ['ghost.toml'], folder_error: null },
    ...overrides,
  }
}

function sampleSlackGateway(): GateConnectorGateway {
  return slackGateway([
    keeperApp('sangsu'),
    keeperApp('luna', {
      phase: 'closed',
      connected: false,
      gateway_state: 'disconnected',
      bot_user_id: null,
      workspace_id: null,
      error: 'Slack closed the socket',
    }),
  ])
}

function statusText(gateway: GateConnectorGateway): string {
  const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
  return view.getAllByTestId('gate-connector-status').at(-1)?.textContent ?? ''
}

describe('GateConnectorStatus', () => {
  afterEach(() => {
    cleanup()
  })

  it('renders Slack from its Keeper apps and never asks for a bot token', () => {
    const view = render(html`<${GateConnectorStatus} gateway=${sampleSlackGateway()} />`)
    const status = view.getByTestId('gate-connector-status')
    expect(status.textContent).toContain('게이트웨이 연결됨')
    expect(status.textContent).toContain('전용 앱 활성')
    expect(status.textContent).not.toContain('봇 토큰 없음')
    expect(status.textContent).not.toContain('READY')

    const rows = view.getAllByTestId('slack-app-row')
    expect(rows.map((row) => row.getAttribute('data-app-phase')).sort()).toEqual(['closed', 'open'])
    expect(status.textContent).toContain('ghost.toml')
    expect(view.container.querySelector('form')).toBeNull()
    expect(view.queryAllByTestId('slack-app-keeper-link')).toHaveLength(0)

    const guide = view.getByTestId('slack-agent-setup-guide')
    const guideText = guide.textContent ?? ''
    expect(guideText).toContain('features.agent_view')
    expect(guideText).toContain('.masc/connectors/slack/apps/<keeper>.toml')

    const manifest = JSON.parse(guide.querySelector('pre')?.textContent ?? '{}') as {
      readonly features?: { readonly app_home?: { readonly agent_tasks_enabled?: boolean } }
      readonly oauth_config?: { readonly scopes?: { readonly bot?: readonly string[] } }
    }
    expect(manifest.features?.app_home?.agent_tasks_enabled).toBe(true)
    expect(manifest.oauth_config?.scopes?.bot).toContain('files:read')
  })

  it('links an Admin from each Keeper app to that Keeper\'s bot settings', () => {
    const view = render(html`<${GateConnectorStatus} gateway=${sampleSlackGateway()} canAdmin=${true} />`)
    expect(view.getAllByTestId('slack-app-keeper-link').map((link) => link.getAttribute('href')).sort()).toEqual([
      '#/keepers/luna/config?section=slack-bot',
      '#/keepers/sangsu/config?section=slack-bot',
    ])
  })

  it('names the manifest scopes a Slack app lacks, and says nothing for an app whose scopes are unknown', () => {
    const granted = SLACK_AGENT_BOT_SCOPES.filter((scope) => scope !== 'groups:read')
    const gateway = slackGateway([keeperApp('sangsu', { granted_scopes: [...granted] }), keeperApp('luna')])
    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const notes = new Map(view.getAllByTestId('slack-app-row').map((row) => [
      row.querySelector('.mono')?.textContent ?? '',
      row.querySelector('[data-testid="slack-app-missing-scopes"]')?.textContent ?? null,
    ]))
    expect(notes.get('전용 앱 · sangsu')).toContain('groups:read')
    expect(notes.get('전용 앱 · luna')).toBeNull()
  })

  it('names the workspace and bot of a Slack app, keeping the ids on hover', () => {
    const gateway = slackGateway([keeperApp('sangsu', { workspace_name: 'Acme Labs', bot_name: 'sangsu-bot' })])
    const view = render(html`<${GateConnectorStatus} gateway=${gateway} />`)
    const meta = view.getByTestId('slack-app-meta')
    expect(meta.textContent).toBe('팀 Acme Labs · 봇 sangsu-bot')
    expect(Array.from(meta.querySelectorAll('span')).map((span) => span.getAttribute('title')).sort()).toEqual([
      'T123',
      'USANGSU',
    ])
  })

  it('shows Slack with no Keeper app as not set up, and an app being checked as checking', () => {
    const none = statusText(slackGateway([]))
    expect(none).toContain('게이트웨이 미설정')
    expect(none).not.toContain('봇 토큰 없음')

    const checking = statusText(slackGateway([
      keeperApp('sangsu', { phase: 'verifying', connected: false, gateway_state: 'awaiting_hello' }),
    ]))
    expect(checking).toContain('게이트웨이 확인 중')
    expect(checking).not.toContain('봇 토큰 없음')
  })

  it('shows a switched-off connector as off and an invalid configuration as an error', () => {
    const off = statusText(slackGateway([], { enabled: false, config_state: { state: 'disabled' } }))
    expect(off).toContain('게이트웨이 꺼짐')
    expect(off).toContain('커넥터 꺼짐')

    const reason = 'slack.enabled must be a boolean'
    const invalid = statusText(slackGateway([], { enabled: false, config_state: { state: 'invalid', reason } }))
    expect(invalid).toContain('게이트웨이 설정 오류')
    expect(invalid).toContain(reason)
    expect(invalid).not.toContain('꺼짐')
  })

  it('judges a bot-socket connector by its socket state and bot token', () => {
    const discord = (bot_token_present: boolean): GateConnectorGateway => ({
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'connected',
      bot_token_present,
      trigger_policy: 'mention_only',
      last_ready_at: '2026-12-13T10:00:00Z',
      directory: null,
      slackApps: null,
    })
    const withToken = statusText(discord(true))
    expect(withToken).toContain('토큰 있음')
    expect(withToken).toContain('READY')
    expect(statusText(discord(false))).toContain('봇 토큰 없음')
  })
})
