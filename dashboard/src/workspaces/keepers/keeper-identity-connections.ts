/**
 * Which outside services each Keeper on the roster is attached to (`Query.keeperIdentityConnections`).
 *
 * The Config tab lists one Keeper's attachments. The roster and the header show a mark per attachment, so
 * this asks the server once for every listed Keeper. The server reads the identity catalogs and the switch
 * list, the same record the Config tab reads, and nothing is stored for it.
 *
 * The server sends no event when a Keeper attaches or a switch is thrown. The read is taken when the
 * workspace opens, when the listed Keepers change, and after this session attaches, detaches, switches or
 * refreshes a service: those calls mark the read stale (`KEEPER_IDENTITY_TOPIC`), wherever they are made.
 * A change made in another browser shows at the next of those.
 */

import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  KeeperIdentityConnectionsQuery,
  KeeperIdentityConnectionsQuery$data,
} from '../../__generated__/KeeperIdentityConnectionsQuery.graphql'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { KEEPER_IDENTITY_TOPIC } from '../../core/keeper-oauth-flow'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { readKeeperRosterSources } from './keepers-api'

export const keeperIdentityConnectionsQuery = graphql`
  query KeeperIdentityConnectionsQuery($keepers: [String!]!) {
    keeperIdentityConnections(keepers: $keepers) {
      keeper
      connections {
        providerId
        providerLabel
        state
        detail
      }
    }
  }
`

const CONNECTIONS_KEY_PREFIX = 'keepers:identity-connections:'

/**
 * The cache entry of one set of Keeper names, whatever order the roster lists them in. Each set has its
 * own entry, so an answer about one roster is never drawn for another and a read that is still out when
 * the roster changes is not joined by the read for the new names.
 */
export function keeperIdentityConnectionsKey(keepers: readonly string[]): string {
  return CONNECTIONS_KEY_PREFIX + [...keepers].sort().join('\n')
}

const SIGNED_OUT = 'signed_out'
const ROSTER_NOT_READ = 'roster_not_read'

/** How long a read answers a workspace that opens again without asking the server. */
const CONNECTIONS_TTL_MS = 60_000

export type IdentityConnectionState =
  /** Attached, and the Keeper's turns are handed the service's tools. */
  | { readonly kind: 'on' }
  /** Attached, and an operator switched it off for this Keeper. */
  | { readonly kind: 'off' }
  /** A catalog is on file and the server could not read what decides the state. Never drawn as on. */
  | { readonly kind: 'unreadable'; readonly detail: string }

export interface IdentityConnection {
  /** The id of `config/identity/<id>.toml`. */
  readonly providerId: string
  readonly providerLabel: string
  readonly state: IdentityConnectionState
}

export interface KeeperIdentityConnections {
  readonly byKeeper: ReadonlyMap<string, readonly IdentityConnection[]>
}

type Payload = KeeperIdentityConnectionsQuery$data['keeperIdentityConnections']
type ConnectionPayload = Payload[number]['connections'][number]

function decodeState(row: ConnectionPayload): Result<IdentityConnectionState, string> {
  switch (row.state) {
    case 'ON':
    case 'OFF':
      if (row.detail != null) return err(`${row.providerId}: ${row.state} carries a detail`)
      return ok(row.state === 'ON' ? { kind: 'on' } : { kind: 'off' })
    case 'UNREADABLE':
      if (row.detail == null) return err(`${row.providerId}: UNREADABLE carries no detail`)
      return ok({ kind: 'unreadable', detail: row.detail })
    default:
      return err(`Unknown KeeperIdentityConnectionState: ${row.state}`)
  }
}

/** A row the client cannot read fails the whole read: a shorter list would look like a Keeper with fewer services. */
export function decodeKeeperIdentityConnections(
  payload: Payload,
): Result<ReadonlyMap<string, readonly IdentityConnection[]>, string> {
  const byKeeper = new Map<string, readonly IdentityConnection[]>()
  for (const row of payload) {
    const connections: IdentityConnection[] = []
    for (const connection of row.connections) {
      const state = decodeState(connection)
      if (!state.ok) return err(`${row.keeper}: ${state.error}`)
      connections.push({
        providerId: connection.providerId,
        providerLabel: connection.providerLabel,
        state: state.value,
      })
    }
    byKeeper.set(row.keeper, connections)
  }
  return ok(byKeeper)
}

function decodeFailed(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

function listedKeeperNames(): readonly string[] | null {
  const { roster } = readKeeperRosterSources()
  return roster.kind === 'value' ? roster.data.rows.map((keeper) => keeper.name) : null
}

/**
 * Reads the attachments of the Keepers the roster lists now. A read of the same Keepers inside its TTL
 * sends no request unless a change marked it stale; `manual` asks the server whatever the last read says.
 */
export function loadKeeperIdentityConnections(reason: FetchReason): Promise<Observed<KeeperIdentityConnections>> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(observedAbsent(SIGNED_OUT))
  const keepers = listedKeeperNames()
  if (keepers === null || keepers.length === 0) return Promise.resolve(observedAbsent(ROSTER_NOT_READ))
  return resourceCache.fetch<KeeperIdentityConnections>(
    keeperIdentityConnectionsKey(keepers),
    async (signal) => {
      const res = await fetchRelayQuery<KeeperIdentityConnectionsQuery>(
        keeperIdentityConnectionsQuery,
        { keepers: [...keepers] },
        { signal },
      )
      if (!res.ok) return res
      const byKeeper = decodeKeeperIdentityConnections(res.value.keeperIdentityConnections)
      return byKeeper.ok ? ok({ byKeeper: byKeeper.value }) : err(decodeFailed(byKeeper.error))
    },
    { ttlMs: CONNECTIONS_TTL_MS, topics: [KEEPER_IDENTITY_TOPIC], reason },
  )
}

/**
 * The last read about the Keepers the roster lists now, for a component to draw from. A session that is
 * not a member, and a roster that is not read yet, see none.
 */
export function readKeeperIdentityConnections(): Observed<KeeperIdentityConnections> {
  if (!canAccessMemberWorkspace(authSession.value)) return observedAbsent(SIGNED_OUT)
  const keepers = listedKeeperNames()
  if (keepers === null || keepers.length === 0) return observedAbsent(ROSTER_NOT_READ)
  return resourceCache.observe<KeeperIdentityConnections>(keeperIdentityConnectionsKey(keepers)).value
}

/**
 * Keeps the marks read while a workspace that draws them is open: when it opens, when the listed Keepers
 * change, and each time the cache publishes a stale read. A change to a Keeper's attachments marks the
 * read stale, and so does an answer that was already out when the change was made, so the read that
 * follows a change is the one drawn. A failed read is not read again here; the roster says it failed.
 */
export function useKeeperIdentityConnections(enabled: boolean): void {
  const epoch = sessionEpoch.value
  const names = listedKeeperNames()
  const key = names === null ? null : keeperIdentityConnectionsKey(names)
  const read = readKeeperIdentityConnections()
  const staleRead = read.kind === 'value' && read.stale ? read : null
  useEffect(() => {
    if (!enabled || key === null) return
    void loadKeeperIdentityConnections('mount')
  }, [enabled, epoch, key])
  useEffect(() => {
    if (!enabled || staleRead === null) return
    void loadKeeperIdentityConnections('mount')
  }, [enabled, staleRead])
}

const NO_CONNECTIONS: readonly IdentityConnection[] = []

/** A Keeper's attachments in the last read. None while the read is out, failed, or does not name the Keeper. */
export function identityConnectionsOf(
  read: Observed<KeeperIdentityConnections>,
  keeperName: string,
): readonly IdentityConnection[] {
  if (read.kind !== 'value') return NO_CONNECTIONS
  return read.data.byKeeper.get(keeperName) ?? NO_CONNECTIONS
}
