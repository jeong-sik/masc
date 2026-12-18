import { describe, expect, it } from 'vitest'
import { GateConnectorsSchemaDriftError, parseGateConnectorsResponse } from './gate-connectors'

const baseRow = {
  channel: 'discord',
  status: 'connected',
  available: true,
  connected: true,
  error: '',
  binding_store_read_ok: true,
  binding_store_error: '',
  configured_bindings: [{ channel_id: '1001', keeper_name: 'alpha' }],
  enabled: true,
}

const discordRow = {
  ...baseRow,
  connector_id: 'discord',
  display_name: 'Discord',
  enabled: true,
  config_state: { state: 'enabled' },
  gateway_state: 'resuming',
  bot_token_present: true,
  trigger_policy: 'mention_only',
  last_ready_at: '',
  bot_user_name: 'masc',
  guild_count: 2,
  directory_state: 'partial',
  directory_authentication_failed: [],
  directory_permission_denied: ['channels'],
  directory_errors: [],
}

const slackRow = {
  ...baseRow,
  connector_id: 'slack',
  display_name: 'Slack',
  channel: 'slack',
  enabled: true,
  config_state: { state: 'enabled' },
  gateway_state: 'connected',
  bot_token_present: true,
  app_token_present: false,
  trigger_policy: 'all',
  last_ready_at: '2026-11-30T01:00:00Z',
}

const telegramRow = { ...baseRow, connector_id: 'telegram', display_name: 'Telegram', channel: 'telegram' }

describe('parseGateConnectorsResponse', () => {
  it('keeps a polling connector configuration error separate from an explicit disable', () => {
    const state = { state: 'invalid', reason: 'invalid enabled' }
    const { connectors } = parseGateConnectorsResponse({
      connectors: [{ ...telegramRow, enabled: false, config_state: state }],
    })
    expect(connectors[0]?.gateway).toBeNull()
    expect(connectors[0]?.config_state).toEqual(state)
    expect(() => parseGateConnectorsResponse({
      connectors: [{ ...telegramRow, config_state: { state: 'invalid' } }],
    })).toThrow()
  })

  it('reads the gateway and directory blocks each connector sends', () => {
    const { connectors } = parseGateConnectorsResponse({ connectors: [discordRow, slackRow, telegramRow] })
    expect(connectors[0]?.gateway?.gateway_state).toBe('resuming')
    expect(connectors[0]?.gateway?.directory?.directory_permission_denied).toEqual(['channels'])
    expect(connectors[1]?.gateway?.directory).toBeNull()
    expect(connectors[1]?.gateway?.slackApps).toBeNull()
    expect(connectors[1]?.gateway?.app_token_present).toBe(false)
    expect(connectors[0]?.gateway?.app_token_present).toBeUndefined()
    expect(connectors[2]?.gateway).toBeNull()
    expect(connectors[2]?.bindings).toEqual({ kind: 'read', rows: [{ channel_id: '1001', keeper_name: 'alpha' }] })
  })

  it('reads Slack per-app status rows and rejects drifted Slack app phases', () => {
    const slackApps = {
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
          workspace_id: 'T1',
          workspace_name: null,
          error: null,
          remaining_channels: [],
          remaining_direct_messages: [],
          granted_scopes: null,
        },
      ],
      stray_files: ['ghost.toml'],
      folder_error: null,
    }
    const { connectors } = parseGateConnectorsResponse({
      connectors: [{ ...slackRow, slack_apps: slackApps }],
    })
    expect(connectors[0]?.gateway?.slackApps).toEqual(slackApps)
    expect(() =>
      parseGateConnectorsResponse({
        connectors: [{
          ...slackRow,
          slack_apps: { ...slackApps, apps: [{ ...slackApps.apps[1], phase: 'paused' }] },
        }],
      }),
    ).toThrow(GateConnectorsSchemaDriftError)
  })

  // RFC a-slack-app-is-one-keepers-agent §3.1: Slack lists its direct-messages
  // rows beside its channel rows, or names that file's read error.
  it('reads Slack direct-messages rows and the workspace, and none for other connectors', () => {
    const { connectors } = parseGateConnectorsResponse({
      connectors: [
        { ...slackRow, workspace_id: 'T1', configured_direct_messages: [{ team_id: 'T1', keeper_name: 'sol' }] },
        { ...slackRow, workspace_id: null, direct_messages_error: 'direct messages: bad json' },
        telegramRow,
      ],
    })
    expect(connectors[0]?.directMessages).toEqual({
      workspaceId: 'T1',
      rows: { kind: 'read', rows: [{ team_id: 'T1', keeper_name: 'sol' }] },
    })
    expect(connectors[1]?.directMessages).toEqual({
      workspaceId: null,
      rows: { kind: 'unreadable', error: 'direct messages: bad json' },
    })
    expect(connectors[2]?.directMessages).toBeNull()
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...slackRow, workspace_id: 'T1', configured_direct_messages: [{ team_id: '' }] }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
  })

  it('reads the targets of a connector that binds servers too', () => {
    const targets = [
      { target_kind: 'channel', target_id: '1001', keeper_name: 'alpha', trigger: null, unmentioned: 'wake' },
      { target_kind: 'server', target_id: '2002', keeper_name: 'beta', trigger: 'mention_only', unmentioned: 'ignore' },
      { target_kind: 'channel', target_id: '3003', keeper_name: 'gamma', trigger: null, unmentioned: 'passive' },
    ]
    const { connectors } = parseGateConnectorsResponse({
      connectors: [{ ...discordRow, configured_targets: targets }, slackRow],
    })
    expect(connectors[0]?.targets).toEqual(targets)
    expect(connectors[1]?.targets).toBeNull()
  })

  it('keeps an unreadable binding store apart from an empty one', () => {
    const { connectors } = parseGateConnectorsResponse({
      connectors: [{ ...telegramRow, binding_store_read_ok: false, binding_store_error: 'broken', configured_bindings: [] }],
    })
    expect(connectors[0]?.bindings).toEqual({ kind: 'unreadable', error: 'broken' })
  })

  it('parses iMessage poll_state/reply_mode diagnostics and rejects drifted values', () => {
    const imessageRow = {
      ...baseRow,
      connector_id: 'imessage',
      display_name: 'iMessage',
      channel: 'imessage',
      poll_state: 'polling',
      reply_mode: 'self-chat',
      self_chat_guid: 'iMessage;-;+821012345678',
      cursor_rowid: 42,
      chat_db_readable: true,
    }
    const { connectors } = parseGateConnectorsResponse({ connectors: [imessageRow, telegramRow] })
    expect(connectors[0]?.imessage).toEqual({
      poll_state: 'polling',
      reply_mode: 'self-chat',
      self_chat_guid: 'iMessage;-;+821012345678',
      cursor_rowid: 42,
      chat_db_readable: true,
    })
    expect(connectors[1]?.imessage).toBeNull()
    expect(() =>
      parseGateConnectorsResponse({
        connectors: [{ ...imessageRow, reply_mode: 'broadcast' }],
      }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({
        connectors: [{ ...imessageRow, poll_state: 'sleeping' }],
      }),
    ).toThrow(GateConnectorsSchemaDriftError)
  })

  it('parses enabled, config_state, bot_token_present, credential_source, and imessage_config across connectors', () => {
    const imessageConfig = {
      reply_mode: 'source-chat',
      poll_interval_sec: 1.5,
      chat_db_path: '/tmp/chat.db',
      self_chat_guid: 'iMessage;-;***5678',
      self_chat_guid_configured: true,
      cursor_path: '/tmp/cursor.json',
    }
    const { connectors } = parseGateConnectorsResponse({
      connectors: [
        { ...slackRow, credential_source: 'file' },
        { ...discordRow, enabled: false, config_state: { state: 'disabled' }, status: 'offline', connected: false, gateway_state: 'disconnected', credential_source: 'env' },
        { ...telegramRow, enabled: true, bot_token_present: true, credential_source: 'file' },
        {
          ...baseRow,
          connector_id: 'imessage',
          display_name: 'iMessage',
          channel: 'imessage',
          enabled: false,
          status: 'offline',
          connected: false,
          credential_source: 'none',
          imessage_config: imessageConfig,
        },
        slackRow,
        discordRow,
      ],
    })
    expect(connectors[0]?.enabled).toBe(true)
    expect(connectors[0]?.gateway?.enabled).toBe(true)
    expect(connectors[0]?.credential_source).toBe('file')
    expect(connectors[1]?.enabled).toBe(false)
    expect(connectors[1]?.gateway?.enabled).toBe(false)
    expect(connectors[1]?.gateway?.config_state).toEqual({ state: 'disabled' })
    expect(connectors[1]?.credential_source).toBe('env')
    expect(connectors[2]?.enabled).toBe(true)
    expect(connectors[2]?.bot_token_present).toBe(true)
    expect(connectors[2]?.credential_source).toBe('file')
    expect(connectors[2]?.gateway).toBeNull()
    expect(connectors[3]?.enabled).toBe(false)
    expect(connectors[3]?.credential_source).toBe('none')
    expect(connectors[3]?.imessage_config).toEqual(imessageConfig)
    expect(connectors[4]?.credential_source).toBeUndefined()
    const { connectors: withConfigStates } = parseGateConnectorsResponse({
      connectors: [
        { ...slackRow, config_state: { state: 'enabled' } },
        { ...slackRow, enabled: false, config_state: { state: 'disabled' } },
        {
          ...slackRow,
          enabled: false,
          config_state: { state: 'invalid', reason: 'slack.enabled must be a boolean' },
        },
      ],
    })
    expect(withConfigStates[0]?.gateway?.config_state).toEqual({ state: 'enabled' })
    expect(withConfigStates[1]?.gateway?.config_state).toEqual({ state: 'disabled' })
    expect(withConfigStates[2]?.gateway?.config_state).toEqual({
      state: 'invalid',
      reason: 'slack.enabled must be a boolean',
    })
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...slackRow, config_state: { state: 'broken' } }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...slackRow, config_state: { state: 'invalid' } }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...slackRow, config_state: { state: 'invalid', reason: '   ' } }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...slackRow, enabled: 'false' }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...telegramRow, credential_source: 'vault' }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({ connectors: [{ ...telegramRow, bot_token_present: 'yes' }] }),
    ).toThrow(GateConnectorsSchemaDriftError)
    expect(() =>
      parseGateConnectorsResponse({
        connectors: [{
          ...telegramRow,
          connector_id: 'imessage',
          imessage_config: { ...imessageConfig, poll_interval_sec: '2' },
        }],
      }),
    ).toThrow(GateConnectorsSchemaDriftError)
  })
  it.each([
    ['an unknown gateway_state', { ...discordRow, gateway_state: 'sleeping' }],
    ['a gateway block without bot_token_present', { ...slackRow, bot_token_present: undefined }],
    ['a gateway block without its enable switch', { ...slackRow, enabled: undefined }],
    ['a row without its enable switch', { ...telegramRow, enabled: undefined }],
    ['a gateway block without its config state', { ...discordRow, config_state: undefined }],
    ['a directory block without guild_count', { ...discordRow, guild_count: undefined }],
    ['a binding without a keeper_name', { ...telegramRow, configured_bindings: [{ channel_id: '1001' }] }],
    [
      'a target of an unknown kind',
      { ...discordRow, configured_targets: [{ target_kind: 'guild', target_id: '1', keeper_name: 'a', trigger: null, unmentioned: 'wake' }] },
    ],
    [
      'a target with an unknown unmentioned value',
      { ...discordRow, configured_targets: [{ target_kind: 'channel', target_id: '1', keeper_name: 'a', trigger: null, unmentioned: 'silent' }] },
    ],
    [
      'a target without its stance',
      { ...discordRow, configured_targets: [{ target_kind: 'server', target_id: '1', keeper_name: 'a' }] },
    ],
  ])('rejects %s', (_label, row) => {
    expect(() => parseGateConnectorsResponse({ connectors: [row] })).toThrow(GateConnectorsSchemaDriftError)
  })
})
