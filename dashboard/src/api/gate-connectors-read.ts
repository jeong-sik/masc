/**
 * Shared Relay GraphQL readers for `Query.gateConnectors` and
 * `Query.gateConnectorNames`.
 *
 * Keeps Settings -> Connectors (`connectors-shared.ts`), Runtime -> Tools
 * (`tools-tab.ts`), and the Discord binding target picker
 * (`connector-bindings.ts`) on a single typed GraphQL boundary with
 * exhaustive enum/union decoding, zero bare `id` selections on non-`Node`
 * objects, and cursor-pagination validation.
 */

import { graphql } from 'relay-runtime'
import type {
  GateConnectorBindingShape,
  GateConnectorConfigPhase,
  GateConnectorConnection,
  GateConnectorCredentialSource,
  GateConnectorDirectoryPhase,
  GateConnectorGatewayState,
  GateConnectorImessagePollState,
  GateConnectorImessageReplyMode,
  GateConnectorSlackAppKind,
  GateConnectorSlackAppPhase,
  GateConnectorTargetKind,
  GateConnectorUnmentioned,
  GateConnectorsReadQuery,
  GateConnectorsReadQuery$data,
} from '../__generated__/GateConnectorsReadQuery.graphql'
import type {
  GateConnectorNameScope,
  GateConnectorNamesReadQuery,
  GateConnectorNamesReadQuery$data,
} from '../__generated__/GateConnectorNamesReadQuery.graphql'
import {
  fetchRelaySnapshot,
  type FetchRelayQueryOptions,
} from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type { GateConnectorNameMapping } from './schemas/gate-connector-names'
import type {
  ConnectorConfigState,
  ConnectorCredentialSource,
  DirectoryState,
  GateConnectorBinding,
  GateConnectorBindings,
  GateConnectorDirectMessages,
  GateConnectorDirectMessagesRow,
  GateConnectorGateway,
  GateConnectorRow,
  GateConnectorsResponse,
  GateConnectorTarget,
  GatewayState,
  IMessageStatus,
  ImessageConfig,
  ServerDirectory,
  SlackAppPhase,
  SlackAppRow,
  SlackAppsStatus,
} from './schemas/gate-connectors'

export const gateConnectorsReadQuery = graphql`
  query GateConnectorsReadQuery {
    gateConnectors {
      connectorId
      displayName
      channel
      connection
      connected
      enabled
      configState {
        state
        reason
      }
      error
      botTokenPresent
      credentialSource
      bindingShape
      bindings {
        __typename
        ... on GateConnectorBindingsRead {
          targets {
            kind
            targetId: id
            keeperName
            stance {
              trigger
              unmentioned
            }
          }
        }
        ... on GateConnectorBindingsUnreadable {
          reason
        }
      }
      directMessages {
        workspaceId
        rows {
          __typename
          ... on GateConnectorDirectMessagesRead {
            rows {
              teamId
              keeperName
            }
          }
          ... on GateConnectorDirectMessagesUnreadable {
            reason
          }
        }
      }
      gateway {
        enabled
        state
        botTokenPresent
        appTokenPresent
        triggerPolicy
        lastReadyAt
        directory {
          phase
          botUserName
          guildCount
          authenticationFailed
          permissionDenied
          errors
        }
        slackApps {
          apps {
            kind
            keeperName
            phase
            connected
            gatewayState
            botUserId
            botName
            workspaceId
            workspaceName
            error
            remainingChannels
            remainingDirectMessages
            grantedScopes
          }
          strayFiles
          folderError
        }
      }
      imessageConfig {
        replyMode
        pollIntervalSec
        chatDbPath
        selfChatGuid
        selfChatGuidConfigured
        cursorPath
      }
      imessage {
        pollState
        replyMode
        selfChatGuid
        cursorRowid
        chatDbReadable
      }
    }
  }
`

export const gateConnectorNamesReadQuery = graphql`
  query GateConnectorNamesReadQuery(
    $connector: String!
    $scope: GateConnectorNameScope!
    $afterId: String
    $limit: Int
  ) {
    gateConnectorNames(
      connector: $connector
      scope: $scope
      afterId: $afterId
      limit: $limit
    ) {
      connectorId
      scope
      total
      hasMore
      afterId
      nextAfterId
      mappings {
        mappingId: id
        name
      }
    }
  }
`

export type GateConnectorNameScopeWire = 'channel' | 'server' | 'person'

export interface GateConnectorNamesPage {
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly next: string | null
  readonly total: number
}

function decodeError(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
  }
}

function asNonBlank(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asNullableNonBlank(value: string | null | undefined, label: string): Result<string | null, ApiError> {
  if (value == null) return ok(null)
  const trimmed = asNonBlank(value)
  if (trimmed === null) return err(decodeError(`${label} must be a non-blank string or null`))
  return ok(trimmed)
}

function asNonBlankList(values: readonly string[] | null | undefined, label: string): Result<readonly string[], ApiError> {
  if (!Array.isArray(values)) return err(decodeError(`${label} must be an array`))
  const out: string[] = []
  for (const item of values) {
    const trimmed = asNonBlank(item)
    if (trimmed === null) return err(decodeError(`${label} contains a blank entry`))
    out.push(trimmed)
  }
  return ok(out)
}

function asNonNegativeInt(value: unknown, label: string): Result<number, ApiError> {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    return err(decodeError(`${label} must be a non-negative integer`))
  }
  return ok(value)
}

function mapConnectionStatus(
  connection: GateConnectorConnection,
  connectorId: string,
): Result<GateConnectorRow['status'], ApiError> {
  switch (connection) {
    case 'CONNECTED':
      return ok('connected')
    case 'DISCONNECTED':
      return ok('disconnected')
    case 'STALE':
      return ok('stale')
    case 'OFFLINE':
    case 'CONNECTED_UNAVAILABLE':
      return ok('offline')
    default: {
      const unexpected: '%future added value' = connection
      return err(decodeError(`${connectorId}: unknown GateConnectorConnection ${String(unexpected)}`))
    }
  }
}

function mapCredentialSource(
  source: GateConnectorCredentialSource,
  connectorId: string,
): Result<ConnectorCredentialSource, ApiError> {
  switch (source) {
    case 'FILE':
      return ok('file')
    case 'ENV':
      return ok('env')
    case 'NONE':
      return ok('none')
    default: {
      const unexpected: '%future added value' = source
      return err(decodeError(`${connectorId}: unknown GateConnectorCredentialSource ${String(unexpected)}`))
    }
  }
}

function mapGatewayState(
  state: GateConnectorGatewayState,
  connectorId: string,
): Result<GatewayState, ApiError> {
  switch (state) {
    case 'DISCONNECTED':
      return ok('disconnected')
    case 'AWAITING_HELLO':
      return ok('awaiting_hello')
    case 'IDENTIFYING':
      return ok('identifying')
    case 'RESUMING':
      return ok('resuming')
    case 'CONNECTED':
      return ok('connected')
    case 'RECONNECT_PENDING':
      return ok('reconnect_pending')
    case 'FAILED':
      return ok('failed')
    default: {
      const unexpected: '%future added value' = state
      return err(decodeError(`${connectorId}: unknown GateConnectorGatewayState ${String(unexpected)}`))
    }
  }
}

function mapDirectoryPhase(
  phase: GateConnectorDirectoryPhase,
  connectorId: string,
): Result<DirectoryState, ApiError> {
  switch (phase) {
    case 'NOT_STARTED':
      return ok('not_started')
    case 'REFRESHING':
      return ok('refreshing')
    case 'COMPLETE':
      return ok('complete')
    case 'PARTIAL':
      return ok('partial')
    default: {
      const unexpected: '%future added value' = phase
      return err(decodeError(`${connectorId}: unknown GateConnectorDirectoryPhase ${String(unexpected)}`))
    }
  }
}

function mapSlackAppKind(
  kind: GateConnectorSlackAppKind,
  connectorId: string,
): Result<SlackAppRow['kind'], ApiError> {
  switch (kind) {
    case 'SHARED':
      return ok('shared')
    case 'KEEPER':
      return ok('keeper')
    default: {
      const unexpected: '%future added value' = kind
      return err(decodeError(`${connectorId}: unknown GateConnectorSlackAppKind ${String(unexpected)}`))
    }
  }
}

function mapSlackAppPhase(
  phase: GateConnectorSlackAppPhase,
  connectorId: string,
): Result<SlackAppPhase, ApiError> {
  switch (phase) {
    case 'NOT_CONFIGURED':
      return ok('not_configured')
    case 'VERIFYING':
      return ok('verifying')
    case 'OPEN':
      return ok('open')
    case 'CLOSED':
      return ok('closed')
    case 'ROWS_REMAIN':
      return ok('rows_remain')
    case 'REFUSED':
      return ok('refused')
    default: {
      const unexpected: '%future added value' = phase
      return err(decodeError(`${connectorId}: unknown GateConnectorSlackAppPhase ${String(unexpected)}`))
    }
  }
}

function mapConfigState(
  configState: { readonly state: GateConnectorConfigPhase; readonly reason: string | null | undefined },
  connectorId: string,
): Result<ConnectorConfigState, ApiError> {
  switch (configState.state) {
    case 'ENABLED':
      return ok({ state: 'enabled' })
    case 'DISABLED':
      return ok({ state: 'disabled' })
    case 'INVALID': {
      const reason = asNonBlank(configState.reason)
      if (reason === null) {
        return err(decodeError(`${connectorId}: GateConnectorConfigState INVALID requires a reason`))
      }
      return ok({ state: 'invalid', reason })
    }
    default: {
      const unexpected: '%future added value' = configState.state
      return err(decodeError(`${connectorId}: unknown GateConnectorConfigPhase ${String(unexpected)}`))
    }
  }
}

function mapUnmentioned(
  unmentioned: GateConnectorUnmentioned,
  connectorId: string,
): Result<GateConnectorTarget['unmentioned'], ApiError> {
  switch (unmentioned) {
    case 'WAKE':
      return ok('wake')
    case 'PASSIVE':
      return ok('passive')
    case 'IGNORE':
      return ok('ignore')
    default: {
      const unexpected: '%future added value' = unmentioned
      return err(decodeError(`${connectorId}: unknown GateConnectorUnmentioned ${String(unexpected)}`))
    }
  }
}

function mapTargetKind(
  kind: GateConnectorTargetKind,
  connectorId: string,
): Result<'channel' | 'server' | 'direct_messages', ApiError> {
  switch (kind) {
    case 'CHANNEL':
      return ok('channel')
    case 'SERVER':
      return ok('server')
    case 'DIRECT_MESSAGES':
      return ok('direct_messages')
    default: {
      const unexpected: '%future added value' = kind
      return err(decodeError(`${connectorId}: unknown GateConnectorTargetKind ${String(unexpected)}`))
    }
  }
}

function mapImessagePollState(
  state: GateConnectorImessagePollState,
  connectorId: string,
): Result<IMessageStatus['poll_state'], ApiError> {
  switch (state) {
    case 'NOT_STARTED':
      return ok('not_started')
    case 'POLLING':
      return ok('polling')
    case 'DEGRADED':
      return ok('degraded')
    default: {
      const unexpected: '%future added value' = state
      return err(decodeError(`${connectorId}: unknown GateConnectorImessagePollState ${String(unexpected)}`))
    }
  }
}

function mapImessageReplyMode(
  mode: GateConnectorImessageReplyMode,
  connectorId: string,
): Result<IMessageStatus['reply_mode'], ApiError> {
  switch (mode) {
    case 'SELF_CHAT':
      return ok('self-chat')
    case 'SOURCE_CHAT':
      return ok('source-chat')
    default: {
      const unexpected: '%future added value' = mode
      return err(decodeError(`${connectorId}: unknown GateConnectorImessageReplyMode ${String(unexpected)}`))
    }
  }
}

type RelayConnectorPayload = GateConnectorsReadQuery$data['gateConnectors'][number]

function decodeDirectMessages(
  dm: NonNullable<RelayConnectorPayload['directMessages']>,
  connectorId: string,
): Result<GateConnectorDirectMessages, ApiError> {
  const workspaceId = asNullableNonBlank(dm.workspaceId, `${connectorId}.directMessages.workspaceId`)
  if (!workspaceId.ok) return workspaceId

  switch (dm.rows.__typename) {
    case 'GateConnectorDirectMessagesRead': {
      const rows: GateConnectorDirectMessagesRow[] = []
      for (const row of dm.rows.rows) {
        const team_id = asNonBlank(row.teamId)
        const keeper_name = asNonBlank(row.keeperName)
        if (team_id === null || keeper_name === null) {
          return err(decodeError(`${connectorId}: directMessages row has blank teamId or keeperName`))
        }
        rows.push({ team_id, keeper_name })
      }
      return ok({
        workspaceId: workspaceId.value,
        rows: { kind: 'read', rows },
      })
    }
    case 'GateConnectorDirectMessagesUnreadable': {
      const reason = asNonBlank(dm.rows.reason)
      if (reason === null) {
        return err(decodeError(`${connectorId}: GateConnectorDirectMessagesUnreadable requires a reason`))
      }
      return ok({
        workspaceId: workspaceId.value,
        rows: { kind: 'unreadable', error: reason },
      })
    }
    default: {
      const unexpected: '%other' = dm.rows.__typename
      return err(decodeError(`${connectorId}: unknown GateConnectorDirectMessagesRows ${String(unexpected)}`))
    }
  }
}

function decodeGateway(
  gateway: NonNullable<RelayConnectorPayload['gateway']>,
  configState: ConnectorConfigState,
  connectorId: string,
): Result<GateConnectorGateway, ApiError> {
  const state = mapGatewayState(gateway.state, connectorId)
  if (!state.ok) return state
  const triggerPolicy = asNonBlank(gateway.triggerPolicy)
  if (triggerPolicy === null) {
    return err(decodeError(`${connectorId}: gateway.triggerPolicy must be non-blank`))
  }

  let directory: ServerDirectory | null = null
  if (gateway.directory != null) {
    const dirPhase = mapDirectoryPhase(gateway.directory.phase, connectorId)
    if (!dirPhase.ok) return dirPhase
    const guildCount = asNonNegativeInt(gateway.directory.guildCount, `${connectorId}.directory.guildCount`)
    if (!guildCount.ok) return guildCount
    directory = {
      bot_user_name: gateway.directory.botUserName ?? '',
      guild_count: guildCount.value,
      directory_state: dirPhase.value,
      directory_authentication_failed: [...gateway.directory.authenticationFailed],
      directory_permission_denied: [...gateway.directory.permissionDenied],
      directory_errors: [...gateway.directory.errors],
    }
  }

  let slackApps: SlackAppsStatus | null = null
  if (gateway.slackApps != null) {
    const apps: SlackAppRow[] = []
    for (const app of gateway.slackApps.apps) {
      const kind = mapSlackAppKind(app.kind, connectorId)
      if (!kind.ok) return kind
      const phase = mapSlackAppPhase(app.phase, connectorId)
      if (!phase.ok) return phase
      const appGatewayState = mapGatewayState(app.gatewayState, connectorId)
      if (!appGatewayState.ok) return appGatewayState
      const keeper_name = asNullableNonBlank(app.keeperName, `${connectorId}.slackApps.keeperName`)
      if (!keeper_name.ok) return keeper_name
      const bot_user_id = asNullableNonBlank(app.botUserId, `${connectorId}.slackApps.botUserId`)
      if (!bot_user_id.ok) return bot_user_id
      const workspace_id = asNullableNonBlank(app.workspaceId, `${connectorId}.slackApps.workspaceId`)
      if (!workspace_id.ok) return workspace_id
      const error = asNullableNonBlank(app.error, `${connectorId}.slackApps.error`)
      if (!error.ok) return error
      const remaining_channels = asNonBlankList(
        app.remainingChannels,
        `${connectorId}.slackApps.remainingChannels`,
      )
      if (!remaining_channels.ok) return remaining_channels
      const remaining_direct_messages = asNonBlankList(
        app.remainingDirectMessages,
        `${connectorId}.slackApps.remainingDirectMessages`,
      )
      if (!remaining_direct_messages.ok) return remaining_direct_messages
      const granted_scopes =
        app.grantedScopes == null
          ? ok(null)
          : asNonBlankList(app.grantedScopes, `${connectorId}.slackApps.grantedScopes`)
      if (!granted_scopes.ok) return granted_scopes
      apps.push({
        kind: kind.value,
        keeper_name: keeper_name.value,
        phase: phase.value,
        connected: app.connected,
        gateway_state: appGatewayState.value,
        bot_user_id: bot_user_id.value,
        // Names are only text to show; a blank one falls back to the id in slack-app-meta.
        bot_name: app.botName ?? null,
        workspace_id: workspace_id.value,
        workspace_name: app.workspaceName ?? null,
        error: error.value,
        remaining_channels: [...remaining_channels.value],
        remaining_direct_messages: [...remaining_direct_messages.value],
        granted_scopes: granted_scopes.value === null ? null : [...granted_scopes.value],
      })
    }
    const stray_files = asNonBlankList(gateway.slackApps.strayFiles, `${connectorId}.slackApps.strayFiles`)
    if (!stray_files.ok) return stray_files
    const folder_error = asNullableNonBlank(gateway.slackApps.folderError, `${connectorId}.slackApps.folderError`)
    if (!folder_error.ok) return folder_error
    slackApps = {
      apps,
      stray_files: [...stray_files.value],
      folder_error: folder_error.value,
    }
  }

  return ok({
    enabled: gateway.enabled,
    config_state: configState,
    gateway_state: state.value,
    bot_token_present: gateway.botTokenPresent,
    ...(gateway.appTokenPresent != null ? { app_token_present: gateway.appTokenPresent } : {}),
    trigger_policy: triggerPolicy,
    last_ready_at: gateway.lastReadyAt ?? '',
    directory,
    slackApps,
  })
}

function decodeBindingShape(
  shape: GateConnectorBindingShape,
  connectorId: string,
): Result<'channel_only' | 'stanced_targets' | 'channel_and_direct_messages', ApiError> {
  switch (shape) {
    case 'CHANNEL_ONLY':
      return ok('channel_only')
    case 'STANCED_TARGETS':
      return ok('stanced_targets')
    case 'CHANNEL_AND_DIRECT_MESSAGES':
      return ok('channel_and_direct_messages')
    default: {
      const unexpected: '%future added value' = shape
      return err(decodeError(`${connectorId}: unknown GateConnectorBindingShape ${String(unexpected)}`))
    }
  }
}

export function decodeRelayGateConnectors(
  payload: GateConnectorsReadQuery$data['gateConnectors'],
): Result<readonly GateConnectorRow[], ApiError> {
  if (!Array.isArray(payload)) {
    return err(decodeError('gateConnectors response must be an array'))
  }
  const rows: GateConnectorRow[] = []
  for (const raw of payload) {
    if (!raw || typeof raw !== 'object') {
      return err(decodeError('GateConnector row must be an object'))
    }
    const connector_id = asNonBlank(raw.connectorId)
    const display_name = asNonBlank(raw.displayName)
    if (connector_id === null || display_name === null) {
      return err(decodeError('GateConnector row is missing connectorId or displayName'))
    }
    const status = mapConnectionStatus(raw.connection, connector_id)
    if (!status.ok) return status

    if (!raw.configState) return err(decodeError(`${connector_id}: missing GateConnectorConfigState`))
    const configState = mapConfigState(raw.configState, connector_id)
    if (!configState.ok) return configState
    const shape = decodeBindingShape(raw.bindingShape, connector_id)
    if (!shape.ok) return shape

    let credential_source: ConnectorCredentialSource | undefined
    if (raw.credentialSource != null) {
      const mapped = mapCredentialSource(raw.credentialSource, connector_id)
      if (!mapped.ok) return mapped
      credential_source = mapped.value
    }

    let directMessages: GateConnectorDirectMessages | null = null
    if (shape.value === 'channel_and_direct_messages') {
      if (raw.directMessages == null) {
        return err(decodeError(`${connector_id}: CHANNEL_AND_DIRECT_MESSAGES requires directMessages`))
      }
      const mappedDm = decodeDirectMessages(raw.directMessages, connector_id)
      if (!mappedDm.ok) return mappedDm
      directMessages = mappedDm.value
    } else if (raw.directMessages != null) {
      return err(decodeError(`${connector_id}: unexpected directMessages for bindingShape ${raw.bindingShape}`))
    }

    let binding_store_read_ok: boolean
    let bindings: GateConnectorBindings
    let targets: readonly GateConnectorTarget[] | null

    switch (raw.bindings.__typename) {
      case 'GateConnectorBindingsUnreadable': {
        const reason = asNonBlank(raw.bindings.reason)
        if (reason === null) {
          return err(decodeError(`${connector_id}: GateConnectorBindingsUnreadable requires a reason`))
        }
        binding_store_read_ok = false
        bindings = { kind: 'unreadable', error: reason }
        targets = shape.value === 'stanced_targets' ? [] : null
        break
      }
      case 'GateConnectorBindingsRead': {
        binding_store_read_ok = true
        const channelRows: GateConnectorBinding[] = []
        const stancedRows: GateConnectorTarget[] = []
        for (const t of raw.bindings.targets) {
          const targetKind = mapTargetKind(t.kind, connector_id)
          if (!targetKind.ok) return targetKind
          const target_id = asNonBlank(t.targetId)
          const keeper_name = asNonBlank(t.keeperName)
          if (target_id === null || keeper_name === null) {
            return err(decodeError(`${connector_id}: binding target has blank id or keeperName`))
          }

          if (shape.value === 'stanced_targets') {
            if (targetKind.value === 'direct_messages') {
              return err(decodeError(`${connector_id}: STANCED_TARGETS cannot contain DIRECT_MESSAGES`))
            }
            if (t.stance == null) {
              return err(decodeError(`${connector_id}: STANCED_TARGETS row ${target_id} is missing stance`))
            }
            const unmentioned = mapUnmentioned(t.stance.unmentioned, connector_id)
            if (!unmentioned.ok) return unmentioned
            const trigger = asNullableNonBlank(t.stance.trigger, `${connectorIdOr(connector_id)}.stance.trigger`)
            if (!trigger.ok) return trigger
            stancedRows.push({
              target_kind: targetKind.value,
              target_id,
              keeper_name,
              trigger: trigger.value,
              unmentioned: unmentioned.value,
            })
            if (targetKind.value === 'channel') {
              channelRows.push({ channel_id: target_id, keeper_name })
            }
          } else if (shape.value === 'channel_and_direct_messages') {
            if (targetKind.value === 'server') {
              return err(decodeError(`${connector_id}: CHANNEL_AND_DIRECT_MESSAGES cannot contain SERVER target`))
            }
            if (targetKind.value === 'channel') {
              channelRows.push({ channel_id: target_id, keeper_name })
            }
          } else {
            if (targetKind.value !== 'channel') {
              return err(decodeError(`${connector_id}: CHANNEL_ONLY cannot contain ${t.kind} target`))
            }
            channelRows.push({ channel_id: target_id, keeper_name })
          }
        }
        bindings = { kind: 'read', rows: channelRows }
        targets = shape.value === 'stanced_targets' ? stancedRows : null
        break
      }
      default: {
        const unexpected: '%other' = raw.bindings.__typename
        return err(decodeError(`${connector_id}: unknown GateConnectorBindings ${String(unexpected)}`))
      }
    }

    let gateway: GateConnectorGateway | null = null
    if (raw.gateway != null) {
      const mappedGateway = decodeGateway(raw.gateway, configState.value, connector_id)
      if (!mappedGateway.ok) return mappedGateway
      gateway = mappedGateway.value
    }

    let imessage_config: ImessageConfig | undefined
    if (raw.imessageConfig != null) {
      if (typeof raw.imessageConfig.pollIntervalSec !== 'number' || !Number.isFinite(raw.imessageConfig.pollIntervalSec)) {
        return err(decodeError(`${connector_id}: imessageConfig.pollIntervalSec must be finite`))
      }
      imessage_config = {
        reply_mode: raw.imessageConfig.replyMode,
        poll_interval_sec: raw.imessageConfig.pollIntervalSec,
        chat_db_path: raw.imessageConfig.chatDbPath,
        self_chat_guid: raw.imessageConfig.selfChatGuid,
        self_chat_guid_configured: raw.imessageConfig.selfChatGuidConfigured,
        cursor_path: raw.imessageConfig.cursorPath,
      }
    }

    let imessage: IMessageStatus | null = null
    if (raw.imessage != null) {
      const poll_state = mapImessagePollState(raw.imessage.pollState, connector_id)
      if (!poll_state.ok) return poll_state
      const reply_mode = mapImessageReplyMode(raw.imessage.replyMode, connector_id)
      if (!reply_mode.ok) return reply_mode
      const cursor_rowid = asNonNegativeInt(raw.imessage.cursorRowid, `${connector_id}.imessage.cursorRowid`)
      if (!cursor_rowid.ok) return cursor_rowid
      imessage = {
        poll_state: poll_state.value,
        reply_mode: reply_mode.value,
        self_chat_guid: raw.imessage.selfChatGuid,
        cursor_rowid: cursor_rowid.value,
        chat_db_readable: raw.imessage.chatDbReadable,
      }
    }

    const bot_token_present = raw.botTokenPresent ?? gateway?.bot_token_present ?? undefined

    rows.push({
      connector_id,
      display_name,
      channel: raw.channel,
      status: status.value,
      connected: raw.connected,
      error: raw.error ?? '',
      binding_store_read_ok,
      enabled: raw.enabled,
      config_state: configState.value,
      ...(bot_token_present !== undefined ? { bot_token_present } : {}),
      ...(credential_source !== undefined ? { credential_source } : {}),
      ...(imessage_config !== undefined ? { imessage_config } : {}),
      bindings,
      targets,
      directMessages,
      gateway,
      imessage,
    })
  }
  return ok(rows)
}

function connectorIdOr(id: string): string {
  return id
}

export async function fetchGateConnectorsGql(
  options: FetchRelayQueryOptions = {},
): Promise<Result<readonly GateConnectorRow[], ApiError>> {
  const res = await fetchRelaySnapshot<GateConnectorsReadQuery>(
    gateConnectorsReadQuery,
    {},
    options,
  )
  if (!res.ok) return res
  return decodeRelayGateConnectors(res.value.gateConnectors)
}

export async function fetchGateConnectorsResponseGql(
  options: FetchRelayQueryOptions = {},
): Promise<Result<GateConnectorsResponse, ApiError>> {
  const res = await fetchGateConnectorsGql(options)
  return res.ok ? ok({ connectors: res.value }) : res
}

function toGraphqlNameScope(scope: GateConnectorNameScopeWire): GateConnectorNameScope {
  switch (scope) {
    case 'channel':
      return 'CHANNEL'
    case 'server':
      return 'SERVER'
    case 'person':
      return 'PERSON'
  }
}

function fromGraphqlNameScope(scope: GateConnectorNameScope): Result<GateConnectorNameScopeWire, ApiError> {
  switch (scope) {
    case 'CHANNEL':
      return ok('channel')
    case 'SERVER':
      return ok('server')
    case 'PERSON':
      return ok('person')
    default: {
      const unexpected: '%future added value' = scope
      return err(decodeError(`unknown GateConnectorNameScope ${String(unexpected)}`))
    }
  }
}

export function decodeRelayGateConnectorNamesPage(
  page: GateConnectorNamesReadQuery$data['gateConnectorNames'] | null | undefined,
  expected: {
    readonly connectorId: string
    readonly scope: GateConnectorNameScopeWire
    readonly afterId: string | null
    readonly previousMappings?: readonly GateConnectorNameMapping[]
  },
): Result<GateConnectorNamesPage, ApiError> {
  if (!page || typeof page !== 'object') {
    return err(decodeError('서버가 대상 목록 응답을 반환하지 않았습니다.'))
  }
  const connectorId = asNonBlank(page.connectorId)
  const decodedScope = fromGraphqlNameScope(page.scope)
  if (!decodedScope.ok) return decodedScope
  const afterId = asNullableNonBlank(page.afterId, 'gateConnectorNames.afterId')
  if (!afterId.ok) return afterId
  const nextAfterId = asNullableNonBlank(page.nextAfterId, 'gateConnectorNames.nextAfterId')
  if (!nextAfterId.ok) return nextAfterId
  const total = asNonNegativeInt(page.total, 'gateConnectorNames.total')
  if (!total.ok) return total

  const expectedConnector = expected.connectorId.trim().toLowerCase()
  if (
    connectorId === null
    || connectorId.toLowerCase() !== expectedConnector
    || decodedScope.value !== expected.scope
    || afterId.value !== expected.afterId
  ) {
    return err(decodeError('서버가 요청한 범위의 대상 목록을 반환하지 않았습니다.'))
  }

  const mappings: GateConnectorNameMapping[] = []
  let lastId = expected.afterId
  for (const item of page.mappings) {
    const id = asNonBlank(item.mappingId)
    const name = asNonBlank(item.name)
    if (id === null || name === null) {
      return err(decodeError('대상 목록 항목의 ID 또는 이름이 비어 있습니다.'))
    }
    if (lastId !== null && id <= lastId) {
      return err(decodeError('대상 목록의 ID 순서가 올바르지 않습니다.'))
    }
    lastId = id
    mappings.push({ id, name })
  }

  const next = page.hasMore ? nextAfterId.value : null
  if (page.hasMore && (next === null || next !== mappings.at(-1)?.id)) {
    return err(decodeError('대상 목록의 다음 페이지를 확인할 수 없습니다.'))
  }

  return ok({
    mappings: [...(expected.previousMappings ?? []), ...mappings],
    next,
    total: total.value,
  })
}

export async function fetchGateConnectorNamesPageGql(
  params: {
    readonly connectorId: string
    readonly scope: GateConnectorNameScopeWire
    readonly afterId: string | null
    readonly limit?: number
    readonly previousMappings?: readonly GateConnectorNameMapping[]
  },
  options: FetchRelayQueryOptions = {},
): Promise<Result<GateConnectorNamesPage, ApiError>> {
  const variables: {
    readonly connector: string
    readonly scope: GateConnectorNameScope
    readonly afterId?: string | null
    readonly limit?: number | null
  } = {
    connector: params.connectorId,
    scope: toGraphqlNameScope(params.scope),
    ...(params.afterId !== null ? { afterId: params.afterId } : {}),
    ...(params.limit !== undefined ? { limit: params.limit } : {}),
  }
  const res = await fetchRelaySnapshot<GateConnectorNamesReadQuery>(
    gateConnectorNamesReadQuery,
    variables,
    options,
  )
  if (!res.ok) return res
  return decodeRelayGateConnectorNamesPage(res.value.gateConnectorNames, {
    connectorId: params.connectorId,
    scope: params.scope,
    afterId: params.afterId,
    previousMappings: params.previousMappings,
  })
}
