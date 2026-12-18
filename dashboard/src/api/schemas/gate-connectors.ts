// Gate connector schema — schema-at-boundary for `GET /api/v1/gate/connectors`
// (lib/gate/channel_gate_connector.ml and the per-connector state modules).
//
// Every connector sends the common row. A connector with a gateway socket
// (Discord, Slack) adds `gateway_state` and its companions; Discord also adds
// `directory_state` and what it read about its servers. Slack adds its
// direct-messages rows (`configured_direct_messages`) or that file's read error
// (`direct_messages_error`), with the workspace it last saw. Once a block's
// marker key is present, the whole block must parse.

import {
  array,
  boolean,
  integer,
  literal,
  minValue,
  nonEmpty,
  nullable,
  number,
  object,
  optional,
  picklist,
  pipe,
  record,
  string,
  trim,
  unknown,
  variant,
  type BaseIssue,
  type InferOutput,
} from 'valibot'
import { parseOrThrow, SchemaDriftError } from './drift-error'

const NonBlankString = pipe(string(), trim(), nonEmpty())

const ConnectorBindingSchema = object({
  channel_id: NonBlankString,
  keeper_name: NonBlankString,
})

// Discord rows: a channel or a whole server, each with its stance. `trigger`
// is null when the row inherits the connector's policy.
const ConnectorTargetSchema = object({
  target_kind: picklist(['channel', 'server']),
  target_id: NonBlankString,
  keeper_name: NonBlankString,
  trigger: nullable(NonBlankString),
  unmentioned: picklist(['wake', 'passive', 'ignore']),
})

// Slack's row for every direct message of one workspace, keyed by team id.
const DirectMessagesRowSchema = object({
  team_id: NonBlankString,
  keeper_name: NonBlankString,
})

const ConnectorCredentialSourceSchema = picklist(['file', 'env', 'none'])

const ImessageConfigSchema = object({
  reply_mode: string(),
  poll_interval_sec: number(),
  chat_db_path: string(),
  self_chat_guid: string(),
  self_chat_guid_configured: optional(boolean()),
  cursor_path: string(),
})

const ConnectorConfigStateSchema = variant('state', [
  object({ state: literal('enabled') }),
  object({ state: literal('disabled') }),
  object({ state: literal('invalid'), reason: NonBlankString }),
])

const ConnectorRowSchema = object({
  connector_id: NonBlankString,
  display_name: NonBlankString,
  channel: string(),
  status: picklist(['connected', 'disconnected', 'offline', 'stale']),
  connected: boolean(),
  error: string(),
  binding_store_read_ok: boolean(),
  // Every connector's `[<connector_id>] enabled` switch: Slack and Discord
  // send it with their gateway block (the status JSON is flat), Telegram and
  // iMessage beside their other details.
  enabled: boolean(),
  // Older polling connectors only supplied enabled. Gateways still require
  // their closed config_state below.
  config_state: optional(ConnectorConfigStateSchema),
  bot_token_present: optional(boolean()),
  credential_source: optional(ConnectorCredentialSourceSchema),
  imessage_config: optional(ImessageConfigSchema),
})

const ReadBindingsSchema = object({ configured_bindings: array(ConnectorBindingSchema) })
const TargetsSchema = object({ configured_targets: array(ConnectorTargetSchema) })
const UnreadableBindingsSchema = object({ binding_store_error: NonBlankString })
// null until the app has seen a workspace.
const WorkspaceSchema = object({ workspace_id: nullable(NonBlankString) })
const DirectMessagesSchema = object({ configured_direct_messages: array(DirectMessagesRowSchema) })
const UnreadableDirectMessagesSchema = object({ direct_messages_error: NonBlankString })

const GatewayStateSchema = picklist([
  'disconnected',
  'awaiting_hello',
  'identifying',
  'resuming',
  'connected',
  'reconnect_pending',
  'failed',
])

const GatewaySchema = object({
  // The operator's `[<connector>] enabled` switch (Slack, Discord): false when
  // it is off or unreadable.
  enabled: boolean(),
  // Closed sum separating operator-disabled from invalid configuration and
  // startup rejection. A startup rejection is `invalid` while `enabled` stays
  // true.
  config_state: ConnectorConfigStateSchema,
  gateway_state: GatewayStateSchema,
  bot_token_present: boolean(),
  // Slack only: its Socket Mode connection also needs an app token.
  app_token_present: optional(boolean()),
  trigger_policy: NonBlankString,
  // "" until the gateway has reported READY.
  last_ready_at: string(),
})

const SlackAppRowSchema = object({
  kind: picklist(['shared', 'keeper']),
  keeper_name: nullable(NonBlankString),
  phase: picklist(['not_configured', 'verifying', 'open', 'closed', 'rows_remain', 'refused']),
  connected: boolean(),
  gateway_state: GatewayStateSchema,
  bot_user_id: nullable(NonBlankString),
  bot_name: nullable(string()),
  workspace_id: nullable(NonBlankString),
  workspace_name: nullable(string()),
  error: nullable(NonBlankString),
  remaining_channels: array(NonBlankString),
  remaining_direct_messages: array(NonBlankString),
  // The scopes Slack named for the bot token when the app last opened; null
  // until then, or when the answer had no x-oauth-scopes header.
  granted_scopes: nullable(array(NonBlankString)),
})

const SlackAppsSchema = object({
  apps: array(SlackAppRowSchema),
  stray_files: array(NonBlankString),
  folder_error: nullable(NonBlankString),
})

const ServerDirectorySchema = object({
  // "" until the bot has identified itself.
  bot_user_name: string(),
  guild_count: pipe(number(), integer(), minValue(0)),
  directory_state: picklist(['not_started', 'refreshing', 'complete', 'partial']),
  directory_authentication_failed: array(string()),
  directory_permission_denied: array(string()),
  directory_errors: array(string()),
})

// iMessage in-process gateway status details (`lib/gate/channel_gate_imessage_state.ml`).
const IMessageStatusSchema = object({
  poll_state: picklist(['not_started', 'polling', 'degraded']),
  reply_mode: picklist(['self-chat', 'source-chat']),
  self_chat_guid: string(),
  cursor_rowid: pipe(number(), integer(), minValue(0)),
  chat_db_readable: boolean(),
})

const ConnectorsEnvelopeSchema = object({
  connectors: array(record(string(), unknown())),
})

export type ConnectorCredentialSource = InferOutput<typeof ConnectorCredentialSourceSchema>
export type ImessageConfig = InferOutput<typeof ImessageConfigSchema>
export type GateConnectorBinding = InferOutput<typeof ConnectorBindingSchema>
export type GateConnectorTarget = InferOutput<typeof ConnectorTargetSchema>
export type GateConnectorDirectMessagesRow = InferOutput<typeof DirectMessagesRowSchema>
export type GatewayState = InferOutput<typeof GatewaySchema>['gateway_state']
export type ConnectorConfigState = InferOutput<typeof ConnectorConfigStateSchema>
export type ServerDirectory = InferOutput<typeof ServerDirectorySchema>
export type DirectoryState = ServerDirectory['directory_state']
export type SlackAppRow = InferOutput<typeof SlackAppRowSchema>
export type SlackAppPhase = SlackAppRow['phase']
export type SlackAppsStatus = InferOutput<typeof SlackAppsSchema>
export type IMessageStatus = InferOutput<typeof IMessageStatusSchema>

export type GateConnectorBindings =
  | { readonly kind: 'read'; readonly rows: readonly GateConnectorBinding[] }
  | { readonly kind: 'unreadable'; readonly error: string }

export type GateConnectorDirectMessages = {
  // The workspace a new row would name; null until the app has seen one.
  readonly workspaceId: string | null
  readonly rows:
    | { readonly kind: 'read'; readonly rows: readonly GateConnectorDirectMessagesRow[] }
    | { readonly kind: 'unreadable'; readonly error: string }
}

export type GateConnectorGateway = InferOutput<typeof GatewaySchema> & {
  readonly directory: ServerDirectory | null
  readonly slackApps: SlackAppsStatus | null
}

export type GateConnectorRow = InferOutput<typeof ConnectorRowSchema> & {
  readonly bindings: GateConnectorBindings
  // Only Discord sends `configured_targets`; null for the connectors that bind channels only.
  readonly targets: readonly GateConnectorTarget[] | null
  // Only Slack keeps direct-messages rows; null for every other connector.
  readonly directMessages: GateConnectorDirectMessages | null
  readonly gateway: GateConnectorGateway | null
  // Only iMessage sends macOS chat.db poll & reply_mode diagnostics; null for other connectors.
  readonly imessage?: IMessageStatus | null
}

export interface GateConnectorsResponse {
  readonly connectors: readonly GateConnectorRow[]
}

export class GateConnectorsSchemaDriftError extends SchemaDriftError {
  constructor(issues: readonly BaseIssue<unknown>[]) {
    super('gate_connectors', issues)
  }
}

function parseDirectMessages(raw: Record<string, unknown>): GateConnectorDirectMessages | null {
  const read = 'configured_direct_messages' in raw
  const unreadable = 'direct_messages_error' in raw
  if (!read && !unreadable) return null
  const { workspace_id } = parseOrThrow(GateConnectorsSchemaDriftError, WorkspaceSchema, raw)
  return {
    workspaceId: workspace_id,
    rows: read
      ? {
          kind: 'read',
          rows: parseOrThrow(GateConnectorsSchemaDriftError, DirectMessagesSchema, raw).configured_direct_messages,
        }
      : {
          kind: 'unreadable',
          error: parseOrThrow(GateConnectorsSchemaDriftError, UnreadableDirectMessagesSchema, raw).direct_messages_error,
        },
  }
}

function parseConnectorRow(raw: Record<string, unknown>): GateConnectorRow {
  const row = parseOrThrow(GateConnectorsSchemaDriftError, ConnectorRowSchema, raw)
  // The server sends an empty list when it cannot read the binding store.
  const bindings: GateConnectorBindings = row.binding_store_read_ok
    ? {
        kind: 'read',
        rows: parseOrThrow(GateConnectorsSchemaDriftError, ReadBindingsSchema, raw).configured_bindings,
      }
    : {
        kind: 'unreadable',
        error: parseOrThrow(GateConnectorsSchemaDriftError, UnreadableBindingsSchema, raw).binding_store_error,
      }
  const gateway: GateConnectorGateway | null = 'gateway_state' in raw
    ? {
        ...parseOrThrow(GateConnectorsSchemaDriftError, GatewaySchema, raw),
        directory: 'directory_state' in raw
          ? parseOrThrow(GateConnectorsSchemaDriftError, ServerDirectorySchema, raw)
          : null,
        slackApps: 'slack_apps' in raw
          ? parseOrThrow(GateConnectorsSchemaDriftError, SlackAppsSchema, raw.slack_apps)
          : null,
      }
    : null
  const targets = 'configured_targets' in raw
    ? parseOrThrow(GateConnectorsSchemaDriftError, TargetsSchema, raw).configured_targets
    : null
  const directMessages = parseDirectMessages(raw)
  const imessage: IMessageStatus | null = 'poll_state' in raw && 'reply_mode' in raw
    ? parseOrThrow(GateConnectorsSchemaDriftError, IMessageStatusSchema, raw)
    : null
  return { ...row, bindings, targets, directMessages, gateway, imessage }
}

export function parseGateConnectorsResponse(data: unknown): GateConnectorsResponse {
  const envelope = parseOrThrow(GateConnectorsSchemaDriftError, ConnectorsEnvelopeSchema, data)
  return { connectors: envelope.connectors.map(parseConnectorRow) }
}
