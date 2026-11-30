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
}

const discordRow = {
  ...baseRow,
  connector_id: 'discord',
  display_name: 'Discord',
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
  gateway_state: 'connected',
  bot_token_present: true,
  app_token_present: false,
  trigger_policy: 'all',
  last_ready_at: '2026-11-30T01:00:00Z',
}

const telegramRow = { ...baseRow, connector_id: 'telegram', display_name: 'Telegram', channel: 'telegram' }

describe('parseGateConnectorsResponse', () => {
  it('reads the gateway and directory blocks each connector sends', () => {
    const { connectors } = parseGateConnectorsResponse({ connectors: [discordRow, slackRow, telegramRow] })
    expect(connectors[0]?.gateway?.gateway_state).toBe('resuming')
    expect(connectors[0]?.gateway?.directory?.directory_permission_denied).toEqual(['channels'])
    expect(connectors[1]?.gateway?.directory).toBeNull()
    expect(connectors[1]?.gateway?.app_token_present).toBe(false)
    expect(connectors[0]?.gateway?.app_token_present).toBeUndefined()
    expect(connectors[2]?.gateway).toBeNull()
    expect(connectors[2]?.bindings).toEqual({ kind: 'read', rows: [{ channel_id: '1001', keeper_name: 'alpha' }] })
  })

  it('keeps an unreadable binding store apart from an empty one', () => {
    const { connectors } = parseGateConnectorsResponse({
      connectors: [{ ...telegramRow, binding_store_read_ok: false, binding_store_error: 'broken', configured_bindings: [] }],
    })
    expect(connectors[0]?.bindings).toEqual({ kind: 'unreadable', error: 'broken' })
  })

  it.each([
    ['an unknown gateway_state', { ...discordRow, gateway_state: 'sleeping' }],
    ['a gateway block without bot_token_present', { ...slackRow, bot_token_present: undefined }],
    ['a directory block without guild_count', { ...discordRow, guild_count: undefined }],
    ['a binding without a keeper_name', { ...telegramRow, configured_bindings: [{ channel_id: '1001' }] }],
  ])('rejects %s', (_label, row) => {
    expect(() => parseGateConnectorsResponse({ connectors: [row] })).toThrow(GateConnectorsSchemaDriftError)
  })
})
