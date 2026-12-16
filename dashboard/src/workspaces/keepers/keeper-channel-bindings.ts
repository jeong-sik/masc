/**
 * Which channels each Keeper is bound through (`Query.gateConnectors`).
 *
 * A channel connector (Discord, iMessage, Slack, Telegram) routes a channel, a whole server or a workspace's
 * direct messages to one Keeper. The Tools tab lists those bindings by connector. The roster and the header show
 * a mark per connector on the Keeper it leads to, so this turns the same list around: one read of every
 * connector, grouped by Keeper. Nothing is stored for it, and no channel id is asked for.
 *
 * The read is taken when the workspace opens and after the server announces a connector change
 * (`gate_connector_changed`). A refresh that fails for a reason that may pass keeps the marks of the last
 * read; the roster says the refresh failed and offers to read again.
 */

import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  KeeperChannelBindingsQuery,
  KeeperChannelBindingsQuery$data,
} from '../../__generated__/KeeperChannelBindingsQuery.graphql'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'

export const keeperChannelBindingsQuery = graphql`
  query KeeperChannelBindingsQuery {
    gateConnectors {
      connectorId
      displayName
      connection
      bindings {
        __typename
        ... on GateConnectorBindingsRead {
          targets {
            kind
            keeperName
          }
        }
        ... on GateConnectorBindingsUnreadable {
          reason
        }
      }
      gateway {
        slackApps {
          apps {
            kind
            keeperName
            phase
            connected
          }
        }
      }
    }
  }
`

export const KEEPER_CHANNEL_BINDINGS_KEY = 'keepers:channel-bindings'

/**
 * What the server announces when a connector's bindings, names or state change. The observer also files
 * that announcement under `gate` and `connectors`; this read does not listen there, because `gate` carries
 * every Keeper's queue and approval changes too, and each of those would ask the server again.
 */
export const CONNECTOR_TOPICS = ['gate_connector_changed'] as const

const SIGNED_OUT = 'signed_out'

/** How long a read answers a workspace that opens again without asking the server. */
const BINDINGS_TTL_MS = 60_000

/**
 * Whether the connector can carry a message now, as the server judges it (`Channel_gate_connector.connection`).
 * `offline` is a connector that is not set up to run; `unavailable` is one whose transport is up while it
 * cannot do its job; `stale` is one whose liveness the server has not heard of lately.
 */
export type ChannelConnection = 'connected' | 'unavailable' | 'disconnected' | 'offline' | 'stale'

/** One connector a Keeper is bound through, with how many of each kind of target lead to the Keeper. */
export interface KeeperChannel {
  readonly connectorId: string
  readonly displayName: string
  readonly connection: ChannelConnection
  readonly channels: number
  readonly servers: number
  /** Workspaces whose direct messages go to the Keeper. */
  readonly directMessages: number
  /** True when this Keeper uses its own dedicated Slack app rather than shared rows. */
  readonly ownApp?: true
}

/** A connector whose bindings the server could not read: none of its Keepers can be marked. */
export interface UnreadChannelConnector {
  readonly connectorId: string
  readonly displayName: string
  readonly reason: string
}

export interface KeeperChannelBindings {
  /** In the server's connector order. A Keeper no connector leads to has no entry. */
  readonly byKeeper: ReadonlyMap<string, readonly KeeperChannel[]>
  readonly unread: readonly UnreadChannelConnector[]
}

type Payload = KeeperChannelBindingsQuery$data['gateConnectors']
type ConnectorPayload = Payload[number]

function decodeConnection(row: ConnectorPayload): Result<ChannelConnection, string> {
  switch (row.connection) {
    case 'CONNECTED':
      return ok('connected')
    case 'CONNECTED_UNAVAILABLE':
      return ok('unavailable')
    case 'DISCONNECTED':
      return ok('disconnected')
    case 'OFFLINE':
      return ok('offline')
    case 'STALE':
      return ok('stale')
    default:
      return err(`${row.connectorId}: unknown GateConnectorConnection ${row.connection}`)
  }
}

type TargetCounts = { channels: number; servers: number; directMessages: number }

type SlackAppPayload = NonNullable<NonNullable<ConnectorPayload['gateway']>['slackApps']>['apps'][number]

function decodeOwnSlackAppConnection(app: SlackAppPayload): Result<ChannelConnection | null, string> {
  switch (app.phase) {
    case 'OPEN':
      return ok(app.connected ? 'connected' : 'disconnected')
    case 'VERIFYING':
      return ok('disconnected')
    case 'CLOSED':
      return ok('unavailable')
    case 'NOT_CONFIGURED':
    case 'ROWS_REMAIN':
    case 'REFUSED':
      return ok(null)
    default:
      return err(`slack: unknown GateConnectorSlackAppPhase ${app.phase}`)
  }
}

function decodeSharedSlackAppConnection(app: SlackAppPayload): Result<ChannelConnection, string> {
  switch (app.phase) {
    case 'OPEN':
      return ok(app.connected ? 'connected' : 'disconnected')
    case 'VERIFYING':
      return ok('disconnected')
    case 'CLOSED':
    case 'REFUSED':
      return ok('unavailable')
    case 'NOT_CONFIGURED':
      return ok('offline')
    case 'ROWS_REMAIN':
    default:
      return err(`slack: unexpected shared GateConnectorSlackAppPhase ${app.phase}`)
  }
}

/** A row the client cannot read fails the whole read: a shorter list would look like a Keeper bound to less. */
export function decodeKeeperChannelBindings(payload: Payload): Result<KeeperChannelBindings, string> {
  const byKeeper = new Map<string, KeeperChannel[]>()
  const unread: UnreadChannelConnector[] = []
  for (const row of payload) {
    const connection = decodeConnection(row)
    if (!connection.ok) return connection
    const ownAppKeepers = new Map<string, ChannelConnection>()
    let sharedAppConnection: ChannelConnection | null = null
    const slackApps = row.gateway?.slackApps?.apps ?? []
    for (const app of slackApps) {
      if (app.kind === 'SHARED') {
        if (sharedAppConnection !== null) {
          return err(`${row.connectorId}: duplicate SHARED Slack app row`)
        }
        const sharedConn = decodeSharedSlackAppConnection(app)
        if (!sharedConn.ok) return sharedConn
        sharedAppConnection = sharedConn.value
        continue
      }
      if (app.kind !== 'KEEPER') {
        return err(`${row.connectorId}: unknown GateConnectorSlackAppKind ${app.kind}`)
      }
      if (app.keeperName == null || app.keeperName.trim() === '') {
        return err(`${row.connectorId}: KEEPER Slack app row is missing keeperName`)
      }
      const appConnection = decodeOwnSlackAppConnection(app)
      if (!appConnection.ok) return appConnection
      if (appConnection.value !== null) {
        ownAppKeepers.set(app.keeperName, appConnection.value)
      }
    }
    const rowConnection = sharedAppConnection ?? connection.value
    const bindings = row.bindings
    if (bindings.__typename === 'GateConnectorBindingsUnreadable') {
      unread.push({ connectorId: row.connectorId, displayName: row.displayName, reason: bindings.reason })
    } else if (bindings.__typename !== 'GateConnectorBindingsRead') {
      return err(`${row.connectorId}: unknown GateConnectorBindings ${bindings.__typename}`)
    } else {
      const counts = new Map<string, TargetCounts>()
      for (const target of bindings.targets) {
        const count = counts.get(target.keeperName) ?? { channels: 0, servers: 0, directMessages: 0 }
        switch (target.kind) {
          case 'CHANNEL':
            count.channels += 1
            break
          case 'SERVER':
            count.servers += 1
            break
          case 'DIRECT_MESSAGES':
            count.directMessages += 1
            break
          default:
            return err(`${row.connectorId}: unknown GateConnectorTargetKind ${target.kind}`)
        }
        counts.set(target.keeperName, count)
      }
      for (const [keeperName, count] of counts) {
        if (ownAppKeepers.has(keeperName)) continue
        const channels = byKeeper.get(keeperName) ?? []
        channels.push({
          connectorId: row.connectorId,
          displayName: row.displayName,
          connection: rowConnection,
          ...count,
        })
        byKeeper.set(keeperName, channels)
      }
    }
    for (const [keeperName, appConnection] of ownAppKeepers) {
      const channels = byKeeper.get(keeperName) ?? []
      channels.push({
        connectorId: row.connectorId,
        displayName: row.displayName,
        connection: appConnection,
        channels: 0,
        servers: 0,
        directMessages: 0,
        ownApp: true,
      })
      byKeeper.set(keeperName, channels)
    }
  }
  return ok({ byKeeper, unread })
}

function decodeFailed(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

/**
 * Reads every connector's bindings. A read inside its TTL sends no request unless a connector change
 * marked it stale; `manual` asks the server whatever the last read says.
 */
export function loadKeeperChannelBindings(reason: FetchReason): Promise<Observed<KeeperChannelBindings>> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(observedAbsent(SIGNED_OUT))
  return resourceCache.fetch<KeeperChannelBindings>(
    KEEPER_CHANNEL_BINDINGS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<KeeperChannelBindingsQuery>(keeperChannelBindingsQuery, {}, { signal })
      if (!res.ok) return res
      const bindings = decodeKeeperChannelBindings(res.value.gateConnectors)
      return bindings.ok ? bindings : err(decodeFailed(bindings.error))
    },
    { ttlMs: BINDINGS_TTL_MS, topics: [...CONNECTOR_TOPICS], reason },
  )
}

/**
 * The last read, for a component to draw from. A refresh that failed for a reason that may pass leaves
 * the last value, stale, with the failure as `refreshError`. A session that is not a member sees none.
 */
export function readKeeperChannelBindings(): Observed<KeeperChannelBindings> {
  if (!canAccessMemberWorkspace(authSession.value)) return observedAbsent(SIGNED_OUT)
  return resourceCache.observeKeepingLastValue<KeeperChannelBindings>(KEEPER_CHANNEL_BINDINGS_KEY).value
}

/** The failure of the last read, when it failed or when its refresh failed and the last value is kept. */
export function channelBindingsFailure(read: Observed<KeeperChannelBindings>): ApiError | null {
  if (read.kind === 'failed') return read.error
  return read.kind === 'value' ? read.refreshError ?? null : null
}

/**
 * Keeps the marks read while a workspace that draws them is open: when it opens, and each time a
 * connector change marks the read stale.
 *
 * A read that failed is not read again by itself: a value kept through a failed refresh is stale too,
 * and following it would ask a failing server without end. The roster offers a manual read.
 */
export function useKeeperChannelBindings(enabled: boolean): void {
  const epoch = sessionEpoch.value
  const read = readKeeperChannelBindings()
  const staleRead = read.kind === 'value' && read.stale && read.refreshError === undefined ? read : null
  useEffect(() => {
    if (!enabled) return
    void loadKeeperChannelBindings('mount')
  }, [enabled, epoch])
  useEffect(() => {
    if (!enabled || staleRead === null) return
    void loadKeeperChannelBindings('mount')
  }, [enabled, staleRead])
}

const NO_CHANNELS: readonly KeeperChannel[] = []

/**
 * The connectors a Keeper is bound through in the last read. None while the first read is out, after a
 * read failed with no earlier value to keep, or when no readable connector leads to the Keeper.
 */
export function channelsOf(read: Observed<KeeperChannelBindings>, keeperName: string): readonly KeeperChannel[] {
  if (read.kind !== 'value') return NO_CHANNELS
  return read.data.byKeeper.get(keeperName) ?? NO_CHANNELS
}
