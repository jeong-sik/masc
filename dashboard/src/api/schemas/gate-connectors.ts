/** State shared by the Relay connector list and the Keeper channel read. */
import type {
  GateConnectorConnectionState,
  GateConnectorCredentialSource,
  GateConnectorDirectoryPhase,
  GateConnectorGatewayState,
  GateConnectorImessagePollState,
  GateConnectorSlackAppPhase,
  GateConnectorTargetKind,
  GateConnectorUnmentioned,
} from '../../__generated__/GateConnectorsReadQuery.graphql'
import { err, ok, type Result } from '../../lib/result'

type Decoded<T extends string> = Lowercase<Exclude<T, '%future added value'>>

export type ChannelConnection = 'connected' | 'unavailable' | 'disconnected' | 'offline' | 'stale'

/** A live transport can still be unable to carry messages. The server
 * resolves availability and freshness before returning this enum. */
export function decodeChannelConnection(
  state: GateConnectorConnectionState,
  connectorId: string,
): Result<ChannelConnection, string> {
  switch (state) {
    case 'CONNECTED': return ok('connected')
    case 'CONNECTED_UNAVAILABLE': return ok('unavailable')
    case 'DISCONNECTED': return ok('disconnected')
    case 'OFFLINE': return ok('offline')
    case 'STALE': return ok('stale')
    default: {
      const unknown: '%future added value' = state
      return err(`${connectorId}: unknown GateConnectorConnectionState ${String(unknown)}`)
    }
  }
}

export type ConnectorCredentialSource = Decoded<GateConnectorCredentialSource>
export type DirectoryState = Decoded<GateConnectorDirectoryPhase>
export type GatewayState = Decoded<GateConnectorGatewayState>
export type SlackAppPhase = Decoded<GateConnectorSlackAppPhase>

export type ConnectorConfigState =
  | { readonly state: 'enabled' }
  | { readonly state: 'disabled' }
  | { readonly state: 'invalid'; readonly reason: string }

export interface GateConnectorBinding {
  readonly channel_id: string
  readonly keeper_name: string
}

export interface GateConnectorTarget {
  readonly target_kind: Decoded<GateConnectorTargetKind>
  readonly target_id: string
  readonly keeper_name: string
  readonly trigger: string | null
  readonly unmentioned: Decoded<GateConnectorUnmentioned>
}

export type GateConnectorBindings =
  | { readonly kind: 'read'; readonly rows: readonly GateConnectorBinding[] }
  | { readonly kind: 'unreadable'; readonly error: string }

export interface SlackAppRow {
  readonly keeper_name: string
  readonly phase: SlackAppPhase
  readonly connected: boolean
  readonly gateway_state: GatewayState
  readonly bot_user_id: string | null
  readonly bot_name: string | null
  readonly workspace_id: string | null
  readonly workspace_name: string | null
  readonly error: string | null
  readonly granted_scopes: readonly string[] | null
}

export interface SlackAppsStatus {
  readonly apps: readonly SlackAppRow[]
  readonly stray_files: readonly string[]
  readonly folder_error: string | null
}

export interface ServerDirectory {
  readonly bot_user_name: string
  readonly guild_count: number
  readonly directory_state: DirectoryState
  readonly directory_authentication_failed: readonly string[]
  readonly directory_permission_denied: readonly string[]
  readonly directory_errors: readonly string[]
}

export interface GateConnectorGateway {
  readonly enabled: boolean
  readonly config_state: ConnectorConfigState
  readonly gateway_state: GatewayState
  readonly trigger_policy: string
  readonly bot_token_present: boolean | null
  readonly directory: ServerDirectory | null
  readonly slackApps: SlackAppsStatus | null
}

export interface ImessageConfig {
  readonly reply_mode: string
  /** `null` while the server refuses the setting. */
  readonly poll_interval_sec: number | null
  readonly chat_db_path: string
  readonly self_chat_guid: string
  readonly self_chat_guid_configured?: boolean
  readonly cursor_path: string
}

/** What the server knows of the chat with oneself, which self-chat mode answers in. */
export type IMessageSelfChat =
  | { readonly state: 'not_looked_up' }
  | { readonly state: 'known' }
  | { readonly state: 'absent' }
  | { readonly state: 'unreadable'; readonly reason: string }

export interface IMessageStatus {
  readonly poll_state: Decoded<GateConnectorImessagePollState>
  readonly reply_mode: 'self-chat' | 'source-chat'
  readonly self_chat: IMessageSelfChat
  readonly cursor_rowid: number
  readonly chat_db_readable: boolean
}

export interface GateConnectorRow {
  readonly connector_id: string
  readonly display_name: string
  readonly channel: string
  readonly status: ChannelConnection
  readonly error: string
  readonly enabled: boolean
  readonly config_state?: ConnectorConfigState
  readonly bot_token_present?: boolean
  readonly credential_source?: ConnectorCredentialSource
  readonly imessage_config?: ImessageConfig
  /** Slack routes to each Keeper's own app and has no binding rows. */
  readonly bindings: GateConnectorBindings | null
  readonly targets: readonly GateConnectorTarget[] | null
  readonly gateway: GateConnectorGateway | null
  readonly imessage?: IMessageStatus | null
}
