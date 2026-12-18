/**
 * Test doubles for `Query.gateConnectors` (`GateConnectorsReadQuery`) and
 * `Query.gateConnectorNames` (`GateConnectorNamesReadQuery`).
 */

export interface ParsedGateConnectorsGraphqlRequest {
  readonly op: string
  readonly vars: Record<string, unknown>
}

export function parseGateConnectorsGraphqlRequest(
  input: RequestInfo | URL,
  init?: RequestInit,
): ParsedGateConnectorsGraphqlRequest | null {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
  const u = new URL(raw, 'http://local')
  if (!u.pathname.endsWith('/graphql')) return null
  if (typeof init?.body === 'string' && init.body) {
    try {
      const body = JSON.parse(init.body) as { operationName?: unknown; variables?: unknown }
      return {
        op: typeof body.operationName === 'string' ? body.operationName : '',
        vars: body.variables && typeof body.variables === 'object'
          ? (body.variables as Record<string, unknown>)
          : {},
      }
    } catch {
      return { op: '', vars: {} }
    }
  }
  let vars: Record<string, unknown> = {}
  const varsRaw = u.searchParams.get('variables')
  if (varsRaw) {
    try {
      const parsed = JSON.parse(varsRaw) as unknown
      if (parsed && typeof parsed === 'object') vars = parsed as Record<string, unknown>
    } catch {
      vars = {}
    }
  }
  return { op: u.searchParams.get('operationName') ?? '', vars }
}

export function isGateConnectorsRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('GateConnectorsReadQuery')
}

export function isGateConnectorNamesRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('GateConnectorNamesReadQuery')
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function nonBlankOrNull(v: unknown): string | null {
  if (typeof v !== 'string') return null
  const trimmed = v.trim()
  return trimmed.length > 0 ? trimmed : null
}

function mapConnection(status: unknown, connected: boolean): string {
  switch (status) {
    case 'connected':
      return 'CONNECTED'
    case 'disconnected':
      return 'DISCONNECTED'
    case 'stale':
      return 'STALE'
    case 'offline':
      return connected ? 'CONNECTED_UNAVAILABLE' : 'OFFLINE'
    default:
      return 'OFFLINE'
  }
}

function mapEnumUpper(v: unknown, fallback: string): string {
  return typeof v === 'string' && v.trim() ? v.trim().toUpperCase().replace(/-/g, '_') : fallback
}

/**
 * Converts a legacy REST connector fixture object into the exact GraphQL
 * `GateConnector` wire shape returned by `Query.gateConnectors`.
 */
export function gqlGateConnectorFromRest(raw: Record<string, unknown>): Record<string, unknown> {
  const connected = raw.connected === true
  const status = raw.status
  const hasTargets = Array.isArray(raw.configured_targets)
  const hasDirectMessages = 'configured_direct_messages' in raw || 'direct_messages_error' in raw
  const bindingShape = hasTargets
    ? 'STANCED_TARGETS'
    : hasDirectMessages
      ? 'CHANNEL_AND_DIRECT_MESSAGES'
      : 'CHANNEL_ONLY'

  const readOk = raw.binding_store_read_ok !== false
  let bindings: Record<string, unknown>
  if (!readOk) {
    bindings = {
      __typename: 'GateConnectorBindingsUnreadable',
      reason: nonBlankOrNull(raw.binding_store_error) ?? 'unavailable',
    }
  } else if (hasTargets) {
    const targets = (raw.configured_targets as readonly Record<string, unknown>[]).map((t) => ({
      kind: mapEnumUpper(t.target_kind, 'CHANNEL'),
      targetId: String(t.target_id ?? ''),
      keeperName: String(t.keeper_name ?? ''),
      stance: {
        trigger: nonBlankOrNull(t.trigger),
        unmentioned: mapEnumUpper(t.unmentioned, 'PASSIVE'),
      },
    }))
    bindings = {
      __typename: 'GateConnectorBindingsRead',
      targets,
    }
  } else {
    const channelRows = Array.isArray(raw.configured_bindings)
      ? (raw.configured_bindings as readonly Record<string, unknown>[]).map((b) => ({
          kind: 'CHANNEL',
          targetId: String(b.channel_id ?? ''),
          keeperName: String(b.keeper_name ?? ''),
          stance: null,
        }))
      : []
    const dmRows = Array.isArray(raw.configured_direct_messages)
      ? (raw.configured_direct_messages as readonly Record<string, unknown>[]).map((d) => ({
          kind: 'DIRECT_MESSAGES',
          targetId: String(d.team_id ?? ''),
          keeperName: String(d.keeper_name ?? ''),
          stance: null,
        }))
      : []
    bindings = {
      __typename: 'GateConnectorBindingsRead',
      targets: [...channelRows, ...dmRows],
    }
  }

  let directMessages: Record<string, unknown> | null = null
  if (hasDirectMessages) {
    const hasErr = typeof raw.direct_messages_error === 'string' && raw.direct_messages_error.trim() !== ''
    directMessages = {
      workspaceId: nonBlankOrNull(raw.workspace_id),
      rows: hasErr
        ? {
            __typename: 'GateConnectorDirectMessagesUnreadable',
            reason: raw.direct_messages_error,
          }
        : {
            __typename: 'GateConnectorDirectMessagesRead',
            rows: Array.isArray(raw.configured_direct_messages)
              ? (raw.configured_direct_messages as readonly Record<string, unknown>[]).map((d) => ({
                  teamId: String(d.team_id ?? ''),
                  keeperName: String(d.keeper_name ?? ''),
                }))
              : [],
          },
    }
  }

  const cs = isRecord(raw.config_state) ? raw.config_state : { state: raw.enabled === false ? 'disabled' : 'enabled' }
  let gateway: Record<string, unknown> | null = null
  if (typeof raw.gateway_state === 'string') {
    const directory = typeof raw.directory_state === 'string'
      ? {
          phase: mapEnumUpper(raw.directory_state, 'NOT_STARTED'),
          botUserName: nonBlankOrNull(raw.bot_user_name),
          guildCount: typeof raw.guild_count === 'number' ? raw.guild_count : 0,
          authenticationFailed: Array.isArray(raw.directory_authentication_failed)
            ? raw.directory_authentication_failed
            : [],
          permissionDenied: Array.isArray(raw.directory_permission_denied)
            ? raw.directory_permission_denied
            : [],
          errors: Array.isArray(raw.directory_errors) ? raw.directory_errors : [],
        }
      : null
    const rawSlackApps = isRecord(raw.slack_apps) ? raw.slack_apps : null
    const slackApps = rawSlackApps
      ? {
          apps: Array.isArray(rawSlackApps.apps)
            ? (rawSlackApps.apps as readonly Record<string, unknown>[]).map((a) => ({
                kind: mapEnumUpper(a.kind, 'SHARED'),
                keeperName: nonBlankOrNull(a.keeper_name),
                phase: mapEnumUpper(a.phase, 'NOT_CONFIGURED'),
                connected: a.connected === true,
                gatewayState: mapEnumUpper(a.gateway_state, 'DISCONNECTED'),
                botUserId: nonBlankOrNull(a.bot_user_id),
                botName: nonBlankOrNull(a.bot_name),
                workspaceId: nonBlankOrNull(a.workspace_id),
                workspaceName: nonBlankOrNull(a.workspace_name),
                error: nonBlankOrNull(a.error),
                remainingChannels: Array.isArray(a.remaining_channels) ? a.remaining_channels : [],
                remainingDirectMessages: Array.isArray(a.remaining_direct_messages)
                  ? a.remaining_direct_messages
                  : [],
                grantedScopes: Array.isArray(a.granted_scopes) ? a.granted_scopes : null,
              }))
            : [],
          strayFiles: Array.isArray(rawSlackApps.stray_files) ? rawSlackApps.stray_files : [],
          folderError: nonBlankOrNull(rawSlackApps.folder_error),
        }
      : null
    gateway = {
      enabled: raw.enabled !== false,
      state: mapEnumUpper(raw.gateway_state, 'DISCONNECTED'),
      botTokenPresent: raw.bot_token_present === true,
      appTokenPresent: typeof raw.app_token_present === 'boolean' ? raw.app_token_present : null,
      triggerPolicy: typeof raw.trigger_policy === 'string' ? raw.trigger_policy : 'mention_or_thread',
      lastReadyAt: nonBlankOrNull(raw.last_ready_at),
      directory,
      slackApps,
    }
  }

  const rawImCfg = isRecord(raw.imessage_config) ? raw.imessage_config : null
  const imessageConfig = rawImCfg
    ? {
        replyMode: String(rawImCfg.reply_mode ?? 'self-chat'),
        pollIntervalSec: typeof rawImCfg.poll_interval_sec === 'number' ? rawImCfg.poll_interval_sec : 2,
        chatDbPath: String(rawImCfg.chat_db_path ?? ''),
        selfChatGuid: String(rawImCfg.self_chat_guid ?? ''),
        selfChatGuidConfigured: rawImCfg.self_chat_guid_configured === true,
        cursorPath: String(rawImCfg.cursor_path ?? ''),
      }
    : null

  const imessage = typeof raw.poll_state === 'string' && typeof raw.reply_mode === 'string'
    ? {
        pollState: mapEnumUpper(raw.poll_state, 'NOT_STARTED'),
        replyMode: mapEnumUpper(raw.reply_mode, 'SELF_CHAT'),
        selfChatGuid: String(raw.self_chat_guid ?? ''),
        cursorRowid: typeof raw.cursor_rowid === 'number' ? raw.cursor_rowid : 0,
        chatDbReadable: raw.chat_db_readable === true,
      }
    : null

  return {
    connectorId: String(raw.connector_id ?? ''),
    displayName: String(raw.display_name ?? ''),
    channel: String(raw.channel ?? ''),
    connection: mapConnection(status, connected),
    connected,
    enabled: raw.enabled !== false,
    configState: {
      state: mapEnumUpper(cs.state, 'ENABLED'),
      reason: nonBlankOrNull(cs.reason),
    },
    error: nonBlankOrNull(raw.error),
    botTokenPresent: gateway === null && typeof raw.bot_token_present === 'boolean'
      ? raw.bot_token_present
      : null,
    credentialSource: typeof raw.credential_source === 'string'
      ? mapEnumUpper(raw.credential_source, 'NONE')
      : null,
    bindingShape,
    bindings,
    directMessages,
    gateway,
    imessageConfig,
    imessage,
  }
}

export function gqlGateConnectorsEnvelope(
  restConnectors: readonly Record<string, unknown>[],
): { readonly data: { readonly gateConnectors: readonly Record<string, unknown>[] } } {
  return {
    data: {
      gateConnectors: restConnectors.map(gqlGateConnectorFromRest),
    },
  }
}

export function gqlGateConnectorNamesEnvelope(page: {
  readonly connectorId: string
  readonly scope: string
  readonly afterId?: string | null
  readonly nextAfterId?: string | null
  readonly hasMore?: boolean
  readonly total?: number
  readonly mappings: readonly { readonly id: string; readonly name: string }[]
}): { readonly data: { readonly gateConnectorNames: Record<string, unknown> } } {
  return {
    data: {
      gateConnectorNames: {
        connectorId: page.connectorId,
        scope: mapEnumUpper(page.scope, 'CHANNEL'),
        total: page.total ?? page.mappings.length,
        hasMore: page.hasMore ?? false,
        afterId: page.afterId ?? null,
        nextAfterId: page.nextAfterId ?? null,
        mappings: page.mappings.map((m) => ({ mappingId: m.id, name: m.name })),
      },
    },
  }
}
