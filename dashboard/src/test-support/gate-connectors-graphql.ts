/**
 * Test doubles for `Query.gateConnectors` (`GateConnectorsReadQuery`) and
 * `Query.gateConnectorNames` (`GateConnectorNamesReadQuery`).
 */
import { isRecord } from '../lib/type-guards'
import { parseGraphqlRequest } from './graphql-request'
import { asNonEmptyString } from '../lib/json-coerce'

export function isGateConnectorsRead(url: string): boolean {
  return parseGraphqlRequest(url)?.op === 'GateConnectorsReadQuery'
}

export function isGateConnectorNamesRead(url: string): boolean {
  return parseGraphqlRequest(url)?.op === 'GateConnectorNamesReadQuery'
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

function bindingsFromRest(raw: Record<string, unknown>): Record<string, unknown> {
  if (raw.binding_store_read_ok === false) {
    return {
      __typename: 'GateConnectorBindingsUnreadable',
      reason: asNonEmptyString(raw.binding_store_error) ?? 'unavailable',
    }
  }
  const targets = Array.isArray(raw.configured_targets)
    ? (raw.configured_targets as readonly Record<string, unknown>[]).map((t) => ({
        kind: mapEnumUpper(t.target_kind, 'CHANNEL'),
        targetId: String(t.target_id ?? ''),
        keeperName: String(t.keeper_name ?? ''),
        stance: {
          trigger: asNonEmptyString(t.trigger),
          unmentioned: mapEnumUpper(t.unmentioned, 'PASSIVE'),
        },
      }))
    : Array.isArray(raw.configured_bindings)
      ? (raw.configured_bindings as readonly Record<string, unknown>[]).map((b) => ({
          kind: 'CHANNEL',
          targetId: String(b.channel_id ?? ''),
          keeperName: String(b.keeper_name ?? ''),
          stance: null,
        }))
      : []
  return { __typename: 'GateConnectorBindingsRead', targets }
}

/**
 * Converts a REST connector fixture object into the exact GraphQL
 * `GateConnector` wire shape returned by `Query.gateConnectors`. A fixture
 * with `slack_apps` is the Slack connector: it keeps no binding rows and no
 * bot socket of its own, so its bindings, shape and bot token are null.
 */
export function gqlGateConnectorFromRest(raw: Record<string, unknown>): Record<string, unknown> {
  const connected = raw.connected === true
  const status = raw.status
  const rawSlackApps = isRecord(raw.slack_apps) ? raw.slack_apps : null
  const keepsRows = rawSlackApps === null
  const bindingShape = !keepsRows
    ? null
    : Array.isArray(raw.configured_targets) ? 'STANCED_TARGETS' : 'CHANNEL_ONLY'
  const bindings = keepsRows ? bindingsFromRest(raw) : null

  const cs = isRecord(raw.config_state) ? raw.config_state : { state: raw.enabled === false ? 'disabled' : 'enabled' }
  let gateway: Record<string, unknown> | null = null
  if (typeof raw.gateway_state === 'string') {
    const directory = keepsRows && typeof raw.directory_state === 'string'
      ? {
          phase: mapEnumUpper(raw.directory_state, 'NOT_STARTED'),
          botUserName: asNonEmptyString(raw.bot_user_name),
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
    const slackApps = rawSlackApps
      ? {
          apps: Array.isArray(rawSlackApps.apps)
            ? (rawSlackApps.apps as readonly Record<string, unknown>[]).map((a) => ({
                keeperName: String(a.keeper_name ?? ''),
                phase: mapEnumUpper(a.phase, 'VERIFYING'),
                connected: a.connected === true,
                gatewayState: mapEnumUpper(a.gateway_state, 'DISCONNECTED'),
                botUserId: asNonEmptyString(a.bot_user_id),
                botName: asNonEmptyString(a.bot_name),
                workspaceId: asNonEmptyString(a.workspace_id),
                workspaceName: asNonEmptyString(a.workspace_name),
                error: asNonEmptyString(a.error),
                grantedScopes: Array.isArray(a.granted_scopes) ? a.granted_scopes : null,
              }))
            : [],
          strayFiles: Array.isArray(rawSlackApps.stray_files) ? rawSlackApps.stray_files : [],
          folderError: asNonEmptyString(rawSlackApps.folder_error),
        }
      : null
    gateway = {
      enabled: raw.enabled !== false,
      state: mapEnumUpper(raw.gateway_state, 'DISCONNECTED'),
      botTokenPresent: keepsRows ? raw.bot_token_present === true : null,
      triggerPolicy: typeof raw.trigger_policy === 'string' ? raw.trigger_policy : 'mention_or_thread',
      directory,
      slackApps,
    }
  }

  const rawImCfg = isRecord(raw.imessage_config) ? raw.imessage_config : null
  const imessageConfig = rawImCfg
    ? {
        replyMode: String(rawImCfg.reply_mode ?? 'self-chat'),
        pollIntervalSec: typeof rawImCfg.poll_interval_sec === 'number' ? rawImCfg.poll_interval_sec : null,
        chatDbPath: String(rawImCfg.chat_db_path ?? ''),
        selfChatGuid: String(rawImCfg.self_chat_guid ?? ''),
        selfChatGuidConfigured: rawImCfg.self_chat_guid_configured === true,
        cursorPath: String(rawImCfg.cursor_path ?? ''),
      }
    : null

  const selfChat: Record<string, unknown> = isRecord(raw.self_chat) ? raw.self_chat : {}
  const imessage = typeof raw.poll_state === 'string' && typeof raw.reply_mode === 'string'
    ? {
        pollState: mapEnumUpper(raw.poll_state, 'NOT_STARTED'),
        replyMode: mapEnumUpper(raw.reply_mode, 'SELF_CHAT'),
        selfChat: {
          state: mapEnumUpper(selfChat.state, 'NOT_LOOKED_UP'),
          reason: asNonEmptyString(selfChat.reason),
        },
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
      reason: asNonEmptyString(cs.reason),
    },
    error: asNonEmptyString(raw.error),
    botTokenPresent: gateway === null && typeof raw.bot_token_present === 'boolean'
      ? raw.bot_token_present
      : null,
    credentialSource: typeof raw.credential_source === 'string'
      ? mapEnumUpper(raw.credential_source, 'NONE')
      : null,
    bindingShape,
    bindings,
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
