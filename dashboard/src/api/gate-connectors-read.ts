/**
 * Shared Relay GraphQL readers for `Query.gateConnectors`,
 * `Query.gateConnectorNames` and `Query.gateSlackAppChannels`.
 *
 * Settings -> Connectors reads the first two through `connectors-shared.ts`,
 * and the Patchbay Rack the last through `patchbay-slack-channels.ts`. Every
 * enum and union is decoded exhaustively, no bare `id` is selected on a
 * non-`Node` object, and the cursor of each page is checked.
 */

import { graphql } from 'relay-runtime'
import type {
  GateConnectorBindingShape,
  GateConnectorConfigPhase,
  GateConnectorCredentialSource,
  GateConnectorDirectoryPhase,
  GateConnectorGatewayState,
  GateConnectorImessagePollState,
  GateConnectorImessageReplyMode,
  GateConnectorImessageSelfChatState,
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
import type { GateSlackAppChannelsReadQuery } from '../__generated__/GateSlackAppChannelsReadQuery.graphql'
import {
  fetchRelaySnapshot,
  type FetchRelayQueryOptions,
} from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { decodeChannelConnection } from './schemas/gate-connectors'
import type {
  ConnectorConfigState,
  ConnectorCredentialSource,
  DirectoryState,
  GateConnectorBinding,
  GateConnectorBindings,
  GateConnectorGateway,
  GateConnectorRow,
  GateConnectorTarget,
  GatewayState,
  IMessageSelfChat,
  IMessageStatus,
  ImessageConfig,
  ServerDirectory,
  SlackAppPhase,
  SlackAppRow,
  SlackAppsStatus,
} from './schemas/gate-connectors'
import { asNonEmptyString } from '../lib/json-coerce'
import { decodeFailed } from '../core/transport'

export const gateConnectorsReadQuery = graphql`
  query GateConnectorsReadQuery {
    gateConnectors {
      connectorId
      displayName
      channel
      connection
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
      gateway {
        enabled
        state
        botTokenPresent
        triggerPolicy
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
            keeperName
            phase
            connected
            gatewayState
            botUserId
            botName
            workspaceId
            workspaceName
            error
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
        selfChat {
          state
          reason
        }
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

export const gateSlackAppChannelsReadQuery = graphql`
  query GateSlackAppChannelsReadQuery($keeper: String!) {
    gateSlackAppChannels(keeper: $keeper) {
      mappingId: id
      name
    }
  }
`

export type GateConnectorNameScopeWire = 'channel' | 'server' | 'person'

export interface GateConnectorNameMapping {
  readonly id: string
  readonly name: string
}

export interface GateConnectorNamesPage {
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly next: string | null
  readonly total: number
}

// Channel_gate_discord_binding.canonical_string rejects OCaml String.trim
// padding. Other whitespace (including NBSP) is part of the stored key and
// must survive the round trip to unbind, even for a non-snowflake target.
function storedDiscordField(value: unknown): string | null {
  return typeof value === 'string' && value !== '' && !/^[ \t\n\f\r]|[ \t\n\f\r]$/.test(value)
    ? value
    : null
}

function asNullableNonBlank(value: string | null | undefined, label: string): Result<string | null, ApiError> {
  if (value == null) return ok(null)
  const trimmed = asNonEmptyString(value)
  if (trimmed === null) return err(decodeFailed(`${label} must be a non-blank string or null`))
  return ok(trimmed)
}

function asNonBlankList(values: readonly string[] | null | undefined, label: string): Result<readonly string[], ApiError> {
  if (!Array.isArray(values)) return err(decodeFailed(`${label} must be an array`))
  const out: string[] = []
  for (const item of values) {
    const trimmed = asNonEmptyString(item)
    if (trimmed === null) return err(decodeFailed(`${label} contains a blank entry`))
    out.push(trimmed)
  }
  return ok(out)
}

function asNonNegativeInt(value: unknown, label: string): Result<number, ApiError> {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    return err(decodeFailed(`${label} must be a non-negative integer`))
  }
  return ok(value)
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorCredentialSource ${String(unexpected)}`))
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorGatewayState ${String(unexpected)}`))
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorDirectoryPhase ${String(unexpected)}`))
    }
  }
}

function mapSlackAppPhase(
  phase: GateConnectorSlackAppPhase,
  connectorId: string,
): Result<SlackAppPhase, ApiError> {
  switch (phase) {
    case 'VERIFYING':
      return ok('verifying')
    case 'OPEN':
      return ok('open')
    case 'CLOSED':
      return ok('closed')
    case 'REFUSED':
      return ok('refused')
    default: {
      const unexpected: '%future added value' = phase
      return err(decodeFailed(`${connectorId}: unknown GateConnectorSlackAppPhase ${String(unexpected)}`))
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
      const reason = asNonEmptyString(configState.reason)
      if (reason === null) {
        return err(decodeFailed(`${connectorId}: GateConnectorConfigState INVALID requires a reason`))
      }
      return ok({ state: 'invalid', reason })
    }
    default: {
      const unexpected: '%future added value' = configState.state
      return err(decodeFailed(`${connectorId}: unknown GateConnectorConfigPhase ${String(unexpected)}`))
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorUnmentioned ${String(unexpected)}`))
    }
  }
}

function mapTargetKind(
  kind: GateConnectorTargetKind,
  connectorId: string,
): Result<GateConnectorTarget['target_kind'], ApiError> {
  switch (kind) {
    case 'CHANNEL':
      return ok('channel')
    case 'SERVER':
      return ok('server')
    default: {
      const unexpected: '%future added value' = kind
      return err(decodeFailed(`${connectorId}: unknown GateConnectorTargetKind ${String(unexpected)}`))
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorImessagePollState ${String(unexpected)}`))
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
      return err(decodeFailed(`${connectorId}: unknown GateConnectorImessageReplyMode ${String(unexpected)}`))
    }
  }
}

function mapImessageSelfChat(
  selfChat: { readonly state: GateConnectorImessageSelfChatState; readonly reason: string | null | undefined },
  connectorId: string,
): Result<IMessageSelfChat, ApiError> {
  switch (selfChat.state) {
    case 'NOT_LOOKED_UP':
      return ok({ state: 'not_looked_up' })
    case 'KNOWN':
      return ok({ state: 'known' })
    case 'ABSENT':
      return ok({ state: 'absent' })
    case 'UNREADABLE': {
      const reason = asNonEmptyString(selfChat.reason)
      if (reason === null) {
        return err(decodeFailed(`${connectorId}: GateConnectorImessageSelfChat UNREADABLE requires a reason`))
      }
      return ok({ state: 'unreadable', reason })
    }
    default: {
      const unexpected: '%future added value' = selfChat.state
      return err(decodeFailed(`${connectorId}: unknown GateConnectorImessageSelfChatState ${String(unexpected)}`))
    }
  }
}

type RelayConnectorPayload = GateConnectorsReadQuery$data['gateConnectors'][number]

function decodeGateway(
  gateway: NonNullable<RelayConnectorPayload['gateway']>,
  configState: ConnectorConfigState,
  connectorId: string,
): Result<GateConnectorGateway, ApiError> {
  const state = mapGatewayState(gateway.state, connectorId)
  if (!state.ok) return state
  // The gateway matches the stored user_only suffix verbatim.
  const triggerPolicy = gateway.triggerPolicy
  if (asNonEmptyString(triggerPolicy) === null) {
    return err(decodeFailed(`${connectorId}: gateway.triggerPolicy must be non-blank`))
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
      const phase = mapSlackAppPhase(app.phase, connectorId)
      if (!phase.ok) return phase
      const appGatewayState = mapGatewayState(app.gatewayState, connectorId)
      if (!appGatewayState.ok) return appGatewayState
      const keeper_name = asNonEmptyString(app.keeperName)
      if (keeper_name === null) return err(decodeFailed(`${connectorId}: slackApps row has a blank keeperName`))
      const bot_user_id = asNullableNonBlank(app.botUserId, `${connectorId}.slackApps.botUserId`)
      if (!bot_user_id.ok) return bot_user_id
      const workspace_id = asNullableNonBlank(app.workspaceId, `${connectorId}.slackApps.workspaceId`)
      if (!workspace_id.ok) return workspace_id
      const error = asNullableNonBlank(app.error, `${connectorId}.slackApps.error`)
      if (!error.ok) return error
      const granted_scopes =
        app.grantedScopes == null
          ? ok(null)
          : asNonBlankList(app.grantedScopes, `${connectorId}.slackApps.grantedScopes`)
      if (!granted_scopes.ok) return granted_scopes
      apps.push({
        keeper_name,
        phase: phase.value,
        connected: app.connected,
        gateway_state: appGatewayState.value,
        bot_user_id: bot_user_id.value,
        // Names are only text to show; a blank one falls back to the id in slack-app-meta.
        bot_name: app.botName ?? null,
        workspace_id: workspace_id.value,
        workspace_name: app.workspaceName ?? null,
        error: error.value,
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
    bot_token_present: gateway.botTokenPresent ?? null,
    trigger_policy: triggerPolicy,
    directory,
    slackApps,
  })
}

function decodeBindingShape(
  shape: GateConnectorBindingShape,
  connectorId: string,
): Result<'channel_only' | 'stanced_targets', ApiError> {
  switch (shape) {
    case 'CHANNEL_ONLY':
      return ok('channel_only')
    case 'STANCED_TARGETS':
      return ok('stanced_targets')
    default: {
      const unexpected: '%future added value' = shape
      return err(decodeFailed(`${connectorId}: unknown GateConnectorBindingShape ${String(unexpected)}`))
    }
  }
}

interface DecodedBindings {
  readonly bindings: GateConnectorBindings | null
  readonly targets: readonly GateConnectorTarget[] | null
}

/**
 * A connector that keeps binding rows names them and their shape; one that
 * keeps none (Slack: each Keeper answers through its own app) names neither.
 */
function decodeBindings(
  rawBindings: RelayConnectorPayload['bindings'],
  rawShape: RelayConnectorPayload['bindingShape'],
  connectorId: string,
): Result<DecodedBindings, ApiError> {
  if (rawBindings == null && rawShape == null) return ok({ bindings: null, targets: null })
  if (rawBindings == null || rawShape == null) {
    return err(decodeFailed(`${connectorId}: bindings and bindingShape must be both present or both null`))
  }
  const shape = decodeBindingShape(rawShape, connectorId)
  if (!shape.ok) return shape

  switch (rawBindings.__typename) {
    case 'GateConnectorBindingsUnreadable': {
      const reason = asNonEmptyString(rawBindings.reason)
      if (reason === null) {
        return err(decodeFailed(`${connectorId}: GateConnectorBindingsUnreadable requires a reason`))
      }
      return ok({
        bindings: { kind: 'unreadable', error: reason },
        targets: shape.value === 'stanced_targets' ? [] : null,
      })
    }
    case 'GateConnectorBindingsRead': {
      const channelRows: GateConnectorBinding[] = []
      const stancedRows: GateConnectorTarget[] = []
      const bindingField = shape.value === 'stanced_targets' ? storedDiscordField : asNonEmptyString
      for (const t of rawBindings.targets) {
        const targetKind = mapTargetKind(t.kind, connectorId)
        if (!targetKind.ok) return targetKind
        const target_id = bindingField(t.targetId)
        const keeper_name = bindingField(t.keeperName)
        if (target_id === null || keeper_name === null) {
          return err(decodeFailed(`${connectorId}: binding target has invalid id or keeperName`))
        }

        if (shape.value === 'stanced_targets') {
          if (t.stance == null) {
            return err(decodeFailed(`${connectorId}: STANCED_TARGETS row ${target_id} is missing stance`))
          }
          const unmentioned = mapUnmentioned(t.stance.unmentioned, connectorId)
          if (!unmentioned.ok) return unmentioned
          const trigger = t.stance.trigger ?? null
          if (trigger !== null && storedDiscordField(trigger) === null) {
            return err(decodeFailed(`${connectorId}: invalid stored stance trigger`))
          }
          stancedRows.push({
            target_kind: targetKind.value,
            target_id,
            keeper_name,
            trigger,
            unmentioned: unmentioned.value,
          })
          if (targetKind.value === 'channel') {
            channelRows.push({ channel_id: target_id, keeper_name })
          }
        } else {
          if (targetKind.value !== 'channel') {
            return err(decodeFailed(`${connectorId}: CHANNEL_ONLY cannot contain ${t.kind} target`))
          }
          channelRows.push({ channel_id: target_id, keeper_name })
        }
      }
      return ok({
        bindings: { kind: 'read', rows: channelRows },
        targets: shape.value === 'stanced_targets' ? stancedRows : null,
      })
    }
    default: {
      const unexpected: '%other' = rawBindings.__typename
      return err(decodeFailed(`${connectorId}: unknown GateConnectorBindings ${String(unexpected)}`))
    }
  }
}

export function decodeRelayGateConnectors(
  payload: GateConnectorsReadQuery$data['gateConnectors'],
): Result<readonly GateConnectorRow[], ApiError> {
  if (!Array.isArray(payload)) {
    return err(decodeFailed('gateConnectors response must be an array'))
  }
  const rows: GateConnectorRow[] = []
  for (const raw of payload) {
    if (!raw || typeof raw !== 'object') {
      return err(decodeFailed('GateConnector row must be an object'))
    }
    const connector_id = asNonEmptyString(raw.connectorId)
    const display_name = asNonEmptyString(raw.displayName)
    if (connector_id === null || display_name === null) {
      return err(decodeFailed('GateConnector row is missing connectorId or displayName'))
    }
    const status = decodeChannelConnection(raw.connection, connector_id)
    if (!status.ok) return err(decodeFailed(status.error))

    if (!raw.configState) return err(decodeFailed(`${connector_id}: missing GateConnectorConfigState`))
    const configState = mapConfigState(raw.configState, connector_id)
    if (!configState.ok) return configState
    let credential_source: ConnectorCredentialSource | undefined
    if (raw.credentialSource != null) {
      const mapped = mapCredentialSource(raw.credentialSource, connector_id)
      if (!mapped.ok) return mapped
      credential_source = mapped.value
    }

    const decodedBindings = decodeBindings(raw.bindings, raw.bindingShape, connector_id)
    if (!decodedBindings.ok) return decodedBindings
    const { bindings, targets } = decodedBindings.value

    let gateway: GateConnectorGateway | null = null
    if (raw.gateway != null) {
      const mappedGateway = decodeGateway(raw.gateway, configState.value, connector_id)
      if (!mappedGateway.ok) return mappedGateway
      gateway = mappedGateway.value
    }

    let imessage_config: ImessageConfig | undefined
    if (raw.imessageConfig != null) {
      imessage_config = {
        reply_mode: raw.imessageConfig.replyMode,
        poll_interval_sec: raw.imessageConfig.pollIntervalSec ?? null,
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
      const self_chat = mapImessageSelfChat(raw.imessage.selfChat, connector_id)
      if (!self_chat.ok) return self_chat
      const cursor_rowid = asNonNegativeInt(raw.imessage.cursorRowid, `${connector_id}.imessage.cursorRowid`)
      if (!cursor_rowid.ok) return cursor_rowid
      imessage = {
        poll_state: poll_state.value,
        reply_mode: reply_mode.value,
        self_chat: self_chat.value,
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
      error: raw.error ?? '',
      enabled: raw.enabled,
      config_state: configState.value,
      ...(bot_token_present !== undefined ? { bot_token_present } : {}),
      ...(credential_source !== undefined ? { credential_source } : {}),
      ...(imessage_config !== undefined ? { imessage_config } : {}),
      bindings,
      targets,
      gateway,
      imessage,
    })
  }
  return ok(rows)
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
      return err(decodeFailed(`unknown GateConnectorNameScope ${String(unexpected)}`))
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
    return err(decodeFailed('서버가 대상 목록 응답을 반환하지 않았습니다.'))
  }
  const connectorId = asNonEmptyString(page.connectorId)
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
    return err(decodeFailed('서버가 요청한 범위의 대상 목록을 반환하지 않았습니다.'))
  }

  const mappings: GateConnectorNameMapping[] = []
  let lastId = expected.afterId
  for (const item of page.mappings) {
    const id = asNonEmptyString(item.mappingId)
    const name = asNonEmptyString(item.name)
    if (id === null || name === null) {
      return err(decodeFailed('대상 목록 항목의 ID 또는 이름이 비어 있습니다.'))
    }
    if (lastId !== null && id <= lastId) {
      return err(decodeFailed('대상 목록의 ID 순서가 올바르지 않습니다.'))
    }
    lastId = id
    mappings.push({ id, name })
  }

  const next = page.hasMore ? nextAfterId.value : null
  if (page.hasMore && (next === null || next !== mappings.at(-1)?.id)) {
    return err(decodeFailed('대상 목록의 다음 페이지를 확인할 수 없습니다.'))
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

/** The channels the Keeper's own Slack app is in. The server answers the operator only. */
export async function fetchSlackAppChannelsGql(
  keeper: string,
  options: FetchRelayQueryOptions = {},
): Promise<Result<readonly GateConnectorNameMapping[], ApiError>> {
  const res = await fetchRelaySnapshot<GateSlackAppChannelsReadQuery>(
    gateSlackAppChannelsReadQuery,
    { keeper },
    options,
  )
  if (!res.ok) return res
  const channels: GateConnectorNameMapping[] = []
  for (const item of res.value.gateSlackAppChannels) {
    const id = asNonEmptyString(item.mappingId)
    const name = asNonEmptyString(item.name)
    if (id === null || name === null) return err(decodeFailed('채널 목록 항목의 ID 또는 이름이 비어 있습니다.'))
    channels.push({ id, name })
  }
  return ok(channels)
}
