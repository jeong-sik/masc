// Gate connector schema — schema-at-boundary for `GET /api/v1/gate/connectors`
// (lib/gate/channel_gate_connector.ml and the per-connector state modules).
//
// Every connector sends the common row. A connector that keeps binding rows
// (Discord, Telegram, iMessage) adds `binding_store_read_ok` and its rows or
// that store's read error; Slack keeps none, since each Keeper answers through
// its own app. A connector with a gateway adds `gateway_state` and its
// companions: one bot socket (`bot_token_present`, `last_ready_at`, Discord's
// `directory_state`) or the Keepers' own apps (`slack_apps`). Once a block's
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

const BindingStoreSchema = object({ binding_store_read_ok: boolean() })
const ReadBindingsSchema = object({ configured_bindings: array(ConnectorBindingSchema) })
const TargetsSchema = object({ configured_targets: array(ConnectorTargetSchema) })
const UnreadableBindingsSchema = object({ binding_store_error: NonBlankString })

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
  trigger_policy: NonBlankString,
})

// A gateway with one bot socket (Discord) names its token and when it was
// last ready; a gateway whose sockets are the Keepers' own apps (Slack) does
// not, since each app holds its own token.
const BotSocketSchema = object({
  bot_token_present: boolean(),
  // "" until the gateway has reported READY.
  last_ready_at: string(),
})

const SlackAppRowSchema = object({
  keeper_name: NonBlankString,
  phase: picklist(['verifying', 'open', 'closed', 'refused']),
  connected: boolean(),
  gateway_state: GatewayStateSchema,
  bot_user_id: nullable(NonBlankString),
  bot_name: nullable(string()),
  workspace_id: nullable(NonBlankString),
  workspace_name: nullable(string()),
  error: nullable(NonBlankString),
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

export type GateConnectorGateway = InferOutput<typeof GatewaySchema> & {
  // null for a gateway whose sockets are the Keepers' own apps (Slack).
  readonly bot_token_present: boolean | null
  // "" until the bot socket has reported READY, and always for Slack.
  readonly last_ready_at: string
  readonly directory: ServerDirectory | null
  // Only Slack: each Keeper's own app.
  readonly slackApps: SlackAppsStatus | null
}

export type GateConnectorRow = InferOutput<typeof ConnectorRowSchema> & {
  // null for a connector that keeps no binding rows (Slack).
  readonly bindings: GateConnectorBindings | null
  // Only Discord sends `configured_targets`; null for the connectors that bind channels only.
  readonly targets: readonly GateConnectorTarget[] | null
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

function parseBindings(raw: Record<string, unknown>): GateConnectorBindings | null {
  if (!('binding_store_read_ok' in raw)) return null
  const { binding_store_read_ok } = parseOrThrow(GateConnectorsSchemaDriftError, BindingStoreSchema, raw)
  // The server sends an empty list when it cannot read the binding store.
  return binding_store_read_ok
    ? {
        kind: 'read',
        rows: parseOrThrow(GateConnectorsSchemaDriftError, ReadBindingsSchema, raw).configured_bindings,
      }
    : {
        kind: 'unreadable',
        error: parseOrThrow(GateConnectorsSchemaDriftError, UnreadableBindingsSchema, raw).binding_store_error,
      }
}

function parseBotSocket(
  raw: Record<string, unknown>,
): Pick<GateConnectorGateway, 'bot_token_present' | 'last_ready_at'> {
  if ('slack_apps' in raw) return { bot_token_present: null, last_ready_at: '' }
  return parseOrThrow(GateConnectorsSchemaDriftError, BotSocketSchema, raw)
}

function parseConnectorRow(raw: Record<string, unknown>): GateConnectorRow {
  const row = parseOrThrow(GateConnectorsSchemaDriftError, ConnectorRowSchema, raw)
  const bindings = parseBindings(raw)
  const gateway: GateConnectorGateway | null = 'gateway_state' in raw
    ? {
        ...parseOrThrow(GateConnectorsSchemaDriftError, GatewaySchema, raw),
        ...parseBotSocket(raw),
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
  const imessage: IMessageStatus | null = 'poll_state' in raw && 'reply_mode' in raw
    ? parseOrThrow(GateConnectorsSchemaDriftError, IMessageStatusSchema, raw)
    : null
  return { ...row, bindings, targets, gateway, imessage }
}

export function parseGateConnectorsResponse(data: unknown): GateConnectorsResponse {
  const envelope = parseOrThrow(GateConnectorsSchemaDriftError, ConnectorsEnvelopeSchema, data)
  return { connectors: envelope.connectors.map(parseConnectorRow) }
}
