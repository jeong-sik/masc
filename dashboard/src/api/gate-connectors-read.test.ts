import { graphqlOperation } from '../test-support/graphql-request'
import { describe, expect, it, vi } from 'vitest'
import gateConnectorsArtifact from '../__generated__/GateConnectorsReadQuery.graphql'
import gateConnectorNamesArtifact from '../__generated__/GateConnectorNamesReadQuery.graphql'
import {
  GRAPHQL_GET_URL_LIMIT,
  buildGraphqlGetPath,
} from '../core/relay-environment'
import {
  decodeRelayGateConnectorNamesPage,
  decodeRelayGateConnectors,
  fetchGateConnectorNamesPageGql,
  fetchGateConnectorsGql,
} from './gate-connectors-read'
import type { GateConnectorsReadQuery$data } from '../__generated__/GateConnectorsReadQuery.graphql'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const DISCORD_GQL_ROW: GateConnectorsReadQuery$data['gateConnectors'][number] = {
  connectorId: 'discord',
  displayName: 'Discord',
  channel: 'discord',
  connection: 'CONNECTED',
  enabled: true,
  configState: { state: 'ENABLED', reason: null },
  error: null,
  botTokenPresent: null,
  credentialSource: 'FILE',
  bindingShape: 'STANCED_TARGETS',
  bindings: {
    __typename: 'GateConnectorBindingsRead',
    targets: [
      {
        kind: 'CHANNEL',
        targetId: '1001',
        keeperName: 'sangsu',
        stance: { trigger: null, unmentioned: 'PASSIVE' },
      },
      {
        kind: 'SERVER',
        targetId: '2001',
        keeperName: 'sol',
        stance: { trigger: 'mention_only', unmentioned: 'WAKE' },
      },
    ],
  },
  gateway: {
    enabled: true,
    state: 'CONNECTED',
    botTokenPresent: true,
    triggerPolicy: 'mention_or_thread',
    directory: {
      phase: 'COMPLETE',
      botUserName: 'masc-bot',
      guildCount: 2,
      authenticationFailed: [],
      permissionDenied: ['guild-x'],
      errors: [],
    },
    slackApps: null,
  },
  imessageConfig: null,
  imessage: null,
}

const SLACK_GQL_ROW: GateConnectorsReadQuery$data['gateConnectors'][number] = {
  connectorId: 'slack',
  displayName: 'Slack',
  channel: 'slack',
  connection: 'CONNECTED_UNAVAILABLE',
  enabled: true,
  configState: { state: 'INVALID', reason: 'socket mode rejected' },
  error: 'app folder unreadable',
  botTokenPresent: null,
  credentialSource: null,
  bindingShape: null,
  bindings: null,
  gateway: {
    enabled: true,
    state: 'RECONNECT_PENDING',
    botTokenPresent: null,
    triggerPolicy: 'mention_only',
    directory: null,
    slackApps: {
      apps: [
        {
          keeperName: 'sangsu',
          phase: 'OPEN',
          connected: true,
          gatewayState: 'CONNECTED',
          botUserId: 'U001',
          botName: null,
          workspaceId: 'T100',
          workspaceName: null,
          error: null,
          grantedScopes: null,
        },
        {
          keeperName: 'luna',
          phase: 'REFUSED',
          connected: false,
          gatewayState: 'DISCONNECTED',
          botUserId: null,
          botName: null,
          workspaceId: 'T100',
          workspaceName: '\u3000',
          error: 'another app uses this bot',
          grantedScopes: null,
        },
      ],
      strayFiles: ['orphan.toml'],
      folderError: null,
    },
  },
  imessageConfig: null,
  imessage: null,
}

const IMESSAGE_GQL_ROW: GateConnectorsReadQuery$data['gateConnectors'][number] = {
  connectorId: 'imessage',
  displayName: 'iMessage',
  channel: 'imessage',
  connection: 'STALE',
  enabled: true,
  configState: { state: 'INVALID', reason: 'invalid poll setting' },
  error: null,
  botTokenPresent: null,
  credentialSource: 'NONE',
  bindingShape: 'CHANNEL_ONLY',
  bindings: {
    __typename: 'GateConnectorBindingsRead',
    targets: [{ kind: 'CHANNEL', targetId: 'chat-1', keeperName: 'sangsu', stance: null }],
  },
  gateway: null,
  imessageConfig: {
    replyMode: 'self-chat',
    pollIntervalSec: 2.5,
    chatDbPath: '/Users/demo/Library/Messages/chat.db',
    selfChatGuid: 'iMessage;-;+821000000000',
    selfChatGuidConfigured: true,
    cursorPath: '/tmp/cursor.json',
  },
  imessage: {
    pollState: 'POLLING',
    replyMode: 'SELF_CHAT',
    selfChat: { state: 'UNREADABLE', reason: 'chat.db is busy' },
    cursorRowid: 42,
    chatDbReadable: true,
  },
}

describe('api/gate-connectors-read', () => {
  it('selects zero bare id fields and fits well inside the 7,500B GET URL budget', () => {
    const connectorsText = gateConnectorsArtifact.params.text ?? ''
    const namesText = gateConnectorNamesArtifact.params.text ?? ''

    // Zero bare `id` selections on non-Node types (`targetId: id` and `mappingId: id` only).
    expect(connectorsText).not.toMatch(/^\s*id\s*$/m)
    expect(namesText).not.toMatch(/^\s*id\s*$/m)
    expect(connectorsText).toContain('targetId: id')
    expect(namesText).toContain('mappingId: id')

    const connectorsPath = buildGraphqlGetPath(connectorsText, {}, gateConnectorsArtifact.params.name)
    const namesPath = buildGraphqlGetPath(
      namesText,
      { connector: 'discord', scope: 'CHANNEL', afterId: '100000000000000000', limit: 200 },
      gateConnectorNamesArtifact.params.name,
    )
    expect(connectorsPath.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    expect(namesPath.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
  })

  it('decodes Discord, Slack, Telegram, and iMessage rows with 100% field parity', () => {
    const telegram: GateConnectorsReadQuery$data['gateConnectors'][number] = {
      connectorId: 'telegram',
      displayName: 'Telegram',
      channel: 'telegram',
      connection: 'DISCONNECTED',
      enabled: false,
      configState: { state: 'DISABLED', reason: null },
      error: null,
      botTokenPresent: true,
      credentialSource: 'FILE',
      bindingShape: 'CHANNEL_ONLY',
      bindings: {
        __typename: 'GateConnectorBindingsUnreadable',
        reason: 'binding store missing',
      },
      gateway: null,
      imessageConfig: null,
      imessage: null,
    }

    const decoded = decodeRelayGateConnectors([DISCORD_GQL_ROW, SLACK_GQL_ROW, telegram, IMESSAGE_GQL_ROW])
    expect(decoded.ok).toBe(true)
    if (!decoded.ok) return

    const [discord, slack, tg, imsg] = decoded.value
    expect(discord).toMatchObject({
      connector_id: 'discord',
      display_name: 'Discord',
      channel: 'discord',
      status: 'connected',
      enabled: true,
      error: '',
      bot_token_present: true,
      credential_source: 'file',
      bindings: { kind: 'read', rows: [{ channel_id: '1001', keeper_name: 'sangsu' }] },
      targets: [
        { target_kind: 'channel', target_id: '1001', keeper_name: 'sangsu', trigger: null, unmentioned: 'passive' },
        { target_kind: 'server', target_id: '2001', keeper_name: 'sol', trigger: 'mention_only', unmentioned: 'wake' },
      ],
      imessage: null,
    })
    expect(discord?.gateway).toMatchObject({
      enabled: true,
      gateway_state: 'connected',
      bot_token_present: true,
      config_state: { state: 'enabled' },
      trigger_policy: 'mention_or_thread',
      directory: {
        bot_user_name: 'masc-bot',
        guild_count: 2,
        directory_state: 'complete',
        directory_authentication_failed: [],
        directory_permission_denied: ['guild-x'],
        directory_errors: [],
      },
      slackApps: null,
    })

    // Slack keeps no binding rows and no bot socket of its own: its state is its Keeper apps.
    expect(slack).toMatchObject({
      connector_id: 'slack',
      status: 'unavailable',
      error: 'app folder unreadable',
      bindings: null,
      targets: null,
    })
    expect(slack?.credential_source).toBeUndefined()
    expect(slack?.bot_token_present).toBeUndefined()
    expect(slack?.gateway?.config_state).toEqual({ state: 'invalid', reason: 'socket mode rejected' })
    expect(slack?.gateway?.bot_token_present).toBeNull()
    expect(slack?.gateway?.directory).toBeNull()
    expect(slack?.gateway?.slackApps?.apps.map((app) => [app.keeper_name, app.phase])).toEqual([
      ['sangsu', 'open'],
      ['luna', 'refused'],
    ])
    expect(slack?.gateway?.slackApps?.stray_files).toEqual(['orphan.toml'])
    expect(slack?.gateway?.slackApps?.apps[1]?.workspace_name).toBe('\u3000')

    expect(tg).toMatchObject({
      connector_id: 'telegram',
      status: 'disconnected',
      enabled: false,
      bot_token_present: true,
      credential_source: 'file',
      bindings: { kind: 'unreadable', error: 'binding store missing' },
      targets: null,
    })

    expect(tg?.config_state).toEqual({ state: 'disabled' })
    expect(imsg?.config_state).toEqual({ state: 'invalid', reason: 'invalid poll setting' })
    expect(imsg).toMatchObject({
      connector_id: 'imessage',
      status: 'stale',
      credential_source: 'none',
      imessage_config: {
        reply_mode: 'self-chat',
        poll_interval_sec: 2.5,
        chat_db_path: '/Users/demo/Library/Messages/chat.db',
        self_chat_guid: 'iMessage;-;+821000000000',
        self_chat_guid_configured: true,
        cursor_path: '/tmp/cursor.json',
      },
      imessage: {
        poll_state: 'polling',
        reply_mode: 'self-chat',
        self_chat: { state: 'unreadable', reason: 'chat.db is busy' },
        cursor_rowid: 42,
        chat_db_readable: true,
      },
    })
  })

  it('keeps Discord targets when bindings are unreadable and refuses half a binding store', () => {
    const discordUnreadable: GateConnectorsReadQuery$data['gateConnectors'][number] = {
      ...DISCORD_GQL_ROW,
      bindings: { __typename: 'GateConnectorBindingsUnreadable', reason: 'corrupt json' },
    }
    const decoded = decodeRelayGateConnectors([discordUnreadable])
    expect(decoded.ok).toBe(true)
    if (!decoded.ok) return
    expect(decoded.value[0]?.bindings).toEqual({ kind: 'unreadable', error: 'corrupt json' })
    expect(decoded.value[0]?.targets).toEqual([])

    // A connector either keeps binding rows (both fields) or keeps none (both null).
    expect(decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, bindings: null }]).ok).toBe(false)
    expect(decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, bindingShape: null }]).ok).toBe(false)
  })

  it('keeps connector availability separate from the transport state', () => {
    const states = ['CONNECTED', 'CONNECTED_UNAVAILABLE', 'STALE', 'DISCONNECTED', 'OFFLINE'] as const
    const read = decodeRelayGateConnectors(states.map(connection => ({ ...DISCORD_GQL_ROW, connection })))
    if (!read.ok) throw new Error(read.error.message)
    expect(read.value.map(row => row.status)).toEqual([
      'connected', 'unavailable', 'stale', 'disconnected', 'offline',
    ])
  })

  it('fails closed on future enum values and unknown union members', () => {
    expect(
      decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, connection: '%future added value' }]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, bindingShape: '%future added value' }]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, credentialSource: '%future added value' }]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([{ ...DISCORD_GQL_ROW, bindings: { __typename: '%other' } }]).ok,
    ).toBe(false)
    const slackApps = SLACK_GQL_ROW.gateway!.slackApps!
    const firstApp = slackApps.apps[0]!
    expect(
      decodeRelayGateConnectors([
        {
          ...SLACK_GQL_ROW,
          gateway: {
            ...SLACK_GQL_ROW.gateway!,
            slackApps: { ...slackApps, apps: [{ ...firstApp, phase: '%future added value' }] },
          },
        },
      ]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([
        {
          ...SLACK_GQL_ROW,
          gateway: {
            ...SLACK_GQL_ROW.gateway!,
            slackApps: { ...slackApps, apps: [{ ...firstApp, keeperName: '  ' }] },
          },
        },
      ]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([
        {
          ...SLACK_GQL_ROW,
          configState: { state: 'INVALID', reason: '   ' },
        },
      ]).ok,
    ).toBe(false)
    expect(
      decodeRelayGateConnectors([
        {
          ...IMESSAGE_GQL_ROW,
          imessage: { ...IMESSAGE_GQL_ROW.imessage!, replyMode: '%future added value' },
        },
      ]).ok,
    ).toBe(false)
    for (const selfChat of [
      { state: '%future added value', reason: null },
      { state: 'UNREADABLE', reason: '  ' },
    ] as const) {
      expect(
        decodeRelayGateConnectors([
          { ...IMESSAGE_GQL_ROW, imessage: { ...IMESSAGE_GQL_ROW.imessage!, selfChat } },
        ]).ok,
      ).toBe(false)
    }
    expect(
      decodeRelayGateConnectorNamesPage(
        {
          connectorId: 'discord',
          scope: '%future added value',
          total: 0,
          hasMore: false,
          afterId: null,
          nextAfterId: null,
          mappings: [],
        },
        { connectorId: 'discord', scope: 'channel', afterId: null },
      ).ok,
    ).toBe(false)
  })

  it('refuses a name page that repeats its cursor or steps back', () => {
    const page = (mappingId: string, nextAfterId: string) => decodeRelayGateConnectorNamesPage(
      {
        connectorId: 'discord',
        scope: 'CHANNEL',
        total: 3,
        hasMore: true,
        afterId: '1002',
        nextAfterId,
        mappings: [{ mappingId, name: 'ops' }],
      },
      { connectorId: 'discord', scope: 'channel', afterId: '1002' },
    ).ok
    expect(page('1003', '1003')).toBe(true)
    expect(page('1003', '1002')).toBe(false)
    expect(page('1001', '1001')).toBe(false)
  })

  it('fetches gateConnectors and cursor-paginated gateConnectorNames via GET /graphql', async () => {
    const seenUrls: string[] = []
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'GateConnectorsReadQuery') {
        return jsonResponse({ data: { gateConnectors: [DISCORD_GQL_ROW] } })
      }
      if (operation === 'GateConnectorNamesReadQuery') {
        const parsed = new URL(url, 'http://localhost')
        const vars = JSON.parse(parsed.searchParams.get('variables') ?? '{}') as {
          connector?: string
          scope?: string
          afterId?: string
          limit?: number
        }
        expect(vars.connector).toBe('discord')
        expect(vars.scope).toBe('CHANNEL')
        if (!vars.afterId) {
          return jsonResponse({
            data: {
              gateConnectorNames: {
                connectorId: 'discord',
                scope: 'CHANNEL',
                total: 2,
                hasMore: true,
                afterId: null,
                nextAfterId: '1001',
                mappings: [{ mappingId: '1001', name: 'general' }],
              },
            },
          })
        }
        return jsonResponse({
          data: {
            gateConnectorNames: {
              connectorId: 'discord',
              scope: 'CHANNEL',
              total: 2,
              hasMore: false,
              afterId: '1001',
              nextAfterId: null,
              mappings: [{ mappingId: '1002', name: 'ops' }],
            },
          },
        })
      }
      return jsonResponse({}, 404)
    })

    const connectorsRes = await fetchGateConnectorsGql({ fetchImpl: fetchMock as typeof fetch })
    expect(connectorsRes.ok).toBe(true)
    if (connectorsRes.ok) {
      expect(connectorsRes.value).toHaveLength(1)
      expect(connectorsRes.value[0]?.connector_id).toBe('discord')
    }

    const page1 = await fetchGateConnectorNamesPageGql(
      { connectorId: 'discord', scope: 'channel', afterId: null, limit: 1 },
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(page1.ok).toBe(true)
    if (!page1.ok) return
    expect(page1.value).toEqual({
      mappings: [{ id: '1001', name: 'general' }],
      next: '1001',
      total: 2,
    })

    const page2 = await fetchGateConnectorNamesPageGql(
      {
        connectorId: 'discord',
        scope: 'channel',
        afterId: page1.value.next,
        limit: 1,
        previousMappings: page1.value.mappings,
      },
      { fetchImpl: fetchMock as typeof fetch },
    )
    expect(page2.ok).toBe(true)
    if (!page2.ok) return
    expect(page2.value).toEqual({
      mappings: [
        { id: '1001', name: 'general' },
        { id: '1002', name: 'ops' },
      ],
      next: null,
      total: 2,
    })
    expect(seenUrls.every((u) => u.startsWith('/graphql?query='))).toBe(true)
  })
})
