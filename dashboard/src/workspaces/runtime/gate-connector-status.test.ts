// @vitest-environment jsdom

import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { html } from '../../lib/html'
import type { GateConnectorGateway } from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'

describe('GateConnectorStatus', () => {
  afterEach(() => {
    cleanup()
  })

  it('renders per-app Slack rows, remaining shared bindings, stray files, and agent_view setup guide', () => {
    const gateway: GateConnectorGateway = {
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
            workspace_id: null,
            error: 'SLACK_APP_TOKEN is unset or empty',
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
            workspace_id: 'T123',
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
            workspace_id: null,
            error: 'shared-app binding rows still name this Keeper (channels C123)',
            remaining_channels: ['C123'],
            remaining_direct_messages: ['T123'],
          },
        ],
        stray_files: ['ghost.toml'],
        folder_error: null,
      },
    }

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

    const guideText = view.getByTestId('slack-agent-setup-guide').textContent ?? ''
    expect(guideText).toContain('features.agent_view')
    expect(guideText).toContain('reactions:read')
    expect(guideText).toContain('.masc/connectors/slack/apps/<keeper>.toml')
    expect(guideText).not.toContain('&lt;keeper&gt;')
  })

  it('shows neutral shared-app status when keeper apps exist but none are open yet', () => {
    const gateway: GateConnectorGateway = {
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
            workspace_id: null,
            error: 'SLACK_APP_TOKEN is unset or empty',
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
            workspace_id: null,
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
})
